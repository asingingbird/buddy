import 'dart:convert';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/mcp/mcp_tool_source.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_markdown.dart';
import '../../../ui/widgets/app_text_context_menu.dart';

/// One input of a tool, as its JSON Schema gives it to the model: what
/// Settings shows of it at Connect and in Review.
class McpToolInput {
  const McpToolInput({
    required this.name,
    required this.type,
    required this.description,
    required this.allowed,
    required this.required,
    required this.schema,
  });

  factory McpToolInput.of(
    String name,
    Object? schema, {
    bool required = false,
  }) {
    final s = schema is Map ? schema : const <String, Object?>{};
    final items = s['items'];
    final values = s['enum'] is List
        ? s['enum'] as List
        : s.containsKey('const')
        ? [s['const']]
        : items is Map && items['enum'] is List
        ? items['enum'] as List
        : const <Object?>[];
    return McpToolInput(
      name: name,
      type: _type(s),
      description: s['description'] is String
          ? (s['description'] as String).trim()
          : '',
      allowed: [for (final v in values) v is String ? v : jsonEncode(v)],
      required: required,
      // A schema that is no object (JSON Schema's true or false) kept as
      // sent, so Review sees it change (owner, 2026-11-27, SET-52.1 A).
      schema: McpToolInfo.canonicalJson(schema is Map ? s : schema),
    );
  }

  final String name;

  /// JSON Schema's own words: `string`, `string[]`, `number | null`; empty
  /// when the schema names none.
  final String type;
  final String description;

  /// The values the schema allows (`enum`, `const`), as text.
  final List<String> allowed;
  final bool required;

  /// The input's whole schema, keys sorted: two inputs that show alike may
  /// still differ here (a pattern, a default, nested properties).
  final Object? schema;

  /// Whether the two show the same in a row.
  bool looksLike(McpToolInput other) =>
      type == other.type &&
      description == other.description &&
      required == other.required &&
      allowed.join('\u0000') == other.allowed.join('\u0000');

  static String _type(Map<dynamic, dynamic> s) {
    final t = s['type'];
    if (t is String) {
      final items = s['items'];
      if (t == 'array' && items is Map) {
        final inner = _type(items);
        if (inner.isNotEmpty) {
          return inner.contains(' ') ? '($inner)[]' : '$inner[]';
        }
      }
      return t;
    }
    if (t is List) return t.whereType<String>().join(' | ');
    for (final key in ['anyOf', 'oneOf']) {
      if (s[key] case final List<Object?> options) {
        return [
          for (final o in options)
            if (o is Map) _type(o),
        ].where((t) => t.isNotEmpty).join(' | ');
      }
    }
    return '';
  }
}

/// The inputs [tool]'s schema lists, in its order.
List<McpToolInput> mcpToolInputs(McpToolInfo tool) {
  final props = tool.inputSchema['properties'];
  if (props is! Map) return const [];
  final req = tool.inputSchema['required'];
  final required = {
    if (req is List)
      for (final r in req) '$r',
  };
  return [
    for (final MapEntry(:key, :value) in props.entries)
      McpToolInput.of('$key', value, required: required.contains('$key')),
  ];
}

/// The schema around the inputs (everything but `properties` unless
/// [withProperties], and `required` unless [withRequired]), keys sorted,
/// for Review to compare.
Object? _schemaRest(
  McpToolInfo tool, {
  bool withRequired = false,
  bool withProperties = false,
}) => McpToolInfo.canonicalJson({
  for (final MapEntry(:key, :value) in tool.inputSchema.entries)
    if ((withProperties || key != 'properties') &&
        (withRequired || key != 'required'))
      key: value,
});

/// Whether [before] and [now]'s `properties` differ where no input's row
/// shows it: neither lists an input through it (none, an empty one, or one
/// that is no object), as when an SDK adds or drops an empty `properties`.
/// It changes the tool's hash, so Review shows `properties` with the rest
/// of the schema (owner, 2026-11-27, SET-52.1 A).
bool _propertiesChangeHidden(McpToolInfo before, McpToolInfo now) {
  if (mcpToolInputs(before).isNotEmpty || mcpToolInputs(now).isNotEmpty) {
    return false;
  }
  const key = 'properties';
  return before.inputSchema.containsKey(key) !=
          now.inputSchema.containsKey(key) ||
      jsonEncode(McpToolInfo.canonicalJson(before.inputSchema[key])) !=
          jsonEncode(McpToolInfo.canonicalJson(now.inputSchema[key]));
}

/// Whether [before] and [now]'s `required` lists differ in a way their
/// inputs' rows don't show: in order only, or in a name with no input, or
/// in a value that is no list of names. A name with an input changing its
/// required flag shows on that input's row (SET-47 line 4); these change
/// the tool's hash too, so Review shows `required` with the rest of the
/// schema (owner, 2026-11-25, SET-49.1 A).
bool _requiredChangeHidden(McpToolInfo before, McpToolInfo now) {
  final a = before.inputSchema['required'];
  final b = now.inputSchema['required'];
  if (jsonEncode(McpToolInfo.canonicalJson(a)) ==
      jsonEncode(McpToolInfo.canonicalJson(b))) {
    return false;
  }
  if ((a != null && a is! List) || (b != null && b is! List)) return true;
  List<String> names(Object? list) => [
    if (list is List)
      for (final n in list) '$n',
  ];
  Set<String> inputs(McpToolInfo tool) => {
    if (tool.inputSchema['properties'] case final Map<Object?, Object?> p)
      for (final k in p.keys) '$k',
  };
  final ra = names(a);
  final rb = names(b);
  if (setEquals(ra.toSet(), rb.toSet())) return true;
  final inputsBefore = inputs(before);
  final inputsNow = inputs(now);
  return !setEquals(
    {...ra.where((n) => !inputsBefore.contains(n))},
    {...rb.where((n) => !inputsNow.contains(n))},
  );
}

/// The server's own hints, as Review shows them: what it says about
/// read-only and destructive.
String mcpHintsText(AppLocalizations l10n, McpToolAnnotations a) {
  String said(bool? v) => switch (v) {
    true => 'yes',
    false => 'no',
    null => 'unset',
  };
  return [
    l10n.mcpSettingsHintReadOnly(said(a.readOnlyHint)),
    l10n.mcpSettingsHintDestructive(said(a.destructiveHint)),
  ].join('\n');
}

/// One input as a few lines: name, type and whether it is required, then
/// its description and the values it allows.
class McpToolInputRow extends StatelessWidget {
  const McpToolInputRow({super.key, required this.input});

  final McpToolInput input;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final secondary = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: input.name,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              for (final part in [
                if (input.type.isNotEmpty) input.type,
                if (input.required) l10n.mcpSettingsInputRequired,
              ])
                TextSpan(text: ' · $part', style: secondary),
            ],
          ),
          style: theme.textTheme.bodySmall,
        ),
        if (input.description.isNotEmpty)
          Text(input.description, style: secondary),
        if (input.allowed.isNotEmpty)
          Text(
            l10n.mcpSettingsInputAllowed(
              input.allowed.join(l10n.listSeparator),
            ),
            style: secondary,
          ),
      ],
    );
  }
}

/// [inputs] one under another, or that the tool takes none.
class McpToolInputsList extends StatelessWidget {
  const McpToolInputsList({super.key, required this.inputs});

  final List<McpToolInput> inputs;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    if (inputs.isEmpty) {
      return Text(
        l10n.mcpSettingsNoInputs,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, input) in inputs.indexed) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          McpToolInputRow(input: input),
        ],
      ],
    );
  }
}

/// A changed tool, to accept or leave for later: what changed since the
/// user chose it (name, description, each input, the rest of the input
/// schema, the server's hints), before and now, or the whole definition
/// before and now when none of those shows the change; all of the new
/// version when the old one wasn't kept. [acceptAsks] says that Accept sets
/// it back to Always ask.
class McpReviewDialog extends StatelessWidget {
  const McpReviewDialog({
    super.key,
    required this.before,
    required this.now,
    required this.acceptAsks,
  });

  final McpToolInfo? before;
  final McpToolInfo now;
  final bool acceptAsks;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l10n.mcpSettingsReviewTitle(now.displayTitle)),
      // FormDialog's width: a description reads as a paragraph, not one line
      // across a desktop window. A width of its own, not its content's: a
      // code block (SET-49.1 A) has none to give the dialog's IntrinsicWidth,
      // and the general sentences above take the whole width anyway.
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.mcpSettingsReviewBody),
              if (acceptAsks) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(l10n.mcpSettingsReviewAcceptAsks),
              ],
              if (before == null) ...[
                const SizedBox(height: AppSpacing.xs),
                Text(
                  l10n.mcpSettingsReviewNoBefore,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              ..._sections(context, l10n),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(l10n.mcpSettingsAccept),
        ),
      ],
    );
  }

  List<Widget> _sections(BuildContext context, AppLocalizations l10n) {
    final old = before;
    final nowInputs = mcpToolInputs(now);
    if (old == null) {
      return [
        _Section(
          label: l10n.mcpSettingsReviewName,
          children: [_Text(now.displayTitle)],
        ),
        _Section(
          label: l10n.mcpSettingsReviewDescription,
          children: [_Text(now.description.trim())],
        ),
        _Section(
          label: l10n.mcpSettingsReviewInputs,
          children: [McpToolInputsList(inputs: nowInputs)],
        ),
        _Section(
          label: l10n.mcpSettingsReviewHints,
          children: [_Text(mcpHintsText(l10n, now.annotations))],
        ),
      ];
    }
    final oldInputs = {for (final i in mcpToolInputs(old)) i.name: i};
    final newInputs = {for (final i in nowInputs) i.name: i};
    final names = [
      ...oldInputs.keys,
      for (final n in newInputs.keys)
        if (!oldInputs.containsKey(n)) n,
    ];
    // An input whose required flag alone changed is changed too: which
    // inputs the model must fill is part of what was approved, and the
    // rest of the schema shown leaves `required` out (SET-47 line 4).
    final inputChanges = <Widget>[
      for (final name in names)
        if (oldInputs[name] case final o
            when o == null ||
                newInputs[name] == null ||
                o.required != newInputs[name]!.required ||
                jsonEncode(o.schema) != jsonEncode(newInputs[name]!.schema))
          _InputChange(before: o, now: newInputs[name]),
    ];
    final withRequired = _requiredChangeHidden(old, now);
    final withProperties = _propertiesChangeHidden(old, now);
    final restOld = _schemaRest(
      old,
      withRequired: withRequired,
      withProperties: withProperties,
    );
    final restNow = _schemaRest(
      now,
      withRequired: withRequired,
      withProperties: withProperties,
    );
    final hintsBefore = mcpHintsText(l10n, old.annotations);
    final hintsNow = mcpHintsText(l10n, now.annotations);
    const indent = JsonEncoder.withIndent('  ');
    final sections = [
      if (old.displayTitle != now.displayTitle)
        _Section(
          label: l10n.mcpSettingsReviewName,
          children: [
            _BeforeNow(before: old.displayTitle, now: now.displayTitle),
          ],
        )
      // The hash covers the title as sent: one equal to the name added or
      // dropped reads the same, so the section says what changed (owner,
      // 2026-11-27, SET-52.1 A).
      else if (old.title != now.title)
        _Section(
          label: l10n.mcpSettingsReviewName,
          children: [
            _Text(l10n.mcpSettingsReviewTitleSent),
            _BeforeNow(before: old.title ?? '', now: now.title ?? ''),
          ],
        ),
      if (old.description.trim() != now.description.trim())
        _Section(
          label: l10n.mcpSettingsReviewDescription,
          children: [
            _BeforeNow(
              before: old.description.trim(),
              now: now.description.trim(),
            ),
          ],
        )
      // The hash covers the description as sent: spaces or line breaks
      // added or taken off its ends change it too (owner, 2026-11-25,
      // SET-49.1 A).
      else if (old.description != now.description)
        _Section(
          label: l10n.mcpSettingsReviewDescription,
          children: [_Text(l10n.mcpSettingsReviewDescriptionSpaces)],
        ),
      if (inputChanges.isNotEmpty)
        _Section(label: l10n.mcpSettingsReviewInputs, children: inputChanges),
      if (jsonEncode(restOld) != jsonEncode(restNow))
        _Section(
          label: l10n.mcpSettingsReviewSchema,
          children: [
            _BeforeNow(
              before: _Json(indent.convert(restOld)),
              now: _Json(indent.convert(restNow)),
            ),
          ],
        ),
      if (hintsBefore != hintsNow)
        _Section(
          label: l10n.mcpSettingsReviewHints,
          children: [_BeforeNow(before: hintsBefore, now: hintsNow)],
        ),
    ];
    if (sections.isNotEmpty) return sections;
    // A last check: the tool changed in a way no section above shows, so
    // Review shows all of it, before and now, never only its title (owner,
    // 2026-11-27, SET-52.1 A).
    String whole(McpToolInfo tool) =>
        indent.convert(McpToolInfo.canonicalJson(tool.toJson()));
    return [
      _Section(
        label: l10n.mcpSettingsReviewDefinition,
        children: [
          _BeforeNow(before: _Json(whole(old)), now: _Json(whole(now))),
        ],
      ),
    ];
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.md),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        const SizedBox(height: AppSpacing.xs),
        for (final (i, child) in children.indexed) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          child,
        ],
      ],
    ),
  );
}

class _Text extends StatelessWidget {
  const _Text(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    return text.isEmpty
        ? Text(
            l10n.mcpSettingsReviewEmpty,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          )
        : SelectableText(
            text,
            style: theme.textTheme.bodySmall,
            contextMenuBuilder: appTextContextMenu,
          );
  }
}

/// JSON as a chat reply's MCP tool call shows its output: a JSON code block,
/// coloured, with its own Copy and Save, never plain text (owner,
/// 2026-11-25, SET-49.1 A's note).
class _Json extends StatelessWidget {
  const _Json(this.json);

  final String json;

  @override
  Widget build(BuildContext context) => AppMarkdown(
    data: markdownCodeFence(json, 'json'),
    // The dialog's text size; the block sets its code a size smaller, as
    // in the chat.
    fontSize: Theme.of(context).textTheme.bodyMedium?.fontSize ?? 14,
    selectable: false,
  );
}

/// "Before" and "Now", each with its own content.
class _BeforeNow extends StatelessWidget {
  const _BeforeNow({required this.before, required this.now});

  final Object before;
  final Object now;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final tag = theme.textTheme.labelSmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    Widget body(Object v) => v is Widget ? v : _Text('$v');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.mcpSettingsReviewBefore, style: tag),
        body(before),
        const SizedBox(height: AppSpacing.xs),
        Text(l10n.mcpSettingsReviewNow, style: tag),
        body(now),
      ],
    );
  }
}

/// One input that was added, removed or changed. An input whose row reads
/// the same before and now changed elsewhere in its schema: that is shown.
class _InputChange extends StatelessWidget {
  const _InputChange({required this.before, required this.now});

  final McpToolInput? before;
  final McpToolInput? now;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final o = before;
    final n = now;
    const indent = JsonEncoder.withIndent('  ');
    // Only an input on both sides can read alike, so only then raw.
    Object side(McpToolInput? i, {required bool raw}) => i == null
        ? l10n.mcpSettingsReviewNoInput
        : raw
        ? _Json(indent.convert(i.schema))
        : McpToolInputRow(input: i);
    final raw = o != null && n != null && o.looksLike(n);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          switch ((o, n)) {
            (null, final McpToolInput added) =>
              l10n.mcpSettingsReviewInputAdded(added.name),
            (final McpToolInput removed, null) =>
              l10n.mcpSettingsReviewInputRemoved(removed.name),
            (final McpToolInput changed, _) =>
              l10n.mcpSettingsReviewInputChanged(changed.name),
            _ => '',
          },
          style: Theme.of(
            context,
          ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
        ),
        _BeforeNow(
          before: side(o, raw: raw),
          now: side(n, raw: raw),
        ),
      ],
    );
  }
}
