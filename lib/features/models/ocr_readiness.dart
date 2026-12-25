import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/models/model_readiness.dart';
import '../../services/ocr/ocr_model_catalog.dart';
import '../../services/ocr/ocr_service.dart';
import 'model_download_coordinator.dart';

/// The ONE readiness value every on-device OCR surface renders: the disk answer
/// (missing / corrupt / unsupported / ready) with an in-flight install overlaid
/// on top.
///
/// Composition rather than a single source, because the two halves change on
/// completely different clocks:
///   - [ocrInstallReadinessProvider] is a cached disk fact — it hashes ~45 MB
///     to answer, so it must NOT re-run on every progress tick.
///   - [modelDownloadCoordinatorProvider] ticks many times a second while bytes
///     move, and is app-scoped so a download survives navigation.
///
/// Overlaying gives the in-flight install precedence, which is what makes the
/// reported state honest through the whole lifecycle: while the download runs,
/// disk still says "missing" (the files land in a staging directory and are
/// renamed into place only at the end), so a screen reading disk alone would
/// show "not downloaded" beside a running progress bar. The coordinator's phase
/// is the truth during that window; disk is the truth outside it.
///
/// Two exceptions to the overlay:
///   - [ModelReadiness.unsupported] wins over anything in flight. A host that
///     cannot load the engine cannot be fixed by a download that is somehow
///     running, and telling the user "installing…" would promise a capability
///     that will never arrive.
///   - [ModelReadiness.ready] wins too, so the moment the disk answers ready
///     the UI stops showing an install phase for a model that already works.
///
/// After an install the disk answer is refreshed, and a refreshing provider
/// keeps its previous value, the pre-download "missing", while the manager
/// checks the new files again (about a second, longer on a phone). The
/// coordinator keeps its entry, as installing with nothing to cancel, until
/// that refresh and the list's have answered, so no screen offers a download
/// for the model just installed (owner, 2026-11-30, SET-57.6 A).
///
/// Returned as a plain (non-async) value: while the disk answer is still loading
/// for the first time there is nothing honest to say about a model we haven't
/// looked at yet — [AsyncValue] keeps the distinction, and the loading case
/// renders as a neutral spinner rather than a wrong verdict.
final ocrReadinessProvider = Provider<AsyncValue<ModelReadinessState>>((ref) {
  final disk = ref.watch(ocrInstallReadinessProvider);
  final inFlight = ref
      .watch(modelDownloadCoordinatorProvider)[OcrModelCatalog.ppOcrV6.id]
      ?.readiness;

  return disk.whenData((state) {
    if (state.readiness == ModelReadiness.unsupported) return state;
    if (state.readiness == ModelReadiness.ready) return state;
    return inFlight ?? state;
  });
});

/// [ocrReadinessProvider]'s value as a state a screen can always render, without
/// special-casing loading or failure:
///
///   - Still loading → [ModelReadiness.checking], which is exactly what is
///     happening and is deliberately NOT busy and NOT actionable: a screen must
///     neither offer a download for a model that may already be installed, nor a
///     Cancel for an install nobody started.
///   - Errored → [ModelReadiness.missing]. The lookup itself failed, so nothing
///     is known and there is nothing left to wait for; the honest offer is the
///     actionable one, whereas "checking" would leave the user waiting on a
///     check that has already given up.
ModelReadinessState ocrReadinessOrChecking(
  AsyncValue<ModelReadinessState> value,
) {
  if (value.value case final state?) return state;
  if (value.hasError) return const ModelReadinessState.missing();
  return const ModelReadinessState.checking();
}
