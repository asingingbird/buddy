import 'package:flutter/widgets.dart';

import '../on_screen_keyboard.dart';
import '../tokens.dart';

/// The header fold of a conversation screen (Chat, Draw, the Workshop)
/// while an on-screen keyboard is up for one of its fields in a
/// window too short for the header, such as a phone on its side: the
/// header's rows below the toolbar fold first, and the toolbar too where the
/// page still can't show the message box's field whole (coordinator,
/// 2026-11-10, CHK-13.3); where even that isn't enough, the gap under the box
/// folds last ([foldsFootGap]). All return when the keyboard closes; a
/// hardware keyboard's IME bar folds nothing (AGT-30).
///
/// What it decides from is measured as last laid out, with the header and
/// the gap in place, so a fold never undoes itself: the footer (the gap,
/// notes and message box below the conversation, or at the foot of its one
/// page) and how far the box's field reaches above the footer's foot.
class KeyboardFold {
  KeyboardFold({required this.input, required this.onChanged}) {
    scope.addListener(onChanged);
  }

  /// The message box's field.
  final FocusNode input;

  /// Called when the fold may change: the focus moved, or the footer was
  /// laid out at another height; the screen builds again.
  final VoidCallback onChanged;

  /// Has the focus while a field of the conversation (the message box or
  /// Search) has it: put it on a `Focus` around the screen's body.
  final scope = FocusNode(canRequestFocus: false, skipTraversal: true);

  /// Keys the footer, so that it keeps its state (focus, an open + panel, a
  /// recording) as a short window moves it into the conversation's page.
  final footerKey = GlobalKey();

  void dispose() {
    scope.removeListener(onChanged);
    scope.dispose();
  }

  /// [child] as the footer: keyed, and deciding again once a box that grows
  /// or shrinks while a field has the focus is laid out.
  Widget footer(Widget child) => KeyedSubtree(
    key: footerKey,
    child: NotificationListener<SizeChangedLayoutNotification>(
      onNotification: (_) {
        if (scope.hasFocus) {
          WidgetsBinding.instance.addPostFrameCallback((_) => onChanged());
        }
        return true;
      },
      child: SizeChangedLayoutNotifier(child: child),
    ),
  );

  /// Whether an on-screen keyboard is up for a field of the conversation.
  bool keyboardUp(BuildContext context) =>
      scope.hasFocus && onScreenKeyboardUp(context);

  /// The gap the composers keep under the message box (Chat's, Draw's and
  /// the Workshop's), above the bottom system bar or the keyboard.
  static const footGap = AppSpacing.md;

  /// Whether the frame last laid out had the last stage folded (the box's
  /// [footGap], and its hint on one line), and how far the field reached
  /// with them in place, measured just before they folded. The measures
  /// below count what they took as still there, so folding them never
  /// undoes itself.
  bool _footGapLaidOut = false;
  double _reachInPlace = 0;

  /// The footer as last laid out, and the field's reach in it.
  (RenderBox footer, double reach)? _laidOut() {
    final footer = footerKey.currentContext?.findRenderObject();
    final field = input.context?.findRenderObject();
    if (footer is! RenderBox || field is! RenderBox) return null;
    if (!footer.hasSize || !field.hasSize) return null;
    final foot = footer.localToGlobal(Offset(0, footer.size.height)).dy;
    return (footer, foot - field.localToGlobal(Offset.zero).dy);
  }

  /// What the folded last stage takes from the footer's height and the
  /// field's reach, given the [reach] laid out: at least [footGap], and the
  /// hint's lines as long as the text is shorter than they were.
  double _folded(double reach) => _footGapLaidOut
      ? (_reachInPlace - reach).clamp(footGap, double.infinity)
      : 0;

  /// The footer's height as last laid out, with the last stage in place;
  /// null before its first layout.
  double? footerHeight() {
    final laidOut = _laidOut();
    if (laidOut != null) {
      final (footer, reach) = laidOut;
      return footer.size.height + _folded(reach);
    }
    final box = footerKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize ? box.size.height : null;
  }

  /// How far the message box's field reaches above the footer's foot (its
  /// top to the foot: the field and what is below it), as last laid out,
  /// with the last stage in place.
  double? fieldReach() {
    final laidOut = _laidOut();
    if (laidOut == null) return null;
    final (_, reach) = laidOut;
    return reach + _folded(reach);
  }

  /// Whether the header's rows below the toolbar fold: the keyboard is up
  /// and a [page] (the room between the window's top inset and the
  /// keyboard) under the [header] at its full height is shorter than the
  /// footer, [room] (three lines of the conversation) and the list's padding.
  bool foldsRows(
    BuildContext context, {
    required double page,
    required double header,
    required double room,
  }) {
    final footer = keyboardUp(context) ? footerHeight() : null;
    return footer != null && page - header < footer + room + 2 * AppSpacing.md;
  }

  /// Whether the header's rows below the toolbar fold for the setup of a
  /// conversation not started yet and without a model, keyboard or not: the
  /// [page] under the [header] at its full height leaves the strip above the
  /// footer shorter than the [setup] button (its Providers & models, the one
  /// way on), as on a 568×320 phone on its side; what folds is of no use
  /// until a model is added, and the screen keeps its one page while it is
  /// folded ([EmptyConversationPage.onePage]), so the button shows whole at
  /// the page's foot (owner, 2026-11-12, REG-247.22). Measured as last laid
  /// out; once this frame is laid out it decides again with what it laid
  /// out, so a first frame or a footer or button that changed its height is
  /// followed by the answer they give.
  bool foldsRowsForSetup({
    required double page,
    required double header,
    required GlobalKey setup,
  }) {
    bool folds() {
      final footer = footerHeight();
      final button = setup.currentContext?.findRenderObject();
      if (footer == null || button is! RenderBox || !button.hasSize) {
        return false;
      }
      return page - header - footer < button.size.height;
    }

    final folded = folds();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (folds() != folded) onChanged();
    });
    return folded;
  }

  /// Whether the toolbar folds too: the keyboard is up, the rows have
  /// folded ([rowsFolded]; a screen whose rows always fold with the keyboard
  /// passes whether they have), and the [page] under the [header] that is
  /// left still can't show the box's field whole.
  bool foldsToolbar(
    BuildContext context, {
    required double page,
    required double header,
    required bool rowsFolded,
  }) {
    if (!rowsFolded || !keyboardUp(context)) return false;
    final reach = fieldReach();
    return reach != null && page - header < reach;
  }

  /// Whether the box's [footGap] folds too: only while the toolbar has
  /// folded for the keyboard ([toolbarFolded], [foldsToolbar]'s answer) and
  /// the [page] it left still can't show the box's field whole, as at
  /// 568×320 with OS text ×2 and Text size 20 (coordinator, 2026-11-11).
  bool foldsFootGap(
    BuildContext context, {
    required double page,
    required bool toolbarFolded,
  }) {
    final reach = toolbarFolded && keyboardUp(context) ? fieldReach() : null;
    final folded = reach != null && page < reach;
    // Measured in place the frame before it folds.
    if (folded && !_footGapLaidOut) _reachInPlace = reach;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _footGapLaidOut = folded,
    );
    return folded;
  }
}
