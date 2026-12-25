import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/services/crypto/common_passwords.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_ui_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(CommonPasswords.debugClearForTesting);
  tearDown(CommonPasswords.debugClearForTesting);

  test('password list retries after an asset load failure', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    await expectLater(CommonPasswords.load(), throwsA(anything));
    messenger.setMockMessageHandler('flutter/assets', null);
    final loaded = await CommonPasswords.load();
    expect(loaded.contains('baseball'), isTrue);
  });

  backupTestWidgets('backup screen handles password asset preload failure', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    CommonPasswords.debugClearForTesting();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler('flutter/assets', (_) async => null);
    addTearDown(() => messenger.setMockMessageHandler('flutter/assets', null));
    await fixture.pump(tester, const BackupExportScreen());
    expect(tester.takeException(), isNull);
  });
}
