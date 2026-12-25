import 'package:buddy/core/ort_support.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

/// A voice capability that is unavailable must name the ACTUAL remedy — in the
/// user's language.
///
/// Two leaks live here. The call and voice-conversation controllers used to
/// hardcode "download one first" for every cause, which sent users hunting for a
/// missing model when the real problem was an unselected cloud voice or a
/// missing API key. And the message was assembled in Dart from an English
/// template plus an English capability word ('Voice input'), so a Chinese screen
/// showed an English sentence — invisible to any screen-level test, because the
/// copy came from a domain method rather than from a widget.
void main() {
  /// The catalog for [locale], so a message can be asserted without pumping a
  /// screen around it.
  Future<AppLocalizations> l10nFor(String locale) =>
      AppLocalizations.delegate.load(Locale(locale));

  late AppLocalizations en;
  late AppLocalizations zh;

  setUpAll(() async {
    en = await l10nFor('en');
    zh = await l10nFor('zh');
  });

  String message(
    AppLocalizations l10n,
    SpeechRemedy? remedy, {
    SpeechCapability capability = SpeechCapability.voiceInput,
  }) => speechRemedyMessage(l10n, capability: capability, remedy: remedy);

  group('speechRemedyMessage names the cause', () {
    test('a missing cloud key points at Providers, not a download', () {
      final msg = message(
        en,
        SpeechRemedy.addCloudKey,
        capability: SpeechCapability.readAloud,
      );
      expect(msg, contains('Read-aloud'));
      expect(msg, contains('API key'));
      expect(msg.toLowerCase(), isNot(contains('download')));
    });

    test(
      'a missing model mentions BOTH downloading and picking a cloud voice',
      () {
        final msg = message(
          en,
          SpeechRemedy.downloadModel,
          capability: SpeechCapability.readAloud,
        );
        expect(msg.toLowerCase(), contains('download'));
        expect(
          msg,
          contains('cloud voice'),
          reason: 'a cloud voice is the other way to satisfy this',
        );
      },
    );

    test("voice input's fixes name a speech-to-text model, read-aloud's a "
        'voice', () {
      // A cloud voice is a read-aloud setting: voice input is fixed with a
      // speech-to-text model. An old Mac names one too (XC-41.4).
      OrtSupport.debugOverrideMacOsVersion('14.6');
      addTearDown(() => OrtSupport.debugOverrideMacOsVersion(null));
      for (final remedy in [
        SpeechRemedy.addCloudKey,
        SpeechRemedy.downloadModel,
        SpeechRemedy.unsupported,
      ]) {
        final input = message(en, remedy);
        expect(input, startsWith('Voice input'), reason: '$remedy');
        // A missing key names the cloud model it belongs to.
        expect(
          input,
          contains(
            remedy == SpeechRemedy.addCloudKey
                ? 'cloud model'
                : 'speech-to-text model',
          ),
          reason: '$remedy',
        );
        expect(input, isNot(contains('voice —')), reason: '$remedy');
        expect(input, isNot(contains('cloud voice')), reason: '$remedy');
        expect(
          message(en, remedy, capability: SpeechCapability.readAloud),
          contains('cloud voice'),
          reason: "$remedy: read-aloud's sentence stays as approved",
        );
      }
      expect(
        message(en, SpeechRemedy.unsupported),
        allOf(
          contains('macOS ${OrtSupport.requiredMacOsVersion}'),
          contains('14.6'),
        ),
      );
    });

    test('no microphone says so, rather than blaming permission or models', () {
      final msg = message(en, SpeechRemedy.connectMicrophone);
      expect(msg, contains('Voice input'));
      expect(msg, contains('microphone'));
      expect(msg.toLowerCase(), isNot(contains('permission')));
      expect(msg.toLowerCase(), isNot(contains('download')));
    });
    test('every refused microphone uses one full bilingual recovery message', () {
      expect(
        message(en, SpeechRemedy.grantPermission),
        'Voice input needs microphone permission. Enable it in system settings.',
      );
      expect(
        message(zh, SpeechRemedy.grantPermission),
        '语音输入需要麦克风权限。请在系统设置中开启。',
      );
      expect(
        message(en, SpeechRemedy.grantPermission),
        en.voiceMicPermissionDenied,
      );
      expect(
        message(zh, SpeechRemedy.grantPermission),
        zh.voiceMicPermissionDenied,
      );
    });

    test('permission and unsupported each say what they mean', () {
      expect(message(en, SpeechRemedy.grantPermission), contains('permission'));
      // On macOS "unsupported" names the OS requirement (see the ORT gate
      // group below); elsewhere it stays generic. Assert the branch this host
      // actually takes, so the suite doesn't depend on the developer's Mac.
      final unsupported = message(en, SpeechRemedy.unsupported);
      expect(
        unsupported,
        OrtSupport.currentMacOsVersion == null
            ? contains('not supported')
            : contains('macOS'),
      );
    });

    test('the capability is named in every remedy, including the null one', () {
      for (final capability in SpeechCapability.values) {
        final subject = speechCapabilityLabel(en, capability);
        for (final remedy in [...SpeechRemedy.values, null]) {
          // Microphone permission is exclusively an input capability, including
          // when a caller supplies the wrong subject.
          if (remedy == SpeechRemedy.grantPermission) continue;
          expect(
            message(en, remedy, capability: capability),
            startsWith(subject),
            reason: 'the English sentence opens with its subject',
          );
        }
      }
    });
  });

  group('every remedy is translated', () {
    test(
      'no Chinese message carries the English capability word or template',
      () {
        // The leak: the sentence used to be a Dart string with an English
        // capability spliced in, so BOTH halves came out English in a zh UI.
        for (final capability in SpeechCapability.values) {
          final english = speechCapabilityLabel(en, capability);
          for (final remedy in [...SpeechRemedy.values, null]) {
            if (remedy == SpeechRemedy.grantPermission &&
                capability == SpeechCapability.readAloud) {
              continue;
            }
            final translated = message(zh, remedy, capability: capability);
            expect(
              translated,
              isNot(contains(english)),
              reason: 'the capability itself must be translated',
            );
            expect(
              translated,
              isNot(contains(message(en, remedy, capability: capability))),
            );
            expect(translated, contains(speechCapabilityLabel(zh, capability)));
            // A Chinese sentence about voice contains Han characters; a fallback
            // to the English template would not.
            expect(
              RegExp(r'[\u4e00-\u9fff]').hasMatch(translated),
              isTrue,
              reason: 'remedy=$remedy capability=$capability → "$translated"',
            );
          }
        }
      },
    );

    test('each remedy renders its OWN sentence, in both locales', () {
      // A resolver that collapsed several remedies onto one message would still
      // pass the tests above; distinctness is what proves the cause survives.
      // useCloudVoice has no sentence of its own: every read-aloud caller
      // answers it first with Kokoro's English-only warning (XC-41.11).
      for (final l10n in [en, zh]) {
        final rendered = [
          for (final remedy in [...SpeechRemedy.values, null])
            if (remedy != SpeechRemedy.useCloudVoice) message(l10n, remedy),
        ];
        expect(
          rendered.toSet().length,
          rendered.length,
          reason: 'two remedies share a message: $rendered',
        );
      }
    });
  });
}
