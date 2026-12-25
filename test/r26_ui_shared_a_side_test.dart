import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_search_row.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Answers every prompt with the same short reply.
class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta('Here is how it will cite its sources.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));

const _chatModel = ent.Model(
  id: 'm1',
  providerId: 'p1',
  apiName: 'gpt-test',
  displayName: 'GPT Test',
  caps: ent.ModelCapabilities(tools: true),
  tagIds: [],
);

const _imageModel = ent.Model(
  id: 'm2',
  providerId: 'p1',
  apiName: 'gpt-image-1',
  displayName: 'GPT Image',
  caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
  tagIds: [],
);

/// XC-46 (owner, 2026-11-11, recommended option A): on a phone on its side,
/// Android reports a three-button bar or a cutout at the side as side
/// padding. The pages' bodies and the conversation list keep clear of it, as
/// their top bars already do, so nothing runs under the bar and centred rows
/// centre on what you can see; beside the side rail the rail keeps the inset,
/// so nothing gets it twice.
///
/// The real app and shell in an 844×390 window with a 24 px status bar and a
/// 48 px bar at one side; the fonts a phone draws with
/// (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  const size = Size(844, 390);
  const bar = 48.0;
  const left = FakeViewPadding(top: 24, left: bar);
  const right = FakeViewPadding(top: 24, right: bar);

  /// The app with [model] (none: Chat's and Draw's setup).
  Future<ProviderContainer> pumpApp(
    WidgetTester tester,
    FakeViewPadding padding, {
    ent.Model? model = _chatModel,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    if (model != null) {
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
      await repo.upsertModel(model);
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    return container;
  }

  /// An agent with a skill, and a Workshop session on it with one reply.
  Future<void> seedAgent(WidgetTester tester, ProviderContainer c) =>
      tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        await loader.saveSkill(
          const Skill(
            id: 's1',
            name: 'Cite sources',
            description: 'Adds numbered citations',
            instructions: 'Cite.',
          ),
        );
        await loader.saveAgent(
          const Agent(
            id: 'a1',
            name: 'Researcher',
            surface: AgentSurface.chat,
            description: 'Finds and checks sources',
            modelRef: 'p1/m1',
            skillIds: ['s1'],
          ),
        );
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 'w1',
            kind: SessionKind.workshop,
            title: 'S',
            defaultModelRef: 'p1/m1',
            target: '{"type":"agent","id":"a1"}',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        for (final (i, role, text) in [
          (1, Role.user, 'Make it cite sources.'),
          (2, Role.assistant, 'Here is how it will cite its sources.'),
        ]) {
          await sessions.insertMessage(
            StoredMessage(
              id: 'w1_$i',
              sessionId: 'w1',
              createdAt: i,
              message: Message(
                role: role,
                modelRef: role == Role.assistant ? 'p1/m1' : null,
                parts: [TextPart(text)],
              ),
            ),
          );
        }
        await c.read(agentRegistryProvider.notifier).refresh();
      });

  Future<void> push(WidgetTester tester, Widget page) async {
    Navigator.of(
      tester.element(find.byType(Scaffold).last),
    ).push(MaterialPageRoute<void>(builder: (_) => page));
    await tester.pumpAndSettle();
  }

  /// Every text and icon drawn in [page]'s body (under its top bar, on
  /// screen): none of it may reach into the bar at [side].
  void expectClearOfBar(WidgetTester tester, Finder page, AxisDirection side) {
    final under = <String>[];
    final body = find.descendant(of: page, matching: find.byType(RichText));
    for (final element in body.evaluate()) {
      if (element.findAncestorWidgetOfExactType<AppBar>() != null) continue;
      final box = element.renderObject! as RenderBox;
      if (!box.hasSize || !box.attached || box.size.isEmpty) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.top >= size.height || rect.bottom <= 0) continue;
      final text = (element.widget as RichText).text.toPlainText();
      if (text.trim().isEmpty) continue;
      final inBar = side == AxisDirection.left
          ? rect.left < bar - 0.01
          : rect.right > size.width - bar + 0.01;
      if (inBar) under.add('"$text" $rect');
    }
    expect(under, isEmpty, reason: 'under the side bar');
  }

  testWidgets('XC-46: the agent editor\'s labels, avatar and fields start '
      'beside a bar on the left', (tester) async {
    final c = await pumpApp(tester, left);
    await seedAgent(tester, c);
    c.read(routerProvider).go('/settings/agents');
    await tester.pumpAndSettle();
    await push(
      tester,
      AgentEditorScreen(agent: c.read(agentLibraryProvider).agent('a1')),
    );
    // Before: IDENTITY, the field labels and the avatar's letter from 16.
    expectClearOfBar(
      tester,
      find.byType(AgentEditorScreen),
      AxisDirection.left,
    );
  });

  testWidgets('XC-46: the Agents search field starts beside a bar on the '
      'left, in line with the rows', (tester) async {
    final c = await pumpApp(tester, left);
    await seedAgent(tester, c);
    c.read(routerProvider).go('/settings/agents');
    await tester.pumpAndSettle();
    // Before: the magnifier at 24-48, under the bar.
    final row = find.byType(AgentsSearchRow).first;
    final icon = find.descendant(of: row, matching: find.byType(Icon));
    expect(tester.getRect(icon.first).left, greaterThanOrEqualTo(bar));
    expect(
      tester
          .getRect(find.descendant(of: row, matching: find.byType(TextField)))
          .left,
      bar + 16,
    );
  });

  testWidgets('XC-46: the Workshop\'s reply and its Copy start beside a bar on '
      'the left', (tester) async {
    final c = await pumpApp(tester, left);
    await seedAgent(tester, c);
    c.read(routerProvider).go('/settings/agents');
    await tester.pumpAndSettle();
    await push(tester, const WorkshopScreen(sessionId: 'w1'));
    // Before: the reply from 16 and its Copy at 8-56.
    for (final copy in find.byType(CopyButton).evaluate()) {
      expect(
        tester.getRect(find.byWidget(copy.widget)).left,
        greaterThanOrEqualTo(bar),
      );
    }
    expectClearOfBar(tester, find.byType(WorkshopScreen), AxisDirection.left);
  });

  testWidgets('XC-46: with a bar on the right, the Workshop\'s Conversation / '
      'Changes centre under its model button and your message ends before the '
      'bar', (tester) async {
    final c = await pumpApp(tester, right);
    await seedAgent(tester, c);
    c.read(routerProvider).go('/settings/agents');
    await tester.pumpAndSettle();
    await push(tester, const WorkshopScreen(sessionId: 'w1'));
    await tester.drag(
      find.textContaining('Here is how', findRichText: true).first,
      const Offset(0, 300),
    );
    await tester.pumpAndSettle();
    // The Workshop has no title, as Chat (owner, 2026-11-16): its model
    // button is centred on the top bar instead.
    final model = tester.getRect(
      find.descendant(
        of: find.byType(WorkshopScreen),
        matching: find.byType(ScrollableModelBar),
      ),
    );
    final segments = tester.getRect(find.byType(SegmentedButton<bool>));
    // Before: 422 under a title at 398.
    expect(segments.center.dx, moreOrLessEquals(model.center.dx, epsilon: 1));
    expect(model.center.dx, moreOrLessEquals((size.width - bar) / 2));
    expectClearOfBar(tester, find.byType(WorkshopScreen), AxisDirection.right);
  });

  testWidgets('XC-46: Chat\'s message and its Copy end before a bar on the '
      'right', (tester) async {
    await pumpApp(tester, right);
    final field = find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, 'Make it cite sources.');
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(_en.actionSend));
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 15));
    }
    await tester.pumpAndSettle();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('Make it cite sources.'), findsOneWidget);
    // Before: the message's Copy at 805-820, under the bar.
    for (final copy in find.byType(CopyButton).evaluate()) {
      expect(
        tester.getRect(find.byWidget(copy.widget)).right,
        lessThanOrEqualTo(size.width - bar),
      );
    }
    expectClearOfBar(tester, find.byType(ChatScreen), AxisDirection.right);
  });

  testWidgets('XC-46: Translate ends before a bar on the right, and beside the '
      'rail a bar on the left is not added twice', (tester) async {
    final c = await pumpApp(tester, right);
    c.read(routerProvider).go('/tools/translate');
    await tester.pumpAndSettle();
    // Before: the Search field and the card to 816.
    expectClearOfBar(tester, find.byType(TranslateScreen), AxisDirection.right);
    final page = find.byType(TranslateScreen);
    final field = find.descendant(of: page, matching: find.byType(TextField));
    final noBarGap =
        tester.getRect(field.first).left - tester.getRect(page).left;

    tester.view.padding = left;
    tester.view.viewPadding = left;
    await tester.pumpAndSettle();
    // The rail (and its grey) takes the bar; the page starts past both.
    expect(tester.getRect(page).left, greaterThan(bar));
    // The page starts its field as without a bar: the inset isn't added
    // twice.
    expect(
      tester.getRect(field.first).left - tester.getRect(page).left,
      noBarGap,
    );
  });

  testWidgets('XC-46: the Backup & restore cards end before a bar on the '
      'right', (tester) async {
    final c = await pumpApp(tester, right);
    c.read(routerProvider).go('/settings/backup');
    await tester.pumpAndSettle();
    final page = find.byType(BackupSettingsScreen);
    final cards = find.descendant(
      of: page,
      matching: find.byType(SettingsCard),
    );
    expect(cards, findsWidgets);
    // Before: the cards to 820, the visible edge at 796.
    for (final card in cards.evaluate()) {
      expect(
        tester.getRect(find.byWidget(card.widget)).right,
        lessThanOrEqualTo(size.width - bar),
      );
    }
    expectClearOfBar(tester, page, AxisDirection.right);
  });

  // The eleventh review's Left: an empty Chat or Draw, and agent Test's empty
  // page, go through `EmptyConversationPage`, which was outside the list's
  // side inset: their greeting, setup and Test's note centred on the window,
  // 24 px right of the title and the message box (460.5 against 436.5).
  for (final (name, path, model, texts) in [
    ('Chat\'s greeting', '/chat', _chatModel, [_en.chatEmptyGreeting]),
    (
      'Chat\'s setup',
      '/chat',
      null,
      [_en.chatNoProviderTitle, _en.chatNoProviderBody],
    ),
    ('Draw\'s greeting', '/draw', _imageModel, [_en.drawEmptyState]),
    (
      'Draw\'s setup',
      '/draw',
      null,
      [_en.drawNoModelTitle, _en.drawNoModelInstructions],
    ),
  ]) {
    testWidgets('XC-46: with a bar on the right, an empty page\'s $name '
        'centres on the message box and ends before the bar', (tester) async {
      final c = await pumpApp(tester, right, model: model);
      c.read(routerProvider).go(path);
      await tester.pumpAndSettle();
      final page = find.byType(path == '/chat' ? ChatScreen : DrawScreen);
      final box = tester.getRect(
        find.descendant(of: page, matching: find.byType(ComposerShell)),
      );
      final centred = [
        for (final text in texts)
          find.descendant(of: page, matching: find.text(text)),
        if (model == null)
          find.descendant(of: page, matching: find.byType(ModelSetupButton)),
      ];
      for (final part in centred) {
        expect(
          tester.getRect(part).center.dx,
          moreOrLessEquals(box.center.dx, epsilon: 1),
        );
      }
      expectClearOfBar(tester, page, AxisDirection.right);
    });
  }
}
