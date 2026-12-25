import 'call_settings.dart';

/// Calibration for the cloud listener, not a transcript or on-device score.
abstract final class PronunciationScorer {
  /// Reject invalid scores rather than clamping a model error into a verdict.
  static int? parseScore(Object? raw) =>
      raw is int && raw >= 0 && raw <= 100 ? raw : null;

  /// The same audible performance has higher expectations at higher levels.
  /// These bands guide the listener; there is no automatic bonus or score floor.
  static String rubric(CallLevel level) => switch (level) {
    CallLevel.beginner =>
      'BEGINNER calibration: reward getting the message across. '
          '90-100: readily understood, even with noticeable sound or stress slips. '
          '75-89: meaning clear with a little listener effort. '
          '50-74: several words need effort but the message is recoverable. '
          '0-49: much of the message cannot be understood. '
          'Be lenient about fine sound distinctions and word stress; choose one '
          'high-impact practice point before minor refinements.',
    // Free talk checks nothing it hears; a recording made at a tutor level
    // and checked after a switch to it is judged as the default level is.
    CallLevel.intermediate || CallLevel.free =>
      'INTERMEDIATE calibration: reward clear everyday communication. '
          '90-100: readily understood with mostly clear sounds and word stress. '
          '75-89: clearly understood with a few noticeable sound or stress slips. '
          '50-74: repeated sound or stress problems require listener effort. '
          '0-49: much of the message cannot be understood. '
          'Prioritize recurring sound contrasts and stress that affect clarity.',
    CallLevel.advanced =>
      'ADVANCED calibration: expect consistent clarity and precise sound '
          'contrasts, word stress and meaning-bearing tones. '
          '90-100: readily understood with consistent precision. '
          '75-89: readily understood but with noticeable precision lapses. '
          '50-74: recurring lapses make some words hard to understand. '
          '0-49: much of the message cannot be understood. '
          'Be more exacting about precision, but never require a native accent.',
  };
}
