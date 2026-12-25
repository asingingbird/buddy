import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'control_hit_target.dart';
import 'save_document_action.dart';
import 'save_location.dart';
import 'stop_controls.dart';

/// A small copy button that mirrors the aihub copy-feedback behavior: on tap it
/// copies [text], swaps the copy icon for a check, and shows a green "success"
/// state (icon + optional label) that reverts after [duration]. With nothing
/// to copy ([text] empty or only spaces) it is greyed and does nothing, so it
/// never empties the clipboard (owner, 2026-11-25, XC-70.4 A).
class CopyButton extends StatefulWidget {
  const CopyButton({
    super.key,
    required this.text,
    this.label,
    this.compact = false,
    this.duration = const Duration(milliseconds: 1500),
  });

  final String text;
  final String? label;
  final bool compact;
  final Duration duration;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _copied = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Whether there is anything to copy.
  bool get _enabled => widget.text.trim().isNotEmpty;

  @override
  void didUpdateWidget(CopyButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Emptied while it showed Copied: greyed at once.
    if (!_enabled && _copied) {
      _timer?.cancel();
      _copied = false;
    }
  }

  Future<void> _copy() async {
    if (!_enabled) return;
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(widget.duration, () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final ok = AppColors.systemGreen;
    final base = context.appSecondaryText;
    final enabled = _enabled;
    // Greyed, the icon takes the button's disabled colour, as the compact
    // Read beside it does.
    final color = !enabled ? null : (_copied ? ok : base);

    final icon = AnimatedSwitcher(
      duration: const Duration(milliseconds: 150),
      transitionBuilder: (child, anim) =>
          ScaleTransition(scale: anim, child: child),
      child: Icon(
        _copied ? AppIcons.statusCheck : AppIcons.copy,
        key: ValueKey(_copied),
        size: kMessageActionIconSize,
        color: color,
      ),
    );

    // Its label, when given, is the icon's tooltip, as a compact
    // [SaveToFileButton]'s (XC-69.4 A).
    if (widget.compact) {
      return IconButton(
        visualDensity: VisualDensity.standard,
        tooltip: _copied
            ? l10n.actionCopied
            : (widget.label ?? l10n.actionCopy),
        icon: icon,
        onPressed: enabled ? _copy : null,
      );
    }

    return _ActionChipButton(
      onPressed: enabled ? _copy : null,
      active: _copied,
      activeColor: ok,
      icon: icon,
      label: _copied ? l10n.actionCopied : (widget.label ?? l10n.actionCopy),
    );
  }
}

/// The Save chip that sits beside [CopyButton]: writes [text] to a file the
/// user keeps (a save dialog on desktop, the share sheet on mobile; see
/// [saveDocument]) and confirms it the way Copy does, with a check and
/// "Saved" for [duration]. Cancelling leaves it unchanged; failures show a toast.
/// With nothing to save ([text] empty or only spaces) it is greyed and does
/// nothing, as Copy is, so it never offers a file with no text (owner,
/// 2026-11-27, XC-71.2 A).
class SaveToFileButton extends StatefulWidget {
  const SaveToFileButton({
    super.key,
    required this.text,
    required this.suggestedName,
    this.mimeType = 'text/plain',
    this.acceptedTypeGroups = const [],
    this.duration = const Duration(milliseconds: 1500),
    this.compact = false,
    this.stamped = false,
    this.iconSize = kMessageActionIconSize,
  });

  final String text;

  /// An icon with its label as its tooltip, as a compact [CopyButton].
  final bool compact;

  /// Its icon's size: a message action's, or 20 px in the OCR card's bar of
  /// circles (owner, 2026-11-25, XC-70.2 A: Save only, Copy all keeping its
  /// 15 px).
  final double iconSize;

  /// The file name offered in the save dialog or share sheet.
  final String suggestedName;

  /// Whether [suggestedName], the same for every save of its kind, is
  /// offered with the save's date and time ([stampedFileName]).
  final bool stamped;
  final String mimeType;
  final List<XTypeGroup> acceptedTypeGroups;
  final Duration duration;

  @override
  State<SaveToFileButton> createState() => _SaveToFileButtonState();
}

class _SaveToFileButtonState extends State<SaveToFileButton> {
  bool _saved = false;
  bool _saving = false;
  Timer? _timer;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Whether there is anything to save.
  bool get _enabled => widget.text.trim().isNotEmpty;

  @override
  void didUpdateWidget(SaveToFileButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Emptied while it showed Saved: greyed at once.
    if (!_enabled && _saved) {
      _timer?.cancel();
      _saved = false;
    }
  }

  Future<void> _save() async {
    // One dialog or share sheet at a time.
    if (_saving || !_enabled) return;
    _saving = true;
    final name = widget.stamped
        ? stampedFileName(widget.suggestedName)
        : widget.suggestedName;
    final result = await saveDocument(
      settings: settingsIn(context),
      text: widget.text,
      suggestedName: name,
      mimeType: widget.mimeType,
      acceptedTypeGroups: widget.acceptedTypeGroups,
      shareSubject: name,
    );
    _saving = false;
    if (!mounted) return;
    if (result.outcome == SaveDocumentOutcome.failed) {
      Report.errorContext(
        context,
        'save',
        AppLocalizations.of(context).shareNotSaved,
      );
      return;
    }
    if (result.outcome != SaveDocumentOutcome.saved &&
        result.outcome != SaveDocumentOutcome.shared) {
      return;
    }
    _timer?.cancel();
    setState(() => _saved = true);
    _timer = Timer(widget.duration, () {
      if (mounted) setState(() => _saved = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final ok = AppColors.systemGreen;
    final enabled = _enabled;
    final icon = AnimatedSwitcher(
      duration: const Duration(milliseconds: 150),
      transitionBuilder: (child, anim) =>
          ScaleTransition(scale: anim, child: child),
      child: Icon(
        _saved ? AppIcons.statusCheck : AppIcons.saveFile,
        key: ValueKey(_saved),
        size: widget.iconSize,
        // Greyed, the icon takes the button's disabled colour, as Copy's.
        color: !enabled ? null : (_saved ? ok : context.appSecondaryText),
      ),
    );
    final label = _saved ? l10n.actionSaved : l10n.actionSave;
    if (widget.compact) {
      return IconButton(
        visualDensity: VisualDensity.standard,
        tooltip: label,
        icon: icon,
        onPressed: enabled ? _save : null,
      );
    }
    return _ActionChipButton(
      onPressed: enabled ? _save : null,
      active: _saved,
      activeColor: ok,
      icon: icon,
      label: label,
    );
  }
}

/// Shared small text+icon action button used for Copy / Retry in message
/// footers, styled like aihub's `.msg-action-btn`.
class MessageActionButton extends StatelessWidget {
  const MessageActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.onHover,
    this.active,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  /// Optional: called once when the pointer first enters the button. Used to
  /// warm up expensive work (e.g. preloading the TTS model) before the click.
  final VoidCallback? onHover;

  /// Whether this toggle is on, shown in the accent color and announced as a
  /// toggle's state; null for a plain action.
  final bool? active;

  @override
  Widget build(BuildContext context) {
    final on = active ?? false;
    final button = _ActionChipButton(
      onPressed: onPressed,
      onHover: onHover,
      active: on,
      activeColor: context.appAccent,
      icon: Icon(
        icon,
        size: kMessageActionIconSize,
        color: on ? context.appAccent : context.appSecondaryText,
      ),
      label: label,
    );
    return active == null ? button : Semantics(toggled: on, child: button);
  }
}

/// The Stop that takes a message action's place (Read under a reply or in a
/// text sheet): the same chip, so on hover it shows the same rounded square,
/// with the Stop's ring at the action's icon size.
class MessageActionStop extends StatelessWidget {
  const MessageActionStop({super.key, required this.onStop});

  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) => _ActionChipButton(
    onPressed: onStop,
    active: false,
    activeColor: context.appAccent,
    icon: const StopGlyph(size: kMessageActionIconSize),
    label: AppLocalizations.of(context).actionStop,
  );
}

class _ActionChipButton extends StatefulWidget {
  const _ActionChipButton({
    required this.onPressed,
    required this.active,
    required this.activeColor,
    required this.icon,
    required this.label,
    this.onHover,
  });

  /// Null greys the chip: no highlight, nothing to press (a Copy with
  /// nothing to copy, XC-70.4 A).
  final VoidCallback? onPressed;
  final bool active;
  final Color activeColor;
  final Widget icon;
  final String label;
  final VoidCallback? onHover;

  @override
  State<_ActionChipButton> createState() => _ActionChipButtonState();
}

class _ActionChipButtonState extends State<_ActionChipButton> {
  bool _hovered = false;
  bool _focused = false;

  /// The focus mark follows the keyboard-highlight signal, as
  /// `ImageViewerButton`'s `onShowFocusHighlight` does (REG-233.15): a touch
  /// hides it while the chip keeps focus, and the next key brings it back.
  bool get _showsFocus =>
      _focused &&
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    super.dispose();
  }

  void _highlightModeChanged(FocusHighlightMode _) {
    if (_focused) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onPressed != null;
    final active = widget.active && enabled;
    final marked = enabled && (_hovered || _showsFocus);
    // Greyed as a disabled icon button is.
    final fg = !enabled
        ? Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38)
        : active
        ? widget.activeColor
        : (marked ? context.appInk : context.appSecondaryText);

    final Color bg;
    final Color border;
    if (active) {
      bg = widget.activeColor.withValues(alpha: 0.12);
      border = widget.activeColor.withValues(alpha: 0.5);
    } else if (marked) {
      bg = context.appSurfaceSecondary;
      border = context.appHairline;
    } else {
      bg = context.appSurfaceSecondary.withValues(alpha: 0);
      border = context.appHairline.withValues(alpha: 0);
    }

    // Apply the current foreground color to the icon.
    final icon = IconTheme.merge(
      data: IconThemeData(color: fg),
      child: widget.icon,
    );

    // The tooltip stays the name; the button flag tells a screen reader what
    // it is, as the icon buttons beside the chips do.
    return Tooltip(
      message: widget.label,
      waitDuration: const Duration(milliseconds: 400),
      child: Semantics(
        button: true,
        // Said only when greyed, so an enabled chip reads as it always has.
        enabled: enabled ? null : false,
        child: ControlHitTarget(
          child: MouseRegion(
            cursor: enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            onEnter: (_) {
              setState(() => _hovered = true);
              widget.onHover?.call();
            },
            onExit: (_) => setState(() => _hovered = false),
            child: Material(
              color: bg,
              animationDuration: const Duration(milliseconds: 120),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.sm),
                side: BorderSide(color: border),
              ),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.onPressed,
                onFocusChange: (value) => setState(() => _focused = value),
                borderRadius: BorderRadius.circular(AppRadius.sm),
                child: Padding(
                  padding: const EdgeInsets.all(_actionChipPadding),
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Size of the icon in every message action button, and of the ring a Stop
/// that replaces one shows at rest.
const double kMessageActionIconSize = 15;

/// Padding between an action button's icon and its highlight box.
const double _actionChipPadding = AppSpacing.sm;

/// The rounded square a message action button highlights on hover, and the
/// hover highlight of a Stop that replaces one.
const double kMessageActionSize =
    kMessageActionIconSize + 2 * _actionChipPadding;

/// The edge of the content above a [MessageActions] row that its buttons'
/// highlight boxes line up with: [start] for a reply on the page, [end] for a
/// prompt bubble.
enum MessageActionsEdge { start, end }

/// The shared action row that sits just under a message/prompt bubble in both
/// chat and draw (Copy / Retry / Insert). Owns the standard footer padding and
/// inserts a uniform gap between [children], so callers only pass the buttons
/// they need. A row too narrow for every button continues on a second line,
/// each button keeping its 48 px target (REG-247.33).
class MessageActions extends StatelessWidget {
  const MessageActions({super.key, required this.children, this.edge});

  /// The action buttons (e.g. [CopyButton], [MessageActionButton]) in order.
  /// A gap is inserted automatically between them.
  final List<Widget> children;

  /// Set: the outer button's highlight box lines up with that edge of the
  /// bubble or reply, its 48 px target reaching past it. Null keeps the
  /// targets inside the row's own bounds.
  final MessageActionsEdge? edge;

  /// Gap between a 48 px action target's edge and its highlight box.
  static const boxInset =
      (kMinInteractiveDimension -
          kMessageActionIconSize -
          2 * _actionChipPadding) /
      2;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    Widget row = Wrap(
      spacing: AppSpacing.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: children,
    );
    if (edge case final edge?) {
      final outward = edge == MessageActionsEdge.end ? 1.0 : -1.0;
      final ltr = Directionality.of(context) == TextDirection.ltr;
      row = Transform.translate(
        offset: Offset((ltr ? outward : -outward) * boxInset, 0),
        child: row,
      );
    }
    return Padding(
      padding: const EdgeInsets.only(
        top: AppSpacing.actionGap,
        bottom: AppSpacing.xs,
      ),
      child: row,
    );
  }
}
