import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/text_cut.dart';
import '../../data/repos/agent_repo.dart';
import '../../data/repos/mcp_server_repo.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/image/image.dart';
import '../../domain/llm/llm_enums.dart';
import '../../l10n/app_localizations.dart';
import '../../services/mcp/mcp_providers.dart';
import '../../ui/content_palette.dart';
import '../../ui/tokens.dart';

/// The MCP servers set up on this device: id → title, for agents'
/// `mcp:<id>` tools. Empty while the list loads.
final agentToolServersProvider = Provider<Map<String, String>>(
  (ref) => {
    for (final s
        in ref.watch(mcpServersProvider).asData?.value ??
            const <McpServerConfig>[])
      s.id: s.title,
  },
);

/// The names MCP servers deleted on this device had
/// ([McpDeletedServerNames]), for [serverIds], an agent's servers: read
/// only while one of them isn't set up here ([toolServers]), else empty;
/// null while they load.
Map<String, String>? watchDeletedServerNames(
  WidgetRef ref,
  Iterable<String> serverIds,
  Map<String, String> toolServers,
) => serverIds.every(toolServers.containsKey)
    ? const {}
    : ref.watch(mcpDeletedServerNamesProvider).value;

/// The last 4 characters of a server id (all of a shorter one).
String _idEnd(String serverId) =>
    serverId.length > 4 ? serverId.substring(serverId.length - 4) : serverId;

/// The name an MCP server that isn't set up on this device had when it was
/// deleted here ([deletedNames], `mcpDeletedServerNamesProvider`; owner,
/// 2026-11-18, REG-276.2), or null when Buddy kept none. One that another
/// deleted server, or one set up here ([toolServers]), also has reads with
/// " · " and the last 4 characters of its id, so the two read apart, the
/// same in every view (REG-263-3 B).
String? agentDeletedServerName(
  String serverId, {
  Map<String, String> toolServers = const {},
  Map<String, String> deletedNames = const {},
}) {
  final name = deletedNames[serverId];
  if (name == null || name.isEmpty) return null;
  final shared =
      toolServers.containsValue(name) ||
      deletedNames.entries.any(
        (e) =>
            e.key != serverId &&
            e.value == name &&
            !toolServers.containsKey(e.key),
      );
  return shared ? '$name · ${_idEnd(serverId)}' : name;
}

/// An MCP server that isn't set up on this device: by the name it had when
/// it was deleted here ([agentDeletedServerName]), else by the last 4
/// characters of its id so two missing servers read apart, the same in every
/// view (REG-263-3 B).
String agentMissingServerLabel(
  AppLocalizations l10n,
  String serverId, {
  Map<String, String> toolServers = const {},
  Map<String, String> deletedNames = const {},
}) =>
    agentDeletedServerName(
      serverId,
      toolServers: toolServers,
      deletedNames: deletedNames,
    ) ??
    l10n.mcpAgentServerUnknown(_idEnd(serverId));

/// A tool id as the user reads it: Web, an MCP server's title
/// ([agentMissingServerLabel] when the server isn't on this device), or an
/// unknown historical id as is.
String agentToolLabel(
  AppLocalizations l10n,
  String id, {
  Map<String, String> toolServers = const {},
  Map<String, String> deletedNames = const {},
}) {
  if (id == AgentToolIds.web) return l10n.chatWebToggle;
  final server = AgentToolIds.mcpServerId(id);
  if (server != null) {
    return toolServers[server] ??
        agentMissingServerLabel(
          l10n,
          server,
          toolServers: toolServers,
          deletedNames: deletedNames,
        );
  }
  return '[$id]';
}

/// Human-readable settings shared by saved History and Workshop proposals.
/// Omitted settings stay omitted so the line diff still identifies removals.
/// A saved effort reads as the tier [model], the agent's pin, runs it at, as
/// in the agent editor: a Claude XHigh reads High. [toolServers] names the
/// agent's MCP servers, and [deletedNames] those deleted here
/// ([agentToolLabel]); null while the server list loads, when the `mcp:`
/// lines are left out rather than named as servers not on this device.
String agentSettingsDiffText(
  AppLocalizations l10n,
  AgentSettings settings, {
  ent.Model? model,
  Map<String, String>? toolServers = const {},
  Map<String, String> deletedNames = const {},
}) {
  String effortValue(ReasoningEffort? effort) {
    if (effort == null) return l10n.agentSettingModelDefault;
    final effective = model == null
        ? effort
        : model.caps.closestReasoningEffort(effort, apiName: model.apiName);
    return reasoningEffortLabel(l10n, effective ?? effort);
  }

  String drawValue(String key, Object? raw) {
    if (raw == null) return l10n.agentSettingModelDefault;
    if (key == 'quality') {
      final quality = ImageQuality.values
          .where((q) => q.name == raw)
          .firstOrNull;
      if (quality != null) return imageQualityLabel(l10n, quality);
    }
    return displayImageOption(l10n, raw.toString());
  }

  String toolLabel(String id) => agentToolLabel(
    l10n,
    id,
    toolServers: toolServers ?? const {},
    deletedNames: deletedNames,
  );

  String drawLabel(String key) => switch (key) {
    'size' => l10n.agentDrawPixelSize,
    'aspectRatio' => l10n.drawAspectRatio,
    'imageSize' => l10n.drawResolution,
    'quality' => l10n.drawQuality,
    'n' => l10n.agentDrawImageCount,
    _ => '[$key]',
  };
  return [
    if (settings.temperatureSet)
      l10n.agentSettingLine(
        l10n.chatTemperature,
        settings.temperature?.toString() ?? l10n.agentSettingModelDefault,
      ),
    if (settings.reasoningEffortSet)
      l10n.agentSettingLine(
        l10n.chatReasoningEffort,
        effortValue(settings.reasoningEffort),
      ),
    for (final id in settings.tools.keys.toList()..sort())
      if (toolServers != null || AgentToolIds.mcpServerId(id) == null)
        l10n.agentSettingLine(
          '${l10n.agentTools} · ${toolLabel(id)}',
          settings.tools[id]! ? l10n.agentSettingOn : l10n.agentSettingOff,
        ),
    for (final key in settings.draw.keys.toList()..sort())
      l10n.agentSettingLine(drawLabel(key), drawValue(key, settings.draw[key])),
  ].join('\n');
}

/// One line of a line diff.
class DiffLine {
  const DiffLine(this.kind, this.text);
  final DiffKind kind;
  final String text;
}

enum DiffKind { same, added, removed }

/// A line diff of [before] → [after] (longest common subsequence). Inputs are
/// agent instructions and skill text: small enough that the quadratic table is
/// fine, and capped so a pathological pair cannot stall the UI. Past the caps
/// every line is listed as removed, then added, and with [limit] only the
/// first [limit] of those lines are split out of the texts, so a text of
/// millions of lines costs what is shown of it (AGT-54 line 2).
List<DiffLine> lineDiff(String before, String after, {int? limit}) {
  final n = _lineCount(before, _maxDiffedLines);
  final m = _lineCount(after, _maxDiffedLines);
  if (n > _maxDiffedLines ||
      m > _maxDiffedLines ||
      n * m > _diffCap * _diffCap) {
    final all = _lines(before)
        .map((l) => DiffLine(DiffKind.removed, l))
        .followedBy(_lines(after).map((l) => DiffLine(DiffKind.added, l)));
    return (limit == null ? all : all.take(limit)).toList();
  }
  final a = before.isEmpty ? <String>[] : before.split('\n');
  final b = after.isEmpty ? <String>[] : after.split('\n');
  final lcs = List.generate(n + 1, (_) => List<int>.filled(m + 1, 0));
  for (var i = n - 1; i >= 0; i--) {
    for (var j = m - 1; j >= 0; j--) {
      lcs[i][j] = a[i] == b[j]
          ? lcs[i + 1][j + 1] + 1
          : (lcs[i + 1][j] >= lcs[i][j + 1] ? lcs[i + 1][j] : lcs[i][j + 1]);
    }
  }
  final out = <DiffLine>[];
  var i = 0, j = 0;
  while (i < n && j < m) {
    if (a[i] == b[j]) {
      out.add(DiffLine(DiffKind.same, a[i]));
      i++;
      j++;
    } else if (lcs[i + 1][j] >= lcs[i][j + 1]) {
      out.add(DiffLine(DiffKind.removed, a[i++]));
    } else {
      out.add(DiffLine(DiffKind.added, b[j++]));
    }
  }
  while (i < n) {
    out.add(DiffLine(DiffKind.removed, a[i++]));
  }
  while (j < m) {
    out.add(DiffLine(DiffKind.added, b[j++]));
  }
  return out;
}

/// Past this many lines on each side, by their product, the diff is not
/// computed: every line is listed as removed, then added.
const _diffCap = 2000;

/// Nor past this many lines on either side, however few the other has: one
/// line beside millions passed the product's cap, and splitting and diffing
/// all of them froze an import preview for a second on each rebuild
/// (AGT-54 line 2). Within both caps the work is about that of the
/// product's table at most.
const _maxDiffedLines = 100000;

/// How many lines `split('\n')` makes of [text] (none when it is empty),
/// counted no further than [most] + 1.
int _lineCount(String text, int most) {
  if (text.isEmpty) return 0;
  var lines = 1;
  for (
    var i = text.indexOf('\n');
    i >= 0 && lines <= most;
    i = text.indexOf('\n', i + 1)
  ) {
    lines++;
  }
  return lines;
}

/// The lines `split('\n')` makes of [text], split out one at a time as they
/// are read.
Iterable<String> _lines(String text) sync* {
  if (text.isEmpty) return;
  var start = 0;
  while (true) {
    final end = text.indexOf('\n', start);
    if (end < 0) {
      yield text.substring(start);
      return;
    }
    yield text.substring(start, end);
    start = end + 1;
  }
}

/// The most of one diff's text [DiffView] lays out, and of any one line:
/// as an import preview cuts instructions (AGT-47 line 2), so a file of
/// megabytes, its lines listed or diffed, doesn't freeze the view.
const _maxShownText = 50000;

/// The most rows [DiffView] lays out, then the same "…": a blank or
/// one-character line costs almost nothing of [_maxShownText], and a
/// skill of 20,000 blank lines built a row for each, freezing an import
/// preview for seconds (owner, 2026-11-18, AGT-50 A).
const _maxShownRows = 1000;

/// Shows a labelled field's change: unchanged context is folded so a long
/// instruction with one edited line reads as that line.
class DiffView extends StatefulWidget {
  const DiffView({
    super.key,
    required this.before,
    required this.after,
    this.context = 1,
  });

  final String before;
  final String after;

  /// Unchanged lines kept around each change.
  final int context;

  @override
  State<DiffView> createState() => _DiffViewState();
}

class _DiffViewState extends State<DiffView> {
  /// The diff, made again only when the texts change: an import preview
  /// builds its views again on every tap in it (AGT-54 line 2). A diff
  /// listed whole is listed no further than the rows shown.
  late List<DiffLine> _lines = _diff();

  List<DiffLine> _diff() =>
      lineDiff(widget.before, widget.after, limit: _maxShownRows + 1);

  @override
  void didUpdateWidget(DiffView old) {
    super.didUpdateWidget(old);
    if (old.before != widget.before || old.after != widget.after) {
      _lines = _diff();
    }
  }

  @override
  Widget build(BuildContext ctx) {
    final theme = Theme.of(ctx);
    final lines = _lines;
    final around = widget.context;
    // Shown up to [_maxShownText] or [_maxShownRows], then "…".
    var shown = 0;
    final keep = List<bool>.filled(lines.length, false);
    for (var i = 0; i < lines.length; i++) {
      if (lines[i].kind == DiffKind.same) continue;
      for (var k = i - around; k <= i + around; k++) {
        if (k >= 0 && k < lines.length) keep[k] = true;
      }
    }
    final mono = theme.textTheme.bodySmall?.copyWith(
      fontFamily: 'DroidSansMono',
    );
    final rows = <Widget>[];
    var skipped = false;
    for (var i = 0; i < lines.length; i++) {
      final full = shown >= _maxShownText || rows.length >= _maxShownRows;
      if (!keep[i] || full) {
        if (!skipped) {
          rows.add(
            Text('…', style: mono?.copyWith(color: ctx.appSecondaryText)),
          );
          skipped = true;
        }
        if (full) break;
        continue;
      }
      skipped = false;
      final l = lines[i];
      final prefixText = drawablePrefix(l.text, _maxShownText - shown);
      final text = prefixText.length == l.text.length ? l.text : '$prefixText…';
      shown += text.length;
      final (bg, prefix) = switch (l.kind) {
        DiffKind.added => (
          DiffHighlightPalette.addedBackground(theme.brightness),
          '+ ',
        ),
        DiffKind.removed => (
          DiffHighlightPalette.removedBackground(theme.brightness),
          '- ',
        ),
        DiffKind.same => (null, '  '),
      };
      rows.add(
        Container(
          color: bg,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
          child: Text('$prefix$text', style: mono),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: rows,
    );
  }
}
