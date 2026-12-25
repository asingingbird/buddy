import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// XC-69 line 1 (owner, 2026-11-24, A): a link in a reply is drawn, and
/// copied by a selection, with no space before what follows it in its
/// paragraph ("see the EU page.", 另见欧盟页面。); the space the link
/// package adds stays only where the link ends its paragraph, so a tap past
/// the end of that line still opens nothing.
void main() {
  setUpAll(loadRealFonts);

  Future<RenderParagraph> pump(
    WidgetTester tester,
    String md, {
    Locale locale = const Locale('en'),
    double width = 390,
  }) async {
    tester.view.physicalSize = Size(width, 400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        Padding(
          padding: const EdgeInsets.all(16),
          child: AppMarkdown(data: md, fontSize: 14),
        ),
        locale: locale,
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final paragraphs = <RenderParagraph>[];
    void visit(RenderObject o) {
      if (o is RenderParagraph) paragraphs.add(o);
      o.visitChildren(visit);
    }

    visit(tester.renderObject(find.byType(AppMarkdown)));
    return paragraphs.firstWhere((p) => p.text.toPlainText().trim().isNotEmpty);
  }

  /// What selecting the whole reply and copying it puts on the clipboard.
  Future<String?> copyAll(WidgetTester tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final region = tester.state<SelectableRegionState>(
      find.byType(SelectableRegion).first,
    );
    region.selectAll(SelectionChangedCause.keyboard);
    await tester.pump();
    // As Ctrl+C asks the selection to copy.
    Actions.invoke(
      tester.element(
        find
            .descendant(
              of: find.byType(SelectableRegion).first,
              matching: find.byType(RichText),
            )
            .first,
      ),
      CopySelectionTextIntent.copy,
    );
    await tester.pump();
    return copied;
  }

  for (final (lang, md, drawn) in [
    (
      'en',
      'See [the EU page](https://example.com). Or **bold**.',
      'See the EU page. Or bold.',
    ),
    ('en', 'A [link](https://example.com), then more.', 'A link, then more.'),
    ('en', '(see [the docs](https://example.com))', '(see the docs)'),
    (
      'en',
      'Go to https://example.com. Then wait.',
      'Go to https://example.com. Then wait.',
    ),
    ('en', '**[A bold link](https://example.com)**.', 'A bold link.'),
    (
      'en',
      'See [one](https://a.example) and [two](https://b.example).',
      'See one and two.',
    ),
    ('zh', '另见[欧盟页面](https://example.com)。', '另见欧盟页面。'),
    ('zh', '（[来源](https://example.com)）', '（来源）'),
    ('zh', '详见[文档](https://example.com)，然后再试。', '详见文档，然后再试。'),
  ]) {
    testWidgets('$lang "$md" is drawn and copied with no space after its '
        'link', (tester) async {
      final p = await pump(tester, md, locale: Locale(lang));
      expect(p.text.toPlainText(), drawn);
      expect(await copyAll(tester), drawn);
    });
  }

  testWidgets('a link that ends its paragraph keeps the space after it', (
    tester,
  ) async {
    final p = await pump(tester, 'Read [the page](https://example.com)');
    expect(p.text.toPlainText(), 'Read the page ');
  });

  testWidgets('a link before a line break keeps the space after it', (
    tester,
  ) async {
    final p = await pump(
      tester,
      'Read [the page](https://example.com)  \nNext',
    );
    expect(p.text.toPlainText(), startsWith('Read the page \n'));
  });

  group('a tap', () {
    // An http link asks before it opens: the question shows the tap opened
    // it.
    Future<bool> asked(WidgetTester tester) async {
      await tester.pumpAndSettle();
      final l10n = lookupAppLocalizations(const Locale('en'));
      final shown = find.text(l10n.chatLinkConfirmTitle).evaluate().isNotEmpty;
      if (shown) {
        await tester.tap(find.text(l10n.actionCancel));
        await tester.pumpAndSettle();
      }
      return shown;
    }

    /// The box of [p]'s characters [from, to), on the screen.
    Rect box(RenderParagraph p, int from, int to) {
      final boxes = p.getBoxesForSelection(
        TextSelection(baseOffset: from, extentOffset: to),
      );
      return MatrixUtils.transformRect(
        p.getTransformTo(null),
        boxes.first.toRect(),
      );
    }

    for (final (name, md) in [
      ('ends its paragraph', 'Open [the page](http://example.com)'),
      ('is followed by a full stop', 'Open [the page](http://example.com).'),
    ]) {
      testWidgets('past the end of a line whose link $name opens nothing; '
          'on the link it opens it', (tester) async {
        final p = await pump(tester, md, width: 600);
        final text = p.text.toPlainText();
        final last = text.indexOf('page') + 3;
        final letter = box(p, last, last + 1);
        await tester.tapAt(Offset(letter.right + 60, letter.center.dy));
        expect(await asked(tester), isFalse);
        await tester.tapAt(letter.center);
        expect(await asked(tester), isTrue);
      });
    }
  });
}
