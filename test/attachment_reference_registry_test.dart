import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_references.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/ocr_tool_document.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// On-device OCR that reads every picture as one line, for Translate and
/// the OCR tool alike.
class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();
  @override
  Future<void> prewarm() async {}
  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async => ocrDocumentOfBlocks([
    ['Hello'],
  ]);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

/// Translates each line Translate sends as "Bonjour".
class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield TextDelta(
      jsonEncode([
        for (final block in jsonDecode(request.messages.last.text) as List)
          for (final line in (block as Map)['lines'] as List)
            {
              'ids': [(line as List).first],
              't': 'Bonjour',
            },
      ]),
    );
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _png(int n) =>
    Uint8List.fromList(image.encodePng(image.Image(width: 8 + n, height: 6)));

/// [AttachmentReferences] lists every place that keeps pictures: one it
/// leaves out holds pictures the launch recount takes for unused (owner,
/// 2026-11-24). These run each tool that keeps pictures in its settings
/// history, as the user does, and look for the pictures in every setting.
void main() {
  late Directory dir;
  late AppDatabase db;
  late PathProviderPlatform paths;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('attachment-registry-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    await db.close();
    PathProviderPlatform.instance = paths;
    dir.deleteSync(recursive: true);
  });

  Future<void> until(Future<bool> Function() done, String reason) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!await done()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out: $reason');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('every setting that keeps a picture is a listed tool history, and '
      'a new launch\'s recount keeps the pictures', () async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrServiceProvider.overrideWithValue(_Ocr()),
        llmServiceProvider.overrideWithValue(_Llm()),
        translateModelRefProvider.overrideWith(_Model.new),
      ],
    );
    addTearDown(c.dispose);
    c.read(appLocalizationsProvider);
    c.read(notificationServiceProvider);
    final settings = SettingsRepo(db);

    // Each tool that keeps the pictures it works on (every caller of the
    // attachment store that also writes settings: Translate's image cards
    // and the OCR tool's cards).
    final translate = c.read(translateControllerProvider.notifier);
    await translate.addImages([PickedImage(bytes: _png(1), mime: 'image/png')]);
    await c.read(ocrEngineProvider.notifier).ready;
    await c
        .read(ocrToolControllerProvider.notifier)
        .recognize(_png(2), mime: 'image/png');
    final rows = <Attachment>[];
    await until(() async {
      rows
        ..clear()
        ..addAll(await db.select(db.attachments).get());
      final all = await settings.allEntries();
      return rows.length == 2 &&
          rows.every(
            (row) => all.values.any((value) => value.contains(row.id)),
          );
    }, 'both tools keep their pictures');

    // Wherever a setting holds a picture's id, under whatever field, the
    // registry lists that setting and finds the id.
    final holders = <String>{};
    for (final MapEntry(:key, :value)
        in (await settings.allEntries()).entries) {
      for (final row in rows.where((row) => value.contains(row.id))) {
        holders.add(key);
        expect(
          AttachmentReferences.settingHistories.keys,
          contains(key),
          reason: '$key keeps picture ${row.id}',
        );
        expect(
          AttachmentReferences.idsInSettings({key: value}),
          contains(row.id),
          reason: 'the registry reads $key\'s pictures',
        );
      }
    }
    expect(holders, {'translate.imageHistory', 'ocr.history'});

    AttachmentStore.startNewRun();
    final store = c.read(attachmentStoreProvider);
    expect(await store.recountReferences(), 0);
    for (final row in rows) {
      expect(await store.bytesOf(row.id), isNotNull);
    }
    expect(
      Directory('${dir.path}/attachments/.unused').existsSync(),
      isFalse,
      reason: 'nothing a tool keeps is set aside',
    );
  });

  test('a write that keeps a picture under a setting the registry does not '
      'list fails in debug builds', () async {
    final settings = SettingsRepo(db);
    final card = jsonEncode([
      {'id': 'card', 'att': 'picture-id'},
    ]);
    expect(
      () => settings.setString('tool.newHistory', card),
      throwsA(isA<AssertionError>()),
    );
    for (final key in AttachmentReferences.settingHistories.keys) {
      await settings.setString(key, card);
    }
    // Text that only mentions a field's name keeps no picture.
    await settings.setString(
      'translate.history',
      jsonEncode([
        {'id': 'line', 'src': 'say "att" and "fileId"'},
      ]),
    );
    await settings.setString('files.lastSaveFolder', '/home/me/file:x');
    await settings.setString('files.lastOpenFolder', '/home/me/file:x');
  });
}
