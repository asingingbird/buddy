import 'dart:convert';

/// A Buddy share file's extension: `.bs`, "Buddy share", for an agent, a
/// skill or an MCP server alike (owner, 2026-11-21). It holds the same JSON
/// document as before, whose first key, `format`, says which it is:
/// `buddy.agent/…`, `buddy.skill/…` or `buddy.mcpServer/…`. Import reads
/// that, not the name, to choose where it goes. Buddy was never released
/// with another name for these files, so none other is read.
const buddyShareExt = 'bs';

/// What a share file holds, by its `format`.
enum BuddyShareKind { agentOrSkill, mcpServer }

/// Whether [name] is a Buddy share file's: it ends in `.bs`, any case.
bool isBuddyShareName(String name) =>
    name.toLowerCase().endsWith('.$buddyShareExt');

/// What [text], a share file's content, holds: an MCP server when its JSON
/// `format` is `buddy.mcpServer/…`, else an agent or skill (whose importer
/// refuses anything it can't read). Null when it isn't a JSON object with a
/// `format`.
BuddyShareKind? buddyShareKindOf(String text) {
  final Object? raw;
  try {
    raw = jsonDecode(text);
  } on FormatException {
    return null;
  }
  if (raw is! Map || raw['format'] is! String) return null;
  return (raw['format'] as String).startsWith('buddy.mcpServer/')
      ? BuddyShareKind.mcpServer
      : BuddyShareKind.agentOrSkill;
}
