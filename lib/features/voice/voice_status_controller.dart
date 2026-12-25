import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../data/repos/repos_provider.dart';
import '../../domain/speech/speech.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../services/speech/tts_script.dart'
    show readAloudLanguageName, scriptLanguageName;
import '../../ui/widgets/error_presenter.dart';

/// What the voice subsystem is currently doing, for the app-bar status button.
enum VoiceActivity {
  /// Nothing playing.
  none,

  /// Reading an assistant message aloud (TTS).
  reading,

  /// Speaking in a live voice conversation (future; reserved).
  speaking,
}

/// Session-level voice playback state + control.
///
/// Playback state lives HERE, not in the per-message [ReadAloudButton], so that
/// scrolling the chat list (which recycles/disposes off-screen message widgets)
/// does NOT stop read-aloud. The button just triggers [read]/[stop] and reflects
/// [VoiceStatus.playingMessageId]; the app-bar status button reflects [activity]
/// and offers a global stop.
class VoiceStatus {
  const VoiceStatus({
    this.activity = VoiceActivity.none,
    this.autoRead = false,
    this.playingMessageId,
    this.wordStart,
    this.wordEnd,
  });

  final VoiceActivity activity;

  /// Whether "auto-read" is enabled: each new assistant response is read aloud
  /// automatically when it finishes streaming.
  final bool autoRead;

  /// Id of the message currently being read aloud, or null.
  final String? playingMessageId;

  /// Current spoken-word offsets [start,end) into the playing message text
  /// (only when the backend provides word boundaries), else null.
  final int? wordStart;
  final int? wordEnd;

  bool get isActive => activity != VoiceActivity.none;

  VoiceStatus copyWith({
    VoiceActivity? activity,
    bool? autoRead,
    String? playingMessageId,
    int? wordStart,
    int? wordEnd,
    bool clearMessage = false,
    bool clearWord = false,
  }) => VoiceStatus(
    activity: activity ?? this.activity,
    autoRead: autoRead ?? this.autoRead,
    playingMessageId: clearMessage
        ? null
        : (playingMessageId ?? this.playingMessageId),
    wordStart: clearWord ? null : (wordStart ?? this.wordStart),
    wordEnd: clearWord ? null : (wordEnd ?? this.wordEnd),
  );
}

class VoiceStatusController extends Notifier<VoiceStatus> {
  final _owner = OperationOwner<StreamSubscription<TtsEvent>>(
    cancel: (subscription) => unawaited(subscription.cancel()),
  );
  bool _disposed = false;
  static const _kAutoRead = 'voice.tts.autoRead';

  @override
  VoiceStatus build() {
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _owner.supersede();
    });
    unawaited(_loadAutoRead());
    return const VoiceStatus();
  }

  /// Loads the persisted auto-read preference. Nothing awaits it, and the
  /// provider scope can be replaced while it reads (Delete all data, a
  /// restore), closing the database: the repository is read once up front,
  /// the load stops once the controller is gone, and a failed read is
  /// logged (CHAT-53, as CHAT-30 did for Chat, Draw and Call).
  Future<void> _loadAutoRead() async {
    final settings = ref.read(settingsRepoProvider);
    final bool on;
    try {
      on = await settings.getBool(_kAutoRead) ?? false;
    } catch (error, stack) {
      AppLog.error('voice', 'auto-read load failed', error, stack);
      return;
    }
    if (!_disposed && on) state = state.copyWith(autoRead: true);
  }

  /// Toggles auto-read on/off (persisted). Turning it off does NOT stop a
  /// read that's already in progress.
  Future<void> toggleAutoRead() async {
    final next = !state.autoRead;
    state = state.copyWith(autoRead: next);
    await ref.read(settingsRepoProvider).setBool(_kAutoRead, next);
  }

  /// Called when an assistant message finishes streaming. Reads it aloud iff
  /// auto-read is enabled and nothing is currently playing.
  void maybeAutoRead(String messageId, String text) {
    if (!state.autoRead) return;
    if (state.activity != VoiceActivity.none) return; // already reading
    read(messageId, text);
  }

  /// Whether [messageId] is the one currently being read aloud.
  bool isReading(String messageId) =>
      state.activity == VoiceActivity.reading &&
      state.playingMessageId == messageId;

  /// Starts reading [text] (tagged [messageId]) aloud, replacing any current
  /// playback. Returns the availability remedy to surface if TTS isn't usable.
  Future<void> read(String messageId, String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final ticket = _owner.supersede();
    state = state.copyWith(
      activity: VoiceActivity.reading,
      playingMessageId: messageId,
      clearWord: true,
    );
    try {
      final svc = ref.read(speechServiceProvider);
      final language = svc.detectReadAloudLanguage(trimmed);
      final avail = await svc.ttsAvailability(language: language);
      if (_disposed || ticket.isStale) return;
      AppLog.log(
        'tts',
        'read availability language=$language '
            'available=${avail.isAvailable} backend=${avail.backendId} '
            'remedy=${avail.remedy?.name} textLen=${trimmed.length}',
      );
      if (!avail.isAvailable) {
        _notifyUnavailable(avail.remedy, language);
        _clear(ticket);
        return;
      }
      final subscription = svc
          .speak(trimmed, localeId: language, updateChatFallback: true)
          .listen(
            (event) {
              if (_disposed || ticket.isStale) return;
              switch (event) {
                case TtsWordBoundary(:final start, :final end):
                  state = state.copyWith(wordStart: start, wordEnd: end);
                case TtsUnsupportedScript(:final script):
                  _notifyUnsupportedScript(script);
                  _clear(ticket);
                case TtsCompleted(:final skipped):
                  if (skipped > 0) _notifySkipped();
                  _clear(ticket);
                case TtsCancelled():
                  _clear(ticket);
                case TtsError(:final message, :final cause):
                  _notifyTtsError(cause ?? StateError(message));
                  _clear(ticket);
                case TtsStarted():
                  break;
              }
            },
            onError: (Object error) {
              if (_disposed || ticket.isStale) return;
              _notifyTtsError(error);
              _clear(ticket);
            },
            onDone: () => _clear(ticket),
          );
      if (ticket.isStale || _disposed) {
        await subscription.cancel();
      } else {
        _owner.attach(ticket, subscription);
      }
    } catch (error) {
      if (_disposed || ticket.isStale) return;
      _notifyTtsError(error);
      _clear(ticket);
    }
  }

  /// Stops this controller's read, including pending availability checks.
  Future<void> stop() async {
    final subscription = _owner.handle;
    _owner.supersede();
    if (!_disposed) state = VoiceStatus(autoRead: state.autoRead);
    await subscription?.cancel();
  }

  /// Toggles read-aloud for [messageId]: stops if it's playing, else reads it.
  Future<void> toggle(String messageId, String text) async {
    if (isReading(messageId)) {
      await stop();
    } else {
      await read(messageId, text);
    }
  }

  void _clear(OperationTicket ticket) {
    if (_disposed || ticket.isStale) return;
    _owner.supersede();
    state = VoiceStatus(autoRead: state.autoRead);
  }

  void _notifySkipped() => ref
      .read(notificationServiceProvider.notifier)
      .readAloudSkipped(
        ref.read(appLocalizationsProvider).voiceReadAloudSkipped,
      );

  void _notifyUnavailable(SpeechRemedy? remedy, String language) {
    final l10n = ref.read(appLocalizationsProvider);
    final notifications = ref.read(notificationServiceProvider.notifier);
    if (remedy == SpeechRemedy.useCloudVoice) {
      final name = readAloudLanguageName(l10n, language);
      notifications.readAloudNeedsCloudVoice(
        l10n.voiceReadAloudEnglishOnly(name),
        summary: l10n.voiceReadAloudEnglishOnlyShort(name),
      );
      return;
    }
    final notice = speechRemedyNotice(
      l10n,
      capability: SpeechCapability.readAloud,
      remedy: remedy,
    );
    notifications.push(
      notice.message,
      summary: notice.summary,
      level: NotificationLevel.warning,
      dedupeKey: 'voice.tts.unavailable',
    );
  }

  void _notifyTtsError(Object error) {
    final notice = describeErrorNotice(
      ref.read(appLocalizationsProvider),
      error,
      context: ErrorContext.tool,
    );
    if (notice.message.isEmpty) return;
    Report.error(
      ref,
      'tts',
      notice.message,
      summary: notice.summary,
      error: error,
      dedupeKey: 'voice.tts.error',
    );
  }

  /// The on-device voice met a script it can't pronounce (Chinese inside an
  /// English reply, say). The read stops; the notice says why.
  ///
  /// The script becomes words HERE, through the catalog, so both the sentence
  /// and the language name inside it are in the user's language. A label chosen
  /// at the backend put an English word inside the translated sentence.
  void _notifyUnsupportedScript(SpeechScript script) {
    final l10n = ref.read(appLocalizationsProvider);
    final name = scriptLanguageName(l10n, script);
    // latin/neutral are always speakable, so they never reach here; if one
    // somehow does there is no language to name and nothing useful to say.
    if (name == null) return;
    ref
        .read(notificationServiceProvider.notifier)
        .readAloudNeedsCloudVoice(
          l10n.voiceReadAloudEnglishOnly(name),
          summary: l10n.voiceReadAloudEnglishOnlyShort(name),
        );
  }
}

final voiceStatusProvider =
    NotifierProvider<VoiceStatusController, VoiceStatus>(
      VoiceStatusController.new,
    );
