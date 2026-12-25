import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:dart_onnx/dart_onnx.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() {
    if (Platform.isLinux) {
      final config = File('.dart_tool/package_config.json');
      final packages =
          (jsonDecode(config.readAsStringSync())
                  as Map<String, dynamic>)['packages']
              as List<dynamic>;
      final root =
          packages.cast<Map<String, dynamic>>().singleWhere(
                (entry) => entry['name'] == 'sherpa_onnx_linux',
              )['rootUri']
              as String;
      final package = config.absolute.uri.resolve('$root/').resolve('lib/');
      DynamicLibrary.open(
        package.resolve('../linux/x64/libonnxruntime.so').toFilePath(),
      );
    }
  });
  for (final locale in ['en', 'zh']) {
    test('$locale ARB has no duplicate keys', () {
      final source = File('lib/l10n/app_$locale.arb').readAsStringSync();
      final tokens = RegExp(
        r'"(?:[^"\\]|\\.)*"|[{}\[\]:,]',
      ).allMatches(source).map((match) => match[0]!).toList();
      var depth = 0;
      final keys = <Object?>[];
      for (var index = 0; index < tokens.length; index++) {
        final token = tokens[index];
        if (token == '{' || token == '[') depth++;
        if (token == '}' || token == ']') depth--;
        if (depth == 1 &&
            token.startsWith('"') &&
            index + 1 < tokens.length &&
            tokens[index + 1] == ':') {
          keys.add(jsonDecode(token));
        }
      }
      final seen = <Object?>{};
      final duplicates = keys.where((key) => !seen.add(key)).toList();
      expect(duplicates, isEmpty);
    });
  }

  for (final entry in {
    'task runner': ('tool/run.dart', 2),
    'model mirror': ('tool/model_mirror.dart', 64),
  }.entries) {
    test('${entry.key} fails when the command is unknown', () async {
      final (path, expected) = entry.value;
      final result = await Process.run('dart', [path, 'unknown-t13-command']);
      expect(result.exitCode, expected, reason: '${result.stderr}');
    });
  }

  final factories = <String, DartONNXTensor Function()>{
    'float32': () => DartONNXTensor.float32(
      data: Float32List.sublistView(Float32List.fromList([99, 2, 3, 88]), 1, 3),
      shape: [2],
    ),
    'float64': () => DartONNXTensor.float64(
      data: Float64List.sublistView(Float64List.fromList([99, 2, 3, 88]), 1, 3),
      shape: [2],
    ),
    'int32': () => DartONNXTensor.int32(
      data: Int32List.sublistView(Int32List.fromList([99, 2, 3, 88]), 1, 3),
      shape: [2],
    ),
    'int64': () => DartONNXTensor.int64(
      data: Int64List.sublistView(Int64List.fromList([99, 2, 3, 88]), 1, 3),
      shape: [2],
    ),
  };
  for (final entry in factories.entries) {
    test('${entry.key} preserves a typed list slice', () {
      final tensor = entry.value();
      addTearDown(tensor.dispose);
      expect(tensor.data, [2, 3]);
    });
  }

  test('native inference returns independent multi-output tensors', () {
    final env = DartONNX();
    addTearDown(env.dispose);
    final session = DartONNXSession.fromFile(
      env,
      'packages/dart_onnx/test/assets/models/multi_output.onnx',
    );
    addTearDown(session.dispose);
    final input = DartONNXTensor.float32(
      data: Float32List.fromList([42, 84]),
      shape: [1, 2],
    );
    addTearDown(input.dispose);

    final output = session.run({'X': input});

    for (final tensor in output.values) {
      addTearDown(tensor.dispose);
      expect(tensor.data, [42, 84]);
    }
    expect(output.keys, ['Y', 'Z']);
  });

  test('native inference reports a rejected input shape', () {
    final env = DartONNX();
    addTearDown(env.dispose);
    final session = DartONNXSession.fromFile(
      env,
      'packages/dart_onnx/test/assets/models/multi_output.onnx',
    );
    addTearDown(session.dispose);
    final input = DartONNXTensor.float32(
      data: Float32List.fromList([1]),
      shape: [1],
    );
    addTearDown(input.dispose);

    expect(() => session.run({'X': input}), throwsA(isA<DartONNXException>()));
  });
}
