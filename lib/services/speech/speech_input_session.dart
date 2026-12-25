import 'dart:async';

import '../../domain/speech/speech.dart';

/// Controls one recognition run. Stop commits its final transcript; cancel
/// discards it. The speech facade makes every control inert after supersession.
class SpeechInputSession extends Stream<SttEvent> {
  SpeechInputSession({
    required this.events,
    required this.stop,
    required this.cancel,
    required this.pause,
    required this.resume,
    this.onSetLanguage,
  });

  final Stream<SttEvent> events;
  final Future<void> Function() stop;
  final Future<void> Function() cancel;
  final Future<void> Function() pause;
  final Future<void> Function() resume;
  final Future<void> Function(String? localeId)? onSetLanguage;

  /// Changes only this session's recognition language, never a replacement's.
  Future<void> setLanguage(String? localeId) {
    final change = onSetLanguage;
    if (change == null) {
      throw UnsupportedError('This speech session cannot change language');
    }
    return change(localeId);
  }

  @override
  StreamSubscription<SttEvent> listen(
    void Function(SttEvent)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => events.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
}
