import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The model mirror's design doc and comments say what the tool does
// (DOC-AB30, 2026-11-30).

/// [path] with line ends as git stores them: a Windows checkout
/// (`core.autocrlf`) has CRLF, and the expectations below are written with LF.
String _read(String path) =>
    File(path).readAsStringSync().replaceAll('\r\n', '\n');

/// [text] with line breaks and comment markers folded, so a sentence is found
/// however it wraps.
String _fold(String text) =>
    text.replaceAll(RegExp(r'\s*\n\s*(//+\s*)?'), ' ').replaceAll('  ', ' ');

/// The body of [name] in [source], up to the next top-level declaration.
String _function(String source, String name) {
  final from = source.indexOf(name);
  expect(from, greaterThanOrEqualTo(0), reason: 'no $name');
  final to = source.indexOf('\n}\n', from);
  return source.substring(from, to);
}

void main() {
  test('DOC-AB30 the design doc says upload checks nothing remote and names '
      'verify-remote as the next step', () {
    // upload writes the receipt once the CLI returns; verify-remote is its
    // own command, and it lists the master branch.
    final tool = _read('tool/model_mirror.dart');
    final upload = _function(tool, 'Future<int> _upload(');
    expect(upload, contains('receipt.write('));
    expect(upload, isNot(contains('verifyRemote(')));
    expect(tool, contains("'verify-remote' => await _verifyRemote(flags)"));
    expect(
      _read('tool/model_mirror/src/remote_verify.dart'),
      contains('?Revision=master&Root='),
    );

    final doc = _fold(_read('docs/MODEL_MIRROR_DESIGN.md'));
    expect(doc, isNot(contains('verifies remote file listings and sizes')));
    expect(
      doc,
      contains(
        'It checks nothing on the sites itself: once the CLI\'s uploads '
        'return, it writes the upload receipt. Run `verify-remote` next',
      ),
    );
    expect(doc, contains('It lists the `master` branch'));
  });

  test('DOC-AB30 prepare\'s comment says a shorter staged file is resumed '
      'whatever its bytes', () {
    final prepare = _read('tool/model_mirror/src/prepare.dart');
    // Only the length decides.
    expect(
      prepare,
      contains(
        'Future<bool> _isResumablePrefix(File dest, MirrorSourceFile file) '
        'async =>\n    dest.lengthSync() < file.expectedBytes;',
      ),
    );
    final comments = _fold(prepare);
    expect(comments, isNot(contains('discarded rather than resumed')));
    expect(
      comments,
      contains(
        'A shorter one is taken as an interrupted download and resumed with '
        'a range request, whatever its bytes are; only the file\'s '
        'knownSha256 catches a resume onto bytes that were never its start',
      ),
    );
  });
}
