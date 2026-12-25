import 'dart:async';

import 'package:dio/dio.dart';

import 'cloud_speech_adapter.dart';

/// Bridges the speech-domain [CancelSignal] to dio's [CancelToken], so a
/// backend `stop()`/`cancel()` aborts the actual HTTP upload or download
/// in flight — not just the code AROUND it. Without this the request runs to
/// completion after the user hangs up: bytes uploaded, synthesis billed, and
/// the result discarded on arrival.
///
/// The speech domain stays dio-free ([CancelSignal] lives there); this file
/// is the one sanctioned seam between them, used by every cloud adapter.
CancelToken dioCancelToken(CancelSignal? signal) {
  final token = CancelToken();
  if (signal == null) return token;
  if (signal.isCancelled) {
    // dio treats an already-cancelled token as an immediate reject, before
    // anything is dispatched — a cancelled call never reaches the wire.
    token.cancel();
    return token;
  }
  unawaited(
    signal.whenCancelled.then((_) {
      if (!token.isCancelled) token.cancel();
    }),
  );
  return token;
}
