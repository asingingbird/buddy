import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/workshop/changes_pane.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:buddy/ui/widgets/more_actions_menu.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  for (final language in ['en', 'zh']) {
    final locale = Locale(language);
    for (final card in ['AGT-47.9', 'AGT-47.10', 'AGT-47.11']) {
      testWidgets('R79 $card wording $language', (tester) async {
        await tester.pumpWidget(l10nHost(const SizedBox(), locale: locale));
        final l = AppLocalizations.of(
          tester.element(find.byType(SizedBox).first),
        );
        final actual = switch (card) {
          'AGT-47.9' => l.workshopToolChecked(l.workshopToolCheckedOk),
          'AGT-47.10' => l.workshopMcpProposalAuth('None'),
          _ => l.workshopMcpProposalSetUp,
        };
        final expected = switch (card) {
          'AGT-47.9' => language == 'en' ? 'Checked draft: OK' : '检查了草稿：通过',
          'AGT-47.10' =>
            language == 'en' ? 'Authentication: None' : '身份验证：None',
          _ => language == 'en' ? 'Set up' : '去设置',
        };
        expect(actual, expected);
      });
    }
    for (final width in [360.0, 390.0, 1280.0]) {
      testWidgets(
        'R79 Workshop History columns and whole details $language $width',
        (tester) async {
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          addTearDown(() async {
            c.dispose();
            await db.close();
          });
          await tester.runAsync(
            () => SessionRepo(db).upsertSession(
              SessionRow(
                id: 'w',
                title: language == 'en'
                    ? "Make the reviewer's tutor gentler"
                    : '帮我写一个旅行规划助手，能按天安排行程并提醒我预订酒店和车票',
                createdAt: 1,
                updatedAt: 1,
                kind: SessionKind.workshop,
                target: '{"type":"agent","id":"gone"}',
              ),
            ),
          );
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              Scaffold(
                body: WorkshopSessionsDrawer(
                  currentId: 'w',
                  onOpen: (_) {},
                  onNew: () {},
                ),
              ),
              locale: locale,
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            ),
          );
          for (var i = 0; i < 5; i++) {
            await tester.runAsync(pumpEventQueue);
            await tester.pump();
          }
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final plus = tester.getCenter(find.byIcon(AppIcons.add));
          final more = tester.getCenter(find.byType(MoreActionsMenu));
          expect(more.dx, closeTo(plus.dx, 0.1));
          final avatar = tester.getCenter(find.byType(AgentAvatar));
          final searchIcon = find.byIcon(AppIcons.search);
          expect(avatar.dx, closeTo(tester.getCenter(searchIcon).dx, 0.1));
          expect(find.byType(HistoryDetailLine), findsOneWidget);
          // The session's agent is gone, and its line says so, not New
          // agent (AGT-59 line 13).
          expect(
            find.descendant(
              of: find.byType(HistoryDetailLine),
              matching: find.textContaining(
                language == 'en' ? 'Target deleted' : '目标已删除',
                findRichText: true,
              ),
            ),
            findsWidgets,
          );
        },
      );
    }
    testWidgets(
      'R79 library checkbox names added and removed skills $language',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            agentLibraryProvider.overrideWithValue(
              const AgentLibrary(
                agents: [
                  Agent(
                    id: 'a',
                    name: 'Coach',
                    surface: AgentSurface.chat,
                    skillIds: ['old'],
                  ),
                ],
                skills: [
                  Skill(id: 'old', name: 'Old drills'),
                  Skill(id: 'new', name: 'Drills'),
                ],
              ),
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
            Scaffold(
              body: ChangesPane(
                proposal: const ProposalPart(
                  id: 'p',
                  summary: 'Skills',
                  document: {
                    'format': 'buddy.agent/2',
                    'agent': {
                      'id': 'a',
                      'identity': {'name': 'Coach'},
                      'skills': [
                        {'ref': 'new'},
                      ],
                    },
                  },
                ),
                onApply: (_) async {},
                onDiscard: () {},
                onOpenInEditor: (_) {},
              ),
            ),
            locale: locale,
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        );
        await tester.pumpAndSettle();
        final l = AppLocalizations.of(tester.element(find.byType(ChangesPane)));
        await tester.tap(find.text(l.workshopSkillsTab(2)));
        await tester.pumpAndSettle();
        final labels = [
          for (final finder in [
            find.byType(Checkbox).first,
            find.byType(Checkbox).last,
          ])
            tester.getSemantics(finder).getSemanticsData().label,
        ];
        semantics.dispose();
        expect(
          labels,
          containsAll([
            l.agentSettingLine(l.agentAddFromLibrary, 'Drills'),
            l.agentSettingLine(l.agentRemoveSkill, 'Old drills'),
          ]),
        );
      },
    );
    testWidgets('R79 Changes checkbox is short, diff separate $language', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          agentLibraryProvider.overrideWithValue(AgentLibrary.empty),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Scaffold(
            body: ChangesPane(
              proposal: const ProposalPart(
                id: 'p',
                summary: 'Coach',
                document: {
                  'format': 'buddy.agent/2',
                  'agent': {
                    'identity': {'name': 'Coach'},
                    'instructions': 'Be kind.',
                  },
                },
              ),
              onApply: (_) async {},
              onDiscard: () {},
              onOpenInEditor: (_) {},
            ),
          ),
          locale: locale,
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        ),
      );
      await tester.pumpAndSettle();
      final checkbox = tester.getSemantics(find.byType(Checkbox).at(1));
      final data = checkbox.getSemanticsData();
      semantics.dispose();
      expect(data.label, language == 'en' ? 'Instructions' : '指令');
      expect(data.label, isNot(contains('Be kind.')));
    });
  }
}
