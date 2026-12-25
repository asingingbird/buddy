import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_progress.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';

class _ExitTestBinding extends AutomatedTestWidgetsFlutterBinding {
  final exitRequests = <(AppExitType, int)>[];

  @override
  Future<AppExitResponse> exitApplication(
    AppExitType type, [
    int exitCode = 0,
  ]) async {
    exitRequests.add((type, exitCode));
    return AppExitResponse.exit;
  }
}

void main() {
  final binding = _ExitTestBinding();
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'working view exposes determinate percent, status and plaintext byte work (${locale.languageCode})',
      (tester) async {
        tester.view.physicalSize = const Size(360, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nHost(
            BackupFlowScaffold(
              title: 'Backup',
              running: true,
              child: BackupWorkingView(
                contentBytes: 2048,
                progress: const BackupProgress(
                  phase: BackupPhase.exporting,
                  kind: BackupKind.chat,
                  current: 1,
                  total: 2,
                  fraction: .4,
                  completedBytes: 1024,
                  totalBytes: 2048,
                ),
                onCancel: () {},
              ),
            ),
            locale: locale,
          ),
        );
        final bar = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        expect(bar.value, .4);
        expect(bar.semanticsValue, '40%');
        expect(find.text('40%'), findsOneWidget);
        expect(find.textContaining('1.0 KB'), findsOneWidget);
        expect(find.textContaining('2.0 KB'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    backupTestWidgets(
      'unsupported incoming backup opens Restore and shows inline guidance (${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        final file = File('${fixture.root.path}/older.bbk');
        await tester.runAsync(
          () => file.writeAsBytes([0x42, 0x44, 0x59, 0x32, 0x1a]),
        );
        await fixture.pump(
          tester,
          BackupSettingsScreen(incomingFilePath: file.path),
          locale: locale,
          size: const Size(360, 740),
        );
        await backupWait(
          tester,
          () => find
              .text(
                locale.languageCode == 'en'
                    ? 'This backup format is not supported.'
                    : '不支持此备份格式。',
              )
              .evaluate()
              .isNotEmpty,
        );
        expect(find.byType(BackupRestoreScreen), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        expect(
          find.text(
            locale.languageCode == 'en' ? 'Choose another file…' : '选择其他文件…',
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final keys in [false, true]) {
    backupTestWidgets(
      'inline unlock handles wrong passphrase, keys opt-in and done summary (keys=$keys)',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        final file = await fixture.backup(tester, keys: keys);
        await fixture.pump(tester, BackupRestoreScreen(filePath: file.path));
        expect(
          tester.widget<TextField>(find.byType(TextField)).decoration!.border,
          isA<OutlineInputBorder>(),
        );
        await tester.enterText(find.byType(TextField), 'wrong passphrase');
        await tester.pump();
        await backupStart(
          tester,
          find.widgetWithText(FilledButton, 'Unlock backup'),
        );
        await tester.pump();
        expect(find.text('Unlocking…'), findsOneWidget);
        await backupWait(
          tester,
          () => find
              .text('Incorrect passphrase. Check for typos and try again.')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.byType(AlertDialog), findsNothing);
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
        expect(find.textContaining('Created:'), findsOneWidget);
        expect(find.text('API keys'), keys ? findsOneWidget : findsNothing);
        if (keys) {
          expect(
            tester.widget<Checkbox>(backupCheckbox('API keys')).value,
            isFalse,
          );
        }
        await backupStart(tester, find.widgetWithText(FilledButton, 'Restore'));
        await tester.pump();
        expect(find.byType(BackupWorkingView), findsOneWidget);
        expect(
          find.ancestor(
            of: find.byType(BackupProgressView),
            matching: find.byType(BackupRestoreScreen),
          ),
          findsOneWidget,
        );
        expect(find.byType(BackupExportScreen), findsNothing);
        await backupWait(
          tester,
          () => find.text('Backup restored').evaluate().isNotEmpty,
        );
        // Nothing was skipped, so no duplicates line (found 2026-12-01).
        expect(find.textContaining('duplicate conversation'), findsNothing);
        expect(find.textContaining('0 API keys restored'), findsNothing);
        expect(find.text('Restored'), findsOneWidget);
        expect(find.text('Done'), findsOneWidget);
        expect(
          find.text('Buddy reloads to show your restored data.'),
          findsOneWidget,
        );
      },
    );
  }

  backupTestWidgets('zh hub and setup pages remain usable at 360 by 740', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    final file = await fixture.backup(tester, keys: true);
    await fixture.pump(
      tester,
      const BackupSettingsScreen(),
      locale: const Locale('zh'),
      size: const Size(360, 740),
    );
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('创建备份'));
    await tester.pump();
    await backupWait(
      tester,
      () => find.byType(Checkbox).evaluate().length == 6,
    );
    await tester.ensureVisible(find.byType(TextField).last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pump();
    await tester.ensureVisible(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(find.byType(FilledButton)).bottom,
      lessThanOrEqualTo(440),
    );
    expect(tester.takeException(), isNull);
    tester.view.resetViewInsets();
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await fixture.pump(
      tester,
      BackupRestoreScreen(filePath: file.path),
      locale: const Locale('zh'),
      size: const Size(360, 740),
    );
    await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
    await tester.pump();
    await backupStart(tester, find.widgetWithText(FilledButton, '解密备份'));
    await backupWait(tester, () => find.text('恢复内容').evaluate().isNotEmpty);
    await tester.ensureVisible(find.text('覆盖替换'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  backupTestWidgets('cancelled file picker stays on hub', (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await fixture.pump(tester, const BackupSettingsScreen());
    await tester.tap(find.text('Choose backup file…'));
    await tester.pumpAndSettle();
    expect(fixture.picker.opens, 1);
    expect(find.byType(BackupRestoreScreen), findsNothing);
  });
  testWidgets('back while working asks before requesting cancellation', (
    tester,
  ) async {
    var cancelled = false;
    await tester.pumpWidget(
      l10nHost(
        BackupFlowScaffold(
          title: 'Backup',
          running: true,
          onCancel: () => cancelled = true,
          child: BackupWorkingView(
            progress: const BackupProgress(
              phase: BackupPhase.checking,
              fraction: .2,
            ),
            onCancel: () => cancelled = true,
          ),
        ),
      ),
    );
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.text('Cancel this operation?'), findsOneWidget);
    final cancel = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Cancel'),
    );
    final colors = Theme.of(
      tester.element(find.byType(AlertDialog)),
    ).colorScheme;
    expect(cancel.style!.backgroundColor!.resolve({}), colors.error);
    expect(cancel.style!.foregroundColor!.resolve({}), colors.onError);
    expect(cancelled, isFalse);
    await tester.tap(find.text('Keep going'));
    await tester.pumpAndSettle();
    expect(cancelled, isFalse);
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(cancelled, isTrue);
  });
  for (final incoming in [false, true]) {
    backupTestWidgets(
      'actual nested backup routes preserve file extras (incoming=$incoming)',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        final file = await fixture.backup(tester);
        fixture.picker.openPath = file.path;
        final router = fixture.container.read(routerProvider);
        router.go('/settings/backup', extra: incoming ? file.path : null);
        await fixture.pump(
          tester,
          MaterialApp.router(
            routerConfig: router,
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
          ),
        );
        if (!incoming) {
          await tester.tap(find.text('Set up backup'));
          await tester.pump();
          await backupWait(
            tester,
            () => find.byType(BackupExportScreen).evaluate().isNotEmpty,
          );
          router.pop();
          await tester.pumpAndSettle();
          await backupStart(tester, find.text('Choose backup file…'));
        }
        await backupWait(
          tester,
          () => find.byType(BackupRestoreScreen).evaluate().isNotEmpty,
        );
        expect(find.text('restore.bbk'), findsOneWidget);
        expect(find.byType(TextField), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  for (final mac in [false, true]) {
    testWidgets(
      'busy quit replies immediately then requests ${mac ? 'native macOS' : 'system'} exit after cleanup',
      (tester) async {
        binding.exitRequests.clear();
        debugDefaultTargetPlatformOverride = mac
            ? TargetPlatform.macOS
            : TargetPlatform.linux;
        final running = ValueNotifier(true);
        var cancelled = false;
        final exits = <MethodCall>[];
        final channel = mac
            ? const MethodChannel('app/lifecycle')
            : SystemChannels.platform;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'exitAfterBackup') exits.add(call);
          return null;
        });
        addTearDown(() {
          messenger.setMockMethodCallHandler(channel, null);
          running.dispose();
        });
        try {
          await tester.pumpWidget(
            l10nHost(
              ValueListenableBuilder<bool>(
                valueListenable: running,
                builder: (_, busy, _) => BackupFlowScaffold(
                  title: 'Backup',
                  running: busy,
                  onCancel: () => cancelled = true,
                  child: const Text('Working'),
                ),
              ),
            ),
          );
          expect(AppExitGuard.mayExit(), isFalse);
          expect(AppExitGuard.mayExit(), isFalse);
          await tester.pumpAndSettle();
          expect(find.text('Cancel this operation?'), findsOneWidget);
          await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
          await tester.pumpAndSettle();
          expect(cancelled, isTrue);
          expect(
            exits,
            isEmpty,
            reason: 'Cancellation has not finished cleanup',
          );
          expect(binding.exitRequests, isEmpty);
          running.value = false;
          await tester.pumpAndSettle();
          expect(AppExitGuard.mayExit(), isTrue);
          if (mac) {
            expect(exits.single.method, 'exitAfterBackup');
            expect(binding.exitRequests, isEmpty);
          } else {
            expect(binding.exitRequests, [(AppExitType.required, 0)]);
          }
          await tester.pumpWidget(const SizedBox());
          expect(AppExitGuard.handlers, isEmpty);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  testWidgets('declining busy quit leaves the operation and process running', (
    tester,
  ) async {
    var cancelled = false;
    await tester.pumpWidget(
      l10nHost(
        BackupFlowScaffold(
          title: 'Backup',
          running: true,
          onCancel: () => cancelled = true,
          child: const Text('Working'),
        ),
      ),
    );
    expect(AppExitGuard.mayExit(), isFalse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep going'));
    await tester.pumpAndSettle();
    expect(cancelled, isFalse);
    await tester.pumpWidget(const SizedBox());
    expect(AppExitGuard.handlers, isEmpty);
    expect(AppExitGuard.mayExit(), isTrue);
  });

  testWidgets(
    'disposing a flow during cancellation releases its guard without requesting exit',
    (tester) async {
      var cancelled = false;
      binding.exitRequests.clear();
      await tester.pumpWidget(
        l10nHost(
          BackupFlowScaffold(
            title: 'Backup',
            running: true,
            onCancel: () => cancelled = true,
            child: const Text('Working'),
          ),
        ),
      );
      expect(AppExitGuard.mayExit(), isFalse);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(cancelled, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(AppExitGuard.handlers, isEmpty);
      expect(AppExitGuard.mayExit(), isTrue);
      expect(binding.exitRequests, isEmpty);
    },
  );

  testWidgets('idle flow allows immediate shutdown without a confirmation', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(const BackupFlowScaffold(title: 'Backup', child: Text('Idle'))),
    );
    expect(AppExitGuard.mayExit(), isTrue);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    await tester.pumpWidget(const SizedBox());
    expect(AppExitGuard.handlers, isEmpty);
  });

  testWidgets(
    'quit cancels every registered operation before requesting exit',
    (tester) async {
      binding.exitRequests.clear();
      final first = ValueNotifier(true), second = ValueNotifier(true);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final navigator = GlobalKey<NavigatorState>();
      Widget flow(ValueNotifier<bool> running, String title) =>
          ValueListenableBuilder<bool>(
            valueListenable: running,
            builder: (_, active, _) => BackupFlowScaffold(
              title: title,
              running: active,
              onCancel: () => running.value = false,
              child: const Text('Work'),
            ),
          );
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: flow(first, 'First'),
        ),
      );
      unawaited(
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => flow(second, 'Second')),
        ),
      );
      await tester.pumpAndSettle();
      expect(AppExitGuard.mayExit(), isFalse);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(second.value, isFalse);
      expect(first.value, isTrue);
      expect(binding.exitRequests, isEmpty);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(first.value, isFalse);
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
      await tester.pumpWidget(const SizedBox());
      expect(AppExitGuard.handlers, isEmpty);
    },
  );

  testWidgets('idle second flow cannot take over a running flow quit guard', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: BackupFlowScaffold(
          title: 'Running',
          running: true,
          onCancel: () {},
          child: const Text('Working'),
        ),
      ),
    );
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) =>
              const BackupFlowScaffold(title: 'Idle', child: Text('Second')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(AppExitGuard.mayExit(), isFalse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep going'));
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(AppExitGuard.mayExit(), isFalse);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep going'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    expect(AppExitGuard.handlers, isEmpty);
  });
  for (final phase in BackupPhase.values) {
    testWidgets(
      'progress exposes only measured selection content bytes in ${phase.name}',
      (tester) async {
        final contentPhase =
            phase == BackupPhase.exporting ||
            phase == BackupPhase.checking ||
            phase == BackupPhase.restoring;
        await tester.pumpWidget(
          l10nHost(
            BackupProgressView(
              progress: BackupProgress(
                phase: phase,
                fraction: .4,
                completedBytes: 1024,
                totalBytes: 2048,
              ),
              contentBytes: 2048,
            ),
          ),
        );
        expect(
          find.text('1.0 KB of 2.0 KB'),
          contentPhase ? findsOneWidget : findsNothing,
        );
        await tester.pumpWidget(
          l10nHost(
            BackupProgressView(
              progress: BackupProgress(
                phase: phase,
                fraction: .4,
                completedBytes: 1024,
                totalBytes: 6144,
              ),
              contentBytes: 2048,
            ),
          ),
        );
        expect(
          find.textContaining(' KB'),
          findsNothing,
          reason:
              'Internal repeated work must not be shown as content progress',
        );
      },
    );
  }
}
