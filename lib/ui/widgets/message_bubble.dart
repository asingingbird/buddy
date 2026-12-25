import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

/// The one shared shape for every conversation turn in chat and draw: a
/// tinted prompt bubble for the user, and for a reply a block straight on the
/// page, filled only while it is flash-highlighted. Callers vary position,
/// color and sizing via parameters so each module reuses the identical shape.
///
/// Animates fill changes (e.g. the flash-highlight when a message is focused)
/// via an [AnimatedContainer], matching the previous per-screen cards.
class MessageBubble extends StatelessWidget {
  const MessageBubble({
    super.key,
    required this.color,
    required this.child,
    this.margin,
    this.padding = promptPadding,
    this.maxWidth,
    this.fullWidth = false,
    this.radius = AppRadius.sm,
  });

  /// The prompt bubble's padding, the default: 16 px sides, 10 px top and
  /// bottom. Chat, Draw and the Workshop all use it (XC-50.1).
  static const EdgeInsets promptPadding = EdgeInsets.symmetric(
    horizontal: AppSpacing.md,
    vertical: AppSpacing.sm + 2,
  );

  /// Bubble fill.
  final Color color;

  /// Bubble content.
  final Widget child;

  /// Outer margin (e.g. the top gap before the bubble). Null = none.
  final EdgeInsetsGeometry? margin;

  /// Inner padding around [child].
  final EdgeInsetsGeometry padding;

  /// Optional max width (user bubbles cap at ~560). Ignored when [fullWidth].
  final double? maxWidth;

  /// When true, the bubble stretches to fill its parent (assistant/response).
  final bool fullWidth;

  /// Corner radius. Defaults to [AppRadius.sm]; reply/response bubbles pass
  /// [AppRadius.md] for a slightly rounder card.
  final double radius;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      width: fullWidth ? double.infinity : null,
      margin: margin,
      padding: padding,
      constraints: (!fullWidth && maxWidth != null)
          ? BoxConstraints(maxWidth: maxWidth!)
          : null,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: child,
    );
  }
}
