import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/search/key_health.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/engine_health_provider.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _Backend implements SearchBackend {
  _Backend(
    this.id, {
    required this.requiresKey,
    this.failure = SearchErrorKind.rateLimited,
  });
  final SearchErrorKind failure;
  @override
  final String id;
  @override
  final bool requiresKey;
  int calls = 0;
  @override
  String get label => id;
  @override
  String get defaultEndpoint => 'https://example.com';
  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    calls++;
    throw SearchException(failure, '$id limited');
  }
}

class _Config extends SearchConfigRepo {
  _Config(super.settings, super.keys);
  bool failRead = false;
  @override
  Future<String?> baseUrlFor(String engineId, {required bool withKey}) async {
    if (failRead) throw const FormatException('invalid legacy endpoint');
    return super.baseUrlFor(engineId, withKey: withKey);
  }

  @override
  Future<List<String>> keysFor(String engineId) async {
    if (failRead && engineId == 'tavily') throw StateError('key read failed');
    return super.keysFor(engineId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Config config;
  late _Backend exa;
  late _Backend tavily;
  late SearchService service;
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    config = _Config(SettingsRepo(db), KeyringSecureKeyStore());
    exa = _Backend('exa', requiresKey: false);
    tavily = _Backend('tavily', requiresKey: true);
    service = SearchService(
      backends: {'exa': exa, 'tavily': tavily},
      config: config,
    );
  });
  tearDown(() => db.close());

  test(
    'LLM-13 keyless auth failures are not persisted as invalid keys',
    () async {
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      final health = container.read(engineHealthProvider.notifier);

      health.report(
        'exa',
        keylessFingerprint('exa'),
        SearchErrorKind.authInvalid,
      );

      expect(health.healthOf(keylessFingerprint('exa')), isNull);
    },
  );

  test('LLM-13 invalid probe endpoint restores prior key health', () async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        searchConfigRepoProvider.overrideWithValue(config),
        searchBackendsProvider.overrideWithValue({'tavily': tavily}),
      ],
    );
    addTearDown(container.dispose);
    final health = container.read(engineHealthProvider.notifier);
    final fingerprint = keyFingerprint('secret');
    health.report('tavily', fingerprint, SearchErrorKind.rateLimited);
    config.failRead = true;

    await health.probeKey('tavily', 'secret');

    expect(health.healthOf(fingerprint)?.status, KeyHealthStatus.rateLimited);
    expect(tavily.calls, 0);
  });

  // Owner requests 2026-11-14 item 2, row 25: the key check's unreachable
  // error names the engine, as its redirect error does.
  group('a key check that can\'t reach the engine names it', () {
    final l10n = lookupAppLocalizations(const Locale('en'));
    ProviderContainer probing(_Backend backend) {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(l10n),
          searchConfigRepoProvider.overrideWithValue(config),
          searchBackendsProvider.overrideWithValue({'tavily': backend}),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    final expected = l10n.searchEngineNotice(
      'Tavily',
      l10n.toolServiceUnreachable,
    );

    test('when the request fails', () async {
      final container = probing(
        _Backend(
          'tavily',
          requiresKey: true,
          failure: SearchErrorKind.transient,
        ),
      );
      await container
          .read(engineHealthProvider.notifier)
          .probeKey('tavily', 'secret');
      final notice = container.read(notificationServiceProvider).single;
      expect(notice.message, expected);
      expect(notice.summary, isNull);
    });

    test('when its settings can\'t be read', () async {
      final container = probing(tavily);
      config.failRead = true;
      await container
          .read(engineHealthProvider.notifier)
          .probeKey('tavily', 'secret');
      expect(
        container.read(notificationServiceProvider).single.message,
        expected,
      );
    });
  });

  test(
    'failed search credits attempted engine when later engine has no key',
    () async {
      final outcome = await service.run('query');

      expect(outcome.engineId, 'exa');
      expect(outcome.text, contains('exa limited'));
      expect(tavily.calls, 0);
    },
  );
  test('failed config read credits engine whose config failed', () async {
    config.failRead = true;

    final outcome = await service.run('query');

    expect(outcome.engineId, 'tavily');
    // Told in fixed words, never the error itself (LLM-54 line 2).
    expect(
      outcome.text,
      'Web search failed: ${SearchService.settingsUnreadable}',
    );
  });

  test(
    'an unreadable key is not promoted and does not block usable engines',
    () async {
      await config.addKey('tavily', 'unreadable-key');
      await config.addKey('brave', 'usable-key');
      config.failRead = true;
      final loaded = await config.load();
      expect(loaded.engineOrder, [
        'brave',
        'exa',
        'parallel',
        'perplexity',
        'tavily',
      ]);
      expect(loaded.keyCountFor('tavily'), 1);
    },
  );
}
