import 'dart:convert';

import 'package:buddy/core/fuzzy.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/convert/regional_amount.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/dictionary/widgets/explore_panel.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown_widget/markdown_widget.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/latin_letters.dart';
import 'support/mock_fx_providers.dart';
import 'support/tooltip_finder.dart';

// ---- Convert ---------------------------------------------------------------

TextEditingValue _paste(RegionalAmountFormatter formatter, String text) =>
    formatter.formatEditUpdate(
      TextEditingValue.empty,
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );

/// Converts whatever amount the screen asks for, and remembers it.
class _Currency extends MockCurrencyController {
  final amounts = <double>[];

  FxState _done(double amount, String from, String to) {
    amounts.add(amount);
    return FxState(
      phase: FxPhase.done,
      result: FxResult(
        from: from,
        to: to,
        amount: amount,
        converted: amount * 0.86,
        rate: 0.86,
        asOf: '2026-11-17',
      ),
    );
  }

  @override
  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) async => state = _done(amount, from, to);

  @override
  void recompute({
    required double amount,
    required String from,
    required String to,
  }) => state = _done(amount, from, to);

  @override
  void clear() => state = const FxState();
}

class _Prefs extends ConvertPrefsNotifier {
  @override
  ConvertPrefs build() =>
      const ConvertPrefs(loaded: true, curFrom: 'USD', curTo: 'EUR');
}

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => ['EUR', 'USD'];
}

/// fuzzy.dart's fold at 24ce017c, plus the apostrophe forms TOOLS-44 line 3
/// adds: the faster fold must read every character exactly as it does.
/// XC-73.15 A (owner, 2026-12-01) widened the rule: every Latin letter
/// Unicode breaks apart reads as its base letter ([latinLetterParts], then
/// the old fold on that base: ǣ is æ, read "ae"), and the long s as s, its
/// capital being S. A separate mark after a letter is in
/// xc73_accent_fold_test.dart: one code unit alone keeps its marks.
String _referenceFold(String text) {
  final lower = text.toLowerCase();
  final out = StringBuffer();
  for (var i = 0; i < lower.length; i++) {
    final char = _latinBases[lower[i]] ?? lower[i];
    out.write(switch (char) {
      'à' || 'á' || 'â' || 'ã' || 'ä' || 'å' || 'ā' || 'ă' || 'ą' => 'a',
      'ç' || 'ć' || 'ĉ' || 'ċ' || 'č' => 'c',
      'ď' || 'đ' => 'd',
      'è' || 'é' || 'ê' || 'ë' || 'ē' || 'ĕ' || 'ė' || 'ę' || 'ě' => 'e',
      'ĝ' || 'ğ' || 'ġ' || 'ģ' => 'g',
      'ĥ' || 'ħ' => 'h',
      'ì' || 'í' || 'î' || 'ï' || 'ĩ' || 'ī' || 'ĭ' || 'į' || 'ı' => 'i',
      'ĵ' => 'j',
      'ķ' => 'k',
      'ĺ' || 'ļ' || 'ľ' || 'ŀ' || 'ł' => 'l',
      'ñ' || 'ń' || 'ņ' || 'ň' => 'n',
      'ò' || 'ó' || 'ô' || 'õ' || 'ö' || 'ø' || 'ō' || 'ŏ' || 'ő' => 'o',
      'ŕ' || 'ŗ' || 'ř' => 'r',
      'ś' || 'ŝ' || 'ş' || 'š' => 's',
      'ţ' || 'ť' || 'ŧ' => 't',
      'ù' || 'ú' || 'û' || 'ü' || 'ũ' || 'ū' || 'ŭ' || 'ů' || 'ű' || 'ų' => 'u',
      'ŵ' => 'w',
      'ý' || 'ÿ' || 'ŷ' => 'y',
      'ź' || 'ż' || 'ž' => 'z',
      'ſ' => 's',
      'ß' => 'ss',
      'æ' => 'ae',
      'œ' => 'oe',
      '’' || 'ʻ' || 'ʼ' || '‘' => "'",
      _ => char,
    });
  }
  return out.toString();
}

/// Each Latin letter Unicode breaks apart and its base letter.
final _latinBases = {
  for (final (letter, parts) in latinLetterParts) letter: parts[0],
};

/// fuzzyScore before accents were folded (59d0bac1): lowercasing only, the
/// cost a keystroke had then.
int? _lowercaseScore(String query, String target) {
  if (query.isEmpty) return 0;
  final q = query.toLowerCase();
  final t = target.toLowerCase();
  if (t == q) return 1000;
  final idx = t.indexOf(q);
  if (idx >= 0) return 800 - idx;
  var score = 0;
  var ti = 0;
  var lastMatch = -2;
  var matched = 0;
  for (var qi = 0; qi < q.length; qi++) {
    final ch = q[qi];
    var found = -1;
    for (; ti < t.length; ti++) {
      if (t[ti] == ch) {
        found = ti;
        break;
      }
    }
    if (found < 0) return null;
    matched++;
    score += 10;
    if (found == lastMatch + 1) score += 15;
    if (found == 0) score += 10;
    lastMatch = found;
    ti = found + 1;
  }
  score += ((matched / t.length) * 50).round();
  return score;
}

Future<List<String>> _currencyTerms() async => [
  for (final language in ['en', 'zh'])
    for (final code in currenciesByName)
      ...currencyInfoOf(
        code,
      ).searchTerms(await AppLocalizations.delegate.load(Locale(language))),
];

// ---- Scribe ----------------------------------------------------------------

const _resultA =
    '# Result A\n\nSome **bold** words and a list:\n\n- one\n- two';
const _resultB = '## Result B\n\n| a | b |\n|---|---|\n| 1 | 2 |';

// ---- Weather ---------------------------------------------------------------

/// A time parsed on a phone at UTC+8, whatever zone the test runs in: its
/// fields are the wall clock, its instant eight hours earlier.
class _Plus8 implements DateTime {
  _Plus8(this._wall);
  final DateTime _wall;
  DateTime get _instant => _wall.subtract(const Duration(hours: 8));
  @override
  int get year => _wall.year;
  @override
  int get month => _wall.month;
  @override
  int get day => _wall.day;
  @override
  int get hour => _wall.hour;
  @override
  int get minute => _wall.minute;
  @override
  int get second => _wall.second;
  @override
  int get millisecond => _wall.millisecond;
  @override
  int get microsecond => _wall.microsecond;
  @override
  int get weekday => _wall.weekday;
  @override
  bool get isUtc => false;
  @override
  Duration get timeZoneOffset => const Duration(hours: 8);
  @override
  String get timeZoneName => '+08';
  @override
  int get millisecondsSinceEpoch => _instant.millisecondsSinceEpoch;
  @override
  int get microsecondsSinceEpoch => _instant.microsecondsSinceEpoch;
  @override
  bool isBefore(DateTime other) =>
      microsecondsSinceEpoch < other.microsecondsSinceEpoch;
  @override
  bool isAfter(DateTime other) =>
      microsecondsSinceEpoch > other.microsecondsSinceEpoch;
  @override
  bool isAtSameMomentAs(DateTime other) =>
      microsecondsSinceEpoch == other.microsecondsSinceEpoch;
  @override
  int compareTo(DateTime other) =>
      microsecondsSinceEpoch.compareTo(other.microsecondsSinceEpoch);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Results extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'a',
        input: 'Notes A',
        mode: ScribeMode.format,
        output: _resultA,
        phase: ScribePhase.done,
        title: 'A',
        titleEdited: true,
      ),
      ScribeEntry(
        id: 'b',
        input: 'Notes B',
        mode: ScribeMode.format,
        output: _resultB,
        phase: ScribePhase.done,
        title: 'B',
        titleEdited: true,
      ),
    ],
  );

  /// A streamed part of a Format run into card [id].
  void part(String id, String output) => state = state.copyWith(
    entries: [
      for (final e in state.entries)
        e.id == id ? e.copyWith(output: output, phase: ScribePhase.working) : e,
    ],
  );
}

// ---- Lookup ----------------------------------------------------------------

const _tooLong = LlmError(LlmErrorKind.contextLengthExceeded, '');

class _TooLongAnswer extends DictionaryController {
  _TooLongAnswer(this.text);
  final String text;
  @override
  DictState build() => DictState(
    phase: DictPhase.error,
    word: 'photosynthesis',
    direction: DictDirection.en2zh,
    llmError: _tooLong,
    error: text,
  );
}

class _LookupModel extends DictionaryModelNotifier {
  @override
  String? build() => 'p1/m1';
}

class _TooLongSentence extends DailySentenceController {
  @override
  Future<DailySentence?> build() async {
    error = _tooLong;
    miss = DailySentenceMiss.failed;
    return null;
  }
}

/// Every model request is too long.
class _TooLongLlm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield const StreamError(_tooLong);
  }
}

class _Youdao extends YoudaoDictionaryService {
  _Youdao() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      const YoudaoEntry(
        word: 'water',
        direction: DictDirection.en2zh,
        definitions: ['n. 水'],
      );
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('REG-301: an amount keeps every digit of what is pasted', () {
    for (final (locale, pastes) in [
      (
        const Locale('en', 'US'),
        {
          r'$49.99': ('49.99', 49.99),
          r'US$ 49.99': ('49.99', 49.99),
          'USD 100': ('100', 100.0),
          '+5': ('5', 5.0),
          '49.99 USD': ('49.99', 49.99),
        },
      ),
      (
        const Locale('de', 'DE'),
        {'€ 12,50': ('12,50', 12.5), '1.234,56 €': ('1.234,56', 1234.56)},
      ),
      (
        const Locale('fr', 'FR'),
        {
          '1 234,56': ('1234,56', 1234.56),
          '1 234,56': ('1234,56', 1234.56),
          '1 234,56': ('1234,56', 1234.56),
        },
      ),
    ]) {
      testWidgets('signs, codes and grouping spaces $locale', (tester) async {
        tester.platformDispatcher.localeTestValue = locale;
        addTearDown(tester.platformDispatcher.clearLocaleTestValue);
        for (final MapEntry(key: text, value: (field, amount))
            in pastes.entries) {
          for (final signed in [false, true]) {
            final pasted = _paste(
              RegionalAmountFormatter(signed: signed),
              text,
            );
            expect(pasted.text, field, reason: '"$text" signed=$signed');
            expect(pasted.selection.extentOffset, field.length);
            expect(parseRegionalAmount(pasted.text), amount);
          }
        }
      });
    }

    testWidgets('a pasted composing range keeps covering what is kept', (
      tester,
    ) async {
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      for (final (locale, text, field) in [
        (const Locale('en', 'US'), r'$49.99', '49.99'),
        (const Locale('de', 'DE'), '€ 12,50', '12,50'),
        (const Locale('fr', 'FR'), '1 234,56', '1234,56'),
      ]) {
        tester.platformDispatcher.localeTestValue = locale;
        final pasted = RegionalAmountFormatter().formatEditUpdate(
          TextEditingValue.empty,
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
            composing: TextRange(start: 0, end: text.length),
          ),
        );
        expect(pasted.text, field);
        expect(
          pasted.composing,
          TextRange(start: 0, end: field.length),
          reason: '"$text" in $locale',
        );
      }
    });

    testWidgets('a stray key typed into a number cuts nothing', (tester) async {
      tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      const old = TextEditingValue(
        text: '1500',
        selection: TextSelection.collapsed(offset: 2),
      );
      for (final (key, signedToo) in [
        (' ', true),
        ('a', true),
        ("'", true),
        (r'$', true),
        // Only the unit field takes a minus.
        ('-', false),
      ]) {
        for (final signed in [false, if (signedToo) true]) {
          final typed = RegionalAmountFormatter(signed: signed)
              .formatEditUpdate(
                old,
                TextEditingValue(
                  text: '15${key}00',
                  selection: const TextSelection.collapsed(offset: 3),
                ),
              );
          expect(typed.text, '1500', reason: '"$key" signed=$signed');
          expect(typed.selection, const TextSelection.collapsed(offset: 2));
        }
      }
    });

    testWidgets('a copied exponent and its unit still read back', (
      tester,
    ) async {
      tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      final unsigned = RegionalAmountFormatter();
      final signed = RegionalAmountFormatter(signed: true);
      expect(_paste(unsigned, '9.4607e+15 m').text, '9.4607e+15');
      expect(
        parseRegionalAmount(_paste(unsigned, '9.4607e+15 m').text),
        9.4607e15,
      );
      expect(_paste(unsigned, '1.6022e-19 J').text, '1.6022e-19');
      expect(_paste(signed, '-1.6022e-19 eV').text, '-1.6022e-19');
      expect(_paste(unsigned, '5 eV').text, '5');
      expect(_paste(unsigned, '5eV').text, '5');
      expect(_paste(unsigned, '100EUR').text, '100');
      expect(_paste(unsigned, '1e').text, '1e');
      expect(_paste(unsigned, '12 metres').text, '12');
      expect(_paste(unsigned, '1e-').text, '1e-');
      expect(_paste(unsigned, '').text, '');
    });

    testWidgets('Convert shows and converts a pasted "\$49.99"', (
      tester,
    ) async {
      tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      final currency = _Currency();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyControllerProvider.overrideWith(() => currency),
          fxHistoryControllerProvider.overrideWith(MockFxHistoryController.new),
          convertPrefsProvider.overrideWith(_Prefs.new),
          currencyCatalogProvider.overrideWith(_Catalog.new),
        ],
      );
      addTearDown(() async {
        await tester.runAsync(() => pumpEventQueue());
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
      await tester.pumpAndSettle();
      final field = find.byType(TextField).first;
      await tester.enterText(field, r'$49.99');
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field).controller!.text, '49.99');
      expect(currency.amounts.last, 49.99);
    });
  });

  group('REG-302: a cache hit keeps this hour and Today in any zone', () {
    // Shaped as the Open-Meteo parser makes a report: the place's clock is a
    // wall clock flagged UTC, the forecast's times are parsed without a zone,
    // so device-local. At UTC+0 the old instant comparison happened to hold;
    // run under TZ=Asia/Shanghai and TZ=America/New_York as well.
    for (final hour in [10, 23]) {
      test('fetched $hour:55, reopened 14 minutes later '
          '(${DateTime(2026, 11, 17).timeZoneName})', () {
        var now = DateTime.utc(2026, 11, 17, hour, 55);
        final cache = WeatherReportCache(() => now);
        final report = WeatherReport(
          city: 'Tokyo',
          localTimeAt: DateTime.utc(2026, 11, 17, hour, 55),
          hourly: [
            for (var h = hour; h < hour + 24; h++)
              HourlyEntry(time: '$h', at: DateTime(2026, 11, 17, h)),
          ],
          daily: [
            for (var d = 0; d < 7; d++)
              DailyEntry(date: '$d', at: DateTime(2026, 11, 17 + d)),
          ],
        );
        cache.put('Tokyo', WeatherReports(metric: report));
        now = now.add(const Duration(minutes: 14));
        final hit = cache.get('Tokyo')!.metric!;
        expect(hit.hourly.first.at, DateTime(2026, 11, 17, hour + 1));
        expect(hit.hourly, hasLength(23));
        expect(hit.daily.first.at, DateTime(2026, 11, hour == 23 ? 18 : 17));
        expect(hit.daily, hasLength(hour == 23 ? 6 : 7));
        expect(report.hourly, hasLength(24), reason: 'the cached original');
      });
    }
  });

  test('REG-302: a cache hit on a UTC+8 phone keeps this hour and Today, '
      'in any zone the test runs in', () {
    var now = DateTime.utc(2026, 11, 17, 10, 55);
    final cache = WeatherReportCache(() => now);
    cache.put(
      'Tokyo',
      WeatherReports(
        metric: WeatherReport(
          city: 'Tokyo',
          localTimeAt: DateTime.utc(2026, 11, 17, 10, 55),
          hourly: [
            for (var h = 10; h < 34; h++)
              HourlyEntry(
                time: '$h',
                at: _Plus8(DateTime.utc(2026, 11, 17).add(Duration(hours: h))),
              ),
          ],
          daily: [
            for (var d = 0; d < 7; d++)
              DailyEntry(
                date: '$d',
                at: _Plus8(DateTime.utc(2026, 11, 17).add(Duration(days: d))),
              ),
          ],
        ),
      ),
    );
    now = now.add(const Duration(minutes: 14));
    final hit = cache.get('Tokyo')!.metric!;
    expect(hit.hourly.first.time, '11');
    expect(hit.hourly, hasLength(23));
    expect(hit.daily.first.date, '0');
    expect(hit.daily, hasLength(7));
  });

  group('TOOLS-44 line 2: a quick pick and a search for one city are one '
      'recent', () {
    final picked = defaultCities.firstWhere((c) => c.city == 'London').place!;
    const searched = GeoCity(
      lat: 51.5073219,
      lon: -0.1276474,
      name: 'London',
      admin1: 'England',
      county: 'Greater London',
      country: 'United Kingdom',
      countryCode: 'GB',
    );

    ProviderContainer harness() {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('the picked chip then the searched city', () async {
      final c = harness();
      final recents = c.read(recentCitiesProvider.notifier);
      await recents.record(picked);
      await recents.record(searched);
      expect(c.read(recentCitiesProvider), [searched]);
    });

    test('the searched city then the picked chip, keeping its pin', () async {
      final c = harness();
      final recents = c.read(recentCitiesProvider.notifier);
      const paris = GeoCity(lat: 48.86, lon: 2.35, name: 'Paris');
      await recents.record(searched);
      await recents.record(paris);
      await recents.togglePin(searched);
      await recents.record(picked);
      expect(c.read(recentCitiesProvider), [picked, paris]);
      expect(recents.isPinned(picked), isTrue);
    });

    test('a same-named city elsewhere stays its own recent', () async {
      final c = harness();
      final recents = c.read(recentCitiesProvider.notifier);
      const oregon = GeoCity(
        lat: 45.5152,
        lon: -122.6784,
        name: 'Portland',
        country: 'United States',
        countryCode: 'US',
      );
      const maine = GeoCity(
        lat: 43.6591,
        lon: -70.2568,
        name: 'Portland',
        admin1: 'Maine',
        country: 'United States',
        countryCode: 'US',
      );
      await recents.record(oregon);
      await recents.record(maine);
      expect(c.read(recentCitiesProvider), [maine, oregon]);
    });
  });

  group('Convert search', () {
    test('TOOLS-44 line 3: "pa\'anga" finds the Tongan paʻanga', () async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      expect(
        currencyInfoOf(
          'TOP',
        ).searchTerms(l10n).any((term) => fuzzyScore("pa'anga", term) != null),
        isTrue,
      );
      for (final apostrophe in ['ʻ', 'ʼ', '‘', '’', "'"]) {
        expect(fuzzyScore("pa'anga", 'pa${apostrophe}anga'), 1000);
        expect(fuzzyScore('pa${apostrophe}anga', "pa'anga"), 1000);
      }
      expect(fuzzyScore('paanga', 'Tongan paʻanga'), isNotNull);
    });

    test('REG-303 line 15: the faster fold reads every character as the rule '
        'does, search by search', () async {
      final strings = [
        ...await _currencyTerms(),
        'àáâãäåāăą çćĉċč ďđ èéêëēĕėęě ĝğġģ ĥħ ìíîïĩīĭįı ĵ ķ ĺļľŀł ñńņň',
        'òóôõöøōŏő ŕŗř śŝşš ţťŧ ùúûüũūŭůűų ŵ ýÿŷ źżž ß æ œ ʻʼ‘’',
        'ÀÉÎÕÜ Straße ŁÓDŹ İstanbul · ° £ ¥ € 😀 Ελλάδα Ж',
        // XC-73.15 A: pinyin's tones, Vietnamese and every other letter
        // Unicode breaks apart, small and capital.
        'nǚ lǜ nǐ hǎo wǒ Phở Việt Nam Nguyễn Đà Nẵng ẛ ǯ',
        for (final (letter, _) in latinLetterParts) ...[
          letter,
          letter.toUpperCase(),
        ],
      ];
      final differ = [
        for (final s in strings)
          if (s.isNotEmpty && fuzzyScore(s, _referenceFold(s)) != 1000) s,
      ];
      expect(differ, isEmpty);
      // One query's fold serves one search; the next query folds anew.
      expect(fuzzyScore('Króna', 'Icelandic krona'), isNotNull);
      expect(fuzzyScore('yen', 'Icelandic krona'), isNull);
      expect(fuzzyScore('Króna', 'Icelandic krona'), isNotNull);
      expect(fuzzyScore('', 'anything'), 0);
    });

    // XC-73.15 A (owner, 2026-12-01) adds every Latin letter Unicode breaks
    // apart, read as its base: this pinned the old fold exactly, so it pins
    // the new rule now, through _referenceFold.
    test('REG-303 line 15, XC-73.15 A: no UTF-16 code unit folds where the '
        'rule does not, or misses a fold it makes', () {
      final outputs = [
        ...'abcdefghijklmnopqrstuvwxyz'.split(''),
        'ss', 'ae', 'oe', "'", 'ʒ', //
      ];
      final missed = <String>[];
      final added = <String>[];
      for (var unit = 0; unit <= 0xFFFF; unit++) {
        final s = String.fromCharCode(unit);
        final reference = _referenceFold(s);
        final name = 'U+${unit.toRadixString(16).toUpperCase()}';
        if (fuzzyScore(s, reference) != 1000) missed.add(name);
        if (reference != s.toLowerCase()) continue;
        for (final output in outputs) {
          if (output != reference && fuzzyScore(s, output) == 1000) {
            added.add('$name -> $output');
          }
        }
      }
      expect(missed, isEmpty, reason: 'folds the old code made');
      expect(added, isEmpty, reason: 'folds the old code did not make');
    });

    test('REG-303 line 15: a keystroke scores the currency terms about as '
        'fast as lowercasing them', () async {
      final terms = await _currencyTerms();
      final keystrokes = [
        for (final word in ['euro', 'dollar', 'krona', '人民币', 'Peso'])
          for (var i = 1; i <= word.length; i++) word.substring(0, i),
      ];
      Duration fastest(int? Function(String, String) score) {
        var best = const Duration(days: 1);
        for (var round = 0; round < 7; round++) {
          final watch = Stopwatch()..start();
          for (final query in keystrokes) {
            for (final term in terms) {
              score(query, term);
            }
          }
          watch.stop();
          if (watch.elapsed < best) best = watch.elapsed;
        }
        return best;
      }

      fastest(fuzzyScore);
      fastest(_lowercaseScore);
      final folded = fastest(fuzzyScore);
      final lowercased = fastest(_lowercaseScore);
      expect(
        folded.inMicroseconds,
        lessThan(lowercased.inMicroseconds * 3),
        reason:
            '${terms.length} terms × ${keystrokes.length} keystrokes: '
            'folded $folded, lowercased $lowercased',
      );
    });
  });

  group('Scribe', () {
    testWidgets(
      'IMP-52 instructions typing writes first and last, flushes on pause',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(db.close);
        final ctl = container.read(scribeControllerProvider.notifier);
        final repo = container.read(settingsRepoProvider);
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        final id = container.read(scribeControllerProvider).entries.first.id;
        Future<String?> saved() async {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          final raw = await tester.runAsync<String?>(
            () => repo.getString('scribe.history'),
          );
          return (jsonDecode(raw!) as List).first['instruction'] as String?;
        }

        ctl.setInstruction(id, 'first');
        expect(await saved(), 'first');
        for (var i = 0; i < 20; i++) {
          ctl.setInstruction(id, 'edit $i');
        }
        expect(
          await saved(),
          'first',
          reason: 'No whole-history writes during the burst',
        );
        await tester.pump(const Duration(milliseconds: 501));
        expect(await saved(), 'edit 19');
        ctl.setInstruction(id, 'next');
        ctl.setInstruction(id, 'paused');
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        expect(await saved(), 'paused');
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        ctl.setInstruction(id, 'again');
        ctl.setInstruction(id, 'disposed');
        container.dispose();
        expect(await saved(), 'disposed');
      },
    );

    Future<(ProviderContainer, Map<String, int>)> results(
      WidgetTester tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          scribeControllerProvider.overrideWith(_Results.new),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(() => pumpEventQueue());
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(c, const ScribeScreen()));
      await tester.pumpAndSettle();
      expect(find.byType(MarkdownBlock), findsNWidgets(2));
      // How often each card's result is parsed, by its heading.
      final parses = <String, int>{};
      final old = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        final widget = element.widget;
        if (widget is MarkdownBlock) {
          final card = widget.data.contains('Result B') ? 'b' : 'a';
          parses[card] = (parses[card] ?? 0) + 1;
        }
        old?.call(element, builtOnce);
      };
      addTearDown(() => debugOnRebuildDirtyWidget = old);
      return (c, parses);
    }

    testWidgets('TOOLS-44 line 4: typing in a note parses no unchanged '
        'result', (tester) async {
      final (_, parses) = await results(tester);
      final note = find
          .descendant(
            of: find.byKey(const ValueKey('a')),
            matching: find.byType(EditableText),
          )
          .first;
      expect(tester.widget<EditableText>(note).controller.text, 'Notes A');
      for (var i = 0; i < 25; i++) {
        if (i == 5) parses.clear();
        await tester.enterText(note, 'Notes A $i');
        await tester.pump();
      }
      expect(parses, isEmpty, reason: '20 keystrokes: $parses');
      await tester.pump(const Duration(milliseconds: 600));
      await tester.runAsync(() => pumpEventQueue());
      expect(find.textContaining('Result A', findRichText: true), findsWidgets);
      expect(find.textContaining('Result B', findRichText: true), findsWidgets);
    });

    testWidgets('TOOLS-44 line 4: a streaming card does not parse its '
        'finished neighbour', (tester) async {
      final (c, parses) = await results(tester);
      final scribe = c.read(scribeControllerProvider.notifier) as _Results;
      for (var i = 0; i < 10; i++) {
        scribe.part('a', '# Result A\n\nPart $i');
        await tester.pump();
      }
      expect(parses['b'], isNull, reason: '$parses');
      expect(parses['a'], 10, reason: 'each new part is parsed once');
      expect(find.textContaining('Part 9', findRichText: true), findsWidgets);
    });
  });

  group('XC-66.2: Lookup gives the tool-neutral "too long" advice', () {
    for (final language in ['en', 'zh']) {
      testWidgets('the AI answer $language', (tester) async {
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            dictionaryControllerProvider.overrideWith(
              () => _TooLongAnswer(l10n.toolErrorContextLength),
            ),
          ],
        );
        addTearDown(() async {
          await tester.runAsync(() => pumpEventQueue());
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const DictionaryScreen(),
            locale: Locale(language),
          ),
        );
        await tester.runAsync(() => pumpEventQueue());
        await tester.pumpAndSettle();
        expect(find.text(l10n.toolErrorContextLength), findsOneWidget);
        expect(find.text(l10n.chatErrorContextTooLong), findsNothing);
      });

      testWidgets('Sentence of the day $language', (tester) async {
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            dictionaryModelProvider.overrideWith(_LookupModel.new),
            dailySentenceProvider.overrideWith(_TooLongSentence.new),
          ],
        );
        addTearDown(() async {
          await tester.runAsync(() => pumpEventQueue());
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            ExplorePanel(onPick: (_) {}),
            locale: Locale(language),
            scaffold: true,
          ),
        );
        await tester.runAsync(() => pumpEventQueue());
        await tester.pumpAndSettle();
        expect(find.text(l10n.toolErrorContextLength), findsOneWidget);
        expect(find.text(l10n.chatErrorContextTooLong), findsNothing);
      });

      testWidgets('Saved words\' Forms & synonyms $language', (tester) async {
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            llmServiceProvider.overrideWithValue(_TooLongLlm()),
            youdaoDictionaryServiceProvider.overrideWithValue(_Youdao()),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await tester.runAsync(() => pumpEventQueue());
          c.dispose();
          await db.close();
        });
        await tester.runAsync(() async {
          final repo = ProviderRepo(db);
          await repo.upsertProvider(
            const ent.Provider(
              id: 'p1',
              name: 'OpenAI',
              kind: ProviderKind.openai,
              baseUrl: 'https://api.openai.com',
              keyRef: 'k1',
            ),
          );
          await repo.upsertModel(
            const ent.Model(
              id: 'm1',
              providerId: 'p1',
              apiName: 'gpt-4.1',
              displayName: 'GPT-4.1',
            ),
          );
          await SettingsRepo(
            db,
          ).setBool('dictionary.savedWords.cardView', true);
          await SavedWordsRepo(db).add('water', 'en2zh');
          await c.read(providersControllerProvider.future);
          await c.read(dictionaryModelProvider.notifier).set('p1/m1');
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const SavedWordsScreen(),
            locale: Locale(language),
          ),
        );
        final ask = findTooltip(l10n.dictionaryActionAskModelAgain);
        for (var i = 0; i < 200 && ask.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        await tester.tap(ask.first);
        for (var i = 0; i < 20; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(find.text(l10n.toolErrorContextLength), findsOneWidget);
        expect(find.text(l10n.chatErrorContextTooLong), findsNothing);
      });
    }
  });
}
