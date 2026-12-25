import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

/// Shared shell for the add/edit provider + model dialogs used by BOTH the LLM
/// Providers screen and the cloud-speech section of Voice & Speech settings.
///
/// It owns only the CHROME — title, one canonical width, a scrollable body and
/// the Cancel/submit actions — so the two screens can't drift apart visually.
/// The body [children] are deliberately caller-supplied: screen-specific content
/// (the speech Speakers block vs the LLM capability checkboxes) is NOT shared.
///
/// Every label is REQUIRED. A default `'Save'`/`'Cancel'` would render English
/// on a Chinese screen at any call site that forgot to pass one, and neither the
/// analyzer nor a widget test can see that — a missing required argument is a
/// compile error instead.
class FormDialog extends StatefulWidget {
  final String title;
  final List<Widget> children;
  final VoidCallback onSubmit;
  final String submitLabel;
  final String cancelLabel;
  final double width;
  final List<Widget>? extraActions;
  final bool submitEnabled;

  /// The submit button's minimum width, for a button in the form that must
  /// match it, like the tags dialog's Add above Save.
  final double? submitMinWidth;

  /// A submitted save is still running. Until it settles neither action works
  /// and Back and the barrier can't close the form, so the save's completion
  /// closes only this form, never the route below it.
  final bool busy;

  /// The body's least width, for a row that mustn't wrap there, such as
  /// Manage tags' six colours: where the dialog's side insets leave the body
  /// narrower, they narrow just as far as it needs, and only when no less
  /// than [narrowestInset] is enough; otherwise they stay (owner,
  /// 2026-11-21). Null keeps the insets.
  final double? minBodyWidth;

  /// The least side inset [minBodyWidth] narrows to: the page's margin.
  static const double narrowestInset = AppSpacing.md;

  const FormDialog({
    super.key,
    required this.title,
    required this.children,
    required this.onSubmit,
    required this.submitLabel,
    required this.cancelLabel,
    this.width = 420.0,
    this.extraActions,
    this.submitEnabled = true,
    this.submitMinWidth,
    this.busy = false,
    this.minBodyWidth,
  });

  @override
  State<FormDialog> createState() => _FormDialogState();
}

class _FormDialogState extends State<FormDialog> {
  // Own the controller so the Scrollbar and the ScrollView are attached to the
  // same position — otherwise the thumb can't be drawn in its own gutter.
  final _scrollCtl = ScrollController();

  /// Width reserved on the right for the scrollbar thumb, so it never paints on
  /// top of the form fields. Scaled with the dialog's padding, as below.
  static const _scrollGutter = 12.0;

  /// The body's padding above and below, inside the dialog: [AlertDialog]
  /// keeps these whole under a title, at any text size.
  static const _bodyTop = 16.0;
  static const _bodyBottom = 24.0;

  /// [Dialog]'s own inset and how it follows the keyboard (Flutter's
  /// defaults, the inset private), which [build] follows.
  static const _dialogInset = EdgeInsets.symmetric(
    horizontal: 40,
    vertical: 24,
  );
  static const _keyboardDuration = Duration(milliseconds: 100);

  /// Keys the dialog, so that it keeps its state (the fields, their focus)
  /// as a room too short for it moves it into a scroll view and back.
  final _dialogKey = GlobalKey();

  /// Keys the body, to find the dialog's column around it.
  final _bodyKey = GlobalKey();

  /// The height of the dialog's title and actions, the rows that don't
  /// scroll with the body, as last laid out; null until then.
  double? _chrome;

  /// The room the field being typed in needs in the body, as last laid
  /// out: the body's paddings (its inset above the first field, where that
  /// field's floating label sits, included) and the field's whole box, so
  /// that the body's view can show it whole; 0 while no text field of this
  /// dialog has the focus.
  var _fieldRoom = 0.0;

  /// The field [_fieldRoom] was measured from.
  RenderBox? _field;

  /// Measures [_chrome] from the rows of [AlertDialog]'s column beside the
  /// body, and [_fieldRoom] from the field being typed in, and builds again
  /// when either changed.
  void _measure() {
    if (!mounted) return;
    final column = _bodyKey.currentContext
        ?.findAncestorRenderObjectOfType<RenderFlex>();
    if (column == null || !column.hasSize) return;
    var chrome = 0.0;
    for (
      var row = column.firstChild;
      row != null;
      row = column.childAfter(row)
    ) {
      final flex = (row.parentData! as FlexParentData).flex ?? 0;
      if (flex == 0) chrome += row.size.height;
    }
    final field = _focusedField()?.$2;
    final fieldRoom = field == null || !field.hasSize
        ? 0.0
        : _bodyTop + _bodyBottom + AppSpacing.sm + field.size.height;
    // Another field focused while the dialog scrolls whole shows whole too.
    if (_whole && field != _field) _revealFocus();
    _field = field;
    if (chrome != _chrome || fieldRoom != _fieldRoom) {
      setState(() {
        _chrome = chrome;
        _fieldRoom = fieldRoom;
      });
    }
  }

  /// Measures again after the next frame: the focus moved, or the body was
  /// laid out at another height (a field grew, or an error line came).
  void _measureLater() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    WidgetsBinding.instance.scheduleFrame();
  }

  /// The focus, when a text field of this dialog has it, and that field's
  /// whole box (its label, border, and any line under it).
  (RenderBox, RenderBox)? _focusedField() {
    final focus = FocusManager.instance.primaryFocus?.context;
    if (focus == null ||
        focus.findAncestorStateOfType<_FormDialogState>() != this) {
      return null;
    }
    RenderObject? field;
    focus.visitAncestorElements((element) {
      if (element.widget is EditableText) field = element.renderObject;
      if (element.widget is TextField) {
        field = element.renderObject;
        return false;
      }
      return element.widget is! FormDialog;
    });
    final box = focus.findRenderObject();
    if (field is! RenderBox || box is! RenderBox) return null;
    return (box, field! as RenderBox);
  }

  /// Whether the dialog scrolls whole, and the keyboard's height, as last
  /// built.
  var _whole = false;
  var _keyboard = 0.0;

  /// Runs out once the dialog's own padding has followed the keyboard
  /// coming up, or the dialog's starting or stopping to scroll whole (it
  /// pads by the keyboard only when it doesn't).
  Timer? _settling;

  /// Shows the field being typed in once the dialog's padding has settled:
  /// above the keyboard where it scrolls whole, and in the body's view
  /// otherwise, which the rising keyboard or the end of the whole-scroll
  /// may have left without it (owner, 2026-11-19, SET-46.3 A).
  void _revealWhenSettled() {
    _settling?.cancel();
    _settling = Timer(_keyboardDuration, () {
      if (!mounted) return;
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _whole ? _revealFocus() : _revealInBody(),
      );
      WidgetsBinding.instance.scheduleFrame();
    });
  }

  /// Scrolls the body to show the field being typed in whole, with the 8 px
  /// above it where its floating label sits, when it isn't: a field already
  /// shown so stays where it is (SET-46 line 4, as [_revealFocus] does).
  void _revealInBody() {
    if (!mounted) return;
    final field = _focusedField()?.$2;
    if (field == null || !field.hasSize) return;
    field.showOnScreen(
      rect: const EdgeInsets.only(
        top: AppSpacing.sm,
      ).inflateRect(Offset.zero & field.size),
    );
  }

  /// Brings the field being typed in above the keyboard, with the margin
  /// a field keeps when the keyboard comes up, once the dialog scrolls
  /// whole: it may come to that after the keyboard stopped. Again as the
  /// keyboard rises while it scrolls whole, as a field does for its text
  /// line.
  void _revealFocus() {
    if (!mounted) return;
    final (box, field) = _focusedField() ?? (null, null);
    if (box == null || !box.hasSize) return;
    var rect = const EdgeInsets.all(20).inflateRect(Offset.zero & box.size);
    // The field whole, with its floating label above it (SET-46.3 A).
    if (field != null && field != box && field.hasSize) {
      rect = rect.expandToInclude(
        MatrixUtils.transformRect(
          field.getTransformTo(box),
          const EdgeInsets.only(
            top: AppSpacing.sm,
          ).inflateRect(Offset.zero & field.size),
        ),
      );
    }
    box.showOnScreen(rect: rect);
  }

  /// The share of its padding [AlertDialog] keeps under large system text:
  /// 1 up to ×1, down to a third at ×2 (Flutter's `_scalePadding`, private).
  /// It applies it to the title's and body's sides but not to the actions',
  /// so the gutter and the actions take it here too: at ×2 the title, the
  /// fields and Save all end 8 px in, and the tags dialog's Add lines up
  /// above Save (XC-50.7). So does the body's start padding, which is inside
  /// the body rather than the dialog's (REG-247.11).
  static double _paddingScale(BuildContext context) {
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return 1 - (scale.clamp(1.0, 2.0) - 1) * 2 / 3;
  }

  /// The dialog's inset: the theme's, or Flutter's default, with its sides
  /// narrowed to give the body [FormDialog.minBodyWidth] where that's needed
  /// and enough.
  EdgeInsets _inset(BuildContext context, double paddingScale) {
    final base = (DialogTheme.of(context).insetPadding ?? _dialogInset).resolve(
      Directionality.of(context),
    );
    final need = widget.minBodyWidth;
    if (need == null || need > widget.width) return base;
    // Beside the body: the dialog's end padding (24, less the gutter it
    // gives way to), the gutter and the start padding, all scaled as above.
    final beside = 24 * 2 * paddingScale;
    final side = ((MediaQuery.sizeOf(context).width - beside - need) / 2)
        .floorToDouble();
    if (side >= base.left && side >= base.right) return base;
    if (side < FormDialog.narrowestInset) return base;
    return EdgeInsets.fromLTRB(side, base.top, side, base.bottom);
  }

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_measureLater);
  }

  @override
  void dispose() {
    _settling?.cancel();
    FocusManager.instance.removeListener(_measureLater);
    _scrollCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final paddingScale = _paddingScale(context);
    final gutter = _scrollGutter * paddingScale;
    final ltr = Directionality.of(context) == TextDirection.ltr;
    // The start padding is inside the body, scaled as the dialog would scale
    // it, so a control drawn flush with the fields keeps the part of its
    // target that overhangs into it, like the colour row's first circle
    // (TagColorRow; owner, 2026-11-11, REG-247.11, recommended option).
    final start = 24 * paddingScale;
    final inset = _inset(context, paddingScale);
    final dialog = KeyedSubtree(
      key: _dialogKey,
      child: AlertDialog(
        insetPadding: inset,
        title: Text(widget.title),
        // The scrollbar gutter takes the right padding's place, so the
        // content's right edge lines up with the action buttons' right edge.
        // The dialog scales these sides itself. In right-to-left the start
        // padding, inside the body, covers the gutter.
        contentPadding: ltr
            ? const EdgeInsets.fromLTRB(
                0,
                _bodyTop,
                24 - _scrollGutter,
                _bodyBottom,
              )
            : const EdgeInsets.fromLTRB(24, _bodyTop, 0, _bodyBottom),
        actionsPadding: EdgeInsets.fromLTRB(
          24 * paddingScale,
          0,
          24 * paddingScale,
          24,
        ),
        content: Scrollbar(
          key: _bodyKey,
          controller: _scrollCtl,
          child: SingleChildScrollView(
            controller: _scrollCtl,
            // Inset the content so the scrollbar has a dedicated gutter
            // instead of overlapping the fields, and so the first outlined
            // field's floating label, which sits on its top border, is not
            // clipped by the view.
            padding: EdgeInsets.only(
              top: AppSpacing.sm,
              right: ltr ? gutter : 0,
            ),
            child: NotificationListener<SizeChangedLayoutNotification>(
              onNotification: (_) {
                _measureLater();
                return true;
              },
              child: SizeChangedLayoutNotifier(
                child: SizedBox(
                  width: widget.width + start,
                  child: Padding(
                    padding: EdgeInsetsDirectional.only(start: start),
                    child: _BodyColumn(
                      overhang: start,
                      children: widget.children,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        actions: [
          ...?widget.extraActions,
          // Cancel closes with no result, as Back and the barrier do, so it
          // closes a dialog of any result type: popping `false` into a
          // `showDialog<String>` threw in the pop and left the dialog open
          // (owner, 2026-11-16, request 29).
          TextButton(
            onPressed: widget.busy ? null : () => Navigator.pop(context),
            child: Text(widget.cancelLabel),
          ),
          FilledButton(
            onPressed: widget.submitEnabled && !widget.busy
                ? widget.onSubmit
                : null,
            style: widget.submitMinWidth == null
                ? null
                : FilledButton.styleFrom(
                    minimumSize: Size(widget.submitMinWidth!, 40),
                  ),
            child: Text(widget.submitLabel),
          ),
        ],
      ),
    );
    // The dialog's inset and the keyboard's room, as [Dialog] pads itself
    // by them (the same tween, time and curve), so the room left for the
    // dialog is known in every frame: where it is too short for the title
    // and the actions, such as a phone on its side with the keyboard up,
    // the whole dialog scrolls, its title and actions with the body
    // (SET-46). Elsewhere it is as it was, only its body scrolling.
    final settled = MediaQuery.viewInsetsOf(context) + inset;
    return PopScope(
      canPop: !widget.busy,
      child: TweenAnimationBuilder<EdgeInsetsGeometry>(
        tween: EdgeInsetsGeometryTween(end: settled),
        duration: _keyboardDuration,
        curve: Curves.decelerate,
        builder: (context, inset, child) => LayoutBuilder(
          builder: (context, room) {
            WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
            final chrome = _chrome;
            // Too short for the title and actions as the dialog is padded
            // now, or for them and the whole field being typed in as it is
            // padded once settled, if that is more room: a keyboard going
            // down in one step frees its room at once (owner, 2026-11-19,
            // SET-46.3 A).
            final now = inset.vertical;
            final whole =
                chrome != null &&
                (chrome > room.maxHeight - now ||
                    chrome + _fieldRoom >
                        room.maxHeight - math.min(now, settled.vertical));
            final keyboard = MediaQuery.viewInsetsOf(context).bottom;
            if ((whole && !_whole) || (whole && keyboard > _keyboard)) {
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _revealFocus(),
              );
            }
            // Not as the keyboard goes down: a view scrolled away from the
            // field stays where it was.
            if (whole != _whole || keyboard > _keyboard) {
              _revealWhenSettled();
            }
            _whole = whole;
            _keyboard = keyboard;
            if (!whole) return child!;
            // The room above the keyboard scrolls, and the dialog in it is
            // laid out whole, its inset at the top and bottom.
            return Padding(
              padding: EdgeInsets.only(
                bottom: MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: SingleChildScrollView(
                primary: false,
                // Taps beside the dialog still reach the barrier.
                hitTestBehavior: HitTestBehavior.deferToChild,
                child: MediaQuery.removeViewInsets(
                  context: context,
                  removeLeft: true,
                  removeTop: true,
                  removeRight: true,
                  removeBottom: true,
                  child: child!,
                ),
              ),
            );
          },
        ),
        child: dialog,
      ),
    );
  }
}

/// The body's [Column], which also takes taps in the [overhang] before its
/// start edge: the dialog's start padding, where the outer part of a target
/// drawn flush with the fields lies (REG-247.11). A plain Column would drop
/// them, as a hit outside a box never reaches its children.
class _BodyColumn extends Column {
  const _BodyColumn({required this.overhang, required super.children})
    : super(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
      );

  final double overhang;

  @override
  RenderFlex createRenderObject(BuildContext context) => _RenderBodyColumn(
    overhang: overhang,
    mainAxisSize: mainAxisSize,
    crossAxisAlignment: crossAxisAlignment,
    textDirection: getEffectiveTextDirection(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderBodyColumn renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    renderObject.overhang = overhang;
  }
}

class _RenderBodyColumn extends RenderFlex {
  _RenderBodyColumn({
    required this.overhang,
    super.mainAxisSize,
    super.crossAxisAlignment,
    super.textDirection,
  }) : super(direction: Axis.vertical);

  /// Read only by [hitTest], so changing it needs no layout or paint.
  double overhang;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final ltr = textDirection != TextDirection.rtl;
    final area = Rect.fromLTWH(
      ltr ? -overhang : 0,
      0,
      size.width + overhang,
      size.height,
    );
    if (!area.contains(position)) return false;
    if (hitTestChildren(result, position: position) || hitTestSelf(position)) {
      result.add(BoxHitTestEntry(this, position));
      return true;
    }
    return false;
  }
}
