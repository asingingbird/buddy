import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/buddy_temp_dir.dart';

/// A PDF printed from a web page: its bytes, and how many pages it has.
typedef PrintedPdf = ({Uint8List bytes, int pages});

/// Prints a web page to an A4 PDF with the system's own web engine — WebKit
/// on iOS and macOS, the system WebView on Android — so the PDF is laid out
/// exactly as the page is, with text that can be selected and searched.
///
/// The work is done by the app's runner on each of those platforms (see
/// `HtmlPdf.swift` and `HtmlPdfWriter.kt`). Windows and Linux have no web
/// engine Buddy can print with, so they have no printer at all: see
/// [htmlPdfProvider].
///
/// The page and the PDF pass between Dart and the runner as files in
/// Buddy's temporary folder, never as channel bytes (PLAT-38): a share with
/// many pictures is a page of a hundred MB or more, which Android's channel
/// codec copied whole into the Java heap (192 MiB on many phones), and its
/// OutOfMemoryError ended Buddy; a large PDF reply did the same.
class HtmlPdf {
  const HtmlPdf({this.folder = buddyTempDir});

  /// Where each print's page and PDF are written, in a folder of their own
  /// that is removed once the PDF is read.
  final Future<Directory> Function() folder;

  static const _channel = MethodChannel('html_pdf');

  Future<PrintedPdf> printToPdf(String html) async {
    final dir = await (await folder()).createTemp('share-pdf-');
    try {
      final page = File('${dir.path}/page.html');
      await page.writeAsString(html, flush: true);
      final pdf = File('${dir.path}/page.pdf');
      final result = await _channel.invokeMapMethod<String, Object?>('print', {
        'page': page.path,
        'pdf': pdf.path,
      });
      final pages = result?['pages'];
      if (pages is! int || pages < 1 || !await pdf.exists()) {
        throw StateError('The web engine returned no PDF.');
      }
      return (bytes: await pdf.readAsBytes(), pages: pages);
    } finally {
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // Left to the temporary folder's own clean-up.
      }
    }
  }
}

/// The PDF printer, or null where there is none to print with.
final htmlPdfProvider = Provider<HtmlPdf?>(
  (ref) =>
      !kIsWeb &&
          switch (defaultTargetPlatform) {
            TargetPlatform.android ||
            TargetPlatform.iOS ||
            TargetPlatform.macOS => true,
            _ => false,
          }
      ? const HtmlPdf()
      : null,
);
