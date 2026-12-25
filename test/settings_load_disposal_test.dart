import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Holds the read of [gatedKey] until [release] completes, and records every
/// key read.
class _GatedSettings extends SettingsRepo {
  _GatedSettings(super.db, this.gatedKey);

  final String gatedKey;
  final reached = Completer<void>();
  final release = Completer<void>();
  final reads = <String>[];

  Future<T> _read<T>(String key, Future<T> Function() read) async {
    reads.add(key);
    if (key == gatedKey) {
      reached.complete();
      await release.future;
    }
    return read();
  }

  @override
  Future<String?> getString(String key) =>
      _read(key, () => super.getString(key));

  @override
  Future<bool?> getBool(String key) => _read(key, () => super.getBool(key));

  @override
  Future<double?> getDouble(String key) =>
      _read(key, () => super.getDouble(key));

  @override
  Future<int?> getInt(String key) => _read(key, () => super.getInt(key));
}

/// CHAT-30: a controller that starts loading its remembered settings when
/// first read can be disposed before the reads finish (the provider scope is
/// replaced after Delete all data or a restore, closing the database). The
/// load then stops without an uncaught error; a read the closed database
/// fails is logged.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final loads = <(String, String, String, void Function(ProviderContainer))>[
    ('Chat', 'chat', 'chat.temperature', (c) => c.read(chatControllerProvider)),
    ('Draw', 'draw', 'draw.aspectRatio', (c) => c.read(drawControllerProvider)),
    ('Call hints', 'call', 'call.hints', (c) => c.read(callHintsProvider)),
    // CHAT-53 line 2: Chat's read-aloud controller loads auto-read too.
    (
      'Voice auto-read',
      'voice',
      'voice.tts.autoRead',
      (c) => c.read(voiceStatusProvider),
    ),
  ];

  for (final (name, tag, key, start) in loads) {
    for (final closeDatabase in [false, true]) {
      test('$name settings load ends quietly when disposed mid-read '
          '(database ${closeDatabase ? 'closed' : 'open'})', () async {
        final logs = <String>[];
        final previousPrint = debugPrint;
        debugPrint = (message, {wrapWidth}) => logs.add(message ?? '');
        addTearDown(() => debugPrint = previousPrint);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(() async {
          if (!closeDatabase) await db.close();
        });
        // A saved value, so a load that went on would also write state.
        final saved = switch (key) {
          'call.hints' => 'false',
          'voice.tts.autoRead' => 'true',
          _ => '1',
        };
        await SettingsRepo(db).setString(key, saved);
        final settings = _GatedSettings(db, key);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            settingsRepoProvider.overrideWithValue(settings),
          ],
        );
        start(container);
        await settings.reached.future;

        container.dispose();
        if (closeDatabase) await db.close();
        settings.release.complete();
        await pumpEventQueue();

        final loadReads = settings.reads.where((r) => r.startsWith('$tag.'));
        expect(
          loadReads,
          equals([key]),
          reason: 'the load reads nothing more once disposed',
        );
        expect(
          logs.where((line) => line.contains('[$tag] ERROR')),
          closeDatabase ? hasLength(1) : isEmpty,
          reason: 'the read the closed database failed is logged',
        );
      });
    }
  }
}
