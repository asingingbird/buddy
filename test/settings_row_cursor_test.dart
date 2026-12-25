// On a computer the Settings rows built for the 72 px floor (FilledMinRow,
// FilledMinCheckRow) show the hand under the mouse, as a ListTile with a
// tap does, and the arrow where the row takes no tap; an MCP server's ⋮
// keeps its own (owner, 2026-11-28, REG-315.1 A). Every check runs on
// Linux, macOS and Windows: the main list's and About's rows (the arrow
// over Version, and over Check for updates while it checks), MCP servers'
// rows and ⋮, Back up's What to include rows, and the model and font rows
// of Voice & speech and General. Whether the OS draws the cursor asked for
// is the device's to show (device-checks.md, REG-315.1).
import 'dart:async';

import 'package:buddy/core/support_config.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/features/settings/update_check_controller.dart';
import 'package:buddy/services/update/update_checker.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/layer_spacing_app.dart';

/// The mouse cursor over [finder]'s centre.
Future<MouseCursor?> _cursorOver(WidgetTester tester, Finder finder) async {
  // A mouse is device 1, whatever its pointer.
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: tester.getCenter(finder));
  await tester.pump();
  final cursor = RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(
    1,
  );
  await mouse.removePointer();
  await tester.pump();
  return cursor;
}

void main() {
  setUpAll(setUpLayerApp);
  tearDown(SupportConfig.debugReset);

  /// Pumps [screens] in turn in a 1280 px window, one database for all.
  Future<void> pumpScreens(
    WidgetTester tester,
    List<(Widget, Future<void> Function())> screens,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    tester.view.physicalSize = const Size(1280, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (screen, check) in screens) {
      await tester.pumpWidget(l10nProviderHost(c, screen));
      await tester.pumpAndSettle();
      await check();
    }
  }

  for (final platform in const [
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    testWidgets('${platform.name}: Settings\' list and About show the hand '
        'over a row that opens something, the arrow over Version', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      SupportConfig.debugRunAs(
        SupportConfig(
          channel: DistChannel.apk,
          helpCenter: PolicyUrl.tryParse('https://example.test/help'),
          privacyPolicy: PolicyUrl.tryParse('https://example.test/privacy'),
          email: SupportEmail.tryParse('support@example.test'),
        ),
      );
      try {
        await pumpScreens(tester, [
          (
            const SettingsScreen(),
            () async {
              for (final row in ['General', 'Backup & restore', 'About']) {
                expect(
                  await _cursorOver(tester, find.text(row)),
                  SystemMouseCursors.click,
                  reason: 'Settings › $row',
                );
              }
            },
          ),
          (
            const AboutSettingsScreen(),
            () async {
              for (final row in [
                'Check for updates',
                'Open-source licenses',
                'Help & user guide',
                'Privacy policy',
                'Delete all data',
              ]) {
                expect(
                  await _cursorOver(tester, find.text(row)),
                  SystemMouseCursors.click,
                  reason: 'About › $row',
                );
              }
              // A row that takes no tap keeps the arrow.
              expect(
                await _cursorOver(tester, find.text('Version')),
                SystemMouseCursors.basic,
              );
            },
          ),
        ]);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  for (final platform in const [
    TargetPlatform.linux,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    final desktop = LayerWindow(
      '1280x800',
      const Size(1280, 800),
      platform,
      0,
      0,
    );

    testWidgets("${platform.name}: MCP servers' rows show the hand, their ⋮ "
        'its own cursor', (tester) async {
      final app = await pumpLayerApp(tester, desktop, '/settings/mcp');
      final row = find.ancestor(
        of: find.text('Context7'),
        matching: find.byType(McpServerTile),
      );
      expect(
        await _cursorOver(tester, find.text('Context7')),
        SystemMouseCursors.click,
      );
      // An icon button's own: the arrow on a computer.
      expect(
        await _cursorOver(
          tester,
          find.descendant(of: row, matching: find.byType(IconButton)),
        ),
        SystemMouseCursors.basic,
      );
      await closeLayerApp(tester, app);
    });

    testWidgets("${platform.name}: Back up's What to include rows show the "
        'hand', (tester) async {
      final app = await pumpLayerApp(
        tester,
        desktop,
        '/settings/backup/export',
      );
      for (final row in ['App settings', 'Providers & models']) {
        await tester.ensureVisible(find.text(row));
        await tester.pump();
        expect(
          await _cursorOver(tester, find.text(row)),
          SystemMouseCursors.click,
          reason: row,
        );
      }
      await closeLayerApp(tester, app);
    });

    // The rows of Voice & speech and General that open a picker are
    // FilledMinRows too (SET-54.2 A).
    testWidgets("${platform.name}: Voice & speech's and General's rows show "
        'the hand', (tester) async {
      final app = await pumpLayerApp(tester, desktop, '/settings/voice');
      // The row's own words, not the same words in a note.
      Finder inRow(Finder words) =>
          find.descendant(of: find.byType(FilledMinRow), matching: words);
      for (final row in [
        'Dictation model',
        'Live STT model',
        'Read-aloud model',
      ]) {
        final words = inRow(find.text(row));
        await tester.ensureVisible(words);
        await tester.pump();
        expect(
          await _cursorOver(tester, words),
          SystemMouseCursors.click,
          reason: 'Voice & speech › $row',
        );
      }
      await app.go(tester, '/settings/general');
      for (final (name, row) in [
        (
          'Title model',
          inRow(
            find.text(
              'A small, inexpensive model works best. If not set, sessions '
              'use their own model; Draw needs a Title model.',
            ),
          ),
        ),
        ('Font', inRow(find.byKey(const ValueKey('font-setting')))),
      ]) {
        await tester.ensureVisible(row);
        await tester.pump();
        expect(
          await _cursorOver(tester, row),
          SystemMouseCursors.click,
          reason: 'General › $name',
        );
      }
      await closeLayerApp(tester, app);
    });

    // While it asks, the row takes no tap (its Stop stands in the end
    // slot), so it shows the arrow, as Version does.
    testWidgets('${platform.name}: Check for updates shows the arrow while '
        'it checks', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      SupportConfig.debugRunAs(
        SupportConfig(
          channel: DistChannel.dmg,
          privacyPolicy: PolicyUrl.tryParse('https://example.test/privacy'),
          email: SupportEmail.tryParse('support@example.test'),
        ),
      );
      final answer = Completer<UpdateCheckResult>();
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          updateCheckerProvider.overrideWithValue(_HeldChecker(answer.future)),
        ],
      );
      tester.view.physicalSize = const Size(1280, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      try {
        await tester.pumpWidget(
          l10nProviderHost(c, const AboutSettingsScreen()),
        );
        await tester.pumpAndSettle();
        final row = find.text('Check for updates');
        expect(
          await _cursorOver(tester, row),
          SystemMouseCursors.click,
          reason: 'before the check',
        );
        await tester.tap(row);
        await tester.pump();
        expect(c.read(updateCheckProvider).checking, isTrue);
        expect(
          await _cursorOver(tester, row),
          SystemMouseCursors.basic,
          reason: 'while it checks',
        );
        answer.complete(const UpToDate());
        await tester.pumpAndSettle();
        expect(
          await _cursorOver(tester, row),
          SystemMouseCursors.click,
          reason: 'after the check',
        );
      } finally {
        await tester.pumpWidget(const SizedBox());
        c.dispose();
        await tester.runAsync(db.close);
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}

/// Holds Check for updates' answer until the test gives it.
class _HeldChecker extends UpdateChecker {
  _HeldChecker(this.answer);

  final Future<UpdateCheckResult> answer;

  @override
  Future<UpdateCheckResult> check(DistChannel channel, {CancelToken? cancel}) =>
      answer;
}
