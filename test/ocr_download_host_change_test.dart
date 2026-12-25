import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/settings/model_host_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Changing the download host must not orphan a download that is already
/// running.
///
/// The manager owns the in-flight [CancelToken]s, so it is the ONLY object that
/// can stop a transfer. Rebuilding it on a host change hands every later
/// `cancel` to a fresh instance that has never heard of the download — the
/// transfer keeps running, keeps consuming metered data, and finishes by
/// installing a package the user cancelled, while the UI reverts to "Download"
/// as though it had stopped.
///
/// A host preference is read when a download STARTS (that is when a URL is
/// chosen), so honouring a new one does not require a new manager — and the
/// manager is the thing holding the state that must not be thrown away.
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() async => db.close());

  ProviderContainer containerWith() {
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    return container;
  }

  test('the OCR manager survives a host change, so cancel still reaches the '
      'running download', () async {
    final container = containerWith();
    final before = container.read(ocrModelManagerProvider);

    await container
        .read(modelHostProvider.notifier)
        .set(ModelHostPreference.modelScopeAi);

    expect(
      container.read(ocrModelManagerProvider),
      same(before),
      reason:
          'a rebuilt manager loses the in-flight cancel tokens, so the user\'s '
          'Cancel silently stops nothing while the transfer runs on',
    );
  });

  test('a host change still takes effect for the next download', () async {
    // The reason the manager was rebuilt in the first place. Keeping ONE manager
    // is only correct if it reads the current preference per download.
    final container = containerWith();
    final manager = container.read(ocrModelManagerProvider);
    // [ModelHostNotifier] restores the stored preference in a microtask; let it
    // settle so it can't land between the changes asserted below.
    await pumpEventQueue();

    expect(manager.debugPinnedHost, isNull, reason: 'auto by default');

    await container
        .read(modelHostProvider.notifier)
        .set(ModelHostPreference.modelScopeCn);

    expect(
      manager.debugPinnedHost,
      MirrorHost.modelScopeCn,
      reason: 'the chosen host must apply without restarting the app',
    );

    await container
        .read(modelHostProvider.notifier)
        .set(ModelHostPreference.auto);

    expect(manager.debugPinnedHost, isNull);
  });

  test('cancel reaches a download started before the host changed', () async {
    final container = containerWith();
    final manager = container.read(ocrModelManagerProvider);
    final model = OcrModelCatalog.ppOcrV6;

    // Stand in for "a transfer is in flight": the manager is tracking a token
    // for this model id.
    manager.debugTrackDownload(model.id);
    expect(manager.debugIsDownloading(model.id), isTrue);

    await container
        .read(modelHostProvider.notifier)
        .set(ModelHostPreference.modelScopeAi);

    // Exactly what the coordinator does on Cancel.
    container.read(ocrModelManagerProvider).cancel(model.id);

    expect(
      manager.debugIsDownloading(model.id),
      isFalse,
      reason:
          'the cancel must land on the instance that owns the transfer, not '
          'on a replacement that knows nothing about it',
    );
  });
}
