import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/data/secure/linux_hardware_id.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'dismissing the real notification persists the current fingerprint',
    () async {
      final root = await Directory.systemTemp.createTemp('data11-dismiss');
      addTearDown(() => root.delete(recursive: true));
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      addTearDown(() => PathProviderPlatform.instance = previous);
      final file = File('${root.path}/secure_store.enc');
      await FileSecureKeyStore(
        resolvePath: () async => file.path,
      ).write('key', 'secret');
      final document = jsonDecode(await file.readAsString()) as Map;
      document['fpr'] = 'changed-hardware';
      await file.writeAsString(jsonEncode(document));
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      final notifications = container.read(
        notificationServiceProvider.notifier,
      );
      final store = container.read(secureKeyStoreProvider);
      expect(await store.read('key'), 'secret');
      final warning = container
          .read(notificationServiceProvider)
          .singleWhere(
            (notice) => notice.dedupeKey == 'secure.hardware.changed',
          );
      final restamped = root
          .watch()
          .firstWhere(
            (event) =>
                event is FileSystemMoveEvent && event.destination == file.path,
          )
          .timeout(const Duration(seconds: 10));

      notifications.dismiss(warning.id);
      expect(
        (jsonDecode(await file.readAsString()) as Map)['fpr'],
        'changed-hardware',
      );
      notifications.pendingToast!.complete(ToastDismissReason.dismissed);
      await restamped;

      final saved = jsonDecode(await file.readAsString()) as Map;
      expect(saved['fpr'], await LinuxHardwareId().fingerprintDigest());
    },
  );
}
