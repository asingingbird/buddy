import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/fuzzy.dart';
import '../../l10n/app_localizations.dart';
import '../../services/fonts/system_fonts.dart';
import '../../services/settings/ui_font_provider.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/min_row_height.dart';
import '../../ui/widgets/search_box.dart';
import 'widgets/settings_section.dart';

/// A font picker's answer: the chosen family, null for the system's.
typedef FontPick = ({String? family});

/// Raises the font picker: System default, then the device's families that
/// can draw the app's language A→Z, the applied one ticked. Null when
/// dismissed.
Future<FontPick?> showFontPicker(BuildContext context) =>
    showAppPickerSheet<FontPick>(
      context: context,
      builder: (_) => const FontPickerSheet(),
    );

/// The text style of the system's own font, for its row: the platform's
/// typography with the system CJK list, as the theme draws with no font
/// chosen.
TextStyle? _systemStyle(BuildContext context, TextStyle? base) {
  final platform = Typography.material2021(
    platform: Theme.of(context).platform,
  ).black.bodyLarge;
  return base?.copyWith(
    fontFamily: platform?.fontFamily,
    fontFamilyFallback: AppTypography.systemFallback,
  );
}

/// Settings → General → Font: the chosen font, drawn in itself (owner,
/// 2026-11-14: "there should be only one font picker").
class FontSettingsCard extends ConsumerWidget {
  const FontSettingsCard({super.key});

  Future<void> _pickFont(BuildContext context, WidgetRef ref) async {
    final picked = await showFontPicker(context);
    if (picked == null) return;
    await ref.read(uiFontFamilyProvider.notifier).set(picked.family);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final state = ref.watch(uiFontStateProvider);
    final titleStyle = Theme.of(context).listTileTheme.titleTextStyle;
    final family = state.family;
    // 72 px or more where its grey line wraps (a font that isn't
    // installed), its highlight filling the row (owner, 2026-11-28,
    // SET-54.2 A).
    return SettingsCard(
      child: FilledMinRow(
        onTap: () => _pickFont(context, ref),
        tile: ListTile(
          key: const ValueKey('font-setting'),
          title: Text(
            family ?? l10n.fontSystemDefault,
            style: family == null || state.familyMissing
                ? _systemStyle(context, titleStyle)
                : titleStyle?.copyWith(fontFamily: family),
          ),
          subtitle: Text(
            family != null && state.familyMissing
                ? l10n.fontMissing(family)
                : l10n.fontHint,
          ),
          trailing: const Icon(AppIcons.chevron),
        ),
      ),
    );
  }
}

/// The font picker's content: search, System default, then the device's
/// families A→Z that can draw the app's language ([SystemFont.supports]:
/// Latin letters in English, Chinese letters in Chinese), each name drawn in
/// its own font, the applied one ticked (System default for none).
class FontPickerSheet extends ConsumerStatefulWidget {
  const FontPickerSheet({super.key});

  @override
  ConsumerState<FontPickerSheet> createState() => _FontPickerSheetState();
}

class _FontPickerSheetState extends ConsumerState<FontPickerSheet> {
  String _query = '';

  /// The family ticked (null: System default): the applied one, read live,
  /// so a stored font this opening lists again is ticked once it applies
  /// (REG-263 line 16). Kept once a row is chosen, so the closing sheet's
  /// tick stays put while the choice applies.
  String? _ticked;
  bool _chosen = false;

  void _choose(String? family) {
    _chosen = true;
    Navigator.of(context).pop<FontPick>((family: family));
  }

  /// The page that scrolls as one where the list has no room of its own.
  final _page = ScrollController();

  /// Keeps the search field, its text and its focus as it moves between the
  /// folded and the full layout.
  final _searchKey = GlobalKey();

  /// A row's least height, and the least room the list keeps under the title
  /// and search before they scroll as one.
  static const double _rowMinHeight = 48;

  @override
  void initState() {
    super.initState();
    // A font installed while Buddy runs is listed (and, if it was stored but
    // missing, applied) without a restart; the last list shows meanwhile.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      SystemFonts.forget();
      ref.invalidate(systemFontsProvider);
    });
  }

  @override
  void dispose() {
    _page.dispose();
    super.dispose();
  }

  /// [fonts] matching the search, best first, else in their A→Z order.
  List<SystemFont> _matches(List<SystemFont> fonts) {
    final query = _query.trim();
    if (query.isEmpty) return fonts;
    final scored = <(int, int, SystemFont)>[];
    for (final (i, font) in fonts.indexed) {
      final score = fuzzyScore(query, font.family);
      if (score != null) scored.add((score, i, font));
    }
    scored.sort((a, b) {
      final score = b.$1.compareTo(a.$1);
      return score != 0 ? score : a.$2.compareTo(b.$2);
    });
    return [for (final entry in scored) entry.$3];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final language = Localizations.localeOf(context).languageCode;
    final listed = ref.watch(systemFontsProvider);
    if (!_chosen) _ticked = ref.watch(uiFontStateProvider).applied.family;
    final all = listed.value ?? const <SystemFont>[];
    final fonts = _matches([
      for (final font in all)
        if (font.supports(language)) font,
    ]);
    final query = _query.trim();
    final systemLabel = l10n.fontSystemDefault;
    final showSystem = query.isEmpty || fuzzyScore(query, systemLabel) != null;
    final base = theme.textTheme.bodyLarge;
    final fallback = base?.fontFamilyFallback;
    final rows = <Widget Function()>[
      if (showSystem)
        () => _row(
          key: const ValueKey('font-row:system'),
          label: systemLabel,
          style: _systemStyle(context, base),
          selected: _ticked == null,
          onTap: () => _choose(null),
        ),
      if (listed.isLoading && !listed.hasValue)
        () => const Padding(
          padding: EdgeInsets.all(AppSpacing.lg),
          child: Center(child: CircularProgressIndicator()),
        ),
      if (listed.hasError && !listed.isLoading)
        () => Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Text(
            l10n.fontListFailed,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      // Why System default stands alone: on stock Android in Chinese the
      // system's Chinese fonts have no name to pick (owner, 2026-11-15,
      // REG-263.18 A).
      if (listed.hasValue && !listed.hasError && query.isEmpty && fonts.isEmpty)
        () => Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Text(
            l10n.fontNoneForLanguage,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      for (final font in fonts)
        () => _row(
          key: ValueKey('font-row:${font.family}'),
          label: font.family,
          style: base?.copyWith(
            fontFamily: font.family,
            fontFamilyFallback: fallback,
          ),
          selected: _ticked == font.family,
          onTap: () => _choose(font.family),
        ),
    ];
    final noMatch = query.isNotEmpty && rows.isEmpty;
    final folded = AppPickerSheet.keyboardFoldOf(context);
    final search = Padding(
      key: _searchKey,
      padding: AppPickerSheet.searchPadding(folded: folded),
      child: SearchBox(
        compact: folded,
        onChanged: (value) => setState(() => _query = value),
      ),
    );
    Widget list() => noMatch
        ? Center(child: Text(l10n.fontNoMatch))
        : ListView.builder(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            itemCount: rows.length,
            itemBuilder: (context, i) => rows[i](),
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
          SliverToBoxAdapter(child: AppPickerHeader(title: l10n.fontSection)),
          SliverToBoxAdapter(child: search),
          AppPickerSheet.fillOrScroll(
            _rowMinHeight,
            list,
            () => noMatch
                ? SliverToBoxAdapter(
                    child: Center(child: Text(l10n.fontNoMatch)),
                  )
                : SliverList.builder(
                    itemCount: rows.length,
                    itemBuilder: (context, i) => rows[i](),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row({
    required Key key,
    required String label,
    required TextStyle? style,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Semantics(
      key: key,
      button: true,
      selected: selected,
      label: label,
      // Its own tap, as the InkWell's is excluded with the row's text: a
      // screen reader's activation chooses the font (SET-45 line 1).
      onTap: onTap,
      excludeSemantics: true,
      child: InkWell(
        // The list rows' 16 px highlight, as ListTile rows have from the
        // theme (owner, 2026-11-15, R1 A).
        borderRadius: BorderRadius.circular(AppRadius.md),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _rowMinHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: style,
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
    );
  }
}
