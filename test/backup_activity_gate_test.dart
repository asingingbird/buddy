import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:dio/dio.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/fault_injection.dart';

/// Back up and Restore are available only while nothing else writes data, and
/// say what is running while they are not.
void main() {
  tearDown(ActivityRegistry.instance.reset);

  String busy(String running) =>
      'Available when nothing else is running. Running now: $running.';

  bool hubAvailable(WidgetTester tester) =>
      tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Set up backup'),
              )
              .onPressed !=
          null &&
      tester
              .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Choose backup file…'),
              )
              .onPressed !=
          null &&
      find.byType(BackupNotice).evaluate().isEmpty;

  void expectHubBusy(WidgetTester tester, String running) {
    expect(find.text(busy(running)), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Set up backup'),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, 'Choose backup file…'),
          )
          .onPressed,
      isNull,
    );
  }

  Future<void> waitForText(WidgetTester tester, String text) =>
      backupWait(tester, () => find.text(text).evaluate().isNotEmpty);

  backupTestWidgets('the hub waits while a chat reply streams', (tester) async {
    final llm = await inRealZone(tester, _HeldLlm.new);
    final fixture = BackupUiFixture();
    await fixture.init(
      tester,
      overrides: [llmServiceProvider.overrideWithValue(llm)],
    );
    await fixture.pump(tester, const BackupSettingsScreen());
    late Future<void> sending;
    await tester.runAsync(() async {
      final chat = fixture.container.read(chatControllerProvider.notifier)
        ..setModel('p/m');
      sending = chat.send('Hello');
      await llm.asked.future;
      await llm.reply.listened;
    });
    await waitForText(tester, busy('Chat'));
    expectHubBusy(tester, 'Chat');
    await tester.runAsync(() async {
      await llm.reply.emit(const TextDelta('Hi!'));
      await llm.reply.emit(const StreamDone(FinishReason.stop));
      await llm.reply.close();
      await sending;
    });
    await backupWait(tester, () => hubAvailable(tester));
  });

  backupTestWidgets('the hub waits while a word lookup runs', (tester) async {
    final dictionary = await inRealZone(tester, _HeldDictionary.new);
    final fixture = BackupUiFixture();
    await fixture.init(
      tester,
      overrides: [
        youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
      ],
    );
    await fixture.pump(tester, const BackupSettingsScreen());
    late Future<void> lookup;
    await tester.runAsync(() async {
      lookup = fixture.container
          .read(dictionaryControllerProvider.notifier)
          .lookup('serendipity');
      await dictionary.asked.future;
    });
    await waitForText(tester, busy('Lookup'));
    expectHubBusy(tester, 'Lookup');
    await tester.runAsync(() async {
      dictionary.answer.complete(
        const YoudaoEntry(
          word: 'serendipity',
          direction: DictDirection.en2zh,
          definitions: ['a happy find'],
        ),
      );
      await lookup;
    });
    await backupWait(tester, () => hubAvailable(tester));
  });

  backupTestWidgets('a lookup that fails releases Back up', (tester) async {
    final dictionary = await inRealZone(tester, _HeldDictionary.new);
    final fixture = BackupUiFixture();
    await fixture.init(
      tester,
      overrides: [
        youdaoDictionaryServiceProvider.overrideWithValue(dictionary),
      ],
    );
    await fixture.pump(tester, const BackupSettingsScreen());
    late Future<void> lookup;
    await tester.runAsync(() async {
      lookup = fixture.container
          .read(dictionaryControllerProvider.notifier)
          .lookup('serendipity');
      await dictionary.asked.future;
    });
    await waitForText(tester, busy('Lookup'));
    await tester.runAsync(() async {
      dictionary.answer.completeError(StateError('parser crashed'));
      await lookup;
    });
    await backupWait(tester, () => hubAvailable(tester));
    expect(ActivityRegistry.instance.idle, isTrue);
  });

  backupTestWidgets('the hub waits while an Undo window is open', (
    tester,
  ) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await fixture.pump(tester, const BackupSettingsScreen(), locale: zh);
    var committed = false;
    late Future<void> removal;
    await tester.runAsync(() async {
      removal = fixture.container
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: 'Removed',
            failureMessage: 'Not removed',
            restore: () {},
            commit: () async => committed = true,
          );
    });
    await waitForText(tester, '没有其他任务运行时才能使用。正在运行：可撤销的移除。');
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '创建备份'))
          .onPressed,
      isNull,
    );
    expect(committed, isFalse);
    // The toast closes without Undo (its fade-out runs on pumped frames): the
    // removal commits, then ends.
    fixture.container.read(notificationServiceProvider.notifier).hideToast();
    await backupWait(
      tester,
      () =>
          committed &&
          tester
                  .widget<FilledButton>(
                    find.widgetWithText(FilledButton, '创建备份'),
                  )
                  .onPressed !=
              null,
    );
    await tester.runAsync(() => removal);
  });

  backupTestWidgets(
    'a currency rate load leaves the hub available; quitting still counts it',
    (tester) async {
      final fx = await inRealZone(tester, _HeldFx.new);
      final fixture = BackupUiFixture();
      await fixture.init(
        tester,
        overrides: [fxClientProvider.overrideWithValue(fx)],
      );
      await fixture.pump(tester, const BackupSettingsScreen());
      late Future<void> loading;
      await tester.runAsync(() async {
        loading = fixture.container
            .read(currencyControllerProvider.notifier)
            .convert(amount: 10, from: 'USD', to: 'EUR');
        await fx.asked.future;
      });
      await tester.pump();
      // Rates are a cache no backup carries (owner, 2026-11-08, DATA-42.4).
      expect(ActivityRegistry.instance.running, contains(Activity.currency));
      expect(hubAvailable(tester), isTrue);
      expect(find.text(busy('Convert')), findsNothing);
      await tester.runAsync(() async {
        fx.answer.complete((
          rate: .9,
          asOf: '2026-11-06',
          source: FxSource.frankfurterV2,
        ));
        await loading;
      });
      await backupWait(tester, () => ActivityRegistry.instance.idle);
      expect(
        await tester.runAsync(
          () => fixture.container
              .read(settingsRepoProvider)
              .getString('convert.fxCache'),
        ),
        contains('USD_EUR'),
      );
      expect(hubAvailable(tester), isTrue);
    },
  );

  backupTestWidgets(
    'Restore cannot start while an export holds its save dialog open',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final file = await fixture.backup(tester);
      fixture.picker.pendingSave = await inRealZone(
        tester,
        Completer<FileSaveLocation?>.new,
      );
      await fixture.pump(tester, const BackupExportScreen());
      await backupWait(
        tester,
        () => find.byType(Checkbox).evaluate().length == 6,
      );
      await tester.enterText(find.byType(TextField).first, 'Tr0ubad0ur&3');
      await tester.enterText(find.byType(TextField).at(1), 'Tr0ubad0ur&3');
      await tester.pump();
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Save backup…'),
      );
      expect(ActivityRegistry.instance.exclusive, Activity.backup);
      // A restore page already open (an opened backup file waits for the
      // export too) says why it cannot start.
      unawaited(
        Navigator.of(tester.element(find.byType(BackupExportScreen))).push(
          MaterialPageRoute<void>(
            builder: (_) => BackupRestoreScreen(filePath: file.path),
          ),
        ),
      );
      await backupWait(
        tester,
        () => find.text('Unlock backup').evaluate().isNotEmpty,
      );
      await tester.enterText(
        find.descendant(
          of: find.byType(BackupRestoreScreen),
          matching: find.byType(TextField),
        ),
        'Tr0ubad0ur&3',
      );
      await tester.pump();
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, 'Unlock backup'),
      );
      Finder restore() => find.widgetWithText(FilledButton, 'Restore');
      await backupWait(tester, () => restore().evaluate().isNotEmpty);
      // Highlighted at the top of the page, which an opened backup reaches
      // while other work runs.
      expect(
        find.widgetWithText(BackupNotice, busy('Back up')),
        findsOneWidget,
      );
      expect(tester.widget<FilledButton>(restore()).onPressed, isNull);
      await tester.runAsync(() async {
        // The save dialog is dismissed: the export ends without a file.
        fixture.picker.pendingSave!.complete(null);
        await pumpMicrotasks();
      });
      await backupWait(
        tester,
        () => tester.widget<FilledButton>(restore()).onPressed != null,
      );
      expect(find.text(busy('Back up')), findsNothing);
      expect(ActivityRegistry.instance.exclusive, isNull);
      fixture.picker.pendingSave = null;
    },
  );
}

const zh = Locale('zh');

/// Makes a test double whose futures the test awaits inside `runAsync`. A
/// Completer made in the test's fake-async zone delivers only when the test
/// pumps, so `runAsync` would wait for it forever.
Future<T> inRealZone<T>(WidgetTester tester, T Function() create) async =>
    (await tester.runAsync(() async => create())) as T;

class _HeldLlm extends Fake implements LlmService {
  final asked = Completer<void>();
  final reply = ScriptedStream<LlmStreamEvent>();

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    // The reply is held; the title asked for after it gets nothing.
    if (asked.isCompleted) return const Stream.empty();
    asked.complete();
    return reply.stream;
  }
}

class _HeldDictionary extends YoudaoDictionaryService {
  _HeldDictionary() : super(Dio());

  final asked = Completer<void>();
  final answer = Completer<YoudaoEntry?>();

  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) {
    if (!asked.isCompleted) asked.complete();
    return answer.future;
  }
}

class _HeldFx extends FxClient {
  final asked = Completer<void>();
  final answer = Completer<({double rate, String? asOf, FxSource source})?>();

  @override
  Future<({double rate, String? asOf, FxSource source})?> rate(
    String from,
    String to, {
    LlmCancelToken? cancel,
  }) {
    if (!asked.isCompleted) asked.complete();
    return answer.future;
  }
}
