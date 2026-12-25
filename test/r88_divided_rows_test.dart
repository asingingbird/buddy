import 'package:buddy/core/support_config.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';

/// The owner's answer of 2026-11-20 ("both yes"): every Settings card whose
/// rows are boxes under full-width dividers highlights each row's whole box
/// (`StackedRows`), as a Settings › MCP servers page's actions card already
/// did: About's two cards, Back up's Include, and Restore's Include and
/// destination approvals. The words are written out, so a test can't pass
/// through the keys.
void main() {
  /// A mouse, for [hover].
  Future<TestGesture> mouseOf(WidgetTester tester) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    return mouse;
  }

  /// [row]'s box, in the coordinates of the Material its highlight paints
  /// on, after [mouse] hovers it.
  Future<(Rect, MaterialInkController)> hover(
    WidgetTester tester,
    TestGesture mouse,
    Finder row,
  ) async {
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await mouse.moveTo(tester.getCenter(row));
    await tester.pumpAndSettle();
    final ink = Material.of(tester.element(row));
    final origin = (ink as RenderBox).localToGlobal(Offset.zero);
    return (tester.getRect(row).shift(-origin), ink);
  }

  /// The highlight is clipped to the row's box: its corners are inside the
  /// clip, as its middle is (a rounded rect leaves them out).
  PaintPattern fillsBox(Rect rect) => paints
    ..clipPath(
      pathMatcher: isPathThat(
        includes: [
          rect.center,
          rect.topLeft + const Offset(1, 1),
          rect.topRight + const Offset(-1, 1),
          rect.bottomLeft + const Offset(1, -1),
          rect.bottomRight + const Offset(-1, -1),
        ],
      ),
    );

  Finder tileOf(String text) =>
      find.ancestor(of: find.text(text), matching: find.byType(ListTile)).first;

  void expectStacked(String text) => expect(
    find.ancestor(of: find.text(text), matching: find.byType(StackedRows)),
    findsOneWidget,
    reason: text,
  );

  group('About', () {
    tearDown(SupportConfig.debugReset);
    for (final (lang, rows) in [
      ('en', ['Privacy policy', 'Contact support', 'Open-source licenses']),
      ('zh', ['隐私政策', '联系支持', '开源许可']),
    ]) {
      testWidgets('$lang: its rows highlight their whole box', (tester) async {
        SupportConfig.debugRunAs(
          SupportConfig(
            email: SupportEmail.tryParse('support@example.com'),
            privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
          ),
        );
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(c.dispose);
        tester.view.physicalSize = const Size(900, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const AboutSettingsScreen(),
            locale: Locale(lang),
          ),
        );
        await tester.pumpAndSettle();
        final mouse = await mouseOf(tester);
        for (final text in rows) {
          expectStacked(text);
          final (rect, ink) = await hover(tester, mouse, tileOf(text));
          expect(ink, fillsBox(rect), reason: text);
        }
      });
    }
  });

  backupTestWidgets("Back up's Include rows highlight their whole box", (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await fixture.pump(tester, const BackupExportScreen());
    await backupWait(
      tester,
      () => find.text('App settings').evaluate().isNotEmpty,
    );
    for (final text in ['App settings', 'API keys']) {
      expectStacked(text);
    }
    final (rect, ink) = await hover(
      tester,
      await mouseOf(tester),
      tileOf('App settings'),
    );
    expect(ink, fillsBox(rect));
  });

  backupTestWidgets("Restore's Include and destination approvals sit in "
      'stacked rows', (tester) async {
    Provider provider(String id, String url) => Provider(
      id: id,
      name: id,
      kind: ProviderKind.openAiCompatible,
      baseUrl: url,
      keyRef: '$id.key',
    );
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await tester.runAsync(
      () => fixture.container
          .read(providerRepoProvider)
          .upsertProvider(provider('Existing', 'https://backup.example/v1')),
    );
    final file = await fixture.backup(tester, providers: true);
    await tester.runAsync(
      () => fixture.container
          .read(providerRepoProvider)
          .upsertProvider(provider('Existing', 'https://local.example/v1')),
    );
    await fixture.pump(tester, BackupRestoreScreen(filePath: file.path));
    final l10n = AppLocalizations.of(
      tester.element(find.byType(BackupRestoreScreen)),
    );
    await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
    await tester.pump();
    await backupStart(
      tester,
      find.widgetWithText(FilledButton, l10n.backupUnlock),
    );
    await backupWait(
      tester,
      () => backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
    );
    expectStacked('Providers & models');
    await backupStart(
      tester,
      find.widgetWithText(FilledButton, l10n.backupRestoreSection),
    );
    await backupWait(
      tester,
      () => backupSection(l10n.backupNeedsOk).evaluate().isNotEmpty,
    );
    expect(
      find.ancestor(
        of: find.byType(CheckboxListTile).last,
        matching: find.byType(StackedRows),
      ),
      findsOneWidget,
    );
  });
}
