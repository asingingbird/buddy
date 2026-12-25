import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/share/html_pdf.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

const _labels = ShareLabels(
  subtitle: '25 Oct 2026 · 1 turn',
  disclaimer: 'AI-generated content, for reference only',
  footer: 'Shared from Buddy',
  sources: 'Sources',
  codeTitle: 'Code',
  stopped: 'Stopped',
  pictureLeftOut: 'Picture left out',
);

/// Prints by handing back a stand-in PDF, keeping each page it was given.
class _Printer extends HtmlPdf {
  final pages = <String>[];

  @override
  Future<PrintedPdf> printToPdf(String html) async {
    pages.add(html);
    return (bytes: Uint8List.fromList(utf8.encode('%PDF-')), pages: 3);
  }
}

ShareConversation _one(ShareTurn turn) => ShareConversation(
  title: 'A <title>',
  date: DateTime(2026, 10, 25),
  turns: [turn],
);

void main() {
  group('chat turns', () {
    ChatMessage user(String id, String text) =>
        ChatMessage(id: id, role: Role.user, text: text);
    ChatMessage reply(String id, String text, {String? error}) => ChatMessage(
      id: id,
      role: Role.assistant,
      text: text,
      modelRef: 'p/m',
      error: error,
    );

    test('pair each prompt with its reply; a reply with no prompt, or a '
        'prompt with no reply, is a turn of its own', () {
      final turns = chatShareTurns(
        [
          reply('g', 'Hello, I am your tutor.'),
          user('u1', 'Hi'),
          reply('a1', 'Hi there'),
          user('u2', 'Second'),
          reply('a2', '', error: 'chat.finish:contentFilter'),
          user('u3', 'Unanswered'),
        ],
        modelName: (r) => 'Model $r',
        errorText: (_) => 'Safety blocked',
      );

      expect(turns.map((t) => (t.prompt, t.reply)).toList(), [
        ('', 'Hello, I am your tutor.'),
        ('Hi', 'Hi there'),
        ('Second', ''),
        ('Unanswered', ''),
      ]);
      expect(turns[1].messageIds, {'u1', 'a1'});
      expect(turns[1].model, 'Model p/m');
      expect(turns[2].failure, 'Safety blocked', reason: 'localized failure');
      expect(turns[3].model, isNull);
    });
  });

  group('web page', () {
    for (final markdown in [
      '- [ ] Book the venue\n- [x] Send invites',
      '1. [ ] First\n2. [x] Second',
      '- [ ] Parent\n  - [x] Child',
    ]) {
      test('task list exports disabled checkboxes: $markdown', () {
        final html = shareHtml(
          _one(ShareTurn(messageIds: const {'1'}, reply: markdown)),
          labels: _labels,
          images: const {},
        );
        expect('<input'.allMatches(html), hasLength(2));
        expect('disabled'.allMatches(html).length, greaterThanOrEqualTo(2));
        expect(html, contains('checked'));
      });
    }
    test("a list item's paragraphs after the first are a paragraph's gap "
        'below the block before them, as top-level ones and a quote\'s are '
        '(owner, 2026-11-26, C)', () {
      final html = shareHtml(
        _one(
          const ShareTurn(
            messageIds: {'1'},
            reply:
                '- One ends here.\n\n  Two.\n- Next\n\n'
                '> Quote one.\n>\n> Quote two.',
          ),
        ),
        labels: _labels,
        images: const {},
      );
      expect(html, contains('<li>\n<p>One ends here.</p>\n<p>Two.</p>\n</li>'));
      expect(html, contains('<p>Quote one.</p>\n<p>Quote two.</p>'));
      // A paragraph's own margin, which a quote's paragraphs take too...
      final gap = RegExp(r'\.md p\{margin:(\d+)px 0\}').firstMatch(html)![1];
      // ...and a list item's after another block, its first sitting by its
      // marker as before.
      expect(html, contains('.md li>p{margin:0}'));
      expect(html, contains('.md li>*+p{margin-top:${gap}px}'));
    });

    group('deep nesting (owner, 2026-11-26, shared page deep nesting A)', () {
      String page(String reply) => shareHtml(
        _one(ShareTurn(messageIds: const {'1'}, reply: reply)),
        labels: _labels,
        images: const {},
      );

      /// A reply nesting [kinds] in turn, 'L' a bulleted list, 'N' a
      /// numbered one, 'T' a task list, 'Q' a quote, each level saying
      /// something before the next opens.
      String nested(String kinds) {
        var inner = <String>[];
        for (var at = kinds.length - 1; at >= 0; at--) {
          final label = 'level ${at + 1}';
          inner = switch (kinds[at]) {
            'Q' => [
              '> $label',
              if (inner.isNotEmpty) '>',
              for (final line in inner) line.isEmpty ? '>' : '> $line',
            ],
            final kind => [
              '${switch (kind) {
                'N' => '1. ',
                'T' => '- [ ] ',
                _ => '- ',
              }}$label',
              for (final line in inner)
                line.isEmpty ? '' : '${' ' * (kind == 'N' ? 3 : 2)}$line',
            ],
          };
        }
        return inner.join('\n');
      }

      // The rule, past 8 levels: a list in an item draws its markers in
      // the item's marker column, its text where the item's is; a list in
      // a quote hangs its markers into the room left of the quote's text,
      // 20 px while the quote indents (clear of its bar), else the column
      // the quote stopped in; a quote in a quote draws its bar over that
      // quote's and a quote in an item at the start of the item's marker
      // column, its text where theirs is; and an item that would draw its
      // marker on its outer item's draws none.
      const rule = [
        '.md li>ul.deep,.md li>ol.deep{padding-left:0}',
        '.md blockquote>ul.deep,.md blockquote>ol.deep{'
            'padding-left:calc(32px - var(--room,20px))}',
        '.md blockquote>blockquote.deep{'
            'margin-left:calc(-1 * var(--room,20px));'
            'padding-left:calc(var(--room,20px) - 4px)}',
        '.md li>blockquote.deep{--room:32px;margin-left:-32px;'
            'padding-left:28px}',
        '.md li.opens{list-style-type:none}',
      ];

      test('lists and quotes nested past 8 levels, counted together, stop '
          'indenting: the page marks them and takes the rule', () {
        for (final kinds in [
          'L' * 12,
          'N' * 12,
          'T' * 12,
          'Q' * 12,
          'LQ' * 6,
          'QL' * 6,
          'NQ' * 6,
          'LLLLLLLQQQQQ',
          'QQQQQQQLLLLL',
        ]) {
          final html = page(nested(kinds));
          final levels = RegExp(
            r'<(ul|ol|blockquote)\b([^>]*)>',
          ).allMatches(html).toList();
          expect(levels, hasLength(kinds.length), reason: kinds);
          for (var i = 0; i < levels.length; i++) {
            expect(
              levels[i][2]!.contains('deep'),
              i >= 8,
              reason: '$kinds, level ${i + 1}',
            );
          }
          for (final css in rule) {
            expect(html, contains(css), reason: kinds);
          }
        }
        // A task list keeps its own class.
        expect(
          page(nested('T' * 9)),
          contains('<ul class="contains-task-list deep">'),
        );
        // Once a page, whichever of its replies nests that deep.
        final html = shareHtml(
          ShareConversation(
            title: 'Two',
            date: DateTime(2026, 11, 26),
            turns: [
              ShareTurn(messageIds: const {'1'}, reply: nested('L' * 9)),
              const ShareTurn(messageIds: {'2'}, reply: 'Plain.'),
              ShareTurn(messageIds: const {'3'}, reply: nested('Q' * 9)),
            ],
          ),
          labels: _labels,
          images: const {},
        );
        for (final css in rule) {
          expect(css.allMatches(html), hasLength(1));
        }
      });

      test('a page nesting 8 levels or fewer is as it was: no level '
          'marked, no rule', () {
        for (final reply in [
          nested('L' * 8),
          nested('N' * 8),
          nested('T' * 8),
          nested('Q' * 8),
          nested('LQ' * 4),
          nested('QL' * 4),
          '${'- ' * 8}text',
          '${'1. ' * 8}text',
          '${'- > ' * 4}text',
          '- [ ] Pack\n  - Charger\n    1. Cable\n\n> Note\n>\n> > Book.\n\n'
              '| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```',
        ]) {
          final html = page(reply);
          expect(html, isNot(contains('deep')), reason: reply);
          expect(html, isNot(contains('opens')), reason: reply);
          expect(html, isNot(contains('--room')), reason: reply);
          // The indents the levels take, as before.
          expect(
            html,
            contains('.md ul,.md ol{margin:8px 0;padding-left:32px}'),
          );
          expect(
            html,
            contains(
              '.md blockquote{margin:8px 0;padding:2px 0 2px 16px;'
              'border-left:4px solid var(--quote-side);color:var(--quote-fg)}',
            ),
          );
        }
      });

      test('past 8 levels, the first item of a list that opens its outer '
          "item's line draws no marker, which would sit on that item's; "
          'the outermost is kept', () {
        /// Each item in turn: `o` when it draws no marker, `-` when it
        /// does.
        String items(String reply) => RegExp(r'<li\b([^>]*)>')
            .allMatches(page(reply))
            .map((m) => m[1]!.contains('opens') ? 'o' : '-')
            .join();

        // Twelve lists on one line: eight markers, then the text.
        expect(items('${'- ' * 12}text'), '--------oooo');
        expect(items('${'1. - ' * 6}text'), '--------oooo');
        // The list's next item draws its number, under the first.
        expect(
          items('${'1. ' * 12}first\n${' ' * 33}2. second'),
          '--------oooo-',
        );
        // Through quotes that stop indenting too.
        expect(items('${'- ' * 8}> - text'), '--------o');
        expect(items('${'- ' * 9}> - > - text'), '--------ooo');
        // A quote that still indents puts the list's marker past its bar,
        // clear of the item's.
        expect(items('${'- ' * 7}> - text'), '--------');
        // An item's text, or a task's box, comes first: the list's first
        // marker is on a line of its own.
        expect(items(nested('L' * 12)), '-' * 12);
        expect(items('${'- [ ] ' * 12}text'), '-' * 12);
      });
    });
    test('shows what a reply says without running it: HTML is text, links '
        'keep only web and mail addresses, and the page has no script', () {
      final html = shareHtml(
        _one(
          const ShareTurn(
            messageIds: {'1'},
            prompt: 'Is <b>this</b> safe?',
            reply:
                'Try <script>alert(1)</script> and '
                '[click](javascript:alert(2)) or [docs](https://dart.dev).',
          ),
        ),
        labels: _labels,
        images: const {},
      );

      expect(html, isNot(contains('<script')));
      expect(html, contains('&lt;script&gt;alert(1)&lt;/script&gt;'));
      expect(html, isNot(contains('javascript:')));
      expect(html, contains('href="https://dart.dev"'));
      expect(html, contains('Is &lt;b&gt;this&lt;/b&gt; safe?'));
      expect(html, contains('<title>A &lt;title&gt;</title>'));
    });

    test("links a reply's citations to its sources, listed under it", () {
      final html = shareHtml(
        _one(
          const ShareTurn(
            messageIds: {'1'},
            reply: 'Dart 3.13 is out [2]. Unsourced claim [9].',
            citations: {
              2: Citation(title: 'Release notes', url: 'https://dart.dev/x'),
            },
          ),
        ),
        labels: _labels,
        images: const {},
      );

      expect(html, contains('<a class="cite" href="#t1-s2">2</a>'));
      expect(html, contains('Unsourced claim [9]'), reason: 'no source: kept');
      expect(html, contains('<li id="t1-s2" value="2">'));
      expect(html, contains('<a href="https://dart.dev/x"'));
      expect(html, contains('Release notes'));
    });

    test('highlights code ahead of time, labelled with its language', () {
      final html = shareHtml(
        _one(
          const ShareTurn(
            messageIds: {'1'},
            reply: '```python\nimport os  # [1] is not a citation\n```',
            citations: {1: Citation(title: 't', url: 'https://a.b')},
          ),
        ),
        labels: _labels,
        images: const {},
      );

      expect(html, contains('data-lang="Python"'));
      expect(html, contains('<span class="hljs-keyword">import</span>'));
      expect(html, contains('# [1] is not a citation'));
    });

    test("embeds the app's code font only when there is code to set in it", () {
      final font = Uint8List.fromList([1, 2, 3, 4]);
      String page(String reply) => shareHtml(
        _one(ShareTurn(messageIds: const {'1'}, reply: reply)),
        labels: _labels,
        images: const {},
        codeFont: font,
      );
      final embedded = 'base64,${base64Encode(font)}';

      expect(page('Run `make`.'), contains(embedded));
      expect(page('```\nmake\n```'), contains(embedded));
      expect(page('No code here.'), isNot(contains(embedded)));
    });

    test('embeds pictures by their real type', () {
      // A picture goes in as it is stored (ORIG-SHARE B), named by its
      // bytes, whatever its file was called.
      for (final (type, picture) in [
        ('image/png', img.encodePng(img.Image(width: 1, height: 1))),
        ('image/gif', img.encodeGif(img.Image(width: 1, height: 1))),
        ('image/bmp', img.encodeBmp(img.Image(width: 1, height: 1))),
        ('image/jpeg', img.encodeJpg(img.Image(width: 1, height: 1))),
      ]) {
        final image = ShareImage.inMemory(picture);
        final html = shareHtml(
          _one(ShareTurn(messageIds: const {'1'}, pictures: [image])),
          labels: _labels,
          images: {image: picture},
        );
        expect(
          html,
          contains('src="data:$type;base64,${base64Encode(picture)}"'),
        );
      }
    });
  });

  test('a title becomes a safe file name', () {
    expect(shareFileName('a/b: c?'), 'a b c');
    expect(shareFileName('   '), 'Buddy');
    expect(shareFileName('x' * 100), hasLength(80));
  });

  group('share screen', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    const turns = [
      ShareTurn(messageIds: {'u1', 'a1'}, prompt: 'First', reply: 'One'),
      ShareTurn(messageIds: {'u2', 'a2'}, prompt: 'Second', reply: 'Two'),
      ShareTurn(
        messageIds: {'u3', 'a3'},
        prompt: 'Third',
        reply: '- [ ] Three\n- [x] Four',
      ),
    ];

    Future<List<ShareFile>> pump(
      WidgetTester tester, {
      HtmlPdf? printer,
    }) async {
      final delivered = <ShareFile>[];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            htmlPdfProvider.overrideWithValue(printer),
          ],
          child: l10nHost(
            SharePage(
              turns: turns,
              initial: 1,
              title: 'Plans',
              deliver: (share) async {
                delivered.add(share);
                return SaveDocumentOutcome.saved;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return delivered;
    }

    /// Checks Third beside Second, and opens the format sheet.
    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.text('Third'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      final formatCount = find.text('PDF').evaluate().isEmpty ? 1 : 2;
      final readyFormats = find.textContaining(
        RegExp(r'\d+(?:\.\d+)? (?:KB|MB)$'),
      );
      // Asset loading and the HTML isolate need real time. A format's size
      // appears only once its file is ready, regardless of preparation copy.
      await tester.runAsync(() async {
        final deadline = DateTime.now().add(const Duration(seconds: 10));
        while (readyFormats.evaluate().length != formatCount &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();
      expect(
        readyFormats,
        findsNWidgets(formatCount),
        reason: 'every offered format must finish preparation',
      );
      expect(find.text('Share 2 turns'), findsOneWidget);
    }

    /// Whether the turn with [prompt] is announced as checked.
    bool checked(WidgetTester tester, String prompt) => tester
        .widget<Semantics>(
          find
              .ancestor(
                of: find.text(prompt),
                matching: find.byWidgetPredicate(
                  (w) => w is Semantics && w.properties.checked != null,
                ),
              )
              .first,
        )
        .properties
        .checked!;

    testWidgets('starts with the turn Share was pressed under, checks and '
        'unchecks everything, and cannot share nothing', (tester) async {
      await pump(tester);
      expect(find.text('1 selected'), findsOneWidget);
      expect(checked(tester, 'Second'), isTrue);
      expect(checked(tester, 'First'), isFalse);

      final all = find.text('Select all');
      bool allChecked() => tester
          .widget<Semantics>(
            find
                .ancestor(
                  of: all,
                  matching: find.byWidgetPredicate(
                    (w) => w is Semantics && w.properties.checked != null,
                  ),
                )
                .first,
          )
          .properties
          .checked!;
      expect(allChecked(), isFalse);

      await tester.tap(all);
      await tester.pumpAndSettle();
      expect(find.text('3 selected'), findsOneWidget);
      expect(find.text('3 turns · no pictures'), findsOneWidget);
      expect(allChecked(), isTrue);

      await tester.tap(all);
      await tester.pumpAndSettle();
      expect(allChecked(), isFalse);
      final share = tester.widget<ButtonStyleButton>(
        find.ancestor(
          of: find.text('Share'),
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        ),
      );
      expect(share.onPressed, isNull);
    });

    testWidgets('shares the checked turns as a web page that says they are '
        'AI-generated', (tester) async {
      final delivered = await pump(tester, printer: _Printer());
      await openSheet(tester);
      await tester.tap(find.text('Web page'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share').last);
      await tester.pumpAndSettle();

      final share = delivered.single;
      expect(share.mimeType, 'text/html');
      expect(share.name, 'Plans.html');
      final html = utf8.decode(share.bytes);
      expect(html, contains('Second'));
      expect(html, contains('Third'));
      expect(html, isNot(contains('First')));
      expect(
        html,
        contains('2 turns · AI-generated content, for reference only'),
      );
      expect(find.byType(SharePage), findsNothing, reason: 'done: closed');
    });

    testWidgets('prints the PDF from the same page, and says how many pages '
        'it has', (tester) async {
      final printer = _Printer();
      final delivered = await pump(tester, printer: printer);
      await openSheet(tester);
      await tester.tap(find.text('PDF'));
      await tester.pumpAndSettle();
      expect(find.textContaining('3 pages'), findsOneWidget);
      await tester.tap(find.text('Share').last);
      await tester.pumpAndSettle();

      final share = delivered.single;
      expect(share.mimeType, 'application/pdf');
      expect(share.name, 'Plans.pdf');
      expect(utf8.decode(share.bytes), '%PDF-');
      expect(printer.pages.single, contains('Third'));
      expect(printer.pages.single, isNot(contains('First')));
    });

    testWidgets('offers only the web page where there is no PDF printer', (
      tester,
    ) async {
      await pump(tester);
      await openSheet(tester);
      expect(find.text('Web page'), findsOneWidget);
      expect(find.text('PDF'), findsNothing);
    });
  });

  testWidgets('Share under a chat reply opens the share screen with that '
      'turn checked', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final sessions = container.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(id: 's1', title: 'Trip', createdAt: 1, updatedAt: 1),
    );
    var t = 0;
    for (final (role, text) in [
      (Role.user, 'Where to go?'),
      (Role.assistant, 'The coast.'),
      (Role.user, 'When?'),
      (Role.assistant, 'In May.'),
    ]) {
      t++;
      await sessions.insertMessage(
        StoredMessage(
          id: 'm$t',
          sessionId: 's1',
          createdAt: t,
          message: Message(role: role, parts: [TextPart(text)]),
        ),
      );
    }
    await container.read(chatControllerProvider.notifier).openSession('s1');
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
    await tester.pumpAndSettle();

    await tester.tap(findTooltip('Share').first);
    await tester.pumpAndSettle();

    expect(find.byType(SharePage), findsOneWidget);
    expect(find.text('1 selected'), findsOneWidget);
    final page = tester.widget<SharePage>(find.byType(SharePage));
    expect(page.title, 'Trip');
    expect(page.turns.map((t) => t.prompt), ['Where to go?', 'When?']);
    expect(page.initial, 0);
  });
}
