import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/workshop/helper_skills.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

final _en = lookupAppLocalizations(const Locale('en'));
final _zh = lookupAppLocalizations(const Locale('zh'));

/// The owner's WEB-1 A (2026-11-20): Buddy's web tools, which both search
/// the web and read pages, are named Web access | 联网访问 wherever the app
/// and the guides name them, not Web search | 联网搜索; a search itself keeps
/// its name. The words are written out, so a test can't pass through the
/// keys.
void main() {
  group('the app names the feature Web access', () {
    test('en', () {
      expect(_en.chatWebToggle, 'Web access');
      expect(_en.chatWebUnsupported, "Web access (this model can't use tools)");
      expect(_en.settingsWebSearch, 'Web access');
      expect(_en.webSearchEngines, 'Search engines');
      expect(_en.chatWebAccess, 'Web access');
      expect(_en.chatSearchCount(1), '1 search');
      expect(_en.chatSearchCount(2), '2 searches');
      expect(_en.chatFetchCount(1), '1 page read');
      expect(_en.chatFetchCount(2), '2 pages read');
      expect(
        _en.skillLegacyToolsNotImported,
        'Legacy skill tool grants were not imported. Set Web access '
        "explicitly in the agent's settings if needed.",
      );
      // A search itself keeps its name.
      expect(_en.workshopToolWebSearch, 'web search');
    });

    test('zh', () {
      expect(_zh.chatWebToggle, '联网访问');
      expect(_zh.chatWebUnsupported, '联网访问（当前模型无法使用工具）');
      expect(_zh.settingsWebSearch, '联网访问');
      expect(_zh.webSearchEngines, '搜索引擎');
      expect(_zh.chatWebAccess, '联网访问');
      expect(_zh.chatSearchCount(2), '2 次搜索');
      expect(_zh.chatFetchCount(2), '读取 2 个网页');
      expect(
        _zh.skillLegacyToolsNotImported,
        '未导入旧技能的工具权限。如有需要，请在智能体设置中明确启用“联网访问”。',
      );
      expect(_zh.workshopToolWebSearch, '联网搜索');
    });

    test('every notice that sends you to the page names it', () {
      final en = [
        _en.searchRedirectRefused('https://x.example'),
        _en.searchRedirectRefusedKeyless('https://x.example'),
        _en.webSearchKeyLimitNotice('Tavily'),
        _en.webSearchKeyInvalidNotice('Tavily'),
        _en.keyStoreReenterKey,
        _en.keyStoreHardwareChanged,
      ];
      final zh = [
        _zh.searchRedirectRefused('https://x.example'),
        _zh.searchRedirectRefusedKeyless('https://x.example'),
        _zh.webSearchKeyLimitNotice('Tavily'),
        _zh.webSearchKeyInvalidNotice('Tavily'),
        _zh.keyStoreReenterKey,
        _zh.keyStoreHardwareChanged,
      ];
      for (final text in en) {
        expect(text, contains('Settings → Web access'));
        expect(text, isNot(contains('Web search')));
      }
      for (final text in zh) {
        expect(text, contains('设置 → 联网访问'));
        expect(text, isNot(contains('联网搜索')));
      }
    });

    test("the Workshop helper names Buddy's option as the app does", () {
      final text = [
        WorkshopHelperSkills.createSkills,
        WorkshopHelperSkills.addMcpServers(),
      ].join('\n');
      expect(text, isNot(contains('Web search')));
      expect(text, contains('while Web access is on'));
    });
  });

  group("the reply's card", () {
    const searches = [
      SearchEntry(query: 'riverpod 3 migration', ok: true, engine: 'tavily'),
      SearchEntry(query: 'riverpod build lifecycle', ok: true, engine: 'exa'),
      SearchEntry(
        query: 'https://riverpod.dev/docs/whats_new',
        ok: true,
        engine: 'web_fetch',
      ),
      SearchEntry(
        query: 'https://pub.dev/packages/flutter_riverpod',
        ok: true,
        engine: 'web_fetch',
      ),
    ];
    for (final (lang, header) in [
      ('en', 'Web access · 2 searches · 2 pages read'),
      ('zh', '联网访问 · 2 次搜索 · 读取 2 个网页'),
    ]) {
      testWidgets('$lang: “$header”', (tester) async {
        await tester.pumpWidget(
          l10nHost(
            const SearchesBlock(searches: searches, fontSize: 13),
            locale: Locale(lang),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(header), findsOneWidget);
      });
    }

    // A page that failed to load is not counted as read: it shows as its
    // red row and the card's red icon, and when every page failed the
    // header names no page (owner, 2026-11-28, CHAT-57.12 A).
    const read = SearchEntry(
      query: 'https://riverpod.dev/docs/whats_new',
      ok: true,
      engine: 'web_fetch',
    );
    const failed = SearchEntry(
      query: 'https://pub.dev/packages/flutter_riverpod',
      ok: false,
      engine: 'web_fetch',
    );
    const failedToo = SearchEntry(
      query: 'https://example.com/gone',
      ok: false,
      engine: 'web_fetch',
    );
    const declined = SearchEntry(
      query: 'https://example.org/asked',
      ok: false,
      engine: 'web_fetch',
      declined: true,
    );
    for (final (lang, entries, header) in [
      ('en', [read, failed], 'Web access · 1 page read'),
      ('zh', [read, failed], '联网访问 · 读取 1 个网页'),
      ('en', [failed, failedToo], 'Web access'),
      ('zh', [failed, failedToo], '联网访问'),
      (
        'en',
        [read, failed, declined],
        'Web access · 1 page read · 1 page declined',
      ),
      ('zh', [read, failed, declined], '联网访问 · 读取 1 个网页 · 已拒绝打开 1 个网页'),
      (
        'en',
        [const SearchEntry(query: 'riverpod', ok: true, engine: 'exa'), failed],
        'Web access · 1 search',
      ),
    ]) {
      testWidgets('$lang, ${entries.where((s) => !s.ok).length} not read: '
          '“$header”', (tester) async {
        await tester.pumpWidget(
          l10nHost(
            SearchesBlock(searches: entries, fontSize: 13),
            locale: Locale(lang),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(header), findsOneWidget);
        // The failure still turns the card's icon red.
        final icon = tester.widget<Icon>(
          find.descendant(
            of: find.byType(SearchesBlock),
            matching: find.byIcon(AppIcons.webSearch),
          ),
        );
        final context = tester.element(find.byType(SearchesBlock));
        expect(icon.color, Theme.of(context).colorScheme.error);
      });
    }
  });

  group("the Settings page's title and section", () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));
    for (final (lang, title, section) in [
      ('en', 'Web access', 'SEARCH ENGINES'),
      ('zh', '联网访问', '搜索引擎'),
    ]) {
      testWidgets(lang, (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
          ],
        );
        addTearDown(c.dispose);
        tester.view.physicalSize = const Size(1000, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const WebSearchSettingsScreen(),
            locale: Locale(lang),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(title), findsWidgets);
        expect(find.text(section), findsOneWidget);
        expect(find.textContaining('Web search'), findsNothing);
        expect(find.textContaining('联网搜索'), findsNothing);
      });
    }
  });

  group('the guides', () {
    String read(String path) => File(path).readAsStringSync();
    final guides = [
      for (final lang in ['en', 'zh'])
        for (final file in Directory(
          'website/content/$lang',
        ).listSync(recursive: true).whereType<File>())
          if (file.path.endsWith('.md')) file.path,
    ];

    test('name the feature, its switch and its page Web access', () {
      for (final path in guides) {
        final text = read(path);
        for (final old in [
          '**Web search**',
          'Settings → Web search',
          '[Web search]',
          '# Web search',
          '**联网搜索**',
          '设置 → 联网搜索',
          '[联网搜索]',
          '# 联网搜索',
        ]) {
          expect(text, isNot(contains(old)), reason: '$path: $old');
        }
      }
      final page = read('website/content/en/settings/web-search.md');
      expect(page, startsWith('# Web access\n'));
      expect(page, contains('## Search engines { #web-search-engines }'));
      expect(
        read('website/content/zh/settings/web-search.md'),
        startsWith('# 联网访问\n'),
      );
      expect(
        read('website/content/en/troubleshooting.md'),
        contains('## Web access { #web-search }'),
      );
    });

    test("the site's navigation", () {
      final nav = read('website/mkdocs.yml');
      expect(nav, contains('      - Web access: settings/web-search.md\n'));
      expect(nav, contains('            Web access: 联网访问\n'));
      expect(nav, isNot(contains('Web search')));
    });
  });
}
