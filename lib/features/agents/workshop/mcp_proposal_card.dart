import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../data/repos/mcp_server_repo.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../domain/llm/message.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/mcp/mcp_gallery.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../services/mcp/mcp_server_proposal.dart';
import '../../../services/notification/report.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/first_line_icon.dart';
import '../../settings/mcp/mcp_server_setup_screen.dart';
import '../../settings/mcp/mcp_widgets.dart';
import '../../settings/widgets/settings_section.dart';

/// An MCP server the Workshop helper suggests (request 35), in its reply:
/// name, address, who runs it, why, how it signs in and what key it needs,
/// and, for a third-party server, the security warning. A confirmed
/// official server is named by the domain Buddy checked, never by the
/// publisher the helper wrote (IMP-28 A); one the helper calls official
/// that Buddy can't confirm says so, and its warning says it couldn't be
/// confirmed rather than that the service doesn't run it (REG-276.25 A;
/// owner, 2026-11-18). Set up opens
/// Settings › MCP servers' setup page filled in (a built-in server's, which
/// saves as it, or a custom server's); the user enters any key, connects and
/// saves there.
/// Nothing is added from the card. Once a server at that address is saved,
/// the card says so instead.
class McpProposalCard extends ConsumerWidget {
  const McpProposalCard({
    super.key,
    required this.proposal,
    required this.fontSize,
    this.onSaved,
  });

  final McpServerProposal proposal;
  final double fontSize;

  /// Called with the saved server's id and name once the user saved it
  /// through Set up: the Workshop puts it in its agent proposal (requests
  /// 32, 35).
  final void Function(String serverId, String title)? onSaved;

  Future<void> _setUp(BuildContext context, WidgetRef ref) async {
    final page = mcpProposalGalleryEntry(proposal)?.id ?? mcpCustomServerId;
    final saved = await context.push<bool>(
      '/settings/mcp/add/$page',
      extra: McpServerPrefill(
        title: proposal.title,
        url: proposal.url,
        authKind: McpAuthKind.parse(proposal.authKind),
        headerName: proposal.headerName,
      ),
    );
    final report = onSaved;
    if (saved != true || report == null) return;
    final servers = await ref.read(mcpServerRepoProvider).listed();
    // The newest server at this card's address: the one just saved.
    final match = servers.reversed
        .where((s) => mcpProposalAdded(proposal, [s]))
        .firstOrNull;
    if (match != null) report(match.id, match.title);
  }

  Future<void> _openSource(BuildContext context) async {
    final uri = Uri.tryParse(proposal.sourceUrl);
    final l10n = AppLocalizations.of(context);
    final opened =
        uri != null &&
        await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && context.mounted) {
      Report.errorContext(context, 'workshop', l10n.supportLaunchFailed);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The verdict needs the Public Suffix List: the card waits the moment
    // it takes to read (REG-272.psl A).
    if (!ref.watch(mcpPublicSuffixListProvider).hasValue) {
      return const SizedBox.shrink();
    }
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final trust = mcpProposalTrust(proposal);
    // The helper says it is official, but Buddy couldn't confirm it.
    final unconfirmed =
        trust == McpProposalTrust.thirdParty && proposal.official;
    final entry = mcpProposalGalleryEntry(proposal);
    final servers = ref.watch(mcpServersProvider).asData?.value ?? const [];
    final added = mcpProposalAdded(proposal, servers);
    final host = mcpHost(proposal.url);
    final body = theme.textTheme.bodyMedium?.copyWith(fontSize: fontSize);
    final small = theme.textTheme.bodySmall?.copyWith(
      fontSize: fontSize - 2,
      color: context.appSecondaryText,
    );
    final auth = McpAuthKind.parse(proposal.authKind);
    final trustText = switch (trust) {
      McpProposalTrust.gallery => l10n.workshopMcpProposalGallery,
      McpProposalTrust.official => l10n.workshopMcpProposalOfficial(
        proposal.publisherDomain ?? host,
      ),
      McpProposalTrust.thirdParty =>
        unconfirmed
            ? l10n.workshopMcpProposalUnconfirmed
            : l10n.workshopMcpProposalThirdParty,
    };
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: SettingsCard(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Semantics(
            container: true,
            explicitChildNodes: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FirstLineIcon(
                        mcpServerIcon(entry?.id),
                        style: body,
                        size: 20,
                        color: context.appAccentText,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          proposal.title,
                          style: body?.copyWith(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  '$host · $trustText',
                  style: trust == McpProposalTrust.thirdParty
                      ? small?.copyWith(color: cs.error)
                      : small,
                ),
                if (proposal.summary.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(proposal.summary, style: body),
                ],
                const SizedBox(height: AppSpacing.sm),
                Text(
                  l10n.workshopMcpProposalAuth(
                    mcpAuthLabel(l10n, auth, galleryId: entry?.id),
                  ),
                  style: small,
                ),
                if (proposal.keyHelp.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(proposal.keyHelp, style: small),
                ],
                if (trust == McpProposalTrust.thirdParty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _Warning(
                    text: unconfirmed
                        ? l10n.workshopMcpProposalWarningUnconfirmed(
                            proposal.publisher,
                            host,
                          )
                        : l10n.workshopMcpProposalWarning(host),
                    fontSize: fontSize,
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.xs,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (added)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            AppIcons.statusCheck,
                            size: 18,
                            color: context.appAccentText,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Text(l10n.workshopMcpProposalAdded, style: body),
                        ],
                      )
                    else
                      FilledButton.tonal(
                        onPressed: () => _setUp(context, ref),
                        child: Text(l10n.workshopMcpProposalSetUp),
                      ),
                    if (proposal.sourceUrl.isNotEmpty)
                      TextButton.icon(
                        onPressed: () => _openSource(context),
                        icon: const Icon(AppIcons.externalLink, size: 18),
                        label: Text(l10n.workshopMcpProposalSource),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The third-party warning: red text on a faint red box, its icon on the
/// first line, as the approval card's warning label.
class _Warning extends StatelessWidget {
  const _Warning({required this.text, required this.fontSize});

  final String text;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final style = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: cs.error, fontSize: fontSize - 2);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.error.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.sm),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FirstLineIcon(
              AppIcons.statusWarning,
              style: style,
              size: 16,
              color: cs.error,
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(child: Text(text, style: style)),
          ],
        ),
      ),
    );
  }
}
