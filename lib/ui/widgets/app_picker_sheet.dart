import 'dart:math';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/shell.dart';
import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../on_screen_keyboard.dart';
import '../tokens.dart';

/// Raises [builder]'s content as an app picker — the one way every bottom
/// sheet in the app opens: a drag handle, [AppPickerSheet.standardWidth]
/// wide, 61.8% of the window (or sized to short content with [fitContent]),
/// and clear of the bottom nav bar when one is on screen. A sheet that shows
/// one long thing, such as a code panel, may ask for more with [width], and
/// with [topEdge] reach up to a point on screen instead of a share of it.
///
/// The nav bar is measured from [context], the CALLER's: the sheet builds
/// under the Navigator, above the scope that marks the bar. The status bar
/// is measured from the screen itself, as no MediaQuery near either has it:
/// a Scaffold with an app bar takes it out of its body's MediaQuery, and the
/// sheet's own has it removed too. Sheets that measured inside their builder
/// always got 0, and sheets that left out `isScrollControlled` were capped
/// near half the window by the framework; opening through here makes
/// neither possible.
Future<T?> showAppPickerSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool fitContent = false,
  double width = AppPickerSheet.standardWidth,
  double heightFraction = AppPickerSheet.standardHeightFraction,
  double? topEdge,
}) {
  final navBar = bottomNavBarHeightOf(context);
  final topInset = MediaQueryData.fromView(View.of(context)).padding.top;
  // The sheet rises in its Navigator: [topEdge] is passed on as a distance
  // from the Navigator's top, and the sheet keeps clear of as much of the
  // status bar as reaches into the Navigator.
  final navigator = Navigator.of(context).context.findRenderObject();
  final navigatorTop = navigator is RenderBox && navigator.hasSize
      ? navigator.localToGlobal(Offset.zero).dy
      : 0.0;
  // The sheet rises in the area beside a side system bar or cutout, centred
  // on it, so its content is as far inside on both sides (XC-53). The
  // route's SafeArea that keeps it there also takes the top inset the
  // Navigator's MediaQuery still has, so that much is taken off the sheet's
  // own and its height doesn't change.
  final navigatorTopPad = MediaQuery.paddingOf(
    Navigator.of(context).context,
  ).top;
  final edge = topEdge == null
      ? null
      : topEdge - navigatorTop - navigatorTopPad;
  return showModalBottomSheet<T>(
    context: context,
    // The sheet draws its drag handle itself, so it can fold it (see
    // [AppPickerSheet.keyboardFoldOf]).
    showDragHandle: false,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: BoxConstraints(maxWidth: width),
    builder: (context) => _HandleFrame(
      topInset: topInset,
      child: AppPickerSheet(
        navBarHeight: navBar,
        topInset: (topInset - navigatorTop - navigatorTopPad).clamp(
          0.0,
          topInset,
        ),
        fitContent: fitContent,
        width: width,
        heightFraction: heightFraction,
        topEdge: edge,
        child: builder(context),
      ),
    ),
  );
}

/// The sheet's drag handle above [child], folded while an on-screen
/// keyboard leaves the sheet below [AppPickerSheet.defaultMinHeight] (see
/// [AppPickerSheet.keyboardFoldOf]).
class _HandleFrame extends StatelessWidget {
  const _HandleFrame({required this.topInset, required this.child});

  final double topInset;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // The keyboard is measured from the View, as [onScreenKeyboardUp]
    // measures it. A sheet opened under the shell (Chat's, Draw's or
    // Translate's picker) builds in a Navigator the shell's body has lifted
    // above the keyboard, with the inset taken out of its MediaQuery, so a
    // room worked out from that MediaQuery never folded the handle there and
    // rose under the status bar (buddy_e5, 2026-11-11). The LayoutBuilder
    // rebuilds as that Navigator shrinks for the keyboard; the MediaQuery
    // read does on a pushed route.
    MediaQuery.viewInsetsOf(context);
    return LayoutBuilder(
      builder: (context, _) {
        final window = MediaQueryData.fromView(View.of(context));
        final keyboard = window.viewInsets.bottom;
        final room =
            window.size.height - keyboard - topInset - kMinInteractiveDimension;
        final folded =
            onScreenKeyboardUp(context) &&
            room < AppPickerSheet.defaultMinHeight;
        return _KeyboardFold(
          folded: folded,
          keyboard: keyboard,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!folded) const _DragHandle(),
              Flexible(child: child),
            ],
          ),
        );
      },
    );
  }
}

/// Standard app bottom-picker geometry. Open it with [showAppPickerSheet].
///
/// Every picker raised from the bottom is sized as 61.8% of the app height,
/// minus the app's bottom nav bar (present only in the compact/narrow layout)
/// and minus the keyboard when shown — so it clears the nav bar and reads
/// consistently across window sizes and devices. A short, fixed set of options
/// (a few languages, two engines) uses [fitContent] instead, so it does not
/// open over a tall empty gap.
///
/// The gap under the drag handle is [handleGap], applied by [AppPickerHeader]
/// so every picker's title reads the same. Left to each sheet it drifted: the
/// model picker used 8px and the currency picker none, and the two looked
/// visibly different.
///
/// It is applied by the header rather than here, because this widget's height
/// is the 61.8% figure exactly --- taking the gap out of it would shorten every
/// list, and adding it on top would make the sheet taller than documented.
class AppPickerSheet extends StatelessWidget {
  const AppPickerSheet({
    super.key,
    required this.child,
    this.width = standardWidth,
    this.minHeight = defaultMinHeight,
    this.fitContent = false,
    this.navBarHeight,
    this.heightFraction = standardHeightFraction,
    this.topInset = 0,
    this.topEdge,
  });

  static const double standardHeightFraction = 0.618;
  static const double standardWidth = 520;

  /// The least height a sheet is raised to where the window has it.
  static const double defaultMinHeight = 200;

  /// Top padding for a picker's first row, under the drag handle.
  ///
  /// The handle is drawn centred in a 48px tap target, so it already carries
  /// ~22px of space below the visible bar; this is what sits on top of that.
  /// Small on purpose --- the handle is a grip, not a header.
  static const double handleGap = 4;

  /// How a header row must align its children when the title shares the row
  /// with a button.
  ///
  /// [handleGap] alone does not make such a header match a bare one. A button
  /// carries a 48px tap target, and a Row centres the 24px title against it,
  /// so the words start 12px below where the padding put them --- which is
  /// why the model picker's title still sat lower than the currency picker's
  /// after both adopted the constant.
  ///
  /// Aligning to the top removes that, measured at 4px for both shapes, and
  /// leaves the tap target alone: shrinking the button to fit the text would
  /// buy the same 8px by making it harder to hit.
  static const CrossAxisAlignment headerRowAlignment = CrossAxisAlignment.start;

  /// A header action (back, add, edit …) as a 48px control whose glyph sits
  /// on the title's centre line and whose bounds stay inside the header row.
  ///
  /// The title is top-aligned, so the glyph is shifted inside the button to
  /// the measured title centre. A plain [IconButton] centres its glyph in its
  /// 48px box instead, which puts it lower than the title beside it. The
  /// button itself never overflows its parent: its full hit target, hover,
  /// splash and tooltip remain reachable.
  static Widget headerActionButton({
    required BuildContext context,
    required TextStyle? titleStyle,
    required Widget icon,
    required VoidCallback onPressed,
    String? tooltip,
  }) => _HeaderIconButton(
    glyphTop: headerButtonTopFor(context, titleStyle),
    icon: icon,
    tooltip: tooltip,
    onPressed: onPressed,
  );

  static double headerButtonTopFor(
    BuildContext context,
    TextStyle? titleStyle,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: 'M', style: titleStyle),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    return painter.height / 2 - 12;
  }

  final Widget child;
  final double width;
  final double minHeight;

  /// When true, the sheet sizes to its child (up to the 61.8% cap) instead of
  /// always filling that fraction — avoids a tall empty gap under short content
  /// like a small voice list.
  final bool fitContent;

  /// Height of the shell's bottom nav bar as measured in the CALLER's context
  /// (use [bottomNavBarHeightOf]). Null/0 when no bar is on screen — which is the
  /// case for every settings sub-screen, since those are pushed over the shell.
  final double? navBarHeight;

  /// Share of the app height the sheet takes; [standardHeightFraction] for
  /// every picker.
  final double heightFraction;

  /// How far the status bar reaches down into the sheet's Navigator, as
  /// measured from the screen by [showAppPickerSheet], less what the
  /// route's SafeArea already keeps the sheet below. A tall sheet and its
  /// drag handle stay below it.
  final double topInset;

  /// How far below the top of the Navigator the sheet opens on its top edge,
  /// drag handle included, stays when it reaches up to a point rather than
  /// taking [heightFraction] of the window: the code panel stops just under
  /// the top bar, wherever that bar ends. It holds while the keyboard comes
  /// and goes.
  final double? topEdge;

  /// Whether an on-screen keyboard leaves the sheet below [defaultMinHeight]
  /// under its drag handle: a phone on its side. The handle then folds,
  /// giving its 48 px to the content, and the content may fold what heads
  /// it too (the model picker's title and group chips), so what is typed
  /// into its field and what it finds show above the keyboard, as a
  /// conversation screen's header folds (coordinator, 2026-11-11;
  /// XC-41 line 21). All return when the keyboard closes; a hardware
  /// keyboard folds nothing. Only for a sheet opened with
  /// [showAppPickerSheet], which draws the handle.
  static bool keyboardFoldOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_KeyboardFold>()?.folded ??
      false;

  /// A picker's search field's padding (the field is the app's `SearchBox`,
  /// compact while [folded], see [keyboardFoldOf]): 16 px in at the sides, in line with
  /// the rows, [above] over it (the header keeps its own 8 under the title)
  /// and [below] under it, 16 px to the first row or line of the list (the
  /// layer rule, DESIGN.md §4); none above or below while a keyboard folds
  /// the sheet, the results then right under it (XC-41 line 21).
  static EdgeInsets searchPadding({
    required bool folded,
    double above = 0,
    double below = AppSpacing.md,
  }) => EdgeInsets.fromLTRB(
    AppSpacing.md,
    folded ? 0 : above,
    AppSpacing.md,
    folded ? 0 : below,
  );

  /// How far a chip's 48 px touch area reaches past its outline above and
  /// below, for a row of chips placed by their outlines (the layer rule's
  /// gaps, DESIGN.md §4). A chip [padding] above and below its label is
  /// 32 px tall, or its label's line and that padding where larger text
  /// makes that taller, inside its 1 px outline; Material pads its touch
  /// area to 48 px, so none is left once the outline is that tall.
  static double chipSlack(BuildContext context, {required double padding}) {
    final style =
        ChipTheme.of(context).labelStyle ??
        Theme.of(context).textTheme.labelLarge;
    final painter = TextPainter(
      text: TextSpan(text: 'M', style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final outline =
        max(_chipHeight, painter.height + 2 * padding) + 2 * _chipOutline;
    painter.dispose();
    return max(0, (kMinInteractiveDimension - outline) / 2);
  }

  /// A Material chip's least height inside its outline.
  static const double _chipHeight = 32;

  /// A Material chip's outline, which its ink pads the chip by.
  static const double _chipOutline = 1;

  /// What [alone] builds, filling what the slivers before it leave while that
  /// is at least [room]; in less, the slivers [inScroll] builds, so what is
  /// above scrolls away with them as one page rather than overflow
  /// (XC-41.18; the currency and skill pickers too, XC-50.9).
  static Widget fillOrScroll(
    double room,
    Widget Function() alone,
    Widget Function() inScroll,
  ) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final left =
          constraints.viewportMainAxisExtent -
          constraints.precedingScrollExtent;
      return left >= room
          ? SliverToBoxAdapter(
              child: SizedBox(height: left, child: alone()),
            )
          : inScroll();
    },
  );

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    // The keyboard as the sheet's own MediaQuery has it: what it still has
    // to rise above. Under the shell it reads 0, the shell having lifted the
    // sheet's Navigator above the keyboard already.
    final keyboard = media.viewInsets.bottom;
    // 61.8% of the screen, less the bottom nav bar ONLY when one is actually on
    // screen. Settings sub-screens are pushed over the shell and have no bar, so
    // assuming it was always there made every sheet there shorter than asked for
    // (52.8% instead of 61.8% on a 844pt phone). An on-screen keyboard covers
    // the bar, so it doesn't count then either; a hardware keyboard's IME
    // strip, measured as the handle's fold measures it, changes nothing, so
    // the sheet keeps its height when its field takes the focus (owner,
    // 2026-11-11, REG-247.23; AGT-30).
    //
    // A modal sheet builds under the Navigator, ABOVE the scope that marks the
    // bar, so this context cannot see it — callers pass the height they measured
    // in their own context via [navBarHeight]. The handle's frame measures the
    // keyboard over the window, so this rebuilds with it under the shell too.
    context.dependOnInheritedWidgetOfExactType<_KeyboardFold>();
    final navBar = onScreenKeyboardUp(context) ? 0.0 : (navBarHeight ?? 0);
    // The handle (drawn above this widget) is folded or not; the room it
    // would take goes to the content when it is folded.
    final handle = keyboardFoldOf(context) ? 0.0 : kMinInteractiveDimension;
    return LayoutBuilder(
      builder: (context, constraints) {
        // Room for the sheet itself, measured, not worked out from the
        // window: the sheet's Navigator ends at the shell's bottom bar on a
        // narrow screen, at the keyboard once the shell has lifted its body
        // above it, or at the window, and these constraints are what it
        // leaves under the drag handle. Less a keyboard the sheet still has
        // to rise above, and the part of the Navigator under the status bar.
        // Worked out from the window, a sheet under the shell rose under the
        // status bar wherever the bottom bar left its Navigator shorter than
        // that room (568×320 at ×2, buddy_e5, 2026-11-11).
        final available = (constraints.maxHeight - keyboard - topInset).clamp(
          0.0,
          double.infinity,
        );
        if (topEdge case final topEdge?) {
          // Inside the shell's body the strip under the nav bar's icons
          // reads 0, which put the code panel over the model line on an
          // iPhone, and so does a keyboard the shell has already made room
          // for: the edge is measured against the same constraints.
          //
          // No minimum height here: the edge is the point. Raising a short
          // sheet to the usual minimum grew it upward over the top bar it
          // must stay under (a short landscape window).
          return _sized(
            (constraints.maxHeight - keyboard - topEdge).clamp(0.0, available),
            keyboard,
            available,
            minimum: false,
          );
        }
        return _sized(
          (media.size.height * heightFraction -
                  navBar +
                  kMinInteractiveDimension -
                  handle)
              .clamp(0.0, available),
          keyboard,
          available,
        );
      },
    );
  }

  // fitContent: cap at [height] but let short content shrink to fit (no tall
  // empty gap). Otherwise pin to the computed height as before, raised to
  // [minHeight] when there is room — unless [minimum] is false.
  Widget _sized(
    double height,
    double keyboard,
    double available, {
    bool minimum = true,
  }) {
    final raised = minimum && height < minHeight && available >= minHeight
        ? minHeight
        : height;
    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: ConstrainedBox(
        constraints: fitContent
            ? BoxConstraints(maxWidth: width, maxHeight: height)
            : BoxConstraints.tightFor(
                width: width,
              ).copyWith(minHeight: raised, maxHeight: raised),
        // Every picker keeps its last row clear of the home indicator. Left to
        // each sheet, some wrapped themselves and some (the model picker) did
        // not; the top inset never applies to a sheet.
        child: SafeArea(
          top: false,
          child: fitContent ? child : SizedBox(width: width, child: child),
        ),
      ),
    );
  }
}

/// Whether the sheet's keyboard fold is on, for its content, and the
/// keyboard's inset over the window, for [AppPickerSheet]'s room.
class _KeyboardFold extends InheritedWidget {
  const _KeyboardFold({
    required this.folded,
    required this.keyboard,
    required super.child,
  });

  final bool folded;
  final double keyboard;

  @override
  bool updateShouldNotify(_KeyboardFold old) =>
      folded != old.folded || keyboard != old.keyboard;
}

/// The sheet's drag handle, as Material's bottom sheet draws it (its theme's
/// size and colour in a 48 px target that reads as dismissing the sheet);
/// the whole sheet drags.
class _DragHandle extends StatelessWidget {
  const _DragHandle();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sheetTheme = theme.bottomSheetTheme;
    final size = sheetTheme.dragHandleSize ?? const Size(32, 4);
    return Semantics(
      label: MaterialLocalizations.of(context).modalBarrierDismissLabel,
      container: true,
      button: true,
      onTap: () {
        if (ModalRoute.of(context)?.isCurrent ?? false) {
          Navigator.of(context).pop();
        }
      },
      child: SizedBox(
        width: kMinInteractiveDimension,
        height: kMinInteractiveDimension,
        child: Center(
          child: Container(
            height: size.height,
            width: size.width,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(size.height / 2),
              color:
                  WidgetStateProperty.resolveAs<Color?>(
                    sheetTheme.dragHandleColor,
                    const <WidgetState>{},
                  ) ??
                  theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }
}

/// The title row every picker opens with, so the title sits in the same place
/// on every sheet: [AppPickerSheet.handleGap] under the handle, [AppSpacing.md]
/// in from the edge, in `titleMedium`, and fixed above the content that
/// scrolls.
///
/// Built here because sheets laying out their own drifted: a divider under one
/// title, a larger style or a 16px top gap on another, 24 in from the edge on
/// a third, and titles that scrolled away with the list.
///
/// [onBack] and [actions] share the row with the title. Build icon [actions]
/// with [AppPickerSheet.headerActionButton] so every glyph sits on the
/// title's centre line. There is no close button: a sheet is dismissed by
/// dragging it down, tapping outside it, Escape or Back.
class AppPickerHeader extends StatelessWidget {
  const AppPickerHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.detail,
    this.onBack,
    this.actions = const [],
  });

  final String title;

  /// Supporting text under the title, such as a selection count.
  final String? subtitle;

  /// Supporting text at the end of the title's line, on its baseline, such as
  /// a count.
  final String? detail;

  /// Puts a back button before the title, for a drilled-in view.
  final VoidCallback? onBack;

  final List<Widget> actions;

  static TextStyle? titleStyleOf(BuildContext context) =>
      Theme.of(context).textTheme.titleMedium;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final titleStyle = titleStyleOf(context);
    final metaStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final under = subtitle;
    final end = detail;
    Widget text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: titleStyle),
        if (under != null) Text(under, style: metaStyle),
      ],
    );
    if (end != null) {
      text = Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Expanded(child: text),
          const SizedBox(width: AppSpacing.sm),
          Text(end, style: metaStyle),
        ],
      );
    }
    final back = onBack;
    if (back == null && actions.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.md,
          AppPickerSheet.handleGap,
          AppSpacing.md,
          AppSpacing.sm,
        ),
        // Start-aligned even in a Column that centres its children, as a
        // short list's sized-to-content Column does.
        child: Align(alignment: AlignmentDirectional.topStart, child: text),
      );
    }
    final l10n = AppLocalizations.of(context);
    // The row starts [AppSpacing.sm] in, so a leading spacer of the same puts
    // the title [AppSpacing.md] in, level with a bare header's.
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.sm,
        AppPickerSheet.handleGap,
        AppSpacing.sm,
        AppSpacing.xs,
      ),
      child: Row(
        crossAxisAlignment: AppPickerSheet.headerRowAlignment,
        children: [
          if (back != null)
            AppPickerSheet.headerActionButton(
              context: context,
              titleStyle: titleStyle,
              icon: const Icon(AppIcons.back),
              tooltip: l10n.actionBack,
              onPressed: back,
            )
          else
            const SizedBox(width: AppSpacing.sm),
          Expanded(child: text),
          ...actions,
        ],
      ),
    );
  }
}

class _HeaderIconButton extends StatefulWidget {
  const _HeaderIconButton({
    required this.glyphTop,
    required this.icon,
    required this.onPressed,
    this.tooltip,
  });

  final double glyphTop;
  final Widget icon;
  final VoidCallback onPressed;
  final String? tooltip;

  @override
  State<_HeaderIconButton> createState() => _HeaderIconButtonState();
}

class _HeaderIconButtonState extends State<_HeaderIconButton> {
  bool _hovered = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final control = FocusableActionDetector(
      onShowFocusHighlight: (value) => setState(() => _focused = value),
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
      },
      actions: {
        ActivateIntent: CallbackAction<ActivateIntent>(
          onInvoke: (_) {
            widget.onPressed();
            return null;
          },
        ),
      },
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onPressed,
          child: SizedBox(
            width: 48,
            height: 48,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned(
                  key: const ValueKey('picker_header_button_highlight'),
                  // Centred on the 24 px glyph at (12, glyphTop).
                  top: widget.glyphTop - (kIconButtonHighlight - 24) / 2,
                  left: 12 - (kIconButtonHighlight - 24) / 2,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 100),
                    width: kIconButtonHighlight,
                    height: kIconButtonHighlight,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _hovered || _focused
                          ? Theme.of(context).hoverColor
                          : Colors.transparent,
                    ),
                  ),
                ),
                Positioned(
                  top: widget.glyphTop,
                  left: 12,
                  child: IconTheme.merge(
                    data: const IconThemeData(size: 24),
                    child: widget.icon,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    // The label names the button; the tooltip read too, VoiceOver would say
    // the name twice (XC-70 line 15).
    return Semantics(
      button: true,
      label: widget.tooltip,
      child: Tooltip(
        message: widget.tooltip ?? '',
        excludeFromSemantics: true,
        child: control,
      ),
    );
  }
}
