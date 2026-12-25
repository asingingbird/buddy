import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show CheckedState;

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_missing_picture.dart';
import 'package:buddy/features/share/html_pdf.dart' show htmlPdfProvider;
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// DRAW-45.2 A (owner, 2026-11-28): a Draw edit's reference picture whose
/// file is gone keeps its place on a shared page and its PDF as the
/// existing "Picture left out" placeholder, as its card keeps it with the
/// missing tile and as CHAT-56.5 A keeps a gone picture's place, and the
/// share screen counts it. A reference that is a copy of a hidden picture
/// is still left out.
final _kept = Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 3)));

/// The card's result is there; nothing else is stored.
class _Store extends AttachmentStore {
  _Store(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) async => id == 'out' ? _kept : null;
}

/// An edit given two pictures, the first of them lost, with one result.
const _card = DrawAttempt(
  id: 'card',
  request: ImageRequest(
    modelRef: 'p/gpt',
    prompt: 'Put the cat from the first picture on the sofa',
    missingReferences: [0],
  ),
  candidates: [DrawCandidate(fileId: 'out', mime: 'image/png', index: 0)],
);

DrawAttempt _withKept(DrawAttempt card) => DrawAttempt(
  id: card.id,
  request: card.request.copyWith(
    references: [ReferenceImage(bytes: _kept, mime: 'image/png')],
  ),
  candidates: card.candidates,
);

List<ShareTurn> _turns(
  List<DrawAttempt> cards, {
  bool Function(ReferenceImage reference)? isHiddenCopy,
}) => drawShareTurns(
  cards,
  isHiddenCopy: isHiddenCopy ?? (_) => false,
  modelName: (_) => 'GPT Image 1',
  failure: (_) => null,
);

/// Opens the real Share screen on [turns], all checked, in [locale]; with
/// [share], shares the web page and returns it.
Future<dom.Document?> _share(
  WidgetTester tester,
  List<ShareTurn> turns, {
  Locale locale = const Locale('en'),
  bool share = true,
  void Function()? onScreen,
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
          title: 'Sofa',
          deliver: (file) async {
            delivered.add(file);
            return SaveDocumentOutcome.saved;
          },
        ),
        locale: locale,
      ),
    ),
  );
  await tester.pumpAndSettle();
  onScreen?.call();
  if (!share) {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
    return null;
  }
  // One turn: it starts checked.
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

void main() {
  test('the lost place is a picture of the turn, first, that loads '
      'nothing', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = _Store(db);
    final turn = _turns([_withKept(_card)]).single;
    expect(turn.promptImages, hasLength(2));
    expect(turn.pictureCount, 3, reason: 'two in the prompt, one result');
    expect(await turn.promptImages.first.load(store), isNull);
    expect(await turn.promptImages.last.load(store), _kept);
  });

  test('a lost place keeps its place among several; a hidden copy is still '
      'left out', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final store = _Store(db);
    final hidden = Uint8List.fromList([..._kept, 0]);
    final card = DrawAttempt(
      id: 'card',
      request: ImageRequest(
        modelRef: 'p/gpt',
        prompt: 'Both cats on the sofa',
        references: [
          ReferenceImage(bytes: _kept, mime: 'image/png'),
          ReferenceImage(bytes: hidden, mime: 'image/png'),
        ],
        missingReferences: const [1],
      ),
    );
    final turn = _turns([
      card,
    ], isHiddenCopy: (r) => identical(r.bytes, hidden)).single;
    // [kept, lost, hidden copy]: the copy goes, the lost place stays.
    expect(turn.promptImages, hasLength(2));
    expect(await turn.promptImages.first.load(store), _kept);
    expect(await turn.promptImages.last.load(store), isNull);
  });

  for (final (locale, label) in const [
    (Locale('en'), 'Picture left out'),
    (Locale('zh'), '已略去图片'),
  ]) {
    testWidgets('the shared page keeps the lost place as "Picture left out", '
        'then the picture (${locale.languageCode})', (tester) async {
      final page = (await _share(
        tester,
        _turns([_withKept(_card)]),
        locale: locale,
      ))!;
      final media = page.querySelector('.ask .media')!.children;
      expect([for (final e in media) e.localName], ['span', 'img']);
      expect(media.first.classes, contains('missing'));
      expect(media.first.attributes['aria-label'], label);
      expect(media.first.text, label);
    });
  }

  testWidgets('the share screen counts the lost picture and draws its '
      'place', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('en'));
    await _share(
      tester,
      _turns([_withKept(_card)]),
      share: false,
      onScreen: () {
        expect(
          find.text('${l10n.shareTurnCount(1)} · ${l10n.sharePictureCount(3)}'),
          findsOneWidget,
        );
        // Its place is drawn in the prompt's bubble, as a gone file's is.
        expect(tester.takeException(), isNull);
      },
    );
  });

  // DRAW-SHARE-SQUARE B (owner, 2026-11-29): the share screen draws a lost
  // place as the card's missing-picture tile, icon only at its 56 px, which
  // a screen reader hears as the tile's words; a picture the screen merely
  // fails to load keeps the plain square.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets("the share screen draws the lost place as the card's "
        'missing-picture tile, said as its words (${locale.languageCode})', (
      tester,
    ) async {
      final l10n = lookupAppLocalizations(locale);
      final handle = tester.ensureSemantics();
      await _share(
        tester,
        _turns([_withKept(_card)]),
        locale: locale,
        share: false,
        onScreen: () {
          final tile = find.byType(DrawMissingPicture);
          expect(tile, findsOneWidget);
          expect(tester.getSize(tile), const Size.square(56));
          expect(
            find.descendant(
              of: tile,
              matching: find.byIcon(AppIcons.pictureMissing),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: tile, matching: find.byType(Text)),
            findsNothing,
            reason: 'icon only at this size',
          );
          // In the prompt's bubble, first, where the edit was given it.
          final kept = find.byWidgetPredicate(
            (w) =>
                w is Image &&
                w.image is ResizeImage &&
                (w.image as ResizeImage).imageProvider is MemoryImage,
          );
          expect(
            tester.getRect(tile).left,
            lessThan(tester.getRect(kept.first).left),
          );
          // The turn's row: the prompt's count, then the tile's words, and
          // no image flag on the whole turn.
          SemanticsNode? row = tester.getSemantics(
            find.text(_card.request.prompt),
          );
          while (row != null &&
              row.getSemanticsData().flagsCollection.isChecked ==
                  CheckedState.none) {
            row = row.parent;
          }
          expect(
            row!.label,
            startsWith(
              '${l10n.sharePictureCount(2)}\n${l10n.translateImageMissing}\n'
              '${_card.request.prompt}',
            ),
          );
          expect(row.getSemanticsData().flagsCollection.isImage, isFalse);
        },
      );
      handle.dispose();
    });
  }

  testWidgets('a picture the share screen merely fails to load keeps the '
      'plain square', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Store(db)),
          htmlPdfProvider.overrideWithValue(null),
        ],
        child: l10nHost(
          SharePage(
            turns: [
              ShareTurn(
                messageIds: const {'m'},
                prompt: 'Two pictures',
                // A stored file that is gone, and bytes no decoder reads.
                promptImages: [
                  const ShareImage.stored('gone'),
                  ShareImage.inMemory(Uint8List.fromList([1, 2, 3])),
                ],
                reply: 'Seen.',
              ),
            ],
            initial: 0,
            title: 'Sofa',
            deliver: (_) async => SaveDocumentOutcome.saved,
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.byType(DrawMissingPicture), findsNothing);
    final squares = find.byWidgetPredicate(
      (w) => w is ColoredBox && tester.getSize(find.byWidget(w)).width == 56,
    );
    expect(squares, findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  test('DESIGN.md and the Draw guides keep the lost reference\'s place on '
      'a shared page', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(prose('DESIGN.md'), contains('(owner, 2026-11-28, DRAW-45.2 A)'));
    expect(
      prose('website/content/en/tools/draw.md'),
      contains(
        'A reference picture that is no longer available keeps its place, '
        'as *Picture left out*.',
      ),
    );
    expect(
      prose('website/content/zh/tools/draw.md'),
      contains('已不可用的参考图片会保留位置，显示为*已略去图片*。'),
    );
    // DRAW-SHARE-SQUARE B (owner, 2026-11-29).
    expect(
      prose('DESIGN.md'),
      contains(
        "and draws it as the card's missing-picture tile "
        "(`DrawMissingPicture`, at the thumbnails' 56 px, icon only)",
      ),
    );
    expect(
      prose('DESIGN.md'),
      contains(
        'a picture the screen merely fails to load keeps the plain square '
        '(owner, 2026-11-29, DRAW-SHARE-SQUARE B)',
      ),
    );
    expect(
      prose('website/content/en/tools/draw.md'),
      contains(
        'On the share screen it shows as a missing picture, as on its card.',
      ),
    );
    expect(
      prose('website/content/zh/tools/draw.md'),
      contains('在分享页面上，它与卡片上一样显示为缺失图片。'),
    );
  });
}
