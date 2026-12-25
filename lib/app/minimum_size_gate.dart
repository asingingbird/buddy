import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PredictiveBackEvent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../features/call/call_controller.dart';
import '../l10n/app_localizations.dart';
import '../ui/app_icons.dart';
import '../ui/tokens.dart';
import 'shell.dart' show kShellCompactBreakpoint;

/// The smallest window Buddy draws its screens in (owner, 2026-11-19,
/// MINSIZE-1 A), as Buddy's own area: the window less the system bars, not
/// counting an on-screen keyboard, which comes and goes as you type and which
/// the screens' folds already make room for.
abstract final class AppMinimumSize {
  /// At least this wide.
  static const double width = 320;

  /// At least this tall with the bottom bar (a window no wider than
  /// [kShellCompactBreakpoint]): below it Chat, Draw and the Workshop show
  /// none of a reply's text above the message box.
  static const double height = 400;

  /// At least this tall beside the side rail (a wider window), which leaves
  /// the conversation 76 px more, and on a phone on its side.
  static const double sideRailHeight = 296;

  /// How many times as wide as it is tall a window is at least when it is a
  /// whole phone on its side (16:9 to 21:9; split-screen panes and desktop
  /// windows are squarer). A 568×320 phone on its side (an iPhone 5 or SE)
  /// shows the bottom bar, but MINSIZE-1 A refuses no phone held either way,
  /// so it is held to [sideRailHeight].
  static const double phoneOnItsSide = 1.6;

  /// The least size of Buddy's own area in a [window] of this size.
  static Size of(Size window) => Size(
    width,
    window.width > kShellCompactBreakpoint ||
            window.width >= phoneOnItsSide * window.height
        ? sideRailHeight
        : height,
  );

  /// Whether Buddy's own area, a [window] less its system bars [padding]
  /// (`MediaQuery.viewPadding`: an on-screen keyboard over the bottom bar
  /// changes nothing), is smaller than the least size for that window.
  static bool tooSmall(Size window, EdgeInsets padding) {
    final least = of(window);
    return window.width - padding.horizontal < least.width ||
        window.height - padding.vertical < least.height;
  }
}

/// Whether [MinimumSizeGate] covers a window below [AppMinimumSize]; tests of
/// a screen's layout in a window Buddy no longer draws in turn it off.
@visibleForTesting
bool debugMinimumSizeGateEnabled = true;

/// While Buddy's own area is below [AppMinimumSize], covers the app with a
/// view that asks for a larger window (owner, 2026-11-19, MINSIZE-1 A).
///
/// The app stays mounted under it, laid out at the least size and hidden: not
/// painted, not hit, not heard by screen readers, its animations paused and
/// its focus excluded, so the keyboard closes. A reply, a call, a download and
/// every draft or open form go on as they were, and when the window grows
/// back the field that had the focus gets it again. While the view shows,
/// Back does nothing, on every Android version (coordinator, 2026-11-19):
/// the gate answers Back itself, before the router, and the platform is told
/// the app takes it, so Android neither closes Buddy (15 and older) nor sends
/// it to the background (16 and newer, where a call would lose its
/// microphone). The gate also takes the predictive gesture, which the hidden
/// pages refuse. Nobody is trapped: Home, Recents, the split-screen divider
/// and the other pane all still work. A desktop window only gets here where
/// its window manager ignores the runner's 360×480 minimum; a quit question
/// then opens over the view ([coveredPromptContext]).
class MinimumSizeGate extends ConsumerStatefulWidget {
  const MinimumSizeGate({super.key, required this.child});

  final Widget child;

  /// The context a question that must be seen opens in while the view covers
  /// Buddy, such as the quit question on a computer whose window manager
  /// ignored the minimum: the view's own navigator, over the view. Null while
  /// Buddy shows. If the window grows back while it is open, it closes with
  /// the view, and the next quit asks again in Buddy.
  static BuildContext? coveredPromptContext() {
    final gate = _MinimumSizeGateState._current;
    if (gate == null || !gate.mounted || !gate._covered) return null;
    return gate._viewNavigator.currentContext;
  }

  @override
  ConsumerState<MinimumSizeGate> createState() => _MinimumSizeGateState();
}

class _MinimumSizeGateState extends ConsumerState<MinimumSizeGate>
    with WidgetsBindingObserver {
  /// Whether the view showed in the last build.
  bool _covered = false;

  /// What the app last told the platform about Back, as its pages dispatched
  /// it; held back while the view shows.
  bool? _appHandlesBack;

  /// The node that had the focus when the view came up.
  FocusNode? _focusBeforeCover;

  /// The view's own navigator, for [MinimumSizeGate.coveredPromptContext].
  final _viewNavigator = GlobalKey<NavigatorState>();

  /// The gate in the app, for [MinimumSizeGate.coveredPromptContext].
  static _MinimumSizeGateState? _current;

  @override
  void initState() {
    super.initState();
    _current = this;
    // Registered before the router's back button dispatcher, which the app
    // below mounts later, so Back reaches this first.
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    if (identical(_current, this)) _current = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back does nothing while the view shows (see [MinimumSizeGate]). The
  // binding asks its observers in the order they registered, and this gate
  // registers in initState, before the router's back button dispatcher and
  // every page below it: the button reaches [didPopRoute] here first, which
  // answers for it. The predictive gesture goes to every observer that takes
  // it (binding.dart's _handleStartBackGesture), so no observer can keep
  // another from it: the gate takes it, so its commit never falls back to a
  // pop of the hidden app, and does nothing with it; the hidden pages refuse
  // it themselves (their PopScope follows TickerMode, which the gate turns
  // off; theme.dart).

  @override
  Future<bool> didPopRoute() async => _covered;

  @override
  bool handleStartBackGesture(PredictiveBackEvent backEvent) => _covered;

  void _coverChanged(bool covered) {
    if (covered) {
      _focusBeforeCover = FocusManager.instance.primaryFocus;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _covered != covered) return;
      // Covered, Back is the gate's, which does nothing with it; shown, the
      // app's own answer again.
      NavigationNotification(
        canHandlePop: covered || (_appHandlesBack ?? false),
      ).dispatch(context);
      if (covered) return;
      final focus = _focusBeforeCover;
      _focusBeforeCover = null;
      if (focus != null && focus.context != null && focus.canRequestFocus) {
        focus.requestFocus();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final covered =
        debugMinimumSizeGateEnabled &&
        AppMinimumSize.tooSmall(media.size, media.viewPadding);
    if (covered != _covered) {
      _covered = covered;
      _coverChanged(covered);
    }
    // Hidden, the app is laid out at least at the least size, so nothing in
    // it overflows meanwhile; shown, it is the window's.
    final least = AppMinimumSize.of(media.size);
    final laidOut = covered
        ? Size(
            math.max(
              media.size.width,
              least.width + media.viewPadding.horizontal,
            ),
            math.max(
              media.size.height,
              least.height + media.viewPadding.vertical,
            ),
          )
        : media.size;
    return Stack(
      fit: StackFit.expand,
      textDirection: TextDirection.ltr,
      children: [
        NotificationListener<NavigationNotification>(
          onNotification: (notification) {
            _appHandlesBack = notification.canHandlePop;
            return covered;
          },
          child: Offstage(
            offstage: covered,
            child: TickerMode(
              enabled: !covered,
              child: ExcludeFocus(
                excluding: covered,
                child: OverflowBox(
                  alignment: Alignment.topLeft,
                  minWidth: laidOut.width,
                  maxWidth: laidOut.width,
                  minHeight: laidOut.height,
                  maxHeight: laidOut.height,
                  child: MediaQuery(
                    data: media.copyWith(size: laidOut),
                    child: widget.child,
                  ),
                ),
              ),
            ),
          ),
        ),
        if (covered)
          Positioned.fill(
            // The view's navigator would tell the platform it has nothing
            // to go back to; the gate's answer stands.
            child: NotificationListener<NavigationNotification>(
              onNotification: (_) => true,
              child: Navigator(
                key: _viewNavigator,
                onGenerateRoute: (_) => PageRouteBuilder<void>(
                  pageBuilder: (_, _, _) => const _TooSmallView(),
                  transitionDuration: Duration.zero,
                  reverseTransitionDuration: Duration.zero,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The view over the app while the window is too small: what to do, and the
/// call's End while a call runs, since its microphone stays on.
class _TooSmallView extends ConsumerWidget {
  const _TooSmallView();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final desktop = switch (defaultTargetPlatform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => true,
      _ => false,
    };
    // Only a call that was started: watching the controller would make one.
    final calling =
        ref.read(callProvider.exists) &&
        ref.watch(callProvider.select((call) => call.active));
    return Material(
      color: theme.colorScheme.surface,
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    AppIcons.windowTooSmall,
                    size: 32,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    l10n.windowTooSmallTitle,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    desktop
                        ? l10n.windowTooSmallBodyDesktop
                        : l10n.windowTooSmallBody,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  if (calling) ...[
                    const SizedBox(height: AppSpacing.lg),
                    // Drawn smaller only in a window too narrow for it.
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      child: FilledButton.icon(
                        // Red, as the call's own End and every destructive
                        // button.
                        style: FilledButton.styleFrom(
                          backgroundColor: theme.colorScheme.error,
                          foregroundColor: theme.colorScheme.onError,
                        ),
                        onPressed: () =>
                            ref.read(callProvider.notifier).endCall(),
                        icon: const Icon(AppIcons.endCall),
                        label: Text(l10n.callEnd),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
