import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/ocr_tool_document.dart';

/// The owner's TR-54.4 A (2026-11-30): a picture the OCR tool can't save
/// (storage full, a store error) is read and shown as before, and a warning
/// kept in Notifications says that its card won't be kept after Buddy
/// closes; a picture saved as usual raises none.

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  @override
  Future<void> prewarm() async {}
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();
  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async => ocrDocumentOfBlocks([
    ['Read text'],
  ]);
}

/// A store that can't save while [full].
class _Store extends AttachmentStore {
  _Store(super.db);
  var full = false;
  @override
  Future<String> saveReference({
    required Uint8List bytes,
    required String mime,
  }) async {
    if (full) {
      throw const FileSystemException(
        'No space left on device',
        '/attachments',
        OSError('No space left on device', 28),
      );
    }
    return super.saveReference(bytes: bytes, mime: mime);
  }
}

Uint8List _png(int n) =>
    Uint8List.fromList(image.encodePng(image.Image(width: 4 + n, height: 3)));

void main() {
  late Directory root;
  late PathProviderPlatform paths;
  late AppDatabase db;
  late _Store store;
  late ProviderContainer container;

  Future<void> start(AppLocalizations l10n) async {
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        ocrServiceProvider.overrideWithValue(_Local()),
        appLocalizationsProvider.overrideWithValue(l10n),
      ],
    );
    container.read(notificationServiceProvider);
    await container.read(ocrEngineProvider.notifier).ready;
    container.read(ocrToolControllerProvider);
    await pumpEventQueue();
  }

  /// Waits on real time for [done]: the store's work isn't on a fake clock.
  Future<void> until(bool Function() done) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  List<AppNotification> warnings() => [
    for (final n in container.read(notificationServiceProvider))
      if (n.level == NotificationLevel.warning) n,
  ];

  setUp(() {
    root = Directory.systemTemp.createTempSync('ocr-picture-not-kept');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = _Store(db);
  });

  tearDown(() async {
    container.dispose();
    await pumpEventQueue();
    await db.close();
    PathProviderPlatform.instance = paths;
  });

  for (final (name, l10n) in [
    ('en', AppLocalizationsEn()),
    ('zh', AppLocalizationsZh()),
  ]) {
    test('$name: a picture that cannot be saved is read and shown, with a '
        'warning kept in Notifications', () async {
      await start(l10n);
      store.full = true;
      await container
          .read(ocrToolControllerProvider.notifier)
          .recognize(_png(1));
      await until(() => warnings().isNotEmpty);
      final card = container.read(ocrToolControllerProvider).latest!;
      expect(card.phase, OcrPhase.done);
      expect(card.text, 'Read text');
      expect(card.attachmentId, isNull);
      expect(warnings().single.message, l10n.ocrPictureNotKept);
      final saved = await SettingsRepo(
        db,
      ).getString(OcrToolController.historyKey);
      expect(saved ?? '[]', '[]', reason: 'not kept after Buddy closes');
    });
  }

  test('pictures that fail together get one warning', () async {
    await start(AppLocalizationsEn());
    store.full = true;
    final ctl = container.read(ocrToolControllerProvider.notifier);
    await ctl.recognize(_png(1));
    await ctl.recognize(_png(2));
    await until(() => warnings().isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(container.read(ocrToolControllerProvider).entries, hasLength(2));
    expect(warnings(), hasLength(1));
  });

  test('a picture saved as usual raises no warning', () async {
    await start(AppLocalizationsEn());
    await container.read(ocrToolControllerProvider.notifier).recognize(_png(1));
    await until(
      () =>
          container.read(ocrToolControllerProvider).latest?.attachmentId !=
          null,
    );
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(warnings(), isEmpty);
  });
}
