import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/open_location.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:buddy/ui/widgets/save_image_action.dart';
import 'package:buddy/ui/widgets/save_location.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A save dialog that records the folder it opened in and answers with the
/// next of [answers] (null: the user backed out).
class _SaveDialog extends FileSelectorPlatform {
  final opened = <String?>[];
  final answers = <String?>[];

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    opened.add(options.initialDirectory);
    final path = answers.removeAt(0);
    return path == null ? null : FileSaveLocation(path);
  }
}

/// Owner, 2026-11-22: once the user has chosen a folder in a save dialog,
/// Buddy remembers it and the next save dialog opens there.
void main() {
  late AppDatabase db;
  late SettingsRepo settings;
  late _SaveDialog dialog;
  late Directory root;
  late FileSelectorPlatform oldFiles;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepo(db);
    oldFiles = FileSelectorPlatform.instance;
    dialog = _SaveDialog();
    FileSelectorPlatform.instance = dialog;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = Directory.systemTemp.createTempSync('save_folder_');
  });

  tearDown(() async {
    FileSelectorPlatform.instance = oldFiles;
    debugDefaultTargetPlatformOverride = null;
    await db.close();
    root.deleteSync(recursive: true);
  });

  String folder(String name) =>
      (Directory('${root.path}/$name')..createSync()).path;

  Future<SaveDocumentOutcome> save(String name) async => (await saveDocument(
    text: 'text',
    suggestedName: name,
    mimeType: 'text/plain',
    settings: settings,
  )).outcome;

  test('the next save dialog opens in the folder the last one saved to; '
      'backing out keeps it', () async {
    final first = folder('first'), second = folder('second');
    dialog.answers.addAll(['$first/a.txt', '$second/b.txt', null, null]);
    expect(await save('a.txt'), SaveDocumentOutcome.saved);
    expect(await save('b.txt'), SaveDocumentOutcome.saved);
    expect(await save('c.txt'), SaveDocumentOutcome.cancelled);
    expect(await save('d.txt'), SaveDocumentOutcome.cancelled);
    expect(dialog.opened, [null, first, second, second]);
    expect(File('$first/a.txt').readAsStringSync(), 'text');
  });

  test('a folder gone since opens the dialog where the system would', () async {
    final gone = '${root.path}/gone';
    await settings.setString(lastSaveFolderKey, gone);
    dialog.answers.add(null);
    await save('a.txt');
    expect(dialog.opened, [null]);
  });

  test('the folder is a path on this device: no backup carries it', () {
    expect(SettingsRepo.isBackedUp(lastSaveFolderKey), isFalse);
  });

  // DATA-62 line 10: a kept folder on a network share that is gone can
  // take the network's time-out to answer a look; Buddy asks off the UI
  // thread and waits a second at most.
  test('a kept folder that doesn\'t answer opens the dialog where the '
      'system would, and Buddy keeps running meanwhile', () async {
    final share = '${root.path}/share';
    await settings.setString(lastSaveFolderKey, share);
    await settings.setString(lastOpenFolderKey, share);
    dialog.answers.add(null);
    var ticks = 0;
    final ticker = Timer.periodic(
      const Duration(milliseconds: 50),
      (_) => ticks++,
    );
    addTearDown(ticker.cancel);
    final watch = Stopwatch()..start();
    final (open, _) = await IOOverrides.runZoned(
      () async => (
        await rememberedFolder(settings, lastOpenFolderKey),
        await save('a.txt'),
      ),
      createDirectory: _UnansweredFolder.new,
    );
    watch.stop();
    expect(open, isNull);
    expect(dialog.opened, [null]);
    // Two looks of a second at most each (a look on the UI thread took 3 s
    // each), and the event loop ran meanwhile.
    expect(rememberedFolderWait, const Duration(seconds: 1));
    expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
    expect(ticks, greaterThan(10));
  });

  testWidgets('a picture saved, then a file saved from a button: one folder '
      'for every save dialog', (tester) async {
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final pictures = folder('pictures');
    dialog.answers.addAll(['$pictures/p.png', null]);
    late BuildContext context;
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Builder(
          builder: (c) {
            context = c;
            return const SaveToFileButton(
              text: 'a reply',
              suggestedName: 'reply.txt',
            );
          },
        ),
      ),
    );
    await tester.runAsync(
      () => saveImageBytes(
        context,
        bytes: Uint8List.fromList([1, 2, 3]),
        suggestedName: 'p',
      ),
    );
    await tester.tap(find.byType(SaveToFileButton));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(seconds: 3));
    expect(dialog.opened, [null, pictures]);
    expect(File('$pictures/p.png').existsSync(), isTrue);
    // A widget test must end with the platform as it found it.
    debugDefaultTargetPlatformOverride = null;
  });
}

/// A folder on a share that is gone: a look from dart:io's own threads
/// never answers, and one on the calling thread blocks it for 3 s before
/// it does.
class _UnansweredFolder implements Directory {
  _UnansweredFolder(this.path);

  @override
  final String path;

  @override
  Future<bool> exists() => Completer<bool>().future;

  @override
  bool existsSync() {
    sleep(const Duration(seconds: 3));
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
