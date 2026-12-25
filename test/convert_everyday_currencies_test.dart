import 'dart:convert';
import 'dart:ui' show PictureRecorder;

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_identity.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/currency_marks.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Five currencies in daily use have no one flag, as several countries or
/// territories share each: the West and Central African CFA francs, the East
/// Caribbean dollar, the CFP franc and the Caribbean guilder. Convert lists
/// them, the one exception to its flag-or-official-mark rule, each with the
/// regional mark Buddy draws for it (owner, 2026-11-26, Everyday currencies
/// B). ANG, which XCG replaced, stays out.

const _five = ['XAF', 'XCD', 'XCG', 'XOF', 'XPF'];

class _Settings extends SettingsRepo {
  _Settings(super.db);
  final values = <String, String>{};
  @override
  Future<String?> getString(String key) async => values[key];
  @override
  Future<void> setString(String key, String value) async => values[key] = value;
  @override
  Future<int?> getInt(String key) async => int.tryParse(values[key] ?? '');
  @override
  Future<void> setInt(String key, int value) async => values[key] = '$value';
}

/// Frankfurter v2 quotes every pair at 2; nothing else answers.
class _Wire implements HttpClientAdapter {
  final paths = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    paths.add(path);
    final Object? body = path.startsWith('/v2/rate/')
        ? {'date': '2026-11-25', 'rate': 2.0}
        : null;
    return ResponseBody.fromString(
      jsonEncode(body ?? {}),
      body == null ? 404 : 200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<(ProviderContainer, _Settings, _Wire)> _open(
  WidgetTester tester, {
  Map<String, String> saved = const {},
}) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final settings = _Settings(db)..values.addAll(saved);
  final wire = _Wire();
  final dio = Dio()..httpClientAdapter = wire;
  final fx = FxClient(dio);
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      settingsRepoProvider.overrideWithValue(settings),
      fxClientProvider.overrideWithValue(fx),
      fxHistoryClientProvider.overrideWithValue(fx),
    ],
  );
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    dio.close();
    await tester.runAsync(db.close);
    ActivityRegistry.instance.reset();
  });
  await tester.runAsync(() async {
    c.read(convertPrefsProvider);
    await pumpEventQueue();
  });
  return (c, settings, wire);
}

Finder _row(String code) => find.byKey(ValueKey('currency-row-$code'));

Finder _painted(Finder within) => find.descendant(
  of: within,
  matching: find.byWidgetPredicate(
    (w) => w is CustomPaint && w.painter is CurrencyMarkPainter,
  ),
);

void main() {
  test('the five are in the built-in list, ANG is not', () {
    expect(currenciesByName, containsAll(_five));
    expect(currenciesByName, isNot(contains('ANG')));
    expect(withdrawnCurrencies.containsKey('XCG'), isFalse);
  });

  for (final (language, cases) in const [
    (
      'en',
      [
        // code, its name, a territory, the row's second line
        (
          'XOF',
          'West African CFA franc',
          'Senegal',
          'West African monetary union',
        ),
        (
          'XAF',
          'Central African CFA franc',
          'Cameroon',
          'Central African monetary union',
        ),
        (
          'XCD',
          'East Caribbean dollar',
          'Grenada',
          'Eastern Caribbean currency union',
        ),
        ('XPF', 'CFP franc', 'New Caledonia', 'French Pacific territories'),
        ('XCG', 'Caribbean guilder', 'Curaçao', 'Curaçao, Sint Maarten'),
      ],
    ),
    (
      'zh',
      [
        ('XOF', '西非法郎', '塞内加尔', '西非货币联盟'),
        ('XAF', '中非法郎', '喀麦隆', '中非货币联盟'),
        ('XCD', '东加勒比元', '格林纳达', '东加勒比货币联盟'),
        ('XPF', '太平洋法郎', '新喀里多尼亚', '法国太平洋领地'),
        ('XCG', '加勒比盾', '库拉索', '库拉索、荷属圣马丁'),
      ],
    ),
  ]) {
    testWidgets('the five are found by name and territory and drawn with '
        'their marks in $language', (tester) async {
      final (c, _, _) = await _open(tester);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const Scaffold(body: CurrencyPicker(value: 'USD')),
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byType(TextField);
      for (final (code, name, territory, line) in cases) {
        for (final query in [code, name, territory]) {
          await tester.enterText(search, query);
          await tester.pumpAndSettle();
          expect(_row(code), findsOneWidget, reason: '$code: $query');
        }
        expect(
          find.descendant(of: _row(code), matching: find.text(line)),
          findsOneWidget,
          reason: code,
        );
        expect(_painted(_row(code)), findsOneWidget, reason: code);
      }
      await tester.enterText(search, 'Netherlands Antillean');
      await tester.pumpAndSettle();
      expect(_row('ANG'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('each of the five paints its own mark', (tester) async {
    final seen = <String>{};
    for (final code in [..._five, 'BTC', 'BCH', 'LTC']) {
      final recorder = PictureRecorder();
      CurrencyMarkPainter(code).paint(Canvas(recorder), const Size(48, 48));
      final image = await tester.runAsync(
        () => recorder.endRecording().toImage(48, 48),
      );
      final bytes = (await tester.runAsync(() => image!.toByteData()))!;
      expect(seen.add(bytes.buffer.asUint8List().join(',')), isTrue);
    }
    for (final code in _five) {
      expect(CurrencyIdentity.identityKey(code), code);
    }
  });

  testWidgets('a saved choice or pin of one of the five is kept and '
      'converted with; ANG still falls back', (tester) async {
    final (c, _, wire) = await _open(
      tester,
      saved: {
        'convert.prefs': jsonEncode({
          'curFrom': 'XOF',
          'curTo': 'XCG',
          'curAmount': '5',
          'currencyPins': ['XPF', 'ANG', 'XAF', 'XCD'],
        }),
      },
    );
    final prefs = c.read(convertPrefsProvider);
    expect((prefs.curFrom, prefs.curTo), ('XOF', 'XCG'));
    expect(prefs.currencyPins, ['XPF', 'XAF', 'XCD']);
    await tester.pumpWidget(l10nProviderHost(c, const ConvertScreen()));
    await tester.pumpAndSettle();
    expect(wire.paths, contains('/v2/rate/XOF/XCG'));
    final result = c.read(currencyControllerProvider).result!;
    expect((result.from, result.to, result.converted), ('XOF', 'XCG', 10.0));
    for (final code in ['XOF', 'XCG']) {
      final identity = find.byWidgetPredicate(
        (w) => w is CurrencyIdentity && w.code == code,
      );
      expect(identity, findsWidgets, reason: code);
      expect(_painted(identity.first), findsOneWidget, reason: code);
    }
    expect(tester.takeException(), isNull);
  });
}
