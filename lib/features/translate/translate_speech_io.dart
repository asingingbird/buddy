import 'dart:async';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../../domain/speech/speech.dart';
import '../../services/notification/notification_service.dart';
import '../../services/notification/report.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../../services/speech/speech_input_session.dart';
import '../../services/speech/speech_service_provider.dart';
import '../../services/speech/tts_script.dart'
    show readAloudLanguageName, scriptLanguageName;

/// The Translate speech seam (re-exported by `translate_speech.dart`), the
/// screen's only route to `speech_service_provider.dart`.

/// Speaks [text] aloud using the active TTS service. [localeId] is the text's
/// language when the caller knows it (a translation's target); null detects it
/// from the text (OCR's extracted text).
Future<StreamSubscription<TtsEvent>?> speakTranslateText(
  WidgetRef ref,
  String text, {
  required String? localeId,
  required bool Function() isCurrent,
  required VoidCallback onUnavailable,
  required VoidCallback onDone,
  required void Function(Object error) onError,
}) async {
  try {
    final svc = ref.read(speechServiceProvider);
    final language = localeId ?? svc.detectReadAloudLanguage(text);
    final avail = await svc.ttsAvailability(language: language);
    if (!isCurrent()) return null;
    if (!avail.isAvailable) {
      final l10n = ref.read(appLocalizationsProvider);
      if (avail.remedy == SpeechRemedy.useCloudVoice) {
        final name = readAloudLanguageName(l10n, language);
        ref
            .read(notificationServiceProvider.notifier)
            .readAloudNeedsCloudVoice(
              l10n.voiceReadAloudEnglishOnly(name),
              summary: l10n.voiceReadAloudEnglishOnlyShort(name),
            );
      } else {
        Report.info(
          'translate',
          speechRemedyMessage(
            l10n,
            capability: SpeechCapability.readAloud,
            remedy: avail.remedy,
          ),
          widgetRef: ref,
          warning: true,
        );
      }
      onUnavailable();
      return null;
    }
    // Cancelling this subscription stops its utterance, never a newer card.
    return svc
        .speak(text, localeId: language)
        .listen(
          (event) {
            if (!isCurrent()) return;
            switch (event) {
              case TtsError(:final message, :final cause):
                onError(cause ?? StateError(message));
              case TtsCompleted(:final skipped) when skipped > 0:
                ref
                    .read(notificationServiceProvider.notifier)
                    .readAloudSkipped(
                      ref.read(appLocalizationsProvider).voiceReadAloudSkipped,
                    );
              case TtsUnsupportedScript(:final script):
                final l10n = ref.read(appLocalizationsProvider);
                final name =
                    scriptLanguageName(l10n, script) ??
                    l10n.voiceScriptThisLanguage;
                ref
                    .read(notificationServiceProvider.notifier)
                    .readAloudNeedsCloudVoice(
                      l10n.voiceReadAloudEnglishOnly(name),
                      summary: l10n.voiceReadAloudEnglishOnlyShort(name),
                    );
                onUnavailable();
              default:
                break;
            }
          },
          onError: (Object error) {
            if (isCurrent()) onError(error);
          },
          onDone: () {
            if (isCurrent()) onDone();
          },
        );
  } catch (error) {
    if (isCurrent()) onError(error);
    return null;
  }
}

/// Prepares an owned dictation handle without opening capture after a Stop.
Future<SpeechInputSession?> prepareTranslateDictation(
  Ref ref, {
  required String localeId,
  required bool Function() isCurrent,
}) async {
  final svc = ref.read(speechServiceProvider);
  var avail = await svc.sttAvailability(language: localeId);
  if (!isCurrent()) return null;
  if (avail.remedy == SpeechRemedy.grantPermission) {
    await svc.requestMicPermission();
    if (!isCurrent()) return null;
    avail = await svc.sttAvailability(language: localeId);
    if (!isCurrent()) return null;
  }
  if (!avail.isAvailable) {
    final notifications = ref.read(notificationServiceProvider.notifier);
    final l10n = ref.read(appLocalizationsProvider);
    if (avail.remedy == SpeechRemedy.downloadModel) {
      notifications.missingSpeechInput(l10n.voiceNoInputModelRemedy);
      return null;
    }
    final notice = speechRemedyNotice(
      l10n,
      capability: SpeechCapability.voiceInput,
      remedy: avail.remedy,
    );
    AppLog.warn('translate', notice.message);
    notifications.push(
      notice.message,
      summary: notice.summary,
      level: NotificationLevel.warning,
    );
    return null;
  }
  return svc.listenSession(localeId: localeId);
}
