import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';

/// A loaded image that opens its viewer: a button named [label] (by default
/// "Open image viewer") for screen readers, and a keyboard stop that Enter or
/// Space opens. While it has focus in keyboard highlight mode a 2 px
/// `primary` outline is painted over the image, the rule `PanelDropdown`
/// uses: ink would sit under an opaque image and never show, and after a
/// touch the outline would read as a selection. No hover tint, so a photo
/// stays clear.
///
/// Given the [picture] its child draws (with `BoxFit.contain`, centred), the
/// button clips the child to the rect the picture is drawn in, at
/// [borderRadius], and draws the outline there: where the picture doesn't
/// fill the box, the picture itself is rounded, not the box around it
/// (owner, 2026-11-15, R8: Translate's panes and OCR's image). A
/// [foreground] is drawn over the whole box and the outline, unclipped.
class ImageViewerButton extends StatefulWidget {
  const ImageViewerButton({
    super.key,
    required this.onOpen,
    required this.child,
    this.label,
    this.borderRadius = BorderRadius.zero,
    this.picture,
    this.foreground,
  });

  final VoidCallback onOpen;
  final Widget child;
  final String? label;

  /// The image's corners, so the outline follows them.
  final BorderRadius borderRadius;

  /// The picture [child] draws contained in its box; null: the outline
  /// follows the box, and the child is not clipped.
  final ImageProvider? picture;

  /// Drawn centred over the box, outside the picture's clip and over the
  /// focus outline, and opening the viewer too: Translate's working spinner,
  /// whole and clean on a picture smaller than it (REG-267 line 5).
  final Widget? foreground;

  @override
  State<ImageViewerButton> createState() => _ImageViewerButtonState();
}

class _ImageViewerButtonState extends State<ImageViewerButton> {
  bool _highlight = false;

  ImageStream? _stream;
  late final _listener = ImageStreamListener(
    _pictureLoaded,
    onError: (_, _) {},
  );

  /// The [ImageViewerButton.picture]'s size once known.
  Size? _pictureSize;

  late final _actions = <Type, Action<Intent>>{
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (_) {
        widget.onOpen();
        return null;
      },
    ),
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolve();
  }

  @override
  void didUpdateWidget(ImageViewerButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.picture != widget.picture) _resolve();
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  void _resolve() {
    final picture = widget.picture;
    if (picture == null) {
      _stream?.removeListener(_listener);
      _stream = null;
      _pictureSize = null;
      return;
    }
    final stream = picture.resolve(createLocalImageConfiguration(context));
    if (stream.key == _stream?.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  void _pictureLoaded(ImageInfo info, bool _) {
    final size = Size(
      info.image.width.toDouble(),
      info.image.height.toDouble(),
    );
    info.dispose();
    if (mounted && size != _pictureSize) setState(() => _pictureSize = size);
  }

  @override
  Widget build(BuildContext context) {
    final outline = _highlight ? Theme.of(context).colorScheme.primary : null;
    final foreground = widget.foreground;
    final Widget framed;
    if (widget.picture == null) {
      framed = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: widget.borderRadius,
          border: outline == null ? null : Border.all(color: outline, width: 2),
        ),
        child: widget.child,
      );
    } else {
      final clip = PictureClipper(_pictureSize, widget.borderRadius);
      framed = CustomPaint(
        foregroundPainter: PictureOutline(clip, outline),
        child: ClipRRect(clipper: clip, child: widget.child),
      );
    }
    return Semantics(
      button: true,
      label: widget.label ?? AppLocalizations.of(context).openImageViewer,
      child: FocusableActionDetector(
        actions: _actions,
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (show) => setState(() => _highlight = show),
        child: GestureDetector(
          // The whole box opens the viewer, as before the picture was
          // rounded: the clip hit-tests only inside the picture, and the
          // band around it shows the click cursor too (ChkUi70).
          behavior: widget.picture == null ? null : HitTestBehavior.opaque,
          onTap: widget.onOpen,
          // The foreground over the outline too, so a disc smaller than a
          // low or narrow picture's ends stays clean (REG-267 line 5).
          child: foreground == null
              ? framed
              : Stack(
                  fit: StackFit.passthrough,
                  clipBehavior: Clip.none,
                  children: [
                    framed,
                    Positioned.fill(child: Center(child: foreground)),
                  ],
                ),
        ),
      ),
    );
  }
}

/// The rect a picture of [pictureSize] is drawn in when contained in a box
/// and centred, with [borderRadius] corners; with no size yet, the box.
class PictureClipper extends CustomClipper<RRect> {
  const PictureClipper(this.pictureSize, this.borderRadius);

  final Size? pictureSize;
  final BorderRadius borderRadius;

  @override
  RRect getClip(Size size) {
    final box = Offset.zero & size;
    final picture = pictureSize;
    final rect = picture == null || picture.isEmpty
        ? box
        : Alignment.center.inscribe(
            applyBoxFit(BoxFit.contain, picture, size).destination,
            box,
          );
    return borderRadius.toRRect(rect);
  }

  @override
  bool shouldReclip(PictureClipper oldClipper) =>
      oldClipper.pictureSize != pictureSize ||
      oldClipper.borderRadius != borderRadius;
}

/// The focus outline over a [PictureClipper]'s picture, 2 px inside its
/// rounded rect, as a `Border.all` draws it; [color] null: none shown.
class PictureOutline extends CustomPainter {
  const PictureOutline(this.clip, this.color);

  final PictureClipper clip;
  final Color? color;

  @override
  void paint(Canvas canvas, Size size) {
    final color = this.color;
    if (color == null) return;
    canvas.drawRRect(
      clip.getClip(size).deflate(1),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(PictureOutline oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.clip.pictureSize != clip.pictureSize ||
      oldDelegate.clip.borderRadius != clip.borderRadius;
}
