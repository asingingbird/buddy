import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../../app/shell.dart';
import '../tokens.dart';

/// The height cap of an options dropdown that opens 8 px under [trigger] (an
/// options bar or the folded options button): the room from there down to
/// 8 px above the window's bottom bar (or its foot when there is none) or,
/// in a window under 600 px, above the app's bottom navigation bar on it,
/// and at least 120 px. Its rows scroll inside, so on a phone on its side it
/// opens under the bar instead of sliding up over it; a desktop window, where
/// it fits, is unchanged (owner, 2026-11-16, AGT-44.1 A, CHAT-39 and DRAW-31:
/// the Workshop's, Chat's and Draw's dropdowns). Under 600 px the page's
/// overlay ends at the navigation bar, so it stops 8 px above that bar
/// instead of sliding up over its trigger with its foot hidden under the bar
/// (CHAT-41 line 2).
///
/// Both are measured as they stand with no keyboard up: the bottom bar is the
/// window's, not the page's (the shell has already taken it out of the
/// page's padding), and the navigation bar is its own height over it, not the
/// overlay's bottom, which the keyboard raises while it is up. Tapping the
/// trigger usually closes the keyboard, and the cap is not measured again.
double optionsDropdownMaxHeight(BuildContext context, RenderBox trigger) {
  final top = trigger.localToGlobal(Offset(0, trigger.size.height)).dy + 8;
  final window = MediaQueryData.fromView(View.of(context));
  final navBar =
      context.getInheritedWidgetOfExactType<BottomNavBarScope>()?.height ?? 0;
  final foot = window.size.height - window.viewPadding.bottom - navBar;
  return math.max(120.0, foot - AppSpacing.sm - top);
}
