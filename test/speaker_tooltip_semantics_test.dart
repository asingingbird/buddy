import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Every node a screen reader can reach, not descending into merged nodes.
List<SemanticsNode> _nodes(SemanticsNode root) {
  final out = <SemanticsNode>[];
  void visit(SemanticsNode node) {
    out.add(node);
    if (node.mergeAllDescendantsIntoThisNode) return;
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root);
  return out;
}

void main() {
  // REG-247 line 27: a speaker pill's gender and description ("Female · warm,
  // calm") sat on the Tooltip's wrapper node outside the pill's own node, a
  // node TalkBack and VoiceOver never stop on, in view mode and in edit mode.
  // The pill a reader stops on (its button, with the name) must carry it.
  for (final edit in [false, true]) {
    testWidgets('a speaker pill carries its gender and description in '
        '${edit ? 'edit' : 'view'} mode', (tester) async {
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final scope = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(scope.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          SingleChildScrollView(
            child: SpeakersBlock(
              modelId: 'voices',
              initialSpeakers: const [
                Speaker(
                  name: 'Alice',
                  voiceId: 'a',
                  gender: SpeakerGender.female,
                  description: 'warm, calm',
                ),
                Speaker(
                  name: 'Bob',
                  voiceId: 'b',
                  gender: SpeakerGender.male,
                  description: '',
                ),
              ],
              onChanged: (speakers, _) {},
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      final owner = tester.binding.renderViews.first.owner!.semanticsOwner!;

      void expectPills(String mode) {
        for (final (name, tooltip) in const [
          ('Alice', 'Female · warm, calm'),
          ('Bob', 'Male'),
        ]) {
          final carrying = [
            for (final node in _nodes(owner.rootSemanticsNode!))
              if (node.getSemanticsData().tooltip == tooltip)
                node.getSemanticsData(),
          ];
          expect(carrying, hasLength(1), reason: '$mode: $name');
          expect(carrying.single.label, contains(name), reason: '$mode: $name');
          expect(
            carrying.single.flagsCollection.isButton,
            isTrue,
            reason: '$mode: $name',
          );
        }
      }

      if (edit) {
        await tester.tap(findTooltip('Edit speakers'));
        await tester.pumpAndSettle();
      }
      expectPills(edit ? 'edit' : 'view');
      semantics.dispose();
    });
  }
}
