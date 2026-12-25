import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/mcp/mcp_client.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/tail_kept_text.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test('REG-284.3 model output matches image eligibility', () {
    String png(int w, int h) {
      final bytes = Uint8List(24);
      bytes.setAll(0, [137, 80, 78, 71, 13, 10, 26, 10]);
      bytes.setAll(12, [73, 72, 68, 82]);
      ByteData.sublistView(bytes).setUint32(16, w);
      ByteData.sublistView(bytes).setUint32(20, h);
      return base64Encode(bytes);
    }

    for (final entry in [
      ('image/svg+xml', base64Encode(utf8.encode('<svg/>')), false),
      ('image/png', png(4097, 4096), false),
      ('image/png', png(16, 16), true),
      ('image/png', 'invalid!', false),
    ]) {
      final result = McpClient.mapToolCallResult({
        'content': [
          {'type': 'image', 'mimeType': entry.$1, 'data': entry.$2},
        ],
      });
      expect(
        result.asText,
        '[Image: ${entry.$1}, ${entry.$3 ? 'shown' : 'not shown'} to the user]',
      );
    }
  });

  test('SET-42 Chinese catalogue uses established terms', () {
    final values =
        (jsonDecode(File('lib/l10n/app_zh.arb').readAsStringSync()) as Map)
            .entries
            .where((e) => !e.key.toString().startsWith('@'))
            .map((e) => e.value.toString());
    expect(values.any((s) => s.contains('点按') || s.contains('端点')), isFalse);
  });

  test('AGT-47.1 import and workshop reject multi-character avatars only', () {
    const checker = AgentChecker();
    const context = CheckContext(skills: {}, agents: {});
    Map<String, Object?> doc(String avatar) => {
      'format': 'buddy.skill/2',
      'name': 'Coach',
      'avatar': avatar,
      'instructions': 'Be helpful.',
    };
    for (final mode in [CheckMode.import, CheckMode.workshop]) {
      for (final value in ['Tutor', 'A' * 2000]) {
        expect(
          checker
              .check(doc(value), context, mode)
              .errors
              .any((e) => e.message == 'One emoji or character, or none.'),
          isTrue,
        );
      }
      for (final value in ['', '👩‍🏫', 'e\u0301', 'file:x']) {
        expect(
          checker
              .check(doc(value), context, mode)
              .errors
              .any((e) => e.message == 'One emoji or character, or none.'),
          isFalse,
        );
      }
    }
    expect(
      checker
          .check(doc('Tutor'), context, CheckMode.editor)
          .errors
          .any((e) => e.message == 'One emoji or character, or none.'),
      isFalse,
    );
  });

  testWidgets('AGT-47.1 saved long avatar draws its first glyph', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: AgentAvatar(
          avatar: 'Tutor',
          name: 'Coach',
          fallback: AppIcons.mcpServers,
        ),
      ),
    );
    expect(find.text('T'), findsOneWidget);
    expect(find.text('Tutor'), findsNothing);
  });

  test('AGT-47.12 separator glues dot to lead', () {
    expect(
      const TailKeptText(lead: 'Description', tail: 'Any model').separator,
      '\u00a0· ',
    );
  });
}
