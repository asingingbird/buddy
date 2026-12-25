import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Agents extends AgentsNotifier {
  _Agents(this.agents);
  final List<Agent> agents;
  @override
  Future<List<Agent>> build() async => agents;
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  testWidgets(
    'AGT-47.13 empty leads speak only the original tail across rebuilds',
    (tester) async {
      for (final tail in ['Any model · 2 skills', '任意模型 · 2 个技能']) {
        await tester.pumpWidget(
          MaterialApp(
            home: TailKeptText(lead: '', tail: tail),
          ),
        );
        final text = tester.widget<Text>(find.byType(Text));
        expect(text.semanticsLabel ?? text.data, tail);
        // Each part drawn with no-break spaces for its spaces (AGT-47 line
        // 13), joined by the no-break dot as before.
        expect(
          text.data!.replaceAll('\u2060', ''),
          tail
              .split(' · ')
              .map((part) => part.replaceAll(' ', '\u00a0'))
              .join('\u00a0· '),
        );
      }
    },
  );
  for (final locale in ['en', 'zh']) {
    testWidgets('AGT-47.13 each real-font row tail part stays whole $locale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          agentsProvider.overrideWith(
            () => _Agents([
              Agent(
                id: 'one',
                name: locale == 'en' ? 'Researcher' : '研究助理',
                surface: AgentSurface.chat,
                description: locale == 'en'
                    ? 'Finds and summarizes papers on any topic you name'
                    : '帮你查找并总结任何主题的论文和资料来源',
                skillIds: const ['x', 'y'],
              ),
            ]),
          ),
        ],
      );
      addTearDown(c.dispose);
      addTearDown(db.close);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const AgentsScreen(),
          locale: Locale(locale),
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        ),
      );
      await tester.pumpAndSettle();
      final emitted = tester.widget<Text>(
        find.descendant(
          of: find.byType(TailKeptText),
          matching: find.byType(Text),
        ),
      );
      final expectedSpoken = locale == 'en'
          ? 'Finds and summarizes papers on any topic you name · Any model · 2 skills'
          : '帮你查找并总结任何主题的论文和资料来源 · 任意模型 · 2 个技能';
      expect(emitted.semanticsLabel, expectedSpoken);
      expect(emitted.semanticsLabel, isNot(contains('\u2060')));
      expect(emitted.semanticsLabel, isNot(contains('\u00a0')));
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byType(TailKeptText),
          matching: find.byType(RichText),
        ),
      );
      final text = paragraph.text.toPlainText();
      final normalized = text
          .replaceAll('\u2060', '')
          .replaceAll('\u00a0', ' ');
      final parts = locale == 'en'
          ? ['Any model', '2 skills']
          : ['任意模型', '2 个技能'];
      for (final part in parts) {
        expect(normalized, contains(part));
        // A part's spaces are drawn as no-break spaces (AGT-47 line 13).
        final protected = part.characters
            .map((c) => c == ' ' ? '\u00a0' : c)
            .join('\u2060');
        final start = text.indexOf(protected);
        final rawStart = start < 0 ? text.indexOf(part) : start;
        final length = start < 0 ? part.length : protected.length;
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: rawStart, extentOffset: rawStart + length),
          boxHeightStyle: ui.BoxHeightStyle.max,
        );
        expect(boxes.map((b) => b.top).toSet().length, 1, reason: part);
      }
      await tester.pumpWidget(const SizedBox());
    });
  }
  for (final locale in ['en', 'zh']) {
    testWidgets(
      'AGT-47.13 model/count, tokens and Used by speak plain words $locale',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          final l10n = lookupAppLocalizations(Locale(locale));
          final lead = locale == 'en'
              ? 'Keeps answers concise and clear'
              : '让回答简洁清楚';
          final tails = [
            '${l10n.agentModelAny} · ${l10n.agentSkillCount(2)}',
            l10n.chatSkillsTokens('48'),
            l10n.skillUsedBy(2),
          ];
          for (final tail in tails) {
            await tester.pumpWidget(
              l10nHost(
                Center(
                  child: SizedBox(
                    width: 180,
                    child: TailKeptText(lead: lead, tail: tail),
                  ),
                ),
                locale: Locale(locale),
              ),
            );
            final spoken = tester.getSemantics(find.byType(Text)).label;
            expect(spoken, '$lead · $tail'.replaceAll('\u00a0', ' '));
            expect(spoken, isNot(contains('\u2060')));
            expect(spoken, isNot(contains('\u00a0')));
          }
        } finally {
          handle.dispose();
        }
      },
    );
  }
  for (final right in [false, true]) {
    testWidgets(
      'REG-291.1 drag proxy retains consumed side padding right=$right',
      (tester) async {
        tester.view.physicalSize = const Size(800, 500);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            agentsProvider.overrideWith(
              () => _Agents(const [
                Agent(
                  id: 'one',
                  name: 'Researcher',
                  surface: AgentSurface.chat,
                  description: 'Finds papers',
                ),
                Agent(id: 'two', name: 'Tutor', surface: AgentSurface.chat),
              ]),
            ),
          ],
        );
        addTearDown(c.dispose);
        addTearDown(db.close);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            MediaQuery(
              data: MediaQueryData(
                size: const Size(800, 500),
                padding: EdgeInsets.only(
                  left: right ? 0 : 48,
                  right: right ? 48 : 0,
                ),
              ),
              child: const AgentsScreen(),
            ),
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        );
        await tester.pumpAndSettle();
        final list = tester.widget<SliverReorderableList>(
          find.byType(SliverReorderableList),
        );
        final row = find.ancestor(
          of: find.text('Researcher'),
          matching: find.byType(ListTile),
        );
        final child = tester.widget<ListTile>(row);
        final originalPadding = MediaQuery.paddingOf(tester.element(row));
        final proxy = list.proxyDecorator!(
          child,
          0,
          const AlwaysStoppedAnimation(1),
        );
        // Lay out the actual decorator under the overlay's unconsumed padding.
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            home: MediaQuery(
              data: MediaQueryData(
                padding: EdgeInsets.only(
                  left: right ? 0 : 48,
                  right: right ? 48 : 0,
                ),
              ),
              child: Scaffold(body: proxy),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          MediaQuery.paddingOf(tester.element(find.byType(ListTile))),
          originalPadding,
        );
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets('IMP-45 Agents wrapped compact row retains 72 px slot', (
    tester,
  ) async {
    // The row's text as wide as at 600 px beside Duplicate, Share and
    // Delete: one ⋮ gives it 96 px more (owner, 2026-11-19, MENU-1 A).
    tester.view.physicalSize = const Size(504, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        agentsProvider.overrideWith(
          () => _Agents(const [
            Agent(
              id: 'one',
              name: 'Researcher',
              surface: AgentSurface.chat,
              description: 'Finds and summarizes papers on any topic you name',
            ),
          ]),
        ),
      ],
    );
    addTearDown(c.dispose);
    addTearDown(db.close);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const AgentsScreen(),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.ancestor(
      of: find.text('Researcher'),
      matching: find.byType(ListTile),
    );
    final slot = find
        .ancestor(of: tile, matching: find.byType(LayoutBuilder))
        .first;
    expect(tester.getSize(slot).height, 72);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.byType(TailKeptText),
        matching: find.byType(RichText),
      ),
    );
    expect(
      paragraph
          .getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: paragraph.text.toPlainText().length,
            ),
          )
          .map((b) => b.top)
          .toSet()
          .length,
      2,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('IMP-45 agent editor MCP row keeps its slot; on a phone its '
      'Edit and Remove go under its text (REG-275 A)', (tester) async {
    // A server's "On in chats with this agent" wrapped at 360 px beside its
    // switch, Edit and Remove, in a 62 px tile centred in the 72 px slot.
    // Since the owner's REG-275 A (2026-11-19) a phone's row has Edit and
    // Remove under its text: the line is whole on one line, and the row,
    // taller than 72 px, is its slot. (A server not on this device, the row
    // this used, reads "Not added" since the owner's REG-276.2 answer.)
    tester.view.physicalSize = const Size(360, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        mcpServersProvider.overrideWith(
          (ref) => Stream.value([
            McpServerConfig(
              id: 'one',
              title: 'Notes',
              url: 'https://notes.invalid/mcp',
              createdAt: DateTime(2026),
            ),
          ]),
        ),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const AgentEditorScreen(
          agent: Agent(
            id: 'a',
            name: 'Researcher',
            surface: AgentSurface.chat,
            settings: AgentSettings(tools: {'mcp:one': true}),
          ),
        ),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Notes'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    final tile = find.ancestor(
      of: find.text('Notes'),
      matching: find.byType(ListTile),
    );
    final slot = find.ancestor(of: tile, matching: find.byType(MinRowHeight));
    expect(slot, findsOneWidget);
    expect(tester.getSize(tile).height, greaterThan(72));
    expect(tester.getSize(slot).height, tester.getSize(tile).height);
    expect(tester.getTopLeft(tile).dy, tester.getTopLeft(slot).dy);
    const line = 'On in chats with this agent';
    final subtitle = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text(line), matching: find.byType(RichText)),
    );
    expect(
      subtitle
          .getBoxesForSelection(
            const TextSelection(baseOffset: 0, extentOffset: line.length),
            boxHeightStyle: ui.BoxHeightStyle.max,
          )
          .map((b) => b.top)
          .toSet()
          .length,
      1,
    );
    final edit = find.byWidgetPredicate(
      (w) => w is IconButton && w.tooltip == 'Edit server',
    );
    expect(
      tester.getTopLeft(edit).dy,
      tester.getBottomLeft(find.text(line)).dy,
    );
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('IMP-45 agent editor MCP row beside its switch, shorter than '
      '72 px, is centred in its 72 px slot', (tester) async {
    // A row REG-275 A still draws beside its switch: Chinese in a 600 px
    // window at the largest text size, where the title and the line under
    // it take ListTile's compact branch, 71 px tall (XC-61.4 A).
    tester.view.physicalSize = const Size(600, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        mcpServersProvider.overrideWith(
          (ref) => Stream.value([
            McpServerConfig(
              id: 'one',
              title: '笔记',
              url: 'https://notes.invalid/mcp',
              createdAt: DateTime(2026),
            ),
          ]),
        ),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const AgentEditorScreen(
          agent: Agent(
            id: 'a',
            name: 'Researcher',
            surface: AgentSurface.chat,
            settings: AgentSettings(tools: {'mcp:one': true}),
          ),
        ),
        locale: const Locale('zh'),
        theme: AppTheme.light(
          themeSize: 20,
          font: const AppFont(family: 'Roboto'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.ancestor(
      of: find.text('笔记'),
      matching: find.byType(ListTile),
    );
    final slot = find.ancestor(of: tile, matching: find.byType(MinRowHeight));
    expect(slot, findsOneWidget);
    // Beside: Edit starts where the switch ends.
    Rect control(bool Function(Widget) test) => tester.getRect(
      find.descendant(of: tile, matching: find.byWidgetPredicate(test)),
    );
    expect(
      control((w) => w is IconButton && w.tooltip == '编辑服务器').left,
      control((w) => w is AppSwitch).right,
    );
    expect(tester.getSize(tile).height, lessThan(72));
    expect(tester.getSize(slot).height, 72);
    expect(tester.getTopLeft(tile).dy - tester.getTopLeft(slot).dy, 0.5);
    await tester.pumpWidget(const SizedBox());
  });
}
