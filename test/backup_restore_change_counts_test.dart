import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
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

/// AndHandoff2 F3 (CHK-66 step 3): the restore summary counts what the
/// restore added or changed, not every row it wrote. Before, a fresh profile
/// got "11 tags restored" for its identical seed tags, and merging the same
/// backup twice reported every agent, provider, model, tag and key again.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late _Keys sourceKeys;
  late _Keys targetKeys;
  late PathProviderPlatform previous;

  ConfigService config(AppDatabase db, _Keys keys) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    SearchConfigRepo(SettingsRepo(db), keys),
    SettingsRepo(db),
    SavedWordsRepo(db),
    CallRepo(db),
    keys,
    AgentRepo(db),
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-change-counts-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    sourceKeys = _Keys();
    targetKeys = _Keys();

    // Both profiles carry the same seed tags, as Buddy seeds every profile.
    for (final db in [source, target]) {
      for (var i = 0; i < 11; i++) {
        await ProviderRepo(db).upsertTag(
          Tag(id: 'seed-$i', label: 'Seed $i', colorValue: 0xff000000 + i),
        );
      }
    }
    final providers = ProviderRepo(source);
    await providers.upsertTag(
      const Tag(id: 'custom', label: 'Custom', colorValue: 0xff2196f3),
    );
    await providers.upsertProvider(
      const Provider(
        id: 'fake',
        name: 'Fake',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://fake.example/v1',
        keyRef: 'fake.key',
      ),
    );
    sourceKeys.values['fake.key'] = 'sk-fake-1234567890';
    await providers.upsertModel(
      const Model(
        id: 'fake-chat',
        providerId: 'fake',
        apiName: 'fake-chat',
        displayName: 'Fake chat',
        tagIds: ['custom'],
      ),
    );
    await SettingsRepo(source).setString('weather.waqiToken', 'waqi-token');
    final agents = AgentRepo(source);
    await agents.upsertSkill(
      const Skill(id: 'tone', name: 'Tone', instructions: 'Be kind.'),
    );
    await agents.upsert(
      const Agent(
        id: 'tutor',
        name: 'Tutor',
        surface: AgentSurface.chat,
        systemPrompt: 'Teach gently.',
        skillIds: ['tone'],
      ),
    );
    await SavedWordsRepo(
      source,
    ).upsert(SavedWord('hello', 'en2zh', DateTime(2026, 11, 1)));
    final calls = CallRepo(source);
    await calls.upsertSessionRow(
      const CallSessionRow(
        id: 'call',
        language: 'en',
        title: 'Call',
        createdAt: 1,
        updatedAt: 2,
      ),
    );
    await calls.upsertTurnRow(
      const CallTurnRow(
        id: 'turn',
        sessionId: 'call',
        role: 'user',
        content: 'Hello there',
        cancelled: false,
        seq: 0,
        createdAt: 1,
      ),
    );
  });

  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  /// The source as a backup with keys, in packets of at most [chunkLimit]
  /// bytes when given (a large backup's chunks).
  Future<File> backup({int? chunkLimit}) async {
    final service = config(source, sourceKeys);
    final plan = await service.prepareBackup(
      const BackupSelection(secrets: true, callIds: {'call'}),
    );
    final file = File('${root.path}/counts-${chunkLimit ?? 0}.bbk');
    final entries = Stream.fromIterable(plan.entries);
    if (chunkLimit == null) {
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: entries,
        secrets: plan.secrets,
        iterations: 100000,
      );
    } else {
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: entries,
        secrets: plan.secrets,
        chunkLimit: chunkLimit,
        iterations: 100000,
      );
    }
    return file;
  }

  Future<ImportResult> restore(File file, ImportMode mode) =>
      config(target, targetKeys).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        mode: mode,
        resolveDestinations: approveBackupDestinations,
      );

  void expectCounts(
    ImportResult result, {
    required int each,
    required int keys,
    required int keysUnchanged,
  }) {
    expect(result.tags, each, reason: 'tags');
    expect(result.providers, each, reason: 'providers');
    expect(result.models, each, reason: 'models');
    expect(result.agents, each, reason: 'agents');
    expect(result.skills, each, reason: 'skills');
    expect(result.savedWords, each, reason: 'saved words');
    expect(result.callSessions, each, reason: 'calls');
    expect(result.secrets, keys, reason: 'keys');
    expect(result.secretsUnchanged, keysUnchanged, reason: 'unchanged keys');
  }

  for (final chunkLimit in [null, 900]) {
    final packets = chunkLimit == null ? 'one packet' : 'small packets';
    test('a merge counts what it adds; the seed tags were already there '
        '($packets)', () async {
      final file = await backup(chunkLimit: chunkLimit);

      final first = await restore(file, ImportMode.merge);
      expectCounts(first, each: 1, keys: 2, keysUnchanged: 0);
      expect(targetKeys.values['fake.key'], 'sk-fake-1234567890');

      final second = await restore(file, ImportMode.merge);
      expectCounts(second, each: 0, keys: 0, keysUnchanged: 2);
    });

    test(
      'replacing with the same backup again changes nothing ($packets)',
      () async {
        final file = await backup(chunkLimit: chunkLimit);
        await restore(file, ImportMode.replace);
        final again = await restore(file, ImportMode.replace);
        expect(again.tags, 0, reason: 'tags');
        expect(again.providers, 0, reason: 'providers');
        expect(again.models, 0, reason: 'models');
        expect(again.agents, 0, reason: 'agents');
        expect(again.skills, 0, reason: 'skills');
        expect(again.secrets, 0, reason: 'keys');
      },
    );
  }

  test('what the profile changed since is counted again', () async {
    final file = await backup();
    await restore(file, ImportMode.merge);
    final providers = ProviderRepo(target);
    await providers.upsertTag(
      const Tag(id: 'custom', label: 'Renamed', colorValue: 0xff2196f3),
    );
    await providers.upsertProvider(
      const Provider(
        id: 'fake',
        name: 'Fake (edited)',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://fake.example/v1',
        keyRef: 'fake.key',
      ),
    );
    targetKeys.values['fake.key'] = 'sk-other';
    final agents = AgentRepo(target);
    final tutor = (await agents.byId('tutor'))!;
    await agents.upsert(tutor.copyWith(systemPrompt: 'Teach fast.'));

    final result = await restore(file, ImportMode.merge);
    expect(result.tags, 1);
    expect(result.providers, 1);
    expect(result.models, 0);
    expect(result.agents, 1);
    expect(result.skills, 0);
    expect(result.secrets, 1);
    expect(result.secretsUnchanged, 1);
  });

  testWidgets('keys already stored are not reported as skipped', (
    tester,
  ) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    Future<void> show(ImportResult result) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(
            child: BackupRestoreResultView(
              result: result,
              hadKeys: true,
              onRestart: () {},
            ),
          ),
        ),
      ),
    );

    await show(
      const ImportResult(providers: 0, models: 0, tags: 0, secretsUnchanged: 2),
    );
    expect(find.text(l10n.backupResultKeysSkipped), findsNothing);
    expect(find.text(l10n.backupSecrets), findsNothing);

    // Keys in the file that were not restored are still told.
    await show(const ImportResult(providers: 0, models: 0, tags: 0));
    expect(find.text(l10n.backupResultKeysSkipped), findsOneWidget);
  });
}
