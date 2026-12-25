import 'package:flutter/widgets.dart';

/// Inter-item spacing that stays in the list but not in its drag feedback.
///
/// Keep this as the keyed reorderable item, and wrap the proxy decoration with
/// [withoutSpacing]. The framework's child (including its reorder semantics)
/// stays intact; only this widget's outer spacing is omitted in the overlay.
class ReorderableItemSpacing extends StatelessWidget {
  const ReorderableItemSpacing({
    super.key,
    required this.padding,
    required this.child,
  });

  final EdgeInsetsGeometry padding;
  final Widget child;

  /// Marks the complete proxy decoration so its Material sizes to the content,
  /// rather than to the content plus inter-item spacing.
  static Widget withoutSpacing({required Widget child}) =>
      _ReorderableProxyScope(child: child);

  @override
  Widget build(BuildContext context) {
    if (context.dependOnInheritedWidgetOfExactType<_ReorderableProxyScope>() !=
        null) {
      return child;
    }
    return Padding(padding: padding, child: child);
  }
}

class _ReorderableProxyScope extends InheritedWidget {
  const _ReorderableProxyScope({required super.child});

  @override
  bool updateShouldNotify(_ReorderableProxyScope oldWidget) => false;
}
