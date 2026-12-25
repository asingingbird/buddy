import 'dart:typed_data';

/// A raw microphone PCM source injected into the shipped sherpa and cloud STT
/// backends. SpeechService starts capture before resolving/loading the engine
/// and queues PCM until the recognizer consumes it. No shipped recognizer owns
/// its microphone internally.
abstract class AudioSource {
  /// Streams 16-bit PCM chunks at [sampleRate] until [stop].
  Stream<Uint8List> start({int sampleRate = 16000});

  /// Stops capture and releases the mic.
  Future<void> stop();

  /// Pauses capture WITHOUT ending the session (PCM stream stalls but stays
  /// open). Used while the user changes the dictation language, so no audio is
  /// fed to the recognizer during the fumble (avoids hallucination).
  Future<void> pause();

  /// Resumes capture after [pause].
  Future<void> resume();

  /// Whether the OS microphone permission is currently granted.
  Future<bool> hasPermission();

  /// Requests the microphone permission (triggers the OS prompt). Returns true
  /// if granted.
  Future<bool> requestPermission();
}

/// The platform cannot open its microphone capture backend. Retrying the same
/// source immediately cannot recover (for example Linux without `parecord`).
class AudioSourceUnavailable implements Exception {
  const AudioSourceUnavailable(this.message, [this.cause]);

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}
