import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Markdown soft breaks become spaces, and browsers keep them when either side
// is not Chinese. Keep Chinese prose together, while preserving Markdown's
// block boundaries and spaces between Chinese and ASCII words. Full-width
// punctuation carries its own spacing, so no break or space may follow it and
// none may come before an opening full-width bracket (DOC-K24). Returns the
// 0-based lines that continue such a break or contain such a space.
List<int> chineseSpacingFaults(String markdown) {
  final lines = markdown.split('\n');
  final edge = RegExp(
    r'''[\u3400-\u9fff\uf900-\ufaff\u2000-\u206f\u3000-\u303f\uff00-\uffef!"#%&'()*,\-./:;?@\[\]_{\}\\]''',
  );
  const closing = '。，、；：！？）」』》】〉';
  const opening = '（「『《【〈';
  final spaced = RegExp('[$closing][ \\t\\u3000]|[ \\t\\u3000][$opening]');
  final codeSpan = RegExp(r'(`+).+?\1');
  final attributes = RegExp(r'\s*\{\s*[#.][^{}]*\}$');
  final marker = RegExp(r'^\s*(?:#{1,6}\s+|[-+*]\s+|\d+[.)]\s+|>\s*)*');
  final boundary = RegExp(
    r'^\s*(?:#{1,6}\s|[-+*]\s|\d+[.)]\s|\||!!!|\?\?\?|<|---\s*$)',
  );
  final fenceStart = RegExp(r'^\s*(`{3,}|~{3,})');
  final faults = <int>{};
  String? fence;
  var frontMatter = lines.isNotEmpty && lines.first.trim() == '---';
  var previous = '';
  var indentedProse = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final trimmed = line.trim();
    if (frontMatter) {
      if (i > 0 && trimmed == '---') frontMatter = false;
      previous = '';
      continue;
    }
    final fenceMarker = fenceStart.firstMatch(line)?[1];
    if (fenceMarker != null) {
      if (fence == null) {
        fence = fenceMarker;
      } else if (fenceMarker.startsWith(fence[0]) &&
          fenceMarker.length >= fence.length &&
          trimmed == fenceMarker) {
        fence = null;
      }
      previous = '';
      continue;
    }
    if (fence != null) continue;
    if (trimmed.isNotEmpty && !line.startsWith(' ')) {
      indentedProse = RegExp(
        r'^(?:[-+*]\s|\d+[.)]\s|!!!|\?\?\?)',
      ).hasMatch(line);
    }
    if ((line.startsWith('    ') || line.startsWith('\t')) && !indentedProse) {
      previous = '';
      continue;
    }
    // Table cells are padded with spaces, so check each cell's own text;
    // a heading's `{ #anchor }` is not shown.
    final prose = trimmed
        .replaceAll(codeSpan, 'x')
        .replaceFirst(attributes, '');
    final cells = prose.startsWith('|') ? prose.split('|') : [prose];
    if (cells.any(
      (cell) => spaced.hasMatch(cell.trim().replaceFirst(marker, '')),
    )) {
      faults.add(i);
    }
    if (trimmed.isEmpty || boundary.hasMatch(line)) {
      // A list item's first line can still continue onto the following line.
      previous = RegExp(r'^\s*(?:[-+*]\s|\d+[.)]\s)').hasMatch(line)
          ? trimmed
          : '';
      continue;
    }
    if (previous.isNotEmpty) {
      final last = previous.substring(previous.length - 1);
      if (edge.hasMatch(last) && edge.hasMatch(trimmed[0]) ||
          closing.contains(last) ||
          opening.contains(trimmed[0])) {
        faults.add(i);
      }
    }
    previous = trimmed;
  }
  return faults.toList();
}

// The site renders with Python-Markdown, whose tab length is 4: after a blank
// line, a list item's next paragraph needs 4 spaces of indent, or the list
// ends and the paragraph falls out as body text after it (DOC-W13). Returns
// the 0-based lines indented 1-3 spaces after a blank line inside a list.
List<int> listContinuationFaults(String markdown) {
  final item = RegExp(r'^(?:[-+*]|\d+[.)])\s');
  final fenceStart = RegExp(r'^\s*(`{3,}|~{3,})');
  final faults = <int>[];
  final lines = markdown.split('\n');
  String? fence;
  var inList = false;
  var afterBlank = false;
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final fenceMarker = fenceStart.firstMatch(line)?[1];
    if (fenceMarker != null) {
      fence = fence == null ? fenceMarker : null;
      afterBlank = false;
      continue;
    }
    if (fence != null) continue;
    if (line.trim().isEmpty) {
      afterBlank = true;
      continue;
    }
    final indent = line.length - line.trimLeft().length;
    if (indent == 0) {
      inList = item.hasMatch(line);
    } else if (inList && afterBlank && indent < 4) {
      faults.add(i);
    }
    afterBlank = false;
  }
  return faults;
}

void main() {
  test('DOC-J20 guard distinguishes soft breaks from Markdown blocks', () {
    expect(chineseSpacingFaults('中文、\n文字。'), [1]);
    expect(chineseSpacingFaults('- 中文。\n  文字。'), [1]);
    expect(chineseSpacingFaults('中文。\n**文字**。'), [1]);
    expect(chineseSpacingFaults('- 中文。\n    文字。'), [1]);
    expect(chineseSpacingFaults('    中文\n    文字'), isEmpty);
    expect(
      chineseSpacingFaults(
        '---\ntitle: 中文\n---\n# 中文\n文字\n\n'
        '- 中文。\n- 文字。\n\n中文\nASCII\n\n'
        '| 中文 |\n| 文字 |\n\n```text\n中文\n文字\n```\n\n'
        '~~~\n中文\n文字\n~~~\n\n!!! note "说明"\n    文字。',
      ),
      isEmpty,
    );
  });

  test('DOC-K24 guard flags spaces after full-width punctuation', () {
    expect(chineseSpacingFaults('中文。\nASCII 文字。'), [1]);
    expect(chineseSpacingFaults('中文，\n`code` 文字。'), [1]);
    expect(chineseSpacingFaults('`a.desktop`\n（中文）'), [1]);
    expect(chineseSpacingFaults('中文。 ASCII 文字。'), [0]);
    expect(chineseSpacingFaults('- 中文， ASCII'), [0]);
    expect(chineseSpacingFaults('ASCII （中文）'), [0]);
    expect(chineseSpacingFaults('| 中文 | 文字。 ASCII |'), [0]);
    expect(
      chineseSpacingFaults(
        '中文 ASCII 文字。\n\n- 「中文」\n\n| 中文。 | 「文字」 |\n\n'
        '## 中文（文字） { #anchor }\n\n'
        '`中文。 ASCII`\n\n```text\n中文。 ASCII\n```',
      ),
      isEmpty,
    );
  });

  test('DOC-W13 guard flags a list paragraph indented under 4 spaces', () {
    expect(listContinuationFaults('- 中文。\n\n  文字。'), [2]);
    expect(listContinuationFaults('1. 中文。\n\n   文字。'), [2]);
    expect(listContinuationFaults('- 中文。\n\n    文字。'), isEmpty);
    expect(listContinuationFaults('- 中文。\n  文字。'), isEmpty);
    expect(listContinuationFaults('- 中文。\n\n文字。\n\n  文字。'), isEmpty);
    expect(listContinuationFaults('- 中文。\n\n```text\n  文字\n```'), isEmpty);
  });

  test('DOC-W13 guides keep list paragraphs inside their items', () {
    final found = <String>[];
    for (final language in ['zh', 'en']) {
      for (final file in Directory(
        'website/content/$language',
      ).listSync(recursive: true).whereType<File>()) {
        if (!file.path.endsWith('.md')) continue;
        for (final line in listContinuationFaults(file.readAsStringSync())) {
          found.add('${file.path}:${line + 1}');
        }
      }
    }
    expect(found, isEmpty, reason: found.join('\n'));
  });

  test('DOC-J20 and DOC-K24 Chinese guides keep full-width text unspaced', () {
    final found = <String>[];
    for (final file in Directory(
      'website/content/zh',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.md')) continue;
      for (final line in chineseSpacingFaults(file.readAsStringSync())) {
        found.add('${file.path}:${line + 1}');
      }
    }
    expect(found, isEmpty, reason: found.join('\n'));
  });
}
