import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// [SpeechModelManager.download] SWALLOWS a user cancel: the future returns normally, with nothing installed
/// and no row/file left behind. The coordinator's `_runDownload` used to read
/// "the download future returned without throwing, and the model is still in
/// `state`" as success — installing nothing, notifying "downloaded and ready",
/// and refreshing the catalog as though the cancelled model were now
/// available. It is not: cancel and "installed with nothing to show for it"
/// are indistinguishable from the return value alone.
///
/// The coordinator owns a ticket for this attempt independently of the manager.
/// Stop invalidates it immediately, so a late normal return cannot report an
/// installation and old progress cannot update a replacement attempt.
class _FakeSpeechManager extends SpeechModelManager {
  _FakeSpeechManager(super.repo);

  final downloadCalls = <String>[];
  var cancelCalls = 0;
  var deleteCalls = 0;

  @override
  Future<void> deleteFiles(String modelId) async {
    deleteCalls++;
  }

  /// Lets the test hold the transfer open, so `cancel()` can be delivered
  /// while the download is still "in flight" from the coordinator's point of
  /// view — the exact window the bug lived in.
  Completer<void>? gate;
  Object? failure;

  @override
  Future<void> download(
    SpeechModel m, {
    void Function(DownloadProgress progress)? onProgress,
    void Function()? beforeTransfer,
  }) async {
    downloadCalls.add(m.id);
    final g = gate;
    if (g != null) await g.future;
    if (failure case final error?) throw error;
    // Mirrors the real manager: a user cancel is swallowed — the future
    // completes normally with NOTHING installed.
  }

  @override
  void cancel(String modelId) {
    cancelCalls++;
    gate?.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async => db.close());

  test('cancelling a speech download does not refresh the catalog as though '
      'it had completed', () async {
    final manager = _FakeSpeechManager(ProviderRepo(db));
    manager.gate = Completer<void>();
    final model = SpeechModelCatalog.all.first;

    var catalogBuilds = 0;
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechModelManagerProvider.overrideWithValue(manager),
        speechCatalogProvider.overrideWith((ref) {
          catalogBuilds++;
          return Future.value(const []);
        }),
      ],
    );
    addTearDown(container.dispose);
    // A live listener, so `ref.invalidate` actually triggers a rebuild
    // instead of just marking a never-read provider dirty.
    container.listen(speechCatalogProvider, (_, _) {});
    await container.read(speechCatalogProvider.future);
    final buildsBeforeDownload = catalogBuilds;

    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );

    final download = coordinator.download(
      kind: ModelDownloadKind.speech,
      modelId: model.id,
      displayName: model.displayName,
    );
    await pumpEventQueue();
    expect(manager.downloadCalls, [model.id], reason: 'download is in flight');

    coordinator.cancel(ModelDownloadKind.speech, model.id);
    await download;
    await pumpEventQueue();

    expect(manager.cancelCalls, 1);
    // The bug: this used to be treated as a completed, successful install,
    // which invalidated (rebuilt) the catalog provider as though a model
    // had actually landed.
    expect(
      catalogBuilds,
      buildsBeforeDownload,
      reason:
          'a cancelled download must not refresh the catalog — nothing '
          'was installed',
    );
    expect(
      coordinator.isDownloading(model.id),
      isFalse,
      reason: 'the entry must be gone once the cancel unwinds',
    );
  });

  test('an UN-cancelled speech download still completes cleanly (the '
      'cancel-tracking fix must not break the success path)', () async {
    final manager = _FakeSpeechManager(ProviderRepo(db));
    final model = SpeechModelCatalog.all.first;

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechModelManagerProvider.overrideWithValue(manager),
      ],
    );
    addTearDown(container.dispose);
    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );

    await coordinator.download(
      kind: ModelDownloadKind.speech,
      modelId: model.id,
      displayName: model.displayName,
    );

    expect(manager.cancelCalls, 0);
    // A completed (non-cancelled) download must not be treated as
    // cancelled: no error surfaced to the notification centre, and the
    // entry is cleared exactly as a success would leave it.
    expect(container.read(notificationServiceProvider), isEmpty);
    expect(coordinator.isDownloading(model.id), isFalse);
  });

  test('an UN-cancelled speech download DOES refresh the catalog (the '
      'cancel-tracking fix must not suppress a real success)', () async {
    final manager = _FakeSpeechManager(ProviderRepo(db));
    final model = SpeechModelCatalog.all.first;

    var catalogBuilds = 0;
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechModelManagerProvider.overrideWithValue(manager),
        speechCatalogProvider.overrideWith((ref) {
          catalogBuilds++;
          return Future.value(const []);
        }),
      ],
    );
    addTearDown(container.dispose);
    container.listen(speechCatalogProvider, (_, _) {});
    await container.read(speechCatalogProvider.future);
    final buildsBeforeDownload = catalogBuilds;

    final coordinator = container.read(
      modelDownloadCoordinatorProvider.notifier,
    );

    await coordinator.download(
      kind: ModelDownloadKind.speech,
      modelId: model.id,
      displayName: model.displayName,
    );
    await pumpEventQueue();

    expect(manager.cancelCalls, 0);
    expect(
      catalogBuilds,
      greaterThan(buildsBeforeDownload),
      reason: 'a genuinely completed download must still refresh the catalog',
    );
  });
  test(
    'late Stop callback never cancels a later attempt or idle manager',
    () async {
      final manager = _FakeSpeechManager(ProviderRepo(db));
      manager.gate = Completer<void>();
      final model = SpeechModelCatalog.all.first;
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechModelManagerProvider.overrideWithValue(manager),
        ],
      );
      addTearDown(c.dispose);
      final ctl = c.read(modelDownloadCoordinatorProvider.notifier);
      final first = ctl.download(
        kind: ModelDownloadKind.speech,
        modelId: model.id,
        displayName: model.displayName,
      );
      await pumpEventQueue();
      final delayedStop = ctl.stopCallback(model.id)!;
      expect(ctl.stopCallback(model.id), same(delayedStop));
      manager.gate!.complete();
      await first;
      delayedStop();
      ctl.cancel(ModelDownloadKind.speech, model.id);
      expect(manager.cancelCalls, 0);
      await pumpEventQueue();
      expect(manager.deleteCalls, 0);
      manager.gate = Completer<void>();
      final second = ctl.download(
        kind: ModelDownloadKind.speech,
        modelId: model.id,
        displayName: model.displayName,
      );
      await pumpEventQueue();
      delayedStop();
      expect(manager.cancelCalls, 0);
      expect(ctl.isDownloading(model.id), isTrue);
      await pumpEventQueue();
      expect(manager.deleteCalls, 0);
      ctl.stopCallback(model.id)!();
      await second;
      expect(manager.cancelCalls, 1);
      expect(manager.downloadCalls, [model.id, model.id]);
    },
  );
  test('SPEECH-38.9 ENOSPC download reports storage-full recovery', () async {
    final manager = _FakeSpeechManager(ProviderRepo(db));
    manager.failure = const FileSystemException(
      'private',
      '/private',
      OSError('', 28),
    );
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechModelManagerProvider.overrideWithValue(manager),
      ],
    );
    addTearDown(c.dispose);
    final model = SpeechModelCatalog.all.first;
    await c
        .read(modelDownloadCoordinatorProvider.notifier)
        .download(
          kind: ModelDownloadKind.speech,
          modelId: model.id,
          displayName: model.displayName,
        );
    expect(
      c.read(notificationServiceProvider).single.message,
      'Failed to download SenseVoice: Not enough storage space. Free some space and try again.',
    );
  });

  for (final status in [403, 404]) {
    test(
      'download HTTP $status reports neutral status without key or chat advice',
      () async {
        final manager = _FakeSpeechManager(ProviderRepo(db));
        final request = RequestOptions(path: 'https://mirror.example/model');
        manager.failure = DioException(
          requestOptions: request,
          type: DioExceptionType.badResponse,
          response: Response(requestOptions: request, statusCode: status),
        );
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechModelManagerProvider.overrideWithValue(manager),
          ],
        );
        addTearDown(c.dispose);
        final model = SpeechModelCatalog.all.first;
        await c
            .read(modelDownloadCoordinatorProvider.notifier)
            .download(
              kind: ModelDownloadKind.speech,
              modelId: model.id,
              displayName: model.displayName,
            );
        final l10n = await AppLocalizations.delegate.load(const Locale('en'));
        expect(
          c.read(notificationServiceProvider).single.message,
          l10n.modelDownloadFailed(
            model.displayName,
            l10n.errorHttpStatus(status),
          ),
        );
      },
    );
  }

  for (final cancelledByUser in [false, true]) {
    test(
      'download cancellation emits no failure notification ($cancelledByUser)',
      () async {
        final manager = _FakeSpeechManager(ProviderRepo(db));
        manager.gate = Completer<void>();
        manager.failure = DioException(
          requestOptions: RequestOptions(path: 'https://mirror.example/model'),
          type: cancelledByUser
              ? DioExceptionType.unknown
              : DioExceptionType.cancel,
        );
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechModelManagerProvider.overrideWithValue(manager),
          ],
        );
        addTearDown(c.dispose);
        final model = SpeechModelCatalog.all.first;
        final ctl = c.read(modelDownloadCoordinatorProvider.notifier);
        final download = ctl.download(
          kind: ModelDownloadKind.speech,
          modelId: model.id,
          displayName: model.displayName,
        );
        await pumpEventQueue();
        if (cancelledByUser) {
          ctl.cancel(ModelDownloadKind.speech, model.id);
        } else {
          manager.gate!.complete();
        }
        await download;
        expect(c.read(notificationServiceProvider), isEmpty);
        expect(ctl.isDownloading(model.id), isFalse);
      },
    );
  }
}
