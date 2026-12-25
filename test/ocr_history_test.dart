import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/activity_names.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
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
/// holds a read until it completes or the read is cancelled.
class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  var text = 'Read text';

  /// What a read throws, when set.
  Object? fail;
  Completer<void>? gate;
  final read = <Uint8List>[];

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
  }) async {
    read.add(bytes);
    if (fail case final fail?) throw fail;
    if (gate case final gate?) {
      await Future.any([gate.future, ?cancel]);
    }
    return ocrDocumentOfBlocks([
      [text],
    ]);
  }
}

/// A picture of its own for each [n]: the store keeps one row per picture.
Uint8List _png(int n) =>
    Uint8List.fromList(image.encodePng(image.Image(width: 4 + n, height: 3)));

/// Owner, 2026-11-23: the OCR tool keeps the pictures it read and their text,
/// as Translate keeps its images: 50 at most, oldest dropped, each deleted
/// with Undo, and carried by backups.
void main() {
  late Directory root;
  late PathProviderPlatform paths;
  late AppDatabase db;
  late _Local local;
  late ProviderContainer container;

  ProviderContainer host() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      ocrServiceProvider.overrideWithValue(local),
    ],
  );

  OcrToolController ctl() => container.read(ocrToolControllerProvider.notifier);
  OcrToolState st() => container.read(ocrToolControllerProvider);
  AttachmentStore store() => container.read(attachmentStoreProvider);

  Future<void> until(bool Function() done, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!done()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out: $reason');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// [read] again until [done] holds of it, for at most ten seconds.
  Future<T> eventually<T>(
    Future<T> Function() read,
    bool Function(T value) done,
  ) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    var value = await read();
    while (!done(value) && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      value = await read();
    }
    return value;
  }

  Future<List<Map<String, Object?>>> kept() async {
    final raw = await SettingsRepo(db).getString(OcrToolController.historyKey);
    return [
      for (final e in jsonDecode(raw ?? '[]') as List)
        (e as Map).cast<String, Object?>(),
    ];
  }

  Future<void> start() async {
    container = host();
    container.read(appLocalizationsProvider);
    container.read(notificationServiceProvider);
    await container.read(ocrEngineProvider.notifier).ready;
    container.read(ocrToolControllerProvider);
    await pumpEventQueue();
  }

  setUp(() async {
    root = Directory.systemTemp.createTempSync('buddy-ocr-history');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    local = _Local();
    await start();
  });

  tearDown(() async {
    container.dispose();
    await pumpEventQueue();
    await db.close();
    PathProviderPlatform.instance = paths;
    root.deleteSync(recursive: true);
  });

  test('a picture read is kept with its text, and comes back', () async {
    // Read after the picture is saved, as a phone reads a photo: the text
    // is kept when the read ends, not only with the picture.
    final gate = Completer<void>();
    local.gate = gate;
    final run = ctl().recognize(_png(1), mime: 'image/png');
    await until(
      () => st().latest?.attachmentId != null,
      reason: 'the picture saved',
    );
    await eventually(kept, (h) => h.length == 1);
    gate.complete();
    await run;
    final id = st().latest!.attachmentId!;
    final history = await eventually(
      kept,
      (h) => h.length == 1 && (h.single['blocks'] as List).isNotEmpty,
    );
    expect(history.single['att'], id);
    expect(history.single['blocks'], [
      ['Read text'],
    ]);
    expect(history.single['phase'], 'done');
    expect(await store().bytesOf(id), _png(1));

    // Another run of the app.
    container.dispose();
    await start();
    await until(() => st().entries.isNotEmpty, reason: 'the history read');
    final card = st().entries.single;
    expect(card.attachmentId, id);
    expect(card.imageBytes, isNull);
    expect(card.phase, OcrPhase.done);
    expect(card.text, 'Read text');
  });

  test('a run the app left unfinished comes back stopped, with its text', () {
    const working = OcrEntry(
      id: 'card',
      attachmentId: 'picture',
      blocks: [
        ['Partial'],
      ],
      phase: OcrPhase.working,
    );
    expect(working.toJson()['phase'], 'stopped');
    final back = OcrEntry.fromJson(
      jsonDecode(jsonEncode({...working.toJson(), 'phase': 'working'})),
    )!;
    expect(back.phase, OcrPhase.stopped);
    expect(back.blocks, [
      ['Partial'],
    ]);
    expect(OcrEntry.fromJson({'id': 'card'}), isNull, reason: 'no picture');
    expect(OcrEntry.fromJson('not a card'), isNull);
  });

  test('an unreadable history is set aside, not a failure', () async {
    container.dispose();
    await SettingsRepo(db).setString(OcrToolController.historyKey, '{"x"');
    await start();
    await pumpEventQueue();
    expect(st().entries, isEmpty);
  });

  test('a new picture leaves the one being read to finish', () async {
    final gate = Completer<void>();
    local.gate = gate;
    final first = ctl().recognize(_png(1));
    await until(() => local.read.length == 1);
    local.gate = null;
    await ctl().recognize(_png(2));
    expect(st().entries.first.phase, OcrPhase.working);
    expect(st().entries.last.phase, OcrPhase.done);
    gate.complete();
    await first;
    expect(st().entries.first.phase, OcrPhase.done);
    expect(st().entries.first.text, 'Read text');
  });

  test('Run again on a card whose picture is only in the store reads it '
      'from there', () async {
    await ctl().recognize(_png(1));
    await until(() => st().latest?.attachmentId != null);
    await ctl().recognize(_png(2));
    final older = st().entries.first;
    expect(older.imageBytes, isNull, reason: 'only the newest holds its own');
    await until(
      () => st().entries.every((e) => e.attachmentId != null),
      reason: 'both pictures saved',
    );
    local.read.clear();
    await ctl().rerun(older.id);
    expect(local.read.single, _png(1));
    expect(st().entry(older.id)!.phase, OcrPhase.done);
  });

  test(
    'the history keeps the newest 50 pictures and releases the oldest',
    () async {
      container.dispose();
      final seeded = AttachmentStore(db);
      final ids = <String>[];
      for (var i = 0; i < OcrToolController.historyLimit; i++) {
        ids.add(await seeded.saveReference(bytes: _png(i), mime: 'image/png'));
      }
      await SettingsRepo(db).setString(
        OcrToolController.historyKey,
        jsonEncode([
          for (final (i, id) in ids.indexed)
            OcrEntry(
              id: 'old-$i',
              attachmentId: id,
              blocks: [
                ['Card $i'],
              ],
              phase: OcrPhase.done,
            ).toJson(),
        ]),
      );
      await start();
      await until(() => st().entries.length == 50, reason: 'history read');
      await ctl().recognize(_png(99));
      await until(
        () => st().entries.length == 50 && st().latest!.attachmentId != null,
        reason: 'the oldest dropped',
      );
      expect(st().entries.first.id, 'old-1');
      final history = await eventually(
        kept,
        (h) => h.isNotEmpty && h.first['id'] == 'old-1',
      );
      expect(history, hasLength(50));
      expect(history.last['att'], st().latest!.attachmentId);
      expect(
        await eventually(() => store().bytesOf(ids.first), (b) => b == null),
        isNull,
        reason: 'released',
      );
      expect(await store().bytesOf(ids[1]), isNotNull);
    },
  );

  for (final undo in [true, false]) {
    test(
      'a deleted card ${undo ? 'comes back with Undo' : 'is gone, its picture released, when Undo closes'}',
      () async {
        await ctl().recognize(_png(1));
        await until(() => st().latest?.attachmentId != null);
        await eventually(kept, (h) => h.length == 1);
        final card = st().latest!;
        final picture = card.attachmentId!;
        ctl().delete(card.id);
        expect(st().entries, isEmpty);
        await pumpEventQueue();
        final toast = container
            .read(notificationServiceProvider.notifier)
            .pendingToast!;
        expect(toast.action!.label, 'Undo');
        if (undo) toast.action!.onPressed();
        toast.complete(
          undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
        );
        final history = await eventually(
          kept,
          (h) => undo ? h.isNotEmpty && st().entries.isNotEmpty : h.isEmpty,
        );
        if (undo) {
          expect(st().entries.single.id, card.id);
          expect(st().entries.single.text, 'Read text');
          expect(history.single['id'], card.id);
          expect(await store().bytesOf(picture), isNotNull);
        } else {
          expect(st().entries, isEmpty);
          expect(history, isEmpty);
          await eventually(() => store().bytesOf(picture), (b) => b == null);
          expect(await store().bytesOf(picture), isNull, reason: 'released');
        }
      },
    );
  }

  // XC-69.5: a failed card is kept with its cause and worded when shown,
  // so it reads in the language of the moment (XC-19's rule).
  group('a failed card is kept with its cause, not a sentence', () {
    test('no vision model', () async {
      await container
          .read(ocrEngineProvider.notifier)
          .set(OcrEngineKind.vision);
      await ctl().recognize(_png(1));
      final history = await eventually(
        kept,
        (h) => h.length == 1 && h.single['phase'] == 'error',
      );
      final saved = jsonEncode(history);
      expect(
        saved,
        isNot(contains(AppLocalizationsEn().ocrErrorNoVisionModel)),
      );
      // Another run of the app, in either language.
      container.dispose();
      await start();
      await until(() => st().entries.isNotEmpty, reason: 'the history read');
      final card = st().entries.single;
      expect(card.failure, OcrFailure.noVisionModel);
      expect(
        ocrErrorText(AppLocalizationsZh(), card),
        AppLocalizationsZh().ocrErrorNoVisionModel,
      );
      expect(
        ocrErrorText(AppLocalizationsEn(), card),
        AppLocalizationsEn().ocrErrorNoVisionModel,
      );
    });

    test('a read that throws', () async {
      local.fail = const OcrUnreadableImageException();
      await ctl().recognize(_png(1));
      final history = await eventually(
        kept,
        (h) => h.length == 1 && h.single['phase'] == 'error',
      );
      expect(
        jsonEncode(history),
        isNot(contains(AppLocalizationsEn().translateErrorUnreadable)),
      );
      final card = OcrEntry.fromJson(history.single)!;
      expect(card.failure, OcrFailure.read);
      expect(
        ocrErrorText(AppLocalizationsZh(), card),
        AppLocalizationsZh().translateErrorUnreadable,
      );
      expect(
        ocrErrorText(AppLocalizationsEn(), card),
        AppLocalizationsEn().translateErrorUnreadable,
      );
    });

    test('a picture whose file is gone, and the on-device model missing, '
        'each worded when shown', () {
      const gone = OcrEntry(
        id: 'card',
        attachmentId: 'picture',
        phase: OcrPhase.error,
        failure: OcrFailure.pictureMissing,
      );
      final back = OcrEntry.fromJson(jsonDecode(jsonEncode(gone.toJson())))!;
      expect(
        ocrErrorText(AppLocalizationsZh(), back),
        AppLocalizationsZh().translateImageMissing,
      );
      const missing = OcrEntry(
        id: 'card',
        phase: OcrPhase.error,
        failure: OcrFailure.modelNotReady,
        modelReadiness: ModelReadinessState.missing(),
      );
      expect(
        ocrErrorText(AppLocalizationsZh(), missing),
        AppLocalizationsZh().ocrErrorOcrUnavailable,
      );
    });

    test("on-device OCR's own failures are kept as causes and worded as "
        'describeError words them', () {
      final zh = AppLocalizationsZh();
      for (final (error, sentence) in [
        (const OcrUnreadableImageException(), zh.translateErrorUnreadable),
        (const OcrUnavailableException(), zh.ocrErrorOcrUnavailable),
      ]) {
        final cause = storeError(error);
        expect(cause, isNot(contains(sentence)));
        expect(
          presentStoredError(zh, cause, context: ErrorContext.tool),
          sentence,
        );
        expect(describeError(zh, error, context: ErrorContext.tool), sentence);
      }
    });

    test('a sentence kept before causes were is shown as it is', () {
      final old = OcrEntry.fromJson({
        'id': 'card',
        'att': 'picture',
        'phase': 'error',
        'error': 'Could not read the image.',
      })!;
      expect(old.failure, isNull);
      expect(
        ocrErrorText(AppLocalizationsZh(), old),
        'Could not read the image.',
      );
    });
  });

  // DOC-X03 A (owner, 2026-11-24): a read saves its card, so it is running
  // work of its own kind, OCR: quitting asks, and Back up and Restore wait.
  test('a read is running work named OCR until its card is saved, and holds '
      'Back up', () async {
    ActivityRegistry.instance.reset();
    addTearDown(ActivityRegistry.instance.reset);
    final gate = Completer<void>();
    local.gate = gate;
    final run = ctl().recognize(_png(1));
    await until(
      () => st().latest?.attachmentId != null,
      reason: 'the picture saved',
    );
    expect(ActivityRegistry.instance.running, contains(Activity.ocr));
    expect(ActivityRegistry.instance.blockingBackup, contains(Activity.ocr));
    expect(
      activityNames(AppLocalizationsEn(), [Activity.ocr]),
      AppLocalizationsEn().navOcr,
    );
    gate.complete();
    await run;
    await until(
      () => ActivityRegistry.instance.idle,
      reason: 'the read and its save done',
    );
    final history = await kept();
    expect((history.single['blocks'] as List), isNotEmpty);
  });

  test('a read Stop ends leaves nothing running', () async {
    ActivityRegistry.instance.reset();
    addTearDown(ActivityRegistry.instance.reset);
    local.gate = Completer<void>();
    final run = ctl().recognize(_png(1));
    await until(() => ActivityRegistry.instance.running.contains(Activity.ocr));
    ctl().stop();
    await run;
    await until(
      () => ActivityRegistry.instance.idle,
      reason: 'nothing left running',
    );
  });
}
