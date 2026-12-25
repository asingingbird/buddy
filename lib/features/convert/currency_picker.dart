import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/fuzzy.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/search_box.dart';
import 'convert_controller.dart';
import 'currency_catalog.dart';
import 'currency_identity.dart';
import 'currency_info.dart';

/// The same live, persistent pin list is used by both From and To sheets.
class CurrencyPicker extends ConsumerStatefulWidget {
  const CurrencyPicker({super.key, required this.value});
  final String value;

  @override
  ConsumerState<CurrencyPicker> createState() => _CurrencyPickerState();
}

class _CurrencyPickerState extends ConsumerState<CurrencyPicker> {
  String _query = '';

  /// The page that scrolls as one where the list has no room of its own; the
  /// list keeps the sheet's primary scroll.
  final _page = ScrollController();

  /// Keeps the search field, its text and its focus (so the keyboard) as it
  /// moves between the folded and the full layout.
  final _searchKey = GlobalKey();

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  List<String> _matches(List<String> catalog, AppLocalizations l10n) {
    final scored = <(int, int, String)>[];
    for (final (i, code) in catalog.indexed) {
      int? best;
      for (final term in currencyInfoOf(code).searchTerms(l10n)) {
        final score = fuzzyScore(_query.trim(), term);
        if (score != null && (best == null || score > best)) best = score;
      }
      if (best != null) scored.add((best, i, code));
    }
    scored.sort((a, b) {
      final score = b.$1.compareTo(a.$1);
      return score != 0 ? score : a.$2.compareTo(b.$2);
    });
    return [for (final entry in scored) entry.$3];
  }

  Widget _heading(String label) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.md,
      AppSpacing.sm,
      AppSpacing.md,
      AppSpacing.xs,
    ),
    child: Text(
      label,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final prefs = ref.watch(convertPrefsProvider);
    final catalog = ref.watch(currencyCatalogProvider);
    final pins = prefs.currencyPins.where(catalog.contains).toList();
    final searching = _query.trim().isNotEmpty;
    final visible = searching
        ? _matches(catalog, l10n)
        : catalog.where((code) => !pins.contains(code)).toList();
    // As the model picker: while a short on-screen keyboard is up (a phone on
    // its side) the title folds and the search field is drawn compact at the
    // sheet's top, the results under it; all return when it closes. Else the
    // title and search stay above the list while they leave it a row, and
    // everything scrolls as one page where they don't (XC-50.9).
    final folded = AppPickerSheet.keyboardFoldOf(context);
    final search = Padding(
      key: _searchKey,
      padding: AppPickerSheet.searchPadding(folded: folded),
      child: SearchBox(
        compact: folded,
        onChanged: (value) => setState(() => _query = value),
      ),
    );
    final rows = [
      if (!searching && pins.isNotEmpty) ...[
        _heading(l10n.convertCurrencyPinned),
        for (final code in pins) _row(code, prefs, l10n),
      ],
      if (!searching && pins.isNotEmpty) _heading(l10n.convertCurrencyAll),
      for (final code in visible) _row(code, prefs, l10n),
    ];
    final noMatch = searching && visible.isEmpty;
    Widget list() => noMatch
        ? Center(child: Text(l10n.convertCurrencyNoMatch))
        : ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: rows,
          );
    if (folded) {
      return CustomScrollView(
        primary: false,
        slivers: [
          SliverToBoxAdapter(child: search),
          SliverFillRemaining(child: list()),
        ],
      );
    }
    return Scrollbar(
      controller: _page,
      child: CustomScrollView(
        controller: _page,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        slivers: [
          SliverToBoxAdapter(
            child: AppPickerHeader(title: l10n.convertCurrencyTab),
          ),
          SliverToBoxAdapter(child: search),
          AppPickerSheet.fillOrScroll(
            _rowMinHeight,
            list,
            () => noMatch
                ? SliverToBoxAdapter(
                    child: Center(child: Text(l10n.convertCurrencyNoMatch)),
                  )
                : SliverList.list(children: rows),
          ),
        ],
      ),
    );
  }

  /// A currency row's least height, and the least room the list keeps under
  /// the title and search before the three scroll as one.
  static const double _rowMinHeight = 64;

  Widget _row(String code, ConvertPrefs prefs, AppLocalizations l10n) {
    final info = currencyInfoOf(code);
    final name = info.currencyNames[l10n.localeName.startsWith('zh') ? 1 : 0];
    final region = info.subtitle(l10n);
    final pinned = prefs.currencyPins.contains(code);
    final selected = code == widget.value;
    final theme = Theme.of(context);
    void choose() => Navigator.of(context).pop(code);
    // The pin is a sibling of the selecting InkWell: it never selects/dismisses.
    return Padding(
      key: ValueKey('currency-row-$code'),
      padding: const EdgeInsets.only(left: AppSpacing.md, right: AppSpacing.sm),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              button: true,
              selected: selected,
              label: l10n.convertCurrencyRowSpoken(code, name, region),
              // Its own tap, as the InkWell's is excluded with the row's
              // text: a screen reader's activation chooses the currency
              // (TOOLS-46, as SET-45 line 1).
              onTap: choose,
              excludeSemantics: true,
              child: InkWell(
                // The list rows' 16 px highlight, as ListTile rows have from
                // the theme (owner, 2026-11-15, R1 A).
                borderRadius: BorderRadius.circular(AppRadius.md),
                onTap: choose,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: _rowMinHeight),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.sm,
                    ),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 32,
                          child: Center(child: CurrencyIdentity(code)),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                '$code · $name',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium,
                              ),
                              const SizedBox(height: AppSpacing.xs),
                              Text(
                                region,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        SizedBox(
                          width: 24,
                          child: selected
                              ? Icon(
                                  AppIcons.statusCheck,
                                  color: theme.colorScheme.primary,
                                )
                              : null,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          IconButton(
            key: ValueKey('currency-pin-$code'),
            constraints: const BoxConstraints.tightFor(
              width: kIconButtonHighlight,
              height: kIconButtonHighlight,
            ),
            tooltip: pinned
                ? l10n.convertCurrencyUnpin(code)
                : l10n.convertCurrencyPin(code),
            color: pinned
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurfaceVariant,
            icon: Icon(pinned ? AppIcons.pinned : AppIcons.pin),
            onPressed: prefs.loaded
                ? () {
                    ref
                        .read(convertPrefsProvider.notifier)
                        .update(
                          (current) => current.copyWith(
                            currencyPins: List<String>.unmodifiable([
                              for (final pin in current.currencyPins)
                                if (pin != code) pin,
                              if (!current.currencyPins.contains(code)) code,
                            ]),
                          ),
                        );
                  }
                : null,
          ),
        ],
      ),
    );
  }
}
