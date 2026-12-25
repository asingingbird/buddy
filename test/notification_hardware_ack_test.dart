import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _HardwareKeys implements SecureKeyStore, HardwareChangeAwareKeyStore {
  int acknowledgements = 0;
  bool fail = false;
  @override
  Future<void> acknowledgeHardwareChange() async {
    if (fail) throw StateError('Hardware fingerprint could not be persisted');
    acknowledgements++;
  }

  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> delete(String keyRef) async {}
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _HardwareKeys keys;
  late NotificationService notifications;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    keys = _HardwareKeys();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
      ],
    );
    notifications = container.read(notificationServiceProvider.notifier);
    await Future<void>.delayed(Duration.zero);
    notifications.push(
      'Hardware changed',
      dedupeKey: 'secure.hardware.changed',
    );
    await pumpEventQueue();
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  test(
    'history eviction never acknowledges an unseen hardware warning',
    () async {
      for (var i = 0; i < 50; i++) {
        notifications.push('Notice $i');
      }
      await Future<void>.delayed(Duration.zero);
      expect(container.read(notificationServiceProvider), hasLength(50));
      expect(keys.acknowledgements, 0);
      notifications.clearAll();
      await Future<void>.delayed(Duration.zero);
      expect(keys.acknowledgements, 0);
    },
  );

  test('explicit dismissal acknowledges the hardware warning', () async {
    final notice = container.read(notificationServiceProvider).first;
    notifications.dismiss(notice.id);
    expect(keys.acknowledgements, 0, reason: 'Undo still retains the warning');
    notifications.pendingToast!.complete(ToastDismissReason.dismissed);
    await pumpEventQueue();
    expect(keys.acknowledgements, 1);
    expect(container.read(notificationServiceProvider), isEmpty);
  });

  test('explicit clear acknowledges a listed hardware warning once', () async {
    notifications.clearAll();
    notifications.pendingToast!.complete(ToastDismissReason.dismissed);
    await pumpEventQueue();
    expect(keys.acknowledgements, 1);
    expect(container.read(notificationServiceProvider), isEmpty);
  });

  test(
    'failed explicit acknowledgement restores the warning instead of silently dropping it',
    () async {
      keys.fail = true;
      final notice = container.read(notificationServiceProvider).first;
      notifications.dismiss(notice.id);
      notifications.pendingToast!.complete(ToastDismissReason.dismissed);
      await pumpEventQueue();
      expect(keys.acknowledgements, 0);
      expect(
        container.read(notificationServiceProvider).single.dedupeKey,
        'secure.hardware.changed',
      );
    },
  );
}
