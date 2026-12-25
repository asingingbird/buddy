import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../services/settings/ui_font_size_provider.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_markdown.dart';
import '../../../ui/widgets/app_picker_sheet.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/message_bubble.dart';
import '../../../ui/widgets/scroll_column.dart';
import 'chat_evidence.dart';

/// A chat or Draw session attached to a Workshop request, drawn as Chat draws
/// an attached document (owner, 2026-11-16, request 28 note 2): a chip with
/// its icon, its name and how many turns, among the box's attachments or on
/// the sent request, as wide as there is room for, as a document chip is
/// (owner, 2026-11-18, REG-276.14 A). A tap opens a read-only preview of the
/// turns as the helper gets them; [onDeleted], in the box, removes it with a
/// file's circled ✕.
class AttachedSessionChip extends StatelessWidget {
  const AttachedSessionChip({
    super.key,
    required this.label,
    required this.transcript,
    this.onDeleted,
  });

  /// Its [AttachedLabel.encoded]; null for a chat attached before its name
  /// was kept with it.
  final String? label;
  final String transcript;
  final VoidCallback? onDeleted;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final decoded = switch (label) {
      final l? => AttachedLabel.decode(l),
      null => null,
    };
    // Improve from this chat's time, written in the app's language now
    // (AGT-45 line 3).
    final parts = switch (decoded) {
      AttachedLabel(:final minutes?, :final spans) => AttachedLabel.time(
        TimeOfDay(hour: minutes ~/ 60, minute: minutes % 60).format(context),
        minutes: minutes,
        spans: spans,
      ),
      _ => decoded,
    };
    final name = parts?.name(l10n) ?? l10n.navChat;
    final detail = parts?.detail(l10n);
    final spoken = parts?.spoken(l10n) ?? name;
    final inBox = onDeleted != null;
    final secondary = TextStyle(color: context.appSecondaryText);
    return Tooltip(
      message: spoken,
      excludeFromSemantics: true,
      child: InputChip(
        // The kind at a glance, coloured as a document chip's clip.
        avatar: Icon(
          (parts?.draw ?? false) ? AppIcons.navDraw : AppIcons.navChat,
          size: 16,
          color: theme.colorScheme.primary,
        ),
        // The title cut to fit the room the chip has, its turn count never
        // cut. What a screen reader says on the chip's own button: the whole
        // title, kind and turns, and what a tap does.
        label: Semantics(
          label: spoken,
          hint: l10n.workshopAttachedPreviewHint,
          child: ExcludeSemantics(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  // As wide as the glyphs it keeps, so a cut title's …
                  // sits right before "· N turns" (CJK cuts short of the
                  // box otherwise).
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textWidthBasis: TextWidthBasis.longestLine,
                  ),
                ),
                if (detail != null) Text(' · $detail', style: secondary),
              ],
            ),
          ),
        ),
        onPressed: () => showAttachedSessionPreview(
          context,
          name: name,
          detail: parts?.subtitle(l10n),
          transcript: transcript,
          spans: parts?.spans,
          draws: parts?.draws,
        ),
        onDeleted: onDeleted,
        // The document chips' circled ✕ (a Chip's own), not an InputChip's
        // plain one.
        deleteIcon: const Icon(AppIcons.removeAttachment),
        deleteButtonTooltipMessage: l10n.removeNamed(name),
        // In the box, as the box's document chips; on a sent request, as
        // its files' chips.
        visualDensity: inBox ? null : VisualDensity.compact,
        backgroundColor: inBox ? theme.colorScheme.surface : null,
        side: inBox
            ? BorderSide(color: theme.colorScheme.outlineVariant)
            : null,
        shape: inBox
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.sm),
              )
            : null,
      ),
    );
  }
}

/// The attached turns, read-only, in a sheet titled by the chip's [name] and
/// [detail]: each prompt in a bubble as Chat draws it, each reply under it,
/// and a Draw turn's line of pictures, model and settings. [spans] and
/// [draws] are the label's ([AttachedLabel.spans], [AttachedLabel.draws]).
Future<void> showAttachedSessionPreview(
  BuildContext context, {
  required String name,
  required String? detail,
  required String transcript,
  List<int>? spans,
  List<AttachedDrawLine>? draws,
}) => showAppPickerSheet<void>(
  context: context,
  builder: (_) => _Preview(
    name: name,
    detail: detail,
    transcript: transcript,
    spans: spans,
    draws: draws,
  ),
);

class _Preview extends ConsumerWidget {
  const _Preview({
    required this.name,
    required this.detail,
    required this.transcript,
    this.spans,
    this.draws,
  });

  final String name;
  final String? detail;
  final String transcript;
  final List<int>? spans;
  final List<AttachedDrawLine>? draws;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final fontSize = ref.watch(uiTextSizeProvider);
    final accent = context.appAccent;
    final turns = attachedTurns(transcript, spans: spans);
    // Each Draw turn's line in the app's language, worded from its parts
    // (owner, 2026-11-18, REG-276.21 A); the helper reads it in English. A
    // label saved before keeps none: its lines show as the helper reads them.
    final drawTurns = turns.where((t) => t.role == AttachedTurnRole.draw);
    final lines = draws?.length == drawTurns.length ? draws : null;
    var line = 0;
    final texts = [
      for (final (i, t) in turns.indexed)
        switch (lines) {
          final lines? when t.role == AttachedTurnRole.draw =>
            lines[line++].words(l10n),
          // A summary's heading, which the helper reads in English, in the
          // app's language, as the chat shows it (DATA-62).
          _ when i == 0 && t.role == AttachedTurnRole.agent =>
            summarySeedForDisplay(t.text, l10n),
          _ => t.text,
        },
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppPickerHeader(title: name, subtitle: detail),
        Expanded(
          child: ScrollColumn(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.sm,
              AppSpacing.md,
              AppSpacing.md,
            ),
            children: [
              for (final (i, t) in turns.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                  child: switch (t.role) {
                    AttachedTurnRole.user => Align(
                      alignment: Alignment.centerRight,
                      child: MessageBubble(
                        color: accent.withValues(alpha: 0.12),
                        maxWidth: 420,
                        child: SelectableText(
                          t.text,
                          style: TextStyle(fontSize: fontSize),
                          contextMenuBuilder: appTextContextMenu,
                        ),
                      ),
                    ),
                    AttachedTurnRole.agent => AppMarkdown(
                      data: texts[i],
                      fontSize: fontSize,
                    ),
                    AttachedTurnRole.draw => SelectableText(
                      texts[i],
                      style: TextStyle(
                        fontSize: AppTypography.scaled(context, 0.9),
                        color: context.appSecondaryText,
                      ),
                      contextMenuBuilder: appTextContextMenu,
                    ),
                  },
                ),
            ],
          ),
        ),
      ],
    );
  }
}
