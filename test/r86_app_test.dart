import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Streams a reply in 20 parts, 200 ms apart, and titles the chat at once.
class _SlowLlm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      yield TextDelta('part$i ');
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// MINSIZE-1 A (owner, 2026-11-19): below the least window, a view asks
/// for a larger one and covers Buddy, which keeps everything it holds.
///
/// The real app and shell, with a model that can use tools; the fonts a phone
/// draws with (support/real_fonts.dart).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    FakeViewPadding padding = FakeViewPadding.zero,
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        extraHeaders: {},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-test',
        displayName: 'GPT Test',
        caps: ent.ModelCapabilities(tools: true),
        tagIds: [],
      ),
    );
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        speechServiceProvider.overrideWithValue(TestSpeech(db)),
        llmServiceProvider.overrideWithValue(_SlowLlm()),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: c, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    return c;
  }

  Future<void> resize(
    WidgetTester tester,
    Size size, {
    FakeViewPadding? padding,
  }) async {
    tester.view.physicalSize = size;
    if (padding != null) {
      tester.view.padding = padding;
      tester.view.viewPadding = padding;
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  Future<void> go(WidgetTester tester, ProviderContainer c, String to) async {
    c.read(routerProvider).go(to);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(seconds: 1));
  }

  /// Frames enough for a route or a dialog to arrive, where something keeps
  /// animating (Call's circle, a provider's loading) and nothing settles.
  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  final view = find.text(_en.windowTooSmallTitle);

  group('MINSIZE-1 A: the least size of Buddy\'s own area', () {
    // (window, system bars, too small?)
    const cases = [
      // 320 wide.
      (Size(319, 800), EdgeInsets.zero, true),
      (Size(320, 800), EdgeInsets.zero, false),
      (Size(344, 800), EdgeInsets.only(left: 24), false),
      (Size(343, 800), EdgeInsets.only(left: 24), true),
      // 400 tall with the bottom bar (600 wide or less).
      (Size(360, 399), EdgeInsets.zero, true),
      (Size(360, 400), EdgeInsets.zero, false),
      (Size(360, 424), EdgeInsets.only(top: 24), false),
      (Size(360, 424), EdgeInsets.only(top: 25), true),
      (Size(600, 399), EdgeInsets.zero, true),
      // 296 beside the side rail (wider than 600): the switch at 600.
      (Size(601, 399), EdgeInsets.zero, false),
      (Size(601, 296), EdgeInsets.zero, false),
      (Size(601, 295), EdgeInsets.zero, true),
      (Size(844, 390), EdgeInsets.only(left: 47, right: 47, bottom: 21), false),
      (Size(800, 320), EdgeInsets.only(top: 24), false),
      (Size(800, 320), EdgeInsets.only(top: 24, bottom: 1), true),
      // A whole phone on its side (16:10 or longer) is held to 296 too.
      (Size(568, 320), EdgeInsets.zero, false),
      (Size(568, 320), EdgeInsets.only(top: 24), false),
      (Size(568, 320), EdgeInsets.only(top: 24, bottom: 24), true),
      (Size(560, 350), EdgeInsets.zero, false),
      (Size(559, 350), EdgeInsets.zero, true),
      // A phone in portrait, the smallest first.
      (Size(320, 568), EdgeInsets.only(top: 20), false),
      (Size(375, 667), EdgeInsets.only(top: 20), false),
    ];
    for (final (window, bars, tooSmall) in cases) {
      test('${window.width.toInt()}×${window.height.toInt()} with bars '
          '$bars is ${tooSmall ? '' : 'not '}too small', () {
        expect(AppMinimumSize.tooSmall(window, bars), tooSmall);
      });
    }
  });

  group('MINSIZE-1 A: the view covers the app only below the least size', () {
    for (final (window, padding, covered) in const [
      (Size(319, 800), FakeViewPadding.zero, true),
      (Size(320, 800), FakeViewPadding.zero, false),
      (Size(360, 399), FakeViewPadding.zero, true),
      (Size(360, 400), FakeViewPadding.zero, false),
      (Size(600, 399), FakeViewPadding.zero, true),
      (Size(601, 399), FakeViewPadding.zero, false),
      (Size(700, 295), FakeViewPadding.zero, true),
      (Size(700, 296), FakeViewPadding.zero, false),
      // An iPhone 5 on its side, and with Android's status bar.
      (Size(568, 320), FakeViewPadding.zero, false),
      (Size(568, 320), FakeViewPadding(top: 24), false),
      // A phone's split-screen pane under the status bar.
      (Size(412, 380), FakeViewPadding(top: 24), true),
    ]) {
      final at =
          '${window.width.toInt()}×${window.height.toInt()}'
          '${padding.top > 0 ? ' under a ${padding.top.toInt()} px bar' : ''}';
      testWidgets('$at: ${covered ? 'the view' : 'the app'}', (tester) async {
        await pumpApp(tester);
        await resize(tester, window, padding: padding);
        expect(view, covered ? findsOneWidget : findsNothing);
        expect(
          find.byType(ChatScreen),
          covered ? findsNothing : findsOneWidget,
        );
        expect(find.byType(ChatScreen, skipOffstage: false), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('hidden, the app is laid out at the least size, so nothing '
        'in it overflows meanwhile', (tester) async {
      await pumpApp(tester);
      await resize(tester, const Size(200, 200));
      expect(view, findsOneWidget);
      expect(tester.takeException(), isNull);
      final hidden = tester.getSize(
        find.byType(ChatScreen, skipOffstage: false),
      );
      expect(hidden.width, AppMinimumSize.width);
      // Its bottom bar under it.
      expect(hidden.height, lessThan(AppMinimumSize.height));
      expect(hidden.height, greaterThan(AppMinimumSize.height - 100));
    });

    testWidgets('a 250 px keyboard doesn\'t count', (tester) async {
      await pumpApp(tester, size: const Size(360, 400));
      await tester.tap(
        find.descendant(
          of: find.byType(ChatInputBar),
          matching: find.byType(EditableText),
        ),
      );
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      await tester.pumpAndSettle();
      expect(view, findsNothing);
    });

    testWidgets('a keyboard over the bottom system bar doesn\'t count it out: '
        'the bar stays a system bar', (tester) async {
      await pumpApp(tester, size: const Size(360, 844));
      // As on Android: the keyboard covers the 24 px gesture bar, which
      // leaves `viewPadding` but not `padding`.
      tester.view.viewPadding = const FakeViewPadding(bottom: 24);
      tester.view.padding = FakeViewPadding.zero;
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      await resize(tester, const Size(360, 410));
      // 386 px of Buddy's own area.
      expect(view, findsOneWidget);
    });

    for (final (locale, l10n) in [
      (const Locale('en'), _en),
      (const Locale('zh'), _zh),
    ]) {
      for (final platform in [TargetPlatform.android, TargetPlatform.linux]) {
        final desktop = platform == TargetPlatform.linux;
        testWidgets('its words, ${locale.languageCode}, ${platform.name}', (
          tester,
        ) async {
          debugDefaultTargetPlatformOverride = platform;
          try {
            await pumpApp(tester, locale: locale);
            await resize(tester, const Size(300, 640));
            expect(find.text(l10n.windowTooSmallTitle), findsOneWidget);
            expect(
              find.text(
                desktop
                    ? l10n.windowTooSmallBodyDesktop
                    : l10n.windowTooSmallBody,
              ),
              findsOneWidget,
            );
            // No call, no End.
            expect(find.text(l10n.callEnd), findsNothing);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        });
      }
    }

    // Reworded for a window that is too small from the start (owner,
    // 2026-11-22): a desktop window stops at its minimum as it is resized.
    test('the strings are the owner\'s, verbatim', () {
      expect(_en.windowTooSmallTitle, 'This window is too small for Buddy');
      expect(
        _en.windowTooSmallBody,
        'Buddy needs more room than this window has. Drag the split-screen '
        'divider, or open Buddy full screen. A reply, a call or a download '
        'already running keeps going.',
      );
      expect(
        _en.windowTooSmallBodyDesktop,
        'Buddy needs more room than this window has. Make the window larger '
        'to continue. A reply, a call or a download already running keeps '
        'going.',
      );
      expect(_zh.windowTooSmallTitle, '窗口太小，无法显示 Buddy');
      expect(
        _zh.windowTooSmallBody,
        'Buddy 需要更大的窗口。请拖动分屏的分隔条，或全屏打开 Buddy。'
        '正在进行的回复、通话和下载会继续。',
      );
      expect(
        _zh.windowTooSmallBodyDesktop,
        'Buddy 需要更大的窗口。请把窗口调大后继续使用。'
        '正在进行的回复、通话和下载会继续。',
      );
    });

    testWidgets('screen readers hear the view, not the hidden app', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await pumpApp(tester);
      // What a screen reader can hear: every node's words.
      Set<String> heard() {
        final words = <String>{};
        void visit(SemanticsNode node) {
          final data = node.getSemanticsData();
          for (final text in [
            data.label,
            data.value,
            data.hint,
            data.tooltip,
          ]) {
            if (text.trim().isNotEmpty) words.add(text);
          }
          node.visitChildren((child) {
            visit(child);
            return true;
          });
        }

        visit(
          tester
              .binding
              .renderViews
              .first
              .owner!
              .semanticsOwner!
              .rootSemanticsNode!,
        );
        return words;
      }

      // Before, the app: its bar's Chat among the rest.
      expect(heard().any((words) => words.contains(_en.navChat)), isTrue);
      await resize(tester, const Size(300, 640));
      expect(heard(), {_en.windowTooSmallTitle, _en.windowTooSmallBody});
      semantics.dispose();
    });
  });

  group('MINSIZE-1 A: what runs and what was open survive the view', () {
    final field = find.descendant(
      of: find.byType(ChatInputBar, skipOffstage: false),
      matching: find.byType(EditableText, skipOffstage: false),
    );

    testWidgets('a streaming reply goes on, the draft stays and the field '
        'gets the focus back; the keyboard closes meanwhile', (tester) async {
      final c = await pumpApp(tester);
      await tester.enterText(field, 'Tell me a story');
      await tester.pump();
      await tester.tap(findTooltip(_en.actionSend));
      await tester.pump(const Duration(milliseconds: 700));
      expect(c.read(chatControllerProvider).sending, isTrue);
      await tester.enterText(field, 'my next question');
      await tester.pump();
      final focus = FocusManager.instance.primaryFocus;
      expect(
        focus?.context?.findAncestorWidgetOfExactType<ChatInputBar>(),
        isNotNull,
      );
      expect(tester.testTextInput.isVisible, isTrue);

      await resize(tester, const Size(390, 380));
      expect(view, findsOneWidget);
      expect(FocusManager.instance.primaryFocus, isNot(focus));
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.pump(const Duration(seconds: 5));
      expect(c.read(chatControllerProvider).sending, isFalse);

      await resize(tester, const Size(390, 844));
      await tester.pumpAndSettle();
      expect(view, findsNothing);
      expect(find.textContaining('part19', findRichText: true), findsWidgets);
      expect(
        tester.widget<EditableText>(field).controller.text,
        'my next question',
      );
      expect(FocusManager.instance.primaryFocus, focus);
      // The title request after the reply.
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('an open form keeps what was typed', (tester) async {
      final c = await pumpApp(tester);
      await go(tester, c, '/settings/providers');
      await tester.tap(find.text(_en.providerAdd).first);
      await frames(tester);
      final name = find.descendant(
        of: find.byType(Dialog, skipOffstage: false),
        matching: find.byType(EditableText, skipOffstage: false),
      );
      await tester.enterText(name.at(0), 'My provider');
      await tester.pump();
      await resize(tester, const Size(300, 844));
      expect(view, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await resize(tester, const Size(390, 844));
      await frames(tester);
      expect(find.byType(Dialog), findsOneWidget);
      expect(
        tester.widget<EditableText>(name.at(0)).controller.text,
        'My provider',
      );
    });

    testWidgets('the Workshop keeps its draft', (tester) async {
      final c = await pumpApp(tester);
      await go(tester, c, '/workshop');
      final box = find.descendant(
        of: find.byType(WorkshopScreen, skipOffstage: false),
        matching: find.byType(EditableText, skipOffstage: false),
      );
      await tester.enterText(box.last, 'Make an agent that plans trips');
      await tester.pump();
      await resize(tester, const Size(390, 300));
      expect(view, findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await resize(tester, const Size(390, 844));
      await frames(tester);
      expect(
        tester.widget<EditableText>(box.last).controller.text,
        'Make an agent that plans trips',
      );
    });

    for (final (locale, l10n) in [
      (const Locale('en'), _en),
      (const Locale('zh'), _zh),
    ]) {
      testWidgets('a call goes on, and the view offers its End, '
          '${locale.languageCode}', (tester) async {
        final c = await pumpApp(tester, locale: locale);
        await go(tester, c, '/call');
        expect(c.read(callProvider).active, isTrue);
        await resize(tester, const Size(390, 300));
        expect(find.text(l10n.windowTooSmallTitle), findsOneWidget);
        await tester.pump(const Duration(seconds: 2));
        expect(c.read(callProvider).active, isTrue);
        expect(find.text(l10n.callEnd), findsOneWidget);

        await resize(tester, const Size(390, 844));
        await frames(tester);
        expect(find.byType(CallScreen), findsOneWidget);
        expect(c.read(callProvider).active, isTrue);

        await resize(tester, const Size(390, 300));
        await tester.tap(find.text(l10n.callEnd));
        await tester.pump();
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        expect(c.read(callProvider).active, isFalse);
        expect(find.text(l10n.callEnd), findsNothing);
        // What ending a call starts (its review) runs out.
        await tester.pump(const Duration(seconds: 30));
      });
    }
  });

  testWidgets('a call\'s End fits a 100 px window', (tester) async {
    final c = await pumpApp(tester);
    await go(tester, c, '/call');
    expect(c.read(callProvider).active, isTrue);
    await resize(tester, const Size(100, 640));
    expect(tester.takeException(), isNull);
    final end = find.text(_en.callEnd);
    expect(end, findsOneWidget);
    final button = tester.getRect(
      find.ancestor(of: end, matching: find.byType(FilledButton)),
    );
    expect(button.left, greaterThanOrEqualTo(0));
    expect(button.right, lessThanOrEqualTo(100));
    // The words above it take many lines here: it is a scroll down.
    await tester.ensureVisible(end);
    await tester.pump();
    await tester.tap(end);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(c.read(callProvider).active, isFalse);
    await tester.pump(const Duration(seconds: 30));
  });

  testWidgets('on a computer whose window manager ignored the minimum, the '
      'quit question opens over the view', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      AppExitGuard.reset();
      addTearDown(AppExitGuard.reset);
      await pumpApp(tester);
      final work = ActivityRegistry.instance.begin(Activity.weather);
      addTearDown(work.release);
      await resize(tester, const Size(300, 640));
      expect(view, findsOneWidget);
      expect(AppExitGuard.mayExit(), isFalse);
      await frames(tester);
      expect(find.text(_en.quitBusyTitle), findsOneWidget);
      expect(view, findsOneWidget);
      await tester.tap(find.text(_en.quitBusyKeepRunning));
      await frames(tester);
      expect(find.text(_en.quitBusyTitle), findsNothing);
      expect(view, findsOneWidget);
      // Grown back, a quit asks in Buddy again.
      await resize(tester, const Size(390, 844));
      await frames(tester);
      expect(AppExitGuard.mayExit(), isFalse);
      await frames(tester);
      expect(find.text(_en.quitBusyTitle), findsOneWidget);
      await tester.tap(find.text(_en.quitBusyKeepRunning));
      await frames(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('MINSIZE-1 A: Back while the view shows', () {
    late List<MethodCall> platform;
    setUp(() {
      platform = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            platform.add(call);
            return null;
          });
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    testWidgets('does nothing: no hidden form or page closes and Buddy stays '
        '(coordinator, 2026-11-19)', (tester) async {
      final c = await pumpApp(tester);
      await go(tester, c, '/settings/providers');
      await tester.tap(find.text(_en.providerAdd).first);
      await frames(tester);
      await resize(tester, const Size(300, 844));
      expect(view, findsOneWidget);
      platform.clear();

      expect(await tester.binding.handlePopRoute(), isTrue);
      await frames(tester);
      expect(
        platform.map((call) => call.method),
        isNot(contains('SystemNavigator.pop')),
      );
      expect(view, findsOneWidget);
      expect(find.byType(Dialog, skipOffstage: false), findsOneWidget);
      await resize(tester, const Size(390, 844));
      await frames(tester);
      expect(find.byType(Dialog), findsOneWidget);
      expect(
        c.read(routerProvider).state.uri.toString(),
        '/settings/providers',
      );

      // With the window large again, Back is the app's: the form closes.
      platform.clear();
      expect(await tester.binding.handlePopRoute(), isTrue);
      await frames(tester);
      expect(find.byType(Dialog), findsNothing);
      expect(
        platform.map((call) => call.method),
        isNot(contains('SystemNavigator.pop')),
      );
    });

    /// The platform's last word on whether the app takes Back.
    bool? last() {
      final calls = platform.where(
        (call) => call.method == 'SystemNavigator.setFrameworkHandlesBack',
      );
      return calls.isEmpty ? null : calls.last.arguments as bool;
    }

    /// A predictive Back gesture from the platform: [method] with its event.
    Future<void> gesture(WidgetTester tester, String method, double progress) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.backGesture.name,
          SystemChannels.backGesture.codec.encodeMethodCall(
            MethodCall(method, {
              'touchOffset': <double>[5, 400],
              'progress': progress,
              'swipeEdge': 0,
            }),
          ),
          (_) {},
        );

    Future<void> swipeBack(WidgetTester tester) async {
      await gesture(tester, 'startBackGesture', 0);
      await tester.pump();
      for (final progress in [0.3, 0.7, 1.0]) {
        await gesture(tester, 'updateBackGestureProgress', progress);
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        SystemChannels.backGesture.name,
        SystemChannels.backGesture.codec.encodeMethodCall(
          const MethodCall('commitBackGesture'),
        ),
        (_) {},
      );
      await tester.runAsync(pumpEventQueue);
      await frames(tester);
    }

    testWidgets('while the view shows the platform hears the app takes Back, '
        'even when the hidden app or the view\'s navigator says it can\'t '
        '(the gate holds their notices back); grown back, the app\'s own '
        'answer again', (tester) async {
      final c = await pumpApp(tester);
      // WidgetsApp tells the platform only once the app's state is known.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await go(tester, c, '/settings/providers');
      final before = last();
      expect(before, isFalse);
      platform.clear();
      // Covering mounts the view's navigator, which says it can't take Back.
      await resize(tester, const Size(300, 844));
      await frames(tester);
      expect(last(), isTrue);
      // The hidden app moves meanwhile (a link, a file opened in Buddy).
      c.read(routerProvider).go('/');
      await frames(tester);
      expect(last(), isTrue);
      // And says outright, from inside its hidden tree but above its
      // navigators (which answer again for their pages, true while hidden:
      // their PopScope), that it can't take Back: only the gate holding the
      // notice back keeps the platform's answer.
      const NavigationNotification(canHandlePop: false).dispatch(
        tester.element(
          find.byType(MobileKeyboardDismissScope, skipOffstage: false),
        ),
      );
      await tester.pump();
      expect(last(), isTrue);
      platform.clear();
      await resize(tester, const Size(390, 844));
      await frames(tester);
      expect(last(), isFalse);
    });

    testWidgets('a predictive Back gesture does nothing: the hidden tool page '
        'stays, no SystemNavigator.pop; grown back, it returns to Tools as '
        'before', (tester) async {
      final c = await pumpApp(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      // A tool opened from Tools: a page that takes the gesture itself.
      await go(tester, c, '/tools/weather');
      expect(c.read(routerProvider).state.uri.path, '/tools/weather');
      await resize(tester, const Size(300, 844));
      await frames(tester);
      expect(last(), isTrue);
      platform.clear();

      await swipeBack(tester);
      expect(view, findsOneWidget);
      expect(
        platform.map((call) => call.method),
        isNot(contains('SystemNavigator.pop')),
      );
      await resize(tester, const Size(390, 844));
      await frames(tester);
      expect(c.read(routerProvider).state.uri.path, '/tools/weather');

      // Grown back, the gesture is the app's: back to Tools.
      await swipeBack(tester);
      expect(c.read(routerProvider).state.uri.path, '/tools');
    });
  });

  group('MINSIZE-1 A: what the platforms keep', () {
    test('Android keeps a freeform window at 320×400 dp, in the activity', () {
      final manifest = File(
        'android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      final activity = RegExp(
        r'<activity\b.*?</activity>',
        dotAll: true,
      ).firstMatch(manifest)![0]!;
      expect(activity, contains('android:name=".MainActivity"'));
      final layout = RegExp(
        r'<layout\b[^>]*/>',
        dotAll: true,
      ).allMatches(activity).single[0]!;
      expect(layout, contains('android:minWidth="320dp"'));
      expect(layout, contains('android:minHeight="400dp"'));
    });

    test('iPadOS keeps a Stage Manager window at 320×400 pt, as the scene '
        'connects', () {
      final scene = File('ios/Runner/SceneDelegate.swift').readAsStringSync();
      final connect = scene.substring(
        scene.indexOf('willConnectTo session'),
        scene.indexOf('openURLContexts'),
      );
      expect(
        connect.replaceAll(RegExp(r'\s+'), ' '),
        contains(
          '(scene as? UIWindowScene)?.sizeRestrictions?.minimumSize = '
          'CGSize(width: 320, height: 400)',
        ),
      );
    });

    test('desktop windows keep stopping at 360×480 (owner, 2026-11-19)', () {
      final linux = File('linux/runner/my_application.cc').readAsStringSync();
      // On the view, not the window: a window hint includes GTK's header bar
      // and shadow margins, leaving Buddy under the minimum-size view's
      // 320x400.
      expect(
        linux,
        contains('gtk_widget_set_size_request(GTK_WIDGET(view), 360, 480);'),
      );
      expect(linux, isNot(contains('gtk_window_set_geometry_hints')));
      final mac = File(
        'macos/Runner/MainFlutterWindow.swift',
      ).readAsStringSync();
      expect(mac, contains('contentMinSize = NSSize(width: 360, height: 480)'));
      final windows = File(
        'windows/runner/win32_window.cpp',
      ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
      expect(windows, contains('MulDiv(360, static_cast<int>(dpi), 96)'));
      expect(windows, contains('MulDiv(480, static_cast<int>(dpi), 96)'));
    });
  });
}
