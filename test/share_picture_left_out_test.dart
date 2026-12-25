import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/share/html_pdf.dart' show htmlPdfProvider;
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A picture that is there; one whose file is gone; one no browser can
/// show.
class _Store extends AttachmentStore {
  _Store(super.db);

  static final kept = img.encodePng(img.Image(width: 4, height: 3));

  /// A JPEG with its place, time and camera, and a WebP turned by its EXIF
  /// orientation (6), as Chat keeps them (owner, 2026-11-27).
  static final gps = File(
    'test/fixtures/pictures/gps_small.jpg',
  ).readAsBytesSync();
  static final webp = File(
    'test/fixtures/pictures/gps_wide.webp',
  ).readAsBytesSync();

  @override
  Future<Uint8List?> bytesOf(String id) async => switch (id) {
    'kept' => kept,
    'gps' => gps,
    'webp' => webp,
    'unreadable' => Uint8List.fromList([1, 2, 3, 4, 5, 6]),
    _ => null,
  };
}

/// The web page Share makes of [turns], all checked, in [locale].
Future<dom.Document> _sharedPage(
  WidgetTester tester,
  List<ShareTurn> turns, {
  Locale locale = const Locale('en'),
}) async {
  final l10n = lookupAppLocalizations(locale);
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  final delivered = <ShareFile>[];
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
        htmlPdfProvider.overrideWithValue(null),
      ],
      child: l10nHost(
        SharePage(
          turns: turns,
          initial: 0,
          title: 'Piers',
          deliver: (share) async {
            delivered.add(share);
            return SaveDocumentOutcome.saved;
          },
        ),
        locale: locale,
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(l10n.shareSelectAll));
  await tester.pumpAndSettle();
  await tester.tap(find.text(l10n.actionShare));
  await tester.pumpAndSettle();
  // The page is made in an isolate.
  final ready = find.textContaining(RegExp(r'\d+(?:\.\d+)? (?:KB|MB)$'));
  await tester.runAsync(() async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (ready.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump();
    }
  });
  await tester.pumpAndSettle();
  await tester.tap(find.text(l10n.shareFormatWeb));
  await tester.pumpAndSettle();
  await tester.tap(find.text(l10n.actionShare).last);
  await tester.pumpAndSettle();
  await tester.pumpWidget(const SizedBox());
  await tester.runAsync(db.close);
  return parse(utf8.decode(delivered.single.bytes));
}

/// The bytes of [image], an `<img>` with a data address.
Uint8List _bytesOf(dom.Element image) {
  final src = image.attributes['src']!;
  return base64Decode(src.substring(src.indexOf(',') + 1));
}

/// The page's pictures and placeholders, in order, in [selector].
List<dom.Element> _media(dom.Document page, String selector) =>
    page.querySelector(selector)!.children;

/// CHAT-56.5 A (owner, 2026-11-27): a picture whose file is gone, or that
/// no browser can show (ORIG-SHARE B), is still left out of a shared web
/// page and its PDF (CHAT-54 line 4), but its place shows the broken-picture
/// glyph and "Picture left out" at a thumbnail's size, so the reader can
/// tell it was there.
void main() {
  for (final (locale, label) in const [
    (Locale('en'), 'Picture left out'),
    (Locale('zh'), '已略去图片'),
  ]) {
    testWidgets('a left-out picture keeps its place in the shared page '
        '(${locale.languageCode})', (tester) async {
      final page = await _sharedPage(tester, const [
        ShareTurn(
          messageIds: {'u1', 'a1'},
          prompt: 'Are these the same pier?',
          promptImages: [
            ShareImage.stored('kept'),
            ShareImage.stored('gone'),
            ShareImage.stored('unreadable'),
          ],
          reply: 'Yes, both are pier 3.',
        ),
        ShareTurn(
          messageIds: {'a2'},
          pictures: [
            ShareImage.stored('gone-result'),
            ShareImage.stored('kept'),
          ],
        ),
      ], locale: locale);

      // The prompt's three: the picture, then two placeholders.
      final asked = _media(page, '.media');
      expect(asked.map((e) => e.localName), ['img', 'span', 'span']);
      for (final placeholder in asked.skip(1)) {
        expect(placeholder.classes, contains('missing'));
        expect(placeholder.attributes['role'], 'img');
        expect(placeholder.attributes['aria-label'], label);
        expect(placeholder.text, label);
        expect(placeholder.querySelector('svg path'), isNotNull);
      }
      // A Draw card's results: the lost one first, in its own cell.
      final results = _media(page, '.pictures');
      expect(results.map((e) => e.localName), ['span', 'img']);
      expect(results.first.classes, contains('missing'));
      expect(results.first.text, label);
      expect(page.querySelectorAll('img'), hasLength(2));
      // At a thumbnail's size; a square cell among a card's results.
      final style = page.querySelector('style')!.text;
      expect(style, contains('.missing{box-sizing:border-box;width:96px;'));
      expect(style, contains('height:96px;'));
      expect(
        style,
        contains('.pictures .missing{width:100%;height:auto;aspect-ratio:1}'),
      );
    });
  }

  // ORIG-SHARE B (owner, 2026-11-27): "the attachment is added / uploaded by
  // user, we just accept, we do not take the responsibility to remove the
  // sensitive data, leave that to user". A shared page holds each photo as
  // it is stored, its place, time and camera with it; a WebP's thumbnail is
  // turned as Buddy turns it.
  testWidgets('photos go into the shared page as they are stored', (
    tester,
  ) async {
    final page = await _sharedPage(tester, const [
      ShareTurn(
        messageIds: {'u1', 'a1'},
        prompt: 'Where was this?',
        promptImages: [ShareImage.stored('gps'), ShareImage.stored('webp')],
        reply: 'New York.',
      ),
      ShareTurn(messageIds: {'a2'}, pictures: [ShareImage.stored('gps')]),
    ]);

    final asked = page.querySelectorAll('.media img');
    expect(asked, hasLength(2));
    expect(_bytesOf(asked[0]), _Store.gps);
    expect(img.decodeJpgExif(_bytesOf(asked[0]))!.gpsIfd.gpsLatitudeRef, 'N');
    expect(asked[0].attributes['style'], isNull);
    expect(_bytesOf(asked[1]), _Store.webp);
    expect(
      asked[1].attributes['style'],
      'image-orientation:none;transform:rotate(90deg)',
    );
    final result = page.querySelector('.pictures img')!;
    expect(_bytesOf(result), _Store.gps);
  });
}
