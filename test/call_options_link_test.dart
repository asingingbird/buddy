import 'dart:async';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/app/shell.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/tools/tool_hub_return.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/nav/nav_config_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/returning_user_db.dart';

/// CALL-51: Call's "No model is set to reply" and "The model returned no
/// reply" notices name Options → Models; that phrase is a link that opens
/// Call's Options sheet on its Models tab.
void main() {
  AppNotification notice(String message, {NotificationAction? action}) =>
      AppNotification(
        id: 1,
        message: message,
        level: NotificationLevel.error,
        at: DateTime(2026, 11, 21),
        action: action,
      );

  for (final (lang, phrase) in [
    ('en', 'Options → Models'),
    ('zh', '选项 → 模型'),
  ]) {
    final l10n = lookupAppLocalizations(Locale(lang));
    for (final message in [
      l10n.callErrorNoReplyModel,
      l10n.callErrorEmptyReply,
    ]) {
      // A notice saved before CALL-51 has no destination: it finds the
      // phrase all the same.
      for (final action in [NotificationAction.callModels, null]) {
        test('$lang "${message.substring(0, 12)}…" '
            '${action == null ? 'saved before' : 'raised now'}: '
            '$phrase opens Call\'s Options on Models', () {
          final link = noticeLink(notice(message, action: action))!;
          expect(link.range.textInside(message), phrase);
          expect(link.route, '/call?options=models');
        });
      }
    }
  }

  test('the destination survives a restart', () {
    final saved = notice('x', action: NotificationAction.callModels);
    expect(
      AppNotification.fromJson(saved.toJson())!.action,
      NotificationAction.callModels,
    );
    expect(NotificationAction.callModels.location, '/call?options=models');
  });

  test('a call with no reply model raises the notice with its link', () async {
    final h = CallHarness();
    addTearDown(h.dispose);
    await h.container.read(callReplyModelRefProvider.notifier).set(null);
    await h.ctl.start(language: 'en');
    final saved = h.container.read(notificationServiceProvider).single;
    expect(
      saved.message,
      lookupAppLocalizations(const Locale('en')).callErrorNoReplyModel,
    );
    expect(saved.action, NotificationAction.callModels);
  });

  group('/call?options=models', () {
    final en = lookupAppLocalizations(const Locale('en'));

    Future<CallHarness> pumpApp(
      WidgetTester tester, {
      List<Override> overrides = const [],
    }) async {
      final h = CallHarness(l10n: en, overrides: overrides);
      addTearDown(() async {
        h.container.dispose();
        await h.db.close();
      });
      // The widest phone bar: wide enough for Call's button beside Chat,
      // Draw, Tools and Settings with the test font's square letters.
      tester.view.physicalSize = const Size(600, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.localesTestValue = [const Locale('en')];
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
      return h;
    }

    String location(CallHarness h) => h.container
        .read(routerProvider)
        .routerDelegate
        .currentConfiguration
        .uri
        .toString();

    /// The Options sheet, on its Models tab.
    void expectOptionsOnModels(WidgetTester tester) {
      final tabs = find.byType(DefaultTabController);
      expect(tabs, findsOneWidget);
      expect(
        DefaultTabController.of(tester.element(find.byType(TabBarView))).index,
        0,
      );
      expect(find.text(en.callModels), findsWidgets);
    }

    testWidgets('from another tab: Call opens with its Options on Models, '
        'no call started, and the link\'s query gone', (tester) async {
      final h = await pumpApp(tester);
      expect(
        shellNavOf(
          tester.element(find.byType(ShellBranchBackScope).first),
        )!.barToolIds,
        contains('call'),
        reason: 'Call is a bar button',
      );
      h.container.read(routerProvider).go('/call?options=models');
      await settle(tester);
      expectOptionsOnModels(tester);
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0, reason: 'no call started');
      expect(location(h), '/call');
    });

    testWidgets('back on a Call tab left idle, the link opens them and starts '
        'no call, though a model is set by then', (tester) async {
      final h = await pumpApp(tester);
      final router = h.container.read(routerProvider);
      final reply = h.container.read(callReplyModelRefProvider.notifier);
      // Call visited with no reply model: it couldn't start, and stays idle.
      await tester.runAsync(() => reply.set(null));
      router.go('/call');
      await settle(tester);
      expect(h.state.phase, CallPhase.idle);
      expect(h.state.turns, isEmpty);
      router.go('/');
      await settle(tester);
      await tester.runAsync(() => reply.set('test/reply'));
      router.go('/call?options=models');
      await settle(tester);
      expectOptionsOnModels(tester);
      expect(h.state.phase, CallPhase.idle);
      expect(h.speech.listens, 0, reason: 'no call started');
    });

    testWidgets('the notification centre\'s underlined Options → Models '
        'goes to Call with its Options on Models', (tester) async {
      final h = await pumpApp(tester);
      h.container
          .read(notificationServiceProvider.notifier)
          .push(
            en.callErrorNoReplyModel,
            level: NotificationLevel.error,
            action: NotificationAction.callModels,
          );
      final router = h.container.read(routerProvider);
      router.go('/settings');
      await settle(tester, rounds: 5);
      unawaited(router.push('/settings/notifications'));
      await settle(tester);
      // The underlined phrase, as a screen reader names and taps it.
      final semantics = tester.ensureSemantics();
      await tester.pump();
      tester.semantics.tap(
        find.semantics.byLabel(
          RegExp(
            RegExp.escape(
              en.notificationsLinkSemantics('Options → Models', en.navCall),
            ),
          ),
        ),
      );
      await settle(tester);
      expectOptionsOnModels(tester);
      expect(location(h), '/call');
      expect(h.speech.listens, 0, reason: 'no call started');
      semantics.dispose();
    });

    // REG-309: Call off the bar is a page over Tools; the link opens it
    // there, with its Back to Tools, as every link to such a tool does.
    for (final (name, config, straight) in [
      // Settings › Navigation bar says so: the centre goes there at once.
      ('taken off the bar', _CallOffBar.new, true),
      // Only the bar's width says so: Call's tab passes the link on.
      ('on a bar too narrow for it', _CallOverflowed.new, false),
    ]) {
      testWidgets('Call $name: the centre\'s link opens Options on its page '
          'over Tools, and Back returns to Tools', (tester) async {
        final h = await pumpApp(
          tester,
          overrides: [navConfigProvider.overrideWith(config)],
        );
        h.container
            .read(notificationServiceProvider.notifier)
            .push(
              en.callErrorNoReplyModel,
              level: NotificationLevel.error,
              action: NotificationAction.callModels,
            );
        final router = h.container.read(routerProvider);
        router.go('/tools');
        await settle(tester, rounds: 5);
        expect(
          shellNavOf(tester.element(find.byType(ToolsHubScreen)))!.barToolIds,
          isNot(contains('call')),
          reason: 'Call is no bar button',
        );
        router.go('/settings');
        await settle(tester, rounds: 5);
        unawaited(router.push('/settings/notifications'));
        await settle(tester);
        final semantics = tester.ensureSemantics();
        await tester.pump();
        tester.semantics.tap(
          find.semantics.byLabel(
            RegExp(
              RegExp.escape(
                en.notificationsLinkSemantics('Options → Models', en.navCall),
              ),
            ),
          ),
        );
        // The centre closes first, as Back would (REG-320 A); then the
        // link goes, straight to the page or through Call's tab.
        for (var i = 0; i < 10 && location(h) == '/settings'; i++) {
          await tester.pump();
        }
        expect(
          Uri.parse(location(h)).path,
          straight ? hubToolLocation('call') : '/call',
        );
        await settle(tester);
        semantics.dispose();
        expectOptionsOnModels(tester);
        expect(h.speech.listens, 0, reason: 'no call started');
        await tester.tapAt(const Offset(195, 40));
        await settle(tester);
        expect(find.byType(DefaultTabController), findsNothing);
        expect(location(h), hubToolLocation('call'));
        expect(find.byType(ToolBackButton), findsOneWidget);
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(location(h), '/tools');
      });
    }

    testWidgets('with Call already showing, the same link opens them again', (
      tester,
    ) async {
      final h = await pumpApp(tester);
      final router = h.container.read(routerProvider);
      router.go('/call?options=models');
      await settle(tester);
      expectOptionsOnModels(tester);
      // Closed, then the notice's link once more.
      await tester.tapAt(const Offset(195, 40));
      await settle(tester);
      expect(find.byType(DefaultTabController), findsNothing);
      router.go('/call?options=models');
      await settle(tester);
      expectOptionsOnModels(tester);
      expect(location(h), '/call');
    });
  });
}

/// Call taken off the bar in Settings › Navigation bar.
class _CallOffBar extends NavConfigNotifier {
  @override
  NavConfig build() => const NavConfig(
    visible: ['chat', 'draw', 'settings'],
    hidden: [
      'call',
      'translate',
      'ocr',
      'weather',
      'summarize',
      'dictionary',
      'convert',
      'workshop',
    ],
  );
}

/// Call on the bar, but after more tools than a phone's bar has room for.
class _CallOverflowed extends NavConfigNotifier {
  @override
  NavConfig build() => const NavConfig(
    visible: [
      'chat',
      'draw',
      'translate',
      'ocr',
      'weather',
      'summarize',
      'call',
      'settings',
    ],
    hidden: ['dictionary', 'convert', 'workshop'],
  );
}

Future<void> settle(WidgetTester tester, {int rounds = 30}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump(const Duration(milliseconds: 100));
  }
}
