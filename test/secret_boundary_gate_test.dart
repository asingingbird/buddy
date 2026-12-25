import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final gateSource = File('tool/check_secret_boundary.dart').absolute.path;
  final packages = File('.dart_tool/package_config.json').absolute.path;

  // `dart run` compiles the gate and the analyzer from source on every start
  // (about 17 s, so a loaded machine ran cases past their 30 s). Compile it
  // once, ahead of time; each case then runs the executable in under a second.
  // setUpAll runs under package:test's 12-minute budget for synthetic tests,
  // not a case's 30 s.
  late final String gate;
  setUpAll(() async {
    final out = await Directory.systemTemp.createTemp('buddy-secret-gate-exe-');
    addTearDown(() => out.delete(recursive: true));
    gate =
        '${out.path}/check_secret_boundary${Platform.isWindows ? '.exe' : ''}';
    final result = await Process.run('dart', [
      'compile',
      'exe',
      '--packages=$packages',
      '--output=$gate',
      gateSource,
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });

  Future<ProcessResult> runGate(String workingDirectory) =>
      Process.run(gate, const [], workingDirectory: workingDirectory);

  test('repository satisfies the secret boundary (REG-99)', () async {
    final result = await runGate(Directory.current.path);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  });

  for (final path in ['ui/widgets/error_presenter.dart']) {
    test('gate accepts reviewed Dio type imports in $path', () async {
      final root = await Directory.systemTemp.createTemp('buddy-secret-gate-');
      addTearDown(() => root.delete(recursive: true));
      final source = File('${root.path}/lib/$path');
      await source.parent.create(recursive: true);
      await source.writeAsString("import 'package:dio/dio.dart';\n");

      final result = await runGate(root.path);

      expect(result.exitCode, 0, reason: '${result.stderr}');
    });
  }

  for (final path in [
    'features/providers/providers_controller.dart',
    'features/providers/providers_screen.dart',
  ]) {
    test('REG158 stale provider exemption rejects Dio in $path', () async {
      final root = await Directory.systemTemp.createTemp('buddy-secret-gate-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/lib/$path');
      await file.parent.create(recursive: true);
      await file.writeAsString(
        "import 'package:dio/dio.dart'; void main() { Dio(); }",
      );
      final result = await runGate(root.path);
      expect(result.exitCode, 1, reason: '${result.stderr}');
      expect(result.stderr, contains('package:dio/dio.dart'));
    });
  }

  test('REG158 an obsolete reviewed import exemption fails the gate', () async {
    final root = await Directory.systemTemp.createTemp('buddy-secret-gate-');
    addTearDown(() => root.delete(recursive: true));
    final file = File('${root.path}/lib/ui/widgets/error_presenter.dart');
    await file.parent.create(recursive: true);
    await file.writeAsString('void main() {}');
    final result = await runGate(root.path);
    expect(result.exitCode, 1);
    expect(result.stderr, contains('stale Dio type-import exemption'));
  });

  for (final source in [
    "import 'package:flutter_secure_storage/flutter_secure_storage.dart';",
    "import 'package:http/http.dart';",
    "import 'dart:io'; void main() { HttpClient(); }",
    "export 'safe.dart' if (dart.library.io) 'package:dio/dio.dart';",
    "import '../../data/secure/keyring_secure_key_store.dart'; "
        "void main() { KeyringSecureKeyStore().read('p1.key'); }",
    "export 'safe.dart' if (dart.library.io) '../../data/secure/file_secure_key_store.dart';",
    "import 'package:buddy/data/secure/in_memory_secure_key_store.dart';",
    "import 'dart:io' as io; void main() { io.SecureSocket.connect('localhost', 1); }",
    "import 'dart:io'; void main() { Socket.connect('localhost', 1); }",
    "import 'dart:io'; void main() { RawSocket.connect('localhost', 1); }",
    "import 'dart:io'; void main() { HttpServer.bind('localhost', 1); }",
    "import 'package:material_ui/material_ui.dart' as m; void main() { m.Image.network('https://example.com'); }",
    "import 'package:material_ui/material_ui.dart'; void main() { const NetworkImage('https://example.com'); }",
    "import 'dart:io'; final make = HttpClient.new;",
    "import 'dart:io'; final connect = Socket.connect;",
    "import 'dart:io'; final connect = WebSocket.connect;",
    "import 'dart:io'; final connect = SecureSocket.connect;",
    "import 'dart:io' as io; final connect = io.RawSocket.connect;",
    'final make = Dio.new;',
    "import 'package:material_ui/material_ui.dart'; final image = Image.network;",
  ]) {
    test('gate rejects unapproved transport or secrets: $source', () async {
      final root = await Directory.systemTemp.createTemp('buddy-secret-gate-');
      addTearDown(() => root.delete(recursive: true));
      final file = File('${root.path}/lib/ui/widgets/error_presenter.dart');
      await file.parent.create(recursive: true);
      // Keep the reviewed import so only [source] can fail the gate.
      await file.writeAsString("import 'package:dio/dio.dart';\n$source");

      final result = await runGate(root.path);

      expect(result.exitCode, 1, reason: '${result.stderr}');
    });
  }

  for (final path in [
    'features/example.dart',
    'ui/widgets/markdown_remote_content.dart',
    'services/example.dart',
  ]) {
    test(
      'gate preserves interface and approved remote-image boundary in $path',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'buddy-secret-gate-',
        );
        addTearDown(() => root.delete(recursive: true));
        final file = File('${root.path}/lib/$path');
        await file.parent.create(recursive: true);
        await file.writeAsString(
          "import 'package:buddy/data/secure/secure_key_store.dart';\n"
          "import 'package:buddy/data/secure/mask_secret.dart';\n"
          '// Socket.connect and Image.network in prose do not send data.\n'
          "const explanation = 'NetworkImage';\n"
          '${path.startsWith('features/') ? '' : "void draw() { Image.network('https://example.com'); }"}',
        );
        final result = await runGate(root.path);
        expect(result.exitCode, 0, reason: '${result.stderr}');
      },
    );
  }
}
