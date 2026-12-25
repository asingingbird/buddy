// Round 87: the owner's UNDO-AI.2 A (2026-11-20). A Workshop deletion of an
// agent the undone round created takes the skills that agent brought with
// it under one eight-second Undo, as Settings' Delete takes an agent, and
// that Undo calls back so the Workshop opens its proposal again.
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
      ],
    );
    c.read(notificationServiceProvider);
    final repo = c.read(agentRepoProvider);
    for (final id in ['cards', 'drills', 'notes']) {
      await repo.upsertSkill(Skill(id: id, name: id, instructions: '$id.'));
    }
    await repo.upsert(
      const Agent(
        id: 'tutor',
        name: 'Tutor',
        surface: AgentSurface.chat,
        skillIds: ['cards', 'drills'],
      ),
    );
    await c.read(agentRegistryProvider.future);
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  /// Closes the one Undo toast, with its Undo or without.
  Future<void> close({required bool undo}) async {
    await pumpEventQueue();
    final toast = c.read(notificationServiceProvider.notifier).pendingToast!;
    expect(toast.action!.label, 'Undo');
    if (undo) toast.action!.onPressed();
    toast.complete(
      undo ? ToastDismissReason.action : ToastDismissReason.dismissed,
    );
    await pumpEventQueue();
    await c.read(agentRegistryProvider.notifier).refresh();
  }

  for (final undo in [true, false]) {
    test('an agent and the skills it brought go under one Undo '
        '(${undo ? 'undone' : 'committed'})', () async {
      var restored = 0;
      c
          .read(agentRegistryProvider.notifier)
          .removeAgent(
            'tutor',
            skills: ['cards', 'drills'],
            onRestore: () => restored++,
          );
      final lib = c.read(agentLibraryProvider);
      expect(lib.agent('tutor'), isNull);
      expect(lib.skills.map((s) => s.id), ['notes']);
      await close(undo: undo);
      final repo = c.read(agentRepoProvider);
      final skills = (await repo.allSkills()).map((s) => s.id).toSet();
      if (undo) {
        expect(restored, 1);
        expect(await repo.byId('tutor'), isNotNull);
        expect(skills, {'cards', 'drills', 'notes'});
        expect(c.read(agentLibraryProvider).agent('tutor'), isNotNull);
      } else {
        expect(restored, 0);
        expect(await repo.byId('tutor'), isNull);
        expect(skills, {'notes'});
      }
    });
  }

  test('a skill\'s Undo calls back too', () async {
    var restored = 0;
    c
        .read(agentRegistryProvider.notifier)
        .removeSkill('notes', onRestore: () => restored++);
    expect(c.read(agentLibraryProvider).skill('notes'), isNull);
    await close(undo: true);
    expect(restored, 1);
    expect(c.read(agentLibraryProvider).skill('notes'), isNotNull);
  });
}
