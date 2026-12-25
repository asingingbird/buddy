import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

/// The one registry Back up and Restore consult before they start, and that
/// automatic work consults while they run.
void main() {
  late ActivityRegistry registry;
  setUp(() => registry = ActivityRegistry());

  test('Back up and Restore start only when nothing is registered', () {
    final reply = registry.begin(Activity.chat);
    final lookup = registry.begin(Activity.dictionary);
    expect(registry.running, [Activity.chat, Activity.dictionary]);
    expect(registry.beginExclusive(Activity.backup), isNull);
    expect(registry.beginExclusive(Activity.restore), isNull);
    reply.release();
    expect(registry.beginExclusive(Activity.backup), isNull);
    lookup.release();
    expect(registry.idle, isTrue);
    final backup = registry.beginExclusive(Activity.backup)!;
    expect(registry.exclusive, Activity.backup);
    expect(
      registry.beginExclusive(Activity.restore),
      isNull,
      reason: 'a restore never starts while a backup runs',
    );
    backup.release();
    final restore = registry.beginExclusive(Activity.restore)!;
    expect(
      registry.beginExclusive(Activity.backup),
      isNull,
      reason: 'a backup never starts while a restore runs',
    );
    restore.release();
    expect(registry.exclusive, isNull);
    expect(registry.idle, isTrue);
  });

  test('runExclusive refuses, without running, while a writer runs', () async {
    final report = registry.begin(Activity.weather);
    var ran = false;
    expect(
      await registry.runExclusive(Activity.backup, () async => ran = true),
      isFalse,
    );
    expect(ran, isFalse);
    report.release();
    expect(
      await registry.runExclusive(Activity.backup, () async => ran = true),
      isTrue,
    );
    expect(ran, isTrue);
    expect(registry.idle, isTrue);
  });

  test('work no backup carries leaves Back up free, but quitting sees it', () {
    // Model files, rate caches, the notification list (owner, 2026-11-08,
    // DATA-42.4).
    final tokens = [
      registry.begin(Activity.modelDownload),
      registry.begin(Activity.currency),
      registry.begin(Activity.notifications),
    ];
    expect(registry.running, [
      Activity.currency,
      Activity.modelDownload,
      Activity.notifications,
    ]);
    final backup = registry.beginExclusive(Activity.backup);
    expect(backup, isNotNull);
    backup!.release();
    final restore = registry.beginExclusive(Activity.restore);
    expect(restore, isNotNull);
    restore!.release();
    final reply = registry.begin(Activity.chat);
    expect(registry.beginExclusive(Activity.backup), isNull);
    reply.release();
    for (final token in tokens) {
      token.release();
    }
    expect(registry.idle, isTrue);
  });

  test('a failing activity releases its registration', () async {
    await expectLater(
      registry.run(Activity.weather, () async => throw StateError('offline')),
      throwsStateError,
    );
    expect(registry.idle, isTrue);
    await expectLater(
      registry.runExclusive(
        Activity.restore,
        () async => throw StateError('corrupt'),
      ),
      throwsStateError,
    );
    expect(registry.exclusive, isNull);
    expect(registry.idle, isTrue);
    final owner = ActivityOwner(Activity.translate, registry: registry);
    await expectLater(
      owner.run<void>(() => Future.error(StateError('rate limited'))),
      throwsStateError,
    );
    expect(registry.idle, isTrue);
  });

  test('disposing an owner releases work that never ends', () async {
    final owner = ActivityOwner(Activity.chat, registry: registry);
    final never = Completer<void>();
    unawaited(owner.run(() => never.future));
    owner.track(true);
    expect(registry.running, [Activity.chat]);
    owner.releaseAll();
    expect(registry.idle, isTrue);
    expect(registry.beginExclusive(Activity.backup), isNotNull);
  });

  test('automatic work waits for a backup, then runs', () async {
    final backup = registry.beginExclusive(Activity.backup)!;
    var swept = false;
    final sweep = registry.run(
      Activity.cleanup,
      () async => swept = true,
      automatic: true,
    );
    await pumpMicrotasks();
    expect(swept, isFalse);
    expect(registry.running, [Activity.backup]);
    backup.release();
    await sweep;
    expect(swept, isTrue);
    expect(registry.idle, isTrue);
  });

  test('work the user starts is not held back by a backup', () async {
    final backup = registry.beginExclusive(Activity.backup)!;
    var replied = false;
    await registry.run(Activity.chat, () async => replied = true);
    expect(replied, isTrue);
    backup.release();
  });

  test('untilNone waits only for the kinds it names', () async {
    final reply = registry.begin(Activity.chat);
    final removal = registry.begin(Activity.undo);
    var settled = false;
    unawaited(
      registry.untilNone(const {Activity.undo}).then((_) => settled = true),
    );
    await pumpMicrotasks();
    expect(settled, isFalse);
    removal.release();
    await pumpMicrotasks();
    expect(settled, isTrue);
    reply.release();
  });

  group('settings writes', () {
    late AppDatabase db;
    late SettingsRepo settings;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      settings = SettingsRepo(db);
    });
    tearDown(() async {
      ActivityRegistry.instance.reset();
      await db.close();
    });

    test('a write during a backup waits and lands afterwards', () async {
      final activities = ActivityRegistry.instance;
      final backup = activities.beginExclusive(Activity.backup)!;
      final write = settings.setString('chat.lastModel', 'p/m');
      await pumpMicrotasks();
      expect(await settings.getString('chat.lastModel'), isNull);
      backup.release();
      await write;
      expect(await settings.getString('chat.lastModel'), 'p/m');
      expect(activities.idle, isTrue);
    });

    test('the backup\'s own writes do not wait for it', () async {
      final activities = ActivityRegistry.instance;
      expect(
        await activities.runExclusive(Activity.backup, () async {
          await settings.setString('backup.lastSuccess', '{}');
          expect(await settings.getString('backup.lastSuccess'), '{}');
        }),
        isTrue,
      );
    });

    test(
      'a write of a setting no backup carries leaves Back up available',
      () async {
        final activities = ActivityRegistry.instance;
        for (final key in [
          'convert.fxCache',
          'dict.cache.v1.en2zh:hello',
          'notifications.unread',
        ]) {
          final write = settings.setString(key, '{}');
          expect(activities.running, [Activity.settings]);
          final backup = activities.beginExclusive(Activity.backup);
          expect(backup, isNotNull, reason: key);
          backup!.release();
          await write;
        }
        final write = settings.setString('chat.lastModel', 'p/m');
        expect(activities.beginExclusive(Activity.backup), isNull);
        await write;
        expect(activities.idle, isTrue);
      },
    );
  });

  group('app work a backup does not carry', () {
    late AppDatabase db;
    late ProviderContainer container;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
        ],
      );
    });
    tearDown(() async {
      container.dispose();
      await pumpEventQueue();
      ActivityRegistry.instance.reset();
      await db.close();
    });

    test(
      'the dictionary-cache prune at launch leaves Back up available',
      () async {
        final activities = ActivityRegistry.instance;
        final cache = container.read(dictionaryCacheProvider);
        expect(activities.running, [Activity.cleanup]);
        final backup = activities.beginExclusive(Activity.backup);
        expect(backup, isNotNull);
        backup!.release();
        await cache.ready;
        expect(activities.idle, isTrue);
      },
    );

    // A notification's or a model package's Undo window holds nothing.
    test('only a backed-up item\'s Undo window holds Back up', () async {
      final activities = ActivityRegistry.instance;
      final notices = container.read(notificationServiceProvider.notifier);
      notices.push('Search limit reached');
      await pumpEventQueue();
      expect(activities.idle, isTrue);

      notices.dismiss(container.read(notificationServiceProvider).single.id);
      expect(activities.running, [Activity.undo]);
      final first = activities.beginExclusive(Activity.backup);
      expect(first, isNotNull);
      first!.release();

      container
          .read(deferredItemRemovalsProvider.notifier)
          .remove(
            'speech:model',
            (_) async {},
            successMessage: 'Item deleted',
            failureMessage: 'Could not delete it.',
          );
      await pumpEventQueue();
      expect(activities.running, [Activity.undo]);
      final second = activities.beginExclusive(Activity.backup);
      expect(second, isNotNull);
      second!.release();

      unawaited(
        container
            .read(durableRemovalServiceProvider)
            .offer(
              successMessage: 'Removed',
              failureMessage: 'Could not remove it.',
              restore: () {},
              commit: () async {},
            ),
      );
      await pumpEventQueue();
      expect(activities.beginExclusive(Activity.backup), isNull);
    });
  });
}
