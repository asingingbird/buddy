import 'dart:async';
import 'dart:ui' show AppExitType;

import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/activity_registry.dart';
import '../core/log.dart';
import '../data/attachments/attachment_store_provider.dart';
import '../data/db/database.dart' show DatabaseTooNewException;
import '../data/db/database_provider.dart';
import '../features/agents/workshop/workshop_layout.dart';
import '../features/call/call_free_talk.dart';
import '../features/call/call_settings.dart';
import '../l10n/app_localizations.dart';
import '../services/nav/nav_config_provider.dart';
import '../services/settings/ui_font_provider.dart';
import '../services/settings/ui_font_size_provider.dart';
import '../services/settings/ui_language_provider.dart';
import '../ui/reveal_in_file_manager.dart';
import '../ui/theme.dart';
import '../ui/tokens.dart';
import '../ui/widgets/app_text_context_menu.dart';
import 'app_exit_guard.dart';
import 'data_folder.dart';
import 'instance_lock.dart';
import 'localization_delegates.dart';

// Recovery owns retry. Automatic provider retries would hide lock contention
// behind a spinner instead of showing the blocking already-running screen.
final startupPreparationProvider = FutureProvider<void>(
  (ref) async {},
  retry: (retryCount, error) => null,
);

final databaseReadyProvider = FutureProvider<void>((ref) async {
  await ref.watch(startupPreparationProvider.future);
  await ref.watch(appDatabaseProvider).customSelect('SELECT 1').get();
  await Future.wait([
    ref.read(uiLanguageProvider.notifier).load(),
    ref.read(uiTextSizeProvider.notifier).load(),
    ref.read(uiThemeModeProvider.notifier).load(),
    ref.read(uiFontFamilyProvider.notifier).load(),
    ref.read(workshopUnifiedViewProvider.notifier).load(),
    ref.read(navConfigProvider.notifier).load(),
    // Call's level decides its top bar (Free talk's or the tutor's): read
    // here, a Call screen opened at launch draws the saved level's bar from
    // its first frame (REG-312 line 11). So are its language, which the
    // tutor's bar names, and Free talk's own options, which its bar shows,
    // its model among them, so none shows its default first (CALL-50 line
    // 4); Free talk follows no other model (owner, 2026-11-26). So is Tips,
    // which lights or dims the tutor's bulb.
    ref.read(callLevelProvider.notifier).ready,
    ref.read(callLanguageProvider.notifier).ready,
    ref.read(callFreeTalkOptionsProvider.notifier).ready,
    ref.read(callHintsProvider.notifier).ready,
  ]);
  final store = ref.read(attachmentStoreProvider);
  unawaited(
    store.recountReferences().catchError((Object error, StackTrace stack) {
      AppLog.error('attachments', 'startup recount failed', error, stack);
      return 0;
    }),
  );
}, retry: (retryCount, error) => null);

/// The data folder the recovery screen shows and opens: the Store package's
/// own copy of it on Windows (PLAT-44.2 A, [userDataFolder]).
final _dataFolderProvider = FutureProvider<String>((ref) => userDataFolder());

class DatabaseGate extends ConsumerWidget {
  const DatabaseGate({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ready = ref.watch(databaseReadyProvider);
    if (ready.hasValue) return child;
    return _StartupQuitAnswers(
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light(),
        darkTheme: AppTheme.dark(),
        // Preferences cannot be read until this gate succeeds. Recovery
        // follows the OS rather than opening the unavailable database a
        // second time.
        themeMode: ThemeMode.system,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ready.hasError
            ? ready.error is InstanceAlreadyRunningException
                  ? const _InstanceAlreadyRunning()
                  : _DatabaseRecovery(error: ready.error!)
            : const Scaffold(body: Center(child: CircularProgressIndicator())),
      ),
    );
  }
}

/// Answers the Mac runner's quit requests on `app/lifecycle`
/// (`MainFlutterWindow.swift`) while a start-up screen shows: loading,
/// recovery or "already running". Nothing runs there and nothing waits to be
/// written, so both are answered at once; unanswered, every quit from these
/// screens (⌘Q, Quit, the close button, the Dock's Quit) waited out the
/// runner's 2 s and 5 s limits (device check 954). `BuddyApp` sets its own
/// handler as it is built, after this one and before this State is disposed,
/// so this one is never removed.
class _StartupQuitAnswers extends StatefulWidget {
  const _StartupQuitAnswers({required this.child});

  final Widget child;

  @override
  State<_StartupQuitAnswers> createState() => _StartupQuitAnswersState();
}

class _StartupQuitAnswersState extends State<_StartupQuitAnswers> {
  static const _lifecycle = MethodChannel('app/lifecycle');

  @override
  void initState() {
    super.initState();
    _lifecycle.setMethodCallHandler(_answer);
  }

  static Future<Object?> _answer(MethodCall call) async {
    switch (call.method) {
      case 'canShutdown':
        // True at once unless a data wipe, whose restart passes through
        // here, still holds quitting.
        return AppExitGuard.mayExit();
      case 'performShutdown':
        // Nothing waits here, unless a restart left a held-back save.
        await ActivityRegistry.instance.flushPending();
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _InstanceAlreadyRunning extends ConsumerWidget {
  const _InstanceAlreadyRunning();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      key: const ValueKey('instance-already-running'),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.instanceAlreadyRunningTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(l10n.instanceAlreadyRunningMessage),
                const SizedBox(height: AppSpacing.lg),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    FilledButton(
                      key: const ValueKey('instance-retry'),
                      onPressed: () {
                        ref.invalidate(startupPreparationProvider);
                        ref.invalidate(databaseReadyProvider);
                      },
                      child: Text(l10n.instanceAlreadyRunningRetry),
                    ),
                    if (_canQuit)
                      TextButton(
                        onPressed: _quitBuddy,
                        child: Text(l10n.databaseRecoveryQuit),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Whether the start-up screens offer Quit. iOS ignores an app's request to
/// close itself (Apple's guidelines say apps don't quit), so on an iPhone or
/// iPad the user leaves with the Home gesture, as from any app, and a Quit
/// there would do nothing (owner, 2026-11-27, APP-32.5 A).
bool get _canQuit => defaultTargetPlatform != TargetPlatform.iOS;

/// Android's runner closes Buddy on its own `buddy/app` channel: Back sends
/// Buddy to the background there, `SystemNavigator.pop` included (owner,
/// 2026-11-30, APP-33 A).
const _appChannel = MethodChannel('buddy/app');

Future<void> _quitBuddy() async {
  switch (defaultTargetPlatform) {
    case TargetPlatform.android:
      await _appChannel.invokeMethod<void>('quit');
    case TargetPlatform.iOS:
      await SystemNavigator.pop();
    default:
      await ServicesBinding.instance.exitApplication(AppExitType.required);
  }
}

class _DatabaseRecovery extends ConsumerStatefulWidget {
  const _DatabaseRecovery({required this.error});

  final Object error;

  @override
  ConsumerState<_DatabaseRecovery> createState() => _DatabaseRecoveryState();
}

class _DatabaseRecoveryState extends ConsumerState<_DatabaseRecovery> {
  bool _folderOpenFailed = false;

  Future<void> _openFolder(String path) async {
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.directory(path),
        mode: LaunchMode.externalApplication,
      );
    } on Object catch (error, stack) {
      AppLog.error('database', 'Could not open data folder', error, stack);
    }
    if (mounted) setState(() => _folderOpenFailed = !opened);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final error = widget.error;
    var cause = error;
    while (cause is DriftRemoteException) {
      cause = cause.remoteCause;
    }
    final folder = ref.watch(_dataFolderProvider);
    final path = folder.asData?.value;
    return Scaffold(
      key: const ValueKey('database-recovery'),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  l10n.databaseRecoveryTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: AppSpacing.md),
                SelectableText(
                  cause is DatabaseTooNewException
                      ? l10n.databaseTooNew
                      : error.toString(),
                  contextMenuBuilder: appTextContextMenu,
                ),
                const SizedBox(height: AppSpacing.md),
                Text(l10n.databaseRecoveryBackupHint),
                if (path != null)
                  SelectableText(path, contextMenuBuilder: appTextContextMenu),
                if (folder.hasError) ...[
                  Text(l10n.databaseRecoveryFolderUnavailable),
                  SelectableText(
                    folder.error.toString(),
                    contextMenuBuilder: appTextContextMenu,
                  ),
                ],
                if (_folderOpenFailed)
                  Text(l10n.databaseRecoveryFolderOpenFailed),
                const SizedBox(height: AppSpacing.lg),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: [
                    FilledButton(
                      key: const ValueKey('database-retry'),
                      onPressed: () {
                        ref.invalidate(startupPreparationProvider);
                        ref.invalidate(appDatabaseProvider);
                        ref.invalidate(databaseReadyProvider);
                      },
                      child: Text(l10n.databaseRecoveryRetry),
                    ),
                    // Only a computer's file manager reaches Buddy's data
                    // folder: on Android and iOS it is Buddy's own, out of
                    // the Files app's reach, so the button there would only
                    // fail (owner, 2026-11-30, APP-34.1 A).
                    if (canRevealInFileManager)
                      OutlinedButton(
                        key: const ValueKey('database-open-folder'),
                        onPressed: path == null
                            ? null
                            : () => _openFolder(path),
                        child: Text(l10n.databaseRecoveryOpenFolder),
                      ),
                    if (_canQuit)
                      TextButton(
                        onPressed: _quitBuddy,
                        child: Text(l10n.databaseRecoveryQuit),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
