import 'dart:async';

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
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

/// The real controller, starting from [seed].
class _Seeded extends TranslateController {
  _Seeded(this.seed);
  final TranslateState seed;
  @override
  TranslateState build() {
    super.build();
    return seed;
  }
}

/// A model that never answers: a run stays under way.
class _HeldLlm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Completer<void>().future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The owner's XC-71.5 A (2026-11-27): each Clear (✕) of a Translate card
/// is greyed while its pane is empty and nothing runs in it, as Copy, Read
/// and Delete beside it are (XC-70.4 A); on a blank card both were live, a
/// tap did nothing and a screen reader offered "Clear, button". A Clear
/// stays live while it still does something: the source's stops dictation
/// into the card, the translation's stops a run under way or clears its red
/// line or its "Stopped" (XC71.5-ERROR C).
void main() {
  late ProviderContainer container;

  Future<void> pump(
    WidgetTester tester,
    TranslateState seed, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(_Chat.new),
        translateModelRefProvider.overrideWith(_Model.new),
        translateControllerProvider.overrideWith(() => _Seeded(seed)),
        llmServiceProvider.overrideWithValue(_HeldLlm()),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen(), locale: locale),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// Card [id]'s two Clear buttons, source first: live or greyed.
  List<bool> clears(String id) => [
    for (final e
        in find
            .descendant(
              of: find.byKey(ValueKey(('translate.card', id))),
              matching: find.ancestor(
                of: findTooltip(_en.actionClear),
                matching: find.byType(IconButton),
              ),
            )
            .evaluate())
      (e.widget as IconButton).onPressed != null,
  ];

  const blank = TranslationEntry(id: 'blank');

  testWidgets('a blank card greys both, and typing a word makes the '
      "source's live", (tester) async {
    await pump(
      tester,
      const TranslateState(
        entries: [blank],
        imageEntries: [],
        target: TranslateLang.zh,
      ),
    );
    expect(clears('blank'), [false, false]);
    await tester.enterText(find.byType(TextField).last, 'Good');
    await tester.pump();
    expect(clears('blank'), [true, false]);
  });

  testWidgets('a card being translated keeps its translation Clear live '
      'before a word arrives; Clear stops the run', (tester) async {
    await pump(
      tester,
      const TranslateState(
        entries: [
          TranslationEntry(id: 'a', source: 'Good morning', order: 10),
          blank,
        ],
        imageEntries: [],
        target: TranslateLang.zh,
      ),
    );
    expect(clears('a'), [true, false]);
    await tester.tap(findTooltip(_en.navTranslate).first);
    await tester.pump(const Duration(milliseconds: 100));
    TranslationEntry card() =>
        container.read(translateControllerProvider).entries.first;
    expect(card().phase, TranslatePhase.working);
    expect(card().translation, isEmpty);
    expect(clears('a'), [true, true]);
    await tester.tap(
      find
          .descendant(
            of: find.byKey(const ValueKey(('translate.card', 'a'))),
            matching: findTooltip(_en.actionClear),
          )
          .last,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(card().phase, TranslatePhase.idle);
    expect(clears('a'), [true, false]);
  });

  testWidgets('a translation pane with only its red line keeps its Clear '
      'live', (tester) async {
    await pump(
      tester,
      const TranslateState(
        entries: [
          TranslationEntry(
            id: 'a',
            source: 'Good morning',
            phase: TranslatePhase.error,
            error: 'Something went wrong.',
            order: 10,
          ),
          blank,
        ],
        imageEntries: [],
        target: TranslateLang.zh,
      ),
    );
    expect(find.text('Something went wrong.'), findsOneWidget);
    expect(clears('a'), [true, true]);
  });

  // XC71.5-ERROR C (owner, 2026-11-27): the translation's Clear is grey only
  // when its pane shows nothing at all and nothing runs; "Stopped" alone
  // counts as the red line does.
  for (final (locale, stopped) in [('en', 'Stopped'), ('zh', '已停止')]) {
    testWidgets('a translation pane with only "Stopped" keeps its Clear '
        'live, and a tap takes the line away ($locale)', (tester) async {
      await pump(
        tester,
        const TranslateState(
          entries: [
            TranslationEntry(
              id: 'a',
              source: 'Good morning',
              stopped: true,
              order: 10,
            ),
            blank,
          ],
          imageEntries: [],
          target: TranslateLang.zh,
        ),
        locale: Locale(locale),
      );
      final l10n = lookupAppLocalizations(Locale(locale));
      expect(l10n.actionStopped, stopped);
      expect(find.text(stopped), findsOneWidget);
      final card = find.byKey(const ValueKey(('translate.card', 'a')));
      List<bool> both() => [
        for (final e
            in find
                .descendant(
                  of: card,
                  matching: find.ancestor(
                    of: findTooltip(l10n.actionClear),
                    matching: find.byType(IconButton),
                  ),
                )
                .evaluate())
          (e.widget as IconButton).onPressed != null,
      ];
      expect(both(), [true, true]);
      await tester.tap(
        find.descendant(of: card, matching: findTooltip(l10n.actionClear)).last,
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text(stopped), findsNothing);
      final entry = container.read(translateControllerProvider).entries.first;
      expect(entry.stopped, isFalse);
      expect(entry.source, 'Good morning', reason: 'the source stays');
      expect(both(), [true, false], reason: 'nothing left to clear');
    });
  }

  testWidgets('an empty card being dictated into keeps its source Clear '
      'live', (tester) async {
    await pump(
      tester,
      const TranslateState(
        entries: [blank],
        imageEntries: [],
        target: TranslateLang.zh,
        listening: true,
        listeningEntryId: 'blank',
      ),
    );
    expect(clears('blank'), [true, false]);
  });
}
