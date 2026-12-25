import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The twenty-fourth review's guide lines (2026-11-30): each guide says what
// the app does now.

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

void main() {
  test('DOC-AB27 Draw and Translate say a copied file that is no picture '
      'pastes its name on a Mac and Linux when copied on its own', () {
    // Draw's prompt and Translate's blank card take only pictures; with no
    // picture among the copied files they paste the clipboard's text (the
    // names), which Explorer doesn't put (REG-318, PASTE-TXT B).
    final paste = File('lib/ui/widgets/picture_paste.dart').readAsStringSync();
    expect(paste, contains('PasteTextIntent(SelectionChangedCause.keyboard)'));
    for (final page in ['draw', 'translate']) {
      final en = _prose('website/content/en/tools/$page.md');
      expect(
        en,
        isNot(contains('other copied files and folders are left out.')),
        reason: page,
      );
      expect(
        en,
        contains(
          'their names paste as text on a Mac and Linux'
          '${page == 'draw' ? ',' : ''} and nothing pastes on Windows.',
        ),
        reason: page,
      );
      expect(en, contains('left out with one temporary warning'));
      final zh = _prose('website/content/zh/tools/$page.md');
      expect(zh, isNot(contains('复制的其他文件和文件夹会被忽略。')), reason: page);
      expect(
        zh,
        contains('在 Mac 和 Linux 上会按文字粘贴它们的名称，在 Windows 上则不会粘贴任何内容。'),
        reason: page,
      );
      expect(zh, contains('会被忽略，并显示一条临时警告'), reason: page);
    }
  });

  group('DOC-AB28 four Chinese guide slips', () {
    test('Remove key: Buddy reaches a LAN server over plain HTTP, not the '
        'other way round', () {
      final zh = _prose('website/content/zh/providers.md');
      expect(zh, isNot(contains('局域网里的服务器可对它使用明文 HTTP')));
      expect(zh, contains('它的服务器在局域网中时，可以通过明文 HTTP 连接。'));
      final en = _prose('website/content/en/providers.md');
      expect(en, isNot(contains('which a server on your local network can')));
      expect(
        en,
        contains(
          'so Buddy can reach its server over plain HTTP when that server '
          'is on your local network.',
        ),
      );
    });

    test('restore review: the search override details are a sentence of '
        'their own, as in English', () {
      final zh = _prose('website/content/zh/settings/backup.md');
      expect(zh, isNot(contains('并保留搜索覆盖设置详情')));
      expect(zh, contains('只显示传入的**接口地址**。搜索覆盖设置的详情仍然显示。'));
      expect(
        _prose('website/content/en/settings/backup.md'),
        contains('the incoming **Address**. Search override details remain'),
      );
    });

    test('the Agents guide links Draw\'s options in both languages', () {
      final enAgents = _prose('website/content/en/tools/agents.md');
      final zhAgents = _prose('website/content/zh/tools/agents.md');
      expect(enAgents, contains('[Draw › Options](draw.md#options)'));
      expect(zhAgents, contains('[画图 › 选项](draw.md#options)'));
      // The English heading's own slug is "options"; the Chinese needs it
      // given.
      expect(
        File('website/content/en/tools/draw.md').readAsLinesSync(),
        contains('## Options'),
      );
      expect(
        File('website/content/zh/tools/draw.md').readAsLinesSync(),
        contains('## 选项 { #options }'),
      );
    });

    test('window sizes in 像素, as the other Chinese sizes are', () {
      final zh = _prose('website/content/zh/getting-started.md');
      expect(zh, isNot(matches(RegExp(r'\d px'))));
      expect(zh, contains('至少 320 像素宽的窗口'));
      expect(zh, contains('400 像素高'));
      expect(zh, contains('296 像素'));
    });
  });

  test('DOC-AB29 the Draw guides don\'t promise a mask keeps the model to '
      'what you painted', () {
    // OpenAI's image guide: "Masking with GPT Image is entirely
    // prompt-based" and "The model uses the mask as guidance, but may not
    // follow its exact shape with complete precision."
    final en = _prose('website/content/en/tools/draw.md');
    expect(en, isNot(contains('the model changes only what you painted')));
    expect(
      en,
      contains(
        '**Mask** paints the area to edit; the model takes it as a guide and '
        'keeps most of the rest as it was.',
      ),
    );
    final zh = _prose('website/content/zh/tools/draw.md');
    expect(zh, isNot(contains('模型只会修改你涂过的部分')));
    expect(zh, contains('**蒙版**用于涂出要编辑的区域；模型以此为参考，其余部分大多保持原样。'));
  });

  test('DOC-AB36 the Backup guides say Change file… ends a shared backup\'s '
      'return after Android ends Buddy (SHARED-BACKUP-CHANGE A)', () {
    // Picking another file answers the shared one at once.
    final screen = File(
      'lib/features/settings/backup/backup_restore_screen.dart',
    ).readAsStringSync();
    expect(screen, contains('answerIncomingFile(widget.filePath);'));
    final en = _prose('website/content/en/settings/backup.md');
    expect(
      en,
      contains(
        'before you restore that file, pick another with **Change file…** '
        'or leave its Restore page, reopening Buddy opens the page again '
        'with the same file. Once you\'ve picked another, the shared file '
        'doesn\'t come back',
      ),
    );
    final zh = _prose('website/content/zh/settings/backup.md');
    expect(
      zh,
      contains(
        '如果在恢复该文件、用**更换文件…**选择其他文件或离开其恢复页之前，'
        '手机在后台关闭了 Buddy',
      ),
    );
    expect(zh, contains('用**更换文件…**选择其他文件后，分享的文件不会再回来'));
  });

  test('DOC-AB37 the guides for a key-less server on the local network name '
      'Local Network access on an iPhone, iPad or Mac', () {
    // The system asks: both apps declare NSLocalNetworkUsageDescription.
    for (final plist in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
      expect(
        File(plist).readAsStringSync(),
        contains('NSLocalNetworkUsageDescription'),
        reason: plist,
      );
    }
    for (final page in ['getting-started.md', 'providers.md']) {
      final en = _prose('website/content/en/$page');
      expect(
        en,
        contains(
          'also needs Buddy\'s Local Network access: allow it when Buddy '
          'asks, or later in the iPhone\'s Settings → Privacy & Security → '
          'Local Network (on a Mac, System Settings → Privacy & Security → '
          'Local Network). Without it, Buddy can\'t reach the server.',
        ),
        reason: page,
      );
      final zh = _prose('website/content/zh/$page');
      expect(
        zh,
        contains(
          '还需要“本地网络”权限：Buddy 询问时选择允许，或之后在 iPhone 的“设置 → '
          '隐私与安全性 → 本地网络”中开启（Mac 上为“系统设置 → 隐私与安全性 → 本地网络”）。'
          '否则 Buddy 无法连接该服务',
        ),
        reason: page,
      );
    }
    // Beside the LAN address each page gives.
    final start = _prose('website/content/en/getting-started.md');
    expect(
      start.indexOf('Local Network access'),
      greaterThan(start.indexOf('http://192.168.1.10:11434/v1')),
    );
  });

  test('DOC-AB46 the Workshop guide gives the plain-HTTP LAN rule as the MCP '
      'servers guide does: Authentication None, not signed in', () {
    final workshop = _prose('website/content/en/tools/workshop.md');
    expect(workshop, isNot(contains('signed in with no key')));
    expect(
      workshop,
      contains(
        'at an `http://localhost` address, or, with **Authentication** set '
        'to **None**, at a plain `http://` address on your local network',
      ),
    );
    expect(
      _prose('website/content/en/settings/mcp-servers.md'),
      contains('with **Authentication** set to **None**'),
    );
  });
}
