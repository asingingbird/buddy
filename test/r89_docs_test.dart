import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/private_notes.dart';

// The twentieth review's docs lines (2026-11-24): the policy, the guides,
// the design notes and the debug tools say what the app does now.

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

void main() {
  test('DOC-X01 the policy dates its newest change of text', () {
    // e19aed70 (2026-11-24) added the 30-day hold of unused pictures; the
    // date moves with each change of the text (DOC-J17, DOC-R30).
    final updated = RegExp(
      r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
      multiLine: true,
    ).firstMatch(File('PRIVACY.md').readAsStringSync());
    expect(updated, isNotNull);
    expect(
      DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 24)),
      isFalse,
    );
    expect(
      _prose('PRIVACY.md'),
      contains('Buddy moves them to `attachments/.unused/`'),
    );
  });

  test('DOC-X05 the debug tools table has a true row for every tool', () {
    // The README's own rule: "Add a row to the table above".
    final readme = File('debug_tools/README.md').readAsLinesSync();
    final rows = readme.where((l) => l.startsWith('| `bin/')).toList();
    for (final area in Directory(
      'debug_tools',
    ).listSync().whereType<Directory>()) {
      final bin = Directory('${area.path}/bin');
      if (!bin.existsSync()) continue;
      for (final tool in bin.listSync().whereType<File>()) {
        final name = tool.uri.pathSegments.last;
        // A leading underscore marks a shared helper, not a tool.
        if (!name.endsWith('.dart') || name.startsWith('_')) continue;
        expect(
          rows.where((r) => r.startsWith('| `bin/$name` |')),
          hasLength(1),
          reason: name,
        );
      }
    }
    // ocr_boxes draws recognizeDocument's lines since bbf7b5cd.
    final boxes = rows.singleWhere(
      (r) => r.startsWith('| `bin/ocr_boxes.dart` |'),
    );
    expect(boxes, contains('line boxes'));
    expect(boxes, isNot(contains('paragraph')));
  });

  test('DOC-X06 the architecture notes keep Incognito pictures as files', () {
    final notes = _prose('docs/ARCHITECTURE.md');
    // They are saved in attachments/ and released when the chat ends
    // (chat_controller.dart, _incognitoAttachments), not kept in memory.
    expect(notes, isNot(contains('memory/temp only')));
    expect(
      notes,
      contains(
        'An Incognito chat\'s pictures and files are saved in `attachments/` '
        'as any other',
      ),
    );
    // The storage screen is the June proposal; nothing in lib builds it.
    expect(
      notes,
      contains('**Quota & cleanup UX** (June proposal, not built).'),
    );
  });

  test('DOC-X07 the design sizes x-height lines as sourceTextSize does', () {
    final design = _prose('docs/IMAGE_TRANSLATION_DESIGN.md');
    // ocrTextInkShape takes "menu" as 0.72 and "song" as 0.93.
    expect(design, isNot(contains('x-height letters alone 0.53')));
    expect(
      design,
      contains(
        'a line of x-height letters alone, such as "menu", is taken as '
        'reaching 0.72 too, and 0.93 with descenders, as "song"',
      ),
    );
  });

  test('DOC-X08 the Providers guide names every request that turns thinking '
      'off', () {
    // session_title.dart, translate_controller.dart and
    // ocr_screen_controller.dart send reasoningEnabled: false.
    final en = _prose('website/content/en/providers.md');
    final zh = _prose('website/content/zh/providers.md');
    expect(en, isNot(contains('only automatic titles turn thinking off')));
    expect(
      en,
      contains(
        'automatic titles, image translation and the OCR tool\'s vision '
        'reading turn thinking off',
      ),
    );
    expect(zh, isNot(contains('仅自动标题会关闭思考')));
    expect(zh, contains('自动标题、图片翻译和 OCR 工具的视觉识别会关闭思考'));
  });

  test('DOC-X09 no website page describes debug builds', () {
    // Owner, 2026-11-23: "debug builds does not expose to user, we don't
    // need to talk about the debug build features in the website".
    final debug = RegExp(r'debug[- ]build|调试版', caseSensitive: false);
    final pages = Directory('website/content')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.md'));
    expect(pages, isNotEmpty);
    for (final page in pages) {
      expect(_prose(page.path), isNot(contains(debug)), reason: page.path);
    }
  });

  test('DOC-X10 the guides and CHK-87 quote the small window\'s title', () {
    // cc545079 (owner's request, 2026-11-22) reworded windowTooSmallTitle.
    String title(String arb) =>
        (jsonDecode(File(arb).readAsStringSync())
                as Map<String, dynamic>)['windowTooSmallTitle']
            as String;
    final en = title('lib/l10n/app_en.arb');
    final zh = title('lib/l10n/app_zh.arb');
    expect(
      _prose('website/content/en/getting-started.md'),
      contains('**$en**'),
    );
    expect(
      _prose('website/content/zh/getting-started.md'),
      contains('**$zh**'),
    );
    const checks = 'docs/review/checks.md';
    if (hasPrivateNote(checks)) {
      expect(_prose(checks), contains('The view “$en” | “$zh” covers Buddy'));
    }
    for (final page in [
      'website/content/en/getting-started.md',
      'website/content/zh/getting-started.md',
      if (hasPrivateNote(checks)) checks,
    ]) {
      expect(_prose(page), isNot(contains('Make the window larger to use')));
      expect(_prose(page), isNot(contains('请把窗口调大以使用')));
    }
  });

  test('XC-71 line 4 the tool guides say Escape closes Search', () {
    // Escape closes Translate's, Scribe's and the OCR tool's Search as it
    // closes Chat's, clearing it as Search again does.
    for (final tool in ['translate', 'scribe', 'ocr']) {
      expect(
        _prose('website/content/en/tools/$tool.md'),
        contains(
          'Escape, or **Search** again, to close the field and clear the '
          'search',
        ),
        reason: tool,
      );
      expect(
        _prose('website/content/zh/tools/$tool.md'),
        contains('按 Esc 或再次点**搜索**会关闭搜索框并清空搜索'),
        reason: tool,
      );
    }
  });

  test('DOC-X11 Translate and Scribe guides name Search in the top bar', () {
    // d6c5193c (owner, 2026-11-22): the field shows only after the top
    // bar's Search (HistorySearchToggle); pressing it again closes the field
    // and clears the search; it is dimmed with nothing to search.
    for (final tool in ['translate', 'scribe']) {
      final en = _prose('website/content/en/tools/$tool.md');
      final zh = _prose('website/content/zh/tools/$tool.md');
      expect(
        en,
        contains('**Search** (the magnifier at the end of the top bar)'),
        reason: tool,
      );
      expect(
        en,
        contains(
          'press Escape, or **Search** again, to close the field and clear '
          'the search',
        ),
        reason: tool,
      );
      expect(en, contains('dimmed'), reason: tool);
      expect(zh, contains('顶部栏末端的**搜索**（放大镜）'), reason: tool);
      expect(zh, contains('再次点**搜索**会关闭搜索框并清空搜索'), reason: tool);
      expect(zh, contains('变暗'), reason: tool);
    }
    expect(
      _prose('website/content/en/tools/scribe.md'),
      isNot(contains('Use Search above the list')),
    );
    expect(
      _prose('website/content/zh/tools/scribe.md'),
      isNot(contains('列表上方的搜索框可筛选')),
    );
  });

  test('DOC-X12 the Translate guide and the design show a working picture '
      'as IMG-12 B and IMG-13 A built it', () {
    final en = _prose('website/content/en/tools/translate.md');
    final zh = _prose('website/content/zh/tools/translate.md');
    final design = _prose('DESIGN.md');
    // IMG-12 B: only a unit the model marks as a heading is bold.
    expect(en, isNot(contains('bold where the original is')));
    expect(en, contains('bold where the model marks it as a heading'));
    expect(zh, isNot(contains('原文为粗体时译文也用粗体')));
    expect(zh, contains('模型标为标题的文字用粗体'));
    // IMG-13 A: the working pane is scanned; Reduce motion dims it under
    // its stage label, with no spinner.
    expect(en, isNot(contains('translucent themed progress scrim')));
    expect(en, contains('a light sweeps down it while on-device OCR reads'));
    expect(en, contains('**Reading text**, then **Translating**'));
    expect(zh, isNot(contains('半透明的主题进度遮罩')));
    expect(zh, contains('一道光从右栏扫过'));
    expect(zh, contains('**正在识别文字**，随后显示**正在翻译**'));
    expect(
      design,
      isNot(contains('opaque surface disc and onSurface spinner')),
    );
    expect(
      design,
      contains('A working image is scanned (IMG-13 A, owner, 2026-11-22)'),
    );
  });

  test('DOC-X04 DESIGN.md describes the OCR tool as a list of cards', () {
    // 87cdafbb and 029d56c7 (owner, 2026-11-23 and 2026-11-24): Search in
    // the app bar, a bar on each card, the picture across the card.
    final design = _prose('DESIGN.md');
    for (final stale in [
      'Run again and Clear sit in its app bar',
      'gives the image 40 % of the window',
      'Extracted text heading',
      'Clear separately cancels and resets the image and result',
      '104 px for OCR with a picture at 320 px',
    ]) {
      expect(design, isNot(contains(stale)), reason: stale);
    }
    expect(
      design,
      contains(
        'once it has cards its app bar holds only Search '
        '(`HistorySearchToggle`)',
      ),
    );
    expect(
      design,
      contains('Detected text, Read, Copy all, Save, then Run again'),
    );
    expect(design, contains('between 120 and 640 px'));
  });

  test('DOC-X18 DESIGN.md names the labels and MCP pages as built', () {
    final design = _prose('DESIGN.md');
    Map<String, dynamic> arb(String lang) =>
        jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync())
            as Map<String, dynamic>;
    final en = arb('en'), zh = arb('zh');
    // WEB-1 A: "1 page read"; 828584ee: "Built into Buddy"; 6e5e4123:
    // "Add from library".
    for (final stale in [
      'Read 1 page',
      "In Buddy's gallery",
      'Add (gallery)',
      'Add from your servers',
      '从你的服务器添加',
      'Add server: the gallery',
      'leaving the gallery unsaved',
    ]) {
      expect(design, isNot(contains(stale)), reason: stale);
    }
    expect(design, contains('Web access · 1 page read · 1 page declined'));
    expect(design, contains('host · ${en['workshopMcpProposalGallery']}'));
    expect(
      design,
      contains('**${en['agentAddMcpServer']}** (${zh['agentAddMcpServer']})'),
    );
    expect(
      design,
      contains("Add opens a custom server's setup (`McpServerSetupScreen`)"),
    );
  });

  test('DOC-X17 translator notes describe the words their messages hold', () {
    final en =
        jsonDecode(File('lib/l10n/app_en.arb').readAsStringSync())
            as Map<String, dynamic>;
    final zh =
        jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync())
            as Map<String, dynamic>;
    final quoted = RegExp(r"(?<![A-Za-z])'([^']+)'(?![A-Za-z])");
    final explained = RegExp(r'\b([A-Z]{2,5}) (?:is the|means)\b');
    for (final MapEntry(:key, :value) in en.entries) {
      if (!key.startsWith('@') || key.startsWith('@@') || value is! Map) {
        continue;
      }
      final note = value['description'];
      final message = en[key.substring(1)];
      if (note is! String || message is! String) continue;
      // A term a note keeps "as written", or an abbreviation it explains,
      // is in the message it describes.
      for (final sentence in note.split(RegExp(r'(?<=\.)\s+'))) {
        if (!sentence.contains('as written')) continue;
        for (final term in quoted.allMatches(sentence)) {
          expect(message, contains(term[1]!), reason: '$key: ${term[1]}');
        }
      }
      for (final term in explained.allMatches(note)) {
        expect(message, contains(term[1]!), reason: '$key: ${term[1]}');
      }
    }
    // 64433cff's other rewrites: no licence in the notes, no routing, no
    // punctuation claim.
    String note(Map<String, dynamic> arb, String key) =>
        (arb['@$key'] as Map)['description'] as String;
    expect(note(en, 'speechModelSenseVoiceNotes'), isNot(contains('FunASR')));
    expect(note(zh, 'speechModelSenseVoiceNotes'), isNot(contains('FunASR')));
    expect(note(en, 'speechModelKokoroEnStrength2'), isNot(contains('routes')));
    expect(
      note(en, 'speechModelQwen3Asr17bStrength1'),
      isNot(contains('punctuates')),
    );
    // The button lost its ellipsis in e258ac5d and reads "Import from file"
    // since 2196f4d5.
    expect(note(en, 'fileDropImportHint'), isNot(contains('Import…')));
    expect(note(en, 'fileDropImportHint'), contains('${en['agentImport']}'));
  });
}
