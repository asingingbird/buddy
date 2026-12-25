import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/remote_endpoint.dart';
import '../../../data/repos/mcp_server_repo.dart';
import '../../../domain/llm/tool_approval_policy.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../services/mcp/mcp_reviewed_tools.dart' show mcpFromGallery;
import '../../../services/mcp/mcp_tool_source.dart';
import '../../../services/notification/notification_service.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_switch.dart';
import '../../../ui/widgets/control_hit_target.dart';
import '../../../ui/widgets/error_presenter.dart' show proxyFailureNotice;
import '../../../ui/widgets/fold_out_state_hint.dart';
import '../../../ui/widgets/min_row_height.dart';
import '../../../ui/widgets/settings_picker_row.dart';
import '../../chat/mcp_tool_widgets.dart' show mcpChatServersProvider;
import 'mcp_tool_details.dart';

/// Call from the build of a page that watches [mcpServersProvider]: each
/// change to the servers (added, saved, deleted, switched, a tool's choice)
/// reloads the chat's own one-shot list, `mcpChatServersProvider`, so its
/// Tools option is current when the user goes back. The chat can't watch the
/// live query itself (its timer outlives app-level widget tests).
void mcpKeepChatServersFresh(WidgetRef ref) =>
    ref.listen(mcpServersProvider, (previous, next) {
      if (previous?.hasValue ?? false) ref.invalidate(mcpChatServersProvider);
    });

/// The setup page's id for a server Buddy doesn't come with: Add's page.
const mcpCustomServerId = 'custom';

/// The one-line purpose of built-in server [id], or of a custom server.
String mcpServerPurpose(AppLocalizations l10n, String? id) => switch (id) {
  'context7' => l10n.mcpGalleryContext7Purpose,
  'github' => l10n.mcpGalleryGitHubPurpose,
  _ => l10n.mcpGalleryCustomPurpose,
};

/// Says [server] needs its key before it can be turned on (owner,
/// 2026-11-21), and that the key is added in Settings → MCP servers. The
/// pop-up has only ✕, as every pop-up but an Undo's: no Add key (owner,
/// 2026-11-28, XC-72.3 A).
void mcpNeedsKeyNotice(
  BuildContext context,
  WidgetRef ref,
  McpServerConfig server,
) => ref
    .read(notificationServiceProvider.notifier)
    .flash(
      AppLocalizations.of(context).mcpServerNeedsKeyNotice(server.title),
      level: NotificationLevel.warning,
    );

/// What Settings says when connecting to a server or listing its tools
/// failed. Never the request URL: for a URL-secret server it is the secret.
String mcpErrorText(AppLocalizations l10n, Object error) => switch (error) {
  // The user's proxy failed, not the server (owner, 2026-11-27, SET-51.7 A).
  McpNetworkException(proxy: final proxy?) => proxyFailureNotice(
    l10n,
    proxy,
  )!.message,
  McpAuthException(:final status) => l10n.mcpSettingsErrorAuth(status),
  McpMissingSecretException() => l10n.mcpSettingsErrorMissingSecret,
  McpMissingAddressException() => l10n.mcpSettingsErrorMissingAddress,
  McpHttpException(:final status) => l10n.mcpSettingsErrorHttp(status),
  McpRedirectException(:final origin) => l10n.mcpSettingsErrorRedirect(origin),
  McpRpcException(:final message) => l10n.mcpSettingsErrorRpc(message),
  McpProtocolException() => l10n.mcpSettingsErrorProtocol,
  McpCertificateException() => l10n.errorCertificateUntrusted,
  McpNetworkException() => l10n.mcpSettingsErrorNetwork,
  McpTimeoutException() => l10n.mcpSettingsErrorTimeout,
  McpCancelledException() => l10n.errorGeneral,
  EndpointSecurityException(
    reason: EndpointSecurityReason.embeddedCredentials,
  ) =>
    l10n.mcpSettingsErrorUserinfo,
  EndpointSecurityException() => l10n.endpointInsecureRefused,
  FormatException() => l10n.mcpSettingsErrorAddress,
  _ => l10n.errorGeneral,
};

/// A server's glyph where one is drawn as a glyph: the agent pages and the
/// chat's Tools sheet. Settings > MCP servers leads with [McpServerLeading]
/// instead.
IconData mcpServerIcon(String? galleryId) => switch (galleryId) {
  'context7' => AppIcons.mcpDocs,
  'github' => AppIcons.mcpCode,
  _ => AppIcons.mcpServers,
};

/// What a server's row and page in Settings > MCP servers lead with: the
/// maker's own logo for a built-in server, its glyph ([mcpServerIcon]) for
/// any other. The logos are the owners' SVG files in assets/brand/,
/// Context7's with one attribute dropped
/// (assets/licenses/mcp-logos-NOTICE.txt). A logo is drawn only for a server
/// that is its gallery entry as reviewed ([mcpFromGallery]: the entry's own
/// address and sign-in): a custom server never carries a built-in's logo,
/// whatever it is named, and nor does a server that keeps a built-in's
/// gallery id at another address (a restored backup's), which Buddy treats
/// as custom wherever trust is decided.
///
/// It is as large as an icon would be where it stands, and GitHub's
/// one-colour mark takes the icon's colour, so it reads in both themes;
/// Context7's icon keeps its own green.
class McpServerLeading extends StatelessWidget {
  const McpServerLeading(this.server, {super.key, this.color});

  final McpServerConfig server;

  /// The colour of a one-colour logo or glyph; the surrounding icon colour
  /// when null.
  final Color? color;

  static const _logos = {
    'github': 'assets/brand/github-mark.svg',
    'context7': 'assets/brand/context7-icon.svg',
  };

  @override
  Widget build(BuildContext context) {
    final galleryId = server.galleryId;
    final asset = mcpFromGallery(server) ? _logos[galleryId] : null;
    if (asset == null) return Icon(mcpServerIcon(galleryId), color: color);
    final iconTheme = IconTheme.of(context);
    final size = iconTheme.size ?? 24;
    final tint = galleryId == 'github' ? color ?? iconTheme.color : null;
    return SvgPicture.asset(
      asset,
      width: size,
      height: size,
      colorFilter: tint == null
          ? null
          : ColorFilter.mode(tint, BlendMode.srcIn),
      // The row's title names the server, as it does beside any icon.
      excludeFromSemantics: true,
    );
  }
}

/// All Settings shows of a server's address: its host (a URL-secret
/// server's row keeps no query, and the host is all that is shown of it).
String mcpHost(String url) {
  final uri = Uri.tryParse(url.trim());
  return uri == null || uri.host.isEmpty ? url.trim() : uri.host;
}

/// [server]'s host as a page shows it ([mcpHost]), or No address for one
/// whose address a backup made without keys left out (DATA-50 A).
String mcpServerHost(AppLocalizations l10n, McpServerConfig server) =>
    server.needsAddress ? l10n.mcpSettingsNoAddress : mcpHost(server.url);

/// How a server signs in, as its page names it: a gallery entry's own word
/// (GitHub's personal access token, Context7's API key), else the kind.
String mcpAuthLabel(
  AppLocalizations l10n,
  McpAuthKind kind, {
  String? galleryId,
}) => switch (galleryId) {
  'github' when kind == McpAuthKind.bearer => l10n.mcpSettingsGitHubToken,
  'context7' when kind == McpAuthKind.bearer => l10n.mcpSettingsApiKey,
  _ => switch (kind) {
    McpAuthKind.none => l10n.mcpSettingsAuthNone,
    McpAuthKind.bearer => l10n.mcpSettingsAuthBearer,
    McpAuthKind.header => l10n.mcpSettingsAuthHeader,
    McpAuthKind.url => l10n.mcpSettingsAuthUrl,
  },
};

/// One line on how [kind] sends the secret, so the user can match the
/// server's own docs.
String mcpAuthHelp(AppLocalizations l10n, McpAuthKind kind) => switch (kind) {
  McpAuthKind.none => l10n.mcpSettingsAuthNoneHelp,
  McpAuthKind.bearer => l10n.mcpSettingsAuthBearerHelp,
  McpAuthKind.header => l10n.mcpSettingsAuthHeaderHelp,
  McpAuthKind.url => l10n.mcpSettingsSecretUrlHelp,
};

/// The data notice before Save (MCP_PLAN §6.1): where the requests go and
/// who runs it; a custom server's runner is unknown.
String mcpDataNotice(AppLocalizations l10n, String host, String? company) =>
    company == null
    ? l10n.mcpSettingsDataNoticeCustom(host)
    : l10n.mcpSettingsDataNotice(host, company);

/// Whether the server changed [tool] since the user chose its policy: the
/// same comparison that keeps it from being offered (`mcpBuddyTools`).
bool mcpToolChanged(McpToolInfo tool, McpToolPolicy? policy) =>
    policy != null && policy.hash != tool.definitionHash;

/// A short tinted label beside a tool's name: Changed, New.
class McpBadge extends StatelessWidget {
  const McpBadge({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurface,
        ),
      ),
    );
  }
}

/// One tool of a server: its title and description as the server sent them,
/// its on/off switch and its approval (Always ask / Ask when risky / Always
/// allow), with a line under it saying what the chosen one does and whether
/// Buddy reviewed the tool as read-only.
/// A fold under the description opens all of it and the tool's inputs (name,
/// type, description, allowed values): what the model is sent. Add and the
/// server's page both use it.
class McpToolTile extends StatefulWidget {
  const McpToolTile({
    super.key,
    required this.tool,
    required this.policy,
    required this.reviewedReadOnly,
    required this.onChanged,
    this.changed = false,
    this.isNew = false,
    this.onReview,
  });

  final McpToolInfo tool;

  /// What the row shows; a tool with no saved choice shows one that is off.
  final McpToolPolicy policy;

  /// Reviewed by Buddy as read-only (`mcpReviewedReadOnly`); said under the
  /// approval choice.
  final bool reviewedReadOnly;
  final ValueChanged<McpToolPolicy> onChanged;

  /// The server changed its definition since it was chosen: the badge and
  /// [onReview].
  final bool changed;

  /// The server lists it but no choice is saved for it yet.
  final bool isNew;
  final VoidCallback? onReview;

  @override
  State<McpToolTile> createState() => _McpToolTileState();
}

class _McpToolTileState extends State<McpToolTile> {
  static const _cutLines = 4;
  var _expanded = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final tool = widget.tool;
    final policy = widget.policy;
    final title = tool.displayTitle;
    final description = tool.description.trim();
    final inputs = mcpToolInputs(tool);
    final descriptionStyle = theme.textTheme.bodySmall?.copyWith(
      color: cs.onSurfaceVariant,
    );
    // What the chosen policy does (Always ask needs no line), then whether
    // Buddy reviewed the tool as read-only; on Ask when risky a reviewed
    // tool has one line instead, saying it never asks (REG-267 line 17 A).
    final reviewed = widget.reviewedReadOnly;
    final approvalHelp = [
      ?switch (policy.approval) {
        ToolApprovalPolicy.alwaysAsk => null,
        ToolApprovalPolicy.askWhenRisky =>
          reviewed
              ? l10n.mcpSettingsReviewedNeverAsks
              : l10n.mcpSettingsApprovalAskWhenRiskyHint,
        ToolApprovalPolicy.alwaysAllow =>
          l10n.mcpSettingsApprovalAlwaysAllowHint,
      },
      if (reviewed && policy.approval != ToolApprovalPolicy.askWhenRisky)
        l10n.mcpSettingsReviewedReadOnly,
    ];
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Row(
              children: [
                Expanded(
                  child: Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.xs,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (widget.changed)
                        McpBadge(
                          label: l10n.mcpSettingsChanged,
                          color: cs.tertiary,
                        )
                      else if (widget.isNew)
                        McpBadge(label: l10n.mcpSettingsNew, color: cs.primary),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                AppSwitch(
                  value: policy.on,
                  label: l10n.mcpSettingsToolOn(title),
                  onChanged: (on) => widget.onChanged(policy.copyWith(on: on)),
                ),
              ],
            ),
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth - 2 * AppSpacing.md;
              // The fold is there when it shows more: inputs, or the rest of
              // a description cut at four lines.
              var cut = false;
              if (description.isNotEmpty) {
                final painter = TextPainter(
                  text: TextSpan(text: description, style: descriptionStyle),
                  maxLines: _cutLines,
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout(maxWidth: width);
                cut = painter.didExceedMaxLines;
                painter.dispose();
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (description.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.md,
                        AppSpacing.xs,
                        AppSpacing.md,
                        0,
                      ),
                      child: Text(
                        description,
                        maxLines: _expanded ? null : _cutLines,
                        overflow: _expanded ? null : TextOverflow.ellipsis,
                        style: descriptionStyle,
                      ),
                    ),
                  if (inputs.isNotEmpty || cut)
                    _InputsFold(
                      label: l10n.mcpSettingsInputsToggle(inputs.length),
                      expanded: _expanded,
                      onTap: () => setState(() => _expanded = !_expanded),
                    ),
                  if (_expanded && inputs.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.md,
                        0,
                        AppSpacing.md,
                        AppSpacing.sm,
                      ),
                      child: McpToolInputsList(inputs: inputs),
                    ),
                ],
              );
            },
          ),
          if (widget.changed && widget.onReview != null)
            // At the tool name's 16 px, its label starting on the name.
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: McpInlineTextButton(
                onPressed: widget.onReview,
                label: l10n.mcpSettingsReview,
              ),
            ),
          SettingsPickerRow<ToolApprovalPolicy>(
            icon: AppIcons.mcpApproval,
            title: l10n.mcpSettingsApproval,
            value: policy.approval,
            items: ToolApprovalPolicy.values,
            itemLabel: (approval) => switch (approval) {
              ToolApprovalPolicy.alwaysAsk => l10n.mcpSettingsApprovalAlwaysAsk,
              ToolApprovalPolicy.askWhenRisky =>
                l10n.mcpSettingsApprovalAskWhenRisky,
              ToolApprovalPolicy.alwaysAllow =>
                l10n.mcpSettingsApprovalAlwaysAllow,
            },
            onChanged: (approval) =>
                widget.onChanged(policy.copyWith(approval: approval)),
            help: approvalHelp.isEmpty ? null : approvalHelp.join('\n'),
          ),
        ],
      ),
    );
  }
}

/// The tool row's fold: a button with its expanded state, said as a fold
/// card's header is. It is a line in the tool's box, not a box of its own, so
/// it highlights in a rounded rect across the box, its edges in line with
/// the card's other widgets, 16 px in from its sides as the text and the
/// Approval field are, and shorter than its 48 px target, so a gap stays
/// between it and the description above (owner, 2026-11-20; DESIGN.md §2).
class _InputsFold extends StatelessWidget {
  const _InputsFold({
    required this.label,
    required this.expanded,
    required this.onTap,
  });

  final String label;
  final bool expanded;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = context.appAccentText;
    return FoldOutStateAnnouncer(
      expanded: expanded,
      child: Semantics(
        container: true,
        button: true,
        expanded: expanded,
        hint: foldOutStateHint(context, expanded: expanded),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: ControlHitTarget(
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.sm),
                child: Row(
                  children: [
                    Icon(
                      expanded ? AppIcons.expandLess : AppIcons.expandMore,
                      size: 20,
                      color: color,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(
                      child: Text(
                        label,
                        style: theme.textTheme.labelLarge?.copyWith(
                          color: color,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A server's row in the list and its page's header: icon, name, the lines
/// under it and, in the list, its ⋮ (Share, Delete). With large text (over
/// 1.5×) the lines under the name take the card's whole width, so a status
/// wraps between words rather than inside one beside the buttons.
class McpServerTile extends StatelessWidget {
  const McpServerTile({
    super.key,
    required this.server,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.onTap,
  });

  /// The server the row is for: what it leads with ([McpServerLeading]).
  final McpServerConfig server;
  final String title;
  final Widget subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Above it, the row's own layout gives its lines too little width.
  static bool largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(14) > 21;

  @override
  Widget build(BuildContext context) {
    if (!largeText(context)) {
      // A row whose grey lines leave it short keeps the 72 px of the
      // others, its text centred, its highlight filling the row as the
      // rows' boxes do; its ⋮ stays a control of its own (owner,
      // 2026-11-27, SET51.17-SCOPE B; XC-61.4 A).
      final tile = ListTile(
        leading: McpServerLeading(server),
        title: Text(title),
        subtitle: subtitle,
        trailing: trailing,
      );
      return onTap == null
          ? MinRowHeight(child: tile)
          : FilledMinRow(onTap: onTap, merge: false, tile: tile);
    }
    final theme = Theme.of(context);
    return Semantics(
      button: onTap != null,
      child: InkWell(
        onTap: onTap,
        // Clear of a side system bar or cutout, as the ListTile above keeps
        // itself (its padding or the bar's, whichever is more; XC-46).
        child: SafeArea(
          top: false,
          bottom: false,
          minimum: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    McpServerLeading(
                      server,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Text(title, style: theme.textTheme.bodyLarge),
                    ),
                    if (trailing case final trailing?) ...[
                      const SizedBox(width: AppSpacing.sm),
                      trailing,
                    ],
                  ],
                ),
                const SizedBox(height: AppSpacing.xs),
                DefaultTextStyle.merge(
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  child: subtitle,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The tools of a server in one card, divided.
class McpToolsCard extends StatelessWidget {
  const McpToolsCard({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (var i = 0; i < children.length; i++) ...[
        if (i > 0) const Divider(height: 1),
        children[i],
      ],
    ],
  );
}

/// A text button under text in a column, its label (or, with [icon], its
/// icon) starting where the text does: the pill keeps its type's default
/// padding and is moved out by its start padding, mirrored for right to left
/// (DESIGN.md §2, as Text size's Reset to default; REG-263-5-6 A). The label
/// is start-aligned, so a short one (审核) isn't centred in the least width.
class McpInlineTextButton extends StatelessWidget {
  const McpInlineTextButton({
    super.key,
    required this.onPressed,
    required this.label,
    this.icon,
  });

  final VoidCallback? onPressed;
  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final style = TextButton.styleFrom(
      alignment: AlignmentDirectional.centerStart,
    );
    final button = switch (icon) {
      final icon? => TextButton.icon(
        onPressed: onPressed,
        style: style,
        icon: Icon(icon),
        label: Text(label),
      ),
      null => TextButton(
        onPressed: onPressed,
        style: style,
        child: Text(label),
      ),
    };
    final direction = Directionality.of(context);
    final padding =
        (button.defaultStyleOf(context).padding?.resolve(const {}) ??
                EdgeInsets.zero)
            .resolve(direction);
    return Align(
      alignment: AlignmentDirectional.centerStart,
      child: Transform.translate(
        offset: Offset(
          direction == TextDirection.rtl ? padding.right : -padding.left,
          0,
        ),
        child: button,
      ),
    );
  }
}
