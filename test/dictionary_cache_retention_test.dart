import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FailedPruneSettings extends SettingsRepo {
  _FailedPruneSettings(super.db);

  @override
  Future<Map<String, String>> entriesWithPrefix(String prefix) async =>
      throw StateError('startup read failed');
}

/// Retention: an ordinary lookup is cached for 30 days, but a STARRED word never
/// expires — it carries the paid-for AI Forms & Synonyms block, and the user
/// asked to keep it. Un-starring restores the normal TTL.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  const entry = YoudaoEntry(
    word: 'assumption',
    direction: DictDirection.en2zh,
    definitions: ['n. 假设'],
    enrichment: WordEnrichment(
      forms: [
        EnrichmentRow(
          word: 'assume',
          labelEn: 'verb',
          labelZh: '动词',
          noteEn: 'the verb',
          noteZh: '动词',
        ),
      ],
    ),
  );

  /// Rewrites the cache row's timestamp to [age] ago, simulating the passage of
  /// time without waiting for it.
  Future<void> age(Duration d) async {
    final settings = c.read(settingsRepoProvider);
    const key = 'dict.cache.v1.en2zh:assumption';
    final raw = await settings.getString(key);
    final map = jsonDecode(raw!) as Map<String, dynamic>;
    map['_at'] = DateTime.now().subtract(d).millisecondsSinceEpoch;
    await settings.setString(key, jsonEncode(map));
  }

  test('a fresh entry is returned regardless of starred state', () async {
    await c.read(dictionaryCacheProvider).put(entry);
    final got = await c
        .read(dictionaryCacheProvider)
        .get('assumption', DictDirection.en2zh);
    expect(got, isNotNull);
    expect(got!.enrichment!.forms.single.word, 'assume');
  });

  test('an UNSTARRED entry expires after 30 days', () async {
    await c.read(dictionaryCacheProvider).put(entry);
    await age(const Duration(days: 31));
    expect(
      await c
          .read(dictionaryCacheProvider)
          .get('assumption', DictDirection.en2zh),
      isNull,
    );
  });

  test('a STARRED entry survives well past the TTL, block intact', () async {
    await c.read(dictionaryCacheProvider).put(entry);
    await c.read(savedWordsRepoProvider).add('assumption', 'en2zh');
    await age(const Duration(days: 400));

    final got = await c
        .read(dictionaryCacheProvider)
        .get('assumption', DictDirection.en2zh);
    expect(got, isNotNull, reason: 'a starred word must never expire');
    expect(
      got!.enrichment!.forms.single.word,
      'assume',
      reason: 'the paid-for enrichment must survive too',
    );
  });

  test('un-starring restores the TTL, so an old entry drops out', () async {
    await c.read(dictionaryCacheProvider).put(entry);
    final saved = c.read(savedWordsRepoProvider);
    await saved.add('assumption', 'en2zh');
    await age(const Duration(days: 400));
    expect(
      await c
          .read(dictionaryCacheProvider)
          .get('assumption', DictDirection.en2zh),
      isNotNull,
    );

    await saved.remove('assumption', 'en2zh');
    expect(
      await c
          .read(dictionaryCacheProvider)
          .get('assumption', DictDirection.en2zh),
      isNull,
      reason: 'no longer starred -> the normal 30-day TTL applies again',
    );
  });

  test('starring the OTHER direction does not keep this one alive', () async {
    await c.read(dictionaryCacheProvider).put(entry);
    await c.read(savedWordsRepoProvider).add('assumption', 'zh2en');
    await age(const Duration(days: 400));
    expect(
      await c
          .read(dictionaryCacheProvider)
          .get('assumption', DictDirection.en2zh),
      isNull,
      reason: 'saved words are unique per (word, direction)',
    );
  });
  test(
    'startup prune preserves capitalized saved headword and enrichment',
    () async {
      final settings = c.read(settingsRepoProvider);
      final monday = YoudaoEntry(
        word: 'Monday',
        direction: DictDirection.en2zh,
        definitions: const ['星期一'],
        enrichment: entry.enrichment,
      );
      await settings.setString(
        'dict.cache.v1.en2zh:monday',
        jsonEncode({
          '_at': DateTime.now()
              .subtract(const Duration(days: 31))
              .millisecondsSinceEpoch,
          'entry': monday.toJson(),
        }),
      );
      await c.read(savedWordsRepoProvider).add('Monday', 'en2zh');
      final cache = c.read(dictionaryCacheProvider);
      await cache.ready;
      final got = await cache.get('monday', DictDirection.en2zh);
      expect(got?.word, 'Monday');
      expect(got?.enrichment?.forms.single.word, 'assume');
      expect(await settings.getString('dict.cache.v1.en2zh:monday'), isNotNull);
    },
  );

  test(
    'out-of-range startup timestamp cannot poison cache reads or writes',
    () async {
      await c
          .read(settingsRepoProvider)
          .setString(
            'dict.cache.v1.en2zh:broken',
            jsonEncode({'_at': 9000000000000000, 'entry': entry.toJson()}),
          );
      final cache = c.read(dictionaryCacheProvider);
      await cache.ready;
      await cache.put(entry);
      expect((await cache.get(entry.word, entry.direction))?.word, entry.word);
    },
  );

  test(
    'failed startup DB prune still permits subsequent cache writes',
    () async {
      final isolated = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          settingsRepoProvider.overrideWithValue(_FailedPruneSettings(db)),
        ],
      );
      addTearDown(isolated.dispose);
      final cache = isolated.read(dictionaryCacheProvider);
      await cache.ready;
      await cache.put(entry);
      expect((await cache.get(entry.word, entry.direction))?.word, entry.word);
    },
  );
}
