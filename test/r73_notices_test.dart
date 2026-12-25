import 'dart:io';
import 'dart:ui' show CheckedState;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/share/html_pdf.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The fifteenth-review fix round's notice and share fixes (round 73).
void main() {
  // UNC-340: fitSettingsPaths keeps its fits by the TextStyle, so a fit made
  // while the style's family wasn't installed (the engine drew a fallback)
  // must not outlive the font arriving: the system's fonts changing empties
  // the cache.
  testWidgets('UNC-340: a path fitted while its font fell back is fitted '
      'again once the font is installed', (tester) async {
    // A family no font goes by yet: the test font, each glyph 1 em wide,
    // draws it, so the 29-letter path is 406 px and no 210 px line holds it.
    const family = 'R73 Late Font';
    const style = TextStyle(fontFamily: family, fontSize: 14);
    const text = 'Open Settings → Providers & models to connect one.';
    String fit() => fitSettingsPaths(
      text,
      width: 210,
      style: style,
      span: (text, _) => TextSpan(text: text, style: style),
      textScaler: TextScaler.noScaling,
      textDirection: TextDirection.ltr,
    ).text;

    final before = fit();
    expect(
      before,
      text,
      reason: 'with the fallback no line holds the path: as written',
    );

    // The font installed while Buddy runs: Roboto under that name, where
    // the path is about 200 px and a 210 px line holds it whole.
    final roboto = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
      'material_fonts/Roboto-Regular.ttf',
    ).readAsBytesSync();
    await tester.runAsync(
      () => (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(roboto)))).load(),
    );
    await tester.pump();

    // Joined: a no-break space for each space, a word joiner between its
    // characters.
    final joined = 'Settings → Providers & models'.runes
        .map((c) => c == 0x20 ? '\u00a0' : String.fromCharCode(c))
        .join('\u2060');
    expect(
      fit(),
      contains(joined),
      reason: 'in the real font the path fits a line, so it is kept whole',
    );
  });

  // UNC-340, on screen: a notice in the centre (LinkedText) is fitted in a
  // LayoutBuilder, which a font arriving lays out again but doesn't build
  // again; it rebuilds itself then, so its path is fitted to the new font.
  testWidgets('UNC-340: a notice on screen fits its path again once its '
      'font is installed', (tester) async {
    const family = 'R73 Late Font 2';
    const text = 'Open Settings → Providers & models to connect one.';
    const link = TextRange(start: 5, end: 34);
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(
          child: SizedBox(
            width: 210,
            child: LinkedText(
              text,
              link: link,
              style: TextStyle(fontFamily: family, fontSize: 14),
            ),
          ),
        ),
      ),
    );

    /// Whether “Settings → Providers & models” is drawn on one line.
    bool whole() {
      final paragraph = tester.renderObject<RenderParagraph>(
        find
            .descendant(
              of: find.byType(LinkedText),
              matching: find.byType(RichText),
            )
            .first,
      );
      final plain = paragraph.text.toPlainText();
      final first = plain.indexOf('S');
      final last = plain.lastIndexOf('s', plain.indexOf('to connect'));
      double line(int at) =>
          paragraph.getOffsetForCaret(TextPosition(offset: at), Rect.zero).dy;
      return line(first) == line(last);
    }

    expect(whole(), isFalse, reason: 'the fallback: 406 px, wider than 210');

    final roboto = File(
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/'
      'material_fonts/Roboto-Regular.ttf',
    ).readAsBytesSync();
    await tester.runAsync(
      () => (FontLoader(
        family,
      )..addFont(Future.value(ByteData.sublistView(roboto)))).load(),
    );
    await tester.pump();

    expect(whole(), isTrue, reason: 'Roboto: the path fits a 210 px line');
  });

  // UNC-337: a turn's files are chips above its prompt in the bubble, and a
  // screen reader hears them in that order: in the turn's own label, before
  // its prompt (and the model), rather than a node per chip after the turn's
  // label; a prompt of files only has a label too.
  testWidgets('UNC-337: a turn says its files before its prompt, as drawn', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final handle = tester.ensureSemantics();
    final turns = [
      const ShareTurn(
        messageIds: {'u1', 'a1'},
        prompt: 'Compare these',
        promptFiles: ['a.pdf', ''],
        reply: 'They differ.',
        model: 'gpt-4o',
      ),
      ShareTurn(
        messageIds: const {'u2', 'a2'},
        // Past the eight shown: "+2 more".
        promptFiles: [for (var i = 1; i <= 10; i++) '$i.pdf'],
        reply: 'Read them.',
      ),
    ];
    // Tall enough for both turns to be built.
    tester.view.physicalSize = const Size(390, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          htmlPdfProvider.overrideWithValue(null),
        ],
        child: l10nHost(SharePage(turns: turns, initial: 1)),
      ),
    );
    await tester.pumpAndSettle();

    /// What is said for the turn whose reply is [reply]: its row's (the node
    /// with its check) own label, then its children's, in reading order.
    List<String> heard(String reply) {
      SemanticsNode? row = tester.getSemantics(find.text(reply));
      while (row != null &&
          row.getSemanticsData().flagsCollection.isChecked ==
              CheckedState.none) {
        row = row.parent;
      }
      final said = <String>[];
      void read(SemanticsNode node) {
        if (node.label.isNotEmpty) said.add(node.label);
        node
            .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
            .forEach(read);
      }

      read(row!);
      return said;
    }

    // The model's name after the reply, where it is drawn (owner,
    // 2026-11-18, CHAT-41.1 A).
    expect(heard('They differ.'), [
      'a.pdf\nfile\nCompare these',
      'They differ.',
      'gpt-4o',
    ]);
    expect(heard('Read them.'), [
      '1.pdf\n2.pdf\n3.pdf\n4.pdf\n5.pdf\n6.pdf\n7.pdf\n8.pdf\n+2 more',
      'Read them.',
    ]);
    handle.dispose();
  });

  // A turn's pictures (the prompt's, or Draw's) are said as their count in
  // the turn's label, as the footer counts them, rather than each being a
  // node of its own flagged an image with no label (round 73, found in
  // UNC-337's check).
  testWidgets('a turn with pictures says how many, and has no unlabelled '
      'image nodes', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final handle = tester.ensureSemantics();
    final turns = [
      ShareTurn(
        messageIds: const {'u1', 'a1'},
        prompt: 'What are these?',
        promptImages: [ShareImage.inMemory(_png), ShareImage.inMemory(_png)],
        reply: 'Two dots.',
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          htmlPdfProvider.overrideWithValue(null),
        ],
        child: l10nHost(SharePage(turns: turns, initial: 0)),
      ),
    );
    await tester.pumpAndSettle();

    SemanticsNode? row = tester.getSemantics(find.text('Two dots.'));
    while (row != null &&
        row.getSemanticsData().flagsCollection.isChecked == CheckedState.none) {
      row = row.parent;
    }
    final data = row!.getSemanticsData();
    // The prompt's pictures are in its bubble, before its text, and said
    // there first (owner, 2026-11-16, UNC-346 A).
    expect(data.label, '2 pictures\nWhat are these?');
    // Nothing at or under the turn is an image: a screen reader would stop
    // on each and say only "image".
    final images = <SemanticsNode>[];
    void walk(SemanticsNode node) {
      if (node.getSemanticsData().flagsCollection.isImage) images.add(node);
      node.visitChildren((child) {
        walk(child);
        return true;
      });
    }

    walk(row);
    expect(images, isEmpty);
    handle.dispose();
  });
}

/// A 1 × 1 PNG.
final _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0D, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0,
  0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99, 0x3D, 0x1D, 0x00, 0x00,
  0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);
