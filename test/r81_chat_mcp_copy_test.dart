import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test(
    'CHAT-47.1 names size and count limits for one and many omissions',
    () async {
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      final zh = await AppLocalizations.delegate.load(const Locale('zh'));
      const small = ToolImage(
        data:
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a3ioAAAAASUVORK5CYII=',
        mime: 'image/png',
      );
      final fifth = ToolStep.of(
        serverId: 's',
        server: 'S',
        tool: 'pictures',
        ok: true,
        images: List.filled(5, small),
      );
      final oversized = ToolStep.of(
        serverId: 's',
        server: 'S',
        tool: 'pictures',
        ok: true,
        images: List.filled(
          2,
          ToolImage(
            data: 'A' * (ToolStep.maxImageChars + 1),
            mime: 'image/png',
          ),
        ),
      );
      expect(fifth.images.length, 4);
      expect(fifth.imagesLeftOut, 1);
      expect(oversized.imagesLeftOut, 2);
      expect(
        en.mcpStepImagesLeftOut(fifth.imagesLeftOut),
        '1 image wasn’t kept: too large or past the four-image limit.',
      );
      expect(
        en.mcpStepImagesLeftOut(oversized.imagesLeftOut),
        '2 images weren’t kept: too large or past the four-image limit.',
      );
      for (final count in [1, 2]) {
        expect(zh.mcpStepImagesLeftOut(count), '有 $count 张图片未保留：太大或超出四张图片的限制。');
      }
      expect(ToolStep.fromJson(fifth.toJson())!.imagesLeftOut, 1);
    },
  );

  test('CHAT-47.2 shared tool warning uses singular and plural', () async {
    final en = await AppLocalizations.delegate.load(const Locale('en'));
    final zh = await AppLocalizations.delegate.load(const Locale('zh'));
    expect(en.mcpChatToolCap(41, 40, 1), contains('so 1 was left out.'));
    expect(en.mcpChatToolCap(42, 40, 2), contains('so 2 were left out.'));
    expect(
      zh.mcpChatToolCap(41, 40, 1),
      '此对话的 MCP 服务器提供 41 个工具。Buddy 每条消息最多发送 40 个，因此有 1 个未发送。请在“设置 → MCP 服务器”中关闭一些工具。',
    );
  });
}
