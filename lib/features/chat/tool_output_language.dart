import 'dart:convert';

/// The language a tool's text output is written in when the output is code,
/// or null when it is prose, a list, a table or any other Markdown (the
/// owner, 2026-11-26, CHAT-54.3: every tool output is Markdown, and only
/// code is drawn as a code block, as in a Chat reply).
///
/// Conservative on purpose: a wrong "code" turns an answer into a grey box,
/// a missed one only draws code as text, so each kind needs structure that
/// prose, lists and tables don't have:
///
/// - already fenced (a line opening with three backticks or tildes): null,
///   the output is Markdown that holds its own code blocks;
/// - **json**: the whole text parses as a JSON object or array (a bare
///   number, `true` or a quoted string is no JSON here, as before). A
///   [json] of false skips this, for a text already cut short;
/// - **python** / **bash**: a `#!` first line naming the interpreter;
/// - **xml** / **html**: opens with `<?xml`, `<!doctype html` or `<html`;
/// - **bash**: every line opens with a `$ ` prompt;
/// - **python**: opens with `def`, `class`, `import`, `from … import` or a
///   decorator, has at least two lines, and at least 70 % of its lines look
///   like Python (a keyword statement ending in a colon, an assignment, a
///   call, `return`, a comment, an indented line);
/// - **yaml**: every line is a `key: value` line (a plain key, no spaces),
///   a `- item`, a comment after a leading `---`, or indented under one, and
///   the text opens with `---` or `key:`, and has at least three top-level
///   keys, or two with something nested under one; a line of prose, a
///   Markdown heading or a table row anywhere rules it out.
String? toolOutputCodeLanguage(String output, {bool json = true}) {
  final text = output.trim();
  if (text.isEmpty) return null;
  final lines = const LineSplitter().convert(text);
  if (lines.any((l) {
    final t = l.trimLeft();
    return t.startsWith('```') || t.startsWith('~~~');
  })) {
    return null;
  }
  if (json && (text.startsWith('{') || text.startsWith('['))) {
    try {
      jsonDecode(text);
      return 'json';
    } on FormatException {
      // Not JSON; the other kinds can't start with a bracket either.
      return null;
    }
  }
  final first = lines.first.trim();
  if (first.startsWith('#!')) {
    if (first.contains('python')) return 'python';
    if (RegExp(r'\b(ba|z|da|k)?sh\b').hasMatch(first)) return 'bash';
    return null;
  }
  final lower = text.toLowerCase();
  if (lower.startsWith('<?xml')) return 'xml';
  if (lower.startsWith('<!doctype html') || lower.startsWith('<html')) {
    return 'html';
  }
  final body = lines.where((l) => l.trim().isNotEmpty).toList();
  if (body.every((l) => l.startsWith(r'$ '))) return 'bash';
  if (_isPython(body)) return 'python';
  if (_isYaml(body)) return 'yaml';
  return null;
}

final _pythonStart = RegExp(
  r'^(def |class |async def |import [\w.]+|from [\w.]+ import \S|@\w)',
);
final _pythonLine = RegExp(
  r'^\s*(?:'
  r'(?:if|elif|else|for|while|with|try|except|finally|def|class|async def)\b.*:\s*'
  r'|(?:import [\w.]+.*|from [\w.]+ import .+)'
  r'|[A-Za-z_][\w.\[\]]*\s*(?:[-+*/]?=)\s*\S.*'
  r'|[A-Za-z_][\w.]*\(.*\)\s*'
  r'|(?:return|raise|pass|yield|assert|break|continue)\b.*'
  r'|#.*|@\w.*|\)|\]|\}'
  r')$',
);

bool _isPython(List<String> body) {
  if (body.length < 2 || !_pythonStart.hasMatch(body.first)) return false;
  final looks = body
      .where((l) => l.startsWith('  ') || _pythonLine.hasMatch(l))
      .length;
  return looks >= body.length * 0.7;
}

final _yamlKey = RegExp(r'''^[\w.\-/]+:(?:\s+\S.*|\s*)$''');
final _yamlItem = RegExp(r'^-(?:\s+\S.*|\s*)$');

bool _isYaml(List<String> body) {
  final marker = body.first.trim() == '---';
  final rows = marker ? body.skip(1).toList() : body;
  if (rows.isEmpty || !(marker || _yamlKey.hasMatch(rows.first))) {
    return false;
  }
  var keys = 0;
  var nested = false;
  for (final line in rows) {
    final indented = line.startsWith(' ');
    final t = line.trim();
    if (indented) {
      if (_yamlKey.hasMatch(t) || _yamlItem.hasMatch(t) || t.startsWith('#')) {
        nested = true;
        continue;
      }
      // A wrapped value or a block scalar's text: only after a key.
      if (keys == 0) return false;
      nested = true;
    } else if (_yamlKey.hasMatch(line)) {
      keys++;
    } else if (_yamlItem.hasMatch(line)) {
      if (keys == 0) return false;
    } else if (marker && t.startsWith('#')) {
      // A comment, only in a document opened with ---.
    } else {
      return false;
    }
  }
  return marker || keys >= 3 || (keys >= 2 && nested);
}
