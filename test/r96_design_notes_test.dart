import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:buddy/data/repos/agent_repo.dart' show AgentToolIds;
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:flutter_test/flutter_test.dart';

// The twenty-third review's lines on the design notes, the runbook, the
// guides, the privacy pages and the code comments (2026-11-28): they say what
// the app does now, and who decided it.

String _read(String path) => File(path).readAsStringSync();

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) => _read(path).replaceAll(RegExp(r'\s+'), ' ');

/// [path]'s Dart comments as one line of prose.
String _comments(String path) => _read(
  path,
).replaceAll(RegExp(r'\s*///?\s*'), ' ').replaceAll(RegExp(r'\s+'), ' ');

/// [text] from [start] up to (not including) [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, greaterThanOrEqualTo(0), reason: 'no "$start"');
  final to = text.indexOf(end, from + start.length);
  expect(to, greaterThan(from), reason: 'no "$end" after "$start"');
  return text.substring(from, to);
}

String _fold(String text) => text.replaceAll(RegExp(r'\s+'), ' ');

final _en = jsonDecode(_read('lib/l10n/app_en.arb')) as Map<String, dynamic>;

/// The Dart files under lib/.
Iterable<File> _libDart() => Directory('lib')
    .listSync(recursive: true)
    .whereType<File>()
    .where((f) => f.path.endsWith('.dart'));

void main() {
  // PLAT-33.1 B (owner, 2026-11-27): Windows ships as a Store MSIX only, for
  // now; RELEASE.md says "a Windows installer once there is one".
  test('DOC-AA01 no text says a Windows installer is published yet', () {
    for (final path in [
      'lib/core/dist_channel.dart',
      'lib/services/update/update_action.dart',
      // DOC-AB45: its words were split over two comment lines.
      'lib/services/update/update_checker.dart',
      'DESIGN.md',
      'docs/RELEASE.md',
      'lib/l10n/app_en.arb',
    ]) {
      final text = path.endsWith('.dart') ? _comments(path) : _prose(path);
      final mentions = RegExp('Windows installer').allMatches(text).toList();
      expect(mentions, isNotEmpty, reason: path);
      for (final m in mentions) {
        final around = text.substring(
          max(0, m.start - 30),
          min(text.length, m.end + 40),
        );
        expect(
          text.substring(m.end, min(text.length, m.end + 40)),
          contains('once'),
          reason: '$path: …$around…',
        );
      }
    }
  });

  // The comments of every lib/ file, folded across their lines: the sweep
  // above read single lines and missed update_checker.dart's split words.
  test('DOC-AB45 no lib comment, however it wraps, says a Windows installer '
      'is published yet', () {
    var seen = 0;
    for (final file in _libDart()) {
      final text = _comments(file.path);
      for (final m in RegExp('Windows installer').allMatches(text)) {
        seen++;
        expect(
          text.substring(m.end, min(text.length, m.end + 40)),
          contains('once'),
          reason: file.path,
        );
      }
    }
    expect(seen, greaterThanOrEqualTo(3));
  });

  group('the image translation design', () {
    final doc = _read('docs/IMAGE_TRANSLATION_DESIGN.md');

    test('DOC-AA02 §9 names every owner answer the design cites, and §2 the '
        'later ones', () {
      final status = _between(doc, '## 9. Status', '## 10.');
      final rest = _fold(doc.replaceFirst(status, ''));
      final cited = <String, String>{
        for (final m in RegExp(
          r'owner,? (\d{4}-\d\d-\d\d), ([A-Z][A-Z0-9]*(?:-[A-Z0-9]+)+'
          r'(?:\.\d+)?)',
        ).allMatches(rest))
          m[2]!: m[1]!,
      };
      expect(cited.keys, containsAll(['TR-42', 'TR-45', 'TR-47.1']));
      final inForce = _fold(
        _between(doc, '## 2. Owner decisions in force', '## 3.'),
      );
      for (final MapEntry(key: id, value: date) in cited.entries) {
        expect(status, contains(id), reason: id);
        // §2 lists the owner's answers after its own of 2026-11-23.
        if (date.compareTo('2026-11-25') >= 0) {
          expect(inForce, contains(id), reason: id);
        }
      }
    });

    test('DOC-AA08 §7 names no golden test the repository lacks, and §3 '
        'dates no build before the ones it describes', () {
      // Split so this file is not taken for a golden test.
      const golden =
          'matchesGolden'
          'File';
      final goldens = Directory('test')
          .listSync(recursive: true)
          .whereType<File>()
          .where((f) => f.path.endsWith('.dart'))
          .any((f) => f.readAsStringSync().contains(golden));
      final testing = _fold(_between(doc, '## 7. Testing', '## 8.'));
      if (!goldens) expect(testing, isNot(contains('goldens')));
      for (final m in RegExp(r'`(test/[\w/]+\.dart)`').allMatches(testing)) {
        expect(File(m[1]!).existsSync(), isTrue, reason: m[1]);
      }
      final pipeline = _between(doc, '## 3. The pipeline today', '## 4.');
      final opening = pipeline.split(RegExp(r'\n\s*\n'))[1];
      final asOf = RegExp(r'As built on (\d{4}-\d\d-\d\d)').firstMatch(opening);
      if (asOf != null) {
        for (final m in RegExp(r'\d{4}-\d\d-\d\d').allMatches(pipeline)) {
          expect(m[0]!.compareTo(asOf[1]!), lessThanOrEqualTo(0), reason: m[0]);
        }
      }
    });
  });

  group('DOC-AA03 DESIGN.md as built', () {
    final design = _prose('DESIGN.md');

    test('(1) the compact targets name every screen with the shared '
        'scroll-to-bottom arrow', () {
      const screens = {
        'lib/features/translate/translate_screen.dart': 'Translate',
        'lib/features/ocr/ocr_screen.dart': 'OCR tool',
        'lib/features/scribe/scribe_screen.dart': 'Scribe',
      };
      final callers = [
        for (final f in _libDart())
          if (!f.path.endsWith('card_list_scroll_arrow.dart') &&
              f.readAsStringSync().contains('CardListScrollToBottom('))
            f.path.replaceAll(r'\', '/'),
      ];
      expect(callers, unorderedEquals(screens.keys));
      final exceptions = _between(
        design,
        'Compact-target exceptions',
        'Sizes are at the default text size',
      );
      for (final name in screens.values) {
        expect(exceptions, contains(name), reason: name);
      }
    });

    test('(2) a code block\'s header has Copy and Save', () {
      final markdown = _read('lib/ui/widgets/app_markdown.dart');
      expect(markdown, contains('SaveToFileButton('));
      expect(_en['actionSave'], 'Save');
      expect(design, contains('Copy/Save actions in a separate themed header'));
      expect(design, isNot(contains('Copy/Download')));
    });

    test('(3) a model row\'s buttons are named as the app names them', () {
      final providers = _read('lib/features/providers/providers_screen.dart');
      expect(providers, contains('tooltip: l10n.modelActionEdit'));
      expect(providers, contains('tooltip: l10n.modelActionRemove'));
      expect(
        design,
        contains(
          'Provider-management rows expose ${_en['modelActionEdit']} and '
          '${_en['modelActionRemove']} only.',
        ),
      );
    });

    test('(4) Scribe\'s result row has Report', () {
      expect(
        _read('lib/features/scribe/scribe_screen.dart'),
        contains('label: l10n.actionReport'),
      );
      expect(design, contains('Its result row is Copy, Read, Save and Report'));
    });

    test('(5) the term rule names no Chinese term the app no longer has', () {
      final zh = _read('lib/l10n/app_zh.arb');
      const retired = '检测与识别模型';
      if (!zh.contains(retired)) {
        expect(design, isNot(contains(retired)));
      }
    });

    test('(6) Linux lists as many of Buddy\'s own kinds as the launcher', () {
      final mime = _read(
        'linux/runner/resources/io.github.asingingbird.buddy.desktop',
      ).split('\n').singleWhere((l) => l.startsWith('MimeType='));
      final kinds = mime
          .substring('MimeType='.length)
          .split(';')
          .where((t) => t.isNotEmpty)
          .length;
      const words = {2: 'two', 3: 'three', 4: 'four', 5: 'five'};
      expect(
        design,
        contains("Linux lists only Buddy's own ${words[kinds]} kinds"),
      );
    });

    test('(7) a fitted OCR picture stays a PNG while that fits', () {
      // A GIF goes as a PNG of its first frame alone (TR-49.3 A).
      expect(
        _read('lib/features/chat/chat_attachment_policy.dart'),
        contains('png\n      ? image.encodePng(picture, singleFrame: gif)'),
      );
      expect(
        design,
        contains(
          're-encoded, a PNG as a PNG while that fits and otherwise at '
          'high-quality JPEG',
        ),
      );
      expect(design, isNot(contains('re-encoded at high-quality JPEG')));
    });
  });

  // 7203b4cd: sherpa's ONNX Runtime is OCR's on the external platforms only.
  test('DOC-AA04 ARCHITECTURE.md says where OCR shares sherpa\'s ONNX '
      'Runtime', () {
    final pubspec = _read('pubspec.yaml');
    final external = [
      for (final m in RegExp(
        r'^        - (\w+)$',
        multiLine: true,
      ).allMatches(_between(pubspec, 'external_platforms:', '\n\n')))
        m[1]!,
    ];
    expect(external, ['android', 'linux', 'windows']);
    final doc = _read('docs/ARCHITECTURE.md');
    final row = doc
        .split('\n')
        .singleWhere((l) => l.startsWith('| On-device OCR'));
    final header = _fold(
      doc
          .substring(0, doc.indexOf('\n---\n'))
          .replaceAll(RegExp(r'^>\s?', multiLine: true), ''),
    );
    expect(row, isNot(contains('no 2nd copy')));
    for (final text in [row, header]) {
      expect(text, contains('Android, Linux and Windows'));
      expect(text, contains('iOS links its own `onnxruntime-c`'));
      expect(text, contains("macOS bundles dart_onnx's ORT"));
    }
    expect(
      _comments('lib/services/ocr/ocr_engine.dart'),
      contains(
        'on Android, Linux and Windows the app shares ONE ONNX Runtime '
        'with sherpa_onnx',
      ),
    );
  });

  test('DOC-AA05 MCP_PLAN.md\'s as-built text', () {
    final plan = _prose('docs/MCP_PLAN.md');
    // A fixed cap, whatever the model.
    final cap = McpClient.maxOutputChars.toString().replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+$)'),
      (_) => ',',
    );
    expect(plan, contains('$cap characters per call'));
    expect(plan, contains('`McpClient.maxOutputChars`'));
    expect(plan, isNot(contains("comes from the model's context window")));
    // GitHub's page (owner, 2026-11-24, REG-308 A).
    final detail = _read(
      'lib/features/settings/mcp/mcp_server_detail_screen.dart',
    );
    expect(detail, contains('l10n.mcpSettingsSetUpAgain'));
    expect(
      _between(plan, "**GitHub's token can go.**", '**One of each.**'),
      allOf(
        contains('**${_en['mcpSettingsRemoveKey']}**'),
        contains('**${_en['mcpSettingsSetUpAgain']}**'),
        contains('REG-308 A'),
      ),
    );
    // §1 is the 2026-11-14 snapshot; MCP calls are shown since Phase 1.
    expect(plan, isNot(contains('## 1. What Buddy has today')));
    expect(plan, isNot(contains('Today the chat drops')));
    // Each private name the plan places in a file is there.
    for (final m in RegExp(r'`(_\w+)` in `(\w+\.dart)').allMatches(plan)) {
      final file = _libDart().singleWhere((f) => f.path.endsWith('/${m[2]}'));
      expect(file.readAsStringSync(), contains(m[1]!), reason: m[0]);
    }
  });

  test('DOC-AA06 AGENT_DESIGN.md names the tools, the checker and the '
      'buttons as the app does', () {
    final design = _prose('docs/AGENT_DESIGN.md');
    expect(design, contains("Known tools: ${AgentToolIds.all.join(', ')}."));
    expect(design, isNot(contains('Known tools: web_search')));
    expect(design, isNot(contains('for the two tools')));
    expect(
      _read('lib/features/agents/agent_editor_screen.dart'),
      contains('_toolRow(l10n, AgentToolIds.web, l10n.chatWebToggle)'),
    );
    expect(design, contains('(for ${_en['chatWebToggle']}, one row'));
    expect(design, isNot(contains('Settings → Models')));
    final providers = _en['providerTitle'] as String;
    expect(
      design,
      contains(
        '"${_en['workshopNeedsTools']}" with **$providers**, which opens '
        'Settings › $providers',
      ),
    );
    final each = _en['importChooseEach'] as String;
    expect(design, contains('*$each*'));
    expect(design, isNot(contains('*$each…*')));
  });

  group('DOC-AA07 RELEASE.md', () {
    final runbook = _read('docs/RELEASE.md');

    test('(1) §3.1\'s second list numbers its own steps, and none is cited '
        'by a bare number', () {
      final flathub = _between(
        runbook,
        '### 3.1 Flathub verification and first tag',
        '## 4. Building the candidate',
      );
      expect(
        [
          for (final m in RegExp(
            r'^(\d+)\. ',
            multiLine: true,
          ).allMatches(flathub))
            m[1],
        ],
        ['1', '2'],
      );
      expect(RegExp(r'§3\.1 steps? \d').hasMatch(runbook), isFalse);
    });

    test('(2, 3) §10 lists what each step reads, its defaults, and marks '
        'what no step reads', () {
      final section = _between(runbook, '## 10. ', '## 11. ');
      final rows = <String, String>{
        for (final m in RegExp(
          r'^\| `([A-Z0-9_]+)`[^|]*\| ([^|]+) \|.*$',
          multiLine: true,
        ).allMatches(section))
          m[1]!: m[2]!,
      };
      String texts(String dir) => [
        for (final f in Directory(dir).listSync(recursive: true))
          if (f is File) f.readAsStringSync(),
      ].join('\n');
      final workflows = texts('.github/workflows');
      final packaging = texts('linux/packaging');
      // What the steps run: the workflows, the packaging scripts, the
      // release tools, the Makefile and the runbook's own command blocks.
      final run = [
        workflows,
        packaging,
        texts('tool'),
        _read('Makefile'),
        for (final m in RegExp(r'```\w*\n([\s\S]*?)```').allMatches(runbook))
          m[1]!,
      ].join('\n');
      for (final m in RegExp(
        r'\$\{\{ *(?:secrets|vars)\.([A-Z0-9_]+)',
      ).allMatches(workflows)) {
        expect(rows, contains(m[1]), reason: m[1]);
      }
      for (final m in RegExp(r'\b(APT_[A-Z_]+)\b').allMatches(packaging)) {
        expect(rows, contains(m[1]), reason: m[1]);
      }
      for (final MapEntry(key: name, value: usedBy) in rows.entries) {
        final read = RegExp('\\b$name\\b').hasMatch(run);
        expect(read, !usedBy.startsWith('none'), reason: '$name: $usedBy');
      }
      // A default the packaging gives is in its row (`${NAME:-}`, with no
      // value, only guards an unset name).
      for (final m in RegExp(r'\$\{([A-Z0-9_]+):-[^}]').allMatches(packaging)) {
        if (!rows.containsKey(m[1])) continue;
        final row = section
            .split('\n')
            .singleWhere((l) => l.startsWith('| `${m[1]}`'));
        expect(row, contains('defaults it to'), reason: m[1]);
      }
      expect(_fold(section), isNot(contains('None have defaults')));
    });
  });

  // COLOUR-PROFILE B and ANDROID-FILE A (owner, 2026-11-27).
  test('DOC-AA11 a remade photo keeps its colour profile, and File lists '
      'pictures by the owner\'s answer', () {
    expect(
      _prose('docs/AGENT_DESIGN.md'),
      contains(
        'a JPEG of at most 2048 px that carries nothing of the original but '
        'its colour profile',
      ),
    );
    final design = _prose('DESIGN.md');
    expect(
      design,
      isNot(contains('a builder\'s default, as the card took it')),
    );
    expect(design, contains('ANDROID-FILE A: kept as built'));
    expect(
      design,
      contains(
        "Buddy's keeping only the original's colour profile (COLOUR-PROFILE B)",
      ),
    );
    expect(
      _comments('lib/features/draw/draw_screen.dart'),
      contains("Buddy's with only the original's colour profile"),
    );
    final groups = _comments('lib/ui/file_type_groups.dart');
    expect(groups, contains('ANDROID-FILE A, kept as built'));
    expect(groups, isNot(contains("builder's default")));
  });

  // DOC-AA15.6 A (owner, 2026-11-28): Detected text first in the OCR card's
  // bar, kept as built, so it reads as the owner's, no longer unconfirmed.
  test('DOC-AA15.6 Detected text first in the OCR card\'s bar is the '
      'owner\'s', () {
    final card = _between(
      _prose('DESIGN.md'),
      'Each card has its own top bar: once the picture has text',
      'A card whose picture file is gone',
    );
    expect(
      card,
      contains('Detected text, Read, Copy all, Save, then Run again'),
    );
    expect(
      card,
      contains(
        'Detected text comes first in the bar (owner, 2026-11-28, '
        'DOC-AA15.6 A).',
      ),
    );
    expect(card, isNot(contains("builder's default")));
    expect(card, isNot(contains('not confirmed by the owner')));
  });

  // DATA-62 line 6: the speech models come from Buddy's repository too, and
  // the policy's model row says the address names it.
  test('DATA-62 line 6 the model repository is named for every on-device '
      'model it serves', () {
    final manifest = _read('lib/services/models/mirror/mirror_manifest.dart');
    expect(manifest, contains('bcsoft/buddy-models'));
    expect(manifest, contains('/models/speech/'));
    expect(manifest, contains('/models/ocr/'));
    expect(
      _prose('DESIGN.md'),
      contains(
        '(`bcsoft/buddy-models` on ModelScope, where the on-device speech '
        'and OCR models are downloaded from)',
      ),
    );
    expect(
      _read('PRIVACY.md'),
      contains(
        '| Model downloads | A request for the model file, at an address '
        "that names Buddy's model repository | The model host (ModelScope) |",
      ),
    );
  });

  // PHOTO-DETAILS-UNREAD B (owner, 2026-11-27): a photo goes as it is only up
  // to 2048 px and 3.75 MB, so the location File keeps on Android and the
  // details a phone's photo holds go only with such a photo; OCR on a phone
  // sends the picker's copy (OCR-VISION-PHONE A).
  group('DOC-AA29 the guides and privacy pages promise no detail a remade '
      'photo loses', () {
    const pages = [
      'website/content/en/tools/chat.md',
      'website/content/zh/tools/chat.md',
      'website/content/en/tools/agents.md',
      'website/content/zh/tools/agents.md',
      'website/content/en/privacy.md',
      'website/content/zh/privacy.md',
      'PRIVACY.md',
    ];

    test('File keeps the location only for a photo sent as it is', () {
      for (final path in pages) {
        final text = _prose(path);
        final file = RegExp(
          r'choose it with \*\*File\*\*|chosen with File|'
          r'choose with \*\*File\*\*|用\*\*文件\*\*选择',
        ).allMatches(text).toList();
        expect(file, isNotEmpty, reason: path);
        for (final m in file) {
          final after = text.substring(m.end, min(text.length, m.end + 160));
          expect(
            after,
            anyOf(
              contains('only with a photo sent as it is'),
              contains('when it goes as it is'),
              contains('when it is sent as it is'),
              contains('按原样发送'),
            ),
            reason: '$path: ${text.substring(m.start, m.end)}$after',
          );
        }
      }
    });

    test('a phone\'s photo goes with its details only within the limits', () {
      for (final (path, stale) in [
        ('website/content/en/privacy.md', 'the camera, with these details;'),
        ('PRIVACY.md', 'the camera, with these details;'),
        ('website/content/zh/privacy.md', '拿到的是照片本身，带有这些信息'),
      ]) {
        expect(_prose(path), isNot(contains(stale)), reason: path);
      }
    });

    test('OCR on a phone sends the picker\'s copy', () {
      for (final (path, said) in [
        (
          'website/content/en/tools/ocr.md',
          'On a phone, it is the copy the photo picker or camera makes, not '
              "the photo's own file",
        ),
        ('website/content/zh/tools/ocr.md', '在手机上，收到的是相册或相机生成的副本，而不是照片本身的文件'),
        (
          'website/content/en/privacy.md',
          'on a phone, OCR sends the copy the photo picker or camera makes, '
              "not the photo's own file",
        ),
        ('website/content/zh/privacy.md', '在手机上，OCR 发送的是相册或相机生成的副本，而不是照片本身的文件'),
        (
          'PRIVACY.md',
          'on a phone, OCR sends the copy the photo picker or camera makes, '
              "not the photo's own file",
        ),
      ]) {
        expect(_prose(path), contains(said), reason: path);
      }
      expect(
        _prose('website/content/en/tools/ocr.md'),
        isNot(contains('receives the picture exactly as you chose it')),
      );
      // The phone's picks are image_picker's, sized: never the file itself
      // (Translate's also counted, owner, 2026-11-30, TR-54.10 A).
      expect(
        _read('lib/ui/image_picking.dart'),
        contains(RegExp(r'pickMultiImage\(maxWidth: 4096[,)]')),
      );
    });

    test('a Draw reference goes as chosen on a phone only within the '
        'limits', () {
      expect(
        _prose('website/content/en/tools/draw.md'),
        contains(
          'so check what you attach. On a phone or tablet, that holds for a '
          'JPEG, PNG or WebP of at most 2048 px and 3.75 MB; any other photo '
          'becomes a JPEG without its details',
        ),
      );
      expect(
        _prose('website/content/zh/tools/draw.md'),
        contains(
          '因此请检查你添加的图片。在手机或平板上，只有最长边不超过 2048 像素且不超过 3.75 MB 的 '
          'JPEG、PNG 或 WebP 如此',
        ),
      );
    });

    test('the code comments say so', () {
      for (final path in [
        'lib/features/chat/chat_composer.dart',
        'lib/ui/file_type_groups.dart',
      ]) {
        expect(
          _comments(path),
          contains('PHOTO-DETAILS-UNREAD B'),
          reason: path,
        );
      }
      expect(
        _comments('lib/features/chat/chat_screen.dart'),
        contains('its details kept when it goes as it is'),
      );
      expect(
        _prose('DESIGN.md'),
        contains(
          'so its location goes only when the photo goes as it is, a JPEG, '
          'PNG or WebP of at most 2048 px and 3.75 MB',
        ),
      );
    });
  });
}
