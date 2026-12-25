import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/entities/provider.dart' as ent;
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../tag_content_palette.dart';
import '../tokens.dart';
import 'app_text_context_menu.dart';
import 'error_presenter.dart';
import 'form_dialog.dart';
import 'tag_color_swatch.dart';
import 'tag_pill.dart';

Future<List<String>?> showModelTagsDialog({
  required BuildContext context,
  required String title,
  required Set<String> initialSelected,
  required List<ent.Tag> Function(WidgetRef ref) tagsOf,
  required Future<void> Function(WidgetRef ref, String label, int colorValue)
  onCreateTag,
}) async {
  final result = await showDialog<dynamic>(
    context: context,
    builder: (context) => _ModelTagsDialog(
      title: title,
      initialSelected: initialSelected,
      tagsOf: tagsOf,
      onCreateTag: onCreateTag,
    ),
  );
  if (result is List<String>) return result;
  return null;
}

class _ModelTagsDialog extends ConsumerStatefulWidget {
  final String title;
  final Set<String> initialSelected;
  final List<ent.Tag> Function(WidgetRef ref) tagsOf;
  final Future<void> Function(WidgetRef ref, String label, int colorValue)
  onCreateTag;

  const _ModelTagsDialog({
    required this.title,
    required this.initialSelected,
    required this.tagsOf,
    required this.onCreateTag,
  });

  @override
  ConsumerState<_ModelTagsDialog> createState() => _ModelTagsDialogState();
}

class _ModelTagsDialogState extends ConsumerState<_ModelTagsDialog> {
  late final Set<String> _selected;
  final _newTagCtl = TextEditingController();

  int _newColor = TagContentPalette.modelChoices.first;

  /// The create Add, Enter or Save asked for, while it saves: asking again
  /// waits for it, or it would create the same tag again (SET-49 line 12).
  Future<bool>? _adding;

  /// Save is adding a typed name before it closes: until it settles neither
  /// action works and the dialog can't be dismissed.
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _selected = {...widget.initialSelected};
  }

  @override
  void dispose() {
    _newTagCtl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final tags = widget.tagsOf(ref);
    // Add and Save share one size, set by the wider label plus a filled
    // button's 24 px side padding, so Add sits right above Save and matches it.
    final actionWidth = _actionWidth(context, [
      l10n.actionSave,
      l10n.modelTagsAdd,
    ]);

    return FormDialog(
      title: widget.title,
      width: 360,
      // The six colours on one line wherever narrower insets can give them
      // that, as Manage tags does (owner, 2026-11-24, SET-47 line 6 A);
      // elsewhere they wrap.
      minBodyWidth:
          TagContentPalette.modelChoices.length * kMinInteractiveDimension,
      submitLabel: l10n.actionSave,
      cancelLabel: l10n.actionCancel,
      submitMinWidth: actionWidth,
      busy: _saving,
      onSubmit: _save,
      children: [
        Text(
          l10n.modelTagsSelect,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: AppSpacing.sm),
        if (tags.isEmpty)
          Text(l10n.modelTagsEmpty)
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              // Each name whole, wrapping between words (owner,
              // 2026-11-24, SET-47 line 5 A); neutral ink on both tints, as
              // on every tag chip (owner, 2026-11-06, XC-28).
              for (final t in tags)
                TagPill(
                  label: ent.tagLabel(l10n, t),
                  selected: _selected.contains(t.id),
                  fill: TagContentPalette.swatch(
                    t.colorValue,
                  ).withValues(alpha: _selected.contains(t.id) ? 0.30 : 0.12),
                  outline: _selected.contains(t.id)
                      ? null
                      : Theme.of(context).colorScheme.outlineVariant,
                  onSelected: (on) {
                    setState(() {
                      if (on) {
                        _selected.add(t.id);
                      } else {
                        _selected.remove(t.id);
                      }
                    });
                  },
                ),
            ],
          ),
        const Divider(height: AppSpacing.xl),
        Text(
          l10n.modelTagsCreateCustom,
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: AppSpacing.sm),
        TagColorRow(
          colors: TagContentPalette.modelChoices,
          selected: _newColor,
          onSelected: (c) => setState(() => _newColor = c),
        ),
        const SizedBox(height: AppSpacing.sm),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _newTagCtl,
                decoration: InputDecoration(
                  hintText: l10n.modelTagsNewName,
                  // Wraps between words where one line can't hold it, the
                  // field growing (owner, 2026-11-30, SET-57.4 A).
                  hintMaxLines: 2,
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
                // Enter adds the name as Add does (owner, 2026-11-25,
                // SET-49 line 13 A).
                onSubmitted: (_) => unawaited(_addTag()),
                contextMenuBuilder: appTextContextMenu,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            // Greyed out until the name holds more than spaces (owner,
            // 2026-11-25, XC-70.5 A).
            FilledButton.tonal(
              style: FilledButton.styleFrom(minimumSize: Size(actionWidth, 40)),
              onPressed: _newTagCtl.text.trim().isEmpty
                  ? null
                  : () => unawaited(_addTag()),
              child: Text(l10n.modelTagsAdd),
            ),
          ],
        ),
      ],
    );
  }

  /// Closes with the selected tags, a name typed but not added first
  /// created in the chosen colour and selected (owner, 2026-11-25, SET-49
  /// line 13 A): Save dropped it and the page then said "Tags updated". A
  /// create that fails keeps the dialog open, its error said, to try again.
  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    final added = await _addTag();
    if (!mounted) return;
    setState(() => _saving = false);
    if (added) Navigator.pop(context, _selected.toList());
  }

  /// Creates the tag named in the field and selects it, once however often
  /// Add, Enter or Save asks while it saves; a failure says why, as the
  /// screen's other tag actions do. True once nothing typed is left
  /// unadded.
  Future<bool> _addTag() {
    if (_adding case final adding?) return adding;
    final label = _newTagCtl.text.trim();
    if (label.isEmpty) return Future.value(true);
    final adding = _create(label);
    _adding = adding;
    return adding.whenComplete(() => _adding = null);
  }

  Future<bool> _create(String label) async {
    try {
      await widget.onCreateTag(ref, label, _newColor);
    } catch (e) {
      if (!mounted) return false;
      final notice = describeErrorNotice(
        AppLocalizations.of(context),
        e,
        context: ErrorContext.tool,
      );
      Report.errorContext(
        context,
        'providers',
        notice.message,
        summary: notice.summary,
        error: e,
      );
      return false;
    }
    if (!mounted) return true;
    final updatedTags = widget.tagsOf(ref);
    final created = updatedTags.where((t) => t.label == label).toList();
    setState(() {
      if (created.isNotEmpty) _selected.add(created.last.id);
      _newTagCtl.clear();
    });
    return true;
  }

  static double _actionWidth(BuildContext context, List<String> labels) {
    final style = Theme.of(context).textTheme.labelLarge;
    var widest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        maxLines: 1,
      )..layout();
      if (painter.width > widest) widest = painter.width;
      painter.dispose();
    }
    return (widest + 2 * 24).ceilToDouble();
  }
}
