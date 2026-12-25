import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The Draw config bar's QUALITY cell, measured on the rendered screen.
///
/// The cell used to be `CapText(draft.quality.name)` — the Dart identifier, which
/// is also the `"quality"` value sent to the backend and the one persisted with
/// each drawing — so a Chinese Draw screen showed "medium" in the bar while the
/// picker one tap below it showed 中.
///
/// A resolver unit test (`rendered_display_fields_test.dart`) proves
/// `imageQualityLabel` returns Chinese; it cannot prove the SCREEN calls it. This
/// pumps the real widget tree at a real locale and reads what the cell renders,
/// which is the only assertion the original leak would have failed.
///
/// No network: the controller is overridden with a fixed state, so nothing
/// probes a model's capabilities.

/// A [DrawController] that reports one fixed state — a model whose capabilities
/// offer every quality tier, with `medium` selected.
class _FixedDrawController extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(
      modelRef: 'p/m',
      quality: ImageQuality.medium,
      aspectRatio: '1:1',
      n: 1,
    ),
    capabilities: ImageCapabilities(
      qualities: ImageQuality.values,
      aspectRatios: ['1:1', '16:9'],
      maxReferences: 4,
    ),
  );
}

void main() {
  Future<AppLocalizations> pumpDraw(
    WidgetTester tester, {
    required String locale,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_FixedDrawController.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      l10nProviderHost(container, const DrawScreen(), locale: Locale(locale)),
    );
    await tester.pump(const Duration(milliseconds: 500));
    return AppLocalizations.delegate.load(Locale(locale));
  }

  testWidgets(
    'the quality cell renders the localized tier, not the wire value',
    (tester) async {
      final zh = await pumpDraw(tester, locale: 'zh');

      // The cell is there — found by the tooltip the bar labels it with, so the
      // assertion below is about a cell that exists.
      expect(findTooltip(zh.drawQuality), findsOneWidget);
      // …and it shows the localized tier.
      expect(
        find.text(imageQualityLabel(zh, ImageQuality.medium)),
        findsWidgets,
        reason: 'the quality cell must render through imageQualityLabel',
      );
      expect(imageQualityLabel(zh, ImageQuality.medium), '中');
      // The identifier — the value the backend receives and the drawing stores —
      // appears nowhere on the Chinese screen.
      expect(
        find.text(ImageQuality.medium.name),
        findsNothing,
        reason: '"medium" is the wire value, not copy',
      );
    },
  );

  testWidgets('the English screen shows the English tier', (tester) async {
    final en = await pumpDraw(tester, locale: 'en');

    expect(findTooltip(en.drawQuality), findsOneWidget);
    expect(find.text(imageQualityLabel(en, ImageQuality.medium)), findsWidgets);
    expect(imageQualityLabel(en, ImageQuality.medium), 'Med');
  });
}
