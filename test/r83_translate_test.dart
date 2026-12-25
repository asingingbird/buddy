import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/attachments/image_dimensions.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// The owner's Translate answers of 2026-11-18: TR-32.6 A, TR-35.2 A and
/// REG-303.23 A.

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

/// Streams [text], then holds the reply open until [gate] completes.
class _Llm implements LlmService {
  String text = '';
  Completer<void>? gate;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    if (text.isNotEmpty) yield TextDelta(text);
    if (gate case final pending?) await pending.future;
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// No picture files: the panes say so, and nothing waits on the disk.
class _NoFiles extends AttachmentStore {
  _NoFiles(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) => SynchronousFuture(null);
  @override
  Future<ImageSize?> dimensionsOf(String id) => SynchronousFuture(null);
}

/// A finished image card with [failed] sections left in the original.
class _Partial extends TranslateController {
  _Partial(this.failed);
  final int failed;
  @override
  TranslateState build() => TranslateState(
    entries: const [TranslationEntry(id: 'blank')],
    imageEntries: [
      ImageEntry(
        id: 'partial',
        attachmentId: 'missing',
        phase: TranslatePhase.done,
        batchesDone: 3,
        batchesTotal: 3,
        batchesFailed: failed,
        order: 1,
      ),
    ],
  );
  @override
  void settleEmptiedCards() {}
}

const _one = {
  'en': '1 section could not be translated and still shows the original text.',
  'zh': '有 1 处未能翻译，仍显示原文。',
};
const _two = {
  'en': '2 sections could not be translated and still show the original text.',
  'zh': '有 2 处未能翻译，仍显示原文。',
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadRealFonts(materialIcons: true));
  late AppDatabase db;
  late _Llm llm;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
  });
  tearDown(() => db.close());
  ProviderContainer host() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      translateModelRefProvider.overrideWith(_Model.new),
      llmServiceProvider.overrideWithValue(llm),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.checking()),
      ),
    ],
  );
  void phone(WidgetTester tester) {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  group('TR-32.6 A: one section "shows"', () {
    test('the sentence for one section, two and five, en and zh', () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      expect(en.translateErrorPartialBatches(1), _one['en']);
      expect(en.translateErrorPartialBatches(2), _two['en']);
      expect(
        en.translateErrorPartialBatches(5),
        '5 sections could not be translated and still show the original '
        'text.',
      );
      expect(zh.translateErrorPartialBatches(1), _one['zh']);
      expect(zh.translateErrorPartialBatches(2), _two['zh']);
    });

    for (final language in ['en', 'zh']) {
      for (final (failed, sentence) in [(1, _one), (2, _two)]) {
        testWidgets('the image card with $failed says it, $language', (
          tester,
        ) async {
          phone(tester);
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              attachmentStoreProvider.overrideWithValue(_NoFiles(db)),
              translateControllerProvider.overrideWith(() => _Partial(failed)),
              ocrReadinessProvider.overrideWithValue(
                const AsyncData(ModelReadinessState.ready()),
              ),
            ],
          );
          addTearDown(c.dispose);
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              const TranslateScreen(),
              locale: Locale(language),
            ),
          );
          await tester.pumpAndSettle();
          final line = find.text(sentence[language]!);
          expect(line, findsOneWidget);
          // Where the count always was: red, centred, over the panes.
          expect(
            tester.widget<Text>(line).style?.color,
            Theme.of(tester.element(line)).colorScheme.error,
          );
          expect(tester.widget<Text>(line).textAlign, TextAlign.center);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('TR-35.2 A: ✕ on the original while its translation comes in', () {
    for (final language in ['en', 'zh']) {
      testWidgets('marks the kept words Stopped, as Stop does; a new '
          'translation clears it, $language', (tester) async {
        phone(tester);
        final stoppedWord = language == 'en' ? 'Stopped' : '已停止';
        final c = host();
        addTearDown(c.dispose);
        final ctl = c.read(translateControllerProvider.notifier);
        await tester.runAsync(() => pumpEventQueue());
        ctl.setSourceText('initial', 'Hello, how are you?');
        llm.text = 'Hola, ¿cómo';
        llm.gate = Completer<void>();
        final run = ctl.translate('initial');
        await tester.runAsync(() => pumpEventQueue());
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const TranslateScreen(),
            locale: Locale(language),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          ctl.state.entries.first.phase,
          TranslatePhase.working,
          reason: 'still coming in',
        );
        expect(find.text('Hola, ¿cómo'), findsOneWidget);
        expect(find.text(stoppedWord), findsNothing);

        // The original's ✕: the Clear above the other, on a phone.
        final l10n = AppLocalizations.of(
          tester.element(find.byType(TranslateScreen)),
        );
        final clears = findTooltip(l10n.actionClear).evaluate().toList()
          ..sort(
            (a, b) => tester
                .getTopLeft(find.byWidget(a.widget))
                .dy
                .compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy),
          );
        expect(clears, hasLength(2));
        await tester.tap(find.byWidget(clears.first.widget));
        await tester.pump();
        llm.gate!.complete();
        await tester.runAsync(() => run);
        await tester.pump(const Duration(milliseconds: 100));

        final entry = ctl.state.entries.singleWhere((e) => e.id == 'initial');
        expect(entry.source, '');
        expect(entry.translation, 'Hola, ¿cómo');
        expect(entry.phase, TranslatePhase.idle);
        expect(entry.stopped, isTrue);
        // The grey line Stop adds, above the kept words.
        final stopped = find.text(stoppedWord);
        expect(stopped, findsOneWidget);
        expect(
          tester.getBottomLeft(stopped).dy,
          lessThanOrEqualTo(tester.getTopLeft(find.text('Hola, ¿cómo')).dy),
        );
        expect(
          tester.widget<Text>(stopped).style?.color,
          Theme.of(tester.element(stopped)).colorScheme.onSurfaceVariant,
        );
        // Saved with its mark, as Stop saves it.
        await tester.runAsync(() => pumpEventQueue(times: 50));
        final raw = await tester.runAsync(
          () => c.read(settingsRepoProvider).getString('translate.history'),
        );
        final row = (jsonDecode(raw!) as List)
            .cast<Map<String, dynamic>>()
            .singleWhere((r) => r['id'] == 'initial');
        expect(row['stopped'], true);
        expect(row['tgt'], 'Hola, ¿cómo');

        // A new translation of the card clears it, as today.
        ctl.setSourceText('initial', 'Good morning');
        llm.text = 'Buenos días';
        llm.gate = null;
        await tester.runAsync(() => ctl.translate('initial'));
        await tester.pump(const Duration(milliseconds: 100));
        final next = ctl.state.entries.singleWhere((e) => e.id == 'initial');
        expect(next.stopped, isFalse);
        expect(next.translation, 'Buenos días');
        expect(find.text(stoppedWord), findsNothing);
        await tester.runAsync(() => pumpEventQueue(times: 50));
      });
    }

    test('✕ on a card that was not translating changes nothing', () async {
      final c = host();
      addTearDown(c.dispose);
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue(times: 50);
      ctl.state = ctl.state.copyWith(
        entries: const [
          TranslationEntry(
            id: 'done',
            source: 'Good night',
            translation: 'Buenas noches',
            phase: TranslatePhase.done,
            order: 1,
          ),
          TranslationEntry(
            id: 'stopped',
            source: 'Hello, how are you?',
            translation: 'Hola, ¿cómo',
            order: 2,
            stopped: true,
          ),
          TranslationEntry(id: 'blank'),
        ],
      );
      ctl.clearEntry('done');
      ctl.clearEntry('stopped');
      TranslationEntry entry(String id) =>
          ctl.state.entries.singleWhere((e) => e.id == id);
      expect(entry('done').source, '');
      expect(entry('done').translation, 'Buenas noches');
      expect(entry('done').stopped, isFalse);
      expect(entry('stopped').source, '');
      expect(entry('stopped').translation, 'Hola, ¿cómo');
      expect(entry('stopped').stopped, isTrue);
      await pumpEventQueue(times: 50);
    });

    test(
      '✕ before any word came in leaves no Stopped over an empty pane',
      () async {
        final c = host();
        addTearDown(c.dispose);
        final ctl = c.read(translateControllerProvider.notifier);
        await pumpEventQueue(times: 50);
        ctl.setSourceText('initial', 'Hello');
        llm.gate = Completer<void>();
        final run = ctl.translate('initial');
        await pumpEventQueue();
        expect(ctl.state.entries.single.phase, TranslatePhase.working);
        ctl.clearEntry('initial');
        llm.gate!.complete();
        await run;
        final entry = ctl.state.entries.single;
        expect(isBlankCard(entry), isTrue);
        expect(entry.stopped, isFalse);
        await pumpEventQueue(times: 50);
      },
    );
  });

  group('REG-303.23 A: a search with only the empty input card', () {
    for (final language in ['en', 'zh']) {
      testWidgets('says No matches under the search field; clearing the '
          'search removes it, $language', (tester) async {
        phone(tester);
        final message = language == 'en' ? 'No matches' : '没有匹配结果';
        final c = host();
        addTearDown(() async {
          await tester.runAsync(() => pumpEventQueue(times: 50));
          c.dispose();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const TranslateScreen(),
            locale: Locale(language),
          ),
        );
        await tester.runAsync(() => pumpEventQueue(times: 50));
        await tester.pumpAndSettle();
        final st = c.read(translateControllerProvider);
        expect(st.entries.every(isBlankCard), isTrue, reason: 'nothing saved');
        await openListSearch(tester);
        final field = find.descendant(
          of: find.byType(HistorySearchField),
          matching: find.byType(TextField),
        );
        expect(find.text(message), findsNothing);
        await tester.enterText(field, 'zebra');
        await tester.pumpAndSettle();
        final line = find.text(message);
        expect(line, findsOneWidget);
        // Grey and centred under the field, as on every other search.
        final search = tester.getRect(find.byType(HistorySearchField));
        final text = tester.getRect(line);
        expect(text.top, greaterThanOrEqualTo(search.bottom));
        expect(text.center.dx, closeTo(search.center.dx, 0.5));
        expect(
          tester.widget<Text>(line).style?.color,
          Theme.of(tester.element(line)).colorScheme.onSurfaceVariant,
        );
        await tester.enterText(field, '');
        await tester.pumpAndSettle();
        expect(find.text(message), findsNothing);
      });
    }
  });
}
