import 'package:buddy/domain/llm/llm_enums.dart' show ModelKind;
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart'
    show CatalogEntry;
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

/// The canonical local-model readiness contract: the states, the honest-progress
/// rule, the typed remedies, and the legacy adapters.
///
/// These are the invariants every consuming surface leans on, so they are
/// asserted on the contract itself rather than re-checked in each screen's test.
void main() {
  group('install phases map onto readiness states, exhaustively', () {
    test('each DownloadPhase becomes its own readiness — none collapse', () {
      final mapped = {
        for (final phase in DownloadPhase.values)
          phase: ModelReadinessState.installing(
            DownloadProgress(phase: phase),
          ).readiness,
      };

      expect(mapped, {
        DownloadPhase.downloading: ModelReadiness.downloading,
        DownloadPhase.verifying: ModelReadiness.verifying,
        DownloadPhase.extracting: ModelReadiness.extracting,
        DownloadPhase.installing: ModelReadiness.installing,
      });
      expect(
        mapped.values.toSet(),
        hasLength(DownloadPhase.values.length),
        reason:
            'a phase silently sharing another phase\'s readiness is how a '
            'verify/install step inherits a stale download percentage',
      );
    });

    test('every phase reports busy, and none reports ready', () {
      for (final phase in DownloadPhase.values) {
        final state = ModelReadinessState.installing(
          DownloadProgress(phase: phase),
        );
        expect(state.isBusy, isTrue, reason: 'phase ${phase.name}');
        expect(state.isReady, isFalse, reason: 'phase ${phase.name}');
      }
    });

    test('a started download with no phase yet is downloading, not 0%', () {
      const state = ModelReadinessState.preparing();

      expect(state.readiness, ModelReadiness.downloading);
      expect(state.isBusy, isTrue);
      expect(
        state.determinateFraction,
        isNull,
        reason: 'nothing is known yet, so the bar must be indeterminate',
      );
    });

    test('settled states are never busy and carry no progress', () {
      const settled = [
        ModelReadinessState.checking(),
        ModelReadinessState.missing(),
        ModelReadinessState.ready(),
        ModelReadinessState.corrupt(),
        ModelReadinessState.unsupported(),
      ];
      for (final state in settled) {
        expect(state.isBusy, isFalse, reason: '$state');
        expect(state.progress, isNull, reason: '$state');
        expect(state.determinateFraction, isNull, reason: '$state');
      }
    });
  });

  group('a percentage exists only while bytes are moving', () {
    test('downloading with a known total is determinate', () {
      final state = ModelReadinessState.installing(
        const DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.25,
          receivedBytes: 25,
          totalBytes: 100,
        ),
      );

      expect(state.determinateFraction, 0.25);
      expect(state.determinatePercent, 25);
    });

    test('verify / extract / install drop a fraction they were handed', () {
      for (final phase in [
        DownloadPhase.verifying,
        DownloadPhase.extracting,
        DownloadPhase.installing,
      ]) {
        // A manager that keeps passing the last download fraction into a later
        // phase must NOT be able to render a bar with it: a bar frozen at 100%
        // reads as a stalled transfer.
        final state = ModelReadinessState.installing(
          DownloadProgress(phase: phase, fraction: 1),
        );

        expect(state.progress?.fraction, 1, reason: 'raw claim is preserved');
        expect(
          state.determinateFraction,
          isNull,
          reason: '${phase.name} has no measurable denominator',
        );
        expect(state.determinatePercent, isNull, reason: phase.name);
      }
    });

    test('0, out-of-range and non-finite fractions are indeterminate', () {
      for (final fraction in <double?>[
        null,
        0,
        -0.5,
        1.5,
        double.nan,
        double.infinity,
      ]) {
        final state = ModelReadinessState.installing(
          DownloadProgress(
            phase: DownloadPhase.downloading,
            fraction: fraction,
          ),
        );

        expect(
          state.determinateFraction,
          isNull,
          reason:
              'fraction $fraction is indistinguishable from "stuck at the '
              'start" or is outright nonsense',
        );
      }
    });

    test('a full download never rounds to 100% while still downloading', () {
      final state = ModelReadinessState.installing(
        const DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.999,
        ),
      );

      expect(
        state.determinatePercent,
        99,
        reason:
            '"100%" on a transfer that is still running is the same lie '
            'as a frozen bar',
      );
    });

    test('DownloadProgress answers the same rule on its own', () {
      // A call site holding only the progress value must not be able to derive
      // a MORE optimistic number than the readiness contract does.
      const downloading = DownloadProgress(
        phase: DownloadPhase.downloading,
        fraction: 0.5,
      );
      const verifying = DownloadProgress(
        phase: DownloadPhase.verifying,
        fraction: 0.5,
      );

      expect(downloading.determinateFraction, 0.5);
      expect(verifying.determinateFraction, isNull);
      expect(
        verifying.determinateFraction,
        ModelReadinessState.installing(verifying).determinateFraction,
      );
    });
  });

  group('remedies are derived from the state, never guessed', () {
    test('each state maps to the action that can actually fix it', () {
      expect(const ModelReadinessState.missing().remedy, ModelRemedy.download);
      expect(
        const ModelReadinessState.corrupt().remedy,
        ModelRemedy.redownload,
        reason:
            'a damaged copy must be discarded first — a plain Download would '
            'start on top of files the app has already refused to trust',
      );
      expect(const ModelReadinessState.ready().remedy, ModelRemedy.none);
      expect(
        const ModelReadinessState.unsupported().remedy,
        ModelRemedy.explainUnsupported,
        reason: 'no download can make an unrunnable engine run',
      );
      for (final phase in DownloadPhase.values) {
        expect(
          ModelReadinessState.installing(DownloadProgress(phase: phase)).remedy,
          ModelRemedy.cancel,
          reason: 'cancel is the only thing actionable mid-install',
        );
      }
    });

    test('no unusable state is left without a remedy, except the two that '
        'genuinely have nothing to offer', () {
      for (final readiness in ModelReadiness.values) {
        final state = switch (readiness) {
          ModelReadiness.checking => const ModelReadinessState.checking(),
          ModelReadiness.missing => const ModelReadinessState.missing(),
          ModelReadiness.ready => const ModelReadinessState.ready(),
          ModelReadiness.corrupt => const ModelReadinessState.corrupt(),
          ModelReadiness.unsupported => const ModelReadinessState.unsupported(),
          ModelReadiness.downloading => const ModelReadinessState.preparing(),
          ModelReadiness.verifying => ModelReadinessState.installing(
            const DownloadProgress(phase: DownloadPhase.verifying),
          ),
          ModelReadiness.extracting => ModelReadinessState.installing(
            const DownloadProgress(phase: DownloadPhase.extracting),
          ),
          ModelReadiness.installing => ModelReadinessState.installing(
            const DownloadProgress(phase: DownloadPhase.installing),
          ),
        };

        // Ready needs no action; checking has none to offer yet — a Cancel there
        // would abort a download that doesn't exist, and a Download would
        // pre-empt the answer that is about to arrive.
        if (readiness == ModelReadiness.ready ||
            readiness == ModelReadiness.checking) {
          expect(state.remedy, ModelRemedy.none, reason: readiness.name);
        } else {
          expect(
            state.remedy,
            isNot(ModelRemedy.none),
            reason:
                '${readiness.name} is unusable, so something must be '
                'offered — even if only an explanation',
          );
        }
      }
    });

    test('checking is neither busy nor ready — it draws no progress', () {
      const state = ModelReadinessState.checking();

      expect(state.readiness, ModelReadiness.checking);
      expect(state.isReady, isFalse);
      expect(
        state.isBusy,
        isFalse,
        reason:
            'nothing is installing, so a busy-driven progress animation '
            'would depict work the user never started',
      );
      expect(state.determinateFraction, isNull);
      expect(state.remedy, ModelRemedy.none);
    });

    test('only unsupported is blocked; everything else is fixable here', () {
      expect(const ModelReadinessState.unsupported().isBlocked, isTrue);
      expect(const ModelReadinessState.missing().isBlocked, isFalse);
      expect(const ModelReadinessState.corrupt().isBlocked, isFalse);
      expect(const ModelReadinessState.ready().isBlocked, isFalse);
    });
  });

  group('the message tells the user what is happening, honestly', () {
    late AppLocalizations en;

    setUpAll(() async {
      en = await AppLocalizations.delegate.load(const Locale('en'));
    });

    String message(ModelReadinessState state) =>
        modelReadinessMessage(en, state, displayName: 'PP-OCRv6');

    test('every state produces a distinct, non-empty sentence', () {
      final sentences = [
        message(const ModelReadinessState.checking()),
        message(const ModelReadinessState.missing()),
        message(const ModelReadinessState.preparing()),
        message(
          ModelReadinessState.installing(
            const DownloadProgress(phase: DownloadPhase.verifying),
          ),
        ),
        message(
          ModelReadinessState.installing(
            const DownloadProgress(phase: DownloadPhase.extracting),
          ),
        ),
        message(
          ModelReadinessState.installing(
            const DownloadProgress(phase: DownloadPhase.installing),
          ),
        ),
        message(const ModelReadinessState.ready()),
        message(const ModelReadinessState.corrupt()),
        message(const ModelReadinessState.unsupported()),
      ];

      expect(sentences.every((s) => s.isNotEmpty), isTrue);
      expect(
        sentences.toSet(),
        hasLength(sentences.length),
        reason:
            'two states sharing a sentence makes them indistinguishable '
            'to the user, which is the whole problem being fixed',
      );
    });

    test('bytes and a percentage appear only when both are known', () {
      final sized = message(
        ModelReadinessState.installing(
          const DownloadProgress(
            phase: DownloadPhase.downloading,
            fraction: 0.3,
            receivedBytes: 30 * 1024 * 1024,
            totalBytes: 100 * 1024 * 1024,
          ),
        ),
      );
      expect(sized, contains('30 MB'));
      expect(sized, contains('100 MB'));
      expect(sized, contains('30%'));

      // Same phase, nothing measured yet: no invented numbers.
      final unsized = message(const ModelReadinessState.preparing());
      expect(unsized, isNot(contains('%')));
      expect(unsized, isNot(contains('MB')));
    });

    test('a later phase never shows a percentage', () {
      for (final phase in [
        DownloadPhase.verifying,
        DownloadPhase.extracting,
        DownloadPhase.installing,
      ]) {
        final text = message(
          ModelReadinessState.installing(
            DownloadProgress(
              phase: phase,
              fraction: 1,
              receivedBytes: 100,
              totalBytes: 100,
            ),
          ),
        );

        expect(text, isNot(contains('%')), reason: phase.name);
      }
    });

    test('damaged names the model and the repair, not a bare failure', () {
      final text = message(const ModelReadinessState.corrupt());

      expect(text, contains('PP-OCRv6'));
      expect(text.toLowerCase(), contains('damaged'));
      expect(text.toLowerCase(), contains('again'));
    });
  });

  group('legacy managers can be described without being migrated', () {
    test('an unsupported host wins over every other fact', () {
      final state = modelReadinessFromLegacyStatus(
        statusName: 'ready',
        installedOnDisk: true,
        supported: false,
      );

      expect(state.readiness, ModelReadiness.unsupported);
    });

    test('the disk check outranks a stale ready row', () {
      // The row says installed; the files are gone (deleted by hand). "Damaged"
      // is the honest read: an install completed once and no longer holds up.
      final state = modelReadinessFromLegacyStatus(
        statusName: 'ready',
        installedOnDisk: false,
      );

      expect(state.readiness, ModelReadiness.corrupt);
      expect(state.remedy, ModelRemedy.redownload);
    });

    test('installed on disk is ready whatever the row says', () {
      for (final status in ['notDownloaded', 'failed', 'downloading', null]) {
        final state = modelReadinessFromLegacyStatus(
          statusName: status,
          installedOnDisk: true,
        );

        expect(state.readiness, ModelReadiness.ready, reason: '$status');
      }
    });

    test('live progress describes the phase it is actually in', () {
      final state = modelReadinessFromLegacyStatus(
        statusName: 'downloading',
        installedOnDisk: false,
        progress: const DownloadProgress(phase: DownloadPhase.extracting),
      );

      expect(state.readiness, ModelReadiness.extracting);
      expect(state.determinateFraction, isNull);
    });

    test('a downloading row with no live progress is indeterminate', () {
      final state = modelReadinessFromLegacyStatus(
        statusName: 'downloading',
        installedOnDisk: false,
      );

      expect(state.readiness, ModelReadiness.downloading);
      expect(
        state.determinateFraction,
        isNull,
        reason:
            "the row's own byte counts are written at intervals and go "
            'stale, so they must not drive a bar',
      );
    });

    test('a failed row is damaged only when it left files behind', () {
      expect(
        modelReadinessFromLegacyStatus(
          statusName: 'failed',
          installedOnDisk: false,
          filesPresent: true,
        ).readiness,
        ModelReadiness.corrupt,
      );
      expect(
        modelReadinessFromLegacyStatus(
          statusName: 'failed',
          installedOnDisk: false,
        ).readiness,
        ModelReadiness.missing,
        reason:
            'with nothing on disk, "download" — not "discard and '
            're-download" — is the honest next step',
      );
    });

    test('an unknown or absent row status reads as missing', () {
      for (final status in [null, '', 'someFutureStatus']) {
        expect(
          modelReadinessFromLegacyStatus(
            statusName: status,
            installedOnDisk: false,
          ).readiness,
          ModelReadiness.missing,
          reason: '$status',
        );
      }
    });

    test('a speech catalog entry describes itself in the shared vocabulary', () {
      const model = SpeechModel(
        id: 'test-stt',
        kind: ModelKind.stt,
        family: 'senseVoice',
        displayName: 'Test STT',
        summary: 'test',
        sizeBytes: 100,
      );

      // Never downloaded.
      expect(
        const CatalogEntry(model: model).readiness().readiness,
        ModelReadiness.missing,
      );

      // Installed.
      expect(
        const CatalogEntry(
          model: model,
          download: ModelDownload(
            modelId: 'test-stt',
            downloadUrl: '',
            status: ModelDownloadStatus.ready,
          ),
        ).readiness().readiness,
        ModelReadiness.ready,
      );

      // Extracting, with the coordinator's live phase.
      final extracting =
          const CatalogEntry(
            model: model,
            download: ModelDownload(
              modelId: 'test-stt',
              downloadUrl: '',
              status: ModelDownloadStatus.extracting,
            ),
          ).readiness(
            inFlight: const DownloadProgress(phase: DownloadPhase.extracting),
          );
      expect(extracting.readiness, ModelReadiness.extracting);
      expect(
        extracting.determinateFraction,
        isNull,
        reason: 'extraction has no measurable fraction',
      );

      // A failed attempt that wrote bytes is damaged; one that wrote none isn't.
      expect(
        const CatalogEntry(
          model: model,
          download: ModelDownload(
            modelId: 'test-stt',
            downloadUrl: '',
            status: ModelDownloadStatus.failed,
            downloadedBytes: 42,
          ),
        ).readiness().readiness,
        ModelReadiness.corrupt,
      );
      expect(
        const CatalogEntry(
          model: model,
          download: ModelDownload(
            modelId: 'test-stt',
            downloadUrl: '',
            status: ModelDownloadStatus.failed,
          ),
        ).readiness().readiness,
        ModelReadiness.missing,
      );
    });
  });
}
