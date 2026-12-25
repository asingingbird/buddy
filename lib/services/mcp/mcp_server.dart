import 'dart:async';
import 'dart:convert';

import '../../domain/llm/llm.dart';
import '../llm/tools/buddy_tool.dart';

/// One tool an in-process MCP server exposes: its MCP name, description and
/// JSON Schema input, plus the handler.
class McpTool {
  const McpTool({
    required this.name,
    required this.description,
    required this.inputSchema,
    required this.handler,
  });

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;
  final Future<McpToolResult> Function(Map<String, dynamic> args) handler;

  /// The MCP `tools/list` entry.
  Map<String, Object?> toListEntry() => {
    'name': name,
    'description': description,
    'inputSchema': inputSchema,
  };
}

/// An MCP `tools/call` result: structured content plus an error flag, and for
/// remote servers the content the tool card shows ([links], [images]).
class McpToolResult {
  const McpToolResult(
    this.structured, {
    this.isError = false,
    this.text,
    this.display,
    this.links = const [],
    this.images = const [],
  });

  /// The result as JSON (MCP `structuredContent`).
  final Object? structured;
  final bool isError;

  /// Optional text form; defaults to the JSON of [structured].
  final String? text;

  /// The result as a call's details show it, when that differs from what
  /// the model gets ([asText]): a remote server's own text, without Buddy's
  /// notes to the model about pictures, audio and files (owner, 2026-11-18,
  /// REG-276.8 A).
  final String? display;

  /// `resource_link` items, listed in the tool card.
  final List<McpResourceLink> links;

  /// `image` items, shown in the tool card.
  final List<McpImage> images;

  String get asText =>
      text ?? const JsonEncoder.withIndent('  ').convert(structured);

  factory McpToolResult.error(String message) =>
      McpToolResult({'error': message}, isError: true, text: message);
}

/// A `resource_link` content item.
class McpResourceLink {
  const McpResourceLink({required this.uri, this.name = '', this.mimeType});
  final String uri;
  final String name;
  final String? mimeType;
}

/// An `image` content item: base64 [data] of type [mimeType].
class McpImage {
  const McpImage({required this.data, required this.mimeType});
  final String data;
  final String mimeType;
}

/// The Model Context Protocol's tool model — `tools/list`, `tools/call`,
/// JSON Schema inputs and structured results — over an IN-PROCESS transport:
/// no separate process, socket or port, nothing
/// reachable from outside the app (design §7.7).
///
/// Built to the MCP shape so its tools are typed, discoverable and testable,
/// and so the same interface can carry external servers if Buddy ever
/// supports them.
abstract class McpServer {
  /// The server's name; tool names are namespaced with it.
  String get name;

  List<McpTool> get tools;

  /// `tools/list`.
  List<Map<String, Object?>> listTools() => [
    for (final t in tools) t.toListEntry(),
  ];

  /// `tools/call`. Inputs are checked against the tool's schema first, so a
  /// handler only ever sees well-shaped arguments.
  Future<McpToolResult> callTool(String name, Map<String, dynamic> args) async {
    final tool = tools.where((t) => t.name == name).firstOrNull;
    if (tool == null) return McpToolResult.error('Unknown tool "$name".');
    final problem = validateArgs(tool.inputSchema, args);
    if (problem != null) return McpToolResult.error(problem);
    try {
      return await tool.handler(args);
    } on Object catch (e) {
      return McpToolResult.error('${tool.name} failed: $e');
    }
  }

  Future<void> close() async {}

  /// The server's tools as [BuddyTool]s for the chat tool loop, named
  /// `<server>__<tool>` (MCP clients namespace by server; a double underscore
  /// keeps the name within the characters every provider accepts).
  List<BuddyTool> asBuddyTools() => [
    for (final t in tools) _McpBuddyTool(this, t),
  ];

  /// The namespaced name the model sees for [toolName].
  String qualified(String toolName) => '${_safe(name)}__$toolName';

  static String _safe(String s) => s.replaceAll(RegExp('[^A-Za-z0-9_-]'), '_');

  /// A small JSON Schema check: type, required, enum, properties and array
  /// items — the subset these tools use. Returns a message, or null when ok.
  static String? validateArgs(
    Map<String, dynamic> schema,
    Object? value, [
    String path = 'arguments',
  ]) {
    final type = schema['type'];
    switch (type) {
      case 'object':
        if (value is! Map) return '$path must be an object.';
        final props = (schema['properties'] as Map?) ?? const {};
        for (final r in (schema['required'] as List?) ?? const []) {
          if (!value.containsKey(r)) return '$path.$r is required.';
        }
        for (final e in value.entries) {
          final sub = props[e.key];
          if (sub is Map<String, dynamic>) {
            final p = validateArgs(sub, e.value, '$path.${e.key}');
            if (p != null) return p;
          }
        }
      case 'string':
        if (value is! String) return '$path must be a string.';
        final allowed = schema['enum'];
        if (allowed is List && !allowed.contains(value)) {
          return '$path must be one of ${allowed.join(', ')}.';
        }
      case 'integer':
        if (value is! int) return '$path must be an integer.';
      case 'number':
        if (value is! num) return '$path must be a number.';
      case 'boolean':
        if (value is! bool) return '$path must be true or false.';
      case 'array':
        if (value is! List) return '$path must be a list.';
        final items = schema['items'];
        if (items is Map<String, dynamic>) {
          for (var i = 0; i < value.length; i++) {
            final p = validateArgs(items, value[i], '$path[$i]');
            if (p != null) return p;
          }
        }
    }
    return null;
  }
}

class _McpBuddyTool implements BuddyTool {
  _McpBuddyTool(this._server, this._tool);
  final McpServer _server;
  final McpTool _tool;

  @override
  String get name => _server.qualified(_tool.name);

  @override
  ToolNetwork get network => ToolNetwork.none;

  @override
  ToolSpec spec(ToolContext ctx) => ToolSpec(
    name: name,
    description: _tool.description,
    parameters: _tool.inputSchema,
  );

  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    if (ctx.isCancelled?.call() ?? false) {
      return ToolResult.error('Stopped.', summary: _tool.name);
    }
    final r = await _server.callTool(_tool.name, input);
    return r.isError
        ? ToolResult.error(r.asText, summary: _tool.name)
        : ToolResult(r.asText, summary: _tool.name);
  }
}
