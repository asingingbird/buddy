import 'package:crypto/crypto.dart';

/// Where the model mirror's upload receipt last recorded [path]: the newest
/// targeted-upload addendum that names it, else the full upload's `files`.
/// A full `model_mirror.dart upload` rewrites the receipt with no addenda, so
/// this holds before and after one (PLAT-29 line 1).
Map<dynamic, dynamic>? newestReceiptRecord(
  Map<dynamic, dynamic> receipt,
  String path,
) {
  final addenda = [
    ...(receipt['targetedUploadAddenda'] as List<dynamic>? ?? const [])
        .cast<Map<dynamic, dynamic>>(),
  ]..sort((a, b) => (b['date'] as String).compareTo(a['date'] as String));
  for (final record in [
    for (final addendum in addenda) addendum['files'] as List<dynamic>,
    receipt['files'] as List<dynamic>,
  ]) {
    for (final file in record.cast<Map<dynamic, dynamic>>()) {
      if (file['path'] == path) return file;
    }
  }
  return null;
}

/// Null when the receipt's newest record of [path] is [bytes]; otherwise
/// what it records instead.
String? receiptRecordMismatch(
  Map<dynamic, dynamic> receipt,
  String path,
  List<int> bytes,
) {
  final record = newestReceiptRecord(receipt, path);
  final hash = sha256.convert(bytes).toString();
  if (record == null) return '$path has no record';
  if (record['bytes'] == bytes.length && record['sha256'] == hash) return null;
  return '$path: the receipt has ${record['bytes']} bytes, '
      '${record['sha256']}; the staged file is ${bytes.length} bytes, $hash';
}
