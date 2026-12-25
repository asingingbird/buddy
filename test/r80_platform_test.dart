import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:yaml/yaml.dart';

import '../tool/check_release_metadata.dart' show checkReleaseMetadata;
import '../tool/verify.dart' show verificationCommands;
import 'support/mirror_receipt.dart';
import 'support/release_gate_guard.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.cache);
  final String cache;
  @override
  Future<String?> getApplicationCachePath() async => cache;
}

Map<dynamic, dynamic> _jobs(String name) =>
    (loadYaml(File('.github/workflows/$name.yml').readAsStringSync())
            as Map)['jobs']
        as Map<dynamic, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SPEECH-39.1', () {
    late Directory cache;
    late PathProviderPlatform previous;
    setUp(() async {
      cache = await Directory.systemTemp.createTemp('r80-private-cache-');
      previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(cache.path);
    });
    tearDown(() async {
      await deleteBuddyTempDir();
      PathProviderPlatform.instance = previous;
      await cache.delete(recursive: true);
    });

    test(
      'a vanished root is replaced once with a private locked root',
      () async {
        final old = await buddyTempDir();
        await old.delete(recursive: true);
        final roots = await Future.wait(
          List.generate(8, (_) => buddyTempDir()),
        );
        expect(roots.map((root) => root.path).toSet(), hasLength(1));
        final fresh = roots.first;
        expect(fresh.path, isNot(old.path));
        expect(await fresh.exists(), isTrue);
        expect((await fresh.stat()).mode & 0x1ff, 0x1c0);
        expect(await File('${fresh.path}/.buddy-lock').exists(), isTrue);
      },
      skip: !Platform.isLinux && !Platform.isMacOS,
    );

    test(
      'a missing lock is replaced without reusing the insecure root',
      () async {
        final old = await buddyTempDir();
        await File('${old.path}/.buddy-lock').delete();
        final fresh = await buddyTempDir();
        expect(fresh.path, isNot(old.path));
        expect((await fresh.stat()).mode & 0x1ff, 0x1c0);
        expect(await File('${fresh.path}/.buddy-lock').exists(), isTrue);
      },
      skip: !Platform.isLinux && !Platform.isMacOS,
    );

    test(
      'a sweep using an unallocated snapshot never opens this process root',
      () async {
        final live = await buddyTempDir();
        var swept = false;
        await scavengeInactiveBuddyTempRoots(
          Directory('${cache.path}/.buddy-temp-unallocated'),
          (root) async {
            if (root.path == live.path) swept = true;
          },
        );
        expect(swept, isFalse);
        expect(await live.exists(), isTrue);
        expect(await File('${live.path}/.buddy-lock').exists(), isTrue);
      },
    );
  });

  test(
    'PLAT-28.2 alignment errors explain the hand-bump repair without networking',
    () async {
      final root = await Directory.systemTemp.createTemp('r80-metadata-');
      addTearDown(() => root.delete(recursive: true));
      await File(
        '${root.path}/pubspec.yaml',
      ).writeAsString('description: Buddy language tools\nversion: 1.4.1+43\n');
      final info = File('${root.path}/lib/core/app_build_info.dart');
      await info.parent.create(recursive: true);
      await info.writeAsString(
        "const String appVersionName = '1.4.0';\nconst int appBuildNumber = 42;\n",
      );
      final meta = File(
        '${root.path}/linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
      );
      await meta.parent.create(recursive: true);
      await meta.writeAsString(
        '<releases><release version="1.4.0"/></releases>',
      );
      final errors = await checkReleaseMetadata(root: root);
      final alignment = errors
          .where(
            (error) =>
                error.contains('pubspec.yaml') && error.contains('differs') ||
                error.contains('newest <release>'),
          )
          .toList();
      expect(alignment, hasLength(2));
      for (final error in alignment) {
        expect(error, contains('make bump only bumps from an aligned tree'));
        expect(error, isNot(contains('; run make bump')));
      }
      // The displayed version is changed to match; the metainfo gets a new
      // first entry, keeping the release before it (PLAT-28 line 2).
      expect(
        alignment.singleWhere((error) => error.contains('app_build_info')),
        contains('change it to match pubspec.yaml'),
      );
      expect(
        alignment.singleWhere((error) => error.contains('newest <release>')),
        contains('add <release version="1.4.1"'),
      );
    },
  );

  test('IMP-40 job and step skip/failure/directory mutants are refused', () {
    final ci = _jobs('ci');
    final release = _jobs('release');
    expect(releaseGateFailures(ci, release), isEmpty);
    for (final field in ['if', 'continue-on-error', 'working-directory']) {
      final verify = Map<dynamic, dynamic>.from(release['verify'] as Map);
      final steps = (verify['steps'] as List)
          .map((step) => Map<dynamic, dynamic>.from(step as Map))
          .toList();
      verify['steps'] = steps;
      final gate = steps.firstWhere(
        (step) => step['run'] == 'dart run tool/verify.dart',
      );
      gate[field] = field == 'working-directory'
          ? 'wrong'
          : field == 'if'
          ? 'false'
          : true;
      expect(
        releaseGateFailures(ci, {...release, 'verify': verify}),
        isNotEmpty,
        reason: field,
      );
    }
    for (final field in ['if', 'continue-on-error']) {
      final verify = {...release['verify'] as Map, field: false};
      expect(
        releaseGateFailures(ci, {...release, 'verify': verify}),
        isNotEmpty,
        reason: 'job $field',
      );
    }
  });

  test(
    'IMP-41 upgrade and both workflows share the complete gate sequence',
    () {
      final commands = verificationCommands
          .map(
            (command) => '${command.executable} ${command.arguments.join(' ')}',
          )
          .toList();
      expect(
        commands,
        containsAll([
          'dart format --output=none --set-exit-if-changed lib test tool',
          'dart run tool/check_secret_boundary.dart',
          'dart run tool/check_release_metadata.dart',
          'flutter analyze',
          'dart analyze',
          'dart test',
        ]),
      );
      expect(
        commands.indexOf(
          'dart format --output=none --set-exit-if-changed lib test tool',
        ),
        lessThan(
          commands.indexOf(
            'dart run build_runner build --delete-conflicting-outputs',
          ),
        ),
      );
      for (final (name, job) in [('ci', 'analyze'), ('release', 'verify')]) {
        expect(
          ((_jobs(name)[job] as Map)['steps'] as List).any(
            (step) => (step as Map)['run'] == 'dart run tool/verify.dart',
          ),
          isTrue,
        );
      }
      expect(
        File('tool/run.dart').readAsStringSync(),
        contains("_sh('dart', ['run', 'tool/verify.dart'])"),
      );
      expect(
        verificationCommands
            .where(
              (command) => command.workingDirectory == 'packages/dart_onnx',
            )
            .map((command) => command.arguments.join(' ')),
        ['pub get --enforce-lockfile', 'analyze', 'test'],
      );
    },
  );

  test(
    'IMP-41 every shared verification failure stops before the next gate',
    () async {
      final root = await Directory.systemTemp.createTemp('r80-verify-process-');
      addTearDown(() => root.delete(recursive: true));
      await Directory(
        '${root.path}/packages/dart_onnx',
      ).create(recursive: true);
      final log = File('${root.path}/calls.log');
      for (final name in ['dart', 'flutter']) {
        final fake = File('${root.path}/$name');
        await fake.writeAsString(
          '#!/bin/sh\n'
          'echo "$name \$*" >> "\$CALLS"\n'
          'count=\$(wc -l < "\$CALLS")\n'
          '[ "\$count" -eq "\$FAIL_AT" ] && exit 37\n'
          'exit 0\n',
        );
        final chmod = await Process.run('chmod', ['+x', fake.path]);
        expect(chmod.exitCode, 0);
      }
      final runner = File('tool/verify.dart').absolute.path;
      final dart =
          '${Platform.environment['FLUTTER_ROOT']}/bin/cache/dart-sdk/bin/dart';
      for (var index = 0; index < verificationCommands.length; index++) {
        await log.writeAsString('');
        final result = await Process.run(
          dart,
          [runner],
          workingDirectory: root.path,
          environment: {
            'PATH': '${root.path}:/usr/bin:/bin',
            'CALLS': log.path,
            'FAIL_AT': '${index + 1}',
          },
        );
        expect(
          result.exitCode,
          37,
          reason: '${result.stdout} ${result.stderr}',
        );
        final commands = await log.readAsLines();
        expect(commands, [
          for (final command in verificationCommands.take(index + 1))
            '${command.executable} ${command.arguments.join(' ')}',
        ]);
      }
    },
    skip: !Platform.isLinux && !Platform.isMacOS,
  );

  test('PLAT-28.1 OCR diagnostics delegate rather than copy inference', () {
    for (final script in ['ocr', 'ocr_boxes', 'dump_lines']) {
      final source = File(
        'debug_tools/ocr/bin/$script.dart',
      ).readAsStringSync();
      expect(source, contains("import '_engine.dart'"));
      expect(source, contains('engine.recognize'));
      expect(source, isNot(contains('DartONNXTensor')));
      expect(source, isNot(contains('thresh: 0.3')));
    }
    final layout = File(
      'debug_tools/ocr/bin/layout_boxes.dart',
    ).readAsStringSync();
    expect(layout, contains('LayoutAnalyzer(session).analyze(src)'));
    expect(layout, isNot(contains('_nms(')));
    final readme = File('debug_tools/README.md').readAsStringSync();
    expect(
      readme,
      contains('prints their input/output metadata; it takes no image'),
    );
    expect(readme, isNot(contains('load_probe.dart <image>')));
    final engine = File('lib/services/ocr/ocr_engine.dart').readAsStringSync();
    expect(engine, isNot(contains("import '../../core/log.dart'")));
    expect(engine, contains('onLayoutFailure?.call(e, s)'));
    expect(
      File('lib/services/ocr/ocr_isolate.dart').readAsStringSync(),
      contains('onLayoutFailure:'),
    );
  });

  test(
    'DOC-V06 Kokoro tables end before the following prose in both languages',
    () {
      for (final language in ['en', 'zh']) {
        final source = File(
          'website/content/$language/on-device.md',
        ).readAsStringSync();
        expect(
          RegExp(r'\| \*\*Kokoro\*\*[^\n]*\n\s*\n').hasMatch(source),
          isTrue,
          reason: language,
        );
      }
    },
  );

  test('DOC-V15 all OCR guides quote the app binary-unit download size', () {
    final sources =
        jsonDecode(File('tool/model_mirror/sources.json').readAsStringSync())
            as Map;
    final artifacts = sources['artifacts'] as List;
    // The OCR download is PP-OCRv6 small with the Korean recognizer since
    // IMG-1 A and IMG-3 A (owner, 2026-11-21).
    final ocr = artifacts.cast<Map<dynamic, dynamic>>().singleWhere(
      (entry) => entry['id'] == 'ocr/pp-ocrv6-small',
    );
    final bytes = (ocr['files'] as List)
        .cast<Map<dynamic, dynamic>>()
        .fold<int>(0, (sum, file) => sum + (file['expectedBytes'] as int));
    expect(bytes, OcrModelCatalog.ppOcrV6.sizeBytes);
    expect((bytes / (1024 * 1024)).round(), 43);
    for (final language in ['en', 'zh']) {
      for (final page in ['on-device', 'tools/ocr']) {
        final text = File(
          'website/content/$language/$page.md',
        ).readAsStringSync();
        expect(text, contains('43 MB'));
        for (final stale in ['132 MB', '140 MB']) {
          expect(text, isNot(contains(stale)), reason: '$language/$page');
        }
      }
    }
  });

  test('DOC-V13 local OCR provenance agrees with pinned sources', () {
    // The app's notice is the downloaded package's: PP-OCRv6 small with the
    // Korean recognizer since IMG-1 A and IMG-3 A (owner, 2026-11-21).
    final notice = File(
      'tool/model_mirror/licenses/ppocr-small/NOTICE',
    ).readAsStringSync();
    expect(
      notice,
      File('assets/licenses/model-ppocr-NOTICE.txt').readAsStringSync(),
    );
    expect(notice, contains('PaddlePaddle/PP-OCRv6_small_det_onnx'));
    expect(notice, contains('PaddlePaddle/korean_PP-OCRv5_mobile_rec_onnx'));
    expect(notice, contains('GreatV/oar-ocr v0.7.0'));
    expect(notice, isNot(contains('RapidAI')));
    expect(
      File('THIRD_PARTY_NOTICES.md').readAsStringSync(),
      contains('| PP-OCRv6 small, with the PP-OCRv5 Korean recognizer |'),
    );
    final readme = File(
      'tool/model_mirror/licenses/README.md',
    ).readAsStringSync();
    expect(readme, isNot(contains('| `pronunciation` |')));
    expect(readme, contains('Pronunciation models'));
  });

  // The newest record of each file, not one dated addendum: a later full
  // upload rewrites the receipt without addenda (PLAT-29 line 1).
  test('DOC-V14 receipt preserves the recorded targeted SenseVoice upload', () {
    final receipt =
        jsonDecode(
              File('tool/model_mirror/upload-receipt.json').readAsStringSync(),
            )
            as Map;
    for (final name in ['LICENSE', 'NOTICE']) {
      expect(
        receiptRecordMismatch(
          receipt,
          'models/speech/sensevoice/v1/$name',
          File('tool/model_mirror/licenses/sensevoice/$name').readAsBytesSync(),
        ),
        isNull,
      );
    }
  });

  // DOC-V13 A (owner, 2026-11-18): the corrected PP-OCRv6 NOTICE was uploaded
  // on its own to both sites; the receipt's newest record of it is that file.
  test('DOC-V13 receipt records the targeted PP-OCRv6 NOTICE upload', () {
    final receipt =
        jsonDecode(
              File('tool/model_mirror/upload-receipt.json').readAsStringSync(),
            )
            as Map;
    expect(
      receiptRecordMismatch(
        receipt,
        'models/ocr/pp-ocrv6-medium/v1/NOTICE',
        File('tool/model_mirror/licenses/ppocr/NOTICE').readAsBytesSync(),
      ),
      isNull,
    );
  });

  test('DOC-T15 publishing and rollback name the Linux release', () {
    final release = File('docs/RELEASE.md').readAsStringSync();
    final publishing = release
        .split('## 8. Publishing')
        .last
        .split('## 9. Rollback')
        .first;
    expect(publishing, contains('release in `asingingbird/buddy`'));
    expect(
      publishing,
      contains('Attach download assets (`.apk`, `.dmg`, `.flatpak`)'),
    );
    expect(release, contains('mark the bad **public** release in'));
    expect(
      release,
      isNot(contains('pointing at the published release tarball')),
    );
  });

  test('DOC-V18 font attribution names the shipped asset', () {
    final notices = File('THIRD_PARTY_NOTICES.md').readAsStringSync();
    expect(notices, contains('DroidSansMono-Regular.ttf'));
    expect(File('assets/fonts/DroidSansMono-Regular.ttf').existsSync(), isTrue);
    expect(notices, isNot(contains('`DroidSansMono.ttf`')));
  });
  test(
    'IMP-43 ships the render-proved flags-only font instead of all emoji',
    () {
      // All 676 regional-indicator pairs and real CurrencyIdentity widgets were
      // rendered before/after in light and dark; both PNGs were byte-identical.
      expect(
        File('assets/fonts/TwemojiMozilla.ttf').lengthSync(),
        lessThan(200000),
      );
    },
  );

  test('PLAT-27 comments do not restate obsolete dylib-load abort claims', () {
    expect(
      File('lib/services/ocr/ocr_isolate.dart').readAsStringSync(),
      isNot(contains('loading that dylib aborts the process')),
    );
    expect(
      File('lib/services/ocr/ocr_service.dart').readAsStringSync(),
      isNot(contains('would abort the')),
    );
  });

  test('IMP-49 the Share harness uses the default timeout', () {
    // Harness metadata only: do not pin app implementation source here.
    final source = File('test/r78_mcp_test.dart').readAsStringSync();
    const marker =
        "testWidgets('asks, and Share without key leaves the address out'";
    final start = source.indexOf(marker);
    final end = source.indexOf("group('REG-284 line 9", start);
    expect(start, greaterThanOrEqualTo(0));
    expect(end, greaterThan(start));
    expect(
      source.substring(start, end),
      isNot(matches(RegExp(r'\btimeout\s*:'))),
    );
  });
}
