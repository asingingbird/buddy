import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:flutter_test/flutter_test.dart';

// The owner's answers to the twentieth review's data cards (2026-11-24):
// the policy and the guides say what the app now does.

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

void main() {
  test('DATA-55 line 2 the public pages leave the earlier buddy.sqlite '
      'to the developer docs', () {
    // Buddy was never released with buddy.sqlite: the hold while one sits in
    // the folder matters to a developer's folder only, so the policy and the
    // website don't describe it (owner, 2026-11-23: the website describes no
    // development builds); ARCHITECTURE.md does.
    for (final page in [
      'PRIVACY.md',
      'website/content/en/privacy.md',
      'website/content/zh/privacy.md',
    ]) {
      expect(_prose(page), isNot(contains('buddy.sqlite')), reason: page);
    }
    expect(
      _prose('docs/ARCHITECTURE.md'),
      contains('No held file is deleted while a `buddy.sqlite`'),
    );
  });

  test('REG-306 no backup carries the notes of Incognito pictures', () {
    // They name pictures of a chat that is never saved.
    expect(SettingsRepo.isBackedUp(AttachmentStore.incognitoKey), isFalse);
  });

  test('REG-306 the Chat guides say when Incognito photos are deleted', () {
    expect(
      _prose('website/content/en/tools/chat.md'),
      contains(
        'Photos and files you send in it are deleted from the device when '
        'you leave the chat, or the next time Buddy starts if it closed first.',
      ),
    );
    expect(
      _prose('website/content/zh/tools/chat.md'),
      contains('在其中发送的照片和文件会在你离开这段对话时从设备上删除；如果 Buddy 先关闭了，则在下次启动时删除。'),
    );
  });

  test('DRAW-39 the Draw guides quote the lost-picture refusals', () {
    final en = _prose('website/content/en/tools/draw.md');
    final zh = _prose('website/content/zh/tools/draw.md');
    final l10nEn = File('lib/l10n/app_en.arb').readAsStringSync();
    final l10nZh = File('lib/l10n/app_zh.arb').readAsStringSync();
    for (final (guide, arb, sentences) in [
      (
        en,
        l10nEn,
        [
          // Worded to say how (owner, 2026-11-27, DRAW-42 A's note).
          "This edit's reference image is no longer available. Tap the "
              'missing picture to add it again, then tap Retry.',
          "This edit's mask is no longer available. Tap Insert under the "
              'prompt, add the picture with +, paint the mask, then tap '
              'Generate.',
        ],
      ),
      (
        zh,
        l10nZh,
        [
          '这次编辑的参考图片已不可用。请点击缺失的图片重新添加，再点击“重试”。',
          '这次编辑的蒙版已不可用。请点击提示词下方的“插入”，用 + 添加图片并绘制蒙版，再点击“生成”。',
        ],
      ),
    ]) {
      for (final sentence in sentences) {
        // Quoted whole in the guide, its own quotes nest as single ones
        // (GB/T 15834, DOC-AA20); the English has none.
        expect(
          guide,
          contains(sentence.replaceAll('“', '‘').replaceAll('”', '’')),
        );
        expect(arb, contains(sentence), reason: 'the app says it too');
      }
    }
  });

  test('CALL-52 line 2 the Call guides say the start warnings show above '
      'the circle and pop up once a run', () {
    final en = _prose('website/content/en/tools/call.md');
    final zh = _prose('website/content/zh/tools/call.md');
    expect(en, isNot(contains('Repeated attempts keep one warning')));
    expect(
      en,
      contains(
        'If Call has no installed voice-input model, it doesn\'t start: it '
        'says “No voice-input model installed. Download a free on-device '
        'model to start.” above the circle',
      ),
    );
    expect(
      en,
      contains(
        'it says Kokoro\'s English-only sentence above the circle, where the '
        'underlined **Settings → Voice & speech** opens Voice & speech, and '
        'pops it up as a notification only the first time in each run of '
        'Buddy.',
      ),
    );
    expect(zh, contains('通话没有安装语音输入模型时不会开始，而是在圆圈上方显示'));
    expect(zh, contains('这条警告在每次运行 Buddy 时只在第一次弹出通知'));
  });
}
