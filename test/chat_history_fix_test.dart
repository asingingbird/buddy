import 'dart:async';
import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Chat extends ChatController {
  String id = 'open';
  bool failOpen = false;
  int epoch = 0;
  final stoppedSessions = <String>[];
  @override
  void stopSession(String sessionId) => stoppedSessions.add(sessionId);
  @override
  int get sessionOperationEpoch => epoch;
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => id;
  @override
  void newSession() {
    epoch++;
    id = 'new';
    state = const ChatState();
  }

  @override
  Future<void> openSession(String sessionId) async {
    epoch++;
    if (failOpen) throw StateError('secret DB failure');
    id = sessionId;
  }

  void startWork({bool incognito = false}) {
    epoch++;
    state = ChatState(
      incognito: incognito,
      sending: true,
      messages: const [ChatMessage(id: 'b', role: Role.user, text: 'New work')],
    );
  }

  void beginPendingOpen() => epoch++;
}

class _Sessions extends SessionsController {
  final completion = Completer<void>();
  bool started = false;
  @override
  Future<List<SessionRow>> build() async => const [
    SessionRow(
      id: 'open',
      title: 'Saved conversation',
      createdAt: 1,
      updatedAt: 1,
    ),
  ];
  @override
  Future<void> delete(String id) async {
    started = true;
    await completion.future;
    state = const AsyncData([]);
  }
}

void main() {
  Future<({_Chat chat, _Sessions sessions, ProviderContainer container})> host(
    WidgetTester tester, {
    bool modal = false,
    Locale locale = const Locale('en'),
    ThemeData? theme,
  }) async {
    final chat = _Chat();
    final sessions = _Sessions();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(() => chat),
        sessionsControllerProvider.overrideWith(() => sessions),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionsControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        modal
            ? const Scaffold(drawer: HistoryDrawer(), body: SizedBox())
            : const Scaffold(body: HistoryDrawer()),
        locale: locale,
        theme: theme,
      ),
    );
    await tester.pumpAndSettle();
    if (modal) {
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();
    }
    return (chat: chat, sessions: sessions, container: container);
  }

  testWidgets('XC04 Chat history exposes its current row as selected', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await host(tester);
      final row = find
          .ancestor(
            of: find.text('Saved conversation'),
            matching: find.byType(Semantics),
          )
          .evaluate()
          .where(
            (element) =>
                (element.widget as Semantics).properties.selected == true,
          );
      expect(row, hasLength(1));
      expect(
        tester
            .getSemantics(find.byWidget(row.single.widget))
            .flagsCollection
            .isSelected,
        ui.Tristate.isTrue,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('delete detaches open chat immediately and Undo reopens it', (
    tester,
  ) async {
    final h = await host(tester);
    await tester.tap(findTooltip('Delete Saved conversation'));
    await tester.pump();
    expect(h.chat.stoppedSessions, ['open']);
    expect(h.chat.id, 'new');
    expect(find.text('Saved conversation'), findsNothing);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('Saved conversation'), findsOneWidget);
    expect(h.chat.id, 'open');
    expect(h.sessions.started, isFalse);
  });

  for (final reopen in [false, true]) {
    testWidgets(
      'Undo after closing modal History restores untouched chat reopen=$reopen',
      (tester) async {
        final h = await host(tester, modal: true);
        await tester.tap(findTooltip('Delete Saved conversation'));
        await tester.pumpAndSettle();
        expect(h.chat.currentSessionId, 'new');
        final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold));
        scaffold.closeDrawer();
        await tester.pumpAndSettle();
        expect(find.byType(HistoryDrawer), findsNothing);
        if (reopen) {
          scaffold.openDrawer();
          await tester.pumpAndSettle();
          expect(find.byType(HistoryDrawer), findsOneWidget);
          expect(
            find.text('Saved conversation'),
            findsNothing,
            reason: 'CHAT25 pending deletion must survive drawer remount',
          );
          scaffold.closeDrawer();
          await tester.pumpAndSettle();
        }
        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(h.chat.currentSessionId, 'open');
        expect(h.sessions.started, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  }

  test('Undo restoration eligibility fails closed after Chat disposal', () {
    final chat = _Chat();
    final container = ProviderContainer(
      overrides: [chatControllerProvider.overrideWith(() => chat)],
    );
    container.read(chatControllerProvider);
    expect(
      chat.isUntouchedEmptySession(
        sessionId: 'open',
        operationEpoch: 0,
        incognito: false,
      ),
      isTrue,
    );
    container.dispose();
    expect(
      chat.isUntouchedEmptySession(
        sessionId: 'open',
        operationEpoch: 0,
        incognito: false,
      ),
      isFalse,
    );
  });

  for (final action in ['open', 'new', 'send', 'incognito', 'pending open']) {
    testWidgets('Undo restores row without replacing $action work', (
      tester,
    ) async {
      final h = await host(tester);
      await tester.tap(findTooltip('Delete Saved conversation'));
      await tester.pumpAndSettle();
      switch (action) {
        case 'open':
          await h.chat.openSession('b');
        case 'new':
          h.chat.newSession();
        case 'send':
          h.chat.startWork();
        case 'incognito':
          h.chat.startWork(incognito: true);
        case 'pending open':
          h.chat.beginPendingOpen();
      }
      final id = h.chat.currentSessionId;
      final state = h.container.read(chatControllerProvider);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Saved conversation'), findsOneWidget);
      expect(h.chat.currentSessionId, id);
      expect(h.container.read(chatControllerProvider), same(state));
      expect(h.sessions.started, isFalse);
    });
  }

  for (final fails in [false, true]) {
    testWidgets(
      'pending delete keeps row hidden until success or failure fails=$fails',
      (tester) async {
        final h = await host(tester);
        await tester.tap(findTooltip('Delete Saved conversation'));
        await tester.pump();
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 9));
        await tester.pumpAndSettle();
        expect(h.sessions.started, isTrue);
        expect(find.text('Saved conversation'), findsNothing);
        if (fails) {
          h.sessions.completion.completeError(StateError('secret DB failure'));
        } else {
          h.sessions.completion.complete();
        }
        await tester.pumpAndSettle();
        expect(
          find.text('Saved conversation'),
          fails ? findsOneWidget : findsNothing,
        );
        expect(find.textContaining('secret DB failure'), findsNothing);
        if (fails) {
          expect(
            find.text('Could not delete the history item.'),
            findsOneWidget,
          );
        }
      },
    );
  }

  for (final icon in [false, true]) {
    testWidgets(
      'failed History open reports safe error rather than escaping (icon=$icon)',
      (tester) async {
        final h = await host(tester);
        h.chat.id = 'different';
        h.chat.failOpen = true;
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(
          l10nProviderHost(h.container, const Scaffold(body: HistoryDrawer())),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          icon
              ? findTooltip('Open Saved conversation')
              : find.text('Saved conversation'),
        );
        await tester.pumpAndSettle();
        // No View on a saved toast (owner, 2026-11-13, TOAST-2 A); Dismiss
        // keeps its 48 px target.
        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(find.text(l10n.actionView), findsNothing);
        final dismiss = find.ancestor(
          of: findTooltip(l10n.actionDismiss),
          matching: find.byType(IconButton),
        );
        expect(tester.getSize(dismiss).height, greaterThanOrEqualTo(48));
        expect(find.text('Something went wrong.'), findsOneWidget);
        expect(find.textContaining('secret DB failure'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  // The test font draws every glyph a full em wide, so "Conversations" at OS
  // text 1.1 is as wide as Roboto's at 2.0 (beside New chat it breaks, alone on
  // the row it fits); Chinese measures as on a device, at 2.0.
  for (final (locale, scale) in const [
    (Locale('en'), 1.1),
    (Locale('zh'), 2.0),
  ]) {
    testWidgets('CHAT-31.5 the History title never breaks inside a word on a '
        '390 dp phone (${locale.languageCode}, x$scale)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final h = await host(tester, modal: true, locale: locale);
      final l10n = lookupAppLocalizations(locale);
      final title = find.text(l10n.historyConversations);
      // One line: every glyph's box starts at the same top.
      final lines = tester
          .renderObject<RenderParagraph>(title)
          .getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: l10n.historyConversations.length,
            ),
          )
          .map((box) => box.top)
          .toSet();
      expect(lines, hasLength(1));
      final newChat = findTooltip(l10n.chatNewChat);
      final titleBox = tester.getRect(title);
      final button = tester.getRect(newChat);
      if (locale.languageCode == 'en') {
        // Too wide beside the button: the button goes under it, at the end.
        expect(button.top, greaterThanOrEqualTo(titleBox.bottom));
      } else {
        expect(
          button.center.dy,
          moreOrLessEquals(titleBox.center.dy, epsilon: 1),
        );
      }
      expect(tester.takeException(), isNull);
      await tester.tap(newChat);
      await tester.pumpAndSettle();
      expect(h.chat.id, 'new');
      expect(find.byType(HistoryDrawer), findsNothing);
    });
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('CHAT-32.3 History on a phone on its side at OS text x2 and '
        'Text size 20 scrolls its header and search field with the list '
        '(${locale.languageCode})', (tester) async {
      tester.view.physicalSize = const Size(568, 320);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 24);
      tester.view.viewPadding = const FakeViewPadding(top: 24);
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await host(
        tester,
        modal: true,
        locale: locale,
        theme: AppTheme.light(themeSize: UiTextSizeNotifier.maxSize),
      );
      expect(tester.takeException(), isNull);
      final l10n = lookupAppLocalizations(locale);
      // The drawer opens at its title…
      final title = find.text(l10n.historyConversations);
      expect(tester.getRect(title).top, greaterThanOrEqualTo(24));
      // …and scrolling it shows the conversation, whole.
      final row = find.text('Saved conversation');
      await tester.dragUntilVisible(
        row,
        find.byType(HistoryDrawer),
        const Offset(0, -40),
      );
      await tester.pumpAndSettle();
      final rect = tester.getRect(row);
      expect(rect.top, greaterThanOrEqualTo(24));
      expect(rect.bottom, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
    });
  }
}
