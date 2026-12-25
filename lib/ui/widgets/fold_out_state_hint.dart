import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';

/// The spoken hint of a fold-out header that is not an [ExpansionTile]:
/// Material's own Collapsed / Expanded (zh 已收起 / 已展开), the words an
/// ExpansionTile puts in its hint. Android hands a node's expanded state to a
/// screen reader only from Android 16, so without it TalkBack never says
/// whether the header is open (owner, 2026-11-13, SET-35.1). The getters'
/// names run the other way round from their words, as ExpansionTile uses
/// them: [MaterialLocalizations.expandedHint] reads "Collapsed" and
/// [MaterialLocalizations.collapsedHint] "Expanded".
String foldOutStateHint(BuildContext context, {required bool expanded}) {
  final localizations = MaterialLocalizations.of(context);
  return expanded ? localizations.collapsedHint : localizations.expandedHint;
}

/// Speaks a fold-out header's new state, [foldOutStateHint]'s word, when
/// [expanded] changes, so a tap is answered without moving the screen
/// reader's focus, the way an [ExpansionTile] answers it (owner, 2026-11-13,
/// SET-35.1):
///
/// * Android: a live-region node beside [child], over the same box, whose
///   label is the state word. TalkBack speaks the label when it changes, and
///   the node can't be focused itself, so on focus the header still says its
///   state once, from its hint.
/// * iOS: an announcement one second after the change, so VoiceOver doesn't
///   cut it off (flutter/flutter#122101).
/// * Everywhere else: an announcement at once.
///
/// Draws nothing and leaves [child]'s nodes as they are: the header keeps its
/// own button node, merged with its neighbours as before.
class FoldOutStateAnnouncer extends StatefulWidget {
  const FoldOutStateAnnouncer({
    super.key,
    required this.expanded,
    required this.child,
  });

  final bool expanded;
  final Widget child;

  @override
  State<FoldOutStateAnnouncer> createState() => _FoldOutStateAnnouncerState();
}

class _FoldOutStateAnnouncerState extends State<FoldOutStateAnnouncer> {
  Timer? _timer;

  @override
  void didUpdateWidget(FoldOutStateAnnouncer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded != widget.expanded) _announce();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _announce() {
    switch (defaultTargetPlatform) {
      // The live region in [build] says it.
      case TargetPlatform.android:
        return;
      case TargetPlatform.iOS:
        final words = foldOutStateHint(context, expanded: widget.expanded);
        _timer?.cancel();
        _timer = Timer(const Duration(seconds: 1), () {
          _timer = null;
          _send(words);
        });
      case TargetPlatform.fuchsia ||
          TargetPlatform.linux ||
          TargetPlatform.macOS ||
          TargetPlatform.windows:
        _send(foldOutStateHint(context, expanded: widget.expanded));
    }
  }

  void _send(String words) {
    SemanticsService.sendAnnouncement(
      View.of(context),
      words,
      WidgetsLocalizations.of(context).textDirection,
    ).catchError((Object exception, StackTrace stack) {
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: exception,
          stack: stack,
          library: 'buddy',
          context: ErrorDescription('while announcing a fold-out state'),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android) return widget.child;
    // The live region is a sibling, not a parent: wrapping the header would
    // make its fragment a node of its own and change how its neighbours
    // merge (Web access's endpoint switch would join the engine card).
    return Stack(
      fit: StackFit.passthrough,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: Semantics(
            container: true,
            label: foldOutStateHint(context, expanded: widget.expanded),
            liveRegion: true,
            accessibilityFocusBlockType: AccessibilityFocusBlockType.blockNode,
            child: const SizedBox.expand(),
          ),
        ),
        widget.child,
      ],
    );
  }
}
