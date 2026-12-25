import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/list_search.dart';
import '../../../data/repos/session_repo.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_picker_sheet.dart';
import '../../../ui/widgets/beside_or_below.dart';
import '../../../ui/widgets/round_check.dart';
import '../../../ui/widgets/search_box.dart';
import '../../../ui/widgets/whole_words_text.dart';
import 'backup_flow.dart';

class BackupHistorySelection {
  const BackupHistorySelection(this.ids, this.textOnly);
  final Set<String> ids;
  final Set<String> textOnly;
}

Future<BackupHistorySelection?> showBackupHistoryPicker(
  BuildContext context, {
  required String title,
  required List<Map<String, dynamic>> entries,
  required Set<String> selected,
  required Set<String> textOnly,
  bool allowTextOnly = true,
}) => showAppPickerSheet<BackupHistorySelection>(
  context: context,
  builder: (_) => _BackupHistoryPicker(
    title: title,
    entries: entries,
    selected: selected,
    textOnly: textOnly,
    allowTextOnly: allowTextOnly,
  ),
);

class _BackupHistoryPicker extends StatefulWidget {
  const _BackupHistoryPicker({
    required this.title,
    required this.entries,
    required this.selected,
    required this.textOnly,
    required this.allowTextOnly,
  });
  final String title;
  final List<Map<String, dynamic>> entries;
  final Set<String> selected;
  final Set<String> textOnly;
  final bool allowTextOnly;

  @override
  State<_BackupHistoryPicker> createState() => _BackupHistoryPickerState();
}

class _BackupHistoryPickerState extends State<_BackupHistoryPicker> {
  /// The space between an item's title and its highlight's sides.
  static const double _titleInset = AppSpacing.md - 4;

  /// A filter chip's default padding above and below its label.
  static const double _chipPad = AppSpacing.sm;

  /// The divider under the search and its controls.
  static const double _dividerHeight = 1;

  late final _ids = {...widget.selected};
  late final _text = {...widget.textOnly};
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// How far an item's title highlight (its title and size lines, 4 px
  /// above and below) sits under the top of its row, the check's 48 px
  /// touch area, where it is shorter than that.
  static double _titleDrop(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    double line(TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: 'M', style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final highlight =
        line(theme.bodyLarge) + line(theme.bodySmall) + 2 * AppSpacing.xs;
    return math.max(0, (kMinInteractiveDimension - highlight) / 2);
  }

  int _bytes(Map<String, dynamic> entry) =>
      ((_text.contains('${entry['kind']}:${entry['id']}')
              ? entry['textBytes']
              : entry['bytes'])
          as int?) ??
      0;

  String _scope(Map<String, dynamic> entry) =>
      '${entry['kind']}:${entry['id']}';

  bool _hasMedia(Map<String, dynamic> entry) =>
      (entry['bytes'] as int? ?? 0) > (entry['textBytes'] as int? ?? 0);

  /// The row's title as shown: its own, or its kind's untitled label; a chat
  /// entry marked as a Workshop session is named as the Workshop names it
  /// (DATA-47.1).
  String _title(AppLocalizations l10n, Map<String, dynamic> entry) =>
      (entry['title'] as String? ?? '').isEmpty
      ? switch (entry['kind']) {
          'chat'
              when SessionKind.parse(entry['sessionKind'] as String?) ==
                  SessionKind.workshop =>
            l10n.workshopNewSessionTitle,
          'chat' => l10n.backupItemUntitledChat,
          'drawing' => l10n.backupItemUntitledDraw,
          _ => l10n.backupItemUntitledCall,
        }
      : entry['title'] as String;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // As the History drawers search: every word typed in the shown title,
    // in any order (XC-73.6 A).
    final filter = ListSearch(_search.text);
    final entries = widget.entries
        .where((e) => filter.matches([_title(l10n, e)]))
        .toList();
    final total = widget.entries
        .where((e) => _ids.contains(e['id']))
        .fold<int>(0, (sum, entry) => sum + _bytes(entry));
    final mediaEntries = widget.entries.where(_hasMedia);
    final allTextOnly = mediaEntries.every((e) => _text.contains(_scope(e)));
    final everything =
        widget.entries.isNotEmpty &&
        widget.entries.every((entry) => _ids.contains(entry['id']));
    // How far Select all's own padding reaches past the 8 px its circle is
    // placed with (DATA-46.6): the button moves out by it, and the gap after
    // it shrinks by it, so Text only for all still starts 8 px after the pill.
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final allPadding = SelectAllButton.padding(context);
    final allOut = (rtl ? allPadding.right : allPadding.left) - AppSpacing.sm;
    // Text only for all's outline 8 px under the search field and 16 px
    // over the first item (the layer rule, DESIGN.md §4), whatever its touch
    // area adds; Select all alone keeps its touch area there.
    final textOnlyChip = widget.allowTextOnly && mediaEntries.isNotEmpty;
    final chipSlack = textOnlyChip
        ? AppPickerSheet.chipSlack(context, padding: _chipPad)
        : null;
    final controlsPadding = EdgeInsets.only(
      left: AppSpacing.md + 5,
      top: chipSlack == null ? 0 : AppSpacing.sm - chipSlack,
      right: AppSpacing.md,
      // Under it the divider, then the item's own 8 px and its title's
      // highlight, centred on the check's 48 px.
      bottom: chipSlack == null
          ? 0
          : AppSpacing.md -
                chipSlack -
                _dividerHeight -
                AppSpacing.sm -
                _titleDrop(context),
    );
    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPickerHeader(title: widget.title),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: SearchBox(
            controller: _search,
            onChanged: (_) => setState(() {}),
          ),
        ),
        Padding(
          // Select all's circle centres on the items' circles and the search
          // icon, 40 px in, 8 px past the row's start (DATA-46.6): the
          // button keeps its own default padding (owner, 2026-11-15) and is
          // moved by the difference.
          padding: controlsPadding,
          child: Wrap(
            spacing: AppSpacing.sm - allOut,
            crossAxisAlignment: WrapCrossAlignment.center,
            runSpacing: AppSpacing.xs,
            children: [
              Transform.translate(
                offset: Offset(rtl ? allOut : -allOut, 0),
                child: SelectAllButton(
                  checked: everything,
                  label: l10n.historyPickerSelectAll,
                  onPressed: widget.entries.isEmpty
                      ? null
                      : () => setState(() {
                          if (everything) {
                            _ids.clear();
                          } else {
                            _ids.addAll(
                              widget.entries.map((e) => e['id'] as String),
                            );
                          }
                        }),
                ),
              ),
              if (textOnlyChip)
                FilterChip(
                  label: Text(l10n.backupTextOnlyAll),
                  selected: allTextOnly,
                  visualDensity: VisualDensity.standard,
                  onSelected: (value) => setState(() {
                    final scopes = mediaEntries.map(_scope);
                    if (value) {
                      _text.addAll(scopes);
                    } else {
                      _text.removeAll(scopes);
                    }
                  }),
                ),
            ],
          ),
        ),
        const Divider(height: _dividerHeight),
      ],
    );
    final actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: AppSpacing.sm,
      children: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.backupSelectionCancel),
        ),
        FilledButton(
          onPressed: () =>
              Navigator.pop(context, BackupHistorySelection(_ids, _text)),
          child: Text(l10n.backupSelectionApply),
        ),
      ],
    );
    final summary = Text(
      l10n.backupSelectionCountAndTotal(
        _ids.length,
        widget.entries.length,
        backupSize(total),
      ),
      style: Theme.of(context).textTheme.titleSmall,
    );
    final footer = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: LayoutBuilder(
            builder: (context, constraints) => constraints.maxWidth >= 440
                ? Row(
                    children: [
                      Expanded(child: summary),
                      const SizedBox(width: AppSpacing.sm),
                      actions,
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      summary,
                      const SizedBox(height: AppSpacing.sm),
                      actions,
                    ],
                  ),
          ),
        ),
      ],
    );
    final rows = SliverChildBuilderDelegate(
      (context, index) => index.isOdd
          ? const Divider(height: 1)
          : _entry(entries[index ~/ 2], l10n),
      childCount: entries.isEmpty ? 0 : entries.length * 2 - 1,
    );
    // A search that matches nothing is not an empty history.
    final empty = Center(
      child: Text(
        widget.entries.isEmpty
            ? l10n.historyPickerEmpty
            : l10n.historyNoMatches,
      ),
    );
    // The text scale at the rows' title size.
    final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 360 * textScale) {
          // A keyboard-height sheet, or one under 360 px times the text scale
          // (large text on a phone, DATA-44), can't reserve a fixed header
          // and footer and still show a row: keep every control, including
          // Apply/Cancel, in the same scroll view.
          return CustomScrollView(
            slivers: [
              SliverToBoxAdapter(child: header),
              if (entries.isEmpty)
                SliverToBoxAdapter(child: empty)
              else
                SliverList(delegate: rows),
              SliverToBoxAdapter(child: footer),
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(
              child: entries.isEmpty
                  ? empty
                  : CustomScrollView(slivers: [SliverList(delegate: rows)]),
            ),
            footer,
          ],
        );
      },
    );
  }

  Widget _entry(Map<String, dynamic> entry, AppLocalizations l10n) {
    final id = entry['id'] as String;
    final scope = '${entry['kind']}:$id';
    final selected = _ids.contains(id);
    final textOnly = _text.contains(scope);
    final theme = Theme.of(context);
    void toggle() => setState(() => selected ? _ids.remove(id) : _ids.add(id));
    final title = Text(_title(l10n, entry), style: theme.textTheme.bodyLarge);
    final size = Text(
      '${backupSize(_bytes(entry))}'
      '${textOnly && _hasMedia(entry) ? ' · ${l10n.backupAttachmentsOmitted}' : ''}',
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    // The title's highlight is a 10 px rounded rectangle with the menus' and
    // text buttons' 12 px inside it on each side, so the text never touches
    // its edge (owner, 2026-11-15).
    final label = InkWell(
      onTap: toggle,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: _titleInset,
          vertical: AppSpacing.xs,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [title, size],
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          MergeSemantics(
            child: Semantics(
              checked: selected,
              child: IconButton(
                tooltip: _title(l10n, entry),
                onPressed: toggle,
                icon: RoundCheck(checked: selected),
              ),
            ),
          ),
          Expanded(
            child: widget.allowTextOnly && selected && _hasMedia(entry)
                // Text only goes under the title where a word of the title
                // wouldn't fit beside it (DATA-45).
                ? BesideOrBelow(
                    longestWord:
                        [title, size].fold(
                          0.0,
                          (longest, line) => math.max(
                            longest,
                            WholeWordsText.longestWord(
                              context,
                              line.data!,
                              style: line.style,
                            ),
                          ),
                        ) +
                        2 * _titleInset,
                    lead: label,
                    trail: FilterChip(
                      label: Text(l10n.backupTextOnlyShort),
                      selected: textOnly,
                      visualDensity: VisualDensity.standard,
                      onSelected: (value) => setState(
                        () => value ? _text.add(scope) : _text.remove(scope),
                      ),
                    ),
                  )
                : label,
          ),
        ],
      ),
    );
  }
}
