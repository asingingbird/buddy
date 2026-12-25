import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/agents/agent_bar_button.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// GPT Image 1 on a provider without a saved key: no capabilities.
class _UnresolvedDraw extends DrawController {
  @override
  DrawState build() => const DrawState(draft: DrawDraft(modelRef: 'p/gpt'));
}

/// GPT Image 1 resolved: agent, quality, size and variations.
class _GptImageDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/gpt', size: '1024x1024'),
    capabilities: ImageCapabilities(
      sizes: ['1024x1024', '1536x1024', '1024x1536', 'auto'],
      qualities: [ImageQuality.low, ImageQuality.medium, ImageQuality.high],
      maxReferences: 4,
    ),
  );
}

void main() {
  late AppDatabase db;
  final l10n = lookupAppLocalizations(const Locale('en'));

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<ProviderContainer> pump(
    WidgetTester tester,
    Size window,
    DrawController Function() draw, {
    double rail = 0,
  }) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(draw),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Row(
          children: [
            SizedBox(width: rail),
            const Expanded(child: DrawScreen()),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  group('DRAW-26.2 unresolved capabilities', () {
    for (final (name, window) in const [
      ('wide', Size(1200, 800)),
      ('narrow', Size(390, 844)),
    ]) {
      testWidgets(
        '$name options open the dropdown with Agent and Variations only',
        (tester) async {
          final container = await pump(tester, window, _UnresolvedDraw.new);
          await tester.tap(
            window.width < 600
                ? find.byType(FoldedCapabilityButton)
                : find.byType(CapabilityBar),
          );
          await tester.pumpAndSettle();
          // The usual dropdown, not the agent picker on its own.
          expect(find.text(l10n.agentChoose), findsNothing);
          expect(find.byType(AgentOptionRow), findsOneWidget);
          expect(find.byType(SegmentedButton<int>), findsOneWidget);
          expect(find.byType(SegmentedButton<ImageQuality>), findsNothing);
          expect(find.byType(SegmentedButton<String>), findsNothing);
          expect(find.byType(PanelDropdown<String>), findsNothing);
          await tester.tap(
            find.descendant(
              of: find.byType(SegmentedButton<int>),
              matching: find.text('3'),
            ),
          );
          await tester.pumpAndSettle();
          expect(container.read(drawControllerProvider).draft.n, 3);
        },
      );
    }
  });

  testWidgets('DRAW-26.4 Draw folds its options by its panel width', (
    tester,
  ) async {
    // A 601 px window with the 80 px rail leaves a 521 px panel.
    await pump(tester, const Size(601, 800), _GptImageDraw.new, rail: 80);
    expect(find.byType(CapabilityBar), findsNothing);
    await tester.tap(find.byType(FoldedCapabilityButton));
    await tester.pumpAndSettle();
    // Its dropdown holds every option.
    expect(find.byType(AgentOptionRow), findsOneWidget);
    expect(find.byType(SegmentedButton<ImageQuality>), findsOneWidget);
    expect(find.byType(PanelDropdown<String>), findsOneWidget);
    expect(find.byType(SegmentedButton<int>), findsOneWidget);

    // The same window with Draw filling it keeps the bar.
    await pump(tester, const Size(601, 800), _GptImageDraw.new);
    expect(find.byType(CapabilityBar), findsOneWidget);
    expect(find.byType(FoldedCapabilityButton), findsNothing);
  });
}
