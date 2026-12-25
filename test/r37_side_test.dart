import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/navigation_settings_screen.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/side_app.dart';

const _en = Locale('en');
const _zh = Locale('zh');

AppLocalizations _l10n(Locale locale) => lookupAppLocalizations(locale);

/// A call that has greeted and listens for nothing.
class _Call extends CallController {
  @override
  CallState build() => CallState(
    turns: [
      CallTurn(id: 'a1', role: Role.assistant, text: 'Hi, lovely to talk.'),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// A phone on its side with Android's three-button bar at one side: [size],
/// the bar [barSide] of the window, under a 24 px status bar.
class _Window {
  const _Window(this.size, this.barSide);

  final Size size;
  final AxisDirection barSide;

  static const bar = threeButtonBar;

  bool get barLeft => barSide == AxisDirection.left;
  double get visibleLeft => barLeft ? bar : 0;
  double get visibleRight => size.width - (barLeft ? 0 : bar);
  FakeViewPadding get padding => barLeft
      ? const FakeViewPadding(top: 24, left: bar)
      : const FakeViewPadding(top: 24, right: bar);

  @override
  String toString() =>
      '${size.width.toInt()}×${size.height.toInt()}, the bar on the '
      '${barLeft ? 'left' : 'right'}';
}

const _l844 = _Window(Size(844, 390), AxisDirection.right);
const _l844Left = _Window(Size(844, 390), AxisDirection.left);
const _l568 = _Window(Size(568, 320), AxisDirection.right);
const _l568Left = _Window(Size(568, 320), AxisDirection.left);

/// The twelfth review's XC-53 A (owner, 2026-11-13, recommended option):
/// Saved words' body (list and card view), Translate's full-screen picture
/// and the small-phone Navigation bar editor's tools keep clear of a system
/// bar at the side of a phone on its side, as XC-51 A's pages do (the
/// editor's preview bar keeps its own, as the real bar); every picker sheet
/// opens in the area beside the bar, centred on it, 16 px inside on both
/// sides, at its old height. Beside the side rail a bar on the left is the
/// rail's and nothing changes. The same card's REG-247.40 A runs in
/// r37_side_reg247_40_{chat,draw}_{en,zh}_test.dart.
///
/// The real app and shell (support/side_app.dart), with Android's bars as
/// view padding; the fonts a phone draws with (support/real_fonts.dart).
void main() {
  late Uint8List wide;

  setUpAll(() async {
    await loadRealFonts(materialIcons: true);
    wide = Uint8List.fromList(
      img.encodePng(img.Image(width: 2100, height: 900)),
    );
  });

  Future<void> pushOn(WidgetTester tester, Finder on, Widget page) async {
    unawaited(
      Navigator.of(
        tester.element(on),
      ).push(MaterialPageRoute<void>(builder: (_) => page)),
    );
    await settle(tester);
  }

  /// The centre of [page]'s title.
  double titleCentre(WidgetTester tester, Finder page) => tester
      .getRect(
        find
            .descendant(
              of: find.descendant(of: page, matching: find.byType(AppBar)),
              matching: find.byType(NavigationToolbar),
            )
            .first,
      )
      .center
      .dx;

  /// Every text, icon and drawn surface in [page]'s body (not its top bar,
  /// nor what [except] holds) on screen that reaches into [window]'s bar.
  List<String> underBar(
    WidgetTester tester,
    Finder page,
    _Window window, {
    Finder? except,
  }) {
    final skip = except?.evaluate().toSet() ?? const <Element>{};
    final under = <String>[];
    void check(Element element, String what, {bool surface = false}) {
      if (element.findAncestorWidgetOfExactType<AppBar>() != null) return;
      var inSkipped = false;
      element.visitAncestorElements((a) {
        inSkipped = skip.contains(a);
        return !inSkipped;
      });
      if (inSkipped) return;
      final box = element.renderObject;
      if (box is! RenderBox || !box.hasSize || !box.attached) return;
      if (box.size.isEmpty) return;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      // A page's own surface (its Scaffold's) fills its body, under the bar
      // too.
      if (surface) {
        final scaffold = element
            .findAncestorStateOfType<ScaffoldState>()
            ?.context
            .findRenderObject();
        if (scaffold is RenderBox &&
            scaffold.localToGlobal(Offset.zero) & scaffold.size == rect) {
          return;
        }
      }
      if (rect.top >= window.size.height || rect.bottom <= 0) return;
      final inBar = window.barLeft
          ? rect.left < window.visibleLeft - 0.01
          : rect.right > window.visibleRight + 0.01;
      if (inBar) under.add('$what $rect');
    }

    for (final e
        in find
            .descendant(of: page, matching: find.byType(RichText))
            .evaluate()) {
      final text = (e.widget as RichText).text.toPlainText();
      if (text.trim().isNotEmpty) check(e, '"$text"');
    }
    for (final e
        in find.descendant(of: page, matching: find.byType(Icon)).evaluate()) {
      check(e, 'icon ${(e.widget as Icon).icon?.codePoint}');
    }
    for (final e
        in find
            .descendant(of: page, matching: find.byType(Material))
            .evaluate()) {
      final material = e.widget as Material;
      if (material.type == MaterialType.transparency) continue;
      check(e, 'surface ${material.type.name}', surface: true);
    }
    return under;
  }

  group('XC-53: on a phone on its side these pages and the picker sheets '
      'keep clear of a side bar', () {
    const slack = 0.5;

    /// Saved words, pushed over Lookup, with three saved words if [words]
    /// (their cached entries, no network), in card view if [cards].
    Future<Finder> openSavedWords(
      WidgetTester tester,
      _Window window, {
      Locale locale = _en,
      bool words = false,
      bool cards = false,
    }) async {
      final c = await pumpApp(
        tester,
        size: window.size,
        padding: window.padding,
        locale: locale,
        seed: !words
            ? null
            : (c) async {
                final now = DateTime(2026, 11, 13, 9);
                for (final (i, (word, meaning)) in const [
                  ('apple', '苹果'),
                  ('harbour', '港口；避风港'),
                  ('lantern', '灯笼；提灯'),
                ].indexed) {
                  await c
                      .read(savedWordsRepoProvider)
                      .upsert(
                        SavedWord(
                          word,
                          'en2zh',
                          now.subtract(Duration(hours: i)),
                        ),
                      );
                  await c
                      .read(dictionaryCacheProvider)
                      .put(
                        YoudaoEntry(
                          word: word,
                          direction: DictDirection.en2zh,
                          definitions: [meaning],
                          enrichment: const WordEnrichment(),
                        ),
                      );
                }
                if (cards) {
                  await c
                      .read(settingsRepoProvider)
                      .setBool('dictionary.savedWords.cardView', true);
                }
              },
      );
      await go(tester, c, '/tools/dictionary');
      await pushOn(
        tester,
        find.byType(DictionaryScreen),
        const SavedWordsScreen(),
      );
      return find.byType(SavedWordsScreen);
    }

    void expectInside(Rect rect, _Window window, String what) {
      expect(
        rect.left,
        greaterThanOrEqualTo(window.visibleLeft - slack),
        reason: '$what $rect',
      );
      expect(
        rect.right,
        lessThanOrEqualTo(window.visibleRight + slack),
        reason: '$what $rect',
      );
    }

    // Before, the bar on the right at 844×390: the field ran to 828 and the
    // note centred at 460.5, the title at 436.5; at 568×320 with the bar on
    // the left the field's search icon was under it.
    for (final (window, locale) in [
      (_l844, _en),
      (_l844, _zh),
      (_l844Left, _en),
      (_l568, _en),
      (_l568Left, _en),
    ]) {
      testWidgets('Saved words with none saved, $window, '
          '${locale.languageCode}: no Search (nothing to search, owner, '
          '2026-12-01) and the note centres under the title', (tester) async {
        final page = await openSavedWords(tester, window, locale: locale);
        expect(
          find.descendant(of: page, matching: find.byType(HistorySearchToggle)),
          findsNothing,
        );
        expect(
          find.descendant(of: page, matching: find.byType(HistorySearchField)),
          findsNothing,
        );
        final note = tester.getRect(
          find.text(_l10n(locale).dictionarySavedEmptyState),
        );
        expect(note.center.dx, closeTo(titleCentre(tester, page), slack));
        expect(underBar(tester, page, window), isEmpty);
        expect(tester.takeException(), isNull);
      });

      testWidgets('Saved words\' Search, $window, ${locale.languageCode}: '
          'the open field ends before the bar', (tester) async {
        final page = await openSavedWords(
          tester,
          window,
          locale: locale,
          words: true,
        );
        await tester.tap(
          find.descendant(of: page, matching: find.byType(HistorySearchToggle)),
        );
        await tester.pumpAndSettle();
        final field = tester.getRect(
          find.descendant(of: page, matching: find.byType(HistorySearchField)),
        );
        expectInside(field, window, 'the field');
        expect(underBar(tester, page, window), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    // Before, at 568×320 the rows started flush against a bar on the left
    // (48) and ran under one on the right.
    for (final window in [_l568, _l568Left, _l844]) {
      testWidgets('Saved words\' list, $window: the rows start 16 px from '
          'the bar and nothing runs under it', (tester) async {
        final page = await openSavedWords(tester, window, words: true);
        final word = tester.getRect(
          find.descendant(of: page, matching: find.text('apple')).first,
        );
        expect(
          word.left,
          greaterThanOrEqualTo(window.visibleLeft + AppSpacing.md - slack),
        );
        expect(underBar(tester, page, window), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    // Before, with the bar on the right the Next saved word button spanned
    // 792-840 at 844×390 and 516-564 at 568×320: 44 of its 48 px under it.
    for (final window in [_l844, _l568, _l568Left]) {
      testWidgets('Saved words\' card view, $window: the card and its Next '
          'button end before the bar', (tester) async {
        final page = await openSavedWords(
          tester,
          window,
          words: true,
          cards: true,
        );
        final l10n = _l10n(_en);
        // The deck's discs, named by their Semantics.
        Rect disc(String label) => tester.getRect(
          find.descendant(
            of: page,
            matching: find.byWidgetPredicate(
              (w) => w is Semantics && w.properties.label == label,
            ),
          ),
        );
        final next = disc(l10n.savedWordNext);
        final previous = disc(l10n.savedWordPrevious);
        expectInside(next, window, 'Next');
        expectInside(previous, window, 'Previous');
        if (!window.barLeft) {
          // 744-792 at 844×390, 468-516 at 568×320: 4 px clear of the bar.
          expect(next.right, closeTo(window.visibleRight - 4, slack));
        }
        expect(underBar(tester, page, window), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }

    // Before, at 844×390 with the bar on the right a 21:9 picture spanned
    // 98.8-822.2, centred at 460.5 under a title at 436.5; at 568×320 it
    // centred at 284 under one at 260.
    for (final window in [_l844, _l844Left, _l568, _l568Left]) {
      testWidgets('Translate\'s full-screen picture, $window: inside what '
          'shows and centred under the title', (tester) async {
        await pumpApp(tester, size: window.size, padding: window.padding);
        // Pushed in the shell's body, as Translate's card pushes it (from
        // Chat's page, so Translate's OCR set-up has nothing to retry).
        await pushOn(
          tester,
          find.byType(ChatScreen),
          TranslateImageViewer(
            bytes: wide,
            boxes: const [],
            obstacles: const [],
            initialShowOriginal: true,
          ),
        );
        final page = find.byType(TranslateImageViewer);
        final picture = find.descendant(
          of: page,
          matching: find.byType(RawImage),
        );
        for (var i = 0; i < 40 && picture.evaluate().isEmpty; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        final rect = tester.getRect(picture.first);
        expectInside(rect, window, 'the picture');
        expect(rect.center.dx, closeTo(titleCentre(tester, page), slack));
        expect(tester.takeException(), isNull);
      });
    }

    // Before, at 568×320 the third column and its + button (516-548) ran
    // 28 px under a bar on the right, and the first column and the hint
    // 24 px under one on the left.
    for (final window in [_l568, _l568Left]) {
      testWidgets('the Navigation bar editor on a small phone, $window: its '
          'tools end before the bar, its preview bar keeps its own', (
        tester,
      ) async {
        final c = await pumpApp(
          tester,
          size: window.size,
          padding: window.padding,
        );
        await go(tester, c, '/settings/navigation');
        final page = find.byType(NavigationSettingsScreen);
        final preview = find.descendant(
          of: page,
          matching: find.byWidgetPredicate(
            (w) => w.runtimeType.toString() == '_EditorBar',
          ),
        );
        expect(underBar(tester, page, window, except: preview), isEmpty);
        // The preview bar spans the window as the real bar does.
        final bar = tester.getRect(preview);
        expect(bar.left, 0);
        expect(bar.right, window.size.width);
        expect(tester.takeException(), isNull);
      });
    }

    /// The open picker sheet's surface.
    Rect sheetOf(WidgetTester tester) => tester.getRect(
      find
          .descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Material),
          )
          .first,
    );

    /// The sheet's search field, as far inside it on each side.
    void expectFieldCentred(WidgetTester tester, Rect sheet) {
      final field = tester.getRect(
        find
            .descendant(
              of: find.byType(BottomSheet),
              matching: find.byType(TextField),
            )
            .first,
      );
      expect(field.left - sheet.left, closeTo(AppSpacing.md, slack));
      expect(sheet.right - field.right, closeTo(AppSpacing.md, slack));
    }

    // Before, with the bar on the right Call's Options spanned 200.5-720.5,
    // centred at 460.5 beside a page centred at 436.5. With the bar on the
    // left (the rail's side) it spans 224.5-744.5 as before. Its top stays.
    for (final window in [_l844, _l844Left]) {
      testWidgets('Call\'s Options beside the side rail, $window: centred on '
          'the page, at its old height', (tester) async {
        final c = await pumpApp(
          tester,
          size: window.size,
          padding: window.padding,
          overrides: [callProvider.overrideWith(_Call.new)],
        );
        await go(tester, c, '/call');
        // The shell's body: the page beside the rail.
        final body = tester.getRect(find.byType(Navigator).at(1));
        final page =
            (max(body.left, window.visibleLeft) +
                min(body.right, window.visibleRight)) /
            2;
        await tester.tap(find.byIcon(Icons.tune).first);
        await settle(tester);
        final sheet = sheetOf(tester);
        expect(sheet.center.dx, closeTo(page, slack));
        expect(sheet.width, 520);
        expectInside(sheet, window, 'the sheet');
        expect(sheet.top, closeTo(101, slack));
        expect(tester.takeException(), isNull);
      });
    }

    // Before, the backup history picker centred at 422 under a title at 398,
    // its field 16 px from its left edge and 64 px from its right.
    testWidgets('the backup history picker, $_l844: centred on the page, its '
        'field 16 px from each edge', (tester) async {
      final c = await pumpApp(tester, size: _l844.size, padding: _l844.padding);
      await go(tester, c, '/settings/general');
      final page = find.byType(GeneralSettingsScreen);
      unawaited(
        showBackupHistoryPicker(
          tester.element(page),
          title: 'History',
          entries: [
            for (var i = 0; i < 6; i++)
              {
                'kind': 'chat',
                'id': 's$i',
                'title': 'Conversation number $i about travel',
                'bytes': 4000 + i,
                'textBytes': 1000,
                'sessionKind': 'chat',
              },
          ],
          selected: {'s0', 's1'},
          textOnly: const {},
        ),
      );
      await settle(tester);
      final sheet = sheetOf(tester);
      expect(sheet.center.dx, closeTo(titleCentre(tester, page), slack));
      expectInside(sheet, _l844, 'the sheet');
      expectFieldCentred(tester, sheet);
      expect(tester.takeException(), isNull);
    });

    // Before, at 568×320 Chat's model picker spanned 24-544, 24 px under a
    // bar on either side, its field 16 px from one edge and 64 from the
    // other.
    for (final window in [_l568, _l568Left]) {
      testWidgets('Chat\'s model picker, $window: in the area beside the '
          'bar, its field 16 px from each edge, at its old height', (
        tester,
      ) async {
        await pumpApp(tester, size: window.size, padding: window.padding);
        final chat = find.byType(ChatScreen);
        await tester.tap(
          find
              .descendant(
                of: chat,
                matching: find.text('GPT Test', findRichText: true),
              )
              .first,
        );
        await settle(tester);
        final sheet = sheetOf(tester);
        expect(sheet.left, window.visibleLeft);
        expect(sheet.right, window.visibleRight);
        expectFieldCentred(tester, sheet);
        expect(sheet.top, closeTo(74.2, 0.05));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
