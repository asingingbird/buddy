import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/clipboard_image.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart' as flutter_test;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/windows_clipboard_bmp.dart';

final _png = Uint8List.fromList(
  image.encodePng(image.Image(width: 2, height: 2)),
);

/// Pictures in files a file manager copies, each unlike the clipboard's
/// own picture ([_png]), which after a Finder copy is the file's icon.
final _shot = Uint8List.fromList(
  image.encodePng(image.Image(width: 3, height: 2)),
);
final _shot2 = Uint8List.fromList(
  image.encodePng(image.Image(width: 4, height: 2)),
);
final _shot3 = Uint8List.fromList(
  image.encodePng(image.Image(width: 5, height: 2)),
);

class _Paths extends PathProviderPlatform {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');

  void clearModel() => state = const ChatState();
}

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(imageEntries: []);
  @override
  Future<void> translateImage(String entryId) async {}

  void seedHistory({String translation = ''}) {
    state = state.copyWith(
      entries: [
        TranslationEntry(
          id: 'placed',
          source: 'Placed card',
          translation: translation,
          order: 0,
        ),
        const TranslationEntry(id: 'blank'),
      ],
    );
  }
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 2),
  );
}

/// Owner, 2026-11-23: Ctrl+V pastes a picture into every input that takes
/// pictures (Chat's and the Workshop's composers, Draw's references,
/// Translate), as a dropped one is taken; their text still pastes as text.
/// Paste in such a field's right-click menu does the same.
void main() {
  // Picture paste is for computers; these run as Linux.
  void testWidgets(String description, WidgetTesterCallback callback) {
    flutter_test.testWidgets(
      description,
      callback,
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );
  }

  late AppDatabase db;
  late ProviderContainer container;
  late AttachmentStore store;
  late Directory dir;
  late PathProviderPlatform originalPaths;
  late Future<Uint8List?> Function() originalClipboard;
  late Future<List<String>> Function() originalFiles;
  Uint8List? picture;
  String? text;
  late List<String> files;
  late int pictureReads;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('buddy-picture-paste');
    originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(dir.path);
    originalClipboard = readClipboardImage;
    originalFiles = readClipboardFiles;
    picture = _png;
    text = null;
    files = [];
    pictureReads = 0;
    readClipboardImage = () async {
      pictureReads++;
      return picture;
    };
    readClipboardFiles = () async => files;
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    store = AttachmentStore(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        chatControllerProvider.overrideWith(_Chat.new),
        translateControllerProvider.overrideWith(_Translate.new),
        drawControllerProvider.overrideWith(_Draw.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
        ocrServiceProvider.overrideWithValue(
          OcrService(resolveModel: () async => null),
        ),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Test',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'Test',
        caps: ent.ModelCapabilities(
          vision: true,
          documents: true,
          video: true,
          tools: true,
        ),
      ),
    );
    await container.read(providersControllerProvider.future);
  });

  tearDown(() async {
    readClipboardImage = originalClipboard;
    readClipboardFiles = originalFiles;
    container.dispose();
    await db.close();
    PathProviderPlatform.instance = originalPaths;
    dir.deleteSync(recursive: true);
  });

  Future<void> pump(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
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
    await tester.pumpWidget(l10nProviderHost(container, screen));
    await tester.pumpAndSettle();
  }

  /// Real time for the stores, codecs and isolates a paste reaches, until
  /// [until] holds.
  Future<void> settle(WidgetTester tester, {bool Function()? until}) async {
    for (var frame = 0; frame < 100; frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (until != null && until()) break;
      if (until == null && frame >= 5) break;
    }
  }

  /// Ctrl+V, then [settle].
  Future<void> paste(WidgetTester tester, {bool Function()? until}) async {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(tester, until: until);
  }

  /// A right-click on [field], which opens its menu.
  Future<void> rightClick(WidgetTester tester, Finder field) async {
    final gesture = await tester.startGesture(
      tester.getCenter(field),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await gesture.up();
    await gesture.removePointer();
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }
  }

  /// Paste chosen from [field]'s right-click menu, then [settle].
  Future<void> menuPaste(
    WidgetTester tester,
    Finder field, {
    bool Function()? until,
  }) async {
    await rightClick(tester, field);
    expect(find.text('Paste'), findsOneWidget);
    await tester.tap(find.text('Paste'));
    await settle(tester, until: until);
  }

  Future<void> focus(WidgetTester tester, Finder field) async {
    await tester.tap(field);
    await tester.pump();
  }

  ChatInputBar composerOf(WidgetTester tester) =>
      tester.widget<ChatInputBar>(find.byType(ChatInputBar));

  Finder composerField() => find.descendant(
    of: find.byType(ChatInputBar),
    matching: find.byType(EditableText),
  );

  for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
    final name = screen.runtimeType;

    testWidgets('$name stages a picture pasted into its composer', (
      tester,
    ) async {
      await pump(tester, screen);
      await focus(tester, composerField());
      await paste(
        tester,
        until: () => composerOf(tester).pendingImages.isNotEmpty,
      );
      expect(composerOf(tester).pendingImages, hasLength(1));
      expect(tester.widget<EditableText>(composerField()).controller.text, '');
    });

    testWidgets('$name pastes text on the clipboard as text', (tester) async {
      await pump(tester, screen);
      await focus(tester, composerField());
      text = 'Hello there';
      await paste(tester);
      expect(
        tester.widget<EditableText>(composerField()).controller.text,
        'Hello there',
      );
      expect(composerOf(tester).pendingImages, isEmpty);
      expect(pictureReads, 0);
    });

    testWidgets('$name stages a picture pasted from its composer\'s menu', (
      tester,
    ) async {
      await pump(tester, screen);
      await menuPaste(
        tester,
        composerField(),
        until: () => composerOf(tester).pendingImages.isNotEmpty,
      );
      expect(composerOf(tester).pendingImages, hasLength(1));
      expect(tester.widget<EditableText>(composerField()).controller.text, '');
    });

    testWidgets('$name\'s menu pastes text on the clipboard as text', (
      tester,
    ) async {
      text = 'Hello there';
      await pump(tester, screen);
      await menuPaste(tester, composerField());
      expect(
        tester.widget<EditableText>(composerField()).controller.text,
        'Hello there',
      );
      expect(composerOf(tester).pendingImages, isEmpty);
      expect(pictureReads, 0);
    });
  }

  testWidgets('Chat with no model chosen takes no pasted picture', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await ProviderRepo(db).deleteModel('m');
      container.invalidate(providersControllerProvider);
      await container.read(providersControllerProvider.future);
    });
    (container.read(chatControllerProvider.notifier) as _Chat).clearModel();
    await pump(tester, const ChatScreen());
    await focus(tester, composerField());
    await paste(tester);
    expect(composerOf(tester).pendingImages, isEmpty);
    // Nor does its menu offer one.
    await rightClick(tester, composerField());
    expect(find.text('Paste'), findsNothing);
    expect(pictureReads, 0);
  });

  testWidgets('Draw takes a pasted picture as a reference', (tester) async {
    await pump(tester, const DrawScreen());
    await focus(tester, find.byType(EditableText).last);
    await paste(
      tester,
      until: () =>
          container.read(drawControllerProvider).draft.references.isNotEmpty,
    );
    expect(container.read(drawControllerProvider).draft.references, [
      isA<ReferenceImage>().having((r) => r.mime, 'mime', 'image/png'),
    ]);
  });

  // APP-28: Windows' clipboard hands over an uncompressed BMP; every input
  // gets a PNG, as on Linux and macOS.
  testWidgets('Draw takes a Windows clipboard picture as a PNG reference', (
    tester,
  ) async {
    picture = windowsClipboardBmp(40, 30);
    await pump(tester, const DrawScreen());
    await focus(tester, find.byType(EditableText).last);
    await paste(
      tester,
      until: () =>
          container.read(drawControllerProvider).draft.references.isNotEmpty,
    );
    final reference = container
        .read(drawControllerProvider)
        .draft
        .references
        .single;
    expect(reference.mime, 'image/png');
    expect(isPng(reference.bytes), isTrue);
    final decoded = image.decodePng(reference.bytes)!;
    expect((decoded.width, decoded.height), (40, 30));
  });

  testWidgets('Draw\'s menu offers a Windows clipboard picture as a PNG', (
    tester,
  ) async {
    picture = windowsClipboardBmp(40, 30);
    await pump(tester, const DrawScreen());
    await rightClick(tester, find.byType(EditableText).last);
    // Made a PNG off the main isolate: the menu offers Paste once it is.
    await settle(tester, until: () => find.text('Paste').evaluate().isNotEmpty);
    await tester.tap(find.text('Paste'));
    await settle(
      tester,
      until: () =>
          container.read(drawControllerProvider).draft.references.isNotEmpty,
    );
    final reference = container
        .read(drawControllerProvider)
        .draft
        .references
        .single;
    expect(reference.mime, 'image/png');
    expect(isPng(reference.bytes), isTrue);
  });

  testWidgets('Draw takes a picture pasted from the menu as a reference', (
    tester,
  ) async {
    await pump(tester, const DrawScreen());
    await menuPaste(
      tester,
      find.byType(EditableText).last,
      until: () =>
          container.read(drawControllerProvider).draft.references.isNotEmpty,
    );
    expect(container.read(drawControllerProvider).draft.references, [
      isA<ReferenceImage>().having((r) => r.mime, 'mime', 'image/png'),
    ]);
  });

  group('Translate', () {
    List<ImageEntry> pictures() => container
        .read(translateControllerProvider)
        .imageEntries
        .where((entry) => entry.attachmentId != null)
        .toList();

    Finder fieldOf(String text) => find.byWidgetPredicate(
      (widget) => widget is EditableText && widget.controller.text == text,
    );

    testWidgets('the blank card takes a pasted picture as a new card', (
      tester,
    ) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      await pump(tester, const TranslateScreen());
      await focus(tester, fieldOf('').last);
      await paste(tester, until: () => pictures().isNotEmpty);
      expect(pictures(), hasLength(1));
      final id = pictures().single.attachmentId!;
      expect(await tester.runAsync(() => store.bytesOf(id)), _png);
    });

    testWidgets('a Windows clipboard picture is kept as a PNG', (tester) async {
      picture = windowsClipboardBmp(40, 30);
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      await pump(tester, const TranslateScreen());
      await focus(tester, fieldOf('').last);
      await paste(tester, until: () => pictures().isNotEmpty);
      final id = pictures().single.attachmentId!;
      final kept = (await tester.runAsync(() => store.bytesOf(id)))!;
      expect(isPng(kept), isTrue);
      expect(kept.length, lessThan(picture!.length));
    });

    testWidgets('the blank card\'s menu pastes a picture as a new card', (
      tester,
    ) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      await pump(tester, const TranslateScreen());
      await menuPaste(
        tester,
        fieldOf('').last,
        until: () => pictures().isNotEmpty,
      );
      expect(pictures(), hasLength(1));
    });

    testWidgets('a card with text keeps its own paste', (tester) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      await pump(tester, const TranslateScreen());
      await focus(tester, fieldOf('Placed card'));
      await paste(tester);
      expect(pictures(), isEmpty);
      // Nor does its menu offer a picture.
      await rightClick(tester, fieldOf('Placed card'));
      expect(find.text('Paste'), findsNothing);
      ContextMenuController.removeAny();
      await tester.pump();
      expect(pictureReads, 0);
      text = ' and more';
      await paste(tester);
      expect(fieldOf('Placed card and more'), findsOneWidget);
    });

    testWidgets('with no text field focused, a pasted picture makes a card', (
      tester,
    ) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      await pump(tester, const TranslateScreen());
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await paste(tester, until: () => pictures().isNotEmpty);
      expect(pictures(), hasLength(1));
    });

    // APP-29 line 1: a text card's translation and buttons are not text
    // fields, so the list around them pastes there too.
    testWidgets('with a card\'s translation focused, a pasted picture makes '
        'a card', (tester) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory(translation: 'Hola mundo');
      await pump(tester, const TranslateScreen());
      await focus(tester, fieldOf('Hola mundo'));
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorStateOfType<EditableTextState>()
            ?.widget
            .readOnly,
        isTrue,
      );
      await paste(tester, until: () => pictures().isNotEmpty);
      expect(pictures(), hasLength(1));
    });

    testWidgets('with a card\'s button focused, a pasted picture makes a '
        'card', (tester) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory(translation: 'Hola mundo');
      await pump(tester, const TranslateScreen());
      await focus(tester, fieldOf('Placed card'));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus?.context
            ?.findAncestorStateOfType<EditableTextState>(),
        isNull,
      );
      await paste(tester, until: () => pictures().isNotEmpty);
      expect(pictures(), hasLength(1));
    });
  });

  // Device check 996 (2026-11-28): after a picture file is copied in
  // Finder, the clipboard holds the file and, as its picture, only the
  // file's icon; ⌘V pasted the icon. A copied file now pastes as itself,
  // as a drop of it does on that input, and its icon is never read.
  group('files copied in a file manager', () {
    const ignored =
        'Paste images only. Unsupported files and folders were ignored.';

    /// [name] copied in a file manager: the clipboard holds its path, and
    /// its name as text, as Finder puts it there.
    String copy(String name, List<int> bytes) {
      final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
      files = [...files, file.path];
      text = files.map((path) => path.split('/').last).join('\n');
      return file.path;
    }

    Future<List<Uint8List?>> stored(
      WidgetTester tester,
      List<String> ids,
    ) async => [
      for (final id in ids)
        await tester.runAsync<Uint8List?>(() => store.bytesOf(id)),
    ];

    List<ImageEntry> pictures() => container
        .read(translateControllerProvider)
        .imageEntries
        .where((entry) => entry.attachmentId != null)
        .toList();

    Finder fieldOf(String text) => find.byWidgetPredicate(
      (widget) => widget is EditableText && widget.controller.text == text,
    );

    for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
      final name = screen.runtimeType;

      testWidgets('$name stages the copied picture file, not its icon', (
        tester,
      ) async {
        copy('shot.png', _shot);
        await pump(tester, screen);
        await focus(tester, composerField());
        await paste(
          tester,
          until: () => composerOf(tester).pendingImages.isNotEmpty,
        );
        final pending = composerOf(tester).pendingImages;
        expect(await stored(tester, pending), [_shot]);
        expect(
          tester.widget<EditableText>(composerField()).controller.text,
          '',
        );
        expect(pictureReads, 0);
      });

      testWidgets('$name\'s menu pastes the copied picture file, not its '
          'name', (tester) async {
        copy('shot.png', _shot);
        await pump(tester, screen);
        await menuPaste(
          tester,
          composerField(),
          until: () => composerOf(tester).pendingImages.isNotEmpty,
        );
        final pending = composerOf(tester).pendingImages;
        expect(await stored(tester, pending), [_shot]);
        expect(
          tester.widget<EditableText>(composerField()).controller.text,
          '',
        );
        expect(pictureReads, 0);
      });
    }

    testWidgets('Chat stages each of several copied pictures in order, as a '
        'drop of them does', (tester) async {
      copy('one.png', _shot);
      copy('two.png', _shot2);
      await pump(tester, const ChatScreen());
      await focus(tester, composerField());
      await paste(
        tester,
        until: () => composerOf(tester).pendingImages.length == 2,
      );
      final pending = composerOf(tester).pendingImages;
      expect(await stored(tester, pending), [_shot, _shot2]);
      expect(pictureReads, 0);
    });

    // PASTE-TXT B (owner, 2026-11-29): Chat's and the Workshop's message
    // boxes take every copied file their drop takes, as a drop of it does:
    // a text file or a PDF is attached as a pending file, not pasted as its
    // name, with the drop's size and type checks; a folder or a file the
    // drop refuses gets the drop's own message. Pictures paste as before.
    const refused =
        'Attachment too large or unsupported. Images: 10 MB; files: 20 MB; '
        'video: 10 MB and a video-capable model required.';

    List<String> docNames(WidgetTester tester) => [
      for (final doc in composerOf(tester).pendingDocs) doc.name,
    ];

    String typed(WidgetTester tester) =>
        tester.widget<EditableText>(composerField()).controller.text;

    for (final screen in <Widget>[const ChatScreen(), const WorkshopScreen()]) {
      final name = screen.runtimeType;

      testWidgets('$name attaches a copied text file, not its name', (
        tester,
      ) async {
        copy('notes.txt', 'Some notes'.codeUnits);
        await pump(tester, screen);
        await focus(tester, composerField());
        await paste(
          tester,
          until: () => composerOf(tester).pendingDocs.isNotEmpty,
        );
        expect(docNames(tester), ['notes.txt']);
        expect(
          await stored(tester, [composerOf(tester).pendingDocs.single.fileId]),
          [Uint8List.fromList('Some notes'.codeUnits)],
        );
        expect(typed(tester), '');
        expect(composerOf(tester).pendingImages, isEmpty);
        expect(pictureReads, 0);
        expect(find.text(ignored), findsNothing);
        expect(find.text(refused), findsNothing);
      });

      testWidgets('$name\'s menu attaches a copied text file, in place of '
          'the field\'s own Paste of its name', (tester) async {
        copy('notes.txt', 'Some notes'.codeUnits);
        await pump(tester, screen);
        await menuPaste(
          tester,
          composerField(),
          until: () => composerOf(tester).pendingDocs.isNotEmpty,
        );
        expect(docNames(tester), ['notes.txt']);
        expect(typed(tester), '');
        expect(pictureReads, 0);
      });

      testWidgets('$name attaches a picture, a text file and a PDF copied '
          'together, as a drop of them does', (tester) async {
        copy('shot.png', _shot);
        copy('notes.txt', 'Some notes'.codeUnits);
        copy('report.pdf', '%PDF-1.4\n%%EOF\n'.codeUnits);
        await pump(tester, screen);
        await focus(tester, composerField());
        await paste(
          tester,
          until: () =>
              composerOf(tester).pendingDocs.length == 2 &&
              composerOf(tester).pendingImages.isNotEmpty,
        );
        expect(await stored(tester, composerOf(tester).pendingImages), [_shot]);
        expect(docNames(tester), ['notes.txt', 'report.pdf']);
        expect(typed(tester), '');
        expect(find.text(ignored), findsNothing);
        expect(find.text(refused), findsNothing);
        expect(pictureReads, 0);
      });

      testWidgets('$name gives a copied folder, even one named like a '
          'file, the drop\'s own message', (tester) async {
        final folder = Directory('${dir.path}/Scans 2026.pdf')..createSync();
        files = [folder.path];
        text = 'Scans 2026.pdf';
        await pump(tester, screen);
        await focus(tester, composerField());
        await paste(
          tester,
          until: () => find.text(refused).evaluate().isNotEmpty,
        );
        expect(find.text(refused), findsOneWidget);
        expect(composerOf(tester).pendingDocs, isEmpty);
        expect(composerOf(tester).pendingImages, isEmpty);
        expect(typed(tester), '');
        expect(find.text(ignored), findsNothing);
        expect(pictureReads, 0);
      });

      testWidgets('$name gives a copied file its drop refuses the drop\'s '
          'own message', (tester) async {
        copy('setup.exe', const [0x4d, 0x5a]);
        await pump(tester, screen);
        await focus(tester, composerField());
        await paste(
          tester,
          until: () => find.text(refused).evaluate().isNotEmpty,
        );
        expect(find.text(refused), findsOneWidget);
        expect(composerOf(tester).pendingDocs, isEmpty);
        expect(typed(tester), '');
        expect(pictureReads, 0);
      });
    }

    testWidgets('Chat checks a copied file\'s size as its drop does', (
      tester,
    ) async {
      final big = File('${dir.path}/big.txt');
      big.openSync(mode: FileMode.write)
        ..truncateSync(20 * 1024 * 1024 + 1)
        ..closeSync();
      files = [big.path];
      text = 'big.txt';
      await pump(tester, const ChatScreen());
      await focus(tester, composerField());
      await paste(
        tester,
        until: () => find.text(refused).evaluate().isNotEmpty,
      );
      expect(find.text(refused), findsOneWidget);
      expect(composerOf(tester).pendingDocs, isEmpty);
      expect(typed(tester), '');
    });

    // Explorer's Copy puts the files and no text: the key and the menu
    // pasted nothing before; they attach the file now.
    flutter_test.testWidgets('Windows: Chat attaches a copied text file, '
        'with the key and from the menu', (tester) async {
      copy('notes.txt', 'Some notes'.codeUnits);
      text = null;
      await pump(tester, const ChatScreen());
      await focus(tester, composerField());
      await paste(
        tester,
        until: () => composerOf(tester).pendingDocs.isNotEmpty,
      );
      expect(docNames(tester), ['notes.txt']);
      await menuPaste(
        tester,
        composerField(),
        until: () => composerOf(tester).pendingDocs.length == 2,
      );
      expect(docNames(tester), ['notes.txt', 'notes.txt']);
      expect(typed(tester), '');
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('Draw\'s prompt, which takes only pictures, still pastes a '
        'copied text file\'s name', (tester) async {
      copy('notes.txt', 'Some notes'.codeUnits);
      await pump(tester, const DrawScreen());
      await focus(tester, find.byType(EditableText).last);
      await paste(tester);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).last)
            .controller
            .text,
        'notes.txt',
      );
      expect(container.read(drawControllerProvider).draft.references, isEmpty);
      expect(find.text(ignored), findsNothing);
      expect(pictureReads, 0);
    });

    testWidgets('the blank Translate card, which takes only pictures, still '
        'pastes a copied text file\'s name', (tester) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      copy('notes.txt', 'Some notes'.codeUnits);
      await pump(tester, const TranslateScreen());
      await focus(tester, fieldOf('').last);
      await paste(tester);
      expect(fieldOf('notes.txt'), findsOneWidget);
      expect(pictures(), isEmpty);
      expect(find.text(ignored), findsNothing);
      expect(pictureReads, 0);
    });

    testWidgets('Draw takes the copied picture file as a reference', (
      tester,
    ) async {
      copy('shot.png', _shot);
      await pump(tester, const DrawScreen());
      await focus(tester, find.byType(EditableText).last);
      await paste(
        tester,
        until: () =>
            container.read(drawControllerProvider).draft.references.isNotEmpty,
      );
      final references = container
          .read(drawControllerProvider)
          .draft
          .references;
      expect(references.map((r) => r.bytes), [_shot]);
      expect(pictureReads, 0);
    });

    testWidgets('Draw takes copied pictures up to its limit, as a drop does', (
      tester,
    ) async {
      copy('one.png', _shot);
      copy('two.png', _shot2);
      copy('three.png', _shot3);
      await pump(tester, const DrawScreen());
      await focus(tester, find.byType(EditableText).last);
      await paste(
        tester,
        until: () =>
            container.read(drawControllerProvider).draft.references.length == 2,
      );
      await settle(tester);
      final references = container
          .read(drawControllerProvider)
          .draft
          .references;
      expect(references.map((r) => r.bytes), [_shot, _shot2]);
      expect(
        find.text('Remove a reference image before adding another.'),
        findsOneWidget,
      );
    });

    testWidgets('the blank Translate card makes a card of each copied '
        'picture, in order', (tester) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      copy('one.png', _shot);
      copy('two.png', _shot2);
      await pump(tester, const TranslateScreen());
      await focus(tester, fieldOf('').last);
      await paste(tester, until: () => pictures().length == 2);
      final ids = [for (final entry in pictures()) entry.attachmentId!];
      expect(await stored(tester, ids), [_shot, _shot2]);
      expect(pictureReads, 0);
    });

    testWidgets('Translate\'s list takes no copied text file: it says only '
        'pictures paste', (tester) async {
      (container.read(translateControllerProvider.notifier) as _Translate)
          .seedHistory();
      copy('notes.txt', 'Some notes'.codeUnits);
      await pump(tester, const TranslateScreen());
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pump();
      await paste(tester);
      expect(pictures(), isEmpty);
      expect(find.text(ignored), findsOneWidget);
      expect(find.text('The clipboard holds no picture.'), findsNothing);
      expect(pictureReads, 0);
    });
  });
}
