import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech_model_copy.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/features/settings/widgets/local_model_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// The owner's MODEL-1 B and MODEL-2 A (2026-11-20): an on-device model's
/// details are today's list, tidied (dividers, a License row; no link to the
/// model's card; Strengths and Limitations keep their names), the languages
/// as text, not chips (the owner, later the same day), and their words
/// follow each model's own card. The words are written out, so a test can't
/// pass through the keys.
void main() {
  const ids = [
    'sherpa-sensevoice-int8',
    'sherpa-qwen3-asr-0.6b',
    'sherpa-qwen3-asr-1.7b',
    'sherpa-kokoro-multi-lang-v1_0',
  ];

  /// Opens the details of the [index]th model: the four speech models, then
  /// PP-OCRv6.
  Future<void> open(WidgetTester tester, String lang, int index) async {
    OrtSupport.debugOverride(true);
    addTearDown(() => OrtSupport.debugOverride(null));
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        unusedSpeechModelsProvider.overrideWith((ref) async => const []),
        speechCatalogProvider.overrideWith(
          (ref) async => [
            for (final id in ids)
              CatalogEntry(model: SpeechModelCatalog.byId(id)!),
          ],
        ),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrCatalogProvider.overrideWith(
          (ref) async => [OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6)],
        ),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const SingleChildScrollView(
          child: Column(children: [VoiceModelsSection(), OcrModelsSection()]),
        ),
        locale: Locale(lang),
        scaffold: true,
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final l10n = lang == 'en' ? _en : _zh;
    final button = findTooltip(l10n.modelActionViewDetails).at(index);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(LocalModelDetailsSheet), findsOneWidget);
  }

  Map<String, LocalModelDetailRow> rows(WidgetTester tester) => {
    for (final row in tester.widgetList<LocalModelDetailRow>(
      find.byType(LocalModelDetailRow),
    ))
      row.label: row,
  };

  /// The Languages row's text, and that the sheet draws no chips.
  String languages(WidgetTester tester, String label) {
    expect(
      find.descendant(
        of: find.byType(LocalModelDetailsSheet),
        matching: find.byType(Chip),
      ),
      findsNothing,
    );
    return rows(tester)[label]!.value;
  }

  for (final (lang, labels, words, license, notes, headings) in [
    (
      'en',
      ['Size', 'Mode', 'Languages', 'License', 'Notes'],
      'Chinese, Cantonese, English, Japanese, Korean',
      'FunASR Model License: free to use and share, crediting its authors',
      'Recommended default for voice input.',
      ['Strengths', 'Limitations'],
    ),
    (
      'zh',
      ['大小', '模式', '语言', '许可', '备注'],
      '中文、粤语、英语、日语、韩语',
      'FunASR 模型许可：可免费使用和分享，需注明作者',
      '语音输入的推荐默认模型。',
      ['优点', '局限性'],
    ),
  ]) {
    testWidgets('$lang: SenseVoice is a tidied list: its rows, the languages '
        'as text, a License row, two dividers', (tester) async {
      await open(tester, lang, 0);
      final byLabel = rows(tester);
      expect(byLabel.keys.toList(), labels);
      expect(languages(tester, labels[2]), words);
      expect(byLabel[labels[3]]!.value, license);
      expect(byLabel[labels[4]]!.value, notes);
      for (final heading in headings) {
        expect(find.text(heading), findsOneWidget);
      }
      expect(
        find.descendant(
          of: find.byType(LocalModelDetailsSheet),
          matching: find.byType(Divider),
        ),
        findsNWidgets(2),
      );
      expect(find.text('Good at'), findsNothing);
      expect(find.textContaining('Model card'), findsNothing);
      expect(find.textContaining('huggingface'), findsNothing);
    });
  }

  for (final (index, name) in [(1, 'Qwen3 ASR'), (2, 'Qwen3 ASR 1.7B')]) {
    testWidgets('$name names the languages its card does, 22 more and 22 '
        'dialects, under Apache-2.0', (tester) async {
      await open(tester, 'en', index);
      expect(
        languages(tester, 'Languages'),
        'Chinese, English, Cantonese, Japanese, Korean, French, German, '
        'Spanish, 22 more languages, 22 Chinese dialects',
      );
      expect(rows(tester)['License']!.value, 'Apache-2.0');
      expect(rows(tester)['Notes']!.value, isNot(contains('Apache')));
    });
  }

  testWidgets("PP-OCRv6's details have a License row and say which scripts "
      "it can't read", (tester) async {
    await open(tester, 'en', 4);
    final byLabel = rows(tester);
    expect(byLabel.keys.toList(), ['Size', 'License', 'Notes', 'Files']);
    expect(byLabel['License']!.value, 'Apache-2.0');
    // Korean has its own recognizer in the download (IMG-3 A, owner,
    // 2026-11-21); the other scripts are still beyond it.
    expect(byLabel['Notes']!.value, contains("doesn't read Cyrillic, Arabic"));
    expect(byLabel['Notes']!.value, isNot(contains('Korean')));
    // The 50 as PaddleOCR counts them, Simplified and Traditional Chinese
    // apart (the owner's TR-44.13 B, 2026-11-25).
    expect(
      find.text(
        'Reads text in 50 languages (Simplified and Traditional Chinese, '
        'English, Japanese and 46 Latin-script languages) and in Korean, for '
        'OCR and image translation.',
      ),
      findsOneWidget,
    );
  });

  group("the words follow each model's own card", () {
    test('en', () {
      final copy = {
        for (final id in ids)
          id: speechModelCopy(_en, SpeechModelCatalog.byId(id)!),
      };
      final sense = copy['sherpa-sensevoice-int8']!;
      expect(
        sense.summary,
        'Fast dictation in 5 languages; detects which one you speak',
      );
      expect(sense.strengths, [
        '5 languages + automatic detection',
        'Very fast: about 70 ms for 10 s of audio, 15× faster than '
            'Whisper-Large',
        'Better than Whisper on Chinese and Cantonese',
      ]);
      expect(
        sense.limitations.last,
        'Five languages only; for others use Qwen3 ASR or a cloud model',
      );
      expect(
        copy['sherpa-qwen3-asr-0.6b']!.summary,
        'Accurate dictation in 30 languages and 22 Chinese dialects; a little '
        'slower',
      );
      expect(
        copy['sherpa-qwen3-asr-1.7b']!.strengths.first,
        "Qwen's tests rank it first among open-source models, close to "
        'commercial services',
      );
      expect(
        copy['sherpa-kokoro-multi-lang-v1_0']!.limitations.first,
        'American English only in Buddy (the model has 8 languages); other '
        'languages need a cloud voice',
      );
      // No figure the cards don't give.
      for (final c in copy.values) {
        for (final line in [c.summary, ...c.strengths, ...c.limitations]) {
          expect(line, isNot(contains('RTF')), reason: line);
          expect(line, isNot(contains('CER')), reason: line);
        }
      }
    });

    // SPEECH-45 line 4 (owner, 2026-11-24, A): only the 1.7B claims first
    // place, never "best on desktop". The 1.7B's sheet says "computers
    // only", where Buddy offers it; the 0.6B is offered on phones too
    // (owner, 2026-11-30, QWEN3-PHONES B), so its sheet no longer says it.
    test('Qwen3 ASR: one most accurate model, only it for computers only', () {
      for (final (l10n, strength, limitation, big, desktop) in [
        (
          _en,
          'Accurate on mixed Chinese and English, with punctuation',
          'Larger download (~840 MB)',
          'Computers only (~2.2 GB download, >2.5 GB RAM)',
          RegExp('desktop|computer|best|most accurate', caseSensitive: false),
        ),
        (
          _zh,
          '中英混说识别准确，含标点',
          '下载较大（约 840 MB）',
          '仅限电脑（下载约 2.2 GB，需 2.5 GB 以上内存）',
          RegExp('最准|最高|电脑'),
        ),
      ]) {
        final small = speechModelCopy(
          l10n,
          SpeechModelCatalog.byId('sherpa-qwen3-asr-0.6b')!,
        );
        final large = speechModelCopy(
          l10n,
          SpeechModelCatalog.byId('sherpa-qwen3-asr-1.7b')!,
        );
        expect(small.strengths.first, strength);
        expect(small.limitations[1], limitation);
        expect(large.limitations.first, big);
        for (final line in [
          small.summary,
          ...small.strengths,
          ...small.limitations,
        ]) {
          expect(line, isNot(contains(desktop)), reason: line);
        }
      }
    });

    test('zh', () {
      final sense = speechModelCopy(
        _zh,
        SpeechModelCatalog.byId('sherpa-sensevoice-int8')!,
      );
      expect(sense.strengths.last, '中文和粤语识别优于 Whisper');
      expect(
        speechModelCopy(
          _zh,
          SpeechModelCatalog.byId('sherpa-kokoro-multi-lang-v1_0')!,
        ).summary,
        '自然的美式英语朗读；8200 万参数的小模型，可离线运行',
      );
      // Word joiners keep 图片翻译 whole (TR-44 line 14); the words are the
      // owner's TR-44.13 B.
      expect(
        _zh.ocrModelPpOcrV6Summary.replaceAll('\u2060', ''),
        '可识别 50 种语言（简体中文、繁体中文、英语、日语及 46 种拉丁字母语言）和韩文的文字，用于 OCR 和图片翻译。',
      );
      expect(_zh.ocrModelPpOcrV6Notes, contains('不能识别西里尔字母、阿拉伯文'));
      expect(_zh.ocrModelPpOcrV6Notes, isNot(contains('韩文')));
    });
  });
}
