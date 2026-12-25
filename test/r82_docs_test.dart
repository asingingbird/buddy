import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// [path]'s text with comment and quote markers and line breaks folded, so a
/// phrase is found however the file wraps it.
String _prose(String path) => File(path)
    .readAsStringSync()
    .replaceAll(RegExp(r'^[ \t]*(?:///?|>)[ \t]?', multiLine: true), '')
    .replaceAll(RegExp(r'\s+'), ' ');

const _design = 'DESIGN.md';
const _agentDesign = 'docs/AGENT_DESIGN.md';

void main() {
  test('DOC-R01 a declined call sits at the row end, 8 px from the name', () {
    final design = _prose(_design);
    expect(design, isNot(contains('Declined and Stopped sit 8 px after')));
    // The row's end holds the server, a declined or stopped call saying so
    // first (owner, 2026-11-20, REPLY-1 A).
    expect(
      design,
      contains(
        "the server in the column the Web access card's engines use, a "
        'declined or stopped call saying so first',
      ),
    );
    expect(design, contains('at least 8 px from the tool'));
  });

  test('DOC-R02 Share also asks for a personal-looking address', () {
    final design = _prose(_design);
    expect(design, isNot(contains('Share asks, when the server has a key')));
    expect(
      design,
      contains('Share asks, when a key is saved for the server or its address'),
    );
    expect(design, contains('which leaves a personal address out too'));
  });

  test('DOC-R05 the title and its turn count share the room the chip has', () {
    for (final path in [_design, _agentDesign]) {
      final text = _prose(path);
      expect(text, isNot(contains('cut with … at 200 px')), reason: path);
      // As wide as the box allows, no longer within 200 px (owner,
      // 2026-11-18, REG-276.14 A).
      expect(
        text,
        isNot(contains('the title and its turn count within 200 px')),
        reason: path,
      );
      expect(text, contains('as wide as the box allows'), reason: path);
      expect(
        text,
        contains('then the title and its turn count, the title'),
        reason: path,
      );
    }
  });

  test('DOC-R07 Test this agent from Incognito opens an Incognito chat', () {
    final design = _prose(_agentDesign);
    expect(design, isNot(contains('The chat is an ordinary saved chat')));
    expect(design, isNot(contains('opens a new saved chat')));
    expect(design, contains('Test then opens an Incognito chat'));
    expect(
      _prose('website/content/en/tools/agents.md'),
      contains('unless **Incognito** is on in Chat'),
    );
    expect(
      _prose('website/content/zh/tools/agents.md'),
      contains('如果聊天中开启了**临时对话**，新对话也是临时对话，不会保存'),
    );
  });

  test('DOC-R08 a Draw agent shows a context line only when it has one', () {
    expect(
      _prose(_agentDesign),
      isNot(contains('DRAW-30.1), with no context-window line')),
    );
    expect(
      _prose(_agentDesign),
      contains("box has the line only when its image model's settings"),
    );
    expect(
      _prose(_design),
      contains('follows the pinned model on either surface'),
    );
  });

  test('DOC-R09 the editor mock puts both Add buttons at the cards foot', () {
    final lines = File(_agentDesign).readAsLinesSync();
    final start = lines.indexWhere((l) => l.startsWith('### 5.2'));
    final end = lines.indexWhere((l) => l.startsWith('### 5.3'));
    final mock = lines.sublist(start, end);
    int at(String text) => mock.indexWhere((l) => l.contains(text));
    // Both read Add from library: Skills' first, then the servers'.
    int lastAt(String text) => mock.lastIndexWhere((l) => l.contains(text));
    expect(
      mock.where((l) => l.contains('SKILLS') && l.contains('+ Add')),
      isEmpty,
    );
    expect(at('+ Add from library'), greaterThan(at('Cite sources')));
    expect(lastAt('+ Add from library'), greaterThan(at('🐙 GitHub')));
  });

  test('DOC-R11 a tap outside a text field takes its focus in the app', () {
    final design = _prose(_design);
    expect(design, isNot(contains('a text field being typed in keeps it')));
    expect(
      design,
      isNot(contains('a button that had the keyboard focus before keeps it')),
    );
    expect(
      design,
      contains('any press outside a text field first takes the focus'),
    );
  });

  test('DOC-R13 an OCR row reads the download percentage twice', () {
    final design = _prose(_design);
    expect(design, isNot(contains('the percentage is read once, from the')));
    expect(design, contains('an OCR row reads it twice'));
  });

  test('DOC-R14 the notice fit counts follow the fit test', () {
    final source = File(
      'test/toast_tap_swipe_undo_test.dart',
    ).readAsStringSync();
    final start = source.indexOf('over(saved, 2),');
    final split = source.indexOf('// A whole “设置 → 服务商与模型”', start);
    final end = source.indexOf('});', split);
    Map<String, int> entries(String text) => {
      for (final m in RegExp(r"'([^']+)': (\d+)").allMatches(text))
        m[1]!: int.parse(m[2]!),
    };
    final english = entries(source.substring(start, split));
    final chinese = entries(source.substring(split, end));
    final design = _prose(_design);
    expect(
      design,
      contains(
        'Of the saved notices without one, ${english.length} take three '
        'lines or more there in English and ${chinese.length} in Chinese',
      ),
    );
    final from = design.indexOf('these take four or more: in English');
    final zh = design.indexOf('; in Chinese', from);
    final to = design.indexOf('. Transient messages', zh);
    // A wrapper's case is named as the fit test names it:
    // `searchEngineNotice(insecure)`.
    Set<String> names(String text) => {
      for (final m in RegExp(r'`(\w+(?:\(\w+\))?)`').allMatches(text)) m[1]!,
    };
    Set<String> four(Map<String, int> map) => {
      for (final e in map.entries)
        if (e.value >= 4) e.key,
    };
    expect(names(design.substring(from, zh)), four(english));
    expect(names(design.substring(zh, to)), four(chinese));
    // Six since it names Settings → Network too (owner, 2026-11-28,
    // DATA-64.1 A); seven since it names Weather's Air quality card too
    // (owner, 2026-12-01, WEATHER-TOKEN.1 A).
    expect(design, contains('`keyStoreReenterKey` seven'));
    expect(design, isNot(contains('`keyStoreReenterKey` six')));
    expect(design, isNot(contains('`keyStoreReenterKey` eight')));
  });

  test('DOC-R19 the Chinese guides call the gallery 收录, not 图库', () {
    for (final path in [
      'website/content/zh/settings/backup.md',
      'website/content/zh/settings/mcp-servers.md',
    ]) {
      expect(File(path).readAsStringSync(), isNot(contains('图库')));
    }
  });

  test('DOC-R20 the Chinese Workshop guide names Discard 放弃', () {
    final text = File(
      'website/content/zh/tools/workshop.md',
    ).readAsStringSync();
    expect(text, isNot(contains('**丢弃**')));
    expect(text, contains('**在编辑器中打开**或**放弃**'));
  });

  test('DOC-R21 the chip comment no longer claims document chips are cut', () {
    expect(
      _prose('lib/features/agents/workshop/attached_session_chip.dart'),
      isNot(contains("Chat's document chips are cut at the same width")),
    );
  });

  test('DOC-R22 and DOC-R23 MCP servers take drops and have a file label', () {
    final design = _prose(_design);
    expect(design, isNot(contains('the one place a drop zone is a whole')));
    expect(design, contains('"Drop an MCP server file to import"'));
    expect(design, contains('Buddy MCP server / Buddy MCP 服务器'));
  });

  // Every Delete is red since the owner's MENU-2 A note (2026-11-19), which
  // DESIGN.md states once; the library pages' code still says only what is
  // true of them.
  test('DOC-R24 red Delete: DESIGN states the every-Delete rule', () {
    expect(
      _prose(_design),
      contains('Every action named Delete, a button or a menu item, is drawn'),
    );
    for (final path in [
      'lib/features/agents/agents_screen.dart',
      'lib/features/settings/mcp/mcp_servers_screen.dart',
    ]) {
      expect(
        _prose(path),
        isNot(contains('as every delete in the app')),
        reason: path,
      );
    }
  });

  test('DOC-R26 the MCP sheet lists every server: the built-in ones, then '
      'those added (owner, 2026-11-21)', () {
    final en = _prose('website/content/en/tools/chat.md');
    expect(en, isNot(contains('per server that is on in')));
    expect(
      en,
      contains('the built-in Context7 and GitHub, then the ones you added'),
    );
    expect(en, contains('**Needs its address**'));
    final zh = File('website/content/zh/tools/chat.md').readAsStringSync();
    expect(zh, isNot(contains('中已开启的每个服务器')));
    expect(zh, contains('**需要地址**'));
  });

  test('DOC-R27 backups carry no server switch', () {
    final doc = _prose('docs/BACKUP_SECRETS_DESIGN.md');
    expect(doc, isNot(contains('gallery id, enabled,')));
    expect(doc, isNot(contains("keeps this device's on/off switch")));
    expect(doc, contains("An older backup's `enabled: false`"));
  });

  test('DOC-R28 the architecture names the current schema and its steps', () {
    final version = int.parse(
      RegExp(
        r'currentSchemaVersion = (\d+);',
      ).firstMatch(File('lib/data/db/database.dart').readAsStringSync())![1]!,
    );
    final doc = _prose('docs/ARCHITECTURE.md');
    expect(doc, contains('The database schema is version $version '));
    expect(doc, contains('Fresh databases use schema version $version.'));
    for (var step = 5; step <= version; step++) {
      expect(doc, contains(RegExp('[Vv]ersion $step\\b')), reason: 'v$step');
    }
  });

  test('DOC-R29 the skill editor mock has no Tools part and fits its box', () {
    final lines = File(_agentDesign).readAsLinesSync();
    final start = lines.indexWhere((l) => l.startsWith('### 5.3'));
    final end = lines.indexWhere((l) => l.startsWith('### 5.4'));
    final section = lines.sublist(start, end);
    expect(section.join('\n'), isNot(contains('TOOLS ARE SET BY THE AGENT')));
    final top = section.firstWhere((l) => l.startsWith('┌'));
    final row = section.firstWhere((l) => l.startsWith('│ INSTRUCTIONS'));
    expect(row.runes.length, top.runes.length);
  });

  test('DOC-T05 the debug tools say which ONNX Runtime the app uses', () {
    final readme = _prose('debug_tools/README.md');
    expect(readme, isNot(contains('(1.27.0, the one the app bundles)')));
    expect(readme, contains("sherpa-onnx's ONNX Runtime 1.28.2"));
  });

  test('DOC-V05 a rejected proposal reads Changes not proposed', () {
    final design = _prose(_agentDesign);
    expect(
      design,
      isNot(contains('shows this as one line ("Checked draft: 2 problems")')),
    );
    expect(design, contains('"Changes not proposed"'));
  });

  // DOC-V17 and DOC-W01 were about Buddy's own revert, its undone-source
  // rule and its warning, retired by the owner's UNDO-AI A2 (2026-11-20):
  // the docs now say Undo asks the helper, and stale text stays out.
  test(
    'DOC-V17 and DOC-W01: the Undo docs describe the helper-asking Undo',
    () {
      final source = _prose(
        'lib/features/agents/workshop/workshop_controller.dart',
      );
      expect(source, isNot(contains('came from a round already undone')));
      final design = _prose(_design);
      expect(
        design,
        isNot(
          contains('Apply timestamps and skill-link memberships are saved'),
        ),
      );
      expect(design, isNot(contains('the warning compares that content')));
      expect(design, contains('Buddy reverts nothing itself'));
      final agents = _prose(_agentDesign);
      expect(agents, isNot(contains('Saved Apply timestamps and skill')));
      expect(agents, isNot(contains('the warning compares that content')));
      expect(agents, contains('Buddy reverts nothing'));
    },
  );

  test('DOC-W02 the Chinese Call guide drops the always-↻ sentence', () {
    expect(
      File('website/content/zh/tools/call.md').readAsStringSync(),
      isNot(contains('发音评测失败时保留标签，末尾显示 ↻')),
    );
  });

  test('DOC-W03 speech comments describe the chunked cloud uploads', () {
    final stale = {
      'lib/services/speech/cloud/cloud_speech_adapter.dart': [
        'buffers the whole utterance internally',
        'buffer the utterance, one upload',
      ],
      'lib/services/speech/cloud/cloud_stt.dart': [
        'decodes the whole utterance in one request',
      ],
      'lib/services/speech/cloud/adapters/openai_speech_adapter.dart': [
        'Batch upload — no interim partials',
      ],
      'lib/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart': [
        'returns the whole transcript at once, no partials',
      ],
      'lib/services/speech/sherpa_onnx_stt.dart': [
        'We accumulate the whole utterance, then decode once at [stop]',
      ],
      'lib/services/speech/stt_isolate.dart': [
        'works for both SenseVoice and Qwen3',
      ],
      'lib/domain/speech/speech.dart': [
        'platform STT',
        'mirrors the native',
        '(e.g. `native`)',
        '`cloud:<vendor>/<model id>`), or null',
      ],
    };
    for (final MapEntry(key: path, value: phrases) in stale.entries) {
      final text = _prose(path);
      for (final phrase in phrases) {
        expect(text, isNot(contains(phrase)), reason: path);
      }
    }
  });

  test('DOC-W04 the design records DRAW-34, LLM-46.1 and REG-291.15', () {
    final design = _prose(_design);
    for (final decision in ['DRAW-34 A', 'LLM-46.1 A', 'REG-291.15 A']) {
      expect(design, contains(decision), reason: decision);
    }
    expect(design, contains('`response_format: b64_json`'));
  });

  test('DOC-W05 on-device cards name their model to a screen reader', () {
    final design = _prose(_design);
    expect(
      design,
      isNot(
        contains(
          "and the on-device model cards' Download, Delete model, View "
          'details, Discard partial download and Download again keep their '
          'one name',
        ),
      ),
    );
    expect(design, contains('IMP-42 A'));
  });

  test('DOC-W06 the guides describe today, not what changed', () {
    final stale = {
      'website/content/en/providers.md': 'only when their provenance is',
      'website/content/en/settings/index.md': 'system-bar padding again',
      'website/content/en/tools/convert.md': 'labels are unchanged',
      'website/content/en/tools/draw.md': 'still produces',
      'website/content/en/tools/lookup.md': 'rather than starting a new chat',
      'website/content/en/tools/ocr.md': 'keep their existing wording',
      'website/content/en/tools/scribe.md': 'button is unchanged',
      'website/content/en/tools/workshop.md': 'not **OK**',
      'website/content/zh/tools/lookup.md': '而不是新建聊天',
      'website/content/zh/tools/scribe.md': '按钮保持不变',
      'website/content/zh/settings/index.md': '不再重复加上',
      'website/content/zh/tools/convert.md': '纵轴标签不变',
      'website/content/zh/tools/draw.md': '保留原来的请求格式',
      'website/content/zh/tools/ocr.md': '保留原有措辞',
    };
    for (final MapEntry(key: path, value: phrase) in stale.entries) {
      expect(_prose(path), isNot(contains(phrase)), reason: path);
    }
    final chat = _prose('website/content/en/tools/chat.md');
    for (final phrase in [
      'rather than claiming',
      'Picture size checks are unchanged',
      'The tool limit is unchanged',
    ]) {
      expect(chat, isNot(contains(phrase)));
    }
    final zh = File('website/content/zh/tools/chat.md').readAsStringSync();
    expect(zh, isNot(contains('图片大小检查保持不变')));
    expect(zh, isNot(contains('中文提示和工具数量限制保持不变')));
  });

  test('DOC-W07 no round-named sections in the design docs', () {
    final design = File(_design).readAsStringSync();
    expect(design, isNot(contains('## Round 81')));
    expect(design, contains('256 physical-pixel step'));
    final agents = _prose(_agentDesign);
    expect(agents, isNot(contains('Eighteenth-review selected editor')));
    expect(agents, contains('a notice and **Replace description** open'));
  });

  test('DOC-W09 the licence notes say the font is a flags-only subset', () {
    expect(
      File('assets/fonts/TwemojiMozilla-LICENSE.txt').readAsStringSync(),
      contains('made with fontTools pyftsubset'),
    );
    expect(
      File('THIRD_PARTY_NOTICES.md').readAsStringSync(),
      contains('modified: a flags-only subset'),
    );
  });

  test('DOC-W10 the local preflight runs the shared verify runner', () {
    final release = File('docs/RELEASE.md').readAsStringSync();
    final preflight = release
        .split('## 3. Preflight')
        .last
        .split('Checklist before you tag')
        .first;
    expect(preflight, contains('flutter pub get --enforce-lockfile'));
    expect(preflight, contains('dart run tool/verify.dart'));
  });

  test('DOC-W11 the README says to run one flutter test per checkout', () {
    expect(
      _prose('README.md'),
      contains('Run one `flutter test` at a time in a checkout'),
    );
  });

  test('DOC-W12 corner comments match the code', () {
    expect(
      _prose('lib/services/ocr/isolate_worker_channel.dart'),
      isNot(contains('abort the process')),
    );
    expect(
      File('lib/services/crypto/common_passwords.dart').readAsStringSync(),
      isNot(contains('CmuDict')),
    );
    expect(
      _prose('lib/core/log.dart'),
      isNot(contains('In debug mode on desktop')),
    );
  });

  test('DOC-W13 the draft check is not part of the Undo bullet', () {
    final en = File('website/content/en/tools/workshop.md').readAsStringSync();
    expect(
      en.indexOf('**Could not complete: Draft check**'),
      allOf(isNonNegative, lessThan(en.indexOf('- **Undo** asks first'))),
    );
    final zh = File('website/content/zh/tools/workshop.md').readAsStringSync();
    expect(
      zh.indexOf('**未能完成：草稿检查**'),
      // The bullet now opens with its condition (DOC-AA27).
      allOf(
        isNonNegative,
        lessThan(zh.indexOf('- 在你没有应用该回复中任何内容时，**撤销**会先询问')),
      ),
    );
  });

  test('DOC-W15 the notices credit each Qwen3-ASR export', () {
    final notices = File('THIRD_PARTY_NOTICES.md').readAsStringSync();
    expect(notices, isNot(contains('ONNX export via sherpa-onnx |')));
    expect(notices, contains('1.7B by zengshuishui (ModelScope)'));
  });

  test('DOC-W16 the mirror source has no upstream fallback', () {
    final source = _prose('lib/services/models/mirror/mirror_source.dart');
    expect(source, isNot(contains('the original upstream URL')));
    expect(source, contains('There is no upstream fallback'));
  });

  // TOOLS-47 line 4 (owner, 2026-11-24, B): Recent keeps a word only when
  // the dictionary found it (AI-only words stay out), and the guides say so
  // rather than "your last 12 lookups". A pick can still ask the Lookup
  // model (REG-312 line 9).
  test('TOOLS-47.4 B the Lookup guides say Recently looked up lists dictionary '
      'lookups', () {
    final en = _prose('website/content/en/tools/lookup.md');
    expect(en, isNot(contains('lists your last 12 lookups')));
    expect(
      en,
      contains(
        '**Recently looked up** card lists your last 12 dictionary lookups',
      ),
    );
    expect(en, contains('only the Lookup model could answer'));
    final zh = _prose('website/content/zh/tools/lookup.md');
    expect(zh, isNot(contains('列出最近 12 次查询；')));
    expect(zh, contains('**最近查询**卡片列出最近 12 次词典查到的单词'));
    expect(zh, contains('只有词典模型能回答的单词不会列出'));
  });
}
