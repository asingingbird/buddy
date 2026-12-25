import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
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

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => null;
  @override
  Future<bool> has(String ref) async => false;
  @override
  Future<void> write(String ref, String value) async {}
  @override
  Future<void> delete(String ref) async {}
}

class _Resolver extends MirrorResolver {
  _Resolver(this.bytes, {this.hold = false});
  final List<int> bytes;
  final bool hold;
  final entered = Completer<void>();
  final release = Completer<void>();
  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async {
    if (!entered.isCompleted) entered.complete();
    if (hold) await release.future;
    return ResolvedDownload(
      urls: ['https://fixture.invalid/file'],
      expectedBytes: bytes.length,
      sha256: sha256.convert(bytes).toString(),
    );
  }
}

class _Mirror implements HttpClientAdapter {
  _Mirror(this.bytes);
  final List<int> bytes;
  int requests = 0;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    return ResponseBody.fromBytes(bytes, 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const bytes = [1, 2, 3];
  const speechModel = SpeechModel(
    id: 'wipe-speech',
    kind: ModelKind.stt,
    family: 'test',
    displayName: 'Fixture',
    summary: 'Fixture',
    sizeBytes: 3,
    files: [ModelFile(relPath: 'model.onnx', url: '', sizeBytes: 3)],
  );
  const ocrModel = OcrModel(
    id: 'wipe-ocr',
    displayName: 'Fixture',
    version: 'v1',
    files: [OcrModelFile(name: 'model.onnx', sizeBytes: 3)],
  );
  late Directory root;
  late AppDatabase db;
  late PathProviderPlatform previous;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('fix2-model-wipe-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await db.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  for (final kind in ModelDownloadKind.values) {
    for (final phase in ['resolver', 'activation']) {
      test(
        '$kind wipe joins held $phase before deletion and blocks old starts',
        () async {
          final resolver = _Resolver(bytes, hold: phase == 'resolver');
          final mirror = _Mirror(bytes);
          final activating = Completer<void>();
          final releaseActivation = Completer<void>();
          Future<void> rename(Directory from, String to) async {
            if (phase == 'activation' && !activating.isCompleted) {
              activating.complete();
              await releaseActivation.future;
            }
            await from.rename(to);
          }

          final speech = SpeechModelManager(
            ProviderRepo(db),
            resolver: resolver,
            dio: Dio()..httpClientAdapter = mirror,
            renameDirectory: rename,
          );
          final ocr = OcrModelManager(
            ProviderRepo(db),
            resolver: resolver,
            dio: Dio()..httpClientAdapter = mirror,
            renameDirectory: rename,
          );
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              speechModelManagerProvider.overrideWithValue(speech),
              ocrModelManagerProvider.overrideWithValue(ocr),
            ],
          );
          addTearDown(container.dispose);
          final work = kind == ModelDownloadKind.speech
              ? speech.download(speechModel)
              : ocr.download(ocrModel).then<void>((_) {});
          await (phase == 'resolver'
              ? resolver.entered.future
              : activating.future);
          final coordinator = container.read(
            modelDownloadCoordinatorProvider.notifier,
          );
          var wiped = false;
          final wipe =
              DataWipe(
                db: db,
                keys: _Keys(),
                supportDir: () async => root,
                tempDir: () async => Directory('${root.path}/temp'),
                beforeWipe: coordinator.retireDownloads,
              ).run().then((failures) {
                expect(failures, 0);
                wiped = true;
              });
          await Future<void>.delayed(Duration.zero);
          expect(
            wiped,
            isFalse,
            reason: 'cancellation must join filesystem work',
          );
          if (phase == 'resolver') {
            resolver.release.complete();
          } else {
            releaseActivation.complete();
          }
          await wipe;
          await work;
          final requests = mirror.requests;
          await speech.download(speechModel);
          expect(await ocr.download(ocrModel), OcrDownloadOutcome.cancelled);
          await coordinator.download(
            kind: kind,
            modelId: 'never-start',
            displayName: 'Fixture',
          );
          await speech.reconcileFromDisk();
          expect(await ocr.catalog(), isEmpty);
          expect((await ocr.inspect(ocrModel)).isInstalled, isFalse);
          expect(await ocr.resolve(), isNull);
          expect(mirror.requests, requests);
          expect(await ProviderRepo(db).allDownloads(), isEmpty);
          expect(await ProviderRepo(db).allModels(), isEmpty);
          for (final dir in ['ocr_models', 'speech_models']) {
            expect(await Directory('${root.path}/$dir').exists(), isFalse);
          }
        },
      );
    }
  }
}
