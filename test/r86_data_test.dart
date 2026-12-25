import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';
import 'support/real_fonts.dart';

/// One letter carrying 100 combining marks: a character too complex to
/// display safely (over 64 UTF-16 units).
final _giant = 'a${'\u0301' * 100}';

/// The owner's answer on too-complex characters for backups (2026-11-19):
/// "reject just those items". A Replace or Merge restores everything else,
/// leaves out each agent or skill holding such a character, and says so.
/// Each test fails at the commit before this build (`c09282d7`).
void main() {
  // A backup is written with the bundled password list, an asset.
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  setUpAll(() => loadRealFonts(materialIcons: true));

  late Directory root;
  late PathProviderPlatform previous;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('r86-data-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDown(() async {
    PathProviderPlatform.instance = previous;
    if (root.path.startsWith(Directory.systemTemp.path)) {
      await root.delete(recursive: true);
    }
  });

  group('a backup holding characters too complex to display safely', () {
    for (final mode in [ImportMode.replace, ImportMode.merge]) {
      test('${mode.name}: restores everything else, leaves those items out '
          'and names them', () async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        // A local agent a Replace removes, a Merge keeps.
        await c
            .read(agentRepoProvider)
            .upsert(
              const Agent(id: 'mine', name: 'Mine', surface: AgentSurface.chat),
            );
        final result = await restoreFixture(
          _config(c),
          db,
          jsonEncode({
            'version': ConfigService.exportVersion,
            'payload': _payload(),
          }),
          mode: mode,
          resolveDestinations: approveBackupDestinations,
        );
        final repo = c.read(agentRepoProvider);
        final agents = {for (final a in await repo.all()) a.id: a};
        final skills = {for (final s in await repo.allSkills()) s.name: s};
        expect(
          agents.keys.toSet(),
          mode == ImportMode.replace ? {'coach'} : {'coach', 'mine'},
        );
        expect(skills.keys, ['Tidy']);
        // Its link to the skill left out is dropped, as for a missing one.
        expect(agents['coach']!.skillIds, [skills['Tidy']!.id]);
        // Everything else is restored.
        expect(result.sessionsNew, 1);
        expect(
          {for (final r in result.notRestored) r.name: r.field},
          {
            'Notes$_giant': 'name',
            'Glossary': 'description',
            'Outline': 'instructions',
            'Tutor$_giant': 'name',
            'Planner': 'instructions',
            'Painter': 'instructions',
            'Owl': 'avatar',
          },
        );
        // Nothing saved holds such a character.
        for (final text in [
          for (final a in agents.values) ...[
            a.name,
            a.description,
            a.avatar,
            a.systemPrompt,
            a.promptPrefix,
          ],
          for (final s in skills.values) ...[
            s.name,
            s.description,
            s.avatar,
            s.instructions,
          ],
        ]) {
          expect(text.contains('\u0301'), isFalse, reason: text);
        }
      });
    }

    test('merge: an item this device already has as it is isn\'t named, '
        'and isn\'t asked about', () async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final tutor = Agent(
        id: 'tutor',
        name: 'Tutor$_giant',
        surface: AgentSurface.chat,
        systemPrompt: 'Explain.',
      );
      final notes = Skill(
        id: 'notes',
        name: 'Notes$_giant',
        instructions: 'Keep.',
      );
      // Saved before the bounds, as this device has them.
      await c.read(agentRepoProvider).upsert(tutor);
      await c.read(agentRepoProvider).upsertSkill(notes);
      final section = {
        'agents': [agentToBackupJson(tutor)],
        'skills': [
          {...notes.toBackupSkill(), 'id': 'notes'},
        ],
      };
      expect(
        AgentBackup.parse(
          section,
        )!.conflictsWith([notes.copyWith(instructions: 'Other.')]),
        isEmpty,
      );
      final result = await restoreFixture(
        _config(c),
        db,
        jsonEncode({
          'version': ConfigService.exportVersion,
          'payload': {'agents': section},
        }),
        resolveDestinations: approveBackupDestinations,
      );
      expect(result.notRestored, isEmpty);
      final saved = await c.read(agentRepoProvider).byId('tutor');
      expect(saved!.name, tutor.name, reason: 'kept as it is');
    });

    test('merge: an item this device has in another version is named, and '
        'this device\'s is kept', () async {
      // DATA-68 line 2: the backup's version is not restored, so the user
      // must be told, though this device has an item of that name or id.
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final tutor = Agent(
        id: 'tutor',
        name: 'Tutor$_giant',
        surface: AgentSurface.chat,
        systemPrompt: 'Explain.',
      );
      final notes = Skill(
        id: 'notes',
        name: 'Notes$_giant',
        instructions: 'Keep.',
      );
      // Saved before the bounds, as this device has them.
      await c.read(agentRepoProvider).upsert(tutor);
      await c.read(agentRepoProvider).upsertSkill(notes);
      final section = {
        'agents': [
          agentToBackupJson(tutor.copyWith(systemPrompt: 'Explain again.')),
        ],
        'skills': [
          {
            ...notes.copyWith(instructions: 'Changed.').toBackupSkill(),
            'id': 'notes',
          },
        ],
      };
      final result = await restoreFixture(
        _config(c),
        db,
        jsonEncode({
          'version': ConfigService.exportVersion,
          'payload': {'agents': section},
        }),
        resolveDestinations: approveBackupDestinations,
      );
      expect(
        {for (final r in result.notRestored) r.name: r.field},
        {'Notes$_giant': 'name', 'Tutor$_giant': 'name'},
      );
      final repo = c.read(agentRepoProvider);
      expect((await repo.byId('tutor'))!.systemPrompt, 'Explain.');
      expect(
        (await repo.allSkills()).single.instructions,
        'Keep.',
        reason: 'kept as it is here',
      );
    });
  });

  group('the restore result names each item left out', () {
    for (final lang in ['en', 'zh']) {
      for (final size in [const Size(390, 844), const Size(1280, 800)]) {
        testWidgets('$lang, ${size.width.toInt()} px', (tester) async {
          tester.view.physicalSize = size * 2;
          tester.view.devicePixelRatio = 2;
          addTearDown(tester.view.reset);
          final l10n = lookupAppLocalizations(Locale(lang));
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              locale: Locale(lang),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
              home: Scaffold(
                body: BackupRestoreResultView(
                  result: ImportResult(
                    providers: 0,
                    models: 0,
                    tags: 0,
                    agents: 1,
                    skills: 1,
                    sessionsNew: 1,
                    notRestored: [
                      AgentRestoreRefusal(name: 'Tutor$_giant', field: 'name'),
                      const AgentRestoreRefusal(
                        name: 'Planner',
                        field: 'instructions',
                      ),
                      const AgentRestoreRefusal(
                        name: 'Glossary of the reading group',
                        field: 'description',
                      ),
                      const AgentRestoreRefusal(name: 'Owl', field: 'avatar'),
                    ],
                  ),
                  onRestart: () {},
                  settingsRestored: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final lines = [
            l10n.backupNotRestoredTooComplex('Tutor…', l10n.agentName),
            l10n.backupNotRestoredTooComplex(
              'Planner',
              l10n.agentSectionInstructions,
            ),
            l10n.backupNotRestoredTooComplex(
              'Glossary of the reading group',
              l10n.agentDescription,
            ),
            l10n.backupNotRestoredTooComplex('Owl', l10n.agentAvatar),
          ];
          // One line each, in order, under the summary, at its edge.
          final label = tester.getRect(find.text(l10n.backupAppSettings));
          var top = label.bottom;
          double? left;
          for (final line in lines) {
            final shown = find.text(line);
            expect(shown, findsOneWidget, reason: line);
            final box = tester.getRect(shown);
            expect(box.top, greaterThan(top), reason: line);
            left ??= box.left;
            expect(box.left, left, reason: line);
            expect(box.left, lessThan(label.left), reason: line);
            expect(box.right, lessThanOrEqualTo(size.width - 16));
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: shown, matching: find.byType(RichText)),
            );
            expect(paragraph.didExceedMaxLines, isFalse);
            top = box.bottom;
          }
          expect(
            tester
                .widgetList<Text>(find.byType(Text))
                .any((t) => t.data?.contains('\u0301') ?? false),
            isFalse,
            reason: 'the name is cut at that character',
          );
          final out = Platform.environment['B86_SHOTS'];
          if (out != null) {
            final element = find.byType(MaterialApp).evaluate().first;
            await tester.runAsync(() async {
              final image = await captureImage(element);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              File(
                '$out/restore-result-${size.width.toInt()}-$lang.png',
              ).writeAsBytesSync(bytes!.buffer.asUint8List());
              image.dispose();
            });
          }
        });
      }
    }
  });
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

ConfigService _config(ProviderContainer c) => ConfigService(
  c.read(providerRepoProvider),
  c.read(sessionRepoProvider),
  c.read(drawingsRepoProvider),
  c.read(attachmentStoreProvider),
  null,
  c.read(settingsRepoProvider),
  null,
  null,
  null,
  c.read(agentRepoProvider),
);

extension on Skill {
  Map<String, Object?> toBackupSkill() => {
    'format': 'buddy.skill/2',
    'name': name,
    'avatar': avatar,
    'description': description,
    'instructions': instructions,
  };
}

/// A backup whose agents section holds, among ordinary items, an agent and
/// a skill of each field holding such a character, and one chat.
Map<String, Object?> _payload() {
  Map<String, Object?> skill(
    String id,
    String name, {
    String description = '',
    String avatar = '',
    String instructions = 'Keep it short.',
  }) => {
    'id': id,
    'format': 'buddy.skill/2',
    'name': name,
    'description': description,
    'avatar': avatar,
    'instructions': instructions,
  };
  Map<String, Object?> agent(
    String id,
    String name, {
    String surface = 'chat',
    String systemPrompt = 'Help.',
    String promptPrefix = '',
    String avatar = '',
    List<String> skillIds = const [],
  }) => agentToBackupJson(
    Agent(
      id: id,
      name: name,
      surface: AgentSurface.parse(surface)!,
      systemPrompt: systemPrompt,
      promptPrefix: promptPrefix,
      avatar: avatar,
      skillIds: skillIds,
    ),
  );
  return {
    'agents': {
      'skills': [
        skill('sk-tidy', 'Tidy'),
        skill('sk-notes', 'Notes$_giant'),
        skill('sk-gloss', 'Glossary', description: 'Terms $_giant'),
        skill('sk-outline', 'Outline', instructions: 'Outline $_giant.'),
      ],
      'agents': [
        agent('coach', 'Coach', skillIds: ['sk-notes', 'sk-tidy']),
        agent('tutor', 'Tutor$_giant'),
        agent('planner', 'Planner', systemPrompt: 'Plan $_giant.'),
        agent(
          'painter',
          'Painter',
          surface: 'draw',
          systemPrompt: '',
          promptPrefix: 'watercolor $_giant',
        ),
        agent('owl', 'Owl', avatar: _giant),
      ],
    },
    'sessions': [
      {
        'id': 's1',
        'title': 'Hello',
        'createdAt': 1,
        'updatedAt': 1,
        'messages': [
          {
            'id': 'm1',
            'role': 'user',
            'createdAt': 1,
            'parts': [
              {'t': 'text', 'text': 'Hi'},
            ],
          },
        ],
      },
    ],
  };
}
