import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/log.dart';
import '../../../data/repos/mcp_server_repo.dart';
import '../../../data/repos/repos_provider.dart';
import '../../../l10n/app_localizations.dart';
import '../../../services/mcp/mcp_gallery.dart';
import '../../../services/mcp/mcp_providers.dart';
import '../../../services/notification/notification_service.dart';
import '../../../services/notification/report.dart';
import '../../../ui/file_picking.dart';
import '../../../ui/file_type_groups.dart';
import '../../../ui/widgets/save_document_action.dart';
import '../../agents/agent_sharing.dart' show importAgentOrSkill, shareFileName;
import '../../agents/buddy_share.dart';
import '../../agents/library_page.dart';
import 'mcp_server_setup_screen.dart';
import 'mcp_widgets.dart';

/// Sharing one MCP server as a file another Buddy imports (owner,
/// 2026-11-16; MCP_PLAN §6.1 "Sharing"): a Buddy share file (`.bs`, as an
/// agent's or a skill's),
/// UTF-8 JSON whose `format` says it is a server.
///
/// ```json
/// {
///   "format": "buddy.mcpServer/1",
///   "server": {
///     "title": "GitHub",
///     "url": "https://api.githubcopilot.com/mcp/",
///     "authKind": "bearer",
///     "headerName": "X-API-Key",
///     "galleryId": "github"
///   },
///   "key": "…"
/// }
/// ```
///
/// `headerName` only for `authKind` `header`; `galleryId` only for a gallery
/// entry; `key` only when the user chose to include it: the token or header
/// value, or for `authKind` `url` the whole address with its query. The
/// address under `server` never has a query. Tool choices, approval
/// policies and status never travel: the importing Buddy connects, and its
/// user chooses them, as for any server they add.
const mcpShareExt = buddyShareExt;

/// The `format` of a shared server file this build writes and reads.
const mcpShareFormat = 'buddy.mcpServer/1';

const _typeGroup = XTypeGroup(
  extensions: [mcpShareExt, 'json'],
  uniformTypeIdentifiers: ['public.data', 'public.json'],
  mimeTypes: ['application/json', 'application/octet-stream'],
);

/// A server file is a few lines; anything past this isn't one.
const _maxImportBytes = 64 * 1024;

/// A share file past this is neither a server nor an agent: the Agents
/// page's limit.
const _maxShareBytes = 20 * 1024 * 1024;

/// A shared server file, read: the add page it opens ([entryId]) and what
/// that page starts with.
class McpShareDocument {
  const McpShareDocument({required this.entryId, required this.prefill});

  /// A gallery id this build knows, or [mcpCustomServerId].
  final String entryId;
  final McpServerPrefill prefill;

  /// [server] as a shared file, with [key] when the user included it, and
  /// without its address when [withAddress] is false (a personal address
  /// that may hold a secret, shared without the key) or it has none yet
  /// (a backup made without keys left it out).
  static String encode(
    McpServerConfig server, {
    String? key,
    bool withAddress = true,
  }) => const JsonEncoder.withIndent('  ').convert({
    'format': mcpShareFormat,
    'server': {
      'title': server.title,
      if (withAddress && !server.needsAddress)
        'url': McpServerConfig.withoutQuery(server.url),
      'authKind': server.authKind.name,
      if (server.authKind == McpAuthKind.header)
        'headerName': server.headerName,
      if (server.galleryId != null) 'galleryId': server.galleryId,
    },
    if (key != null && key.trim().isNotEmpty) 'key': key.trim(),
  });

  /// Reads [text]; a [FormatException] for anything that isn't a server
  /// file this build can add: another format, an address that isn't http
  /// or https, an authentication it doesn't know, or a header name HTTP
  /// doesn't allow. A custom server's address may be absent (shared without
  /// a personal address): the add page's URL field starts empty. The address
  /// is checked again when the user connects.
  static McpShareDocument parse(String text) {
    final raw = jsonDecode(text);
    if (raw is! Map<String, Object?> || raw['format'] != mcpShareFormat) {
      throw const FormatException('not a Buddy MCP server file');
    }
    final server = raw['server'];
    final key = raw['key'];
    if (server is! Map<String, Object?> || (key != null && key is! String)) {
      throw const FormatException('malformed server');
    }
    final title = server['title'] ?? '';
    final url = server['url'];
    final authName = server['authKind'] ?? McpAuthKind.none.name;
    final headerName = server['headerName'];
    final galleryId = server['galleryId'];
    if (title is! String ||
        (url != null && url is! String) ||
        authName is! String ||
        (galleryId != null && galleryId is! String)) {
      throw const FormatException('malformed server');
    }
    final entry = mcpGalleryEntry(galleryId as String?);
    final auth = McpAuthKind.values
        .where((k) => k.name == authName)
        .firstOrNull;
    if (auth == null) throw const FormatException('unknown sign-in');
    if (url is String) {
      final uri = Uri.tryParse(url.trim());
      if (uri == null ||
          uri.host.isEmpty ||
          (uri.scheme != 'https' && uri.scheme != 'http')) {
        throw const FormatException('unusable server');
      }
    } else if (entry != null) {
      throw const FormatException('gallery entry without its address');
    }
    if (auth == McpAuthKind.header &&
        (headerName is! String || !mcpHeaderNamePattern.hasMatch(headerName))) {
      throw const FormatException('unusable header name');
    }
    final secret = (key as String?)?.trim();
    return McpShareDocument(
      entryId: entry?.id ?? mcpCustomServerId,
      prefill: McpServerPrefill(
        title: title.trim(),
        url: url is String ? McpServerConfig.withoutQuery(url) : '',
        authKind: auth,
        headerName: auth == McpAuthKind.header ? headerName as String : null,
        secret: secret == null || secret.isEmpty ? null : secret,
        // Full access only at the entry's own full address; any other
        // starts read-only, as the page does (REG-276 line 10).
        readOnly: entry?.readOnlyUrl == null || url is! String
            ? null
            : !entry!.servesAt(url) || entry.readOnlyAt(url),
      ),
    );
  }
}

/// Settings › MCP servers' Import: a shared server file, by Import or
/// dropped on the page.
LibraryImport mcpServerImport(AppLocalizations l10n) => LibraryImport(
  run: importMcpServer,
  dropHint: l10n.mcpImportDropHint,
  refused: l10n.mcpImportNotValid,
);

/// Reads a shared server file ([dropped], the user's original, never deleted,
/// or handed on by the agents' import, which a `.bs` opened from another app
/// goes to; or one the user picks) and
/// opens the add page with it filled in: the user connects, chooses the
/// tools and saves, as for any server. A custom server already added at
/// the same address is said to be first, with Open and Add a copy (owner,
/// 2026-11-18, SET-41.1 A); a built-in server's file opens that server's
/// setup page, which saves as it (owner, 2026-11-21).
Future<void> importMcpServer(
  BuildContext context,
  WidgetRef ref, {
  XFile? dropped,
}) async {
  final l10n = AppLocalizations.of(context);
  final notifications = ref.read(notificationServiceProvider.notifier);
  final file =
      dropped ??
      // As large as a share file may be: on Android the runner copies
      // nothing past this, and an agent's .bs over 64 KiB would be read as
      // nothing (REG-309 line 4). The size checks below refuse the rest.
      (await pickFiles(
        _typeGroup,
        l10n.fileFilterMcpServer,
        settings: ref.read(settingsRepoProvider),
        multiple: false,
        limit: _maxShareBytes,
      )).firstOrNull;
  if (file == null) return;
  final McpShareDocument doc;
  // What a share file was found to hold, for the refusal's words.
  BuddyShareKind? shareKind;
  final shareFile = isBuddyShareName(file.name);
  try {
    // A share file may hold an agent instead, which may be as large as the
    // Agents page takes.
    if (await file.length() > (shareFile ? _maxShareBytes : _maxImportBytes)) {
      throw const FormatException();
    }
    final bytes = await file.readAsBytes();
    final text = utf8.decode(bytes);
    // A share file holding an agent or skill goes to the Agents and Skills
    // pages' import, as if picked there (owner, 2026-11-21); this copy is
    // removed below once it has read it.
    shareKind = shareFile ? buddyShareKindOf(text) : null;
    if (shareKind == BuddyShareKind.agentOrSkill) {
      if (context.mounted) {
        await importAgentOrSkill(context, ref, dropped: file);
      }
      return;
    }
    if (bytes.length > _maxImportBytes) throw const FormatException();
    doc = McpShareDocument.parse(text);
  } on FormatException {
    AppLog.warn('mcp', 'import: not a server file');
    notifications.flash(
      // A share file not found to hold a server may have held any of the
      // three.
      shareFile && shareKind != BuddyShareKind.mcpServer
          ? l10n.shareImportNotValid
          : l10n.mcpImportNotValid,
      level: NotificationLevel.warning,
    );
    return;
  } finally {
    if (dropped == null) await deletePickedCopies([file]);
  }
  // A built-in server's file sets up that server, as its own setup page
  // does, never a second one (owner, 2026-11-21): its key, read-only or
  // not, and its tools.
  if (doc.entryId != mcpCustomServerId) {
    final McpServerConfig? builtIn;
    try {
      builtIn = await ref.read(mcpServerRepoProvider).builtIn(doc.entryId);
    } on Object catch (e) {
      AppLog.warn('mcp', 'import: servers unreadable (${e.runtimeType})');
      return;
    }
    if (!context.mounted) return;
    final p = doc.prefill;
    await context.push<bool>(
      '/settings/mcp/add/${doc.entryId}',
      extra: McpServerPrefill(
        title: p.title,
        url: p.url,
        authKind: p.authKind,
        headerName: p.headerName,
        secret: p.secret,
        readOnly: p.readOnly,
        forServer: builtIn,
      ),
    );
    return;
  }
  final added = await _addedAtSameAddress(ref, doc);
  if (!context.mounted) return;
  if (added != null) {
    final choice = await showDialog<McpImportAddedChoice>(
      context: context,
      builder: (_) => McpImportAddedDialog(name: added.title),
    );
    if (choice == null || !context.mounted) return;
    if (choice == McpImportAddedChoice.open) {
      await context.push<void>('/settings/mcp/server/${added.id}');
      return;
    }
  }
  await context.push<bool>(
    '/settings/mcp/add/${doc.entryId}',
    extra: doc.prefill,
  );
}

/// The server in the user's list (one in its delete's Undo window aside) at
/// [doc]'s address: any case, without a query or a last `/`. None when the
/// file leaves the address out, or the list can't be read (the add page
/// opens, as before).
Future<McpServerConfig?> _addedAtSameAddress(
  WidgetRef ref,
  McpShareDocument doc,
) async {
  String norm(String url) {
    final t = McpServerConfig.withoutQuery(url).toLowerCase();
    return t.endsWith('/') ? t.substring(0, t.length - 1) : t;
  }

  if (doc.prefill.url.trim().isEmpty) return null;
  final address = norm(doc.prefill.url);
  final pending = ref.read(pendingMcpRemovalsProvider);
  try {
    return (await ref.read(mcpServerRepoProvider).listed())
        .where(
          (s) =>
              !pending.contains(s.id) &&
              !s.needsAddress &&
              norm(s.url) == address,
        )
        .firstOrNull;
  } on Object catch (e) {
    AppLog.warn('mcp', 'import: servers unreadable (${e.runtimeType})');
    return null;
  }
}

/// The answer of [McpImportAddedDialog]; null is Cancel.
enum McpImportAddedChoice { open, addCopy }

/// Import of a server already in the user's list at the same address:
/// Open it (its page), Add a copy (the add page, as for a new one) or Cancel
/// (owner, 2026-11-18, SET-41.1 A).
class McpImportAddedDialog extends StatelessWidget {
  const McpImportAddedDialog({super.key, required this.name});

  /// The added server's name.
  final String name;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(l10n.mcpImportAddedTitle(name)),
      content: Text(l10n.mcpImportAddedBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, McpImportAddedChoice.addCopy),
          child: Text(l10n.mcpImportAddCopy),
        ),
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, McpImportAddedChoice.open),
          child: Text(l10n.mcpImportOpenAdded),
        ),
      ],
    );
  }
}

/// Share on a server's row: asks first whether the file takes the server's
/// key, when one is saved for it or its address looks personal (owner,
/// 2026-11-16; without it is the default), then saves or shares the file as
/// an agent's is. Without the key, a personal address is left out too: the
/// importer enters their own. With no key saved, the question is about the
/// personal address alone (owner, 2026-11-18, REG-276.9 A). A server that
/// needs a key but has none saved (Needs a key), at an ordinary address, is
/// shared without asking.
Future<void> shareMcpServer(
  BuildContext context,
  WidgetRef ref,
  McpServerConfig server,
) async {
  final l10n = AppLocalizations.of(context);
  final service = ref.read(mcpServerServiceProvider);
  String? key;
  var withAddress = true;
  try {
    // A gallery entry's address is the gallery's, never personal.
    final personal = mcpServerAddressMayHoldSecret(server);
    // Asked without reading the key: it is read only for Include key.
    final saved = await service.hasSavedSecret(server);
    if (saved || personal) {
      if (!context.mounted) return;
      final choice = await showDialog<McpShareKeyChoice>(
        context: context,
        builder: (_) => McpShareKeyDialog(
          server: server,
          personalAddress: personal,
          keySaved: saved,
        ),
      );
      if (choice == null || !context.mounted) return;
      if (choice == McpShareKeyChoice.withKey) {
        if (saved) key = await service.secretToShare(server);
      } else {
        withAddress = !personal;
      }
    }
  } on Object catch (e) {
    AppLog.warn('mcp', 'share: key unreadable (${e.runtimeType})');
    if (context.mounted) Report.errorFrom(ref, 'mcp', l10n.shareNotSaved);
    return;
  }
  if (!context.mounted) return;
  final result = await saveDocument(
    settings: ref.read(settingsRepoProvider),
    text: McpShareDocument.encode(server, key: key, withAddress: withAddress),
    suggestedName: shareFileName(server.title, mcpShareExt),
    mimeType: 'application/json',
    acceptedTypeGroups: [
      FileTypeGroups.labeled(_typeGroup, l10n.fileFilterMcpServer),
    ],
    shareSubject: server.title,
  );
  if (context.mounted && result.outcome == SaveDocumentOutcome.failed) {
    Report.errorFrom(ref, 'mcp', l10n.shareNotSaved);
  }
}

/// The answer of [McpShareKeyDialog]; null is Cancel.
enum McpShareKeyChoice { withoutKey, withKey }

/// Whether a shared server file takes the server's key: Share without key
/// (the default), Include key, or Cancel. For a [personalAddress] it says
/// the address may be a secret too, and goes with the key. With no key
/// saved ([keySaved] false), only such an address is asked about, in its
/// own words: Share without address (the default), Include address, or
/// Cancel (owner, 2026-11-18, REG-276.9 A).
class McpShareKeyDialog extends StatelessWidget {
  const McpShareKeyDialog({
    super.key,
    required this.server,
    this.personalAddress = false,
    this.keySaved = true,
  });

  final McpServerConfig server;
  final bool personalAddress;

  /// Whether a key is saved for [server].
  final bool keySaved;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final addressOnly = personalAddress && !keySaved;
    return AlertDialog(
      title: Text(
        addressOnly
            ? l10n.mcpShareAddressTitle(server.title)
            : l10n.mcpShareKeyTitle(server.title),
      ),
      content: Text(
        addressOnly
            ? l10n.mcpShareAddressBody
            : personalAddress
            ? '${l10n.mcpShareKeyBody}\n\n${l10n.mcpShareAddressNote}'
            : l10n.mcpShareKeyBody,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, McpShareKeyChoice.withKey),
          child: Text(
            addressOnly ? l10n.mcpShareWithAddress : l10n.mcpShareWithKey,
          ),
        ),
        FilledButton(
          autofocus: true,
          onPressed: () => Navigator.pop(context, McpShareKeyChoice.withoutKey),
          child: Text(
            addressOnly ? l10n.mcpShareWithoutAddress : l10n.mcpShareWithoutKey,
          ),
        ),
      ],
    );
  }
}
