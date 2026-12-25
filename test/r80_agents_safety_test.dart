import 'dart:io';

import 'package:buddy/core/text_cut.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/agent_diff.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const checker = AgentChecker();
  const context = CheckContext(agents: {}, skills: {});
  Map<String, Object?> skill(Map<String, Object?> fields) => {
    'format': 'buddy.skill/2',
    'name': 'Coach',
    ...fields,
  };
  for (final mode in CheckMode.values) {
    test('AGT-48 giant identity characters are refused in $mode', () {
      final giant = 'a${'\u0301' * 2000}';
      for (final key in ['name', 'description', 'avatar']) {
        expect(
          checker
              .check(skill({key: giant}), context, mode)
              .errors
              .any((e) => e.path == key),
          isTrue,
          reason: key,
        );
      }
      expect(
        checker
            .check(skill({'avatar': 'file:${'x' * 100000}'}), context, mode)
            .errors
            .any((e) => e.path == 'avatar'),
        isTrue,
      );
      for (final value in ['e\u0301', '👨🏻‍👩🏻‍👧🏻‍👦🏻']) {
        expect(
          checker
              .check(
                skill({'description': value, 'avatar': value}),
                context,
                mode,
              )
              .ok,
          isTrue,
        );
      }
    });
  }
  test('AGT-49.2 refuses Unicode separators and C0/C1 name controls', () {
    for (final code in [
      for (var i = 0; i < 32; i++) i,
      for (var i = 127; i <= 159; i++) i,
      0x2028,
      0x2029,
    ]) {
      final name = 'Tu${String.fromCharCode(code)}tor';
      for (final doc in [
        skill({'name': name}),
        {
          'format': 'buddy.agent/2',
          'agent': {
            'identity': {'name': name},
          },
        },
      ]) {
        expect(
          checker
              .check(doc, context, CheckMode.import)
              .errors
              .any((e) => e.path.endsWith('name')),
          isTrue,
          reason: '$code',
        );
      }
    }
    expect(
      checker
          .check(skill({'name': '温柔的 Coach 👩‍🏫'}), context, CheckMode.import)
          .ok,
      isTrue,
    );
  });
  test('AGT-48 drawable cuts end before giant clusters and retain emoji', () {
    expect(drawablePrefix('Hi a${'\u0301' * 100000} bye', 50000), 'Hi ');
    expect(drawablePrefix('Hi 👩‍🏫 bye', 8), 'Hi 👩‍🏫');
    expect(avatarGlyph('a${'\u0301' * 100000}'), '');
  });
  testWidgets('AGT-48 saved giant avatar uses the existing initial fallback', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AgentAvatar(
          avatar: 'a${'\u0301' * 100000}',
          name: 'Coach',
          fallback: AppIcons.agent,
        ),
      ),
    );
    expect(find.text('C'), findsOneWidget);
    expect(
      tester
          .widgetList<Text>(find.byType(Text))
          .every((t) => (t.data?.length ?? 0) < 100),
      isTrue,
    );
  });
  testWidgets('AGT-48 a giant diff cluster is never handed to Text', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DiffView(before: 'old', after: 'a${'\u0301' * 100000}'),
      ),
    );
    expect(
      tester
          .widgetList<Text>(find.byType(Text))
          .every((t) => (t.data?.length ?? 0) < 1000),
      isTrue,
    );
    expect(find.text('+ …'), findsOneWidget);
  });
  test('DOC-V05 draft examples match plain activity lines', () {
    final design = File('docs/AGENT_DESIGN.md').readAsStringSync();
    expect(design, contains('Checked draft: OK'));
    expect(design, isNot(contains('Checked draft: ok')));
    expect(design, isNot(contains('Checked draft: 2 problems, fixed')));
    expect(design, contains('compact, plain text lines'));
  });
}
