import 'package:material_ui/material_ui.dart';

/// Whether the system asks for less motion: Remove animations on Android
/// (MediaQuery's `disableAnimations`, which [context] then depends on) or
/// Reduce Motion on iOS (the platform's `reduceMotion`, which MediaQuery
/// doesn't carry).
bool reducedMotion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
    WidgetsBinding
        .instance
        .platformDispatcher
        .accessibilityFeatures
        .reduceMotion;

/// For a widget that reads [reducedMotion] as it builds: built again when
/// iOS's Reduce Motion changes, which MediaQuery doesn't carry (Android's
/// Remove animations reaches it through MediaQuery). XC-71 line 6.
mixin ReducedMotionRebuild<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// For a waiting sign whose [loop] repeats while it is shown (Chat's
/// thinking dots, Draw's generating dots, Lookup's flipping book, Convert's
/// flags, Weather's loading icons, the mic button's bars): while the system
/// asks for less motion ([reducedMotion]) the loop stands still at
/// [loopRest] and [loopStill] is true, for the build to draw its resting
/// picture; it loops again when the setting is turned off (owner,
/// 2026-11-25, XC-70.16 A; Weather's, 2026-11-27, TOOLS-49 A). Flutter
/// shortens a one-off animation under the setting, but not a repeat().
///
/// Call [syncLoop] when [loopWanted] changes.
mixin ReducedMotionLoop<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  /// The loop's controller; [syncLoop] starts it.
  AnimationController get loop;

  /// Where the loop rests while it stands still.
  double get loopRest => 0;

  /// Whether the loop should run at all, the system's setting aside (the
  /// mic button's bars stop while capture is paused).
  bool get loopWanted => true;

  /// The loop stands still for the system's setting: draw the resting
  /// picture.
  bool get loopStill => _still;
  bool _still = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    syncLoop();
  }

  /// Reduce Motion isn't in MediaQuery: its change comes here.
  @override
  void didChangeAccessibilityFeatures() {
    super.didChangeAccessibilityFeatures();
    if (mounted) setState(syncLoop);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Runs or stops [loop] for the system's setting and [loopWanted].
  void syncLoop() {
    _still = reducedMotion(context);
    if (_still) {
      loop
        ..stop()
        ..value = loopRest;
    } else if (!loopWanted) {
      loop.stop();
    } else if (!loop.isAnimating) {
      loop.repeat();
    }
  }
}
