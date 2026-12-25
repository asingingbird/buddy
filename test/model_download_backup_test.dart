import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_injection.dart';

/// Like the real managers, a cancel (Pause) ends the transfer and keeps its
/// bytes; [finish] completes it.
class _Manager extends SpeechModelManager {
  _Manager(super.repo);
  Completer<void>? _transfer;
  int transfers = 0;

  @override
  Future<void> download(
    SpeechModel model, {
    void Function(DownloadProgress)? onProgress,
    void Function()? beforeTransfer,
  }) {
    transfers++;
    return (_transfer = Completer<void>()).future;
  }

  @override
  void cancel(String modelId) => finish();

  void finish() {
    if (_transfer case final transfer? when !transfer.isCompleted) {
      transfer.complete();
    }
  }
}

/// A model download writes model files and download rows, which no backup
/// carries: it never holds Back up or Restore, while quitting still asks
/// about a running one (owner, 2026-11-08, DATA-42.4).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Manager manager;
  late ProviderContainer container;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    manager = _Manager(ProviderRepo(db));
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
        speechModelManagerProvider.overrideWithValue(manager),
        speechCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    ActivityRegistry.instance.reset();
    await db.close();
  });

  // Resuming counts it again.
  test('a download leaves Back up free; a paused one holds nothing', () async {
    final activities = ActivityRegistry.instance;
    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );
    final model = SpeechModelCatalog.all.first;
    Future<void> download() => coordinator.download(
      kind: ModelDownloadKind.speech,
      modelId: model.id,
      displayName: model.displayName,
    );

    final first = download();
    await pumpMicrotasks();
    expect(activities.running, [Activity.modelDownload]);
    for (final kind in [Activity.backup, Activity.restore]) {
      final token = activities.beginExclusive(kind);
      expect(token, isNotNull, reason: '$kind while it downloads');
      token!.release();
    }

    coordinator.pause(ModelDownloadKind.speech, model.id);
    await first;
    expect(
      container.read(modelDownloadCoordinatorProvider)[model.id]!.isPaused,
      isTrue,
    );
    expect(activities.idle, isTrue, reason: 'quitting asks about nothing');

    final resumed = download();
    await pumpMicrotasks();
    expect(manager.transfers, 2);
    expect(activities.running, [Activity.modelDownload]);
    manager.finish();
    await resumed;
    expect(activities.idle, isTrue);
  });
}
