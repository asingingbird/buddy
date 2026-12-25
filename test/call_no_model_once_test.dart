import 'dart:math' as math;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart' show ProviderKind;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart'
    show noticeLink, remedyLinkIn;
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart'
    show ScrollableModelBar;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/returning_user_db.dart';

/// Call's "No model is set to reply" (owner, 2026-11-24): the notification
/// once per app run, however often Call is opened again; the same words
/// above the circle every time, centred, their "Options → Models" opening
/// Options on its Models tab as the notification's link does.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  // No dedupe window: only the once-per-run rule may hold a repeat back.
  final noWindow = notificationDedupeWindowProvider.overrideWithValue(
    Duration.zero,
  );

  group('a notice raised once per run', () {
    test('comes once per key, whatever the dedupe window; another key and '
        'an ordinary repeat still come; a fresh app raises it again', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      ProviderContainer app() {
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db), noWindow],
        );
        addTearDown(container.dispose);
        return container;
      }

      final first = app();
      final sink = first.read(notificationServiceProvider.notifier);
      bool once(String key) => sink.push(
        'once $key',
        level: NotificationLevel.error,
        dedupeKey: key,
        oncePerRun: true,
      );
      expect(once('a'), isTrue);
      expect(once('a'), isFalse);
      expect(once('a'), isFalse);
      expect(once('b'), isTrue);
      expect(
        sink.push('plain', level: NotificationLevel.error, dedupeKey: 'a'),
        isTrue,
        reason: 'only a notice raised once per run is held to it',
      );
      expect(first.read(notificationServiceProvider).map((n) => n.message), [
        'plain',
        'once b',
        'once a',
      ]);

      // A restart: a fresh provider scope.
      expect(
        app()
            .read(notificationServiceProvider.notifier)
            .push(
              'once a',
              level: NotificationLevel.error,
              dedupeKey: 'a',
              oncePerRun: true,
            ),
        isTrue,
      );
      await pumpEventQueue();
    });

    // SET-47 line 3 (owner, 2026-11-24, A): each run shows the pop-up
    // again, but the centre keeps one saved copy: the new one replaces the
    // copy restored from the last run, whether the notice is raised after
    // the saved list is restored or while it still is.
    for (final early in [false, true]) {
      test('a restart shows it again but keeps one saved copy '
          '(${early ? 'raised while the saved list is restored' : 'raised '
                    'after it is restored'})', () async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        for (var run = 1; run <= 3; run++) {
          final container = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db), noWindow],
          );
          final sink = container.read(notificationServiceProvider.notifier);
          if (!early) await pumpEventQueue();
          bool once() => sink.push(
            'once a run',
            level: NotificationLevel.error,
            dedupeKey: 'once.a',
            oncePerRun: true,
          );
          sink.push('another', dedupeKey: 'other.$run');
          expect(once(), isTrue, reason: 'run $run: shown again');
          expect(sink.pendingToast?.notice.message, 'once a run');
          expect(once(), isFalse, reason: 'run $run: once a run');
          await pumpEventQueue();
          final saved = container.read(notificationServiceProvider);
          expect(
            saved.where((n) => n.message == 'once a run'),
            hasLength(1),
            reason: 'run $run',
          );
          expect(
            saved.where((n) => n.message == 'another'),
            hasLength(run),
            reason: 'run $run: other notices are kept as ever',
          );
          container.dispose();
          await pumpEventQueue();
        }
      });
    }
  });

  group('Call with no reply model', () {
    List<AppNotification> noModelNotices(CallHarness h) => h.container
        .read(notificationServiceProvider)
        .where((n) => n.message == en.callErrorNoReplyModel)
        .toList();

    test('says so above the circle every time, and in a notification '
        'only the first time this run, even after Call is closed', () async {
      final h = CallHarness(l10n: en, overrides: [noWindow]);
      addTearDown(h.dispose);
      await h.container.read(callReplyModelRefProvider.notifier).set(null);

      await h.ctl.start(language: 'en');
      expect(h.state.error, en.callErrorNoReplyModel);
      expect(noModelNotices(h), hasLength(1));
      expect(noModelNotices(h).single.action, NotificationAction.callModels);

      // Back to Call, again and again.
      for (var visit = 0; visit < 3; visit++) {
        await h.ctl.start(language: 'en');
        expect(h.state.error, en.callErrorNoReplyModel, reason: '$visit');
      }
      // Call's controller rebuilt, and gone and made anew in the same app
      // (a scope of its own disposed), as closing Call may do one day: the
      // app's notifications outlive it.
      h.container.invalidate(callProvider);
      await h.ctl.start(language: 'en');
      for (var page = 0; page < 2; page++) {
        final scope = ProviderContainer(
          parent: h.container,
          overrides: [callProvider.overrideWith(CallController.new)],
        );
        final call = scope.read(callProvider.notifier);
        expect(call, isNot(same(h.ctl)));
        await call.start(language: 'en');
        expect(scope.read(callProvider).error, en.callErrorNoReplyModel);
        await call.stop();
        scope.dispose();
      }
      expect(noModelNotices(h), hasLength(1));
      expect(h.llm.calls, isEmpty, reason: 'nothing sent');
    });

    // CALL-52 line 1: the error says no model is set; once one is, it no
    // longer does, and the idle call waits for a tap as ever.
    test('a reply model chosen afterwards takes the error away, starting no '
        'call', () async {
      final h = CallHarness(l10n: en, overrides: [noWindow]);
      addTearDown(h.dispose);
      final reply = h.container.read(callReplyModelRefProvider.notifier);
      await reply.set(null);
      await h.ctl.start(language: 'en');
      expect(h.state.error, en.callErrorNoReplyModel);
      await reply.set('test/reply');
      await pumpEventQueue();
      expect(h.state.error, isNull);
      expect(h.state.phase, CallPhase.idle);
      expect(h.state.active, isFalse);
      expect(h.speech.listens, 0, reason: 'no call started');
      expect(h.llm.calls, isEmpty);
      // Taken away again: the next start says so again, the notification
      // still once a run.
      await reply.set(null);
      await h.ctl.start(language: 'en');
      expect(h.state.error, en.callErrorNoReplyModel);
      expect(noModelNotices(h), hasLength(1));
    });

    test('Chat\'s model chosen afterwards, which Call follows, takes the '
        'error away too', () async {
      final h = CallHarness(l10n: en, overrides: [noWindow]);
      addTearDown(h.dispose);
      await h.container.read(callReplyModelRefProvider.notifier).set(null);
      await h.ctl.start(language: 'en');
      expect(h.state.error, en.callErrorNoReplyModel);
      h.container.read(chatControllerProvider.notifier).setModel('test/reply');
      await pumpEventQueue();
      expect(h.state.error, isNull);
      expect(h.speech.listens, 0, reason: 'no call started');
    });

    // REG-312.1 A (owner, 2026-11-25): with no chat model set up, Free
    // talk's notice says so and links Settings → Providers & models, once a
    // run, a notice of its own. Since the owner's 2026-11-26 answer Free
    // talk talks only with a model chosen for it: the Call screen says why
    // it doesn't start, from its options, so the call holds no error, and
    // Chat's model doesn't start it. Tutor levels are unchanged.
    test('at Free talk with no model set up its notice says to add one in '
        'Settings → Providers & models, once a run; a tutor level keeps its '
        'own', () async {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(
        en.callErrorNoModelFreeTalk,
        'Free talk has no model to reply with. Add one in Settings → '
        'Providers & models.',
      );
      expect(zh.callErrorNoModelFreeTalk, '自由对话没有可用于回复的模型。请在“设置 → 服务商与模型”中添加。');
      for (final (l10n, phrase) in [
        (en, 'Settings → Providers & models'),
        (zh, '设置 → 服务商与模型'),
      ]) {
        final link = remedyLinkIn(l10n.callErrorNoModelFreeTalk, [
          NotificationAction.providers.location,
        ])!;
        expect(link.range.textInside(l10n.callErrorNoModelFreeTalk), phrase);
        expect(link.route, '/settings/providers');
      }

      final h = CallHarness(l10n: en, overrides: [noWindow]);
      addTearDown(h.dispose);
      await h.container.read(callReplyModelRefProvider.notifier).set(null);
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      List<AppNotification> notices(String message) => h.container
          .read(notificationServiceProvider)
          .where((n) => n.message == message)
          .toList();
      for (var visit = 0; visit < 3; visit++) {
        await h.ctl.start(language: 'en');
        expect(h.state.error, isNull, reason: '$visit');
        expect(h.state.active, isFalse, reason: '$visit');
      }
      final notice = notices(en.callErrorNoModelFreeTalk).single;
      expect(notice.action, NotificationAction.providers);
      expect(noticeLink(notice)!.route, '/settings/providers');
      expect(notices(en.callErrorNoReplyModel), isEmpty);

      await h.container
          .read(callLevelProvider.notifier)
          .set(CallLevel.intermediate);
      await h.ctl.start(language: 'en');
      expect(h.state.error, en.callErrorNoReplyModel);
      expect(
        notices(en.callErrorNoReplyModel).single.action,
        NotificationAction.callModels,
      );

      // Chat's model, as adding one sets it, starts no Free talk call.
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await h.ctl.start(language: 'en');
      expect(h.state.error, isNull);
      h.container.read(chatControllerProvider.notifier).setModel('test/reply');
      await pumpEventQueue();
      await h.ctl.start(language: 'en');
      expect(h.state.active, isFalse);
      expect(h.speech.listens, 0, reason: 'no call started');
      expect(h.llm.calls, isEmpty);
      expect(notices(en.callErrorNoModelFreeTalk), hasLength(1));
    });

    test('after a restart, the notification comes once again', () async {
      for (var run = 0; run < 2; run++) {
        final h = CallHarness(l10n: en, overrides: [noWindow]);
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.start(language: 'en');
        await h.ctl.start(language: 'en');
        expect(noModelNotices(h), hasLength(1), reason: 'run $run');
        await h.dispose();
      }
    });
  });

  group('on the Call screen', () {
    Future<CallHarness> pumpApp(
      WidgetTester tester, {
      CallLevel level = CallLevel.intermediate,
      bool chatModel = false,
    }) async {
      final h = CallHarness(l10n: en, overrides: [noWindow]);
      addTearDown(() async {
        h.container.dispose();
        await h.db.close();
      });
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.localesTestValue = [const Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      FlutterSecureStorage.setMockInitialValues({});
      await tester.runAsync(() => markPrivacyNoticeSeen(h.db));
      await tester.runAsync(() async {
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.container.read(callLevelProvider.notifier).set(level);
        if (chatModel) {
          final repo = ProviderRepo(h.db);
          await repo.upsertProvider(
            const ent.Provider(
              id: 'test',
              name: 'Test',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.invalid/v1',
              keyRef: 'test.key',
            ),
          );
          await repo.upsertModel(
            const ent.Model(
              id: 'reply',
              providerId: 'test',
              apiName: 'reply-model',
              displayName: 'Reply',
            ),
          );
        }
      });
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: h.container,
          child: const BuddyApp(),
        ),
      );
      await settle(tester, rounds: 5);
      return h;
    }

    testWidgets('leaving Call and coming back: one notification, the error '
        'above the circle each time', (tester) async {
      final h = await pumpApp(tester);
      final router = h.container.read(routerProvider);
      for (var visit = 0; visit < 3; visit++) {
        router.go('/call');
        await settle(tester);
        expect(
          tester.widget<LinkedText>(find.byType(LinkedText)).text,
          en.callErrorNoReplyModel,
          reason: 'visit $visit',
        );
        router.go('/');
        await settle(tester);
      }
      expect(
        h.container
            .read(notificationServiceProvider)
            .where((n) => n.message == en.callErrorNoReplyModel),
        hasLength(1),
      );
    });

    testWidgets('the error is centred, and its Options → Models opens '
        'Options on Models, starting no call', (tester) async {
      final h = await pumpApp(tester);
      h.container.read(routerProvider).go('/call');
      await settle(tester);
      final text = find.byType(LinkedText);
      expect(text, findsOneWidget);
      expect(
        tester
            .widget<LinkedText>(text)
            .link!
            .textInside(en.callErrorNoReplyModel),
        'Options → Models',
      );
      // Icon and text centred together: as far from either side.
      final rich = find.descendant(of: text, matching: find.byType(RichText));
      final box = tester.getRect(rich);
      final icon = tester.getRect(find.byIcon(AppIcons.statusError));
      expect(icon.left, moreOrLessEquals(390 - box.right, epsilon: 0.5));
      // The text as wide as its longest line, each line starting beside
      // the icon.
      final paragraph = tester.renderObject<RenderParagraph>(rich);
      final drawn = paragraph.text.toPlainText(includeSemanticsLabels: false);
      final lines = <double, ({double left, double right})>{};
      // Word by word: a line's trailing space has a box too.
      for (final b in [
        for (final word in RegExp(r'[^\s\u00a0]+').allMatches(drawn))
          ...paragraph.getBoxesForSelection(
            TextSelection(baseOffset: word.start, extentOffset: word.end),
          ),
      ]) {
        final line = lines[b.top.roundToDouble()];
        lines[b.top.roundToDouble()] = line == null
            ? (left: b.left, right: b.right)
            : (
                left: math.min(line.left, b.left),
                right: math.max(line.right, b.right),
              );
      }
      expect(lines.length, greaterThan(1), reason: 'wrapped on a phone');
      expect(
        lines.values.map((l) => l.right - l.left).reduce(math.max),
        moreOrLessEquals(box.width, epsilon: 1),
      );
      for (final line in lines.values) {
        expect(line.left, moreOrLessEquals(0, epsilon: 0.5));
      }
      // Its lines as even as the words let them be: no full line over a
      // lone word or two.
      final widths = [for (final l in lines.values) l.right - l.left];
      expect(
        widths.reduce(math.min) / widths.reduce(math.max),
        greaterThan(0.5),
        reason: '$widths',
      );

      // Tapped as a screen reader names it.
      final semantics = tester.ensureSemantics();
      await tester.pump();
      tester.semantics.tap(
        find.semantics.byLabel(
          RegExp(
            RegExp.escape(
              en.notificationsLinkSemantics('Options → Models', en.chatOptions),
            ),
          ),
        ),
      );
      await settle(tester);
      expect(find.byType(DefaultTabController), findsOneWidget);
      expect(
        DefaultTabController.of(tester.element(find.byType(TabBarView))).index,
        0,
        reason: 'on Models',
      );
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0, reason: 'no call started');
      semantics.dispose();
    });

    // Owner, 2026-11-26: Free talk talks only with a model chosen for it.
    // With no model set up at all it shows Chat's own message where the
    // conversation goes, whose Providers & models opens that page (the
    // remedy of REG-312.1 A), and nothing starts.
    testWidgets("at Free talk with no model set up, Chat's message's "
        'Providers & models opens that page, starting no call', (tester) async {
      final h = await pumpApp(tester, level: CallLevel.free);
      h.container.read(routerProvider).go('/call');
      await settle(tester);
      expect(find.text(en.chatNoProviderTitle), findsOneWidget);
      expect(find.byType(LinkedText), findsNothing, reason: 'no error line');
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0, reason: 'no call started');
      await tester.tap(find.byType(ModelSetupButton));
      await settle(tester);
      // Pushed over Call, as the notification centre opens it.
      expect(find.byType(ProvidersScreen), findsOneWidget);
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0, reason: 'no call started');
      expect(h.llm.calls, isEmpty);
    });

    // With a chat model set up, Chat has it, but Free talk doesn't follow
    // it: it asks for a model in its top bar, and the one picked there
    // starts the call, as opening Call does.
    testWidgets('at Free talk with a chat model but none chosen for it, Call '
        'asks for one in the top bar; one picked there starts the call', (
      tester,
    ) async {
      final h = await pumpApp(tester, level: CallLevel.free, chatModel: true);
      final router = h.container.read(routerProvider);
      // Chat picks its model when it shows.
      router.go('/');
      await settle(tester);
      expect(h.container.read(chatControllerProvider).modelRef, 'test/reply');
      router.go('/call');
      await settle(tester);
      expect(find.text(en.toolErrorNoModel), findsOneWidget);
      expect(find.text(en.modelSelect), findsOneWidget);
      expect(find.text('Reply'), findsNothing);
      expect(h.state.active, isFalse);
      expect(h.speech.listens, 0, reason: 'no call started');
      expect(h.llm.calls, isEmpty);

      await tester.tap(find.byType(ScrollableModelBar));
      await settle(tester, rounds: 10);
      await tester.tap(
        find.descendant(
          of: find.byType(ModelPickerSheet),
          matching: find.text('Reply'),
        ),
      );
      await settle(tester);
      expect(find.byType(ModelPickerSheet), findsNothing);
      expect(find.text(en.toolErrorNoModel), findsNothing);
      expect(h.state.active, isTrue);
      expect(h.state.freeTalk, isTrue);
      expect(h.speech.listens, greaterThan(0));
    });

    testWidgets('a reply model chosen through the error\'s link takes the '
        'error off the screen', (tester) async {
      final h = await pumpApp(tester);
      h.container.read(routerProvider).go('/call');
      await settle(tester);
      // The error under the conversation and its toast.
      expect(find.text(en.callErrorNoReplyModel), findsNWidgets(2));
      expect(
        find.byWidgetPredicate(
          (w) => w is LinkedText && w.text == en.callErrorNoReplyModel,
        ),
        findsOneWidget,
      );
      final semantics = tester.ensureSemantics();
      await tester.pump();
      tester.semantics.tap(
        find.semantics.byLabel(
          RegExp(
            RegExp.escape(
              en.notificationsLinkSemantics('Options → Models', en.chatOptions),
            ),
          ),
        ),
      );
      await settle(tester);
      semantics.dispose();
      expect(find.byType(DefaultTabController), findsOneWidget);
      // What the Reply model row's picker does.
      await tester.runAsync(
        () => h.container
            .read(callReplyModelRefProvider.notifier)
            .set('test/reply'),
      );
      await settle(tester, rounds: 5);
      await tester.tapAt(const Offset(195, 40));
      await settle(tester);
      expect(find.byType(DefaultTabController), findsNothing);
      expect(h.state.error, isNull);
      expect(find.text(en.callErrorNoReplyModel), findsNothing);
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0, reason: 'no call started');
    });
  });
}

Future<void> settle(WidgetTester tester, {int rounds = 30}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 100));
  }
}
