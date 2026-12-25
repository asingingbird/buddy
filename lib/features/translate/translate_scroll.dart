/// Scroll behaviour for the Translate screen's shared text and image card list.
library;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Scrolls [c] to the bottom and KEEPS it there while the last items settle.
///
/// A one-shot `animateTo(maxScrollExtent)` aims at the extent as it is known
/// when the animation starts. In the image list that is an estimate: a card
/// only learns its real height once its bytes decode, so the bottom keeps
/// moving for a few frames after the scroll arrives — which parked the view on
/// the last translated image instead of the empty card below it.
///
/// So the final position is re-asserted frame by frame until the bottom stops
/// moving (or a small budget runs out, so a still-loading list can't spin).
///
/// [moving] is told when this function's own scrolls start and stop, so the
/// owner can tell them from the user's: any other scroll that leaves the
/// bottom is the user's, and should end [keepFollowing]. Every caller needs
/// that rule: without it the loop below would pull a wheel or keyboard scroll
/// back to the bottom.
Future<void> settleAtBottom(
  ScrollController c, {
  required bool Function() keepFollowing,
  required ValueSetter<bool> moving,
}) async {
  if (!c.hasClients || !keepFollowing()) return;
  moving(true);
  try {
    await c.animateTo(
      c.position.maxScrollExtent,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  } finally {
    moving(false);
  }
  // jumpTo (not animateTo) clamps to the real edge respecting boundaries, which
  // also kills the BouncingScrollPhysics overshoot the animation can leave.
  //
  // Held for a short WINDOW rather than until the first quiet frame: an image
  // card reaches its real height only after its bytes load and decode, which
  // takes many frames and is not continuous — the extent sits still for a while
  // and then grows. Stopping at the first frame that didn't move therefore let
  // go far too early and left the view resting on the last translated image
  // instead of the empty card below it.
  //
  // The loop yields to the user immediately: once a touch starts driving the
  // list, continuing to force the offset would fight the finger. A scroll
  // that leaves the user's direction idle (the keyboard's Page Up, a
  // scrollbar track click) is not fought either: the loop waits it out, and
  // the owner ends [keepFollowing] if it leaves the bottom.
  final deadline = DateTime.now().add(const Duration(milliseconds: 1200));
  while (DateTime.now().isBefore(deadline)) {
    if (!c.hasClients || !keepFollowing()) return;
    final pos = c.position;
    if (pos.isScrollingNotifier.value) {
      if (pos.userScrollDirection != ScrollDirection.idle) {
        return; // the user took over
      }
    } else if (c.offset != pos.maxScrollExtent) {
      // Short of the end, or past it by less than the physics' tolerance,
      // which leaves it there: a list whose end was estimated a fraction of
      // a pixel long (Scribe's last gap, 4 px short of the others since
      // XC-72.2 A).
      moving(true);
      c.jumpTo(pos.maxScrollExtent);
      moving(false);
    }
    await SchedulerBinding.instance.endOfFrame;
  }
}

/// Bounded look-ahead so off-screen image cards can release decoded images.
double imageListCacheExtent(int entryCount) => 1200;
