import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' hide Provider, Message;
import 'package:buddy/data/repos/agent_repo.dart' as agents;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/drawing.dart' as draw;
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _BoundedSessions extends SessionRepo {
  _BoundedSessions(super.db);
  @override
  Future<List<StoredMessage>> messagesFor(String sessionId) => throw StateError(
    'Chunk restore must not load a complete local transcript',
  );
  @override
  Future<List<String>> attachmentIdsFor(String sessionId) =>
      throw StateError('Chunk restore must stream old attachment occurrences');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late PathProviderPlatform previous;
  ConfigService config(AppDatabase db, {bool bounded = false}) => ConfigService(
    ProviderRepo(db),
    bounded ? _BoundedSessions(db) : SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    SettingsRepo(db),
    null,
    CallRepo(db),
    null,
    agents.AgentRepo(db),
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-chunk-restore-');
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
  String text(int index) => 'Turn $index ${List.filled(180, 'x').join()}';
  Future<void> seed(AppDatabase db, int count, {bool diverge = false}) async {
    await SessionRepo(db).upsertSession(
      const SessionRow(id: 'chat', title: 'A chat', createdAt: 1, updatedAt: 2),
    );
    for (var i = 0; i < count; i++) {
      await SessionRepo(db).insertMessage(
        StoredMessage(
          id: 'message-$i',
          sessionId: 'chat',
          createdAt: i,
          message: Message(
            role: i.isEven ? Role.user : Role.assistant,
            parts: [
              TextPart(
                diverge && i == count - 1 ? 'Different final turn' : text(i),
              ),
            ],
          ),
        ),
      );
    }
  }

  Future<File> write({int limit = 900}) async {
    final plan = await config(source).prepareBackup(
      const BackupSelection(
        providers: false,
        settings: false,
        chatIds: {'chat'},
        drawIds: {},
        callIds: {},
      ),
    );
    final file = File('${root.path}/chunks.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      chunkLimit: limit,
      iterations: 100000,
    );
    return file;
  }

  for (final mode in ['new', 'identical', 'update', 'fork']) {
    test(
      '3+ chunk chat preserves whole-scope $mode semantics with one decoded chunk at a time',
      () async {
        await seed(source, 9);
        if (mode != 'new') {
          await seed(target, mode == 'update' ? 3 : 9, diverge: mode == 'fork');
        }
        final file = await write();
        final header = await BackupV3.preview(file, 'Tr0ubad0ur&3');
        final chunks = (header['index'] as List).cast<Map<String, dynamic>>();
        expect(chunks.length, greaterThanOrEqualTo(3));
        expect(chunks.every((chunk) => (chunk['size'] as int) <= 900), isTrue);
        final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
        final packets = staged.entries
            .where((entry) => entry.kind == 'chat')
            .toList();
        expect(packets.length, greaterThanOrEqualTo(3));
        for (final packet in packets) {
          final data =
              jsonDecode(await packet.file.readAsString())
                  as Map<String, dynamic>;
          final session = (data['sessions'] as List).single as Map;
          expect(session['id'], 'chat');
          expect((session['messages'] as List).length, lessThan(9));
          expect(await packet.file.length(), lessThanOrEqualTo(900));
        }
        await staged.dispose();
        var active = 0;
        var maxActive = 0;
        final decoded = <int>{};
        final result = await config(target, bounded: true).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          onDecode: (entry, entering, bytes) {
            active += entering ? 1 : -1;
            if (active > maxActive) maxActive = active;
            expect(active, inInclusiveRange(0, 1));
            expect(bytes, lessThanOrEqualTo(900));
            if (entering && entry.kind == 'chat') decoded.add(entry.chunk);
          },
        );
        expect(active, 0);
        expect(maxActive, 1);
        expect(decoded.length, greaterThanOrEqualTo(3));
        expect(result.sessionsNew, mode == 'new' ? 1 : 0);
        expect(result.sessionsSkipped, mode == 'identical' ? 1 : 0);
        expect(result.sessionsUpdated, mode == 'update' ? 1 : 0);
        expect(result.sessionsForked, mode == 'fork' ? 1 : 0);
        final sessions = await SessionRepo(target).allSessions();
        final imported = mode == 'fork'
            ? sessions.singleWhere((session) => session.id != 'chat')
            : sessions.single;
        final messages = await SessionRepo(target).messagesFor(imported.id);
        expect(messages.map((message) => message.message.text), [
          for (var i = 0; i < 9; i++) text(i),
        ]);
        if (mode == 'fork') {
          expect(
            (await SessionRepo(target).messagesFor('chat')).last.message.text,
            'Different final turn',
          );
        }
      },
    );
  }

  test(
    'a single oversized JSON turn alone is reassembled, not the complete split history',
    () async {
      await seed(source, 1);
      final huge = List.filled(4000, 'large ').join();
      await SessionRepo(source).insertMessage(
        StoredMessage(
          id: 'huge',
          sessionId: 'chat',
          createdAt: 2,
          message: Message(role: Role.assistant, parts: [TextPart(huge)]),
        ),
      );
      final file = await write();
      final chunks =
          ((await BackupV3.preview(file, 'Tr0ubad0ur&3'))['index'] as List);
      expect(chunks.length, greaterThan(3));
      final oversized = <StagedBackupEntry>[];
      await config(target, bounded: true).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        onDecode: (entry, entering, bytes) {
          if (entering && bytes > 900) {
            oversized.add(entry);
            expect(entry.meta['oversizedRecord'], isTrue);
            expect(entry.meta['jsonRecords'], 1);
          }
        },
      );
      expect(oversized, isNotEmpty);
      final messages = await SessionRepo(target).messagesFor('chat');
      expect(messages, hasLength(2));
      expect(messages.last.message.text, huge);
    },
  );

  test(
    'split settings/providers/call packets keep Replace section scope and counts',
    () async {
      for (var i = 0; i < 8; i++) {
        await SettingsRepo(
          source,
        ).setString('fixture.$i', List.filled(140, '$i').join());
        await ProviderRepo(source).upsertProvider(
          Provider(
            id: 'p$i',
            name: 'Provider $i',
            kind: ProviderKind.openAiCompatible,
            baseUrl: 'https://provider-$i.example/v1',
            keyRef: 'p$i.key',
          ),
        );
      }
      await SettingsRepo(target).setString('local.only', 'keep');
      await ProviderRepo(target).upsertProvider(
        const Provider(
          id: 'old',
          name: 'Old',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://old.example/v1',
          keyRef: 'old.key',
        ),
      );
      await CallRepo(source).upsertSessionRow(
        const CallSessionRow(
          id: 'call',
          language: 'en',
          title: 'Call',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      for (var i = 0; i < 8; i++) {
        await CallRepo(source).upsertTurnRow(
          CallTurnRow(
            id: 'turn-$i',
            sessionId: 'call',
            role: 'user',
            content: text(i),
            cancelled: false,
            seq: i,
            createdAt: i,
          ),
        );
      }
      final plan = await config(source).prepareBackup(
        const BackupSelection(chatIds: {}, drawIds: {}, callIds: {'call'}),
      );
      final file = File('${root.path}/sections.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        chunkLimit: 900,
        iterations: 100000,
      );
      var active = 0;
      final result = await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        mode: ImportMode.replace,
        resolveDestinations: approveBackupDestinations,
        onDecode: (_, entering, bytes) {
          active += entering ? 1 : -1;
          expect(active, inInclusiveRange(0, 1));
          expect(bytes, lessThanOrEqualTo(900));
        },
      );
      expect(result.providers, 8);
      expect(result.callSessions, 1);
      expect(result.callTurns, 8);
      expect(
        (await ProviderRepo(target).allProviders()).map((p) => p.id).toSet(),
        {for (var i = 0; i < 8; i++) 'p$i'},
      );
      for (var i = 0; i < 8; i++) {
        expect(
          await SettingsRepo(target).getString('fixture.$i'),
          List.filled(140, '$i').join(),
        );
      }
      expect(await SettingsRepo(target).getString('local.only'), 'keep');
      expect(
        (await CallRepo(
          target,
        ).turnRowsFor('call')).map((turn) => turn.content),
        [for (var i = 0; i < 8; i++) text(i)],
      );
      expect(active, 0);
    },
  );
  test(
    'split Draw and agent-library scopes restore each chunk without losing earlier records',
    () async {
      for (var i = 0; i < 6; i++) {
        await agents.AgentRepo(source).upsertSkill(
          agents.Skill(id: 'skill-$i', name: 'Skill $i', instructions: text(i)),
        );
        await agents.AgentRepo(source).upsert(
          agents.Agent(
            id: 'agent-$i',
            name: 'Agent $i',
            surface: agents.AgentSurface.chat,
            systemPrompt: text(i),
            skillIds: ['skill-$i'],
          ),
        );
        await DrawingsRepo(source).insert(
          draw.Drawing(
            id: 'drawing-$i',
            sessionId: 'draw',
            sessionTitle: 'Draw',
            prompt: text(i),
            modelRef: 'p/m',
            attachmentId: '',
            request: const {},
            createdAt: i,
            size: '1024',
          ),
        );
      }
      await agents.AgentRepo(
        target,
      ).upsertSkill(const agents.Skill(id: 'old-skill', name: 'Old skill'));
      await agents.AgentRepo(target).upsert(
        const agents.Agent(
          id: 'old-agent',
          name: 'Old agent',
          surface: agents.AgentSurface.chat,
        ),
      );
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          chatIds: {},
          drawIds: {'draw'},
          callIds: {},
        ),
      );
      final file = File('${root.path}/drawing-agents.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        chunkLimit: 1000,
        iterations: 100000,
      );
      var active = 0;
      final chunks = <int>{};
      final result = await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        mode: ImportMode.replace,
        onDecode: (entry, entering, bytes) {
          active += entering ? 1 : -1;
          expect(active, inInclusiveRange(0, 1));
          expect(bytes, lessThanOrEqualTo(1000));
          if (entering) chunks.add(entry.chunk);
        },
      );
      expect(result.agents, 6);
      expect(result.skills, 6);
      expect(result.drawings, 6);
      expect(chunks.length, greaterThan(3));
      expect(await agents.AgentRepo(target).skillById('old-skill'), isNull);
      expect(await agents.AgentRepo(target).byId('old-agent'), isNull);
      for (var i = 0; i < 6; i++) {
        expect((await agents.AgentRepo(target).byId('agent-$i'))!.skillIds, [
          'skill-$i',
        ]);
        expect(
          (await agents.AgentRepo(target).skillById('skill-$i'))!.instructions,
          text(i),
        );
        expect(
          (await DrawingsRepo(target).getById('drawing-$i'))!.prompt,
          text(i),
        );
      }
      expect(active, 0);
    },
  );
  test(
    'cancellation after multiple applied chat packets rolls back the whole scope',
    () async {
      await seed(source, 9);
      final file = await write();
      final staged = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      final packetCount = staged.entries
          .where((entry) => entry.kind == 'chat')
          .length;
      await staged.dispose();
      final cancellation = BackupCancellation();
      var decoded = 0;
      await expectLater(
        config(target, bounded: true).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          cancellation: cancellation,
          onDecode: (entry, entering, _) {
            if (entry.kind == 'chat' &&
                entering &&
                ++decoded == packetCount + 3) {
              cancellation.cancel();
            }
          },
        ),
        throwsA(isA<BackupCancelled>()),
      );
      expect(decoded, packetCount + 3);
      expect(await SessionRepo(target).allSessions(), isEmpty);
      expect(await target.select(target.messages).get(), isEmpty);
      expect(await Directory('${root.path}/import_staging').exists(), isFalse);
    },
  );
  test(
    'streamed local messages preserve insertion order for tied timestamps across pages',
    () async {
      final repo = SessionRepo(target);
      await repo.upsertSession(
        const SessionRow(
          id: 'paged',
          title: 'Paged',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      for (var i = 0; i < 260; i++) {
        await repo.insertMessage(
          StoredMessage(
            id: 'id-${259 - i}',
            sessionId: 'paged',
            createdAt: i ~/ 150,
            message: Message(role: Role.user, parts: [TextPart('$i')]),
          ),
        );
      }
      final messages = await repo.streamMessagesFor('paged').toList();
      expect(messages.map((message) => message.id), [
        for (var i = 0; i < 260; i++) 'id-${259 - i}',
      ]);
      expect(messages.map((message) => message.message.text), [
        for (var i = 0; i < 260; i++) '$i',
      ]);
    },
  );
}
