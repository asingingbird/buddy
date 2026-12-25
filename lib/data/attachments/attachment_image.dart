import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'attachment_store.dart';

/// A stored picture as an image. The image cache keys it by the store, the
/// attachment and the decode size, never by the picture's bytes: they are
/// read only to decode it and dropped after, so a cache entry holds the
/// decoded picture alone, and a screen shown again finds it there without
/// reading the file again (CHAT-52, as Draw's thumbnails do since DRAW-36).
/// A picture is never decoded larger than it is.
@immutable
class AttachmentImage extends ImageProvider<AttachmentImage> {
  /// Decoded with its shorter side at most [pixels]: what a box the picture
  /// covers, cropped, needs.
  const AttachmentImage.cover(this.store, this.fileId, int pixels)
    : width = pixels,
      height = null;

  /// Decoded to fit within [width] × [height], keeping its shape, as
  /// [ResizeImagePolicy.fit] does.
  const AttachmentImage.fit(
    this.store,
    this.fileId, {
    required this.width,
    required int this.height,
  });

  final AttachmentStore store;
  final String fileId;

  /// The decode's bound: the shorter side's for [AttachmentImage.cover],
  /// the width's for [AttachmentImage.fit].
  final int width;

  /// The height's bound for [AttachmentImage.fit]; null for
  /// [AttachmentImage.cover].
  final int? height;

  @override
  Future<AttachmentImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    AttachmentImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(decode),
    scale: 1,
    debugLabel: 'AttachmentImage($fileId)',
  );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await store.bytesOf(fileId);
    if (bytes == null) throw StateError('Missing attachment $fileId');
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    return decode(buffer, getTargetSize: targetSize);
  }

  /// The size a picture of [pictureWidth] × [pictureHeight] decodes at.
  @visibleForTesting
  ui.TargetImageSize targetSize(int pictureWidth, int pictureHeight) {
    final boundHeight = height;
    if (boundHeight == null) {
      return pictureWidth > pictureHeight
          ? ui.TargetImageSize(
              height: width < pictureHeight ? width : pictureHeight,
            )
          : ui.TargetImageSize(
              width: width < pictureWidth ? width : pictureWidth,
            );
    }
    final aspect = pictureWidth / pictureHeight;
    var targetWidth = pictureWidth;
    var targetHeight = pictureHeight;
    if (targetWidth > width) {
      targetWidth = width;
      targetHeight = targetWidth ~/ aspect;
    }
    if (targetHeight > boundHeight) {
      targetHeight = boundHeight;
      targetWidth = (targetHeight * aspect).floor();
    }
    return ui.TargetImageSize(
      width: targetWidth < 1 ? 1 : targetWidth,
      height: targetHeight < 1 ? 1 : targetHeight,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is AttachmentImage &&
      identical(store, other.store) &&
      fileId == other.fileId &&
      width == other.width &&
      height == other.height;

  @override
  int get hashCode =>
      Object.hash(identityHashCode(store), fileId, width, height);

  @override
  String toString() =>
      'AttachmentImage($fileId, ${height == null ? 'cover $width' : 'fit $width×$height'})';
}
