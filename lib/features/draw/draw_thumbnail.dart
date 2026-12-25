import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../data/attachments/image_dimensions.dart';

/// A square cover thumbnail decodes to its physical size on the short side.
class DrawThumbnail extends StatelessWidget {
  const DrawThumbnail({super.key, required this.bytes, required this.size});

  final Uint8List bytes;
  final double size;

  @override
  Widget build(BuildContext context) {
    final dimensions = imageDimensions(bytes);
    final landscape =
        dimensions != null && dimensions.width > dimensions.height;
    final pixels = (size * MediaQuery.devicePixelRatioOf(context)).round();
    return Image.memory(
      bytes,
      width: size,
      height: size,
      fit: BoxFit.cover,
      cacheWidth: landscape ? null : pixels,
      cacheHeight: landscape ? pixels : null,
      gaplessPlayback: true,
    );
  }
}
