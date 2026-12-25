import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/call/call_turn_audio_io.dart';
import 'package:buddy/features/call/turn_audio_store.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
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

class _CountingCalls extends CallRepo {
  _CountingCalls(super.db);
  int allReads = 0;
  int sessionReads = 0;
  int sessionRows = 0;
  @override
  Future<Set<String>> audioPaths() {
    allReads++;
    return super.audioPaths();
  }

  @override
  Future<CallTurnRow?> turnRowById(String id) async {
    sessionReads++;
    final row = await super.turnRowById(id);
    if (row != null) sessionRows++;
    return row;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late PathProviderPlatform previous;
  ConfigService config(AppDatabase db, [CallRepo? calls]) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    null,
    null,
    calls ?? CallRepo(db),
  );
  setUp(() async {
    root = await Directory.systemTemp.createTemp('fix2-backup-');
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

  Future<File> export(ConfigService service, BackupSelection selection) async {
    final plan = await service.prepareBackup(selection);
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

  Future<void> seed(
    AppDatabase db,
    String id, {
    String? audio,
    bool local = false,
  }) async {
    await CallRepo(db).upsertSessionRow(
      CallSessionRow(
        id: id,
        language: 'en',
        title: local ? 'Local title' : 'Backup title',
        createdAt: 1,
        updatedAt: local ? 9 : 2,
      ),
    );
    await CallRepo(db).upsertTurnRow(
      CallTurnRow(
        id: 'turn-$id',
        sessionId: id,
        role: 'user',
        content: 'Hello $id',
        cancelled: false,
        seq: 0,
        createdAt: 1,
        audioPath: audio,
        grammarScore: local ? 98 : null,
        grammarAlternatives: local ? '{"reviewed":true}' : null,
      ),
    );
  }

  test('full backup repairs missing and empty local call recordings', () async {
    final bytes = wavFromPcm16(Uint8List.fromList([1, 0, 2, 0]));
    final clip = File('${root.path}/call_audio/original.wav');
    await clip.parent.create(recursive: true);
    await clip.writeAsBytes(bytes);
    for (final id in ['missing', 'empty']) {
      await seed(source, id, audio: 'original.wav');
      await seed(target, id, audio: '$id.wav', local: true);
    }
    await File('${root.path}/call_audio/empty.wav').writeAsBytes([]);
    final file = await export(
      config(source),
      const BackupSelection(
        providers: false,
        settings: false,
        chatIds: {},
        callIds: null,
      ),
    );
    await clip.delete();
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      resolveDestinations: approveBackupDestinations,
    );
    for (final id in ['missing', 'empty']) {
      final turn = (await CallRepo(target).turnRowsFor(id)).single;
      expect(turn.audioPath, isNot('$id.wav'));
      expect(await readTurnAudioBytes(turn.audioPath!), bytes);
      expect(turn.grammarScore, 98);
    }
  });

  for (final existing in [false, true]) {
    test(
      'multi-call restore reads only each incoming transcript (existing=$existing)',
      () async {
        const count = 8;
        for (var i = 0; i < count; i++) {
          await seed(source, 'call-$i');
          if (existing) {
            await seed(target, 'call-$i', audio: 'local-$i.wav', local: true);
          }
        }
        final file = await export(
          config(source),
          const BackupSelection(
            providers: false,
            settings: false,
            chatIds: {},
            callIds: null,
          ),
        );
        final calls = _CountingCalls(target);
        final result = await config(target, calls).importBackup(
          file,
          'Tr0ubad0ur&3',
          target,
          resolveDestinations: approveBackupDestinations,
        );
        // The summary counts calls the restore adds or changes; an existing
        // call keeps its own turns and audio, so it is unchanged.
        expect(result.callSessions, existing ? 0 : count);
        expect(
          calls.allReads,
          2,
          reason: 'only pre/post-commit audio cleanup scans',
        );
        expect(calls.sessionReads, count);
        expect(calls.sessionRows, existing ? count : 0);
        final turn = (await calls.turnRowsFor('call-7')).single;
        expect(turn.content, 'Hello call-7');
        if (existing) {
          expect(turn.audioPath, 'local-7.wav');
          expect(turn.grammarScore, 98);
          expect(turn.grammarAlternatives, '{"reviewed":true}');
          expect((await calls.sessionById('call-7'))!.title, 'Local title');
        }
      },
    );
  }

  test(
    'Merge round trip retains seven Weather pins and the unpinned slot',
    () async {
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(source)],
      );
      addTearDown(container.dispose);
      final recents = container.read(recentCitiesProvider.notifier);
      await recents.ready;
      for (var i = 0; i < 7; i++) {
        final city = GeoCity(
          name: 'City $i',
          lat: i.toDouble(),
          lon: 1,
          countryCode: 'US',
        );
        await recents.record(city);
        await recents.togglePin(city);
      }
      const unpinned = GeoCity(
        name: 'Recent place',
        lat: 8,
        lon: 1,
        countryCode: 'US',
      );
      await recents.record(unpinned);
      final before = container.read(recentCitiesProvider);
      expect(before, hasLength(8));
      final service = ConfigService(
        ProviderRepo(source),
        SessionRepo(source),
        DrawingsRepo(source),
        AttachmentStore(source),
        null,
        container.read(settingsRepoProvider),
      );
      final file = await export(
        service,
        const BackupSelection(providers: false, chatIds: {}),
      );
      await service.importBackup(
        file,
        'Tr0ubad0ur&3',
        source,
        resolveDestinations: approveBackupDestinations,
      );
      final restarted = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(source)],
      );
      addTearDown(restarted.dispose);
      final restored = restarted.read(recentCitiesProvider.notifier);
      await restored.ready;
      final after = restarted.read(recentCitiesProvider);
      expect(after.map((city) => city.name), before.map((city) => city.name));
      expect(after.where(restored.isPinned), hasLength(7));
      final pins =
          jsonDecode(
                (await container
                    .read(settingsRepoProvider)
                    .getString('weather.recentCities.pinned'))!,
              )
              as List;
      expect(pins, hasLength(7));
    },
  );
}
