import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/mcp/buddy_agents_server.dart';
import 'package:flutter_test/flutter_test.dart';

/// HELPER-LISTS A (owner, 2026-12-01): the Workshop helper's agents_list
/// and skills_list find an agent or skill when every word of their query is
/// in its name or description, in any order, ignoring case and accents,
/// through the matcher the Agents and Skills pages use ([ListSearch],
/// XC-73.6 A). Before, the words had to stand together as typed: "email
/// reply" found nothing in "Reply to emails", and the Workshop showed
/// "Looked at: 0 agents". With no words they list everything, as before.
void main() {
  final server = BuddyAgentsServer(
    library: () => const AgentLibrary(
      agents: [
        Agent(
          id: 'reply',
          name: 'Reply to emails',
          surface: AgentSurface.chat,
          description: 'Drafts polite answers.',
        ),
        Agent(
          id: 'cafe',
          name: 'Café guide',
          surface: AgentSurface.chat,
          description: 'Orders coffee in Paris.',
        ),
        Agent(
          id: 'paint',
          name: 'Painter',
          surface: AgentSurface.draw,
          description: 'Paints a red apple.',
        ),
      ],
      skills: [
        Skill(
          id: 'cite',
          name: 'Cite sources',
          description: 'Keeps links to every page read.',
        ),
        Skill(id: 'resume', name: 'Résumé review', description: 'Short notes.'),
        Skill(id: 'tone', name: 'Tone', description: 'Keeps it brief.'),
      ],
    ),
    onPropose: (d) => d.id,
  );

  Future<List<String>> found(String tool, Map<String, Object?> args) async {
    final result = await server.callTool(tool, args);
    final key = tool == 'agents_list' ? 'agents' : 'skills';
    return [
      for (final item in (result.structured! as Map)[key] as List)
        (item as Map)['id'] as String,
    ];
  }

  test('agents_list finds every word, in any order, in the name or '
      'description', () async {
    Future<List<String>> agents(String query) =>
        found('agents_list', {'query': query});
    expect(await agents('email reply'), ['reply']);
    expect(await agents('REPLY Emails'), ['reply']);
    // One word in the name, the other in the description.
    expect(await agents('reply answers'), ['reply']);
    expect(await agents('guide cafe'), ['cafe']);
    expect(await agents('paris CAFE'), ['cafe']);
    expect(await agents('apple red'), ['paint']);
    expect(await agents('email apple'), isEmpty);
    // Every agent when no words are given, as before.
    for (final query in ['', '   ']) {
      expect(await agents(query), ['reply', 'cafe', 'paint']);
    }
    expect(await found('agents_list', {}), ['reply', 'cafe', 'paint']);
  });

  test('skills_list finds every word, in any order, in the name or '
      'description', () async {
    Future<List<String>> skills(String query) =>
        found('skills_list', {'query': query});
    expect(await skills('sources cite'), ['cite']);
    expect(await skills('page links'), ['cite']);
    expect(await skills('review resume'), ['resume']);
    expect(await skills('short résumé'), ['resume']);
    expect(await skills('cite review'), isEmpty);
    for (final query in ['', '   ']) {
      expect(await skills(query), ['cite', 'resume', 'tone']);
    }
    expect(await found('skills_list', {}), ['cite', 'resume', 'tone']);
  });
}
