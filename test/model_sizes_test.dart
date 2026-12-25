import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/byte_size.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/unused_speech_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Every size is written KB, MB and GB, still counted in 1024s, from one
/// formatter for Backup, Share and the models, GB from 1 GiB on the
/// models' progress line and Unused cards too, each place keeping its
/// precision (owner, 2026-11-25, XC-70.7 A). Backup wrote KiB, MiB and GiB;
/// Qwen3 ASR 1.7B's card said 2.2 GB while its progress read "1229 MB /
/// 2293 MB" and an unused folder of its size "2293 MB".

class _Coordinator extends ModelDownloadCoordinator {
  _Coordinator(this.initial);
  final Map<String, ModelDownloadState> initial;
  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return initial;
  }

  @override
  void Function()? stopCallback(String modelId) => () {};
}

const _kib = 1024;
const _mib = 1024 * _kib;
const _gib = 1024 * _mib;

/// Qwen3 ASR 1.7B's package.
const _qwenBytes = 2404228614;

void main() {
  group('the formatter', () {
    test('Backup: one decimal from KB up', () {
      String f(int b) => formatByteSize(b, style: ByteSizeStyle.backup);
      expect(f(512), '512 B');
      expect(f(300 * _kib), '300.0 KB');
      expect(f(12582912), '12.0 MB');
      expect(f(840 * _mib), '840.0 MB');
      expect(f(_qwenBytes), '2.2 GB');
      expect(f(1024 * _gib), '1.0 TB');
      expect(backupSize(12582912), '12.0 MB');
      // Rounded before the unit is chosen: never 1024 of the unit below
      // (XC-73 line 7).
      expect(f(_kib - 1), '1023 B');
      expect(f(_mib - 1), '1.0 MB');
      expect(f(_mib - 51), '1.0 MB');
      expect(f(_mib - 52), '1023.9 KB');
      expect(f(_gib - 1), '1.0 GB');
      expect(f(1024 * _gib - 1), '1.0 TB');
    });

    test('the models: whole MB below 1 GB, one decimal from it', () {
      String f(int b) => formatByteSize(b, style: ByteSizeStyle.model);
      expect(f(163 * _mib), '163 MB');
      expect(f(840 * _mib), '840 MB');
      // Just under 1 GB reads 1.0 GB, not 1024 MB (XC-73 line 7).
      expect(f(_gib - 1), '1.0 GB');
      expect(f(1023 * _mib + _mib ~/ 2), '1.0 GB');
      expect(f(1023 * _mib + _mib ~/ 2 - 1), '1023 MB');
      expect(f(_gib), '1.0 GB');
      expect(f((1.2 * _gib).round()), '1.2 GB');
      expect(f(_qwenBytes), '2.2 GB');
    });

    // A leftover folder under 1 MB beside its red Delete read "0 MB", as
    // if empty (owner, 2026-11-30, XC-73.7 A).
    test('the models: above 0 and under 1 MB reads <1 MB, 0 reads 0 MB', () {
      String f(int b) => formatByteSize(b, style: ByteSizeStyle.model);
      expect(f(0), '0 MB');
      expect(f(1), '<1 MB');
      expect(f(200000), '<1 MB');
      expect(f(_mib ~/ 2), '<1 MB');
      expect(f(_mib - 1), '<1 MB');
      expect(f(_mib), '1 MB');
      expect(f(_mib + _mib ~/ 2), '2 MB');
    });

    test('Share: whole KB rounded up below 1 MB, one decimal from it', () {
      String f(int b) => formatByteSize(b, style: ByteSizeStyle.share);
      expect(f(1000), '1 KB');
      expect(f(300 * _kib), '300 KB');
      expect(f(12582912), '12.0 MB');
      expect(f(3 * _gib), '3.0 GB');
      // 1023.x KB rounds up to 1024 KB: it reads 1.0 MB (XC-73 line 7).
      expect(f(1023 * _kib), '1023 KB');
      expect(f(1023 * _kib + 1), '1.0 MB');
      expect(f(_mib - 1), '1.0 MB');
      expect(f(_gib - 1), '1.0 GB');
    });
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;

    test('the readiness line writes GB from 1 GiB ($lang)', () {
      final state = ModelReadinessState.installing(
        DownloadProgress(
          phase: DownloadPhase.downloading,
          fraction: 0.53,
          receivedBytes: (1.2 * _gib).round(),
          totalBytes: _qwenBytes,
        ),
      );
      expect(
        modelReadinessMessage(l10n, state, displayName: 'Qwen3 ASR 1.7B'),
        startsWith(l10n.modelDownloadProgress('1.2 GB', '2.2 GB')),
      );
    });

    group('Providers & models ($lang)', () {
      late AppDatabase db;
      setUp(() {
        db = AppDatabase(NativeDatabase.memory());
        OrtSupport.debugOverride(true);
      });
      tearDown(() async {
        OrtSupport.debugOverride(null);
        await db.close();
      });

      Future<void> mount(
        WidgetTester tester,
        Widget section,
        List<Override> overrides,
      ) async {
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: locale,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(body: SingleChildScrollView(child: section)),
            ),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      testWidgets("Qwen3 ASR 1.7B's progress reads 1.2 GB / 2.2 GB, as its "
          'card says 2.2 GB', (tester) async {
        final qwen = SpeechModelCatalog.byId('sherpa-qwen3-asr-1.7b')!;
        expect(qwen.sizeBytes, _qwenBytes);
        await mount(tester, const VoiceModelsSection(), [
          unusedSpeechModelsProvider.overrideWith((ref) async => const []),
          speechCatalogProvider.overrideWith(
            (ref) async => [CatalogEntry(model: qwen)],
          ),
          modelDownloadCoordinatorProvider.overrideWith(
            () => _Coordinator({
              qwen.id: ModelDownloadState(
                displayName: qwen.displayName,
                progress: DownloadProgress(
                  phase: DownloadPhase.downloading,
                  fraction: 0.53,
                  receivedBytes: (1.2 * _gib).round(),
                  totalBytes: qwen.sizeBytes,
                ),
              ),
            }),
          ),
        ]);
        expect(
          find.textContaining(l10n.modelStatusDownloading('1.2 GB', '2.2 GB')),
          findsOneWidget,
        );
        expect(find.textContaining('MB / '), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('an unused folder of 2.2 GiB reads 2.2 GB, one of 163 MiB '
          '163 MB', (tester) async {
        await mount(tester, const UnusedSpeechModelsSection(), [
          unusedSpeechModelsProvider.overrideWith(
            (ref) async => [
              UnusedSpeechModel(
                subpath: 'speech_models/Old big model',
                sizeBytes: _qwenBytes,
                directory: Directory('/unused-card-fixture-a'),
              ),
              UnusedSpeechModel(
                subpath: 'speech_models/Old small model',
                sizeBytes: 163 * _mib,
                directory: Directory('/unused-card-fixture-b'),
              ),
            ],
          ),
        ]);
        expect(find.textContaining('\n2.2 GB'), findsOneWidget);
        expect(find.textContaining('\n163 MB'), findsOneWidget);
        expect(find.textContaining('2293 MB'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('an unused folder of 200 KB reads <1 MB beside its Delete, '
          'not 0 MB (XC-73.7 A)', (tester) async {
        await mount(tester, const UnusedSpeechModelsSection(), [
          unusedSpeechModelsProvider.overrideWith(
            (ref) async => [
              UnusedSpeechModel(
                subpath: 'speech_models/vits-old-voice',
                sizeBytes: 200000,
                directory: Directory('/unused-card-fixture-c'),
              ),
            ],
          ),
        ]);
        expect(find.textContaining('\n<1 MB'), findsOneWidget);
        expect(find.textContaining('\n0 MB'), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    });
  }
}
