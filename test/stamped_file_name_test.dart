import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/ui/widgets/save_location.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _SaveTo extends FileSelectorPlatform {
  _SaveTo(this.path);
  final String path;
  String? name;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    name = options.suggestedName;
    return FileSaveLocation(path);
  }
}

/// TR-41 line 11 B (owner, 2026-11-24): a name Buddy offers for every save
/// of its kind carries the save's date and time, so two saves into one
/// folder never share a name, and none is replaced without a question.
void main() {
  final at = DateTime(2026, 11, 24, 15, 30, 12);

  test('the stamp goes before the extension, to the second', () {
    expect(
      stampedFileName('buddy_ocr.txt', at: at),
      'buddy_ocr_20261124-153012.txt',
    );
    expect(
      stampedFileName('scribe-note.md', at: at),
      'scribe-note_20261124-153012.md',
    );
  });

  test('a stem without an extension takes it at its end', () {
    expect(
      stampedFileName('buddy_translate', at: at),
      'buddy_translate_20261124-153012',
    );
  });

  test('every part is two digits, the year four', () {
    expect(
      stampedFileName('buddy_image', at: DateTime(2027, 1, 2, 3, 4, 5)),
      'buddy_image_20270102-030405',
    );
  });

  test('two saves a second apart get different names', () {
    expect(
      stampedFileName('buddy_ocr.txt', at: at),
      isNot(
        stampedFileName(
          'buddy_ocr.txt',
          at: at.add(const Duration(seconds: 1)),
        ),
      ),
    );
  });

  testWidgets("Translate's viewer names the original it saves by the save's "
      'time, as the card names a translation', (tester) async {
    final dir = Directory.systemTemp.createTempSync('stamped-save');
    addTearDown(() => dir.deleteSync(recursive: true));
    final files = _SaveTo('${dir.path}/picture.png');
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = files;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => FileSelectorPlatform.instance = old);
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        TranslateImageViewer(
          bytes: img.encodePng(img.Image(width: 40, height: 20)),
          boxes: const [],
          obstacles: const [],
          initialShowOriginal: true,
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await tester.tap(findTooltip(AppLocalizationsEn().drawSaveToDevice));
      for (var i = 0; i < 50 && files.name == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    expect(
      files.name,
      matches(RegExp(r'^buddy_translate_\d{8}-\d{6}_original\.png$')),
    );
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });
}
