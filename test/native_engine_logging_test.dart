import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

/// Native engines must never echo what the user says or writes.
///
/// Most sherpa-onnx configs turn debug output ON unless told otherwise, and
/// with it on, read-aloud printed every sentence it spoke as text and as hex
/// bytes, and speech recognition printed what it heard. Each engine config
/// the app builds must therefore turn its logging off explicitly, and this
/// scan fails if one is added without: it knows every config class of the
/// locked sherpa-onnx that has a debug switch, read from the package itself.
void main() {
  final engineFiles = [
    'lib/services/speech/sherpa_tts_isolate.dart',
    'lib/services/speech/stt_isolate.dart',
    'lib/services/speech/sherpa_onnx_stt.dart',
  ];

  // PLAT-44 line 10: a hand list of nine names missed
  // OfflineSpeakerSegmentationModelConfig (debug on by default),
  // ForcedAlignerConfig and SpokenLanguageIdentificationConfig.
  test('every sherpa-onnx config that has a debug switch turns it off', () {
    final withDebugSwitch = _sherpaConfigsWithDebug();
    // The package was read: the configs Buddy builds are among them.
    expect(
      withDebugSwitch,
      containsAll([
        'OfflineTtsModelConfig',
        'OfflineModelConfig',
        'OnlineModelConfig',
        'VadModelConfig',
        'OfflinePunctuationModelConfig',
        'OfflineSpeakerSegmentationModelConfig',
      ]),
    );
    final call = RegExp(r'sherpa_onnx\.(\w+)\(');
    final found = <String>[];
    for (final path in Directory('lib').listSync(recursive: true)) {
      if (path is! File || !path.path.endsWith('.dart')) continue;
      final source = path.readAsStringSync();
      for (final match in call.allMatches(source)) {
        final name = match.group(1)!;
        if (!withDebugSwitch.contains(name)) continue;
        final args = _argumentsOf(source, match.end);
        found.add('${path.path}: $name');
        expect(
          args,
          contains('debug: false'),
          reason: '${path.path}: $name must pass debug: false',
        );
      }
    }
    expect(found, isNotEmpty);
    for (final file in engineFiles) {
      expect(found.any((f) => f.startsWith(file)), isTrue, reason: file);
    }
  });

  test('ONNX Runtime environments log only fatal errors', () {
    final env = RegExp(r'DartONNX\(([^)]*)\)');
    for (final path in ['lib/services/ocr/ocr_engine.dart']) {
      final source = File(path).readAsStringSync();
      final calls = env.allMatches(source).toList();
      expect(calls, isNotEmpty, reason: path);
      for (final c in calls) {
        expect(c.group(1), contains('DartONNXLoggingLevel.fatal'));
      }
    }
  });

  _nativeLocalizationTests();
}

/// The config classes of the locked sherpa_onnx package (as
/// .dart_tool/package_config.json resolves it) that have a `debug` field.
Set<String> _sherpaConfigsWithDebug() {
  final config =
      jsonDecode(File('.dart_tool/package_config.json').readAsStringSync())
          as Map<String, Object?>;
  final package = (config['packages']! as List)
      .cast<Map<String, Object?>>()
      .singleWhere((p) => p['name'] == 'sherpa_onnx');
  final root = Directory(
    '.dart_tool/',
  ).absolute.uri.resolve('${package['rootUri']}/');
  final lib = Directory.fromUri(root.resolve('${package['packageUri']}'));
  final classes = <String>{};
  for (final file in lib.listSync(recursive: true).whereType<File>()) {
    if (!file.path.endsWith('.dart')) continue;
    final fields = _DebugFields();
    parseString(
      content: file.readAsStringSync(),
      throwIfDiagnostics: false,
    ).unit.accept(fields);
    classes.addAll(fields.classes);
  }
  return classes;
}

/// Collects the classes that declare an instance field named `debug`.
class _DebugFields extends RecursiveAstVisitor<void> {
  final classes = <String>{};

  @override
  void visitFieldDeclaration(FieldDeclaration node) {
    if (!node.isStatic &&
        node.fields.variables.any((v) => v.name.lexeme == 'debug')) {
      for (
        AstNode? parent = node.parent;
        parent != null;
        parent = parent.parent
      ) {
        if (parent is ClassDeclaration) {
          classes.add(parent.namePart.typeName.lexeme);
          break;
        }
      }
    }
    super.visitFieldDeclaration(node);
  }
}

/// The text between the opening parenthesis at [start] and its match.
String _argumentsOf(String source, int start) {
  var depth = 1;
  for (var i = start; i < source.length; i++) {
    final c = source[i];
    if (c == '(') depth++;
    if (c == ')' && --depth == 0) return source.substring(start, i);
  }
  return source.substring(start);
}

// Source-only coverage: OS permission prompts and AppKit menus still need CHK
// verification on supported devices. Rendering a Flutter widget cannot prove it.
void _nativeLocalizationTests() {
  const chineseUsage = {
    'NSLocalNetworkUsageDescription':
        'Buddy 会连接你配置的本地 AI 服务器和代理，例如 Ollama、LM Studio 或其他设备上的代理。',
    // OCR where the English says OCR (owner, 2026-11-29, ZH-SHIBIE-LEFT B).
    'NSCameraUsageDescription': 'Buddy 使用相机拍摄聊天和画图附件、进行 OCR 及翻译图片。',
    'NSMicrophoneUsageDescription': 'Buddy 使用麦克风进行听写、语音对话和口语练习。',
    'NSPhotoLibraryAddUsageDescription': 'Buddy 将生成的图片保存到你的照片图库。',
    'NSPhotoLibraryUsageDescription': 'Buddy 将生成的图片保存到你的照片图库。',
  };
  for (final platform in ['ios', 'macos']) {
    final descriptions = {
      for (final match in RegExp(
        r'<key>(NS\w+UsageDescription)</key>\s*<string>([^<]+)</string>',
      ).allMatches(File('$platform/Runner/Info.plist').readAsStringSync()))
        match[1]!: match[2]!,
    };
    test(
      'XC20 $platform registers bundled English and Chinese usage strings',
      () {
        _expectNativeResourceRegistration(platform, 'InfoPlist.strings', {
          'en': 'en.lproj/InfoPlist.strings',
          'zh-Hans': 'zh-Hans.lproj/InfoPlist.strings',
        });
        expect(descriptions, isNotEmpty);
        expect(
          descriptions.keys.toSet(),
          platform == 'ios'
              ? chineseUsage.keys.toSet()
              : {
                  'NSMicrophoneUsageDescription',
                  'NSLocalNetworkUsageDescription',
                },
        );
        for (final locale in ['en', 'zh-Hans']) {
          final strings = _appleStrings(
            '$platform/Runner/$locale.lproj/InfoPlist.strings',
          );
          expect(strings.keys.toSet(), descriptions.keys.toSet());
        }
      },
    );
    for (final description in descriptions.entries) {
      test(
        'XC20 $platform localizes ${description.key} without changing fallback',
        () {
          expect(chineseUsage, contains(description.key));
          final chinese = _appleStrings(
            '$platform/Runner/zh-Hans.lproj/InfoPlist.strings',
          );
          final english = _appleStrings(
            '$platform/Runner/en.lproj/InfoPlist.strings',
          );
          expect(chinese[description.key], chineseUsage[description.key]);
          expect(english[description.key], description.value);
        },
      );
    }
  }

  final menuTitles = {
    for (final match in RegExp(
      r'<(?:menu|menuItem|window)\b[^>]*\btitle="([^"]+)"[^>]*\bid="([^"]+)"',
    ).allMatches(File('macos/Runner/Base.lproj/MainMenu.xib').readAsStringSync()))
      '${match[2]!}.title': match[1]!,
  };
  test('XC20 macOS registers Chinese menu strings alongside the base XIB', () {
    _expectNativeResourceRegistration('macos', 'MainMenu.xib', {
      'Base': 'Base.lproj/MainMenu.xib',
      'zh-Hans': 'zh-Hans.lproj/MainMenu.strings',
    });
    expect(menuTitles, isNotEmpty);
    expect(
      _appleStrings('macos/Runner/zh-Hans.lproj/MainMenu.strings').keys.toSet(),
      menuTitles.keys.toSet(),
      reason:
          'Every actual title needs its object ID; stale IDs are not translations',
    );
  });
  for (final title in menuTitles.entries) {
    test('XC20 macOS localizes ${title.value} at ${title.key}', () {
      final translated = _appleStrings(
        'macos/Runner/zh-Hans.lproj/MainMenu.strings',
      )[title.key];
      expect(translated, isNotNull);
      if (title.value == 'APP_NAME') {
        expect(translated, 'APP_NAME');
      } else {
        expect(translated, matches(RegExp(r'[\u4e00-\u9fff]')));
        expect(translated, isNot(title.value));
        if (title.value.contains('APP_NAME')) {
          expect(translated, contains('APP_NAME'));
        }
      }
    });
  }

  for (final entry in {
    'GenericName': ('AI Assistant', 'AI 助手'),
    'Comment': ('Bring-your-own-key AI assistant', '使用自备 API 密钥的 AI 助手'),
  }.entries) {
    test('XC20 Linux localizes ${entry.key} while retaining English', () {
      final source = File(
        'linux/runner/resources/io.github.asingingbird.buddy.desktop',
      ).readAsStringSync();
      final values = {
        for (final match in RegExp(
          r'^([^=\n]+)=(.*)$',
          multiLine: true,
        ).allMatches(source))
          match[1]!: match[2]!,
      };
      expect(values[entry.key], entry.value.$1);
      expect(values['${entry.key}[zh_CN]'], entry.value.$2);
    });
  }

  test('XC20 Linux AppStream gives every description line a zh-CN partner', () {
    final metainfo = File(
      'linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
    ).readAsStringSync();
    final description = RegExp(
      r'<description>([\s\S]*?)</description>',
    ).firstMatch(metainfo)![1]!;
    // AppStream drops a language's description unless every paragraph and
    // item has it. Each translation sits right after its English line.
    final lines = RegExp(
      r'<(p|li)(?:\s+xml:lang="([^"]+)")?>([\s\S]*?)</\1>',
    ).allMatches(description).toList();
    expect(lines, isNotEmpty);
    for (var i = 0; i < lines.length; i += 2) {
      final english = lines[i];
      expect(
        english[2],
        isNull,
        reason: 'No English line before ${english[0]}',
      );
      final partner = i + 1 < lines.length ? lines[i + 1] : null;
      expect(partner?[1], english[1], reason: 'No partner for ${english[0]}');
      expect(partner![2], 'zh-CN', reason: 'No zh-CN after ${english[0]}');
      expect(partner[3], matches(RegExp(r'[\u4e00-\u9fff]')));
    }
  });
}

Map<String, String> _appleStrings(String path) {
  final entries = RegExp(
    r'^\s*"([^"]+)"\s*=\s*"([^"]*)";\s*$',
    multiLine: true,
  ).allMatches(File(path).readAsStringSync()).toList();
  final result = {for (final entry in entries) entry[1]!: entry[2]!};
  expect(result.length, entries.length, reason: '$path must not repeat keys');
  expect(result, isNotEmpty, reason: path);
  return result;
}

String _pbxObject(String source, String id) {
  final match = RegExp(
    '\\b$id /\\*[^\\n]*?\\*/ = \\{([\\s\\S]*?)\\};',
  ).firstMatch(source);
  expect(match, isNotNull, reason: 'Missing project object $id');
  return match![1]!;
}

List<String> _pbxListIds(String object, String property) {
  final list = RegExp('\\b$property = \\(([\\s\\S]*?)\\);').firstMatch(object);
  expect(list, isNotNull, reason: 'Missing project list $property');
  return RegExp(
    r'\b[A-F0-9]{24}\b',
  ).allMatches(list![1]!).map((match) => match[0]!).toList();
}

String? _pbxPath(String object) =>
    RegExp(r'\bpath = "?([^";]+)"?;').firstMatch(object)?[1];

void _expectNativeResourceRegistration(
  String platform,
  String resource,
  Map<String, String> localizedPaths,
) {
  final source = File(
    '$platform/Runner.xcodeproj/project.pbxproj',
  ).readAsStringSync();
  final regions = RegExp(r'knownRegions = \(([\s\S]*?)\);').firstMatch(source);
  expect(regions, isNotNull);
  expect(regions![1], contains('en'));
  expect(regions[1], contains('"zh-Hans"'));
  expect(source, contains('developmentRegion = en;'));

  final variant = RegExp(
    '([A-F0-9]{24}) /\\* ${RegExp.escape(resource)} \\*/ = '
    '\\{\\s*isa = PBXVariantGroup;([\\s\\S]*?)\\n\\s*\\};',
  ).firstMatch(source);
  expect(
    variant,
    isNotNull,
    reason: '$platform needs a $resource variant group',
  );
  final variantId = variant![1]!;
  final variantObject = variant[2]!;
  expect(_pbxPath(variantObject), platform == 'macos' ? 'Runner' : isNull);
  expect(variantObject, contains('sourceTree = "<group>";'));
  final children = _pbxListIds(variantObject, 'children');
  expect(children.length, localizedPaths.length);
  for (final entry in localizedPaths.entries) {
    final reference = children
        .map((id) => _pbxObject(source, id))
        .singleWhere(
          (object) => RegExp(
            '\\bname = "?${RegExp.escape(entry.key)}"?;',
          ).hasMatch(object),
        );
    expect(_pbxPath(reference), entry.value);
    expect(reference, contains('sourceTree = "<group>";'));
    expect(File('$platform/Runner/${entry.value}').existsSync(), isTrue);
  }

  // The variant's parent also matters: a correct relative path attached to the
  // wrong group silently points Xcode at a resource outside Runner.
  final parent =
      RegExp(
            r'[A-F0-9]{24} /\* (?:Runner|Resources) \*/ = '
            r'\{\s*isa = PBXGroup;([\s\S]*?)\n\s*\};',
          )
          .allMatches(source)
          .singleWhere(
            (group) => _pbxListIds(group[1]!, 'children').contains(variantId),
          );
  expect(_pbxPath(parent[1]!), platform == 'macos' ? '..' : 'Runner');

  // Trace Runner -> resource build phase -> build file -> variant group.
  // Registering a file only in the navigator or test target is insufficient.
  final runner = RegExp(
    r'[A-F0-9]{24} /\* Runner \*/ = '
    r'\{\s*isa = PBXNativeTarget;([\s\S]*?)\n\s*\};',
  ).firstMatch(source);
  expect(runner, isNotNull);
  final resources = _pbxListIds(runner![1]!, 'buildPhases')
      .map((id) => _pbxObject(source, id))
      .singleWhere(
        (object) => object.contains('isa = PBXResourcesBuildPhase;'),
      );
  final bundled = _pbxListIds(resources, 'files')
      .map((id) => _pbxObject(source, id))
      .any((object) => object.contains('fileRef = $variantId '));
  expect(bundled, isTrue, reason: '$platform Runner must bundle $resource');
}
