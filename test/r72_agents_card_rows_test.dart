import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_options_bar.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The owner's request of 2026-11-16: the rows of the options panel's AGENTS
/// card (the agent, Skills, MCP servers) are boxes stacked together, so
/// their highlight fills the row's whole box, not the list rows' rounded
/// rect inside it; the card's own rounded corners clip the first and last.
/// The same in the cards of the Skills and MCP servers sheets those rows
/// open (owner, 2026-11-16). In Chat and the Workshop.

class _Llm extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('ok');
    yield const StreamDone(FinishReason.stop);
  }
}

class _Background implements StreamBackgroundCoordinator {
  @override
  Stream<void> get backgrounded => const Stream.empty();
  @override
  Stream<void> get expired => const Stream.empty();
  @override
  Future<void> updateActiveStreams(
    StreamSource source,
    int activeStreams,
  ) async {}
  @override
  Future<void> dispose() async {}
}

final _en = lookupAppLocalizations(const Locale('en'));

void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
        streamBackgroundCoordinatorProvider.overrideWithValue(_Background()),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
        caps: ent.ModelCapabilities(
          tools: true,
          acceptsTemperature: true,
          acceptsReasoningEffort: true,
        ),
      ),
    );
    await c.read(providersControllerProvider.future);
    for (final (id, name) in [
      ('cite', 'Cite sources'),
      ('plain', 'Plain words'),
      ('tables', 'Tables'),
      ('glossary', 'Glossary'),
      ('outline', 'Outline'),
    ]) {
      await c
          .read(agentRepoProvider)
          .upsertSkill(
            Skill(
              id: id,
              name: name,
              description: 'About $name',
              instructions: '$name.',
            ),
          );
    }
    // Context7 and GitHub as set up before they were built in: each is its
    // entry's built-in server, listed once.
    for (final (i, (id, title, url, galleryId)) in [
      ('ctx', 'Context7', 'https://mcp.context7.com/mcp', 'context7'),
      ('gh', 'GitHub', 'https://api.githubcopilot.com/mcp/', 'github'),
      ('notes', 'Notes', 'https://notes.example/mcp', null),
    ].indexed) {
      await c
          .read(mcpServerRepoProvider)
          .upsert(
            McpServerConfig(
              id: id,
              title: title,
              url: url,
              galleryId: galleryId,
              createdAt: DateTime(2026, 1, 1 + i),
            ),
          );
    }
    await c
        .read(agentsProvider.notifier)
        .save(
          const Agent(
            id: 'a1',
            name: 'Tutor',
            surface: AgentSurface.chat,
            // Two in the agent's card, three in Other skills.
            skillIds: ['cite', 'plain'],
          ),
        );
    await c.read(agentRegistryProvider.notifier).refresh();
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  Future<void> pump(WidgetTester tester, Widget screen, ThemeData theme) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, screen, theme: theme));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
  }

  Finder rowOf(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(ListTile));

  /// Hovers [row] with a mouse and checks the highlight drawn on the card's
  /// ink fills the row's whole box: what the ink paints, through its clips,
  /// covers all four corners of the row's rect (half a pixel in) and its
  /// middle, and nothing just outside it. Then that the row's ink follows a
  /// square-cornered border.
  Future<void> expectBoxHighlight(WidgetTester tester, Finder row) async {
    expect(row, findsOneWidget);
    final card = find.ancestor(of: row, matching: find.byType(SettingsCard));
    expect(card, findsOneWidget, reason: 'the row is in a card');
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    final ink = find.descendant(of: row, matching: find.byType(InkWell)).first;

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(ink));
    await tester.pumpAndSettle();

    final controller = Material.of(tester.element(ink)) as RenderBox;
    final box = tester.renderObject<RenderBox>(ink);
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(controller),
      Offset.zero & box.size,
    );
    final covers = _highlightOn(controller);
    for (final p in [
      rect.topLeft + const Offset(0.5, 0.5),
      rect.topRight + const Offset(-0.5, 0.5),
      rect.bottomLeft + const Offset(0.5, -0.5),
      rect.bottomRight + const Offset(-0.5, -0.5),
      rect.center,
    ]) {
      expect(covers(p), isTrue, reason: 'the highlight covers $p of $rect');
    }
    for (final p in [
      rect.topCenter - const Offset(0, 0.5),
      rect.bottomCenter + const Offset(0, 0.5),
      rect.centerLeft - const Offset(0.5, 0),
      rect.centerRight + const Offset(0.5, 0),
    ]) {
      expect(covers(p), isFalse, reason: 'the highlight stops at $rect');
    }

    // The border the row's ink follows has square corners.
    final border = tester.widget<InkWell>(ink).customBorder;
    expect(border, isA<RoundedRectangleBorder>());
    expect((border! as RoundedRectangleBorder).borderRadius, BorderRadius.zero);

    await mouse.removePointer();
    await tester.pumpAndSettle();
  }

  /// The icons of the options bar's cells, in order.
  List<IconData> cellIcons(WidgetTester tester) => [
    for (final cell
        in tester.widget<CapabilityBar>(find.byType(CapabilityBar)).cells)
      cell.icon,
  ];

  /// The owner's order for the AGENTS area (2026-11-16): agent, Skills, MCP
  /// servers, in the bar's cells and in the card's rows.
  void expectAgentsOrder(WidgetTester tester, Finder first) {
    final icons = cellIcons(tester);
    expect(
      icons.indexOf(AppIcons.skill),
      icons.indexOf(AppIcons.agent) + 1,
      reason: 'the Skills cell is right after the agent\'s',
    );
    expect(
      icons.indexOf(AppIcons.mcpServers),
      icons.indexOf(AppIcons.skill) + 1,
      reason: 'the MCP servers cell is right after Skills',
    );
    final skills = tester.getRect(rowOf(_en.chatSkills));
    final mcp = tester.getRect(rowOf(_en.mcpChatTools));
    expect(skills.top, greaterThanOrEqualTo(tester.getRect(first).bottom));
    expect(mcp.top, greaterThanOrEqualTo(skills.bottom));
  }

  Future<void> pumpChat(WidgetTester tester, ThemeData theme) async {
    c.read(chatControllerProvider.notifier)
      ..setModel('p1/m1')
      ..setAgent('a1');
    await pump(tester, const ChatScreen(), theme);
  }

  Future<void> pumpWorkshop(WidgetTester tester, ThemeData theme) async {
    await tester.runAsync(() async {
      final loaded = Completer<void>();
      final sub = c.listen(workshopControllerProvider, (previous, next) {
        if (previous != null &&
            !identical(previous.options, next.options) &&
            !loaded.isCompleted) {
          loaded.complete();
        }
      });
      c
          .read(workshopControllerProvider.notifier)
          .start(preferredModel: 'p1/m1');
      await loaded.future.timeout(const Duration(seconds: 5));
      sub.close();
    });
    await pump(
      tester,
      Scaffold(
        appBar: AppBar(
          title: WorkshopOptionsBar(
            showReasoning: false,
            onShowReasoningChanged: (_) {},
          ),
        ),
      ),
      theme,
    );
  }

  group('the AGENTS area reads agent, Skills, MCP servers', () {
    testWidgets('in Chat', (tester) async {
      await pumpChat(tester, AppTheme.light());
      expectAgentsOrder(tester, rowOf('Tutor'));
    });

    testWidgets('in the Workshop', (tester) async {
      await pumpWorkshop(tester, AppTheme.light());
      expectAgentsOrder(tester, rowOf(_en.workshopHelperAgent));
    });
  });

  for (final (name, theme) in [
    ('light', AppTheme.light()),
    ('dark', AppTheme.dark()),
  ]) {
    testWidgets('Chat ($name): the agent, Skills and MCP servers rows '
        'highlight their whole box', (tester) async {
      await pumpChat(tester, theme);
      for (final title in ['Tutor', _en.chatSkills, _en.mcpChatTools]) {
        await expectBoxHighlight(tester, rowOf(title));
      }
    });

    testWidgets('the Workshop ($name): its Skills and MCP servers rows the '
        'same', (tester) async {
      await pumpWorkshop(tester, theme);
      for (final title in [_en.chatSkills, _en.mcpChatTools]) {
        await expectBoxHighlight(tester, rowOf(title));
      }
    });
  }

  group('the sheets the AGENTS card opens', () {
    for (final (name, theme) in [
      ('light', AppTheme.light()),
      ('dark', AppTheme.dark()),
    ]) {
      testWidgets('Skills ($name): the rows of the agent\'s card and of '
          'Other skills highlight their whole box', (tester) async {
        await pumpChat(tester, theme);
        await tester.tap(rowOf(_en.chatSkills));
        await tester.pumpAndSettle();
        expect(find.byType(SkillsSheet), findsOneWidget);
        final cards = find.descendant(
          of: find.byType(SkillsSheet),
          matching: find.byType(SettingsCard),
        );
        expect(cards, findsNWidgets(2));
        // Every row of both cards: the agent's two, Other skills' three
        // (first, middle, last).
        for (final title in [
          'Cite sources',
          'Plain words',
          'Tables',
          'Glossary',
          'Outline',
        ]) {
          await expectBoxHighlight(tester, rowOf(title));
        }
      });

      testWidgets('MCP servers ($name): the server rows highlight their '
          'whole box', (tester) async {
        await pumpChat(tester, theme);
        await tester.tap(rowOf(_en.mcpChatTools));
        await tester.pumpAndSettle();
        expect(find.byType(McpToolsSheet), findsOneWidget);
        for (final title in ['Context7', 'GitHub', 'Notes']) {
          await expectBoxHighlight(tester, rowOf(title));
        }
      });
    }
  });
}

/// What [ink] paints for its highlights, replayed: whether a point, in
/// [ink]'s own coordinates, is inside the first visible fill it draws,
/// through the clips around that fill.
bool Function(Offset) _highlightOn(RenderObject ink) {
  final calls = <(Symbol, List<dynamic>)>[];
  expect(
    ink,
    paints..everything((method, args) {
      calls.add((method, args));
      return true;
    }),
  );
  var matrix = Matrix4.identity();
  var clips = <bool Function(Offset)>[];
  final saved = <(Matrix4, List<bool Function(Offset)>)>[];
  // A test in the coordinates of the canvas at this call.
  bool Function(Offset) here(bool Function(Offset) inside) {
    final inverse = Matrix4.inverted(matrix);
    return (p) => inside(MatrixUtils.transformPoint(inverse, p));
  }

  for (final (method, a) in calls) {
    switch (method) {
      case #save:
        saved.add((matrix, clips));
      case #restore:
        (matrix, clips) = saved.removeLast();
      case #translate:
        matrix = matrix.multiplied(
          Matrix4.translationValues(a[0] as double, a[1] as double, 0),
        );
      case #transform:
        matrix = matrix.multiplied(
          Matrix4.fromFloat64List(a[0] as Float64List),
        );
      case #clipRect:
        clips = [...clips, here((a[0] as Rect).contains)];
      case #clipRRect:
        clips = [...clips, here((a[0] as RRect).contains)];
      case #clipPath:
        clips = [...clips, here((a[0] as Path).contains)];
      case #drawRect || #drawRRect || #drawPath
          when (a[1] as Paint).color.a > 0:
        final shape = here(switch (a[0]) {
          final Rect r => r.contains,
          final RRect r => r.contains,
          final Path p => p.contains,
          _ => throw StateError('$method ${a[0]}'),
        });
        final within = clips;
        return (p) => within.every((clip) => clip(p)) && shape(p);
    }
  }
  fail('the ink drew no highlight');
}
