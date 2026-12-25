import 'dart:convert';
import 'dart:io' show zlib;
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart'
    show annotatedChatImage;
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/hidden_details_samples.dart';
import 'support/l10n_host.dart';
import 'support/photo_samples.dart';
import 'support/tooltip_finder.dart';

/// A photo-like picture: smooth colour with a camera's grain, so its PNG is
/// about four times its JPEG, as a phone photo's is.
img.Image _photo(int width, int height) {
  final picture = img.Image(width: width, height: height);
  var seed = 12345;
  for (final pixel in picture) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    final grain = seed % 17 - 8;
    pixel
      ..r = (pixel.x * 255 ~/ width + grain).clamp(0, 255)
      ..g = (pixel.y * 255 ~/ height + grain).clamp(0, 255)
      ..b = (128 + (pixel.x + pixel.y) % 64 + grain).clamp(0, 255);
  }
  return picture;
}

/// The pending photo is `photo`; what is saved is kept, as `annotated`.
class _Store extends AttachmentStore {
  _Store(this.db, this.photo) : super(db);
  final AppDatabase db;
  final Uint8List photo;
  final saved = <(Uint8List, String)>[];

  @override
  Future<Uint8List?> bytesOf(String id) async => id == 'photo' ? photo : null;

  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    saved.add((bytes, mime));
    return 'annotated';
  }
}

/// The message box with one pending photo, `photo`, whose Annotate is
/// pressed and whose editor gives back [edited] as Apply would. What
/// replaced the photo, as (old id, new id).
Future<List<(String, String)>> _annotate(
  WidgetTester tester,
  _Store store,
  Uint8List edited,
) async {
  final replaced = <(String, String)>[];
  final controller = TextEditingController();
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(store.db),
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
            pendingImages: const ['photo'],
            onRemoveImage: (_) {},
            onReplaceImage: (oldId, newId) => replaced.add((oldId, newId)),
            canAttach: true,
            onAttachDoc: () {},
            pendingDocs: const [],
            onRemoveDoc: (_) {},
            canAttachDoc: true,
          ),
        ),
        scaffold: true,
        messages: true,
      ),
    ),
  );
  await tester.pump();
  await tester.tap(findTooltip(AppLocalizationsEn().annotateImageNumbered(1)));
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(find.byType(AnnotationEditor), findsOneWidget);
  tester
      .state<NavigatorState>(find.byType(Navigator).first)
      .pop(AnnotationResult(mode: AnnotationMode.annotate, bytes: edited));
  // The photo is made in an isolate.
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(find.byType(AnnotationEditor), findsNothing);
  return replaced;
}

/// CHAT-54 line 1: a marked-up Chat or Workshop photo (the message box and
/// its thumbnails are shared) is stored as a JPEG of at most 2048 px, not the
/// annotation editor's full-size PNG, and carries nothing of the photo it
/// marks up, such as where it was taken (owner, 2026-11-27: "we should not
/// copy anything to that photo").
void main() {
  testWidgets('Annotate stores the marked-up photo as a JPEG of the same '
      'size, not the PNG the editor gives back, with nothing of the '
      'photo\'s details', (tester) async {
    final picture = _photo(768, 1024);
    final taken = picture.clone()
      ..exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654)
      ..exif.imageIfd.make = 'PrivateCam'
      ..iccProfile = img.IccProfile(
        'icc',
        img.IccProfileCompression.none,
        Uint8List.fromList(utf8.encode('the photo profile')),
      );
    final encoded = img.encodeJpg(taken, quality: 90);
    // XMP, IPTC, a comment and a C2PA record too.
    final jpeg = Uint8List.fromList([
      ...encoded.take(2),
      ...jpegSegment(0xE1, [
        ...ascii.encode('http://ns.adobe.com/xap/1.0/\x00'),
        ...utf8.encode('<x:xmpmeta>New York</x:xmpmeta>'),
      ]),
      ...jpegSegment(0xED, ascii.encode('Photoshop 3.0\x008BIM New York')),
      ...jpegSegment(0xFE, ascii.encode('PrivateCam comment')),
      ...c2paSegments(),
      ...encoded.skip(2),
    ]);
    // What the editor's Apply hands back: the photo with its markup, at
    // the photo's size, as PNG.
    final png = (await tester.runAsync(() async {
      final marked = img.drawLine(
        picture.clone(),
        x1: 100,
        y1: 100,
        x2: 600,
        y2: 900,
        color: img.ColorRgb8(230, 30, 30),
        thickness: 12,
      );
      // Whatever the editor's picture held would not go either: text in
      // it, and a stand-in profile that is no ICC profile, are left out
      // too.
      final encoded = img.encodePng(marked);
      return Uint8List.fromList([
        ...encoded.take(33),
        ...chunkOf('iCCP', [
          ...ascii.encode('editor'),
          0,
          0,
          ...zlib.encode(ascii.encode('the editor profile')),
        ], png: true),
        ...chunkOf('tEXt', [
          ...ascii.encode('Comment'),
          0,
          ...ascii.encode('PrivateCam New York'),
        ], png: true),
        ...encoded.skip(33),
      ]);
    }))!;
    expect(img.decodePng(png)!.iccProfile, isNotNull);
    final store = _Store(AppDatabase(NativeDatabase.memory()), jpeg);
    addTearDown(() => tester.runAsync(store.db.close));

    final replaced = await _annotate(tester, store, png);

    expect(store.saved, hasLength(1));
    final (bytes, mime) = store.saved.single;
    expect(mime, 'image/jpeg');
    expect(bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
    final stored = img.decodeJpg(bytes)!;
    expect((stored.width, stored.height), (768, 1024));
    // About a quarter of the PNG, as for a phone photo.
    expect(bytes.length, lessThan(png.length ~/ 2));
    // Its JFIF header and what draws it; no APP1 to APP15 or comment.
    expect([
      for (final (marker, _) in jpegParts(bytes).$1)
        if ((marker >= 0xE1 && marker <= 0xEF) || marker == 0xFE) marker,
    ], isEmpty);
    expect(img.decodeJpgExif(bytes)?.gpsIfd.gpsLatitudeRef, isNull);
    expect(stored.iccProfile, isNull);
    for (final detail in ['PrivateCam', 'New York', 'c2pa', 'profile']) {
      expect(latin1.decode(bytes), isNot(contains(detail)), reason: detail);
    }
    expect(replaced, [('photo', 'annotated')]);
  });

  // COLOUR-PROFILE B (owner, 2026-11-27): a remade picture keeps its
  // original's colour profile only where its pixels are still in that
  // profile's colours. The annotation editor's are not: Flutter turns a
  // photo's colours into sRGB as it decodes it (Impeller) or draws it
  // (Skia), and its PNG holds no profile, so the marked-up photo carries
  // none, and looks right without one.
  testWidgets('the editor gives back the photo in sRGB, so the marked-up '
      'photo carries no profile', (tester) async {
    final photo = img.encodePng(
      tagged(
        img.fill(
          img.Image(width: 640, height: 480),
          color: img.ColorRgb8(60, 180, 90),
        ),
        adobeRgbProfile,
      ),
    );
    AnnotationResult? result;
    await tester.pumpWidget(
      ProviderScope(
        child: l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<AnnotationResult>(
                  MaterialPageRoute(
                    builder: (_) =>
                        AnnotationEditor(imageBytes: photo, allowMask: false),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
          scaffold: true,
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    // The editor decodes the photo, with a spinner until it has.
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
      if (i > 5 && find.byType(CircularProgressIndicator).evaluate().isEmpty) {
        break;
      }
    }
    await tester.pumpAndSettle();
    // A short line in the top left corner, so Apply makes a picture.
    final canvas = tester.getRect(
      find.byWidgetPredicate(
        (widget) =>
            widget is CustomPaint &&
            widget.painter.runtimeType.toString() == '_EditorPainter',
      ),
    );
    await tester.dragFrom(
      canvas.topLeft + const Offset(4, 4),
      const Offset(12, 0),
    );
    await tester.pump();
    await tester.tap(find.text(AppLocalizationsEn().annotateApply));
    await tester.pump();
    for (var i = 0; i < 200 && result == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final edited = img.decodePng(result!.bytes)!;
    expect(edited.iccProfile, isNull);
    // Adobe RGB's (60, 180, 90) is about sRGB's (0, 181, 83): the editor's
    // pixels are the photo's colours in sRGB, not its numbers.
    final pixel = edited.getPixel(480, 360);
    expect(pixel.r, lessThan(30));
    expect(pixel.g, closeTo(181, 6));
    expect(pixel.b, closeTo(83, 6));
    final stored = annotatedChatImage(result!.bytes);
    expect(profileOf(stored), isNull);
    expect(latin1.decode(stored), isNot(contains('ICC_PROFILE')));
  });

  testWidgets('an annotation that cannot be made a photo is refused as an '
      'attachment is, and the photo stays', (tester) async {
    final jpeg = Uint8List.fromList(img.encodeJpg(_photo(64, 64)));
    final store = _Store(AppDatabase(NativeDatabase.memory()), jpeg);
    addTearDown(() => tester.runAsync(store.db.close));

    final replaced = await _annotate(
      tester,
      store,
      Uint8List.fromList([1, 2, 3, 4, 5, 6, 7, 8]),
    );

    expect(store.saved, isEmpty);
    expect(replaced, isEmpty);
    expect(find.text(AppLocalizationsEn().chatAttachmentLimit), findsOneWidget);
  });
}
