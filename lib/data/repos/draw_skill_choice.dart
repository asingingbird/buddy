import 'dart:convert';

import 'skill_choice.dart';

/// Draw's one skills choice as the settings keep it (AGENT_DESIGN §4.1): the
/// [SkillChoice] and the id of the Draw agent it follows, under [key].
class DrawSkillChoice {
  const DrawSkillChoice(this.skills, this.agentId);

  /// The settings key, beside `draw.agentId`.
  static const key = 'draw.skills';

  final SkillChoice skills;
  final String? agentId;

  /// The stored form: `{"agentId": ..., "skills": <SkillChoice JSON>}`.
  String toJson() =>
      jsonEncode({'agentId': agentId, 'skills': jsonDecode(skills.toJson())});

  /// [toJson]'s value, or null for none or an unreadable one.
  static DrawSkillChoice? fromJson(String? raw) {
    if (raw == null) return null;
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return null;
      final skills = SkillChoice.fromJson(jsonEncode(map['skills']));
      if (skills == null) return null;
      final agentId = map['agentId'];
      return DrawSkillChoice(skills, agentId is String ? agentId : null);
    } on FormatException {
      return null;
    }
  }

  /// [raw] with its skill ids mapped through [ids] (a restore that gave
  /// skills new ids), or [raw] itself when it can't be read.
  static String remapped(String raw, Map<String, String> ids) {
    final choice = fromJson(raw);
    if (choice == null) return raw;
    return DrawSkillChoice(
      choice.skills.remapped(ids),
      choice.agentId,
    ).toJson();
  }
}
