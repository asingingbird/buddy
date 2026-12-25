import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart' show Message, ImagePart, Role;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_session_removals.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/dictionary/saved_word_removals.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/agents/agent_checker.dart' show CheckMode;
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/agents/agent_schema.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  bool fail = false;
  @override
  Future<String?> getApplicationSupportPath() async {
    if (fail) throw const FileSystemException('storage unavailable');
    return path;
  }
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  bool failWrites = false;
  @override
  Future<void> write(String keyRef, String secret) async {
    if (failWrites) throw StateError('key store unavailable');
    values[keyRef] = secret;
  }

  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

/// A list whose toasts are given no removal attempt (XC-35): only the list
/// keeps a toast to its own removal.
class _Shelf extends Notifier<List<String>> {
  final removals = PendingListRemovals<String>();
  List<String> saved = const ['X'];

  @override
  List<String> build() => const ['X'];

  void add(String id) {
    removals.forget(id);
    state = [...state, id];
  }

  void remove(String id) {
    final removal = removals.detach(id, state, (s) => s);
    state = state.where((s) => s != id).toList();
    unawaited(
      offerRemovalUndo(
        ref,
        successMessage: 'Removed',
        failureMessage: 'Could not remove it.',
        restore: () => state = removals.restore(removal, state, (s) => s),
        commit: () => removals.commit(
          removal,
          () async => saved = removals.including(state, (s) => s),
        ),
      ),
    );
  }
}

final _shelfProvider = NotifierProvider<_Shelf, List<String>>(_Shelf.new);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer c;
  late Directory directory;
  late _Keys keys;
  late PathProviderPlatform oldPaths;

  ProviderContainer fresh() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      secureKeyStoreProvider.overrideWithValue(keys),
      appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
    ],
  );

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    directory = await Directory.systemTemp.createTemp('buddy-xc22-');
    oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(directory.path);
    c = fresh();
    c.read(notificationServiceProvider);
    await pumpEventQueue();
  });
  tearDown(() async {
    c.dispose();
    await db.close();
    PathProviderPlatform.instance = oldPaths;
    await directory.delete(recursive: true);
  });

  Future<void> settle(
    bool undo,
    String success, {
    String? failure,
    String table = 'app_meta',
  }) async {
    await pumpEventQueue();
    final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
    expect(toast.action!.label, 'Undo');
    expect(toast.notice.message, success);
    if (failure != null) {
      for (final operation in ['INSERT', 'UPDATE', 'DELETE']) {
        await db.customStatement(
          'CREATE TRIGGER fail_${operation.toLowerCase()} BEFORE $operation '
          'ON $table BEGIN SELECT RAISE(ABORT, \'disk full\'); END',
        );
      }
      undo = false;
    }
    if (undo) toast.action!.onPressed();
    toast.complete(
      undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
    );
    await pumpEventQueue();
    if (failure != null) {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (!c
              .read(notificationServiceProvider)
              .any((n) => n.message == failure) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(
        c
            .read(notificationServiceProvider.notifier)
            .pendingToast!
            .notice
            .message,
        failure,
      );
      expect(c.read(notificationServiceProvider).first.message, failure);
    }
    if (c.read(workshopSessionRemovalsProvider.exists)) {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (c.read(workshopSessionRemovalsProvider).isNotEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(c.read(workshopSessionRemovalsProvider), isEmpty);
    }
  }

  GeoCity city(String name) =>
      GeoCity(name: name, lat: 1, lon: 2, countryCode: 'XX');

  Future<void> waitFor(FutureOr<bool> Function() outcome) async {
    final deadline = DateTime.now().add(const Duration(seconds: 5));
    while (!await outcome() && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await outcome(), isTrue);
  }

  // AGT-59 line 18: a skill sharing its name with another (stored so by an
  // older library) keeps its Undo window open past an unrelated save.
  test('deleting one of two same-named skills keeps its Undo open past an '
      'unrelated save', () async {
    final repo = c.read(agentRepoProvider);
    await repo.upsertSkill(
      const Skill(id: 's1', name: 'Notes', instructions: 'One.'),
    );
    await repo.upsertSkill(
      const Skill(id: 's2', name: 'notes', instructions: 'Two.'),
    );
    await c.read(agentRegistryProvider.future);
    c.read(agentRegistryProvider.notifier).removeSkill('s1');
    await c
        .read(agentLoaderProvider)
        .saveSkill(const Skill(id: 'o', name: 'Other', instructions: 'O.'));
    await c.read(agentRegistryProvider.notifier).refresh();
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect((await repo.allSkills()).map((s) => s.id).toSet(), {
      's1',
      's2',
      'o',
    }, reason: 'still in its Undo window');
    await settle(true, 'Item deleted');
    await waitFor(
      () => c.read(agentLibraryProvider).skills.any((s) => s.id == 's1'),
    );
  });

  for (final kind in ['provider', 'model', 'tag']) {
    for (final undo in [true, false]) {
      test('REG133 $kind removal survives rebuild, undo=$undo', () async {
        final repo = c.read(providerRepoProvider);
        const provider = ent.Provider(
          id: 'p',
          name: 'Fixture',
          kind: ProviderKind.openai,
          baseUrl: 'https://api.openai.com',
          keyRef: 'key',
        );
        const model = ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'm',
          displayName: 'Model',
          tagIds: ['t'],
        );
        await repo.upsertProvider(provider);
        await repo.upsertModel(model);
        await repo.upsertTag(
          const ent.Tag(id: 't', label: 'Tag', colorValue: 1),
        );
        final ctl = c.read(providersControllerProvider.notifier);
        await c.read(providersControllerProvider.future);
        switch (kind) {
          case 'provider':
            await ctl.deleteProvider(provider);
          case 'model':
            await ctl.deleteModel(model);
          case 'tag':
            await ctl.deleteTag('t');
        }
        c.invalidate(providersControllerProvider);
        await c.read(providersControllerProvider.future);
        await settle(undo, kind == 'tag' ? 'Item deleted' : 'Removed');
        Future<bool> stored() async => switch (kind) {
          'provider' => (await repo.allProviders()).any((p) => p.id == 'p'),
          'model' => (await repo.allModels()).any((m) => m.id == 'm'),
          _ => (await repo.allTags()).any((t) => t.id == 't'),
        };
        await waitFor(() async => await stored() == undo);
        await waitFor(() {
          final value = c.read(providersControllerProvider).value;
          return value != null &&
              switch (kind) {
                'provider' => value.providers.any((p) => p.id == 'p') == undo,
                'model' => value.models.any((m) => m.id == 'm') == undo,
                _ => value.tags.any((t) => t.id == 't') == undo,
              };
        });
      });
    }
  }

  test(
    'failed provider-row deletion restores provider AND its models',
    () async {
      final repo = c.read(providerRepoProvider);
      const provider = ent.Provider(
        id: 'p',
        name: 'Fixture',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'key',
      );
      await repo.upsertProvider(provider);
      await repo.upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'm',
          displayName: 'Model',
          tagIds: ['custom'],
          favorite: true,
        ),
      );
      await keys.write('key', 'secret');
      final ctl = c.read(providersControllerProvider.notifier);
      await c.read(providersControllerProvider.future);
      await ctl.deleteProvider(provider);
      await settle(
        false,
        'Removed',
        failure: 'Could not remove the provider.',
        table: 'providers',
      );
      await waitFor(
        () => c
            .read(providersControllerProvider)
            .value!
            .models
            .any((m) => m.id == 'm'),
      );
      expect((await repo.modelsFor('p')).single.tagIds, ['custom']);
      expect((await repo.modelsFor('p')).single.favorite, isTrue);
      expect(await keys.read('key'), 'secret');
    },
  );

  test('failed search count save restores original key slots and Undo', () async {
    final settings = c.read(settingsRepoProvider);
    final repo = SearchConfigRepo(settings, keys);
    await repo.setKeys('tavily', ['first', 'second', 'third']);
    final ticket = repo.detachKey('tavily', 0, 'first');
    await db.customStatement(
      'CREATE TRIGGER fail_count BEFORE INSERT ON app_meta '
      "WHEN NEW.key = 'search.tavily.count' BEGIN SELECT RAISE(ABORT, 'disk full'); END",
    );
    await expectLater(repo.commitKey('tavily', ticket), throwsA(anything));
    expect(await repo.keysFor('tavily'), ['second', 'third']);
    repo.restoreKey('tavily', ticket);
    expect(await repo.keysFor('tavily'), ['first', 'second', 'third']);
    expect(await SearchConfigRepo(settings, keys).keysFor('tavily'), [
      'first',
      'second',
      'third',
    ]);
    expect(await settings.getInt('search.tavily.count'), 3);
  });

  for (final kind in [
    'word',
    'currency',
    'weather pin',
    'workshop pin',
    'recent',
  ]) {
    test(
      'REG138 $kind remove, re-add, remove then Undo retains data',
      () async {
        Future<void> remove() async {
          switch (kind) {
            case 'word':
              c
                  .read(savedWordRemovalsProvider.notifier)
                  .remove('word', 'en2zh');
            case 'currency':
              await c
                  .read(convertPrefsProvider.notifier)
                  .update((s) => s.copyWith(currencyPins: ['USD', 'JPY']));
            case 'weather pin':
              await c.read(recentCitiesProvider.notifier).togglePin(city('B'));
            case 'workshop pin':
              c.read(workshopSessionRemovalsProvider.notifier).unpin('session');
            case 'recent':
              await c.read(recentCitiesProvider.notifier).remove(city('B'));
          }
        }

        Future<void> keep() async {
          switch (kind) {
            case 'word':
              c.read(savedWordRemovalsProvider.notifier).keep('word', 'en2zh');
            case 'currency':
              await c
                  .read(convertPrefsProvider.notifier)
                  .update(
                    (s) => s.copyWith(currencyPins: ['USD', 'EUR', 'JPY']),
                  );
            case 'weather pin':
              await c.read(recentCitiesProvider.notifier).togglePin(city('B'));
            case 'workshop pin':
              c
                  .read(workshopSessionRemovalsProvider.notifier)
                  .keepPinned('session');
            case 'recent':
              await c.read(recentCitiesProvider.notifier).record(city('B'));
          }
        }

        await c
            .read(savedWordsRepoProvider)
            .upsert(
              SavedWord(
                'word',
                'en2zh',
                DateTime.fromMillisecondsSinceEpoch(1),
                enrichment: 'paid notes',
              ),
            );
        c.read(convertPrefsProvider);
        await pumpEventQueue();
        await c
            .read(convertPrefsProvider.notifier)
            .update((s) => s.copyWith(currencyPins: ['USD', 'EUR', 'JPY']));
        final recents = c.read(recentCitiesProvider.notifier);
        await recents.ready;
        for (final name in ['A', 'B', 'C']) {
          await recents.record(city(name));
        }
        if (kind == 'weather pin') await recents.togglePin(city('B'));
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 'session',
            title: 'Fixture',
            createdAt: 1,
            updatedAt: 1,
            pinned: true,
            kind: SessionKind.workshop,
          ),
        );
        await remove();
        final first = c
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        await keep();
        await remove();
        await pumpEventQueue();
        expect(first.closed, completion(ToastDismissReason.replaced));
        await settle(
          true,
          kind == 'word' || kind == 'recent' ? 'Removed' : 'Unpinned',
        );
        expect(
          (await c.read(savedWordsRepoProvider).all()).single.enrichment,
          'paid notes',
        );
        expect(c.read(convertPrefsProvider).currencyPins, [
          'USD',
          'EUR',
          'JPY',
        ]);
        expect((await sessions.sessionById('session'))!.pinned, isTrue);
        expect(c.read(recentCitiesProvider).any((c) => c.name == 'B'), isTrue);
        if (kind == 'weather pin') expect(recents.isPinned(city('B')), isTrue);
        final restarted = fresh();
        final loaded = restarted.read(recentCitiesProvider.notifier);
        await loaded.ready;
        expect(
          restarted.read(recentCitiesProvider).any((c) => c.name == 'B'),
          isTrue,
        );
        restarted.dispose();
      },
    );
  }

  test('REG157 unpinned recent-city expiry persists across restart', () async {
    final ctl = c.read(recentCitiesProvider.notifier);
    await ctl.ready;
    for (final name in ['A', 'B', 'C']) {
      await ctl.record(city(name));
    }
    await ctl.remove(city('B'));
    await settle(false, 'Removed');
    await waitFor(
      () async =>
          !(await c
                  .read(settingsRepoProvider)
                  .getString('weather.recentCities'))!
              .contains('"B"'),
    );
    final restarted = fresh();
    await restarted.read(recentCitiesProvider.notifier).ready;
    expect(restarted.read(recentCitiesProvider).map((c) => c.name), ['C', 'A']);
    restarted.dispose();
  });

  for (final undo in [true, false]) {
    Future<List<CityChip>> storedCities() async {
      final restarted = fresh();
      await restarted.read(savedCitiesProvider.notifier).ready;
      final cities = restarted.read(savedCitiesProvider);
      restarted.dispose();
      return cities;
    }

    test('REG178 saved city remove, re-add, remove, undo=$undo', () async {
      final ctl = c.read(savedCitiesProvider.notifier);
      await ctl.ready;
      const chip = CityChip(city: 'Pudong', country: 'China');
      await ctl.add('Pudong', 'China');
      await ctl.remove(chip);
      final first = c.read(notificationServiceProvider.notifier).pendingToast!;
      await ctl.add('Pudong', 'China');
      await ctl.remove(chip);
      expect(c.read(savedCitiesProvider).contains(chip), isFalse);
      await pumpEventQueue();
      expect(first.closed, completion(ToastDismissReason.replaced));
      await settle(undo, 'Removed');
      expect(c.read(savedCitiesProvider).contains(chip), undo);
      await waitFor(() async => (await storedCities()).contains(chip) == undo);
    });

    test(
      'REG178 country card remove, re-add a city, remove, undo=$undo',
      () async {
        final ctl = c.read(savedCitiesProvider.notifier);
        await ctl.ready;
        const lyon = CityChip(city: 'Lyon', country: 'Holiday');
        const nice = CityChip(city: 'Nice', country: 'Holiday');
        await ctl.add('Lyon', 'Holiday');
        await ctl.add('Nice', 'Holiday');
        await ctl.removeCountry('Holiday');
        final first = c
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        await ctl.add('Lyon', 'Holiday');
        await ctl.removeCountry('Holiday');
        await pumpEventQueue();
        expect(first.closed, completion(ToastDismissReason.replaced));
        // The replaced toast settles Nice; only Lyon belongs to the visible one.
        await settle(undo, 'Removed');
        expect(c.read(savedCitiesProvider).contains(lyon), undo);
        expect(c.read(savedCitiesProvider).contains(nice), isFalse);
        await waitFor(() async {
          final stored = await storedCities();
          return stored.contains(lyon) == undo && !stored.contains(nice);
        });
      },
    );
  }

  /// Holds every database statement issued from now on until the returned
  /// release runs; drift then runs them in the order they were issued, as it
  /// does behind a slow write.
  Future<Future<void> Function()> holdDatabase() async {
    final gate = Completer<void>();
    final holding = Completer<void>();
    final held = db.transaction(() async {
      await db.customSelect('SELECT 1').get();
      holding.complete();
      await gate.future;
    });
    await holding.future;
    return () {
      gate.complete();
      return held;
    };
  }

  for (final taps in [
    're-star',
    're-star, un-star, Undo',
    're-star, un-star, expiry',
  ]) {
    test('XC37 saved word: $taps while its removal is written', () async {
      final repo = c.read(savedWordsRepoProvider);
      await repo.upsert(
        SavedWord(
          'word',
          'en2zh',
          DateTime.fromMillisecondsSinceEpoch(1),
          enrichment: 'paid notes',
        ),
      );
      final removals = c.read(savedWordRemovalsProvider.notifier);
      removals.remove('word', 'en2zh');
      await pumpEventQueue();
      final first = c.read(notificationServiceProvider.notifier).pendingToast!;
      final release = await holdDatabase();
      first.complete(ToastDismissReason.dismissed);
      await pumpEventQueue();
      // The star's taps while the delete waits: re-star keeps the pending
      // removal, un-star starts a new one.
      removals.keep('word', 'en2zh');
      if (taps != 're-star') removals.remove('word', 'en2zh');
      await release();
      // The last tap wins: the deleted row comes back as it was.
      await waitFor(() => repo.isSaved('word', 'en2zh'));
      expect(
        c.read(savedWordRemovalsProvider),
        taps == 're-star' ? isEmpty : {('word', 'en2zh')},
      );
      if (taps != 're-star') {
        final undo = taps.endsWith('Undo');
        await settle(undo, 'Removed');
        await waitFor(() async => await repo.isSaved('word', 'en2zh') == undo);
        if (!undo) return;
      }
      final word = (await repo.all()).single;
      expect(word.savedAt, DateTime.fromMillisecondsSinceEpoch(1));
      expect(word.enrichment, 'paid notes');
    });
  }

  for (final close in [
    ToastDismissReason.dismissed,
    ToastDismissReason.replaced,
  ]) {
    test('XC37 saved word: re-star, un-star, ${close.name} while its '
        'removal is written', () async {
      final repo = c.read(savedWordsRepoProvider);
      await repo.upsert(
        SavedWord('word', 'en2zh', DateTime.fromMillisecondsSinceEpoch(1)),
      );
      final removals = c.read(savedWordRemovalsProvider.notifier);
      final notifications = c.read(notificationServiceProvider.notifier);
      removals.remove('word', 'en2zh');
      await pumpEventQueue();
      final first = notifications.pendingToast!;
      final release = await holdDatabase();
      first.complete(ToastDismissReason.dismissed);
      await pumpEventQueue();
      removals.keep('word', 'en2zh');
      removals.remove('word', 'en2zh');
      await pumpEventQueue();
      // The second removal's toast closes too before the first delete lands.
      if (close == ToastDismissReason.replaced) {
        notifications.flash('Another notice');
      } else {
        notifications.pendingToast!.complete(close);
      }
      await pumpEventQueue();
      await release();
      await removals.written('word', 'en2zh');
      await pumpEventQueue();
      // The last tap removed the word, so it stays removed.
      expect(c.read(savedWordRemovalsProvider), isEmpty);
      expect(await repo.isSaved('word', 'en2zh'), isFalse);
      final restarted = fresh();
      expect(
        await restarted.read(savedWordsRepoProvider).isSaved('word', 'en2zh'),
        isFalse,
      );
      restarted.dispose();
    });
  }

  for (final undo in [true, false]) {
    test(
      'XC37 Workshop pin: pin, unpin while unpin is written, undo=$undo',
      () async {
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 'session',
            title: 'Fixture',
            createdAt: 1,
            updatedAt: 1,
            pinned: true,
            kind: SessionKind.workshop,
          ),
        );
        final removals = c.read(workshopSessionRemovalsProvider.notifier);
        removals.unpin('session');
        await pumpEventQueue();
        final first = c
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        final release = await holdDatabase();
        first.complete(ToastDismissReason.dismissed);
        await pumpEventQueue();
        // The Workshop list's Pin, then Unpin again.
        removals.keepPinned('session');
        final repin = sessions.setPinned('session', true);
        removals.unpin('session');
        await release();
        await repin;
        await pumpEventQueue();
        expect(c.read(workshopSessionRemovalsProvider), {'pin:session'});
        await settle(undo, 'Unpinned');
        await waitFor(
          () async => (await sessions.sessionById('session'))!.pinned == undo,
        );
      },
    );
  }

  test(
    'XC37 Workshop pin: pin, unpin, dismissed while unpin is written',
    () async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        const SessionRow(
          id: 'session',
          title: 'Fixture',
          createdAt: 1,
          updatedAt: 1,
          pinned: true,
          kind: SessionKind.workshop,
        ),
      );
      final removals = c.read(workshopSessionRemovalsProvider.notifier);
      final notifications = c.read(notificationServiceProvider.notifier);
      removals.unpin('session');
      await pumpEventQueue();
      final first = notifications.pendingToast!;
      final release = await holdDatabase();
      first.complete(ToastDismissReason.dismissed);
      await pumpEventQueue();
      removals.keepPinned('session');
      final repin = sessions.setPinned('session', true);
      removals.unpin('session');
      await pumpEventQueue();
      // The second unpin's toast closes too before the first unpin lands; each
      // unpin writes the same value, so the last one leaves it unpinned.
      notifications.pendingToast!.complete(ToastDismissReason.dismissed);
      await pumpEventQueue();
      await release();
      await repin;
      await waitFor(() => c.read(workshopSessionRemovalsProvider).isEmpty);
      final restarted = fresh();
      expect(
        (await restarted.read(sessionRepoProvider).sessionById('session'))!
            .pinned,
        isFalse,
      );
      restarted.dispose();
    },
  );

  for (final outcome in ['Undo', 'expiry', 'failure']) {
    final failing = outcome == 'failure';
    final undo = outcome != 'expiry';
    test(
      'saved words: detach, preserve timestamp/enrichment, $outcome',
      () async {
        final repo = c.read(savedWordsRepoProvider);
        for (var i = 0; i < 3; i++) {
          await repo.upsert(
            SavedWord(
              '$i',
              'en2zh',
              DateTime.fromMillisecondsSinceEpoch(i + 1),
              enrichment: 'data-$i',
            ),
          );
        }
        final before = await repo.all();
        c.read(savedWordRemovalsProvider.notifier).remove('1', 'en2zh');
        expect(c.read(savedWordRemovalsProvider), {('1', 'en2zh')});
        expect((await repo.all()).map((w) => w.word), ['2', '1', '0']);
        await settle(
          undo,
          'Removed',
          failure: failing ? 'Could not remove the saved word.' : null,
          table: 'saved_words',
        );
        final after = await repo.all();
        expect(after.map((w) => w.word), undo ? ['2', '1', '0'] : ['2', '0']);
        if (undo) {
          expect(after[1].savedAt, before[1].savedAt);
          expect(after[1].enrichment, 'data-1');
        }
      },
    );

    test(
      'Translate text: detach, intervening save retains data/order, $outcome',
      () async {
        final settings = c.read(settingsRepoProvider);
        await settings.setString(
          'translate.history',
          jsonEncode([
            for (var i = 0; i < 3; i++)
              TranslationEntry(
                id: '$i',
                source: 'source$i',
                translation: 'result$i',
              ).toJson(),
          ]),
        );
        final ctl = c.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        ctl.deleteEntry('1');
        expect(
          c.read(translateControllerProvider).entries.any((e) => e.id == '1'),
          isFalse,
        );
        ctl.clearTranslation('0');
        await pumpEventQueue();
        var stored = parseTranslationHistoryJson(
          (await settings.getString('translate.history'))!,
        );
        expect(stored.map((e) => e.id), ['0', '1', '2']);
        expect(stored[1].translation, 'result1');
        await settle(
          undo,
          'Item deleted',
          failure: failing ? 'Could not delete the history item.' : null,
        );
        stored = parseTranslationHistoryJson(
          (await settings.getString('translate.history'))!,
        );
        expect(stored.map((e) => e.id), undo ? ['0', '1', '2'] : ['0', '2']);
        expect(
          c
              .read(translateControllerProvider)
              .entries
              .where((e) => e.source.isNotEmpty)
              .map((e) => e.id),
          undo ? ['0', '1', '2'] : ['0', '2'],
        );
      },
    );

    test(
      'Translate images: detach, retain file/result/order, $outcome',
      () async {
        final settings = c.read(settingsRepoProvider);
        final store = c.read(attachmentStoreProvider);
        final image = await store.saveReference(
          bytes: Uint8List.fromList([1, 2, 3]),
          mime: 'image/png',
        );
        await settings.setString(
          'translate.imageHistory',
          jsonEncode([
            for (var i = 0; i < 3; i++)
              ImageEntry(
                id: '$i',
                attachmentId: i == 1 ? image : 'fixture-$i',
                resultText: 'result$i',
                boxes: [
                  OcrBox(
                    box: const [0, 0, 0.1, 0.1],
                    src: 'source$i',
                    tgt: 'result$i',
                  ),
                ],
              ).toJson(),
          ]),
        );
        final ctl = c.read(translateControllerProvider.notifier);
        await pumpEventQueue();
        ctl.deleteImageEntry('1');
        expect(
          c
              .read(translateControllerProvider)
              .imageEntries
              .any((e) => e.id == '1'),
          isFalse,
        );
        expect(await store.bytesOf(image), [1, 2, 3]);
        expect(
          parseImageHistoryJson(
            (await settings.getString('translate.imageHistory'))!,
          ).map((e) => e.id),
          ['0', '1', '2'],
        );
        await settle(
          undo,
          'Item deleted',
          failure: failing ? 'Could not delete the history item.' : null,
        );
        expect(
          parseImageHistoryJson(
            (await settings.getString('translate.imageHistory'))!,
          ).map((e) => e.id),
          undo ? ['0', '1', '2'] : ['0', '2'],
        );
        expect(await store.bytesOf(image), undo ? [1, 2, 3] : null);
        if (undo) {
          expect(
            c
                .read(translateControllerProvider)
                .imageEntries
                .firstWhere((e) => e.id == '1')
                .resultText,
            'result1',
          );
        }
      },
    );

    test(
      'Scribe history: detach, intervening add retains data/order, $outcome',
      () async {
        final settings = c.read(settingsRepoProvider);
        await settings.setString(
          'scribe.history',
          jsonEncode([
            for (var i = 0; i < 3; i++)
              ScribeEntry(
                id: '$i',
                input: 'source$i',
                output: 'result$i',
                title: 'title$i',
              ).toJson(),
          ]),
        );
        final ctl = c.read(scribeControllerProvider.notifier);
        await pumpEventQueue();
        ctl.removeEntry('1');
        expect(c.read(scribeControllerProvider).entries.map((e) => e.id), [
          '0',
          '2',
        ]);
        ctl.addEntry();
        await pumpEventQueue();
        var cached = await settings.getString('scribe.history');
        List<ScribeEntry> stored() => (jsonDecode(cached!) as List)
            .map(
              (e) => ScribeEntry.fromJson((e as Map).cast<String, dynamic>()),
            )
            .toList();
        expect(stored().take(3).map((e) => e.id), ['0', '1', '2']);
        await settle(
          undo,
          'Item deleted',
          failure: failing ? 'Could not delete the history item.' : null,
        );
        cached = await settings.getString('scribe.history');
        expect(
          stored().where((e) => e.input.isNotEmpty).map((e) => e.id),
          undo ? ['0', '1', '2'] : ['0', '2'],
        );
        if (undo) {
          final restored = c
              .read(scribeControllerProvider)
              .entries
              .firstWhere((e) => e.id == '1');
          expect(restored.output, 'result1');
          expect(restored.title, 'title1');
        }
      },
    );
    test(
      'agents: detach library, preserve order/instructions, $outcome',
      () async {
        final repo = c.read(agentRepoProvider);
        // Each with a skill link, and the removed one with a revision: a
        // failed delete keeps both (AGT-59 line 18).
        await repo.upsertSkill(
          const Skill(id: 's', name: 'Notes', instructions: 'N.'),
        );
        for (var i = 0; i < 3; i++) {
          await repo.upsert(
            Agent(
              id: '$i',
              name: 'Agent$i',
              surface: AgentSurface.chat,
              systemPrompt: 'Instructions$i',
              sortOrder: i,
              skillIds: const ['s'],
            ),
          );
        }
        await repo.addRevision(
          AgentRevision(
            id: 'r1',
            targetType: 'agent',
            targetId: '1',
            snapshot: '{}',
            source: 'manual',
            createdAt: DateTime(2026),
          ),
        );
        await c.read(agentRegistryProvider.future);
        c.read(agentRegistryProvider.notifier).removeAgent('1');
        expect(c.read(agentLibraryProvider).agents.map((a) => a.id), [
          '0',
          '2',
        ]);
        expect((await repo.all()).map((a) => a.id), ['0', '1', '2']);
        await settle(
          undo,
          'Item deleted',
          failure: failing ? 'Could not delete the agent.' : null,
          table: 'agents',
        );
        expect(
          (await repo.all()).map((a) => a.id),
          undo ? ['0', '1', '2'] : ['0', '2'],
        );
        if (undo) {
          expect((await repo.byId('1'))!.skillIds, ['s']);
          expect(await repo.revisionsFor('agent', '1'), hasLength(1));
        } else {
          expect(await repo.revisionsFor('agent', '1'), isEmpty);
        }
        if (undo) {
          expect(c.read(agentLibraryProvider).agents.map((a) => a.id), [
            '0',
            '1',
            '2',
          ]);
          expect(
            c.read(agentLibraryProvider).agent('1')!.systemPrompt,
            'Instructions1',
          );
        }
      },
    );

    test(
      'skills: detach, preserve links/instructions until $outcome',
      () async {
        final repo = c.read(agentRepoProvider);
        for (var i = 0; i < 3; i++) {
          await repo.upsertSkill(
            Skill(
              id: '$i',
              name: 'Skill$i',
              instructions: 'Instruction$i',
              createdAt: DateTime.fromMillisecondsSinceEpoch(i + 1),
            ),
          );
        }
        await repo.upsert(
          const Agent(
            id: 'agent',
            name: 'Agent',
            surface: AgentSurface.chat,
            skillIds: ['0', '1', '2'],
          ),
        );
        await c.read(agentRegistryProvider.future);
        final original = (await repo.allSkills()).map((s) => s.id).toList();
        c.read(agentRegistryProvider.notifier).removeSkill('1');
        expect(
          c.read(agentLibraryProvider).skills.any((s) => s.id == '1'),
          isFalse,
        );
        expect((await repo.all()).single.skillIds, ['0', '1', '2']);
        await settle(
          undo,
          'Item deleted',
          failure: failing ? 'Could not delete the skill.' : null,
          table: 'skills',
        );
        expect(
          (await repo.allSkills()).map((s) => s.id),
          undo ? original : original.where((id) => id != '1'),
        );
        expect(
          (await repo.all()).single.skillIds,
          undo ? ['0', '1', '2'] : ['0', '2'],
        );
        if (undo) {
          expect(
            c.read(agentLibraryProvider).skill('1')!.instructions,
            'Instruction1',
          );
        }
      },
    );

    // REG-233.13: the removed skill is gone for the user, so no name finds
    // it. What is saved meanwhile gets a skill of its own, which the
    // removal's commit leaves alone.
    if (!undo && !failing) {
      for (final path in ['import', 'Workshop', 'editor']) {
        test('a skill awaiting its Undo is neither reused nor refused by name: '
            '$path', () async {
          final repo = c.read(agentRepoProvider);
          await repo.upsertSkill(
            const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite.'),
          );
          await c.read(agentRegistryProvider.future);
          c.read(agentRegistryProvider.notifier).removeSkill('s1');
          final loader = c.read(agentLoaderProvider);
          final String skillId;
          if (path == 'editor') {
            skillId = (await loader.saveSkill(
              const Skill(
                id: 'new',
                name: 'Cite sources',
                instructions: 'Cite.',
              ),
            )).id;
          } else {
            final imported = path == 'import';
            final agent = await loader.applyAgentDocument(
              {
                'format': AgentSchema.agentFormat,
                'agent': {
                  'identity': {'name': 'Researcher'},
                  'skills': [
                    {
                      'new': {'name': 'Cite sources', 'instructions': 'Cite.'},
                    },
                  ],
                },
              },
              source: imported ? RevisionSource.import : RevisionSource.ai,
              mode: imported ? CheckMode.import : CheckMode.workshop,
            );
            skillId = agent.skillIds.single;
          }
          expect(skillId, isNot('s1'));
          // The name taken ends the removal's Undo window (AGT-31.6), so its
          // commit runs now.
          await waitFor(() async => (await repo.allSkills()).length == 1);
          expect((await repo.allSkills()).map((s) => s.id), [skillId]);
          if (path != 'editor') {
            expect((await repo.all()).single.skillIds, [skillId]);
          }
        });
      }

      // AGT-31.6: Undo can't bring back a second skill of a name saved
      // meanwhile: that save ends the removed skill's Undo window, as a newer
      // toast would, so its removal commits then.
      for (final path in ['editor', 'Workshop skill', 'Workshop agent']) {
        test('AGT-31.6 saving a skill under the name of one awaiting its Undo '
            'ends that Undo: $path', () async {
          final repo = c.read(agentRepoProvider);
          await repo.upsertSkill(
            const Skill(id: 's1', name: 'Cite sources', instructions: 'Cite.'),
          );
          await c.read(agentRegistryProvider.future);
          final registry = c.read(agentRegistryProvider.notifier);
          registry.removeSkill('s1');
          await pumpEventQueue();
          final toast = c
              .read(notificationServiceProvider.notifier)
              .pendingToast!;
          final loader = c.read(agentLoaderProvider);
          const skill = Skill(
            id: 'new',
            name: 'cite sources',
            instructions: 'Cite every claim.',
          );
          final String skillId;
          if (path == 'editor') {
            skillId = (await loader.saveSkill(skill)).id;
          } else if (path == 'Workshop skill') {
            skillId = (await loader.applySkillDocument(
              AgentSchema.emitSkill(skill, includeId: false),
              source: RevisionSource.ai,
              mode: CheckMode.editor,
            )).id;
          } else {
            skillId = (await loader.applyAgentDocument(
              {
                'format': AgentSchema.agentFormat,
                'agent': {
                  'identity': {'name': 'Researcher'},
                  'skills': [
                    {
                      'new': {
                        'name': skill.name,
                        'instructions': skill.instructions,
                      },
                    },
                  ],
                },
              },
              source: RevisionSource.ai,
              mode: CheckMode.editor,
            )).skillIds.single;
          }
          await registry.refresh();
          await pumpEventQueue();
          // The user presses Undo if it is still there.
          if (!toast.completion.isCompleted) {
            toast.action!.onPressed();
            toast.complete(ToastDismissReason.action);
            await pumpEventQueue();
          }
          // Let the removal settle: its commit, or the Undo's reload.
          for (var i = 0; i < 100 && (await repo.allSkills()).length > 1; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          await registry.refresh();
          expect(c.read(agentLibraryProvider).skills.map((s) => s.id), [
            skillId,
          ]);
          expect((await repo.allSkills()).map((s) => s.id), [skillId]);
        });
      }

      // AGT-56 line 2: a Workshop deletion of an agent takes the skills it
      // brought along under its Undo (UNDO-AI.2 A). A skill saved under one
      // of their names meanwhile ends that Undo too, as AGT-31.6's does for
      // one skill, so the whole removal commits then; a skill of another
      // name leaves it open.
      // A skill that keeps one of their names already (two of a name, as
      // older libraries may hold) doesn't end the Undo.
      test('AGT-56 line 2 a skill that already shares a name with one taken '
          'along leaves the Undo open', () async {
        final repo = c.read(agentRepoProvider);
        await repo.upsertSkill(
          const Skill(id: 's1', name: 'Recipes', instructions: 'Cook.'),
        );
        await repo.upsertSkill(
          const Skill(id: 's3', name: 'recipes', instructions: 'Stew.'),
        );
        await repo.upsert(
          const Agent(
            id: 'a1',
            name: 'Chef',
            surface: AgentSurface.chat,
            skillIds: ['s1'],
          ),
        );
        await c.read(agentRegistryProvider.future);
        final registry = c.read(agentRegistryProvider.notifier);
        registry.removeAgent('a1', skills: ['s1']);
        await pumpEventQueue();
        final toast = c
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        await registry.refresh();
        await pumpEventQueue();
        expect(toast.completion.isCompleted, isFalse);
        toast.action!.onPressed();
        toast.complete(ToastDismissReason.action);
        await pumpEventQueue();
        await waitFor(() => c.read(agentLibraryProvider).skills.length == 2);
        expect(c.read(agentLibraryProvider).agent('a1')!.skillIds, ['s1']);
      });

      for (final name in ['recipes', 'Baking']) {
        test('AGT-56 line 2 saving a skill named $name during the Undo of an '
            'agent deleted with its skills', () async {
          final repo = c.read(agentRepoProvider);
          await repo.upsertSkill(
            const Skill(id: 's1', name: 'Recipes', instructions: 'Cook.'),
          );
          await repo.upsert(
            const Agent(
              id: 'a1',
              name: 'Chef',
              surface: AgentSurface.chat,
              skillIds: ['s1'],
            ),
          );
          await c.read(agentRegistryProvider.future);
          final registry = c.read(agentRegistryProvider.notifier);
          registry.removeAgent('a1', skills: ['s1']);
          await pumpEventQueue();
          final toast = c
              .read(notificationServiceProvider.notifier)
              .pendingToast!;
          final skillId =
              (await c
                      .read(agentLoaderProvider)
                      .saveSkill(
                        Skill(id: 'new', name: name, instructions: 'Bake.'),
                      ))
                  .id;
          await registry.refresh();
          await pumpEventQueue();
          final taken = name == 'recipes';
          expect(toast.completion.isCompleted, taken);
          // The user presses Undo if it is still there.
          if (!toast.completion.isCompleted) {
            toast.action!.onPressed();
            toast.complete(ToastDismissReason.action);
            await pumpEventQueue();
          }
          // Let the removal settle: its commit, or the Undo's reload.
          final kept = taken ? 1 : 2;
          for (
            var i = 0;
            i < 100 && (await repo.allSkills()).length != kept;
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
          await registry.refresh();
          final library = c.read(agentLibraryProvider);
          if (taken) {
            expect(library.skills.map((s) => s.id), [skillId]);
            expect((await repo.allSkills()).map((s) => s.id), [skillId]);
            expect(library.agents, isEmpty);
            expect(await repo.all(), isEmpty);
          } else {
            expect(library.skills.map((s) => s.id).toSet(), {'s1', skillId});
            expect(library.agent('a1')!.skillIds, ['s1']);
            expect((await repo.all()).map((a) => a.id), ['a1']);
          }
        });
      }
    }

    for (final kind in ['provider', 'model', 'tag']) {
      test(
        '$kind: detach, preserve credentials/caps/links until $outcome',
        () async {
          final repo = c.read(providerRepoProvider);
          for (var i = 0; i < 3; i++) {
            await repo.upsertProvider(
              ent.Provider(
                id: 'p$i',
                name: 'Provider$i',
                kind: ProviderKind.openai,
                baseUrl: 'https://api.openai.com',
                keyRef: 'key$i',
              ),
            );
            await keys.write('key$i', 'secret$i');
            await repo.upsertTag(
              ent.Tag(id: 't$i', label: 'Tag$i', colorValue: 1, sortOrder: i),
            );
            await repo.upsertModel(
              ent.Model(
                id: 'm$i',
                providerId: 'p$i',
                apiName: 'model$i',
                displayName: 'Model$i',
                tagIds: ['t1'],
              ),
            );
          }
          final ctl = c.read(providersControllerProvider.notifier);
          final before = await c.read(providersControllerProvider.future);
          if (kind == 'provider') {
            await ctl.deleteProvider(
              before.providers.firstWhere((p) => p.id == 'p1'),
            );
          }
          if (kind == 'model') {
            await ctl.deleteModel(
              before.models.firstWhere((m) => m.id == 'm1'),
            );
          }
          if (kind == 'tag') await ctl.deleteTag('t1');
          final detached = c.read(providersControllerProvider).value!;
          if (kind == 'provider') {
            expect(detached.providers.any((p) => p.id == 'p1'), isFalse);
          }
          if (kind == 'model') {
            expect(detached.models.any((m) => m.id == 'm1'), isFalse);
          }
          if (kind == 'tag') {
            expect(detached.tags.any((t) => t.id == 't1'), isFalse);
            await ctl.markModelUsed('p0/m0');
            expect(
              (await repo.allModels()).firstWhere((m) => m.id == 'm0').tagIds,
              ['t1'],
            );
          }
          expect((await repo.allProviders()).any((p) => p.id == 'p1'), isTrue);
          expect((await repo.allModels()).any((m) => m.id == 'm1'), isTrue);
          expect(await keys.read('key1'), 'secret1');
          await settle(
            undo,
            kind == 'tag' ? 'Item deleted' : 'Removed',
            failure: failing
                ? switch (kind) {
                    'provider' => 'Could not remove the provider.',
                    'model' => 'Could not remove the model.',
                    _ => 'Could not delete the tag.',
                  }
                : null,
            table: switch (kind) {
              'provider' => 'models',
              'model' => 'models',
              _ => 'tags',
            },
          );
          expect(
            (await repo.allProviders()).any((p) => p.id == 'p1'),
            undo || kind != 'provider',
          );
          expect(
            (await repo.allModels()).any((m) => m.id == 'm1'),
            undo || kind == 'tag',
          );
          expect(
            (await repo.allTags()).any((t) => t.id == 't1'),
            undo || kind != 'tag',
          );
          expect(
            await keys.read('key1'),
            !undo && kind == 'provider' ? null : 'secret1',
          );
          if (undo) {
            final deadline = DateTime.now().add(const Duration(seconds: 5));
            while (c.read(providersControllerProvider).value!.models.length !=
                    before.models.length &&
                DateTime.now().isBefore(deadline)) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            final restored = c.read(providersControllerProvider).value!;
            expect(
              restored.providers.map((p) => p.id),
              before.providers.map((p) => p.id),
            );
            expect(
              restored.models.map((m) => m.id),
              before.models.map((m) => m.id),
            );
          }
        },
      );
    }
    test(
      'Weather saved cities: detach, intervening add retains data/order, $outcome',
      () async {
        final ctl = c.read(savedCitiesProvider.notifier);
        await ctl.ready;
        final original = c.read(savedCitiesProvider);
        final target = original[1];
        await ctl.remove(target);
        expect(c.read(savedCitiesProvider).contains(target), isFalse);
        await ctl.add('Extra', 'Other');
        final stored =
            jsonDecode(
                  (await c
                      .read(settingsRepoProvider)
                      .getString('weather.savedCities'))!,
                )
                as List;
        expect(stored[1], target.toJson());
        await settle(
          undo,
          'Removed',
          failure: failing ? 'Could not remove the city.' : null,
        );
        final restarted = fresh();
        final loaded = restarted.read(savedCitiesProvider.notifier);
        await loaded.ready;
        expect(restarted.read(savedCitiesProvider).contains(target), undo);
        if (undo) {
          expect(
            restarted.read(savedCitiesProvider).take(original.length),
            original,
          );
        }
        restarted.dispose();
      },
    );

    test(
      'Weather country cards: detach group, restore all cities/order, $outcome',
      () async {
        final ctl = c.read(savedCitiesProvider.notifier);
        await ctl.ready;
        final original = c.read(savedCitiesProvider);
        final country = original.first.country;
        await ctl.removeCountry(country);
        expect(
          c.read(savedCitiesProvider).any((p) => p.country == country),
          isFalse,
        );
        await settle(
          undo,
          'Removed',
          failure: failing ? 'Could not remove the country card.' : null,
        );
        final restarted = fresh();
        await restarted.read(savedCitiesProvider.notifier).ready;
        final actual = restarted.read(savedCitiesProvider);
        expect(actual.any((p) => p.country == country), undo);
        if (undo) expect(actual, original);
        restarted.dispose();
      },
    );

    for (final pinOnly in [true, false]) {
      test(
        'Weather recent ${pinOnly ? 'pins' : 'cities'}: retain data/order, $outcome',
        () async {
          final ctl = c.read(recentCitiesProvider.notifier);
          await ctl.ready;
          for (final name in ['A', 'B', 'C']) {
            await ctl.record(city(name));
          }
          await ctl.togglePin(city('B'));
          final original = c.read(recentCitiesProvider);
          if (pinOnly) {
            await ctl.togglePin(city('B'));
          } else {
            await ctl.remove(city('B'));
          }
          expect(ctl.isPinned(city('B')), isFalse);
          await settle(
            undo,
            pinOnly ? 'Unpinned' : 'Removed',
            failure: failing
                ? (pinOnly
                      ? 'Could not unpin the city.'
                      : 'Could not remove the city.')
                : null,
          );
          final restarted = fresh();
          final loaded = restarted.read(recentCitiesProvider.notifier);
          await loaded.ready;
          expect(loaded.isPinned(city('B')), undo);
          expect(
            restarted.read(recentCitiesProvider).any((p) => p.name == 'B'),
            undo || pinOnly,
          );
          if (undo) {
            expect(
              restarted.read(recentCitiesProvider).map((p) => p.name),
              original.map((p) => p.name),
            );
          }
          restarted.dispose();
        },
      );
    }

    test(
      'currency pins: detach, another prefs save keeps original order, $outcome',
      () async {
        final ctl = c.read(convertPrefsProvider.notifier);
        await pumpEventQueue();
        await ctl.update(
          (s) => s.copyWith(currencyPins: ['USD', 'EUR', 'JPY']),
        );
        await ctl.update((s) => s.copyWith(currencyPins: ['USD', 'JPY']));
        expect(c.read(convertPrefsProvider).currencyPins, ['USD', 'JPY']);
        await ctl.update((s) => s.copyWith(curAmount: '42'));
        final stored = ConvertPrefs.fromJson(
          jsonDecode(
                (await c
                    .read(settingsRepoProvider)
                    .getString('convert.prefs'))!,
              )
              as Map<String, dynamic>,
        );
        expect(stored.currencyPins, ['USD', 'EUR', 'JPY']);
        await settle(
          undo,
          'Unpinned',
          failure: failing ? 'Could not unpin the currencies.' : null,
        );
        final restarted = fresh();
        restarted.read(convertPrefsProvider);
        await pumpEventQueue();
        expect(
          restarted.read(convertPrefsProvider).currencyPins,
          undo ? ['USD', 'EUR', 'JPY'] : ['USD', 'JPY'],
        );
        expect(restarted.read(convertPrefsProvider).curAmount, '42');
        restarted.dispose();
      },
    );

    for (final clearAll in [false, true]) {
      test(
        'notifications ${clearAll ? 'clear all' : 'single row'}: retain order/data, $outcome',
        () async {
          final ctl = c.read(notificationServiceProvider.notifier);
          for (final message in ['A', 'B', 'C']) {
            ctl.push(message);
          }
          await pumpEventQueue();
          final before = c.read(notificationServiceProvider);
          if (clearAll) {
            ctl.clearAll();
          } else {
            ctl.dismiss(before[1].id);
          }
          expect(
            c.read(notificationServiceProvider).map((n) => n.message),
            clearAll ? <String>[] : ['C', 'A'],
          );
          final restarted = fresh();
          restarted.read(notificationServiceProvider);
          await pumpEventQueue();
          expect(
            restarted.read(notificationServiceProvider).map((n) => n.message),
            ['C', 'B', 'A'],
          );
          restarted.dispose();
          await settle(
            undo,
            clearAll ? '3 notifications cleared' : '1 notification cleared',
            failure: failing
                ? (clearAll
                      ? 'Could not clear the notifications.'
                      : 'Could not clear the notification.')
                : null,
          );
          final after = fresh();
          after.read(notificationServiceProvider);
          await pumpEventQueue();
          expect(
            after.read(notificationServiceProvider).map((n) => n.message),
            undo
                ? ['C', 'B', 'A']
                : clearAll
                ? <String>[]
                : ['C', 'A'],
          );
          after.dispose();
        },
      );
    }

    for (final pinOnly in [false, true]) {
      test(
        'Workshop ${pinOnly ? 'pins' : 'sessions'}: retain session/media/order, $outcome',
        () async {
          final repo = c.read(sessionRepoProvider);
          final store = c.read(attachmentStoreProvider);
          final image = await store.saveReference(
            bytes: Uint8List.fromList([9, 8, 7]),
            mime: 'image/png',
          );
          for (var i = 0; i < 3; i++) {
            await repo.upsertSession(
              SessionRow(
                id: '$i',
                title: 'Session$i',
                createdAt: i,
                updatedAt: i,
                pinned: i == 1,
                kind: SessionKind.workshop,
              ),
            );
          }
          await repo.insertMessage(
            StoredMessage(
              id: 'message',
              sessionId: '1',
              createdAt: 1,
              message: Message(role: Role.user, parts: [ImagePart(image)]),
            ),
          );
          final owner = c.read(workshopSessionRemovalsProvider.notifier);
          final subscription = c.listen(workshopSessionsProvider, (_, _) {});
          final before = await c.read(workshopSessionsProvider.future);
          if (pinOnly) {
            owner.unpin('1');
          } else {
            await owner.remove('1');
          }
          final visible = await c.read(workshopSessionsProvider.future);
          expect(visible.any((s) => s.id == '1'), pinOnly);
          if (pinOnly) {
            expect(visible.firstWhere((s) => s.id == '1').pinned, isFalse);
          }
          expect((await repo.sessionById('1'))!.title, 'Session1');
          expect(await store.bytesOf(image), [9, 8, 7]);
          await settle(
            undo,
            pinOnly ? 'Unpinned' : 'Item deleted',
            failure: failing
                ? (pinOnly
                      ? 'Could not unpin the session.'
                      : 'Could not delete the history item.')
                : null,
            table: 'sessions',
          );
          expect(await repo.sessionById('1') != null, undo || pinOnly);
          expect(
            await store.bytesOf(image),
            undo || pinOnly ? [9, 8, 7] : null,
          );
          if (pinOnly) expect((await repo.sessionById('1'))!.pinned, undo);
          if (undo) {
            expect(
              (await c.read(workshopSessionsProvider.future)).map((s) => s.id),
              before.map((s) => s.id),
            );
          }
          subscription.close();
        },
      );
    }

    test(
      'Web search keys: detach, preserve secret/order through another save, $outcome',
      () async {
        final repo = c.read(searchConfigRepoProvider);
        await repo.setKeys('brave', ['A', 'B', 'C']);
        final ticket = repo.detachKey('brave', 1, 'B');
        final operation = c
            .read(durableRemovalServiceProvider)
            .offer(
              successMessage: 'Removed',
              failureMessage: 'Could not remove the search engine API key.',
              restore: () => repo.restoreKey('brave', ticket),
              commit: () => repo.commitKey('brave', ticket),
            );
        expect(await repo.keysFor('brave'), ['A', 'C']);
        await repo.setKeys('brave', ['A', 'C', 'D']);
        expect(await keys.read('search.brave.1'), 'B');
        keys.failWrites = failing;
        await settle(
          undo,
          'Removed',
          failure: failing
              ? 'Could not remove the search engine API key.'
              : null,
        );
        await operation;
        keys.failWrites = false;
        expect(
          await repo.keysFor('brave'),
          undo ? ['A', 'B', 'C', 'D'] : ['A', 'C', 'D'],
        );
      },
    );

    if (!failing) {
      test(
        'unused speech packages: detach, keep files until $outcome',
        () async {
          final folder = await Directory(
            '${directory.path}/unused-model',
          ).create();
          await File('${folder.path}/model.bin').writeAsBytes([1, 2, 3]);
          final model = UnusedSpeechModel(
            subpath: 'unused-model',
            sizeBytes: 3,
            directory: folder,
          );
          final key = 'unused-speech:${folder.path}';
          // The removal leaves this set once its toast's outcome is done:
          // at once on Undo, after the folder's delete otherwise (IMP-08).
          final settled = Completer<void>();
          final removals = c.listen(deferredItemRemovalsProvider, (_, keys) {
            if (!keys.contains(key) && !settled.isCompleted) {
              settled.complete();
            }
          });
          addTearDown(removals.close);
          c
              .read(deferredItemRemovalsProvider.notifier)
              .remove(
                key,
                (_) => const UnusedSpeechModelStorage().delete(model),
                successMessage: 'Item deleted',
                failureMessage: 'Could not delete the model files.',
              );
          expect(c.read(deferredItemRemovalsProvider), {key});
          expect(await folder.exists(), isTrue);
          await settle(undo, 'Item deleted');
          await settled.future;
          expect(await folder.exists(), undo);
          if (undo) {
            expect(await File('${folder.path}/model.bin').readAsBytes(), [
              1,
              2,
              3,
            ]);
          }
        },
      );
    }
    for (final kind in ModelDownloadKind.values) {
      for (final partial in [false, true]) {
        test(
          '${kind.name} ${partial ? 'partial downloads' : 'installed models'}: preserve row/files, $outcome',
          () async {
            final repo = c.read(providerRepoProvider);
            final id = kind == ModelDownloadKind.ocr
                ? OcrModelCatalog.ppOcrV6.id
                : 'fixture-speech';
            final relative = kind == ModelDownloadKind.ocr
                ? 'ocr_models/$id'
                : 'speech_models/$id';
            final folder = await Directory(
              '${directory.path}/$relative',
            ).create(recursive: true);
            final file = partial && kind == ModelDownloadKind.speech
                ? File('${directory.path}/speech_models/$id.tar.bz2')
                : File('${folder.path}/model.bin');
            await file.writeAsBytes([1, 2, 3]);
            await repo.upsertDownload(
              ModelDownload(
                modelId: id,
                downloadUrl: 'https://example.com/model',
                extractSubpath: relative,
                status: partial
                    ? ModelDownloadStatus.failed
                    : ModelDownloadStatus.ready,
                downloadedBytes: 3,
                totalBytes: 10,
              ),
            );
            var teardowns = 0;
            final speech = c.read(speechModelManagerProvider);
            final ocr = c.read(ocrModelManagerProvider);
            speech.beforeDelete.add(() async {
              teardowns++;
            });
            ocr.onModelRemoved = () => teardowns++;
            if (partial) {
              await c
                  .read(modelDownloadCoordinatorProvider.notifier)
                  .deferDiscard(kind, id);
            } else {
              if (kind == ModelDownloadKind.speech) {
                await speech.detachForDeletion(id);
              } else {
                ocr.detachForDeletion(OcrModelCatalog.ppOcrV6);
              }
              c
                  .read(deferredItemRemovalsProvider.notifier)
                  .remove(
                    '${kind.name}:$id',
                    (_) async {
                      if (kind == ModelDownloadKind.speech) {
                        await speech.deleteFiles(id);
                      } else {
                        await ocr.deleteFiles(OcrModelCatalog.ppOcrV6);
                      }
                    },
                    successMessage: 'Item deleted',
                    failureMessage: 'Could not delete the model files.',
                  );
            }
            expect(c.read(deferredItemRemovalsProvider), {'${kind.name}:$id'});
            expect(await file.readAsBytes(), [1, 2, 3]);
            expect((await repo.downloadFor(id))!.downloadedBytes, 3);
            final beforeTeardowns = teardowns;
            // Toast dismissal starts async file/row deletion; an event-queue
            // drain is not a completion barrier on a busy filesystem.
            final removalSettled = Completer<void>();
            final subscription = c.listen(deferredItemRemovalsProvider, (
              _,
              pending,
            ) {
              if (!pending.contains('${kind.name}:$id') &&
                  !removalSettled.isCompleted) {
                removalSettled.complete();
              }
            });
            addTearDown(subscription.close);
            if (failing) (PathProviderPlatform.instance as _Paths).fail = true;
            await settle(
              undo,
              partial ? 'Partial download discarded' : 'Item deleted',
              failure: failing
                  ? (partial
                        ? 'Could not discard the partial download.'
                        : 'Could not delete the model files.')
                  : null,
              table: 'model_downloads',
            );
            (PathProviderPlatform.instance as _Paths).fail = false;
            await removalSettled.future.timeout(const Duration(seconds: 5));
            expect(await file.exists(), undo);
            expect(await repo.downloadFor(id) != null, undo);
            expect(
              teardowns,
              beforeTeardowns,
              reason: 'expiry cannot stop newer inference work',
            );
          },
        );
      }
    }
  }

  test('app exit during an Undo window preserves image row and file', () async {
    final settings = c.read(settingsRepoProvider);
    final store = c.read(attachmentStoreProvider);
    final image = await store.saveReference(
      bytes: Uint8List.fromList([4, 5, 6]),
      mime: 'image/png',
    );
    await settings.setString(
      'translate.imageHistory',
      jsonEncode([
        ImageEntry(
          id: 'image',
          attachmentId: image,
          resultText: 'retained',
          boxes: const [
            OcrBox(box: [0, 0, 0.1, 0.1], src: 'source', tgt: 'retained'),
          ],
        ).toJson(),
      ]),
    );
    final ctl = c.read(translateControllerProvider.notifier);
    await pumpEventQueue();
    ctl.deleteImageEntry('image');
    await pumpEventQueue();
    c.dispose();
    await pumpEventQueue();
    c = fresh();
    c.read(translateControllerProvider);
    await pumpEventQueue();
    expect(
      c.read(translateControllerProvider).imageEntries.first.resultText,
      'retained',
    );
    expect(await c.read(attachmentStoreProvider).bytesOf(image), [4, 5, 6]);
  });

  test(
    'adjacent pending removals and failed persistence retain original order',
    () async {
      final pending = PendingListRemovals<String>();
      final removalB = pending.detach('B', ['A', 'B', 'C'], (s) => s);
      final removalC = pending.detach('C', ['A', 'C'], (s) => s);
      expect(pending.including(['A', 'D'], (s) => s), ['A', 'B', 'C', 'D']);
      await expectLater(
        pending.commit(removalB, () async => throw StateError('write failed')),
        throwsStateError,
      );
      final first = pending.restore(removalB, ['A', 'D'], (s) => s);
      expect(first, ['A', 'B', 'D']);
      expect(pending.restore(removalC, first, (s) => s), ['A', 'B', 'C', 'D']);
    },
  );
  test(
    'scope exit abandons a queued destructive persistence callback',
    () async {
      final pending = PendingListRemovals<String>();
      final removal = pending.detach('B', ['A', 'B', 'C'], (s) => s);
      var active = true;
      var writes = 0;
      final operation = pending.commit(removal, () async {
        writes++;
      }, isActive: () => active);
      active = false;
      await operation;
      expect(writes, 0);
      expect(pending.including(['A', 'C'], (s) => s), ['A', 'B', 'C']);
    },
  );
  for (final undo in [true, false]) {
    test(
      'XC35 a replaced toast settles only its own removal, undo=$undo',
      () async {
        final shelf = c.read(_shelfProvider.notifier);
        shelf.remove('X');
        final first = c
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        shelf.add('X');
        shelf.remove('X');
        await pumpEventQueue();
        expect(first.closed, completion(ToastDismissReason.replaced));
        await settle(undo, 'Removed');
        expect(c.read(_shelfProvider), undo ? ['X'] : isEmpty);
        expect(shelf.saved, undo ? ['X'] : isEmpty);
      },
    );
  }
}
