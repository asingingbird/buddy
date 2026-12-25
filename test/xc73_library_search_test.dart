import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/skill_choice.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agents_screen.dart';
import 'package:buddy/features/agents/skill_picker.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/features/agents/workshop/session_attach_picker.dart';
import 'package:buddy/features/chat/chat_skills.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// XC-73.6 A (owner, 2026-11-30): the Agents and Skills pages, the backup
/// history picker and the other lists filtered as the user types (the agent
/// editor's skill picker, a chat's Skills sheet, the Workshop's Attach a
/// session, Browse models and Browse voices) find an item when every word
/// typed is in it, in any order, ignoring case and Latin accents, through
/// the one matcher the History and card lists use
/// (xc73_list_search_test.dart). Before, each needed the words together as
/// typed. A chat's Skills sheet keeps its fuzzy match of a skill's name.
void main() {
  final en = lookupAppLocalizations(const Locale('en'));

  /// Frames enough for a sheet and its list to settle, without waiting on
  /// a loading ring that never stops (as r83_models_test's).
  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  /// The names of [names] shown after typing [query] in the [field].
  Future<List<String>> shown(
    WidgetTester tester,
    String query,
    List<String> names, {
    Finder? field,
  }) async {
    await tester.enterText(
      field ?? find.byType(TextField).hitTestable().first,
      query,
    );
    await frames(tester);
    return [
      for (final name in names)
        if (find.text(name).evaluate().isNotEmpty) name,
    ];
  }

  group('the Agents and Skills pages', () {
    late AppDatabase db;
    late ProviderContainer c;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<void> pump(WidgetTester tester, Widget page) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        final loader = c.read(agentLoaderProvider);
        for (final (id, name, description) in _items) {
          await loader.saveAgent(
            Agent(
              id: id,
              name: name,
              description: description,
              surface: AgentSurface.chat,
            ),
          );
          await loader.saveSkill(
            Skill(
              id: id,
              name: name,
              description: description,
              instructions: 'Help.',
            ),
          );
        }
        await c.read(agentRegistryProvider.notifier).refresh();
        await c.read(providersControllerProvider.future);
      });
      await tester.pumpWidget(l10nProviderHost(c, page));
      await tester.pumpAndSettle();
    }

    for (final (name, page) in [
      ('Agents', const AgentsScreen() as Widget),
      ('Skills', const SkillsScreen()),
    ]) {
      testWidgets('the $name page', (tester) async {
        await pump(tester, page);
        Future<List<String>> found(String query) =>
            shown(tester, query, _names);

        expect(await found('red apple'), ['Fruit helper']);
        expect(await found('cafe'), ['Café guide']);
        // The name's word and the description's.
        expect(await found('red HELPER'), ['Fruit helper']);
        expect(await found('red pear'), isEmpty);
        expect(find.text(en.historyNoMatches), findsOneWidget);
        expect(await found(''), _names);
      });
    }
  });

  group('the pickers that filter as you type', () {
    late AppDatabase db;
    late ProviderContainer c;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          agentRegistryProvider.overrideWith(_Registry.new),
          drawHistoryProvider.overrideWith(_DrawHistory.new),
        ],
      );
    });
    tearDown(() async {
      c.dispose();
      await db.close();
    });

    /// A page whose Open button runs [open].
    Future<void> pumpOpener(
      WidgetTester tester,
      void Function(BuildContext context, WidgetRef ref) open,
    ) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Scaffold(
            body: Consumer(
              builder: (context, ref, _) => Center(
                child: TextButton(
                  onPressed: () => open(context, ref),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets("the agent editor's skill picker", (tester) async {
      await pumpOpener(tester, (context, _) => showSkillPicker(context));
      Future<List<String>> found(String query) => shown(tester, query, _names);

      expect(await found('red apple'), ['Fruit helper']);
      expect(await found('cafe'), ['Café guide']);
      expect(await found('red HELPER'), ['Fruit helper']);
      expect(await found('red pear'), isEmpty);
    });

    testWidgets("a chat's Skills sheet, its fuzzy name match kept", (
      tester,
    ) async {
      await pumpOpener(
        tester,
        (context, _) => showSkillsSheet(
          context,
          SkillsSheetConfig(
            choice: SkillChoice.none,
            hint: 'hint',
            onChanged: (_, _) {},
            onReset: () {},
          ),
        ),
      );
      Future<List<String>> found(String query) => shown(tester, query, _names);

      expect(await found('red apple'), ['Fruit helper']);
      expect(await found('cafe'), ['Café guide']);
      expect(await found('red HELPER'), ['Fruit helper']);
      expect(await found('red pear'), isEmpty);
      // The name still matches as the model picker matches a model's.
      expect(await found('frthlp'), ['Fruit helper']);
    });

    testWidgets("the Workshop's Attach a session, its Draw sessions", (
      tester,
    ) async {
      await pumpOpener(
        tester,
        (context, ref) => pickSessionAttachment(context, ref),
      );
      await tester.tap(find.text(en.workshopAttachTabDraw));
      await tester.pumpAndSettle();
      Future<List<String>> found(String query) => shown(tester, query, [
        'Café sketch',
        'Market',
      ], field: find.byType(TextField).hitTestable().last);

      expect(await found('red apple'), ['Café sketch']);
      expect(await found('cafe'), ['Café sketch']);
      expect(await found('sketch BLUE red'), ['Café sketch']);
      expect(await found('red pear'), isEmpty);
      expect(find.text(en.historyNoMatches), findsOneWidget);
    });

    testWidgets('the backup history picker, by the shown title', (
      tester,
    ) async {
      const titles = ['The apple is red', 'Café visit', 'Market'];
      await pumpOpener(
        tester,
        (context, _) => showBackupHistoryPicker(
          context,
          title: 'Chat history',
          entries: [
            for (final (i, title) in titles.indexed)
              {
                'id': 'c$i',
                'kind': 'chat',
                'title': title,
                'bytes': 1024,
                'textBytes': 1024,
              },
          ],
          selected: const {},
          textOnly: const {},
        ),
      );
      Future<List<String>> found(String query) => shown(tester, query, titles);

      expect(await found('red apple'), ['The apple is red']);
      expect(await found('VISIT cafe'), ['Café visit']);
      expect(await found('red pear'), isEmpty);
      expect(find.text(en.historyNoMatches), findsOneWidget);
    });

    testWidgets('Browse models, by the API or shown name', (tester) async {
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: BrowseModelsDialog.entries(
              provider: const ent.Provider(
                id: 'p',
                name: 'P',
                kind: ProviderKind.openai,
                baseUrl: 'https://example.invalid',
                keyRef: 'k',
              ),
              existing: const {},
              fetchEntries: (_) async => [
                BrowseModelEntry(
                  apiName: 'acme/gpt-4o-mini',
                  displayName: 'GPT-4o mini',
                ),
                BrowseModelEntry(
                  apiName: 'acme/coffee-1',
                  displayName: 'Café Model',
                ),
                BrowseModelEntry(apiName: 'acme/pear-2', displayName: 'Pear'),
              ],
              onAddEntry: (_) async => true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      const names = ['GPT-4o mini', 'Café Model', 'Pear'];
      Future<List<String>> found(String query) => shown(tester, query, names);

      expect(await found('mini 4o'), ['GPT-4o mini']);
      expect(await found('CAFE'), ['Café Model']);
      // One word in the API name, one in the shown name.
      expect(await found('coffee model'), ['Café Model']);
      expect(await found('mini pear'), isEmpty);
    });

    testWidgets('Browse voices, by name, id, category or gender', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          SpeakersBlock(
            modelId: 'm',
            provider: const ent.Provider(
              id: 'openai',
              name: 'OpenAI',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://example.test',
              keyRef: 'test.key',
              extraHeaders: {'x-voice-vendor': 'openai'},
            ),
            fetchVoices: ({cancelToken}) async => const [
              CloudVoiceInfo(
                voiceId: 'v1',
                name: 'Café Narrator',
                gender: 'female',
                category: 'narration',
              ),
              CloudVoiceInfo(
                voiceId: 'v2',
                name: 'Bright',
                gender: 'male',
                category: 'conversational',
              ),
            ],
          ),
          scaffold: true,
        ),
      );
      await frames(tester);
      await tester.tap(findTooltip(en.settingsVoiceBrowseVoices));
      await frames(tester);
      const names = ['Café Narrator', 'Bright'];
      Future<List<String>> found(String query) => shown(tester, query, names);

      expect(await found('narration female'), ['Café Narrator']);
      expect(await found('cafe'), ['Café Narrator']);
      expect(await found('conversational bright'), ['Bright']);
      expect(await found('narration bright'), isEmpty);
      expect(find.text(en.historyNoMatches), findsOneWidget);
    });
  });
}

/// The agents and skills listed: one found by "red apple", one by "cafe".
const _items = [
  ('fruit', 'Fruit helper', 'Says the apple is red.'),
  ('cafe', 'Café guide', 'Orders coffee.'),
  ('other', 'Market', 'Picks a green pear.'),
];

final _names = [for (final (_, name, _) in _items) name];

class _Registry extends AgentRegistry {
  @override
  Future<AgentLibrary> build() async => AgentLibrary(
    skills: [
      for (final (id, name, description) in _items)
        Skill(id: id, name: name, description: description),
    ],
  );
}

class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => const [
    DrawSessionEntry(
      sessionId: 'fruit',
      title: 'Café sketch',
      prompts: ['The apple is red', 'Make the sky blue'],
      imageCount: 2,
      updatedAt: 2,
      thumbnailId: '',
    ),
    DrawSessionEntry(
      sessionId: 'other',
      title: 'Market',
      prompts: ['A green pear'],
      imageCount: 1,
      updatedAt: 1,
      thumbnailId: '',
    ),
  ];
}
