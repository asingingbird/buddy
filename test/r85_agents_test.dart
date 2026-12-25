import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/agent_history_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The agents and skills findings of the nineteenth-review rounds that need
/// no owner choice (round 85): each test fails at `0bf43ede`.
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  group('AGT-47 line 13: a row\'s model, count and Used by stay whole where '
      'the line ends on one of their spaces', () {
    // Widths where, at `0bf43ede`, a part that fits its line broke at a
    // space the line ended on (the engine breaks there, word joiners or
    // not): the five models, and Used by on the Skills page. They were
    // measured beside a row's buttons; the one ⋮ that replaced them
    // (owner, 2026-11-19, MENU-1 A) gives an agent's text 96 px and a
    // skill's 48, so these windows are that much narrower than the ones
    // measured, which keeps the same text widths.
    const agentWidths = {
      'en': [262, 263, 264, 268, 269, 270, 271, 285, 286, 287, 308, 309, 312],
      'zh': [263, 265, 279, 281, 282, 284, 288, 290, 305, 307, 330, 332],
    };
    const skillWidths = {
      'en': [348, 350, 364, 366, 374, 376],
      'zh': [278, 281, 392, 394],
    };

    for (final lang in ['en', 'zh']) {
      testWidgets('$lang: Settings › Agents rows keep each model and count '
          'whole, and are read with ordinary spaces', (tester) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        for (final width in agentWidths[lang]!) {
          final rows = await _rows(tester, lang, width.toDouble());
          for (final (i, row) in rows.indexed) {
            final model = i == 0 ? l10n.agentModelAny : _modelNames[i];
            final count = l10n.agentSkillCount(i == 4 ? 2 : 1);
            final reason = '$width: ${row.lines}';
            for (final part in [model, count]) {
              expect(
                row.lines.where((l) => l.contains(part)),
                hasLength(1),
                reason: '$part, $reason',
              );
            }
            expect(row.lines.first, startsWith(lang == 'en' ? 'Finds' : '帮你'));
            expect(row.spoken, '${_description(lang)} · $model · $count');
          }
        }
      });

      testWidgets('$lang: Settings › Skills rows keep Used by whole', (
        tester,
      ) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        for (final width in skillWidths[lang]!) {
          final rows = await _rows(
            tester,
            lang,
            width.toDouble(),
            page: const SkillsScreen(),
          );
          final library = _library(lang);
          for (final (i, row) in rows.indexed) {
            final skill = library.skills[i];
            final usedBy = l10n.skillUsedBy(
              library.agentsUsing(skill.id).length,
            );
            expect(
              row.lines.where((l) => l.contains(usedBy)),
              hasLength(1),
              reason: '$width: ${row.lines}',
            );
            expect(row.spoken, '${skill.description} · $usedBy');
          }
        }
      });
    }

    testWidgets('en, 264 px (the 360 px measured): Tutor (GPT-5 mini) keeps '
        'the description\'s first words and its model whole, drawn smaller', (
      tester,
    ) async {
      final tutor = (await _rows(tester, 'en', 264))[1];
      expect(tutor.lines, ['Finds and s… ·', 'GPT-5 mini · 1 skill']);
      expect(tutor.scale, inExclusiveRange(0.6, 1));
    });

    testWidgets('zh, 284 px (the 380 px measured): 家教 (GPT-5 mini) the '
        'same', (tester) async {
      final tutor = (await _rows(tester, 'zh', 284))[1];
      expect(tutor.lines, ['帮你查找并总结… ·', 'GPT-5 mini · 1 个技能']);
      expect(tutor.scale, inExclusiveRange(0.6, 1));
    });
  });

  group('AGT-52 line 1: History counts a version whose servers differ as '
      'changed while their names load', () {
    for (final lang in ['en', 'zh']) {
      testWidgets('$lang: a version whose only change is a deleted server '
          'never reads "Same as the current version."', (tester) async {
        final l10n = lookupAppLocalizations(Locale(lang));
        final h = await _History.open(tester, lang);
        // The kept names of deleted servers are still being read: the
        // servers are left out (REG-276.2), the change still counted.
        await h.expand();
        expect(find.text(l10n.historyNoDifference), findsNothing);
        expect(h.section(l10n.agentSectionSettings), findsOneWidget);
        // Only the settings: every other field is the same.
        expect(find.byType(SettingsSectionLabel), findsOneWidget);
        expect(find.textContaining('${l10n.agentTools} · '), findsNothing);
        expect(h.restore().onPressed, isNotNull);
        h.names.complete();
        await _settle(tester);
        await h.expand();
        final tools = '${l10n.agentTools} · ${_notion(lang)}';
        expect(find.textContaining(tools), findsNWidgets(2));
        expect(h.restore().onPressed, isNotNull);
        await h.close();
      });
    }

    testWidgets('servers alike in both versions are not counted', (
      tester,
    ) async {
      final l10n = lookupAppLocalizations(const Locale('en'));
      final h = await _History.open(tester, 'en', change: _Change.description);
      await h.expand();
      expect(h.section(l10n.agentDescription), findsOneWidget);
      expect(h.section(l10n.agentSectionSettings), findsNothing);
      h.names.complete();
      await h.close();
    });

    testWidgets('a server list that can\'t be read counts them too', (
      tester,
    ) async {
      final l10n = lookupAppLocalizations(const Locale('en'));
      final h = await _History.open(tester, 'en', failing: true);
      h.names.complete();
      await _settle(tester);
      await h.expand();
      expect(find.text(l10n.historyNoDifference), findsNothing);
      expect(h.section(l10n.agentSectionSettings), findsOneWidget);
      expect(h.restore().onPressed, isNotNull);
      await h.close();
    });
  });
}

const _modelNames = [
  '',
  'GPT-5 mini',
  'GPT-5x mini',
  'DeepSeek V3.2',
  'Claude Sonnet 5.5',
];

String _description(String lang) => lang == 'en'
    ? 'Finds and summarizes papers on any topic you name'
    : '帮你查找并总结任何主题的论文和资料来源';

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      for (final (id, name) in [
        ('gpt', 'GPT-5 mini'),
        ('gpt5x', 'GPT-5x mini'),
        ('deepseek', 'DeepSeek V3.2'),
        ('claude', 'Claude Sonnet 5.5'),
      ])
        ent.Model(id: id, providerId: 'p', apiName: id, displayName: name),
    ],
  );
}

class _Agents extends AgentsNotifier {
  _Agents(this.agents);
  final List<Agent> agents;
  @override
  Future<List<Agent>> build() async => agents;
}

class _Registry extends AgentRegistry {
  _Registry(this.lib);
  final AgentLibrary lib;
  @override
  Future<AgentLibrary> build() async => lib;
}

/// The Agents page's five rows, one per model (the last with two skills),
/// each with the same description; and the skills they use.
AgentLibrary _library(String lang) {
  final names = lang == 'en'
      ? ['Researcher', 'Tutor', 'Tutor X', 'Editor', 'Planner']
      : ['研究助理', '家教', '家教 X', '编辑', '规划师'];
  return AgentLibrary(
    agents: [
      for (final (i, model) in [
        null,
        'gpt',
        'gpt5x',
        'deepseek',
        'claude',
      ].indexed)
        Agent(
          id: 'a$i',
          name: names[i],
          surface: AgentSurface.chat,
          description: _description(lang),
          modelRef: model == null ? null : 'p/$model',
          skillIds: i == 4 ? const ['s', 't'] : const ['s'],
        ),
    ],
    skills: [
      Skill(
        id: 's',
        name: lang == 'en' ? 'Sources' : '资料来源',
        description: lang == 'en'
            ? 'Cites a source for every claim it makes in a reply'
            : '回复中的每个说法都注明出处和资料来源',
        instructions: 'Cite a source for every claim.',
      ),
      Skill(
        id: 't',
        name: lang == 'en' ? 'Tone' : '语气',
        description: lang == 'en' ? 'Keeps a warm and plain tone' : '保持温和朴素的语气',
        instructions: 'Be warm.',
      ),
    ],
  );
}

class _Row {
  _Row(this.lines, this.scale, this.spoken);
  final List<String> lines;

  /// The model's share of its size where drawn smaller, else null.
  final double? scale;
  final String spoken;
}

/// [page] (Settings › Agents) at [width] px with [_library]'s rows: each
/// row's lines as drawn, and its words as a screen reader reads them.
Future<List<_Row>> _rows(
  WidgetTester tester,
  String lang,
  double width, {
  Widget page = const AgentsScreen(),
}) async {
  tester.view.physicalSize = Size(width, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final library = _library(lang);
  final db = AppDatabase(NativeDatabase.memory());
  final c = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      providersControllerProvider.overrideWith(_Providers.new),
      agentsProvider.overrideWith(() => _Agents(library.agents)),
      agentRegistryProvider.overrideWith(() => _Registry(library)),
    ],
  );
  addTearDown(() async {
    c.dispose();
    await db.close();
  });
  await tester.runAsync(() => c.read(providersControllerProvider.future));
  await tester.pumpWidget(
    l10nProviderHost(
      c,
      page,
      locale: Locale(lang),
      theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
    ),
  );
  await tester.pumpAndSettle();
  final rows = <_Row>[];
  for (final element in find.byType(TailKeptText).evaluate()) {
    Finder inRow(Type type) => find.descendant(
      of: find.byElementPredicate((e) => e == element),
      matching: find.byType(type),
    );
    final p = tester.renderObject<RenderParagraph>(inRow(RichText));
    final root = p.text as TextSpan;
    final base = root.style!.fontSize!;
    double? scale;
    root.visitChildren((span) {
      final size = span.style?.fontSize;
      if (span != root && size != null) scale = size / base;
      return true;
    });
    final text = tester.widget<Text>(inRow(Text));
    rows.add(_Row(_lines(p), scale, text.semanticsLabel ?? text.data ?? ''));
  }
  await tester.pumpWidget(const SizedBox());
  return rows;
}

/// [p]'s lines as drawn, past its line breaks, with the drawing-only joiners
/// taken out and its no-break spaces read as spaces.
List<String> _lines(RenderParagraph p) {
  final text = p.text.toPlainText();
  final painter = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    maxLines: p.maxLines,
    ellipsis: p.overflow == TextOverflow.ellipsis ? '…' : null,
    textScaler: p.textScaler,
    locale: p.locale,
    strutStyle: p.strutStyle,
    textWidthBasis: p.textWidthBasis,
    textHeightBehavior: p.textHeightBehavior,
  )..layout(maxWidth: p.constraints.maxWidth);
  final lines = <String>[];
  var offset = 0;
  final count = painter.computeLineMetrics().length;
  while (offset < text.length && lines.length < count) {
    if (text[offset] == '\n') {
      offset++;
      continue;
    }
    final line = painter.getLineBoundary(TextPosition(offset: offset));
    if (line.end <= offset) break;
    lines.add(
      text
          .substring(line.start, line.end)
          .replaceAll('\u2060', '')
          .replaceAll('\u00A0', ' ')
          .trimRight(),
    );
    offset = line.end;
  }
  painter.dispose();
  return lines;
}

const _githubId = 'mcp-111122223333';
const _notionId = 'mcp-0a1b2c3d4e5f';

String _notion(String lang) => lang == 'en' ? 'Notion' : '笔记服务器';

/// Settings whose kept names of deleted servers come only once [names]
/// completes.
class _SlowSettings extends SettingsRepo {
  _SlowSettings(super.db);

  final names = Completer<void>();

  @override
  Future<Map<String, String>> entriesWithPrefix(String prefix) async {
    if (prefix == McpServerRepo.deletedNamePrefix) await names.future;
    return super.entriesWithPrefix(prefix);
  }
}

/// MCP servers whose list can't be read.
class _FailingServers extends McpServerRepo {
  _FailingServers(super.db);

  @override
  Stream<List<McpServerConfig>> watchAll() =>
      Stream.error(StateError('unavailable'));
}

/// What the agent's second save changes.
enum _Change { servers, description }

/// An agent's History: GitHub set up here, Notion deleted with its name
/// kept; the agent saved with both on, then with Notion off, or with only
/// its description changed ([change]).
class _History {
  _History._(this.tester, this.c, this.db, this.settings, this.lang);

  final WidgetTester tester;
  final ProviderContainer c;
  final AppDatabase db;
  final _SlowSettings settings;
  final String lang;

  Completer<void> get names => settings.names;

  static Future<_History> open(
    WidgetTester tester,
    String lang, {
    _Change change = _Change.servers,
    bool failing = false,
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final settings = _SlowSettings(db);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(settings),
        if (failing)
          mcpServerRepoProvider.overrideWith((ref) => _FailingServers(db)),
      ],
    );
    final agent = (await tester.runAsync(() async {
      await SettingsRepo(
        db,
      ).setString(McpServerRepo.deletedNameKey(_notionId), _notion(lang));
      await McpServerRepo(db).upsert(
        McpServerConfig(
          id: _githubId,
          title: 'GitHub',
          url: 'https://github.invalid/mcp',
          createdAt: DateTime(2026, 11),
        ),
      );
      final loader = c.read(agentLoaderProvider);
      const tools = {'mcp:$_githubId': true, 'mcp:$_notionId': true};
      final first = await loader.saveAgent(
        Agent(
          id: 'tutor',
          name: 'Tutor',
          surface: AgentSurface.chat,
          description: 'Helps',
          settings: const AgentSettings(tools: tools),
        ),
      );
      return loader.saveAgent(
        change == _Change.servers
            ? first.copyWith(
                settings: const AgentSettings(
                  tools: {'mcp:$_githubId': true, 'mcp:$_notionId': false},
                ),
              )
            : first.copyWith(description: 'Helps with homework'),
      );
    }))!;
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        AgentHistoryScreen.agent(agent: agent),
        locale: Locale(lang),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await _settle(tester);
    return _History._(tester, c, db, settings, lang);
  }

  /// Opens the one saved version's comparison, where it is listed.
  Future<void> expand() async {
    final l10n = lookupAppLocalizations(Locale(lang));
    final tile = find.text(l10n.historySourceManual);
    if (tile.evaluate().isEmpty) return;
    if (find.text(l10n.historyCompare).evaluate().isEmpty) {
      await tester.tap(tile);
      await _settle(tester);
    }
  }

  /// A changed field's heading in the comparison.
  Finder section(String label) => find.byWidgetPredicate(
    (w) => w is SettingsSectionLabel && w.label == label,
  );

  FilledButton restore() {
    final l10n = lookupAppLocalizations(Locale(lang));
    return tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, l10n.historyRestore),
    );
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
    });
  }
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 200));
  }
}
