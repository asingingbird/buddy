import 'dart:async';

import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/features/tools/tools_hub_screen.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/weather/weather_screen.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await returningUserDatabase();
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    router = container.read(routerProvider);
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pumpShell(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(router),
      ),
    );
    await tester.pumpAndSettle();
    router.go('/settings');
    await tester.pumpAndSettle();
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  void sendBackGesture(WidgetTester tester, String method, [Object? args]) {
    tester.binding.channelBuffers.push(
      SystemChannels.backGesture.name,
      SystemChannels.backGesture.codec.encodeMethodCall(
        MethodCall(method, args),
      ),
      (_) {},
    );
  }

  testWidgets(
    'REG-121.8 iPad: a page above a hub tool page pops before that tool page',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1024, 768);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pumpShell(tester);
      router.go(hubToolLocation('weather'));
      await tester.pumpAndSettle();
      // The edge swipe belongs to the page, which starts beside the rail.
      final edge = tester.getTopLeft(find.byType(WeatherScreen)).dx + 1;
      final branch = Navigator.of(tester.element(find.byType(WeatherScreen)));
      unawaited(
        branch.push<void>(
          MaterialPageRoute(
            builder: (_) => const Scaffold(body: Text('Pushed hub tool page')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.dragFrom(const Offset(1, 250), const Offset(450, 0));
      await tester.pumpAndSettle();
      expect(find.text('Pushed hub tool page'), findsOneWidget);
      await tester.dragFrom(Offset(edge, 250), const Offset(450, 0));
      await tester.pumpAndSettle();
      expect(find.text('Pushed hub tool page'), findsNothing);
      expect(router.state.uri.path, '/tools/weather');
      // The city page scrolls (TOOLS-35), so its swipe starts on a scroll
      // view: the first touch slop goes to the arena, as on any scrolling
      // page, and the swipe must carry a little past half the page.
      await tester.dragFrom(Offset(edge, 250), const Offset(500, 0));
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/tools');
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Back pops a pushed Settings page before returning the tab to Chat',
    (tester) async {
      await pumpShell(tester);
      unawaited(router.push<void>('/settings/general'));
      await tester.pumpAndSettle();
      expect(find.byType(GeneralSettingsScreen), findsOneWidget);
      await back(tester);
      expect(find.byType(GeneralSettingsScreen), findsNothing);
      expect(router.state.uri.path, '/settings');
      await back(tester);
      expect(router.state.uri.path, '/');
    },
  );

  testWidgets('Back closes a dialog without switching the non-Chat branch', (
    tester,
  ) async {
    await pumpShell(tester);
    unawaited(
      showDialog<void>(
        context: tester.element(find.byType(SettingsScreen)),
        builder: (_) => const AlertDialog(content: Text('Dialog draft')),
      ),
    );
    await tester.pumpAndSettle();
    await back(tester);
    expect(find.text('Dialog draft'), findsNothing);
    expect(router.state.uri.path, '/settings');
  });

  testWidgets('picker Back and Escape preserve dialog draft and pushed page', (
    tester,
  ) async {
    await pumpShell(tester);
    unawaited(router.push<void>('/settings/general'));
    await tester.pumpAndSettle();
    final draft = TextEditingController(text: 'Unsaved API key');
    addTearDown(draft.dispose);
    var chosen = 'One';
    unawaited(
      showDialog<void>(
        context: tester.element(find.byType(GeneralSettingsScreen)),
        builder: (_) => AlertDialog(
          content: SizedBox(
            width: 300,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(controller: draft),
                MenuPickerField<String>.field(
                  key: const ValueKey('draft-picker'),
                  label: 'Kind',
                  value: 'One',
                  items: const ['One', 'Two'],
                  itemLabel: (item) => item,
                  onChanged: (item) => chosen = item,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('draft-picker')));
    await tester.pumpAndSettle();
    expect(find.text('Two'), findsOneWidget);
    await back(tester);
    expect(find.text('Two'), findsNothing);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(draft.text, 'Unsaved API key');
    await tester.tap(find.byKey(const ValueKey('draft-picker')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Two'), findsNothing);
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('draft-picker')));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(chosen, 'Two');
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(draft.text, 'Unsaved API key');
    await back(tester);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(GeneralSettingsScreen), findsOneWidget);
    expect(router.state.uri.path, '/settings/general');
  });

  testWidgets('Back closes drawer local history before the page or tab', (
    tester,
  ) async {
    await pumpShell(tester);
    final page = GlobalKey<ScaffoldState>();
    Navigator.of(tester.element(find.byType(SettingsScreen))).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          key: page,
          drawer: const Drawer(child: Text('History drawer')),
          body: const Text('Pushed page'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    page.currentState!.openDrawer();
    await tester.pumpAndSettle();
    await back(tester);
    expect(page.currentState!.isDrawerOpen, isFalse);
    expect(find.text('Pushed page'), findsOneWidget);
    expect(router.state.uri.path, '/settings');
  });

  testWidgets('Back removes branch-root local history before tab fallback', (
    tester,
  ) async {
    await pumpShell(tester);
    final context = tester.element(find.byType(SettingsScreen));
    final overlay = OverlayEntry(
      builder: (_) => const Positioned(
        top: 100,
        left: 100,
        child: Material(child: Text('Root picker')),
      ),
    );
    Overlay.of(context).insert(overlay);
    ModalRoute.of(
      context,
    )!.addLocalHistoryEntry(LocalHistoryEntry(onRemove: overlay.remove));
    await tester.pumpAndSettle();
    expect(find.text('Root picker'), findsOneWidget);
    await back(tester);
    expect(find.text('Root picker'), findsNothing);
    expect(router.state.uri.path, '/settings');
    await back(tester);
    expect(router.state.uri.path, '/');
  });

  testWidgets(
    'Back respects a dirty editor guard over a pushed Settings page',
    (tester) async {
      await pumpShell(tester);
      unawaited(router.push<void>('/settings/general'));
      await tester.pumpAndSettle();
      Navigator.of(
        tester.element(find.byType(GeneralSettingsScreen)),
      ).push<void>(MaterialPageRoute(builder: (_) => const _GuardedEditor()));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Keep this edit');
      await back(tester);
      expect(find.text('Discard draft?'), findsOneWidget);
      expect(find.byType(_GuardedEditor), findsOneWidget);
      expect(find.text('Keep this edit'), findsOneWidget);
      expect(router.state.uri.path, '/settings/general');
    },
  );

  testWidgets(
    'a hub tool page pops to Tools and tab roots advertise framework Back',
    (tester) async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousLifecycle = tester.binding.lifecycleState;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      try {
        final handlesBack = <bool>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
              handlesBack.add(call.arguments as bool);
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await pumpShell(tester);
        expect(handlesBack.last, isTrue);
        await tester.tap(find.text('Chat').last);
        await tester.pumpAndSettle();
        expect(handlesBack.last, isFalse);
        await tester.tap(find.text('Settings').last);
        await tester.pumpAndSettle();
        expect(handlesBack.last, isTrue);
        unawaited(router.push<void>('/settings/general'));
        await tester.pumpAndSettle();
        await back(tester);
        expect(router.state.uri.path, '/settings');
        expect(
          handlesBack.last,
          isTrue,
          reason: 'root page close must preserve visible branch Back ownership',
        );
        for (final location in ['/settings', '/translate']) {
          router.go(location);
          await tester.pumpAndSettle();
          final page = location == '/settings'
              ? find.byType(SettingsScreen)
              : find.byType(TranslateScreen);
          unawaited(
            showDialog<void>(
              context: tester.element(page),
              builder: (_) => const AlertDialog(content: Text('Root dialog')),
            ),
          );
          await tester.pumpAndSettle();
          await back(tester);
          expect(router.state.uri.path, location);
          expect(
            handlesBack.last,
            isTrue,
            reason:
                'root dialog close must preserve visible branch Back ownership',
          );
        }
        router.go('/');
        await tester.pumpAndSettle();
        unawaited(router.push<void>('/settings/about'));
        await tester.pumpAndSettle();
        await back(tester);
        expect(router.state.uri.path, '/');
        expect(
          handlesBack.last,
          isFalse,
          reason: 'Chat without local history must still permit system exit',
        );
        final history = LocalHistoryEntry();
        final route = ModalRoute.of(tester.element(find.byType(ChatScreen)))!;
        route.addLocalHistoryEntry(history);
        await tester.pumpAndSettle();
        expect(handlesBack.last, isTrue);
        await back(tester);
        expect(route.willHandlePopInternally, isFalse);
        expect(handlesBack.last, isFalse);
        router.go(hubToolLocation('weather'));
        await tester.pumpAndSettle();
        expect(handlesBack.last, isTrue, reason: 'a page above the hub');
        await back(tester);
        expect(router.state.uri.path, '/tools');
        expect(find.byType(ToolsHubScreen), findsOneWidget);
        expect(handlesBack.last, isTrue, reason: 'the Tools root goes to Chat');
        await back(tester);
        expect(router.state.uri.path, '/');
        expect(handlesBack.last, isFalse);
        // A tool's own tab root returns to Chat, not to Tools.
        router.go('/weather');
        await tester.pumpAndSettle();
        expect(handlesBack.last, isTrue);
        await back(tester);
        expect(router.state.uri.path, '/');
        expect(handlesBack.last, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = previousPlatform;
        final target = previousLifecycle ?? AppLifecycleState.detached;
        if (target != AppLifecycleState.resumed) {
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.detached,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
            if (state == target) break;
          }
        }
      }
    },
  );

  testWidgets(
    'REG-211 Android Back at Chat exits while a tool page stays under Tools',
    (tester) async {
      final previousPlatform = debugDefaultTargetPlatformOverride;
      final previousLifecycle = tester.binding.lifecycleState;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      try {
        final handlesBack = <bool>[];
        var exits = 0;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
              handlesBack.add(call.arguments as bool);
            } else if (call.method == 'SystemNavigator.pop') {
              exits++;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await pumpShell(tester);
        router.go(hubToolLocation('weather'));
        await tester.pumpAndSettle();
        expect(find.byType(WeatherScreen), findsOneWidget);
        // Leave the page open under Tools: the bar switches to Chat.
        await tester.tap(find.text('Chat').last);
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/');
        expect(
          handlesBack.last,
          isFalse,
          reason: 'Chat without local history must still permit system exit',
        );
        await back(tester);
        expect(exits, 1, reason: 'Back at the Chat root leaves Buddy');
        expect(router.state.uri.path, '/');

        // Chat's own history and a dialog over Chat still take Back first.
        final history = LocalHistoryEntry();
        final route = ModalRoute.of(tester.element(find.byType(ChatScreen)))!;
        route.addLocalHistoryEntry(history);
        await tester.pumpAndSettle();
        expect(handlesBack.last, isTrue);
        await back(tester);
        expect(route.willHandlePopInternally, isFalse);
        expect(exits, 1);
        expect(handlesBack.last, isFalse);
        unawaited(
          showDialog<void>(
            context: tester.element(find.byType(ChatScreen)),
            builder: (_) => const AlertDialog(content: Text('Chat dialog')),
          ),
        );
        await tester.pumpAndSettle();
        expect(handlesBack.last, isTrue);
        await back(tester);
        expect(find.text('Chat dialog'), findsNothing);
        expect(exits, 1);
        expect(handlesBack.last, isFalse);

        // The page kept under Tools still pops back to the hub.
        await tester.tap(find.text('Tools').last);
        await tester.pumpAndSettle();
        expect(router.state.uri.path, '/tools/weather');
        expect(handlesBack.last, isTrue);
        await back(tester);
        expect(router.state.uri.path, '/tools');
        expect(find.byType(ToolsHubScreen), findsOneWidget);
        expect(exits, 1);
      } finally {
        debugDefaultTargetPlatformOverride = previousPlatform;
        final target = previousLifecycle ?? AppLifecycleState.detached;
        if (target != AppLifecycleState.resumed) {
          for (final state in [
            AppLifecycleState.inactive,
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
            AppLifecycleState.detached,
          ]) {
            tester.binding.handleAppLifecycleStateChanged(state);
            if (state == target) break;
          }
        }
      }
    },
  );

  testWidgets(
    'predictive Back acts on visible branch and retains hidden pushed page',
    (tester) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: l10nRouterHost(
            router,
            theme: AppTheme.light().copyWith(platform: TargetPlatform.android),
          ),
        ),
      );
      await tester.pumpAndSettle();
      router.go('/weather');
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(WeatherScreen))).push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('Retained editor')),
        ),
      );
      await tester.pumpAndSettle();
      router.go('/settings');
      await tester.pumpAndSettle();
      sendBackGesture(tester, 'startBackGesture', {
        'touchOffset': [5.0, 300.0],
        'progress': 0.0,
        'swipeEdge': 0,
      });
      await tester.pump();
      sendBackGesture(tester, 'commitBackGesture');
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/');
      router.go('/weather');
      await tester.pumpAndSettle();
      expect(find.text('Retained editor'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Retained editor'), findsNothing);
    },
  );

  testWidgets(
    'predictive Back previews the hub under a tool page and can be cancelled',
    (tester) async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: l10nRouterHost(
            router,
            theme: AppTheme.light().copyWith(platform: TargetPlatform.android),
          ),
        ),
      );
      await tester.pumpAndSettle();
      router.go(hubToolLocation('weather'));
      await tester.pumpAndSettle();
      final weather = find.byType(WeatherScreen);
      final route = ModalRoute.of(tester.element(weather))!;
      Future<void> drag(double progress) async {
        sendBackGesture(tester, 'updateBackGestureProgress', {
          'touchOffset': [5.0 + 300 * progress, 300.0],
          'progress': progress,
          'swipeEdge': 0,
        });
        await tester.pump();
      }

      for (final commit in [false, true]) {
        sendBackGesture(tester, 'startBackGesture', {
          'touchOffset': [5.0, 300.0],
          'progress': 0.0,
          'swipeEdge': 0,
        });
        await tester.pump();
        await drag(0.2);
        await drag(0.5);
        expect(find.byType(ToolsHubScreen), findsOneWidget);
        expect(weather, findsOneWidget);
        expect(route.animation!.value, inExclusiveRange(0, 1));
        sendBackGesture(
          tester,
          commit ? 'commitBackGesture' : 'cancelBackGesture',
        );
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        expect(router.state.uri.path, commit ? '/tools' : '/tools/weather');
        expect(weather, commit ? findsNothing : findsOneWidget);
      }
    },
  );
}

class _GuardedEditor extends StatefulWidget {
  const _GuardedEditor();
  @override
  State<_GuardedEditor> createState() => _GuardedEditorState();
}

class _GuardedEditorState extends State<_GuardedEditor> {
  final draft = TextEditingController();
  @override
  void dispose() {
    draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope<void>(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) {
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(content: Text('Discard draft?')),
          ),
        );
      }
    },
    child: Scaffold(body: TextField(controller: draft)),
  );
}
