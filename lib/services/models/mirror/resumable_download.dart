import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import 'mirror_resolver.dart';
import 'resume_rules.dart';

class _PartialMetadata {
  const _PartialMetadata({
    required this.url,
    required this.expectedBytes,
    required this.sha256,
    this.etag,
    this.lastModified,
  });

  final String url;
  final int expectedBytes;
  final String sha256;
  final String? etag;
  final String? lastModified;

  static Future<_PartialMetadata?> read(File file) async {
    if (!await file.exists()) return null;
    try {
      final value = jsonDecode(await file.readAsString());
      if (value case {
        'url': final String url,
        'expectedBytes': final int expectedBytes,
        'sha256': final String sha256,
        'etag': final String? etag,
        'lastModified': final String? lastModified,
      }) {
        return _PartialMetadata(
          url: url,
          expectedBytes: expectedBytes,
          sha256: sha256,
          etag: etag,
          lastModified: lastModified,
        );
      }
      return null;
    } on FormatException {
      return null;
    }
  }

  Future<void> write(File file) => file.writeAsString(
    jsonEncode({
      'url': url,
      'expectedBytes': expectedBytes,
      'sha256': sha256,
      'etag': etag,
      'lastModified': lastModified,
    }),
    flush: true,
  );
}

Future<void> discardDownloadPartial(String destPath) async {
  for (final path in ['$destPath.part', '$destPath.part.json']) {
    final file = File(path);
    if (await file.exists()) await file.delete();
  }
}

/// Streams a manifest artifact into a retained partial, verifying before promotion.
///
/// [beforeTransfer] runs right before bytes are requested, and [token] is read
/// after it, so a caller that cancels there starts no transfer: a file already
/// whole on disk is only checked.
Future<void> resumableDownload({
  required Dio dio,
  required ResolvedDownload resolved,
  required String destPath,
  required CancelToken token,
  void Function(int received, int total)? onReceiveProgress,
  void Function()? onVerifying,
  void Function()? beforeTransfer,
  Future<String> Function(File file)? digest,
}) async {
  final destination = File(destPath);
  final part = File('$destPath.part');
  final sidecar = File('${part.path}.json');
  await destination.parent.create(recursive: true);
  if (token.cancelError case final DioException error) throw error;
  if (await destination.exists()) {
    onVerifying?.call();
    await verifyDownload(file: destination, resolved: resolved, digest: digest);
    await discardDownloadPartial(destPath);
    onReceiveProgress?.call(resolved.expectedBytes, resolved.expectedBytes);
    return;
  }
  var metadata = await _PartialMetadata.read(sidecar);
  if (metadata == null ||
      metadata.expectedBytes != resolved.expectedBytes ||
      metadata.sha256 != resolved.sha256) {
    await discardDownloadPartial(destPath);
    metadata = null;
  }
  for (var index = 0; index < resolved.urls.length; index++) {
    final url = resolved.urls[index];
    try {
      var offset = await part.exists() ? await part.length() : 0;
      if (offset > resolved.expectedBytes) {
        await discardDownloadPartial(destPath);
        offset = 0;
        metadata = null;
      }
      if (offset < resolved.expectedBytes) {
        beforeTransfer?.call();
        if (token.cancelError case final DioException error) throw error;
        var response = await dio.get<ResponseBody>(
          url,
          cancelToken: token,
          options: Options(
            responseType: ResponseType.stream,
            headers: {
              HttpHeaders.acceptEncodingHeader: 'identity',
              if (offset > 0) HttpHeaders.rangeHeader: 'bytes=$offset-',
              if (offset > 0 && metadata?.url == url)
                if (metadata?.etag ?? metadata?.lastModified
                    case final String validator)
                  HttpHeaders.ifRangeHeader: validator,
            },
            validateStatus: (status) =>
                status == 200 || status == 206 || status == 416,
          ),
        );
        final sameSource = metadata?.url == url;
        final changed =
            sameSource &&
            ((metadata?.etag != null &&
                    metadata?.etag !=
                        response.headers.value(HttpHeaders.etagHeader)) ||
                (metadata?.lastModified != null &&
                    metadata?.lastModified !=
                        response.headers.value(
                          HttpHeaders.lastModifiedHeader,
                        )));
        final outcome = classifyResume(
          status: response.statusCode ?? 0,
          contentRange: response.headers.value(HttpHeaders.contentRangeHeader),
          offset: offset,
          expectedTotal: resolved.expectedBytes,
        );
        final restart = switch (outcome) {
          ResumeOutcome.append => changed,
          ResumeOutcome.restart => offset > 0,
        };
        if (restart) {
          final fullBody =
              !changed &&
              response.statusCode == 200 &&
              response.headers.value(HttpHeaders.contentRangeHeader) == null;
          if (!fullBody) await response.data?.stream.listen(null).cancel();
          await discardDownloadPartial(destPath);
          offset = 0;
          if (!fullBody) {
            response = await dio.get<ResponseBody>(
              url,
              cancelToken: token,
              options: Options(
                responseType: ResponseType.stream,
                headers: {HttpHeaders.acceptEncodingHeader: 'identity'},
              ),
            );
          }
        }
        if (offset == 0 && response.statusCode != 200) {
          await response.data?.stream.listen(null).cancel();
          throw StateError('Unexpected full download response');
        }
        metadata = _PartialMetadata(
          url: url,
          expectedBytes: resolved.expectedBytes,
          sha256: resolved.sha256,
          etag: response.headers.value(HttpHeaders.etagHeader),
          lastModified: response.headers.value(HttpHeaders.lastModifiedHeader),
        );
        await metadata.write(sidecar);
        if (token.cancelError case final DioException error) throw error;
        final body = response.data;
        if (body == null) throw StateError('Missing download response');
        final handle = await part.open(mode: FileMode.writeOnlyAppend);
        final chunks = StreamIterator(body.stream);
        unawaited(token.whenCancel.then((_) => chunks.cancel()));
        var oversized = false;
        try {
          onReceiveProgress?.call(offset, resolved.expectedBytes);
          while (await chunks.moveNext()) {
            if (token.cancelError case final DioException error) throw error;
            final chunk = chunks.current;
            // A body past the published size is the wrong file whatever
            // follows, and one that never ends would fill the disk before
            // the size check after it (SET-49 line 6): stop reading.
            if (chunk.length > resolved.expectedBytes - offset) {
              oversized = true;
              break;
            }
            await handle.writeFrom(chunk);
            offset += chunk.length;
            onReceiveProgress?.call(offset, resolved.expectedBytes);
          }
        } finally {
          await chunks.cancel();
          await handle.close();
        }
        if (oversized) {
          await discardDownloadPartial(destPath);
          throw DownloadSizeMismatch(
            '$url sent more than the ${resolved.expectedBytes} bytes '
            'expected',
          );
        }
      }
      if (token.cancelError case final DioException error) throw error;
      onVerifying?.call();
      try {
        await verifyDownload(file: part, resolved: resolved, digest: digest);
      } on StateError {
        await discardDownloadPartial(destPath);
        rethrow;
      } on ChecksumMismatch {
        await discardDownloadPartial(destPath);
        rethrow;
      } on DownloadSizeMismatch {
        await discardDownloadPartial(destPath);
        rethrow;
      }
      if (token.cancelError case final DioException error) throw error;
      await part.rename(destPath);
      await sidecar.delete();
      return;
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || index == resolved.urls.length - 1) {
        rethrow;
      }
      metadata = await _PartialMetadata.read(sidecar);
    } on HttpException {
      if (index == resolved.urls.length - 1) rethrow;
      metadata = await _PartialMetadata.read(sidecar);
    } on SocketException {
      if (index == resolved.urls.length - 1) rethrow;
      metadata = await _PartialMetadata.read(sidecar);
    }
  }
}
