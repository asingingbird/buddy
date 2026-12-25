@Tags(['live'])
library;

import 'dart:io';

import 'package:buddy/services/models/mirror/mirror_probe.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/mirror_selector.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reaches the REAL mirrors, so it stays out of the default suite and runs
/// only when asked for:
///
///     BUDDY_LIVE_TESTS=1 flutter test test/mirror_live_test.dart
///
/// It answers the question unit tests cannot: does every model in the speech
/// and OCR catalogs actually resolve to a host that serves its bytes right
/// now?
void main() {
  final skip = Platform.environment['BUDDY_LIVE_TESTS'] == '1'
      ? null
      : 'reaches the real mirrors; set BUDDY_LIVE_TESTS=1 to run';

  final resolver = MirrorResolver(selector: MirrorSelector(probe: probeMirror));

  test(
    'every speech model resolves to a host that serves it',
    () async {
      for (final model in SpeechModelCatalog.all) {
        final resolved = model.isMultiFile
            ? await resolver.resolveFile(
                catalogId: model.id,
                relPath: model.files!.first.relPath,
              )
            : await resolver.resolveSingle(catalogId: model.id);

        expect(
          resolved.sha256,
          hasLength(64),
          reason: '${model.id} has no digest to check against',
        );
        final status = await _rangeStatus(resolved.primary);
        expect(
          status,
          anyOf(200, 206),
          reason: '${model.id} -> ${resolved.primary}',
        );
        printOnFailure('${model.id}: ${_hostOf(resolved.primary)} $status');
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
    skip: skip,
  );

  test(
    'every fallback host also serves the file',
    () async {
      // Failover is only real if the second and third choices work too.
      final model = SpeechModelCatalog.all.firstWhere((m) => !m.isMultiFile);
      final resolved = await resolver.resolveSingle(catalogId: model.id);

      expect(resolved.urls.length, greaterThanOrEqualTo(2));
      for (final url in resolved.urls) {
        final status = await _rangeStatus(url);
        expect(status, anyOf(200, 206), reason: url);
      }
    },
    timeout: const Timeout(Duration(minutes: 3)),
    skip: skip,
  );

  test(
    'every file of every OCR model resolves to hosts that all serve it',
    () async {
      // Every on-device OCR and picture-translation user needs these, file
      // by file, as the OCR model manager asks for them.
      for (final model in OcrModelCatalog.all) {
        for (final file in model.files) {
          final resolved = await resolver.resolveFile(
            catalogId: model.id,
            relPath: file.name,
          );
          final name = '${model.id}/${file.name}';
          expect(
            resolved.sha256,
            hasLength(64),
            reason: '$name has no digest to check against',
          );
          expect(resolved.expectedBytes, file.sizeBytes, reason: name);
          expect(resolved.urls.length, greaterThanOrEqualTo(2), reason: name);
          for (final url in resolved.urls) {
            final status = await _rangeStatus(url);
            expect(status, anyOf(200, 206), reason: '$name -> $url');
            printOnFailure('$name: ${_hostOf(url)} $status');
          }
        }
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
    skip: skip,
  );
}

String _hostOf(String url) {
  if (url.contains('modelscope.cn')) return 'cn';
  if (url.contains('modelscope.ai')) return 'ai';
  return 'upstream';
}

Future<int> _rangeStatus(String url) async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(Uri.parse(url));
    request.followRedirects = true;
    request.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1023');
    final response = await request.close();
    await response.drain<void>();
    return response.statusCode;
  } finally {
    client.close(force: true);
  }
}
