import 'dart:math' as math;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/app/shell.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'support/tooltip_finder.dart';

/// Collects the plain text of every [Text]/[RichText] the widget rendered, so
/// we can assert on what the user actually sees (markdown_widget emits a tree
/// of Text/RichText spans, not a single string).
String _renderedText(WidgetTester tester) {
  final buf = StringBuffer();
  for (final w in tester.widgetList(find.byType(RichText))) {
    final rt = w as RichText;
    buf.write(rt.text.toPlainText());
  }
  return buf.toString();
}

Future<void> _pump(
  WidgetTester tester,
  String data, {
  bool collapsibleCodeBlocks = false,
  bool dark = false,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? ThemeData.dark() : null,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: SingleChildScrollView(
          child: AppMarkdown(
            data: data,
            fontSize: 14,
            collapsibleCodeBlocks: collapsibleCodeBlocks,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'bold at start of a list item with currency dollars renders bold, '
    'not raw ** (dollar amounts must not be parsed as LaTeX math)',
    (tester) async {
      const md =
          "- **Anthropic's \$1.5B settlement approved:** A judge granted final "
          "approval to Anthropic's \$1.5 billion settlement with authors.";
      await _pump(tester, md);

      final text = _renderedText(tester);
      // The literal ** markers must be consumed by the bold parser, not leaked.
      expect(
        text.contains('**'),
        isFalse,
        reason:
            'raw ** leaked — dollars were mis-parsed as LaTeX, breaking '
            'the surrounding bold span',
      );
      // The content itself is still present.
      expect(text.contains("Anthropic's"), isTrue);
      expect(text.contains(r'$1.5B'), isTrue);
    },
  );

  testWidgets('real inline LaTeX math is still rendered (not shown raw)', (
    tester,
  ) async {
    await _pump(tester, r'The identity $x^2 + y^2 = z^2$ holds.');
    final text = _renderedText(tester);
    // flutter_math renders the formula as glyphs, so the raw `$x^2...$` source
    // must NOT appear verbatim in the rendered text.
    expect(
      text.contains(r'$x^2'),
      isFalse,
      reason: 'inline math should be rendered by flutter_math, not raw',
    );
  });

  testWidgets('code actions belong to the header, with unchanged payloads', (
    tester,
  ) async {
    const code = 'final answer = 42;';
    await _pump(tester, '```dart\n$code\n```');
    final header = find.byKey(const ValueKey('code-block-header'));
    expect(header, findsOneWidget);
    final copy = find.descendant(of: header, matching: find.byType(CopyButton));
    final download = find.descendant(
      of: header,
      matching: find.byType(SaveToFileButton),
    );
    expect(copy, findsOneWidget);
    expect(download, findsOneWidget);
    expect(tester.widget<CopyButton>(copy).text.trim(), code);
    expect(
      tester.widget<SaveToFileButton>(download).suggestedName,
      codeFileName('dart'),
    );
    expect(
      tester.widget<SaveToFileButton>(download).stamped,
      isTrue,
      reason: "TR-41.11: a code block's file is offered with the save's time",
    );
    expect(
      find.descendant(of: header, matching: find.text(code)),
      findsNothing,
    );
    expect(find.text(code), findsOneWidget);
  });

  String lines(int n) => List.generate(n, (i) => 'line ${i + 1}').join('\n');
  final preview = find.byKey(const ValueKey('code-block-collapsed-preview'));
  final showAll = find.byKey(const ValueKey('code-block-show-all'));

  testWidgets('a long chat code block shows its first ten lines, then '
      'Show all', (tester) async {
    // Blank lines among them, as real code has: one stood taller than a code
    // line, and the fold drifted into line 10.
    final code = List.generate(
      20,
      (i) => i % 3 == 2 ? '' : 'line ${i + 1}',
    ).join('\n');
    await _pump(tester, '```text\n$code\n```', collapsibleCodeBlocks: true);

    expect(find.text('Show all'), findsOneWidget);
    final cut = tester.getRect(preview);
    // The fold falls between line 10 and line 11, not through either.
    expect(tester.getRect(find.text('line 10')).bottom, cut.bottom);
    expect(tester.getRect(find.text('line 11')).top, cut.bottom);
    expect(tester.getTopLeft(showAll).dy, greaterThanOrEqualTo(cut.bottom));
  });

  /// Pumps [data] in a reading panel beside a [sidebar], with the panel's own
  /// Navigator, as a shell branch has, in a window [window] wide. With a
  /// [navBar] the panel sits above a bottom nav bar that height plus the
  /// [homeIndicator] strip, inside a Scaffold, as the narrow shell lays out.
  ///
  /// [stream], when given, holds the markdown instead of [data] and can be
  /// changed afterwards, as a reply still coming in changes.
  Future<void> pumpInPanel(
    WidgetTester tester,
    String data, {
    double sidebar = 200,
    Size window = const Size(800, 600),
    double statusBar = 0,
    double homeIndicator = 0,
    double? navBar,
    bool topBar = false,
    ValueNotifier<String>? stream,
  }) async {
    tester.view.physicalSize = window;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = FakeViewPadding(
      top: statusBar,
      bottom: homeIndicator,
    );
    addTearDown(tester.view.reset);
    const header = ToolHeaderBars(
      themeFontSize: 14,
      textScaler: TextScaler.noScaling,
      configBar: Text('Chat'),
      modelBar: Text('Model'),
      inToolbar: true,
    );
    final panel = Row(
      children: [
        SizedBox(width: sidebar),
        Expanded(
          child: Navigator(
            onGenerateRoute: (_) => MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                // Like Chat's: a toolbar row and the model line under it.
                // A Scaffold with an app bar also takes the status bar
                // out of its body's MediaQuery.
                appBar: topBar
                    ? AppBar(
                        flexibleSpace: const SafeArea(child: header),
                        bottom: header.toolbarBottom,
                      )
                    : null,
                body: SingleChildScrollView(
                  child: ValueListenableBuilder<String>(
                    valueListenable: stream ?? ValueNotifier(data),
                    builder: (_, data, _) => AppMarkdown(
                      data: data,
                      fontSize: 14,
                      collapsibleCodeBlocks: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: navBar == null
            ? panel
            : Scaffold(
                body: BottomNavBarScope(height: navBar, child: panel),
                bottomNavigationBar: SafeArea(
                  top: false,
                  child: SizedBox(height: navBar),
                ),
              ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Where the harness's two-line top bar ends, under [statusBar].
  double barBottom({double statusBar = 0}) =>
      statusBar +
      kToolbarHeight +
      const ToolHeaderBars(
        themeFontSize: 14,
        textScaler: TextScaler.noScaling,
        configBar: Text('Chat'),
        modelBar: Text('Model'),
        inToolbar: true,
      ).toolbarBottom.preferredSize.height;

  for (final (what, target) in [
    ('the block', preview),
    ('Show all', showAll),
  ]) {
    testWidgets('tapping $what opens all of the code in a panel 88% of the '
        'reading panel wide that reaches up to just under the top bar', (
      tester,
    ) async {
      // A 600px reading panel beside a 200px sidebar: a wide layout.
      await pumpInPanel(tester, '```python\n${lines(20)}\n```', topBar: true);
      await tester.tap(target);
      await tester.pumpAndSettle();

      final panel = find.byType(AppPickerSheet);
      expect(panel, findsOneWidget);
      final rect = tester.getRect(panel);
      expect(rect.width, closeTo(600 * 0.88, 0.5));
      expect(rect.center.dx, closeTo(200 + 600 / 2, 0.5), reason: 'centred');
      // The whole sheet, drag handle and all, a small gap under the bar.
      final sheet = tester.getRect(find.byType(BottomSheet));
      expect(sheet.top, closeTo(barBottom() + 8, 0.5));
      expect(sheet.bottom, closeTo(600, 0.5));
      expect(
        find.descendant(of: panel, matching: find.text('Python')),
        findsOneWidget,
        reason: 'titled with the language, by its proper name',
      );
      expect(
        find.descendant(of: panel, matching: find.text('line 20')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panel, matching: find.byType(CopyButton)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: panel, matching: find.byType(SaveToFileButton)),
        findsOneWidget,
      );
    });
  }

  testWidgets('on a phone the code panel reaches up to the same gap under the '
      'top bar, above the nav bar, and holds there while the keyboard is up', (
    tester,
  ) async {
    await pumpInPanel(
      tester,
      '```python\n${lines(20)}\n```',
      sidebar: 0,
      window: const Size(390, 844),
      statusBar: 59,
      homeIndicator: 34,
      navBar: 64,
      topBar: true,
    );
    await tester.tap(showAll);
    await tester.pumpAndSettle();

    final top = barBottom(statusBar: 59) + 8;
    expect(tester.getRect(find.byType(BottomSheet)).top, closeTo(top, 0.5));

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byType(BottomSheet)).top, closeTo(top, 0.5));
  });

  testWidgets('on a narrow screen the panel is as wide as the reading panel', (
    tester,
  ) async {
    await pumpInPanel(
      tester,
      '```python\n${lines(20)}\n```',
      sidebar: 0,
      window: const Size(390, 844),
    );
    await tester.tap(showAll);
    await tester.pumpAndSettle();

    final rect = tester.getRect(find.byType(AppPickerSheet));
    expect(rect.left, 0);
    expect(rect.width, 390);
  });

  testWidgets('the panel numbers every line, each number level with its '
      'line', (tester) async {
    // Blank lines among them, which are numbered too.
    final code = List.generate(
      20,
      (i) => i % 3 == 2 ? '' : 'line ${i + 1}',
    ).join('\n');
    await pumpInPanel(tester, '```text\n$code\n```');
    await tester.tap(showAll);
    await tester.pumpAndSettle();

    final gutter = find.byKey(const ValueKey('code-panel-line-numbers'));
    Rect number(int n) =>
        tester.getRect(find.descendant(of: gutter, matching: find.text('$n')));
    expect(
      find.descendant(of: gutter, matching: find.text('21')),
      findsNothing,
    );
    final panel = find.byType(AppPickerSheet);
    for (final n in [1, 2, 10, 20]) {
      final line = tester.getRect(
        find.descendant(of: panel, matching: find.text('line $n')),
      );
      expect(number(n).center.dy, line.center.dy, reason: 'line $n');
      expect(number(n).right, lessThan(line.left), reason: 'line $n');
    }
    // The blank third line still gets its number, one line below the second.
    expect(
      number(3).top - number(2).top,
      closeTo(number(2).top - number(1).top, 0.01),
    );
  });

  group('searching the code panel', () {
    final field = find.byKey(const ValueKey('code-panel-search'));

    Future<void> openSearch(WidgetTester tester, String code) async {
      await pumpInPanel(tester, '```text\n$code\n```');
      await tester.tap(showAll);
      await tester.pumpAndSettle();
      await tester.tap(findTooltip('Search'));
      await tester.pumpAndSettle();
    }

    /// The panel's code lines that carry marks, by text, with the alpha of
    /// each mark on them.
    Map<String, List<double>> marked(WidgetTester tester) {
      final out = <String, List<double>>{};
      for (final text in tester.widgetList<RichText>(
        find.descendant(
          of: find.byType(AppPickerSheet),
          matching: find.byType(RichText),
        ),
      )) {
        final alphas = <double>[];
        text.text.visitChildren((span) {
          final mark = span.style?.backgroundColor;
          if (mark != null) alphas.add(mark.a);
          return true;
        });
        if (alphas.isNotEmpty) out[text.text.toPlainText()] = alphas;
      }
      return out;
    }

    /// The line holding the current match: the one mark drawn strongest.
    String current(WidgetTester tester) {
      final lines = marked(tester);
      final strongest = lines.values.expand((a) => a).reduce(math.max);
      return lines.entries.singleWhere((e) => e.value.contains(strongest)).key;
    }

    testWidgets('marks every match, counts them, and steps with Enter and '
        'Shift+Enter, wrapping round', (tester) async {
      await openSearch(tester, lines(30));
      await tester.enterText(field, 'LINE 2');
      await tester.pumpAndSettle();

      // Case-insensitive: "line 2" and "line 20" to "line 29".
      expect(find.text('1/11'), findsOneWidget);
      expect(marked(tester), hasLength(11));
      expect(current(tester), 'line 2');

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('2/11'), findsOneWidget);
      expect(current(tester), 'line 20');

      Future<void> shiftEnter() async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
      }

      await shiftEnter();
      expect(find.text('1/11'), findsOneWidget);
      await shiftEnter();
      expect(find.text('11/11'), findsOneWidget);
      expect(current(tester), 'line 29');
    });

    testWidgets('scrolls a match out of view into view, down and across', (
      tester,
    ) async {
      final code = [
        for (var i = 1; i <= 200; i++)
          i == 150 ? '${'x' * 300} needle' : 'line $i',
      ].join('\n');
      await openSearch(tester, code);
      await tester.enterText(field, 'needle');
      await tester.pumpAndSettle();

      // The code's own area: what scrolls both ways, under the search field.
      final viewport = tester.getRect(
        find.byKey(const ValueKey('code-panel-code')),
      );
      // ignore: avoid_print
      print('DIAG viewport=$viewport');
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.byType(AppPickerSheet),
          matching: find.byWidgetPredicate(
            (w) => w is RichText && w.text.toPlainText().endsWith('needle'),
          ),
        ),
      );
      final box = paragraph
          .getBoxesForSelection(
            const TextSelection(baseOffset: 301, extentOffset: 307),
          )
          .single
          .toRect();
      final match = Rect.fromPoints(
        paragraph.localToGlobal(box.topLeft),
        paragraph.localToGlobal(box.bottomRight),
      );
      expect(viewport.contains(match.topLeft), isTrue, reason: '$match');
      expect(viewport.contains(match.bottomRight), isTrue, reason: '$match');
    });

    testWidgets('Escape closes the search and its marks, not the panel', (
      tester,
    ) async {
      await openSearch(tester, lines(20));
      await tester.enterText(field, 'line');
      await tester.pumpAndSettle();
      expect(marked(tester), isNotEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(marked(tester), isEmpty);
      expect(find.byType(AppPickerSheet), findsOneWidget);
    });

    testWidgets('text the code does not contain says so and steps nowhere', (
      tester,
    ) async {
      await openSearch(tester, lines(20));
      await tester.enterText(field, 'nothing like it');
      await tester.pumpAndSettle();

      // "No matches", or 0/0 where the words would take more than a third of
      // the field, as the wide test font's do here (XC-50.2).
      expect(
        find.text('No matches').evaluate().length +
            find.text('0/0').evaluate().length,
        1,
      );
      for (final tooltip in ['Previous match', 'Next match']) {
        final button = tester.widget<IconButton>(
          find.ancestor(
            of: findTooltip(tooltip),
            matching: find.byType(IconButton),
          ),
        );
        expect(button.onPressed, isNull, reason: tooltip);
      }
    });
  });

  testWidgets('a panel opened while the reply is still coming in follows the '
      'code as it grows', (tester) async {
    final reply = ValueNotifier('```python\n${lines(12)}');
    addTearDown(reply.dispose);
    await pumpInPanel(tester, '', stream: reply);
    await tester.tap(showAll);
    await tester.pumpAndSettle();
    final panel = find.byType(AppPickerSheet);
    expect(
      find.descendant(of: panel, matching: find.text('line 12')),
      findsOneWidget,
    );

    // More of the reply arrives, then it finishes.
    reply.value = '```python\n${lines(30)}\n```';
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: panel, matching: find.text('line 30')),
      findsOneWidget,
      reason: 'the panel shows the code that came in after it opened',
    );
    final gutter = find.byKey(const ValueKey('code-panel-line-numbers'));
    expect(
      find.descendant(of: gutter, matching: find.text('30')),
      findsOneWidget,
    );

    // Search covers the new lines too.
    await tester.tap(findTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('code-panel-search')),
      'line 29',
    );
    await tester.pumpAndSettle();
    expect(find.text('No matches'), findsNothing);
  });

  testWidgets('the panel keeps the code exactly: leading tabs, indentation '
      'and blank lines, as Copy does', (tester) async {
    final code = [
      '\tdef f():',
      '\t\treturn 1',
      '',
      '    indented by spaces',
      for (var i = 0; i < 12; i++) 'x = 1',
      '',
    ].join('\n');
    await pumpInPanel(tester, '```python\n$code```');
    await tester.tap(showAll);
    await tester.pumpAndSettle();

    final panel = find.byType(AppPickerSheet);
    final shown = [
      for (final t in tester.widgetList<RichText>(
        find.descendant(of: panel, matching: find.byType(RichText)),
      ))
        t.text.toPlainText(),
    ];
    expect(shown, contains('\tdef f():'), reason: 'first line keeps its tab');
    expect(shown, contains('\t\treturn 1'));
    expect(shown, contains('    indented by spaces'));
    final gutter = find.byKey(const ValueKey('code-panel-line-numbers'));
    expect(
      find.descendant(of: gutter, matching: find.text('16')),
      findsOneWidget,
      reason: 'every line numbered, the blank one too',
    );
  });

  testWidgets('a very long block builds only the lines in view, and still '
      'finds and shows a match far down it', (tester) async {
    final code = [
      for (var i = 1; i <= 3000; i++) i == 2900 ? 'needle $i' : 'line $i',
    ].join('\n');
    await pumpInPanel(tester, '```text\n$code\n```');
    await tester.tap(showAll);
    await tester.pumpAndSettle();

    final panel = find.byType(AppPickerSheet);
    final built = tester
        .widgetList(
          find.descendant(
            of: panel,
            matching: find.byWidgetPredicate(
              (w) => w is RichText && w.text.toPlainText().startsWith('line '),
            ),
          ),
        )
        .length;
    expect(built, lessThan(300), reason: 'not all 3000 lines: $built');
    // The scroll still spans the whole code: the last number is reachable.
    await tester.tap(findTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('code-panel-search')),
      'needle',
    );
    await tester.pumpAndSettle();
    final viewport = tester.getRect(
      find.byKey(const ValueKey('code-panel-code')),
    );
    final hit = tester.getRect(
      find.descendant(of: panel, matching: find.text('needle 2900')),
    );
    expect(viewport.contains(hit.center), isTrue, reason: '$hit');
  });

  testWidgets('a code panel in a short window stays under the top bar', (
    tester,
  ) async {
    // A short landscape window: less room under the bar than a sheet's usual
    // 200px minimum, though the window itself is taller than that.
    await pumpInPanel(
      tester,
      '```python\n${lines(20)}\n```',
      sidebar: 0,
      window: const Size(700, 330),
      topBar: true,
    );
    await tester.ensureVisible(showAll);
    await tester.pumpAndSettle();
    await tester.tap(showAll);
    await tester.pumpAndSettle();

    final sheet = tester.getRect(find.byType(BottomSheet));
    expect(sheet.top, greaterThanOrEqualTo(barBottom() + 8 - 0.5));
  });

  testWidgets('ten lines or fewer, or outside chat, show the whole block', (
    tester,
  ) async {
    await _pump(
      tester,
      '```text\n${lines(10)}\n```',
      collapsibleCodeBlocks: true,
    );
    expect(showAll, findsNothing);
    expect(preview, findsNothing);

    await _pump(tester, '```text\n${lines(20)}\n```');
    expect(showAll, findsNothing);
    expect(preview, findsNothing);
  });

  test('Save offers a file named for the code block\'s language', () {
    expect(codeFileName('python'), 'code.py');
    expect(codeFileName('C++'), 'code.cpp');
    expect(codeFileName('yml'), 'code.yaml');
    expect(codeFileName(''), 'code.txt');
    expect(codeFileName('vue'), 'code.vue', reason: 'a plausible extension');
    expect(codeFileName('not a language'), 'code.txt');
  });

  test('the panel names a language as it is written', () {
    expect(codeLanguageLabel('python'), 'Python');
    expect(codeLanguageLabel('js'), 'JavaScript');
    expect(codeLanguageLabel('cpp'), 'C++');
    expect(codeLanguageLabel('JSON'), 'JSON');
    expect(codeLanguageLabel('yml'), 'YAML');
    expect(codeLanguageLabel('vue'), 'Vue', reason: 'unlisted: capitalised');
    expect(codeLanguageLabel(''), isNull, reason: 'no language');
    expect(codeLanguageLabel('text'), isNull, reason: 'plain text');
  });

  for (final dark in [false, true]) {
    testWidgets(
      'highlighted and plain code tokens share one font, size and weight '
      '(${dark ? 'dark' : 'light'})',
      (tester) async {
        await _pump(
          tester,
          '```dart\nfinal int x = 42; // note\n```',
          dark: dark,
        );

        final code = tester
            .widgetList<RichText>(find.byType(RichText))
            .firstWhere((r) => r.text.toPlainText().contains('final int'));
        final styles = <String, TextStyle>{};
        void walk(InlineSpan span, TextStyle inherited) {
          final style = inherited.merge(span.style);
          if (span is TextSpan) {
            final text = span.text?.trim() ?? '';
            if (text.isNotEmpty) styles[text] = style;
            for (final child in span.children ?? const <InlineSpan>[]) {
              walk(child, style);
            }
          }
        }

        walk(code.text, const TextStyle());

        expect(
          styles.keys,
          containsAll(['final', 'int', 'x =', '42', ';', '// note']),
        );
        final sizes = {for (final s in styles.values) s.fontSize};
        final families = {for (final s in styles.values) s.fontFamily};
        final weights = {for (final s in styles.values) s.fontWeight};
        final italics = {for (final s in styles.values) s.fontStyle};
        expect(sizes, hasLength(1), reason: 'sizes: $styles');
        expect(sizes.single, isNotNull);
        expect(families, hasLength(1), reason: 'families: $styles');
        expect(weights, hasLength(1), reason: 'weights: $styles');
        expect(italics, hasLength(1), reason: 'italics: $styles');
        final colors = {for (final s in styles.values) s.color};
        expect(colors.length, greaterThan(1), reason: 'still highlighted');
      },
    );
  }

  testWidgets('the code-block copy button is the shared chat copy button', (
    tester,
  ) async {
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

    await _pump(tester, '```dart\nfinal x = 1;\n```');

    expect(find.byType(CopyButton), findsOneWidget);
    expect(find.byType(IconButton), findsNothing);

    await tester.tap(find.byType(CopyButton));
    await tester.pump();
    expect(copied, 'final x = 1;\n');
    await tester.pump(const Duration(seconds: 2));
  });
}
