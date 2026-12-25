import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_references.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/services/mcp/mcp_gallery.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

// The twenty-first review's docs lines (2026-11-25): the guides, the design
// notes, the translator notes, the runbook and the debug tools say what the
// app does now.

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

/// The blank-line-separated paragraph of [path] that holds [phrase], folded.
String _paragraph(String path, String phrase) => File(path)
    .readAsStringSync()
    .split(RegExp(r'\n\s*\n'))
    .singleWhere((p) => p.contains(phrase), orElse: () => '')
    .replaceAll(RegExp(r'\s+'), ' ');

Map<String, dynamic> _arb(String lang) =>
    jsonDecode(File('lib/l10n/app_$lang.arb').readAsStringSync())
        as Map<String, dynamic>;

/// [text] from [start] up to (not including) [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, greaterThanOrEqualTo(0), reason: 'no "$start"');
  final to = text.indexOf(end, from + start.length);
  expect(to, greaterThan(from), reason: 'no "$end" after "$start"');
  return text.substring(from, to);
}

/// The fenced ```bash blocks of [section].
List<String> _bashBlocks(String section) => [
  for (final m in RegExp(r'```bash\n([\s\S]*?)```').allMatches(section)) m[1]!,
];

void main() {
  final en = _arb('en'), zh = _arb('zh');

  test('DOC-Y07 the troubleshooting page names every page the key notices '
      'name, and where models download', () {
    // keyStoreHardwareChanged and keyStoreReenterKey name three pages since
    // ea9e6699; MCP servers' keys share the store. And Settings → Network
    // since the proxy's password does (owner, 2026-11-28, DATA-64.1 A).
    List<String> pages(String message, RegExp page) => [
      for (final m in page.allMatches(message)) m[1]!,
    ];
    final enPage = RegExp(r'Settings → (.+?)(?=, | and | or |\.)');
    final zhPage = RegExp(r'“设置 → ([^”]+)”');
    final enPages = pages(en['keyStoreHardwareChanged'] as String, enPage);
    final zhPages = pages(zh['keyStoreHardwareChanged'] as String, zhPage);
    expect(enPages, hasLength(4));
    expect(enPages, contains(en['mcpSettingsTitle']));
    expect(enPages.last, en['settingsNetwork']);
    expect(zhPages, hasLength(4));
    expect(zhPages.last, zh['settingsNetwork']);
    expect(pages(en['keyStoreReenterKey'] as String, enPage), enPages);
    expect(pages(zh['keyStoreReenterKey'] as String, zhPage), zhPages);
    final enKeys = _paragraph(
      'website/content/en/troubleshooting.md',
      'hardware seems to have changed',
    );
    final zhKeys = _paragraph(
      'website/content/zh/troubleshooting.md',
      '硬件似乎已更换',
    );
    for (final page in enPages) {
      expect(enKeys, contains('**Settings → $page**'), reason: page);
    }
    for (final page in zhPages) {
      expect(zhKeys, contains('**设置 → $page**'), reason: page);
    }
    // On-device models download in Providers & models, not Voice and speech.
    final enModel = _paragraph(
      'website/content/en/troubleshooting.md',
      'No voice-input model',
    );
    final zhModel = _paragraph(
      'website/content/zh/troubleshooting.md',
      '尚未安装语音输入模型',
    );
    expect(
      enModel,
      contains('a free model in **Settings → ${en['settingsProviders']}**'),
    );
    expect(enModel, isNot(contains('(settings/voice.md)')));
    expect(zhModel, contains('**设置 → ${zh['settingsProviders']}**中下载'));
    expect(zhModel, isNot(contains('(settings/voice.md)')));
  });

  test('DOC-Y08 the ellipsis exception names the round +\'s Import from '
      'file', () {
    final rule = _between(
      _prose('DESIGN.md'),
      'One exception: Import',
      'Every English and Chinese ellipsis',
    );
    expect(rule, isNot(contains("the top bar's")));
    expect(rule, contains('“${en['agentImport']}” | “${zh['agentImport']}”'));
    expect(
      rule,
      contains('“${en['skillImportFile']}” | “${zh['skillImportFile']}”'),
    );
    expect(rule, contains("one of the round +'s ways"));
  });

  test('DOC-Y09 DESIGN.md gives the OCR tool\'s drop targets as built', () {
    // ocr_screen.dart's two FileDropTargets: the empty page's picker and the
    // add card (87cdafbb); a card takes no drop.
    final screen = File('lib/features/ocr/ocr_screen.dart').readAsStringSync();
    expect('FileDropTarget('.allMatches(screen), hasLength(2));
    expect(
      screen.indexOf('FileDropTarget(', screen.indexOf('Widget _addCard(')),
      greaterThan(0),
    );
    final drops = _between(
      _prose('DESIGN.md'),
      '### OS file drop targets',
      '###',
    );
    expect(drops, isNot(contains('selected image')));
    expect(
      drops,
      contains(
        "the empty page's picker, or the add card at the foot of its "
        'card list',
      ),
    );
  });

  test('DOC-Y10 the design notes name Web access and Recently looked up', () {
    // WEB-1 A (b3bf2f3b): "Web search" only in the notes that record the
    // rename. Items are split at list markers, headings, rows and blank lines.
    for (final path in ['DESIGN.md', 'docs/AGENT_DESIGN.md']) {
      final items = File(path)
          .readAsStringSync()
          .split(RegExp(r'\n(?=\s*(?:[-*] |\d+\. |#|\||\n))'))
          .map((i) => i.replaceAll(RegExp(r'\s+'), ' '));
      for (final item in items.where((i) => i.contains('Web search'))) {
        expect(item, contains('WEB-1 A'), reason: '$path: $item');
      }
    }
    // Request 21 (5ab7f5a0): Lookup's recents are a card.
    final design = _prose('DESIGN.md');
    expect(design, isNot(contains("Explore's list (Recent,")));
    expect(
      design,
      contains("Explore's list (the ${en['dictionaryRecent']} card"),
    );
  });

  test('DOC-Y11 DESIGN.md lists unused OCR packages with the shared Undo', () {
    // ae988a0c (request 17): retired OCR packages are on the shared cards,
    // each removal under its own key.
    expect(
      File('lib/features/providers/ocr_models_section.dart').readAsStringSync(),
      contains("removalKey: 'unused-ocr:"),
    );
    final design = _prose('DESIGN.md');
    expect(
      _between(design, 'XC-22 (owner fifth review', 'A Translate card'),
      contains('unused speech and OCR packages'),
    );
    expect(
      design,
      contains('The OCR models section has its own Unused models on disk'),
    );
  });

  test('DOC-Y12 the backup design lists every picture Settings carries', () {
    expect(AttachmentReferences.settingHistories.keys, contains('ocr.history'));
    expect(
      AttachmentReferences.columns.where(
        (c) => c.table == 'skills' && c.column == 'avatar',
      ),
      hasLength(1),
    );
    final row = File(
      'docs/BACKUP_SECRETS_DESIGN.md',
    ).readAsLinesSync().singleWhere((l) => l.startsWith('| Settings |'));
    expect(row, contains('Agent and skill avatars'));
    expect(row, contains("the OCR tool's pictures"));
  });

  test('DOC-Y13 the guides and plans name Call\'s Free talk where agents, '
      'tools and MCP servers are used', () {
    // 50a3e523 (request 20): Free talk has Chat's options bar.
    expect(
      File('lib/features/call/call_free_talk.dart').readAsStringSync(),
      contains('MCP servers, web access'),
    );
    String row(String path, String start) =>
        File(path).readAsLinesSync().singleWhere((l) => l.startsWith(start));
    expect(
      row('website/content/en/providers.md', '| **Tool calls**'),
      contains("Chat, the Workshop and Call's [Free talk]"),
    );
    expect(
      row('website/content/zh/providers.md', '| **工具调用**'),
      contains('在聊天、工坊和通话的[自由对话]'),
    );
    expect(
      row('website/content/en/settings/index.md', '| **Web access**'),
      contains("Chat, the Workshop and Call's Free talk"),
    );
    expect(
      row('website/content/zh/settings/index.md', '| **联网访问**'),
      contains('聊天、工坊和通话的自由对话中'),
    );
    expect(
      _prose('website/content/en/tools/agents.md'),
      contains("switch on in Chat, Draw or Call's [Free talk]"),
    );
    expect(
      _prose('website/content/zh/tools/agents.md'),
      contains('可以在聊天、画图或通话的[自由对话]'),
    );
    expect(
      _prose('website/content/en/settings/mcp-servers.md'),
      contains(
        "Call's [Free talk](../tools/call.md#free-talk) turns servers "
        'on the same way',
      ),
    );
    expect(
      _prose('website/content/zh/settings/mcp-servers.md'),
      contains('通话的[自由对话](../tools/call.md#free-talk)也一样'),
    );
    final plan = _prose('docs/MCP_PLAN.md');
    expect(plan, isNot(contains('not in Call |')));
    expect(
      _between(plan, '**MCP in Call (voice):**', '**Browsing the raw'),
      contains('Free talk'),
    );
    expect(
      _between(plan, '| 7 | Incognito, Call |', '| 8 |'),
      contains('Free talk'),
    );
    expect(
      _between(
        _prose('docs/AGENT_DESIGN.md'),
        '**Call** keeps its own reply model',
        '**Loading skills on demand**',
      ),
      contains('Free talk level offers Chat\'s agents, skills, MCP servers'),
    );
  });

  test('DOC-Y14 the Workshop guide and the agent design use the round +\'s '
      'names', () {
    expect(
      _prose('website/content/en/tools/workshop.md'),
      contains('**+** → **${en['agentNewInWorkshop']}**'),
    );
    expect(
      _prose('website/content/zh/tools/workshop.md'),
      contains('**+** → **${zh['agentNewInWorkshop']}**'),
    );
    final design = _prose('docs/AGENT_DESIGN.md');
    for (final key in [
      'agentImport',
      'agentNewInWorkshop',
      'agentNewFromScratch',
      'agentAddMcpServer',
    ]) {
      expect(design, contains(en[key] as String), reason: key);
    }
    for (final stale in [
      'Add from your servers',
      '**+ Add server** opens the gallery',
      '**+ → Workshop**',
      '**New agent → From scratch**',
      'Import, Workshop (a',
      '*From scratch* the editor',
    ]) {
      expect(design, isNot(contains(stale)), reason: stale);
    }
  });

  test('the agent design\'s Workshop server card opens a built-in or custom '
      'setup page', () {
    // Found with DOC-Y14: Set up opens the setup page of the built-in server
    // at the card's address, else a custom server's (828584ee removed the
    // gallery and its add pages).
    expect(
      File(
        'lib/features/agents/workshop/mcp_proposal_card.dart',
      ).readAsStringSync(),
      contains('mcpProposalGalleryEntry(proposal)?.id ?? mcpCustomServerId'),
    );
    final card = _between(
      _prose('docs/AGENT_DESIGN.md'),
      '**MCP server proposals**',
      'How the card presents it',
    );
    expect(card, isNot(contains('gallery')));
    expect(
      card,
      contains("**Set up**, which opens the built-in server's setup page"),
    );
    expect(card, contains("or a custom server's"));
  });

  test('DOC-Y15 the agent design states the Workshop rules as built', () {
    // REG-307 A (7a025214): a proposal supersedes only open ones for its own
    // item; MCP Phase 1 (679d7f4f): chats turn external servers on.
    expect(
      File(
        'lib/features/agents/workshop/workshop_replies.dart',
      ).readAsStringSync(),
      contains('WorkshopController.besideEachOther(p, filed)'),
    );
    expect(
      File('lib/services/nav/nav_config_provider.dart').readAsStringSync(),
      contains("const _defaultVisible = ['chat', 'draw', 'call', 'settings'];"),
    );
    final design = _prose('docs/AGENT_DESIGN.md');
    for (final stale in [
      'Each new one from the helper replaces it here',
      'The pane shows only the latest proposal',
      'the next proposal replaces this one',
      'ordinary chats enable no MCP server',
      'if Buddy ever supports external MCP servers',
      'is a tool of its own on the bar, as Chat and Draw are',
    ]) {
      expect(design, isNot(contains(stale)), reason: stale);
    }
    expect(design, contains('supersedes only open ones for its own item'));
  });

  test('DOC-Y16 ARCHITECTURE.md presents the old OCR pipeline as history', () {
    expect([for (final m in OcrModelCatalog.all) m.id], ['pp-ocrv6-small']);
    expect(OcrModelCatalog.retired.keys, contains('pp-ocrv6-medium'));
    final doc = File('docs/ARCHITECTURE.md').readAsStringSync();
    final header = doc.substring(0, doc.indexOf('\n---\n'));
    expect(header, contains('§9.3'));
    expect(header, contains('PP-OCRv6 small'));
    final section = _between(doc, '### 9.3 Translate', '### Scribe');
    expect(section, isNot(contains('**Status: shipped.**')));
    expect(section, contains('docs/IMAGE_TRANSLATION_DESIGN.md'));
    final row = doc
        .split('\n')
        .singleWhere((l) => l.startsWith('| On-device OCR'));
    expect(row, isNot(contains('medium')));
    expect(row, contains('PP-OCRv6 small'));
    // bbf7b5cd removed the paragraph pass, which the header says.
    for (final file in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart')) continue;
      expect(
        file.readAsStringSync(),
        isNot(contains('groupIntoParagraphs')),
        reason: file.path,
      );
    }
    expect(header, contains('`groupIntoParagraphs` is gone'));
  });

  test('DOC-Y17 the backup guides call the built-in MCP servers built in', () {
    final names = '${mcpContext7.title}, ${mcpGitHub.title}';
    final enGuide = _prose('website/content/en/settings/backup.md');
    final zhGuide = _prose('website/content/zh/settings/backup.md');
    expect(enGuide, isNot(contains('Gallery servers')));
    expect(enGuide, contains('The built-in servers ($names)'));
    expect(zhGuide, isNot(contains('收录的服务器')));
    expect(
      zhGuide,
      contains('${zh['mcpBuiltInLabel']}服务器（${names.replaceAll(', ', '、')}）'),
    );
  });

  test(
    'DOC-Y18 the guides name Lookup, the tutor and Call as the app does',
    () {
      final zhOcr = _prose('website/content/zh/tools/ocr.md');
      expect(zhOcr, isNot(contains('查询工具')));
      // "居中的" left with the owner's DOC-Z34 A (2026-11-27).
      expect(zhOcr, contains('模型选择器与${zh['navLookup']}的相同'));
      final guides = [
        for (final f in Directory(
          'website/content',
        ).listSync(recursive: true).whereType<File>())
          if (f.path.endsWith('.md')) f,
      ];
      for (final f in guides) {
        final text = f.readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
        expect(text, isNot(contains('导师')), reason: f.path);
        expect(text, isNot(contains('组合式')), reason: f.path);
        expect(text, isNot(contains('composed Call')), reason: f.path);
      }
    },
  );

  test('DOC-Y21 translator notes say what each message is and where', () {
    for (final MapEntry(:key, :value) in en.entries) {
      if (!key.startsWith('@') || key.startsWith('@@') || value is! Map) {
        continue;
      }
      final name = key.substring(1);
      final note = value['description'];
      // Orphan notes with no message are set aside (other.md, wording).
      if (note is! String || en[name] is! String) continue;
      expect(note, isNot('Description for $name'), reason: key);
      if (name.startsWith('mcp') || name.startsWith('workshopMcp')) {
        // 828584ee: there is no MCP gallery; the sheet is MCP servers.
        expect(note, isNot(contains('gallery')), reason: key);
        expect(note, isNot(contains('Tools sheet')), reason: key);
      }
    }
    String note(String key) => (en['@$key'] as Map)['description'] as String;
    expect(note('weatherHourly'), isNot(startsWith('Tab')));
    expect(note('toolsScribeStopped'), contains('Lookup'));
  });

  // DRAW-PHONE-ORIG A (owner, 2026-11-27): on a phone Draw's Photo and
  // Camera ask the picker for no size and send the photo within Chat's
  // limits, which the guides give.
  test('DOC-Y23 the Draw guides give the phone pick limits', () {
    final draw = File('lib/features/draw/draw_screen.dart').readAsStringSync();
    // Chat's picks, not image_picker's sized copies.
    expect(draw, isNot(contains('ImagePicker()')));
    expect(draw, contains('pickChatImages('));
    // Called, or handed to PLAT-41's pickingPhotosFor as it is.
    expect(draw, contains(RegExp(r'\btakeChatPhoto\b')));
    // As it is up to 2048 px, else made 2048 px (PHOTO-DETAILS-UNREAD B).
    expect(chatImageMaxSide, 2048);
    // 3.75 MB: 5 MB with base64's expansion.
    expect(visionImageBytesLimit, 3932160);
    final enGuide = _prose('website/content/en/tools/draw.md');
    final zhGuide = _prose('website/content/zh/tools/draw.md');
    expect(enGuide, isNot(contains('Original images are uploaded without')));
    expect(enGuide, contains('On a computer, pictures are uploaded at full'));
    expect(
      enGuide,
      contains(
        'a JPEG, PNG or WebP of at most $chatImageMaxSide px and 3.75 MB '
        'goes as it is',
      ),
    );
    expect(enGuide, contains('becomes a JPEG of at most $chatImageMaxSide px'));
    expect(zhGuide, isNot(contains('原图不会缩小后上传')));
    // In 像素, as the other Chinese guides write it (DOC-AA27).
    expect(zhGuide, contains('最长边不超过 $chatImageMaxSide 像素且不超过 3.75 MB'));
    expect(zhGuide, contains('会转为最长边不超过 $chatImageMaxSide 像素的 JPEG'));
  });

  test('DOC-Y25 bench makes its --dump folder before writing to it', () {
    final bench = File('debug_tools/ocr/bin/bench.dart').readAsStringSync();
    final made = bench.indexOf('Directory(dump).createSync(recursive: true)');
    expect(made, greaterThan(0));
    expect(made, lessThan(bench.indexOf(r"File('$dump/")));
    expect(made, lessThan(bench.indexOf('openOcrEngine(')));
    // The README says where --same's "before" folder comes from.
    expect(
      _prose('debug_tools/ocr/eval/README.md'),
      contains('--dump /tmp/ocr-out-before'),
    );
  });

  test('UNC-405 bench\'s usage and README row name every option it reads', () {
    final bench = File('debug_tools/ocr/bin/bench.dart').readAsStringSync();
    final read = {
      for (final m in RegExp(r"options\['([a-z-]+)'\]").allMatches(bench))
        m[1]!,
    };
    expect(read, containsAll(['runs', 'dump', 'threads', 'spin', 'arena']));
    final start = bench.indexOf("'usage: dart run bin/bench.dart");
    final usage = bench.substring(start, bench.indexOf('IMAGE...', start));
    final row = File('debug_tools/README.md').readAsLinesSync().singleWhere(
      (l) => l.startsWith('| `bin/bench.dart` |'),
    );
    for (final option in read) {
      final named = RegExp('--${RegExp.escape(option)}(?![a-z-])');
      expect(usage, contains(named), reason: 'usage: --$option');
      expect(row, contains(named), reason: 'README: --$option');
    }
  });

  test('DOC-Y26 the debug tools override nothing the app does not', () {
    Set<String> overrides(String path) {
      final lines = File(path).readAsLinesSync();
      final at = lines.indexOf('dependency_overrides:');
      if (at < 0) return {};
      return {
        for (final l in lines.skip(at + 1).takeWhile((l) => l.startsWith(' ')))
          if (RegExp(r'^  (\w+):').firstMatch(l) case final m?) m[1]!,
      };
    }

    final app = overrides('pubspec.yaml');
    for (final dir in Directory(
      'debug_tools',
    ).listSync().whereType<Directory>()) {
      final pubspec = File('${dir.path}/pubspec.yaml');
      if (!pubspec.existsSync()) continue;
      expect(
        app.containsAll(overrides(pubspec.path)),
        isTrue,
        reason: dir.path,
      );
      expect(
        pubspec.readAsStringSync(),
        isNot(contains("mirror the app's")),
        reason: dir.path,
      );
    }
  });

  test('DOC-Y27 the layer rule\'s Search line is cited without a bare R6', () {
    // DESIGN.md §4 numbers no layer rule; "R6 A" is the 2026-11-15 pill
    // decision.
    for (final path in [
      'lib/features/translate/translate_screen.dart',
      'lib/features/scribe/scribe_screen.dart',
    ]) {
      // The comments' lines joined, without their slashes.
      final text = File(path)
          .readAsStringSync()
          .replaceAll(RegExp(r'\n\s*///?'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ');
      expect(RegExp(r'\bR6\b').hasMatch(text), isFalse, reason: path);
      expect(text, contains("the layer rule's Search line"), reason: path);
    }
    expect(_prose('DESIGN.md'), isNot(contains('DESIGN.md §4, R6)')));
  });

  test('REG-312 line 9 the Lookup guides don\'t promise a pick asks no '
      'model', () {
    final enPara = _paragraph(
      'website/content/en/tools/lookup.md',
      '**Recently looked up** card',
    );
    final zhPara = _paragraph(
      'website/content/zh/tools/lookup.md',
      '**最近查询**卡片',
    );
    expect(enPara, isNot(contains('never sends a model request')));
    expect(zhPara, isNot(contains('不会发出模型请求')));
    expect(enPara, contains('can still ask the model'));
    expect(enPara, contains('**Forms & synonyms**'));
    expect(enPara, contains('with web search'));
    expect(zhPara, contains('仍可能向模型发出请求'));
    expect(zhPara, contains('**形态与近义词**'));
    expect(zhPara, contains('网页搜索'));
  });

  group('PLAT-31 the Apple and local release builds pass none of the public '
      'support values (compiled in)', () {
    String section(String name) {
      final runbook = File('docs/RELEASE.md').readAsStringSync();
      return switch (name) {
        '4.2' => _between(runbook, '### 4.2 ', '\n---\n'),
        '5.2' => _between(runbook, '### 5.2 iOS', '### 5.3 macOS'),
        _ => _between(runbook, '### 5.3 macOS', '### 5.4 Windows'),
      };
    }

    const values = {
      'SUPPORT_EMAIL': 'support@example.test',
      'PRIVACY_POLICY_URL': 'https://example.test/privacy',
      'HELP_URL': 'https://example.test/help',
    };

    // bash, and zsh, the Mac's default shell, which doesn't split an unquoted
    // variable into words; -f keeps the runner's own zsh startup files out.
    final zsh = [
      '/usr/bin/zsh',
      '/bin/zsh',
    ].where((p) => File(p).existsSync()).firstOrNull;
    final shells = <String, List<String>?>{
      'bash': ['/bin/bash', '-eu', '-c'],
      'zsh': zsh == null ? null : [zsh, '-f', '-eu', '-c'],
    };

    for (final MapEntry(key: shell, value: command) in shells.entries) {
      for (final name in ['4.2', '5.2', '5.3']) {
        test(
          '§$name in $shell: no flutter build passes the three values',
          skip: command == null ? 'no $shell here' : false,
          () async {
            final builds = <List<String>>[];
            for (final block in _bashBlocks(section(name))) {
              if (!block.contains('flutter build')) continue;
              // The block as written, its commands stubbed: each flutter call
              // prints its arguments, one per line, after a marker.
              final run = await Process.run(
                command!.first,
                [
                  ...command.skip(1),
                  'flutter() { echo "@@flutter"; printf "%s\\n" "\$@"; }\n'
                      'open() { :; }\n'
                      '$block',
                ],
                environment: {...values, 'V': '1.4.0', 'B': '42'},
              );
              expect(run.exitCode, 0, reason: '${run.stderr}');
              builds.addAll([
                for (final call in (run.stdout as String).split('@@flutter\n'))
                  if (call.startsWith('build\n')) call.trim().split('\n'),
              ]);
            }
            expect(builds, isNotEmpty);
            for (final args in builds) {
              // The values are compiled-in defaults (owner, 2026-11-30), so a
              // runbook build passes none, even with them in the environment.
              for (final key in values.keys) {
                expect(
                  args.where((a) => a.contains(key)),
                  isEmpty,
                  reason: '$args',
                );
              }
              // Each flag its own argument.
              expect(args, contains('--obfuscate'), reason: '$args');
              expect(
                args,
                contains('--split-debug-info=build/symbols'),
                reason: '$args',
              );
            }
          },
        );
      }
    }

    test('§5.3 builds the tag right before the Xcode archive', () {
      final macos = section('5.3');
      final build = macos.indexOf('flutter build macos --release');
      expect(build, greaterThan(0));
      expect(build, lessThan(macos.indexOf('open macos/Runner.xcworkspace')));
      expect(build, lessThan(macos.indexOf('Product >')));
    });
  });

  // APP-32 line 1 (twenty-second review): the code's comments said the word
  // recordings leave with Back on every Android, which only Android 15 and
  // older did. Since APP-33 A (owner, 2026-11-30) Back sends Buddy to the
  // background on every Android, its engine staying, so they leave only when
  // Buddy's activity ends with its engine, and otherwise with the next
  // launch's sweep.
  test('APP-32 line 1, APP-33 A: the recordings leave when the engine goes; '
      'Back sends Buddy to the background on every Android', () {
    final cache = _paragraph('DESIGN.md', 'Recording cache B');
    expect(
      cache,
      contains(
        'on Android when Buddy\'s activity ends with its engine. Back sends '
        'Buddy to the background on every Android (APP-33 A)',
      ),
    );
    expect(cache, isNot(contains('Android 15 and older')));
    for (final path in ['lib/app/quit_cleanup.dart', 'lib/app/app.dart']) {
      // The comments' words, their markers out.
      final code = _prose(path).replaceAll(RegExp('///? '), '');
      expect(code, isNot(contains('Android 15 and older')), reason: path);
      expect(code, contains('background on every Android'), reason: path);
      expect(code, contains('APP-33 A'), reason: path);
    }
  });
}
