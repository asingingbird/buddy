import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../app_icons.dart';
import '../tokens.dart';
import 'whole_words_text.dart';

enum MenuPickerStyle { pill, field, custom }

class MenuPickerField<T> extends StatefulWidget {
  const MenuPickerField.field({
    super.key,
    required this.label,
    required this.value,
    required this.items,
    required this.itemLabel,
    required this.onChanged,
    this.width,
    this.itemEnabled,
    this.semanticLabel,
  }) : style = MenuPickerStyle.field,
       triggerBuilder = null,
       openAbove = false,
       onOpen = null,
       onClose = null,
       wrapLabel = false,
       sizeToOptions = false,
       borderSide = null;

  const MenuPickerField.pill({
    super.key,
    required this.value,
    required this.items,
    required this.itemLabel,
    required this.onChanged,
    this.width,
    this.wrapLabel = false,
    this.sizeToOptions = false,
    this.borderSide,
    this.itemEnabled,
    this.semanticLabel,
  }) : style = MenuPickerStyle.pill,
       label = null,
       triggerBuilder = null,
       openAbove = false,
       onOpen = null,
       onClose = null;

  /// A custom trigger reports every selection, including reselecting its value.
  const MenuPickerField.custom({
    super.key,
    required this.value,
    required this.items,
    required this.itemLabel,
    required FutureOr<void> Function(T) onSelected,
    required this.triggerBuilder,
    this.width,
    this.openAbove = false,
    this.onOpen,
    this.onClose,
    this.itemEnabled,
    this.semanticLabel,
  }) : style = MenuPickerStyle.custom,
       label = null,
       wrapLabel = false,
       sizeToOptions = false,
       borderSide = null,
       onChanged = onSelected;

  final MenuPickerStyle style;
  final String? label;
  final String? semanticLabel;
  final T value;
  final List<T> items;
  final String Function(T) itemLabel;
  final FutureOr<void> Function(T) onChanged;
  final double? width;
  final bool wrapLabel;

  /// Opt-in width that fits both the trigger and every popup option.
  final bool sizeToOptions;
  final BorderSide? borderSide;
  final bool Function(T)? itemEnabled;
  final Widget Function(BuildContext, VoidCallback)? triggerBuilder;
  final bool openAbove;

  /// Returning false cancels opening, for example when an async owner expired.
  final FutureOr<bool> Function()? onOpen;
  final FutureOr<void> Function()? onClose;

  @override
  State<MenuPickerField<T>> createState() => _MenuPickerFieldState<T>();

  /// The width a [sizeToOptions] pill takes for [value] and [items]: its
  /// longest option in the menu's bold label, with the menu row's padding
  /// and gutters. A caller lining pills up gives them the widest one's as
  /// [width] (Translate's language bar, REG-247 line 18).
  static double optionsWidth<V>(
    BuildContext context, {
    required V value,
    required List<V> items,
    required String Function(V) itemLabel,
  }) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final style = Theme.of(
      context,
    ).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600);
    var longest = 0.0;
    for (final item in [value, ...items]) {
      painter.text = TextSpan(text: itemLabel(item), style: style);
      painter.layout();
      longest = math.max(longest, painter.width);
    }
    painter.dispose();
    // Popup row: outer + inner padding, and equal check-icon gutters right
    // beside the label (owner, 2026-11-11, XC-45.19). The pill's label room,
    // between its chevron and the space that balances it, is no narrower.
    return (longest + 2 * (AppSpacing.xs + AppSpacing.sm) + 36 + 2)
        .ceilToDouble();
  }

  /// The width a field's or custom trigger's list needs for every option on
  /// one line: its longest option in the selected row's bold body text, the
  /// row's padding and the check after the label, as `_MenuRow` lays it out.
  static double _fieldRowsWidth<V>(
    BuildContext context, {
    required List<V> items,
    required String Function(V) itemLabel,
  }) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    );
    final style = Theme.of(
      context,
    ).textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600);
    var longest = 0.0;
    for (final item in items) {
      painter.text = TextSpan(text: itemLabel(item), style: style);
      painter.layout();
      longest = math.max(longest, painter.width);
    }
    painter.dispose();
    return (longest + 2 * AppSpacing.xs + 2 * (AppSpacing.md - 4) + 18 + 2)
        .ceilToDouble();
  }
}

class _MenuPickerFieldState<T> extends State<MenuPickerField<T>> {
  /// Ties the popup to the field's layer, so the popup MOVES WITH it. A
  /// showMenu()/RelativeRect popup is positioned once and cannot follow, which is
  /// why the menu used to hang in the air while the keyboard-lifted panel slid
  /// back down beneath it.
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  LocalHistoryEntry? _history;
  bool _opening = false;
  final _triggerFocus = FocusNode();

  /// What [_remove] hands focus back to. A pill gets it back only when it had
  /// focus at open (a keyboard open), so a pointer choice leaves no focus mark.
  /// A custom trigger hands it back to whatever held it, except a text field,
  /// so a phone's keyboard stays down after a pick.
  FocusNode? _restoreFocus;
  double? _width(BuildContext context, ThemeData theme) {
    if (!widget.sizeToOptions) return widget.width;
    return math.max(
      widget.width ?? 0,
      MenuPickerField.optionsWidth(
        context,
        value: widget.value,
        items: widget.items,
        itemLabel: widget.itemLabel,
      ),
    );
  }

  /// The chevron after a pill's label; the pill puts as much space before the
  /// label, so the label is centred on the pill, where its menu row is drawn
  /// (XC-50.4).
  static const double _chevronRoom = 20;

  /// The window's size when the list opened: it is placed and capped for
  /// that window, so a turn or resize closes it, as Flutter's own menus do
  /// (APP-24 line 1).
  Size? _openSize;

  /// The theme's brightness and the language when the list opened: its
  /// panel and rows are drawn in those, so a switch of the system's theme
  /// or language closes it too, as a resize does, rather than leave light
  /// rows on a dark panel or the old language's names (owner, 2026-11-30,
  /// XC-73.4 A). Tapped again, it opens in the new look.
  Brightness? _openBrightness;
  Locale? _openLocale;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    final brightness = Theme.of(context).brightness;
    final locale = Localizations.maybeLocaleOf(context);
    if (_entry == null ||
        (size == _openSize &&
            brightness == _openBrightness &&
            locale == _openLocale)) {
      return;
    }
    // After the frame: closing calls the owner's onClose, which may update
    // an ancestor, and this runs during build.
    final entry = _entry;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_entry, entry)) _remove();
    });
  }

  @override
  void dispose() {
    _remove(restoreFocus: false, rebuild: false);
    _triggerFocus.dispose();
    super.dispose();
  }

  void _remove({
    bool notifyClose = true,
    bool restoreFocus = true,
    bool rebuild = true,
  }) {
    final wasOpen = _entry != null;
    // Taken first: removing the history entry calls back into this method.
    final restore = _restoreFocus;
    _restoreFocus = null;
    _entry
      ?..remove()
      ..dispose();
    _entry = null;
    final history = _history;
    _history = null;
    history?.remove();
    if (wasOpen && restoreFocus && mounted) restore?.requestFocus();
    if (wasOpen && notifyClose) widget.onClose?.call();
    if (wasOpen && rebuild && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isPill = widget.style == MenuPickerStyle.pill;
    // Both styles use the controls radius so the button and its popup panel
    // read as one round-rect control (not a stadium/capsule).
    final radius = AppRadius.sm;

    void open() => _open(context, theme, isPill, radius);
    if (widget.triggerBuilder != null) {
      return MergeSemantics(
        child: Semantics(
          button: true,
          expanded: _entry != null,
          child: CompositedTransformTarget(
            link: _link,
            child: widget.triggerBuilder!(context, open),
          ),
        ),
      );
    }
    Widget child;
    if (isPill) {
      child = Container(
        width: _width(context, theme),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: 7,
        ),
        // Visible round-rect outline — the pill used to be borderless, so it
        // didn't read as a button at all.
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(radius),
          border: Border.fromBorderSide(
            widget.borderSide ??
                BorderSide(color: theme.colorScheme.outlineVariant),
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Balances the chevron, so the value is centred on the pill, as
            // its menu row is centred between equal gutters: it stays in
            // place when the menu opens over it (XC-50.4).
            const SizedBox(width: _chevronRoom),
            Expanded(
              child: widget.wrapLabel
                  ? WholeWordsText(
                      widget.itemLabel(widget.value),
                      textAlign: TextAlign.center,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    )
                  : Text(
                      widget.itemLabel(widget.value),
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelLarge?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
            ),
            Icon(
              AppIcons.dropdown,
              size: _chevronRoom,
              color: context.appSecondaryText,
            ),
          ],
        ),
      );
    } else {
      child = InputDecorator(
        decoration: InputDecoration(labelText: widget.label),
        isEmpty: widget.value == null,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                widget.itemLabel(widget.value),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Icon(AppIcons.dropdown, size: 20, color: context.appSecondaryText),
          ],
        ),
      );
    }

    // Its own node, so the name and value are not merged into a row or card
    // that also shows the name as text.
    return Semantics(
      container: widget.semanticLabel != null,
      label: widget.semanticLabel,
      value: widget.semanticLabel == null
          ? null
          : widget.itemLabel(widget.value),
      button: true,
      expanded: _entry != null,
      // The target half of the link: the popup follows THIS box.
      child: CompositedTransformTarget(
        link: _link,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(radius),
          child: InkWell(
            borderRadius: BorderRadius.circular(radius),
            focusNode: _triggerFocus,
            onTap: open,
            child: widget.semanticLabel == null
                ? child
                : ExcludeSemantics(child: child),
          ),
        ),
      ),
    );
  }

  /// Shows the popup as an overlay anchored to this field's layer.
  Future<void> _open(
    BuildContext context,
    ThemeData theme,
    bool isPill,
    double radius,
  ) async {
    if (_entry != null || _opening) return;
    _opening = true;
    try {
      if (widget.onOpen != null) {
        if (!await widget.onOpen!() || !mounted) return;
        // Async preparation can refresh the options/current value in the trigger.
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted) return;
      }
    } finally {
      _opening = false;
    }
    if (!mounted || !context.mounted) return;
    if (widget.triggerBuilder == null) {
      _restoreFocus = _triggerFocus.hasFocus ? _triggerFocus : null;
    } else {
      final focus = FocusManager.instance.primaryFocus;
      final inTextField =
          focus?.context?.findAncestorWidgetOfExactType<EditableText>() != null;
      _restoreFocus = inTextField ? null : focus;
      focus?.unfocus();
    }
    final box = context.findRenderObject() as RenderBox?;
    if (box == null) return;
    final media = MediaQuery.of(context);
    // The room is the window's, inside its bars and the keyboard, and the
    // overlay's the list is drawn in, which ends at the app's bottom bar
    // under the narrow shell: not the field's own MediaQuery, whose bars and
    // keyboard an app bar, a dialog or the shell has already taken out. The
    // list keeps 8 px from each, the gap the options lists keep from the
    // system bars (owner, 2026-11-18, IMP-57 A, with XC-59 and XC-67).
    final window = MediaQueryData.fromView(View.of(context));
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final top =
        math.max(
          overlay.localToGlobal(Offset.zero).dy,
          window.viewPadding.top,
        ) +
        AppSpacing.sm;
    final bottom =
        math.min(
          overlay.localToGlobal(Offset(0, overlay.size.height)).dy,
          window.size.height -
              math.max(window.viewInsets.bottom, window.viewPadding.bottom),
        ) -
        AppSpacing.sm;
    // As wide as the rows need for every option on one line, the check and
    // the selected row's bolder label included, and never narrower than the
    // field: an option wraps only when the window is too narrow for it. The
    // list keeps 8 px from the window's sides, moving in from the field's
    // edge where it must.
    final needed = isPill
        ? MenuPickerField.optionsWidth(
            context,
            value: widget.value,
            items: widget.items,
            itemLabel: widget.itemLabel,
          )
        : MenuPickerField._fieldRowsWidth(
            context,
            items: widget.items,
            itemLabel: widget.itemLabel,
          );
    final left = window.viewPadding.left + AppSpacing.sm;
    final right = window.size.width - window.viewPadding.right - AppSpacing.sm;
    final w = math.min(
      math.max(_width(context, theme) ?? box.size.width, needed),
      math.max(0.0, right - left),
    );
    final x = box.localToGlobal(Offset.zero).dx;
    final dx = math.max(left - x, math.min(0.0, right - (x + w)));
    final below = bottom - box.localToGlobal(Offset(0, box.size.height)).dy;
    final above = box.localToGlobal(Offset.zero).dy - top;
    // Open where the whole list fits: below by default, above when it would
    // be cut short below and there is more room above (a field near the
    // bottom of a dialog). Rows are ~48px; the list is then capped to the
    // side it opens on and scrolls past that. Whether it fits is judged up
    // to the bar, the keyboard or the edge, not the 8 px short of it, which
    // only caps the list: so a list changes side only where it would cross
    // one of them, not where it merely comes within 8 px of it.
    final wanted = widget.items.length * 48.0 + 2 * AppSpacing.xs;
    final openAbove =
        widget.openAbove || (below + AppSpacing.sm < wanted && above > below);
    final maxHeight = math.max(0.0, openAbove ? above : below);
    _openSize = media.size;
    _openBrightness = theme.brightness;
    _openLocale = Localizations.maybeLocaleOf(context);
    // As a drawer's: Back closes the list, but the page's bar gains no back
    // arrow while it is open (a tab has no page to go back to).
    _history = LocalHistoryEntry(
      onRemove: _remove,
      impliesAppBarDismissal: false,
    );
    ModalRoute.of(context)?.addLocalHistoryEntry(_history!);

    Future<void> choose(T item) async {
      if (widget.itemEnabled?.call(item) == false) return;
      _remove(notifyClose: false);
      try {
        if (widget.style == MenuPickerStyle.custom || item != widget.value) {
          await widget.onChanged(item);
        }
      } finally {
        await widget.onClose?.call();
      }
    }

    _entry = OverlayEntry(
      builder: (_) => FocusScope(
        autofocus: true,
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent || event is KeyRepeatEvent) {
            if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
              node.nextFocus();
              return KeyEventResult.handled;
            }
            if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
              node.previousFocus();
              return KeyEventResult.handled;
            }
          }
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _remove();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Stack(
          children: [
            // Tap-outside to dismiss, as a menu route would; like a route's
            // modal barrier it also takes what it covers out of a screen
            // reader's reach while the list is open (APP-23).
            Positioned.fill(
              child: BlockSemantics(
                child: ExcludeSemantics(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _remove,
                  ),
                ),
              ),
            ),
            Positioned.fill(
              child: Semantics(
                label: MaterialLocalizations.of(
                  context,
                ).modalBarrierDismissLabel,
                onDismiss: _remove,
                child: const IgnorePointer(child: SizedBox.expand()),
              ),
            ),
            CompositedTransformFollower(
              link: _link,
              // Anchor the popup's top-left to the field's bottom-left, so it
              // tracks the field frame by frame while the panel moves.
              targetAnchor: openAbove
                  ? Alignment.topLeft
                  : Alignment.bottomLeft,
              followerAnchor: openAbove
                  ? Alignment.bottomLeft
                  : Alignment.topLeft,
              showWhenUnlinked: false,
              offset: Offset(dx, 0),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: maxHeight,
                  maxWidth: w,
                  minWidth: w,
                ),
                child: Semantics(
                  scopesRoute: true,
                  namesRoute: true,
                  explicitChildNodes: true,
                  label: widget.semanticLabel ?? widget.label,
                  child: Material(
                    elevation: 8,
                    // Match the BUTTON's radius so the two read as one control.
                    color: theme.menuTheme.style?.backgroundColor?.resolve({}),
                    surfaceTintColor: Colors.transparent,
                    borderRadius: BorderRadius.circular(radius),
                    clipBehavior: Clip.antiAlias,
                    child: ListView(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.xs,
                      ),
                      shrinkWrap: true,
                      children: [
                        for (final item in widget.items)
                          _MenuRow(
                            label: widget.itemLabel(item),
                            selected: item == widget.value,
                            centered: isPill,
                            theme: theme,
                            onTap: widget.itemEnabled?.call(item) == false
                                ? null
                                : () => choose(item),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    Overlay.of(context).insert(_entry!);
    setState(() {});
  }
}

/// One row of the popup.
class _MenuRow extends StatelessWidget {
  const _MenuRow({
    required this.label,
    required this.selected,
    required this.centered,
    required this.theme,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final bool centered;
  final ThemeData theme;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      selected: selected,
      enabled: onTap != null,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.xs,
          vertical: 2,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            autofocus: selected && onTap != null,
            onFocusChange: (focused) {
              if (focused) Scrollable.ensureVisible(context);
            },
            borderRadius: BorderRadius.circular(AppRadius.sm),
            onTap: onTap,
            canRequestFocus: onTap != null,
            child: Container(
              // A field's rows start where its value does, 16 px in (4 here,
              // 12 inside); a pill's rows keep the 8 px beside the gutters.
              padding: EdgeInsets.symmetric(
                horizontal: centered ? AppSpacing.sm : AppSpacing.md - 4,
                vertical: 10,
              ),
              alignment: centered ? Alignment.center : Alignment.centerLeft,
              decoration: BoxDecoration(
                color: selected
                    ? context.appAccent.withValues(alpha: 0.12)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: Row(
                children: [
                  if (centered) const SizedBox(width: 18),
                  Expanded(
                    child: Text(
                      label,
                      textAlign: centered ? TextAlign.center : TextAlign.left,
                      style:
                          (centered
                                  ? theme.textTheme.labelLarge
                                  : theme.textTheme.bodyLarge)
                              ?.copyWith(
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: onTap == null
                                    ? theme.disabledColor
                                    : selected
                                    ? context.appAccentText
                                    : context.appInk,
                              ),
                    ),
                  ),
                  if (selected)
                    const Icon(Icons.check, size: 18)
                  else if (centered)
                    const SizedBox(width: 18),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
