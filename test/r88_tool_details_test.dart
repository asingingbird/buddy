import 'dart:convert';
import 'dart:io';

import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart' show codeFileName;
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A save dialog that keeps the name it offered and is backed out of.
class _SaveDialog extends FileSelectorPlatform {
  final names = <String?>[];

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    names.add(options.suggestedName);
    return null;
  }
}

/// The owner's TOOL-1 B (2026-11-20): a tool call's details sheet names the
/// tool, then its server and a badge for how it ended; an Input | Output
/// switch opens on Output. Input is a table of what was sent; Output is what
/// came back, formatted (JSON laid out and coloured in a code block, other
/// text as Markdown; no Raw since the owner's CHAT-54 line 3 A note,
/// 2026-11-25), with Buddy's own Copy ("reuse what we already have"); a
/// declined, stopped or failed call says so in a notice. The words are
/// written out, so a test can't pass through the keys.
void main() {
  const ok = ToolStep(
    serverId: 'c7',
    server: 'Context7',
    tool: 'query-docs',
    ok: true,
    input: {'libraryId': '/rrousselgit/riverpod', 'tokens': 4000},
    output: '{"library":"/rrousselgit/riverpod","tokens":1832}',
  );
  const text = ToolStep(
    serverId: 'gh',
    server: 'GitHub',
    tool: 'search_issues',
    ok: true,
    input: {'q': 'modify a provider'},
    output: 'Found **3** issues',
  );

  Future<void> show(
    WidgetTester tester,
    ToolStep step, {
    String lang = 'en',
  }) async {
    tester.view.physicalSize = const Size(390, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        SizedBox(
          height: 740,
          child: McpToolStepDetails(step: step, fontSize: 15),
        ),
        locale: Locale(lang),
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder code(String line) => find.textContaining(line, findRichText: true);

  for (final (lang, done, input, output) in [
    ('en', 'Done', 'Input · 2', 'Output'),
    ('zh', '完成', '输入 · 2', '输出'),
  ]) {
    testWidgets('$lang: the tool is the title, its server and a badge under '
        'it, and the sheet opens on Output', (tester) async {
      await show(tester, ok, lang: lang);
      expect(find.text('query-docs'), findsOneWidget);
      expect(find.text('Context7 · query-docs'), findsNothing);
      expect(find.text('Context7'), findsOneWidget);
      expect(find.widgetWithText(McpBadge, done), findsOneWidget);
      expect(find.text(input), findsOneWidget);
      expect(find.text(output), findsOneWidget);
      final segments = tester.widget<SegmentedButton<bool>>(
        find.byType(SegmentedButton<bool>).first,
      );
      expect(segments.selected, {true});
      // What was sent waits behind Input.
      expect(find.text('libraryId'), findsNothing);
    });
  }

  testWidgets("Input is a table: each name beside its value, with Buddy's "
      'Copy, which copies the input as JSON', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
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
    await show(tester, ok);
    await tester.tap(find.text('Input · 2'));
    await tester.pumpAndSettle();
    final name = tester.getRect(find.text('libraryId'));
    final value = tester.getRect(find.text('/rrousselgit/riverpod'));
    expect(value.left, greaterThan(name.right));
    expect(value.top, closeTo(name.top, 4));
    expect(find.byType(CopyButton), findsOneWidget);
    await tester.tap(find.byType(CopyButton));
    await tester.pump();
    expect(
      copied,
      '{\n  "libraryId": "/rrousselgit/riverpod",\n  "tokens": 4000\n}',
    );
    await tester.pump(const Duration(seconds: 2));
  });

  // CHAT-54.3 B, the owner's answer (2026-11-26, open decisions): Input has
  // Save beside its Copy, as Output does, writing the indented JSON Copy
  // gives (a value's line breaks stay \n escapes) under the stamped
  // code.json a JSON output's Save offers.
  const note = ToolStep(
    serverId: 'fs',
    server: 'Files',
    tool: 'write_file',
    ok: true,
    input: {
      'path': 'notes/trip-plan.md',
      'content': '# Trip plan\n\n- Day 1: Kyoto',
    },
    output: 'Wrote 2 lines',
  );
  const noteJson =
      '{\n'
      '  "path": "notes/trip-plan.md",\n'
      r'  "content": "# Trip plan\n\n- Day 1: Kyoto"'
      '\n}';

  for (final (lang, tab, copy, save) in [
    ('en', 'Input · 2', 'Copy', 'Save'),
    ('zh', '输入 · 2', '复制', '保存'),
  ]) {
    testWidgets('$lang: Input has Save beside Copy, as Output does, for the '
        'JSON Copy gives, as a stamped code.json', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String;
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
      await show(tester, note, lang: lang);
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      final actions = find.byType(MessageActions);
      expect(actions, findsOneWidget);
      final copyButton = find.descendant(
        of: actions,
        matching: find.byType(CopyButton),
      );
      final saveButton = find.descendant(
        of: actions,
        matching: find.byType(SaveToFileButton),
      );
      expect(copyButton, findsOneWidget);
      expect(saveButton, findsOneWidget);
      expect(findTooltip(copy), findsOneWidget);
      expect(findTooltip(save), findsOneWidget);
      final saving = tester.widget<SaveToFileButton>(saveButton);
      expect(saving.text, noteJson);
      expect(saving.suggestedName, codeFileName('json'));
      expect(saving.stamped, isTrue);
      expect(saving.iconSize, kMessageActionIconSize);
      expect(saving.compact, isFalse);
      // Copy, then Save, in one row under the table.
      final copyAt = tester.getTopLeft(copyButton);
      final saveAt = tester.getTopLeft(saveButton);
      expect(saveAt.dy, copyAt.dy);
      expect(saveAt.dx, greaterThan(copyAt.dx));
      expect(
        copyAt.dy,
        greaterThan(tester.getBottomLeft(find.text('notes/trip-plan.md')).dy),
      );
      // What Save writes is what Copy gives.
      await tester.tap(copyButton);
      await tester.pump();
      expect(copied, noteJson);
      await tester.pump(const Duration(seconds: 2));
    });
  }

  testWidgets("Input's Copy and Save are the Output's: the same sizes, "
      'place and gap', (tester) async {
    await show(tester, text);
    Rect at(Type type) => tester.getRect(
      find.descendant(
        of: find.byType(MessageActions),
        matching: find.byType(type),
      ),
    );
    final outCopy = at(CopyButton), outSave = at(SaveToFileButton);
    await tester.tap(find.text('Input · 1'));
    await tester.pumpAndSettle();
    final inCopy = at(CopyButton), inSave = at(SaveToFileButton);
    expect(inCopy.size, outCopy.size);
    expect(inSave.size, outSave.size);
    expect(inCopy.left, outCopy.left);
    expect(inSave.left - inCopy.right, outSave.left - outCopy.right);
    final icons = find.descendant(
      of: find.byType(MessageActions),
      matching: find.byType(Icon),
    );
    expect(icons, findsNWidgets(2));
    for (final icon in tester.widgetList<Icon>(icons)) {
      expect(icon.size, kMessageActionIconSize);
    }
  });

  // XC-71.13 A (owner, 2026-11-27): under the Markdown output and under the
  // Input table, Copy's highlight box (its 48 px target less
  // MessageActions.boxInset) stands on the content's edge, as under a Chat
  // reply, where it stood 8.5 px inside it.
  for (final (lang, tab) in [
    ('en', 'Output'),
    ('en', 'Input · 1'),
    ('zh', '输出'),
    ('zh', '输入 · 1'),
  ]) {
    testWidgets("$lang $tab: Copy's highlight box starts at the content's "
        'edge', (tester) async {
      await show(tester, text, lang: lang);
      final input = tab.contains('·');
      if (input) {
        await tester.tap(find.text(tab));
        await tester.pumpAndSettle();
      }
      final edge = tester
          .getRect(
            input
                ? find.text('q')
                : find.textContaining('Found', findRichText: true).first,
          )
          .left;
      final copy = tester
          .getRect(
            find.descendant(
              of: find.byType(MessageActions),
              matching: find.byType(CopyButton),
            ),
          )
          .deflate(MessageActions.boxInset);
      expect(edge, 16, reason: "the column's edge");
      expect(copy.left, moreOrLessEquals(edge, epsilon: 0.5));
    });
  }

  testWidgets("Input's Save offers code_<date>-<time>.json in the save "
      'dialog', (tester) async {
    final dialog = _SaveDialog();
    final files = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = dialog;
    addTearDown(() => FileSelectorPlatform.instance = files);
    // A desktop asks where to save; a phone's share sheet takes the name.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await show(tester, note);
      await tester.tap(find.text('Input · 2'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SaveToFileButton));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      expect(dialog.names, hasLength(1));
      expect(dialog.names.single, matches(RegExp(r'^code_\d{8}-\d{6}\.json$')));
    } finally {
      // A widget test must end with the platform as it found it.
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('the Chat guide (en, zh) and DESIGN.md give Input Save too', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final en = prose('website/content/en/tools/chat.md');
    expect(en, contains('Each has **Copy** and **Save**.'));
    expect(
      en,
      contains(
        'for the input they give what was sent as JSON, saved as a '
        '`.json` file.',
      ),
    );
    expect(en, isNot(contains('an output has **Save** too')));
    // CHAT-56 line 3: a JSON output is laid out, its values as sent.
    expect(en, isNot(contains('exactly as the tool sent it')));
    expect(
      en,
      contains(
        'For an output they give the text as the tool sent it (JSON laid '
        'out, its values unchanged)',
      ),
    );
    final zh = prose('website/content/zh/tools/chat.md');
    expect(zh, contains('两者都有**复制**和**保存**'));
    expect(zh, contains('输入以 JSON 给出发送的内容，保存为 `.json` 文件。'));
    expect(zh, isNot(contains('输出还可以**保存**')));
    expect(zh, isNot(contains('原样文字')));
    expect(zh, contains('输出给出工具返回的文字（JSON 排好格式，值不变）'));
    final design = prose('DESIGN.md');
    expect(
      design,
      contains(
        'and under it Copy and Save, as under the Output (`CopyButton`, '
        '`SaveToFileButton`',
      ),
    );
    expect(design, contains('Save offers it stamped as `code.json`'));
    expect(design, isNot(contains("Buddy's own Copy (`CopyButton`, as under")));
  });

  testWidgets('an Input with nothing sent has neither Copy nor Save', (
    tester,
  ) async {
    await show(
      tester,
      const ToolStep(
        serverId: 'gh',
        server: 'GitHub',
        tool: 'list_repos',
        ok: true,
        output: 'buddy',
      ),
    );
    await tester.tap(find.text('Input · 0'));
    await tester.pumpAndSettle();
    expect(find.byType(MessageActions), findsNothing);
    expect(find.byType(SaveToFileButton), findsNothing);
  });

  testWidgets('a long value is cut to six lines until Show all', (
    tester,
  ) async {
    await show(
      tester,
      const ToolStep(
        serverId: 'gh',
        server: 'GitHub',
        tool: 'create_issue',
        ok: true,
        input: {
          'body':
              'word word word word word word word word word word '
              'word word word word word word word word word word word word '
              'word word word word word word word word word word word word '
              'word word word word word word word word word word word word '
              'word word word word word word word word word word word word '
              'word word word word word word word word word word word word '
              'word word word word word word word word word word word word',
        },
        output: 'Done',
      ),
    );
    await tester.tap(find.text('Input · 1'));
    await tester.pumpAndSettle();
    final cut = tester.widget<Text>(find.textContaining('word word').first);
    expect(cut.maxLines, 6);
    await tester.tap(find.textContaining('Show all ('));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.textContaining('word word').first).maxLines,
      isNull,
    );
    expect(find.text('Show less'), findsOneWidget);
  });

  // CHAT-54 line 3 A, with the owner's note (2026-11-25): "remove this
  // "formatted" / "raw" tabs, just render formatted".
  for (final (lang, formatted, raw) in [
    ('en', 'Formatted', 'Raw'),
    ('zh', '格式化', '原文'),
  ]) {
    testWidgets('$lang: Output has no Formatted | Raw switch; it lays JSON '
        "out in a JSON code block, with the block's own Copy", (tester) async {
      await show(tester, ok, lang: lang);
      expect(find.text(formatted), findsNothing);
      expect(find.text(raw), findsNothing);
      // Input | Output is the sheet's only switch.
      expect(find.byType(SegmentedButton<bool>), findsOneWidget);
      expect(find.text('JSON'), findsOneWidget);
      expect(code('"library": "/rrousselgit/riverpod",'), findsOneWidget);
      expect(code('"tokens": 1832'), findsOneWidget);
      expect(code('{"library":"/rrousselgit'), findsNothing);
      expect(find.byType(CopyButton), findsOneWidget);
    });
  }

  testWidgets('Output shows other text as Markdown, with Copy under it, '
      'which copies the text as the server sent it', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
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
    await show(tester, text);
    expect(find.textContaining('Found 3 issues', findRichText: true), findsOne);
    expect(find.textContaining('**3**', findRichText: true), findsNothing);
    expect(find.text('Raw'), findsNothing);
    expect(find.byType(CopyButton), findsOneWidget);
    await tester.tap(find.byType(CopyButton));
    await tester.pump();
    expect(copied, 'Found **3** issues');
    await tester.pump(const Duration(seconds: 2));
  });

  // CHAT-54.3, the owner's answer (2026-11-26): a Markdown output has a
  // Copy and a Save, as a JSON block's header does; Save writes the text as
  // the server sent it, under the stamped name the code block gives (md).
  testWidgets('Markdown output has Copy and Save, Save with the exact text '
      'and the code block\'s stamped name', (tester) async {
    const sent = '\n# Title\n\nFound **3** issues  \n';
    await show(
      tester,
      const ToolStep(
        serverId: 'gh',
        server: 'GitHub',
        tool: 'search_issues',
        ok: true,
        input: {'q': 'x'},
        output: sent,
      ),
    );
    final save = tester.widget<SaveToFileButton>(find.byType(SaveToFileButton));
    expect(save.text, sent);
    expect(save.suggestedName, codeFileName('md'));
    expect(save.stamped, isTrue);
    expect(save.iconSize, kMessageActionIconSize);
    expect(tester.widget<CopyButton>(find.byType(CopyButton)).text, sent);
    // Copy, then Save, in one row under the text, as a code block's header.
    final copyAt = tester.getTopLeft(find.byType(CopyButton));
    final saveAt = tester.getTopLeft(find.byType(SaveToFileButton));
    expect(saveAt.dy, copyAt.dy);
    expect(saveAt.dx, greaterThan(copyAt.dx));
    expect(findTooltip('Save'), findsOneWidget);
  });

  testWidgets('zh: Markdown output says 复制 and 保存', (tester) async {
    await show(tester, text, lang: 'zh');
    expect(findTooltip('复制'), findsOneWidget);
    expect(findTooltip('保存'), findsOneWidget);
  });

  // CHAT-56 line 3: JSON is laid out by its whitespace alone, as
  // JsonEncoder.withIndent lays it out (owner, 2026-11-26), never decoded and
  // written again, which changed numbers.
  group('CHAT-56 line 3: a JSON output laid out', () {
    test('as JsonEncoder.withIndent lays it out', () {
      for (final sent in [
        '{"library":"/rrousselgit/riverpod","tokens":1832}',
        ' [ 1 ,2, {"a" : [ ], "b":{ }, "c":[{"d":null}]}, true , false ] ',
        '{\n  "nested": {"list": ["x", "y , z: {"], "n": -3}\n}',
        '[]',
        '{"esc":"a \\" quote, a \\\\ and a ] bracket"}',
      ]) {
        expect(
          layoutJson(sent.trim()),
          const JsonEncoder.withIndent('  ').convert(jsonDecode(sent)),
          reason: sent,
        );
      }
    });

    testWidgets('its numbers and strings drawn, copied and saved as the tool '
        'sent them', (tester) async {
      const sent =
          '{"price":1.50,"big":12345678901234567890,"e":1e3,'
          r'"s":"caf\u00e9 \/ x","n":-0.0}';
      const laid =
          '{\n  "price": 1.50,\n  "big": 12345678901234567890,\n'
          '  "e": 1e3,\n'
          r'  "s": "caf\u00e9 \/ x",'
          '\n  "n": -0.0\n}';
      await show(
        tester,
        const ToolStep(
          serverId: 'c7',
          server: 'Context7',
          tool: 'query-docs',
          ok: true,
          input: {'q': 'x'},
          output: sent,
        ),
      );
      // The code block's text, which ends its last line.
      expect(
        tester.widget<CopyButton>(find.byType(CopyButton)).text,
        '$laid\n',
      );
      expect(
        tester.widget<SaveToFileButton>(find.byType(SaveToFileButton)).text,
        '$laid\n',
      );
      expect(code('"big": 12345678901234567890'), findsOneWidget);
      expect(code('12345678901234567000'), findsNothing);
      expect(code('"e": 1e3'), findsOneWidget);
    });
  });

  testWidgets('JSON output keeps one Save, the code block\'s, as json', (
    tester,
  ) async {
    await show(tester, ok);
    final save = tester.widget<SaveToFileButton>(find.byType(SaveToFileButton));
    expect(save.suggestedName, 'code.json');
    expect(save.stamped, isTrue);
  });

  // CHAT-54.3, the owner's clarification (2026-11-26): code of any kind in a
  // tool output is a code block as in a reply (its language, Copy, Save);
  // everything else, and an output that holds its own fences, is Markdown.
  for (final (output, label, file) in [
    ('name: demo\nversion: 1\nitems:\n  - a\n  - b', 'YAML', 'code.yaml'),
    ('import os\n\ndef main():\n    return os.getcwd()', 'Python', 'code.py'),
    ('#!/bin/bash\necho hi', 'Bash', 'code.sh'),
  ]) {
    testWidgets('$label output is a code block with its own Copy and Save '
        '($file), text as sent', (tester) async {
      await show(
        tester,
        ToolStep(
          serverId: 's',
          server: 'S',
          tool: 't',
          ok: true,
          input: const {'q': 'x'},
          output: '\n$output\n',
        ),
      );
      expect(find.text(label), findsOneWidget);
      expect(find.byType(MessageActions), findsNothing);
      final save = tester.widget<SaveToFileButton>(
        find.byType(SaveToFileButton),
      );
      expect(save.suggestedName, file);
      expect(save.stamped, isTrue);
      expect(save.text, '$output\n');
      expect(find.byType(CopyButton), findsOneWidget);
    });
  }

  testWidgets('an output that holds its own fence stays Markdown', (
    tester,
  ) async {
    await show(
      tester,
      const ToolStep(
        serverId: 's',
        server: 'S',
        tool: 't',
        ok: true,
        input: {'q': 'x'},
        output: 'Result:\n```python\nprint(1)\n```',
      ),
    );
    expect(find.byType(MessageActions), findsOneWidget);
    // Its python block has a Save of its own; the output's is in the row.
    final save = tester.widget<SaveToFileButton>(
      find.descendant(
        of: find.byType(MessageActions),
        matching: find.byType(SaveToFileButton),
      ),
    );
    expect(save.suggestedName, 'code.md');
    expect(save.text, 'Result:\n```python\nprint(1)\n```');
  });

  // CHAT-53 line 1: only JSON goes in the JSON block; text that merely
  // starts with "[" or "{" is Markdown, unless the output was cut, where a
  // JSON cut short stays in the block.
  for (final (output, shown, mark) in [
    (
      '[Riverpod docs](https://riverpod.dev) say: **use ref.watch** in build.',
      'use ref.watch in build.',
      '**use ref.watch**',
    ),
    ('[1] **First** result\n\n[2] Second result', '[1] First result', '**'),
    (
      '{{site_name}} is a **template** placeholder.',
      '{{site_name}} is a template placeholder.',
      '**template**',
    ),
  ]) {
    testWidgets('Output shows "${output.split('\n').first}" as Markdown, '
        'not JSON', (tester) async {
      await show(
        tester,
        ToolStep(
          serverId: 's',
          server: 'Search',
          tool: 'search',
          ok: true,
          input: const {'q': 'x'},
          output: output,
        ),
      );
      expect(find.text('JSON'), findsNothing);
      expect(find.textContaining(shown, findRichText: true), findsOneWidget);
      expect(find.textContaining(mark, findRichText: true), findsNothing);
      expect(find.byType(MessageActions), findsOneWidget);
    });
  }

  testWidgets('Output keeps a JSON output cut short in the JSON block', (
    tester,
  ) async {
    final long = '{"items":[${List.filled(800, '"entry"').join(',')}]}';
    await show(
      tester,
      ToolStep.of(
        serverId: 's',
        server: 'Search',
        tool: 'search',
        ok: true,
        input: const {'q': 'x'},
        output: long,
      ),
    );
    expect(find.text('JSON'), findsOneWidget);
    expect(find.byType(MessageActions), findsNothing);
  });

  // CHAT-54 line 3 A (owner, 2026-11-25): whether an output is JSON is
  // decided on the whole of it, before the cut, so a long Markdown answer
  // that opens with "[" stays Markdown once it is cut.
  final list = [
    for (var n = 1; n <= 60; n++)
      '[$n] **Result $n**: [Page $n](https://example.com/page/$n) '
          'says a little about it.',
  ].join('\n\n');

  testWidgets('a cut Markdown answer that starts with "[" shows as Markdown '
      'with Copy under it, not in the JSON block', (tester) async {
    expect(list.length, greaterThan(ToolStep.maxOutputChars));
    final step = ToolStep.of(
      serverId: 's',
      server: 'Search',
      tool: 'search',
      ok: true,
      input: const {'q': 'x'},
      output: list,
    );
    expect(step.outputCut, isTrue);
    await show(tester, step);
    expect(find.text('JSON'), findsNothing);
    expect(
      find.textContaining('[1] Result 1: Page 1', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('**Result', findRichText: true), findsNothing);
    expect(find.byType(MessageActions), findsOneWidget);
    expect(
      find.text('Shortened to the first 4000 characters.'),
      findsOneWidget,
    );
  });

  testWidgets('what the whole output was decides, not how its cut start '
      'reads: a long text inside a bracket, with text after it, is Markdown', (
    tester,
  ) async {
    final step = ToolStep.of(
      serverId: 's',
      server: 'Search',
      tool: 'search',
      ok: true,
      output: '["${'word ' * 1000}"] and a note after it',
    );
    expect(ToolStep.couldStartJson(step.output), isTrue);
    await show(tester, step);
    expect(find.text('JSON'), findsNothing);
    expect(find.byType(MessageActions), findsOneWidget);
  });

  // A step saved before the flag was kept: the cut text decides, JSON only
  // where it could be the start of JSON.
  for (final (name, saved, json) in [
    ('a cut Markdown list', list.substring(0, ToolStep.maxOutputChars), false),
    (
      'a cut JSON',
      '{"items":[${List.filled(800, '"entry"').join(',')}]}'.substring(
        0,
        ToolStep.maxOutputChars,
      ),
      true,
    ),
  ]) {
    testWidgets('a step saved without the flag: $name shows '
        '${json ? 'in the JSON block' : 'as Markdown'}', (tester) async {
      final step = ToolStep.fromJson({
        's': 's',
        'sn': 'Search',
        'tn': 'search',
        'ok': true,
        'out': saved,
        'cut': true,
      })!;
      expect(step.outputJson, isNull);
      await show(tester, step);
      expect(find.text('JSON'), json ? findsOneWidget : findsNothing);
      expect(find.byType(MessageActions), json ? findsNothing : findsOneWidget);
    });
  }

  group('ToolStep decides JSON before the cut', () {
    ToolStep of(String output) => ToolStep.of(
      serverId: 's',
      server: 'Search',
      tool: 'search',
      ok: true,
      output: output,
    );

    test('a cut output keeps whether the whole was JSON, and saves it', () {
      final json = of(
        '  {"items":[${List.filled(800, '"entry"').join(',')}]}\n',
      );
      expect(json.outputCut, isTrue);
      expect(json.outputJson, isTrue);
      final markdown = of(list);
      expect(markdown.outputJson, isFalse);
      // An output that only starts like JSON, with text after it.
      final trailing = of('[1, 2, 3] and ${'more ' * 900}');
      expect(trailing.outputCut, isTrue);
      expect(trailing.outputJson, isFalse);
      for (final step in [json, markdown]) {
        final back = ToolStep.fromJson(step.toJson())!;
        expect(back.outputJson, step.outputJson);
        expect(back.outputCut, isTrue);
      }
    });

    test('an output that was not cut keeps no flag (the sheet parses it)', () {
      final step = of('{"a":1}');
      expect(step.outputCut, isFalse);
      expect(step.outputJson, isNull);
      expect(step.toJson().containsKey('js'), isFalse);
    });

    test('a cut text could be the start of JSON only when nothing in it '
        "breaks JSON's grammar", () {
      for (final yes in [
        '{"items":["entry",',
        '[1, 2, {"a": tr',
        '{"a": "an \\u00e9 escape and \\"quotes\\" ',
        '[ -1.5e',
        '{',
        '  [null, false, true, 0',
      ]) {
        expect(ToolStep.couldStartJson(yes), isTrue, reason: yes);
      }
      for (final no in [
        '[1] First result',
        '[Title](https://example.com)',
        '{{site_name}} is',
        '[1, 2] and more',
        '{"a" 1',
        '[01',
        '["\\x"',
        '[tru e',
        'plain text',
        '',
      ]) {
        expect(ToolStep.couldStartJson(no), isFalse, reason: no);
      }
    });
  });

  for (final (step, words, warning) in [
    (
      const ToolStep(
        serverId: 'fs',
        server: 'Files',
        tool: 'read_file',
        ok: false,
        input: {'path': '/home/me/notes.md'},
        failure: 'timeout',
      ),
      "Files couldn't run read_file.\nThe server didn't answer in time.",
      true,
    ),
    (
      const ToolStep(
        serverId: 'gh',
        server: 'GitHub',
        tool: 'create_issue',
        ok: false,
        declined: true,
      ),
      "You declined this call, so it didn't run.",
      false,
    ),
  ]) {
    testWidgets('${step.tool}: its Output is a notice', (tester) async {
      await show(tester, step);
      final notice = tester.widget<BackupNotice>(find.byType(BackupNotice));
      expect(notice.text, words);
      expect(notice.warning, warning);
    });
  }
}
