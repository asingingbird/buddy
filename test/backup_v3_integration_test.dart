import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/pre_migration_backup.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/services/config/backup_container.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_staging.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import 'support/backup_consent.dart';
import 'support/draw_mask_fixture.dart';
import 'support/import_staging_matchers.dart';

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
    null,
    CallRepo(db),
    keys,
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-integration-');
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

  test(
    'Replace restore preserves copy age and later open expires it',
    () async {
      await target.close();
      final live = File('${root.path}/buddy.sqlite');
      target = AppDatabase(NativeDatabase(live));
      await SettingsRepo(target).setString('ui.theme', 'light');
      await target.close();
      final created = DateTime.now().toUtc();
      final raw = sqlite.sqlite3.open(live.path);
      PreMigrationBackup.run(
        raw,
        targetVersion: AppDatabase.currentSchemaVersion + 1,
        now: created,
      );
      raw.close();
      final copy = File(
        '${live.path}.v${AppDatabase.currentSchemaVersion}.bak',
      );
      final age = File('${copy.path}.created');
      final recorded = age.readAsStringSync();
      target = AppDatabase(NativeDatabase(live));
      await SettingsRepo(source).setString('ui.theme', 'dark');
      final plan = await config(
        source,
      ).prepareBackup(const BackupSelection(providers: false, secrets: false));
      final file = File('${root.path}/replace.bbk');
      await config(
        source,
      ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
      await config(
        target,
      ).importBackup(file, 'Tr0ubad0ur&3', target, mode: ImportMode.replace);
      expect(await SettingsRepo(target).getString('ui.theme'), 'dark');
      expect(copy.existsSync(), isTrue);
      expect(age.readAsStringSync(), recorded);
      final snapshot = sqlite.sqlite3.open(copy.path);
      expect(
        snapshot
            .select("SELECT value FROM app_meta WHERE key = 'ui.theme'")
            .single['value'],
        'light',
      );
      snapshot.close();
      await target.close();
      age.writeAsStringSync(
        created.subtract(const Duration(days: 8)).toIso8601String(),
      );
      target = AppDatabase(NativeDatabase(live));
      expect(await SettingsRepo(target).getString('ui.theme'), 'dark');
      expect(copy.existsSync(), isFalse);
      expect(age.existsSync(), isFalse);
    },
  );

  test(
    'currency pins survive app-settings backup and restore in stable order',
    () async {
      const prefs = ConvertPrefs(currencyPins: ['USD', 'CNY', 'BTC']);
      await SettingsRepo(
        source,
      ).setString('convert.prefs', jsonEncode(prefs.toJson()));
      final plan = await config(
        source,
      ).prepareBackup(const BackupSelection(providers: false, secrets: false));
      final file = File('${root.path}/currency-pins.bbk');
      await config(
        source,
      ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final raw = await SettingsRepo(target).getString('convert.prefs');
      final restored = ConvertPrefs.fromJson(
        jsonDecode(raw!) as Map<String, dynamic>,
      );
      expect(restored.currencyPins, ['USD', 'CNY', 'BTC']);
    },
  );

  // The model pickers' pins are a setting, backed up as the currency pins
  // are: Replace takes the backup's list, and a Merge keeps both lists'
  // pins, this device's first, then the backup's others in their order,
  // where it took the backup's list alone (owner, 2026-12-01).
  test('model pins survive app-settings backup; Replace takes the '
      "backup's, Merge keeps both lists' pins", () async {
    const key = 'providers.pinnedModels';
    await SettingsRepo(source).setString(key, jsonEncode(['p/a', 'p/b']));
    final plan = await config(
      source,
    ).prepareBackup(const BackupSelection(providers: false, secrets: false));
    final file = File('${root.path}/model-pins.bbk');
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    for (final (mode, expected) in [
      (ImportMode.replace, ['p/a', 'p/b']),
      (ImportMode.merge, ['p/c', 'p/a', 'p/b']),
    ]) {
      await SettingsRepo(target).setString(key, jsonEncode(['p/c', 'p/a']));
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        mode: mode,
        resolveDestinations: approveBackupDestinations,
      );
      final raw = await SettingsRepo(target).getString(key);
      expect(jsonDecode(raw!), expected, reason: mode.name);
    }
  });

  // Convert's currency pins and the tag pins set in Manage tags merge as the
  // model pins do: a Merge keeps this device's pins first, then the backup's
  // others in their order; the rest of Convert's choices are the backup's,
  // as before. Replace takes the backup's (owner, 2026-12-01,
  // BD-MODEL-PINS B).
  test("currency pins: Replace takes the backup's, Merge keeps both lists' "
      "pins and the backup's other Convert choices", () async {
    const key = 'convert.prefs';
    const theirs = ConvertPrefs(
      curFrom: 'GBP',
      curTo: 'JPY',
      curAmount: '5',
      currencyPins: ['USD', 'CNY', 'BTC'],
      unitCategory: 'mass',
    );
    const mine = ConvertPrefs(
      curFrom: 'EUR',
      curTo: 'USD',
      curAmount: '2',
      currencyPins: ['JPY', 'USD'],
    );
    await SettingsRepo(source).setString(key, jsonEncode(theirs.toJson()));
    final plan = await config(
      source,
    ).prepareBackup(const BackupSelection(providers: false, secrets: false));
    final file = File('${root.path}/currency-pins-merge.bbk');
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    for (final (mode, here, pins) in [
      (ImportMode.replace, mine, ['USD', 'CNY', 'BTC']),
      (ImportMode.merge, mine, ['JPY', 'USD', 'CNY', 'BTC']),
      // Nothing here: the backup's pins, as they are.
      (ImportMode.merge, null, ['USD', 'CNY', 'BTC']),
    ]) {
      final settings = SettingsRepo(target);
      if (here == null) {
        await settings.remove(key);
      } else {
        await settings.setString(key, jsonEncode(here.toJson()));
      }
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        mode: mode,
        resolveDestinations: approveBackupDestinations,
      );
      final restored = ConvertPrefs.fromJson(
        jsonDecode((await settings.getString(key))!) as Map<String, dynamic>,
      );
      final reason = '${mode.name}, ${here == null ? 'none' : 'pins'} here';
      expect(restored.currencyPins, pins, reason: reason);
      expect(
        [
          restored.curFrom,
          restored.curTo,
          restored.curAmount,
          restored.unitCategory,
        ],
        ['GBP', 'JPY', '5', 'mass'],
        reason: reason,
      );
    }
  });

  test("tag pins: Replace takes the backup's, Merge keeps both lists' "
      'pins', () async {
    const key = 'providers.pinnedTags';
    await SettingsRepo(source).setString(key, jsonEncode(['t/a', 't/b']));
    final plan = await config(
      source,
    ).prepareBackup(const BackupSelection(providers: false, secrets: false));
    final file = File('${root.path}/tag-pins.bbk');
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    for (final (mode, expected) in [
      (ImportMode.replace, ['t/a', 't/b']),
      (ImportMode.merge, ['t/c', 't/a', 't/b']),
    ]) {
      await SettingsRepo(target).setString(key, jsonEncode(['t/c', 't/a']));
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        mode: mode,
        resolveDestinations: approveBackupDestinations,
      );
      final raw = await SettingsRepo(target).getString(key);
      expect(jsonDecode(raw!), expected, reason: mode.name);
    }
  });

  test(
    'export and import report byte-weighted ordered scope progress',
    () async {
      await SettingsRepo(source).setString('ui.theme', 'dark');
      await ProviderRepo(source).upsertProvider(
        const Provider(
          id: 'progress-provider',
          name: 'Progress',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'progress-provider.key',
        ),
      );
      keys.values['progress-provider.key'] = 'secret';
      final sessions = SessionRepo(source);
      for (final id in ['first', 'second']) {
        await sessions.upsertSession(
          SessionRow(id: id, title: id, createdAt: 1, updatedAt: 2),
        );
        for (var i = 0; i < 6; i++) {
          await sessions.insertMessage(
            StoredMessage(
              id: '$id-$i',
              sessionId: id,
              createdAt: i,
              message: Message(
                role: Role.user,
                parts: [TextPart('$id ${List.filled(400, 'x').join()}')],
              ),
            ),
          );
        }
      }
      final attachment = await AttachmentStore(source).save(
        bytes: Uint8List.fromList(List.generate(300, (i) => i % 251)),
        mime: 'image/jpeg',
      );
      await DrawingsRepo(source).insert(
        Drawing(
          id: 'progress-drawing',
          sessionId: 'progress-draw',
          sessionTitle: 'Draw',
          prompt: 'image',
          modelRef: '',
          attachmentId: attachment,
          createdAt: 1,
          request: const {},
        ),
      );
      await CallRepo(source).upsertSessionRow(
        const CallSessionRow(
          id: 'progress-call',
          language: 'en',
          title: 'Call',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          secrets: true,
          chatIds: null,
          drawIds: null,
          callIds: null,
        ),
      );
      final file = File('${root.path}/progress.bbk');
      final exported = <BackupProgress>[];
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        chunkLimit: 1500,
        pieceSize: 256,
        iterations: 100000,
        onProgress: exported.add,
      );
      final header = await BackupV3.preview(file, 'Tr0ubad0ur&3');
      expect(
        (header['index'] as List)
            .where((chunk) => chunk['scope'] == 'chat:first')
            .length,
        greaterThan(1),
      );
      final exportingEvents = exported
          .where((event) => event.phase == BackupPhase.exporting)
          .toList();
      expect(exportingEvents.first.fraction, closeTo(.4, .000001));
      expect(exportingEvents.last.fraction, closeTo(.95, .000001));
      expect(
        exportingEvents.length,
        (header['index'] as List).fold<int>(
          0,
          (sum, chunk) => sum + (chunk['frames'] as int) + 1,
        ),
      );
      expect(
        exported
            .where((event) => event.phase == BackupPhase.preparing)
            .map((event) => event.fraction)
            .toSet()
            .length,
        greaterThan(5),
      );
      final totalPlaintext = (header['index'] as List).fold<int>(
        0,
        (sum, chunk) => sum + (chunk['size'] as int),
      );
      expect(exportingEvents.first.completedBytes, 0);
      expect(
        exportingEvents.every((event) => event.totalBytes == totalPlaintext),
        isTrue,
      );
      expect(exportingEvents.last.completedBytes, totalPlaintext);
      expect(exported.last.completedBytes, totalPlaintext);
      expect(exported.last.totalBytes, totalPlaintext);
      final counterStage = await BackupV3.stage(file, 'Tr0ubad0ur&3', root);
      final restorePlaintext = counterStage.entries.fold<int>(
        0,
        (sum, entry) => sum + entry.size,
      );
      final filePlaintext = counterStage.entries
          .where((entry) => entry.kind == 'attachment')
          .fold<int>(0, (sum, entry) => sum + entry.size);
      await counterStage.dispose();
      final imported = <BackupProgress>[];
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        onProgress: imported.add,
        resolveDestinations: approveBackupDestinations,
      );
      expect(
        imported
            .where((event) => event.phase == BackupPhase.checking)
            .last
            .fraction,
        .8,
      );
      expect(
        imported
            .firstWhere((event) => event.phase == BackupPhase.restoring)
            .fraction,
        .8,
      );
      expect(
        imported
            .firstWhere((event) => event.phase == BackupPhase.finishing)
            .fraction,
        .97,
      );
      final checking = imported
          .where((event) => event.phase == BackupPhase.checking)
          .toList();
      expect(checking.first.totalBytes, isNull);
      expect(checking.last.completedBytes, totalPlaintext);
      expect(checking.last.totalBytes, totalPlaintext);
      final restoring = imported
          .where((event) => event.phase == BackupPhase.restoring)
          .toList();
      expect(restoring.first.completedBytes, filePlaintext);
      expect(
        restoring.every((event) => event.totalBytes == restorePlaintext),
        isTrue,
      );
      expect(restoring.last.completedBytes, restorePlaintext);
      expect(imported.last.completedBytes, restorePlaintext);
      expect(imported.last.totalBytes, restorePlaintext);
      for (final events in [exportingEvents, checking, restoring]) {
        final completed = events.map((event) => event.completedBytes).toList();
        expect(completed, orderedEquals(completed.toList()..sort()));
        expect(
          events.every(
            (event) =>
                event.totalBytes == null ||
                event.completedBytes <= event.totalBytes!,
          ),
          isTrue,
        );
      }
      for (final (events, phase, first, last) in [
        (
          exported,
          BackupPhase.exporting,
          BackupPhase.preparing,
          BackupPhase.saving,
        ),
        (
          imported,
          BackupPhase.restoring,
          BackupPhase.checking,
          BackupPhase.finishing,
        ),
      ]) {
        expect(events.first.phase, first);
        expect(events.last.phase, last);
        expect(events.last.fraction, 1);
        final fractions = events.map((event) => event.fraction).toList();
        expect(fractions, orderedEquals(fractions.toList()..sort()));
        final scopes = events.where((event) => event.phase == phase).toList();
        final kinds = scopes.map((event) => event.kind).toList();
        expect(kinds.toSet().toList(), BackupKind.values);
        expect(
          kinds.map((kind) => kind!.index),
          orderedEquals(kinds.map((kind) => kind!.index).toList()..sort()),
        );
        for (final kind in [
          BackupKind.chat,
          BackupKind.drawing,
          BackupKind.call,
        ]) {
          final histories = scopes.where((event) => event.kind == kind);
          expect(histories.map((event) => event.total).toSet(), {
            kind == BackupKind.chat ? 2 : 1,
          });
          expect(
            histories.map((event) => event.current).toSet(),
            kind == BackupKind.chat ? {1, 2} : {1},
          );
        }
        expect(
          scopes
              .where((event) => event.kind == BackupKind.providers)
              .every((event) => event.includesKeys),
          isTrue,
        );
      }
      expect((await SessionRepo(target).messagesFor('first')).length, 6);
      final restoredDrawing = await DrawingsRepo(
        target,
      ).getById('progress-drawing');
      final restoredPath = await AttachmentStore(
        target,
      ).backingPath(restoredDrawing!.attachmentId);
      expect(
        await File(restoredPath!).readAsBytes(),
        List.generate(300, (i) => i % 251),
      );
    },
  );

  test(
    'keys-only selection keeps search preferences in the providers scope',
    () async {
      await SettingsRepo(source).setString('search.order', '["exa"]');
      await SettingsRepo(source).setString('ui.theme', 'dark');
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: false,
          secrets: true,
          chatIds: {},
          drawIds: {},
          callIds: {},
        ),
      );
      final file = File('${root.path}/keys-only.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        secrets: plan.secrets,
        iterations: 100000,
      );
      final header = await BackupV3.preview(file, 'Tr0ubad0ur&3');
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      expect(index.map((chunk) => chunk['scope']).toSet(), {'providers'});
      expect(header['sections']['settings'], isFalse);
      await SettingsRepo(target).setString('ui.theme', 'light');
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        scopes: {'providers'},
        mode: ImportMode.replace,
        resolveDestinations: approveBackupDestinations,
      );
      expect(await SettingsRepo(target).getString('search.order'), '["exa"]');
      expect(await SettingsRepo(target).getString('ui.theme'), 'light');
    },
  );

  for (final version in <Object?>[
    null,
    'unknown',
    1,
    ConfigService.exportVersion - 1,
    ConfigService.exportVersion + 1,
  ]) {
    test(
      'BDY3 refuses export version $version before restoring rows',
      () async {
        final file = File('${root.path}/unsupported.bbk');
        await BackupV3.write(
          file,
          passphrase: 'Tr0ubad0ur&3',
          iterations: 100000,
          header: {'exportVersion': ?version},
          entries: const Stream.empty(),
        );

        await expectLater(
          config(target).importBackup(
            file,
            'Tr0ubad0ur&3',
            target,
            resolveDestinations: approveBackupDestinations,
          ),
          throwsA(
            version is int && version > ConfigService.exportVersion
                ? isA<BackupNewerVersionException>()
                : isA<BackupFormatException>(),
          ),
        );
        expect(await ProviderRepo(target).allProviders(), isEmpty);
      },
    );
  }

  for (final contents in [
    'BDY1\u001aobsolete',
    '{"version":7,"payload":{}}',
    'not a backup',
  ]) {
    test('refuses a non-BDY3 file: ${contents.substring(0, 4)}', () async {
      final file = File('${root.path}/wrong.bbk');
      await file.writeAsString(contents);
      await expectLater(
        config(target).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<BackupFormatException>()),
      );
    });
  }

  test(
    'BDY3 restores a controller-persisted mask under a remapped id',
    () async {
      final fixture = DrawMaskFixture(source);
      addTearDown(fixture.dispose);
      final rows = await fixture.generate(candidates: 2);
      final originalId = rows.first.request['maskId'];
      expect(originalId, isA<String>());
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          chatIds: {},
          drawIds: null,
          callIds: {},
        ),
      );
      final file = File('${root.path}/draw-mask.bbk');
      await config(
        source,
      ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);

      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );

      final imported = await DrawingsRepo(target).all();
      expect(imported, hasLength(2));
      final drawing = imported.first;
      final restoredId = drawing.request['maskId'] as String;
      expect(restoredId, isNot(originalId));
      expect(imported.last.request['maskId'], restoredId);
      final restoredStore = AttachmentStore(target);
      expect(await restoredStore.bytesOf(restoredId), paintedMask);
      // The same owned bytes serve as both reference and mask. Each row
      // therefore owns two occurrences, not one deduplicated lease.
      expect(drawing.request['referenceIds'], contains(restoredId));
      expect((await restoredStore.metadata(restoredId))?.refCount, 4);
      expect(await restoredStore.recountReferences(), 0);
      final restored = DrawMaskFixture(target);
      addTearDown(restored.dispose);
      await restored.controller.openSession(drawing.sessionId);
      expect(
        restored.container
            .read(drawControllerProvider)
            .attempts
            .single
            .request
            .mask,
        paintedMask,
      );
    },
  );

  test(
    'full BDY3 round trip retains versions reasoning sources draw masks and audio',
    () async {
      final store = AttachmentStore(source);
      final ids = <String>[];
      for (final mime in [
        'image/png',
        'video/mp4',
        'audio/wav',
        'application/pdf',
        'application/octet-stream',
      ]) {
        ids.add(
          await store.save(
            bytes: Uint8List.fromList([1, 2, 3, ids.length]),
            mime: mime,
          ),
        );
      }
      final sessions = SessionRepo(source);
      await sessions.upsertSession(
        const SessionRow(id: 'chat', title: 'Chat', createdAt: 1, updatedAt: 2),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: 'message',
          sessionId: 'chat',
          createdAt: 2,
          message: Message(
            role: Role.assistant,
            parts: [
              const TextPart('answer [1]'),
              for (final id in ids)
                FilePart(id, 'application/octet-stream', '$id.dat'),
            ],
          ),
          reasoning: 'reasoning',
          searches: const [
            SearchEntry(query: 'query', ok: true, engine: 'exa'),
          ],
          citations: const {
            1: Citation(title: 'source', url: 'https://example.com'),
          },
          versions: const [
            StoredMessageVersion(text: 'first', reasoning: 'first reasoning'),
            StoredMessageVersion(
              text: 'second',
              reasoning: 'second reasoning',
              citations: {
                2: Citation(
                  title: 'version source',
                  url: 'https://example.org',
                ),
              },
            ),
          ],
          selectedVersion: 1,
        ),
      );
      await DrawingsRepo(source).insert(
        Drawing(
          id: 'draw',
          sessionId: 'drawing',
          sessionTitle: 'Drawing',
          prompt: 'edit',
          modelRef: 'p/m',
          attachmentId: ids[0],
          createdAt: 1,
          request: {
            'referenceIds': [ids[1]],
            'maskId': ids[2],
          },
        ),
      );
      await Directory('${root.path}/call_audio').create();
      await File('${root.path}/call_audio/turn.wav').writeAsBytes([9, 8, 7]);
      await CallRepo(source).upsertSessionRow(
        const CallSessionRow(
          id: 'call',
          language: 'en',
          title: 'Call',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      await CallRepo(source).upsertTurnRow(
        const CallTurnRow(
          id: 'turn',
          sessionId: 'call',
          role: 'user',
          content: 'hello',
          cancelled: false,
          seq: 0,
          createdAt: 1,
          audioPath: 'turn.wav',
        ),
      );
      await SettingsRepo(
        source,
      ).setString('notifications.history', 'private notification');
      await ProviderRepo(source).upsertProvider(
        const Provider(
          id: 'p',
          name: 'Provider',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'p.key',
          keyPreview: 'key',
        ),
      );
      keys.values['p.key'] = 'provider-secret';
      await SearchConfigRepo(
        SettingsRepo(source),
        keys,
      ).addKey('exa', 'search-secret');
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          secrets: true,
          chatIds: null,
          drawIds: null,
          callIds: null,
        ),
      );
      final file = File('${root.path}/backup.bbk');
      await config(
        source,
      ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
      await expectLater(
        config(target).importBackup(
          file,
          'wrong',
          target,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<WrongPassphrase>()),
      );
      expect(await SessionRepo(target).allSessions(), isEmpty);
      var reported = false;
      final result = await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        onComplete: (_) {
          expect(importStagingClean(root.path), isTrue);
          reported = true;
        },
        resolveDestinations: approveBackupDestinations,
      );
      expect(reported, isTrue);
      // Source and target share one keychain, so both keys are already there.
      expect(result.secrets, 0);
      expect(result.secretsUnchanged, 2);
      expect(
        await SearchConfigRepo(SettingsRepo(target), keys).keysFor('exa'),
        ['search-secret'],
      );
      expect(await ProviderRepo(target).allProviders(), hasLength(1));
      expect(
        await SettingsRepo(target).getString('notifications.history'),
        isNull,
      );
      final message = (await SessionRepo(target).messagesFor('chat')).single;
      expect(message.reasoning, 'reasoning');
      expect(message.searches.single.query, 'query');
      expect(message.citations[1]!.title, 'source');
      expect(message.selectedVersion, 1);
      expect(message.versions![1].citations[2]!.title, 'version source');
      final restoredStore = AttachmentStore(target);
      // Every file the message held, counted first, with its own bytes.
      final files = message.message.parts.whereType<FilePart>().toList();
      expect(files, hasLength(ids.length));
      expect(
        [for (final part in files) await restoredStore.bytesOf(part.fileId)],
        [
          for (var i = 0; i < ids.length; i++) [1, 2, 3, i],
        ],
      );
      final drawing = (await DrawingsRepo(target).all()).single;
      expect(await restoredStore.bytesOf(drawing.attachmentId), [1, 2, 3, 0]);
      expect(
        await restoredStore.bytesOf(
          (drawing.request['referenceIds'] as List).single as String,
        ),
        [1, 2, 3, 1],
      );
      expect(await restoredStore.bytesOf(drawing.request['maskId'] as String), [
        1,
        2,
        3,
        2,
      ]);
      final audio = (await CallRepo(target).allTurnRows()).single.audioPath;
      expect(await File('${root.path}/call_audio/$audio').readAsBytes(), [
        9,
        8,
        7,
      ]);
      expect(await restoredStore.recountReferences(), 0);
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      expect(
        Directory('${root.path}/call_audio').listSync(),
        hasLength(2),
        reason: 'The original source audio and one restored recording remain',
      );
    },
  );

  test('tampered entry changes no database and leaves no staging', () async {
    final file = File('${root.path}/backup.bbk');
    final plan = await config(source).prepareBackup(const BackupSelection());
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    final bytes = await file.readAsBytes();
    bytes[bytes.length - 18] ^= 1;
    await file.writeAsBytes(bytes);
    await expectLater(
      config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      ),
      throwsA(isA<BackupCorruptException>()),
    );
    expect(await ProviderRepo(target).allProviders(), isEmpty);
    expect(importStagingClean(root.path), isTrue);
  });

  test('startup removes a leftover decrypted staging directory', () async {
    final directory = await Directory(
      '${root.path}/import_staging/interrupted',
    ).create(recursive: true);
    await File('${directory.path}/private').writeAsString('private');
    await clearImportStaging(supportDirectory: root);
    expect(await directory.parent.exists(), isFalse);
  });

  test('text-only removes attachments from only its selected chat', () async {
    final attachment = await AttachmentStore(
      source,
    ).save(bytes: Uint8List.fromList([4, 5]), mime: 'image/png');
    final sessions = SessionRepo(source);
    for (final id in ['text', 'full']) {
      await sessions.upsertSession(
        SessionRow(id: id, title: id, createdAt: 1, updatedAt: 2),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: '$id-message',
          sessionId: id,
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: [TextPart(id), ImagePart(attachment)],
          ),
        ),
      );
    }
    final plan = await config(source).prepareBackup(
      const BackupSelection(chatIds: null, textOnly: {'chat:text'}),
    );
    final file = File('${root.path}/text.bbk');
    await config(
      source,
    ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );
    expect(
      (await SessionRepo(
        target,
      ).messagesFor('text')).single.message.parts.whereType<ImagePart>(),
      isEmpty,
    );
    final part = (await SessionRepo(
      target,
    ).messagesFor('full')).single.message.parts.whereType<ImagePart>().single;
    expect(await AttachmentStore(target).bytesOf(part.fileId), [4, 5]);
  });

  test(
    'shared attachment retains one reference for every restored message',
    () async {
      final attachment = await AttachmentStore(
        source,
      ).save(bytes: Uint8List.fromList([3, 4]), mime: 'image/png');
      final sessions = SessionRepo(source);
      await sessions.upsertSession(
        const SessionRow(
          id: 'shared',
          title: 'Shared',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      for (var index = 0; index < 2; index++) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'shared-$index',
            sessionId: 'shared',
            message: Message(role: Role.user, parts: [ImagePart(attachment)]),
            createdAt: index,
          ),
        );
      }
      final plan = await config(
        source,
      ).prepareBackup(const BackupSelection(chatIds: {'shared'}));
      final file = File('${root.path}/shared.bbk');
      await config(
        source,
      ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final ids = await SessionRepo(target).attachmentIdsFor('shared');
      expect(ids, hasLength(2));
      final restored = AttachmentStore(target);
      expect((await restored.metadata(ids.first))!.refCount, 2);
      await restored.decRef(ids.first);
      expect(await restored.bytesOf(ids.last), [3, 4]);
    },
  );

  test(
    'selected chat restores a shared file from another scope without restoring that scope',
    () async {
      final attachment = await AttachmentStore(
        source,
      ).save(bytes: Uint8List.fromList([3, 4, 5]), mime: 'image/png');
      final sessions = SessionRepo(source);
      for (final id in ['one', 'two']) {
        await sessions.upsertSession(
          SessionRow(id: id, title: id, createdAt: 1, updatedAt: 2),
        );
        await sessions.insertMessage(
          StoredMessage(
            id: 'message-$id',
            sessionId: id,
            message: Message(
              role: Role.user,
              parts: [TextPart('Hello $id'), ImagePart(attachment)],
            ),
            createdAt: 1,
          ),
        );
      }
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: {'one', 'two'},
        ),
      );
      final file = File('${root.path}/selected-shared.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        iterations: 100000,
      );
      final header = await BackupV3.preview(file, 'Tr0ubad0ur&3');
      final index = (header['index'] as List).cast<Map<String, dynamic>>();
      expect(index.expand((chunk) => chunk['files'] as List), hasLength(1));
      final owner =
          index.singleWhere(
                (chunk) => (chunk['files'] as List).isNotEmpty,
              )['scope']
              as String;
      final selected = owner == 'chat:one' ? 'two' : 'one';
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        scopes: {'chat:$selected'},
        resolveDestinations: approveBackupDestinations,
      );
      expect((await SessionRepo(target).allSessions()).map((s) => s.id), [
        selected,
      ]);
      final ids = await SessionRepo(target).attachmentIdsFor(selected);
      expect(ids, hasLength(1));
      expect(await AttachmentStore(target).bytesOf(ids.single), [3, 4, 5]);
      expect(
        (await SessionRepo(target).messagesFor(selected)).single.message.text,
        'Hello $selected',
      );
    },
  );

  test(
    'planner splits a real chat at turn boundaries and import reassembles every turn',
    () async {
      final sessions = SessionRepo(source);
      await sessions.upsertSession(
        const SessionRow(
          id: 'split',
          title: 'Split',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      for (var i = 0; i < 4; i++) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'turn-$i',
            sessionId: 'split',
            message: Message(
              role: Role.user,
              parts: [TextPart('Turn $i ${List.filled(100, 'x').join()}')],
            ),
            createdAt: i,
          ),
        );
      }
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          providers: false,
          settings: false,
          chatIds: {'split'},
        ),
      );
      final scoped = await plan.entries.single.materialize();
      final records = scoped.records!;
      expect(records, hasLength(4));
      final limit =
          utf8.encode(jsonEncode(scoped.jsonHeader)).length +
          records
              .map((record) => record.jsonLength)
              .reduce((a, b) => a > b ? a : b);
      final file = File('${root.path}/split.bbk');
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: plan.header,
        entries: Stream.fromIterable(plan.entries),
        chunkLimit: limit,
        iterations: 100000,
      );
      final index =
          ((await BackupV3.preview(file, 'Tr0ubad0ur&3'))['index'] as List)
              .cast<Map<String, dynamic>>();
      expect(index.length, greaterThan(1));
      expect(index.every((chunk) => (chunk['size'] as int) <= limit), isTrue);
      expect(index.expand((chunk) => chunk['records'] as List), hasLength(4));
      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );
      final messages = await SessionRepo(target).messagesFor('split');
      expect(messages, hasLength(4));
      expect(messages.map((m) => m.message.text), [
        for (var i = 0; i < 4; i++) 'Turn $i ${List.filled(100, 'x').join()}',
      ]);
    },
  );

  test(
    'text-only drawing retains its prompt without any attachment bytes',
    () async {
      final attachment = await AttachmentStore(
        source,
      ).save(bytes: Uint8List.fromList([8, 5, 3]), mime: 'image/png');
      await DrawingsRepo(source).insert(
        Drawing(
          id: 'text-drawing',
          sessionId: 'text-session',
          sessionTitle: 'Text drawing',
          prompt: 'Keep this prompt',
          modelRef: 'provider/model',
          attachmentId: attachment,
          createdAt: 1,
          request: {
            'referenceIds': [attachment],
            'maskId': attachment,
          },
        ),
      );
      final plan = await config(source).prepareBackup(
        const BackupSelection(
          drawIds: {'text-session'},
          textOnly: {'drawing:text-session'},
        ),
      );
      expect(
        plan.entries.where((entry) => entry.kind == 'attachment'),
        isEmpty,
      );
      final file = File('${root.path}/text-drawing.bbk');
      await config(
        source,
      ).exportBackup(file, plan, 'Tr0ubad0ur&3', iterations: 100000);
      await target.customStatement('PRAGMA foreign_keys = ON');

      await config(target).importBackup(
        file,
        'Tr0ubad0ur&3',
        target,
        resolveDestinations: approveBackupDestinations,
      );

      final drawing = (await DrawingsRepo(target).all()).single;
      expect(drawing.prompt, 'Keep this prompt');
      expect(drawing.request.containsKey('referenceIds'), isFalse);
      expect(drawing.request.containsKey('maskId'), isFalse);
      expect(
        await AttachmentStore(target).bytesOf(drawing.attachmentId),
        isNull,
      );
      expect(
        await target.customSelect('PRAGMA foreign_key_check').get(),
        isEmpty,
      );
    },
  );

  test(
    'a malformed last entry rolls back earlier database and file writes',
    () async {
      final file = File('${root.path}/invalid.bbk');
      final settings = utf8.encode(
        jsonEncode({
          'settings': {'test.value': 'changed'},
        }),
      );
      final malformed = utf8.encode(
        jsonEncode({
          'sessions': [
            {'id': 42},
          ],
        }),
      );
      await BackupV3.write(
        file,
        passphrase: 'Tr0ubad0ur&3',
        header: const {'exportVersion': 8},
        entries: Stream.fromIterable([
          BackupEntry.bytes('settings', 'settings', settings),
          BackupEntry.bytes('file', 'attachment', [1, 2, 3]),
          BackupEntry.bytes('bad', 'chat', malformed),
        ]),
        iterations: 100000,
      );
      await expectLater(
        config(target).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          resolveDestinations: approveBackupDestinations,
        ),
        throwsA(isA<TypeError>()),
      );
      expect(await SettingsRepo(target).getString('test.value'), isNull);
      expect(await target.select(target.attachments).get(), isEmpty);
      expect(Directory('${root.path}/attachments').listSync(), isEmpty);
      expect(importStagingClean(root.path), isTrue);
    },
  );
}
