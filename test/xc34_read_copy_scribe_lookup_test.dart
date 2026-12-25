import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// XC-34 (owner, seventh review): Scribe's result and Lookup's AI answer read
/// aloud through Translate's shared control, and Lookup's answer can be copied.
/// XC-41.2 (owner, 2026-11-08, A): an answer saved with its word has the same
/// row in Saved words.

class _Speech implements SpeechService {
  late final events = StreamController<TtsEvent>(
    onCancel: () => cancellations++,
  );
  String? detected;
  String? spoken;
  int cancellations = 0;

  @override
  String detectReadAloudLanguage(String text) {
    detected = text;
    return 'en';
  }

  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('test');

  @override
  Stream<TtsEvent> speak(
    String text, {
    String? localeId,
    String? instruct,
    bool updateChatFallback = false,
  }) {
    spoken = text;
    return events.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scribe extends ScribeController {
  _Scribe(this.phase);
  final ScribePhase phase;
  @override
  ScribeState build() => ScribeState(
    entries: [
      ScribeEntry(
        id: 'note',
        input: 'Source text',
        output: 'Useful writing',
        title: 'My note',
        phase: phase,
      ),
    ],
  );
}

class _Lookup extends DictionaryController {
  _Lookup(this.phase);
  final DictPhase phase;
  @override
  DictState build() {
    super.build();
    return DictState(
      phase: phase,
      word: 'skiped',
      markdown:
          'Do you mean: skipped · skimmed\n\nMeaning: To jump over lightly [1].',
      citations: const {
        1: Citation(title: 'Skip', url: 'https://example.com/skip'),
      },
    );
  }
}

class _LookupModel extends DictionaryModelNotifier {
  @override
  String? build() => 'p1/m1';
}

/// Today's sentence, hidden or not.
class _Sentence extends DailySentenceController {
  _Sentence({this.hidden = false});
  final bool hidden;
  @override
  Future<DailySentence?> build() async => DailySentence(
    en: 'Well begun is half done.',
    zh: '好的开始是成功的一半。',
    author: 'Aristotle',
    source: 'Politics',
    modelRef: 'p1/m1',
    hidden: hidden,
  );
}

void main() {
  late AppDatabase db;
  late _Speech speech;
  String? copied;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    speech = _Speech();
    copied = null;
  });
  tearDown(() => db.close());

  /// [settle] false for a request in flight, whose Stop keeps animating.
  Future<void> pump(
    WidgetTester tester,
    Widget screen,
    List<Override> overrides, {
    bool settle = true,
  }) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(speech),
        ...overrides,
      ],
    );
    addTearDown(c.dispose);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.pumpWidget(l10nProviderHost(c, screen));
    await tester.runAsync(pumpEventQueue);
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  /// Copy puts [text] on the clipboard; Read speaks [text], becomes the
  /// chip's Stop, and Stop ends that utterance and restores Read.
  Future<void> copyThenReadAndStop(WidgetTester tester, String text) async {
    await tester.ensureVisible(find.byType(CopyButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CopyButton));
    await tester.pumpAndSettle();
    expect(copied, text);

    final read = findTooltip('Read');
    expect(read, findsOneWidget);
    await tester.tap(read);
    await tester.pump();
    expect(speech.detected, text, reason: 'the language is detected');
    expect(speech.spoken, text);
    final stop = find.byType(MessageActionStop);
    expect(stop, findsOneWidget);
    expect(read, findsNothing);
    await tester.tap(stop);
    await tester.pump();
    expect(speech.cancellations, 1);
    expect(stop, findsNothing);
    expect(read, findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 2));
  }

  // As the AI answer on the same page (owner, 2026-11-25, XC-70.9 A).
  testWidgets('XC-70.9 Sentence of the day: Copy copies the English and '
      'Chinese lines, Read reads the English line and stops, Report stays '
      'last', (tester) async {
    await pump(tester, const DictionaryScreen(), [
      dictionaryModelProvider.overrideWith(_LookupModel.new),
      dailySentenceProvider.overrideWith(_Sentence.new),
    ]);
    final copy = find.byType(CopyButton);
    final read = findTooltip('Read');
    final report = findTooltip('Report');
    expect(copy, findsOneWidget);
    expect(read, findsOneWidget);
    expect(report, findsOneWidget);
    // Copy, Read, then Report, in one row.
    final copyAt = tester.getCenter(copy);
    final readAt = tester.getCenter(read);
    final reportAt = tester.getCenter(report);
    expect(readAt.dy, closeTo(copyAt.dy, 1));
    expect(reportAt.dy, closeTo(copyAt.dy, 1));
    expect(copyAt.dx, lessThan(readAt.dx));
    expect(readAt.dx, lessThan(reportAt.dx));

    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(copied, 'Well begun is half done.\n好的开始是成功的一半。');

    await tester.tap(read);
    await tester.pump();
    expect(speech.spoken, 'Well begun is half done.');
    expect(speech.detected, isNull, reason: 'the line is English');
    final stop = find.byType(MessageActionStop);
    expect(stop, findsOneWidget);
    await tester.tap(stop);
    await tester.pump();
    expect(speech.cancellations, 1);
    expect(read, findsOneWidget);
    await tester.pumpAndSettle(const Duration(seconds: 2));

    await tester.tap(report);
    await tester.pumpAndSettle();
    expect(find.text('Report this result'), findsOneWidget);
  });

  testWidgets('XC-70.9 a hidden Sentence of the day has no Copy or Read', (
    tester,
  ) async {
    await pump(tester, const DictionaryScreen(), [
      dictionaryModelProvider.overrideWith(_LookupModel.new),
      dailySentenceProvider.overrideWith(() => _Sentence(hidden: true)),
    ]);
    expect(find.text('Show'), findsOneWidget);
    expect(find.byType(CopyButton), findsNothing);
    expect(findTooltip('Read'), findsNothing);
  });

  testWidgets('XC-34 Scribe result: Copy, and Read starts and stops', (
    tester,
  ) async {
    await pump(tester, const ScribeScreen(), [
      scribeControllerProvider.overrideWith(() => _Scribe(ScribePhase.done)),
    ]);
    await copyThenReadAndStop(tester, 'Useful writing');
  });

  testWidgets('XC-34 Scribe offers Read once the result stops streaming', (
    tester,
  ) async {
    await pump(tester, const ScribeScreen(), [
      scribeControllerProvider.overrideWith(() => _Scribe(ScribePhase.working)),
    ]);
    expect(find.byType(CopyButton), findsOneWidget);
    expect(findTooltip('Read'), findsNothing);
  });

  testWidgets(
    'XC-34 Lookup AI answer: Copy copies the answer, Read starts and stops',
    (tester) async {
      await pump(tester, const DictionaryScreen(), [
        dictionaryControllerProvider.overrideWith(
          () => _Lookup(DictPhase.done),
        ),
      ]);
      // The suggestions as the words the card shows, without the citation
      // numbers Sources lists.
      await copyThenReadAndStop(
        tester,
        '**Do you mean:**\nskipped · skimmed\n\n**Meaning:**\n'
        'To jump over lightly.',
      );
    },
  );

  testWidgets('XC-34 Lookup offers Copy and Read once the answer is complete', (
    tester,
  ) async {
    await pump(tester, const DictionaryScreen(), [
      dictionaryControllerProvider.overrideWith(
        () => _Lookup(DictPhase.aiFallback),
      ),
    ], settle: false);
    // The search field holds the kept word; the card shows it once.
    expect(find.text('skiped'), findsNWidgets(2));
    expect(
      find.descendant(
        of: find.byType(TextField),
        matching: find.text('skiped'),
      ),
      findsOneWidget,
    );
    expect(find.byType(CopyButton), findsNothing);
    expect(findTooltip('Read'), findsNothing);
  });

  testWidgets('XC-41.2 a saved AI answer has Lookup\'s Copy, Read and Report, '
      'taking the answer as Lookup does; Hide takes them all away', (
    tester,
  ) async {
    // Given Lookup's answer saved with its word, in card view; its sources are
    // not kept, so its citation number means nothing.
    await tester.runAsync(() async {
      await SettingsRepo(db).setBool('dictionary.savedWords.cardView', true);
      await SavedWordsRepo(db).upsert(
        SavedWord(
          'skiped',
          'en2zh',
          DateTime(2026, 11, 8),
          enrichment: const SavedAiAnswer(
            markdown:
                '**Do you mean:**\n[[skipped]] · [[skimmed]]\n\n'
                '**Meaning:**\nTo jump over lightly [1].',
          ).encode(),
        ),
      );
    });
    await pump(tester, const SavedWordsScreen(), const []);
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (findTooltip('Report').evaluate().isEmpty &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pumpAndSettle();
    }

    // Then the row under it is Lookup's: Copy, Read, then Report.
    final row = [
      find.byType(CopyButton),
      findTooltip('Read'),
      findTooltip('Report'),
    ];
    for (final button in row) {
      expect(button, findsOneWidget);
    }
    final x = [for (final button in row) tester.getCenter(button).dx];
    expect(x, orderedEquals([...x]..sort()));
    // And Copy and Read take the suggestions as words, without the number.
    await copyThenReadAndStop(
      tester,
      '**Do you mean:**\nskipped · skimmed\n\n**Meaning:**\n'
      'To jump over lightly.',
    );

    // When the answer is hidden, the whole row goes with it.
    await tester.tap(findTooltip('Report'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Hide result'));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    expect(find.text('You hid this result on this device.'), findsOneWidget);
    for (final button in row) {
      expect(button, findsNothing);
    }
  });
}
