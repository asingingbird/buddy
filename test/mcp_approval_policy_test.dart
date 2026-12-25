import 'package:buddy/domain/llm/llm.dart' show ToolApprovalPolicy;
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A tool's Approval picker in Settings (owner, 2026-11-15): Always ask, Ask
/// when risky and Always allow, each said under the row while chosen.
void main() {
  final tool = McpToolInfo(
    name: 'query-docs',
    title: 'Query Documentation',
    description: 'Looks up library documentation.',
    inputSchema: const {'type': 'object'},
  );

  /// The tool row, keeping what [McpToolTile.onChanged] chooses.
  Future<List<ToolApprovalPolicy>> pumpTile(
    WidgetTester tester, {
    required Locale locale,
    ToolApprovalPolicy approval = ToolApprovalPolicy.alwaysAsk,
    bool reviewedReadOnly = false,
  }) async {
    final chosen = <ToolApprovalPolicy>[];
    var policy = tool.policy(on: true, approval: approval);
    await tester.pumpWidget(
      l10nHost(
        StatefulBuilder(
          builder: (context, setState) => ListView(
            children: [
              McpToolTile(
                tool: tool,
                policy: policy,
                reviewedReadOnly: reviewedReadOnly,
                onChanged: (p) => setState(() {
                  chosen.add(p.approval);
                  policy = p;
                }),
              ),
            ],
          ),
        ),
        locale: locale,
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    return chosen;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final labels = {
      ToolApprovalPolicy.alwaysAsk: l10n.mcpSettingsApprovalAlwaysAsk,
      ToolApprovalPolicy.askWhenRisky: l10n.mcpSettingsApprovalAskWhenRisky,
      ToolApprovalPolicy.alwaysAllow: l10n.mcpSettingsApprovalAlwaysAllow,
    };
    final hints = {
      ToolApprovalPolicy.askWhenRisky: l10n.mcpSettingsApprovalAskWhenRiskyHint,
      ToolApprovalPolicy.alwaysAllow: l10n.mcpSettingsApprovalAlwaysAllowHint,
    };

    testWidgets('the picker offers the three policies, each with its line '
        'once chosen ($locale)', (tester) async {
      final chosen = await pumpTile(tester, locale: locale);
      expect(find.text(labels[ToolApprovalPolicy.alwaysAsk]!), findsOne);
      for (final hint in hints.values) {
        expect(find.text(hint), findsNothing, reason: 'Always ask has none');
      }

      for (final policy in [
        ToolApprovalPolicy.askWhenRisky,
        ToolApprovalPolicy.alwaysAllow,
        ToolApprovalPolicy.alwaysAsk,
      ]) {
        final before = chosen.isEmpty
            ? ToolApprovalPolicy.alwaysAsk
            : chosen.last;
        await tester.tap(find.byType(MenuPickerField<ToolApprovalPolicy>));
        await tester.pumpAndSettle();
        // The pill's own label, and a row for each of the three.
        for (final MapEntry(:key, :value) in labels.entries) {
          expect(
            find.text(value),
            findsNWidgets(key == before ? 2 : 1),
            reason: value,
          );
        }
        await tester.tap(find.text(labels[policy]!).last);
        await tester.pumpAndSettle();
        expect(chosen.last, policy);
        for (final MapEntry(:key, :value) in hints.entries) {
          expect(
            find.text(value),
            key == policy ? findsOne : findsNothing,
            reason: '$policy shows ${key == policy ? '' : 'no '}$key line',
          );
        }
      }
      expect(chosen, [
        ToolApprovalPolicy.askWhenRisky,
        ToolApprovalPolicy.alwaysAllow,
        ToolApprovalPolicy.alwaysAsk,
      ]);
    });

    testWidgets('a reviewed read-only tool says so under the chosen line '
        '($locale)', (tester) async {
      await pumpTile(
        tester,
        locale: locale,
        approval: ToolApprovalPolicy.alwaysAllow,
        reviewedReadOnly: true,
      );
      expect(find.text(labels[ToolApprovalPolicy.alwaysAllow]!), findsOne);
      expect(
        find.text(
          '${hints[ToolApprovalPolicy.alwaysAllow]}\n'
          '${l10n.mcpSettingsReviewedReadOnly}',
        ),
        findsOne,
      );
    });
  }

  test('the wording names the three policies in both languages', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(
      [
        en.mcpSettingsApprovalAlwaysAsk,
        en.mcpSettingsApprovalAskWhenRisky,
        en.mcpSettingsApprovalAlwaysAllow,
        en.mcpApprovalAllowForReply,
      ],
      ['Always ask', 'Ask when risky', 'Always allow', 'Allow for this reply'],
    );
    expect(
      [
        zh.mcpSettingsApprovalAlwaysAsk,
        zh.mcpSettingsApprovalAskWhenRisky,
        zh.mcpSettingsApprovalAlwaysAllow,
        zh.mcpApprovalAllowForReply,
      ],
      ['始终询问', '有风险时询问', '始终允许', '本次回复中允许'],
    );
    // "The chat", and no sentence about reviewed tools: a reviewed tool has
    // its own line (owner, 2026-11-16, REG-267 line 17 A).
    // And the Custom-server case (owner, 2026-11-18, REG-276.7 A), and an
    // attached file (owner, 2026-11-25, SET-48 A).
    expect(
      en.mcpSettingsApprovalAskWhenRiskyHint,
      'Runs without asking until the chat reads a web page, a search result, '
      "a tool's output or an attached file; then asks first. While another "
      "Custom server's tools are on, it asks from the first message.",
    );
    expect(
      en.mcpSettingsApprovalAlwaysAllowHint,
      'Runs without asking, even after the chat reads outside content.',
    );
    // The owner's words; word joiners keep each word on one line.
    expect(
      zh.mcpSettingsApprovalAskWhenRiskyHint.replaceAll('\u2060', ''),
      '在对话读取网页、搜索结果、工具输出或附件之前不询问；之后会先询问。'
      '开着其他自定义服务器的工具时，从第一条消息起就会询问。',
    );
    expect(
      zh.mcpSettingsApprovalAlwaysAllowHint.replaceAll('\u2060', ''),
      '运行前不询问，即使对话已读取外部内容。',
    );
    for (final l10n in [en, zh]) {
      for (final text in [l10n.mcpSettingsIntro, l10n.mcpChatToolsHint]) {
        for (final name in [
          l10n.mcpSettingsApprovalAlwaysAsk,
          l10n.mcpSettingsApprovalAskWhenRisky,
          l10n.mcpSettingsApprovalAlwaysAllow,
        ]) {
          expect(text, contains(name));
        }
        expect(text, isNot(contains('Allow automatically')));
        expect(text, isNot(contains('自动允许')));
      }
    }
  });
}
