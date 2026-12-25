import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/convert/currency_identity.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/convert/currency_metadata.dart';
import 'package:buddy/services/llm/known_context_limits.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

const cloud = Provider(
  id: 'cloud',
  name: 'OpenAI',
  kind: ProviderKind.openai,
  baseUrl: 'https://api.openai.com/v1',
  keyRef: 'key',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('REG-121.12 issuer flags omit shared flags and factual aliases', () {
    expect(currencyInfoOf('MAD').flag, '🇲🇦');
    expect(currencyInfoOf('SHP').flag, '🇸🇭');
    // Shared issuers have no flag: no guessed flag stands in. The five in
    // daily use are listed with their own marks; ANG and XDR are not
    // (owner, 2026-11-26).
    for (final code in ['ANG', 'XAF', 'XOF', 'XCD', 'XCG', 'XPF', 'XDR']) {
      expect(currencyInfoOf(code).flag, isEmpty, reason: code);
      expect(CurrencyIdentity.identityKey(code), code);
    }
    expect(currenciesByName, containsAll(['XAF', 'XOF', 'XCD', 'XCG', 'XPF']));
    expect(currenciesByName, isNot(contains('ANG')));
    expect(currenciesByName, isNot(contains('XDR')));
    expect(currencyInfoOf('XCG').currencyNames[1], '加勒比盾');
    // An empty flag and the unknown-region placeholder are no flag, so
    // Convert never lists a code that has only them.
    expect(isRegionFlag('🇺🇸'), isTrue);
    expect(isRegionFlag(''), isFalse);
    expect(isRegionFlag('🇿🇿'), isFalse);
    for (final info in currencyInfo.values) {
      expect(info.flag, isNot('🇿🇿'));
      for (final l10n in [AppLocalizationsEn(), AppLocalizationsZh()]) {
        expect(info.searchTerms(l10n), isNot(contains('Unknown Region')));
        expect(info.searchTerms(l10n), isNot(contains('未知地区')));
      }
    }
    expect(currencyMetadata['BTC']![4], isEmpty);
    expect(
      currencyInfoOf('BTC').nameLocal(AppLocalizationsEn()),
      'Digital asset',
    );
  });

  test(
    'REG-104 versioned official cloud limits retain CJK quarter budgets',
    () {
      for (final (provider, name, window) in [
        (cloud, 'gpt-4o', 128000),
        (cloud, 'gpt-4o-mini-2024-07-18', 128000),
        (cloud, 'gpt-4.1', 1047576),
        (
          const Provider(
            id: 'a',
            name: 'Claude',
            kind: ProviderKind.anthropic,
            baseUrl: '',
            keyRef: 'a',
          ),
          'claude-sonnet-4-5-20250929',
          200000,
        ),
        (
          const Provider(
            id: 'g',
            name: 'Gemini',
            kind: ProviderKind.googleGenAI,
            baseUrl: '',
            keyRef: 'g',
          ),
          'models/gemini-2.5-flash',
          1048576,
        ),
      ]) {
        final caps = seedKnownCloudContext(
          provider,
          name,
          const ModelCapabilities(),
        );
        expect(caps.contextWindow, window);
        final back = ModelCapabilities.fromJson(caps.toJson());
        final provenance = back.capabilityProvenance['contextWindow']!;
        expect(provenance.sourceUrl, startsWith('https://'));
        expect(provenance.sourceVersion, contains(knownContextCatalogVersion));
        expect(back.contextWindow, window);
      }
    },
  );

  test('REG-104 unknown gateways and saved limits are never guessed over', () {
    const manual = ModelCapabilities(contextWindow: 4096);
    expect(
      identical(seedKnownCloudContext(cloud, 'gpt-4o', manual), manual),
      isTrue,
    );
    final cleared = const ModelCapabilities().stampProvenance({
      'contextWindow': CapabilitySource.manual,
    });
    expect(
      identical(seedKnownCloudContext(cloud, 'gpt-4o', cleared), cleared),
      isTrue,
    );
    final documented = seedKnownCloudContext(
      cloud,
      'gpt-4o',
      const ModelCapabilities(),
    );
    expect(documented.retireProvenanceForApiNameChange().contextWindow, 0);
    expect(manual.retireProvenanceForApiNameChange().contextWindow, 4096);
    for (final provider in [
      const Provider(
        id: 'gateway',
        name: 'Cloud proxy',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://proxy.example/v1',
        keyRef: 'key',
      ),
      const Provider(
        id: 'local',
        name: 'Local',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'key',
      ),
      const Provider(
        id: 'custom',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'http://localhost:1234',
        keyRef: 'key',
      ),
    ]) {
      expect(
        seedKnownCloudContext(
          provider,
          'gpt-4o',
          const ModelCapabilities(),
        ).contextWindow,
        0,
      );
      final automatic = seedKnownCloudContext(
        cloud,
        'gpt-4o',
        const ModelCapabilities(),
      );
      expect(
        seedKnownCloudContext(provider, 'gpt-4o', automatic).contextWindow,
        0,
      );
      expect(
        seedKnownCloudContext(provider, 'gpt-4o', manual).contextWindow,
        4096,
      );
    }
    expect(
      seedKnownCloudContext(
        cloud,
        'gpt-unknown-large',
        const ModelCapabilities(),
      ).contextWindow,
      0,
    );
  });

  test(
    'REG-104 existing and newly added models persist source-version metadata',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final repo = ProviderRepo(db);
      await repo.upsertProvider(cloud);
      await repo.upsertModel(
        const Model(
          id: 'old',
          providerId: 'cloud',
          apiName: 'gpt-4o',
          displayName: 'Old',
        ),
      );
      await repo.upsertModel(
        const Model(
          id: 'saved',
          providerId: 'cloud',
          apiName: 'gpt-4o',
          displayName: 'Saved',
          caps: ModelCapabilities(contextWindow: 8192),
        ),
      );
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await container.read(providersControllerProvider.future);
      var models = await repo.allModels();
      expect(
        models.singleWhere((m) => m.id == 'old').caps.contextWindow,
        128000,
      );
      expect(
        models.singleWhere((m) => m.id == 'saved').caps.contextWindow,
        8192,
      );
      await container
          .read(providersControllerProvider.notifier)
          .addModel(
            providerId: cloud.id,
            apiName: 'gpt-4.1',
            displayName: 'Added',
          );
      models = await repo.allModels();
      final added = models.singleWhere((m) => m.apiName == 'gpt-4.1');
      expect(added.caps.contextWindow, 1047576);
      expect(
        added.caps.capabilityProvenance['contextWindow']!.sourceUrl,
        contains('/gpt-4.1'),
      );
    },
  );

  test('release workflow runs the release metadata gate before publishing', () {
    final workflow =
        loadYaml(File('.github/workflows/release.yml').readAsStringSync())
            as YamlMap;
    final jobs = workflow['jobs'] as YamlMap;
    final version = jobs['version'] as YamlMap;
    final publish = jobs['linux-publish'] as YamlMap;
    expect((jobs['build'] as YamlMap)['needs'], contains('version'));
    expect(publish['needs'], containsAll(['version', 'build']));
    final versionGate = (version['steps'] as YamlList)
        .whereType<YamlMap>()
        .singleWhere((s) => s['name'] == 'Release-metadata gate');
    expect(versionGate['run'], contains('check_release_metadata.dart'));
    expect(versionGate['run'], contains('--release'));
    expect(versionGate['continue-on-error'], isNull);
    final steps = (publish['steps'] as YamlList).whereType<YamlMap>().toList();
    final gateIndex = steps.indexWhere(
      (s) => s['name'] == 'Recheck release metadata before publishing',
    );
    final publishIndex = steps.indexWhere(
      (s) => s['name'] == 'Attach to a draft release',
    );
    expect(gateIndex, greaterThanOrEqualTo(0));
    expect(gateIndex, lessThan(publishIndex));
    expect(steps[gateIndex]['continue-on-error'], isNull);
    expect(steps[gateIndex]['run'], contains('--release'));
    expect(steps[gateIndex]['if'], isNull);
  });
}
