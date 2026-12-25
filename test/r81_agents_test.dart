import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/agents/agent_picker.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/skill_picker.dart';
import 'package:buddy/features/agents/skills_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

class _Agents extends AgentsNotifier {
  _Agents(this.result);
  final Future<List<Agent>> result;
  @override
  Future<List<Agent>> build() => result;
}

class _Registry extends AgentRegistry {
  _Registry(this.result);
  final Future<AgentLibrary> result;
  @override
  Future<AgentLibrary> build() => result;
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  for (final lang in ['en', 'zh']) {
    for (final skillPicker in [false, true]) {
      for (final state in ['loading', 'error', 'empty', 'populated']) {
        testWidgets('AGT-49.3 $lang skill=$skillPicker $state', (tester) async {
          final agents = Completer<List<Agent>>();
          final library = Completer<AgentLibrary>();
          final c = ProviderContainer(
            overrides: [
              agentsProvider.overrideWith(() => _Agents(agents.future)),
              agentRegistryProvider.overrideWith(
                () => _Registry(library.future),
              ),
            ],
          );
          addTearDown(c.dispose);
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              Builder(
                builder: (context) {
                  return Scaffold(
                    body: TextButton(
                      onPressed: () {
                        if (skillPicker) {
                          showSkillPicker(context);
                        } else {
                          showAgentPicker(
                            context,
                            surface: AgentSurface.chat,
                            selectedId: null,
                            onSelected: (_) {},
                          );
                        }
                      },
                      child: const Text('Open'),
                    ),
                  );
                },
              ),
              locale: Locale(lang),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          final l10n = AppLocalizations.of(tester.element(find.text('Open')));
          final empty = skillPicker ? l10n.skillsEmpty : l10n.agentsEmpty;
          expect(find.text(empty), findsNothing);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          if (state == 'error') {
            if (skillPicker) {
              library.completeError(StateError('unavailable'));
            } else {
              agents.completeError(StateError('unavailable'));
            }
          } else if (state != 'loading') {
            agents.complete(
              state == 'populated'
                  ? const [
                      Agent(
                        id: 'a',
                        name: 'Visible agent',
                        surface: AgentSurface.chat,
                      ),
                    ]
                  : [],
            );
            library.complete(
              AgentLibrary(
                agents: [],
                skills: state == 'populated'
                    ? const [
                        Skill(
                          id: 's',
                          name: 'Visible skill',
                          instructions: 'Body',
                        ),
                      ]
                    : [],
              ),
            );
          }
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          if (state == 'loading') {
            expect(find.byType(CircularProgressIndicator), findsOneWidget);
          } else {
            expect(find.byType(CircularProgressIndicator), findsNothing);
            expect(
              find.text(empty),
              state == 'empty' ? findsOneWidget : findsNothing,
            );
            expect(
              find.text(l10n.errorGeneral),
              state == 'error' ? findsOneWidget : findsNothing,
            );
            if (state == 'populated') {
              expect(
                find.text(skillPicker ? 'Visible skill' : 'Visible agent'),
                findsOneWidget,
              );
            }
          }
          expect(
            findTooltip(skillPicker ? l10n.skillNew : l10n.agentNew),
            findsOneWidget,
          );
          if (!skillPicker) {
            expect(find.text(l10n.agentNone), findsOneWidget);
          }
          await tester.pumpWidget(const SizedBox());
        });
      }
    }
    for (final save in [false, true]) {
      testWidgets(
        'AGT-48.legacy $lang replacement save=$save preserves original until Save',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          addTearDown(c.dispose);
          addTearDown(db.close);
          final original = Skill(
            id: 'legacy',
            name: 'Legacy',
            description: 'a${'\u0301' * 100000}',
            instructions: 'Body',
          );
          await tester.runAsync(() async {
            await c.read(agentRegistryProvider.future);
            await c.read(agentRepoProvider).upsertSkill(original);
            await c.read(agentRegistryProvider.notifier).refresh();
          });
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => SkillEditorScreen(skill: original),
                      ),
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
              locale: Locale(lang),
            ),
          );
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          final l10n = AppLocalizations.of(
            tester.element(find.byType(SkillEditorScreen)),
          );
          expect(find.byType(TextField), findsNWidgets(2));
          for (final field in tester.widgetList<TextField>(
            find.byType(TextField),
          )) {
            expect(field.controller?.text, isNot(original.description));
          }
          expect(
            tester
                .widget<TextButton>(
                  find.widgetWithText(TextButton, l10n.actionSave),
                )
                .onPressed,
            isNull,
          );
          expect(
            c.read(agentLibraryProvider).skill('legacy')!.description,
            original.description,
          );
          await tester.runAsync(() async {
            expect(
              (await c.read(agentRepoProvider).skillById('legacy'))!
                  .description
                  .codeUnits,
              original.description.codeUnits,
            );
          });
          Navigator.of(
            tester.element(find.byType(SkillEditorScreen)),
          ).maybePop();
          await tester.pumpAndSettle();
          expect(find.byType(SkillEditorScreen), findsNothing);
          await tester.runAsync(() async {
            expect(
              (await c.read(agentRepoProvider).skillById('legacy'))!
                  .description
                  .codeUnits,
              original.description.codeUnits,
            );
          });
          await tester.tap(find.text('Open'));
          await tester.pumpAndSettle();
          await tester.tap(find.text(l10n.skillReplaceDescription));
          await tester.pump();
          expect(find.byType(TextField), findsNWidgets(3));
          expect(
            c.read(agentLibraryProvider).skill('legacy')!.description,
            original.description,
          );
          await tester.runAsync(() async {
            expect(
              (await c.read(agentRepoProvider).skillById('legacy'))!
                  .description
                  .codeUnits,
              original.description.codeUnits,
            );
          });
          final description = find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.labelText == l10n.agentDescription,
          );
          await tester.enterText(description, 'Safe replacement');
          if (save) {
            await tester.tap(find.text(l10n.actionSave));
            await tester.runAsync(() async {
              await Future<void>.delayed(const Duration(milliseconds: 150));
            });
            await tester.pumpAndSettle();
            expect(
              c.read(agentLibraryProvider).skill('legacy')!.description,
              'Safe replacement',
            );
          } else {
            Navigator.of(
              tester.element(find.byType(SkillEditorScreen)),
            ).maybePop();
            await tester.pumpAndSettle();
            // Discard is the existing editor decision, not a replacement write.
            await tester.tap(find.text(l10n.agentDiscard));
            await tester.pumpAndSettle();
            expect(
              c.read(agentLibraryProvider).skill('legacy')!.description,
              original.description,
            );
          }
          await tester.runAsync(() async {
            expect(
              (await c.read(agentRepoProvider).skillById('legacy'))!
                  .description,
              save ? 'Safe replacement' : original.description,
            );
          });
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
    for (final width in [360.0, 390.0, 412.0]) {
      testWidgets(
        'XC-66.1 $lang wrapped Skills $width keeps centered 72 px minimum',
        (tester) async {
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final c = ProviderContainer(
            overrides: [
              agentRegistryProvider.overrideWith(
                () => _Registry(
                  Future.value(
                    AgentLibrary(
                      agents: [],
                      skills: [
                        Skill(
                          id: 's',
                          name: 'Research',
                          // Long enough to wrap at 412 px beside one ⋮
                          // (owner, 2026-11-19, MENU-1 A), as it did beside
                          // Share and Delete.
                          description: lang == 'en'
                              ? 'Finds papers on any topic you name'
                              : '查找并总结你指定主题的论文和资料来源',
                          instructions: 'Body',
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
          addTearDown(c.dispose);
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              const SkillsScreen(),
              locale: Locale(lang),
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            ),
          );
          await tester.pumpAndSettle();
          final tile = find.ancestor(
            of: find.text('Research'),
            matching: find.byType(ListTile),
          );
          final slot = find.ancestor(
            of: tile,
            matching: find.byType(MinRowHeight),
          );
          expect(slot, findsOneWidget);
          expect(tester.getSize(slot).height, greaterThanOrEqualTo(72));
          expect(
            tester.getCenter(tile).dy,
            closeTo(tester.getCenter(slot).dy, 0.01),
          );
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.byType(TailKeptText),
              matching: find.byType(RichText),
            ),
          );
          final painter = TextPainter(
            text: paragraph.text,
            textDirection: TextDirection.ltr,
          )..layout(maxWidth: paragraph.size.width);
          expect(painter.computeLineMetrics().length, 2);
          painter.dispose();
          await tester.pumpWidget(const SizedBox());
        },
      );
    }
  }
}
