import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/clipboard_image.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_document.dart';
import 'support/windows_clipboard_bmp.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
);

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  final read = <Uint8List>[];

  @override
  Future<void> prewarm() async {}

  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    read.add(bytes);
    return ocrDocumentOfBlocks([
      ['Pasted text'],
    ]);
  }
}

/// Owner, 2026-11-23: a screenshot on the clipboard is pasted into the OCR
/// tool with Ctrl+V (⌘V on macOS), on desktop.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Local local;
  late Future<Uint8List?> Function() original;
  late Future<List<String>> Function() originalFiles;
  Uint8List? clipboard;
  late List<String> files;
  late int pictureReads;
  late Directory dir;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    local = _Local();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrServiceProvider.overrideWithValue(local),
      ],
    );
    original = readClipboardImage;
    originalFiles = readClipboardFiles;
    clipboard = _png;
    files = [];
    pictureReads = 0;
    readClipboardImage = () async {
      pictureReads++;
      return clipboard;
    };
    readClipboardFiles = () async => files;
    dir = Directory.systemTemp.createTempSync('buddy-ocr-paste');
  });

  tearDown(() async {
    readClipboardImage = original;
    readClipboardFiles = originalFiles;
    debugDefaultTargetPlatformOverride = null;
    container.dispose();
    await db.close();
    dir.deleteSync(recursive: true);
  });

  /// [name] copied in a file manager: the clipboard holds its path, and its
  /// picture, after a Finder copy, is only the file's icon ([clipboard]).
  void copy(String name, List<int> bytes) {
    final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    files = [...files, file.path];
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  Future<void> press(
    WidgetTester tester, {
    bool control = false,
    bool meta = false,
  }) async {
    final modifier = control
        ? LogicalKeyboardKey.controlLeft
        : LogicalKeyboardKey.metaLeft;
    if (control || meta) await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    if (control || meta) await tester.sendKeyUpEvent(modifier);
    await settle(tester);
  }

  testWidgets('Ctrl+V reads the screenshot on the clipboard (Linux), and the '
      'picker says it can', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await settle(tester);
    expect(find.text('Or paste a screenshot with Ctrl+V.'), findsOneWidget);
    await press(tester, control: true);
    expect(local.read, [same(_png)]);
    final st = container.read(ocrToolControllerProvider);
    expect(st.imageBytes, same(_png));
    expect(st.imageMime, 'image/png');
    expect(st.phase, OcrPhase.done);
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });

  // APP-28: Windows' clipboard hands over an uncompressed BMP, which is
  // read and kept as a PNG, as on Linux and macOS.
  testWidgets('Windows: the clipboard\'s BMP is read and kept as a PNG', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    clipboard = windowsClipboardBmp(40, 30);
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await settle(tester);
    await press(tester, control: true);
    for (var i = 0; i < 20 && local.read.isEmpty; i++) {
      await settle(tester);
    }
    expect(local.read, hasLength(1));
    expect(isPng(local.read.single), isTrue);
    final st = container.read(ocrToolControllerProvider);
    expect(st.imageMime, 'image/png');
    expect(isPng(st.imageBytes!), isTrue);
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('⌘V on macOS, not Ctrl+V', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await settle(tester);
    expect(find.text('Or paste a screenshot with ⌘V.'), findsOneWidget);
    await press(tester, control: true);
    expect(local.read, isEmpty);
    await press(tester, meta: true);
    expect(local.read, hasLength(1));
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a clipboard without a picture says so and reads nothing', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    clipboard = null;
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await settle(tester);
    await press(tester, control: true);
    expect(find.text('The clipboard holds no picture.'), findsOneWidget);
    expect(local.read, isEmpty);
    expect(container.read(ocrToolControllerProvider).imageBytes, isNull);
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a pasted picture replaces the one shown', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.runAsync(
      () => container
          .read(ocrToolControllerProvider.notifier)
          .recognize(Uint8List.fromList([..._png]), mime: 'image/png'),
    );
    await settle(tester);
    expect(local.read, hasLength(1));
    await press(tester, control: true);
    expect(local.read, hasLength(2));
    expect(container.read(ocrToolControllerProvider).imageBytes, same(_png));
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('after a click on the read text and one outside it, Ctrl+V '
      'still pastes', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await tester.runAsync(
      () => container
          .read(ocrToolControllerProvider.notifier)
          .recognize(Uint8List.fromList([..._png]), mime: 'image/png'),
    );
    await settle(tester);
    await tester.tap(find.text('Pasted text'));
    await tester.pump();
    await press(tester, control: true);
    expect(local.read, hasLength(2));
    await tester.tapAt(
      tester.getBottomLeft(find.byType(Scaffold)) + const Offset(4, -4),
    );
    await tester.pump();
    await press(tester, control: true);
    expect(local.read, hasLength(3));
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });

  // Device check 996 (2026-11-28): after an image file was copied in
  // Finder, ⌘V read the clipboard's picture, which is the file's icon, and
  // OCR boxed the icon and the word "PNG". The copied file is read instead,
  // as a drop of it is.
  group('a file copied in a file manager', () {
    final shot = Uint8List.fromList(
      image.encodePng(image.Image(width: 3, height: 2)),
    );
    final shot2 = Uint8List.fromList(
      image.encodePng(image.Image(width: 4, height: 2)),
    );

    Future<void> pasteOn(WidgetTester tester, TargetPlatform platform) async {
      debugDefaultTargetPlatformOverride = platform;
      await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
      await settle(tester);
      await press(
        tester,
        control: platform != TargetPlatform.macOS,
        meta: platform == TargetPlatform.macOS,
      );
      for (var i = 0; i < 20 && local.read.isEmpty; i++) {
        await settle(tester);
      }
    }

    Future<void> end(WidgetTester tester) async {
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
    }

    for (final platform in [
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      testWidgets('${platform.name}: the copied picture is read, not the '
          'clipboard\'s icon of it', (tester) async {
        copy('shot.png', shot);
        await pasteOn(tester, platform);
        expect(local.read, [shot]);
        final st = container.read(ocrToolControllerProvider);
        expect(st.imageBytes, shot);
        expect(st.imageMime, 'image/png');
        expect(pictureReads, 0);
        await end(tester);
      });
    }

    testWidgets('of several copied pictures the first is read, as a drop '
        'reads it', (tester) async {
      copy('one.png', shot);
      copy('two.png', shot2);
      await pasteOn(tester, TargetPlatform.macOS);
      expect(local.read, [shot]);
      await end(tester);
    });

    testWidgets('a copied text file is not read, nor its icon: Buddy says '
        'only pictures paste', (tester) async {
      copy('notes.txt', 'Some notes'.codeUnits);
      await pasteOn(tester, TargetPlatform.macOS);
      expect(local.read, isEmpty);
      expect(pictureReads, 0);
      expect(
        find.text(
          'Paste images only. Unsupported files and folders were ignored.',
        ),
        findsOneWidget,
      );
      expect(find.text('The clipboard holds no picture.'), findsNothing);
      await end(tester);
    });

    testWidgets('a copied HEIC, which a drop does not take either, is not '
        'read as its icon', (tester) async {
      copy('photo.heic', 'not really a HEIC'.codeUnits);
      await pasteOn(tester, TargetPlatform.macOS);
      expect(local.read, isEmpty);
      expect(pictureReads, 0);
      await end(tester);
    });

    testWidgets('a picture copied with a text file: the picture is read and '
        'the text file left out with a warning', (tester) async {
      copy('notes.txt', 'Some notes'.codeUnits);
      copy('shot.png', shot);
      await pasteOn(tester, TargetPlatform.linux);
      expect(local.read, [shot]);
      expect(
        find.text(
          'Paste images only. Unsupported files and folders were ignored.',
        ),
        findsOneWidget,
      );
      await end(tester);
    });
  });

  testWidgets('phones have no paste key and no hint', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(l10nProviderHost(container, const OcrScreen()));
    await settle(tester);
    expect(find.byKey(const ValueKey('ocr-paste-hint')), findsNothing);
    await press(tester, control: true);
    expect(local.read, isEmpty);
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });
}
