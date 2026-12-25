// A card read again (Run again, or a model chosen) kept nothing of its
// earlier reading once the new run failed or was stopped (TR-39); a card
// the missing model stopped kept its notice after the install (TR-41 line
// 13); and a read the model's removal ended showed "Something went wrong."
// (TR-41 line 14).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_isolate.dart';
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

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// On-device OCR that reads every picture as [text]; [gate], while set,
/// holds a read until it completes or the read is cancelled; [disposed]
/// makes a read fail as one the model's removal ends.
class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  var text = 'Read text';
  Completer<void>? gate;
  var ready = true;
  var disposed = false;
  Object? failWith;
  final read = <Uint8List>[];

  @override
  Future<void> prewarm() async {}

  @override
  Future<ModelReadinessState> readiness() async => ready
      ? const ModelReadinessState.ready()
      : const ModelReadinessState.missing();

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    read.add(bytes);
    if (gate case final gate?) {
      await Future.any([gate.future, ?cancel]);
    }
    if (disposed) throw const OcrWorkerDisposedException();
    if (failWith case final error?) throw error;
    return ocrDocumentOfBlocks([
      [text],
    ]);
  }
}

/// The attachment store, losing its files on demand; a read of the
/// picture [failing] waits for [hold], then fails as a file the system
/// refuses to read.
class _Store extends AttachmentStore {
  _Store(super.db);
  var lost = false;
  String? failing;
  final hold = Completer<void>();
  @override
  Future<Uint8List?> bytesOf(String id) async {
    if (id == failing) {
      await hold.future;
      throw const FileSystemException('Permission denied');
    }
    return lost ? null : super.bytesOf(id);
  }
}

/// A picture of its own for each [n]: the store keeps one row per picture.
Uint8List _png(int n) =>
    Uint8List.fromList(image.encodePng(image.Image(width: 4 + n, height: 3)));

void main() {
  late Directory root;
  late PathProviderPlatform paths;
  late AppDatabase db;
  late _Local local;
  late _Store store;
  late ProviderContainer container;

  OcrToolController ctl() => container.read(ocrToolControllerProvider.notifier);
  OcrToolState st() => container.read(ocrToolControllerProvider);

  Future<void> until(bool Function() done, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out: $reason');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<List<Map<String, Object?>>> kept() async {
    final raw = await SettingsRepo(db).getString(OcrToolController.historyKey);
    return [
      for (final e in jsonDecode(raw ?? '[]') as List)
        (e as Map).cast<String, Object?>(),
    ];
  }

  /// The history once [done] holds of it, for at most ten seconds.
  Future<List<Map<String, Object?>>> keptWhen(
    bool Function(List<Map<String, Object?>> kept) done,
  ) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    var value = await kept();
    while (!done(value) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      value = await kept();
    }
    return value;
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('ocr-tool-rerun');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    local = _Local();
    store = _Store(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        ocrServiceProvider.overrideWithValue(local),
      ],
    );
    container.read(appLocalizationsProvider);
    container.read(notificationServiceProvider);
    await container.read(ocrEngineProvider.notifier).ready;
    container.read(ocrToolControllerProvider);
    await pumpEventQueue();
  });

  tearDown(() async {
    container.dispose();
    await pumpEventQueue();
    await db.close();
    PathProviderPlatform.instance = paths;
    root.deleteSync(recursive: true);
  });

  /// A card read once, its picture kept, its text in the history.
  Future<String> readOnce() async {
    await ctl().recognize(_png(1));
    await until(() => st().latest?.attachmentId != null);
    await keptWhen(
      (h) => h.length == 1 && (h.single['blocks'] as List).isNotEmpty,
    );
    expect(st().latest!.text, 'Read text');
    return st().latest!.id;
  }

  test('a Run again that fails keeps the text read before, in the card and '
      'in the history (TR-39)', () async {
    final id = await readOnce();
    local.ready = false;
    await ctl().rerun(id);
    final card = st().entry(id)!;
    expect(card.phase, OcrPhase.error);
    expect(card.failure, OcrFailure.modelNotReady);
    expect(card.text, 'Read text');
    final history = await keptWhen(
      (h) => h.length == 1 && (h.single['blocks'] as List).isNotEmpty,
    );
    expect(history.single['blocks'], [
      ['Read text'],
    ]);
  });

  test('Run again then Stop keeps the text read before (TR-39)', () async {
    final id = await readOnce();
    local
      ..gate = Completer<void>()
      ..text = 'Read again';
    final run = ctl().rerun(id);
    await until(() => local.read.length == 2);
    ctl().stop(id);
    await run;
    final card = st().entry(id)!;
    expect(card.phase, OcrPhase.stopped);
    expect(card.text, 'Read text');
    final history = await keptWhen(
      (h) => h.length == 1 && h.single['phase'] == 'stopped',
    );
    expect(history.single['blocks'], [
      ['Read text'],
    ]);
  });

  test(
    'a Run again whose read fails keeps the text read before (TR-39)',
    () async {
      final id = await readOnce();
      local.failWith = StateError('the engine failed');
      await ctl().rerun(id);
      final card = st().entry(id)!;
      expect(card.phase, OcrPhase.error);
      expect(card.text, 'Read text');
    },
  );

  test('a card deleted while read again comes back with Undo as it was '
      'read before (TR-39)', () async {
    final id = await readOnce();
    local.gate = Completer<void>();
    final run = ctl().rerun(id);
    await until(() => local.read.length == 2);
    ctl().delete(id);
    await run;
    await pumpEventQueue();
    final toast = container
        .read(notificationServiceProvider.notifier)
        .pendingToast!;
    toast.action!.onPressed();
    toast.complete(ToastDismissReason.action);
    await until(() => st().entry(id) != null);
    expect(st().entry(id)!.phase, OcrPhase.stopped);
    expect(st().entry(id)!.text, 'Read text');
  });

  test('a Run again that reads keeps the new text', () async {
    final id = await readOnce();
    local.text = 'Read again';
    await ctl().rerun(id);
    expect(st().entry(id)!.phase, OcrPhase.done);
    expect(st().entry(id)!.text, 'Read again');
  });

  test('a card the missing model stopped loses its error and notice once '
      'the model is ready, and the history keeps neither (TR-41 line '
      '13)', () async {
    local.ready = false;
    container.invalidate(ocrInstallReadinessProvider);
    await pumpEventQueue();
    await ctl().recognize(_png(1));
    await until(() => st().latest?.attachmentId != null);
    final id = st().latest!.id;
    expect(st().entry(id)!.phase, OcrPhase.error);
    expect(st().entry(id)!.modelReadiness, isNotNull);
    var history = await keptWhen((h) => h.length == 1);
    expect(history.single.containsKey('error'), isFalse);
    expect(history.single.containsKey('failure'), isFalse);

    // Installed: the readiness every surface reads turns ready.
    local.ready = true;
    container.invalidate(ocrInstallReadinessProvider);
    await until(() => st().entry(id)!.modelReadiness == null);
    final card = st().entry(id)!;
    expect(card.error, isNull);
    expect(card.failure, isNull);
    expect(card.phase, OcrPhase.idle);
    history = await keptWhen((h) => h.length == 1);
    expect(history.single.containsKey('error'), isFalse);
    expect(history.single.containsKey('failure'), isFalse);
  });

  test('a Run again the missing model stopped keeps the text read before, '
      'and is done once the model is ready (TR-41 line 13)', () async {
    final id = await readOnce();
    local.ready = false;
    container.invalidate(ocrInstallReadinessProvider);
    await pumpEventQueue();
    await ctl().rerun(id);
    expect(st().entry(id)!.phase, OcrPhase.error);
    expect(st().entry(id)!.text, 'Read text');

    local.ready = true;
    container.invalidate(ocrInstallReadinessProvider);
    await until(() => st().entry(id)!.modelReadiness == null);
    expect(st().entry(id)!.phase, OcrPhase.done);
    expect(st().entry(id)!.error, isNull);
    expect(st().entry(id)!.failure, isNull);
    expect(st().entry(id)!.text, 'Read text');
  });

  test('a read the model\'s removal ends goes as Stop leaves it, with no '
      'error (TR-41 line 14)', () async {
    local.disposed = true;
    await ctl().recognize(_png(1));
    await until(() => st().latest?.attachmentId != null);
    final card = st().latest!;
    expect(card.phase, OcrPhase.stopped);
    expect(card.error, isNull);
  });

  test('a Run again the model\'s removal ends keeps the text read before '
      '(TR-41 line 14)', () async {
    final id = await readOnce();
    local.disposed = true;
    await ctl().rerun(id);
    final card = st().entry(id)!;
    expect(card.phase, OcrPhase.stopped);
    expect(card.error, isNull);
    expect(card.text, 'Read text');
  });

  test('a picture the store no longer reads: Run again says so and keeps '
      'the text read before (TR-39)', () async {
    final id = await readOnce();
    // A newer card: the older one's picture is read from the store.
    await ctl().recognize(_png(2));
    await until(() => st().latest?.id != id);
    await until(() => st().latest?.attachmentId != null);
    expect(st().entry(id)!.imageBytes, isNull);
    store.lost = true;
    await ctl().rerun(id);
    final card = st().entry(id)!;
    expect(card.phase, OcrPhase.error);
    expect(card.failure, OcrFailure.pictureMissing);
    expect(card.text, 'Read text');
  });

  // TR-54 line 5: a store that failed to read the picture (a locked or
  // unreadable file, a database error) left the card spinning with no
  // text, the error escaping Run again; a save meanwhile kept it so.
  test('a picture the store fails to read: Run again ends as a failed '
      'read and keeps the text read before, in the card and the '
      'history', () async {
    final id = await readOnce();
    // A newer card: the older one's picture is read from the store.
    await ctl().recognize(_png(2));
    await until(() => st().latest?.id != id);
    await until(() => st().latest?.attachmentId != null);
    expect(st().entry(id)!.imageBytes, isNull);
    store.failing = st().entry(id)!.attachmentId;
    final run = ctl().rerun(id);
    expect(st().entry(id)!.phase, OcrPhase.working);
    // Another picture read meanwhile saves the history.
    await ctl().recognize(_png(3));
    await keptWhen((h) => h.length == 3);
    store.hold.complete();
    await run;
    final card = st().entry(id)!;
    expect(card.phase, OcrPhase.error);
    expect(card.failure, OcrFailure.read);
    expect(card.error, isNotNull);
    expect(card.text, 'Read text');
    final history = await keptWhen(
      (h) => h.any((e) => e['id'] == id && e['phase'] == 'error'),
    );
    final row = history.firstWhere((e) => e['id'] == id);
    expect(row['phase'], 'error');
    expect(row['blocks'], [
      ['Read text'],
    ]);
  });
}
