import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A text card whose run ended at the output limit while the model was
/// still thinking, before any answer, says so with the sentence the OCR
/// tool, Chat and the Workshop show, and keeps it after a restart; a plain
/// cut at the limit with words keeps the generic line (owner, 2026-11-28,
/// TR-49.5 A). Over a translation kept from before the run the sentence
/// shows until Buddy is left: after a restart the card shows its
/// translation alone (owner, 2026-11-29, TR01-READINGS B).

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _Seeded extends TranslateController {
  _Seeded(this.seed);
  final TranslateState seed;
  @override
  TranslateState build() {
    super.build();
    return seed;
  }
}

class _Llm implements LlmService {
  _Llm(this.events);
  final List<LlmStreamEvent> events;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield* Stream.fromIterable(events);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _thinking = [
  StreamDone(FinishReason.length, thinkingUsedOutputLimit: true),
];
const _cut = [TextDelta('早上'), StreamDone(FinishReason.length)];

void main() {
  for (final (name, locale, l10n) in <(String, Locale, AppLocalizations)>[
    ('en', const Locale('en'), AppLocalizationsEn()),
    ('zh', const Locale('zh'), AppLocalizationsZh()),
  ]) {
    group(name, () {
      late AppDatabase db;

      /// Translate over [db]: seeded with [entries] and the model replying
      /// [events], or, with no [entries], as a launch reads it back.
      Future<ProviderContainer> pump(
        WidgetTester tester, {
        List<TranslationEntry>? entries,
        List<LlmStreamEvent> events = const [],
      }) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            // The app's language, which the controller's lines use too.
            appLocalizationsProvider.overrideWithValue(l10n),
            chatControllerProvider.overrideWith(_Chat.new),
            translateModelRefProvider.overrideWith(_Model.new),
            llmServiceProvider.overrideWithValue(_Llm(events)),
            ocrReadinessProvider.overrideWithValue(
              const AsyncData(ModelReadinessState.ready()),
            ),
            if (entries != null)
              translateControllerProvider.overrideWith(
                () => _Seeded(
                  TranslateState(
                    entries: [
                      ...entries,
                      const TranslationEntry(id: 'blank'),
                    ],
                    imageEntries: const [],
                    target: TranslateLang.zh,
                  ),
                ),
              ),
          ],
        );
        await tester.pumpWidget(
          l10nProviderHost(container, const TranslateScreen(), locale: locale),
        );
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        return container;
      }

      Future<void> close(WidgetTester tester, ProviderContainer c) async {
        await tester.pumpWidget(const SizedBox());
        c.dispose();
      }

      Finder inCard(Finder f) => find.descendant(
        of: find.byKey(const ValueKey(('translate.card', 'a'))),
        matching: f,
      );

      Future<void> translate(WidgetTester tester) async {
        await tester.tap(inCard(findTooltip(l10n.navTranslate)));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      setUp(() => db = AppDatabase(NativeDatabase.memory()));

      testWidgets('thinking that used the limit: the thinking sentence, '
          'also after a restart', (tester) async {
        var c = await pump(
          tester,
          entries: const [
            TranslationEntry(id: 'a', source: 'Good morning', order: 10),
          ],
          events: _thinking,
        );
        await translate(tester);
        expect(inCard(find.text(l10n.chatThinkingUsedOutputLimit)), findsOne);
        expect(inCard(find.text(l10n.chatReplyLimit)), findsNothing);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await close(tester, c);

        c = await pump(tester);
        expect(
          c.read(translateControllerProvider).entries.map((e) => e.id),
          contains('a'),
        );
        expect(inCard(find.text(l10n.chatThinkingUsedOutputLimit)), findsOne);
        expect(inCard(find.text(l10n.chatReplyLimit)), findsNothing);
        await close(tester, c);
        await tester.runAsync(db.close);
      });

      testWidgets('over a translation kept from before the run, the same '
          'sentence above it until Buddy is left; after a restart the '
          'translation alone', (tester) async {
        var c = await pump(
          tester,
          entries: const [
            TranslationEntry(
              id: 'a',
              source: 'Good morning',
              translation: '早上好',
              translationLanguage: TranslateLang.zh,
              phase: TranslatePhase.done,
              order: 10,
            ),
          ],
          events: _thinking,
        );
        await translate(tester);
        final line = inCard(find.text(l10n.chatThinkingUsedOutputLimit));
        expect(line, findsOne);
        expect(inCard(find.text('早上好')), findsOne);
        expect(
          tester.getRect(line).bottom,
          lessThanOrEqualTo(tester.getRect(inCard(find.text('早上好'))).top),
        );
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await close(tester, c);

        // Saved as it was before the run, as after a failure (owner,
        // 2026-11-29, TR01-READINGS B).
        c = await pump(tester);
        expect(inCard(find.text('早上好')), findsOne);
        expect(
          inCard(find.text(l10n.chatThinkingUsedOutputLimit)),
          findsNothing,
        );
        expect(inCard(find.text(l10n.chatReplyLimit)), findsNothing);
        await close(tester, c);
        await tester.runAsync(db.close);
      });

      testWidgets('a plain cut at the limit with words keeps the generic '
          'line', (tester) async {
        final c = await pump(
          tester,
          entries: const [
            TranslationEntry(id: 'a', source: 'Good morning', order: 10),
          ],
          events: _cut,
        );
        await translate(tester);
        expect(inCard(find.text(l10n.chatReplyLimit)), findsOne);
        expect(
          inCard(find.text(l10n.chatThinkingUsedOutputLimit)),
          findsNothing,
        );
        expect(inCard(find.text('早上')), findsOne);
        await close(tester, c);
        await tester.runAsync(db.close);
      });
    });
  }

  test('the thinking mark is saved with a length cut and read back', () {
    const entry = TranslationEntry(
      id: 'a',
      source: 'Good morning',
      phase: TranslatePhase.error,
      finishReason: FinishReason.length,
      thinkingUsedOutputLimit: true,
    );
    final json = entry.toJson();
    expect(json['thinkingLimit'], isTrue);
    final back = TranslationEntry.fromJson(json);
    expect(back.thinkingUsedOutputLimit, isTrue);
    expect(back.phase, TranslatePhase.error);
    expect(
      TranslationEntry.fromJson({
        ...json,
        'finishReason': 'contentFilter',
      }).thinkingUsedOutputLimit,
      isFalse,
    );
  });
}
