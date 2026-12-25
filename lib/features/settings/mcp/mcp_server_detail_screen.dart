import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/remote_endpoint.dart';
import '../../../data/repos/mcp_server_repo.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../domain/llm/tool_approval_policy.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/mcp/mcp_gallery.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../services/mcp/mcp_reviewed_tools.dart';
import '../../../services/mcp/mcp_server_status.dart';
import '../../../services/mcp/mcp_tool_source.dart';
import '../../../services/notification/report.dart';
import '../../../services/settings/setting_save.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/page_end_padding.dart';
import '../../../ui/relative_time.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/confirm_destructive_dialog.dart';
import '../../../ui/widgets/form_dialog.dart';
import '../../../ui/widgets/stop_controls.dart';
import '../../../ui/widgets/top_bar.dart';
import '../widgets/settings_section.dart';
import 'mcp_server_setup_screen.dart';
import 'mcp_servers_screen.dart';
import 'mcp_tool_details.dart';
import 'mcp_widgets.dart';

/// One server's page: its tools (on/off, approval, and a Changed badge whose
/// Review accepts the new definition), Refresh tools, Replace key and
/// Delete. Opening it asks the server nothing: its rows are the tools as
/// saved with their choices, or as this run last listed them, and its
/// status is the one saved with it (owner, 2026-11-14).
class McpServerDetailScreen extends ConsumerWidget {
  const McpServerDetailScreen({super.key, required this.serverId});

  final String serverId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final config = ref
        .watch(mcpServersProvider)
        .value
        ?.where((c) => c.id == serverId)
        .firstOrNull;
    mcpKeepChatServersFresh(ref);
    return Scaffold(
      appBar: AppBar(
        centerTitle: true,
        leading: const TopBarBackButton(),
        leadingWidth: topBarLeadingWidth(1),
        title: Text(config?.title ?? l10n.mcpSettingsTitle),
      ),
      // Null while loading, and for the moment between Delete and the pop.
      body: config == null
          ? const SizedBox.shrink()
          : SafeArea(top: false, bottom: false, child: _Body(config: config)),
    );
  }
}

class _Body extends ConsumerStatefulWidget {
  const _Body({required this.config});

  final McpServerConfig config;

  @override
  ConsumerState<_Body> createState() => _BodyState();
}

class _BodyState extends ConsumerState<_Body> {
  McpServerConfig get config => widget.config;

  McpServerToolsNotifier _tools(WidgetRef ref) =>
      ref.read(mcpServerToolsProvider(config.id).notifier);

  /// Refresh tools' row, and the slot of its Stop in the Tools card: the
  /// keyboard focus moves between them as between an action and the Stop
  /// in its place (`StopFocusHandoff`), though they stand apart.
  final _refreshFocus = FocusNode(debugLabel: 'Refresh tools');
  final _stopSlot = FocusNode(
    debugLabel: 'Refresh tools Stop',
    canRequestFocus: false,
    skipTraversal: true,
  );

  /// Loading with something before it is a Refresh tools running; the
  /// first load only reads what is saved.
  static bool _refreshing(AsyncValue<Object?> listing) =>
      listing.isLoading && (listing.hasValue || listing.hasError);

  /// Enter on Refresh tools lands on its Stop; the Stop, pressed or done,
  /// gives the focus back to Refresh tools. Focus elsewhere stays.
  void _moveFocus(AsyncValue<Object?>? before, AsyncValue<Object?> now) {
    final was = before != null && _refreshing(before);
    final FocusNode? to;
    if (!was && _refreshing(now) && _refreshFocus.hasPrimaryFocus) {
      to = null;
    } else if (was && !_refreshing(now) && _stopSlot.hasFocus) {
      to = _refreshFocus;
    } else {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      (to ?? _stopSlot.traversalDescendants.firstOrNull)?.requestFocus();
    });
  }

  @override
  void dispose() {
    _refreshFocus.dispose();
    _stopSlot.dispose();
    super.dispose();
  }

  /// The tools as saved with their choices, in the order chosen: what the
  /// page shows until something lists them this run. A choice saved without
  /// its definition shows its name.
  List<McpToolInfo> get _savedTools => [
    for (final MapEntry(:key, :value) in config.toolPolicy.entries)
      McpToolInfo.fromJson(value.definition) ??
          McpToolInfo(name: key, inputSchema: const {'type': 'object'}),
  ];

  /// A failed write of a tool's switch or its Approval says so, and the
  /// control keeps the stored value, as every setting that saves at once
  /// (SET-27.1; UNC-328).
  Future<void> _saveShown(Future<void> Function() write) => saveShownSetting(
    ProviderScope.containerOf(context, listen: false),
    () => mounted,
    write,
  );

  Future<void> _setPolicy(WidgetRef ref, String tool, McpToolPolicy p) =>
      _saveShown(
        () => ref.read(mcpServerRepoProvider).setToolPolicy(config.id, tool, p),
      );

  /// Review shows what changed; Accept pins the new definition and sets the
  /// tool back to Always ask, unless Buddy reviewed it as read-only for this
  /// gallery entry, which keeps its policy (coordinator, 2026-11-14; owner,
  /// 2026-11-15; MCP_PLAN §12). A saved row ([listed] false) has only the
  /// definition the user chose, so Review first asks the server for the new
  /// one.
  Future<void> _review(
    BuildContext context,
    WidgetRef ref,
    McpToolInfo tool,
    McpToolPolicy policy, {
    required bool listed,
  }) async {
    var now = tool;
    if (!listed) {
      final fresh = await _tools(ref).refresh();
      final match = fresh?.where((t) => t.name == tool.name).firstOrNull;
      if (match == null || !mcpToolChanged(match, policy) || !context.mounted) {
        return;
      }
      now = match;
    }
    final reviewed = mcpReviewedReadOnly(config, now.name);
    final approval = reviewed ? policy.approval : ToolApprovalPolicy.alwaysAsk;
    final before = McpToolInfo.fromJson(policy.definition);
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => McpReviewDialog(
        before: before,
        now: now,
        acceptAsks: approval != policy.approval,
      ),
    );
    if (accepted == true) {
      await _setPolicy(
        ref,
        now.name,
        now.policy(on: policy.on, approval: approval),
      );
    }
  }

  /// Replace key, or for an entry whose key is optional (Context7) Add key:
  /// [target] is the config to save with the new secret, its auth kind
  /// already the key's.
  Future<void> _saveSecret(
    BuildContext context,
    WidgetRef ref,
    McpServerConfig target, {
    bool adding = false,
  }) async {
    final secret = await showDialog<String>(
      context: context,
      builder: (_) => _ReplaceSecretDialog(config: target, adding: adding),
    );
    if (secret == null || secret.trim().isEmpty || !context.mounted) return;
    await _save(context, ref, target, secret: secret);
  }

  /// Remove key, for an entry whose key is optional: back to keyless, the
  /// stored key deleted with it (the service deletes a no-auth server's
  /// secret).
  Future<void> _removeKey(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await confirmDestructive(
      context,
      title: l10n.mcpSettingsRemoveKeyTitle,
      body: l10n.mcpSettingsRemoveKeyBody(config.title),
      actionLabel: l10n.mcpSettingsRemoveKey,
    );
    if (!confirmed || !context.mounted) return;
    await _save(context, ref, config.copyWith(authKind: McpAuthKind.none));
  }

  /// Remove key on a built-in server whose key is required (GitHub): the
  /// key deleted from the device, the server and its tool choices kept, so
  /// it needs a key again, which Add key sets up (owner, 2026-11-24,
  /// REG-308 A).
  Future<void> _removeRequiredKey(BuildContext context, WidgetRef ref) async {
    final l10n = AppLocalizations.of(context);
    final confirmed = await confirmDestructive(
      context,
      title: l10n.mcpSettingsRemoveTokenTitle,
      body: l10n.mcpSettingsRemoveTokenBody(config.title),
      actionLabel: l10n.mcpSettingsRemoveKey,
    );
    if (!confirmed || !context.mounted) return;
    try {
      await ref.read(mcpServerServiceProvider).removeSecret(config);
    } on Object catch (e, st) {
      if (context.mounted) {
        Report.errorContext(
          context,
          'mcp',
          l10n.mcpSettingsSaveFailed,
          error: e.runtimeType,
          stack: st,
        );
      }
      return;
    }
    ref.invalidate(mcpSecretSavedProvider(config.keyRef));
    ref.invalidate(mcpServerToolsProvider(config.id));
  }

  /// Saves [target] (its tool choices are [config]'s, kept) and lists the
  /// tools again with the new sign-in.
  Future<void> _save(
    BuildContext context,
    WidgetRef ref,
    McpServerConfig target, {
    String? secret,
  }) async {
    final l10n = AppLocalizations.of(context);
    try {
      await ref.read(mcpServerServiceProvider).save(target, secret: secret);
    } on EndpointSecurityException catch (e) {
      // An address the key may not go to says why, as Connect does.
      if (context.mounted) {
        Report.errorContext(context, 'mcp', mcpErrorText(l10n, e));
      }
      return;
    } on Object catch (e, st) {
      if (context.mounted) {
        Report.errorContext(
          context,
          'mcp',
          l10n.mcpSettingsSaveFailed,
          error: e.runtimeType,
          stack: st,
        );
      }
      return;
    }
    await _tools(ref).refresh();
  }

  /// Add key on a built-in server without its key, and Set up again on
  /// GitHub's (REG-308 A): [entry]'s setup page, starting on this server's
  /// own address, which saves as this server.
  Future<void> _setUpBuiltIn(
    BuildContext context,
    WidgetRef ref,
    McpGalleryEntry entry,
  ) async {
    await context.push<bool>(
      '/settings/mcp/add/${entry.id}',
      extra: McpServerPrefill(
        title: config.title,
        url: config.url,
        authKind: config.authKind,
        forServer: config,
      ),
    );
    if (context.mounted) ref.invalidate(mcpServerToolsProvider(config.id));
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    if (!await deleteMcpServer(context, ref, config) || !context.mounted) {
      return;
    }
    // Opened from the list, it pops back to it; opened directly (a link),
    // it goes there.
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(McpServersScreen.route);
    }
  }

  /// Enter address, for a server whose address a backup made without keys
  /// left out (DATA-50 A): the custom server's setup page, filled in with
  /// what the server kept (its name and sign-in kind), to enter the address
  /// and its key, connect and save as this same server.
  Future<void> _enterAddress(BuildContext context, WidgetRef ref) async {
    await context.push<bool>(
      '/settings/mcp/add/$mcpCustomServerId',
      extra: McpServerPrefill(
        title: config.title,
        url: '',
        authKind: config.authKind,
        headerName: config.headerName,
        forServer: config,
      ),
    );
    // The page lists what was saved, not the error it was opened with.
    if (context.mounted) ref.invalidate(mcpServerToolsProvider(config.id));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final listing = ref.watch(mcpServerToolsProvider(config.id));
    ref.listen(mcpServerToolsProvider(config.id), _moveFocus);
    final refreshing = _refreshing(listing);
    final listed = listing.isLoading ? null : listing.value;
    final savedError = config.status.error;
    final checkedAt = config.status.checkedAt;
    final secretLabel = config.authKind == McpAuthKind.url
        ? l10n.mcpSettingsReplaceUrl
        : l10n.mcpSettingsReplaceKey;
    // Context7's key is optional: it can be added and removed here, between
    // no auth and its bearer key, nothing else.
    final entry = mcpGalleryEntry(config.galleryId);
    final optionalKey = entry?.optionalKeyAuth;
    final keyOptional =
        optionalKey != null &&
        (config.authKind == McpAuthKind.none || config.authKind == optionalKey);
    // Probed, not read: a key not saved here is added, not replaced. Until
    // the key store answers (a locked keyring retries for seconds first; one
    // that can't answer never does), a built-in server known to wait for its
    // key (never set up, needs one: GitHub on a fresh install) reads as
    // missing it, as the chat's count has it (owner, 2026-11-27, SET-52.4
    // A); other servers keep their label.
    final keySaved = ref.watch(mcpSecretSavedProvider(config.keyRef)).value;
    final keyMissing =
        config.hasSecret &&
        (keySaved == false || (keySaved == null && config.awaitsKey));
    return ListView(
      padding: withSystemBarBelow(
        context,
        const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
      ),
      children: [
        SettingsCard(
          child: McpServerTile(
            server: config,
            title: mcpServerHost(l10n, config),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (config.hasSecret) ...[
                  Text(
                    mcpAuthLabel(
                      l10n,
                      config.authKind,
                      galleryId: config.galleryId,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                ],
                // Which of its addresses GitHub uses: the host is the same
                // for both (owner, 2026-11-24, REG-308 A).
                if (entry?.readOnlyUrl != null) ...[
                  Text(
                    entry!.readOnlyAt(config.url)
                        ? l10n.mcpSettingsGitHubReadOnly
                        : l10n.mcpSettingsGitHubFullAccess,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                ],
                McpStatusLine(config: config, reason: false),
              ],
            ),
          ),
        ),
        // A built-in server was never added: what it is for and where its
        // requests go, as Add showed them (owner, 2026-11-21).
        if (config.builtIn && entry != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            [
              mcpServerPurpose(l10n, entry.id),
              l10n.mcpGalleryLeaves(entry.host, entry.company),
            ].join('\n'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: context.appSecondaryText,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        SettingsSectionLabel(label: l10n.mcpSettingsToolsLabel),
        const SizedBox(height: AppSpacing.sm),
        SettingsCard(
          child: switch (listing) {
            // While Refresh tools runs, the app's spinning Stop takes the
            // list's place, its one sign of work, and ends it; the row is
            // greyed (owner, 2026-11-27, MCP-REFRESH note: "grey the refresh
            // button in the row and show the spinning stop button in the
            // card").
            _ when refreshing => Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Center(
                child: Focus(
                  focusNode: _stopSlot,
                  includeSemantics: false,
                  child: CircleStopButton(
                    onStop: () => _tools(ref).stop(),
                    diameter: 40,
                  ),
                ),
              ),
            ),
            AsyncError(:final error) => _errorText(context, error),
            _ when listed != null =>
              listed.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      child: Text(l10n.mcpSettingsNoTools),
                    )
                  : McpToolsCard(
                      children: [
                        for (final t in listed)
                          _toolTile(context, ref, t, listed: true),
                      ],
                    ),
            _ when savedError != null => _errorText(
              context,
              mcpErrorFromCode(savedError),
            ),
            // Nothing has listed them yet (Context7 on a fresh install): not
            // a server that offers none (owner, 2026-11-25, SET-49.8 A).
            _ when config.neverListed => Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Text(l10n.mcpSettingsToolsNotListed),
            ),
            _ => switch (_savedTools) {
              final saved when saved.isEmpty => Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Text(l10n.mcpSettingsNoTools),
              ),
              final saved => McpToolsCard(
                children: [
                  for (final t in saved)
                    _toolTile(context, ref, t, listed: false),
                ],
              ),
            },
          },
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          [
            if (checkedAt != null)
              l10n.mcpSettingsLastChecked(formatRelativeTime(l10n, checkedAt)),
            l10n.mcpSettingsContactNote,
          ].join('\n'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: context.appSecondaryText,
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        // Rows stacked as boxes under full-width dividers (owner, 2026-11-20).
        SettingsCard(
          child: StackedRows(
            child: Column(
              children: [
                if (config.needsAddress)
                  ListTile(
                    leading: const Icon(AppIcons.edit),
                    title: Text(l10n.mcpSettingsEnterAddress),
                    onTap: () => _enterAddress(context, ref),
                  )
                else ...[
                  // Greyed while it runs, its Stop spinning in the Tools card
                  // (owner, 2026-11-27, MCP-REFRESH note; SET-52.5 A's Stop
                  // row superseded).
                  ListTile(
                    focusNode: _refreshFocus,
                    leading: const Icon(AppIcons.retry),
                    title: Text(l10n.mcpSettingsRefresh),
                    enabled: !refreshing,
                    onTap: refreshing ? null : () => _tools(ref).refresh(),
                  ),
                  if (config.hasSecret) ...[
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(AppIcons.apiKey),
                      title: Text(
                        keyMissing ? l10n.mcpSettingsAddKey : secretLabel,
                      ),
                      // A built-in server's key is added on its setup page:
                      // GitHub's token, read-only or not, then its tools.
                      onTap: keyMissing && config.builtIn && entry != null
                          ? () => _setUpBuiltIn(context, ref, entry)
                          : () => _saveSecret(
                              context,
                              ref,
                              config,
                              adding: keyMissing,
                            ),
                    ),
                    if (keyOptional) ...[
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(AppIcons.apiKeyMissing),
                        title: Text(l10n.mcpSettingsRemoveKey),
                        onTap: () => _removeKey(context, ref),
                      ),
                    ] else if (config.builtIn && !keyMissing) ...[
                      // A built-in server's required key (GitHub's) can be
                      // taken off the device, and its setup opened again for
                      // its Read-only choice (owner, 2026-11-24, REG-308 A).
                      const Divider(height: 1),
                      ListTile(
                        leading: const Icon(AppIcons.apiKeyMissing),
                        title: Text(l10n.mcpSettingsRemoveKey),
                        onTap: () => _removeRequiredKey(context, ref),
                      ),
                      if (entry != null) ...[
                        const Divider(height: 1),
                        ListTile(
                          leading: const Icon(AppIcons.edit),
                          title: Text(l10n.mcpSettingsSetUpAgain),
                          onTap: () => _setUpBuiltIn(context, ref, entry),
                        ),
                      ],
                    ],
                  ] else if (keyOptional) ...[
                    const Divider(height: 1),
                    ListTile(
                      leading: const Icon(AppIcons.apiKey),
                      title: Text(l10n.mcpSettingsAddKey),
                      onTap: () => _saveSecret(
                        context,
                        ref,
                        config.copyWith(authKind: optionalKey),
                        adding: true,
                      ),
                    ),
                  ],
                ],
                // Built in: always listed, never deleted (owner, 2026-11-21).
                if (!config.builtIn) ...[
                  const Divider(height: 1),
                  ListTile(
                    leading: Icon(AppIcons.delete, color: cs.error),
                    title: Text(
                      l10n.mcpSettingsDelete,
                      style: TextStyle(color: cs.error),
                    ),
                    onTap: () => _delete(context, ref),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _errorText(BuildContext context, Object error) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Semantics(
        liveRegion: true,
        child: Text(
          mcpErrorText(AppLocalizations.of(context), error),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
      ),
    );
  }

  /// [listed] is whether [tool] is as the server listed it this run, rather
  /// than as saved with its choice: a saved row is never New, and is Changed
  /// by the server's last list.
  Widget _toolTile(
    BuildContext context,
    WidgetRef ref,
    McpToolInfo tool, {
    required bool listed,
  }) {
    final saved = config.toolPolicy[tool.name];
    // A tool with no saved choice is off; turning it on keeps the definition
    // shown in its row.
    final policy = saved ?? tool.policy(on: false);
    final changed = listed
        ? mcpToolChanged(tool, saved)
        : saved != null && config.status.changed(tool.name, saved);
    return McpToolTile(
      tool: tool,
      policy: policy,
      changed: changed,
      isNew: saved == null,
      reviewedReadOnly: mcpReviewedReadOnly(config, tool.name),
      onChanged: (p) => _setPolicy(ref, tool.name, p),
      onReview: changed
          ? () => _review(context, ref, tool, policy, listed: listed)
          : null,
    );
  }
}

/// Replace key (or, for a URL-secret server, Replace URL), or Add key. It
/// owns its controller, disposed after the closing animation unmounts the
/// field.
class _ReplaceSecretDialog extends StatefulWidget {
  const _ReplaceSecretDialog({required this.config, this.adding = false});

  final McpServerConfig config;

  /// Add key (a key the server has none of on this device yet: Context7's
  /// optional one, or any kind's missing one) rather than Replace key.
  final bool adding;

  @override
  State<_ReplaceSecretDialog> createState() => _ReplaceSecretDialogState();
}

class _ReplaceSecretDialogState extends State<_ReplaceSecretDialog> {
  final _secret = TextEditingController();

  /// Save waits for a key, as Web access's Add key does: only spaces are
  /// no key (owner, 2026-11-25, XC-70.5 A; SET-47 line 7 A). A key in the
  /// URL waits for an address Connect would take, as the field becomes the
  /// server's address too (owner, 2026-11-27, SET-52.3 A).
  bool get _hasKey =>
      _secret.text.trim().isNotEmpty &&
      _urlProblem(AppLocalizations.of(context)) == null;

  /// Why a URL-kind server's field can't be saved as typed, said under it;
  /// null when it can, or is empty. Text that is no http or https address
  /// with a host (the key typed alone) is asked for as the whole URL; an
  /// address Connect would refuse for its safety says why, as Connect does.
  /// A key of another kind for a server at a plain-HTTP local network
  /// address says the same: the key asks for HTTPS again (owner,
  /// 2026-11-29, LAN-HTTP C).
  String? _urlProblem(AppLocalizations l10n) {
    final text = _secret.text.trim();
    if (text.isEmpty) return null;
    if (widget.config.authKind != McpAuthKind.url) {
      try {
        requireSafeRemoteEndpoint(widget.config.url, withKey: true);
      } on EndpointSecurityException catch (e) {
        return mcpErrorText(l10n, e);
      }
      return null;
    }
    if (!McpServerConfig.isServerUrl(text)) {
      return l10n.mcpSettingsSecretUrlWhole;
    }
    try {
      requireConfiguredRemoteEndpoint(text, withKey: true);
    } on FormatException catch (e) {
      return mcpErrorText(l10n, e);
    }
    return null;
  }

  @override
  void dispose() {
    _secret.dispose();
    super.dispose();
  }

  void _submit() {
    if (_hasKey) Navigator.pop(context, _secret.text);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final config = widget.config;
    // A key added, of any kind, is Add key: the word on the row that opens
    // it and in the missing key's message (owner, 2026-11-25, SET-49.3 A).
    final replaceTitle = config.authKind == McpAuthKind.url
        ? l10n.mcpSettingsReplaceUrl
        : l10n.mcpSettingsReplaceKey;
    final label = switch (config.authKind) {
      McpAuthKind.url => l10n.mcpSettingsSecretUrl,
      McpAuthKind.header => l10n.mcpSettingsHeaderValue,
      _ => _bearerLabel(l10n, config.galleryId),
    };
    return FormDialog(
      title: widget.adding ? l10n.mcpSettingsAddKey : replaceTitle,
      submitLabel: l10n.actionSave,
      cancelLabel: l10n.actionCancel,
      submitEnabled: _hasKey,
      onSubmit: _submit,
      children: [
        TextField(
          controller: _secret,
          obscureText: true,
          autofocus: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(
            labelText: label,
            errorText: _urlProblem(l10n),
            // Whole: the field's dots don't show what was typed.
            errorMaxLines: 5,
          ),
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
          contextMenuBuilder: appTextContextMenu,
        ),
      ],
    );
  }
}

/// A bearer key's field label: GitHub's token, Context7's API key, or a
/// custom server's bearer token, by the built-in server's id.
String _bearerLabel(AppLocalizations l10n, String? galleryId) =>
    switch (galleryId) {
      'github' => l10n.mcpSettingsGitHubToken,
      'context7' => l10n.mcpSettingsApiKey,
      _ => l10n.mcpSettingsBearerToken,
    };
