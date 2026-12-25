import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;

// YAML's public loader composes (and hashes) nodes before returning them. Use
// its own lexer first: scalar/indicator boundaries must match the loader, not
// a second, approximate quoting convention.
// ignore: implementation_imports
import 'package:yaml/src/scanner.dart' show Scanner;
// ignore: implementation_imports
import 'package:yaml/src/token.dart' show TokenType;
import 'package:yaml/yaml.dart';

import '../../data/repos/agent_repo.dart';

/// A Skill is Markdown text, with optional portable identity frontmatter.
/// Unknown YAML keys are returned for the caller's import/paste notice; they
/// never become model instructions or capability settings.
class SkillMarkdown {
  const SkillMarkdown({
    required this.body,
    this.name,
    this.description,
    this.unknownKeys = const [],
  });

  final String body;
  final String? name;
  final String? description;
  final List<String> unknownKeys;

  /// Front matter YAML with a flow collection (`[` or `{` anywhere) is read
  /// up to this many UTF-16 code units. YAML's lexer looks ahead through a
  /// whole flow collection and re-checks one possible key per nesting level
  /// for every token, so deep nesting costs quadratic time; this bound keeps
  /// that small (REG137). Without `[` or `{` there is no flow context, and
  /// the lexer's work stays linear at any length (a hand-written SKILL.md's
  /// long description; the import file cap still applies), as does
  /// [encode]'s own form, read without YAML ([_shared]).
  static const _maxYamlLength = 8192;

  /// [encode]'s front matter exactly: a JSON string for each of name and
  /// description, one line each.
  static final _sharedForm = RegExp(
    r'^name: ("(?:[^"\\\r\n]|\\.)*")\r?\n'
    r'description: ("(?:[^"\\\r\n]|\\.)*")\r?\n$',
  );

  /// Text longer than this is parsed on another isolate by
  /// [parseInBackground]: a hand-written SKILL.md of megabytes takes YAML
  /// seconds, which would stop the app's frames.
  static const backgroundLength = 1024 * 1024;

  /// [parse], off the UI isolate when [text] is longer than
  /// [backgroundLength]. A [FormatException] comes back as from [parse].
  static Future<SkillMarkdown> parseInBackground(String text) =>
      text.length > backgroundLength
      ? compute(parse, text)
      : Future.sync(() => parse(text));

  static SkillMarkdown parse(String text) {
    final source = text.startsWith('\uFEFF') ? text.substring(1) : text;
    final bounds = _bounds(source);
    if (bounds == null) return SkillMarkdown(body: source);
    final (opening, closing) = bounds;
    final metadata = _metadata(source.substring(opening.end, closing.start));
    for (final key in const ['name', 'description']) {
      if (metadata[key] != null && metadata[key] is! String) {
        throw FormatException('Skill frontmatter $key must be text.');
      }
    }
    var body = source.substring(closing.end);
    // A single optional separator blank belongs to frontmatter, not the
    // user's Markdown. Additional blank lines remain part of the body.
    if (body.startsWith('\r\n')) {
      body = body.substring(2);
    } else if (body.startsWith('\n')) {
      body = body.substring(1);
    }
    final description = metadata['description'] as String?;
    return SkillMarkdown(
      body: body,
      name: metadata['name'] as String?,
      description: description == null
          ? null
          : Skill.foldDescription(description),
      unknownKeys: [
        for (final key in metadata.keys)
          if (key is String && key != 'name' && key != 'description') key,
      ],
    );
  }

  /// The front matter's keys and values: [encode]'s form as JSON, any
  /// other YAML within the bounds.
  static Map<Object?, Object?> _metadata(String yamlText) {
    if (_shared(yamlText) case final shared?) return shared;
    if (yamlText.length > _maxYamlLength &&
        (yamlText.contains('[') || yamlText.contains('{'))) {
      throw const FormatException(
        'Skill frontmatter with [ or { exceeds 8,192 code units.',
      );
    }
    final Object? parsed;
    try {
      _checkBounds(yamlText);
      parsed = loadYaml(yamlText);
    } on YamlException catch (e) {
      throw FormatException('Invalid Skill frontmatter: ${e.message}');
    } on Error {
      throw const FormatException('Invalid Skill frontmatter.');
    }
    if (parsed != null && parsed is! YamlMap) {
      throw const FormatException('Skill frontmatter must be a YAML object.');
    }
    final metadata = parsed is YamlMap ? parsed : const <Object?, Object?>{};
    if (metadata.keys.any((key) => key is! String)) {
      throw const FormatException('Skill frontmatter keys must be text.');
    }
    return metadata;
  }

  /// What Share wrote ([encode]), read as the JSON it is: a JSON string is
  /// also a YAML double-quoted scalar with the same value, so this gives
  /// what YAML would, for a description of any length.
  static Map<String, Object?>? _shared(String yamlText) {
    final match = _sharedForm.firstMatch(yamlText);
    if (match == null) return null;
    try {
      return {
        'name': jsonDecode(match[1]!) as String,
        'description': jsonDecode(match[2]!) as String,
      };
    } on FormatException {
      return null;
    }
  }

  /// The front matter [parse] reads, from its opening marker through its
  /// closing one, or null when [text] has none. Lets an editor recognise a
  /// header it has already rejected without parsing it again.
  static String? frontMatterOf(String text) {
    final source = text.startsWith('\uFEFF') ? text.substring(1) : text;
    final bounds = _bounds(source);
    return bounds == null ? null : source.substring(0, bounds.$2.end);
  }

  static (RegExpMatch, RegExpMatch)? _bounds(String source) {
    final opening = RegExp(r'^---\r?\n').firstMatch(source);
    if (opening == null) return null;
    final closing = RegExp(
      r'^(?:---|\.\.\.)(?:\r?\n|$)',
      multiLine: true,
    ).allMatches(source, opening.end).firstOrNull;
    return closing == null ? null : (opening, closing);
  }

  // Inspect tokens without composing nodes: no aliases can expand and no
  // collection key can be recursively hashed. The lexer is iterative; its
  // simple-key lookahead is confined to the 8,192 bound above, or to one
  // line when there's no flow collection. Stop
  // at 32 collection levels before the recursive loader runs. Unlike a raw
  // character scan, this handles plain/quoted/folded/block scalars, comments,
  // tags, and YAML's implicit as well as explicit key indicators identically
  // to the loader. Keep the guard's tests when upgrading package:yaml.
  static void _checkBounds(String source) {
    final scanner = Scanner(source);
    var depth = 0;
    var key = false;
    while (true) {
      final token = scanner.scan();
      switch (token.type) {
        case TokenType.streamEnd:
          return;
        case TokenType.alias:
        case TokenType.anchor:
          throw const FormatException(
            'Skill frontmatter aliases and anchors are not supported.',
          );
        case TokenType.key:
          // Implicit keys have a zero-width span; an explicit '?' has text.
          if (token.span.text == '?') {
            throw const FormatException(
              'Skill frontmatter complex keys are not supported.',
            );
          }
          key = true;
        case TokenType.blockSequenceStart:
        case TokenType.blockMappingStart:
        case TokenType.flowSequenceStart:
        case TokenType.flowMappingStart:
          if (key) {
            throw const FormatException(
              'Skill frontmatter complex keys are not supported.',
            );
          }
          if (++depth > 32) {
            throw const FormatException(
              'Skill frontmatter nesting exceeds 32 levels.',
            );
          }
        case TokenType.blockEnd:
        case TokenType.flowSequenceEnd:
        case TokenType.flowMappingEnd:
          depth--;
        case TokenType.scalar:
        case TokenType.value:
          key = false;
        default:
          break;
      }
    }
  }

  /// JSON quoted strings are valid YAML scalars and round-trip Unicode,
  /// colons, quotes and line breaks without a second quoting convention.
  static String encode(Skill skill) =>
      '---\nname: ${jsonEncode(skill.name)}\n'
      'description: ${jsonEncode(skill.description)}\n---\n\n'
      '${skill.instructions}';

  /// Frontmatter is advisory: it can fill blanks, never overwrite metadata
  /// the user has already entered in an editor.
  Skill applyTo(Skill skill) => skill.copyWith(
    name: skill.name.trim().isEmpty ? name : null,
    description: skill.description.trim().isEmpty ? description : null,
    instructions: body,
  );
}
