import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/settings/backup/backup_file_picker.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/file_picking.dart';
import 'package:buddy/ui/file_type_groups.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/widgets/open_location.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:buddy/ui/widgets/save_location.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Locale;

/// The system's file dialogs: each records the folder it opened in and
/// answers with the next of [answers] (null: the user backed out).
class _Dialogs extends FileSelectorPlatform {
  /// `open:` or `save:`, then the folder the dialog opened in.
  final opened = <String>[];
  final answers = <String?>[];

  XFile? _next() {
    final path = answers.removeAt(0);
    return path == null ? null : XFile(path);
  }

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opened.add('open:$initialDirectory');
    return [?_next()];
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opened.add('open:$initialDirectory');
    return _next();
  }

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    opened.add('save:${options.initialDirectory}');
    final path = answers.removeAt(0);
    return path == null ? null : FileSaveLocation(path);
  }
}

/// Settings that can be neither read nor written.
class _BrokenSettings extends SettingsRepo {
  _BrokenSettings(super.db);

  @override
  Future<String?> getString(String key) async =>
      throw StateError('database closed');

  @override
  Future<void> setString(String key, String value) async =>
      throw StateError('database closed');
}

/// Owner, 2026-11-25: as the save dialogs open in the folder the last save
/// went to (2026-11-22), the open dialogs remember the folder a file was
/// opened from and open there the next time.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('en'));
  late AppDatabase db;
  late SettingsRepo settings;
  late _Dialogs dialogs;
  late Directory root;
  late FileSelectorPlatform oldFiles;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = SettingsRepo(db);
    oldFiles = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = dialogs = _Dialogs();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    root = Directory.systemTemp.createTempSync('open_folder_');
  });

  tearDown(() async {
    FileSelectorPlatform.instance = oldFiles;
    debugDefaultTargetPlatformOverride = null;
    await db.close();
    root.deleteSync(recursive: true);
  });

  String folder(String name) =>
      (Directory('${root.path}/$name')..createSync()).path;

  /// A file named [name] in [dir], for a picture pick to read.
  String file(String dir, String name) =>
      (File('$dir/$name')..writeAsBytesSync([1, 2, 3])).path;

  Future<List<XFile>> pickDocuments({
    SettingsRepo? from,
    bool multiple = true,
  }) => pickFiles(
    FileTypeGroups.documents,
    'Documents',
    settings: from ?? settings,
    multiple: multiple,
  );

  test('the next open dialog opens in the folder the last one picked from; '
      'backing out keeps it; every kind of open shares the folder', () async {
    final first = folder('first'), second = folder('second');
    dialogs.answers.addAll([
      file(first, 'a.pdf'),
      file(second, 'b.png'),
      null,
      null,
      file(first, 'c.bbk'),
      null,
    ]);
    expect(await pickDocuments(), hasLength(1));
    expect(await pickImages(l10n, settings: settings), hasLength(1));
    expect(await pickBackupFile(l10n, settings: settings), isNull);
    expect(await pickDocuments(multiple: false), isEmpty);
    expect(
      (await pickImages(l10n, settings: settings, multiple: false)),
      hasLength(1),
    );
    expect(await pickDocuments(), isEmpty);
    expect(dialogs.opened, [
      'open:null',
      'open:$first',
      'open:$second',
      'open:$second',
      'open:$second',
      'open:$first',
    ]);
    expect(await settings.getString(lastOpenFolderKey), first);
  });

  test('a folder gone since opens the dialog where the system would, and '
      'the next pick is remembered as before', () async {
    await settings.setString(lastOpenFolderKey, '${root.path}/gone');
    final next = folder('next');
    dialogs.answers.addAll([file(next, 'a.pdf'), null]);
    await pickDocuments();
    await pickDocuments();
    expect(dialogs.opened, ['open:null', 'open:$next']);
  });

  test('the folder is kept across a restart', () async {
    final picked = folder('picked');
    final data = File('${root.path}/buddy.ba');
    final before = AppDatabase(NativeDatabase(data));
    dialogs.answers.addAll([file(picked, 'a.pdf'), null]);
    await pickDocuments(from: SettingsRepo(before));
    await before.close();
    final after = AppDatabase(NativeDatabase(data));
    addTearDown(after.close);
    await pickBackupFile(l10n, settings: SettingsRepo(after));
    expect(dialogs.opened, ['open:null', 'open:$picked']);
  });

  test('open and save dialogs keep their own folders', () async {
    final saved = folder('saved'), opened = folder('opened');
    Future<void> save() => saveDocument(
      text: 'text',
      suggestedName: 'a.txt',
      mimeType: 'text/plain',
      settings: settings,
    );
    dialogs.answers.addAll(['$saved/a.txt', file(opened, 'b.pdf'), null, null]);
    await save();
    await pickDocuments();
    await save();
    await pickDocuments();
    expect(dialogs.opened, [
      'save:null',
      // The first open dialog opens where the system would, not where the
      // last save went.
      'open:null',
      'save:$saved',
      'open:$opened',
    ]);
    expect(await settings.getString(lastSaveFolderKey), saved);
    expect(await settings.getString(lastOpenFolderKey), opened);
  });

  test('the folder is a path on this device: no backup carries it', () {
    expect(SettingsRepo.isBackedUp(lastOpenFolderKey), isFalse);
  });

  test('a file handed over without a folder keeps the last one', () async {
    final kept = folder('kept');
    await settings.setString(lastOpenFolderKey, kept);
    dialogs.answers.add('');
    await pickDocuments(multiple: false);
    expect(await settings.getString(lastOpenFolderKey), kept);
  });

  test('neither reading nor keeping the folder stops a pick', () async {
    final picked = file(folder('picked'), 'a.pdf');
    dialogs.answers.add(picked);
    final files = await pickDocuments(from: _BrokenSettings(db));
    expect(files.single.path, picked);
    expect(dialogs.opened, ['open:null']);
  });

  test('iPhone and iPad: the Files picker gets no folder and none is kept, '
      'its files being copies in Buddy\'s temporary folder', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final kept = folder('kept');
    await settings.setString(lastOpenFolderKey, kept);
    dialogs.answers.addAll([file(folder('tmp'), 'a.pdf'), null]);
    await pickDocuments();
    await pickBackupFile(l10n, settings: settings);
    expect(dialogs.opened, ['open:null', 'open:null']);
    expect(await settings.getString(lastOpenFolderKey), kept);
  });

  test(
    'Android: its runner picks, with no folder to open in or keep',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      final copy = file(folder('inbox'), 'a.pdf');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        filePickerChannel,
        (call) async => call.method == 'pickFiles'
            ? [
                {'name': 'a.pdf', 'path': copy, 'size': 3},
              ]
            : copy,
      );
      addTearDown(
        () => messenger.setMockMethodCallHandler(filePickerChannel, null),
      );
      expect((await pickDocuments()).single.path, copy);
      expect((await pickBackupFile(l10n, settings: settings))?.path, copy);
      expect(dialogs.opened, isEmpty);
      expect(await settings.getString(lastOpenFolderKey), isNull);
    },
  );
}
