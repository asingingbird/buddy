import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show precisionErrorTolerance;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The versioned Draw attempt footer — Retry sitting opposite a ‹ N/M ›
/// pager — must not overflow at the
/// narrowest supported width (320px) under a doubled text scale, regardless of
/// how wide the pager digits or the app's own theme font setting get.
///
/// Two independent ways the row was observed to grow past 320px:
///  - a double-digit version count ("11/12" instead of "1/2"), and
///  - the user's max UI theme font size (20px, vs. the ~13px default),
/// so both are exercised here rather than relying on one lucky combination.
class _VersionedDrawController extends DrawController {
  _VersionedDrawController(this._state);
  final DrawState _state;

  @override
  DrawState build() => _state;
}

void main() {
  Future<void> pumpVersionedFooter(
    WidgetTester tester, {
    required int versionCount,
    required int selectedVersion,
    double themeFontSize = UiTextSizeNotifier.defaultSize,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final versions = <DrawAttempt>[
      for (var i = 0; i < versionCount; i++)
        DrawAttempt(
          id: 'att-1',
          request: ImageRequest(
            modelRef: 'openai/dall-e-3',
            prompt: 'A futuristic city v$i',
          ),
          candidates: [
            DrawCandidate(fileId: 'file-$i', mime: 'image/png', index: 0),
          ],
        ),
    ];
    final versionedAttempt = versions[0].copyWith(
      versions: versions,
      selectedVersion: selectedVersion,
    );

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(
          () =>
              _VersionedDrawController(DrawState(attempts: [versionedAttempt])),
        ),
      ],
    );
    addTearDown(container.dispose);

    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 640),
            textScaler: TextScaler.linear(2.0),
          ),
          child: const DrawScreen(),
        ),
        theme: l10nTheme(themeSize: themeFontSize),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 200));
    for (final icon in [
      AppIcons.download,
      AppIcons.useAsReference,
      AppIcons.navPrev,
      AppIcons.navNext,
    ]) {
      final target = find.widgetWithIcon(IconButton, icon);
      final rect = tester.getRect(target);
      // Two pictures to a row on a phone (owner, 2026-11-30, DRAW-50.3 A)
      // space each picture's Save and Use as reference evenly at fractional
      // places, so a rect read back can be a rounding hair under 48.
      expect(rect.width, greaterThanOrEqualTo(48 - precisionErrorTolerance));
      expect(rect.height, greaterThanOrEqualTo(48 - precisionErrorTolerance));
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(320));
    }
  }

  testWidgets(
    'a double-digit version count ("11/12") does not overflow the footer at 320px textScale 2.0',
    (tester) async {
      await pumpVersionedFooter(tester, versionCount: 12, selectedVersion: 10);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the max UI theme font size (20px) does not overflow a 2-version footer at 320px textScale 2.0',
    (tester) async {
      await pumpVersionedFooter(
        tester,
        versionCount: 2,
        selectedVersion: 0,
        themeFontSize: UiTextSizeNotifier.maxSize,
      );

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'max theme font size AND a double-digit version count together do not overflow the footer at 320px textScale 2.0',
    (tester) async {
      await pumpVersionedFooter(
        tester,
        versionCount: 12,
        selectedVersion: 10,
        themeFontSize: UiTextSizeNotifier.maxSize,
      );

      expect(tester.takeException(), isNull);
    },
  );
}
