import 'dart:io';

import 'package:crypto/crypto.dart';

/// SHA-256 of [file], streamed so multi-GB artifacts never land in memory.
Future<String> sha256OfFile(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}
