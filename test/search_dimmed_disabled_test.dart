import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 't2_chat_widgets_test.dart' show RecordingVoice;

/// A chat with [messages] in it, nothing else going on.
class _Chat extends ChatController {
  _Chat(this.messages);
  final List<ChatMessage> messages;
  @override
  String get currentSessionId => 'c';
  @override
  ChatState build() => ChatState(messages: messages);
}

/// The owner's XC-70.17 A (2026-11-25): the dimmed Search, shown before
/// there is anything to search, is disabled where nothing would open (no
/// conversation list is built yet: an empty Chat, Draw or Workshop, Call
/// with its opening topics above the list), looking as it did; a screen
/// reader hears it disabled and Tab skips it. As soon as a list is built
/// it works again, and where the list is built with nothing in it yet
/// (Call's topics in the list) the dimmed Search still opens the bar.
void main() {
  late FollowingListController controller;

  setUp(() => controller = FollowingListController());
  tearDown(() => controller.dispose());

  /// The top bar's Search between two buttons, and the list under it while
  /// [list] holds.
  Future<void> show(
    WidgetTester tester,
    ValueNotifier<bool> list, {
    bool enabled = false,
  }) => tester.pumpWidget(
    l10nHost(
      ValueListenableBuilder<bool>(
        valueListenable: list,
        builder: (_, built, _) => Column(
          children: [
            Row(
              children: [
                TextButton(onPressed: () {}, child: const Text('before')),
                FollowingListSearchButton(
                  controller: controller,
                  enabled: enabled,
                ),
                TextButton(onPressed: () {}, child: const Text('after')),
              ],
            ),
            Expanded(
              child: built
                  ? FollowingListView<String>(
                      items: const [],
                      idOf: (s) => s,
                      itemBuilder: (_, s, _) => Text(s),
                      searchCountOf: (s, query) => query.allMatches(s).length,
                      controller: controller,
                    )
                  : const Text('Ask anything'),
            ),
          ],
        ),
      ),
      scaffold: true,
    ),
  );

  Finder search() => find.descendant(
    of: find.byType(FollowingListSearchButton),
    matching: find.byType(IconButton),
  );

  SemanticsData node(WidgetTester tester) =>
      tester.getSemantics(search()).getSemanticsData();

  testWidgets('with no list it is disabled, looks dimmed as before, and a '
      'tap opens nothing', (tester) async {
    final semantics = tester.ensureSemantics();
    final list = ValueNotifier(false);
    addTearDown(list.dispose);
    await show(tester, list);
    await tester.pump();
    expect(tester.widget<IconButton>(search()).onPressed, isNull);
    final data = node(tester);
    expect(data.flagsCollection.isEnabled.toBoolOrNull(), isFalse);
    expect(data.hasAction(SemanticsAction.tap), isFalse);
    expect('${data.label}${data.tooltip}', 'Search');
    // Today's dimmed look: the icon at 40 % of onSurfaceVariant.
    final icon = tester.widget<Icon>(
      find.descendant(of: search(), matching: find.byType(Icon)),
    );
    final scheme = Theme.of(tester.element(search())).colorScheme;
    expect(icon.color, scheme.onSurfaceVariant.withValues(alpha: 0.4));
    await tester.tap(search(), warnIfMissed: false);
    await tester.pump();
    expect(controller.searchOpen.value, isFalse);
    semantics.dispose();
  });

  testWidgets('with no list Tab skips it', (tester) async {
    final list = ValueNotifier(false);
    addTearDown(list.dispose);
    await show(tester, list);
    await tester.pump();
    Focus.of(tester.element(find.text('before'))).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus!.rect.overlaps(
        tester.getRect(find.text('after')),
      ),
      isTrue,
    );
  });

  testWidgets('once a list is built it works again, dimmed or not, and is '
      'disabled again when the list goes', (tester) async {
    final semantics = tester.ensureSemantics();
    final list = ValueNotifier(false);
    addTearDown(list.dispose);
    await show(tester, list);
    await tester.pump();
    expect(tester.widget<IconButton>(search()).onPressed, isNull);

    // A list with nothing in it yet (Call's topics in the list): the dimmed
    // Search opens the bar.
    list.value = true;
    await tester.pump();
    await tester.pump();
    expect(tester.widget<IconButton>(search()).onPressed, isNotNull);
    expect(node(tester).flagsCollection.isEnabled.toBoolOrNull(), isTrue);
    await tester.tap(search());
    await tester.pump();
    expect(controller.searchOpen.value, isTrue);
    await tester.tap(search());
    await tester.pump();
    expect(controller.searchOpen.value, isFalse);

    list.value = false;
    await tester.pump();
    await tester.pump();
    expect(tester.widget<IconButton>(search()).onPressed, isNull);
    semantics.dispose();
  });

  testWidgets('with messages it is enabled and in its usual colour', (
    tester,
  ) async {
    final list = ValueNotifier(true);
    addTearDown(list.dispose);
    await show(tester, list, enabled: true);
    await tester.pump();
    final icon = tester.widget<Icon>(
      find.descendant(of: search(), matching: find.byType(Icon)),
    );
    expect(icon.color, isNull);
    expect(tester.widget<IconButton>(search()).onPressed, isNotNull);
  });

  for (final (name, messages) in [
    ('an empty Chat', const <ChatMessage>[]),
    (
      'a Chat with a message',
      const [ChatMessage(id: 'u1', role: Role.user, text: 'Hello')],
    ),
  ]) {
    testWidgets('$name: Search is ${messages.isEmpty ? 'disabled' : 'live'}', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          chatControllerProvider.overrideWith(() => _Chat(messages)),
          voiceStatusProvider.overrideWith(RecordingVoice.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        await db.customSelect('SELECT 1').get();
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen()),
        );
      });
      await tester.pump();
      await tester.pump();
      final button = tester.widget<IconButton>(search());
      expect(button.onPressed == null, messages.isEmpty);
      if (messages.isNotEmpty) {
        await tester.tap(search());
        await tester.pump();
        expect(find.byType(FindBar), findsOneWidget);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
}
