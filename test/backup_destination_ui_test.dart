import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

Provider provider(String id, String url) => Provider(
  id: id,
  name: id,
  kind: ProviderKind.openAiCompatible,
  baseUrl: url,
  keyRef: '$id.key',
);

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final approve in [false, true]) {
      backupTestWidgets(
        'staged destination changes are inline and initially unticked (${locale.languageCode}, approve=$approve)',
        (tester) async {
          final fixture = BackupUiFixture();
          await fixture.init(tester);
          await tester.runAsync(() async {
            final repo = fixture.container.read(providerRepoProvider);
            await repo.upsertProvider(
              provider('Existing', 'https://backup.example/v1'),
            );
            await repo.upsertProvider(
              provider('New', 'https://new.example/v1'),
            );
          });
          final file = await fixture.backup(tester, providers: true);
          await tester.runAsync(() async {
            final repo = fixture.container.read(providerRepoProvider);
            await repo.upsertProvider(
              provider('Existing', 'https://local.example/v1'),
            );
            await repo.deleteProvider('New');
          });
          await fixture.pump(
            tester,
            BackupRestoreScreen(filePath: file.path),
            locale: locale,
          );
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
            () =>
                backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
          );
          await backupStart(
            tester,
            find.widgetWithText(FilledButton, l10n.backupRestoreSection),
          );
          await tester.pump();
          expect(find.byType(BackupWorkingView), findsOneWidget);
          await backupWait(
            tester,
            () => backupSection(l10n.backupNeedsOk).evaluate().isNotEmpty,
          );
          expect(find.byType(AlertDialog), findsNothing);
          expect(
            ActivityRegistry.instance.exclusive,
            Activity.restore,
            reason: 'destination consent still holds the restore token',
          );
          var incomingAllowed = false;
          unawaited(
            ActivityRegistry.instance
                .untilNone(const {
                  Activity.backup,
                  Activity.restore,
                  Activity.erase,
                })
                .then((_) => incomingAllowed = true),
          );
          await tester.pump();
          expect(incomingAllowed, isFalse);
          final boxes = tester
              .widgetList<Checkbox>(find.byType(Checkbox))
              .toList();
          expect(boxes, hasLength(2));
          expect(boxes.every((b) => b.value == false), isTrue);
          expect(find.text(l10n.backupDestinationCurrentLabel), findsOneWidget);
          expect(find.text('https://local.example/v1'), findsOneWidget);
          expect(find.text('https://backup.example/v1'), findsOneWidget);
          expect(find.text('New'), findsOneWidget);
          expect(find.text(l10n.backupDestinationNewProvider), findsOneWidget);
          expect(find.text(l10n.backupDestinationAddressLabel), findsOneWidget);
          expect(find.text('https://new.example/v1'), findsOneWidget);
          expect(find.textContaining('Current: New provider'), findsNothing);
          if (approve) {
            await backupTap(tester, find.text('Existing'));
          }
          await tester.tap(find.text(l10n.backupDestinationContinue));
          await tester.pump();
          await backupWait(
            tester,
            () => find.text(l10n.backupRestored).evaluate().isNotEmpty,
          );
          expect(incomingAllowed, isTrue);
          await tester.runAsync(() async {
            final providers = await fixture.container
                .read(providerRepoProvider)
                .allProviders();
            expect(providers.single.id, 'Existing');
            expect(
              providers.single.baseUrl,
              approve
                  ? 'https://backup.example/v1'
                  : 'https://local.example/v1',
            );
          });
        },
      );
    }
  }

  backupTestWidgets(
    'Replace uses destructive confirmation before starting work',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await fixture.backup(tester);
      await fixture.pump(tester, BackupRestoreScreen(filePath: file.path));
      await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
      await tester.pump();
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Unlock backup'),
      );
      await backupWait(
        tester,
        () => backupSection('What to restore').evaluate().isNotEmpty,
      );
      await backupTap(tester, find.text('Replace'));
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Replace & restore'),
      );
      await tester.pumpAndSettle();
      expect(find.text('Replace selected data?'), findsOneWidget);
      expect(find.byType(BackupWorkingView), findsNothing);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(backupSection('What to restore'), findsOneWidget);
    },
  );
}
