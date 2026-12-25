import 'package:material_ui/material_ui.dart';

import '../../domain/llm/message.dart';
import '../../l10n/app_localizations.dart';
import '../../services/search/search_config.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'first_line_icon.dart';

/// A row of the cards at a reply's top, Web access's and MCP tools' (owner,
/// 2026-11-20, REPLY-1 A): one 24 px line of a status icon, the text, the
/// source at the end in a column the two cards share, then a slot for an
/// MCP row's chevron, empty on a web row so their sources line up. An MCP
/// row is a tap target only 24 px tall, a compact-target exception
/// (DESIGN.md XC-25).
abstract final class ReplyCardRow {
  /// A row's least height, its tap target on an MCP row.
  static const minHeight = 24.0;

  /// The chevron's slot at a row's end, with its gap from the source.
  static const chevronSize = 16.0;
  static const chevronSlot = AppSpacing.xs + chevronSize;
}

/// Collapsible list of web searches: neutral readable query text and a green
/// success or red failure icon (all engines/keys exhausted). Mirrors the
/// chat's "Thinking" panel. A page the user declined to open reads Declined,
/// grey, counted apart from the pages read (C67-6 A, owner, 2026-11-15), as
/// the MCP card shows a declined call; a page that failed to load is counted
/// in neither (CHAT-57.12 A).
///
/// Shared by chat and the dictionary's AI fallback, so both render the queries
/// the same way instead of the dictionary showing a bare row of chips.
class SearchesBlock extends StatelessWidget {
  const SearchesBlock({
    super.key,
    required this.searches,
    required this.fontSize,
  });

  final List<SearchEntry> searches;

  /// Follows the chat content font size (−2) rather than a fixed theme size.
  final double fontSize;

  /// Distinct turn count (multi-turn web search).
  int get _turnCount => searches.map((s) => s.turn).toSet().length;

  /// Queries grouped by their turn, in ascending turn order.
  Map<int, List<SearchEntry>> _byTurn() {
    final map = <int, List<SearchEntry>>{};
    for (final s in searches) {
      (map[s.turn] ??= []).add(s);
    }
    return Map.fromEntries(
      map.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // A declined page is the user's choice, not a failure.
    final anyFailed = searches.any((s) => !s.ok && !s.declined);
    final l10n = AppLocalizations.of(context);
    final pages = searches.where((s) => s.engine == 'web_fetch');
    // Only the pages read count as read: one that failed to load shows as
    // its red row and the card's red icon, and a card whose pages all
    // failed names no page (owner, 2026-11-28, CHAT-57.12 A).
    final read = pages.where((s) => s.ok && !s.declined).length;
    final declined = pages.where((s) => s.declined).length;
    final queryStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurface,
      fontSize: fontSize,
    );
    final headerStyle = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      fontSize: fontSize,
    );
    return Material(
      color: Colors.transparent,
      child: Theme(
        data: theme.copyWith(
          dividerColor: Colors.transparent,
          // Shrink the ExpansionTile header height so the centered header
          // text sits closer to the divider (less dead space).
          listTileTheme: theme.listTileTheme.copyWith(
            visualDensity: VisualDensity.compact,
            minVerticalPadding: 0,
          ),
        ),
        child: ExpansionTile(
          // Turn headings start at their rows' edge, not the tile's centre
          // (CHAT-33.1).
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          dense: true,
          minTileHeight: 32,
          tilePadding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 0,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          collapsedShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          childrenPadding: const EdgeInsets.only(
            left: AppSpacing.sm,
            right: AppSpacing.sm,
            bottom: AppSpacing.sm,
          ),
          // A header wider than its room wraps between words at full size,
          // the icon beside its first line (REG-247.1, DESIGN.md §7).
          title: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              FirstLineIcon(
                AppIcons.webSearch,
                style: headerStyle,
                size: 16,
                color: anyFailed
                    ? theme.colorScheme.error
                    : theme.colorScheme.outline,
              ),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  // The card's name, then what it did (owner, 2026-11-20,
                  // WEB-1 A): "Web access · 2 searches · 2 pages read".
                  [
                    l10n.chatWebAccess,
                    if (searches.any((s) => s.engine != 'web_fetch'))
                      l10n.chatSearchCount(
                        searches.where((s) => s.engine != 'web_fetch').length,
                      ),
                    if (read > 0) l10n.chatFetchCount(read),
                    if (declined > 0) l10n.chatFetchDeclinedCount(declined),
                  ].join(' · '),
                  style: headerStyle,
                ),
              ),
            ],
          ),
          children: [
            for (final entry in _byTurn().entries) ...[
              if (_turnCount > 1)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs, bottom: 2),
                  child: Text(
                    AppLocalizations.of(context).chatSearchTurn(entry.key),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.5,
                      fontSize: fontSize,
                    ),
                  ),
                ),
              for (final s in entry.value)
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: ReplyCardRow.minHeight,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          FirstLineIcon(
                            s.declined
                                ? AppIcons.keyBlocked
                                : s.ok
                                ? AppIcons.statusSuccess
                                : AppIcons.statusError,
                            style: queryStyle,
                            size: 14,
                            color: s.declined
                                ? theme.colorScheme.outline
                                : s.ok
                                ? AppColors.systemGreen
                                : theme.colorScheme.error,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Expanded(
                            child: Text(
                              s.query.isEmpty ? l10n.chatWeb : s.query,
                              style: queryStyle,
                            ),
                          ),
                          // A wrapped query never runs into the label.
                          const SizedBox(width: AppSpacing.sm),
                          Text(
                            s.declined
                                ? l10n.chatFetchDeclined
                                : s.engine.isEmpty
                                ? '—'
                                // A page the agent read, not a search engine.
                                : s.engine == 'web_fetch'
                                ? l10n.chatWeb
                                : SearchConfigRepo.engineLabel(s.engine),
                            style: theme.textTheme.labelSmall?.copyWith(
                              // The secondary grey: 4.5:1 on the light page
                              // (REG-267 line 12).
                              color: context.appSecondaryText,
                              fontSize: fontSize,
                            ),
                          ),
                          // The MCP rows' chevron slot, so the sources line up.
                          const SizedBox(width: ReplyCardRow.chevronSlot),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
