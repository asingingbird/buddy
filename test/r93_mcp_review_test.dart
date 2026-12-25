import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/features/settings/mcp/mcp_tool_details.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

final en = lookupAppLocalizations(const Locale('en'));
final zh = lookupAppLocalizations(const Locale('zh'));

/// Review of a changed MCP tool shows what changed when only the order of
/// its `required` list, a required name with no input, or the spaces around
/// its description changed, and draws its JSON as a chat's tool call draws
/// its output: a code block (owner, 2026-11-25, SET-49.1 A and its note);
/// so does an empty `properties` added or dropped, a title equal to the
/// name added or dropped, an input whose schema is true or false changed,
/// and, as a last check, any change no section shows (owner, 2026-11-27,
/// SET-52.1 A).
void main() {
  group('Review', () {
    Map<String, Object?> tool({
      List<Object?>? required,
      String description = 'Search notes.',
      Map<String, Object?> properties = const {
        'query': {'type': 'string'},
        'limit': {'type': 'integer'},
      },
    }) => {
      'name': 'search',
      'description': description,
      'inputSchema': {
        'type': 'object',
        'properties': properties,
        'required': ?required,
      },
    };

    Future<void> review(
      WidgetTester tester,
      Map<String, Object?> before,
      Map<String, Object?> now, {
      Locale locale = const Locale('en'),
    }) async {
      final b = McpToolInfo.fromJson(before)!;
      final n = McpToolInfo.fromJson(now)!;
      expect(b.definitionHash, isNot(n.definitionHash), reason: 'Changed');
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          locale: locale,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: McpReviewDialog(before: b, now: n, acceptAsks: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    /// The JSON code blocks Review shows, as a chat's tool call shows its
    /// output (SET-49.1 A's note): their code, joined.
    List<String> codeBlocks(WidgetTester tester) => [
      for (final md in tester.widgetList<AppMarkdown>(find.byType(AppMarkdown)))
        md.data,
    ];

    testWidgets('required in another order: shown with the rest of the '
        'schema, before and now, as JSON code blocks', (tester) async {
      await review(
        tester,
        tool(required: ['query', 'limit']),
        tool(required: ['limit', 'query']),
      );
      expect(find.text(en.mcpSettingsReviewSchema), findsOneWidget);
      expect(find.text(en.mcpSettingsReviewInputs), findsNothing);
      final blocks = codeBlocks(tester);
      expect(blocks, hasLength(2));
      expect(blocks.every((b) => b.startsWith('```json\n')), isTrue);
      expect(blocks.first, contains('"query",\n    "limit"'));
      expect(blocks.last, contains('"limit",\n    "query"'));
      // Drawn as a code block, coloured, never as plain text.
      expect(find.text('JSON'), findsNWidgets(2));
      expect(find.byType(SelectableText), findsNothing);
    });

    testWidgets('required naming no input: shown with the rest of the '
        'schema', (tester) async {
      await review(
        tester,
        tool(required: ['query']),
        tool(required: ['query', 'ghost']),
      );
      expect(find.text(en.mcpSettingsReviewSchema), findsOneWidget);
      final blocks = codeBlocks(tester);
      expect(blocks.first, isNot(contains('ghost')));
      expect(blocks.last, contains('"ghost"'));
    });

    testWidgets('required that only makes an input required shows on its '
        'row alone (SET-47 line 4)', (tester) async {
      await review(
        tester,
        tool(required: ['query']),
        tool(required: ['query', 'limit']),
      );
      expect(
        find.text(en.mcpSettingsReviewInputChanged('limit')),
        findsOneWidget,
      );
      expect(find.text(en.mcpSettingsReviewSchema), findsNothing);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      testWidgets('a line break added at the description\'s end: its section '
          'says only spaces or line breaks changed ($locale)', (tester) async {
        await review(
          tester,
          tool(),
          tool(description: 'Search notes.\n'),
          locale: locale,
        );
        expect(find.text(l10n.mcpSettingsReviewDescription), findsOneWidget);
        expect(
          find.text(l10n.mcpSettingsReviewDescriptionSpaces),
          findsOneWidget,
        );
        expect(find.text(l10n.mcpSettingsReviewBefore), findsNothing);
      });
    }

    testWidgets('a space taken off the description\'s start says the same', (
      tester,
    ) async {
      await review(tester, tool(description: ' Search notes.'), tool());
      expect(find.text(en.mcpSettingsReviewDescriptionSpaces), findsOneWidget);
    });

    test('the sentence, in both languages', () {
      expect(
        en.mcpSettingsReviewDescriptionSpaces,
        'Only spaces or line breaks at its start or end changed; the words '
        'are the same.',
      );
      expect(zh.mcpSettingsReviewDescriptionSpaces, '仅说明开头或结尾的空格或换行有变化，文字相同。');
    });

    testWidgets('an input that reads the same but changed in its schema '
        'shows its JSON as a code block', (tester) async {
      await review(
        tester,
        tool(
          properties: {
            'query': {'type': 'string', 'pattern': '^a'},
          },
        ),
        tool(
          properties: {
            'query': {'type': 'string', 'pattern': '^b'},
          },
        ),
      );
      expect(
        find.text(en.mcpSettingsReviewInputChanged('query')),
        findsOneWidget,
      );
      final blocks = codeBlocks(tester);
      expect(blocks, hasLength(2));
      expect(blocks.first, contains('"^a"'));
      expect(blocks.last, contains('"^b"'));
    });

    // SET-52.1 A (owner, 2026-11-27): three more changes the hash counts
    // opened Review with no section.
    Map<String, Object?> bare({
      Map<String, Object?> schema = const {'type': 'object'},
      String? title,
      String name = 'search',
    }) => {
      'name': name,
      'title': ?title,
      'description': 'Search notes.',
      'inputSchema': schema,
    };

    testWidgets('an empty properties dropped: shown with the rest of the '
        'schema, before and now, as JSON code blocks', (tester) async {
      await review(
        tester,
        bare(schema: {'type': 'object', 'properties': <String, Object?>{}}),
        bare(),
      );
      expect(find.text(en.mcpSettingsReviewSchema), findsOneWidget);
      expect(find.text(en.mcpSettingsReviewInputs), findsNothing);
      final blocks = codeBlocks(tester);
      expect(blocks, hasLength(2));
      expect(blocks.first, contains('"properties": {}'));
      expect(blocks.last, isNot(contains('properties')));
      expect(blocks.last, contains('"type": "object"'));
    });

    testWidgets('an empty properties added: the same, the other way', (
      tester,
    ) async {
      await review(
        tester,
        bare(),
        bare(schema: {'type': 'object', 'properties': <String, Object?>{}}),
      );
      expect(find.text(en.mcpSettingsReviewSchema), findsOneWidget);
      final blocks = codeBlocks(tester);
      expect(blocks.first, isNot(contains('properties')));
      expect(blocks.last, contains('"properties": {}'));
    });

    testWidgets('properties that list no input either way, changed: shown '
        'with the rest of the schema', (tester) async {
      await review(
        tester,
        bare(schema: {'type': 'object', 'properties': 'none'}),
        bare(schema: {'type': 'object', 'properties': <String, Object?>{}}),
      );
      expect(find.text(en.mcpSettingsReviewSchema), findsOneWidget);
      final blocks = codeBlocks(tester);
      expect(blocks.first, contains('"properties": "none"'));
      expect(blocks.last, contains('"properties": {}'));
    });

    testWidgets('a null properties dropped: shown too, though both read as '
        'none', (tester) async {
      await review(
        tester,
        bare(schema: {'type': 'object', 'properties': null}),
        bare(),
      );
      expect(find.text(en.mcpSettingsReviewSchema), findsOneWidget);
      final blocks = codeBlocks(tester);
      expect(blocks.first, contains('"properties": null'));
      expect(blocks.last, isNot(contains('properties')));
    });

    testWidgets('properties whose inputs\' rows show the change keep it out '
        'of the rest of the schema', (tester) async {
      await review(tester, tool(), tool(properties: const {}));
      expect(find.text(en.mcpSettingsReviewInputRemoved('query')), findsOne);
      expect(find.text(en.mcpSettingsReviewSchema), findsNothing);
    });

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      testWidgets('a title equal to the name added: Name says only the title '
          'the server sends changed, with Before and Now ($locale)', (
        tester,
      ) async {
        await review(tester, bare(), bare(title: 'search'), locale: locale);
        expect(find.text(l10n.mcpSettingsReviewName), findsOneWidget);
        expect(find.text(l10n.mcpSettingsReviewTitleSent), findsOneWidget);
        expect(find.text(l10n.mcpSettingsReviewBefore), findsOneWidget);
        expect(find.text(l10n.mcpSettingsReviewNow), findsOneWidget);
        // Before: none sent; now: the name.
        expect(find.text(l10n.mcpSettingsReviewEmpty), findsOneWidget);
        expect(find.text('search'), findsOneWidget);
      });
    }

    testWidgets('a title equal to the name dropped: the same, the other way', (
      tester,
    ) async {
      await review(tester, bare(title: 'search'), bare());
      expect(find.text(en.mcpSettingsReviewTitleSent), findsOneWidget);
      final before = tester.getTopLeft(find.text(en.mcpSettingsReviewEmpty));
      final title = tester.getTopLeft(find.text('search'));
      expect(title.dy, lessThan(before.dy), reason: 'search before, none now');
    });

    testWidgets('a title that changes the name shown keeps Before and Now '
        'alone, with no sentence', (tester) async {
      await review(tester, bare(), bare(title: 'Search notes'));
      expect(find.text(en.mcpSettingsReviewName), findsOneWidget);
      expect(find.text(en.mcpSettingsReviewTitleSent), findsNothing);
      expect(find.text('Search notes'), findsOneWidget);
    });

    testWidgets('an input whose schema is true, now false: a changed input '
        'with its raw schema, before and now', (tester) async {
      await review(
        tester,
        bare(
          schema: {
            'type': 'object',
            'properties': {'filter': true},
          },
        ),
        bare(
          schema: {
            'type': 'object',
            'properties': {'filter': false},
          },
        ),
      );
      expect(find.text(en.mcpSettingsReviewInputs), findsOneWidget);
      expect(
        find.text(en.mcpSettingsReviewInputChanged('filter')),
        findsOneWidget,
      );
      expect(codeBlocks(tester), ['```json\ntrue\n```', '```json\nfalse\n```']);
    });

    testWidgets('a change no section shows: the whole definition, before and '
        'now, as JSON code blocks', (tester) async {
      // Tools are matched by name, so only a dialog given two names reaches
      // this; a later hash input could too.
      await review(
        tester,
        bare(name: 'search', title: 'Search'),
        bare(name: 'find', title: 'Search'),
      );
      expect(find.text(en.mcpSettingsReviewDefinition), findsOneWidget);
      final blocks = codeBlocks(tester);
      expect(blocks, hasLength(2));
      expect(blocks.first, contains('"name": "search"'));
      expect(blocks.last, contains('"name": "find"'));
      expect(blocks.first, contains('"inputSchema"'));
    });

    testWidgets('a section shown leaves the whole definition out', (
      tester,
    ) async {
      await review(tester, bare(), bare(title: 'search'));
      expect(find.text(en.mcpSettingsReviewDefinition), findsNothing);
    });

    test('the new words, in both languages', () {
      expect(
        en.mcpSettingsReviewTitleSent,
        'Only the title the server sends changed; the name shown is the '
        'same.',
      );
      expect(zh.mcpSettingsReviewTitleSent, '仅服务器发送的标题有变化，显示的名称相同。');
      expect(en.mcpSettingsReviewDefinition, 'Whole definition');
      expect(zh.mcpSettingsReviewDefinition, '完整定义');
    });
  });
}
