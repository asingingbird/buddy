import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/dictionary/recent_lookup_retention.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_switch.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/book_flip_loader.dart';
import '../../../ui/widgets/copy_button.dart';
import '../../../ui/widgets/error_presenter.dart';
import '../../../ui/widgets/fold_card.dart';
import '../../../ui/widgets/pill_list_editor.dart';
import '../../../ui/widgets/recently_card.dart';
import '../../report/content_report.dart';
import '../../translate/translate_read_aloud.dart';
import '../../translate/translate_settings.dart' show TranslateLang;
import '../dictionary_controller.dart';
import '../explore_panel_controller.dart';

/// The lookup tool's idle panel: recent lookups to jump back to, and a
/// sentence-of-the-day card.
///
/// Replaces a bare "Type a word to explore." line — the tool's main surface was
/// empty until the user typed, hiding both their own history and the fact that
/// the dictionary can teach something unprompted.
class ExplorePanel extends ConsumerWidget {
  const ExplorePanel({super.key, required this.onPick});

  /// Looks a word up (tapping a recent chip).
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recents = ref.watch(recentLookupsProvider);
    final recentsCtl = ref.read(recentLookupsProvider.notifier);
    final hasAi = ref.watch(dictionaryModelProvider)?.isNotEmpty ?? false;
    final l10n = AppLocalizations.of(context);
    return ListView(
      // The page's 16 px edge, as the search field and Lookup's results
      // (owner, 2026-11-11, TOOLS-38.2); the first card 16 px under the field
      // (the layer rule, DESIGN.md §4).
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        if (recents.isNotEmpty) ...[
          // In the card Weather's Recently used has (owner, 2026-11-24); its
          // pencil raises the shared pill editor (owner, 2026-11-20).
          RecentlyCard(
            title: l10n.dictionaryRecent,
            editTooltip: l10n.dictionaryEditRecent,
            onEdit: () => _editRecents(context),
            pillSlack: RecentlyPill.rowSlack(context),
            children: [
              for (final w in recents)
                // Weather's Recently used pill: a word or phrase wider than
                // the card wraps between words and its pill grows taller
                // (owner, 2026-11-25, TOOLS-48 line 4 A), drawn as Weather's
                // grey ones (owner, 2026-11-25, its follow-up); a pinned one
                // carries the small pin in its corner, and says Pinned
                // (PILL-1 B).
                RecentlyPill(
                  label: w,
                  pinned: recentsCtl.isPinned(w),
                  onTap: () => onPick(w),
                ),
            ],
          ),
          // Cards 16 apart, as Weather's.
          if (hasAi) const SizedBox(height: AppSpacing.md),
        ],
        if (hasAi) const _SentenceOfTheDayCard(),
        if (recents.isEmpty) ...[
          const SizedBox(height: AppSpacing.xl),
          Center(
            // Centred lines once it wraps (owner, 2026-11-11, XC-49).
            child: Text(
              AppLocalizations.of(context).dictionaryExploreHint,
              textAlign: TextAlign.center,
              style: AppTypography.body(
                context,
              ).copyWith(color: context.appSecondaryText),
            ),
          ),
        ],
      ],
    );
  }
}

/// Lookup's recent words in the shared pill editor: reorder, pin, remove.
Future<void> _editRecents(BuildContext context) => showPillListEditorSheet(
  context,
  title: AppLocalizations.of(context).dictionaryEditRecent,
  builder: (_) => Consumer(
    builder: (context, ref, _) {
      final words = ref.watch(recentLookupsProvider);
      final ctl = ref.read(recentLookupsProvider.notifier);
      return PillListEditor(
        items: [
          for (final w in words)
            PillListItem(
              id: recentLookupKey(w),
              label: w,
              pinned: ctl.isPinned(w),
            ),
        ],
        closeWhenEmpty: true,
        onReorder: (order) => ctl.reorder(order.cast<String>()),
        onPinnedChanged: (id, _) => ctl.togglePin(id as String),
        onRemove: (id) => ctl.remove(id as String),
      );
    },
  ),
);

/// A foldable, refreshable sentence-of-the-day card — uses the shared [FoldCard]
/// so it matches the Forms & Synonyms card exactly.
class _SentenceOfTheDayCard extends ConsumerWidget {
  const _SentenceOfTheDayCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(dailySentenceProvider);
    // Roll over at LOCAL midnight even if the app was left open (build() runs
    // once per provider lifetime, so it can't notice the day changing). After
    // this frame: a new day invalidates the provider, which must not happen
    // while the widget tree is building.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) {
        ref.read(dailySentenceProvider.notifier).ensureFresh();
      }
    });
    final pending = async.isLoading;
    final ctl = ref.read(dailySentenceProvider.notifier);
    // While loading, build() may not have read the stored switch yet; show
    // it as on (the default) until it has.
    final enabled = pending || ctl.enabled;
    final l10n = AppLocalizations.of(context);
    return FoldCard(
      title: l10n.dictionaryDailySentence,
      pending: pending,
      initiallyExpanded: true,
      // No refresh while off: there is nothing to regenerate.
      refresh: enabled
          ? FoldCardRefresh(
              tooltip: l10n.dictionaryDailySentenceRefresh,
              onRefresh: ctl.refresh,
              onStop: ctl.stop,
            )
          : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // The switch's label names it; the tooltip read too, VoiceOver
          // would say it twice (XC-71 line 3, as XC-70 line 15).
          Tooltip(
            message: l10n.dictionaryDailySentenceToggle,
            excludeFromSemantics: true,
            child: AppSwitch(
              label: l10n.dictionaryDailySentenceToggle,
              value: enabled,
              onChanged: ctl.setEnabled,
              activeTrackColor: Theme.of(context).colorScheme.primary,
            ),
          ),
        ],
      ),
      child: _body(
        context,
        pending,
        async.asData?.value,
        ctl.miss,
        ctl.error,
        ctl.refresh,
        onReport: () => _report(context, ctl, async.asData?.value?.modelRef),
        onShow: () => ctl.setHidden(false),
      ),
    );
  }

  /// Opens Report for the sentence: who wrote it, where its provider takes
  /// reports, and Hide.
  static Future<void> _report(
    BuildContext context,
    DailySentenceController ctl,
    String? modelRef,
  ) async {
    final hide = await showContentReportDialog(
      context,
      content: ReportedContent.result,
      modelRef: modelRef,
    );
    if (hide) await ctl.setHidden(true);
  }

  Widget _body(
    BuildContext context,
    bool pending,
    DailySentence? s,
    DailySentenceMiss? miss,
    Object? error,
    VoidCallback onRetry, {
    required VoidCallback onReport,
    required VoidCallback onShow,
  }) {
    if (pending) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Center(
          child: BookFlipLoader(
            caption: AppLocalizations.of(
              context,
            ).dictionaryDailySentenceLoading,
            showCaption: false,
          ),
        ),
      );
    }
    if (error != null) {
      return SharedErrorPanel(
        error: error,
        onRetry: onRetry,
        // Lookup's own advice, not Chat's (XC-66.2 A).
        errorContext: ErrorContext.tool,
      );
    }
    if (s == null) {
      // Distinguish "not configured" from "the call failed" — telling someone to
      // set a model they already set sends them to Settings for nothing.
      final text = switch (miss) {
        DailySentenceMiss.stopped => AppLocalizations.of(
          context,
        ).toolsScribeStopped,
        DailySentenceMiss.disabled => AppLocalizations.of(
          context,
        ).dictionaryDailySentenceOff,
        DailySentenceMiss.noModel => '',
        _ => AppLocalizations.of(context).dictionaryDailySentenceFailed,
      };
      return Text(
        text,
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: context.appSecondaryText),
      );
    }
    if (s.hidden) {
      return HiddenContentLine(
        content: ReportedContent.result,
        onShow: onShow,
        onCard: true,
      );
    }
    // The line, its Chinese right under it so the two read as one passage,
    // and only then who wrote it; Report under it all, as under Lookup's AI
    // answer.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SelectableText(
          s.en,
          style: Theme.of(context).textTheme.bodyLarge,
          contextMenuBuilder: appTextContextMenu,
        ),
        if (s.zh.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          SelectableText(
            s.zh,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: context.appSecondaryText),
            contextMenuBuilder: appTextContextMenu,
          ),
        ],
        if (s.author.isNotEmpty || s.source.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          // The model names the source; it is not checked against the work,
          // so the line says so instead of presenting it as verified.
          Tooltip(
            message: AppLocalizations.of(
              context,
            ).dictionaryDailySentenceUnverified,
            child: SelectableText(
              '— ${[s.author, s.source].where((p) => p.isNotEmpty).join(', ')}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: context.appSecondaryText,
                fontStyle: FontStyle.italic,
              ),
              contextMenuBuilder: appTextContextMenu,
            ),
          ),
        ],
        // The Report box on the sentence's edge, as under a Chat reply
        // (owner, 2026-11-11, TOOLS-38.6); Copy (the English and Chinese
        // lines) and Read (the English line, with its own Stop) before it,
        // as under Lookup's AI answer (owner, 2026-11-25, XC-70.9 A).
        MessageActions(
          edge: MessageActionsEdge.start,
          children: [
            CopyButton(text: s.zh.isEmpty ? s.en : '${s.en}\n${s.zh}'),
            TranslateReadAloud(text: s.en, localeId: TranslateLang.en.name),
            MessageActionButton(
              icon: AppIcons.report,
              label: AppLocalizations.of(context).actionReport,
              onPressed: onReport,
            ),
          ],
        ),
      ],
    );
  }
}
