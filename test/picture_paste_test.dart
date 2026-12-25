import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/ui/clipboard_image.dart';
import 'package:buddy/ui/widgets/app_text_context_menu.dart';
import 'package:buddy/ui/widgets/picture_paste.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
);

/// Owner, 2026-11-23: a picture pastes with Ctrl+V (⌘V on macOS) into the
/// inputs that take pictures, and only those; text fields keep their paste.
void main() {
  late Future<Uint8List?> Function() original;
  late Future<List<String>> Function() originalFiles;
  Uint8List? picture;
  String? text;
  late List<String> files;
  late int pictureReads;
  late int fileReads;
  late List<XFile> pasted;
  late int noPicture;

  setUp(() {
    original = readClipboardImage;
    originalFiles = readClipboardFiles;
    picture = _png;
    text = null;
    files = [];
    pictureReads = 0;
    fileReads = 0;
    pasted = [];
    noPicture = 0;
    readClipboardImage = () async {
      pictureReads++;
      return picture;
    };
    readClipboardFiles = () async {
      fileReads++;
      return files;
    };
  });

  tearDown(() {
    readClipboardImage = original;
    readClipboardFiles = originalFiles;
  });

  /// A desktop test (Linux unless [platform]); the platform is put back
  /// before the test ends, as the framework checks.
  void desktopTest(
    String description,
    Future<void> Function(WidgetTester tester) body, {
    TargetPlatform platform = TargetPlatform.linux,
  }) {
    testWidgets(description, (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await body(tester);
      } finally {
        await tester.pumpWidget(const SizedBox());
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  void mockTextClipboard(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => switch (call.method) {
        'Clipboard.getData' => text == null ? null : {'text': text},
        'Clipboard.hasStrings' => {'value': text != null},
        _ => null,
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
  }

  Future<void> press(
    WidgetTester tester, {
    LogicalKeyboardKey modifier = LogicalKeyboardKey.controlLeft,
  }) async {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(modifier);
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  final search = TextEditingController();
  final readOnly = TextEditingController(text: 'Read text');
  final composer = TextEditingController();
  final outside = TextEditingController();

  setUp(() {
    search.clear();
    composer.clear();
    outside.clear();
  });

  Future<void> paste(List<XFile> files) async => pasted.addAll(files);

  Widget region({bool enabled = true, Widget? inner}) => MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          TextField(key: const Key('outside'), controller: outside),
          Expanded(
            child: PicturePaste.region(
              enabled: enabled,
              onPictures: paste,
              onNoPicture: () => noPicture++,
              child: Column(
                children: [
                  TextField(key: const Key('search'), controller: search),
                  TextField(
                    key: const Key('read-only'),
                    controller: readOnly,
                    readOnly: true,
                  ),
                  ?inner,
                  const Expanded(
                    child: ColoredBox(
                      key: Key('empty'),
                      color: Color(0x00000000),
                      child: SizedBox(width: 300),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );

  desktopTest('a region pastes the picture with nothing focused', (
    tester,
  ) async {
    await tester.pumpWidget(region());
    await press(tester);
    expect(pasted, hasLength(1));
    expect(pasted.single.name, 'pasted.png');
    expect(pasted.single.mimeType, 'image/png');
    expect(await pasted.single.readAsBytes(), _png);
  });

  desktopTest('a text field in a region keeps its own paste', (tester) async {
    mockTextClipboard(tester);
    await tester.pumpWidget(region());
    await tester.tap(find.byKey(const Key('search')));
    await tester.pump();
    text = 'cats';
    await press(tester);
    expect(search.text, 'cats');
    expect(pasted, isEmpty);
    // A picture alone: the search box takes nothing, and nothing is said.
    text = null;
    await press(tester);
    expect(search.text, 'cats');
    expect(pasted, isEmpty);
    expect(noPicture, 0);
    expect(pictureReads, 0);
  });

  desktopTest('a click outside a text field hands the key back to the '
      'region', (tester) async {
    mockTextClipboard(tester);
    await tester.pumpWidget(region());
    await tester.tap(find.byKey(const Key('search')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('empty')));
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.context?.widget,
      isNot(isA<EditableText>()),
    );
    await press(tester);
    expect(pasted, hasLength(1));
    expect(search.text, isEmpty);
  });

  desktopTest('read-only text focused in a region: the region pastes', (
    tester,
  ) async {
    await tester.pumpWidget(region());
    await tester.tap(find.byKey(const Key('read-only')));
    await tester.pump();
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>()
          ?.readOnly,
      isTrue,
    );
    await press(tester);
    expect(pasted, hasLength(1));
  });

  desktopTest('a region with no picture on the clipboard says so', (
    tester,
  ) async {
    picture = null;
    await tester.pumpWidget(region());
    await press(tester);
    expect(pasted, isEmpty);
    expect(noPicture, 1);
  });

  desktopTest('a text field outside the region keeps its paste', (
    tester,
  ) async {
    mockTextClipboard(tester);
    await tester.pumpWidget(region());
    await tester.tap(find.byKey(const Key('outside')));
    await tester.pump();
    await press(tester);
    expect(pasted, isEmpty);
    expect(pictureReads, 0);
  });

  desktopTest('a page over the region: the key is not the region\'s', (
    tester,
  ) async {
    await tester.pumpWidget(region());
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('B'))),
    );
    await tester.pumpAndSettle();
    await press(tester);
    expect(pasted, isEmpty);
    expect(pictureReads, 0);
    navigator.pop();
    await tester.pumpAndSettle();
    await press(tester);
    expect(pasted, hasLength(1));
  });

  desktopTest('a region in a hidden branch (another tab shown) takes no '
      'key', (tester) async {
    // The shell keeps other tabs' pages built with their tickers off; with
    // nothing focused, the key would reach every region on the page.
    final hidden = <XFile>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TickerMode(
            enabled: false,
            child: PicturePaste.region(
              onPictures: (files) async => hidden.addAll(files),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await press(tester);
    expect(hidden, isEmpty);
    expect(pictureReads, 0);
  });

  desktopTest('a region turned off takes no key', (tester) async {
    await tester.pumpWidget(region(enabled: false));
    await press(tester);
    await tester.tap(find.byKey(const Key('read-only')));
    await tester.pump();
    await press(tester);
    expect(pasted, isEmpty);
    expect(pictureReads, 0);
  });

  desktopTest('phones have no picture paste', (tester) async {
    await tester.pumpWidget(region());
    await press(tester);
    expect(pictureReads, 0);
  }, platform: TargetPlatform.android);

  desktopTest('macOS pastes with ⌘V, not Ctrl+V', (tester) async {
    await tester.pumpWidget(region());
    await press(tester);
    expect(pasted, isEmpty);
    await press(tester, modifier: LogicalKeyboardKey.metaLeft);
    expect(pasted, hasLength(1));
  }, platform: TargetPlatform.macOS);

  test('only inputs that take pictures paste them', () {
    // Owner, 2026-11-23: a text-only input (Scribe, the weather city
    // search, Dictionary and the rest) never takes a pasted picture. A new
    // input that takes pictures joins this list on purpose.
    final users = {
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File &&
            file.path.endsWith('.dart') &&
            file.readAsStringSync().contains('PicturePaste.'))
          file.path.replaceAll(r'\', '/'),
    };
    expect(users, {
      'lib/ui/widgets/picture_paste.dart',
      // Chat's and the Workshop's composers, and Draw's.
      'lib/ui/widgets/composer_shell.dart',
      'lib/features/ocr/ocr_screen.dart',
      'lib/features/translate/translate_screen.dart',
    });
  });

  group('a text field that takes pictures', () {
    final fieldPasted = <XFile>[];
    setUp(fieldPasted.clear);

    Widget field({bool enabled = true}) => PicturePaste.field(
      enabled: enabled,
      onPictures: (files) async => fieldPasted.addAll(files),
      child: TextField(key: const Key('composer'), controller: composer),
    );

    Future<void> focusComposer(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('composer')));
      await tester.pump();
    }

    desktopTest('text on the clipboard pastes as text', (tester) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(region(inner: field()));
      await focusComposer(tester);
      text = 'hello';
      await press(tester);
      expect(composer.text, 'hello');
      expect(fieldPasted, isEmpty);
      expect(pasted, isEmpty);
    });

    desktopTest('a clipboard with only a picture adds the picture', (
      tester,
    ) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(region(inner: field()));
      await focusComposer(tester);
      await press(tester);
      expect(fieldPasted, hasLength(1));
      expect(composer.text, isEmpty);
      // The field's own, not the region's around it.
      expect(pasted, isEmpty);
      expect(noPicture, 0);
    });

    desktopTest('no picture either: nothing is pasted or said', (tester) async {
      mockTextClipboard(tester);
      picture = null;
      await tester.pumpWidget(region(inner: field()));
      await focusComposer(tester);
      await press(tester);
      expect(fieldPasted, isEmpty);
      expect(noPicture, 0);
    });

    desktopTest('turned off, it pastes text only', (tester) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(region(inner: field(enabled: false)));
      await focusComposer(tester);
      await press(tester);
      expect(fieldPasted, isEmpty);
      expect(pasted, isEmpty);
      expect(pictureReads, 0);
      text = 'words';
      await press(tester);
      expect(composer.text, 'words');
    });

    desktopTest('unfocused, it takes nothing', (tester) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                TextField(key: const Key('outside'), controller: outside),
                field(),
              ],
            ),
          ),
        ),
      );
      await press(tester);
      await tester.tap(find.byKey(const Key('outside')));
      await tester.pump();
      await press(tester);
      expect(fieldPasted, isEmpty);
      expect(pictureReads, 0);
    });

    // APP-29 line 1: focus inside a field but not in its text field (a
    // read-only text, a button: Translate's text card) is the region's,
    // whether the field takes pictures or not.
    Widget fieldWithControls({required bool enabled}) => region(
      inner: PicturePaste.field(
        enabled: enabled,
        onPictures: (files) async => fieldPasted.addAll(files),
        child: Column(
          children: [
            TextField(key: const Key('composer'), controller: composer),
            const SelectableText('Translated', key: Key('translation')),
            TextButton(
              key: const Key('copy'),
              onPressed: () {},
              child: const Text('Copy'),
            ),
          ],
        ),
      ),
    );

    for (final enabled in [true, false]) {
      final state = enabled ? 'taking pictures' : 'turned off';
      desktopTest('$state: read-only text in it leaves the key to the '
          'region around it', (tester) async {
        mockTextClipboard(tester);
        await tester.pumpWidget(fieldWithControls(enabled: enabled));
        await tester.tap(find.byKey(const Key('translation')));
        await tester.pump();
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<EditableText>()
              ?.readOnly,
          isTrue,
        );
        await press(tester);
        expect(pasted, hasLength(1));
        expect(fieldPasted, isEmpty);
      });

      desktopTest('$state: a button in it leaves the key to the region '
          'around it', (tester) async {
        mockTextClipboard(tester);
        await tester.pumpWidget(fieldWithControls(enabled: enabled));
        await tester.tap(find.byKey(const Key('composer')));
        await tester.pump();
        // Tab past the read-only text to the button.
        for (var i = 0; i < 4; i++) {
          if (FocusManager.instance.primaryFocus?.context
                  ?.findAncestorWidgetOfExactType<TextButton>() !=
              null) {
            break;
          }
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<TextButton>(),
          isNotNull,
        );
        await press(tester);
        expect(pasted, hasLength(1));
        expect(fieldPasted, isEmpty);
      });
    }
  });

  group('a held key', () {
    // APP-29 line 2: key repeats of a held Ctrl+V paste nothing more, on
    // every path, as the page-level paste already did.
    Future<void> hold(WidgetTester tester) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyV);
      }
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      for (var i = 0; i < 6; i++) {
        await tester.pump();
      }
    }

    desktopTest('in a field pastes once', (tester) async {
      mockTextClipboard(tester);
      final fieldPasted = <XFile>[];
      await tester.pumpWidget(
        region(
          inner: PicturePaste.field(
            onPictures: (files) async => fieldPasted.addAll(files),
            child: TextField(key: const Key('composer'), controller: composer),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('composer')));
      await tester.pump();
      await hold(tester);
      expect(fieldPasted, hasLength(1));
    });

    desktopTest('in a region, focus inside it, pastes once', (tester) async {
      await tester.pumpWidget(region());
      await tester.tap(find.byKey(const Key('read-only')));
      await tester.pump();
      await hold(tester);
      expect(pasted, hasLength(1));
    });

    desktopTest('around a region pastes once', (tester) async {
      await tester.pumpWidget(region());
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await hold(tester);
      expect(pasted, hasLength(1));
    });
  });

  group('the right-click menu', () {
    // Owner, 2026-11-23: in a text field that takes pictures, the menu
    // offers Paste for a clipboard holding a picture and no text, and it
    // pastes as Ctrl+V does there; text-only fields never offer it.
    final fieldPasted = <XFile>[];
    // Whether the field takes pictures; switched without rebuilding the
    // open menu.
    final takes = ValueNotifier(true);
    setUp(() {
      fieldPasted.clear();
      takes.value = true;
    });

    Widget page() => MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            TextField(
              key: const Key('outside'),
              controller: outside,
              contextMenuBuilder: appTextContextMenu,
            ),
            Expanded(
              child: PicturePaste.region(
                onPictures: paste,
                onNoPicture: () => noPicture++,
                child: Column(
                  children: [
                    TextField(
                      key: const Key('search'),
                      controller: search,
                      contextMenuBuilder: appTextContextMenu,
                    ),
                    ValueListenableBuilder(
                      valueListenable: takes,
                      builder: (context, enabled, child) => PicturePaste.field(
                        enabled: enabled,
                        onPictures: (files) async => fieldPasted.addAll(files),
                        child: child!,
                      ),
                      child: Column(
                        children: [
                          TextField(
                            key: const Key('composer'),
                            controller: composer,
                            contextMenuBuilder: appTextContextMenu,
                          ),
                          const SelectableText(
                            'Read text',
                            key: Key('read-only'),
                            contextMenuBuilder: appTextContextMenu,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    Future<void> rightClick(WidgetTester tester, String key) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(Key(key))),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await gesture.removePointer();
      await settle(tester);
    }

    Future<void> choosePaste(WidgetTester tester) async {
      await tester.tap(find.text('Paste'));
      await settle(tester);
    }

    desktopTest('a picture alone: Paste adds it, as Ctrl+V does', (
      tester,
    ) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      expect(find.text('Paste'), findsOneWidget);
      expect(pictureReads, 1);
      await choosePaste(tester);
      expect(fieldPasted, hasLength(1));
      expect(fieldPasted.single.name, 'pasted.png');
      expect(fieldPasted.single.mimeType, 'image/png');
      expect(await fieldPasted.single.readAsBytes(), _png);
      // The picture read as the menu opened: not read again.
      expect(pictureReads, 1);
      expect(composer.text, isEmpty);
      // The field's own, not the region's around it; the menu is closed.
      expect(pasted, isEmpty);
      expect(noPicture, 0);
      expect(find.text('Paste'), findsNothing);
    });

    desktopTest('Paste sits where the field\'s own does', (tester) async {
      mockTextClipboard(tester);
      composer.text = 'two words';
      await tester.pumpWidget(page());
      await tester.tap(find.byKey(const Key('composer')));
      await tester.pump();
      composer.selection = const TextSelection(baseOffset: 0, extentOffset: 3);
      await tester.pump();
      await rightClick(tester, 'composer');
      final labels = ['Cut', 'Copy', 'Paste', 'Select all'];
      final tops = [
        for (final label in labels) tester.getTopLeft(find.text(label)).dy,
      ];
      expect(tops, [...tops]..sort());
    });

    desktopTest('text on the clipboard: the field\'s own Paste pastes it', (
      tester,
    ) async {
      mockTextClipboard(tester);
      text = 'hello';
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      expect(find.text('Paste'), findsOneWidget);
      await choosePaste(tester);
      expect(composer.text, 'hello');
      expect(fieldPasted, isEmpty);
      expect(pictureReads, 0);
    });

    desktopTest('text arriving before Paste is chosen pastes as text', (
      tester,
    ) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      text = 'late words';
      await choosePaste(tester);
      expect(composer.text, 'late words');
      expect(fieldPasted, isEmpty);
    });

    desktopTest('text arriving with the menu open: one Paste, the field\'s', (
      tester,
    ) async {
      mockTextClipboard(tester);
      composer.text = 'words';
      await tester.pumpWidget(page());
      await tester.tap(find.byKey(const Key('composer')));
      await tester.pump();
      await rightClick(tester, 'composer');
      expect(find.text('Paste'), findsOneWidget);
      text = 'late';
      // The field learns of the text, and its menu is drawn again.
      final field = tester.state<EditableTextState>(
        find.descendant(
          of: find.byKey(const Key('composer')),
          matching: find.byType(EditableText),
        ),
      );
      await field.clipboardStatus.update();
      composer.selection = const TextSelection.collapsed(offset: 1);
      await settle(tester);
      expect(find.text('Paste'), findsOneWidget);
      await choosePaste(tester);
      expect(composer.text, 'wlateords');
      expect(fieldPasted, isEmpty);
    });

    desktopTest('turned off with the menu open, Paste takes no picture', (
      tester,
    ) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      takes.value = false;
      await settle(tester);
      await choosePaste(tester);
      expect(fieldPasted, isEmpty);
      expect(find.text('Paste'), findsNothing);
    });

    desktopTest('no picture either: the field\'s own menu', (tester) async {
      mockTextClipboard(tester);
      picture = null;
      composer.text = 'words';
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      expect(find.text('Select all'), findsOneWidget);
      expect(find.text('Paste'), findsNothing);
      expect(pictureReads, 1);
      expect(noPicture, 0);
    });

    desktopTest('a slow picture: the menu opens without it, then offers it', (
      tester,
    ) async {
      mockTextClipboard(tester);
      final slow = Completer<Uint8List?>();
      readClipboardImage = () {
        pictureReads++;
        return slow.future;
      };
      composer.text = 'words';
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      // Nothing drawn while the clipboard is read, so it does not grow.
      expect(find.text('Select all'), findsNothing);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Select all'), findsOneWidget);
      expect(find.text('Paste'), findsNothing);
      slow.complete(_png);
      await settle(tester);
      expect(find.text('Paste'), findsOneWidget);
      await choosePaste(tester);
      expect(fieldPasted, hasLength(1));
    });

    desktopTest('turned off, the field offers no picture', (tester) async {
      mockTextClipboard(tester);
      composer.text = 'words';
      takes.value = false;
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      expect(find.text('Select all'), findsOneWidget);
      expect(find.text('Paste'), findsNothing);
      expect(pictureReads, 0);
    });

    desktopTest('text-only fields and read-only text offer no picture', (
      tester,
    ) async {
      mockTextClipboard(tester);
      outside.text = 'words';
      search.text = 'words';
      await tester.pumpWidget(page());
      for (final key in ['outside', 'search', 'read-only']) {
        await rightClick(tester, key);
        expect(find.text('Select all'), findsOneWidget, reason: key);
        expect(find.text('Paste'), findsNothing, reason: key);
        ContextMenuController.removeAny();
        await settle(tester);
      }
      expect(pictureReads, 0);
    });

    desktopTest('macOS offers it too', (tester) async {
      mockTextClipboard(tester);
      await tester.pumpWidget(page());
      await rightClick(tester, 'composer');
      expect(find.byType(CupertinoDesktopTextSelectionToolbar), findsOneWidget);
      await choosePaste(tester);
      expect(fieldPasted, hasLength(1));
    }, platform: TargetPlatform.macOS);

    desktopTest('phones offer no picture', (tester) async {
      mockTextClipboard(tester);
      composer.text = 'words';
      await tester.pumpWidget(page());
      await tester.longPress(find.byKey(const Key('composer')));
      await settle(tester);
      expect(find.byType(TextSelectionToolbar), findsOneWidget);
      expect(find.text('Paste'), findsNothing);
      expect(pictureReads, 0);
    }, platform: TargetPlatform.android);
  });

  // Device check 996 (2026-11-28): after a picture file was copied in
  // Finder, the clipboard's picture is only the file's icon, and ⌘V pasted
  // it. Copied files paste as themselves, as a drop of them does, and the
  // clipboard's picture is then never read.
  group('files copied in a file manager', () {
    const ignored =
        'Paste images only. Unsupported files and folders were ignored.';
    final fieldPasted = <XFile>[];
    late ProviderContainer container;
    setUp(() {
      fieldPasted.clear();
      container = ProviderContainer();
    });
    tearDown(() => container.dispose());

    Widget page() => l10nProviderHost(
      container,
      Scaffold(
        body: PicturePaste.region(
          onPictures: paste,
          onNoPicture: () => noPicture++,
          child: Column(
            children: [
              PicturePaste.field(
                onPictures: (files) async => fieldPasted.addAll(files),
                child: TextField(
                  key: const Key('composer'),
                  controller: composer,
                  contextMenuBuilder: appTextContextMenu,
                ),
              ),
              const Expanded(
                child: ColoredBox(
                  key: Key('empty'),
                  color: Color(0x00000000),
                  child: SizedBox(width: 300),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    /// [paths] copied in a file manager, with their names as the
    /// clipboard's text when [names], as Finder and Linux file managers
    /// put them (Explorer puts none).
    void copy(List<String> paths, {bool names = true}) {
      files = paths;
      text = names
          ? paths.map((path) => path.split('/').last).join('\n')
          : null;
    }

    Future<void> focusComposer(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('composer')));
      await tester.pump();
    }

    Future<void> rightClickComposer(WidgetTester tester) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('composer'))),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await gesture.up();
      await gesture.removePointer();
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
    }

    /// The warning's toast goes before the test ends.
    Future<void> end(WidgetTester tester) =>
        tester.pump(const Duration(seconds: 10));

    for (final platform in [
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    ]) {
      desktopTest('${platform.name}: a region pastes a copied picture file '
          'as that file, not the clipboard\'s picture', (tester) async {
        mockTextClipboard(tester);
        copy(['/photos/Shot 1.PNG']);
        await tester.pumpWidget(page());
        await press(
          tester,
          modifier: platform == TargetPlatform.macOS
              ? LogicalKeyboardKey.metaLeft
              : LogicalKeyboardKey.controlLeft,
        );
        expect(pasted.map((file) => file.path), ['/photos/Shot 1.PNG']);
        expect(pasted.single.name, 'Shot 1.PNG');
        expect(pictureReads, 0);
        expect(noPicture, 0);
      }, platform: platform);
    }

    desktopTest('several copied files: the pictures paste in order, the '
        'rest is left out with one warning', (tester) async {
      mockTextClipboard(tester);
      copy([
        '/photos/a.jpg',
        '/photos/notes.txt',
        '/photos/Folder',
        '/photos/IMG_1.HEIC',
        '/photos/b.webp',
        '/photos/c.gif',
      ]);
      await tester.pumpWidget(page());
      await press(tester);
      expect(pasted.map((file) => file.path), [
        '/photos/a.jpg',
        '/photos/b.webp',
        '/photos/c.gif',
      ]);
      expect(find.text(ignored), findsOneWidget);
      expect(pictureReads, 0);
      expect(noPicture, 0);
      await end(tester);
    });

    desktopTest('copied files with no picture: a region pastes none, nor '
        'their icon, and says only pictures paste', (tester) async {
      mockTextClipboard(tester);
      copy(['/docs/notes.txt']);
      await tester.pumpWidget(page());
      await press(tester);
      expect(pasted, isEmpty);
      expect(pictureReads, 0);
      expect(find.text(ignored), findsOneWidget);
      expect(noPicture, 0);
      await end(tester);
    });

    desktopTest('a field pastes copied picture files, not their names', (
      tester,
    ) async {
      mockTextClipboard(tester);
      copy(['/photos/shot.png', '/photos/two.jpeg']);
      await tester.pumpWidget(page());
      await focusComposer(tester);
      await press(tester);
      expect(fieldPasted.map((file) => file.path), [
        '/photos/shot.png',
        '/photos/two.jpeg',
      ]);
      expect(composer.text, isEmpty);
      // The field's own, not the region's around it.
      expect(pasted, isEmpty);
      expect(pictureReads, 0);
      expect(find.text(ignored), findsNothing);
    });

    desktopTest('a field pastes a copied text file\'s name as text, as it '
        'did, with nothing said', (tester) async {
      mockTextClipboard(tester);
      copy(['/docs/notes.txt']);
      await tester.pumpWidget(page());
      await focusComposer(tester);
      await press(tester);
      expect(composer.text, 'notes.txt');
      expect(fieldPasted, isEmpty);
      expect(pasted, isEmpty);
      expect(pictureReads, 0);
      expect(find.text(ignored), findsNothing);
    });

    desktopTest('a copied text file with no name as text (Explorer): a '
        'field pastes nothing and says nothing', (tester) async {
      mockTextClipboard(tester);
      copy(['C:\\Users\\me\\notes.txt'], names: false);
      await tester.pumpWidget(page());
      await focusComposer(tester);
      await press(tester);
      expect(composer.text, isEmpty);
      expect(fieldPasted, isEmpty);
      expect(pasted, isEmpty);
      expect(pictureReads, 0);
      expect(find.text(ignored), findsNothing);
      expect(noPicture, 0);
    }, platform: TargetPlatform.windows);

    desktopTest('the menu\'s Paste pastes copied picture files, in place '
        'of the field\'s own Paste of their names', (tester) async {
      mockTextClipboard(tester);
      copy(['/photos/shot.png']);
      await tester.pumpWidget(page());
      await rightClickComposer(tester);
      expect(find.text('Paste'), findsOneWidget);
      await tester.tap(find.text('Paste'));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(fieldPasted.map((file) => file.path), ['/photos/shot.png']);
      expect(composer.text, isEmpty);
      expect(pictureReads, 0);
      expect(fileReads, 1);
    });

    desktopTest('with a copied text file, the menu is the field\'s own', (
      tester,
    ) async {
      mockTextClipboard(tester);
      copy(['/docs/notes.txt']);
      await tester.pumpWidget(page());
      await rightClickComposer(tester);
      expect(find.text('Paste'), findsOneWidget);
      await tester.tap(find.text('Paste'));
      for (var i = 0; i < 4; i++) {
        await tester.pump();
      }
      expect(composer.text, 'notes.txt');
      expect(fieldPasted, isEmpty);
      expect(pictureReads, 0);
    });

    desktopTest('with a copied text file and no text, the menu offers no '
        'Paste, nor the file\'s icon', (tester) async {
      mockTextClipboard(tester);
      copy(['/docs/notes.txt'], names: false);
      composer.text = 'words';
      await tester.pumpWidget(page());
      await rightClickComposer(tester);
      expect(find.text('Select all'), findsOneWidget);
      expect(find.text('Paste'), findsNothing);
      expect(pictureReads, 0);
    });

    // PASTE-TXT B (owner, 2026-11-29): a field whose input's drop takes
    // every kind of file (Chat's and the Workshop's message boxes) pastes
    // every copied file and folder as that drop is given them, for its own
    // checks and messages; pictures among them too, and nothing is left
    // out here.
    group('a field that takes every copied file', () {
      final filesPasted = <String>[];
      setUp(filesPasted.clear);

      Widget filesPage() => l10nProviderHost(
        container,
        Scaffold(
          body: PicturePaste.field(
            onPictures: (files) async => fieldPasted.addAll(files),
            onFiles: (paths) async => filesPasted.addAll(paths),
            child: TextField(
              key: const Key('composer'),
              controller: composer,
              contextMenuBuilder: appTextContextMenu,
            ),
          ),
        ),
      );

      desktopTest('a copied text file pastes as a file, not its name', (
        tester,
      ) async {
        mockTextClipboard(tester);
        copy(['/docs/notes.txt']);
        await tester.pumpWidget(filesPage());
        await focusComposer(tester);
        await press(tester);
        expect(filesPasted, ['/docs/notes.txt']);
        expect(composer.text, isEmpty);
        expect(fieldPasted, isEmpty);
        expect(pictureReads, 0);
        expect(find.text(ignored), findsNothing);
      });

      desktopTest('every copied file and folder goes to it in order, '
          'pictures too, none left out', (tester) async {
        mockTextClipboard(tester);
        copy(['/photos/a.jpg', '/docs/notes.txt', '/photos/Folder']);
        await tester.pumpWidget(filesPage());
        await focusComposer(tester);
        await press(tester);
        expect(filesPasted, [
          '/photos/a.jpg',
          '/docs/notes.txt',
          '/photos/Folder',
        ]);
        expect(fieldPasted, isEmpty);
        expect(composer.text, isEmpty);
        expect(find.text(ignored), findsNothing);
        expect(pictureReads, 0);
      });

      desktopTest('a copied file with no name as text (Explorer) pastes as '
          'a file', (tester) async {
        mockTextClipboard(tester);
        copy(['C:\\Users\\me\\notes.txt'], names: false);
        await tester.pumpWidget(filesPage());
        await focusComposer(tester);
        await press(tester);
        expect(filesPasted, ['C:\\Users\\me\\notes.txt']);
        expect(composer.text, isEmpty);
      }, platform: TargetPlatform.windows);

      desktopTest('the menu\'s Paste pastes copied files, in place of the '
          'field\'s own Paste of their names', (tester) async {
        mockTextClipboard(tester);
        copy(['/docs/notes.txt']);
        await tester.pumpWidget(filesPage());
        await rightClickComposer(tester);
        expect(find.text('Paste'), findsOneWidget);
        await tester.tap(find.text('Paste'));
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(filesPasted, ['/docs/notes.txt']);
        expect(composer.text, isEmpty);
        expect(fieldPasted, isEmpty);
        expect(pictureReads, 0);
        expect(fileReads, 1);
      });

      desktopTest('the menu offers Paste for copied files with no text '
          '(Explorer)', (tester) async {
        mockTextClipboard(tester);
        copy(['C:\\Users\\me\\notes.txt'], names: false);
        composer.text = 'words';
        await tester.pumpWidget(filesPage());
        await rightClickComposer(tester);
        expect(find.text('Paste'), findsOneWidget);
        await tester.tap(find.text('Paste'));
        for (var i = 0; i < 4; i++) {
          await tester.pump();
        }
        expect(filesPasted, ['C:\\Users\\me\\notes.txt']);
        expect(composer.text, 'words');
        expect(pictureReads, 0);
      }, platform: TargetPlatform.windows);

      desktopTest('with no copied file, text pastes as text and the '
          'clipboard\'s picture as a picture', (tester) async {
        mockTextClipboard(tester);
        await tester.pumpWidget(filesPage());
        await focusComposer(tester);
        await press(tester);
        expect(fieldPasted.single.name, 'pasted.png');
        expect(filesPasted, isEmpty);
        text = 'hello';
        await press(tester);
        expect(composer.text, 'hello');
        expect(fieldPasted, hasLength(1));
        expect(filesPasted, isEmpty);
      });
    });

    desktopTest('files that cannot be read leave the clipboard\'s picture '
        'to paste', (tester) async {
      readClipboardFiles = () async => throw PlatformException(code: '0');
      await tester.pumpWidget(page());
      await press(tester);
      expect(pasted, hasLength(1));
      expect(pasted.single.name, 'pasted.png');
      expect(pictureReads, 1);
    });
  });
}
