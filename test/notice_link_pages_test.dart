import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/network_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/returning_user_db.dart';

/// REG-320 A (owner, 2026-11-30): Call's "Options → Models" link in the
/// notification centre, opened over another page (a saved notice's pop-up
/// pushes the centre over whatever shows), closes the pages under the centre
/// one by one as Back would before Call opens. Each asks its own question;
/// where the user stays, they stay on that page and Call doesn't open. It
/// went to Call at once and dropped them all unasked.
void main() {
  for (final lang in ['en', 'zh']) {
    final l10n = lookupAppLocalizations(Locale(lang));

    Future<CallHarness> pumpApp(WidgetTester tester) async {
      final h = CallHarness(l10n: l10n);
      addTearDown(() async {
        h.container.dispose();
        await h.db.close();
      });
      // The widest phone bar, wide enough for Call's button (as in
      // call_options_link_test).
      tester.view.physicalSize = const Size(600, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.localesTestValue = [Locale(lang)];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      FlutterSecureStorage.setMockInitialValues({});
      await tester.runAsync(() => markPrivacyNoticeSeen(h.db));
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: const BuddyApp(),
        ),
      );
      await settle(tester, rounds: 5);
      h.container
          .read(notificationServiceProvider.notifier)
          .push(
            l10n.callErrorNoReplyModel,
            level: NotificationLevel.error,
            action: NotificationAction.callModels,
          );
      h.container.read(routerProvider).go('/settings');
      await settle(tester, rounds: 5);
      return h;
    }

    String location(CallHarness h) => h.container
        .read(routerProvider)
        .routerDelegate
        .currentConfiguration
        .uri
        .toString();

    NavigatorState rootNavigator(CallHarness h) => h.container
        .read(routerProvider)
        .routerDelegate
        .navigatorKey
        .currentState!;

    /// The centre pushed over what shows, as a saved notice's pop-up opens
    /// it, and its underlined Options → Models tapped.
    Future<void> followLink(WidgetTester tester, CallHarness h) async {
      unawaited(
        h.container.read(routerProvider).push('/settings/notifications'),
      );
      await settle(tester);
      expect(find.byType(NotificationsScreen), findsOneWidget);
      final semantics = tester.ensureSemantics();
      await tester.pump();
      tester.semantics.tap(
        find.semantics.byLabel(
          RegExp(
            RegExp.escape(
              l10n.notificationsLinkSemantics(
                lang == 'en' ? 'Options → Models' : '选项 → 模型',
                l10n.navCall,
              ),
            ),
          ),
        ),
      );
      semantics.dispose();
      await settle(tester);
    }

    /// Call shows with its Options sheet open on Models.
    bool callOptionsOpen() =>
        find.byType(DefaultTabController).evaluate().isNotEmpty &&
        find.text(l10n.callModels).evaluate().isNotEmpty;

    Finder inQuestion(String text) => find.descendant(
      of: find.byType(AlertDialog),
      matching: find.text(text),
    );

    testWidgets('$lang: Network with a change unsaved asks "Discard your '
        'changes?" first; Keep editing stays there, Discard goes on to '
        'Call', (tester) async {
      final h = await pumpApp(tester);
      unawaited(
        h.container.read(routerProvider).push(NetworkSettingsScreen.route),
      );
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'proxy.example');
      await settle(tester);

      await followLink(tester, h);
      expect(find.byType(NotificationsScreen), findsNothing);
      expect(find.text(l10n.networkDiscardTitle), findsOneWidget);
      expect(find.byType(NetworkSettingsScreen), findsOneWidget);
      expect(location(h), isNot('/call'));

      await tester.tap(inQuestion(l10n.actionKeepEditing));
      await settle(tester);
      expect(find.byType(NetworkSettingsScreen), findsOneWidget);
      expect(find.text('proxy.example'), findsOneWidget);
      expect(location(h), isNot('/call'));
      expect(callOptionsOpen(), isFalse, reason: "Call doesn't open");

      await followLink(tester, h);
      await tester.tap(inQuestion(l10n.networkDiscard));
      await settle(tester);
      expect(find.byType(NetworkSettingsScreen), findsNothing);
      expect(location(h), '/call');
      expect(callOptionsOpen(), isTrue);
      expect(rootNavigator(h).canPop(), isFalse);
    });

    testWidgets('$lang: an agent edited unsaved over Settings › Agents asks '
        '"Save changes?"; Discard closes it and Agents, then Call opens', (
      tester,
    ) async {
      final h = await pumpApp(tester);
      unawaited(h.container.read(routerProvider).push('/settings/agents'));
      await settle(tester);
      unawaited(
        rootNavigator(h).push(
          MaterialPageRoute<void>(builder: (_) => const AgentEditorScreen()),
        ),
      );
      await settle(tester);
      await tester.enterText(find.byType(TextField).first, 'Trip planner');
      await settle(tester);

      await followLink(tester, h);
      expect(find.text(l10n.agentUnsavedTitle), findsOneWidget);
      expect(location(h), isNot('/call'));
      await tester.tap(inQuestion(l10n.agentDiscard));
      await settle(tester);
      expect(find.byType(AgentEditorScreen), findsNothing);
      expect(location(h), '/call');
      expect(callOptionsOpen(), isTrue);
      expect(rootNavigator(h).canPop(), isFalse);
    });

    testWidgets('$lang: a running backup asks "Cancel this operation?"; Keep '
        'going stays with it running, Cancel stops it, then Call opens', (
      tester,
    ) async {
      final h = await pumpApp(tester);
      final backup = GlobalKey<_BackupPageState>();
      unawaited(
        rootNavigator(h).push(
          MaterialPageRoute<void>(builder: (_) => _BackupPage(key: backup)),
        ),
      );
      await settle(tester);

      await followLink(tester, h);
      expect(find.text(l10n.backupCancelWork), findsOneWidget);
      await tester.tap(inQuestion(l10n.backupKeepGoing));
      await settle(tester);
      expect(find.byType(_BackupPage), findsOneWidget);
      expect(backup.currentState!.cancels, 0);
      expect(backup.currentState!.running, isTrue);
      expect(callOptionsOpen(), isFalse, reason: "Call doesn't open");

      await followLink(tester, h);
      await tester.tap(inQuestion(l10n.backupImportCancel));
      await settle(tester);
      expect(find.byType(_BackupPage), findsNothing);
      expect(location(h), '/call');
      expect(callOptionsOpen(), isTrue);
    });

    testWidgets('$lang: a finished restore keeps its Done page, and Call '
        "doesn't open", (tester) async {
      final h = await pumpApp(tester);
      unawaited(
        rootNavigator(h).push(
          MaterialPageRoute<void>(
            builder: (_) => const _BackupPage(running: false, done: true),
          ),
        ),
      );
      await settle(tester);

      await followLink(tester, h);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(_BackupPage), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(callOptionsOpen(), isFalse);
      expect(location(h), isNot('/call'));
    });
  }

  // The importer of a file shared to Buddy (its backup page here) ends when
  // its page closes; the link closes it, so the next shared file opens.
  // Going to Call removed its page without closing it: nothing shared later
  // showed until Buddy restarted.
  testWidgets('a shared file\'s import ends as the link closes its page, so '
      'the next shared file opens', (tester) async {
    const channel = MethodChannel('incoming_file');
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    void share(String path) => unawaited(
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'incoming_file',
        const StandardMethodCodec().encodeMethodCall(
          MethodCall('openFile', path),
        ),
        (_) {},
      ),
    );
    Future<void> run({int frames = 10}) async {
      for (var frame = 0; frame < frames; frame++) {
        await tester.pump(const Duration(milliseconds: 10));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
    }

    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('notice-link-incoming-'),
    ))!;
    addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
    final backup = File('${root.path}/incoming/b1/shared.bbk');
    final skill = File('${root.path}/incoming/s1/Plain words.md');
    await tester.runAsync(() async {
      await backup.parent.create(recursive: true);
      await backup.writeAsString('BDY3 fixture');
      await skill.parent.create(recursive: true);
      await skill.writeAsString(
        '---\nname: Plain words\ndescription: Short.\n---\nWrite plainly.\n',
      );
    });
    final AppDatabase db = (await tester.runAsync(returningUserDatabase))!;
    addTearDown(db.close);
    late BuildContext backupPage;
    // Stand-ins for Chat, Call and Back up & restore's page.
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Chat')),
        ),
        GoRoute(
          path: '/call',
          builder: (_, _) => const Scaffold(body: Text('Call')),
        ),
        GoRoute(
          path: '/settings/backup',
          builder: (context, state) {
            backupPage = context;
            return Scaffold(body: Text('Backup ${state.extra}'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        routerProvider.overrideWithValue(router),
      ],
    );
    addTearDown(container.dispose);
    try {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BuddyApp(),
        ),
      );
      await run();

      share(backup.path);
      for (var i = 0; i < 200; i++) {
        if (find.text('Backup ${backup.path}').evaluate().isNotEmpty) break;
        await run(frames: 1);
      }
      expect(find.text('Backup ${backup.path}'), findsOneWidget);

      openNoticeLink(backupPage, NotificationAction.callModels.location);
      await run(frames: 80);
      expect(find.text('Call'), findsOneWidget);
      expect(find.textContaining('Backup'), findsNothing);
      expect(container.read(incomingFileProvider), isNull);

      share(skill.path);
      await run(frames: 100);
      expect(
        find.byType(AlertDialog),
        findsOneWidget,
        reason: "the shared skill's Import confirmation shows",
      );
      await tester.pumpWidget(const SizedBox.shrink());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

/// A Back up or Restore page: running until cancelled, which stops it a
/// moment later as the real ones do once cleaned up; or a finished restore's
/// Done page, which may not be left.
class _BackupPage extends StatefulWidget {
  const _BackupPage({super.key, this.running = true, this.done = false});

  final bool running;
  final bool done;

  @override
  State<_BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<_BackupPage> {
  late bool running = widget.running;
  var cancels = 0;

  @override
  Widget build(BuildContext context) => BackupFlowScaffold(
    title: 'Back up',
    running: running,
    canLeave: !widget.done,
    onCancel: () {
      cancels++;
      unawaited(
        Future<void>.delayed(const Duration(milliseconds: 300), () {
          if (mounted) setState(() => running = false);
        }),
      );
    },
    child: Text(widget.done ? 'Done' : 'Backing up'),
  );
}

Future<void> settle(WidgetTester tester, {int rounds = 30}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 100));
  }
}
