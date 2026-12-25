import 'dart:typed_data';
import 'dart:ui' show CheckedState;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/share/html_pdf.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// Round 75, the owner's answers of 2026-11-16 built by Notices75: UNC-346 A,
/// UNC-341 A, UNC-345 A (SET-40.1 A is in web_search_settings_l10n_test.dart,
/// XC-58 line 3 A in toast_tap_swipe_undo_test.dart). The fonts a phone draws
/// with (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  group(
    'UNC-346 A: the share list puts a prompt\'s pictures in its bubble',
    () {
      final turns = [
        ShareTurn(
          messageIds: const {'u1', 'a1'},
          prompt: 'Compare these',
          promptImages: [ShareImage.inMemory(_png)],
          promptFiles: const ['report.pdf', 'budget.xlsx'],
          reply: 'They differ.',
        ),
        ShareTurn(
          messageIds: const {'u2', 'a2'},
          promptImages: [ShareImage.inMemory(_png), ShareImage.inMemory(_png)],
          reply: 'Two dots.',
        ),
        // A Draw turn: its reference picture, and the two it made.
        ShareTurn(
          messageIds: const {'d1'},
          prompt: 'Paint this as a watercolour',
          promptImages: [ShareImage.inMemory(_png)],
          pictures: [ShareImage.inMemory(_png), ShareImage.inMemory(_png)],
        ),
      ];

      Future<void> pump(WidgetTester tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        // Tall enough for every turn to be built.
        tester.view.physicalSize = const Size(390, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              htmlPdfProvider.overrideWithValue(null),
            ],
            child: l10nHost(SharePage(turns: turns, initial: 0)),
          ),
        );
        await tester.pumpAndSettle();
      }

      final thumbs = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_Thumb',
      );
      Finder bubbleOf(Finder f) =>
          find.ancestor(of: f, matching: find.byType(MessageBubble));
      Finder thumbsIn(Finder bubble) =>
          find.descendant(of: bubble, matching: thumbs);

      testWidgets('the prompt\'s picture sits in its bubble above its files; a '
          'prompt of pictures only gets a bubble; Draw\'s results stay below', (
        tester,
      ) async {
        await pump(tester);
        expect(find.byType(MessageBubble), findsNWidgets(3));

        // "Compare these": its picture, then its chips, then its text.
        final compare = bubbleOf(find.text('Compare these'));
        expect(thumbsIn(compare), findsOneWidget);
        expect(bubbleOf(find.text('report.pdf')), findsOneWidget);
        expect(
          bubbleOf(find.text('report.pdf')).evaluate().single,
          compare.evaluate().single,
        );
        final chip = find.ancestor(
          of: find.text('report.pdf'),
          matching: find.byType(Chip),
        );
        expect(
          tester.getTopLeft(chip).dy -
              tester.getBottomLeft(thumbsIn(compare)).dy,
          greaterThanOrEqualTo(4),
        );
        expect(
          tester.getTopLeft(find.text('Compare these')).dy -
              tester.getBottomLeft(chip).dy,
          greaterThanOrEqualTo(4),
        );

        // The prompt of two pictures: a bubble of just them.
        final bubbles = find.byType(MessageBubble).evaluate().toList();
        final pictureOnly = bubbles.where(
          (b) => find
              .descendant(
                of: find.byElementPredicate((e) => e == b),
                matching: find.byType(Text),
              )
              .evaluate()
              .isEmpty,
        );
        expect(pictureOnly, hasLength(1));
        expect(
          thumbsIn(find.byElementPredicate((e) => e == pictureOnly.single)),
          findsNWidgets(2),
        );

        // The Draw turn: the reference picture in the bubble, the two results
        // under it, outside any bubble, at the left.
        final draw = bubbleOf(find.text('Paint this as a watercolour'));
        expect(thumbsIn(draw), findsOneWidget);
        final outside = [
          for (final e in thumbs.evaluate())
            if (find
                .ancestor(
                  of: find.byElementPredicate((x) => x == e),
                  matching: find.byType(MessageBubble),
                )
                .evaluate()
                .isEmpty)
              e,
        ];
        expect(outside, hasLength(2));
        for (final e in outside) {
          final rect = tester.getRect(find.byElementPredicate((x) => x == e));
          expect(rect.top, greaterThan(tester.getRect(draw).bottom));
          expect(rect.left, lessThan(tester.getRect(draw).left));
        }
      });

      testWidgets('a screen reader counts each part where it is: the prompt\'s '
          'pictures first in its bubble, Draw\'s results after its prompt', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await pump(tester);

        /// The label of the turn's row (the node with its check) holding
        /// [text], and its children's, in reading order.
        List<String> heard(String text) {
          SemanticsNode? row = tester.getSemantics(find.text(text));
          while (row != null &&
              row.getSemanticsData().flagsCollection.isChecked ==
                  CheckedState.none) {
            row = row.parent;
          }
          final said = <String>[];
          void read(SemanticsNode node) {
            if (node.label.isNotEmpty) said.add(node.label);
            node
                .debugListChildrenInOrder(
                  DebugSemanticsDumpOrder.traversalOrder,
                )
                .forEach(read);
          }

          read(row!);
          return said;
        }

        final one = _en.sharePictureCount(1);
        final two = _en.sharePictureCount(2);
        final compare = heard('They differ.');
        expect(compare.first, startsWith('$one\nreport.pdf'));
        expect(compare.first, endsWith('Compare these'));
        expect(heard('Two dots.'), [two, 'Two dots.']);
        expect(heard('Paint this as a watercolour'), [
          '$one\nPaint this as a watercolour\n$two',
        ]);
        handle.dispose();
      });
    },
  );

  group('UNC-341 A: a screen\'s own sentences keep their Settings paths '
      'whole', () {
    testWidgets('Call › Voice tab, a Chinese call with the on-device voice, '
        'en 390 px: “Settings → Voice & speech” on one line', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(_KokoroOnly()),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(
        () => container
            .read(settingsRepoProvider)
            .setString('call.language', 'zh'),
      );
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const CallScreen(),
          scaffold: true,
          theme: AppTheme.light(),
        ),
      );
      await settleIdleCall(tester, container);
      await tester.tap(find.text(_en.chatOptions));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_en.callVoice));
      await tester.runAsync(() => pumpEventQueue(times: 10));
      await tester.pumpAndSettle();

      final sentence = _en.voiceReadAloudEnglishOnly(
        _en.settingsVoiceLanguageZh,
      );
      // The finder for the plain sentence still finds it.
      expect(find.text(sentence), findsOneWidget);
      _expectWhole(tester, sentence, 'Settings → Voice & speech');
    });

    testWidgets('the voice list with no imported voices, zh 320 px: “设置 → '
        '语音” on one line', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        final repo = container.read(providerRepoProvider);
        await repo.upsertProvider(
          const ent.Provider(
            id: 'p-tts',
            name: 'OpenAI',
            kind: ProviderKind.openai,
            baseUrl: 'https://api.openai.com/v1',
            keyRef: 'k-tts',
          ),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'm-tts',
            providerId: 'p-tts',
            apiName: 'gpt-4o-mini-tts',
            displayName: 'GPT-4o mini TTS',
            kind: ModelKind.tts,
          ),
        );
        await container
            .read(settingsRepoProvider)
            .setString(SpeechBackendResolver.kReadAloudModel, 'p-tts/m-tts');
      });
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const TtsVoicePicker(scope: TtsVoicePreferenceScope.call),
          scaffold: true,
          locale: const Locale('zh'),
          theme: AppTheme.light(),
        ),
      );
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump();
      }
      await tester.pumpAndSettle();

      final sentence = _zh.settingsVoiceNoVoicesImportedLong;
      expect(find.text(sentence), findsOneWidget);
      _expectWhole(tester, sentence, '设置 → 语音');
    });

    testWidgets('the Skills sheet with an empty library, en 390 px: '
        '“Settings → Skills” on one line', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showSkillsSheet(
                context,
                SkillsSheetConfig(
                  choice: SkillChoice.none,
                  hint: _en.chatSkillsHint,
                  onChanged: (_, _) {},
                  onReset: () {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
          scaffold: true,
          theme: AppTheme.light(),
        ),
      );
      await tester.tap(find.text('open'));
      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text(_en.chatSkillsEmpty), findsOneWidget);
      _expectWhole(tester, _en.chatSkillsEmpty, 'Settings → Skills');
    });
  });

  test('UNC-345 A: the backup picker\'s chip for all uses 仅文字, as each '
      'row\'s does', () {
    expect(_zh.backupTextOnlyShort, '仅文字');
    expect(_zh.backupTextOnlyAll, '全部仅文字');
    expect(_zh.backupTextOnlyAll, contains(_zh.backupTextOnlyShort));
    expect(_en.backupTextOnlyAll, 'Text only for all');
  });
}

/// Expects [path]'s first and last characters on one line in the paragraph
/// that draws [sentence] (found by its plain text), whatever joiners the
/// drawn text has.
void _expectWhole(WidgetTester tester, String sentence, String path) {
  final paragraph = tester.renderObject<RenderParagraph>(
    find
        .descendant(of: find.text(sentence), matching: find.byType(RichText))
        .first,
  );
  final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
  // Each plain character's offset in the drawn text, the joiners skipped and
  // a no-break space read as a space.
  final at = <int>[];
  final plain = StringBuffer();
  for (var i = 0; i < drawn.length; i++) {
    final c = drawn[i];
    if (c == '\u2060' || c == '\u200b') continue;
    plain.write(c == '\u00a0' ? ' ' : c);
    at.add(i);
  }
  final start = plain.toString().indexOf(path);
  expect(start, isNonNegative, reason: '$path in “$drawn”');
  double line(int offset) =>
      paragraph.getOffsetForCaret(TextPosition(offset: offset), Rect.zero).dy;
  expect(
    line(at[start]),
    line(at[start + path.length - 1]),
    reason: '“$path” split across lines',
  );
}

/// Read-aloud with Kokoro only: English has a voice, other languages don't.
class _KokoroOnly extends IdleCallSpeech {
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      language == 'en'
      ? const SpeechAvailability.available('on-device')
      : const SpeechAvailability.unavailable(SpeechRemedy.useCloudVoice);
}

final _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
  0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00,
  0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);
