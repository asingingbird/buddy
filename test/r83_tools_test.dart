import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/rate_sparkline.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/book_flip_loader.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

// REG-303.25 A: the month's 22 working days, 10/19 to 11/17, as the card drew.
final _days = [
  for (var i = 0; i < 30; i++)
    if (DateTime(2026, 10, 19 + i).weekday <= DateTime.friday)
      DateTime(2026, 10, 19 + i),
];

List<FxPoint> _month(double first, double last) => [
  for (var i = 0; i < _days.length; i++)
    (date: _days[i], rate: first + (last - first) * i / (_days.length - 1)),
];

String _short(DateTime day) => '${day.month}/${day.day}';

class _Currency extends MockCurrencyController {
  _Currency(this.from, this.to, this.rate);
  final String from;
  final String to;
  final double rate;
  @override
  FxState build() => FxState(
    phase: FxPhase.done,
    result: FxResult(
      from: from,
      to: to,
      amount: 1,
      converted: rate,
      rate: rate,
      asOf: '2026-11-17',
    ),
  );
}

class _History extends MockFxHistoryController {
  _History(this.from, this.to, this.points);
  final String from;
  final String to;
  final List<FxPoint> points;
  @override
  FxHistoryState build() => FxHistoryState(
    phase: FxHistoryPhase.done,
    points: points,
    availableRanges: const [FxRange.week, FxRange.month, FxRange.year],
    range: FxRange.month,
    from: from,
    to: to,
  );
}

class _Prefs extends ConvertPrefsNotifier {
  _Prefs(this.from, this.to);
  final String from;
  final String to;
  @override
  ConvertPrefs build() => ConvertPrefs(loaded: true, curFrom: from, curTo: to);
}

class _Catalog extends CurrencyCatalog {
  _Catalog(this.codes);
  final List<String> codes;
  @override
  List<String> build() => codes;
}

// TOOLS-44.1 A: each request a stream the test drives. Removing a model
// cancels its running requests' tokens, as LlmService.cancelRequestsFor
// does, and the request then ends as a cancelled transport ends it.
class _Llm implements LlmService {
  final streams = <StreamController<LlmStreamEvent>>[];
  final tokens = <LlmCancelToken?>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    tokens.add(cancel);
    return stream.stream;
  }

  @override
  void cancelRequestsFor(String modelRef) {
    for (final (i, token) in tokens.indexed) {
      if (token == null || token.isCancelled) continue;
      token.cancel();
      streams[i]
        ..add(const StreamError(LlmError(LlmErrorKind.cancelled, 'cancelled')))
        ..close();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoDictionary extends YoudaoDictionaryService {
  _NoDictionary() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

const _word = YoudaoEntry(
  word: 'serendipity',
  direction: DictDirection.en2zh,
  definitions: ['n. 意外发现珍奇事物的本领；机缘凑巧'],
);
const _block =
    '{"forms":[{"word":"serendipitous","labelEn":"adj.","labelZh":"形容词",'
    '"noteEn":"found by happy chance","noteZh":"偶然发现的"}],"synonyms":[]}';

void main() {
  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    final flags = await rootBundle.load('assets/fonts/TwemojiMozilla.ttf');
    await (FontLoader('TwemojiFlags')..addFont(Future.value(flags))).load();
  });

  group('REG-303.25 A: the month chart shows four dates when seven crowd', () {
    final pairs = {
      'CNY→USD': ('CNY', 'USD', 0.1404, 0.1410),
      // The widest rate labels, so the narrowest plot.
      'IDR→USD': ('IDR', 'USD', 0.0000604, 0.0000598),
    };
    for (final language in ['en', 'zh']) {
      for (final width in [360.0, 390.0, 768.0, 1280.0]) {
        for (final MapEntry(key: name, value: pair) in pairs.entries) {
          testWidgets('$language ${width.toInt()} px $name', (tester) async {
            final (from, to, first, last) = pair;
            final points = _month(first, last);
            tester.view.devicePixelRatio = 1;
            tester.view.physicalSize = Size(width, width > 1000 ? 800 : 844);
            addTearDown(tester.view.resetPhysicalSize);
            addTearDown(tester.view.resetDevicePixelRatio);
            await tester.pumpWidget(
              ProviderScope(
                overrides: [
                  currencyControllerProvider.overrideWith(
                    () => _Currency(from, to, last),
                  ),
                  fxHistoryControllerProvider.overrideWith(
                    () => _History(from, to, points),
                  ),
                  convertPrefsProvider.overrideWith(() => _Prefs(from, to)),
                  currencyCatalogProvider.overrideWith(
                    () => _Catalog([from, to]),
                  ),
                ],
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  locale: Locale(language),
                  localizationsDelegates: appLocalizationsDelegates,
                  supportedLocales: AppLocalizations.supportedLocales,
                  theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
                  home: const ConvertScreen(),
                ),
              ),
            );
            await tester.pumpAndSettle();
            await tester.tap(
              find.text(language == 'en' ? 'Rate history' : '汇率历史'),
            );
            await tester.pumpAndSettle();
            await tester.ensureVisible(find.byType(RateSparkline));
            await tester.pumpAndSettle();

            final chart = tester.widget<LineChart>(find.byType(LineChart));
            final chartRect = tester.getRect(find.byType(LineChart));
            final reserve =
                chart.data.titlesData.leftTitles.sideTitles.reservedSize;
            final plot = chartRect.width - reserve;
            final cardRect = tester.getRect(
              find
                  .ancestor(
                    of: find.byType(RateSparkline),
                    matching: find.byWidgetPredicate(
                      (widget) =>
                          widget is Material &&
                          widget.shape is RoundedRectangleBorder,
                    ),
                  )
                  .first,
            );

            // The dates drawn under the plot, left to right.
            final drawn = [
              for (final element
                  in find
                      .descendant(
                        of: find.byType(RateSparkline),
                        matching: find.byWidgetPredicate(
                          (widget) =>
                              widget is Text &&
                              (widget.data ?? '').contains('/'),
                        ),
                      )
                      .evaluate())
                (
                  element.widget as Text,
                  tester.getRect(find.byWidget(element.widget)),
                ),
            ]..sort((a, b) => a.$2.center.dx.compareTo(b.$2.center.dx));
            final phone = width < 600;
            final expected = phone
                ? const [0, 7, 14, 21]
                : const [0, 4, 7, 11, 14, 18, 21];
            expect(
              [for (final (text, _) in drawn) text.data],
              [for (final index in expected) _short(_days[index])],
              reason: phone
                  ? 'seven dates would come closer than 6 px: the first, two '
                        'between and the last'
                  : 'a wide screen has the room for seven',
            );
            final text = <Rect>[];
            for (final (i, (label, box)) in drawn.indexed) {
              // Each still centred on its own point.
              expect(
                box.center.dx,
                closeTo(
                  chartRect.left + reserve + plot * expected[i] / 21,
                  0.01,
                ),
              );
              final painter = TextPainter(
                text: TextSpan(text: label.data, style: label.style),
                textDirection: TextDirection.ltr,
              )..layout();
              text.add(
                Rect.fromCenter(
                  center: box.center,
                  width: painter.width,
                  height: painter.height,
                ),
              );
              painter.dispose();
            }
            for (var i = 1; i < text.length; i++) {
              expect(
                text[i].left - text[i - 1].right,
                greaterThanOrEqualTo(6),
                reason: '${drawn[i - 1].$1.data} and ${drawn[i].$1.data}',
              );
            }
            // The right-hand padding and the first date's inset stay.
            expect(
              cardRect.right - drawn.last.$2.right,
              greaterThanOrEqualTo(16),
            );
            expect(
              drawn.first.$2.left,
              greaterThanOrEqualTo(cardRect.left + 16),
            );

            // Every point stays, and so do the four rate labels, which set
            // the plot's left edge.
            final bar = chart.data.lineBarsData.single;
            expect(bar.spots.map((spot) => spot.x), [
              for (var i = 0; i < 22; i++) i.toDouble(),
            ]);
            final rates = [
              for (final element
                  in find
                      .descendant(
                        of: find.byType(LineChart),
                        matching: find.byType(Text),
                      )
                      .evaluate())
                element.widget as Text,
            ];
            expect(rates, hasLength(4));
            var widest = 0.0;
            for (final rate in rates) {
              final painter = TextPainter(
                text: TextSpan(text: rate.data, style: rate.style),
                textDirection: TextDirection.ltr,
              )..layout();
              widest = widest > painter.width ? widest : painter.width;
              painter.dispose();
            }
            expect(reserve, closeTo(widest + 12, 0.01));

            // The tooltip still names a point's date, one without a label too.
            final items = chart.data.lineTouchData.touchTooltipData
                .getTooltipItems([LineBarSpot(bar, 0, bar.spots[4])]);
            expect(items.single!.text, endsWith('\n2026-10-23'));
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  });

  group('TOOLS-44.1 A: a stopped Forms & synonyms card says Stopped', () {
    late AppDatabase db;
    late _Llm llm;
    late ProviderContainer c;

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      llm = _Llm();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
          youdaoDictionaryServiceProvider.overrideWithValue(_NoDictionary()),
        ],
      );
    });
    tearDown(() async {
      c.dispose();
      // A failed expectation can leave a query waiting on the test's clock:
      // closing must not wait on it for the test's whole timeout.
      await db.close().timeout(const Duration(seconds: 5), onTimeout: () {});
    });

    Future<void> seed(WidgetTester tester, {bool saved = false}) =>
        tester.runAsync(() async {
          await c
              .read(settingsRepoProvider)
              .setBool('dictionary.dailySentence.enabled', false);
          await c.read(dictionaryModelProvider.notifier).set('p/m');
          await c.read(dictionaryCacheProvider).put(_word);
          if (saved) {
            await c.read(savedWordsRepoProvider).add('serendipity', 'en2zh');
          }
        });

    // Real time for the database and the model's stream, and frames for the
    // screen, until [done].
    Future<void> until(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 400 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
      expect(done(), isTrue);
    }

    bool shown(Finder finder) => finder.evaluate().isNotEmpty;

    // The model's reply to the latest call, and what the screen makes of it.
    Future<void> reply(WidgetTester tester, String text) async {
      await tester.runAsync(() async {
        llm.streams.last.add(TextDelta(text));
        await llm.streams.last.close();
      });
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
    }

    Future<void> removeModel(WidgetTester tester) async {
      await tester.runAsync(() async => llm.cancelRequestsFor('p/m'));
      await until(tester, () => !shown(find.byType(CircleStopButton)));
    }

    for (final language in ['en', 'zh']) {
      final en = language == 'en';
      final title = en ? 'Forms & synonyms' : '形态与近义词';
      final stopped = en ? 'Stopped' : '已停止';
      final none = en ? 'No forms or synonyms available.' : '没有可用的形态或近义词。';
      final askAgain = en ? 'Ask the model again' : '重新询问模型';

      // Where and how the card's message is drawn.
      (Offset, TextStyle?, TextAlign?) message(WidgetTester tester, String s) {
        final finder = find.text(s);
        expect(finder, findsOneWidget);
        final text = tester.widget<Text>(finder);
        return (tester.getCenter(finder), text.style, text.textAlign);
      }

      // Unfolds the card while its call runs (the book shows), if folded.
      Future<void> unfold(WidgetTester tester) async {
        if (find.byType(BookFlipLoader).evaluate().isEmpty) {
          await tester.ensureVisible(find.text(title));
          await tester.tap(find.text(title));
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(BookFlipLoader), findsOneWidget);
      }

      Future<void> tapVisible(WidgetTester tester, Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.pump();
        await tester.tap(finder);
        await tester.pump();
      }

      // A lookup of the word, its Forms & synonyms asked for at once.
      Future<void> look(WidgetTester tester) async {
        final count = llm.streams.length;
        unawaited(
          c.read(dictionaryControllerProvider.notifier).lookup('serendipity'),
        );
        await until(tester, () => llm.streams.length > count);
        await unfold(tester);
      }

      testWidgets('$language Lookup: Stop says $stopped where a reply with '
          'none says $none, and ↻ asks again', (tester) async {
        await seed(tester);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const DictionaryScreen(),
            locale: Locale(language),
          ),
        );
        await look(tester);

        // A reply that really had none keeps its message.
        await reply(tester, '{}');
        await until(tester, () => !shown(find.byType(BookFlipLoader)));
        final empty = message(tester, none);
        expect(find.text(stopped), findsNothing);

        // ↻, then Stop: the same place and style say Stopped.
        await tapVisible(tester, findTooltip(askAgain));
        await until(tester, () => llm.streams.length == 2);
        await unfold(tester);
        await tapVisible(tester, find.byType(CircleStopButton));
        expect(llm.tokens.last!.isCancelled, isTrue);
        expect(find.byType(BookFlipLoader), findsNothing);
        expect(find.text(none), findsNothing);
        expect(message(tester, stopped), empty);
        // A reply after Stop changes nothing.
        await reply(tester, _block);
        expect(message(tester, stopped), empty);
        expect(find.text('serendipitous'), findsNothing);

        // ↻ still asks the model again, and its block replaces Stopped.
        await tapVisible(tester, findTooltip(askAgain));
        await until(tester, () => llm.streams.length == 3);
        await unfold(tester);
        await reply(tester, _block);
        await until(tester, () => shown(find.text('serendipitous')));
        expect(find.text('serendipitous'), findsOneWidget);
        expect(find.text(stopped), findsNothing);
        expect(find.text(none), findsNothing);
      });

      testWidgets('$language Lookup: the first pass stopped says $stopped', (
        tester,
      ) async {
        await seed(tester);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const DictionaryScreen(),
            locale: Locale(language),
          ),
        );
        await look(tester);
        await tapVisible(tester, find.byType(CircleStopButton));
        expect(find.text(stopped), findsOneWidget);
        expect(find.text(none), findsNothing);
        // A new lookup asks again, and its reply with none says so.
        await look(tester);
        await reply(tester, '{}');
        await until(tester, () => !shown(find.byType(BookFlipLoader)));
        expect(find.text(stopped), findsNothing);
        expect(find.text(none), findsOneWidget);
      });

      testWidgets('$language Lookup: removing the model mid-call leaves what '
          'Stop leaves, $stopped (XC-68 line 1)', (tester) async {
        await seed(tester);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const DictionaryScreen(),
            locale: Locale(language),
          ),
        );
        await look(tester);
        await removeModel(tester);
        expect(find.text(stopped), findsOneWidget);
        expect(find.text(none), findsNothing);
      });

      // Saved words' card for the word, Forms & synonyms unfolded, and its
      // message before anything is asked.
      Future<(Offset, TextStyle?, TextAlign?)> openSaved(
        WidgetTester tester,
      ) async {
        await seed(tester, saved: true);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const SavedWordsScreen(),
            locale: Locale(language),
          ),
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        await tester.tap(find.text('serendipity'));
        await tester.pump();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text(title));
        await tester.pumpAndSettle();
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        return message(tester, none);
      }

      Future<void> ask(WidgetTester tester) async {
        final count = llm.streams.length;
        await tapVisible(tester, findTooltip(askAgain));
        await until(tester, () => llm.streams.length > count);
        await unfold(tester);
      }

      testWidgets('$language Saved words: Stop says $stopped where the card '
          'says $none, and ↻ asks again', (tester) async {
        final empty = await openSaved(tester);
        await ask(tester);
        await tapVisible(tester, find.byType(CircleStopButton));
        expect(llm.tokens.last!.isCancelled, isTrue);
        expect(find.text(none), findsNothing);
        expect(message(tester, stopped), empty);

        // ↻ asks again, and a reply with none says so.
        await ask(tester);
        await reply(tester, '{}');
        await until(tester, () => !shown(find.byType(BookFlipLoader)));
        expect(find.text(stopped), findsNothing);
        expect(message(tester, none), empty);
      });

      testWidgets('$language Saved words: removing the model mid-call leaves '
          'what Stop leaves, $stopped (XC-68 line 1)', (tester) async {
        final empty = await openSaved(tester);
        await ask(tester);
        await removeModel(tester);
        expect(find.text(none), findsNothing);
        expect(message(tester, stopped), empty);
      });
    }
  });
}
