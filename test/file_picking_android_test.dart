import 'dart:io';

import 'package:buddy/ui/file_picking.dart';
import 'package:buddy/ui/file_type_groups.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// PLAT-23: `pickFiles` picks through the Android runner, which copies no file
/// over the caller's limit, and through file_selector elsewhere.
class _Selector extends FileSelectorPlatform {
  List<XTypeGroup>? groups;
  bool? multiple;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    groups = acceptedTypeGroups;
    multiple = true;
    return [XFile('/docs/a.pdf')];
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    groups = acceptedTypeGroups;
    multiple = false;
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late FileSelectorPlatform oldSelector;
  late _Selector selector;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('pick-files');
    oldSelector = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = selector = _Selector();
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    FileSelectorPlatform.instance = oldSelector;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(filePickerChannel, null);
    dir.deleteSync(recursive: true);
  });

  void runner(Future<Object?> Function(MethodCall call) answer) =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(filePickerChannel, answer);

  test('Android: copied files keep their name and bytes; files over the '
      'limit have their size and nothing to read', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final copy = File('${dir.path}/notes.pdf')..writeAsBytesSync([1, 2, 3]);
    MethodCall? asked;
    runner((call) async {
      asked = call;
      return [
        {'name': 'notes.pdf', 'path': copy.path, 'size': 3},
        {'name': 'big.pdf', 'path': null, 'size': 64 * 1024 * 1024},
      ];
    });

    final files = await pickFiles(
      FileTypeGroups.documents,
      'Documents',
      settings: null,
      limit: 20 * 1024 * 1024,
    );

    expect(asked!.method, 'pickFiles');
    expect(asked!.arguments, {
      'mimeTypes': FileTypeGroups.documents.mimeTypes,
      'extensions': FileTypeGroups.documents.extensions,
      'multiple': true,
      'limit': 20 * 1024 * 1024,
    });
    expect(selector.groups, isNull, reason: 'file_selector reads it whole');
    expect(files.map((f) => f.name), ['notes.pdf', 'big.pdf']);
    expect(await files[0].readAsBytes(), [1, 2, 3]);
    expect(await files[1].length(), 64 * 1024 * 1024);
    await expectLater(
      files[1].readAsBytes(),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('Android: a cancelled pick and a second tap while one is open pick '
      'nothing; an unreadable file is an error', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    runner((_) async => <Object?>[]);
    expect(
      await pickFiles(FileTypeGroups.documents, 'D', settings: null),
      isEmpty,
    );
    runner((_) async => throw PlatformException(code: 'busy'));
    expect(
      await pickFiles(FileTypeGroups.documents, 'D', settings: null),
      isEmpty,
    );
    runner((_) async => throw PlatformException(code: 'unreadable'));
    await expectLater(
      pickFiles(FileTypeGroups.documents, 'D', settings: null),
      throwsA(isA<PlatformException>()),
    );
  });

  test('desktop keeps file_selector with the labelled group', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    runner((_) async => fail('the runner picks only on Android'));
    expect(
      (await pickFiles(
        FileTypeGroups.documents,
        'Docs',
        settings: null,
      )).single.path,
      '/docs/a.pdf',
    );
    expect(selector.multiple, isTrue);
    expect(selector.groups!.single.label, 'Docs');
    expect(
      await pickFiles(
        FileTypeGroups.documents,
        'Docs',
        settings: null,
        multiple: false,
      ),
      isEmpty,
    );
    expect(selector.multiple, isFalse);
  });
}
