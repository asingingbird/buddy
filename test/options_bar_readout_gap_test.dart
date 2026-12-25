import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// XC-73.2 A (owner, 2026-11-30): with larger text on a computer the
/// Workshop's (and Free talk's) Reasoning effort and Temperature readouts
/// stood 4 px apart and read as one phrase, "Auto Auto" / 自动自动. Each
/// options bar cell keeps 4 px on either side, so two readouts stand at
/// least 8 px apart; at the default sizes the cells are wider than their
/// text, so nothing moves.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  late AppDatabase db;
  late ProviderContainer container;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final repo = container.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'm',
        displayName: 'Model',
        caps: ent.ModelCapabilities(
          tools: true,
          acceptsTemperature: true,
          acceptsReasoningEffort: true,
        ),
      ),
    );
    await container.read(providersControllerProvider.future);
    await container.read(agentRegistryProvider.future);
    final optionsLoaded = Completer<void>();
    final subscription = container.listen(workshopControllerProvider, (
      previous,
      next,
    ) {
      if (previous != null &&
          !identical(previous.options, next.options) &&
          !optionsLoaded.isCompleted) {
        optionsLoaded.complete();
      }
    });
    container
        .read(workshopControllerProvider.notifier)
        .start(preferredModel: 'p/m');
    await optionsLoaded.future.timeout(const Duration(seconds: 5));
    subscription.close();
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// The bar's two "Auto" readouts (Reasoning effort, then Temperature),
  /// as drawn, and the cells holding them.
  Future<({List<Rect> readouts, List<Rect> cells})> pumpBar(
    WidgetTester tester, {
    required String lang,
    required double textSize,
    required double osScale,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = osScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        // In the page, not an AppBar's title, whose text scale Flutter
        // clamps: the Workshop draws it in its own header bars.
        Scaffold(
          body: Align(
            alignment: Alignment.topCenter,
            child: WorkshopOptionsBar(
              showReasoning: false,
              onShowReasoningChanged: (_) {},
            ),
          ),
        ),
        locale: Locale(lang),
        theme: AppTheme.light(
          themeSize: textSize,
          font: const AppFont(family: 'Roboto'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final auto = lookupAppLocalizations(Locale(lang)).levelAuto;
    final bar = find.byType(CapabilityBar);
    final texts = find.descendant(of: bar, matching: find.text(auto));
    expect(texts, findsNWidgets(2));
    Rect paragraph(Element e) {
      final p = e.renderObject! as RenderParagraph;
      return MatrixUtils.transformRect(
        p.getTransformTo(null),
        Offset.zero & p.size,
      );
    }

    final readouts = [for (final e in texts.evaluate()) paragraph(e)]
      ..sort((a, b) => a.left.compareTo(b.left));
    final cells = [
      for (final e in texts.evaluate())
        tester.getRect(
          find
              .ancestor(
                of: find.byWidget(e.widget),
                matching: find.byType(Container),
              )
              .first,
        ),
    ]..sort((a, b) => a.left.compareTo(b.left));
    return (readouts: readouts, cells: cells);
  }

  for (final lang in ['en', 'zh']) {
    for (final (textSize, osScale) in [(14.0, 1.5), (14.0, 2.0), (20.0, 2.0)]) {
      testWidgets('$lang, Text size ${textSize.round()}, OS text ×$osScale: '
          'the two readouts stand at least 8 px apart', (tester) async {
        final (:readouts, cells: _) = await pumpBar(
          tester,
          lang: lang,
          textSize: textSize,
          osScale: osScale,
        );
        expect(
          readouts[1].left - readouts[0].right,
          greaterThanOrEqualTo(8 - 0.01),
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('$lang, default sizes: the cells keep their 44 px', (
      tester,
    ) async {
      final (readouts: _, :cells) = await pumpBar(
        tester,
        lang: lang,
        textSize: 14,
        osScale: 1,
      );
      for (final cell in cells) {
        expect(cell.width, 44);
      }
      expect(cells[1].left - cells[0].right, 0);
    });
  }
}
