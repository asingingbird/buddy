import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';

void main() {
  backupTestWidgets('fixture waits for a delayed preview before settling', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester, previewDelay: const Duration(milliseconds: 300));
    await fixture.pump(tester, const BackupExportScreen());
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.byType(TextField), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    backupTestWidgets(
      'landscape keyboard keeps focused passphrase visible (${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await fixture.pump(
          tester,
          const BackupExportScreen(),
          locale: locale,
          size: const Size(740, 360),
        );
        final field = find.byType(TextField).last;
        await tester.ensureVisible(field);
        await tester.showKeyboard(field);
        tester.view.viewInsets = const FakeViewPadding(bottom: 200);
        await tester.pump();
        await tester.ensureVisible(field);
        await tester.pump();
        final viewport = tester.getRect(find.byType(ListView).first);
        expect(viewport.height, greaterThanOrEqualTo(100));
        expect(
          tester.getRect(field).bottom,
          lessThanOrEqualTo(viewport.bottom + 1),
        );
        expect(tester.takeException(), isNull);
      },
    );

    backupTestWidgets(
      'large-text hub stacks actions before metadata starves (${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await fixture.pump(
          tester,
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(2)),
              child: const BackupSettingsScreen(),
            ),
          ),
          locale: locale,
          size: const Size(420, 740),
        );
        final metadata = find.text(
          locale.languageCode == 'en'
              ? 'No backup created on this device yet'
              : '本机尚无备份记录',
        );
        final button = find.byType(FilledButton).first;
        final card = find.byType(SettingsCard).first;
        expect(
          tester.getRect(button).width,
          closeTo(tester.getRect(card).width - 32, .01),
        );
        expect(tester.getRect(metadata).width, greaterThan(200));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'large-text receipt wraps without overflowing (${locale.languageCode})',
      (tester) async {
        tester.view.physicalSize = const Size(320, 568);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nHost(
            Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(2)),
                child: const Padding(
                  padding: EdgeInsets.all(40),
                  child: BackupFileReceipt(
                    name: 'backup-file.bbk',
                    size: '128.0 GiB',
                  ),
                ),
              ),
            ),
            locale: locale,
            scaffold: true,
          ),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final width in [360.0, 1280.0]) {
    backupTestWidgets('passphrase and file action geometry ($width)', (
      tester,
    ) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await fixture.backup(tester);
      await fixture.pump(
        tester,
        const BackupExportScreen(),
        size: Size(width, 740),
      );
      await backupWait(
        tester,
        () => find.byType(TextField).evaluate().length == 2,
      );
      final fields = find.byType(TextField);
      expect(
        tester.getSize(fields.first).height,
        closeTo(tester.getSize(fields.last).height, .01),
      );
      await tester.pumpWidget(const SizedBox());
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: file.path),
        size: Size(width, 740),
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupRestoreScreen)),
      );
      final action = find.widgetWithText(TextButton, l10n.backupChangeFile);
      final card = find.ancestor(
        of: action,
        matching: find.byType(SettingsCard),
      );
      expect(
        tester.getRect(action).right,
        closeTo(tester.getRect(card).right - 16, .01),
      );
      expect(tester.takeException(), isNull);
    });
  }
  for (final width in [360.0, 1200.0]) {
    backupTestWidgets(
      'hub actions share width and cards use the entire settings page ($width)',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await fixture.pump(
          tester,
          const BackupSettingsScreen(),
          locale: const Locale('zh'),
          size: Size(width, 740),
        );
        final cards = find.byType(SettingsCard);
        final backup = tester.getRect(find.byType(FilledButton));
        final restore = tester.getRect(find.byType(OutlinedButton));
        expect(backup.width, closeTo(restore.width, .01));
        expect(backup.right, closeTo(restore.right, .01));
        expect(tester.getRect(cards.first).width, closeTo(width - 48, .01));
        if (width < 420) {
          expect(
            backup.width,
            closeTo(tester.getRect(cards.first).width - 32, .01),
          );
        } else {
          expect(backup.width, lessThan(tester.getRect(cards.first).width / 2));
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  backupTestWidgets(
    'wide setup exposes include and passphrase, then restore selection and mode side by side',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await tester.runAsync(
        () => fixture.container
            .read(sessionRepoProvider)
            .upsertSession(
              const SessionRow(
                id: 'history',
                title: 'History',
                createdAt: 1,
                updatedAt: 1,
              ),
            ),
      );
      final file = await fixture.backup(tester, keys: true);
      await fixture.pump(
        tester,
        const BackupExportScreen(),
        size: const Size(1200, 740),
      );
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupExportScreen)),
      );
      final include = tester.getRect(backupSection(l10n.backupInclude));
      final passphrase = tester.getRect(
        backupSection(l10n.backupPassphraseLabel),
      );
      expect(passphrase.left, greaterThan(include.right));
      expect(passphrase.top, closeTo(include.top, .01));
      expect(find.byType(BackupTwoColumns), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: file.path),
        size: const Size(1200, 740),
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
      final what = tester.getRect(backupSection(l10n.backupRestoreInclude));
      final how = tester.getRect(backupSection(l10n.backupHow));
      expect(how.left, greaterThan(what.right));
      expect(how.top, closeTo(what.top, .01));
      expect(find.text(l10n.backupImportMerge), findsOneWidget);
      expect(backupSection(l10n.backupHistorySection), findsOneWidget);
      expect(l10n.backupReplaceDescription, contains('tool history'));
      expect(find.text(l10n.backupAppSettingsDesc), findsOneWidget);
      final configurationCard = find.ancestor(
        of: backupCheckbox(l10n.backupSecrets),
        matching: find.byType(SettingsCard),
      );
      expect(
        find.descendant(of: configurationCard, matching: find.byType(Divider)),
        findsNWidgets(2),
      );
      final historyCard = find.ancestor(
        of: find.text(l10n.backupChatHistory),
        matching: find.byType(SettingsCard),
      );
      expect(
        find.descendant(of: historyCard, matching: find.byType(Divider)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  backupTestWidgets(
    'Chinese unlock, review and security checkpoint work at 360 by 740',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await tester.runAsync(
        () => fixture.container
            .read(providerRepoProvider)
            .upsertProvider(
              const Provider(
                id: 'new',
                name: '新增测试服务商',
                kind: ProviderKind.openAiCompatible,
                baseUrl: 'https://example.invalid',
                keyRef: 'new.key',
              ),
            ),
      );
      final file = await fixture.backup(tester, providers: true, keys: true);
      await tester.runAsync(
        () =>
            fixture.container.read(providerRepoProvider).deleteProvider('new'),
      );
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: file.path),
        locale: const Locale('zh'),
        size: const Size(360, 740),
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupRestoreScreen)),
      );
      expect(find.text(l10n.backupChangeFile), findsOneWidget);
      expect(tester.takeException(), isNull);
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
      expect(
        tester.widget<Checkbox>(backupCheckbox(l10n.backupSecrets)).value,
        isFalse,
      );
      await tester.ensureVisible(find.text(l10n.backupImportReplace));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, l10n.backupRestoreAction),
      );
      await backupWait(
        tester,
        () => find.text(l10n.backupNeedsOkTitle).evaluate().isNotEmpty,
      );
      expect(find.text(l10n.backupConsentSummary(0, 1)), findsOneWidget);
      expect(find.text(l10n.backupSelectionTotal('0 B')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text(l10n.backupDestinationNewProvider));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(
        find.widgetWithText(OutlinedButton, l10n.backupImportCancel),
      );
      await backupWait(
        tester,
        () => backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
      );
    },
  );

  for (final error in [false, true]) {
    testWidgets(
      'Chinese full-width ${error ? 'error' : 'receipt'} and working cards fit a phone',
      (tester) async {
        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nHost(
            BackupFlowScaffold(
              title: '备份',
              child: BackupDoneView(
                title: error ? '导出失败' : '备份已保存',
                details: '',
                error: error,
                receipt: error
                    ? null
                    : const BackupFileReceipt(
                        name: 'test.bbk',
                        size: '128 MiB',
                      ),
                actions: [
                  FilledButton(onPressed: () {}, child: const Text('完成')),
                ],
              ),
            ),
            locale: const Locale('zh'),
          ),
        );
        expect(
          tester.getRect(find.byType(SettingsCard)).width,
          closeTo(312, .01),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(
          l10nHost(
            BackupFlowScaffold(
              title: '备份',
              running: true,
              child: BackupWorkingView(
                progress: const BackupProgress(
                  phase: BackupPhase.preparing,
                  fraction: .25,
                ),
                onCancel: () {},
              ),
            ),
            locale: const Locale('zh'),
          ),
        );
        expect(
          tester.getRect(find.byType(SettingsCard)).width,
          closeTo(312, .01),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }
}
