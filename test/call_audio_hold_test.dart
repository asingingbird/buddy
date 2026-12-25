import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' hide CallTurn;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_turn.dart';
import 'package:buddy/features/call/call_turn_audio_io.dart';
import 'package:buddy/features/call/turn_audio_store.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// A recording of its own for each [n].
Uint8List _wav(int n) =>
    wavFromPcm16(Uint8List.fromList([n, 0, n + 1, 0, n + 2, 0]));

/// DATA-56 (owner, 2026-11-25, A): call recordings get the pictures' rules.
/// A Call start deletes no recording at once: one no call turn names is set
/// aside in call_audio/.unused/ and deleted after 30 days; nothing moves on a
/// database just created or with no turn that has a recording; none is
/// deleted while a buddy.sqlite is in the data folder; and a recording a
/// turn names again is put back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory audio;
  late Directory held;
  late PathProviderPlatform paths;
  final open = <AppDatabase>[];

  AppDatabase database([String name = 'buddy.ba']) {
    final db = AppDatabase(NativeDatabase(File('${root.path}/$name')));
    open.add(db);
    return db;
  }

  Future<void> close(AppDatabase db) async {
    open.remove(db);
    await db.close();
  }

  /// [name] opened as a launch after the one that made it opens it.
  Future<AppDatabase> existing([String name = 'buddy.ba']) async {
    final first = database(name);
    await first.customSelect('SELECT 1').get();
    await close(first);
    return database(name);
  }

  /// The names of the files in [dir] (none when it is not there).
  Set<String> names(Directory dir) => !dir.existsSync()
      ? const {}
      : {
          for (final entity in dir.listSync())
            if (entity is File) entity.uri.pathSegments.last,
        };

  /// A call of [db] whose one user turn recorded [n] as `t<n>.wav`.
  Future<String> record(AppDatabase db, int n) async {
    final clip = 't$n.wav';
    File('${audio.path}/$clip')
      ..createSync(recursive: true)
      ..writeAsBytesSync(_wav(n));
    await CallRepo(db).saveSession(
      sessionId: 's$n',
      language: 'en',
      turns: [
        CallTurn(id: 't$n', role: Role.user, text: 'hello $n', audioPath: clip),
      ],
    );
    return clip;
  }

  /// What a Call start does before the call goes live.
  Future<void> callStart(AppDatabase db) => CallRepo(db).sweepOrphanedAudio();

  /// Marks the held [clip] as set aside [days] days ago.
  void heldFor(String clip, int days) => File(
    '${held.path}/$clip',
  ).setLastModifiedSync(DateTime.now().subtract(Duration(days: days)));

  setUp(() {
    root = Directory.systemTemp.createTempSync('call-audio-hold-');
    audio = Directory('${root.path}/call_audio');
    held = Directory('${audio.path}/.unused');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });

  tearDown(() async {
    for (final db in [...open]) {
      await db.close();
    }
    open.clear();
    PathProviderPlatform.instance = paths;
    root.deleteSync(recursive: true);
  });

  test('a recording no turn names is set aside, not deleted, and Replay of '
      'a turn that names it again puts it back', () async {
    final db = await existing();
    final mine = await record(db, 1);
    final other = await existing('other.ba');
    final theirs = await record(other, 2);
    await close(other);

    await callStart(db);
    expect(names(audio), {mine});
    expect(names(held), {theirs});
    expect(await readTurnAudioBytes(mine), _wav(1));

    // The other database is opened again: Replay reads its recording at
    // once, and the next Call start brings back every one its turns name.
    await close(db);
    final back = database('other.ba');
    expect(await readTurnAudioBytes(theirs), _wav(2));
    expect(names(audio), {mine, theirs});
    await callStart(back);
    expect(names(audio), {theirs});
    expect(names(held), {mine});

    // Back to the first: its recording, held past 30 days by now, comes
    // back rather than going, as its turn names it again.
    heldFor(mine, 31);
    await close(back);
    final again = database();
    await callStart(again);
    expect(names(audio), {mine});
    expect(names(held), {theirs});
  });

  test('set-aside recordings are deleted after 30 days, and one a turn names '
      'never is', () async {
    final db = await existing();
    final mine = await record(db, 1);
    File('${audio.path}/stray.wav').writeAsBytesSync(_wav(9));
    await callStart(db);
    expect(names(held), {'stray.wav'});

    heldFor('stray.wav', 29);
    await callStart(db);
    expect(names(held), {'stray.wav'}, reason: 'not yet 30 days');

    heldFor('stray.wav', 30);
    await callStart(db);
    expect(names(held), isEmpty);
    expect(names(audio), {mine});

    // A turn's recording held 40 days, as when its database was missing
    // that long, comes back rather than going.
    held.createSync();
    File('${audio.path}/$mine').renameSync('${held.path}/$mine');
    heldFor(mine, 40);
    await callStart(db);
    expect(names(audio), {mine});
    expect(names(held), isEmpty);
  });

  test('a held recording a turn names is never deleted, even when it cannot '
      'be put back', () async {
    final db = await existing();
    final mine = await record(db, 1);
    // A copy set aside long ago that cannot go back: one is in its place.
    held.createSync(recursive: true);
    File('${held.path}/$mine').writeAsBytesSync(_wav(1));
    heldFor(mine, 60);
    await callStart(db);
    expect(names(held), {mine});
    expect(await readTurnAudioBytes(mine), _wav(1));
  });

  test('a new database moves no recording, nor does one with no turn that '
      'has a recording; set-aside ones still go after 30 days', () async {
    final old = await existing('old.ba');
    final theirs = await record(old, 1);
    await close(old);

    // Buddy starts with a new, empty database: a Call start moves nothing,
    // even after a call made on it recorded a turn.
    final created = database();
    await callStart(created);
    expect(created.createdOnOpen, isTrue);
    expect(names(audio), {theirs});
    final mine = await record(created, 2);
    await callStart(created);
    expect(names(audio), {theirs, mine});
    expect(names(held), isEmpty);
    await close(created);

    // A database that is not new but names no recording moves nothing.
    final empty = await existing('empty.ba');
    expect(empty.createdOnOpen, isFalse);
    await callStart(empty);
    expect(names(audio), {theirs, mine});
    expect(names(held), isEmpty);

    // A recording set aside 30 days before goes there all the same.
    held.createSync();
    File('${held.path}/gone.wav').writeAsBytesSync(_wav(5));
    heldFor('gone.wav', 31);
    await callStart(empty);
    expect(names(held), isEmpty);
    await close(empty);

    // The new database's next launch: the old one's recording looks
    // unused there, so it is set aside, not deleted.
    final again = await existing();
    expect(again.createdOnOpen, isFalse);
    await callStart(again);
    expect(names(audio), {mine});
    expect(names(held), {theirs});
  });

  test('no set-aside recording is deleted while a buddy.sqlite is in the '
      "data folder, so DATA-54's rename brings back every Replay", () async {
    // A data folder from before the rename to buddy.ba: two calls with
    // recordings.
    final old = await existing('buddy.sqlite');
    final theirs = {await record(old, 1), await record(old, 2)};
    await close(old);

    // The build makes a new buddy.ba; a call is made on it at once, and the
    // calls of the next launches set the old recordings aside.
    final created = database();
    await callStart(created);
    final mine = await record(created, 3);
    expect(names(audio), {...theirs, mine});
    await close(created);
    for (final days in [1, 32, 400]) {
      final again = database();
      await callStart(again);
      expect(names(held), theirs, reason: 'day $days');
      for (final clip in theirs) {
        heldFor(clip, days);
      }
      await callStart(again);
      expect(names(held), theirs, reason: 'day $days, swept again');
      await close(again);
    }

    // DATA-54's hand rename: every old call replays again.
    File('${root.path}/buddy.ba').renameSync('${root.path}/aside.ba');
    File('${root.path}/buddy.sqlite').renameSync('${root.path}/buddy.ba');
    final renamed = database();
    final repo = CallRepo(renamed);
    for (final n in [1, 2]) {
      final turn = (await repo.loadTurns('s$n')).single;
      expect(await readTurnAudioBytes(turn.audioPath!), _wav(n));
    }

    // Without a buddy.sqlite the 30 days apply again: the new database's
    // recording, which the renamed one doesn't name, goes after them.
    await callStart(renamed);
    expect(names(audio), theirs);
    expect(names(held), {mine});
    heldFor(mine, 31);
    await callStart(renamed);
    expect(names(held), isEmpty);
    expect(names(audio), theirs);
  });

  test('an older copy put back keeps the newer calls\' recordings for 30 '
      'days, and they come back when the newer database does', () async {
    final db = await existing();
    final first = await record(db, 1);
    await close(db);
    File('${root.path}/buddy.ba').copySync('${root.path}/copy.ba');
    final newer = await existing();
    final later = await record(newer, 2);
    await close(newer);

    // The older copy is put back, as the pre-upgrade steps describe.
    File('${root.path}/buddy.ba').renameSync('${root.path}/newer.ba');
    File('${root.path}/copy.ba').renameSync('${root.path}/buddy.ba');
    final older = database();
    await callStart(older);
    expect(names(audio), {first});
    expect(names(held), {later});
    await close(older);

    // Then the newer one again, within the 30 days.
    File('${root.path}/buddy.ba').renameSync('${root.path}/older.ba');
    File('${root.path}/newer.ba').renameSync('${root.path}/buddy.ba');
    final back = database();
    await callStart(back);
    expect(names(audio), {first, later});
    expect(names(held), isEmpty);
    expect(await readTurnAudioBytes(later), _wav(2));
  });

  test('deleting a call deletes its set-aside recording at once', () async {
    final db = await existing();
    final clip = await record(db, 1);
    held.createSync(recursive: true);
    File('${audio.path}/$clip').renameSync('${held.path}/$clip');
    await CallRepo(db).deleteSession('s1');
    expect(names(held), isEmpty);
    expect(names(audio), isEmpty);
  });

  test('the policy and the privacy pages say recordings are set aside as '
      'pictures are', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    for (final page in ['PRIVACY.md', 'website/content/en/privacy.md']) {
      final text = prose(page);
      expect(
        text,
        contains(
          'Pictures, call recordings and files that nothing in Buddy uses '
          'any more',
        ),
        reason: page,
      );
      expect(
        text,
        contains(
          '(recordings: when a call starts, to `call_audio/.unused/`) and '
          'deletes them there after 30 days',
        ),
        reason: page,
      );
    }
    expect(
      prose('PRIVACY.md'),
      contains(
        'so the pictures and recordings of a database that is missing or '
        'replaced for a while come back when it is put back',
      ),
    );
    expect(
      prose('website/content/en/privacy.md'),
      contains(
        'If the database is missing or replaced for a while, its pictures '
        'and recordings come back when it is put back.',
      ),
    );
    expect(
      prose('website/content/zh/privacy.md'),
      contains(
        'Buddy 中不再使用的图片、通话录音和文件（例如添加到消息但从未发送的图片）'
        '不会立即删除：Buddy 启动时会把它们移到 `attachments/.unused/`'
        '（录音则在开始通话时移到 `call_audio/.unused/`），30 天后再从那里删除。'
        '数据库暂时缺失或被替换时，放回原数据库后其中的图片和录音仍会回来。',
      ),
    );
    final updated = RegExp(
      r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
      multiLine: true,
    ).firstMatch(File('PRIVACY.md').readAsStringSync());
    expect(
      DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 25)),
      isFalse,
    );
  });

  group('backups', () {
    ConfigService config(AppDatabase db) => ConfigService(
      ProviderRepo(db),
      SessionRepo(db),
      DrawingsRepo(db),
      AttachmentStore(db),
      null,
      null,
      null,
      CallRepo(db),
    );

    Future<File> export(AppDatabase db) async {
      final plan = await config(db).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: {},
          callIds: null,
        ),
      );
      final file = File('${root.path}/backup.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      return file;
    }

    /// [clip] moved into call_audio/.unused/, as a sweep on another
    /// database leaves it.
    void setAside(String clip) {
      held.createSync(recursive: true);
      File('${audio.path}/$clip').renameSync('${held.path}/$clip');
    }

    test('a backup carries a set-aside recording a turn names', () async {
      final source = AppDatabase(NativeDatabase.memory());
      open.add(source);
      final clip = await record(source, 1);
      setAside(clip);
      final file = await export(source);
      // The backup's own copy is what the restore reads.
      for (final dir in [audio, held]) {
        final copy = File('${dir.path}/$clip');
        if (copy.existsSync()) copy.deleteSync();
      }
      final target = AppDatabase(NativeDatabase.memory());
      open.add(target);
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final turn = (await CallRepo(target).loadTurns('s1')).single;
      expect(await readTurnAudioBytes(turn.audioPath!), _wav(1));
    });

    test('Merge keeps a set-aside recording here rather than taking the '
        "backup's copy", () async {
      final source = AppDatabase(NativeDatabase.memory());
      open.add(source);
      await record(source, 1);
      final file = await export(source);
      final target = AppDatabase(NativeDatabase.memory());
      open.add(target);
      final repo = CallRepo(target);
      await repo.saveSession(
        sessionId: 's1',
        language: 'en',
        turns: const [
          CallTurn(
            id: 't1',
            role: Role.user,
            text: 'hello 1',
            audioPath: 'here.wav',
          ),
        ],
      );
      File('${audio.path}/here.wav').writeAsBytesSync(_wav(7));
      setAside('here.wav');
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final turn = (await repo.loadTurns('s1')).single;
      expect(turn.audioPath, 'here.wav');
      expect(await readTurnAudioBytes('here.wav'), _wav(7));
      expect(names(held), isEmpty);
    });
  });
}
