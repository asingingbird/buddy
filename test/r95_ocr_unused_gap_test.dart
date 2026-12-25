// SET-52.7 A (owner, 2026-11-27): when the OCR models' Unused models on disk
// list can't be read, its "Could not load models. Please try again." line
// sits where the list's heading would: 16 px under the PP-OCRv6 card, 24 px
// when no card shows. It sat on the card's outline (0 px).
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/ocr/unused_ocr_models.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

const _bars = FakeViewPadding(top: 24, bottom: 24);

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  /// The app at Settings › Providers & models' OCR models, 390×844 with
  /// Android's bars, in [locale]: the OCR catalog with PP-OCRv6 when
  /// [withCard], and the unused list failing unless [listed].
  Future<void> pumpOcr(
    WidgetTester tester,
    Locale locale, {
    bool withCard = true,
    bool listed = false,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = _bars;
    tester.view.viewPadding = _bars;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(ProviderRepo(db)),
        speechCatalogProvider.overrideWith(
          (ref) => Future.value(<CatalogEntry>[]),
        ),
        unusedSpeechModelsProvider.overrideWith(
          (ref) => Future.value(<UnusedSpeechModel>[]),
        ),
        ocrCatalogProvider.overrideWith(
          (ref) => Future.value([
            if (withCard) OcrCatalogEntry(model: OcrModelCatalog.ppOcrV6),
          ]),
        ),
        ocrInstallReadinessProvider.overrideWith(
          (ref) => Future.value(const ModelReadinessState.missing()),
        ),
        unusedOcrModelsProvider.overrideWith(
          (ref) => listed
              ? Future.value([
                  UnusedOcrModel(
                    id: 'pp-ocrv6-medium',
                    directories: [Directory('/nonexistent/pp-ocrv6-medium')],
                    sizeBytes: 138 * 1024 * 1024,
                  ),
                ])
              : Future<List<UnusedOcrModel>>.error(
                  const FileSystemException('test: unreadable'),
                ),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/settings/providers?section=ocr');
    await tester.pumpAndSettle();
  }

  Future<Rect> rectShown(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    return tester.getRect(finder);
  }

  Rect cardRect(WidgetTester tester) => tester.getRect(
    find
        .ancestor(
          of: find.text('PP-OCRv6'),
          matching: find.byType(SettingsCard),
        )
        .first,
  );

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    testWidgets('the failure line stands 16 px under the PP-OCRv6 card '
        '(${locale.languageCode})', (tester) async {
      await pumpOcr(tester, locale);
      final line = await rectShown(
        tester,
        find.text(l10n.modelCatalogLoadFailed),
      );
      expect(line.top - cardRect(tester).bottom, 16);
      expect(find.widgetWithText(TextButton, l10n.actionRetry), findsOneWidget);
    });
  }

  testWidgets('with no card, the failure line stands 24 px under the '
      'section\'s heading and its gap', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await pumpOcr(tester, const Locale('en'), withCard: false);
    final line = await rectShown(
      tester,
      find.text(l10n.modelCatalogLoadFailed),
    );
    final heading = tester.getRect(
      find.byWidgetPredicate(
        (w) =>
            w is SettingsSectionLabel &&
            w.label == l10n.providerCategoryOcrModels,
      ),
    );
    // The section's own 8 px under its heading, then the list's 24.
    expect(line.top - heading.bottom, 8 + 24);
  });

  testWidgets('listed, the heading keeps its 16 px under the card', (
    tester,
  ) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await pumpOcr(tester, const Locale('en'), listed: true);
    final heading = await rectShown(
      tester,
      find.byWidgetPredicate(
        (w) =>
            w is SettingsSectionLabel &&
            w.label == l10n.speechUnusedModelsTitle,
      ),
    );
    expect(heading.top - cardRect(tester).bottom, 16);
  });
}
