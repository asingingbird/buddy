import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/models/model_install_failure.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/save_image_action.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The save dialog, answering [path].
class _SaveAt extends FileSelectorPlatform {
  _SaveAt(this.path);
  final String path;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async => FileSaveLocation(path);
}

/// DRAW-50.2 A (owner, 2026-11-30): a picture's Save on a full phone, or to
/// a full disk on a computer, says "Not enough storage space. Free some space
/// and try again."; any other failure keeps "Could not save the image. Check
/// storage permissions and try again.". Every picture Save goes through
/// `saveImageBytes`: Draw's results and viewer, every full-screen viewer and
/// Translate's picture card and viewer.
void main() {
  /// Saves a picture through [saveImageBytes] and returns the notices it
  /// raised.
  Future<List<String>> save(WidgetTester tester, Locale locale) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    late BuildContext context;
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
        locale: locale,
      ),
    );
    await tester.pump();
    final saved = await tester.runAsync(
      () => saveImageBytes(
        context,
        bytes: Uint8List.fromList(List<int>.generate(64, (i) => i)),
        suggestedName: 'buddy_draw',
      ),
    );
    expect(saved, isFalse);
    final messages = [
      for (final n in container.read(notificationServiceProvider)) n.message,
    ];
    for (final n in container.read(notificationServiceProvider)) {
      expect(n.level, NotificationLevel.error);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 9));
    return messages;
  }

  /// The photo library answering a save with [code].
  void gallery(WidgetTester tester, String code) {
    const channel = MethodChannel('gal');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'hasPermission') return true;
      throw PlatformException(code: code);
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
  }

  for (final (locale, AppLocalizations l10n) in [
    (const Locale('en'), AppLocalizationsEn()),
    (const Locale('zh'), AppLocalizationsZh()),
  ]) {
    testWidgets('a full phone says the storage is full '
        '(${locale.languageCode})', (tester) async {
      gallery(tester, 'NOT_ENOUGH_SPACE');
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final messages = await save(tester, locale);
      debugDefaultTargetPlatformOverride = null;
      expect(messages, [l10n.errorStorageFull]);
    });

    testWidgets('a phone that refuses for another reason keeps the '
        'permissions sentence (${locale.languageCode})', (tester) async {
      gallery(tester, 'PERMISSION_DENIED');
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final messages = await save(tester, locale);
      debugDefaultTargetPlatformOverride = null;
      expect(messages, [l10n.imageSaveFailed]);
    });
  }

  group('on a computer', () {
    late FileSelectorPlatform files;
    setUp(() => files = FileSelectorPlatform.instance);
    tearDown(() => FileSelectorPlatform.instance = files);

    // Linux's /dev/full answers every write with ENOSPC, as a full disk
    // does.
    testWidgets('a full disk says the storage is full', (tester) async {
      FileSelectorPlatform.instance = _SaveAt('/dev/full');
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final messages = await save(tester, const Locale('en'));
      debugDefaultTargetPlatformOverride = null;
      expect(messages, [AppLocalizationsEn().errorStorageFull]);
    }, skip: !Platform.isLinux);

    testWidgets('a file that cannot be written keeps the permissions '
        'sentence', (tester) async {
      FileSelectorPlatform.instance = _SaveAt(
        '${Directory.systemTemp.path}/buddy-no-such-folder-$pid/x.png',
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final messages = await save(tester, const Locale('en'));
      debugDefaultTargetPlatformOverride = null;
      expect(messages, [AppLocalizationsEn().imageSaveFailed]);
    });
  });

  test("a full disk's codes are read for each system", () {
    FileSystemException failure(int code) =>
        FileSystemException('write', '/x', OSError('', code));
    for (final (os, code) in [
      ('linux', 28),
      ('linux', 122),
      ('android', 28),
      ('macos', 69),
      ('ios', 28),
      ('windows', 112),
      ('windows', 39),
    ]) {
      expect(
        storageFailureKind(failure(code), operatingSystem: os),
        ModelStorageFailureKind.full,
        reason: '$os $code',
      );
    }
    expect(
      storageFailureKind(failure(13), operatingSystem: 'linux'),
      ModelStorageFailureKind.notWritable,
    );
    expect(storageFailureKind(failure(2), operatingSystem: 'linux'), isNull);
    expect(storageFailureKind(failure(28), operatingSystem: 'windows'), isNull);
  });
}
