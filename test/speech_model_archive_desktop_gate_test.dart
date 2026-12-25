import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Qwen3-ASR 0.6B is offered on phones as on computers (owner, 2026-11-30,
/// QWEN3-PHONES B); the 1.7B multi-file variant stays desktop-only, for its
/// size and memory. The 0.6B was desktop-only from 31e11235, when
/// [SpeechModelManager] extracted `.tar.bz2` archives whole in memory;
/// extraction now streams (SPEECH-55, speech_archive_streaming_test.dart).
///
/// These tests pin BOTH layers of the gate: the catalog's own flag, and the
/// manager's platform filter that keeps a desktop-only model off a phone's
/// Model Manager screen and the backend resolver's installed-model search.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const archiveModelId = 'sherpa-qwen3-asr-0.6b';
  const largeModelId = 'sherpa-qwen3-asr-1.7b';

  test('the catalog marks only the 1.7B desktop-only', () {
    expect(SpeechModelCatalog.byId(archiveModelId)!.desktopOnly, isFalse);
    expect(SpeechModelCatalog.byId(largeModelId)!.desktopOnly, isTrue);
  });

  test('the On-device guide keeps "computers only" for the 1.7B alone', () {
    for (final (path, only) in [
      ('website/content/en/on-device.md', 'Desktop only'),
      ('website/content/zh/on-device.md', '仅限电脑'),
    ]) {
      final rows = File(path).readAsLinesSync();
      final small = rows.singleWhere((r) => r.contains('**Qwen3 ASR 0.6B**'));
      final large = rows.singleWhere((r) => r.contains('**Qwen3 ASR 1.7B**'));
      expect(small, isNot(contains(only)), reason: path);
      expect(large, contains(only), reason: path);
    }
  });

  group('SpeechModelManager.catalog() platform gate', () {
    late Directory support;
    late AppDatabase db;
    late SpeechModelManager mgr;

    setUp(() {
      support = Directory.systemTemp.createTempSync('speech-desktop-gate');
      PathProviderPlatform.instance = _FakePathProvider(support.path);
      db = AppDatabase(NativeDatabase.memory());
      mgr = SpeechModelManager(ProviderRepo(db));
    });

    tearDown(() async {
      await db.close();
      if (support.existsSync()) support.deleteSync(recursive: true);
    });

    for (final phone in [TargetPlatform.iOS, TargetPlatform.android]) {
      test('${phone.name} offers the 0.6B but not the 1.7B', () async {
        debugDefaultTargetPlatformOverride = phone;
        try {
          final ids = (await mgr.catalog()).map((e) => e.model.id);
          expect(ids, contains(archiveModelId));
          expect(
            ids,
            isNot(contains(largeModelId)),
            reason: 'the 1.7B needs more than 2.5 GB of memory',
          );
          expect(ids, contains('sherpa-sensevoice-int8'));
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }

    test('a desktop-class platform offers both', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final ids = (await mgr.catalog()).map((e) => e.model.id);
        expect(ids, containsAll([archiveModelId, largeModelId]));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
