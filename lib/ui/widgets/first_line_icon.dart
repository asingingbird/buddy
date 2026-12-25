import 'package:material_ui/material_ui.dart';

/// An [Icon] centred on the first line of the text beside it.
///
/// For a status row (`Row(crossAxisAlignment: CrossAxisAlignment.start)`)
/// whose text may wrap. A bare [Icon] there sits at the top of the row, so it
/// floats above the text once the line is taller than the icon: 2.5 px at a
/// 14 px font beside a 14 px icon, growing with the font. This box is one line
/// of [style] tall, resolved as the text resolves it (default text style and
/// text scaling), so the icon stays on the first line's centre at any size.
class FirstLineIcon extends StatelessWidget {
  const FirstLineIcon(
    this.icon, {
    super.key,
    required this.style,
    required this.size,
    this.color,
  });

  final IconData icon;

  /// The style the neighbouring text uses.
  final TextStyle? style;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final line = textLineHeight(context, style);
    return SizedBox(
      width: size,
      height: line > size ? line : size,
      child: Center(
        child: Icon(icon, size: size, color: color),
      ),
    );
  }
}

/// The height of one line of [style] at [context], resolved as a [Text] there
/// resolves it (default text style and text scaling).
double textLineHeight(BuildContext context, TextStyle? style) {
  final painter = TextPainter(
    text: TextSpan(
      text: ' ',
      style: DefaultTextStyle.of(context).style.merge(style),
    ),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout();
  final line = painter.height;
  painter.dispose();
  return line;
}
