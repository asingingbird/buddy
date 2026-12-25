import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:material_ui/material_ui.dart';

import '../../../core/byte_size.dart';
import '../../../l10n/app_localizations.dart';
import '../../../ui/app_icons.dart';
import '../../../ui/tokens.dart';
import '../../../ui/widgets/app_picker_sheet.dart';
import '../../../ui/widgets/app_text_context_menu.dart';
import '../../../ui/widgets/whole_words_text.dart';

/// Uniform circular highlight for local-model management action buttons.
const double localModelActionSlot = kIconButtonHighlight;

/// Those buttons' icon size; a download's Stop beside them is this size too.
const double localModelActionIconSize = 24;

/// The card width from which an on-device model card keeps its controls
/// beside its name and summary. Narrower cards, as on a phone, put them on a
/// row under the text, so the name and summary get the card's width rather
/// than breaking inside words (owner, 2026-11-11, SET-30). Providers &
/// models' model rows move their buttons under the name by the same width
/// (owner, 2026-11-12, SET-34; the cloud speech rows, 2026-11-13, SET-36.2).
const double localModelSideControlsMinWidth = 600;

/// A model catalog's "Could not load models" message: centred, and centring
/// every line once it wraps (owner, 2026-11-11, XC-49). The speech, OCR and
/// Unused models catalogs show the same one (owner, 2026-11-13, SET-36.1),
/// with Retry under it, which reads the list again (owner, 2026-11-25,
/// SET-49 line 4 A): their lists are kept for the run, so "Please try again"
/// had nothing to try with.
class ModelCatalogLoadFailed extends StatelessWidget {
  const ModelCatalogLoadFailed({super.key, required this.onRetry});

  /// Reads the failed list again.
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(l10n.modelCatalogLoadFailed, textAlign: TextAlign.center),
          TextButton(onPressed: onRetry, child: Text(l10n.actionRetry)),
        ],
      ),
    );
  }
}

/// A model row in a provider card: Providers & models' language models and
/// the cloud speech models. On a card narrower than
/// [localModelSideControlsMinWidth], as on a phone, [buttons] go on a
/// right-aligned row under the name, API name and tags, so those get the
/// card's width and break only between words, the on-device model cards'
/// rule; wider cards keep them beside (owner, 2026-11-12, SET-34; the cloud
/// speech rows, 2026-11-13, SET-36.2).
class ProviderModelRow extends StatelessWidget {
  const ProviderModelRow({
    super.key,
    required this.leading,
    required this.title,
    required this.subtitle,
    required this.buttons,
  });

  final Widget leading;
  final Widget title;
  final Widget subtitle;
  final List<Widget> buttons;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final buttonsBelow =
          constraints.maxWidth < localModelSideControlsMinWidth;
      final row = Row(mainAxisSize: MainAxisSize.min, children: buttons);
      final tile = ListTile(
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        minVerticalPadding: AppSpacing.xs,
        minTileHeight: buttonsBelow ? 0 : null,
        leading: leading,
        title: title,
        subtitle: subtitle,
        trailing: buttonsBelow ? null : row,
      );
      if (!buttonsBelow) return tile;
      return Column(
        children: [
          tile,
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.xs,
            ),
            child: Align(alignment: Alignment.centerRight, child: row),
          ),
        ],
      );
    },
  );
}

/// An on-device model card's controls on a right-aligned row under its name
/// and summary: on a narrow card, and on any card while it downloads. Its
/// right inset is the side controls' (the tile's 8 px), so the details button
/// keeps one column across every card and state (owner, 2026-11-11,
/// REG-247.13).
class LocalModelControlsRow extends StatelessWidget {
  const LocalModelControlsRow({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.md,
      0,
      AppSpacing.sm,
      AppSpacing.md,
    ),
    child: Align(alignment: Alignment.centerRight, child: child),
  );
}

/// One named stop for a model row's control: [label] on a node that also
/// reports the control's keyboard focus. The control's own semantics stay
/// out, so its tooltip isn't read as a second name; the focus they carried
/// is reported here instead, as Tab onto the control must reach a named
/// node (REG-303 line 17).
class LocalModelControlSemantics extends StatefulWidget {
  const LocalModelControlSemantics({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
  });

  final String label;
  final VoidCallback? onTap;
  final Widget child;

  @override
  State<LocalModelControlSemantics> createState() =>
      _LocalModelControlSemanticsState();
}

class _LocalModelControlSemanticsState
    extends State<LocalModelControlSemantics> {
  final _focus = FocusNode(canRequestFocus: false, skipTraversal: true);
  var _focused = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// A screen reader's request for input focus goes to the control.
  void _focusControl() {
    for (final node in _focus.descendants) {
      if (node.canRequestFocus) {
        node.requestFocus();
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      container: true,
      label: widget.label,
      button: true,
      enabled: enabled,
      focusable: enabled,
      focused: _focused,
      onTap: widget.onTap,
      onFocus: enabled ? _focusControl : null,
      child: Focus(
        focusNode: _focus,
        includeSemantics: false,
        onFocusChange: (focused) {
          if (focused != _focused) setState(() => _focused = focused);
        },
        child: ExcludeSemantics(child: widget.child),
      ),
    );
  }
}

class LocalModelActionButton extends StatelessWidget {
  const LocalModelActionButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.color,
    this.semanticLabel,
  });

  final String tooltip;
  final String? semanticLabel;
  final IconData icon;
  final VoidCallback? onPressed;
  final Color? color;

  @override
  Widget build(BuildContext context) => LocalModelControlSemantics(
    label: semanticLabel ?? tooltip,
    onTap: onPressed,
    child: IconButton(
      tooltip: tooltip,
      visualDensity: VisualDensity.standard,
      constraints: const BoxConstraints.tightFor(
        width: localModelActionSlot,
        height: localModelActionSlot,
      ),
      padding: EdgeInsets.zero,
      icon: Icon(icon, color: color, size: localModelActionIconSize),
      onPressed: onPressed,
    ),
  );
}

class InstalledModelStatus extends StatelessWidget {
  const InstalledModelStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            AppIcons.statusSuccess,
            size: 16,
            color: theme.colorScheme.primary,
          ),
          const SizedBox(width: 4),
          Text(
            AppLocalizations.of(context).modelStatusInstalled,
            style: theme.textTheme.labelMedium,
          ),
        ],
      ),
    );
  }
}

/// A model's size on its card and in its details: whole MB below 1 GB, one
/// decimal from it, as its progress and an unused folder are written
/// (owner, 2026-11-25, XC-70.7 A).
String formatLocalModelSize(int bytes) =>
    formatByteSize(bytes, style: ByteSizeStyle.model);

/// Shared peek-sheet layout for speech and OCR packages: the name, the
/// summary, a divider, then the rows (owner, 2026-11-20, MODEL-1 B).
///
/// Its [LocalModelDetailRow]s share one label column, as wide as their
/// widest label (owner, 2026-11-30, SET-57.2 A).
class LocalModelDetailsSheet extends StatelessWidget {
  const LocalModelDetailsSheet({
    super.key,
    required this.title,
    required this.summary,
    required this.children,
  });

  final String title;
  final String summary;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AppPickerHeader(title: title),
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            AppSpacing.lg,
          ),
          child: _DetailLabels(
            labels: [
              for (final row in children.whereType<LocalModelDetailRow>())
                row.label,
            ],
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(summary, style: Theme.of(context).textTheme.bodyMedium),
                const Divider(height: AppSpacing.lg),
                ...children,
              ],
            ),
          ),
        ),
      ),
    ],
  );
}

/// The labels of one sheet's rows, so each row's label column fits them all.
class _DetailLabels extends InheritedWidget {
  const _DetailLabels({required this.labels, required super.child});

  final List<String> labels;

  static List<String>? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_DetailLabels>()?.labels;

  @override
  bool updateShouldNotify(_DetailLabels oldWidget) =>
      !listEquals(labels, oldWidget.labels);
}

/// A label and its value on a details sheet.
///
/// The value starts 92 px in, or 12 px after the sheet's widest label where
/// that is further at the current text size, so a label is never split nor
/// touches its value, and nothing moves at the default size (owner,
/// 2026-11-30, SET-57.2 A). The column takes at most half the row; a label
/// longer than that wraps between its words, and a word longer than that is
/// drawn smaller, never split (DESIGN.md §7).
class LocalModelDetailRow extends StatelessWidget {
  const LocalModelDetailRow({
    super.key,
    required this.label,
    required this.value,
    this.selectable = false,
  });

  final String label;
  final String value;
  final bool selectable;

  /// Where the values start at least.
  static const minValueStart = 92.0;

  /// The room between the widest label and the values.
  static const labelGap = AppSpacing.sm + AppSpacing.xs;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final labelStyle = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    var widest = 0.0;
    for (final text in _DetailLabels.of(context) ?? [label]) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: labelStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      )..layout();
      widest = math.max(widest, painter.width.ceilToDouble());
      painter.dispose();
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: LayoutBuilder(
        builder: (context, constraints) {
          var start = math.max(minValueStart, widest + labelGap);
          if (constraints.hasBoundedWidth) {
            start = math.min(
              start,
              math.max(minValueStart, constraints.maxWidth / 2),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: start - labelGap,
                child: WholeWordsText(label, style: labelStyle),
              ),
              const SizedBox(width: labelGap),
              Expanded(
                child: selectable
                    ? SelectableText(
                        value,
                        style: theme.textTheme.bodyMedium,
                        contextMenuBuilder: appTextContextMenu,
                      )
                    : Text(value, style: theme.textTheme.bodyMedium),
              ),
            ],
          );
        },
      ),
    );
  }
}
