import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../tokens.dart';

/// Standard top-bar button dimensions, insets, and spacing shared by every
/// app bar across the app.
const double kTopBarButtonSize = kIconButtonHighlight;
const double kTopBarTapTargetSize = 48.0;
const double kTopBarIconSize = 22.0;
const double kTopBarOuterInset = AppSpacing.sm; // 8.0
const double kTopBarItemGap = AppSpacing.xs; // 4.0
const double kTopBarMinimumGap = AppSpacing.xs / 2; // 2.0

/// Places actual action targets around a measured centre control. Gaps tighten
/// before the optional inner pair moves beneath History and Outline. Children
/// retain their elements (and focus/playback state) when their row changes.
/// The layout insets and spaces its buttons itself, so they are drawn as a
/// [TopBarCluster]'s: a [TopBarBackButton] among them adds no inset of its own
/// (REG-247.10).
class ResponsiveTopBarLayout extends StatelessWidget {
  const ResponsiveTopBarLayout({
    super.key,
    required this.leading,
    required this.trailing,
    required this.center,
    required this.model,
    required this.modelTop,
    required this.modelHeight,
    this.secondaryLeading,
    this.secondaryTrailing,
    this.historyIndex = 0,
  });

  final List<Widget> leading;
  final List<Widget> trailing;
  final Widget center;
  final Widget model;
  final Widget? secondaryLeading;
  final Widget? secondaryTrailing;
  final int historyIndex;
  final double modelTop;
  final double modelHeight;

  @override
  Widget build(BuildContext context) => CustomMultiChildLayout(
    delegate: _ResponsiveTopBarDelegate(
      leadingCount: leading.length,
      trailingCount: trailing.length,
      secondary: secondaryLeading != null && secondaryTrailing != null,
      historyIndex: historyIndex,
      modelTop: modelTop,
      modelHeight: modelHeight,
      direction: Directionality.of(context),
    ),
    children: [
      LayoutId(id: 'center', child: center),
      LayoutId(id: 'model', child: model),
      for (var i = 0; i < leading.length; i++)
        LayoutId(
          id: 'leading$i',
          child: _TopBarClusterScope(isLeading: true, child: leading[i]),
        ),
      for (var i = 0; i < trailing.length; i++)
        LayoutId(
          id: 'trailing$i',
          child: _TopBarClusterScope(isLeading: false, child: trailing[i]),
        ),
      if (secondaryLeading != null)
        LayoutId(id: 'secondaryLeading', child: secondaryLeading!),
      if (secondaryTrailing != null)
        LayoutId(id: 'secondaryTrailing', child: secondaryTrailing!),
    ],
  );
}

class _ResponsiveTopBarDelegate extends MultiChildLayoutDelegate {
  _ResponsiveTopBarDelegate({
    required this.leadingCount,
    required this.trailingCount,
    required this.secondary,
    required this.historyIndex,
    required this.modelTop,
    required this.modelHeight,
    required this.direction,
  });

  final int leadingCount;
  final int trailingCount;
  final bool secondary;
  final int historyIndex;
  final double modelTop;
  final double modelHeight;
  final TextDirection direction;

  @override
  void performLayout(Size size) {
    final leading = [for (var i = 0; i < leadingCount; i++) 'leading$i'];
    final trailing = [for (var i = 0; i < trailingCount; i++) 'trailing$i'];
    final targets = <String, Size>{};
    for (final id in [
      ...leading,
      ...trailing,
      if (secondary) ...['secondaryLeading', 'secondaryTrailing'],
    ]) {
      targets[id] = layoutChild(id, const BoxConstraints());
    }
    double width(List<String> ids) =>
        ids.fold(0.0, (sum, id) => sum + targets[id]!.width);
    // Reserve the primary targets and their minimum gaps even if a caller
    // supplies a config wider than its panel can accommodate. Secondary
    // actions move to the model row before the config is constrained. The
    // config may be taller than the 56 px action row at large text: it then
    // grows the header below that row instead of scaling down.
    final center = layoutChild(
      'center',
      BoxConstraints(
        maxWidth: math.max(
          0,
          size.width -
              2 * kTopBarOuterInset -
              width(leading) -
              width(trailing) -
              (leading.length + trailing.length) * kTopBarMinimumGap,
        ),
        maxHeight: math.max(kToolbarHeight, size.height),
      ),
    );
    double gapFor(List<String> start, List<String> end) =>
        (size.width -
            2 * kTopBarOuterInset -
            center.width -
            width(start) -
            width(end)) /
        (start.length + end.length);

    if (secondary) {
      leading.add('secondaryLeading');
      trailing.insert(0, 'secondaryTrailing');
    }
    final moved = secondary && gapFor(leading, trailing) < kTopBarMinimumGap;
    if (moved) {
      leading.removeLast();
      trailing.removeAt(0);
    }
    final gap = gapFor(
      leading,
      trailing,
    ).clamp(kTopBarMinimumGap, kTopBarItemGap);
    final positions = <String, double>{};
    void place(String id, double x, double y, Size child) {
      positions[id] = x;
      positionChild(
        id,
        Offset(
          direction == TextDirection.rtl ? size.width - x - child.width : x,
          y,
        ),
      );
    }

    var start = kTopBarOuterInset;
    for (final id in leading) {
      final child = targets[id]!;
      place(id, start, (kToolbarHeight - child.height) / 2, child);
      start += child.width + gap;
    }
    var end = size.width - kTopBarOuterInset;
    for (final id in trailing.reversed) {
      final child = targets[id]!;
      end -= child.width;
      place(id, end, (kToolbarHeight - child.height) / 2, child);
      end -= gap;
    }
    // Keep the config centred on the panel where possible; an extra Back
    // action may make its free interval asymmetric. Never paint over targets.
    place(
      'center',
      ((size.width - center.width) / 2).clamp(
        start,
        math.max(start, end - center.width),
      ),
      math.max(0.0, (kToolbarHeight - center.height) / 2),
      center,
    );

    var modelInset = kTopBarOuterInset + kTopBarTapTargetSize + kTopBarItemGap;
    if (moved) {
      final left = targets['secondaryLeading']!;
      final right = targets['secondaryTrailing']!;
      final history = leading[historyIndex];
      final outline = trailing.last;
      final leftX =
          positions[history]! + (targets[history]!.width - left.width) / 2;
      final rightX =
          positions[outline]! + (targets[outline]!.width - right.width) / 2;
      place(
        'secondaryLeading',
        leftX,
        modelTop + (modelHeight - left.height) / 2,
        left,
      );
      place(
        'secondaryTrailing',
        rightX,
        modelTop + (modelHeight - right.height) / 2,
        right,
      );
      modelInset = math.max(leftX + left.width, size.width - rightX) + gap;
    }
    final model = layoutChild(
      'model',
      BoxConstraints(
        maxWidth: math.max(0, size.width - 2 * modelInset),
        maxHeight: modelHeight,
      ),
    );
    place(
      'model',
      (size.width - model.width) / 2,
      modelTop + (modelHeight - model.height) / 2,
      model,
    );
  }

  @override
  bool shouldRelayout(_ResponsiveTopBarDelegate oldDelegate) =>
      leadingCount != oldDelegate.leadingCount ||
      trailingCount != oldDelegate.trailingCount ||
      secondary != oldDelegate.secondary ||
      historyIndex != oldDelegate.historyIndex ||
      modelTop != oldDelegate.modelTop ||
      modelHeight != oldDelegate.modelHeight ||
      direction != oldDelegate.direction;
}

/// Calculates the leading slot for [n] non-overlapping 48px hit targets,
/// including the outer edge inset and the [gap]s between buttons.
double topBarLeadingWidth(int n, {double gap = kTopBarItemGap}) {
  if (n <= 0) return 0.0;
  return kTopBarOuterInset + n * kTopBarTapTargetSize + (n - 1) * gap;
}

/// A compact circular visual inside a 48px accessible top-bar hit target.
class TopBarIconButton extends StatelessWidget {
  const TopBarIconButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.tooltip,
    this.color,
    this.iconSize = kTopBarIconSize,
    this.selected = false,
    this.selectedIcon,
    this.focusNode,
    this.style,
  });

  final Widget icon;
  final VoidCallback? onPressed;
  final String? tooltip;
  final Color? color;
  final double iconSize;
  final bool selected;
  final Widget? selectedIcon;
  final FocusNode? focusNode;
  final ButtonStyle? style;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: tooltip,
      iconSize: iconSize,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.standard,
      constraints: const BoxConstraints.tightFor(
        width: kTopBarButtonSize,
        height: kTopBarButtonSize,
      ),
      style: (style ?? const ButtonStyle()).copyWith(
        shape: const WidgetStatePropertyAll<OutlinedBorder>(CircleBorder()),
        tapTargetSize: MaterialTapTargetSize.padded,
      ),
      icon: icon,
      color: color,
      isSelected: selected ? true : null,
      selectedIcon: selectedIcon,
      focusNode: focusNode,
      onPressed: onPressed,
    );
  }
}

class _TopBarClusterScope extends InheritedWidget {
  const _TopBarClusterScope({required this.isLeading, required super.child});

  final bool isLeading;

  static _TopBarClusterScope? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TopBarClusterScope>();

  @override
  bool updateShouldNotify(_TopBarClusterScope oldWidget) =>
      isLeading != oldWidget.isLeading;
}

/// A cluster of top-bar buttons:
/// - [TopBarCluster.leading]: adds an 8px inset on the leading side (left in LTR)
///   and places [gap]s (4px) between adjacent children.
/// - [TopBarCluster.actions]: adds an 8px inset on the trailing side (right in LTR)
///   and places [gap]s (4px) between adjacent children.
class TopBarCluster extends StatelessWidget {
  const TopBarCluster.leading({
    super.key,
    required this.children,
    this.gap = kTopBarItemGap,
  }) : isLeading = true;

  const TopBarCluster.actions({
    super.key,
    required this.children,
    this.gap = kTopBarItemGap,
  }) : isLeading = false;

  final List<Widget> children;
  final bool isLeading;

  /// The gap between adjacent children: [kTopBarItemGap], or
  /// [kTopBarMinimumGap] where a narrow bar tightens it.
  final double gap;

  @override
  Widget build(BuildContext context) {
    final list = <Widget>[];
    for (final child in children) {
      if (child is SizedBox && child.width == 0 && child.height == 0) {
        continue;
      }
      if (list.isNotEmpty) {
        list.add(SizedBox(width: gap));
      }
      list.add(child);
    }

    if (list.isEmpty) {
      return const SizedBox.shrink();
    }

    final padding = isLeading
        ? const EdgeInsetsDirectional.only(start: kTopBarOuterInset)
        : const EdgeInsetsDirectional.only(end: kTopBarOuterInset);

    return _TopBarClusterScope(
      isLeading: isLeading,
      child: Padding(
        padding: padding,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: list,
        ),
      ),
    );
  }
}

/// A centred top-bar title drawn smaller when the bar leaves it too little
/// room (a 320 px phone), never cut short (CALL-36.2). A bar that leaves it
/// less than [kTopBarTitleMinRoom] gives it a [TopBarTitleRow] instead. With
/// no room at all it stays as the bar draws a title, cut to nothing, rather
/// than scaled to zero.
class TopBarTitle extends StatelessWidget {
  const TopBarTitle(this.child, {super.key});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => constraints.maxWidth > 0
        ? FittedBox(fit: BoxFit.scaleDown, child: child)
        : child,
  );
}

/// The least room a centred title keeps between the bar's buttons: one
/// button's drawn circle. Call's page has 40 px there on a 360 px phone, its
/// tab 52 px on a 320 px one, and its page none.
const double kTopBarTitleMinRoom = kTopBarButtonSize;

/// Whether a bar [width] wide, whose leading and trailing clusters hold
/// [leading] and [trailing] top-bar buttons, leaves its centred title
/// [kTopBarTitleMinRoom].
bool topBarTitleFits(
  double width, {
  required int leading,
  required int trailing,
}) =>
    width - topBarLeadingWidth(leading) - topBarLeadingWidth(trailing) >=
    kTopBarTitleMinRoom;

/// A bar's title on a row of its own under the buttons, for a bar that leaves
/// it less than [kTopBarTitleMinRoom] (Call's page from Tools on a 320 px
/// phone, whose six buttons fill the bar). Drawn as [TopBarTitle] does, only
/// smaller when wider than the row (CALL-36.2). [leading] and [trailing] are
/// buttons a bar too narrow for all of its own moves to this row, under its
/// first and last (Call's New and Tips, CALL-37); the row is then at least a
/// button's target tall.
class TopBarTitleRow extends StatelessWidget implements PreferredSizeWidget {
  const TopBarTitleRow({
    super.key,
    required this.text,
    required this.style,
    required this.height,
    this.leading,
    this.trailing,
  });

  /// The row's height for [text] in [style] as [context] draws it, and with
  /// [buttons] at least [kTopBarTapTargetSize].
  static double heightFor(
    BuildContext context,
    String text,
    TextStyle style, {
    bool buttons = false,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: DefaultTextStyle.of(context).style.merge(style),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final height = painter.height;
    painter.dispose();
    return math.max(
      height + AppSpacing.sm,
      buttons ? kTopBarTapTargetSize : 0.0,
    );
  }

  final String text;
  final TextStyle style;
  final double height;
  final Widget? leading;
  final Widget? trailing;

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) {
    final leading = this.leading;
    final trailing = this.trailing;
    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: kTopBarOuterInset),
        child: Row(
          children: [
            if (leading != null) ...[
              leading,
              const SizedBox(width: kTopBarItemGap),
            ],
            Expanded(
              child: Center(
                child: TopBarTitle(Text(text, style: style, maxLines: 1)),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: kTopBarItemGap),
              trailing,
            ],
          ],
        ),
      ),
    );
  }
}

/// A centred title for a bar whose buttons have labels (the agent and skill
/// editors' Edit with AI and Save), so the room it leaves the title is
/// measured in its title slot rather than counted in buttons as
/// [topBarTitleFits] counts it: a [TopBarTitle] there while the slot is at
/// least [kTopBarTitleMinRoom] wide, else a [TopBarTitleRow] under the
/// buttons (owner, 2026-11-11, AGT-35; CALL-36.2). The slot keeps measuring
/// while the title is on its row, so it moves back when the room returns.
mixin MeasuredTopBarTitle<T extends StatefulWidget> on State<T> {
  bool _titleInBar = true;

  /// The bar's `title`: [text] in the slot, or nothing while it is on its
  /// row.
  Widget measuredTopBarTitle(String text) => LayoutBuilder(
    builder: (context, constraints) {
      final fits = constraints.maxWidth >= kTopBarTitleMinRoom;
      if (fits != _titleInBar) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && fits != _titleInBar) {
            setState(() => _titleInBar = fits);
          }
        });
      }
      return fits
          ? TopBarTitle(Text(text, maxLines: 1))
          : const SizedBox.shrink();
    },
  );

  /// The bar's `bottom`: [text]'s own row where the slot is too narrow.
  PreferredSizeWidget? measuredTopBarTitleRow(String text) {
    if (_titleInBar) return null;
    final style =
        Theme.of(context).appBarTheme.titleTextStyle ?? const TextStyle();
    return TopBarTitleRow(
      text: text,
      style: style,
      height: TopBarTitleRow.heightFor(context, text, style),
    );
  }
}

/// A standard back button for pushed screens that follows the top-bar button
/// geometry ([kTopBarButtonSize] 32px visual, 48px target, Navigator.maybePop,
/// localized back tooltip).
///
/// When used as an AppBar's `leading` directly, it insets itself by 8px from
/// the leading edge to match [topBarLeadingWidth(1)] (48px). When placed inside
/// a [TopBarCluster.leading] or among a [ResponsiveTopBarLayout]'s buttons
/// (Chat's and Draw's pages opened from Tools), it renders without the extra
/// inset.
class TopBarBackButton extends StatelessWidget {
  const TopBarBackButton({super.key, this.color, this.onPressed, this.tooltip});

  final Color? color;
  final VoidCallback? onPressed;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    assert(debugCheckHasMaterialLocalizations(context));
    final inCluster = _TopBarClusterScope.of(context) != null;
    final button = TopBarIconButton(
      icon: const BackButtonIcon(),
      color: color,
      tooltip: tooltip ?? MaterialLocalizations.of(context).backButtonTooltip,
      onPressed: () {
        if (onPressed != null) {
          onPressed!();
        } else {
          Navigator.maybePop(context);
        }
      },
    );

    if (inCluster) {
      return button;
    }

    return TopBarCluster.leading(children: [button]);
  }
}

/// Window-space bottom of a complete app bar, including its optional rows.
double scaffoldTopBarBottom(ScaffoldState? scaffold, BuildContext context) {
  final bar = scaffold?.appBarMaxHeight;
  final box = scaffold?.context.findRenderObject();
  if (bar != null && box is RenderBox && box.hasSize) {
    return box.localToGlobal(Offset(0, bar)).dy;
  }
  return MediaQueryData.fromView(View.of(context)).padding.top;
}

/// The visible content's Scaffold whose bar ends lowest, skipping retained
/// offstage branches and covered routes, with that bar's window-space bottom
/// (no Scaffold, and the status bar's foot, where no visible page has a bar).
/// A page whose toolbar is folded for the keyboard still has its bar, ending
/// at the status bar's foot, so a pop-up stays centred on that page beside
/// the rail (APP-20).
(ScaffoldState?, double) _visibleTopBarScaffold(BuildContext context) {
  final overlay = Overlay.of(context);
  ScaffoldState? found;
  var bottom = MediaQuery.viewPaddingOf(context).top;
  void visit(Element element) {
    if (element.widget case Offstage(offstage: true)) return;
    if (element.widget case TickerMode(enabled: false)) return;
    if (element is StatefulElement && element.state is ScaffoldState) {
      final scaffold = element.state as ScaffoldState;
      if (scaffold.widget.appBar != null) {
        final barBottom = scaffoldTopBarBottom(scaffold, context);
        if (found == null ? barBottom >= bottom : barBottom > bottom) {
          bottom = barBottom;
          found = scaffold;
        }
      }
    }
    element.visitChildElements(visit);
  }

  (overlay.context as Element).visitChildElements(visit);
  return (found, bottom);
}

/// Toasts live outside the page's Scaffold. Read the visible content's bar,
/// skipping retained offstage branches and covered routes.
double visibleTopBarBottom(BuildContext context) {
  final (_, bottom) = _visibleTopBarScaffold(context);
  final box = Overlay.of(context).context.findRenderObject() as RenderBox;
  return box.globalToLocal(Offset(0, bottom)).dy;
}

/// How far the page whose bar [visibleTopBarBottom] reads sits in from the
/// overlay's left and right edges: beside the side rail the page starts right
/// of it, so a toast centred on the page stays clear of the rail (APP-20).
/// Null where no visible page has a bar.
({double left, double right})? visibleTopBarPageInsets(BuildContext context) {
  final (scaffold, _) = _visibleTopBarScaffold(context);
  final page = scaffold?.context.findRenderObject();
  if (page is! RenderBox || !page.hasSize) return null;
  final box = Overlay.of(context).context.findRenderObject() as RenderBox;
  final left = box.globalToLocal(page.localToGlobal(Offset.zero)).dx;
  final right = box
      .globalToLocal(page.localToGlobal(page.size.topRight(Offset.zero)))
      .dx;
  return (left: left, right: box.size.width - right);
}
