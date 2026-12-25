import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/services/models/mirror/mirror_manifest.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// The manifest's digest of an OCR package file, which the download checks
/// it against and the installed copy's check reads again.
String _manifestDigest(String relPath) =>
    kMirroredArtifacts[OcrModelCatalog.ppOcrV6.id]!.files
        .singleWhere((file) => file.relPath == relPath)
        .sha256;

class _Resolver extends MirrorResolver {
  _Resolver(this.bytes);
  final List<int> bytes;
  @override
  Future<ResolvedDownload> resolveSingle({required String catalogId}) async =>
      ResolvedDownload(
        urls: const ['http://mirror.invalid/model'],
        expectedBytes: bytes.length,
        sha256: sha256.convert(bytes).toString(),
      );
  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async => ResolvedDownload(
    urls: const ['http://mirror.invalid/model'],
    expectedBytes: OcrModelCatalog.ppOcrV6.files
        .singleWhere((f) => f.name == relPath)
        .sizeBytes,
    sha256: _manifestDigest(relPath),
  );
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.bytes);
  final List<int> bytes;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(bytes, 200);
  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in ModelDownloadKind.values) {
    test(
      'SPEECH-39.4 synchronous Pause onVerifying installs $kind and clears row',
      () async {
        final root = Directory.systemTemp.createTempSync('r81-verifying-');
        final previousPaths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(root.path);
        addTearDown(() async {
          PathProviderPlatform.instance = previousPaths;
          await root.delete(recursive: true);
        });
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final repo = ProviderRepo(db);
        final archive = Archive()
          ..addFile(ArchiveFile('model/tokens.txt', 6, 'tokens'.codeUnits))
          ..addFile(ArchiveFile('model/model.int8.onnx', 5, 'model'.codeUnits));
        final bytes = BZip2Encoder().encode(TarEncoder().encode(archive));
        final speech = SpeechModelManager(
          repo,
          resolver: _Resolver(bytes),
          dio: Dio()..httpClientAdapter = _Adapter(bytes),
        );
        var checked = 0;
        final ocr = OcrModelManager(
          repo,
          resolver: _Resolver(bytes),
          digest: (file) async {
            checked++;
            return _manifestDigest(p.basename(file.path));
          },
        );
        final modelId = kind == ModelDownloadKind.speech
            ? SpeechModelCatalog.byId('sherpa-sensevoice-int8')!.id
            : OcrModelCatalog.ppOcrV6.id;
        if (kind == ModelDownloadKind.ocr) {
          // Real files and verified-promotion path; sparse allocation avoids downloading
          // or allocating the package merely to exercise the coordinator's Pause gate.
          final partial = Directory('${root.path}/ocr_models/$modelId.partial')
            ..createSync(recursive: true);
          for (final spec in OcrModelCatalog.ppOcrV6.files) {
            final file = File(
              '${partial.path}/${spec.name}',
            ).openSync(mode: FileMode.write);
            file.truncateSync(spec.sizeBytes);
            file.closeSync();
          }
        }
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechModelManagerProvider.overrideWithValue(speech),
            ocrModelManagerProvider.overrideWithValue(ocr),
          ],
        );
        addTearDown(container.dispose);
        var paused = false;
        final listener = container.listen(modelDownloadCoordinatorProvider, (
          previous,
          next,
        ) {
          if (!paused &&
              next[modelId]?.progress?.phase == DownloadPhase.verifying) {
            paused = true;
            container
                .read(modelDownloadCoordinatorProvider.notifier)
                .pause(kind, modelId);
            expect(
              container
                  .read(modelDownloadCoordinatorProvider)[modelId]!
                  .isPaused,
              isTrue,
            );
            expect(
              container
                  .read(modelDownloadCoordinatorProvider.notifier)
                  .stopCallback(modelId),
              isNotNull,
            );
          }
        });
        addTearDown(listener.close);
        await container
            .read(modelDownloadCoordinatorProvider.notifier)
            .download(kind: kind, modelId: modelId, displayName: 'Fixture')
            .timeout(const Duration(seconds: 15));
        expect(paused, isTrue);
        expect(
          (await repo.downloadFor(modelId))?.status,
          ModelDownloadStatus.ready,
        );
        expect(container.read(modelDownloadCoordinatorProvider), isEmpty);
        if (kind == ModelDownloadKind.speech) {
          expect(await speech.installedDirFor(modelId), isNotNull);
        } else {
          // One digest per file of the package as it downloads, and one per
          // file when the installed copy is checked: the coordinator waits
          // for that check before it says ready (owner, 2026-11-30, SET-57.6
          // A). The files then agree with the manifest, as real ones do.
          expect(checked, 2 * OcrModelCatalog.ppOcrV6.files.length);
          for (final spec in OcrModelCatalog.ppOcrV6.files) {
            expect(
              File(
                '${root.path}/ocr_models/$modelId/${spec.name}',
              ).lengthSync(),
              spec.sizeBytes,
            );
          }
          expect(
            Directory('${root.path}/ocr_models/$modelId.partial').existsSync(),
            isFalse,
          );
        }
        expect(
          container
              .read(notificationServiceProvider.notifier)
              .pendingToast!
              .notice
              .message,
          contains('Fixture'),
        );
      },
    );
  }
}
