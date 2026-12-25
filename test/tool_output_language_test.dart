import 'package:buddy/features/chat/tool_output_language.dart';
import 'package:flutter_test/flutter_test.dart';

/// CHAT-54.3 (owner, 2026-11-26): every tool output is Markdown; only code is
/// a code block. The detector is conservative: prose, lists and tables stay
/// Markdown.
void main() {
  const code = <String, String>{
    'json': '{"a": 1, "b": [1, 2]}',
    'python':
        'import os\n\ndef main():\n    path = os.getcwd()\n    return path\n',
    'bash': '#!/bin/bash\necho hi\n',
    'yaml': 'name: demo\nversion: 1\nitems:\n  - a\n  - b\n',
    'xml': '<?xml version="1.0"?>\n<a><b/></a>',
    'html': '<!DOCTYPE html>\n<html><body>x</body></html>',
  };
  code.forEach((language, text) {
    test('$language is detected', () {
      expect(toolOutputCodeLanguage(text), language);
    });
  });

  test('a dollar prompt on every line is bash; one prose line breaks it', () {
    expect(toolOutputCodeLanguage('\$ ls -la\n\$ cd ..'), 'bash');
    expect(toolOutputCodeLanguage('\$ ls -la\nit lists files'), isNull);
  });

  test('a python shebang is python', () {
    expect(
      toolOutputCodeLanguage('#!/usr/bin/env python3\nprint(1)'),
      'python',
    );
  });

  test('yaml: a document marker, three keys, or two with a nested one', () {
    expect(toolOutputCodeLanguage('---\ntitle: a'), 'yaml');
    expect(toolOutputCodeLanguage('a: 1\nb: 2\nc: 3'), 'yaml');
    expect(toolOutputCodeLanguage('a:\n  x: 1\nb: 2'), 'yaml');
    expect(toolOutputCodeLanguage('a: 1\nb: 2'), isNull);
  });

  for (final text in [
    'Found 3 issues',
    'Found **3** issues\n\nSee [docs](https://x.dev).',
    '# Title\n\nSome text: here\nOwner: me\nStatus: open',
    '- one\n- two\n- three',
    '1. one\n2. two',
    '| a | b |\n|---|---|\n| 1 | 2 |',
    '[1] **First** result\n\n[2] Second result',
    '{{site_name}} is a **template** placeholder.',
    '[Riverpod docs](https://riverpod.dev) say: **use ref.watch**.',
    'import the file and then run it\nthen wait',
    'name: Ada\nnote: she wrote this up and then\nthe rest is prose',
    '42',
    'true',
    '"quoted"',
    'def\nfoo',
    'Status: open\n- a',
    'a: 1\n\n## heading\nb: 2\nc: 3',
    '```json\n{"a": 1}\n```',
    'Result:\n```python\nprint(1)\n```',
    'a: 1\nb: 2\nc: 3\n```\nx\n```',
    'import os\nx = 1\n~~~\ny\n~~~',
    '<?xml version="1.0"?>\nNote:\n```\nx\n```',
    '#!/bin/bash\n~~~\nx\n~~~',
    '',
    '   \n',
  ]) {
    test('stays Markdown: ${text.split('\n').first}', () {
      expect(toolOutputCodeLanguage(text), isNull);
    });
  }

  test('a cut text is not tested as JSON when told so', () {
    expect(toolOutputCodeLanguage('{"a": 1}', json: false), isNull);
  });
}
