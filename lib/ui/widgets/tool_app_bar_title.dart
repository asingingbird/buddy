import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/settings/ui_font_size_provider.dart';
import '../tokens.dart';
import 'top_bar.dart';

/// The folded options button's icon size (`FoldedCapabilityButton`).
const double _foldedIconSize = 20;

/// The share of that icon its glyph inks: `AppIcons.modelSettings`,
/// Material's candlestick chart, fills rows 4 to 20 of the icon's 24-unit
/// grid, leaving 4/24 of the box empty above and below it, in the icon font
/// the app ships, the same on every platform.
const double _foldedIconInk = 16 / 24;

/// Compact painted height: fixed 18px icon, 1px gap, scaled status and 4px air.
/// Material buttons separately pad their hit regions to 48px where space allows.
double toolBarElementHeight(double themeFontSize, {TextScaler? textScaler}) =>
    23 +
    (textScaler?.scale(themeFontSize * 0.9) ?? themeFontSize * 0.9).clamp(
      7.0,
      double.infinity,
    );

/// Extra height of the capability (config) bar over [toolBarElementHeight]:
/// 3 px more air above and below its icons and status lights.
const double kConfigBarExtraHeight = 6;

/// Corner radius for the toolbar bars (model bar + config bar). The bars are
/// short (~30px), so a 16px radius (>= half the height) renders as a full
/// pill/stadium; 10px reads as a clear ROUNDED RECTANGLE at that height.
const double kToolBarElementRadius = 10;

/// AppBar title layout shared by Chat and Draw: a [configBar] centered in the
/// panel with a [modelBar] on the left that sizes to its content but is capped
/// so it can never collide with the centered config bar. When the model name is
/// longer than its cap, the model bar scrolls horizontally instead of growing.
///
/// The config bar is centered in the FULL panel width (identical position in
/// Chat and Draw). The model bar's max width is the space to the left of the
/// centered config bar minus a fixed [gap], so a fixed padding is always kept
/// between them regardless of window size.
class ToolAppBarTitle extends StatelessWidget {
  const ToolAppBarTitle({
    super.key,
    required this.modelBar,
    required this.configBar,
    this.configBarMaxWidth = 260,
    this.modelBarMaxWidth = 220,
    this.gap = 8,
    this.leadingWidth = 0,
    this.trailingWidth = 0,
  });

  final Widget modelBar;
  final Widget configBar;

  /// A conservative upper bound on the config bar's width, used to reserve the
  /// centered slot so the model bar can't overlap it.
  final double configBarMaxWidth;

  /// Fixed cap on the model bar's width. It sizes to its content up to this,
  /// then scrolls internally; it never grows past this even on a wide window.
  final double modelBarMaxWidth;

  /// Minimum padding kept between the model bar and the centered config slot.
  final double gap;

  /// The AppBar's leading and trailing (actions) widths. The title slot sits
  /// between them, so to center the config bar on the FULL app-bar width we
  /// shift it by half their difference.
  final double leadingWidth;
  final double trailingWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width;
        // Config bar sits in a centered slot up to [configBarMaxWidth]. The
        // model bar is capped at [modelBarMaxWidth] (a FIXED width, not derived
        // from the window), but shrinks further if the window is so narrow that
        // it would otherwise cross into the config slot's [gap].
        final slot = configBarMaxWidth.clamp(0.0, w);
        final configLeft = (w - slot) / 2;
        final available = (configLeft - gap).clamp(0.0, w);
        final modelMax = modelBarMaxWidth < available
            ? modelBarMaxWidth
            : available;

        // Fixed height keeps the title's content vertically centered and the
        // same height as the AppBar action IconButtons, so everything lines up.
        return SizedBox(
          height: kToolbarHeight,
          child: Stack(
            alignment: Alignment.center,
            children: [
              // Config bar centered on the FULL app-bar width. The title slot
              // is inset by leadingWidth on the left and trailingWidth on the
              // right, so its natural center is offset; shift by half their
              // difference to land on the true app-bar center.
              Transform.translate(
                offset: Offset((trailingWidth - leadingWidth) / 2, 0),
                child: Center(child: configBar),
              ),
              // Left model bar, capped at a fixed width.
              Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: modelMax),
                  child: modelBar,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// A model-name button that sizes to its content, scrolls horizontally when
/// clipped by its parent constraints, and shows a tooltip with the full name.
/// A null [onTap] shows it disabled, for when there is nothing to pick.
/// Buddy's own words in its place ([whole]: Lookup's Dictionary only, Select
/// model) are drawn whole instead, smaller where the bar leaves them too
/// little room, as a top-bar title is (CALL-36.2).
/// Screen readers hear the name, then [hint] (what a tap does; Select model
/// unless given, as Draw gives its picker's title), left out when the name
/// already is that text, so nothing is said twice (owner, 2026-11-11,
/// XC-45.31).
class ScrollableModelBar extends ConsumerWidget {
  const ScrollableModelBar({
    super.key,
    required this.label,
    required this.onTap,
    this.hint,
    this.whole = false,
  });

  final String label;
  final VoidCallback? onTap;
  final String? hint;

  /// Whether [label] is Buddy's own words, not a model's name, and so drawn
  /// whole, smaller where it must be, on its one line: scrolled to its end,
  /// as a long name is to show its distinctive tail (XC-48), Lookup's
  /// “Dictionary only” read “ctionary only” on a 320 px phone at OS text ×2
  /// (found 2026-12-01 by a page writer).
  final bool whole;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final height = toolBarElementHeight(
      ref.watch(uiTextSizeProvider),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final hint = this.hint ?? AppLocalizations.of(context).modelSelect;
    final text = Text(
      label,
      maxLines: 1,
      softWrap: false,
      style: Theme.of(context).textTheme.labelMedium,
    );
    // Screen readers get the name on the button itself. The tooltip's own
    // semantics would land on a node outside the button, and the scrolling
    // Text forms a separate scroll node inside it, so both are excluded and
    // the name is set once as the button's label, with the hint after it.
    return Tooltip(
      message: label,
      waitDuration: const Duration(milliseconds: 300),
      excludeFromSemantics: true,
      child: TextButton(
        onPressed: onTap,
        style: TextButton.styleFrom(
          minimumSize: Size(0, height),
          padding: EdgeInsets.zero,
          visualDensity: VisualDensity.standard,
          tapTargetSize: MaterialTapTargetSize.padded,
          animationDuration: Duration.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(kToolBarElementRadius),
          ),
        ),
        // Only the content paints; Material's extra input padding stays clear.
        child: Semantics(
          label: label,
          hint: hint == label ? null : hint,
          child: ExcludeSemantics(
            child: SizedBox(
              height: height,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: Center(
                  child: whole
                      ? FittedBox(fit: BoxFit.scaleDown, child: text)
                      : SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          // Keep the tail (the distinctive part) visible.
                          reverse: true,
                          child: text,
                        ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The model button as the centred app-bar title of Translate, OCR, Scribe
/// and Lookup.
///
/// Capped at the room in which the bar still centres it, as Chat's header
/// does (owner, 2026-11-11, XC-48): Flutter centres a title while it stays
/// clear of the leading side and 16 px, and while its end does not pass the
/// actions. Where the leading side is the wider, the cap is the title's slot
/// less the difference between the bar's [leadingWidth] and [trailingWidth]
/// (the window less twice the leading side and 16 px); where the actions are
/// the wider, the title may also take the 16 px before them, so the cap is
/// the window less twice the actions, within the title's slot (owner,
/// 2026-11-12, UNC-226: 104 px for OCR with a picture at 320 px, where
/// 'PP-OCRv6' fits whole). Never more than [maxWidth]. A longer name scrolls
/// to its end; the tooltip and the picker still show it whole. Buddy's own
/// words in its place ([whole]) are drawn whole, smaller where they must be.
///
/// It follows the full system text size, as Chat's does, where the app bar
/// would limit its title to 1.34 times (owner, 2026-11-11, UNC-212):
/// [textScaler] is the screen's, read outside the app bar. Give the bar
/// [toolModelToolbarHeight], so the largest text still fits in it.
class ToolModelTitle extends StatelessWidget {
  const ToolModelTitle({
    super.key,
    required this.textScaler,
    required this.label,
    required this.onTap,
    this.leadingWidth = 0,
    this.trailingWidth = 0,
    this.whole = false,
  });

  final TextScaler textScaler;
  final String label;
  final VoidCallback? onTap;

  /// [label] is Buddy's own words ([ScrollableModelBar.whole]): Lookup's
  /// Dictionary only, Select model.
  final bool whole;

  /// The widths of the bar's leading button and its actions (0: none).
  final double leadingWidth;
  final double trailingWidth;

  /// The widest the button gets, on a wide window.
  static const double maxWidth = 280;

  /// How much narrower than the title's slot the button must be to stay
  /// centred. The slot leaves [NavigationToolbar.kMiddleSpacing] on each side;
  /// a centred title must keep that room from the leading side but its end may
  /// reach the actions, so wider actions take back up to twice that spacing.
  double get _uncentredRoom {
    final leadingWider = leadingWidth - trailingWidth;
    if (leadingWider >= 0) return leadingWider;
    return math.max(0, -leadingWider - 2 * NavigationToolbar.kMiddleSpacing);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: textScaler),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: math.max(
            0,
            math.min(maxWidth, constraints.maxWidth - _uncentredRoom),
          ),
        ),
        child: IntrinsicWidth(
          child: ScrollableModelBar(label: label, onTap: onTap, whole: whole),
        ),
      ),
    ),
  );
}

/// The toolbar height of a bar whose title is a [ToolModelTitle]: 56 px, or
/// the button's painted height where large app and system text make it
/// taller (59 px at Text size 20 with system text ×2).
double toolModelToolbarHeight(double themeFontSize, TextScaler textScaler) =>
    math.max(
      kToolbarHeight,
      toolBarElementHeight(themeFontSize, textScaler: textScaler),
    );

/// The width of a tool's leading cluster of 48px targets, delegated to
/// [topBarLeadingWidth]. The painted buttons remain 32px circles
/// ([kTopBarButtonSize]).
double toolBarLeadingWidth(int buttons, {double gap = kTopBarItemGap}) =>
    topBarLeadingWidth(buttons, gap: gap);

/// The left cluster of Chat's, Draw's and Call's top bars: [children] (Back
/// to Tools when it applies, then History and New) from one inset, so the
/// buttons stay put as you switch between the tools; [gap] apart.
class ToolBarLeading extends StatelessWidget {
  const ToolBarLeading({
    super.key,
    required this.children,
    this.gap = kTopBarItemGap,
  });
  final List<Widget> children;
  final double gap;

  @override
  Widget build(BuildContext context) =>
      TopBarCluster.leading(gap: gap, children: children);
}

/// Stacks painted pills 7 px apart while their 48 px input padding overlaps.
/// The whole header owns both targets, including the part above AppBar.bottom.
class ToolHeaderBars extends StatelessWidget implements PreferredSizeWidget {
  const ToolHeaderBars({
    super.key,
    required this.themeFontSize,
    required this.textScaler,
    required this.configBar,
    required this.modelBar,
    this.inToolbar = false,
    this.foldedConfig = false,
    this.foldedModel = false,
    this.leadingActions = const [],
    this.trailingActions = const [],
    this.secondaryLeading,
    this.secondaryTrailing,
    this.historyIndex = 0,
  });

  final double themeFontSize;
  final TextScaler textScaler;
  final Widget configBar;
  final Widget modelBar;
  final bool inToolbar;
  final bool foldedConfig;

  /// The model row folds away, and the secondary actions with it, kept
  /// (with their state) out of sight: the header is the config's row alone.
  final bool foldedModel;
  final List<Widget> leadingActions;
  final List<Widget> trailingActions;
  final Widget? secondaryLeading;
  final Widget? secondaryTrailing;
  final int historyIndex;

  double get _paintHeight =>
      toolBarElementHeight(themeFontSize, textScaler: textScaler);
  double get _targetHeight => _paintHeight.clamp(48.0, double.infinity);

  /// The config bar's painted height and its 48 px-floored input height.
  double get _configPaint =>
      foldedConfig ? 40.0 : _paintHeight + kConfigBarExtraHeight;
  double get _configTarget => _configPaint.clamp(48.0, double.infinity);

  /// In the action toolbar the config fills the 56 px row and, at large text,
  /// takes its natural height below it (pushing the model bar down) rather
  /// than scaling its fixed 18 px icons; the actions stay in the 56 px row.
  double get _configSlot => inToolbar
      ? math.max(kToolbarHeight, _configTarget + AppSpacing.xs * 1.5)
      : _configTarget;

  double get _modelTop {
    final paintedTop =
        _configSlot / 2 +
        (inToolbar ? AppSpacing.xs / 4 : 0) +
        _configPaint / 2 +
        7 -
        (_targetHeight - _paintHeight) / 2;
    // Separate action rows' effective targets, not just their painted discs.
    return leadingActions.isEmpty
        ? paintedTop
        : math.max(
            paintedTop,
            (kToolbarHeight + kTopBarTapTargetSize) / 2 +
                kTopBarMinimumGap +
                // Config padding shifts its 48px target down by 1px.
                AppSpacing.xs / 4,
          );
  }

  @override
  Size get preferredSize => Size.fromHeight(
    foldedModel ? _configSlot : _modelTop + _targetHeight + AppSpacing.xs * 1.5,
  );

  /// The top of the model button's painted pill, from the header's top.
  double get _modelPillTop => _modelTop + (_targetHeight - _paintHeight) / 2;

  /// The drawn room from the config row to the model button's pill: from the
  /// ink of the folded button's 20 px icon (`FoldedCapabilityButton`), or
  /// the bar's cells (its pill less 5 px of air above and below,
  /// `CapabilityBar`), to the pill's top. The model's label sits in its
  /// pill's middle, so a row under the header whose painted top is this far
  /// below the pill sits as far below the label as the label sits below the
  /// config, at every text size: the Workshop's Conversation/Changes tabs
  /// (owner, 2026-11-17). The label is measured by its line, whatever the
  /// text font's own air in it.
  double get configToModelPill {
    final configCentre = _configSlot / 2 + (inToolbar ? AppSpacing.xs / 4 : 0);
    final drawn = foldedConfig
        ? _foldedIconSize * _foldedIconInk
        : _paintHeight - 4;
    return _modelPillTop - (configCentre + drawn / 2);
  }

  /// The room from the bottom of the model button's pill to the header's
  /// end, while the model row shows.
  double get modelPillToEnd =>
      preferredSize.height - _modelPillTop - _paintHeight;

  /// Out of sight while [foldedModel], with its state kept.
  Widget _modelRow(Widget child) =>
      Visibility(visible: !foldedModel, maintainState: true, child: child);

  /// Reserve only the part below the unchanged 56 px action toolbar.
  PreferredSizeWidget get toolbarBottom => PreferredSize(
    preferredSize: Size.fromHeight(preferredSize.height - kToolbarHeight),
    child: SizedBox(height: preferredSize.height - kToolbarHeight),
  );

  @override
  Widget build(BuildContext context) => SizedBox(
    height: preferredSize.height,
    child: leadingActions.isNotEmpty
        ? ResponsiveTopBarLayout(
            leading: leadingActions,
            trailing: trailingActions,
            secondaryLeading: secondaryLeading == null
                ? null
                : _modelRow(secondaryLeading!),
            secondaryTrailing: secondaryTrailing == null
                ? null
                : _modelRow(secondaryTrailing!),
            historyIndex: historyIndex,
            modelTop: _modelTop,
            modelHeight: _targetHeight,
            // Reserve action targets, then let the config scroll in its slot.
            center: SizedBox(
              height: _configSlot,
              child: Padding(
                padding: const EdgeInsets.only(
                  top: AppSpacing.xs,
                  bottom: AppSpacing.xs / 2,
                ),
                child: Center(widthFactor: 1, child: configBar),
              ),
            ),
            model: _modelRow(IntrinsicWidth(child: modelBar)),
          )
        : Stack(
            children: [
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: _configSlot,
                child: inToolbar
                    ? Padding(
                        padding: const EdgeInsets.only(
                          top: AppSpacing.xs,
                          bottom: AppSpacing.xs / 2,
                        ),
                        child: Center(child: configBar),
                      )
                    : Center(child: configBar),
              ),
              Positioned(
                top: _modelTop,
                left: 0,
                right: 0,
                height: _targetHeight,
                child: _modelRow(
                  Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: MediaQuery.sizeOf(context).width - 120,
                      ),
                      child: IntrinsicWidth(child: modelBar),
                    ),
                  ),
                ),
              ),
            ],
          ),
  );
}
