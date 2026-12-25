import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import '../../data/attachments/attachment_store.dart';

/// Loads encoded bytes only for decoding, rather than retaining them in a row.
/// The short-side bound preserves Draw's square cover crop for wide images.
class DrawAttachmentImage extends ImageProvider<DrawAttachmentImage> {
  const DrawAttachmentImage(this.store, this.fileId, this.pixels);

  final AttachmentStore store;
  final String fileId;
  final int pixels;

  @override
  Future<DrawAttachmentImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    DrawAttachmentImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(codec: _load(decode), scale: 1);

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await store.bytesOf(fileId);
    if (bytes == null) throw StateError('Missing Draw attachment');
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(
      buffer,
      getTargetSize: (width, height) => width > height
          ? ui.TargetImageSize(height: pixels < height ? pixels : height)
          : ui.TargetImageSize(width: pixels < width ? pixels : width),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is DrawAttachmentImage &&
      identical(store, other.store) &&
      fileId == other.fileId &&
      pixels == other.pixels;

  @override
  int get hashCode => Object.hash(store, fileId, pixels);
}
