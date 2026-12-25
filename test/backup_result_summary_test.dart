import 'package:buddy/core/remote_endpoint.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  for (final width in [360.0, 1280.0]) {
    testWidgets('restart and summary keep readable widths ($width)', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nHost(
          BackupFlowScaffold(
            title: 'Backup',
            child: BackupRestoreResultView(
              result: const ImportResult(providers: 1, models: 0, tags: 0),
              onRestart: () {},
            ),
          ),
        ),
      );
      final panel = tester.getRect(find.byType(BackupDoneView));
      final button = tester.getRect(find.byType(FilledButton));
      expect(button.center.dx, closeTo(panel.center.dx, .01));
      if (width < 420) {
        expect(
          button.width,
          closeTo(
            tester.getSize(find.byType(BackupSummaryRow)).width + 34,
            .01,
          ),
        );
      } else {
        expect(button.width, lessThan(panel.width));
        expect(button.width, greaterThanOrEqualTo(160));
        expect(
          tester.getSize(find.byType(BackupSummaryRow)).width,
          lessThanOrEqualTo(560),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final count in [0, 1, 2]) {
      testWidgets(
        'structured receipt preserves count units and omits zero restored sections (${locale.languageCode}, $count)',
        (tester) async {
          await tester.pumpWidget(
            l10nHost(
              BackupFlowScaffold(
                title: 'Backup',
                child: BackupRestoreResultView(
                  result: ImportResult(
                    providers: count,
                    models: 0,
                    tags: 0,
                    drawings: count,
                    callSessions: count,
                    secrets: count,
                    sessionsSkipped: count,
                  ),
                  onRestart: () {},
                ),
              ),
              locale: locale,
            ),
          );
          final l10n = AppLocalizations.of(
            tester.element(find.byType(BackupRestoreResultView)),
          );
          final rows = tester.widgetList<BackupSummaryRow>(
            find.byType(BackupSummaryRow),
          );
          final values = {for (final row in rows) row.label: row.value};
          expect(
            values,
            count == 0
                ? <String, String>{}
                : {
                    l10n.backupProviders: l10n.backupRestoredProviders(count),
                    l10n.backupDrawHistory: l10n.backupRestoredDrawings(count),
                    l10n.backupCallHistory: l10n.backupRestoredCalls(count),
                    l10n.backupSecrets: l10n.backupRestoredKeys(count),
                  },
          );
          // The duplicates line, like every count here, only when there
          // are some (found 2026-12-01 by the page writer: it always said
          // "0 duplicate conversations skipped").
          expect(
            find.text(l10n.backupSkipped(count)),
            count == 0 ? findsNothing : findsOneWidget,
          );
          expect(find.text(l10n.backupReloadDesc), findsOneWidget);
          if (count > 0) {
            expect(
              values[l10n.backupDrawHistory],
              contains(
                locale.languageCode == 'zh'
                    ? '张图片'
                    : count == 1
                    ? 'image'
                    : 'images',
              ),
            );
            expect(
              values[l10n.backupCallHistory],
              contains(locale.languageCode == 'zh' ? '次通话' : 'call session'),
            );
          }
        },
      );
    }
  }

  testWidgets('a restore with nothing to report shows no summary', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        BackupFlowScaffold(
          title: 'Backup',
          child: BackupRestoreResultView(
            result: const ImportResult(providers: 0, models: 0, tags: 0),
            onRestart: () {},
          ),
        ),
      ),
    );
    expect(find.byType(BackupSummaryRow), findsNothing);
    expect(find.textContaining('duplicate'), findsNothing);
    // No empty summary either, so no gap is left for one.
    expect(
      tester.widget<BackupDoneView>(find.byType(BackupDoneView)).summary,
      isNull,
    );
  });

  testWidgets(
    'receipt groups configuration counts and identifies deliberately skipped keys',
    (tester) async {
      await tester.pumpWidget(
        l10nHost(
          BackupFlowScaffold(
            title: 'Backup',
            child: BackupRestoreResultView(
              settingsRestored: true,
              hadKeys: true,
              result: const ImportResult(
                providers: 1,
                models: 7,
                tags: 2,
                agents: 1,
                skills: 3,
                savedWords: 1,
                sessionsNew: 1,
                sessionsUpdated: 1,
                sessionsForked: 1,
                sessionsSkipped: 4,
                drawings: 2,
                callSessions: 1,
              ),
              onRestart: () {},
            ),
          ),
        ),
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupRestoreResultView)),
      );
      final values = {
        for (final row in tester.widgetList<BackupSummaryRow>(
          find.byType(BackupSummaryRow),
        ))
          row.label: row.value,
      };
      expect(
        values[l10n.backupAppSettings],
        '${l10n.backupResultRestored}\n${l10n.backupRestoredAgents(1)}\n${l10n.backupRestoredSkills(3)}\n${l10n.backupRestoredWords(1)}',
      );
      expect(
        values[l10n.backupProviders],
        '${l10n.backupRestoredProviders(1)}\n${l10n.backupRestoredModels(7)}\n${l10n.backupRestoredTags(2)}',
      );
      expect(values[l10n.backupChatHistory], l10n.backupRestoredChats(3));
      expect(values[l10n.backupSecrets], l10n.backupResultKeysSkipped);
      expect(find.text(l10n.backupSkipped(4)), findsOneWidget);
    },
  );

  // DATA-66 A (owner, 2026-11-30): a search engine's Endpoint override the
  // backup had on, with a text the HTTPS rule refuses, comes back switched
  // off, and the result says so under the summary, in the field's name.
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('the result names each Endpoint override it turned off '
        '(${locale.languageCode})', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          BackupFlowScaffold(
            title: 'Backup',
            child: BackupRestoreResultView(
              settingsRestored: true,
              result: const ImportResult(
                providers: 1,
                models: 0,
                tags: 0,
                sessionsSkipped: 2,
                searchOverridesOff: [
                  (
                    engine: 'exa',
                    reason: EndpointSecurityReason.insecureTransport,
                  ),
                  (
                    engine: 'tavily',
                    reason: EndpointSecurityReason.embeddedCredentials,
                  ),
                ],
              ),
              onRestart: () {},
            ),
          ),
          locale: locale,
        ),
      );
      final en = locale.languageCode == 'en';
      expect(
        find.text(
          en
              ? "Exa's Endpoint override was turned off: it needs HTTPS."
              : 'Exa 的“自定义接口地址”已关闭：它需要 HTTPS。',
        ),
        findsOneWidget,
      );
      expect(
        find.text(
          en
              ? "Tavily's Endpoint override was turned off: it has a "
                    'username or password in it.'
              : 'Tavily 的“自定义接口地址”已关闭：其中含有用户名或密码。',
        ),
        findsOneWidget,
      );
      // Under the summary card, above the skipped-duplicates line.
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupRestoreResultView)),
      );
      final line = tester.getRect(
        find.text(l10n.backupResultOverrideOffHttps('Exa')),
      );
      expect(
        line.top,
        greaterThan(tester.getRect(find.byType(BackupSummaryRow).last).bottom),
      );
      expect(
        line.bottom,
        lessThan(tester.getRect(find.text(l10n.backupSkipped(2))).top),
      );
    });
  }

  // DATA-68 line 7 (owner, 2026-11-30, DATA-68.7 A): a backup's keys are
  // entered in four places, not one; the row names them all, as the "saved
  // key couldn't be read" notice does. Line 9 (found 2026-12-01): Weather's
  // WAQI token travels with the keys too, so the row names it as Back up's
  // API keys row does (WEATHER-TOKEN.2 A), and where to enter it, as the
  // key-store notices do (WEATHER-TOKEN.1 A).
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('skipped keys name the places to enter them again, the WAQI '
        'token among them '
        '(${locale.languageCode})', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          BackupFlowScaffold(
            title: 'Backup',
            child: BackupRestoreResultView(
              hadKeys: true,
              result: const ImportResult(providers: 1, models: 0, tags: 0),
              onRestart: () {},
            ),
          ),
          locale: locale,
        ),
      );
      final l10n = AppLocalizations.of(
        tester.element(find.byType(BackupRestoreResultView)),
      );
      final row = tester
          .widgetList<BackupSummaryRow>(find.byType(BackupSummaryRow))
          .singleWhere((row) => row.label == l10n.backupSecrets);
      // As it reads: the Chinese line's word joiners, the zero-width spaces
      // between its places and its no-break spaces only keep each place
      // whole (found 2026-12-01).
      expect(
        row.value
            .replaceAll(RegExp('[\u2060\u200b]'), '')
            .replaceAll('\u00a0', ' '),
        locale.languageCode == 'en'
            ? 'Skipped — enter them again in Providers & models, Web access, '
                  'MCP servers and Network, and the WAQI token in Weather\'s '
                  'Air quality card'
            : '已跳过，可在“服务商与模型”“联网访问”“MCP 服务器”和“网络”中重新填写，'
                  '并在“天气”的“空气质量”卡片中重新填写 WAQI 令牌',
      );
    });
  }
}
