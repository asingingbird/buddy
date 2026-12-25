import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The twenty-third review's guide wording lines (2026-11-28): the guides
// name what the app shows, say each thing where a user looks for it, and
// write Chinese punctuation as GB/T 15834 does.

String _read(String path) => File(path).readAsStringSync();

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) => _read(path).replaceAll(RegExp(r'\s+'), ' ');

/// [text] from [start] up to (not including) [end].
String _between(String text, String start, String end) {
  final from = text.indexOf(start);
  expect(from, greaterThanOrEqualTo(0), reason: 'no "$start"');
  final to = text.indexOf(end, from + start.length);
  expect(to, greaterThan(from), reason: 'no "$end" after "$start"');
  return text.substring(from, to);
}

/// The guides of [language], each by its path.
Map<String, String> _guides(String language) => {
  for (final file in Directory(
    'website/content/$language',
  ).listSync(recursive: true).whereType<File>())
    if (file.path.endsWith('.md')) file.path: file.readAsStringSync(),
};

/// The app's [key] in [language].
String _catalog(String language, String key) =>
    (jsonDecode(_read('lib/l10n/app_$language.arb')) as Map)[key] as String;

void main() {
  test('DOC-AA18 the Chat guides name the code block\'s Copy and Save', () {
    final en = _prose('website/content/en/tools/chat.md');
    final zh = _prose('website/content/zh/tools/chat.md');
    // The header's buttons are CopyButton and SaveToFileButton, labeled
    // actionCopy and actionSave.
    expect(
      en,
      contains(
        'with **${_catalog('en', 'actionCopy')}** and '
        '**${_catalog('en', 'actionSave')}** actions. Save names the file',
      ),
    );
    expect(
      zh,
      contains(
        '以及**${_catalog('zh', 'actionCopy')}**和'
        '**${_catalog('zh', 'actionSave')}**操作。保存时',
      ),
    );
    expect(en, isNot(contains('**Download** actions')));
    expect(zh, isNot(contains('**下载**操作')));
    expect(
      _prose('lib/ui/widgets/app_markdown.dart'),
      contains('/// Copy and Save for a code block'),
    );
  });

  group('DOC-AA20 Chinese quotes nest as GB/T 15834 nests them', () {
    test('no “ opens inside an open “', () {
      for (final MapEntry(key: path, value: text) in _guides('zh').entries) {
        for (final (index, line) in text.split('\n').indexed) {
          var depth = 0;
          for (final char in line.split('')) {
            if (char == '“') {
              depth++;
              expect(depth, 1, reason: '$path:${index + 1}');
            } else if (char == '”' && depth > 0) {
              depth--;
            }
          }
        }
      }
    });

    test('a quoted sentence\'s full stop is not doubled', () {
      for (final MapEntry(key: path, value: text) in _guides('zh').entries) {
        expect(text, isNot(contains('。”。')), reason: path);
      }
    });

    test('the quoted messages keep the app\'s words', () {
      for (final (path, key) in [
        ('website/content/zh/settings/backup.md', 'backupShareFailed'),
        ('website/content/zh/tools/call.md', 'callErrorNoModelFreeTalk'),
        ('website/content/zh/tools/draw.md', 'drawRetryMaskMissing'),
      ]) {
        final message = _catalog('zh', key);
        expect(message, contains('“'), reason: key);
        expect(
          _read(path),
          contains('“${message.replaceAll('“', '‘').replaceAll('”', '’')}”'),
          reason: path,
        );
      }
    });
  });

  test('DOC-AA21 the Network guides don\'t say Buddy connects directly '
      'with the proxy off', () {
    final en = _prose('website/content/en/settings/index.md');
    final zh = _read('website/content/zh/settings/index.md');
    // A computer goes through the environment's proxy then.
    expect(en, isNot(contains('With the proxy off, Buddy connects directly')));
    expect(zh, isNot(contains('关闭代理时，Buddy 直接连接')));
    expect(
      en,
      contains(
        'With the proxy off, a phone or tablet connects directly. On a '
        'computer, Buddy goes through the proxy the `http_proxy` and '
        '`https_proxy` environment variables name, if they name one',
      ),
    );
    expect(zh, contains('关闭代理时，手机和平板直接连接；在电脑上，如果环境变量'));
  });

  test('DOC-AA22 the Voice guides name the read-aloud rows by their '
      'titles', () {
    for (final (path, heading) in [
      ('website/content/en/settings/voice.md', '## Read-aloud'),
      ('website/content/zh/settings/voice.md', '## 朗读'),
    ]) {
      final language = path.split('/')[2];
      final text = _read(path);
      // The list under the heading.
      final list = text.substring(text.indexOf(heading)).split('\n\n')[1];
      final rows = RegExp(
        r'^- \*\*(.+?)\*\*',
        multiLine: true,
      ).allMatches(list).map((m) => m[1]);
      expect(rows, [
        _catalog(language, 'settingsVoiceReadAloudModel'),
        _catalog(language, 'callVoice'),
        _catalog(language, 'settingsVoiceSpeakingSpeed'),
      ], reason: path);
    }
  });

  test('DOC-AA23 the Web access guides don\'t give a proxy as the endpoint '
      'override\'s example', () {
    final en = _prose('website/content/en/settings/web-search.md');
    final zh = _read('website/content/zh/settings/web-search.md');
    expect(en, isNot(contains('different address, for example a proxy')));
    expect(zh, isNot(contains('其他地址，例如代理')));
    expect(
      en,
      contains(
        'for example a relay or a copy of the engine\'s API you run '
        'yourself. For a proxy that carries every connection, see '
        '[Settings → Network](index.md#network).',
      ),
    );
    expect(
      zh,
      contains(
        '例如中转服务或你自建的接口。如需让所有连接经过代理，请在'
        '[设置 → 网络](index.md#network)中开启代理。',
      ),
    );
  });

  test('DOC-AA24 page encodings are in Web access\'s Reading pages, not in '
      'Providers', () {
    for (final (language, heading) in [
      ('en', '## Reading pages'),
      ('zh', '## 读取网页'),
    ]) {
      final providers = _read('website/content/$language/providers.md');
      expect(providers, isNot(contains('WHATWG')), reason: language);
      final web = _read('website/content/$language/settings/web-search.md');
      final reading = web.substring(web.indexOf(heading));
      expect(reading, contains('WHATWG'), reason: language);
      expect(reading, contains('Big5'), reason: language);
    }
  });

  test('DOC-AA25 the On-device guide\'s read-aloud part says nothing on '
      'voice input', () {
    for (final (path, voice, readAloud, next) in [
      (
        'website/content/en/on-device.md',
        '### Voice input',
        '### Read-aloud',
        '{ #ocr }',
      ),
      ('website/content/zh/on-device.md', '### 语音输入', '### 朗读', '{ #ocr }'),
    ]) {
      final text = _read(path);
      final read = _between(text, readAloud, next);
      for (final word in [
        'voice input',
        'dictation',
        'Call',
        '语音输入',
        '听写',
        '通话',
      ]) {
        expect(read, isNot(contains(word)), reason: '$path: $word');
      }
      final input = _between(text, voice, readAloud);
      expect(
        input,
        anyOf(
          contains('German voice input pins Qwen3 to German.'),
          contains('德语输入会将 Qwen3 固定为德语。'),
        ),
        reason: path,
      );
    }
  });

  test('DOC-AA26 no guide shows a catalog placeholder', () {
    for (final language in ['en', 'zh']) {
      for (final MapEntry(key: path, value: text) in _guides(
        language,
      ).entries) {
        expect(
          RegExp(r'\{[a-zA-Z]+\}').allMatches(text).map((m) => m[0]),
          isEmpty,
          reason: path,
        );
      }
    }
    expect(
      _prose('website/content/en/on-device.md'),
      contains('**Delete SenseVoice?**'),
    );
    expect(
      _read('website/content/zh/on-device.md'),
      contains('**删除 SenseVoice？**'),
    );
  });

  group('DOC-AA27 four Chinese slips', () {
    test('(1) the agent\'s History is 历史版本', () {
      final history = _catalog('zh', 'agentHistory');
      expect(history, '历史版本');
      final agents = _read('website/content/zh/tools/agents.md');
      expect(agents, contains('在编辑器、$history和工坊中都一样'));
      expect(agents, isNot(contains('历史记录和工坊')));
    });

    test('(2) the Draw guide writes 2048 像素, as the others do', () {
      final draw = _read('website/content/zh/tools/draw.md');
      expect(draw, isNot(contains('2048 px')));
      expect(draw, contains('最长边不超过 2048 像素且不超过 3.75 MB'));
    });

    test('(3) the lost-picture heading reads as the page\'s others do', () {
      expect(
        _read('website/content/zh/troubleshooting.md'),
        contains(
          '**提示“${_catalog('zh', 'translateImageMissing')}”或'
          '“${_catalog('zh', 'drawImageMissing')}”。**Buddy 数据目录中',
        ),
      );
    });

    test('(4) Undo\'s condition comes before it, not in a second '
        'parenthesis', () {
      final workshop = _read('website/content/zh/tools/workshop.md');
      expect(workshop, isNot(contains('）（')));
      expect(
        workshop,
        contains('- 在你没有应用该回复中任何内容时，**撤销**会先询问（**撤销这一轮？**），确认后'),
      );
    });
  });
}
