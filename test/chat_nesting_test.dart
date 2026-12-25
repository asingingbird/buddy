import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as m;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// CHAT-51 line 7: a reply nested far past anything written to be read is
/// shown as typed, as a reply the Markdown package throws on is (owner,
/// 2026-11-19, FAMILY-MARKDOWN A), not as Flutter's error box.
void main() {
  String quotes(int depth) => '${'>' * depth} deep';
  String lists(int depth) =>
      [for (var i = 0; i < depth; i++) '${'  ' * i}- item $i'].join('\n');
  String numbered(int depth) =>
      [for (var i = 0; i < depth; i++) '${'   ' * i}1. item $i'].join('\n');
  String mixed(int depth) =>
      '${'> - ' * (depth ~/ 2)}${depth.isOdd ? '> ' : ''}deep';
  String tasks(int depth) =>
      [for (var i = 0; i < depth; i++) '${'  ' * i}- [ ] task $i'].join('\n');

  /// The error drawing [data] raised, if any, and whether it was drawn as
  /// typed, one text holding it all.
  Future<(Type?, bool)> draw(WidgetTester tester, String data) async {
    // Wide enough for a numbered list $maxReplyNesting deep, whose
    // indentation leaves no room for its text on a narrower screen.
    tester.view.physicalSize = const Size(2400, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: SingleChildScrollView(
            child: AppMarkdown(data: data, fontSize: 16),
          ),
        ),
      ),
    );
    await tester.pump();
    final error = tester.takeException()?.runtimeType;
    final typed = find.text(data).evaluate().length == 1;
    // Unmounted before the checks: a failing test left with Flutter's stack
    // overflow in its tree takes minutes to end.
    await tester.pumpWidget(const SizedBox());
    return (error, typed);
  }

  for (final (name, data) in [
    ('10,000 quotes', quotes(10000)),
    ('10,000 spaced quotes', '${'> ' * 10000}deep'),
    ('1,000 nested lists', lists(1000)),
    ('10,000 list markers on a line', '${'- ' * 10000}deep'),
  ]) {
    testWidgets('$name draw as typed, with no error', (tester) async {
      final (error, typed) = await draw(tester, data);
      expect(error, isNull);
      expect(typed, isTrue);
    });
  }

  for (final (name, make) in [
    ('quotes', quotes),
    ('bullet lists', lists),
    ('numbered lists', numbered),
    ('quotes and lists', mixed),
    ('task lists', tasks),
  ]) {
    testWidgets('$name nested $maxReplyNesting deep are drawn, one more '
        'level as typed', (tester) async {
      final deepest = make(maxReplyNesting);
      expect(await draw(tester, deepest), (null, false));
      expect(markdownSearchText(deepest).runs, isNot([deepest]));
      final past = make(maxReplyNesting + 1);
      expect(await draw(tester, past), (null, true));
      expect(markdownSearchText(past).runs, [past]);
    });
  }

  test('search and Share take a reply nested too deep as typed', () {
    final reply = quotes(10000);
    expect(markdownSearchText(reply).runs, [reply]);
    String share(String reply) => shareHtml(
      ShareConversation(
        title: 'Notes',
        date: DateTime(2026, 11, 26),
        turns: [
          ShareTurn(messageIds: const {'1'}, reply: reply),
        ],
      ),
      labels: const ShareLabels(
        subtitle: '',
        disclaimer: '',
        footer: '',
        sources: '',
        codeTitle: '',
        stopped: '',
        pictureLeftOut: '',
      ),
      images: const {},
    );
    final html = share(reply);
    expect(html, contains('&gt;&gt;&gt;&gt;'));
    expect(html, isNot(contains('<blockquote')));
    expect(share('> quoted'), contains('<blockquote'));
    // Share's alerts (`> [!NOTE]`) nest as quotes do.
    String alerts(int depth) => [
      for (var i = 1; i <= depth; i++) '${'> ' * i}[!NOTE]',
      '${'> ' * depth}deep',
    ].join('\n');
    expect(share(alerts(1)), contains('markdown-alert'));
    expect(
      share(alerts(maxReplyNesting + 1)),
      isNot(contains('markdown-alert')),
    );
    expect(share(alerts(maxReplyNesting + 1)), contains('&gt; [!NOTE]'));
  });

  test('each block syntax that holds blocks counts a level', () {
    final footnotes = '${'[^a]: ' * (maxReplyNesting + 1)}x';
    for (final set in [
      m.ExtensionSet.none,
      m.ExtensionSet.gitHubFlavored,
      m.ExtensionSet.gitHubWeb,
    ]) {
      for (final text in [
        quotes(maxReplyNesting + 1),
        lists(maxReplyNesting + 1),
        numbered(maxReplyNesting + 1),
        tasks(maxReplyNesting + 1),
        if (set != m.ExtensionSet.none) footnotes,
      ]) {
        List<m.Node> parse(String text) => m.Document(
          extensionSet: m.ExtensionSet.none,
          blockSyntaxes: replyBlockSyntaxes(set),
          inlineSyntaxes: set.inlineSyntaxes,
        ).parseLines(text.split('\n'));
        expect(
          () => parse(text),
          throwsA(isA<ReplyNestedTooDeep>()),
          reason: text.substring(0, 12),
        );
      }
    }
  });

  testWidgets('the next reply is counted from the top', (tester) async {
    expect(markdownSearchText(quotes(10000)).runs, hasLength(1));
    const reply = '> quoted words\n\n- first item\n  - inner item\n\n1. one';
    expect(markdownSearchText(reply).runs, contains('quoted words'));
    expect(await draw(tester, reply), (null, false));
  });
}
