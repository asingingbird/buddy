import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/log.dart';
import '../../../core/remote_endpoint.dart';
import '../../../data/repos/mcp_server_repo.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../../services/mcp/mcp_gallery.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../services/mcp/mcp_reviewed_tools.dart';
import '../../../services/mcp/mcp_tool_source.dart';
import '../../../services/notification/report.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/page_end_padding.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_switch.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/confirm_destructive_dialog.dart';
import '../../../ui/widgets/guarded_back_swipe.dart';
import '../../../ui/widgets/menu_picker_field.dart';
import '../../../ui/widgets/stop_controls.dart';
import '../../../ui/widgets/top_bar.dart';
import '../../agents/editor_back.dart';
import '../widgets/settings_section.dart';
import 'mcp_widgets.dart';

/// The header name "API key in a header" starts with: the common one.
const mcpDefaultApiKeyHeader = 'X-API-Key';

/// What the add page starts with when something other than the user's
/// typing describes the server: a Workshop proposal (REQ-35), an imported
/// server file, or a server whose address a backup left out ([forServer]).
/// It only fills the fields; the user still connects and saves.
class McpServerPrefill {
  const McpServerPrefill({
    required this.title,
    required this.url,
    this.authKind = McpAuthKind.none,
    this.headerName,
    this.secret,
    this.forServer,
    this.readOnly,
  });

  final String title;

  /// The server's address, without a key in its query.
  final String url;
  final McpAuthKind authKind;
  final String? headerName;

  /// The key or token; for [McpAuthKind.url], the whole URL with its query.
  final String? secret;

  /// The custom server whose address is entered again (Enter address on its
  /// page; DATA-50 A): Save keeps it the same server, its id and its tool
  /// choices for the tools the server still lists unchanged.
  final McpServerConfig? forServer;

  /// For a gallery entry with a read-only address: whether the page starts
  /// on it, as a shared file's address says (REG-276 line 10); null starts
  /// it read-only, the page's default.
  final bool? readOnly;
}

/// Setting up one server: its fields (a built-in server's token or key, or
/// a custom server's name, URL and authentication), Connect, which lists its
/// tools to turn on and set Always ask, Ask when risky or Always allow, then
/// the data notice and Save. Pops `true` once saved.
class McpServerSetupScreen extends ConsumerStatefulWidget {
  const McpServerSetupScreen({super.key, required this.entryId, this.prefill});

  /// A built-in server's gallery id, or [mcpCustomServerId] (Add).
  final String entryId;

  /// The fields' first values: a gallery entry takes only its secret; a
  /// custom server every field.
  final McpServerPrefill? prefill;

  @override
  ConsumerState<McpServerSetupScreen> createState() =>
      _McpServerSetupScreenState();
}

class _McpServerSetupScreenState extends ConsumerState<McpServerSetupScreen> {
  late final McpGalleryEntry? _entry = mcpGalleryEntry(widget.entryId);

  /// The built-in server this page sets up, for an entry: Save stores it as
  /// that server, its id and the tools it has chosen kept, never a second
  /// one (owner, 2026-11-21).
  late final Future<McpServerConfig?> _builtIn = switch (_entry) {
    final entry? => switch (widget.prefill?.forServer) {
      final server? => Future.value(server),
      _ => ref.read(mcpServerRepoProvider).builtIn(entry.id),
    },
    _ => Future.value(),
  };
  final _name = TextEditingController();
  final _url = TextEditingController();
  final _secret = TextEditingController();
  final _headerName = TextEditingController();
  var _auth = McpAuthKind.none;
  var _readOnly = true;

  var _connecting = false;
  var _saving = false;
  Object? _error;

  /// The running Connect's Stop (owner, 2026-11-27, SET-52.5 A).
  LlmCancelToken? _connectCancel;

  /// What Connect listed, for [_draft]; null until it succeeds, and again
  /// once a field changes.
  List<McpToolInfo>? _tools;
  McpServerConfig? _draft;
  String? _draftSecret;
  Map<String, McpToolPolicy> _policy = const {};
  DateTime? _connectedAt;

  /// Whether a Connect has listed tools, a field changed since included:
  /// leaving without Save then asks first (owner, 2026-11-14).
  var _connected = false;

  /// For an entry whose key is required (GitHub): its built-in server has
  /// one saved on this device, so an empty field keeps it, as Context7's
  /// optional key is kept (owner, 2026-11-30, SET-57.5 B). Connect asks the
  /// key store again; this only enables it and gives the field its hint.
  var _requiredKeySaved = false;

  @override
  void initState() {
    super.initState();
    if (widget.prefill case final p?) {
      if (_entry == null) {
        _name.text = p.title;
        _auth = p.authKind;
        _url.text = p.authKind == McpAuthKind.url ? p.secret ?? p.url : p.url;
        if (p.authKind == McpAuthKind.header) {
          _headerName.text = p.headerName ?? mcpDefaultApiKeyHeader;
        }
      }
      if (_entry != null || p.authKind != McpAuthKind.url) {
        _secret.text = p.secret ?? '';
      }
      if (_entry?.readOnlyUrl != null && p.readOnly != null) {
        _readOnly = p.readOnly!;
      } else if ((_entry, p.forServer) case (
        final entry?,
        final server?,
      ) when entry.readOnlyUrl != null) {
        // The built-in server set up again starts on its own address.
        _readOnly = entry.readOnlyAt(server.url);
      }
    }
    if (_entry case final entry?
        when entry.needsSecret && entry.optionalKeyAuth == null) {
      unawaited(_readRequiredKeySaved(entry));
    }
    for (final c in [_name, _url, _secret, _headerName]) {
      // A click or a selection notifies too and changes no field: only an
      // edit makes the listed tools stale (SET-46).
      var text = c.text;
      c.addListener(() {
        if (c.text == text) return;
        text = c.text;
        _fieldsChanged();
      });
    }
    // The notification centre's link to Call goes back through this page
    // as Back does, asking first (REG-320 A).
    EditorBack.add(this, _back);
  }

  @override
  void dispose() {
    EditorBack.remove(this);
    // Leaving the page ends a Connect still running.
    _connectCancel?.cancel();
    for (final c in [_name, _url, _secret, _headerName]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _readRequiredKeySaved(McpGalleryEntry entry) async {
    try {
      final builtIn = await _builtIn;
      if (builtIn == null || builtIn.authKind != entry.authKind) return;
      final saved = await ref
          .read(mcpServerServiceProvider)
          .hasSavedSecret(builtIn);
      if (saved && mounted) setState(() => _requiredKeySaved = true);
    } on Object catch (e) {
      // A key store that can't answer keeps the field required, as before:
      // the token is typed.
      AppLog.warn('mcp', 'saved token unknown (${e.runtimeType})');
    }
  }

  /// Counts the changes to the fields, so a Connect that ran across one is
  /// not taken (SET-44).
  var _fieldsVersion = 0;

  /// A changed field makes the listed tools stale: Connect again.
  void _fieldsChanged() {
    _fieldsVersion++;
    if (_tools == null && _error == null) {
      setState(() {});
      return;
    }
    setState(() {
      _tools = null;
      _draft = null;
      _error = null;
    });
  }

  bool get _custom => _entry == null;

  McpAuthKind get _authKind => _entry?.authKind ?? _auth;

  bool get _canConnect {
    if (_connecting || _saving) return false;
    if (_custom) {
      if (_name.text.trim().isEmpty || _url.text.trim().isEmpty) return false;
      if (_auth == McpAuthKind.header && _headerName.text.trim().isEmpty) {
        return false;
      }
    }
    return switch (_authKind) {
      McpAuthKind.none || McpAuthKind.url => true,
      McpAuthKind.bearer || McpAuthKind.header =>
        _secret.text.trim().isNotEmpty || (!_custom && _requiredKeySaved),
    };
  }

  /// The server the fields describe, and its secret; for an entry, as
  /// [builtIn], the built-in server it sets up, whose key is saved on this
  /// device when [keySaved].
  (McpServerConfig, String?) _describe(
    McpServerConfig? builtIn, {
    required bool keySaved,
  }) {
    final entry = _entry;
    if (entry != null) {
      final key = _secret.text.trim();
      // An optional key (Context7) is sent only when entered; empty stays
      // keyless, unless the built-in server has one saved, which it keeps
      // (a null secret uses the saved one): Remove key on its page drops it.
      // Saved means in the key store: a server restored from a backup made
      // without keys keeps its key's kind with no key (owner, 2026-11-25,
      // SET-49.2 A). A required key (GitHub's token) is kept the same way:
      // GitHub shows a token once, when it is made (owner, 2026-11-30,
      // SET-57.5 B).
      final keptKey =
          key.isEmpty &&
          keySaved &&
          switch (entry.optionalKeyAuth) {
            final optional? => builtIn?.authKind == optional,
            null => entry.needsSecret && builtIn?.authKind == entry.authKind,
          };
      final withKey =
          entry.optionalKeyAuth != null && (key.isNotEmpty || keptKey);
      final draft = entry.draft(readOnly: _readOnly, withKey: withKey);
      return (
        builtIn == null
            ? draft
            : draft.withIdentity(builtIn.id, builtIn.createdAt),
        keptKey
            ? null
            : entry.needsSecret || withKey
            ? key
            : null,
      );
    }
    final url = _url.text.trim();
    return (
      McpServerConfig(
        id: widget.prefill?.forServer?.id ?? McpServerConfig.newId(),
        title: _name.text.trim(),
        url: _auth == McpAuthKind.url ? McpServerConfig.withoutQuery(url) : url,
        authKind: _auth,
        headerName: _auth == McpAuthKind.header
            ? _headerName.text.trim()
            : null,
        createdAt: widget.prefill?.forServer?.createdAt ?? DateTime.now(),
      ),
      switch (_auth) {
        McpAuthKind.none => null,
        McpAuthKind.url => url,
        McpAuthKind.bearer || McpAuthKind.header => _secret.text.trim(),
      },
    );
  }

  Future<void> _connect() async {
    if (_authKind == McpAuthKind.header &&
        _custom &&
        !mcpHeaderNamePattern.hasMatch(_headerName.text.trim())) {
      setState(() => _error = const _HeaderNameError());
      return;
    }
    // A query in the address is where a key would be (?apiKey=…): only the
    // URL kind keeps it, in the key store; the others would save it in the
    // database with the row.
    if (_custom &&
        _auth != McpAuthKind.url &&
        (Uri.tryParse(_url.text.trim())?.hasQuery ?? false)) {
      setState(() => _error = const _UrlQueryError());
      return;
    }
    final builtIn = await _builtIn;
    if (!mounted) return;
    final version = _fieldsVersion;
    final cancel = _connectCancel = LlmCancelToken();
    setState(() {
      _connecting = true;
      _error = null;
      _tools = null;
    });
    try {
      // Asked as Connect runs, never read: whether the key the empty field
      // would keep is there.
      final keySaved =
          builtIn != null &&
          await ref.read(mcpServerServiceProvider).hasSavedSecret(builtIn);
      if (!mounted || cancel.isCancelled) return;
      final (draft, secret) = _describe(builtIn, keySaved: keySaved);
      final tools = await ref
          .read(mcpServerServiceProvider)
          .connect(draft, secret: secret, cancel: cancel.dioToken);
      // A server whose address is entered again, or a built-in one, keeps
      // its choice for a tool listed as it was chosen.
      final kept =
          (widget.prefill?.forServer ?? builtIn)?.toolPolicy ??
          const <String, McpToolPolicy>{};
      if (!mounted || cancel.isCancelled) return;
      // A field changed while it connected: the list is for the old ones,
      // so Save isn't offered until Connect again (SET-44).
      if (version != _fieldsVersion) return;
      setState(() {
        _draft = draft;
        _draftSecret = secret;
        _tools = tools;
        _connectedAt = DateTime.now();
        _connected = true;
        // Every other tool on; Always allow for the ones Buddy reviewed as
        // read-only, Always ask for the rest (MCP_PLAN §12, decision 3;
        // owner, 2026-11-15).
        final chosen = mcpDefaultToolPolicy(draft, tools);
        _policy = {
          for (final t in tools)
            t.name: switch (kept[t.name]) {
              final saved? when !mcpToolChanged(t, saved) => saved,
              _ => chosen[t.name]!,
            },
        };
      });
    } on Object catch (e) {
      // Stopped: Connect is back, with no error.
      if (cancel.isCancelled) return;
      // The error type only: messages can carry server text.
      AppLog.warn('mcp', 'connect failed (${e.runtimeType})');
      if (mounted && version == _fieldsVersion) setState(() => _error = e);
    } finally {
      if (identical(_connectCancel, cancel)) {
        _connectCancel = null;
        if (mounted) setState(() => _connecting = false);
      }
    }
  }

  /// Connect's Stop: ends the attempt and gives Connect back at once, with
  /// no error (owner, 2026-11-27, SET-52.5 A).
  void _stopConnect() {
    _connectCancel?.cancel();
    _connectCancel = null;
    setState(() => _connecting = false);
  }

  Future<void> _save() async {
    final draft = _draft;
    final tools = _tools;
    if (draft == null || tools == null) return;
    final l10n = AppLocalizations.of(context);
    setState(() => _saving = true);
    try {
      final row = draft.copyWith(
        toolPolicy: _policy,
        // Connect just listed them: the page shows this, unasked.
        status: McpServerStatus(
          checkedAt: _connectedAt,
          listedHashes: {for (final t in tools) t.name: t.definitionHash},
        ),
      );
      await ref.read(mcpServerServiceProvider).save(row, secret: _draftSecret);
    } on EndpointSecurityException catch (e) {
      // An address the key may not go to says why, as Connect does.
      if (!mounted) return;
      Report.errorContext(context, 'mcp', mcpErrorText(l10n, e));
      setState(() => _saving = false);
      return;
    } on Object catch (e, st) {
      if (!mounted) return;
      Report.errorContext(
        context,
        'mcp',
        l10n.mcpSettingsSaveFailed,
        error: e.runtimeType,
        stack: st,
      );
      setState(() => _saving = false);
      return;
    }
    if (mounted) context.pop(true);
  }

  /// Back: leaves at once until Connect listed tools, else asks first; true
  /// once the page closed itself, false when it stays.
  Future<bool> _back() async {
    if (!_connected) {
      Navigator.of(context).pop();
      return true;
    }
    return _confirmLeave();
  }

  /// Back once Connect listed tools, unsaved: Keep editing, or Discard and
  /// leave; true once Discard closed the page.
  Future<bool> _confirmLeave() async {
    final l10n = AppLocalizations.of(context);
    final route = ModalRoute.of(context);
    final discard = await confirmDestructive(
      context,
      title: l10n.mcpSettingsDiscardTitle,
      body: l10n.mcpSettingsDiscardBody,
      actionLabel: l10n.mcpSettingsDiscard,
      cancelLabel: l10n.actionKeepEditing,
    );
    if (!discard || !mounted || route?.isActive == false) return false;
    Navigator.of(context).pop();
    return true;
  }

  Future<void> _launch(Uri uri) async {
    final l10n = AppLocalizations.of(context);
    final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!opened && mounted) {
      Report.errorContext(context, 'mcp', l10n.supportLaunchFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final entry = _entry;
    final tools = _tools;
    final draft = _draft;
    // Add's page is a custom server's: the built-in ones are never added.
    final title =
        entry?.title ??
        (widget.prefill?.forServer == null
            ? l10n.mcpGalleryTitle
            : l10n.mcpGalleryCustomTitle);
    // The back button, system Back and the back swipe all come here; on iOS,
    // where PopScope turns the page's swipe off, through GuardedBackSwipe.
    return PopScope(
      canPop: !_connected,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _confirmLeave();
      },
      child: GuardedBackSwipe(
        enabled: _connected,
        onSwipe: _confirmLeave,
        child: Scaffold(
          appBar: AppBar(
            centerTitle: true,
            leading: const TopBarBackButton(),
            leadingWidth: topBarLeadingWidth(1),
            title: Text(title),
          ),
          body: SafeArea(
            top: false,
            bottom: false,
            child: ListView(
              padding: withSystemBarBelow(
                context,
                const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                  vertical: AppSpacing.md,
                ),
              ),
              children: [
                Text(
                  mcpServerPurpose(l10n, widget.entryId),
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: AppSpacing.md),
                SettingsCard(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: switch (entry?.id) {
                        'context7' => _context7Fields(l10n, entry!),
                        'github' => _gitHubFields(l10n, entry!),
                        _ => _customFields(l10n),
                      },
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: _ConnectAction(
                    busy: _connecting,
                    onConnect: _canConnect ? _connect : null,
                    onStop: _stopConnect,
                  ),
                ),
                if (_error case final error?) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      switch (error) {
                        _HeaderNameError() => l10n.mcpSettingsErrorHeaderName,
                        _UrlQueryError() => l10n.mcpSettingsErrorUrlQuery,
                        // This page has no Add key row: its key field is
                        // above (owner, 2026-11-25, SET-49.3 A).
                        McpMissingSecretException() =>
                          l10n.mcpSettingsErrorMissingSecretSetup,
                        _ => mcpErrorText(l10n, error),
                      },
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: cs.error,
                      ),
                    ),
                  ),
                  if (error is _UrlQueryError)
                    // Its label starts on the red line above.
                    McpInlineTextButton(
                      // The URL stays as typed; it becomes the secret.
                      onPressed: () {
                        setState(() => _auth = McpAuthKind.url);
                        _secret.clear();
                        _fieldsChanged();
                      },
                      label: l10n.mcpSettingsUseUrlKey,
                    ),
                ],
                if (tools != null && draft != null) ...[
                  const SizedBox(height: AppSpacing.xl),
                  SettingsSectionLabel(label: l10n.mcpSettingsToolsLabel),
                  const SizedBox(height: AppSpacing.sm),
                  SettingsCard(
                    child: tools.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(AppSpacing.md),
                            child: Text(l10n.mcpSettingsNoTools),
                          )
                        : McpToolsCard(
                            children: [
                              for (final t in tools)
                                McpToolTile(
                                  tool: t,
                                  policy: _policy[t.name]!,
                                  reviewedReadOnly: mcpReviewedReadOnly(
                                    draft,
                                    t.name,
                                  ),
                                  onChanged: (p) => setState(
                                    () => _policy = {..._policy, t.name: p},
                                  ),
                                ),
                            ],
                          ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  SettingsInfoBanner(
                    text: mcpDataNotice(
                      l10n,
                      mcpHost(draft.url),
                      entry?.company,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: FilledButton(
                      onPressed: _saving ? null : _save,
                      child: Text(l10n.actionSave),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _help(String text) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }

  /// A key field. With large text its name goes above it, where it wraps:
  /// a floating label has one line, cut to "API key (optio…" at 320 px.
  Widget _secretField(String label, {String? hint}) {
    final large = McpServerTile.largeText(context);
    final field = TextField(
      controller: _secret,
      obscureText: true,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(
        labelText: large ? null : label,
        hintText: hint,
      ),
      contextMenuBuilder: appTextContextMenu,
    );
    if (!large) return field;
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: AppSpacing.xs),
          field,
        ],
      ),
    );
  }

  /// Its icon starts on the help text above.
  Widget _link(String label, Uri uri) => McpInlineTextButton(
    onPressed: () => _launch(uri),
    icon: AppIcons.externalLink,
    label: label,
  );

  List<Widget> _gitHubFields(AppLocalizations l10n, McpGalleryEntry entry) => [
    // Left empty, the saved token is kept; the hint, shown while the field is
    // focused, says so (owner, 2026-11-30, SET-57.5 B).
    _secretField(
      l10n.mcpSettingsGitHubToken,
      hint: _requiredKeySaved ? l10n.mcpSettingsKeepSavedToken : null,
    ),
    const SizedBox(height: AppSpacing.sm),
    _help(l10n.mcpSettingsGitHubTokenHelp(entry.host)),
    if (entry.helpUrl case final url?) _link(l10n.mcpSettingsGitHubCreate, url),
    const SizedBox(height: AppSpacing.sm),
    Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(
                child: Text(
                  l10n.mcpSettingsGitHubReadOnly,
                  style: Theme.of(context).textTheme.bodyLarge,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              _help(l10n.mcpSettingsGitHubReadOnlyHelp),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        AppSwitch(
          value: _readOnly,
          label: l10n.mcpSettingsGitHubReadOnly,
          onChanged: (v) {
            setState(() => _readOnly = v);
            _fieldsChanged();
          },
        ),
      ],
    ),
  ];

  List<Widget> _context7Fields(AppLocalizations l10n, McpGalleryEntry entry) =>
      [
        _secretField(l10n.mcpSettingsContext7Key),
        const SizedBox(height: AppSpacing.sm),
        _help(l10n.mcpSettingsContext7Help),
        if (entry.helpUrl case final url?)
          _link(l10n.mcpSettingsContext7GetKey, url),
      ];

  List<Widget> _customFields(AppLocalizations l10n) => [
    TextField(
      controller: _name,
      decoration: InputDecoration(labelText: l10n.mcpSettingsName),
      contextMenuBuilder: appTextContextMenu,
    ),
    const SizedBox(height: AppSpacing.md),
    TextField(
      controller: _url,
      // A URL that carries its secret is the secret: hidden like a token.
      obscureText: _auth == McpAuthKind.url,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: TextInputType.url,
      decoration: InputDecoration(
        labelText: _auth == McpAuthKind.url
            ? l10n.mcpSettingsSecretUrl
            : l10n.mcpSettingsUrl,
        hintText: 'https://example.com/mcp',
      ),
      contextMenuBuilder: appTextContextMenu,
    ),
    const SizedBox(height: AppSpacing.md),
    MenuPickerField<McpAuthKind>.field(
      label: l10n.mcpSettingsAuth,
      value: _auth,
      items: McpAuthKind.values,
      itemLabel: (k) => mcpAuthLabel(l10n, k),
      onChanged: (k) {
        if (k == _auth) return;
        setState(() => _auth = k);
        _secret.clear();
        // Most servers that take a key in a header name it X-API-Key; the
        // field stays editable for the ones that don't.
        if (k == McpAuthKind.header && _headerName.text.trim().isEmpty) {
          _headerName.text = mcpDefaultApiKeyHeader;
        }
        _fieldsChanged();
      },
    ),
    const SizedBox(height: AppSpacing.sm),
    _help(mcpAuthHelp(l10n, _auth)),
    ...switch (_auth) {
      McpAuthKind.none || McpAuthKind.url => const <Widget>[],
      McpAuthKind.bearer => [
        const SizedBox(height: AppSpacing.md),
        _secretField(l10n.mcpSettingsBearerToken),
      ],
      McpAuthKind.header => [
        const SizedBox(height: AppSpacing.md),
        TextField(
          controller: _headerName,
          autocorrect: false,
          enableSuggestions: false,
          decoration: InputDecoration(labelText: l10n.mcpSettingsHeaderName),
          contextMenuBuilder: appTextContextMenu,
        ),
        const SizedBox(height: AppSpacing.md),
        _secretField(l10n.mcpSettingsHeaderValue),
      ],
    },
  ];
}

/// Connect, which becomes its own Stop in its place while it runs, as Test
/// connection does: the filled button outlined in error red with the stop
/// icon (`LabeledStop`). The slot is as wide as the wider of the two, so
/// neither label wraps (停止 with its icon is wider than 连接), and the hidden
/// Connect keeps it while the Stop shows (owner, 2026-11-27, SET-52.5 A).
class _ConnectAction extends StatelessWidget {
  const _ConnectAction({
    required this.busy,
    required this.onConnect,
    required this.onStop,
  });

  final bool busy;
  final VoidCallback? onConnect;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    Widget stop({required VoidCallback? onPressed, double? width}) =>
        FilledButton.icon(
          onPressed: onPressed,
          style: LabeledStop.style(context).copyWith(
            fixedSize: width == null
                ? null
                : WidgetStatePropertyAll(Size.fromWidth(width)),
          ),
          icon: LabeledStop.icon(context),
          label: Text(LabeledStop.label(context)),
        );
    // The hidden button can't keep the focus, so its Stop takes it.
    return StopFocusHandoff(
      child: IntrinsicWidth(
        child: Stack(
          fit: StackFit.passthrough,
          children: [
            // Its width only, never shown or reached.
            Visibility(
              visible: false,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: stop(onPressed: null),
            ),
            Visibility(
              visible: !busy,
              maintainSize: true,
              maintainAnimation: true,
              maintainState: true,
              child: FilledButton(
                onPressed: onConnect,
                child: Text(AppLocalizations.of(context).mcpSettingsConnect),
              ),
            ),
            if (busy)
              Positioned.fill(
                child: LayoutBuilder(
                  // Centred so the Stop keeps the button's painted height
                  // inside the tap-target slot, at the slot's full width.
                  builder: (context, constraints) => Center(
                    child: stop(onPressed: onStop, width: constraints.maxWidth),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Connect refused a custom header name before any request.
class _HeaderNameError {
  const _HeaderNameError();
}

/// Connect refused an address with a query under an auth kind other than
/// API key in the URL, before any request.
class _UrlQueryError {
  const _UrlQueryError();
}
