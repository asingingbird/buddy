import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  late ProviderContainer container;
  late TargetPlatform? previousPlatform;
  setUp(() async {
    previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = await Directory.systemTemp.createTemp('incoming-original-');
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    incomingStartupPaths.clear();
  });
  tearDown(() async {
    debugDefaultTargetPlatformOverride = previousPlatform;
    container.dispose();
    incomingStartupPaths.clear();
    await db.close();
    await root.delete(recursive: true);
  });

  test(
    'large desktop incoming backup is routed in place without a second copy',
    () async {
      final file = File('${root.path}/large.BBK');
      final output = await file.open(mode: FileMode.write);
      await output.truncate(129 * 1024 * 1024);
      await output.close();
      incomingStartupPaths.add(file.path);
      container.read(incomingFileProvider);
      for (
        var turn = 0;
        turn < 100 && container.read(incomingFileProvider) == null;
        turn++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(container.read(incomingFileProvider), (
        path: file.absolute.path,
        kind: IncomingFileKind.backup,
      ));
      container.read(incomingFileProvider.notifier).consume();
      await deleteIncomingCopy(file.path);
      expect(await file.length(), 129 * 1024 * 1024);
      expect(root.listSync().single.path, file.path);
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );

  test(
    'unreadable desktop incoming file produces a user-facing notification',
    () async {
      incomingStartupPaths.add('${root.path}/missing.bbk');
      container.read(incomingFileProvider);
      for (
        var turn = 0;
        turn < 100 && container.read(notificationServiceProvider).isEmpty;
        turn++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(container.read(incomingFileProvider), isNull);
      final notice = container.read(notificationServiceProvider).single;
      expect(notice.level, NotificationLevel.error);
      expect(notice.message, contains("Couldn't open that file"));
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );

  // What Buddy opens, MCP servers included since a .bs can hold one
  // (owner, 2026-11-28, DATA-64.2 A).
  const refusedPdf =
      "Buddy can't open .pdf files. It opens Buddy agents, skills, MCP "
      'servers and backups.';
  const refusedNoExtension =
      "Buddy can't open this file. It opens Buddy agents, skills, MCP "
      'servers and backups.';

  test('DATA-64.2 A: a refusal names MCP servers among what Buddy opens, '
      'in English and Chinese, with and without an extension', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(en.incomingFileRefused('.pdf'), refusedPdf);
    expect(en.incomingFileRefusedNoExtension, refusedNoExtension);
    expect(
      zh.incomingFileRefused('.pdf'),
      'Buddy 无法打开 .pdf 文件，只能打开 Buddy 智能体、技能、MCP 服务器和备份。',
    );
    expect(
      zh.incomingFileRefusedNoExtension,
      'Buddy 无法打开此文件，只能打开 Buddy 智能体、技能、MCP 服务器和备份。',
    );
  });

  NotificationToast? toast() =>
      container.read(notificationServiceProvider.notifier).pendingToast;

  // What the Android and iOS runners say about a file they don't hand over.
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

  void expectUnsavedWarning(String message) {
    expect(toast()?.notice.message, message);
    expect(toast()!.notice.level, NotificationLevel.warning);
    expect(toast()!.saved, isFalse);
    expect(container.read(notificationServiceProvider), isEmpty);
    expect(container.read(incomingFileProvider), isNull);
  }

  test(
    'a desktop file Buddy does not open is named by its extension, unsaved',
    () async {
      final notes = File('${root.path}/notes.PDF')..writeAsStringSync('%PDF');
      final agent = File('${root.path}/Helper.bs')..writeAsStringSync('{}');
      incomingStartupPaths.addAll([notes.path, agent.path]);
      container.read(incomingFileProvider);
      for (
        var turn = 0;
        turn < 100 && container.read(incomingFileProvider) == null;
        turn++
      ) {
        await Future<void>.delayed(Duration.zero);
      }
      // The refused file leaves the queue; the next one is still offered.
      final offered = container.read(incomingFileProvider);
      container.read(incomingFileProvider.notifier).consume();
      expect(offered?.path, agent.absolute.path);
      expect(toast()?.notice.message, refusedPdf);
      expect(toast()!.notice.level, NotificationLevel.warning);
      expect(toast()!.saved, isFalse);
      expect(container.read(notificationServiceProvider), isEmpty);
      expect(notes.existsSync(), isTrue);
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );

  test('a refused file without an extension gets its own sentence', () async {
    incomingStartupPaths.add('${root.path}/README');
    container.read(incomingFileProvider);
    for (var turn = 0; turn < 100 && toast() == null; turn++) {
      await Future<void>.delayed(Duration.zero);
    }
    expectUnsavedWarning(refusedNoExtension);
    // Android passes a provider's display name, which may be missing, have
    // no dot, or only look like it has an extension.
    for (final name in [
      null,
      '',
      'Buddy backup',
      '.bashrc',
      'notes.',
      'Q3 report v1.5 final',
    ]) {
      container.read(notificationServiceProvider.notifier).hideToast();
      await nativeSays('fileRefused', name);
      expectUnsavedWarning(refusedNoExtension);
    }
  }, skip: Platform.isAndroid || Platform.isIOS);

  /// Waits, up to two seconds, for the queue to offer a file.
  Future<IncomingFile?> offered() async {
    final deadline = DateTime.now().add(const Duration(seconds: 2));
    while (container.read(incomingFileProvider) == null &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    return container.read(incomingFileProvider);
  }

  test(
    'a desktop .json goes to Agents → Import, which decides what it holds',
    () async {
      final json = File('${root.path}/Tutor.JSON')..writeAsStringSync('{}');
      incomingStartupPaths.add(json.path);
      container.read(incomingFileProvider);
      expect(await offered(), (
        path: json.absolute.path,
        kind: IncomingFileKind.agentOrSkill,
      ));
      expect(toast(), isNull);
      container.read(incomingFileProvider.notifier).consume();
    },
    skip: Platform.isAndroid || Platform.isIOS,
  );

  test('a computer opens a file without a Buddy extension as a backup by its '
      'first bytes, as Android does, and refuses any other', () async {
    // A browser or chat app may drop a backup's .bbk, or rename it.
    final notes = File('${root.path}/Family notes')
      ..writeAsStringSync('Milk, eggs');
    final backup = File('${root.path}/Family backup')
      ..writeAsBytesSync([0x42, 0x44, 0x59, 0x33, 0x1a, 0x10, 0, 0, 0]);
    final older = File('${root.path}/Old backup.dat')
      ..writeAsStringSync('BDY2');
    incomingStartupPaths.addAll([notes.path, backup.path, older.path]);
    container.read(incomingFileProvider);
    expect(await offered(), (
      path: backup.absolute.path,
      kind: IncomingFileKind.backup,
    ));
    expect(toast()?.notice.message, refusedNoExtension);
    expect(toast()!.notice.level, NotificationLevel.warning);
    expect(notes.existsSync(), isTrue);
    // Any container version, as for a .bbk: Restore says an older format
    // isn't supported.
    container.read(incomingFileProvider.notifier).consume();
    expect(await offered(), (
      path: older.absolute.path,
      kind: IncomingFileKind.backup,
    ));
    container.read(incomingFileProvider.notifier).consume();
  }, skip: Platform.isAndroid || Platform.isIOS);

  test('a refusal names only a short letters-or-digits extension, so a sender '
      "can't write into the sentence", () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    container.read(incomingFileProvider);
    await Future<void>.delayed(Duration.zero);
    for (final (name, message) in [
      ('Notes.ABCDEFGHIJ', refusedPdf.replaceFirst('.pdf', '.abcdefghij')),
      ('Archive.7z', refusedPdf.replaceFirst('.pdf', '.7z')),
      // Sender-chosen names: a long run, a right-to-left override that
      // would reorder Buddy's sentence, and other punctuation.
      ('x.${'a' * 120}', refusedNoExtension),
      ('invoice.\u202Efdp', refusedNoExtension),
      ('Notes.ABCDEFGHIJK', refusedNoExtension),
      ('song.mp3?x=1', refusedNoExtension),
    ]) {
      container.read(notificationServiceProvider.notifier).hideToast();
      await nativeSays('fileRefused', name);
      expectUnsavedWarning(message);
    }
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    test(
      'a file $platform refuses is named by its extension, unsaved',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        container.read(incomingFileProvider);
        await Future<void>.delayed(Duration.zero);
        await nativeSays('fileRefused', 'Meeting Notes.PDF');
        expectUnsavedWarning(refusedPdf);
      },
    );

    test(
      'a file $platform cannot read shows the open failure, unsaved',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        container.read(incomingFileProvider);
        await Future<void>.delayed(Duration.zero);
        await nativeSays('fileOpenFailed');
        expectUnsavedWarning(
          "Couldn't open that file. Check that it still exists and that "
          'Buddy can read it.',
        );
      },
    );

    test('on $platform a launch argument opens and deletes nothing', () async {
      // Any Android app can start Buddy with `dart_entrypoint_args` naming a
      // file only Buddy can write, such as an installed voice's tokens.txt.
      final tokens = File('${root.path}/files/speech_models/kokoro/tokens.txt')
        ..createSync(recursive: true);
      incomingStartupPaths.add(tokens.path);
      debugDefaultTargetPlatformOverride = platform;
      container.read(incomingFileProvider);
      for (var turn = 0; turn < 100; turn++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(container.read(incomingFileProvider), isNull);
      expect(toast(), isNull);
      expect(tokens.existsSync(), isTrue);
    });
  }

  test('a named phone copy goes with its own folder, and only that', () async {
    final inbox = Directory('${root.path}/incoming');
    final named = File('${inbox.path}/buddy-import-1f2e/Tone.md')
      ..createSync(recursive: true);
    final generated = File('${inbox.path}/buddy-import-42.bbk')..createSync();
    final shared = File('${inbox.path}/C0FFEE/notes.txt')
      ..createSync(recursive: true);
    File('${shared.parent.path}/other.txt').createSync();
    await deleteInboxCopy(named.path);
    await deleteInboxCopy(generated.path);
    await deleteInboxCopy(shared.path);
    // A folder holding anything else stays, as does the inbox itself.
    expect(
      inbox.listSync(recursive: true).map((e) => e.path).toList()..sort(),
      ['${inbox.path}/C0FFEE', '${inbox.path}/C0FFEE/other.txt'],
    );
  });

  test('a picked copy goes too, with its own folder, and only that', () async {
    // REG-247 line 25: Android copies the files the user picks into
    // incoming/picked, out of the launch sweep's way.
    final picked = Directory('${root.path}/incoming/picked');
    final named = File('${picked.path}/buddy-import-9a/Sicherung.bbk')
      ..createSync(recursive: true);
    final generated = File('${picked.path}/buddy-import-7.bbk')..createSync();
    final elsewhere = File('${root.path}/picked/buddy-import-8/old.bbk')
      ..createSync(recursive: true);
    await deleteInboxCopy(named.path);
    await deleteInboxCopy(generated.path);
    await deleteInboxCopy(elsewhere.path);
    expect(picked.listSync(), isEmpty);
    expect(elsewhere.existsSync(), isTrue, reason: 'not the inbox');
  });

  test('an inbox delete leaves every file outside the inbox', () async {
    final inbox = Directory('${root.path}/incoming')..createSync();
    final outside = [
      File('${root.path}/files/speech_models/kokoro/tokens.txt'),
      File('${root.path}/Download/notes.md'),
      File('${root.path}/incoming-old/backup.bbk'),
      File('${inbox.path}/a/b/deep.md'),
    ];
    for (final file in outside) {
      file.createSync(recursive: true);
    }
    for (final file in [
      ...outside,
      // Nor is a path that only passes through the inbox.
      File('${inbox.path}/../files/speech_models/kokoro/tokens.txt'),
      File('${inbox.path}/x/../../Download/notes.md'),
    ]) {
      await deleteInboxCopy(file.path);
    }
    for (final file in outside) {
      expect(file.existsSync(), isTrue, reason: file.path);
    }
  });
}
