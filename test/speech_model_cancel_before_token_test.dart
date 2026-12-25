import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// A download owns its cancel token before asynchronous preparation begins.
/// A tap during database preparation cancels this attempt, while an idle Stop
/// cannot leave a flag that cancels a future attempt.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// Records each mirror lookup and refuses it, so nothing is ever fetched: an
/// attempt that runs reaches it, one cancelled before its transfer never does.
class _RefusingResolver extends MirrorResolver {
  int lookups = 0;
  @override
  Future<ResolvedDownload> resolveSingle({required String catalogId}) async {
    lookups++;
    throw StateError('no mirror in a test');
  }
}

/// A connection that refuses every request: the tests never reach a network.
class _NoWire implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async => throw StateError('no network in a test');
  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late AppDatabase db;
  late ProviderRepo repo;

  final model = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;

  setUp(() {
    support = Directory.systemTemp.createTempSync('speech-cancel-race');
    PathProviderPlatform.instance = _FakePathProvider(support.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
  });
  tearDown(() async {
    await db.close();
    if (support.existsSync()) support.deleteSync(recursive: true);
  });

  SpeechModelManager manager([_RefusingResolver? resolver]) =>
      SpeechModelManager(
        repo,
        resolver: resolver ?? _RefusingResolver(),
        dio: Dio()..httpClientAdapter = _NoWire(),
      );

  test(
    'a cancel during download preparation aborts the transfer and purges the row',
    () async {
      final mgr = manager();

      // Cancellation lands while the initial database preparation is awaiting.
      final future = mgr.download(model);
      mgr.cancel(model.id);
      await future;

      expect(
        await repo.downloadFor(model.id),
        isNull,
        reason:
            'a cancel requested during preparation must still purge '
            'the row — a stale download must not be left running or the row '
            'left as "downloading" forever',
      );
      expect(
        mgr.isDownloading(model.id),
        isFalse,
        reason: 'nothing should still be tracked as in flight',
      );
      final dir = Directory('${support.path}/${mgr.expectedSubpath(model)}');
      expect(
        dir.existsSync(),
        isFalse,
        reason: 'a cancelled-before-start download must install nothing',
      );
    },
  );

  test('a cancel during MULTI-FILE preparation purges the row', () async {
    final multiFile = SpeechModelCatalog.byId('sherpa-qwen3-asr-1.7b')!;
    expect(multiFile.isMultiFile, isTrue, reason: 'test sanity');
    final mgr = manager();

    final future = mgr.download(multiFile);
    mgr.cancel(multiFile.id);
    await future;

    expect(await repo.downloadFor(multiFile.id), isNull);
    expect(mgr.isDownloading(multiFile.id), isFalse);
  });

  test(
    'preparation cancellation does not leak past the attempt it aborted',
    () async {
      final mgr = manager();

      final first = mgr.download(model);
      mgr.cancel(model.id);
      await first;
      expect(await repo.downloadFor(model.id), isNull);

      // Aborting preparation must release the active token and cancellation flag.
      expect(
        mgr.isDownloading(model.id),
        isFalse,
        reason: 'the aborted attempt must not leave stray bookkeeping behind',
      );
    },
  );

  // PLAT-44 line 14: this case cancelled the next attempt itself, so a
  // poisoned attempt and a clean one ended alike. Now the attempt after an
  // idle Stop runs on its own, and must reach the mirror lookup.
  test(
    'idle Stop cannot poison the next attempt; preparation is owned immediately',
    () async {
      final resolver = _RefusingResolver();
      final mgr = manager(resolver);
      mgr.cancel(model.id);
      expect(mgr.isDownloading(model.id), isFalse);
      final attempt = mgr.download(model);
      expect(mgr.isDownloading(model.id), isTrue);
      await attempt.catchError((_) {});
      expect(
        resolver.lookups,
        1,
        reason: 'an attempt the idle Stop poisoned stops before its lookup',
      );
      expect(mgr.isDownloading(model.id), isFalse);
    },
  );
}
