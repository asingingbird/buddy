import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/search/key_health.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/engine_health_provider.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

Future<void> _pumpWireUntil(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  // Drive fake-clock request preparation as well as real I/O continuations.
  for (var frame = 0; frame < 500 && !ready(); frame++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
  }
  expect(ready(), isTrue, reason: reason);
}

class _HeldSearchWire implements HttpClientAdapter {
  final arrived = Completer<void>();
  final result = Completer<ResponseBody>();
  bool cancelled = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) {
    cancelFuture?.then((_) => cancelled = true);
    arrived.complete();
    return result.future;
  }

  void complete({required bool failure}) => result.complete(
    ResponseBody.fromString(
      failure ? '{"error":"late private failure"}' : '{"results":[]}',
      failure ? 500 : 200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    ),
  );

  @override
  void close({bool force = false}) {}
}

class _LateProbeBackend extends SearchBackend {
  final result = Completer<SearchResponse>();
  CancelToken? token;

  @override
  String get id => 'tavily';
  @override
  String get label => 'Tavily';
  @override
  String get defaultEndpoint => 'https://example.test/search';
  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) {
    token = cancelToken;
    return result.future;
  }
}

/// The Chinese rendering of the Web search screen.
///
/// Every literal on this screen was routed through the catalog — except two that
/// lived one line above the widget rendering them: the status pill's tooltip
/// (`final tip = 'A key is invalid…'`) and the key-count subtitle
/// (`'$n ${n == 1 ? 'key' : 'keys'} configured'`). Both rendered English on a
/// Chinese screen while 729 tests passed, because neither is an argument to
/// anything. This test drives the screen in Chinese and asserts the localized
/// strings are what actually appears.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  /// Pumps the screen in Chinese with [keys] stored for `tavily`, and returns
  /// the container so a test can mark a key's health.
  Future<(ProviderContainer, AppLocalizations)> pump(
    WidgetTester tester, {
    List<String> keys = const [],
    SearchErrorKind? mark,
    Locale locale = const Locale('zh'),
    SearchBackend? backend,
  }) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        if (backend != null)
          searchBackendsProvider.overrideWithValue({'tavily': backend}),
        // The real provider picks FileSecureKeyStore on Linux, which resolves an
        // app-support directory through a platform channel no test binding
        // answers. The keyring store over the mocked secure storage is the
        // in-test equivalent every other repo test uses.
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(c.dispose);
    if (keys.isNotEmpty) {
      await c.read(searchConfigRepoProvider).setKeys('tavily', keys);
    }
    if (mark != null) {
      c
          .read(engineHealthProvider.notifier)
          .report('tavily', keyFingerprint(keys.first), mark);
    }

    tester.view.physicalSize = const Size(1000, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      l10nProviderHost(c, const WebSearchSettingsScreen(), locale: locale),
    );
    await tester.pumpAndSettle();
    return (c, await AppLocalizations.delegate.load(locale));
  }

  for (final exit in ['stop', 'dispose']) {
    for (final failure in [false, true]) {
      testWidgets(
        'Re-check $exit cancels HTTP and restores prior health after late ${failure ? 'error' : 'success'}',
        (tester) async {
          final wire = _HeldSearchWire();
          final dio = Dio()..httpClientAdapter = wire;
          addTearDown(() => dio.close(force: true));
          final (c, l10n) = await pump(
            tester,
            keys: ['limited-key'],
            mark: SearchErrorKind.rateLimited,
            backend: TavilySearchBackend(dio: dio),
          );
          final fp = keyFingerprint('limited-key');
          final health = c.read(engineHealthProvider.notifier);
          final prior = health.healthOf(fp);
          final notices = c.read(notificationServiceProvider).length;
          final tavily = find.byKey(const ValueKey('engine-tavily'));
          await tester.tap(
            find.descendant(
              of: tavily,
              matching: find.text(l10n.webSearchApiKeys),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(findTooltip(l10n.webSearchRecheckKeyNumbered(1)));
          await _pumpWireUntil(
            tester,
            () => wire.arrived.isCompleted,
            'Re-check must start the actual Dio transport before Stop',
          );
          await tester.pump();
          expect(health.healthOf(fp)?.status, KeyHealthStatus.checking);
          expect(find.byType(CircleStopButton), findsOneWidget);
          if (exit == 'stop') {
            await tester.tap(find.byType(CircleStopButton));
          } else {
            await tester.pumpWidget(l10nProviderHost(c, const SizedBox()));
          }
          await _pumpWireUntil(
            tester,
            () => wire.cancelled && identical(health.healthOf(fp), prior),
            'Re-check cancellation must reach Dio and restore prior health',
          );
          await tester.pumpAndSettle();
          if (exit == 'stop') {
            expect(
              tester
                  .widget<IconButton>(
                    find.byWidgetPredicate(
                      (widget) =>
                          widget is IconButton &&
                          widget.tooltip == l10n.webSearchRecheckKeyNumbered(1),
                    ),
                  )
                  .onPressed,
              isNotNull,
            );
          }
          expect(wire.cancelled, isTrue);
          expect(health.healthOf(fp), same(prior));
          wire.complete(failure: failure);
          await tester.pumpAndSettle();
          expect(health.healthOf(fp), same(prior));
          expect(c.read(notificationServiceProvider).length, notices);
          expect(
            c.read(notificationServiceProvider.notifier).pendingToast,
            isNull,
          );
          expect(find.text(l10n.webSearchKeyRecovered('Tavily')), findsNothing);
          expect(find.text(l10n.toolServiceUnreachable), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final failure in [false, true]) {
    testWidgets(
      'Re-check Stop rejects an uncooperative late ${failure ? 'error' : 'success'} and leaves the key healthy',
      (tester) async {
        final backend = _LateProbeBackend();
        final (c, l10n) = await pump(
          tester,
          keys: ['healthy-key'],
          backend: backend,
          locale: const Locale('en'),
        );
        final tavily = find.byKey(const ValueKey('engine-tavily'));
        await tester.tap(
          find.descendant(
            of: tavily,
            matching: find.text(l10n.webSearchApiKeys),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(findTooltip(l10n.webSearchRecheckKeyNumbered(1)));
        await tester.pump();
        expect(backend.token, isNotNull);
        await tester.tap(find.byType(CircleStopButton));
        await tester.pumpAndSettle();
        expect(backend.token!.isCancelled, isTrue);
        expect(
          c
              .read(engineHealthProvider.notifier)
              .healthOf(keyFingerprint('healthy-key')),
          isNull,
        );
        if (failure) {
          backend.result.completeError(
            const SearchException(
              SearchErrorKind.authInvalid,
              'late private auth error',
            ),
          );
        } else {
          backend.result.complete(const SearchResponse(results: []));
        }
        await tester.pumpAndSettle();
        expect(
          c
              .read(engineHealthProvider.notifier)
              .healthOf(keyFingerprint('healthy-key')),
          isNull,
        );
        expect(c.read(notificationServiceProvider), isEmpty);
        expect(
          c.read(notificationServiceProvider.notifier).pendingToast,
          isNull,
        );
        expect(
          await c
              .read(settingsRepoProvider)
              .getString(
                'search.keyhealth.auth.${keyFingerprint('healthy-key')}',
              ),
          isNull,
        );
        expect(find.text(l10n.webSearchKeyRecovered('Tavily')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('the screen chrome is Chinese', (tester) async {
    final (_, l10n) = await pump(tester);
    expect(find.text(l10n.settingsWebSearch), findsOneWidget);
    expect(find.text(l10n.webSearchEngines.toUpperCase()), findsOneWidget);
    expect(find.text(l10n.webSearchOrderHint), findsOneWidget);
    // The engine names are vendor products, identical in every locale.
    expect(find.text('Tavily'), findsOneWidget);
  });

  testWidgets(
    'keyed-first default and keyless fallback are disclosed beside the order',
    (tester) async {
      final (_, l10n) =
          await tester.runAsync(
            () => pump(tester, keys: ['key'], locale: const Locale('en')),
          ) ??
          (throw StateError('screen did not load'));
      expect(find.text(l10n.webSearchOrderHint), findsOneWidget);
      expect(l10n.webSearchOrderHint, contains('usable API keys come first'));
      expect(l10n.webSearchOrderHint, contains('may receive your query'));
      expect(l10n.webSearchOrderHint, contains('saved order does not change'));
      final tavily = tester.getTopLeft(
        find.byKey(const ValueKey('engine-tavily')),
      );
      final exa = tester.getTopLeft(find.byKey(const ValueKey('engine-exa')));
      expect(tavily.dy, lessThan(exa.dy));
    },
  );

  testWidgets('an engine with no keys says so in Chinese', (tester) async {
    final (_, l10n) = await pump(tester);
    expect(find.text(l10n.webSearchNoKeys), findsWidgets);
    expect(find.text(l10n.statusOff), findsWidgets);
  });

  testWidgets('the key count is a localized plural, not "N keys configured"', (
    tester,
  ) async {
    final (_, l10n) = await pump(tester, keys: ['key-one', 'key-two']);
    expect(find.text(l10n.webSearchKeysConfigured(2)), findsOneWidget);
    // The English shape this replaced must not survive anywhere on screen.
    expect(find.text('2 keys configured'), findsNothing);
    expect(
      find.textContaining('configured'),
      findsNothing,
      reason: 'no English "configured" may reach a Chinese screen',
    );
  });

  testWidgets('a single key uses the singular form', (tester) async {
    final (_, l10n) = await pump(tester, keys: ['only-key']);
    expect(find.text(l10n.webSearchKeysConfigured(1)), findsOneWidget);
    expect(find.text('1 key configured'), findsNothing);
  });

  testWidgets("an invalid key's pill and tooltip are both Chinese", (
    tester,
  ) async {
    final (_, l10n) = await pump(
      tester,
      keys: ['bad-key'],
      mark: SearchErrorKind.authInvalid,
    );
    expect(find.text(l10n.webSearchKeyInvalid), findsWidgets);

    // The tooltip is the leak: it used to hold its own English sentence rather
    // than the banner key the rest of the screen uses.
    final tips = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((t) => t.message)
        .toList();
    expect(tips, contains(l10n.webSearchInvalidBanner));
    // What the page can do: remove the key and add a working one; nothing
    // edits a saved key (owner, 2026-11-15, SET-39.1 B).
    expect(tips, contains('有密钥无效或已过期并被停用，请在下方删除它，并添加一个可用的密钥。'));
    // The key's ⊘ tooltip, once its engine's keys are open.
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('engine-tavily')),
        matching: find.text(l10n.webSearchApiKeys),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widgetList<Tooltip>(find.byType(Tooltip)).map((t) => t.message),
      contains('无效的密钥——已停用。换用新的密钥即可恢复，重新检查无效。'),
    );
    expect(
      tips,
      isNot(
        contains(
          'A key is invalid or expired and is disabled. Update it below.',
        ),
      ),
    );
  });

  testWidgets("a rate-limited key's tooltip is the localized limit banner", (
    tester,
  ) async {
    final (_, l10n) = await pump(
      tester,
      keys: ['spent-key'],
      mark: SearchErrorKind.rateLimited,
    );
    expect(find.text(l10n.webSearchLimitHit), findsWidgets);

    final tips = tester
        .widgetList<Tooltip>(find.byType(Tooltip))
        .map((t) => t.message)
        .toList();
    expect(tips, contains(l10n.webSearchLimitBanner));
    for (final t in tips) {
      expect(
        t ?? '',
        isNot(contains('usage limit')),
        reason: 'the English limit sentence must not reach a zh screen',
      );
    }
  });

  // SET-40.1 A (owner, 2026-11-16): the engine's Limit hit tooltip and the
  // key's timer tooltip name the key's Re-check button by its label, as the
  // limit pop-up does, not a "refresh" button.
  for (final (locale, banner, keyTip, refresh) in const [
    (
      Locale('en'),
      'A key hit its usage limit and is disabled. Re-check it to retry.',
      ' — disabled until it recovers. Re-check it to retry.',
      'refresh',
    ),
    (Locale('zh'), '有密钥已达使用上限并被停用。请重新检查以重试。', '——已停用，直到恢复为止。可立即重新检查以重试。', '刷新'),
  ]) {
    testWidgets('SET-40.1 (${locale.languageCode}): the limit tooltips say '
        'Re-check, not refresh', (tester) async {
      final (_, l10n) = await pump(
        tester,
        keys: ['spent-key'],
        mark: SearchErrorKind.rateLimited,
        locale: locale,
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('engine-tavily')),
          matching: find.text(l10n.webSearchApiKeys),
        ),
      );
      await tester.pumpAndSettle();
      final tips = [
        for (final t in tester.widgetList<Tooltip>(find.byType(Tooltip)))
          t.message ?? '',
      ];
      expect(tips, contains(banner), reason: 'the Limit hit label');
      expect(
        tips.where((t) => t.endsWith(keyTip)),
        isNotEmpty,
        reason: "the key's timer icon",
      );
      for (final t in tips) {
        expect(t.toLowerCase(), isNot(contains(refresh)));
      }
    });
  }

  testWidgets(
    'SettingsHeaderBadge and _StatusPill have equal widths and align in zh and en',
    (tester) async {
      for (final locale in [const Locale('en'), const Locale('zh')]) {
        await pump(tester, keys: ['test-key'], locale: locale);

        final badgeFinder = find.byType(SettingsHeaderBadge).first;
        final badgeSize = tester.getSize(badgeFinder);
        // No longer the hardcoded 56: the badges now take the same measured
        // width as the status pill, so the card's right-hand column is ONE
        // size rather than a 150pt pill above two 56pt badges.
        expect(badgeSize.width, greaterThan(SettingsHeaderBadge.badgeWidth));

        // Find the pills. We can find the Container that contains the 6x6 dot.
        final pillContainerFinder = find
            .ancestor(
              of: find.byWidgetPredicate(
                (w) =>
                    w is Container &&
                    w.constraints?.maxWidth == 6 &&
                    w.constraints?.maxHeight == 6,
              ),
              matching: find.byType(Container),
            )
            .first;

        final pillSize = tester.getSize(pillContainerFinder);
        expect(
          pillSize.width,
          closeTo(badgeSize.width, 0.5),
          reason: 'the pill and the badges are one width now',
        );

        // Check right edge alignment.
        final badgeRect = tester.getRect(badgeFinder);
        final pillRect = tester.getRect(pillContainerFinder);
        expect(badgeRect.right, equals(pillRect.right));
      }
    },
  );
}
