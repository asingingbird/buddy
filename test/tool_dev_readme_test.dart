import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// tool/dev/README.md says what the device-check aids need and do
// (twenty-fourth review, 2026-11-30).

String _read(String path) => File(path).readAsStringSync();

/// [text] with line breaks folded, so a sentence is found however it wraps.
String _fold(String text) => text.replaceAll(RegExp(r'\s+'), ' ');

/// [text] from [start] up to (not including) [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, greaterThanOrEqualTo(0), reason: 'no "$start"');
  final to = text.indexOf(end, from + start.length);
  expect(to, greaterThan(from), reason: 'no "$end" after "$start"');
  return text.substring(from, to);
}

void main() {
  final readme = _read('tool/dev/README.md');

  test('DOC-AB35 the debug-only log lines and start delay need a debug '
      'build, not a profile one', () {
    // AppLog logs only in debug; the delay is compiled only with _DEBUG,
    // which Flutter's Windows CMake defines for the Debug config alone.
    expect(
      _read('lib/core/log.dart'),
      contains('_loggingActive => kDebugMode && !debugSimulateRelease'),
    );
    expect(
      _read('windows/CMakeLists.txt'),
      contains(r'"$<$<CONFIG:Debug>:_DEBUG>"'),
    );
    expect(
      _read('windows/runner/debug_start_delay.h'),
      contains('#ifdef _DEBUG'),
    );
    final section = _fold(
      _between(
        readme,
        '## Debug-only log lines and the Windows start delay',
        '### Windows: BUDDY_START_DELAY_MS',
      ),
    );
    expect(section, isNot(contains('debug/profile install')));
    expect(section, isNot(contains('a no-op in release;')));
    expect(
      section,
      contains(
        'Both need a debug build: one you build and run yourself with '
        '`flutter run` (not `--profile` or `--release`) or '
        '`flutter build … --debug`. A profile build has neither',
      ),
    );
    expect(section, contains('a no-op in profile and release'));
    // Check for updates' own address still takes a profile build too.
    expect(
      _fold(readme),
      contains('A debug or profile build reads the release file'),
    );
  });

  test('DOC-AB38 the fake server notes follow LAN-HTTP C: no key, and a '
      'real iPhone reaches the server at the computer\'s LAN address', () {
    // A key-less OpenAI-compatible provider is addable, and plain HTTP goes
    // to a local-network host only while no key goes with the request.
    expect(
      _read('lib/features/providers/providers_controller.dart'),
      contains('kind == ProviderKind.openAiCompatible &&'),
    );
    expect(
      _read('lib/core/remote_endpoint.dart'),
      contains('(withKey || !isLocalNetworkHost(uri.host))'),
    );
    final notes = _fold(
      _between(
        readme,
        '`fake_llm_server.py` is a stand-in',
        '```sh\npython3 -m',
      ),
    );
    expect(notes, isNot(contains('Add stays greyed')));
    expect(notes, isNot(contains('placeholder key')));
    expect(notes, isNot(contains("it can't use the server")));
    expect(notes, isNot(contains('plain HTTP only to localhost')));
    expect(
      notes,
      contains(
        'enter the base URL `http://localhost:8790/v1` and leave **API key** '
        'empty',
      ),
    );
    expect(
      notes,
      contains(
        '**A real iPhone or iPad** on the same network: start the server '
        'with `--host 0.0.0.0` and enter the computer\'s address on your '
        'local network instead, such as `http://192.168.1.5:8790/v1`, with '
        '**API key** empty',
      ),
    );
    expect(notes, contains('Allow Buddy\'s Local Network access'));
    expect(notes, contains('The server listens on 127.0.0.1 unless `--host`'));

    final script = _read('tool/dev/fake_llm_server.py');
    expect(script, contains("p.add_argument('--host', default='127.0.0.1',"));
    expect(
      script,
      contains('return ThreadingHTTPServer((args.host, args.port), Handler)'),
    );
    final docstring = _fold(script.substring(0, script.indexOf('"""\nimport')));
    expect(docstring, isNot(contains('allows plain HTTP only to localhost')));
    expect(docstring, contains('start the server with --host 0.0.0.0'));
  });
}
