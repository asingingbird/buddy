import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/settings/widgets/settings_section.dart';
import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';
import 'app_switch.dart';
import 'menu_back_entry.dart';
import 'named_slider.dart';
import 'notification_toast_scope.dart';

/// A mark on an option's row, such as the agent mark on a value the agent
/// set. The row draws it where it puts its mark, and a screen reader hears
/// its words ([semanticsHint]) in the row's own item, after the row's name
/// and value ("Reasoning effort, High, From the agent"), never as an item of
/// its own, so the mark itself adds nothing to the semantics tree (owner,
/// 2026-11-29, AGENT-MARK-SR A).
abstract class OptionMark extends StatelessWidget {
  const OptionMark({super.key});

  /// The words a screen reader hears for the mark, with its row.
  String semanticsHint(BuildContext context);
}

/// One on/off option in a config panel card: the option's bar icon, its label
/// (with an optional [note] under it), an optional [mark], then the switch.
/// The icon sits in the agent row's icon column, so labels start where the
/// agent name does.
class PanelSwitchRow extends StatelessWidget {
  const PanelSwitchRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.onChanged,
    this.note,
    this.tooltip,
    this.mark,
  });

  final IconData icon;
  final String label;
  final bool value;

  /// Null disables the switch; with no [note], the label is muted too.
  final ValueChanged<bool>? onChanged;
  final String? note;

  /// Shown over the label; a screen reader hears it only when it says more
  /// than [label], which the switch reads.
  final String? tooltip;

  /// Drawn before the switch, and read with it.
  final OptionMark? mark;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    // The switch reads the row's name, so the label is no item of its own
    // and the name is read once; a tooltip only repeating it is for the eye
    // and the pointer, one saying more ("Web access (this model can't use
    // tools)") is still read.
    Widget text = ExcludeSemantics(
      child: Text(
        label,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: onChanged == null && note == null ? cs.onSurfaceVariant : null,
        ),
      ),
    );
    if (tooltip != null) {
      text = Tooltip(
        message: tooltip,
        excludeFromSemantics: tooltip == label,
        child: text,
      );
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 48),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        child: Row(
          children: [
            SizedBox(
              width: 24,
              child: Icon(icon, size: 20, color: cs.onSurfaceVariant),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  text,
                  if (note != null)
                    Text(
                      note!,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: context.appSecondaryText,
                      ),
                    ),
                ],
              ),
            ),
            ?mark,
            AppSwitch(
              label: label,
              hint: mark?.semanticsHint(context),
              value: value,
              onChanged: onChanged,
              activeTrackColor: cs.primary,
            ),
          ],
        ),
      ),
    );
  }
}

/// The room a [PanelDropdown]'s or [PanelTemperatureRow]'s mark is given:
/// the agent mark's 14 px icon and the 4 px after it.
const double _markExtent = 14 + AppSpacing.xs;

/// Card dropdown shared by Draw's size/ratio and Chat/Workshop effort.
/// Options float above the panel; an outside tap closes only the list.
class PanelDropdown<T> extends StatefulWidget {
  const PanelDropdown({
    super.key,
    required this.value,
    required this.options,
    required this.label,
    required this.onSelected,
    required this.width,
    required this.groupId,
    this.leadingIcon,
    this.enabled = true,
    this.disabledLabel,
    this.semanticLabel,
    this.semanticValue,
    this.mark,
  });

  final T value;
  final List<T> options;
  final String Function(T) label;
  final ValueChanged<T> onSelected;
  final double width;
  final Object groupId;
  final IconData? leadingIcon;
  final bool enabled;
  final String? disabledLabel;
  final String? semanticLabel;
  final String? semanticValue;

  /// A mark in the field before its arrow, such as the agent mark on a value
  /// the agent set (owner, 2026-11-28, CHAT-57.6 A); the value keeps the
  /// card's centre, as much room kept before it. The field is read with it.
  final OptionMark? mark;

  @override
  State<PanelDropdown<T>> createState() => _PanelDropdownState<T>();
}

class _PanelDropdownState<T> extends State<PanelDropdown<T>> {
  OverlayEntry? _entry;
  bool get _isOpen => _entry != null;
  final _link = LayerLink();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  int _active = 0;
  final _back = MenuBackEntry();
  static const _itemHeight = 48.0;

  /// Set while the focus came from a pointer open, which takes it only so the
  /// list's keys work: the outline is a keyboard mark, so it waits for a key.
  bool _pointerFocus = false;

  bool get _enabled => widget.enabled && widget.options.isNotEmpty;

  bool get _showsOutline =>
      _focus.hasFocus &&
      !_pointerFocus &&
      FocusManager.instance.highlightMode == FocusHighlightMode.traditional;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_highlightModeChanged);
  }

  void _highlightModeChanged(FocusHighlightMode _) => setState(() {});

  void _close() {
    _back.closed();
    _entry
      ?..remove()
      ..dispose();
    _entry = null;
    setState(() {});
  }

  void _open({bool pointer = false}) {
    if (!_enabled) return;
    if (pointer && !_focus.hasFocus) _pointerFocus = true;
    _active = widget.options
        .indexOf(widget.value)
        .clamp(0, widget.options.length - 1);
    _focus.requestFocus();
    _entry = OverlayEntry(builder: _overlay);
    NotificationToastScope.insertBelowToasts(context, _entry!);
    // Back closes the list, and only the list, before the menu it sits in.
    _back.opened(context, _close);
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => _revealActive());
  }

  void _revealActive() {
    if (!_scroll.hasClients) return;
    final top = _active * _itemHeight;
    final bottom = top + _itemHeight;
    final position = _scroll.position;
    if (top < position.pixels) {
      _scroll.jumpTo(top);
    } else if (bottom > position.pixels + position.viewportDimension) {
      _scroll.jumpTo(
        (bottom - position.viewportDimension).clamp(
          0,
          position.maxScrollExtent,
        ),
      );
    }
  }

  void _select(T value) {
    _close();
    widget.onSelected(value);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_enabled || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    if (_pointerFocus) setState(() => _pointerFocus = false);
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.tab && _isOpen) {
      return KeyEventResult.handled;
    }
    // Under the open list these would scroll the panel, and the list, which
    // follows its trigger, off the window (APP-27 line 1), so the list keeps
    // them: Page Down and Page Up move the highlight by as many options as
    // it shows, Home and End to the first and last option, and Enter or
    // Space then chooses it, as after the arrows (owner, 2026-11-18,
    // APP-27.1 A).
    if (_isOpen &&
        (key == LogicalKeyboardKey.pageUp ||
            key == LogicalKeyboardKey.pageDown ||
            key == LogicalKeyboardKey.home ||
            key == LogicalKeyboardKey.end)) {
      final last = widget.options.length - 1;
      final page = _scroll.hasClients
          ? (_scroll.position.viewportDimension / _itemHeight).floor().clamp(
              1,
              widget.options.length,
            )
          : 1;
      final int next;
      if (key == LogicalKeyboardKey.home) {
        next = 0;
      } else if (key == LogicalKeyboardKey.end) {
        next = last;
      } else if (key == LogicalKeyboardKey.pageUp) {
        next = _active - page;
      } else {
        next = _active + page;
      }
      setState(() => _active = next.clamp(0, last));
      _revealActive();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape && _isOpen) {
      _close();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space) {
      _isOpen ? _select(widget.options[_active]) : _open();
      return KeyEventResult.handled;
    }
    final next =
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowRight;
    final previous =
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft;
    if (next || previous) {
      if (!_isOpen) {
        _open();
      } else {
        setState(
          () => _active = (_active + (next ? 1 : -1)).clamp(
            0,
            widget.options.length - 1,
          ),
        );
        _revealActive();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled && _isOpen) {
      final entry = _entry;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_entry, entry)) _close();
      });
    }
  }

  @override
  void didUpdateWidget(covariant PanelDropdown<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isOpen &&
        (!_enabled || oldWidget.options.length != widget.options.length)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _close();
      });
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_highlightModeChanged);
    _back.closed();
    _entry
      ?..remove()
      ..dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    if (_isOpen) {
      final entry = _entry;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(entry, _entry)) entry?.markNeedsBuild();
      });
    }
    final valueLabel = _enabled
        ? widget.label(widget.value)
        : widget.disabledLabel ?? widget.label(widget.value);
    return Focus(
      focusNode: _focus,
      onFocusChange: (focused) => setState(() {
        if (!focused) _pointerFocus = false;
      }),
      onKeyEvent: _onKey,
      canRequestFocus: _enabled,
      child: CompositedTransformTarget(
        link: _link,
        child: Semantics(
          button: true,
          expanded: _isOpen,
          enabled: _enabled,
          label: widget.semanticLabel,
          value: widget.semanticValue ?? valueLabel,
          hint: widget.mark?.semanticsHint(context),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: _showsOutline
                  ? Border.all(color: cs.primary, width: 2)
                  : null,
            ),
            child: SettingsCard(
              child: InkWell(
                canRequestFocus: false,
                borderRadius: BorderRadius.circular(AppRadius.md),
                onTap: _enabled
                    ? () => _isOpen ? _close() : _open(pointer: true)
                    : null,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 48),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                    child: ExcludeSemantics(
                      child: Row(
                        children: [
                          // The panel's 24 px icon column, as the switch
                          // rows', and as wide as the arrow at the end, so
                          // the value sits on the card's centre (owner,
                          // 2026-11-11, REG-247.9).
                          SizedBox(
                            width: 24,
                            child: widget.leadingIcon == null
                                ? null
                                : Icon(
                                    widget.leadingIcon,
                                    size: 20,
                                    color: cs.onSurfaceVariant,
                                  ),
                          ),
                          if (widget.mark != null)
                            const SizedBox(width: _markExtent),
                          Expanded(
                            child: Text(
                              valueLabel,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                                color: _enabled ? null : cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (widget.mark case final mark?)
                            SizedBox(width: _markExtent, child: mark),
                          AnimatedRotation(
                            turns: _isOpen ? 0.5 : 0,
                            duration: const Duration(milliseconds: 150),
                            child: Icon(
                              AppIcons.dropdown,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _overlay(BuildContext overlayContext) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final overlay =
            Overlay.of(
                  overlayContext,
                  rootOverlay: true,
                ).context.findRenderObject()!
                as RenderBox;
        final trigger = this.context.findRenderObject()! as RenderBox;
        final origin = trigger.localToGlobal(Offset.zero, ancestor: overlay);
        final fullHeight =
            _itemHeight * widget.options.length + AppSpacing.xs * 2 + 2;
        // Read the root entry before removing the list's scrollbar padding:
        // the options panel has already removed padding around its trigger.
        final viewPadding = MediaQuery.viewPaddingOf(overlayContext);
        final minTop = viewPadding.top + AppSpacing.sm;
        final maxBottom =
            overlay.size.height - viewPadding.bottom - AppSpacing.sm;
        final safeHeight = (maxBottom - minTop).clamp(0.0, double.infinity);
        final below =
            (maxBottom - origin.dy - trigger.size.height - AppSpacing.xs).clamp(
              0.0,
              safeHeight,
            );
        final above = (origin.dy - AppSpacing.xs - minTop).clamp(
          0.0,
          safeHeight,
        );
        final upwards = below < fullHeight && above > below;
        final available = upwards ? above : below;
        final height = fullHeight.clamp(0.0, available);
        final width = widget.width.clamp(
          0.0,
          (overlay.size.width - AppSpacing.sm * 2).clamp(0.0, double.infinity),
        );
        final left = origin.dx.clamp(
          AppSpacing.sm,
          overlay.size.width - AppSpacing.sm - width,
        );
        final top =
            (upwards
                    ? origin.dy - AppSpacing.xs - height
                    : origin.dy + trigger.size.height + AppSpacing.xs)
                .clamp(
                  minTop,
                  (maxBottom - height).clamp(minTop, double.infinity),
                );
        return Stack(
          children: [
            Positioned.fill(
              child: BlockSemantics(
                child: ExcludeSemantics(
                  child: TapRegion(
                    groupId: widget.groupId,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _close,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Semantics(
                container: true,
                label: MaterialLocalizations.of(
                  context,
                ).modalBarrierDismissLabel,
                onDismiss: _close,
                child: const IgnorePointer(child: SizedBox.expand()),
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              child: CompositedTransformFollower(
                link: _link,
                showWhenUnlinked: false,
                offset: Offset(left - origin.dx, top - origin.dy),
                child: SizedBox(
                  width: width,
                  height: height,
                  child: TapRegion(
                    groupId: widget.groupId,
                    child: Semantics(
                      scopesRoute: true,
                      namesRoute: true,
                      explicitChildNodes: true,
                      label: widget.semanticLabel,
                      child: Material(
                        key: const ValueKey('panel-dropdown-list'),
                        color:
                            theme.menuTheme.style?.backgroundColor?.resolve(
                              {},
                            ) ??
                            cs.surfaceContainer,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        clipBehavior: Clip.antiAlias,
                        child: Container(
                          padding: const EdgeInsets.all(AppSpacing.xs),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            border: Border.all(color: cs.outlineVariant),
                          ),
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: (height - AppSpacing.xs * 2 - 2).clamp(
                                0,
                                _itemHeight * widget.options.length,
                              ),
                            ),
                            child: MediaQuery.removePadding(
                              context: context,
                              removeLeft: true,
                              removeTop: true,
                              removeRight: true,
                              removeBottom: true,
                              child: Scrollbar(
                                controller: _scroll,
                                thumbVisibility: height < fullHeight,
                                child: SingleChildScrollView(
                                  controller: _scroll,
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      for (
                                        var i = 0;
                                        i < widget.options.length;
                                        i++
                                      )
                                        Semantics(
                                          key: ValueKey(
                                            'panel-dropdown-option-$i',
                                          ),
                                          button: true,
                                          selected:
                                              widget.options[i] == widget.value,
                                          child: InkWell(
                                            canRequestFocus: false,
                                            borderRadius: BorderRadius.circular(
                                              AppRadius.sm,
                                            ),
                                            onTap: () =>
                                                _select(widget.options[i]),
                                            child: Container(
                                              height: _itemHeight,
                                              alignment: Alignment.center,
                                              decoration: BoxDecoration(
                                                color:
                                                    widget.options[i] ==
                                                        widget.value
                                                    ? cs.primaryContainer
                                                    : (i == _active &&
                                                              _focus.hasFocus
                                                          ? cs.surfaceContainerHighest
                                                          : Colors.transparent),
                                                borderRadius:
                                                    BorderRadius.circular(
                                                      AppRadius.sm,
                                                    ),
                                              ),
                                              child: Text(
                                                widget.label(widget.options[i]),
                                                style: theme
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(
                                                      color:
                                                          widget.options[i] ==
                                                              widget.value
                                                          ? cs.onPrimaryContainer
                                                          : cs.onSurface,
                                                      fontWeight:
                                                          widget.options[i] ==
                                                              widget.value
                                                          ? FontWeight.w600
                                                          : null,
                                                    ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PanelAutoButton extends StatelessWidget {
  const _PanelAutoButton({required this.selected, required this.onPressed});
  final bool selected;
  final VoidCallback? onPressed;
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      selected: selected,
      child: TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
          // Compact horizontally; vertical compact density would shrink the
          // padded target to 40px and the painted minimum to 20px.
          visualDensity: const VisualDensity(horizontal: -2),
          tapTargetSize: MaterialTapTargetSize.padded,
          textStyle: Theme.of(context).textTheme.labelMedium,
          foregroundColor: selected ? cs.onPrimaryContainer : cs.onSurface,
          backgroundColor: selected ? cs.primaryContainer : Colors.transparent,
          side: BorderSide(color: cs.outline),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
        ),
        child: Text(AppLocalizations.of(context).levelAuto),
      ),
    );
  }
}

/// Shared compact temperature slider + numeric readout + Auto pill with 48px
/// targets.
class PanelTemperatureRow extends StatelessWidget {
  const PanelTemperatureRow({
    super.key,
    required this.temperature,
    required this.enabled,
    required this.onChanged,
    this.mark,
  });

  final double? temperature;
  final bool enabled;
  final ValueChanged<double?> onChanged;

  /// A mark after the value, such as the agent mark on a temperature the
  /// agent set (owner, 2026-11-28, CHAT-57.6 A); the slider is read with it.
  final OptionMark? mark;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isAuto = temperature == null;
    // Auto reads "Auto", as it does in the bar and for effort, never as the
    // slider's resting 1.0 (CHAT review: the model default is not 1.0).
    final val = isAuto ? l10n.levelAuto : temperature!.toStringAsFixed(1);

    final valueStyle = theme.textTheme.labelMedium?.copyWith(
      fontWeight: FontWeight.w600,
      color: cs.onSurface,
    );
    final textScaler = MediaQuery.textScalerOf(context);
    double measure(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: textScaler,
      )..layout();
      final width = painter.width;
      painter.dispose();
      return width;
    }

    // The readout reserves the wider of "Auto" and a value, so the slider
    // keeps its length when the user toggles between them; a mark takes its
    // room after it, 4 px on.
    final valueWidth = [
      measure(l10n.levelAuto, valueStyle),
      measure('2.0', valueStyle),
    ].reduce((a, b) => a > b ? a : b);
    final readoutWidth =
        valueWidth + (mark == null ? 0 : AppSpacing.xs + _markExtent);
    // Match Auto's 10px side padding and invisible 48px target width.
    final autoWidth =
        (measure(l10n.levelAuto, theme.textTheme.labelMedium) + 20).clamp(
          48.0,
          double.infinity,
        );
    // The slider reads the value ([NamedSlider.semanticValue]), so the
    // readout is no item of its own and the value is read once.
    final value = ExcludeSemantics(
      child: Text(val, maxLines: 1, softWrap: false, style: valueStyle),
    );
    final readout = SizedBox(
      width: readoutWidth,
      child: mark == null
          ? value
          : Row(
              children: [
                SizedBox(width: valueWidth, child: value),
                const SizedBox(width: AppSpacing.xs),
                SizedBox(width: _markExtent, child: mark),
              ],
            ),
    );
    // Fixed height: in a bounded parent a Slider otherwise fills it.
    final slider = SizedBox(
      height: 48,
      child: NamedSlider(
        label: l10n.chatTemperature,
        semanticValue: val,
        hint: mark?.semanticsHint(context),
        child: Slider(
          value: temperature ?? 1.0,
          min: 0.0,
          max: 2.0,
          divisions: 20,
          activeColor: cs.primary,
          inactiveColor: cs.outline,
          label: temperature?.toStringAsFixed(1) ?? l10n.levelAuto,
          semanticFormatterCallback: (v) => v.toStringAsFixed(1),
          onChanged: enabled ? onChanged : null,
        ),
      ),
    );
    final auto = _PanelAutoButton(
      selected: isAuto,
      onPressed: enabled ? () => onChanged(null) : null,
    );
    // A 20 px icon in the panel's 24 px icon column, as the switch rows'
    // (owner, 2026-11-11, REG-247.9).
    final icon = SizedBox(
      width: _TemperatureRowLayout._icon,
      child: Icon(AppIcons.temperature, size: 20, color: cs.onSurfaceVariant),
    );

    // MenuAnchor sizes its panel from intrinsic dimensions, which a
    // LayoutBuilder cannot report; the delegate decides from its own width.
    return CustomMultiChildLayout(
      delegate: _TemperatureRowLayout(
        readoutWidth: readoutWidth,
        autoWidth: autoWidth,
        textDirection: Directionality.of(context),
      ),
      children: [
        LayoutId(id: _TemperatureSlot.icon, child: icon),
        LayoutId(id: _TemperatureSlot.readout, child: readout),
        LayoutId(id: _TemperatureSlot.slider, child: slider),
        LayoutId(id: _TemperatureSlot.auto, child: auto),
      ],
    );
  }
}

/// Why a [PanelTemperatureRow] is greyed, centred under it in its card:
/// "Temperature (not supported by this model)". Chat's panel (so Free
/// talk's) and the Workshop's both show it (owner, 2026-11-25, XC-70.3 A).
class PanelTemperatureNote extends StatelessWidget {
  const PanelTemperatureNote({super.key});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
    // Centred lines once it wraps (owner, 2026-11-11, XC-49).
    child: Text(
      AppLocalizations.of(context).chatTemperatureUnsupported,
      textAlign: TextAlign.center,
      style: Theme.of(
        context,
      ).textTheme.bodySmall?.copyWith(color: context.appSecondaryText),
    ),
  );
}

enum _TemperatureSlot { icon, readout, slider, auto }

/// One 48 px row while the slider keeps a usable length; otherwise the value
/// and Auto take the first row and the slider the whole second one, like the
/// effort control above it.
class _TemperatureRowLayout extends MultiChildLayoutDelegate {
  _TemperatureRowLayout({
    required this.readoutWidth,
    required this.autoWidth,
    required this.textDirection,
  });

  final double readoutWidth;
  final double autoWidth;
  final TextDirection textDirection;

  static const double _row = 48;
  static const double _icon = 24;
  static const double _lead = _icon + AppSpacing.xs;

  /// Below this the 21-step slider is too short to set a value precisely.
  static const double _minSlider = 120;

  bool _stacked(double width) =>
      width - _lead - readoutWidth - autoWidth < _minSlider;

  @override
  Size getSize(BoxConstraints constraints) {
    final width = constraints.hasBoundedWidth
        ? constraints.maxWidth
        : _lead + readoutWidth + _minSlider + autoWidth;
    return constraints.constrain(
      Size(width, _stacked(width) ? _row * 2 : _row),
    );
  }

  @override
  void performLayout(Size size) {
    final stacked = _stacked(size.width);
    Offset at(double x, double y, Size child) => Offset(
      textDirection == TextDirection.rtl ? size.width - x - child.width : x,
      y,
    );
    double centred(Size child) => (_row - child.height) / 2;

    final icon = layoutChild(_TemperatureSlot.icon, const BoxConstraints());
    positionChild(_TemperatureSlot.icon, at(0, centred(icon), icon));
    final auto = layoutChild(
      _TemperatureSlot.auto,
      BoxConstraints(maxWidth: size.width),
    );
    positionChild(
      _TemperatureSlot.auto,
      at(size.width - auto.width, centred(auto), auto),
    );
    final readout = layoutChild(
      _TemperatureSlot.readout,
      BoxConstraints.tightFor(width: readoutWidth),
    );
    positionChild(
      _TemperatureSlot.readout,
      at(_lead, centred(readout), readout),
    );
    final sliderX = stacked ? 0.0 : _lead + readoutWidth;
    final sliderWidth = stacked
        ? size.width
        : size.width - sliderX - auto.width;
    final slider = layoutChild(
      _TemperatureSlot.slider,
      BoxConstraints.tightFor(
        width: sliderWidth.clamp(0.0, size.width),
        height: _row,
      ),
    );
    positionChild(
      _TemperatureSlot.slider,
      at(sliderX, stacked ? _row : 0, slider),
    );
  }

  @override
  bool shouldRelayout(_TemperatureRowLayout old) =>
      old.readoutWidth != readoutWidth ||
      old.autoWidth != autoWidth ||
      old.textDirection != textDirection;
}
