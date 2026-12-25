import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/call/call_grammar_storage.dart';
import 'package:buddy/features/call/call_turn.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

/// Backups carry the Hide and the model of Lookup's Sentence of the day, a
/// starred word's Forms & synonyms and Call's pronunciation and grammar
/// feedback (XC-45.14, owner, 2026-11-10, B), as XC-41 line 12's: a restore
/// never shows one hidden in the file or on this device. Read back through
/// the app's own models, so what the app shows is what is checked.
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

const _quote =
    'It is not the critic who counts, not the man who points out how the '
    'strong man stumbles.';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late _Keys keys;
  late PathProviderPlatform previous;
  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    SearchConfigRepo(SettingsRepo(db), keys),
    SettingsRepo(db),
    SavedWordsRepo(db),
    CallRepo(db),
    keys,
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('xc45-hidden-backup-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  /// Backs up everything in [source] and merges the file into [target].
  Future<void> merge() async {
    final plan = await config(source).prepareBackup(
      const BackupSelection(
        providers: false,
        secrets: false,
        chatIds: null,
        drawIds: null,
        callIds: null,
      ),
    );
    final file = File('${root.path}/hidden.bbk');
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );
  }

  /// Today's Sentence of the day, the starred "assumption" with its Forms &
  /// synonyms, and Call c1's learner turn with its pronunciation and grammar
  /// feedback, each written by GPT-4.1 (p1/m1), in [db], as stored; hidden
  /// when [hidden].
  Future<void> seed(AppDatabase db, {required bool hidden}) async {
    final settings = SettingsRepo(db);
    await settings.setString(
      'dictionary.dailySentence',
      jsonEncode({
        'day': '2026-11-10',
        'sentence': {
          'en': _quote,
          'zh': '荣誉不属于批评者。',
          'author': 'Theodore Roosevelt',
          'source': 'Citizenship in a Republic',
          'modelRef': 'p1/m1',
          if (hidden) 'hidden': true,
        },
      }),
    );
    await SavedWordsRepo(db).upsert(
      SavedWord(
        'assumption',
        'en2zh',
        DateTime.fromMillisecondsSinceEpoch(1),
        enrichment: jsonEncode({
          'forms': [
            {
              'word': 'assume',
              'labelEn': 'verb',
              'labelZh': '动词',
              'noteEn': 'the verb behind it',
              'noteZh': '对应的动词',
            },
          ],
          'synonyms': const <Object>[],
          'modelRef': 'p1/m1',
          if (hidden) 'hidden': true,
        }),
      ),
    );
    final calls = CallRepo(db);
    await calls.saveSession(
      sessionId: 'c1',
      language: 'en',
      turns: const [
        CallTurn(id: 'u1', role: Role.user, text: 'I go to the museum'),
      ],
    );
    final row = (await calls.turnRowsFor('c1')).single;
    await calls.upsertTurnRow(
      CallTurnRow(
        id: row.id,
        sessionId: row.sessionId,
        role: row.role,
        content: row.content,
        cancelled: false,
        seq: row.seq,
        createdAt: row.createdAt,
        grammarScore: 72,
        correction: 'I went to the museum.',
        explanation: 'Past tense.',
        grammarAlternatives: jsonEncode({
          'attempts': 1,
          'failed': false,
          'reviewed': true,
          'error': null,
          'alternatives': const <Object>[],
          'modelRef': 'p1/m1',
          if (hidden) 'hidden': true,
        }),
        pronCritique: jsonEncode({
          'words': const <Object>[],
          'overall': 'Clear overall.',
          'score': 80,
          'level': 'beginner',
          'modelRef': 'p1/m1',
          if (hidden) 'hidden': true,
        }),
      ),
    );
  }

  /// The four Hides in [target], each as the app reads it back, and their
  /// models.
  Future<({List<Object?> hidden, List<Object?> models})> restored() async {
    final stored =
        jsonDecode(
              (await SettingsRepo(
                target,
              ).getString('dictionary.dailySentence'))!,
            )
            as Map<String, dynamic>;
    final sentence = DailySentence.fromJson(stored['sentence'])!.toJson();
    final block = WordEnrichment.fromJson(
      jsonDecode((await SavedWordsRepo(target).all()).single.enrichment!),
    ).toJson();
    final turn = (await CallRepo(target).loadTurns('c1')).single;
    final pron = turn.pronCritique!.toJson();
    final grammar = jsonDecode(encodeGrammarState(turn)!) as Map;
    return (
      hidden: [
        sentence['hidden'],
        block['hidden'],
        pron['hidden'],
        grammar['hidden'],
      ],
      models: [
        sentence['modelRef'],
        block['modelRef'],
        pron['modelRef'],
        grammar['modelRef'],
      ],
    );
  }

  for (final (where, here, backup) in [
    ('in the backup, restored onto an empty device', null, true),
    ('in the backup', false, true),
    ('here', true, false),
  ]) {
    test('XC-45.14 Sentence of the day, Forms & synonyms and Call\'s '
        'pronunciation and grammar feedback hidden $where stay hidden after a '
        'restore, with their model', () async {
      await seed(source, hidden: backup);
      if (here != null) await seed(target, hidden: here);

      await merge();

      final (:hidden, :models) = await restored();
      expect(hidden, [true, true, true, true]);
      expect(models, ['p1/m1', 'p1/m1', 'p1/m1', 'p1/m1']);
    });
  }

  test('XC-45.14 a restore bringing another Sentence of the day shows it, '
      'whatever was hidden here', () async {
    await seed(target, hidden: true);
    await SettingsRepo(source).setString(
      'dictionary.dailySentence',
      jsonEncode({
        'day': '2026-11-10',
        'sentence': {
          'en':
              'Nothing in life is to be feared, it is only to be understood '
              'now.',
          'zh': '生活中没有什么可怕的东西，只有需要理解的东西。',
          'author': 'Marie Curie',
          'source': 'attributed',
          'modelRef': 'p1/m1',
        },
      }),
    );

    await merge();

    final stored =
        jsonDecode(
              (await SettingsRepo(
                target,
              ).getString('dictionary.dailySentence'))!,
            )
            as Map<String, dynamic>;
    final sentence = DailySentence.fromJson(stored['sentence'])!;
    expect(sentence.en, startsWith('Nothing in life'));
    expect(sentence.toJson()['hidden'], isNull);
  });
}
