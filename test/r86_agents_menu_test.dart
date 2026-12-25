import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// MENU-1 A (owner, 2026-11-19) and its note: each row on Settings › Agents,
/// Skills and MCP servers ends with one ⋮, "More actions for" its name, in
/// place of its icon buttons, so the name and description get their room.
/// Its menu (the Language list's look, MENU-2 A) holds the row's actions in
/// the buttons' order, each after the button's icon: an agent's Duplicate,
/// Share and Delete, a skill's and a server's Share and Delete; Share with
/// no ellipsis, Delete red, icon and word. Each does what its button did.
void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  void window(WidgetTester tester, Size size, {double scale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    if (scale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
  }

  const words = {
    'en': (duplicate: 'Duplicate', share: 'Share', delete: 'Delete'),
    'zh': (duplicate: '复制', share: '分享', delete: '删除'),
  };

  // The card's rows: a long name and description first.
  List<Agent> agents(String lang) => [
    Agent(
      id: 'a1',
      name: lang == 'en' ? 'Climate research assistant' : '气候与能源政策研究助理',
      surface: AgentSurface.chat,
      description: lang == 'en'
          ? 'Finds, reads and summarizes peer-reviewed climate papers, and '
                'lists every source it cites'
          : '查找、阅读并总结同行评审的气候论文，并列出引用的每个来源',
      modelRef: 'p/claude',
      skillIds: const ['s1'],
    ),
    const Agent(id: 'a2', name: 'Researcher', surface: AgentSurface.chat),
  ];
  List<Skill> skills(String lang) => [
    Skill(
      id: 's1',
      name: lang == 'en' ? 'Summarize academic papers' : '总结学术论文与研究报告',
      description: lang == 'en'
          ? 'Turns a long paper into a short abstract with its key findings, '
                'methods and limits'
          : '把长篇论文变成简短摘要，写明主要发现、方法和局限',
    ),
    const Skill(id: 's2', name: 'Cite sources'),
  ];
  List<McpServerConfig> servers(String lang) => [
    McpServerConfig(
      id: 'kb',
      title: lang == 'en' ? 'Company knowledge base (staging)' : '公司知识库（测试环境）',
      url: 'https://knowledge-base.staging.example.com/mcp',
      createdAt: DateTime(2026),
    ),
    McpServerConfig(
      id: 'c7',
      title: 'Context7',
      url: 'https://mcp.context7.com/mcp',
      galleryId: 'context7',
      createdAt: DateTime(2026, 1, 2),
    ),
  ];
  String firstName(String page, String lang) => switch (page) {
    'agents' => agents(lang).first.name,
    'skills' => skills(lang).first.name,
    _ => servers(lang).first.title,
  };

  /// [page] (agents, skills or mcp) drawn from the card's rows.
  Future<ProviderContainer> library(
    WidgetTester tester,
    String page,
    Locale locale, {
    bool dark = false,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final lang = locale.languageCode;
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
        providersControllerProvider.overrideWith(_Providers.new),
        agentsProvider.overrideWith(() => _Agents(agents(lang))),
        agentRegistryProvider.overrideWith(
          () => _Registry(
            AgentLibrary(agents: agents(lang), skills: skills(lang)),
          ),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.runAsync(db.close);
    });
    await tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      for (final s in servers(lang)) {
        await c.read(mcpServerRepoProvider).upsert(s);
      }
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        switch (page) {
          'agents' => const AgentsScreen(),
          'skills' => const SkillsScreen(),
          _ => const McpServersScreen(),
        },
        locale: locale,
        theme: dark
            ? AppTheme.dark(font: _roboto)
            : AppTheme.light(font: _roboto),
      ),
    );
    await _settle(tester);
    return c;
  }

  for (final page in const ['agents', 'skills', 'mcp']) {
    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final lang = locale.languageCode;
        final l10n = lookupAppLocalizations(locale);
        final w = words[lang]!;
        final run = '$page ${size.width.toInt()} $lang';

        testWidgets('$run: one ⋮ per row, its menu the actions after their '
            'icons, Delete red', (tester) async {
          window(tester, size);
          await library(tester, page, locale);
          final rows = find.byType(ListTile);
          for (final icon in [
            Icons.copy_outlined,
            Icons.ios_share,
            Icons.delete_outline,
          ]) {
            expect(
              find.descendant(of: rows, matching: find.byIcon(icon)),
              findsNothing,
              reason: 'no action buttons left on the rows',
            );
          }
          final more = findTooltip(
            l10n.moreActionsNamed(firstName(page, lang)),
          );
          expect(more, findsOneWidget);
          // The ⋮ takes one button's room: the text keeps the rest.
          expect(
            tester
                .getSize(
                  find.ancestor(of: more, matching: find.byType(IconButton)),
                )
                .width,
            kMinInteractiveDimension,
          );
          final trailing = tester.getRect(
            find.ancestor(of: more, matching: find.byType(IconButton)),
          );
          expect(
            size.width - trailing.left,
            lessThanOrEqualTo(kMinInteractiveDimension + AppSpacing.md + 1),
          );

          await tester.tap(more);
          await tester.pumpAndSettle();
          final theme = AppTheme.light();
          final ink = AppColors.ink(Brightness.light);
          final grey = AppColors.secondaryText(Brightness.light);
          final red = theme.colorScheme.error;
          expect(_items(tester), [
            if (page == 'agents')
              (
                words: w.duplicate,
                icon: Icons.copy_outlined,
                ink: ink,
                iconInk: grey,
              ),
            (words: w.share, icon: Icons.ios_share, ink: ink, iconInk: grey),
            (
              words: w.delete,
              icon: Icons.delete_outline,
              ink: red,
              iconInk: red,
            ),
          ]);
          expect(
            find.descendant(
              of: find.byType(MenuItemButton),
              matching: find.textContaining('…'),
            ),
            findsNothing,
          );
          // The Language list's 10 px panel.
          final panel =
              find
                      .ancestor(
                        of: find.text(w.delete),
                        matching: find.byType(Material),
                      )
                      .evaluate()
                      .firstWhere((e) => (e.widget as Material).elevation > 0)
                      .widget
                  as Material;
          expect(
            (panel.shape! as RoundedRectangleBorder).borderRadius,
            BorderRadius.circular(AppRadius.sm),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  // The room the ⋮ gives back, on a phone: the card's long names on one
  // line, whole, and UNC-359's "Researcher" at 360 px.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    testWidgets('$lang 390: the long names and addresses show whole', (
      tester,
    ) async {
      window(tester, const Size(390, 844));
      for (final page in const ['agents', 'skills', 'mcp']) {
        await library(tester, page, locale);
        RenderParagraph paragraph(String text) =>
            tester.renderObject<RenderParagraph>(
              find.text(text, findRichText: true).first,
            );
        final name = paragraph(firstName(page, lang));
        expect(name.didExceedMaxLines, isFalse, reason: '$page name cut');
        expect(_oneLine(name), isTrue, reason: '$page name on one line');
        if (page == 'mcp') {
          expect(
            _oneLine(paragraph('knowledge-base.staging.example.com')),
            isTrue,
            reason: 'address on one line',
          );
        }
        await tester.pumpWidget(const SizedBox());
      }
    });
  }

  testWidgets('UNC-359: at 360 px "Researcher" shows whole', (tester) async {
    window(tester, const Size(360, 800));
    await library(tester, 'agents', const Locale('en'));
    final name = tester.renderObject<RenderParagraph>(
      find.text('Researcher', findRichText: true).first,
    );
    expect(name.didExceedMaxLines, isFalse);
  });

  testWidgets('very large text on a 320 px phone puts the ⋮ under the name; '
      'at the default size it stays beside, at 320 px too', (tester) async {
    for (final (size, scale, under) in const [
      (Size(320, 800), 2.0, true),
      // Where three buttons went under the text (below 356 px at ×1).
      (Size(320, 800), 1.0, false),
      (Size(390, 844), 1.0, false),
    ]) {
      window(tester, size);
      // Each case's own text size (the last one's stays otherwise).
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await library(tester, 'agents', const Locale('en'));
      final l10n = lookupAppLocalizations(const Locale('en'));
      final more = tester.getRect(
        findTooltip(l10n.moreActionsNamed('Researcher')),
      );
      final name = tester.getRect(find.text('Researcher'));
      expect(more.top >= name.bottom, under, reason: '$size ×$scale');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('dark: Delete is the dark theme\'s red', (tester) async {
    window(tester, const Size(390, 844));
    await library(tester, 'agents', const Locale('en'), dark: true);
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.tap(
      findTooltip(l10n.moreActionsNamed('Climate research assistant')),
    );
    await tester.pumpAndSettle();
    final red = AppTheme.dark().colorScheme.error;
    final delete = _items(tester).last;
    expect((delete.words, delete.ink, delete.iconInk), ('Delete', red, red));
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    final l10n = lookupAppLocalizations(locale);
    final w = words[lang]!;
    testWidgets('$lang: Tab reaches a row then its ⋮; Enter opens it on '
        'Duplicate, the arrows move, Esc returns, Enter on Delete asks; a '
        'screen reader hears the ⋮\'s name and each item\'s words', (
      tester,
    ) async {
      window(tester, const Size(1280, 800));
      final semantics = tester.ensureSemantics();
      await library(tester, 'agents', locale);
      final name = agents(lang).first.name;
      final tooltip = l10n.moreActionsNamed(name);
      final stops = <String>[];
      for (var i = 0; i < 10 && (stops.isEmpty || stops.last != tooltip); i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        stops.add(_focused());
      }
      expect(stops.last, tooltip);
      expect(stops[stops.length - 2], 'row', reason: 'the row comes first');

      final more = findTooltip(tooltip);
      expect(
        tester.getSemantics(more),
        matchesSemantics(
          tooltip: tooltip,
          isButton: true,
          isFocusable: true,
          isFocused: true,
          hasEnabledState: true,
          isEnabled: true,
          hasExpandedState: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(
        tester
            .getSemantics(more)
            .getSemanticsData()
            .flagsCollection
            .isExpanded
            .toBoolOrNull(),
        isTrue,
      );
      final path = [_focused()];
      for (var i = 0; i < 2; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        path.add(_focused());
      }
      expect(path, [w.duplicate, w.share, w.delete]);
      for (final word in [w.duplicate, w.share, w.delete]) {
        expect(
          tester.getSemantics(find.text(word)).getSemanticsData().label,
          word,
          reason: 'read by its words alone; the icon adds nothing',
        );
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text(w.duplicate), findsNothing);
      expect(_focused(), tooltip);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(_focused(), w.delete);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(l10n.agentDelete),
        ),
        findsWidgets,
      );
      semantics.dispose();
    });
  }

  group('each item does what its button did', () {
    late AppDatabase db;
    late _Keys keys;
    late _Files files;
    late FileSelectorPlatform previousFiles;
    late ProviderContainer c;
    final en = lookupAppLocalizations(const Locale('en'));
    // A custom server: a built-in one (Context7, GitHub) has no Delete.
    final notes = McpServerConfig(
      id: 'nt',
      title: 'Notes',
      url: 'https://notes.example.com/mcp',
      authKind: McpAuthKind.bearer,
      createdAt: DateTime(2026),
    );

    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      keys = _Keys();
      files = _Files();
      previousFiles = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = files;
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(keys),
        ],
      );
    });
    tearDown(() async {
      FileSelectorPlatform.instance = previousFiles;
      c.dispose();
      await db.close();
    });

    Future<void> seed(WidgetTester tester) => tester.runAsync(() async {
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
      final loader = c.read(agentLoaderProvider);
      final skill = await loader.saveSkill(
        const Skill(id: 's1', name: 'Summarize', instructions: 'Be brief.'),
      );
      await loader.saveAgent(
        Agent(
          id: 'a1',
          name: 'Researcher',
          surface: AgentSurface.chat,
          skillIds: [skill.id],
        ),
      );
      await c.read(agentRegistryProvider.notifier).refresh();
      await c.read(mcpServerRepoProvider).upsert(notes);
      keys.values[notes.keyRef] = 'notes-SECRET';
    });

    Future<void> open(WidgetTester tester, Widget page, String name) async {
      // Share saves through the desktop's Save as… (the fake [_Files]).
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      window(tester, const Size(1280, 800));
      await seed(tester);
      await tester.pumpWidget(
        l10nProviderHost(c, page, theme: AppTheme.light(font: _roboto)),
      );
      await _settle(tester);
      await tester.tap(findTooltip(en.moreActionsNamed(name)));
      await tester.pumpAndSettle();
    }

    Future<void> finish(WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 9));
    }

    Future<void> choose(WidgetTester tester, String item) async {
      await tester.tap(find.text(item));
      await _settle(tester);
    }

    testWidgets('an agent: Duplicate adds a copy', (tester) async {
      await open(tester, const AgentsScreen(), 'Researcher');
      await choose(tester, 'Duplicate');
      expect(find.text(en.agentCopyName('Researcher')), findsOneWidget);
      await finish(tester);
    });

    testWidgets('an agent: Share saves its file', (tester) async {
      await open(tester, const AgentsScreen(), 'Researcher');
      await choose(tester, 'Share');
      expect(files.saves, 1);
      expect(files.suggestedName, startsWith('Researcher'));
      await finish(tester);
    });

    testWidgets('a skill: Share saves its file; Delete asks first', (
      tester,
    ) async {
      await open(tester, const SkillsScreen(), 'Summarize');
      await choose(tester, 'Share');
      // A skill's Share asks first: a Buddy file or Markdown (owner,
      // 2026-11-21).
      expect(files.saves, 0);
      await choose(tester, en.skillShareBuddy);
      expect(files.saves, 1);
      expect(files.suggestedName, 'Summarize.bs');
      await tester.tap(findTooltip(en.moreActionsNamed('Summarize')));
      await tester.pumpAndSettle();
      await choose(tester, 'Delete');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(en.skillDelete),
        ),
        findsWidgets,
      );
      await finish(tester);
    });

    testWidgets('a server: Share asks about its key; Delete asks first', (
      tester,
    ) async {
      await open(tester, const McpServersScreen(), 'Notes');
      await choose(tester, 'Share');
      expect(find.text(en.mcpShareKeyTitle('Notes')), findsOneWidget);
      await tester.tap(find.text(en.actionCancel));
      await _settle(tester);
      expect(files.saves, 0);
      await tester.tap(findTooltip(en.moreActionsNamed('Notes')));
      await tester.pumpAndSettle();
      await choose(tester, 'Delete');
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text(en.mcpSettingsDelete),
        ),
        findsWidgets,
      );
      await finish(tester);
    });
  });
}

/// The font a phone draws Buddy's text in (the system's, Roboto on
/// Android); the theme's system font is the test font in a test.
const _roboto = AppFont(family: 'Roboto');

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }
}

/// The open menu's items, top to bottom: words, icon, the words' colour and
/// the icon's.
List<({String words, IconData? icon, Color? ink, Color? iconInk})> _items(
  WidgetTester tester,
) {
  final out = <({String words, IconData? icon, Color? ink, Color? iconInk})>[];
  final buttons = find.byType(MenuItemButton).evaluate().toList()
    ..sort(
      (a, b) => tester
          .getTopLeft(find.byWidget(a.widget))
          .dy
          .compareTo(tester.getTopLeft(find.byWidget(b.widget)).dy),
    );
  for (final e in buttons) {
    final button = e.widget as MenuItemButton;
    final scope = find.byWidget(button);
    final icon = button.leadingIcon as Icon?;
    Color? iconInk;
    if (icon != null) {
      iconInk = tester
          .widget<RichText>(
            find.descendant(
              of: find.descendant(of: scope, matching: find.byWidget(icon)),
              matching: find.byType(RichText),
            ),
          )
          .text
          .style
          ?.color;
    }
    out.add((
      words: (button.child! as Text).data!,
      icon: icon?.icon,
      ink: tester
          .renderObject<RenderParagraph>(
            find.descendant(of: scope, matching: find.byWidget(button.child!)),
          )
          .text
          .style
          ?.color,
      iconInk: iconInk,
    ));
  }
  return out;
}

/// Whether [p] is drawn on one line: as tall as its text laid out unbounded.
bool _oneLine(RenderParagraph p) {
  final one = TextPainter(
    text: p.text,
    textDirection: p.textDirection,
    textScaler: p.textScaler,
    strutStyle: p.strutStyle,
    textHeightBehavior: p.textHeightBehavior,
  )..layout();
  final height = one.height;
  one.dispose();
  return (p.size.height - height).abs() < 0.5;
}

/// What has the keyboard: a menu item by its words, a button by its
/// tooltip, a row as "row" (its ListTile, or the 72 px row around it whose
/// highlight fills the row, an agent's since the owner's XC-72.1 A).
String _focused() {
  final ctx = FocusManager.instance.primaryFocus?.context;
  if (ctx == null) return 'none';
  final item = ctx.findAncestorWidgetOfExactType<MenuItemButton>();
  if (item != null) return (item.child! as Text).data!;
  final tip = ctx.findAncestorWidgetOfExactType<Tooltip>()?.message;
  if (tip != null) return tip;
  if (ctx.findAncestorWidgetOfExactType<ListTile>() != null ||
      ctx.findAncestorWidgetOfExactType<FilledMinRow>() != null) {
    return 'row';
  }
  return 'other';
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'claude',
        providerId: 'p',
        apiName: 'claude',
        displayName: 'Claude Sonnet 5.5',
      ),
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
  _Registry(this.library);
  final AgentLibrary library;
  @override
  Future<AgentLibrary> build() async => library;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

/// Save as… that the user cancels, counted.
class _Files extends FileSelectorPlatform {
  var saves = 0;
  String? suggestedName;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    saves++;
    suggestedName = options.suggestedName;
    return null;
  }
}
