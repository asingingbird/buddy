// TR-41 line 12: a paused OCR download with no byte fraction yet (paused
// while Preparing, before any byte) drew a moving bar in the OCR tool's and
// Translate's notice under "Download paused", while the Settings row draws a
// still one ("still while paused", SET-43).
import 'dart:async';
import 'dart:io';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/models/ocr_readiness_notice.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

final _model = OcrModelCatalog.ppOcrV6;
final _sizes = {for (final f in _model.files) f.name: f.sizeBytes};
final _en = AppLocalizationsEn();

class _Resolver extends MirrorResolver {
  Completer<void>? gate;
  final lookups = StreamController<String>.broadcast();
  @override
  Future<ResolvedDownload> resolveFile({
    required String catalogId,
    required String relPath,
  }) async {
    lookups.add(relPath);
    await gate?.future;
    return ResolvedDownload(
      urls: ['http://mirror.invalid/$relPath'],
      expectedBytes: _sizes[relPath]!,
      sha256: 'fixture-digest',
    );
  }
}

/// Serves each file whole, as a 200 with its full length of zero bytes.
class _Adapter implements HttpClientAdapter {
  final requests = <String>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri.path);
    final name = options.uri.pathSegments.last;
    final size = _sizes[name]!;
    Stream<Uint8List> body() async* {
      const chunk = 1 << 20;
      for (var left = size; left > 0; left -= chunk) {
        yield Uint8List(left < chunk ? left : chunk);
      }
    }

    return ResponseBody(body(), 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory root;
  late PathProviderPlatform previousPaths;
  late AppDatabase db;
  late ProviderRepo repo;

  setUp(() {
    OrtSupport.debugOverride(true);
    root = Directory.systemTemp.createTempSync('zz-models20-paused-');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
  });
  tearDown(() async {
    OrtSupport.debugOverride(null);
    PathProviderPlatform.instance = previousPaths;
    await db.close();
    await root.delete(recursive: true);
  });

  ProviderContainer containerFor(OcrModelManager ocr) {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrModelManagerProvider.overrideWithValue(ocr),
        // The disk half of readiness: nothing installed.
        ocrInstallReadinessProvider.overrideWith(
          (ref) => Future.value(const ModelReadinessState.missing()),
        ),
        ocrStatusProvider.overrideWith(
          (ref) => Future.value(OcrStatus.needsModel),
        ),
      ],
    );
    return c;
  }

  Future<void> expectStill(WidgetTester tester, ProviderContainer c) async {
    final entry = c.read(modelDownloadCoordinatorProvider)[_model.id];
    expect(entry?.isPaused, isTrue);

    // The OCR tool's (and Translate's) notice, as OcrScreen builds it.
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Scaffold(
          body: Consumer(
            builder: (context, ref, _) => Center(
              child: OcrReadinessNotice(
                state: ocrReadinessOrChecking(ref.watch(ocrReadinessProvider)),
                unsupportedMessage: '',
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final noticeBar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(find.text(_en.modelDownloadPaused), findsOneWidget);
    expect(
      noticeBar.value,
      0,
      reason: 'a paused download draws a still bar, as the Settings row does',
    );

    // The Settings row for the same state draws the same.
    await tester.runAsync(() => c.read(ocrCatalogProvider.future));
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const Scaffold(body: SingleChildScrollView(child: OcrModelsSection())),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(
      tester
          .widgetList<LinearProgressIndicator>(
            find.byType(LinearProgressIndicator),
          )
          .map((b) => b.value),
      everyElement(0),
    );
    await tester.pumpWidget(const SizedBox());
  }

  testWidgets('paused while Preparing, before any byte, the notice\'s bar '
      'is still', (tester) async {
    final resolver = _Resolver();
    final adapter = _Adapter();
    final ocr = OcrModelManager(
      repo,
      resolver: resolver,
      dio: Dio()..httpClientAdapter = adapter,
      digest: (_) async => 'fixture-digest',
    );
    final c = containerFor(ocr);
    addTearDown(c.dispose);
    final coordinator = c.read(modelDownloadCoordinatorProvider.notifier);
    await tester.runAsync(() async {
      // Completers made here, in real async: one made in the test body
      // completes only when the fake clock is pumped.
      resolver.gate = Completer<void>();
      final looked = resolver.lookups.stream.first;
      final attempt = coordinator.download(
        kind: ModelDownloadKind.ocr,
        modelId: _model.id,
        displayName: _model.displayName,
      );
      await looked.timeout(const Duration(seconds: 10));
      // The user taps Pause while the row still says Preparing.
      coordinator.pause(ModelDownloadKind.ocr, _model.id);
      resolver.gate!.complete();
      await attempt.timeout(const Duration(seconds: 20));
    });
    await expectStill(tester, c);
  });
}
