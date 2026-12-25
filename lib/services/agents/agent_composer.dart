import '../../data/repos/agent_repo.dart';

/// Builds the one leading system message an agent sends: its instructions,
/// then every skill it has, in the order they were added.
///
/// Text is inserted exactly as written. Buddy adds only its own headings
/// ("# Skills", one "## name" per skill) and
/// never rewrites the user's Markdown. Nothing is shortened: a request that
/// does not fit the model is the provider's to reject (design §4.4).
abstract final class AgentComposer {
  static const skillsHeading = '# Skills';

  /// The composed system text, or an empty string when the agent has no
  /// instructions and no non-empty skills (then no system message is sent).
  static String systemText(Agent agent, List<Skill> skills) =>
      compose(agent.instruction, skills);

  /// [instructions] (an agent's, the Workshop helper's, or none), then
  /// [skills] under "# Skills" in the given order: what Chat sends with the
  /// skills chosen for it (design §4.2). Empty when both are empty.
  static String compose(String instructions, List<Skill> skills) {
    final lead = instructions.trim();
    final sections = <String>[];
    for (final skill in skills) {
      final section = skillSection(skill);
      if (section.isNotEmpty) sections.add(section);
    }
    final out = StringBuffer();
    if (lead.isNotEmpty) out.write(lead);
    if (sections.isNotEmpty) {
      if (out.isNotEmpty) out.write('\n\n');
      out.write(skillsHeading);
      for (final s in sections) {
        out
          ..write('\n\n')
          ..write(s);
      }
    }
    return out.toString();
  }

  /// One skill's Markdown, under its name. Empty skills contribute no block.
  static String skillSection(Skill skill) {
    final instructions = skill.instructions.trim();
    if (instructions.isEmpty) return '';
    return '## ${skill.name.trim()}\n$instructions';
  }

  /// The skills of [agent] resolved against [library], in the agent's order.
  /// Ids that no longer name a skill are skipped.
  static List<Skill> skillsOf(Agent agent, Map<String, Skill> library) => [
    for (final id in agent.skillIds)
      if (library[id] != null) library[id]!,
  ];
}

/// A rough token count for size hints only. There is no tokenizer outside the
/// model, so this is an estimate, and it is only ever shown, never used to cut
/// anything: about 4 characters per token for Latin text, and 1 per CJK
/// character, which is what common BPE vocabularies average.
abstract final class TokenEstimate {
  static int of(String text) {
    if (text.isEmpty) return 0;
    var cjk = 0;
    var other = 0;
    for (final rune in text.runes) {
      if (_isWide(rune)) {
        cjk++;
      } else {
        other++;
      }
    }
    return cjk + (other / 4).ceil();
  }

  static bool _isWide(int r) =>
      (r >= 0x3040 && r <= 0x30FF) || // kana
      (r >= 0x3400 && r <= 0x4DBF) || // CJK ext A
      (r >= 0x4E00 && r <= 0x9FFF) || // CJK unified
      (r >= 0xAC00 && r <= 0xD7AF) || // Hangul
      (r >= 0xF900 && r <= 0xFAFF) || // CJK compatibility
      (r >= 0x20000 && r <= 0x2FA1F); // CJK ext B+
}
