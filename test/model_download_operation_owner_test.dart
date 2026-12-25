import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Attempt {
  _Attempt(this.onProgress);
  final void Function(DownloadProgress)? onProgress;
  final result = Completer<void>();
  bool cancelled = false;
}

class _LateManager extends SpeechModelManager {
  _LateManager(super.repo);
  final attempts = <String, List<_Attempt>>{};

  @override
  Future<void> download(
    SpeechModel model, {
    void Function(DownloadProgress)? onProgress,
    void Function()? beforeTransfer,
  }) {
    final attempt = _Attempt(onProgress);
    (attempts[model.id] ??= []).add(attempt);
    return attempt.result.future;
  }

  @override
  void cancel(String modelId) => attempts[modelId]?.last.cancelled = true;
}

Future<
  ({ProviderContainer container, _LateManager manager, void Function() dispose})
>
_setup() async {
  final db = AppDatabase(NativeDatabase.memory());
  final manager = _LateManager(ProviderRepo(db));
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      speechModelManagerProvider.overrideWithValue(manager),
      speechCatalogProvider.overrideWith((ref) async => const []),
    ],
  );
  var disposed = false;
  void dispose() {
    if (disposed) return;
    disposed = true;
    container.dispose();
  }

  addTearDown(() async {
    dispose();
    await db.close();
  });
  return (container: container, manager: manager, dispose: dispose);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('model download continues after initiating screen disposal', (
    tester,
  ) async {
    final setup = await _setup();
    final model = SpeechModelCatalog.all.first;
    Future<void>? work;
    await tester.pumpWidget(
      l10nProviderHost(
        setup.container,
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => work = ref
                .read(modelDownloadCoordinatorProvider.notifier)
                .download(
                  kind: ModelDownloadKind.speech,
                  modelId: model.id,
                  displayName: model.displayName,
                ),
            child: const Text('Download'),
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.tap(find.text('Download'));
    await tester.pump();
    final attempt = setup.manager.attempts[model.id]!.single;
    await tester.pumpWidget(
      l10nProviderHost(setup.container, const SizedBox.shrink()),
    );
    expect(attempt.cancelled, isFalse);
    expect(
      setup.container.read(modelDownloadCoordinatorProvider),
      contains(model.id),
    );
    attempt.result.complete();
    await tester.pump();
    await work;
    expect(setup.container.read(modelDownloadCoordinatorProvider), isEmpty);
    expect(setup.container.read(notificationServiceProvider), isEmpty);
  });

  test(
    'independent models remain concurrent and Stop rejects late progress/error',
    () async {
      final setup = await _setup();
      final coordinator = setup.container.read(
        modelDownloadCoordinatorProvider.notifier,
      );
      final models = SpeechModelCatalog.all.take(2).toList();
      final first = coordinator.download(
        kind: ModelDownloadKind.speech,
        modelId: models.first.id,
        displayName: models.first.displayName,
      );
      final other = coordinator.download(
        kind: ModelDownloadKind.speech,
        modelId: models.last.id,
        displayName: models.last.displayName,
      );
      final old = setup.manager.attempts[models.first.id]!.single;
      final remaining = setup.manager.attempts[models.last.id]!.single;
      old.onProgress!(
        const DownloadProgress(phase: DownloadPhase.downloading, fraction: 0.1),
      );
      coordinator.cancel(ModelDownloadKind.speech, models.first.id);
      expect(old.cancelled, isTrue);
      expect(remaining.cancelled, isFalse);
      old.onProgress!(
        const DownloadProgress(phase: DownloadPhase.downloading, fraction: 0.9),
      );
      expect(coordinator.progressFor(models.first.id)!.fraction, 0.1);
      old.result.completeError(StateError('late cancelled failure'));
      await first;
      expect(setup.container.read(notificationServiceProvider), isEmpty);
      expect(coordinator.isDownloading(models.last.id), isTrue);
      remaining.result.complete();
      await other;

      final replacement = coordinator.download(
        kind: ModelDownloadKind.speech,
        modelId: models.first.id,
        displayName: models.first.displayName,
      );
      final current = setup.manager.attempts[models.first.id]!.last;
      current.onProgress!(
        const DownloadProgress(phase: DownloadPhase.downloading, fraction: 0.3),
      );
      old.onProgress!(
        const DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.99,
        ),
      );
      expect(coordinator.progressFor(models.first.id)!.fraction, 0.3);
      current.result.complete();
      await replacement;
    },
  );

  test(
    'coordinator disposal cancels transport and contains late manager failure',
    () async {
      final setup = await _setup();
      final coordinator = setup.container.read(
        modelDownloadCoordinatorProvider.notifier,
      );
      final model = SpeechModelCatalog.all.first;
      final work = coordinator.download(
        kind: ModelDownloadKind.speech,
        modelId: model.id,
        displayName: model.displayName,
      );
      final attempt = setup.manager.attempts[model.id]!.single;
      setup.dispose();
      expect(attempt.cancelled, isTrue);
      attempt.onProgress!(
        const DownloadProgress(phase: DownloadPhase.downloading, fraction: 0.9),
      );
      attempt.result.completeError(StateError('disposed failure'));
      await expectLater(work, completes);
    },
  );
  for (final fails in [false, true]) {
    test('disposal drops a queued resume and contains late paused '
        '${fails ? 'failure' : 'completion'}', () async {
      final setup = await _setup();
      final coordinator = setup.container.read(
        modelDownloadCoordinatorProvider.notifier,
      );
      final model = SpeechModelCatalog.all.first;
      final work = coordinator.download(
        kind: ModelDownloadKind.speech,
        modelId: model.id,
        displayName: model.displayName,
      );
      final attempt = setup.manager.attempts[model.id]!.single;
      final stop = coordinator.stopCallback(model.id)!;
      coordinator.pause(ModelDownloadKind.speech, model.id);
      final resume = coordinator.download(
        kind: ModelDownloadKind.speech,
        modelId: model.id,
        displayName: model.displayName,
      );
      setup.dispose();

      // Retained controls must not access disposed state or restart work.
      coordinator.pause(ModelDownloadKind.speech, model.id);
      stop();
      final newStart = coordinator.download(
        kind: ModelDownloadKind.speech,
        modelId: model.id,
        displayName: model.displayName,
      );
      if (fails) {
        attempt.result.completeError(StateError('disposed paused failure'));
      } else {
        attempt.result.complete();
      }
      await expectLater(Future.wait([work, resume, newStart]), completes);
      expect(setup.manager.attempts[model.id], hasLength(1));
    });
  }
}
