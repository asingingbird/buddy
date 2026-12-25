import 'package:material_ui/material_ui.dart';

/// Ends speech work (listening, and a tool's Read) when its screen is hidden,
/// covered or removed. Use only for speech: model/network operations continue
/// in retained screens and cancel only when their actual owner is disposed.
class ScreenOperationScope extends StatefulWidget {
  const ScreenOperationScope({
    super.key,
    required this.onLeave,
    required this.child,
    this.cancelOnCover = true,
  });

  final VoidCallback onLeave;
  final Widget child;

  /// A local listening-session picker may pause/resume its own capture instead.
  /// Branch hiding and disposal still end input while that picker is open.
  final bool cancelOnCover;

  @override
  State<ScreenOperationScope> createState() => _ScreenOperationScopeState();
}

class _ScreenOperationScopeState extends State<ScreenOperationScope> {
  bool _visible = true;
  bool _left = false;

  @override
  void didUpdateWidget(ScreenOperationScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.cancelOnCover != widget.cancelOnCover) {
      _updateVisibility();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateVisibility();
  }

  void _updateVisibility() {
    final visible =
        TickerMode.valuesOf(context).enabled &&
        (!widget.cancelOnCover || (ModalRoute.isCurrentOf(context) ?? true));
    if (visible == _visible) return;
    _visible = visible;
    if (visible) {
      _left = false;
    } else {
      // Controller state changes cannot be published during inherited rebuilds.
      // The callback is scoped to this transition; it cannot stop a replacement
      // operation after a rapid hide/show in the same frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_visible && !_left) {
          _left = true;
          widget.onLeave();
        }
      });
    }
  }

  @override
  void dispose() {
    if (!_left) widget.onLeave();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
