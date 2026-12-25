import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// REG-263.33 B (owner, 2026-11-15): in Chinese a Chat conversation is
/// 对话 (DESIGN.md §3), in the seven MCP texts and in the older new-chat
/// tooltip, Backup's chat history and the MCP data notice: 17 strings. 聊天
/// stays the Chat screen's own name; Draw's 画图记录 and Call's 通话记录 stay.
void main() {
  final zh = lookupAppLocalizations(const Locale('zh'));

  // mcpSettingsOffNote went with the Settings server switch (owner,
  // 2026-11-16, request 29).
  test('the texts say 对话, never 聊天', () {
    final texts = {
      'mcpSettingsIntro': zh.mcpSettingsIntro,
      'mcpSettingsContactNote': zh.mcpSettingsContactNote,
      'mcpSettingsReviewBody': zh.mcpSettingsReviewBody,
      'mcpAgentServerMissing': zh.mcpAgentServerMissing,
      'mcpApprovalOutsideNote': zh.mcpApprovalOutsideNote,
      'mcpApprovalOpenNote': zh.mcpApprovalOpenNote,
      'chatNewChat': zh.chatNewChat,
      'backupChatHistory': zh.backupChatHistory,
      'backupExportingChat': zh.backupExportingChat(1, 3),
      'backupRestoringChat': zh.backupRestoringChat(1, 3),
      'backupMergeDescription': zh.backupMergeDescription,
      'backupReplaceDescription': zh.backupReplaceDescription,
      'backupSkipped': zh.backupSkipped(2),
      'backupRestoredChats': zh.backupRestoredChats(2),
      'mcpSettingsDataNotice': zh.mcpSettingsDataNotice(
        'mcp.context7.com',
        'Upstash',
      ),
      'mcpSettingsDataNoticeCustom': zh.mcpSettingsDataNoticeCustom(
        'example.com',
      ),
      // Added today with the approval policies (coordinator, 2026-11-15).
      'mcpSettingsApprovalAskWhenRiskyHint':
          zh.mcpSettingsApprovalAskWhenRiskyHint,
      'mcpSettingsApprovalAlwaysAllowHint':
          zh.mcpSettingsApprovalAlwaysAllowHint,
    };
    expect(texts, hasLength(18));
    for (final MapEntry(:key, :value) in texts.entries) {
      // Word joiners keep a word on one line in some of them.
      final plain = value.replaceAll('\u2060', '');
      expect(plain, contains('对话'), reason: key);
      expect(plain, isNot(contains('聊天')), reason: key);
    }
  });

  test('the words as the card gives them', () {
    expect(zh.chatNewChat, '新建对话');
    expect(zh.backupChatHistory, '对话记录');
    expect(zh.backupExportingChat(1, 3), '正在导出对话记录 1/3…');
    expect(zh.backupRestoringChat(1, 3), '正在恢复对话记录 1/3…');
    expect(zh.backupSkipped(2), '已跳过 2 条重复对话记录');
    expect(zh.backupRestoredChats(2), '已恢复 2 条对话记录');
    expect(zh.mcpAgentServerMissing, '此设备上没有设置这个 MCP 服务器，对话会忽略它。');
    // After what an MCP server is (owner, 2026-11-16, REG-267 line 16).
    expect(zh.mcpSettingsIntro, contains('在对话的“MCP 服务器”中打开服务器后，该对话才会使用它。'));
    expect(zh.mcpSettingsDataNoticeCustom('example.com'), contains('部分对话内容'));
  });

  test('Draw\'s and Call\'s history and the Chat screen keep their names', () {
    expect(zh.backupDrawHistory, '画图记录');
    expect(zh.backupCallHistory, '通话记录');
    expect(zh.navChat, '聊天');
  });
}
