import 'dart:async' show unawaited;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/activity_registry.dart';
import '../core/log.dart';
import '../data/repos/repos_provider.dart';
import '../features/agents/agent_sharing.dart';
import '../features/agents/workshop/workshop_tab.dart';
import '../l10n/app_localizations.dart';
import '../services/dictionary/dictionary_cache.dart';
import '../services/incoming/incoming_file_service.dart';
import '../services/nav/nav_config_provider.dart';
import '../services/network/proxy_settings_store.dart';
import '../services/notification/notification_service.dart';
import '../services/settings/app_localizations_provider.dart';
import '../services/settings/ui_font_provider.dart';
import '../services/settings/ui_font_size_provider.dart';
import '../services/settings/ui_language_provider.dart';
import '../services/weather/waqi_token_store.dart';
import '../ui/lost_photos.dart';
import '../ui/theme.dart';
import '../ui/widgets/notification_toast_scope.dart';
import 'app_exit_guard.dart';
import 'app_restart_scope.dart';
import 'localization_delegates.dart';
import 'lost_photo_recovery.dart';
import 'minimum_size_gate.dart';
import 'quit_cleanup.dart';
import 'router.dart';

class BuddyApp extends ConsumerStatefulWidget {
  const BuddyApp({super.key});

  @override
  ConsumerState<BuddyApp> createState() => _BuddyAppState();
}

class _BuddyAppState extends ConsumerState<BuddyApp>
    with WidgetsBindingObserver {
  AppLifecycleListener? _lifecycle;

  /// Native <-> Dart shutdown coordination. macOS's AppDelegate
  /// (applicationShouldTerminate) drives quit: it holds AppKit termination
  /// (.terminateLater), invokes `performShutdown` here, and — once we reply —
  /// calls _exit(0). We MUST NOT let Flutter's own AppExitResponse.exit path
  /// run, because that reaches [NSApplication terminate:] -> libc exit() ->
  /// the C++ static destructors of the native speech and ONNX engines, which
  /// can abort the process mid-teardown (as llama.cpp's Metal device did
  /// before the on-device chat models went). _exit(0) skips
  /// __cxa_finalize_ranges entirely, so those destructors never run.
  static const _lifecycleChannel = MethodChannel('app/lifecycle');

  /// Guards [_orderlyShutdown] so it runs exactly once. macOS can drive quit
  /// from multiple triggers (⌘Q, Dock→Quit, and last-window-closed), and the
  /// watchdog may also fire — without this latch the quit's clean-up would
  /// start twice and the held-back saves be written twice.
  bool _didShutdown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Creating the dictionary cache prunes its expired, unstarred entries
    // (TOOLS-22); do it once at launch rather than on the first lookup.
    // Best-effort and in the background: a failure only leaves stale rows.
    unawaited(
      ref.read(dictionaryCacheProvider).ready.catchError((Object e) {
        AppLog.warn('dictionary', 'cache prune failed: $e');
      }),
    );
    // The saved proxy (Settings › Network): connections wait for it (main
    // holds them), then take its route. One that can't be read leaves them
    // held, failing at their time-outs, rather than going direct.
    unawaited(
      ref
          .read(proxySettingsProvider.future)
          .then<void>(
            (_) {},
            onError: (Object e) {
              AppLog.warn('network', 'proxy settings load failed: $e');
            },
          ),
    );
    // A WAQI token an earlier build kept in the settings table moves to the
    // secure key store, as the other credentials are kept (owner,
    // 2026-11-30, DOC-AB17 B). In the background: one that can't move stays
    // where Weather still finds it, for the next launch to move.
    unawaited(ref.read(waqiTokenStoreProvider).moveFromSettings());
    // Swift calls this over the channel, from applicationShouldTerminate while
    // AppKit termination is paused or from the window's close once allowed;
    // when we reply it calls _exit(0). This is the SINGLE source of truth for
    // shutdown on macOS. It replaces the start-up screens' quick answers
    // (database_gate.dart).
    _lifecycleChannel.setMethodCallHandler((call) async {
      // Once quitting, a window close neither asks nor closes: the quit's own
      // save would read as running work.
      if (call.method == 'canShutdown') {
        return !_didShutdown && AppExitGuard.mayExit();
      }
      if (call.method == 'performShutdown') {
        await _orderlyShutdown();
      }
      return null;
    });
    AppExitGuard.promptContext = _quitPromptContext;
    // A photo the camera or a photo picker handed back after Android ended
    // Buddy goes where it was going (owner, 2026-11-30, PLAT-41 A).
    if (defaultTargetPlatform == TargetPlatform.android) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => unawaited(_recoverLostPhotos()),
      );
    }

    // On macOS, Swift (applicationShouldTerminate) owns the real _exit(0), so
    // Flutter must NEVER run its own exit() path (it reaches libc exit() and the
    // native engines' static destructors) — we CANCEL and let Swift finish.
    // On Linux/Windows there is no such native driver: cancelling here would
    // veto the window-manager close (the "X" button would do nothing). So we
    // run the orderly shutdown ourselves, then allow the exit to proceed.
    _lifecycle = AppLifecycleListener(
      // Android, when Buddy's activity ends with its engine: the nearest it
      // has to a quit. Back never does that (it sends Buddy to the
      // background on every Android, owner, 2026-11-30, APP-33 A), and most
      // phone quits give no notice; the next launch's sweep clears what
      // they leave.
      onDetach: QuitCleanup.start,
      onExitRequested: () async {
        // A second close while the first writes its save leaves the quit to
        // the first, without asking about that write.
        if (_didShutdown) return AppExitResponse.cancel;
        if (!AppExitGuard.mayExit()) return AppExitResponse.cancel;
        if (defaultTargetPlatform == TargetPlatform.macOS) {
          return AppExitResponse.cancel;
        }
        await _orderlyShutdown();
        return AppExitResponse.exit;
      },
    );
  }

  /// [recoverLostPhotos], showing the place the photos go.
  Future<void> _recoverLostPhotos() async {
    if (!mounted) return;
    try {
      await recoverLostPhotos(
        settings: ref.read(settingsRepoProvider),
        photos: ref.read(lostPhotosProvider.notifier),
        notices: ref.read(notificationServiceProvider.notifier),
        l10n: ref.read(appLocalizationsProvider),
        open: (place) {
          if (!mounted) return;
          openLostPhotoPlace(
            place,
            router: ref.read(routerProvider),
            workshop: ref.read(workshopTabProvider.notifier),
            onBar: ref.read(navConfigProvider).visible,
          );
        },
      );
    } on Object catch (error, stack) {
      AppLog.error('photos', 'Lost photo recovery failed', error, stack);
    }
  }

  /// Teardown before the process hard-exits. Runs at most once (see
  /// [_didShutdown]). It writes the saves a debounce holds back (Scribe's
  /// typing), which quitting doesn't ask about (REG-303 line 24). It has
  /// nothing to dispose now that the on-device chat engine (llama.cpp) is
  /// gone; the handshake stays because the native speech engines still must
  /// not be torn down by libc exit() on macOS.
  ///
  /// Deliberately does NOT close the drift database. Closing it here caused a
  /// SIGSEGV (null call inside sqlite3Close) from a double-close / in-flight
  /// write race on drift's background sqlite isolate during termination. We
  /// _exit(0) anyway; SQLite's rollback journal protects committed data across
  /// a hard exit, so an explicit close adds a shutdown race rather than an
  /// integrity guarantee.
  Future<void> _orderlyShutdown() async {
    if (_didShutdown) return;
    _didShutdown = true;
    // Started, not awaited: it must not hold the quit.
    QuitCleanup.start();
    await ActivityRegistry.instance.flushPending();
  }

  /// A system or per-app language change while Buddy runs: [MaterialApp]
  /// follows it by itself; the strings read outside the widget tree follow it
  /// through [systemLocalesProvider].
  @override
  void didChangeLocales(List<Locale>? locales) {
    ref
        .read(systemLocalesProvider.notifier)
        .update(locales ?? WidgetsBinding.instance.platformDispatcher.locales);
  }

  /// Where the quit question opens while registered work runs.
  /// Over the "Make the window larger" view while it covers Buddy, where a
  /// question in Buddy's navigator would not be seen (MINSIZE-1 A).
  BuildContext? _quitPromptContext() => mounted
      ? MinimumSizeGate.coveredPromptContext() ??
            ref.read(routerProvider).routerDelegate.navigatorKey.currentContext
      : null;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // A restart's new app has set its own by now.
    if (AppExitGuard.promptContext == _quitPromptContext) {
      AppExitGuard.promptContext = null;
    }
    _lifecycle?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(routerProvider);
    final themeSize = ref.watch(uiTextSizeProvider);
    final font = ref.watch(appFontProvider);
    // Sets the system font back when a language switch leaves the chosen
    // one unable to draw the app's language.
    ref.watch(fontLanguageGuardProvider);

    // Native opens retain their original path/case. The queue says what each
    // file opens as, without changing the path handed to the importer.
    ref.listen<IncomingFile?>(incomingFileProvider, (_, file) {
      if (file == null) return;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        try {
          // Every file waits only for a backup, restore or data wipe. Other
          // work doesn't hold a backup back: its Restore page opens and keeps
          // Restore unavailable, saying what runs, until that work ends.
          await ActivityRegistry.instance.untilNone(const {
            Activity.backup,
            Activity.restore,
            Activity.erase,
          });
          if (!mounted) return;
          switch (file.kind) {
            case IncomingFileKind.agentOrSkill:
              final navigatorContext =
                  router.routerDelegate.navigatorKey.currentContext;
              if (navigatorContext != null && navigatorContext.mounted) {
                ref.read(incomingFileProvider.notifier).take();
                await importAgentOrSkill(
                  navigatorContext,
                  ref,
                  incomingPath: file.path,
                );
              }
            case IncomingFileKind.backup:
              ref.read(incomingFileProvider.notifier).take();
              await router.push<void>('/settings/backup', extra: file.path);
          }
        } finally {
          // A queued open gets its turn only once the current import UI ends,
          // and only then is Android's runner told Buddy has the file; a
          // backup's Restore page answers it itself as it closes or restores
          // (owner, 2026-11-29, SHARE-KILLED B).
          if (mounted) ref.read(incomingFileProvider.notifier).consume();
        }
      });
      WidgetsBinding.instance.scheduleFrame();
    });

    return MaterialApp.router(
      onGenerateTitle: (context) => AppLocalizations.of(context).appTitle,
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light(themeSize: themeSize, font: font),
      darkTheme: AppTheme.dark(themeSize: themeSize, font: font),
      themeMode: ref.watch(uiThemeModeProvider),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      // Null follows the OS locale; a pinned choice overrides it. Set here so it
      // covers Flutter's own widget copy (text-selection menus, date pickers)
      // as well as the app's strings.
      locale: ref.watch(uiLanguageProvider).locale,
      // Below the least window Buddy draws in, a view asks for a larger one
      // and covers the app, its toasts included (owner, 2026-11-19,
      // MINSIZE-1 A).
      //
      // The bridge gives the packages that still use the framework's copy of
      // Material (markdown_widget, flutter_math_fork, flutter_highlight,
      // fl_chart, reorderable_grid) this theme and these localizations, as
      // Flutter's 3.50 migration asks; it comes out once they move to
      // material_ui.
      // The bridge's own Theme sets the legacy default IconTheme over
      // everything below it, as its theme mapping has no iconTheme, so
      // ours is set again under it.
      // ignore: deprecated_member_use
      builder: (context, child) => MaterialUiCompatibilityBridge(
        child: IconTheme(
          data: Theme.of(context).iconTheme,
          child: MinimumSizeGate(
            child: NotificationToastScope(
              router: router,
              child: AppRestartReady(
                child: MobileKeyboardDismissScope(
                  child: child ?? const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
      routerConfig: router,
    );
  }
}

/// A press outside a text field takes the focus from wherever it was (a field
/// being typed in, closing the on-screen keyboard, or a button that had the
/// keyboard focus). A press inside a selection region that holds the focus
/// (text selected in a reply) leaves it there: the region answers its own
/// presses, and losing the focus would clear the selection before a
/// right-click's menu or a Shift+click could use it (APP-31).
class MobileKeyboardDismissScope extends StatelessWidget {
  const MobileKeyboardDismissScope({super.key, required this.child});

  final Widget child;

  /// The render object of the [SelectableRegion] whose own focus [focus] is,
  /// or null when [focus] belongs to anything else (a control inside a
  /// region has its own Focus between it and the region).
  static RenderObject? _focusedSelectionRegion(FocusNode focus) {
    RenderObject? region;
    focus.context?.visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is SelectableRegion) {
        region = element.renderObject;
        return false;
      }
      return widget is! Focus;
    });
    return region;
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (event) {
      final focus = FocusManager.instance.primaryFocus;
      if (focus == null) return;
      final hit = HitTestResult();
      WidgetsBinding.instance.hitTestInView(hit, event.position, event.viewId);
      final region = _focusedSelectionRegion(focus);
      final keepsFocus = hit.path.any((entry) {
        final target = entry.target;
        return target is RenderEditable ||
            target is RenderTapRegion && target.groupId == EditableText ||
            region != null && identical(target, region);
      });
      if (keepsFocus) return;
      focus.unfocus();
    },
    child: child,
  );
}
