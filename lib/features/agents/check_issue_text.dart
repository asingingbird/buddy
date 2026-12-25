import '../../l10n/app_localizations.dart';
import '../../services/agents/agent_checker.dart';
import '../chat/chat_skills.dart' show formatTokens;

/// [message], followed by each of [issues] that refuses a character too
/// complex to display safely, in words: a refusal that would otherwise not
/// say why names it (owner, 2026-11-19, too-complex characters: reject at
/// every way in).
String withTooComplexReason(
  AppLocalizations l10n,
  String message,
  Iterable<CheckIssue> issues,
) => [
  message,
  for (final issue in issues)
    if (issue.message == AgentChecker.tooComplex) checkIssueText(l10n, issue),
].join(l10n.sentenceSeparator);

String checkIssueText(AppLocalizations l10n, CheckIssue issue) {
  final message = issue.message;
  final field = checkIssueFieldText(l10n, issue.path);
  if (message == AgentChecker.avatarOneCharacter) {
    return l10n.agtCheckAvatar(field);
  }
  if (message == 'A name is required.') {
    return l10n.agtCheckRequired(field);
  }
  if (message == AgentChecker.toolServerMissing) {
    return l10n.mcpAgentServerMissing;
  }
  if (message.contains('line breaks')) return l10n.agtCheckLines(field);
  final limit = RegExp(
    r'^At most (\d+) characters',
  ).firstMatch(message)?.group(1);
  // Written as the app writes counts (65,536), not the checker's digits.
  if (limit != null) {
    return l10n.agtCheckLength(field, formatTokens(int.parse(limit)));
  }
  if (message.startsWith('A skill named')) {
    return l10n.agtCheckConflict(field);
  }
  if (message.startsWith('Must be text')) return l10n.agtCheckText(field);
  if (message == AgentChecker.tooComplex) {
    return l10n.agtCheckTooComplex(field);
  }
  if (message.startsWith('About ') && message.contains('tokens')) {
    return l10n.agtCheckSize(field);
  }
  if (message == 'No saved copy is available to restore this deleted skill.') {
    return l10n.agtDeletedSkillRestore;
  }
  if (message.startsWith('The target was deleted.')) {
    return l10n.workshopTargetDeleted;
  }
  return l10n.agtCheckInvalid(field);
}

String checkIssueFieldText(AppLocalizations l10n, String path) {
  final entry = RegExp(
    r'^agent\.skills\[(\d+)\](?:\.new\.)?(.*)$',
  ).firstMatch(path);
  if (entry != null) {
    final nested = entry.group(2)!.replaceFirst(RegExp(r'^\.'), '');
    return l10n.agtCheckSkillField(
      int.parse(entry.group(1)!) + 1,
      nested.isEmpty || nested == 'ref'
          ? l10n.agentSectionSkills
          : checkIssueFieldText(l10n, nested),
    );
  }
  final field = path.replaceFirst(RegExp(r'^agent\.(?:identity\.)?'), '');
  return switch (field) {
    'name' => l10n.agentName,
    'avatar' => l10n.agentAvatar,
    'description' => l10n.agentDescription,
    'instructions' => l10n.agentSectionInstructions,
    'model' => l10n.agentSectionModel,
    'id' || 'identity' => l10n.agentSectionIdentity,
    'skills' => l10n.agentSectionSkills,
    _ when field.startsWith('tools') || field.startsWith('settings.tools') =>
      l10n.agentTools,
    _ when field.startsWith('settings') => l10n.agentSectionSettings,
    _ => l10n.agtCheckDocument,
  };
}
