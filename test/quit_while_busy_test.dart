import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/quit_cleanup.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/fault_injection.dart';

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

/// Quitting Buddy while work it registered still runs asks first, naming the
/// work; nothing running quits at once, and a backup asks only its own
/// question (owner, 2026-11-07, DATA-41).
void main() {
  final binding = _ExitTestBinding();
  setUp(binding.exitRequests.clear);
  tearDown(() {
    ActivityRegistry.instance.reset();
    AppExitGuard.reset();
  });

  const question = 'Quit Buddy?';
  const chatRunning =
      'Running now: Chat. Quitting stops this work before it finishes.';

  /// Buddy's app with a home page, the two pages a quit question can be
  /// covered by (top-level, as in the real router) and a held chat model.
  /// [backupPage] replaces Backup & restore's stand-in page.
  Future<(BackupUiFixture, _HeldLlm)> launch(
    WidgetTester tester, {
    Widget home = const Scaffold(body: Text('Home')),
    Widget Function(GoRouterState state)? backupPage,
  }) async {
    final llm = (await tester.runAsync(() async => _HeldLlm()))!;
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => home),
        GoRoute(
          path: '/settings/backup',
          builder: (_, state) =>
              backupPage?.call(state) ??
              Scaffold(body: Text('Restore ${state.extra}')),
        ),
        GoRoute(
          path: '/settings/notifications',
          builder: (_, _) => const Scaffold(body: Text('Notifications')),
        ),
      ],
    );
    addTearDown(router.dispose);
    final fixture = BackupUiFixture();
    await fixture.init(
      tester,
      overrides: [
        llmServiceProvider.overrideWithValue(llm),
        routerProvider.overrideWithValue(router),
      ],
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: fixture.container,
          child: const BuddyApp(),
        ),
      );
      await tester.pump();
      // The app's first build starts its settings reads, which the database
      // gate (not here) finishes before the app. One still queued in fake
      // time leaves the tear-down's close waiting for ever: drift runs reads
      // in order, so this one returns once they have all finished.
      await fixture.db.customSelect('SELECT 1').get();
    });
    // The launch-time dictionary prune is registered work too.
    await backupWait(tester, () => ActivityRegistry.instance.idle);
    await tester.pumpAndSettle();
    return (fixture, llm);
  }

  /// Starts a chat reply that streams until the test lets it finish.
  Future<void> startReply(
    WidgetTester tester,
    BackupUiFixture fixture,
    _HeldLlm llm,
  ) async {
    await tester.runAsync(() async {
      final chat = fixture.container.read(chatControllerProvider.notifier)
        ..setModel('p/m');
      llm.sending = chat.send('Hello');
      await llm.asked.future;
      await llm.reply.listened;
    });
    expect(ActivityRegistry.instance.running, [Activity.chat]);
  }

  Future<void> finishReply(WidgetTester tester, _HeldLlm llm) =>
      tester.runAsync(() async {
        await llm.reply.emit(const TextDelta('Hi!'));
        await llm.reply.emit(const StreamDone(FinishReason.stop));
        await llm.reply.close();
        await llm.sending;
      });

  /// The desktop window close or Alt+F4 on Linux and Windows.
  Future<AppExitResponse> quit(WidgetTester tester) async {
    final response = await tester.binding.handleRequestAppExit();
    await tester.pumpAndSettle();
    return response;
  }

  backupTestWidgets(
    'quitting while a chat reply streams asks, naming Chat; Keep running '
    'keeps Buddy and the reply',
    (tester) async {
      final (fixture, llm) = await launch(tester);
      await startReply(tester, fixture, llm);

      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.text(question), findsOneWidget);
      expect(find.text(chatRunning), findsOneWidget);
      // A second quit request while it is open stacks no second question.
      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Keep running'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(binding.exitRequests, isEmpty);

      await finishReply(tester, llm);
      final reply = fixture.container
          .read(chatControllerProvider)
          .messages
          .last;
      expect(reply.text, 'Hi!');
      expect(reply.streaming, isFalse);
      expect(reply.error, isNull);
    },
  );

  backupTestWidgets('Quit in the question quits while the reply streams', (
    tester,
  ) async {
    final (fixture, llm) = await launch(tester);
    await startReply(tester, fixture, llm);

    expect(await quit(tester), AppExitResponse.cancel);
    await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
    await tester.pumpAndSettle();
    expect(binding.exitRequests, [(AppExitType.required, 0)]);

    await finishReply(tester, llm);
  });

  backupTestWidgets(
    'a reply that ends while the question is open leaves the question to '
    'the user',
    (tester) async {
      final (fixture, llm) = await launch(tester);
      await startReply(tester, fixture, llm);

      expect(await quit(tester), AppExitResponse.cancel);
      await finishReply(tester, llm);
      await backupWait(tester, () => ActivityRegistry.instance.idle);
      await tester.pumpAndSettle();
      expect(find.text(chatRunning), findsOneWidget);
      // Nothing runs now, but the open question still answers for the quit.
      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(binding.exitRequests, isEmpty);

      await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
      await tester.pumpAndSettle();
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );

  backupTestWidgets('with nothing running Buddy quits at once', (tester) async {
    await launch(tester);
    expect(ActivityRegistry.instance.idle, isTrue);
    expect(await quit(tester), AppExitResponse.exit);
    expect(find.byType(AlertDialog), findsNothing);
  });

  // The owner's "Recording cache" B: each word's clip is kept until Buddy
  // quits. Every quit path starts the clean-up and none waits for it.
  group('the quit clean-up', () {
    final shipped = QuitCleanup.task;
    late int starts;
    late Completer<void> running;
    setUp(() {
      starts = 0;
      running = Completer<void>();
      QuitCleanup.task = () {
        starts++;
        return running.future;
      };
    });
    tearDown(() {
      if (!running.isCompleted) running.complete();
      QuitCleanup.task = shipped;
    });

    backupTestWidgets('closing the window on Linux starts it and quits '
        'without waiting for it', (tester) async {
      await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(await quit(tester), AppExitResponse.exit);
      expect(starts, 1);
      expect(running.isCompleted, isFalse, reason: 'the quit did not wait');
    });

    backupTestWidgets('every macOS quit starts it in the orderly shutdown, '
        'which answers without waiting for it', (tester) async {
      await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      const codec = StandardMethodCodec();
      ByteData? answer;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'app/lifecycle',
        codec.encodeMethodCall(const MethodCall('performShutdown')),
        (data) => answer = data,
      );
      await tester.pumpAndSettle();
      expect(answer, isNotNull, reason: 'the runner may _exit(0) now');
      expect(starts, 1);
      expect(running.isCompleted, isFalse);
    });

    backupTestWidgets('Quit in the quit question on Linux starts it, though '
        'that quit skips the orderly shutdown', (tester) async {
      final (fixture, llm) = await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await startReply(tester, fixture, llm);

      expect(await quit(tester), AppExitResponse.cancel);
      expect(starts, 0, reason: 'nothing starts while it asks');
      await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
      await tester.pumpAndSettle();
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
      expect(starts, 1);

      await finishReply(tester, llm);
    });

    backupTestWidgets('leaving Buddy with Back on Android, as its engine '
        'detaches, starts it', (tester) async {
      await launch(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.detached);
      await tester.pump();
      expect(starts, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    });

    backupTestWidgets('a clean-up that fails does not hold the quit', (
      tester,
    ) async {
      QuitCleanup.task = () => throw StateError('no temp folder');
      await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      expect(await quit(tester), AppExitResponse.exit);
    });
  });

  backupTestWidgets(
    'during a backup only the backup asks, and confirming it quits',
    (tester) async {
      final running = ValueNotifier(true);
      addTearDown(running.dispose);
      late ActivityToken backup;
      await launch(
        tester,
        home: ValueListenableBuilder<bool>(
          valueListenable: running,
          builder: (_, busy, _) => BackupFlowScaffold(
            title: 'Back up',
            running: busy,
            onCancel: () {
              backup.release();
              running.value = false;
            },
            child: const Text('Working'),
          ),
        ),
      );
      backup = ActivityRegistry.instance.beginExclusive(Activity.backup)!;
      // Work the user starts during a backup is not blocked.
      final chat = ActivityRegistry.instance.begin(Activity.chat);
      addTearDown(chat.release);

      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.text('Cancel this operation?'), findsOneWidget);
      expect(find.text(question), findsNothing);
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(running.value, isFalse);
      expect(ActivityRegistry.instance.running, [Activity.chat]);
      expect(find.text(question), findsNothing);
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );

  backupTestWidgets(
    'on macOS the native quit is refused while asking, then allowed after Quit',
    (tester) async {
      final (fixture, llm) = await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final calls = <String>[];
      const lifecycle = MethodChannel('app/lifecycle');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(lifecycle, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(lifecycle, null));
      Future<bool> canShutdown() async {
        const codec = StandardMethodCodec();
        ByteData? answer;
        await messenger.handlePlatformMessage(
          lifecycle.name,
          codec.encodeMethodCall(const MethodCall('canShutdown')),
          (data) => answer = data,
        );
        await tester.pumpAndSettle();
        return codec.decodeEnvelope(answer!) as bool;
      }

      await startReply(tester, fixture, llm);
      expect(await canShutdown(), isFalse);
      expect(find.text(chatRunning), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
      await tester.pumpAndSettle();
      expect(calls, ['exitAfterBackup']);
      // AppKit's terminate asks again before its _exit(0).
      expect(await canShutdown(), isTrue);
      expect(find.byType(AlertDialog), findsNothing);

      await finishReply(tester, llm);
    },
  );

  // Device check 967 (2026-11-28, UNC-114 and UNC-198): the Mac's close
  // button closed the window unasked and left Buddy running with no window.
  // The runner now asks Dart before the button closes the window, as ⌘Q's
  // quit does, keeps the window while Dart says no, and once the window
  // closes ends Buddy with only `performShutdown`, asking nothing again
  // (macos_close_button_test.dart reads that side). These are Dart's answers
  // in that exchange.
  group('967 the Mac close button', () {
    const lifecycle = MethodChannel('app/lifecycle');

    /// The runner's call on `app/lifecycle` and Dart's answer, after the
    /// frames it leads to.
    Future<Object?> runner(WidgetTester tester, String method) async {
      const codec = StandardMethodCodec();
      ByteData? answer;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        lifecycle.name,
        codec.encodeMethodCall(MethodCall(method)),
        (data) => answer = data,
      );
      await tester.pumpAndSettle();
      expect(answer, isNotNull, reason: '$method is answered');
      return codec.decodeEnvelope(answer!);
    }

    /// Buddy's calls to the runner.
    List<String> runnerCalls(WidgetTester tester) {
      final calls = <String>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(lifecycle, (call) async {
        calls.add(call.method);
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(lifecycle, null));
      return calls;
    }

    backupTestWidgets('a click while a reply streams keeps the window with '
        'one question, a click after Keep running asks again, and Quit '
        'quits', (tester) async {
      final (fixture, llm) = await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final calls = runnerCalls(tester);
      await startReply(tester, fixture, llm);

      expect(await runner(tester, 'canShutdown'), isFalse);
      expect(find.text(chatRunning), findsOneWidget);
      // A second click while it is open adds no second question.
      expect(await runner(tester, 'canShutdown'), isFalse);
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Keep running'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      // The device saw the window close unasked here once.
      expect(await runner(tester, 'canShutdown'), isFalse);
      expect(find.text(chatRunning), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
      await tester.pumpAndSettle();
      expect(calls, ['exitAfterBackup']);
      // AppKit's terminate, asked before its _exit(0).
      expect(await runner(tester, 'canShutdown'), isTrue);
      expect(await runner(tester, 'performShutdown'), isNull);

      await finishReply(tester, llm);
    });

    backupTestWidgets('the quit after an allowed close asks nothing, though '
        'a reply started in between (UNC-114)', (tester) async {
      final shipped = QuitCleanup.task;
      QuitCleanup.task = () async {};
      addTearDown(() => QuitCleanup.task = shipped);
      final (fixture, llm) = await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final calls = runnerCalls(tester);

      // Nothing runs: the close is allowed and the window closes.
      expect(await runner(tester, 'canShutdown'), isTrue);
      await startReply(tester, fixture, llm);
      // The window's close runs the shutdown, which Dart answers without a
      // question that no window could show.
      expect(await runner(tester, 'performShutdown'), isNull);
      expect(find.byType(AlertDialog), findsNothing);
      expect(calls, isEmpty);

      await finishReply(tester, llm);
    });
  });

  /// A removal with its Undo pop-up showing, whose commit the test watches.
  Future<bool Function()> remove(
    WidgetTester tester,
    BackupUiFixture fixture,
  ) async {
    var committed = false;
    unawaited(
      fixture.container
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: 'Removed',
            failureMessage: 'Could not remove it.',
            restore: () {},
            commit: () async => committed = true,
          ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('Undo'), findsOneWidget);
    return () => committed;
  }

  backupTestWidgets(
    'quitting while an Undo window is open completes the removal, then quits '
    'without asking (owner, 2026-11-08, REG-213)',
    (tester) async {
      final (fixture, _) = await launch(tester);
      final committed = await remove(tester, fixture);

      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.byType(AlertDialog), findsNothing);
      expect(committed(), isTrue);
      expect(find.text('Undo'), findsNothing);
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );

  backupTestWidgets(
    'the question names the other work, not an open removal, and Quit '
    'completes the removal first',
    (tester) async {
      final (fixture, _) = await launch(tester);
      final report = ActivityRegistry.instance.begin(Activity.weather);
      addTearDown(report.release);
      final committed = await remove(tester, fixture);

      expect(await quit(tester), AppExitResponse.cancel);
      expect(
        find.text(
          'Running now: Weather. Quitting stops this work before it finishes.',
        ),
        findsOneWidget,
      );
      expect(committed(), isFalse);
      await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
      await tester.pumpAndSettle();
      expect(committed(), isTrue);
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );

  // REG-217: closing a minimized Buddy from the Windows taskbar or GNOME's
  // overview left its quit question out of sight. On Linux and Windows the
  // runner brings the window forward first; macOS does so itself.
  group('REG-217 the window comes forward for the quit question', () {
    /// The runner's lifecycle channel: each call, and whether a question was
    /// on screen when the runner was asked.
    List<(String, bool)> lifecycleCalls(WidgetTester tester) {
      final calls = <(String, bool)>[];
      const lifecycle = MethodChannel('app/lifecycle');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(lifecycle, (call) async {
        calls.add((
          call.method,
          find.byType(AlertDialog).evaluate().isNotEmpty,
        ));
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(lifecycle, null));
      return calls;
    }

    for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
      backupTestWidgets(
        'on ${platform.name} before the question shows, and again when a '
        'second quit brings it back',
        (tester) async {
          final (fixture, llm) = await launch(tester);
          debugDefaultTargetPlatformOverride = platform;
          final calls = lifecycleCalls(tester);
          await startReply(tester, fixture, llm);

          expect(await quit(tester), AppExitResponse.cancel);
          expect(find.text(chatRunning), findsOneWidget);
          expect(calls, [('raise', false)]);
          expect(await quit(tester), AppExitResponse.cancel);
          expect(find.byType(AlertDialog), findsOneWidget);
          expect(calls, [('raise', false), ('raise', true)]);

          await tester.tap(find.widgetWithText(TextButton, 'Keep running'));
          await tester.pumpAndSettle();
          expect(calls, hasLength(2));
          expect(binding.exitRequests, isEmpty);
          await finishReply(tester, llm);
        },
      );
    }

    backupTestWidgets("on Linux for a backup's own question too", (
      tester,
    ) async {
      final running = ValueNotifier(true);
      addTearDown(running.dispose);
      late ActivityToken backup;
      await launch(
        tester,
        home: ValueListenableBuilder<bool>(
          valueListenable: running,
          builder: (_, busy, _) => BackupFlowScaffold(
            title: 'Back up',
            running: busy,
            onCancel: () {
              backup.release();
              running.value = false;
            },
            child: const Text('Working'),
          ),
        ),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final calls = lifecycleCalls(tester);
      backup = ActivityRegistry.instance.beginExclusive(Activity.backup)!;

      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.text('Cancel this operation?'), findsOneWidget);
      expect(calls.map((call) => call.$1), ['raise']);
      expect(await quit(tester), AppExitResponse.cancel);
      expect(calls.map((call) => call.$1), ['raise', 'raise']);

      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
      expect(calls, hasLength(2));
    });

    backupTestWidgets('on Linux, where the window manager ignored the '
        "minimum, a backup's own question opens over the view (MINSIZE-1 A), "
        'and asks again in Buddy once the window grows back', (tester) async {
      final running = ValueNotifier(true);
      addTearDown(running.dispose);
      late ActivityToken backup;
      await launch(
        tester,
        home: ValueListenableBuilder<bool>(
          valueListenable: running,
          builder: (_, busy, _) => BackupFlowScaffold(
            title: 'Back up',
            running: busy,
            onCancel: () {
              backup.release();
              running.value = false;
            },
            child: const Text('Working'),
          ),
        ),
      );
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      lifecycleCalls(tester);
      backup = ActivityRegistry.instance.beginExclusive(Activity.backup)!;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(300, 640);
      addTearDown(tester.view.reset);
      await tester.pumpAndSettle();
      const tooSmall = 'This window is too small for Buddy';
      expect(find.text(tooSmall), findsOneWidget);

      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.text('Cancel this operation?'), findsOneWidget);
      expect(find.text(tooSmall), findsOneWidget);
      // Grown back while it is open: it goes with the view.
      tester.view.physicalSize = const Size(800, 600);
      await tester.pumpAndSettle();
      expect(find.text('Cancel this operation?'), findsNothing);
      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.text('Cancel this operation?'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    });

    backupTestWidgets('not on macOS, which brings it forward itself', (
      tester,
    ) async {
      final (fixture, llm) = await launch(tester);
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final calls = lifecycleCalls(tester);
      await startReply(tester, fixture, llm);

      expect(await quit(tester), AppExitResponse.cancel);
      expect(await quit(tester), AppExitResponse.cancel);
      expect(find.text(chatRunning), findsOneWidget);
      expect(calls, isEmpty);

      await tester.tap(find.widgetWithText(TextButton, 'Keep running'));
      await tester.pumpAndSettle();
      await finishReply(tester, llm);
    });

    backupTestWidgets(
      'not when only an Undo window is open: Buddy quits unasked',
      (tester) async {
        final (fixture, _) = await launch(tester);
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        final calls = lifecycleCalls(tester);
        final committed = await remove(tester, fixture);

        expect(await quit(tester), AppExitResponse.cancel);
        expect(committed(), isTrue);
        expect(binding.exitRequests, [(AppExitType.required, 0)]);
        expect(calls, isEmpty);
      },
    );
  });

  // REG-236: a page opened while a quit question is up covers it; the next
  // quit request brings the question back on top, still one question, and
  // its answer counts.

  /// The desktop runner's incoming-file channel, with an empty inbox.
  void desktopInbox(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    const channel = MethodChannel('incoming_file');
    messenger.setMockMethodCallHandler(channel, (_) async => <String>[]);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  /// The file manager opens [path] in the running Buddy.
  Future<void> open(WidgetTester tester, String path) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'incoming_file',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('openFile', path),
        ),
        (_) {},
      );

  /// The quit question is on screen, and only one exists.
  void expectOneQuestion(String title) {
    expect(find.text(title), findsOneWidget);
    expect(find.byType(AlertDialog, skipOffstage: false), findsOneWidget);
  }

  backupTestWidgets(
    'REG-236 a backup opened over the question: the next quit shows it '
    'again, and Quit quits',
    (tester) async {
      final (fixture, llm) = await launch(tester);
      desktopInbox(tester);
      await startReply(tester, fixture, llm);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(question);

      final backup = File('${fixture.root.path}/Reply.bbk');
      await tester.runAsync(() async {
        await backup.writeAsString('BDY3');
        await open(tester, backup.path);
      });
      final restore = find.text('Restore ${backup.absolute.path}');
      await backupWait(tester, () => restore.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.text(question), findsNothing);

      // Also once the work has ended.
      await finishReply(tester, llm);
      await backupWait(tester, () => ActivityRegistry.instance.idle);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(question);
      await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
      await tester.pumpAndSettle();
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );

  /// A saved error raised while a quit question is open shows its pop-up
  /// above the question; tapping it opens the notification centre over the
  /// question (since 2026-11-13 the pop-up itself is the tap, not a View
  /// button). Returns whether the notice has been stored since: that
  /// write runs in the test's fake time, so a real-time wait (a reply's end,
  /// the fixture's teardown closing the database) must not start before it
  /// is done, or it waits on the database for good.
  Future<bool Function()> openPopUp(
    WidgetTester tester,
    BackupUiFixture fixture,
  ) async {
    final registry = ActivityRegistry.instance;
    var writing = false;
    var written = false;
    void watch() {
      final now = registry.running.contains(Activity.notifications);
      if (writing && !now) written = true;
      writing = now;
    }

    registry.addListener(watch);
    addTearDown(() => registry.removeListener(watch));
    fixture.container
        .read(notificationServiceProvider.notifier)
        .push('The search key was refused.', level: NotificationLevel.error);
    await tester.pump();
    await tester.pump();
    await tester.tap(find.text('The search key was refused.'));
    await tester.pumpAndSettle();
    expect(find.text('Notifications'), findsOneWidget);
    return () => written && !writing;
  }

  backupTestWidgets(
    'REG-236 a pop-up opened over the question: the next quit shows '
    'it again, and Quit quits',
    (tester) async {
      final (fixture, llm) = await launch(tester);
      await startReply(tester, fixture, llm);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(question);

      final stored = await openPopUp(tester, fixture);
      expect(find.text(question), findsNothing);
      await backupWait(tester, stored);

      // Also once the work has ended.
      await finishReply(tester, llm);
      await backupWait(tester, () => ActivityRegistry.instance.idle);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(question);
      await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
      await tester.pumpAndSettle();
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );

  backupTestWidgets(
    "REG-236 a pop-up opened over a backup's question: the next quit "
    'shows it again, and Cancel quits',
    (tester) async {
      final running = ValueNotifier(true);
      addTearDown(running.dispose);
      late ActivityToken backup;
      final (fixture, _) = await launch(
        tester,
        home: ValueListenableBuilder<bool>(
          valueListenable: running,
          builder: (_, busy, _) => BackupFlowScaffold(
            title: 'Back up',
            running: busy,
            onCancel: () {
              backup.release();
              running.value = false;
            },
            child: const Text('Working'),
          ),
        ),
      );
      backup = ActivityRegistry.instance.beginExclusive(Activity.backup)!;
      const cancelQuestion = 'Cancel this operation?';
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(cancelQuestion);

      // The notice is stored once the backup has ended.
      final stored = await openPopUp(tester, fixture);
      expect(find.text(cancelQuestion), findsNothing);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(cancelQuestion);
      await tester.tap(find.widgetWithText(FilledButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(running.value, isFalse);
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
      await backupWait(tester, stored);
    },
  );

  /// The red answer in the open question.
  Finder answer(String label) => find.descendant(
    of: find.byType(AlertDialog),
    matching: find.widgetWithText(FilledButton, label),
  );

  backupTestWidgets(
    'REG-247 a restore started on the page over the question: the next quit '
    "asks only the restore's question, and Cancel quits",
    (tester) async {
      final running = ValueNotifier(false);
      addTearDown(running.dispose);
      ActivityToken? restore;
      final (fixture, llm) = await launch(
        tester,
        // The real Restore page is a BackupFlowScaffold that is running
        // while it restores.
        backupPage: (state) => ValueListenableBuilder<bool>(
          valueListenable: running,
          builder: (_, busy, _) => BackupFlowScaffold(
            title: 'Restore',
            running: busy,
            onCancel: () {
              restore?.release();
              running.value = false;
            },
            child: Text('Restore ${state.extra}'),
          ),
        ),
      );
      desktopInbox(tester);
      await startReply(tester, fixture, llm);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(question);

      final backup = File('${fixture.root.path}/Reply.bbk');
      await tester.runAsync(() async {
        await backup.writeAsString('BDY3');
        await open(tester, backup.path);
      });
      final page = find.text('Restore ${backup.absolute.path}');
      await backupWait(tester, () => page.evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      expect(find.text(question), findsNothing);

      // The reply ends and the user starts the restore on that page.
      await finishReply(tester, llm);
      await backupWait(tester, () => ActivityRegistry.instance.idle);
      restore = ActivityRegistry.instance.beginExclusive(Activity.restore);
      running.value = true;
      await tester.pumpAndSettle();

      const cancelQuestion = 'Cancel this operation?';
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(cancelQuestion);
      expect(find.text(question, skipOffstage: false), findsNothing);
      await tester.tap(answer('Cancel'));
      await tester.pumpAndSettle();
      expect(running.value, isFalse);
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );

  // REG-245: a restore's Done restarts Buddy, replacing the navigator that
  // held a covered quit question; later quits ask afresh or quit.

  /// Buddy hosted as lib/main.dart hosts it: an [AppRestartScope] whose
  /// every scope gets a fresh router. Backup & restore's stand-in page has a
  /// restore's Done, which restarts the app.
  Future<BackupUiFixture> launchRestartable(WidgetTester tester) async {
    final routers = <GoRouter>[];
    // Registered first, so it runs after the fixture has taken the app down.
    addTearDown(() {
      for (final router in routers) {
        router.dispose();
      }
    });
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    GoRouter newRouter() => GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
        GoRoute(
          path: '/settings/backup',
          builder: (_, state) => Scaffold(
            body: Column(
              children: [
                Text('Restore ${state.extra}'),
                Builder(
                  builder: (context) => TextButton(
                    onPressed: () => AppRestartScope.restart(context),
                    child: const Text('Done'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        AppRestartScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(fixture.db),
            secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
            routerProvider.overrideWith((ref) {
              final router = newRouter();
              routers.add(router);
              return router;
            }),
          ],
          child: const BuddyApp(),
        ),
      );
      await tester.pump();
      // As in [launch]: finish the app's startup reads in real time.
      await fixture.db.customSelect('SELECT 1').get();
    });
    await backupWait(tester, () => ActivityRegistry.instance.idle);
    await tester.pumpAndSettle();
    return fixture;
  }

  /// Quits while work runs, opens a backup over the question, lets the work
  /// end and restarts Buddy from the page's Done.
  Future<void> restartOverQuestion(WidgetTester tester) async {
    final fixture = await launchRestartable(tester);
    desktopInbox(tester);
    final work = ActivityRegistry.instance.begin(Activity.chat);
    expect(await quit(tester), AppExitResponse.cancel);
    expectOneQuestion(question);

    final backup = File('${fixture.root.path}/Reply.bbk');
    await tester.runAsync(() async {
      await backup.writeAsString('BDY3');
      await open(tester, backup.path);
    });
    final page = find.text('Restore ${backup.absolute.path}');
    await backupWait(tester, () => page.evaluate().isNotEmpty);
    await tester.pumpAndSettle();

    work.release();
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Done'));
      await tester.pump();
    });
    await backupWait(tester, () => find.text('Home').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
  }

  backupTestWidgets(
    'REG-245 after a restart that dropped a covered question, a quit with '
    'nothing running quits',
    (tester) async {
      await restartOverQuestion(tester);
      expect(await quit(tester), AppExitResponse.exit);
      expect(find.byType(AlertDialog, skipOffstage: false), findsNothing);
    },
  );

  backupTestWidgets(
    'REG-245 after a restart that dropped a covered question, a quit while '
    'work runs asks once, and Quit quits',
    (tester) async {
      await restartOverQuestion(tester);
      ActivityRegistry.instance.begin(Activity.chat);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(question);
      expect(find.text(chatRunning), findsOneWidget);
      expect(await quit(tester), AppExitResponse.cancel);
      expectOneQuestion(question);
      await tester.tap(answer('Quit'));
      await tester.pumpAndSettle();
      expect(binding.exitRequests, [(AppExitType.required, 0)]);
    },
  );
}

class _HeldLlm extends Fake implements LlmService {
  final asked = Completer<void>();
  final reply = ScriptedStream<LlmStreamEvent>();
  late Future<void> sending;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    // The reply is held; the title asked for after it gets nothing.
    if (asked.isCompleted) return const Stream.empty();
    asked.complete();
    return reply.stream;
  }
}
