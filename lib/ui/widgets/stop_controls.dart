import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../app_icons.dart';
import '../tokens.dart';

/// The hover highlight of a Stop that replaces an icon button (a speaker,
/// microphone, recheck or import): the icon buttons' own highlight, so the
/// Stop matches its neighbours.
const double kGlyphStopDiameter = kIconButtonHighlight;

/// A stop that takes the place of the control that started the work: an
/// error-red ring around a small square stop glyph on a light red fill
/// ([StopGlyph]).
///
/// The Stop keeps the look of the button it replaces:
/// * A filled button (Send, Generate, Translate's arrow): the Stop is its
///   disc, [diameter], with an error-red hover tint — use the default
///   constructor.
/// * A bare icon button (a speaker, microphone, Recheck, Import): the ring
///   and fill are the icon's size, and the hover and press highlight is the
///   button's own circle and colour — use [CircleStopButton.forIcon]. A
///   message action chip's Stop is `MessageActionStop`, in the chip's own
///   rounded square.
///
/// The hit target stays at least 48 px square without growing the circle.
class CircleStopButton extends StatelessWidget {
  const CircleStopButton({
    super.key,
    required this.onStop,
    required this.diameter,
    this.progress,
    this.spinning = true,
    this.tooltip,
  }) : ringDiameter = null,
       disc = null,
       discSide = null;

  /// The Stop for an icon button: its ring and fill are [iconSize], the size
  /// of the icon it replaces, and [highlight] is that button's circular hover
  /// highlight, in the icon buttons' own colour. A button drawn on a disc
  /// (dictation's row: Pause, Language) gives its [disc] and [discSide].
  const CircleStopButton.forIcon({
    super.key,
    required this.onStop,
    required double iconSize,
    double highlight = kGlyphStopDiameter,
    this.progress,
    this.spinning = true,
    this.tooltip,
    this.disc,
    this.discSide,
  }) : diameter = highlight,
       ringDiameter = iconSize;

  final VoidCallback onStop;

  /// The hover and press highlight; also the ring, unless [ringDiameter].
  final double diameter;

  /// The visible ring and its fill when it replaces an icon: that icon's
  /// size. Null draws the ring at [diameter].
  final double? ringDiameter;

  /// Determinate progress for the ring; null spins or stays still, by
  /// [spinning].
  final double? progress;

  /// Whether a ring without [progress] spins. Ongoing capture (dictation) has
  /// nothing pending, so its ring is still.
  final bool spinning;
  final String? tooltip;

  /// The always-shown circle behind an icon's Stop, [highlight] across, and
  /// its outline: those of the buttons beside it. Null: none.
  final Color? disc;
  final BorderSide? discSide;

  /// The hover, focus and press tint of a disc Stop and a labelled Stop:
  /// error red, strong enough to read on the light red fill.
  static WidgetStateProperty<Color?> stopOverlay(ColorScheme scheme) =>
      WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.pressed)) {
          return scheme.error.withValues(alpha: 0.24);
        }
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.focused)) {
          return scheme.error.withValues(alpha: 0.16);
        }
        return null;
      });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final ringSize = ringDiameter;
    final style = IconButton.styleFrom(
      fixedSize: Size.square(diameter),
      minimumSize: Size.square(diameter),
      maximumSize: Size.square(diameter),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
      shape: const CircleBorder(),
      backgroundColor: disc,
      side: discSide,
    );
    // A padded IconButton: taps anywhere in the 48 px target reach it, while
    // its hover, focus and splash stay on the [diameter] circle. The Center
    // loosens a tight parent slot so the circle keeps its diameter.
    return Center(
      widthFactor: 1,
      heightFactor: 1,
      child: IconButton(
        tooltip: tooltip ?? AppLocalizations.of(context).actionStop,
        onPressed: onStop,
        // A disc Stop tints itself red; an icon's Stop highlights like the
        // icon button it replaces.
        style: ringSize == null
            ? style.copyWith(overlayColor: stopOverlay(scheme))
            : style,
        icon: SizedBox.square(
          dimension: diameter,
          child: Center(
            child: StopGlyph(
              size: ringSize ?? diameter,
              progress: progress,
              spinning: spinning,
            ),
          ),
        ),
      ),
    );
  }
}

/// The Stop's ring around a small square on a light red fill, [size] across:
/// spinning while work is pending, filling with [progress], or still.
class StopGlyph extends StatefulWidget {
  const StopGlyph({
    super.key,
    required this.size,
    this.progress,
    this.spinning = true,
  });

  final double size;
  final double? progress;
  final bool spinning;

  @override
  State<StopGlyph> createState() => _StopGlyphState();
}

class _StopGlyphState extends State<StopGlyph>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  );

  bool get _spins => widget.progress == null && widget.spinning;

  @override
  void initState() {
    super.initState();
    if (_spins) _spin.repeat();
  }

  @override
  void didUpdateWidget(covariant StopGlyph oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_spins && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!_spins && _spin.isAnimating) {
      _spin.stop();
    }
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return CustomPaint(
      size: Size.square(widget.size),
      painter: _StopPainter(
        color: scheme.error,
        fill: scheme.errorContainer.withValues(alpha: 0.6),
        devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
        progress: widget.progress,
        spin: _spins ? _spin : null,
        showTrack: widget.progress != null || widget.spinning,
      ),
    );
  }
}

/// The Stop's ring, fill and square, painted as one shape on the device's
/// pixel grid. Separate widgets left each edge antialiased on its own, on
/// half-pixel centres and at fractional sizes (a 4.5 px square, a fill under
/// the ring's outer edge), so the Stop read as soft and fringed next to crisp
/// icons. Here the centre lands on a pixel, the diameter, stroke and square
/// are whole even device pixels, and the fill stops under the ring.
class _StopPainter extends CustomPainter {
  _StopPainter({
    required this.color,
    required this.fill,
    required this.devicePixelRatio,
    required this.showTrack,
    this.progress,
    this.spin,
  }) : super(repaint: spin);

  final Color color;
  final Color fill;
  final double devicePixelRatio;
  final bool showTrack;
  final double? progress;
  final Animation<double>? spin;

  /// [value] device pixels as a whole even number, at least [min]. Rounded
  /// down, so the Stop is never bigger than the icon size it stands for.
  static double _even(double value, double min) =>
      math.max(min, (value / 2).floor() * 2.0);

  @override
  void paint(Canvas canvas, Size size) {
    final dpr = devicePixelRatio;
    final diameter = _even(size.shortestSide * dpr, 4);
    final radius = diameter / 2;
    final stroke = math
        .max(1.0, (size.shortestSide >= 32 ? 2.5 : 2.0) * dpr)
        .roundToDouble();
    final square = _even(size.shortestSide * 0.3 * dpr, 2);

    // The centre, snapped to a whole device pixel of this layer.
    final origin = canvas.getTransform();
    final centre = Offset(
      ((origin[12] + size.width / 2) * dpr).roundToDouble() / dpr - origin[12],
      ((origin[13] + size.height / 2) * dpr).roundToDouble() / dpr - origin[13],
    );
    canvas
      ..save()
      ..translate(centre.dx, centre.dy)
      ..scale(1 / dpr);

    final ringRadius = radius - stroke / 2;
    canvas.drawCircle(Offset.zero, ringRadius, Paint()..color = fill);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    final bounds = Rect.fromCircle(center: Offset.zero, radius: ringRadius);
    if (!showTrack) {
      canvas.drawCircle(Offset.zero, ringRadius, line..color = color);
    } else {
      canvas.drawCircle(
        Offset.zero,
        ringRadius,
        line..color = color.withValues(alpha: 0.15),
      );
      final arc = line
        ..color = color
        ..strokeCap = StrokeCap.round;
      final value = progress;
      if (value != null) {
        final sweep = value.clamp(0.0, 1.0) * 2 * math.pi;
        if (sweep > 0) {
          canvas.drawArc(bounds, -math.pi / 2, sweep, false, arc);
        }
      } else if (spin != null) {
        canvas.drawArc(
          bounds,
          spin!.value * 2 * math.pi - math.pi / 2,
          math.pi / 2,
          false,
          arc,
        );
      }
    }
    // Corners about a fifth of the side, at least a device pixel: the
    // message chips' 15 px Stop has a 4 px square, which a fixed 2 px radius
    // rounded into a dot.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(center: Offset.zero, width: square, height: square),
        Radius.circular(math.max(1.0, square * 0.22)),
      ),
      Paint()..color = color,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_StopPainter old) =>
      old.color != color ||
      old.fill != fill ||
      old.devicePixelRatio != devicePixelRatio ||
      old.showTrack != showTrack ||
      old.progress != progress ||
      old.spin != spin;
}

/// Keeps keyboard focus in the slot an action shares with the Stop that
/// takes its place: when the focused control leaves (replaced, or no longer
/// focusable), the control now in the slot takes focus. So Enter on Read
/// lands on its Stop, and the Stop gives focus back to Read when the work
/// ends, rather than Flutter falling back to the control focused before
/// (a reply's Retry). Moving focus elsewhere is left alone. Wrap only the
/// slot. When a row of actions shares one Stop, the Stop gives focus back to
/// the action that started the work, by its place in the row. When the slot
/// has no control while the work runs (Refresh disabled or hidden), focus
/// comes back to the control in that place once the slot has one again, as
/// long as it has not moved since and did not fall to a text field.
class StopFocusHandoff extends StatefulWidget {
  const StopFocusHandoff({super.key, required this.child});

  final Widget child;

  @override
  State<StopFocusHandoff> createState() => _StopFocusHandoffState();
}

class _StopFocusHandoffState extends State<StopFocusHandoff> {
  final _slot = FocusNode(debugLabel: 'StopFocusHandoff');

  /// The control in the slot that has the primary focus, and its place among
  /// the slot's focusable controls.
  FocusNode? _held;
  int _heldIndex = 0;

  /// The place of the action whose replacement now has the focus: where the
  /// focus goes when that replacement leaves in turn.
  int? _returnIndex;

  /// Set while the slot had no control to take the focus: the node focus fell
  /// back to, and the place it returns to when a control is back.
  bool _waiting = false;
  FocusNode? _fellBackTo;
  int _waitingIndex = 0;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_focusChanged);
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_focusChanged);
    _slot.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(StopFocusHandoff oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_waiting) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _refocus());
    }
  }

  void _refocus() {
    if (!mounted || !_waiting) return;
    if (FocusManager.instance.primaryFocus != _fellBackTo) {
      _waiting = false;
      return;
    }
    final controls = _slot.traversalDescendants.toList();
    if (controls.isEmpty) return;
    _waiting = false;
    controls[_waitingIndex < controls.length ? _waitingIndex : 0]
        .requestFocus();
  }

  void _focusChanged() {
    final focus = FocusManager.instance.primaryFocus;
    if (_waiting && focus != _fellBackTo) _waiting = false;
    final held = _held;
    if (focus != null && _slot.descendants.contains(focus)) {
      _held = focus;
      _heldIndex = math.max(
        0,
        _slot.traversalDescendants.toList().indexOf(focus),
      );
      return;
    }
    _held = null;
    final returnIndex = _returnIndex;
    _returnIndex = null;
    if (held == null ||
        (_slot.descendants.contains(held) && held.canRequestFocus)) {
      return;
    }
    final controls = _slot.traversalDescendants.toList();
    if (controls.isEmpty) {
      // A text field is a deliberate destination (including typing during
      // dictation), never one to take the focus back from later (REG-285);
      // any other control focus fell back to is (REG-303 line 9). When the
      // slot has a control now, it takes the focus at once (REG-294).
      final focusContext = focus?.context;
      if (focusContext?.widget is EditableText ||
          focusContext?.findAncestorWidgetOfExactType<EditableText>() != null) {
        return;
      }
      _waiting = true;
      _fellBackTo = focus;
      _waitingIndex = returnIndex ?? _heldIndex;
      return;
    }
    // Into the Stop: remember the action's place. Out of it: back there.
    if (returnIndex == null) _returnIndex = _heldIndex;
    controls[returnIndex != null && returnIndex < controls.length
            ? returnIndex
            : 0]
        .requestFocus();
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _slot,
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    child: widget.child,
  );
}

/// How a labelled action looks while it is the Stop for its own work: the
/// action's own button type and shape, outlined in error red on the surface,
/// with the stop icon and the localized Stop label. Merge [style] into the
/// action's own style so the size and shape match.
abstract final class LabeledStop {
  static ButtonStyle style(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ButtonStyle(
      backgroundColor: WidgetStatePropertyAll(scheme.surface),
      foregroundColor: WidgetStatePropertyAll(scheme.error),
      iconColor: WidgetStatePropertyAll(scheme.error),
      side: WidgetStatePropertyAll(BorderSide(color: scheme.error)),
      overlayColor: CircleStopButton.stopOverlay(scheme),
    );
  }

  static Widget icon(BuildContext context, {double size = 18}) =>
      Icon(AppIcons.stop, size: size);

  static String label(BuildContext context) =>
      AppLocalizations.of(context).actionStop;
}
