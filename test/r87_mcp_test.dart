// Round 87: the owner's UNDO-AI.2 A (2026-11-20). buddy.agents gains
// item_delete_propose, which hands the Workshop a proposal to delete one of
// the user's agents or skills; nothing is deleted until the user applies it.
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const coach = Agent(id: 'a1', name: 'Coach', surface: AgentSurface.chat);
  const drills = Skill(id: 's1', name: 'Drills', instructions: 'Drill.');

  BuddyAgentsServer server(List<ProposalDraft> filed) => BuddyAgentsServer(
    library: () => const AgentLibrary(agents: [coach], skills: [drills]),
    onPropose: (d) {
      filed.add(d);
      return d.id;
    },
  );

  test('item_delete_propose is listed beside document_propose', () async {
    final s = server([]);
    final names = [for (final t in s.tools) t.name];
    expect(names, containsAll(['document_propose', 'item_delete_propose']));
    final tool = s.tools.singleWhere((t) => t.name == 'item_delete_propose');
    expect((tool.inputSchema['required']! as List), ['type', 'id']);
    await s.close();
  });

  test(
    'it files a deletion proposal naming the item, and saves nothing',
    () async {
      final filed = <ProposalDraft>[];
      final s = server(filed);
      final agent = await s.callTool('item_delete_propose', {
        'type': 'agent',
        'id': 'a1',
      });
      expect(agent.isError, isFalse);
      expect((agent.structured! as Map)['proposed'], isTrue);
      final skill = await s.callTool('item_delete_propose', {
        'type': 'skill',
        'id': 's1',
        'summary': 'Undo: made by my last reply',
      });
      expect(skill.isError, isFalse);
      expect(filed, hasLength(2));
      final a = ProposalPart(
        id: filed.first.id,
        document: filed.first.document,
        summary: filed.first.summary,
      );
      expect(a.deletion, (type: 'agent', id: 'a1'));
      expect(filed.first.document['name'], 'Coach');
      expect(filed.first.summary, 'Delete Coach');
      expect(filed.last.document['format'], ProposalPart.deletionFormat);
      expect(filed.last.summary, 'Undo: made by my last reply');
      await s.close();
    },
  );

  test('it refuses an unknown item or type', () async {
    final filed = <ProposalDraft>[];
    final s = server(filed);
    final missing = await s.callTool('item_delete_propose', {
      'type': 'agent',
      'id': 'nope',
    });
    expect(missing.isError, isTrue);
    expect(missing.asText, contains('No agent with id "nope"'));
    final wrong = await s.callTool('item_delete_propose', {
      'type': 'server',
      'id': 'a1',
    });
    expect(wrong.isError, isTrue);
    expect(filed, isEmpty);
    await s.close();
  });

  test('a stored proposal that edits or creates is no deletion', () {
    const edit = ProposalPart(
      id: 'p1',
      document: {
        'format': 'buddy.agent/2',
        'agent': {'id': 'a1'},
      },
      summary: 'Edit',
    );
    expect(edit.deletion, isNull);
    const damaged = ProposalPart(
      id: 'p2',
      document: {'format': ProposalPart.deletionFormat, 'type': 'agent'},
      summary: 'Delete',
    );
    expect(damaged.deletion, isNull);
  });
}
