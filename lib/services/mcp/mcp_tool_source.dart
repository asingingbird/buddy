import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show CancelToken;

import '../../core/remote_endpoint.dart';
import '../../data/repos/mcp_server_repo.dart' show McpToolPolicy;
import '../../domain/llm/tool_approval_policy.dart';
import '../network/proxy_tunnel.dart';
import 'mcp_server.dart' show McpToolResult;

/// A server's own description of how a tool behaves (MCP `ToolAnnotations`).
///
/// The spec calls these hints untrusted: Buddy shows them, and never lets them
/// allow a call on their own (MCP_PLAN §6.3).
class McpToolAnnotations {
  const McpToolAnnotations({this.readOnlyHint, this.destructiveHint});

  factory McpToolAnnotations.fromJson(Object? json) => json is Map
      ? McpToolAnnotations(
          readOnlyHint: json['readOnlyHint'] is bool
              ? json['readOnlyHint'] as bool
              : null,
          destructiveHint: json['destructiveHint'] is bool
              ? json['destructiveHint'] as bool
              : null,
        )
      : const McpToolAnnotations();

  /// Null when the server did not say; the spec's default is false.
  final bool? readOnlyHint;

  /// Null when the server did not say; the spec's default is true, and the
  /// hint means something only for a tool that is not read-only.
  final bool? destructiveHint;

  /// Whether the tool may change or delete things, read with the spec's
  /// defaults: a tool that claims nothing is treated as destructive.
  bool get mayDestroy => readOnlyHint != true && destructiveHint != false;
}

/// One tool an MCP server lists (`tools/list`).
class McpToolInfo {
  McpToolInfo({
    required this.name,
    this.title,
    this.description = '',
    required this.inputSchema,
    this.annotations = const McpToolAnnotations(),
  });

  /// Reads one `tools/list` entry; null when it has no usable name or schema.
  static McpToolInfo? fromJson(Object? json) {
    if (json is! Map) return null;
    final name = json['name'];
    final schema = json['inputSchema'];
    if (name is! String || name.isEmpty || schema is! Map) return null;
    final annotations = json['annotations'];
    final title = json['title'] is String
        ? json['title'] as String
        : (annotations is Map && annotations['title'] is String
              ? annotations['title'] as String
              : null);
    return McpToolInfo(
      name: name,
      title: title == null || title.trim().isEmpty ? null : title,
      description: json['description'] is String
          ? json['description'] as String
          : '',
      inputSchema: Map<String, dynamic>.from(schema),
      annotations: McpToolAnnotations.fromJson(annotations),
    );
  }

  /// The MCP name `tools/call` uses.
  final String name;

  /// The display name, when the server gives one.
  final String? title;
  final String description;

  /// The tool's JSON Schema input, as the server sent it.
  final Map<String, dynamic> inputSchema;
  final McpToolAnnotations annotations;

  /// [title], else [name].
  String get displayTitle => title ?? name;

  /// The `tools/list` entry this was read from, as far as Buddy reads one:
  /// [fromJson] gives back an equal tool, with the same [definitionHash].
  Map<String, Object?> toJson() => {
    'name': name,
    'title': ?title,
    'description': description,
    'inputSchema': inputSchema,
    'annotations': {
      'readOnlyHint': ?annotations.readOnlyHint,
      'destructiveHint': ?annotations.destructiveHint,
    },
  };

  /// The user's choice for this tool as it is now: its hash and definition
  /// pinned (MCP_PLAN §6.3).
  McpToolPolicy policy({
    required bool on,
    ToolApprovalPolicy approval = ToolApprovalPolicy.alwaysAsk,
  }) => McpToolPolicy(
    on: on,
    approval: approval,
    hash: definitionHash,
    definition: toJson(),
  );

  /// SHA-256 of what the user approved: the name, title, description,
  /// canonical input schema and the `readOnlyHint`/`destructiveHint` they
  /// saw. A server that changes any of them changes this, and the tool is
  /// not offered until the user reviews it again (MCP_PLAN §6.3).
  late final String definitionHash = sha256
      .convert(
        utf8.encode(
          jsonEncode([
            name,
            title,
            description,
            canonicalJson(inputSchema),
            annotations.readOnlyHint,
            annotations.destructiveHint,
          ]),
        ),
      )
      .toString();

  /// [value] with every object's keys sorted, so equal schemas hash equally
  /// whatever order the server sends their keys in.
  static Object? canonicalJson(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => '$k').toList()..sort();
      return {for (final k in keys) k: canonicalJson(value[k])};
    }
    if (value is List) return [for (final v in value) canonicalJson(v)];
    return value;
  }
}

/// Where tools come from: a remote MCP server ([RemoteMcpServer]) today.
abstract interface class McpToolSource {
  /// The server's `mcp_servers.id`.
  String get id;

  /// The server's name, e.g. "Context7".
  String get title;

  /// The server's tools, from a cache the server's `ttlMs` bounds unless
  /// [refresh] asks for a new list.
  Future<List<McpToolInfo>> listTools({bool refresh = false});

  /// Runs [name] with [args]. Protocol and transport failures throw an
  /// [McpException]; a tool's own failure is a result with `isError`.
  Future<McpToolResult> callTool(
    String name,
    Map<String, dynamic> args, {
    CancelToken? cancel,
  });
}

/// Why talking to an MCP server failed.
sealed class McpException implements Exception {
  const McpException(this.message);
  final String message;
  @override
  String toString() => '$runtimeType: $message';
}

/// The server refused the credential (HTTP 401 or 403): the user signs in
/// again or replaces the token.
class McpAuthException extends McpException {
  const McpAuthException(this.status)
    : super('The server refused the sign-in (HTTP $status).');
  final int status;
}

/// The server answered with an HTTP error Buddy has no better name for.
class McpHttpException extends McpException {
  const McpHttpException(this.status)
    : super('The server answered HTTP $status.');
  final int status;
}

/// The server needs a secret and none is saved (or the key store could not
/// read it): the user enters the token again.
class McpMissingSecretException extends McpException {
  const McpMissingSecretException()
    : super('No sign-in token is saved for this server.');
}

/// The server has no address: a backup made without keys left it out, as
/// it may hold a secret (DATA-50 A). The user enters it again; until then
/// nothing connects to the server.
class McpMissingAddressException extends McpException {
  const McpMissingAddressException()
    : super('No address is saved for this server.');
}

/// The server sent the request elsewhere. Buddy follows a redirect only on
/// the same origin, so a token never reaches another host (MCP_PLAN §6.4).
class McpRedirectException extends McpException {
  const McpRedirectException(this.origin)
    : super('The server redirected to another address: $origin');

  /// The destination's origin only (never its path or query).
  final String origin;
}

/// A JSON-RPC error from the server.
class McpRpcException extends McpException {
  const McpRpcException(this.code, String message) : super(message);
  final int code;
}

/// The server spoke no protocol version Buddy supports, or sent something
/// that is not MCP.
class McpProtocolException extends McpException {
  const McpProtocolException(super.message);
}

/// The server could not be reached.
class McpNetworkException extends McpException {
  const McpNetworkException(super.message, {this.proxy});

  /// The user's proxy, when it is what failed: Settings names it, and where
  /// to fix it, rather than the server (owner, 2026-11-27, SET-51.7 A). Its
  /// address never goes in [message], which the model reads (DATA-61).
  final ProxyException? proxy;
}

/// The server's certificate isn't one this device trusts (a self-signed
/// server, a network or antivirus that inspects https): the model reads
/// MCP's own sentence, and Settings names the certificate, as Chat does
/// (owner, 2026-11-30, LLM-58.1 A).
class McpCertificateException extends McpNetworkException {
  const McpCertificateException()
    : super("The server's certificate isn't valid.");
}

/// A call Buddy cut off itself, not the server's failure: its client was
/// closed (the server deleted, or saved again in Settings) or the server
/// waits in a Delete's Undo window. The model and the call's details read
/// "Could not reach the server.", as for the network (REG-303 line 8); the
/// server's saved status keeps what its last ask found (REG-315 line 4).
class McpClosedException extends McpNetworkException {
  const McpClosedException() : super('Could not reach the server.');
}

/// The call took longer than [McpClient.timeout].
class McpTimeoutException extends McpException {
  const McpTimeoutException() : super('The server did not answer in time.');
}

/// The user stopped the call.
class McpCancelledException extends McpException {
  const McpCancelledException() : super('Stopped.');
}

/// The server answered a call by asking for more input (an
/// `input_required` result), which Buddy can't collect yet: it declares no
/// client capabilities. The model gets [message] as the call's output and
/// it counts as the server's, as before; the call's details say it in the
/// app's language (owner, 2026-11-18, REG-263.31 A).
class McpInputRequiredException extends McpException {
  const McpInputRequiredException()
    : super("This tool needs input the app can't collect yet.");
}

/// [mcpErrorCode] of [McpCancelledException]: the user pressed Stop.
const mcpStoppedCode = 'stopped';

/// [error] as a server's row keeps it (`McpServerStatus.error`), so its
/// page can say why the last ask failed without asking again, and as a
/// failed tool call's step keeps it (`ToolStep.failure`), so its details
/// say why in the app's language (C67-8): the kind and what Settings says
/// of it, never a request URL. [mcpErrorFromCode] reads it back. A server's
/// row never keeps [mcpStoppedCode]: Stop isn't the server's doing.
String mcpErrorCode(Object error) => switch (error) {
  McpAuthException(:final status) => 'auth:$status',
  McpHttpException(:final status) => 'http:$status',
  McpMissingSecretException() => 'missingSecret',
  McpMissingAddressException() => 'missingAddress',
  McpRedirectException(:final origin) => 'redirect:$origin',
  McpRpcException(:final code, :final message) =>
    // The server's own words, as Settings showed them; kept short.
    'rpc:$code:${message.length > 300 ? message.substring(0, 300) : message}',
  McpProtocolException() => 'protocol',
  // The proxy's kind and address, so a server's row and a tool call's
  // details name it later too; both are the user's, never the model's.
  McpNetworkException(proxy: final proxy?) =>
    'proxy:${proxy.kind.name}:${proxy.proxy}',
  McpCertificateException() => 'certificate',
  McpNetworkException() => 'network',
  McpTimeoutException() => 'timeout',
  McpCancelledException() => mcpStoppedCode,
  McpInputRequiredException() => 'inputRequired',
  EndpointSecurityException(
    reason: EndpointSecurityReason.embeddedCredentials,
  ) =>
    'userinfo',
  EndpointSecurityException() => 'insecure',
  FormatException() => 'address',
  _ => 'other',
};

/// The error [code] stands for, for `mcpErrorText`; an unknown code is a
/// general error.
Object mcpErrorFromCode(String code) {
  final colon = code.indexOf(':');
  final kind = colon < 0 ? code : code.substring(0, colon);
  final rest = colon < 0 ? '' : code.substring(colon + 1);
  final status = int.tryParse(rest) ?? 0;
  return switch (kind) {
    'auth' => McpAuthException(status),
    'http' => McpHttpException(status),
    'missingSecret' => const McpMissingSecretException(),
    'missingAddress' => const McpMissingAddressException(),
    'redirect' => McpRedirectException(rest),
    'rpc' => McpRpcException(
      int.tryParse(rest.split(':').first) ?? 0,
      rest.contains(':') ? rest.substring(rest.indexOf(':') + 1) : '',
    ),
    'protocol' => const McpProtocolException(''),
    'proxy' => switch (ProxyFailureKind.values.asNameMap()[rest
        .split(':')
        .first]) {
      final kind? => McpNetworkException(
        '',
        proxy: ProxyException(kind, rest.substring(rest.indexOf(':') + 1)),
      ),
      null => const McpNetworkException(''),
    },
    'certificate' => const McpCertificateException(),
    'network' => const McpNetworkException(''),
    'timeout' => const McpTimeoutException(),
    mcpStoppedCode => const McpCancelledException(),
    'inputRequired' => const McpInputRequiredException(),
    'userinfo' => const EndpointSecurityException(
      EndpointSecurityReason.embeddedCredentials,
    ),
    'insecure' => const EndpointSecurityException(
      EndpointSecurityReason.insecureTransport,
    ),
    'address' => const FormatException(),
    _ => StateError(code),
  };
}
