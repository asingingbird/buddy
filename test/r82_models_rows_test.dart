import 'dart:ui' show Tristate;

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';

class _Coordinator extends ModelDownloadCoordinator {
  _Coordinator(this.initial);
  final Map<String, ModelDownloadState> initial;
  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return initial;
  }

  @override
  void Function()? stopCallback(String modelId) =>
      initial.containsKey(modelId) ? () {} : null;
}

/// The names of the semantics nodes that report keyboard focus.
List<String> _focusedNames(WidgetTester tester) {
  final focused = <String>[];
  void visit(SemanticsNode node) {
    if (node.getSemanticsData().flagsCollection.isFocused == Tristate.isTrue) {
      focused.add(spokenName(node));
    }
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(semanticsOwner(tester).rootSemanticsNode!);
  return focused;
}

/// Tabs until the control around [inside] has keyboard focus, as a keyboard
/// user does, then reads which named node a screen reader is told about.
Future<List<String>> _tabOnto(WidgetTester tester, Finder inside) async {
  var tabs = 0;
  while (Focus.maybeOf(tester.element(inside))?.hasPrimaryFocus != true) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump(const Duration(milliseconds: 50));
    expect(++tabs, lessThan(40), reason: 'Tab reaches $inside');
  }
  return _focusedNames(tester);
}

ModelDownloadState _active(String name, {bool paused = false}) =>
    ModelDownloadState(
      displayName: name,
      isPaused: paused,
      progress: const DownloadProgress(
        phase: DownloadPhase.downloading,
        fraction: .3,
      ),
    );

void main() {
  final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
  final ocr = OcrModelCatalog.ppOcrV6;

  for (final language in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(language));
    // The partial download's Discard, as a screen reader says it: in
    // Chinese the dialog title's words without its ？ (owner, 2026-11-28,
    // XC-72.12 A).
    String discard(String name) =>
        language == 'zh' ? '放弃 $name 的部分下载' : 'Discard $name download';

    group('REG-303 line 17 $language: Tab onto a model control focuses its '
        'named node', () {
      Future<void> pump(
        WidgetTester tester, {
        ModelDownload? speechRow,
        ModelDownload? ocrRow,
        ModelReadinessState ocrDisk = const ModelReadinessState.missing(),
        Map<String, ModelDownloadState> downloads = const {},
        required Widget body,
      }) async {
        OrtSupport.debugOverride(true);
        addTearDown(() => OrtSupport.debugOverride(null));
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            unusedSpeechModelsProvider.overrideWith((ref) async => const []),
            speechCatalogProvider.overrideWith(
              (ref) async => [CatalogEntry(model: sense, download: speechRow)],
            ),
            ocrCatalogProvider.overrideWith(
              (ref) async => [OcrCatalogEntry(model: ocr, download: ocrRow)],
            ),
            ocrInstallReadinessProvider.overrideWith((ref) async => ocrDisk),
            modelDownloadCoordinatorProvider.overrideWith(
              () => _Coordinator(downloads),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            SingleChildScrollView(child: body),
            locale: Locale(language),
            scaffold: true,
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      ModelDownload row(String id, ModelDownloadStatus status) =>
          ModelDownload(modelId: id, downloadUrl: '', status: status);

      final name = sense.displayName;
      final speechCases =
          <
            String,
            (
              ModelDownload?,
              Map<String, ModelDownloadState>,
              List<(Finder, String)>,
            )
          >{
            'missing': (
              null,
              const {},
              [
                (
                  find.byIcon(AppIcons.modelDownload),
                  l10n.modelNamedDownload(name),
                ),
                (
                  find.byIcon(AppIcons.modelDetails),
                  l10n.modelNamedDetails(name),
                ),
              ],
            ),
            'installed': (
              row(sense.id, ModelDownloadStatus.ready),
              const {},
              [(find.byIcon(AppIcons.delete), l10n.modelNamedDelete(name))],
            ),
            'interrupted': (
              row(sense.id, ModelDownloadStatus.failed),
              const {},
              [
                (
                  find.text(l10n.modelActionResume),
                  l10n.modelNamedResume(name),
                ),
                (find.byIcon(AppIcons.delete), discard(name)),
              ],
            ),
            'downloading': (
              null,
              {sense.id: _active(name)},
              [
                (
                  find.byIcon(AppIcons.downloadPause),
                  l10n.modelNamedPause(name),
                ),
                (find.byType(StopGlyph), l10n.modelNamedStop(name)),
              ],
            ),
            'paused': (
              null,
              {sense.id: _active(name, paused: true)},
              [
                (
                  find.byIcon(AppIcons.downloadResume),
                  l10n.modelNamedResume(name),
                ),
                (find.byType(StopGlyph), l10n.modelNamedStop(name)),
              ],
            ),
          };
      for (final MapEntry(key: state, value: (r, downloads, controls))
          in speechCases.entries) {
        testWidgets('speech row, $state', (tester) async {
          final semantics = tester.ensureSemantics();
          await pump(
            tester,
            speechRow: r,
            downloads: downloads,
            body: const VoiceModelsSection(),
          );
          for (final (inside, label) in controls) {
            expect(await _tabOnto(tester, inside.first), [label]);
          }
          semantics.dispose();
        });
      }

      final ocrName = ocr.displayName;
      final ocrCases =
          <
            String,
            (
              ModelDownload?,
              ModelReadinessState,
              Map<String, ModelDownloadState>,
              List<(Finder, String)>,
            )
          >{
            'missing': (
              null,
              const ModelReadinessState.missing(),
              const {},
              [
                (
                  find.byIcon(AppIcons.modelDownload),
                  l10n.modelNamedDownload(ocrName),
                ),
                (
                  find.byIcon(AppIcons.modelDetails),
                  l10n.modelNamedDetails(ocrName),
                ),
              ],
            ),
            'installed': (
              row(ocr.id, ModelDownloadStatus.ready),
              const ModelReadinessState.ready(),
              const {},
              [(find.byIcon(AppIcons.delete), l10n.modelNamedDelete(ocrName))],
            ),
            'interrupted': (
              row(ocr.id, ModelDownloadStatus.failed),
              const ModelReadinessState.missing(),
              const {},
              [
                (
                  find.text(l10n.modelActionResume),
                  l10n.modelNamedResume(ocrName),
                ),
                (find.byIcon(AppIcons.delete), discard(ocrName)),
              ],
            ),
            'damaged': (
              null,
              const ModelReadinessState.corrupt(),
              const {},
              [
                (
                  find.byIcon(AppIcons.retry),
                  l10n.modelNamedRedownload(ocrName),
                ),
              ],
            ),
            'downloading': (
              null,
              const ModelReadinessState.missing(),
              {ocr.id: _active(ocrName)},
              [
                (
                  find.byIcon(AppIcons.downloadPause),
                  l10n.modelNamedPause(ocrName),
                ),
                (find.byType(StopGlyph), l10n.modelNamedStop(ocrName)),
              ],
            ),
          };
      for (final MapEntry(key: state, value: (r, disk, downloads, controls))
          in ocrCases.entries) {
        testWidgets('OCR row, $state', (tester) async {
          final semantics = tester.ensureSemantics();
          await pump(
            tester,
            ocrRow: r,
            ocrDisk: disk,
            downloads: downloads,
            body: const OcrModelsSection(),
          );
          for (final (inside, label) in controls) {
            expect(await _tabOnto(tester, inside.first), [label]);
          }
          semantics.dispose();
        });
      }
    });

    testWidgets('SET-43.1 $language: a filter of only a space shows the empty '
        "tab's own message", (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: BrowseModelsDialog.entries(
              provider: const ent.Provider(
                id: 'p',
                name: 'Gateway',
                kind: ProviderKind.openAiCompatible,
                baseUrl: 'https://example.test',
                keyRef: 'p.key',
                keyPreview: '',
              ),
              existing: const {},
              fetchEntries: (_) async => [
                BrowseModelEntry(apiName: 'aura-2', kind: ModelKind.tts),
              ],
              onAddEntry: (_) async => true,
            ),
          ),
          locale: Locale(language),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), ' ');
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.providerTabStt(0)));
      await tester.pumpAndSettle();
      expect(find.text(l10n.modelSearchNoMatches), findsNothing);
      expect(find.text(l10n.modelBrowseSttEmpty), findsOneWidget);
      // A filter that matches nothing still says so.
      await tester.enterText(find.byType(TextField), ' zebra ');
      await tester.pumpAndSettle();
      expect(find.text(l10n.modelSearchNoMatches), findsOneWidget);
    });
  }
}
