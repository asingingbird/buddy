import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Notifications the user has not dismissed survive a restart.
///
/// They were in-memory only, so the record of a rate-limited key or a failed
/// download vanished on exit while the problem itself remained — the user was
/// told once, in a toast they may not have been looking at.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return c;
  }

  /// A fresh container over the SAME database — the app relaunching.
  Future<List<AppNotification>> afterRestart() async {
    final c = container();
    c.read(notificationServiceProvider); // instantiate, kicking off the load
    await pumpEventQueue();
    return c.read(notificationServiceProvider);
  }

  test('an undismissed notification comes back', () async {
    container()
        .read(notificationServiceProvider.notifier)
        .push(
          'Tavily: a key hit its usage limit.',
          level: NotificationLevel.warning,
        );
    await pumpEventQueue();

    final restored = await afterRestart();

    expect(restored, hasLength(1));
    expect(restored.single.message, 'Tavily: a key hit its usage limit.');
    expect(restored.single.level, NotificationLevel.warning);
  });

  test('a General settings action survives a restart', () async {
    container()
        .read(notificationServiceProvider.notifier)
        .push(
          'Choose a Title model',
          action: NotificationAction.generalSettings,
        );
    await pumpEventQueue();
    expect(
      (await afterRestart()).single.action,
      NotificationAction.generalSettings,
    );
  });

  test(
    'missing speech destination survives restart and repeated taps',
    () async {
      final initial = container();
      initial.read(notificationServiceProvider.notifier)
        ..missingSpeechInput('Missing input')
        ..missingSpeechInput('Missing input');
      await pumpEventQueue();
      expect(initial.read(notificationServiceProvider), hasLength(1));
      final relaunched = container();
      // A tap during asynchronous restoration must not produce a second row.
      relaunched
          .read(notificationServiceProvider.notifier)
          .missingSpeechInput('Missing input');
      await pumpEventQueue();
      expect(relaunched.read(notificationServiceProvider), hasLength(1));
      final action = relaunched.read(notificationServiceProvider).single.action;
      expect(action, NotificationAction.speechModels);
      expect(action!.location, '/settings/providers?section=speech');
    },
  );

  test('an unknown restored action leaves a readable notification', () {
    final notice = AppNotification.fromJson({
      'id': 1,
      'm': 'Choose a Title model',
      'l': 'warning',
      'at': 1,
      'action': 'futureAction',
    });
    expect(notice, isNotNull);
    expect(notice!.message, 'Choose a Title model');
    expect(notice.action, isNull);
  });

  test('a dismissed one does not', () async {
    final c = container();
    final svc = c.read(notificationServiceProvider.notifier);
    svc.push('first');
    svc.push('second');
    await pumpEventQueue();
    svc.dismiss(c.read(notificationServiceProvider).last.id);
    svc.pendingToast!.complete(ToastDismissReason.dismissed);
    await pumpEventQueue();

    final restored = await afterRestart();

    expect(restored.map((n) => n.message), ['second']);
  });

  test('clearing the center empties the store too', () async {
    final c = container();
    c.read(notificationServiceProvider.notifier)
      ..push('a')
      ..push('b');
    await pumpEventQueue();
    c.read(notificationServiceProvider.notifier).clearAll();
    c
        .read(notificationServiceProvider.notifier)
        .pendingToast!
        .complete(ToastDismissReason.dismissed);
    await pumpEventQueue();

    expect(await afterRestart(), isEmpty);
  });

  test('a restored notification does not re-toast', () async {
    // The toast is a transient announcement. Replaying it on launch would
    // interrupt the user with something they were told days ago.
    container().read(notificationServiceProvider.notifier).push('old news');
    await pumpEventQueue();

    final c = container();
    c.read(notificationServiceProvider);
    await pumpEventQueue();

    expect(c.read(notificationServiceProvider), hasLength(1));
    expect(c.read(notificationServiceProvider.notifier).pendingToast, isNull);
  });

  test(
    'ids continue past the restored ones, so dismiss cannot mismatch',
    () async {
      container().read(notificationServiceProvider.notifier).push('kept');
      await pumpEventQueue();

      final c = container();
      c.read(notificationServiceProvider);
      await pumpEventQueue();
      final svc = c.read(notificationServiceProvider.notifier);
      svc.push('new');
      final ids = c.read(notificationServiceProvider).map((n) => n.id).toSet();

      expect(ids, hasLength(2), reason: 'a reused id would collapse them');
    },
  );
}
