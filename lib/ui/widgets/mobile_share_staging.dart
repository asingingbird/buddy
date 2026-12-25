import 'dart:typed_data';

import 'mobile_share_staging_io.dart' as impl;

/// Writes [data] to `<tempDir>/[name]` for the mobile share-sheet path in
/// `saveDocument` and returns the resulting file path.
Future<String> stageForShare(String name, Uint8List data) =>
    impl.stageForShare(name, data);
