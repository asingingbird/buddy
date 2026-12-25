import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/weather/weather_panel.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';

/// Chat whose Send starts a reply that runs until Stop.
class _Chat extends ChatController {
  final sent = <String>[];
  var stops = 0;

  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
  @override
  String get currentSessionId => 'fixture';
  void show(List<ChatMessage> messages, {bool sending = false}) =>
      state = state.copyWith(messages: messages, sending: sending);

  @override
  Future<void> send(
    String text, {
    List<String> imageFileIds = const [],
    List<DocAttachment> docFiles = const [],
  }) async {
    sent.add(text);
    state = state.copyWith(sending: true);
  }

  @override
  void stop() {
    stops++;
    state = state.copyWith(sending: false);
  }
}

Future<(AppDatabase, _Chat, ProviderContainer)> _chat() async {
  final db = AppDatabase(NativeDatabase.memory());
  final chat = _Chat();
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      chatControllerProvider.overrideWith(() => chat),
    ],
  );
  final providers = ProviderRepo(db);
  await providers.upsertProvider(
    const ent.Provider(
      id: 'p',
      name: 'Test',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://example.test',
      keyRef: 'key',
    ),
  );
  await providers.upsertModel(
    const ent.Model(
      id: 'm',
      providerId: 'p',
      apiName: 'test',
      displayName: 'Test model',
      caps: ent.ModelCapabilities(),
    ),
  );
  await container.read(providersControllerProvider.future);
  container.read(chatControllerProvider.notifier);
  return (db, chat, container);
}

/// The focused control's tooltip or label, or "a text field".
String _focused() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return 'nothing';
  if (context.widget is EditableText) return 'a text field';
  String? name;
  var field = false;
  context.visitAncestorElements((e) {
    final w = e.widget;
    if (w is EditableText) field = true;
    if (w is Tooltip) name ??= w.message;
    return name == null;
  });
  if (field) return 'a text field';
  return name ?? context.widget.runtimeType.toString();
}

String _paragraphs(int n) => [
  for (var i = 1; i <= n; i++)
    'Paragraph $i: the report compares three quarters of sales, finds that '
        "most of the second quarter's growth came from new markets, and notes "
        'that rising costs ate into part of the profit.',
].join('\n\n');

ScrollPosition _list(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(FollowingListView<ChatMessage>),
            matching: find.byType(Scrollable),
          )
          .first,
    )
    .position;

Future<void> _frames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<(AppDatabase, _Chat, ProviderContainer)> _pumpChat(
  WidgetTester tester,
  Size size,
  List<ChatMessage> messages, {
  bool sending = false,
}) async {
  final (db, chat, container) = (await tester.runAsync(_chat))!;
  addTearDown(() async {
    container.dispose();
    await tester.runAsync(db.close);
  });
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  chat.show(messages, sending: sending);
  await tester.pumpWidget(
    l10nProviderHost(container, const ChatScreen(), theme: l10nTheme()),
  );
  await _frames(tester, 30);
  return (db, chat, container);
}

String _label(String locale, String Function(AppLocalizations l10n) pick) =>
    pick(lookupAppLocalizations(Locale(locale)));

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group(
    'REG-295: an approval card\'s own reveal keeps the reply following',
    () {
      for (final size in const [
        Size(390, 844),
        Size(900, 800),
        Size(1280, 800),
      ]) {
        testWidgets('${size.width.toInt()}×${size.height.toInt()}', (
          tester,
        ) async {
          const prompt = ChatMessage(
            id: 'u1',
            role: Role.user,
            text: 'Read this report and sum it up',
          );
          ChatMessage reply(String text, {PendingToolApproval? pending}) =>
              ChatMessage(
                id: 'a1',
                role: Role.assistant,
                text: text,
                modelRef: 'p/m',
                streaming: true,
                pendingApproval: pending,
              );
          final (_, chat, _) = await _pumpChat(tester, size, [
            prompt,
            reply(_paragraphs(8)),
          ], sending: true);
          final p = _list(tester);
          expect(p.pixels, closeTo(p.maxScrollExtent, 1));
          chat.show([
            prompt,
            reply(
              _paragraphs(8),
              pending: PendingToolApproval(
                const ToolApprovalRequest(
                  toolName: 'web_fetch',
                  toolTitle: 'web_fetch',
                  input: {'url': 'https://example.com/q3-report'},
                ),
              ),
            ),
          ], sending: true);
          await _frames(tester, 40);
          expect(p.pixels, closeTo(p.maxScrollExtent, 1));
          expect(find.byType(ScrollToBottomButton), findsNothing);
          // Allowed: the answer goes on below and is followed.
          chat.show([prompt, reply(_paragraphs(11))], sending: true);
          await _frames(tester, 40);
          expect(p.pixels, closeTo(p.maxScrollExtent, 1));
          expect(find.byType(ScrollToBottomButton), findsNothing);
        });
      }
    },
  );

  group('CHAT-48 line 1: keys or the scrollbar back to the end resume '
      'following', () {
    ChatMessage reply(int n) => ChatMessage(
      id: 'a1',
      role: Role.assistant,
      text: _paragraphs(n),
      modelRef: 'p/m',
      streaming: true,
    );
    const prompt = ChatMessage(
      id: 'u1',
      role: Role.user,
      text: 'Write a quarterly report',
    );

    testWidgets('the scrollbar track (moveTo) up, then back down', (
      tester,
    ) async {
      final (_, chat, _) = await _pumpChat(tester, const Size(390, 844), [
        prompt,
        reply(10),
      ], sending: true);
      final p = _list(tester);
      p.moveTo(p.pixels - 500, duration: const Duration(milliseconds: 100));
      await _frames(tester, 20);
      chat.show([prompt, reply(11)], sending: true);
      await _frames(tester, 20);
      // Moved away: it stays where the reader put it (CHAT-45).
      expect(p.pixels, lessThan(p.maxScrollExtent - 100));
      p.moveTo(p.maxScrollExtent, duration: const Duration(milliseconds: 100));
      await _frames(tester, 20);
      for (var n = 12; n <= 13; n++) {
        chat.show([prompt, reply(n)], sending: true);
        await _frames(tester, 20);
      }
      expect(p.pixels, closeTo(p.maxScrollExtent, 1));
      expect(find.byType(ScrollToBottomButton), findsNothing);
    });

    testWidgets('Page Up, then Page Down to the end', (tester) async {
      final (_, chat, _) = await _pumpChat(tester, const Size(900, 700), [
        prompt,
        reply(10),
      ], sending: true);
      final p = _list(tester);
      // A button in the reply has the focus, as a click or Tab gives it.
      await tester.tap(find.byType(EditableText).last);
      await tester.pump();
      bool inList() {
        final context = FocusManager.instance.primaryFocus?.context;
        if (context == null || context.widget is EditableText) return false;
        return identical(Scrollable.maybeOf(context)?.position, p);
      }

      for (var i = 0; i < 30 && !inList(); i++) {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(inList(), isTrue);
      await _frames(tester, 20);
      await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      await _frames(tester, 20);
      expect(p.pixels, lessThan(p.maxScrollExtent - 100));
      for (var i = 0; i < 6 && p.pixels < p.maxScrollExtent - 1; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
        await _frames(tester, 20);
      }
      expect(p.pixels, closeTo(p.maxScrollExtent, 1));
      for (var n = 11; n <= 12; n++) {
        chat.show([prompt, reply(n)], sending: true);
        await _frames(tester, 20);
      }
      expect(p.pixels, closeTo(p.maxScrollExtent, 1));
      expect(find.byType(ScrollToBottomButton), findsNothing);
    });

    testWidgets('a focus reveal at the end still does not re-arm (REG-235)', (
      tester,
    ) async {
      final (_, chat, _) = await _pumpChat(tester, const Size(390, 844), [
        prompt,
        reply(10),
      ], sending: true);
      final p = _list(tester);
      p.moveTo(p.pixels - 500, duration: const Duration(milliseconds: 100));
      await _frames(tester, 20);
      // ensureVisible (a focus or a screen reader) back to the end.
      p.animateTo(
        p.maxScrollExtent,
        duration: const Duration(milliseconds: 100),
        curve: Curves.easeOut,
      );
      await _frames(tester, 20);
      final atEnd = p.pixels;
      chat.show([prompt, reply(12)], sending: true);
      await _frames(tester, 20);
      expect(p.pixels, closeTo(atEnd, 1));
      expect(find.byType(ScrollToBottomButton), findsOneWidget);
    });
  });

  group('REG-303 line 10: a reply without versions keeps its action row\'s '
      'idle lines while another reply runs', () {
    for (final locale in ['en', 'zh']) {
      for (final width in [320.0, 390.0]) {
        testWidgets('$locale, ${width.toInt()} px', (tester) async {
          final messages = [
            const ChatMessage(
              id: 'u1',
              role: Role.user,
              text: 'Explain this code',
            ),
            const ChatMessage(
              id: 'a1',
              role: Role.assistant,
              text: 'This code first reads the file, then',
              modelRef: 'p/m',
              incomplete: true,
            ),
            const ChatMessage(
              id: 'u2',
              role: Role.user,
              text: 'Another question',
            ),
            const ChatMessage(
              id: 'a2',
              role: Role.assistant,
              text: 'Answering now',
              modelRef: 'p/m',
              streaming: true,
            ),
          ];
          final (db, chat, container) = (await tester.runAsync(_chat))!;
          addTearDown(() async {
            container.dispose();
            await tester.runAsync(db.close);
          });
          tester.view.physicalSize = Size(width, 900);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          chat.show(messages);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              const ChatScreen(),
              locale: Locale(locale),
              theme: l10nTheme(),
            ),
          );
          await _frames(tester, 30);
          final row = find.byKey(const ValueKey('a1'));
          final idle = tester.getSize(row).height;
          final below = tester.getTopLeft(find.text('Another question')).dy;
          chat.show(messages, sending: true);
          await _frames(tester, 10);
          expect(tester.getSize(row).height, closeTo(idle, 0.01));
          expect(
            tester.getTopLeft(find.text('Another question')).dy,
            closeTo(below, 0.01),
          );
          chat.show(messages);
          await _frames(tester, 10);
          expect(tester.getSize(row).height, closeTo(idle, 0.01));
        });
      }
    }
  });

  group('REG-294: Stop takes the focus from an action reached by Tab from a '
      'text field (XC-31 A)', () {
    Future<(FocusNode, FocusNode, FocusNode, ValueNotifier<bool>, List<String>)>
    pumpSlot(WidgetTester tester) async {
      final field = FocusNode();
      final send = FocusNode();
      final stop = FocusNode();
      final running = ValueNotifier(false);
      final log = <String>[];
      addTearDown(() {
        field.dispose();
        send.dispose();
        stop.dispose();
        running.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextField(focusNode: field),
                ValueListenableBuilder<bool>(
                  valueListenable: running,
                  builder: (_, on, _) => StopFocusHandoff(
                    child: on
                        ? TextButton(
                            focusNode: stop,
                            onPressed: () {
                              log.add('stop');
                              running.value = false;
                            },
                            child: const Text('Stop'),
                          )
                        : TextButton(
                            focusNode: send,
                            onPressed: () {
                              log.add('send');
                              running.value = true;
                            },
                            child: const Text('Send'),
                          ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      field.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(send.hasPrimaryFocus, isTrue);
      return (field, send, stop, running, log);
    }

    testWidgets('Enter on Send focuses its Stop; a second Enter stops', (
      tester,
    ) async {
      final (field, send, stop, _, log) = await pumpSlot(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(stop.hasPrimaryFocus, isTrue, reason: 'focus: ${_focused()}');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(log, ['send', 'stop']);
      // The work ended: Send has the focus back, not the field.
      expect(send.hasPrimaryFocus, isTrue, reason: 'focus: ${_focused()}');
      expect(field.hasFocus, isFalse);
    });

    testWidgets('the work ending by itself gives the focus back to Send', (
      tester,
    ) async {
      final (_, send, stop, running, log) = await pumpSlot(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(stop.hasPrimaryFocus, isTrue);
      running.value = false;
      await tester.pump();
      await tester.pump();
      expect(send.hasPrimaryFocus, isTrue, reason: 'focus: ${_focused()}');
      expect(log, ['send']);
    });

    testWidgets('a click in the field while it runs keeps the focus there', (
      tester,
    ) async {
      final (field, _, stop, running, _) = await pumpSlot(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(stop.hasPrimaryFocus, isTrue);
      field.requestFocus();
      await tester.pump();
      running.value = false;
      await tester.pump();
      await tester.pump();
      expect(field.hasPrimaryFocus, isTrue, reason: 'focus: ${_focused()}');
    });

    for (final locale in ['en', 'zh']) {
      testWidgets('Chat: type, Tab to Send, Enter, Enter stops, $locale', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          final (db, chat, container) = (await tester.runAsync(_chat))!;
          addTearDown(() async {
            container.dispose();
            await tester.runAsync(db.close);
          });
          tester.view.physicalSize = const Size(1280, 800);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              const ChatScreen(),
              locale: Locale(locale),
              theme: l10nTheme(),
            ),
          );
          await tester.pumpAndSettle();
          final box = find.byType(EditableText).last;
          await tester.tap(box);
          await tester.pump();
          await tester.enterText(box, 'Hello');
          await tester.pump();
          final send = _label(locale, (l) => l.actionSend);
          final stop = _label(locale, (l) => l.actionStop);
          var presses = 0;
          while (_focused() != send && presses < 6) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            presses++;
          }
          expect(_focused(), send);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump();
          expect(chat.sent, ['Hello']);
          expect(_focused(), stop);
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.pump();
          expect(chat.stops, 1);
          await tester.pumpWidget(const SizedBox());
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });

  group('REG-303 line 9: focus comes back to Refresh reached by Tab from '
      'another control (TOOLS-42.3)', () {
    testWidgets('Tab from Toggle units to Refresh, Enter, the work ends', (
      tester,
    ) async {
      final toggle = FocusNode();
      final refresh = FocusNode();
      final other = FocusNode();
      final working = ValueNotifier(false);
      var refreshes = 0;
      var toggles = 0;
      addTearDown(() {
        toggle.dispose();
        refresh.dispose();
        other.dispose();
        working.dispose();
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextButton(
                  focusNode: other,
                  onPressed: () {},
                  child: const Text('Other'),
                ),
                TextButton(
                  focusNode: toggle,
                  onPressed: () => toggles++,
                  child: const Text('Toggle units'),
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: working,
                  builder: (_, busy, _) => StopFocusHandoff(
                    child: TextButton(
                      focusNode: refresh,
                      onPressed: busy
                          ? null
                          : () {
                              refreshes++;
                              working.value = true;
                            },
                      child: const Text('Refresh'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      toggle.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(refresh.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      expect(refreshes, 1);
      working.value = false;
      await tester.pump();
      await tester.pump();
      expect(refresh.hasPrimaryFocus, isTrue, reason: 'focus: ${_focused()}');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect((refreshes, toggles), (2, 0));

      // A control the reader moves to while it works keeps the focus.
      working.value = false;
      await tester.pump();
      refresh.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();
      other.requestFocus();
      await tester.pump();
      working.value = false;
      await tester.pump();
      await tester.pump();
      expect(other.hasPrimaryFocus, isTrue, reason: 'focus: ${_focused()}');
    });

    Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    Future<void> shiftTab(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
    }

    testWidgets("Weather's Refresh, reached by Tab from Toggle units", (
      tester,
    ) async {
      const report = WeatherReport(
        city: 'Mountain View',
        current: CurrentWeather(temp: 20),
      );
      var refreshing = false;
      var refreshes = 0;
      var toggles = 0;
      late StateSetter setHost;
      await tester.pumpWidget(
        l10nHost(
          StatefulBuilder(
            builder: (context, setState) {
              setHost = setState;
              return WeatherPanel(
                report: report,
                refreshing: refreshing,
                onRefresh: () => setState(() {
                  refreshes++;
                  refreshing = true;
                }),
                onToggleUnit: () => toggles++,
              );
            },
          ),
        ),
      );
      Focus.of(tester.element(find.byIcon(Icons.refresh))).requestFocus();
      await tester.pump();
      await shiftTab(tester);
      expect(_focusedTooltip(), 'Toggle units');
      await press(tester, LogicalKeyboardKey.tab);
      expect(_focusedTooltip(), 'Refresh');

      await press(tester, LogicalKeyboardKey.enter);
      expect(refreshes, 1);
      setHost(() => refreshing = false);
      await tester.pump();
      await tester.pump();
      expect(_focusedTooltip(), 'Refresh', reason: 'focus: ${_focused()}');
      await press(tester, LogicalKeyboardKey.enter);
      expect((refreshes, toggles), (2, 0));
    });

    testWidgets("Convert's Refresh exchange rate, reached by Tab from the To "
        'currency', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final fx = _HeldRate();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
          currencyControllerProvider.overrideWith(() => fx),
          fxHistoryControllerProvider.overrideWith(MockFxHistoryController.new),
        ],
      );
      addTearDown(container.dispose);
      await tester.runAsync(() async {
        container.read(convertPrefsProvider);
        await pumpEventQueue();
        await container
            .read(convertPrefsProvider.notifier)
            .update(
              (p) => p.copyWith(curFrom: 'EUR', curTo: 'USD', curAmount: '1'),
            );
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const ConvertScreen()),
      );
      await tester.pumpAndSettle();
      Focus.of(tester.element(find.byIcon(Icons.refresh))).requestFocus();
      await tester.pump();
      await shiftTab(tester);
      expect(_focused(), 'Copy');
      await shiftTab(tester);
      // The probe's path: the To currency, Copy, Refresh exchange rate.
      final currency = FocusManager.instance.primaryFocus;
      expect(_focused(), isNot(anyOf('a text field', 'Copy', 'Swap')));
      await press(tester, LogicalKeyboardKey.tab);
      expect(_focused(), 'Copy');
      await press(tester, LogicalKeyboardKey.tab);
      expect(_focusedTooltip(), 'Refresh exchange rate');

      await press(tester, LogicalKeyboardKey.enter);
      expect(fx.refreshes, 1);
      expect(find.byIcon(Icons.refresh), findsNothing);
      // While the rate loads, the focus is on the currency it fell back to
      // (the scope's previously focused control), not on the route's scope.
      expect(FocusManager.instance.primaryFocus, currency);
      fx.release();
      await tester.pump();
      await tester.pump();
      expect(
        _focusedTooltip(),
        'Refresh exchange rate',
        reason: 'focus: ${_focused()}',
      );
      await press(tester, LogicalKeyboardKey.enter);
      expect(fx.refreshes, 2);
      fx.release();
      await tester.pumpAndSettle();
    });
  });
}

/// The tooltip of the icon button that has the keyboard focus.
String? _focusedTooltip() => FocusManager.instance.primaryFocus?.context
    ?.findAncestorWidgetOfExactType<IconButton>()
    ?.tooltip;

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

const _eurUsd = FxResult(
  from: 'EUR',
  to: 'USD',
  amount: 1,
  converted: 1.0812,
  rate: 1.0812,
  asOf: '2026-11-16',
);

/// A loaded EUR → USD rate; a refresh holds until [release].
class _HeldRate extends MockCurrencyController {
  int refreshes = 0;
  Completer<void>? _hold;

  void release() => _hold?.complete();

  @override
  FxState build() => const FxState(phase: FxPhase.done, result: _eurUsd);

  @override
  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) async {
    if (!force) return;
    refreshes++;
    state = FxState(phase: FxPhase.working, result: state.result);
    final hold = _hold = Completer<void>();
    await hold.future;
    state = const FxState(phase: FxPhase.done, result: _eurUsd);
  }
}
