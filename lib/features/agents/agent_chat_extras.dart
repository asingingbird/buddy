import 'package:material_ui/material_ui.dart';

import '../../data/repos/agent_repo.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/message.dart' show Role;
import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../chat/chat_controller.dart';
import 'workshop/chat_evidence.dart';
import 'workshop/workshop_controller.dart';
import 'workshop/workshop_tab.dart';

/// The agent tool warning under the agent row of an options dropdown, for
/// the dropdown's own [agent]: Chat's in Chat, Free talk's in Call's Free
/// talk (owner, 2026-11-28, CHAT-57.4 A). Editing and Improve from this chat
/// live in the agent picker, Reset to agent on the agent row.
class AgentChatExtras extends StatelessWidget {
  const AgentChatExtras({super.key, required this.agent, required this.caps});

  /// The agent of the options the dropdown edits; null for none.
  final Agent? agent;

  /// The capabilities of the model those options name.
  final ent.ModelCapabilities? caps;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final agent = this.agent;
    if (agent == null) return const SizedBox.shrink();
    final warning = agentToolsWarning(l10n, agent, caps);
    if (warning == null) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      // The sign on the warning's first line (owner, 2026-11-11, AGT-38.7).
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          FirstLineIcon(
            AppIcons.statusWarning,
            style: theme.textTheme.bodySmall,
            size: 16,
            color: theme.colorScheme.error,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(child: Text(warning, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }
}

/// Warn when the agent enables tools the current model cannot call.
String? agentToolsWarning(
  AppLocalizations l10n,
  Agent agent,
  ent.ModelCapabilities? caps,
) {
  if (caps == null || caps.tools) return null;
  if (agent.settings.enabledTools.isNotEmpty) {
    return l10n.agentNeedsToolsWarning(agent.name);
  }
  return null;
}

/// Chat's [messages] as Improve from this chat attaches them, for
/// [chatEvidenceTranscript]: a summary seed's heading in English, as models
/// read it (DATA-62).
List<({Role role, String text, bool hidden})> improveFromChatTurns(
  List<ChatMessage> messages,
) => [
  for (final (i, m) in messages.indexed)
    (
      role: m.role,
      text: chatTextForModels(m.text, role: m.role, first: i == 0),
      hidden: m.hidden,
    ),
];

/// "Improve from this chat": the Workshop tool, on [agent] with the
/// conversation attached as evidence (design §7.3). Back returns to Chat.
void openImproveFromChat(
  BuildContext context,
  Agent agent,
  List<ChatMessage> messages,
) {
  final turns = improveFromChatTurns(messages);
  final transcript = chatEvidenceTranscript(turns);
  final now = TimeOfDay.now();
  openWorkshop(
    context,
    WorkshopRequest(
      target: WorkshopTarget('agent', agent.id),
      attachedChat: transcript,
      attachedOutside: chatEvidenceOutside([
        for (final m in messages)
          (
            searches: m.searches,
            citations: m.citations,
            toolSteps: m.toolSteps,
            hidden: m.hidden,
            carried: m.summaryOutside,
          ),
      ]),
      attachedLabel: AttachedLabel.time(
        now.format(context),
        minutes: now.hour * 60 + now.minute,
        spans: chatEvidenceSpans(turns),
      ).encoded,
    ),
  );
}
