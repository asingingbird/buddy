import 'package:file_selector/file_selector.dart';

/// Shared [XTypeGroup]s for every `file_selector` call in the app.
///
/// Why this exists: each platform demands a DIFFERENT filter field, and getting
/// it wrong silently (or loudly) breaks the picker:
///  - **iOS** REQUIRES `uniformTypeIdentifiers`; `file_selector_ios` throws an
///    ArgumentError for a group that only has `extensions` — which is why photo
///    and document attachment used to fail on iOS while the camera worked (the
///    camera goes through image_picker, not file_selector).
///  - **macOS** accepts extensions / UTIs / mimeTypes.
///  - **Android** filters by `mimeTypes`.
///  - **Linux** needs extensions or mimeTypes; **Windows** needs extensions.
///
/// So every group below declares extensions + mimeTypes + UTIs together. Define
/// new pickers here rather than inline, so no call site can regress one platform.
class FileTypeGroups {
  const FileTypeGroups._();

  /// Labels belong to the active UI catalog, not the platform definitions.
  static XTypeGroup labeled(XTypeGroup group, String label) => XTypeGroup(
    label: label,
    extensions: group.extensions,
    mimeTypes: group.mimeTypes,
    uniformTypeIdentifiers: group.uniformTypeIdentifiers,
  );

  /// Drop sources do not apply the platform picker's extension filter.
  static bool acceptsName(XTypeGroup group, String name) {
    final lower = name.toLowerCase();
    return group.extensions?.any(
          (extension) => lower.endsWith('.$extension'),
        ) ??
        false;
  }

  /// Still images (chat/draw/translate/OCR attachment).
  static const images = XTypeGroup(
    extensions: <String>['png', 'jpg', 'jpeg', 'gif', 'webp'],
    mimeTypes: <String>['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
    uniformTypeIdentifiers: <String>[
      'public.png',
      'public.jpeg',
      'com.compuserve.gif',
      'org.webmproject.webp',
    ],
  );

  /// The pictures Chat's and the Workshop's **File** also lists on Android
  /// ([chatFileTypes]): [images] and HEIC, which the phone makes a JPEG.
  /// Android's photo picker removes a photo's location before Buddy gets it;
  /// the document picker keeps it, and it goes with a photo sent as it is,
  /// not with one remade past 2048 px or 3.75 MB (owner, 2026-11-27,
  /// ANDROID-LOC B, PHOTO-DETAILS-UNREAD B; that File lists pictures,
  /// ANDROID-FILE A, kept as built).
  static const androidFilePictures = XTypeGroup(
    extensions: <String>['png', 'jpg', 'jpeg', 'gif', 'webp', 'heic', 'heif'],
    mimeTypes: <String>[
      'image/png',
      'image/jpeg',
      'image/gif',
      'image/webp',
      'image/heic',
      'image/heif',
    ],
    uniformTypeIdentifiers: <String>[
      'public.png',
      'public.jpeg',
      'com.compuserve.gif',
      'org.webmproject.webp',
      'public.heic',
      'public.heif',
    ],
  );

  /// Documents + media a chat turn can carry (pdf/text/data/video).
  static const documents = XTypeGroup(
    extensions: <String>[
      'pdf',
      'txt',
      'md',
      'csv',
      'json',
      'mp4',
      'mov',
      'webm',
    ],
    mimeTypes: <String>[
      'application/pdf',
      'text/plain',
      'text/markdown',
      'text/csv',
      'application/json',
      'video/mp4',
      'video/quicktime',
      'video/webm',
    ],
    uniformTypeIdentifiers: <String>[
      'com.adobe.pdf',
      'public.plain-text',
      'net.daringfireball.markdown',
      'public.comma-separated-values-text',
      'public.json',
      'public.mpeg-4',
      'com.apple.quicktime-movie',
      'org.webmproject.webm',
    ],
  );

  /// Plain text, as the OCR tool saves what it read.
  static const plainText = XTypeGroup(
    extensions: <String>['txt'],
    mimeTypes: <String>['text/plain'],
    uniformTypeIdentifiers: <String>['public.plain-text'],
  );

  /// Markdown documents (scribe import/export).
  static const markdown = XTypeGroup(
    extensions: <String>['md'],
    mimeTypes: <String>['text/markdown'],
    uniformTypeIdentifiers: <String>['net.daringfireball.markdown'],
  );
}
