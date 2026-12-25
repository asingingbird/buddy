import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../tokens.dart';
import 'fold_out_state_hint.dart';
import 'stop_controls.dart';

/// A collapsible card with a title, an optional refresh action, and arbitrary
/// content — the shared chrome behind the dictionary's "Forms & Synonyms" and
/// "Sentence of the day" cards.
///
/// Extracted so those two (and any future card) can't drift apart: the header
/// height, the reserved refresh slot, the divider and the corner/hairline
/// treatment are defined once here.
///
/// A refresh button ALWAYS has a localized tooltip, because the two travel
/// together in [FoldCardRefresh] — there is no way to spell a card with a button
/// and no tooltip. This used to be a `this.refreshTooltip` plus an `assert`,
/// which is a debug-only check: a release build would happily ship the button
/// with a null tooltip (or, before that, a hardcoded English `'Refresh'` on a
/// Chinese screen), and the type system said nothing. Now the compiler does.
class FoldCard extends StatefulWidget {
  const FoldCard({
    super.key,
    required this.title,
    required this.child,
    this.pending = false,
    this.refresh,
    this.initiallyExpanded = false,
    this.trailing,
  });

  final String title;

  /// An extra header control after the refresh slot (a switch, say). Taps on
  /// it do not fold the card.
  final Widget? trailing;

  /// The card's content, shown when expanded.
  final Widget child;

  /// True while a refresh is in flight: its action becomes a stop when the
  /// caller supplies cancellation, otherwise the reserved slot stays empty.
  final bool pending;

  /// The refresh action and its tooltip, or null for a card with no button (its
  /// space is still reserved, so headers line up across cards).
  final FoldCardRefresh? refresh;

  final bool initiallyExpanded;

  @override
  State<FoldCard> createState() => _FoldCardState();
}

/// A refresh affordance: what it DOES and what it is called, inseparably.
///
/// Making the tooltip a field of the action — rather than a sibling parameter —
/// is what turns "a button needs a localized tooltip" from a runtime assert into
/// something a caller cannot get wrong. [tooltip] comes from the catalog
/// (`l10n.actionRefresh`, or something more specific to the card).
class FoldCardRefresh {
  const FoldCardRefresh({
    required this.onRefresh,
    required this.tooltip,
    this.onStop,
  });

  /// Re-runs whatever produced the card's content.
  final VoidCallback onRefresh;

  /// When provided, the same icon becomes a circle stop while pending.
  final VoidCallback? onStop;

  /// The button's tooltip, in the user's language.
  final String tooltip;
}

class _FoldCardState extends State<FoldCard> {
  late bool _expanded = widget.initiallyExpanded;

  /// The header row's content height — the refresh button's 28px, which is the
  /// tallest thing in it, so the row is the same height whether or not the
  /// button is currently shown.
  static const double _headerContentHeight = 28;

  @override
  Widget build(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    final labelStyle = AppTypography.controlLabel(context);
    final labelHeight =
        textScaler.scale(labelStyle.fontSize ?? 12.8) *
        (labelStyle.height ?? 1.43);
    final headerMinHeight = math.max(_headerContentHeight, labelHeight);

    return Material(
      color: context.appSurfaceSecondary,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A button with its expanded state, said as Collapsed / Expanded on
          // every Android version and spoken anew after a tap, as an
          // ExpansionTile is (owner, 2026-11-13, SET-35.1; XC-55). Its own
          // node: the open card's content stays outside the header's button,
          // and the refresh and [FoldCard.trailing] stay stops of their own.
          FoldOutStateAnnouncer(
            expanded: _expanded,
            child: Semantics(
              container: true,
              button: true,
              expanded: _expanded,
              hint: foldOutStateHint(context, expanded: _expanded),
              child: InkWell(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  // 12px vertical + content height.
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    12,
                    AppSpacing.md,
                    12,
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: headerMinHeight),
                    child: Row(
                      children: [
                        Icon(
                          _expanded ? Icons.expand_less : Icons.expand_more,
                          size: 20,
                          color: context.appSecondaryText,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: Text(
                            widget.title,
                            style: AppTypography.controlLabel(
                              context,
                            ).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        if (widget.refresh case final refresh?)
                          RefreshStopSlot(
                            refresh: refresh,
                            pending: widget.pending,
                          )
                        else
                          // Cards without a button keep the slot, so headers
                          // line up across cards.
                          const SizedBox.square(dimension: 28),
                        if (widget.trailing != null) ...[
                          const SizedBox(width: AppSpacing.xs),
                          // A switch's own node, not part of the header's.
                          Semantics(container: true, child: widget.trailing),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_expanded) ...[
            Divider(height: 1, color: context.appHairline),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.sm,
              ),
              child: widget.child,
            ),
          ],
        ],
      ),
    );
  }
}

/// A card's refresh button, which becomes its circle Stop while [pending]
/// work that [FoldCardRefresh.onStop] can cancel runs. The Stop paints at the
/// refresh button's 28 px highlight, and a cancellable slot keeps one 48 px
/// target in both states; without cancellation the slot stays empty while
/// pending.
class RefreshStopSlot extends StatelessWidget {
  const RefreshStopSlot({
    super.key,
    required this.refresh,
    required this.pending,
  });

  final FoldCardRefresh refresh;
  final bool pending;

  @override
  Widget build(BuildContext context) {
    final onStop = refresh.onStop;
    final side = onStop == null ? 28.0 : 48.0;
    return StopFocusHandoff(
      child: SizedBox.square(
        dimension: side,
        child: pending
            ? (onStop == null
                  ? null
                  // The refresh icon's 20 px, with its 28 px highlight.
                  : CircleStopButton.forIcon(
                      iconSize: 20,
                      highlight: 28,
                      onStop: onStop,
                    ))
            // Centred, so a cancellable card's 48 px slot keeps the 28 px
            // highlight its Stop then matches.
            : Center(
                child: IconButton(
                  onPressed: refresh.onRefresh,
                  tooltip: refresh.tooltip,
                  visualDensity: VisualDensity.standard,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  icon: Icon(Icons.refresh, size: 20, color: context.appAccent),
                ),
              ),
      ),
    );
  }
}
