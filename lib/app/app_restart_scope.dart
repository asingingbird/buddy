import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../data/attachments/attachment_store.dart';

/// Hosts the app's [ProviderScope] and can replace it with a fresh one.
///
/// After "Delete all data", every provider still holds the state it read
/// before the wipe. Rebuilding the scope under a new key disposes all of them,
/// so the app starts over exactly as on first launch, without the user having
/// to quit.
class AppRestartScope extends StatefulWidget {
  const AppRestartScope({
    super.key,
    required this.child,
    this.overrides = const [],
  });

  final Widget child;

  /// Applied to every scope, the first and each restarted one.
  final List<Override> overrides;

  /// Restarts the app from the context of any widget below the scope.
  ///
  /// [afterRestart] is retained until [AppRestartReady] attaches in the fresh
  /// app, after its database and toast delivery scope are ready. It receives a context
  /// inside that new scope and returns whether it could act. A later readiness
  /// notification can retry a declined action; a newer restart supersedes it.
  static void restart(
    BuildContext context, {
    bool Function(BuildContext context)? afterRestart,
  }) => context.findAncestorStateOfType<_AppRestartScopeState>()?._restart(
    afterRestart,
  );

  /// Capture before destructive work; the originating page may disappear.
  static void Function({bool Function(BuildContext)? afterRestart}) capture(
    BuildContext context,
  ) {
    final scope = context.findAncestorStateOfType<_AppRestartScopeState>();
    return ({afterRestart}) {
      if (scope != null && scope.mounted) scope._restart(afterRestart);
    };
  }

  @override
  State<AppRestartScope> createState() => _AppRestartScopeState();
}

class _AppRestartScopeState extends State<AppRestartScope> {
  Key _key = UniqueKey();
  int _generation = 0;
  bool Function(BuildContext context)? _pending;

  void _restart(bool Function(BuildContext context)? afterRestart) {
    // The fresh app has none of the old one's drafts, so its recount reclaims
    // the rows the old one left without a reference, as a launch does
    // (CHAT-34).
    AttachmentStore.startNewRun();
    setState(() {
      _generation++;
      _key = UniqueKey();
      _pending = afterRestart;
    });
  }

  void _deliver(BuildContext context, int generation) {
    if (!mounted || generation != _generation) return;
    final action = _pending;
    if (action != null && action(context) && generation == _generation) {
      _pending = null;
    }
  }

  @override
  Widget build(BuildContext context) => ProviderScope(
    key: _key,
    overrides: widget.overrides,
    child: widget.child,
  );
}

/// Marks the real app ready, not its temporary startup/recovery screen.
class AppRestartReady extends StatelessWidget {
  const AppRestartReady({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scope = context.findAncestorStateOfType<_AppRestartScopeState>();
    if (scope != null) {
      final generation = scope._generation;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) scope._deliver(context, generation);
      });
    }
    return child;
  }
}
