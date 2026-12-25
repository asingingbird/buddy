import 'package:buddy/data/db/database.dart' hide ModelDownload;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/features/settings/widgets/local_model_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<AppLocalizations> pumpRow(
    WidgetTester tester, {
    required ModelReadinessState readiness,
    required Locale locale,
    ModelDownload? download,
  }) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrReadinessProvider.overrideWithValue(AsyncData(readiness)),
        ocrCatalogProvider.overrideWith(
          (ref) async => [
            OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6, download: download),
          ],
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const OcrModelsSection(),
        locale: locale,
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.of(tester.element(find.byType(OcrModelsSection)));
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'installed OCR row shows status and package details ($locale)',
      (tester) async {
        final l10n = await pumpRow(
          tester,
          readiness: const ModelReadinessState.ready(),
          locale: locale,
          download: const ModelDownload(
            modelId: 'pp-ocrv6-small',
            downloadUrl: 'https://example.invalid/ocr-model',
            extractSubpath: 'ocr_models/pp-ocrv6-small',
            status: ModelDownloadStatus.ready,
          ),
        );
        expect(find.byType(InstalledModelStatus), findsOneWidget);
        expect(find.text(l10n.modelStatusInstalled), findsOneWidget);
        expect(findTooltip(l10n.modelActionDelete), findsOneWidget);
        expect(findTooltip(l10n.modelActionViewDetails), findsOneWidget);
        await tester.tap(findTooltip(l10n.modelActionViewDetails));
        await tester.pumpAndSettle();
        expect(find.byType(LocalModelDetailsSheet), findsOneWidget);
        final rows = tester.widgetList<LocalModelDetailRow>(
          find.byType(LocalModelDetailRow),
        );
        final values = {for (final row in rows) row.label: row.value};
        expect(
          values[l10n.modelDetailSize],
          formatLocalModelSize(OcrModelCatalog.ppOcrV6.sizeBytes),
        );
        expect(values[l10n.modelDetailNotes], l10n.ocrModelPpOcrV6Notes);
        expect(
          values[l10n.ocrModelDetailFiles],
          OcrModelCatalog.ppOcrV6.files.map((file) => file.name).join('\n'),
        );
        expect(values[l10n.ocrModelDetailPath], 'ocr_models/pp-ocrv6-small');
        expect(
          values[l10n.ocrModelDetailSource],
          'https://example.invalid/ocr-model',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'uninstalled OCR details remain available without invented paths ($locale)',
      (tester) async {
        final l10n = await pumpRow(
          tester,
          readiness: const ModelReadinessState.missing(),
          locale: locale,
        );
        expect(find.text(l10n.modelStatusInstalled), findsNothing);
        expect(findTooltip(l10n.modelActionDownload), findsOneWidget);
        await tester.tap(findTooltip(l10n.modelActionViewDetails));
        await tester.pumpAndSettle();
        expect(find.text(l10n.ocrModelDetailFiles), findsOneWidget);
        expect(find.text(l10n.ocrModelDetailPath), findsNothing);
        expect(find.text(l10n.ocrModelDetailSource), findsNothing);
      },
    );
  }
}
