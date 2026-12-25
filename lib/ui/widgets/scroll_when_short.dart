import 'package:flutter/widgets.dart';

/// Centres [child] in the room it is given and, when that room is a bounded
/// height too short for it, lets it scroll (TOOLS-35).
///
/// For a page body's message or loading view: a phone on its side or the
/// largest text would otherwise cut its text and buttons off with nothing to
/// scroll. Where the height is unbounded, inside a list, it is a plain
/// [Center], so the same view in a list is unchanged.
class ScrollWhenShort extends StatelessWidget {
  const ScrollWhenShort({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      if (!constraints.hasBoundedHeight) return Center(child: child);
      return SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: constraints.maxHeight),
          child: Center(child: child),
        ),
      );
    },
  );
}
