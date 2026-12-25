import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// PLAT-25 line 1: Android's runner owes Dart every file it handed over until
/// Dart tells it `fileTaken` with the copy's path, so a file Dart queued
/// behind one it shows is handed over again when Android re-creates the
/// activity (and its engine, with Dart's queue). SHARE-KILLED B (owner,
/// 2026-11-29): Dart tells it only once the file's Import confirmation or
/// Restore page ends (imported, cancelled or closed), not as an importer
/// takes it to open them, so a file whose confirmation was open when Android
/// ended Buddy is shown again; Dart also tells it as it drops a file unshown.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('incoming_file');
  late AppDatabase db;
  late ProviderContainer container;
  late List<MethodCall> told;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    incomingStartupPaths.clear();
    told = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'getPendingFile') told.add(call);
          return null;
        });
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    container.dispose();
    await db.close();
  });

  Future<void> nativeSays(String method, [Object? argument]) async {
    final replied = Completer<void>();
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'incoming_file',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, argument),
          ),
          (_) => replied.complete(),
        );
    await replied.future;
  }

  Future<void> turns() async {
    for (var i = 0; i < 20; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  List<Object?> taken() => [
    for (final call in told)
      if (call.method == 'fileTaken') call.arguments,
  ];

  test('a Share queued behind a shown backup stays owed until its own '
      'confirmation ends (Android)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const backup = '/cache/incoming/backup.bbk';
    const agent = '/cache/incoming/Tutor.bs';
    container.read(incomingFileProvider);
    await turns();
    await nativeSays('openFile', backup);
    await turns();
    expect(container.read(incomingFileProvider)?.path, backup);
    // Shown, but waiting (a backup runs): not yet taken.
    expect(taken(), isEmpty);
    // Restore takes it (app.dart) and stays open: still owed, so Android
    // ending Buddy now brings it back (SHARE-KILLED B).
    container.read(incomingFileProvider.notifier).take();
    await turns();
    expect(taken(), isEmpty);
    // A Share while Restore shows waits in Dart's queue, still owed.
    await nativeSays('openFile', agent);
    await turns();
    expect(container.read(incomingFileProvider)?.path, backup);
    expect(taken(), isEmpty);
    // Restore closes; the agent's import confirmation opens.
    container.read(incomingFileProvider.notifier).consume();
    await turns();
    expect(container.read(incomingFileProvider)?.path, agent);
    expect(taken(), [backup]);
    container.read(incomingFileProvider.notifier).take();
    await turns();
    expect(taken(), [backup]);
    // The user answers it.
    container.read(incomingFileProvider.notifier).consume();
    await turns();
    expect(taken(), [backup, agent]);
  });

  test('SHARE-KILLED B: a page that ends before the importer does tells the '
      'runner once, and only for the file it took (Android)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const backup = '/cache/incoming/b1/backup.bbk';
    container.read(incomingFileProvider);
    await turns();
    // A picked copy, a computer's file or one no importer took: never told.
    answerIncomingFile('/cache/incoming/picked/p1/other.bbk');
    answerIncomingFile(backup);
    await turns();
    expect(taken(), isEmpty);
    await nativeSays('openFile', backup);
    await turns();
    container.read(incomingFileProvider.notifier).take();
    await turns();
    expect(taken(), isEmpty);
    // Restore restored it (or closed) while Back up & restore stays open.
    answerIncomingFile(backup);
    await turns();
    expect(taken(), [backup]);
    // Back up & restore closes later: not told again.
    answerIncomingFile(backup);
    container.read(incomingFileProvider.notifier).consume();
    await turns();
    expect(taken(), [backup]);
  });

  test('a copy Dart drops unshown is no longer owed (Android)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const odd = '/cache/incoming/notes.xyz';
    container.read(incomingFileProvider);
    await turns();
    await nativeSays('openFile', odd);
    await turns();
    expect(container.read(incomingFileProvider), isNull);
    expect(taken(), [odd]);
  });

  test('only Android\'s runner is told (iOS)', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const backup = '/inbox/backup.bbk';
    container.read(incomingFileProvider);
    await turns();
    await nativeSays('openFile', backup);
    await turns();
    expect(container.read(incomingFileProvider)?.path, backup);
    container.read(incomingFileProvider.notifier).consume();
    await turns();
    expect(taken(), isEmpty);
  });
}
