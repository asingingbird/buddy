import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/rendering.dart'
    show
        BoxHitTestResult,
        ContainerBoxParentData,
        ContainerRenderObjectMixin,
        RenderBoxContainerDefaultsMixin;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../data/repos/repos_provider.dart';
import '../../../data/repos/saved_words_repo.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/dictionary/youdao_dictionary_service.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/text/flag_text.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/book_flip_loader.dart';
import '../../../ui/widgets/copy_button.dart';
import '../../../ui/widgets/fold_card.dart';
import '../../../ui/widgets/recently_card.dart';
import '../../report/content_report.dart';
import '../dictionary_entry.dart';
import '../pos_order.dart';
import '../saved_word_removals.dart';

/// The full lookup content for one word (headword, pronunciation, save star,
/// English + Chinese meanings, phrases, examples), rendered as a reusable card.
///
/// Extracted from the dictionary screen so both the live lookup result AND the
/// saved-words "card view" render identical content. Pure presentation: the
/// caller supplies the [entry] and the play/phrase callbacks.
class YoudaoResultCard extends ConsumerWidget {
  const YoudaoResultCard({
    super.key,
    required this.entry,
    required this.onPlayUrl,
    required this.onPhrase,
    this.enrichPending = false,
    this.enrichStopped = false,
    this.showEnrichment = true,
    this.onEnrichRefresh,
    this.onEnrichStop,
    this.onRestorePreviousEnrichment,
    this.onEnrichReport,
    this.onEnrichShow,
  });

  final YoudaoEntry entry;
  final Future<bool> Function(String url) onPlayUrl;
  final ValueChanged<String> onPhrase;

  /// True while the background enrichment call is still in flight, so the
  /// Forms & Synonyms card shows its page-flip animation when unfolded.
  final bool enrichPending;

  /// True when that call was stopped before it gave a block, so the card says
  /// Stopped where it would say the word has none.
  final bool enrichStopped;
  final bool showEnrichment;

  /// Re-asks the model for the Forms & Synonyms content, ignoring the cache.
  /// Null hides the refresh button (e.g. the saved-words viewer).
  final VoidCallback? onEnrichRefresh;

  /// Cancels enrichment from the card's refresh slot.
  final VoidCallback? onEnrichStop;

  /// Set only after a FAILED retry, to offer the previous block back.
  final VoidCallback? onRestorePreviousEnrichment;

  /// Opens Report for the Forms & Synonyms block (the flag under it). Null
  /// leaves the flag out: Saved words shows the block without one.
  final VoidCallback? onEnrichReport;

  /// Shows a hidden block again (Show on the line in its place). Null leaves
  /// a hidden block shown, for a caller with no Hide.
  final VoidCallback? onEnrichShow;

  /// The card's spacing, one rule measured on what is drawn (an outline, a
  /// pill's outline, an example's rule, a row's highlight, a line of text)
  /// in Lookup's result, Saved words' cards and what follows them (owner,
  /// 2026-12-01: "the padding between each section is not consistent, some
  /// too large some too small, we need to rearrange that"): its sections
  /// (the headword with its pronunciation, the English and Chinese meanings,
  /// Phrases, Examples, Forms & synonyms, then Sources) stand [sectionGap]
  /// apart, the layer rule's 16 px between content items and Lookup's
  /// 16 px between cards (DESIGN.md §4); a heading stands [headingGap] over
  /// its content and items inside a section [itemGap] apart, the layer
  /// rule's 8 px between stacked layers and the pills' 8 (ROWS-1 B); no
  /// item keeps room below itself that would add to the gap after it.
  static const double sectionGap = AppSpacing.md;
  static const double headingGap = AppSpacing.sm;
  static const double itemGap = AppSpacing.sm;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pron = entry.ipaUs ?? entry.ipaUk ?? entry.pinyin;
    // Structured (pos, text) pairs so the part-of-speech renders as a separate
    // tag, not concatenated into the meaning text. English senses carry a real
    // `pos`; the Chinese `ec.trs` gloss lines bake POS into the text, so parse
    // it out (parsePosPrefix) to give them the SAME styled tag.
    final enDefs = <(String?, String)>[
      for (final e in entry.entries)
        if (e.definitionEn != null && e.definitionEn!.isNotEmpty)
          (e.pos, e.definitionEn!),
    ];
    final zhDefs = <(String?, String)>[
      for (final e in entry.entries)
        if (e.definitionZh != null && e.definitionZh!.isNotEmpty)
          (e.pos, e.definitionZh!),
      for (final d in entry.definitions) parsePosPrefix(d),
    ];
    // Order both sections by the canonical POS order (n., v., adj., …), stable
    // within the same POS so the source's relative order is preserved.
    _sortByPos(enDefs);
    _sortByPos(zhDefs);

    // The headword of a Japanese entry (kana in the word or a sense) takes
    // the Japanese fonts, even when it is all kanji; elsewhere only text with
    // kana does ([_japaneseWhereKana]). The card's own labels keep the theme's
    // font.
    final isJa =
        AppTypography.isJapaneseText(entry.word) ||
        entry.definitions.any(AppTypography.isJapaneseText);

    return Builder(
      builder: (context) {
        // How far the Phrases pills' 48 px touch areas reach past their
        // outlines: the gaps around them are measured on the outlines.
        final pillSlack = RecentlyPill.rowSlack(context);
        final content = SelectionArea(
          contextMenuBuilder: appSelectionContextMenu,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Header: headword + pronounce + save star.
              HeadwordHeader(
                entry.word,
                japanese: isJa,
                actions: [
                  SaveWordStar(
                    word: entry.word,
                    direction: entry.direction.name,
                    enrichment: entry.enrichment,
                  ),
                ],
                below: Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.sm),
                  child: !entry.isPhrase
                      ? _buildPronunciation(context, pron)
                      : pron != null && pron.isNotEmpty
                      ? Text(
                          pron,
                          style: AppTypography.body(
                            context,
                          ).copyWith(color: context.appSecondaryText),
                        )
                      : null,
                ),
              ),
              if (enDefs.isNotEmpty) ...[
                const SizedBox(height: sectionGap),
                _DefSection(
                  title: AppLocalizations.of(context).dictionarySectionEnglish,
                  defs: enDefs,
                ),
              ],
              if (zhDefs.isNotEmpty) ...[
                const SizedBox(height: sectionGap),
                _DefSection(
                  title: AppLocalizations.of(context).dictionarySectionChinese,
                  defs: zhDefs,
                ),
              ],
              if (entry.phrases.isNotEmpty) ...[
                const SizedBox(height: sectionGap),
                Text(
                  AppLocalizations.of(context).dictionaryPhrases,
                  style: AppTypography.controlLabel(context).copyWith(
                    fontWeight: FontWeight.w600,
                    color: context.appSecondaryText,
                  ),
                ),
                // To the pills' outlines: their touch areas reach the rest.
                SizedBox(height: math.max(0, headingGap - pillSlack)),
                // Recently looked up's pills: a phrase too long for one line
                // wraps between words and its pill grows taller, rather than
                // fading at a chip's edge (owner, 2026-11-30, TOOLS-54.1 A;
                // XC-45.12), its rows 8 px apart on their outlines, as there.
                // Buttons, so outside the entry's selection: a pill's label
                // can't be laid out as selectable text.
                SelectionContainer.disabled(
                  child: RecentlyPillWrap(
                    pillSlack: pillSlack,
                    children: [
                      for (final p in entry.phrases)
                        RecentlyPill(
                          label: p.head,
                          pinned: false,
                          japanese: AppTypography.isJapaneseText(p.head),
                          onTap: () => onPhrase(p.head),
                        ),
                    ],
                  ),
                ),
              ],
              if (entry.examples.isNotEmpty) ...[
                SizedBox(
                  height: _after(
                    sectionGap,
                    entry.phrases.isNotEmpty,
                    pillSlack,
                  ),
                ),
                Text(
                  AppLocalizations.of(context).dictionaryExamples,
                  style: AppTypography.controlLabel(context).copyWith(
                    fontWeight: FontWeight.w600,
                    color: context.appSecondaryText,
                  ),
                ),
                const SizedBox(height: headingGap),
                for (final (i, ex) in entry.examples.indexed) ...[
                  if (i > 0) const SizedBox(height: itemGap),
                  _ExampleTile(ex: ex),
                ],
              ],
              // AI-only learning extras are hidden in dictionary-only mode.
              if (showEnrichment && !entry.isPhrase) ...[
                SizedBox(
                  height: _after(
                    sectionGap,
                    entry.phrases.isNotEmpty && entry.examples.isEmpty,
                    pillSlack,
                  ),
                ),
                _FoldCard(
                  title: AppLocalizations.of(context).dictionaryFormsSynonyms,
                  enrichment: entry.enrichment,
                  pending: enrichPending,
                  stopped: enrichStopped,
                  onRefresh: onEnrichRefresh,
                  onStop: onEnrichStop,
                  onRestorePrevious: onRestorePreviousEnrichment,
                  onReport: onEnrichReport,
                  onShow: onEnrichShow,
                  onWordTap: onPhrase,
                ),
              ],
            ],
          ),
        );
        return content;
      },
    );
  }

  /// [gap] after the section above, measured from its drawn bottom: the
  /// Phrases pills' outlines stand [pillSlack] over the wrap's bottom
  /// ([afterPills]).
  static double _after(double gap, bool afterPills, double pillSlack) =>
      afterPills ? math.max(0, gap - pillSlack) : gap;

  /// Stable sort of (pos, text) pairs by the canonical POS order.
  static void _sortByPos(List<(String?, String)> defs) {
    // Dart's List.sort is not guaranteed stable, so decorate with the original
    // index and break ties by it to preserve source order within a POS.
    final indexed = [for (var i = 0; i < defs.length; i++) (i, defs[i])];
    indexed.sort((a, b) {
      final byPos = posOrderIndex(a.$2.$1).compareTo(posOrderIndex(b.$2.$1));
      return byPos != 0 ? byPos : a.$1.compareTo(b.$1);
    });
    for (var i = 0; i < defs.length; i++) {
      defs[i] = indexed[i].$2;
    }
  }

  Widget _buildPronunciation(BuildContext context, String? fallbackPron) {
    final l10n = AppLocalizations.of(context);
    // Play Youdao's native recordings only (no TTS). For English words Youdao
    // provides BOTH US and UK dictvoice recordings, so show both buttons; IPA
    // is shown next to each accent when available. zh2en has no audio, so fall
    // back to showing the phonetic text (pinyin).
    final hasUk = entry.audioUk?.isNotEmpty ?? false;
    final hasUs = entry.audioUs?.isNotEmpty ?? false;

    if (hasUk || hasUs) {
      return Wrap(
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (hasUk)
            _PronounceButton(
              flag: '🇬🇧',
              label: l10n.dictionaryPronounceUk,
              ipa: entry.ipaUk ?? '',
              onPressed: () => onPlayUrl(entry.audioUk!),
            ),
          if (hasUs)
            _PronounceButton(
              flag: '🇺🇸',
              label: l10n.dictionaryPronounceUs,
              ipa: entry.ipaUs ?? '',
              onPressed: () => onPlayUrl(entry.audioUs!),
            ),
        ],
      );
    }

    if (fallbackPron != null && fallbackPron.isNotEmpty) {
      return Text(
        fallbackPron,
        style: AppTypography.body(
          context,
        ).copyWith(color: context.appSecondaryText),
      );
    }
    return const SizedBox.shrink();
  }
}

class _PronounceButton extends StatelessWidget {
  const _PronounceButton({
    required this.flag,
    required this.label,
    required this.ipa,
    required this.onPressed,
  });
  final String flag;
  final String label;
  final String ipa;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final badgeStyle = AppTypography.micro(context).copyWith(
      fontSize: AppTypography.scaled(context, 0.9),
      fontWeight: FontWeight.w600,
      color: context.appSecondaryText,
    );
    // The IPA and speaker go under the badge when the room beside it (next
    // to the star at large text) is too narrow, and an IPA wider than the
    // whole room is drawn smaller on its line, never over the star
    // (REG-237.3).
    return Wrap(
      spacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        // Flag + accent badge — a static label, NOT inside the InkWell, so the
        // hover/press highlight doesn't paint over the flag.
        Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.xs,
            vertical: 2,
          ),
          decoration: BoxDecoration(
            color: context.appSurface,
            borderRadius: BorderRadius.circular(AppSpacing.xs),
          ),
          child: Text.rich(
            TextSpan(
              children: [
                ...buildFlagAwareSpans('$flag ', badgeStyle),
                TextSpan(text: label, style: badgeStyle),
              ],
            ),
          ),
        ),
        // Only the IPA + speaker icon are tappable/highlighted.
        InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xs,
              vertical: AppSpacing.xs,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (ipa.isNotEmpty) ...[
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        ipa,
                        maxLines: 1,
                        softWrap: false,
                        style: AppTypography.ipa(context),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                ],
                Icon(AppIcons.readAloud, size: 18, color: context.appAccent),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DefSection extends StatelessWidget {
  const _DefSection({required this.title, required this.defs});
  final String title;
  final List<(String?, String)> defs;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.appHairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: AppTypography.controlLabel(context).copyWith(
              fontWeight: FontWeight.w600,
              color: context.appSecondaryText,
            ),
          ),
          const SizedBox(height: YoudaoResultCard.headingGap),
          for (var i = 0; i < defs.length; i++)
            Padding(
              // Between meanings only: the box's own 16 px close it.
              padding: EdgeInsets.only(
                top: i == 0 ? 0 : YoudaoResultCard.itemGap,
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 24,
                    child: Text(
                      '${i + 1}.',
                      style: AppTypography.body(context).copyWith(
                        color: context.appSecondaryText,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          // Part-of-speech as a distinct italic/muted tag, not part
                          // of the meaning text. Both EN and ZH senses now feed a
                          // structured pos here, so they render identically.
                          if (defs[i].$1 != null && defs[i].$1!.isNotEmpty)
                            TextSpan(
                              text: '${defs[i].$1}  ',
                              style: AppTypography.body(context).copyWith(
                                color: context.appSecondaryText,
                                fontStyle: FontStyle.italic,
                              ),
                            ),
                          TextSpan(
                            text: defs[i].$2,
                            style: _japaneseWhereKana(
                              defs[i].$2,
                              AppTypography.body(context),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// [style] in the Japanese fonts for [text] with kana (a Japanese sense,
/// example or phrase), so a chosen font with Chinese letters doesn't draw it
/// in Chinese letter forms; other text, and the card's labels, keep the
/// theme's font.
TextStyle _japaneseWhereKana(String text, TextStyle style) =>
    AppTypography.isJapaneseText(text) ? AppTypography.japanese(style) : style;

class _ExampleTile extends StatelessWidget {
  const _ExampleTile({required this.ex});
  final ExamplePair ex;

  /// The example by its rule, with no room below it: the card puts
  /// [YoudaoResultCard.itemGap] between examples.
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        border: Border(left: BorderSide(color: context.appHairline, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (ex.en.isNotEmpty)
            Text(
              ex.en,
              style: _japaneseWhereKana(ex.en, AppTypography.body(context)),
            ),
          if (ex.zh.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              ex.zh,
              style: _japaneseWhereKana(
                ex.zh,
                AppTypography.body(
                  context,
                ).copyWith(color: context.appSecondaryText),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// A word card's header: the headword in the large bold style Lookup's cards
/// and Saved words' deck share, so every card names its word the same way,
/// with the card's [actions] (its star, and Lookup's refresh) at the row's end
/// and [below] (the pronunciation) under the word.
///
/// The word sits beside [actions] while its longest word fits there.
/// Otherwise (a small phone at large text) it takes the row and [actions] go
/// under it, at the row's end, as History's title does (CHAT-31.5); a word
/// wider than the whole row is drawn smaller, to fit it. A word never breaks
/// (TOOLS-34.3). Beside the word, [actions] are centred on its first line once
/// that line is taller than they are, so they stay level with a large
/// headword; a smaller line (the default size) keeps them at the row's top
/// (owner, 2026-11-11, TOOLS-38.5).
class HeadwordHeader extends StatelessWidget {
  const HeadwordHeader(
    this.word, {
    super.key,
    required this.actions,
    this.below,
    this.japanese,
  });
  final String word;
  final List<Widget> actions;
  final Widget? below;

  /// Draws the word in the Japanese fonts ([AppTypography.japanese]); null
  /// decides from the word's own kana.
  final bool? japanese;

  @override
  Widget build(BuildContext context) {
    final base = AppTypography.sectionTitle(context).copyWith(
      fontSize: AppTypography.scaled(context, 2.5),
      fontWeight: FontWeight.w700,
    );
    final style = (japanese ?? AppTypography.isJapaneseText(word))
        ? AppTypography.japanese(base)
        : base;
    final textScaler = MediaQuery.textScalerOf(context);
    final textDirection = Directionality.of(context);
    // Merged as the Text merges it, so the measures use its font.
    final merged = DefaultTextStyle.of(context).style.merge(style);
    TextPainter measure(TextStyle style, TextScaler textScaler) => TextPainter(
      text: TextSpan(text: word, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
      locale: Localizations.maybeLocaleOf(context),
      textHeightBehavior: DefaultTextStyle.of(context).textHeightBehavior,
    )..layout();
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = measure(merged, textScaler);
        final longestWord = painter.minIntrinsicWidth;
        final width = constraints.maxWidth;
        final fits = longestWord <= width;
        // The scaled size at which the longest word fills the row (a scaler
        // need not be linear), down to a tenth of a pixel so rounding can't
        // push it over.
        final fittedSize = fits
            ? null
            : (textScaler.scale(style.fontSize!) * width / longestWord * 10)
                      .floorToDouble() /
                  10;
        // The first line's text boxes as the title draws them: the measure
        // is one line, as tall as the title's first.
        final drawn = fittedSize == null
            ? painter
            : measure(
                merged.copyWith(fontSize: fittedSize),
                TextScaler.noScaling,
              );
        final boxes = drawn.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: word.length),
        );
        painter.dispose();
        if (!identical(drawn, painter)) drawn.dispose();
        final lineTop = boxes.isEmpty
            ? 0.0
            : boxes.map((b) => b.top).reduce(math.min);
        final lineBottom = boxes.isEmpty
            ? 0.0
            : boxes.map((b) => b.bottom).reduce(math.max);
        return _HeadwordRow(
          firstLineTop: lineTop,
          firstLineHeight: lineBottom - lineTop,
          title: fittedSize == null
              ? Text(word, style: style)
              : Text(
                  word,
                  style: style.copyWith(fontSize: fittedSize),
                  textScaler: TextScaler.noScaling,
                ),
          actions: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: actions,
          ),
          below: below,
        );
      },
    );
  }
}

/// [title] beside [actions] while the title's longest word fits there, with
/// [below] under it; otherwise [title] across the row, and under it [below]
/// beside [actions], which end the row. Beside the title, [actions] are
/// centred on its first line ([firstLineTop], [firstLineHeight]) when that
/// line is the taller.
class _HeadwordRow extends MultiChildRenderObjectWidget {
  _HeadwordRow({
    required this.firstLineTop,
    required this.firstLineHeight,
    required Widget title,
    required Widget actions,
    Widget? below,
  }) : super(children: [title, actions, ?below]);

  final double firstLineTop;
  final double firstLineHeight;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHeadwordRow(
    Directionality.of(context),
    firstLineTop,
    firstLineHeight,
  );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderHeadwordRow renderObject,
  ) => renderObject
    ..textDirection = Directionality.of(context)
    ..firstLineTop = firstLineTop
    ..firstLineHeight = firstLineHeight;
}

class _HeadwordRowData extends ContainerBoxParentData<RenderBox> {}

class _RenderHeadwordRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HeadwordRowData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HeadwordRowData> {
  _RenderHeadwordRow(
    this._textDirection,
    this._firstLineTop,
    this._firstLineHeight,
  );

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  double _firstLineTop;
  set firstLineTop(double value) {
    if (value == _firstLineTop) return;
    _firstLineTop = value;
    markNeedsLayout();
  }

  double _firstLineHeight;
  set firstLineHeight(double value) {
    if (value == _firstLineHeight) return;
    _firstLineHeight = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HeadwordRowData) {
      child.parentData = _HeadwordRowData();
    }
  }

  @override
  void performLayout() {
    final title = firstChild!;
    final actions = childAfter(title)!;
    final below = childAfter(actions);
    final width = constraints.maxWidth;
    actions.layout(BoxConstraints(maxWidth: width), parentUsesSize: true);
    final beside = width - actions.size.width;
    // Its longest word is the narrowest the title can be without a break.
    final stacked = title.getMinIntrinsicWidth(double.infinity) > beside;
    title.layout(
      BoxConstraints.tightFor(width: stacked ? width : beside),
      parentUsesSize: true,
    );
    below?.layout(BoxConstraints(maxWidth: beside), parentUsesSize: true);
    final rtl = _textDirection == TextDirection.rtl;
    void place(RenderBox child, double x, double y) =>
        (child.parentData! as _HeadwordRowData).offset = Offset(x, y);
    place(title, rtl && !stacked ? actions.size.width : 0, 0);
    // Beside the title, centred on its first line once that line is taller
    // than the actions (TOOLS-38.5).
    final actionsTop = stacked
        ? title.size.height
        : _firstLineHeight > actions.size.height
        ? _firstLineTop + (_firstLineHeight - actions.size.height) / 2
        : 0.0;
    place(actions, rtl ? 0 : beside, actionsTop);
    final belowHeight = below?.size.height ?? 0;
    if (below != null) {
      place(below, rtl ? width - below.size.width : 0, title.size.height);
    }
    size = constraints.constrain(
      Size(
        width,
        stacked
            ? title.size.height + math.max(belowHeight, actions.size.height)
            : math.max(
                title.size.height + belowHeight,
                actionsTop + actions.size.height,
              ),
      ),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class SaveWordStar extends ConsumerStatefulWidget {
  const SaveWordStar({
    super.key,
    required this.word,
    required this.direction,
    this.markdown,
    this.modelRef,
    this.hidden = false,
    this.citationNumbers,
    this.enrichment,
    this.canSave = true,
  });
  final String word;
  final String direction;

  /// Lookup's AI answer, saved with the word; [modelRef] wrote it and
  /// [hidden] is its Hide, both saved with it.
  final String? markdown;
  final String? modelRef;
  final bool hidden;

  /// The answer's source numbers, saved with it, so Saved words reads its
  /// markers as Lookup did (REG-321.1 B); null keeps none.
  final Set<int>? citationNumbers;

  /// The Forms & Synonyms block shown with the word, saved with it, Hide
  /// included, so a backup carries both.
  final WordEnrichment? enrichment;
  final bool canSave;

  @override
  ConsumerState<SaveWordStar> createState() => _SaveStarState();
}

class _SaveStarState extends ConsumerState<SaveWordStar> {
  bool? _saved;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  @override
  void didUpdateWidget(SaveWordStar old) {
    super.didUpdateWidget(old);
    if (old.word != widget.word || old.direction != widget.direction) {
      _saved = null;
      _refresh();
    }
  }

  Future<void> _refresh() async {
    final (word, direction) = (widget.word, widget.direction);
    // A tap during a removal's write is settled only once that write lands.
    await ref.read(savedWordRemovalsProvider.notifier).written(word, direction);
    if (!mounted) return;
    final v = await ref.read(savedWordsRepoProvider).isSaved(word, direction);
    if (mounted && widget.word == word && widget.direction == direction) {
      setState(() => _saved = v);
    }
  }

  Future<void> _toggle() async {
    final repo = ref.read(savedWordsRepoProvider);
    if (ref.read(savedWordRemovalsProvider).contains((
      widget.word,
      widget.direction,
    ))) {
      ref
          .read(savedWordRemovalsProvider.notifier)
          .keep(widget.word, widget.direction);
      await _refresh();
      return;
    }
    if (_saved ?? false) {
      ref
          .read(savedWordRemovalsProvider.notifier)
          .remove(widget.word, widget.direction);
    } else {
      if (!widget.canSave) return;
      ref
          .read(savedWordRemovalsProvider.notifier)
          .keep(widget.word, widget.direction);
      await repo.add(widget.word, widget.direction);
      if (widget.markdown case final markdown?) {
        await repo.setEnrichment(
          widget.word,
          widget.direction,
          SavedAiAnswer(
            markdown: markdown,
            modelRef: widget.modelRef,
            hidden: widget.hidden,
            citationNumbers: widget.citationNumbers,
          ).encode(),
        );
      } else if (widget.enrichment case final block? when !block.isEmpty) {
        await repo.setEnrichment(
          widget.word,
          widget.direction,
          jsonEncode(block.toJson()),
        );
      }
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final pending = ref.watch(savedWordRemovalsProvider);
    ref.listen(savedWordRemovalsProvider, (_, _) => _refresh());
    final saved =
        (_saved ?? false) && !pending.contains((widget.word, widget.direction));
    return IconButton(
      onPressed: saved || widget.canSave ? _toggle : null,
      tooltip: saved
          ? AppLocalizations.of(context).actionRemove
          : AppLocalizations.of(context).actionSave,
      icon: Icon(
        saved ? AppIcons.starFilled : AppIcons.starOutline,
        color: saved
            ? Theme.of(context).colorScheme.primary
            : context.appSecondaryText,
      ),
    );
  }
}

class _FoldCard extends StatefulWidget {
  const _FoldCard({
    required this.title,
    required this.enrichment,
    required this.pending,
    required this.onWordTap,
    this.stopped = false,
    this.onRefresh,
    this.onStop,
    this.onRestorePrevious,
    this.onReport,
    this.onShow,
  });
  final String title;

  /// Null until the enrichment call returns (or when it produced nothing).
  final WordEnrichment? enrichment;

  /// True while the enrichment call is still in flight.
  final bool pending;

  /// True when the call was stopped before it gave a block.
  final bool stopped;
  final ValueChanged<String> onWordTap;

  /// Re-asks the model, discarding whatever is cached — for retrying after a
  /// failure or after switching to a different model. Null hides the button.
  final VoidCallback? onRefresh;
  final VoidCallback? onStop;

  /// Set only when a retry FAILED and the previous block is still held: restores
  /// it, so a failed refresh never costs the user the data they already had.
  final VoidCallback? onRestorePrevious;

  /// Report under the block, and Show on a hidden one (see
  /// [YoudaoResultCard.onEnrichReport] and [YoudaoResultCard.onEnrichShow]).
  final VoidCallback? onReport;
  final VoidCallback? onShow;

  @override
  State<_FoldCard> createState() => _FoldCardState();
}

class _FoldCardState extends State<_FoldCard> {
  @override
  Widget build(BuildContext context) {
    // Chrome (fold header, reserved refresh slot, divider, surface) is shared
    // with the Sentence-of-the-day card via FoldCard; only the body below is
    // enrichment-specific.
    final onRefresh = widget.onRefresh;
    return FoldCard(
      title: widget.title,
      pending: widget.pending,
      // Null when there is no model to re-ask, which hides the button — the
      // tooltip goes with it, so the two can never disagree.
      refresh: onRefresh == null
          ? null
          : FoldCardRefresh(
              onRefresh: onRefresh,
              onStop: widget.onStop,
              tooltip: AppLocalizations.of(
                context,
              ).dictionaryActionAskModelAgain,
            ),
      child: _body(context),
    );
  }

  Widget _body(BuildContext context) {
    // Pending is checked FIRST: a retry must show the animation even when there
    // is already content on screen, otherwise the refresh looks like it did
    // nothing. The old block is kept in memory (not erased) so a failed retry
    // can offer it back.
    if (widget.pending) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Center(
          child: BookFlipLoader(
            caption: AppLocalizations.of(
              context,
            ).dictionaryStatusLookingUpFallback,
          ),
        ),
      );
    }
    // A retry failed and the caller still holds the previous block — offer it
    // rather than leaving the card empty.
    if (widget.onRestorePrevious != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
        child: Column(
          children: [
            // Centred lines once it wraps (owner, 2026-11-11, XC-49).
            Text(
              AppLocalizations.of(context).dictionaryRefreshFailed,
              textAlign: TextAlign.center,
              style: AppTypography.body(
                context,
              ).copyWith(color: context.appSecondaryText),
            ),
            const SizedBox(height: AppSpacing.sm),
            TextButton(
              onPressed: widget.onRestorePrevious,
              child: Text(
                AppLocalizations.of(context).dictionaryActionShowPrevious,
              ),
            ),
          ],
        ),
      );
    }
    final e = widget.enrichment;
    if (e != null && !e.isEmpty) {
      if (widget.onShow case final onShow? when e.hidden) {
        return HiddenContentLine(
          content: ReportedContent.result,
          onShow: onShow,
          onCard: true,
        );
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (e.forms.isNotEmpty)
            _EnrichmentSection(
              title: AppLocalizations.of(context).dictionaryEnrichmentForms,
              rows: e.forms,
              onWordTap: widget.onWordTap,
            ),
          if (e.forms.isNotEmpty && e.synonyms.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
              child: Divider(height: 1, color: context.appHairline),
            ),
          if (e.synonyms.isNotEmpty)
            _EnrichmentSection(
              title: AppLocalizations.of(context).dictionaryEnrichmentSynonyms,
              rows: e.synonyms,
              onWordTap: widget.onWordTap,
            ),
          // Report under the block, as under Lookup's AI answer, its box on
          // the block's edge (owner, 2026-11-11, TOOLS-38.6).
          if (widget.onReport case final onReport?)
            MessageActions(
              edge: MessageActionsEdge.start,
              children: [
                MessageActionButton(
                  icon: AppIcons.report,
                  label: AppLocalizations.of(context).actionReport,
                  onPressed: onReport,
                ),
              ],
            )
          else
            // Without Report the last row stands the card's 16 px over its
            // edge, as the first stands under the divider: the card keeps
            // 8 under its content for an action row.
            const SizedBox(height: AppSpacing.sm),
        ],
      );
    }
    // Nothing came back, or the reply was unusable. A stopped call says so in
    // the same place, not that the word has none (owner, 2026-11-18,
    // TOOLS-44.1 A).
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Center(
        // Centred lines once it wraps (owner, 2026-11-11, XC-49).
        child: Text(
          widget.stopped
              ? AppLocalizations.of(context).toolsScribeStopped
              : AppLocalizations.of(context).dictionaryEnrichmentEmpty,
          textAlign: TextAlign.center,
          style: AppTypography.micro(
            context,
          ).copyWith(color: context.appSecondaryText),
        ),
      ),
    );
  }
}

class _EnrichmentSection extends StatelessWidget {
  const _EnrichmentSection({
    required this.title,
    required this.rows,
    required this.onWordTap,
  });

  final String title;
  final List<EnrichmentRow> rows;
  final ValueChanged<String> onWordTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: AppTypography.controlLabel(
            context,
          ).copyWith(color: context.appInk, fontWeight: FontWeight.w700),
        ),
        // To the first word's highlight.
        const SizedBox(height: YoudaoResultCard.headingGap),
        for (final (i, row) in rows.indexed)
          Padding(
            // A row's own lines sit tight (2px) so the word, its tag and its two
            // notes read as ONE unit; the gap BETWEEN rows is what separates
            // them, and none is left under the last.
            padding: EdgeInsets.only(
              top: i == 0 ? 0 : YoudaoResultCard.itemGap,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    InkWell(
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      onTap: () => onWordTap(row.word),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 2,
                          vertical: 2,
                        ),
                        child: Text(
                          row.word,
                          style: AppTypography.body(context).copyWith(
                            color: context.appAccent,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    // Just "v." in italics, matching how the meaning rows tag a
                    // part of speech — the bilingual "verb · 动词" chip was
                    // heavier than the word it labelled.
                    Text(
                      YoudaoDictionaryService.abbrevPos(row.labelEn),
                      style: AppTypography.body(context).copyWith(
                        color: context.appSecondaryText,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ],
                ),
                // Plain Text, not AppMarkdown: these notes are single lines, and
                // MarkdownBlock adds its own paragraph spacing, which made a
                // row's own lines sit as far apart as separate rows. No explicit
                // gaps — normal line height groups them as one block.
                Text(
                  row.noteEn,
                  style: AppTypography.micro(
                    context,
                  ).copyWith(color: context.appSecondaryText, height: 1.4),
                ),
                Text(
                  row.noteZh,
                  style: AppTypography.micro(
                    context,
                  ).copyWith(color: context.appSecondaryText, height: 1.4),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
