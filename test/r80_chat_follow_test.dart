// Probe (eighteenth review, chat): while a reply streams, does Page Up (a
// keyboard scroll through ScrollAction) stop the list following its end, as
// FollowingListView's contract says ("mouse wheel, touch, trackpad, or keys —
// any input")? Compared with a wheel scroll.
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
  @override
  String get currentSessionId => 'fixture';
  void show(List<ChatMessage> messages, {bool sending = false}) =>
      state = state.copyWith(messages: messages, sending: sending);
}

String _reply(int i, int lines) =>
    List.generate(lines, (n) => 'Reply $i line $n.').join('\n\n');

List<ChatMessage> _chat(int streamedLines) => [
  for (var i = 1; i <= 3; i++) ...[
    ChatMessage(id: 'u$i', role: Role.user, text: 'Prompt $i'),
    ChatMessage(
      id: 'a$i',
      role: Role.assistant,
      text: i == 3 ? _reply(3, streamedLines) : _reply(i, 7),
      modelRef: 'p/m',
      streaming: i == 3,
    ),
  ],
];

void main() {
  late AppDatabase db;
  late _Chat chat;
  late ProviderContainer container;

  Future<void> setup() async {
    db = AppDatabase(NativeDatabase.memory());
    chat = _Chat();
    container = ProviderContainer(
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
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  }

  ScrollPosition position(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(FollowingListView<ChatMessage>),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position;

  for (final how in [
    'pageUp',
    'wheel',
    'focus',
    'focusDuringFollow',
    'scrollbar',
  ]) {
    testWidgets('CHAT-45: $how stays where the reader moved during streaming', (
      tester,
    ) async {
      await tester.runAsync(setup);
      chat.show(_chat(4), sending: true);
      tester.view.physicalSize = const Size(900, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final p = position(tester);
      // ignore: avoid_print
      print('$how start pixels=${p.pixels} max=${p.maxScrollExtent}');
      if (how == 'pageUp') {
        // Focus a button in the list (reply 2's Copy), as a click or Tab
        // would, then Page Up.
        await tester.tap(find.byType(EditableText).last);
        await tester.pump();
        var presses = 0;
        bool inList() {
          final ctx = FocusManager.instance.primaryFocus?.context;
          if (ctx == null) return false;
          var inside = false;
          ctx.visitAncestorElements((e) {
            if (e.widget.key == const ValueKey('a2')) {
              inside = true;
              return false;
            }
            return true;
          });
          return inside;
        }

        while (!inList() && presses < 30) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump(const Duration(milliseconds: 50));
          presses++;
        }
        // ignore: avoid_print
        print(
          'focus in reply 2 row=${inList()} after $presses Shift+Tab: ${FocusManager.instance.primaryFocus}',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
      } else if (how == 'wheel') {
        final center = tester.getCenter(
          find.byType(FollowingListView<ChatMessage>),
        );
        final pointer = TestPointer(1, PointerDeviceKind.mouse);
        pointer.hover(center);
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, -600)));
      } else if (how == 'scrollbar') {
        // The scrollbar track uses ScrollPosition.moveTo, not a drag/wheel.
        p.moveTo(p.pixels - 250, duration: const Duration(milliseconds: 100));
      } else {
        if (how == 'focusDuringFollow') {
          chat.show(_chat(5), sending: true);
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
        }
        // A focus move to an earlier row, as Tab or a screen reader makes:
        // Scrollable.ensureVisible on reply 1's prompt.
        final target = tester.element(
          find.text('Prompt 1', skipOffstage: false),
        );
        await Scrollable.ensureVisible(target);
      }
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      final moved = p.pixels;
      expect(moved, lessThan(p.maxScrollExtent - 50));
      // ignore: avoid_print
      print('$how moved: pixels=$moved max=${p.maxScrollExtent}');
      // The next tokens of the streaming reply.
      chat.show(_chat(5), sending: true);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(p.pixels, closeTo(moved, 1));
      // ignore: avoid_print
      print(
        '$how after next token: pixels=${p.pixels} max=${p.maxScrollExtent} '
        '(${(p.pixels - moved).abs() < 1 ? 'STAYED' : 'MOVED BACK TO END'})',
      );
    });
  }
  testWidgets('CHAT-45: Shift+Tab reaches the first reply Retry', (
    tester,
  ) async {
    await tester.runAsync(setup);
    chat.show(_chat(4).map((m) => m.copyWith(streaming: false)).toList());
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(EditableText).last);
    bool firstRetryFocused() {
      final context = FocusManager.instance.primaryFocus?.context;
      if (context == null) return false;
      var firstReply = false;
      var retry = false;
      context.visitAncestorElements((element) {
        if (element.widget.key == const ValueKey('a1')) {
          firstReply = true;
        }
        final widget = element.widget;
        if (widget is Tooltip && widget.message == 'Retry') {
          retry = true;
        }
        return true;
      });
      return firstReply && retry;
    }

    for (var i = 0; i < 200 && !firstRetryFocused(); i++) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(firstRetryFocused(), isTrue);
  });
}
