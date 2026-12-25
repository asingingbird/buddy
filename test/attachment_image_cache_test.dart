import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_image.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/ocr/ocr_history_card.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A 600x400 PNG, padded to 2 MiB as a camera photo's file would be
/// (decoders stop at IEND).
final Uint8List _png = () {
  final png = img.encodePng(img.Image(width: 600, height: 400));
  return Uint8List(2 * 1024 * 1024)..setRange(0, png.length, png);
}();

/// Hands out a fresh copy per read, as a file read does.
class _Store extends AttachmentStore {
  _Store(super.db);
  var reads = 0;
  @override
  Future<Uint8List?> bytesOf(String id) async {
    reads++;
    return Uint8List.fromList(_png);
  }
}

/// Lets pictures load: their reads and decodes run outside the fake clock.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

/// CHAT-52: a stored picture's place in the image cache is keyed by its
/// attachment and decode size, not by its bytes, so a cache entry holds no
/// copy of the file, and a screen shown again reuses its decoded pictures
/// rather than reading every file again.
void main() {
  testWidgets('Chat\'s pictures: a chat opened three times reads each file '
      'once and keeps one cache entry per picture', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.reset);
    final cache = PaintingBinding.instance.imageCache..clear();
    addTearDown(cache.clear);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final store = _Store(db);
    const pictures = 8;

    Widget chat() => ProviderScope(
      overrides: [attachmentStoreProvider.overrideWithValue(store)],
      child: l10nHost(
        SingleChildScrollView(
          child: Wrap(
            children: [
              for (var i = 0; i < pictures; i++)
                MessageImage(fileId: 'picture-$i'),
            ],
          ),
        ),
        scaffold: true,
      ),
    );

    for (var visit = 0; visit < 3; visit++) {
      await tester.pumpWidget(chat());
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final images = tester.widgetList<Image>(find.byType(Image));
      expect(images, hasLength(pictures));
      for (final image in images) {
        expect(image.image, isA<AttachmentImage>());
      }
      // Each picture shown, with its viewer button.
      expect(find.bySemanticsLabel('Open image viewer'), findsNWidgets(8));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }
    expect(store.reads, pictures, reason: 'each file read once');
    expect(cache.currentSize, pictures);
  });

  // DRAW-41 line 3: the History drawer and the Workshop's Attach a Draw
  // session draw these.
  testWidgets("Draw's session thumbnails: a list opened three times reads "
      'each file once and keeps one entry per thumbnail', (tester) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(800, 1600);
    addTearDown(tester.view.reset);
    final cache = PaintingBinding.instance.imageCache..clear();
    addTearDown(cache.clear);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final store = _Store(db);
    const sessions = 10;

    Widget list() => ProviderScope(
      overrides: [attachmentStoreProvider.overrideWithValue(store)],
      child: l10nHost(
        SingleChildScrollView(
          child: Column(
            children: [
              for (var i = 0; i < sessions; i++)
                DrawSessionThumb(fileId: 'session-$i'),
            ],
          ),
        ),
        scaffold: true,
      ),
    );

    final seen = <ImageProvider>[];
    for (var open = 0; open < 3; open++) {
      await tester.pumpWidget(list());
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(sessions));
      for (final image in images) {
        expect(image.image, isA<AttachmentImage>());
        // The 44 px tile's shorter side at DPR 2.
        expect((image.image as AttachmentImage).width, 88);
      }
      expect(find.byType(RawImage), findsNWidgets(sessions));
      seen.addAll(images.map((image) => image.image));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }
    expect(store.reads, sessions, reason: 'each file read once');
    expect(cache.currentSize, sessions);
    for (final provider in seen) {
      final key = await provider.obtainKey(ImageConfiguration.empty);
      expect(key, isNot(isA<ResizeImageKey>()));
      expect(cache.containsKey(key), isTrue);
    }
  });

  testWidgets("the message box's pending photos: each file is read once "
      'however often the box is built, and sent photos leave no copy of '
      'their file in the cache', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 900);
    addTearDown(tester.view.reset);
    final cache = PaintingBinding.instance.imageCache..clear();
    addTearDown(cache.clear);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final store = _Store(db);
    final controller = TextEditingController();
    addTearDown(controller.dispose);

    Widget box(List<String> pending) => ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
      ],
      child: l10nHost(
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatInputBar(
            controller: controller,
            sending: false,
            canSend: true,
            onSend: () {},
            onStop: () {},
            onAttach: () {},
            onCamera: () {},
            pendingImages: pending,
            onRemoveImage: (_) {},
            onReplaceImage: (_, _) {},
            canAttach: true,
            onAttachDoc: () {},
            pendingDocs: const [],
            onRemoveDoc: (_) {},
            canAttachDoc: true,
          ),
        ),
        scaffold: true,
      ),
    );

    // Three messages of four photos, attached and sent in turn; each box is
    // built twice, as when a chat with a draft is left and opened again.
    final seen = <ImageProvider>[];
    for (var message = 0; message < 3; message++) {
      final pending = [for (var i = 0; i < 4; i++) 'photo-$message-$i'];
      for (var build = 0; build < 2; build++) {
        await tester.pumpWidget(box(pending));
        await _settle(tester);
        final images = tester.widgetList<Image>(find.byType(Image)).toList();
        expect(images, hasLength(4));
        for (final image in images) {
          expect(image.image, isA<AttachmentImage>());
          // The 56 px picture's shorter side at DPR 1.
          expect((image.image as AttachmentImage).width, 56);
        }
        expect(find.byType(RawImage), findsNWidgets(4));
        seen.addAll(images.map((image) => image.image));
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      }
      // Sent: the box is empty again.
      await tester.pumpWidget(box(const []));
      await _settle(tester);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(store.reads, 12, reason: 'each file read once');
    expect(cache.currentSize, 12);
    for (final provider in seen) {
      final key = await provider.obtainKey(ImageConfiguration.empty);
      expect(key, isNot(isA<ResizeImageKey>()));
      expect(cache.containsKey(key), isTrue);
    }
  });

  testWidgets('the share screen opened three times reads each stored picture '
      'once; a picture in hand keeps one entry', (tester) async {
    // At DPR 3 a landscape picture's 56 px square needs 168 pixels on its
    // shorter side.
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(3600, 7200);
    addTearDown(tester.view.reset);
    final cache = PaintingBinding.instance.imageCache..clear();
    addTearDown(cache.clear);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final store = _Store(db);
    const stored = 8;
    // A Draw reference picture: bytes in hand, not in the store.
    final reference = Uint8List.fromList(
      img.encodePng(img.Image(width: 300, height: 200)),
    );
    final turns = [
      for (var t = 0; t < stored; t++)
        ShareTurn(
          messageIds: {'u$t', 'a$t'},
          prompt: 'Look at this $t',
          promptImages: [ShareImage.stored('photo-$t')],
          reply: 'Reply $t',
        ),
      ShareTurn(
        messageIds: const {'draw'},
        prompt: 'Like this',
        promptImages: [ShareImage.inMemory(reference)],
      ),
    ];

    for (var visit = 0; visit < 3; visit++) {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            attachmentStoreProvider.overrideWithValue(store),
          ],
          child: l10nHost(SharePage(turns: turns, initial: 0)),
        ),
      );
      await _settle(tester);
      final images = tester.widgetList<Image>(find.byType(Image)).toList();
      expect(images, hasLength(stored + 1));
      expect(images.where((i) => i.image is AttachmentImage), hasLength(8));
      for (final image in images.where((i) => i.image is AttachmentImage)) {
        expect((image.image as AttachmentImage).width, 168);
        final raw = tester.widget<RawImage>(
          find.descendant(
            of: find.byWidget(image),
            matching: find.byType(RawImage),
          ),
        );
        // The 600x400 picture decoded 168 px high, not 168 px wide.
        expect(raw.image!.height, 168);
      }
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    }
    expect(store.reads, stored, reason: 'each stored file read once');
    expect(cache.currentSize, stored + 1);
  });

  testWidgets('an OCR card draws a stored picture from its attachment, and '
      'one not saved yet from the bytes in hand', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1200);
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final store = _Store(db);
    for (final stored in [true, false]) {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [attachmentStoreProvider.overrideWithValue(store)],
          child: l10nHost(
            SingleChildScrollView(
              child: OcrHistoryCard(
                key: ValueKey(stored),
                entry: OcrEntry(
                  id: 'card',
                  attachmentId: stored ? 'stored' : null,
                  imageBytes: stored ? null : Uint8List.fromList(_png),
                  phase: OcrPhase.done,
                ),
              ),
            ),
            scaffold: true,
          ),
        ),
      );
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      final picture = tester.widget<Image>(find.byType(Image).first).image;
      if (stored) {
        expect(picture, isA<AttachmentImage>());
        expect((picture as AttachmentImage).fileId, 'stored');
      } else {
        // Keyed by an object of its own, never the bytes.
        expect(picture, isA<ResizeImage>());
        expect(
          (picture as ResizeImage).imageProvider,
          isNot(isA<MemoryImage>()),
        );
      }
    }
    await tester.pumpWidget(const SizedBox());
    // The card's own timers end.
    await tester.pump(const Duration(seconds: 5));
  });

  // CHAT-52's OCR card: a card added by a read is drawn from the picked
  // bytes, then saved, then left by a newer card.
  testWidgets('an OCR card read here decodes its picture once, keeps that '
      'decode once it is saved, and gives it back when it goes', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1200);
    addTearDown(tester.view.reset);
    final cache = PaintingBinding.instance.imageCache..clear();
    addTearDown(cache.clear);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final store = _Store(db);
    final picked = Uint8List.fromList(_png);

    Future<ImageProvider> show(OcrEntry entry) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [attachmentStoreProvider.overrideWithValue(store)],
          child: l10nHost(
            SingleChildScrollView(
              child: OcrHistoryCard(key: const ValueKey('card'), entry: entry),
            ),
            scaffold: true,
          ),
        ),
      );
      await _settle(tester);
      expect(find.byType(RawImage), findsOneWidget);
      return tester.widget<Image>(find.byType(Image).first).image;
    }

    // As the read adds it: the picked bytes, not saved yet.
    final read = await show(
      OcrEntry(id: 'card', imageBytes: picked, phase: OcrPhase.working),
    );
    expect(read, isA<ResizeImage>());
    expect((read as ResizeImage).imageProvider, isNot(isA<MemoryImage>()));
    expect(cache.currentSize, 1);
    // Saved, the newest card keeping its bytes; then a newer card takes
    // them back. The same decode serves, and the file is not read.
    for (final bytes in [picked, null]) {
      final saved = await show(
        OcrEntry(
          id: 'card',
          imageBytes: bytes,
          attachmentId: 'att-1',
          phase: OcrPhase.done,
        ),
      );
      expect(saved, same(read));
      expect(cache.currentSize, 1);
      expect(store.reads, 0);
    }
    // Gone: nothing can ask for its decode by that key again.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(cache.currentSize, 0);
    // Shown again: drawn from its attachment, which the cache keeps.
    final again = await show(
      const OcrEntry(id: 'card', attachmentId: 'att-1', phase: OcrPhase.done),
    );
    expect(again, isA<AttachmentImage>());
    expect(cache.currentSize, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 5));
    expect(cache.currentSize, 1);
  });

  group('the decode size', () {
    final store = _Store(AppDatabase(NativeDatabase.memory()));

    test('cover bounds the shorter side, never enlarging', () {
      const pixels = 200;
      final cover = AttachmentImage.cover(store, 'a', pixels);
      final wide = cover.targetSize(3000, 1000);
      expect((wide.width, wide.height), (null, 200));
      final tall = cover.targetSize(1000, 3000);
      expect((tall.width, tall.height), (200, null));
      final small = cover.targetSize(120, 80);
      expect((small.width, small.height), (null, 80));
    });

    test('fit keeps the shape within the box, never enlarging', () {
      final fit = AttachmentImage.fit(store, 'a', width: 800, height: 600);
      final wide = fit.targetSize(4000, 1000);
      expect((wide.width, wide.height), (800, 200));
      final tall = fit.targetSize(1000, 4000);
      expect((tall.width, tall.height), (150, 600));
      final small = fit.targetSize(400, 300);
      expect((small.width, small.height), (400, 300));
    });

    test('the key is the store, the attachment and the size', () {
      final other = _Store(AppDatabase(NativeDatabase.memory()));
      expect(
        AttachmentImage.cover(store, 'a', 200),
        AttachmentImage.cover(store, 'a', 200),
      );
      expect(
        AttachmentImage.cover(store, 'a', 200),
        isNot(AttachmentImage.cover(store, 'a', 400)),
      );
      expect(
        AttachmentImage.cover(store, 'a', 200),
        isNot(AttachmentImage.cover(store, 'b', 200)),
      );
      expect(
        AttachmentImage.cover(store, 'a', 200),
        isNot(AttachmentImage.cover(other, 'a', 200)),
      );
      expect(
        AttachmentImage.fit(store, 'a', width: 200, height: 100),
        isNot(AttachmentImage.cover(store, 'a', 200)),
      );
    });
  });
}
