import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'call_turn_audio.dart';

/// Indirection over the turn-audio file store, so the controller's
/// off-hot-path save can be gated and observed in tests without a filesystem.
class TurnAudioSeam {
  const TurnAudioSeam();

  Future<String?> save(String turnId, List<int> pcm) =>
      saveTurnAudioWav(turnId, pcm);

  Future<Uint8List?> read(String audioRef) => readTurnAudioBytes(audioRef);

  Future<void> delete(String audioRef) => deleteTurnAudio(audioRef);
}

final turnAudioSeamProvider = Provider<TurnAudioSeam>(
  (_) => const TurnAudioSeam(),
);

/// Whether the saved recording [audioRef] can be read, so a failed
/// pronunciation check can be retried from it. Checked once per recording
/// and remembered, not read again each time its chip appears (owner,
/// 2026-11-18, REG-303.12 A).
final turnAudioReadableProvider = FutureProvider.family<bool, String>((
  ref,
  audioRef,
) async {
  try {
    return await ref.watch(turnAudioSeamProvider).read(audioRef) != null;
  } catch (_) {
    // An unreadable saved recording cannot be retried.
    return false;
  }
});
