import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_html.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_patch.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The owner's answer on the Markdown family (2026-11-19, A): when the
/// markdown package throws on a reply, for any reason, the reply is shown,
/// searched and shared as typed.

const _labels = ShareLabels(
  subtitle: '19 Nov 2026 · 1 turn',
  disclaimer: 'AI-generated content, for reference only',
  footer: 'Shared from Buddy',
  sources: 'Sources',
  codeTitle: 'Code',
  stopped: 'Stopped',
  pictureLeftOut: 'Picture left out',
);

String _share(String reply) => shareHtml(
  ShareConversation(
    title: 'Notes',
    date: DateTime(2026, 11, 19),
    turns: [
      ShareTurn(messageIds: const {'1'}, reply: reply),
    ],
  ),
  labels: _labels,
  images: const {},
);

/// [reply] drawn by AppMarkdown in [locale]: the text it shows, and what a
/// select-all copies.
Future<String?> _drawAndCopy(
  WidgetTester tester,
  String reply, {
  String locale = 'en',
}) async {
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
  tester.view.physicalSize = const Size(600, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    l10nHost(
      locale: Locale(locale),
      Scaffold(
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: AppMarkdown(data: reply, fontSize: 16),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
  final gesture = await tester.startGesture(
    tester.getTopLeft(find.byType(RichText).first) + const Offset(2, 6),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump();
  await gesture.moveBy(const Offset(20, 0));
  await tester.pump();
  await gesture.up();
  await tester.pumpAndSettle();
  for (final key in [LogicalKeyboardKey.keyA, LogicalKeyboardKey.keyC]) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
  }
  return copied;
}

void main() {
  tearDown(() => debugFailParsing = null);

  // No known reply makes the package throw since round 85 (ten thousand
  // nested quotes overflowed the `dart` tool's stack, but the test runner's
  // takes a hundred thousand), so a test hook makes it throw while it
  // parses.
  group('a reply the markdown package throws on', () {
    const replies = {
      'en': 'Plan: **bold**, `code` and <b>tag</b>\nsecond line',
      'zh': '计划：**粗体**、`代码`和<b>标签</b>\n第二行',
    };
    for (final MapEntry(key: locale, value: reply) in replies.entries) {
      test('is searched and shared as typed, $locale', () {
        debugFailParsing = (_) => true;
        expect(markdownSearchText(reply).runs, [reply]);
        final page = _share(reply);
        final typed = reply
            .replaceAll('<', '&lt;')
            .replaceAll('>', '&gt;')
            .replaceAll('\n', '<br>\n');
        expect(page, contains('<p>$typed</p>'));
        expect(page, isNot(contains('<strong>')));
      });
      testWidgets('is drawn as typed and copied whole, $locale', (
        tester,
      ) async {
        debugFailParsing = (_) => true;
        final copied = await _drawAndCopy(tester, reply, locale: locale);
        expect(find.text(reply, findRichText: true), findsOneWidget);
        expect(copied, reply);
      });
      testWidgets('is drawn formatted when the package does not throw, '
          '$locale', (tester) async {
        await _drawAndCopy(tester, reply, locale: locale);
        expect(find.text(reply, findRichText: true), findsNothing);
      });
    }
  });

  // ChkChat86 on 25e8b354.
  test('logs the error behind a reply shown as typed', () {
    final logged = <String>[];
    final previous = debugPrint;
    debugPrint = (message, {wrapWidth}) => logged.add(message ?? '');
    addTearDown(() => debugPrint = previous);
    debugFailParsing = (_) => true;
    markdownSearchText('A **reply**');
    expect(
      logged.where(
        (line) =>
            line.contains('[markdown]') &&
            line.contains('reply shown as typed') &&
            line.contains('debugFailParsing'),
      ),
      isNotEmpty,
    );
  });

  for (final (locale, reply, query) in [
    ('en', 'Plan: **bold** plan and a plan', 'plan'),
    ('zh', '计划：**粗体**计划和计划', '计划'),
  ]) {
    testWidgets('marks a search\'s matches on a reply shown as typed, '
        '$locale', (tester) async {
      debugFailParsing = (_) => true;
      await tester.pumpWidget(
        l10nHost(
          locale: Locale(locale),
          Scaffold(
            body: SearchHighlight(
              query: query,
              current: 1,
              child: AppMarkdown(data: reply, fontSize: 16),
            ),
          ),
        ),
      );
      final marked = <TextSpan>[];
      void walk(InlineSpan span) {
        if (span is! TextSpan) return;
        if (span.style?.backgroundColor != null) marked.add(span);
        span.children?.forEach(walk);
      }

      for (final text in tester.widgetList<RichText>(find.byType(RichText))) {
        walk(text.text);
      }
      expect(marked, hasLength(3));
      expect(marked.whereType<CurrentMatchSpan>(), hasLength(1));
      expect(markdownSearchText(reply).count(query), 3);
    });
  }
}
