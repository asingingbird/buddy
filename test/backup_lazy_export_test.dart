import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' hide Message;
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late PathProviderPlatform previous;
  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-lazy-');
    previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });
  Future<void> seed(String id) async {
    final repo = SessionRepo(source);
    await repo.upsertSession(
      SessionRow(id: id, title: id, createdAt: 1, updatedAt: 2),
    );
    for (var turn = 0; turn < 3; turn++) {
      await repo.insertMessage(
        StoredMessage(
          id: '$id-$turn',
          sessionId: id,
          createdAt: turn,
          message: Message(
            role: Role.user,
            parts: [TextPart('$id turn $turn ${List.filled(850, 'x').join()}')],
          ),
        ),
      );
    }
  }

  test(
    'many selected histories keep only the current scope layout live and round-trip all data',
    () async {
      const count = 36;
      for (var i = 0; i < count; i++) {
        await seed('chat-${i.toString().padLeft(2, '0')}');
      }
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: null,
          drawIds: {},
          callIds: {},
        ),
      );
      expect(plan.entries, hasLength(count));
      expect(
        plan.entries.every(
          (entry) =>
              entry.records == null &&
              entry.jsonHeader == null &&
              entry.prepare != null,
        ),
        isTrue,
        reason:
            'The selection itself must not retain serialized bytes or decoded transcript records',
      );
      var peak = 0;
      var scopePeak = 0;
      var released = 0;
      String? active;
      final file = File('${root.path}/many.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        chunkLimit: 5000,
        iterations: 100000,
        onPlanning: (scope, bytes) {
          if (bytes == 0) {
            expect(active, scope);
            active = null;
            released++;
          } else {
            expect(
              active == null || active == scope,
              isTrue,
              reason: 'Release each scope before planning the next',
            );
            active = scope;
            scopePeak = bytes;
            if (bytes > peak) peak = bytes;
            expect(
              bytes,
              lessThan(10000),
              reason:
                  'Live record bytes + JSON values are one scope, not all 36',
            );
          }
        },
      );
      expect(active, isNull);
      expect(released, count);
      expect(peak, greaterThan(5000));
      expect(peak, scopePeak);
      expect(
        plan.entries.every((entry) => entry.records == null),
        isTrue,
        reason: 'Materialization is uncached',
      );
      final result = await config(
        target,
      ).importBackup(file, 'Tr0ubad0ur&3', target);
      expect(result.sessionsNew, count);
      final sessions = await SessionRepo(target).allSessions();
      expect(sessions, hasLength(count));
      for (var i = 0; i < count; i++) {
        final id = 'chat-${i.toString().padLeft(2, '0')}';
        final messages = await SessionRepo(target).messagesFor(id);
        expect(messages, hasLength(3));
        for (var turn = 0; turn < 3; turn++) {
          expect(
            messages[turn].message.text,
            '$id turn $turn ${List.filled(850, 'x').join()}',
          );
        }
      }
    },
  );

  test(
    'lazy source mutation between planning and the first snapshot aborts export',
    () async {
      await seed('one');
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: {'one'},
          drawIds: {},
          callIds: {},
        ),
      );
      final original = await plan.entries.single.materialize();
      var reads = 0;
      final changed = BackupEntry(
        original.id,
        original.kind,
        () async* {
          reads++;
          yield [1, 2, 3];
        },
        records: original.records,
        jsonHeader: original.jsonHeader,
      );
      final file = File('${root.path}/changed.bbk');
      final released = <int>[];
      await expectLater(
        BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          header: plan.header,
          entries: Stream.value(changed),
          iterations: 100000,
          onPlanning: (_, bytes) => released.add(bytes),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(reads, 1);
      expect(released.last, 0);
      expect(await file.exists(), isFalse);
    },
  );

  test(
    'two source reads still reject changes after the verified first snapshot',
    () async {
      await seed('one');
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: {'one'},
          drawIds: {},
          callIds: {},
        ),
      );
      final original = await plan.entries.single.materialize();
      final bytes = await original.open().expand((chunk) => chunk).toList();
      var reads = 0;
      final entry = BackupEntry(
        original.id,
        original.kind,
        () async* {
          yield ++reads == 1 ? bytes : [...bytes, 32];
        },
        records: original.records,
        jsonHeader: original.jsonHeader,
      );
      final file = File('${root.path}/second-read.bbk');
      await expectLater(
        BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          header: plan.header,
          entries: Stream.value(entry),
          iterations: 100000,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(reads, 2);
      expect(await file.exists(), isFalse);
    },
  );
}
