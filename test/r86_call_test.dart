import 'dart:typed_data';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';

const _tooLong = LlmError(
  LlmErrorKind.contextLengthExceeded,
  "This model's maximum context length is 8192 tokens.",
);
const _network = LlmError(LlmErrorKind.network, 'down');

/// A provider whose topic suggestions fail with [error].
class _TopicsFail extends TestLlm {
  _TopicsFail(this.error);
  final LlmError error;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    final prompt = request.messages
        .expand((message) => message.parts)
        .whereType<TextPart>()
        .map((part) => part.text)
        .join('\n');
    if (prompt.contains('TOPIC:')) {
      yield StreamError(error);
      return;
    }
    yield* super.chat(request, cancel: cancel);
  }
}

class _Pron extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

class _Idle extends CallController {
  @override
  CallState build() => const CallState();
}

class _Audio extends TurnAudioSeam {
  @override
  Future<Uint8List?> read(String audioRef) async => Uint8List(64);
}

/// The notices a call raises when its topic suggestions fail with [error].
Future<List<String>> _topicsNotices(
  AppLocalizations l10n,
  LlmError error,
) async {
  final db = AppDatabase(NativeDatabase.memory());
  final speech = TestSpeech(db);
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      appLocalizationsProvider.overrideWithValue(l10n),
      settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
      callRepoProvider.overrideWithValue(CallRepo(db)),
      audioSourceProvider.overrideWithValue(TestAudio()),
      speechServiceProvider.overrideWithValue(speech),
      llmServiceProvider.overrideWithValue(_TopicsFail(error)),
      callReplyModelRefProvider.overrideWith(ReplyRef.new),
      callGrammarModelRefProvider.overrideWith(GrammarRef.new),
    ],
  );
  final ctl = container.read(callProvider.notifier);
  await ctl.start();
  for (var i = 0; i < 20; i++) {
    await pumpEventQueue();
  }
  final notices = [
    for (final n in container.read(notificationServiceProvider)) n.message,
  ];
  await ctl.stop();
  await pumpEventQueue();
  container.dispose();
  await speech.events.close();
  await db.close();
  return notices;
}

/// The owner's CALL-50.2 A (2026-11-19): a call too long for the model says
/// so in Call's words in the two places XC-68.2 A's card left out. The topics
/// notice gives the session sentence, as Call's reply does; the failed
/// Pronunciation chip's tooltip gives the text sentence, as the Grammar
/// chip's does, both checking one turn. Both sentences existed already.
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;

    group('CALL-50.2 A ($lang)', () {
      test('the topics notice says to start a new session', () async {
        final notices = await _topicsNotices(l10n, _tooLong);
        expect(notices, contains(l10n.sessionErrorContextTooLong));
        expect(notices, isNot(contains(l10n.chatErrorContextTooLong)));
      });

      test('its other errors read as before', () async {
        expect(await _topicsNotices(l10n, _network), [l10n.errorNetwork]);
      });

      for (final (error, says) in [
        (_tooLong, l10n.toolErrorContextLength),
        (_network, l10n.errorNetwork),
      ]) {
        testWidgets('the failed Pronunciation chip\'s tooltip for '
            '${error.kind.name} says "$says"', (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          await tester.pumpWidget(
            ProviderScope(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                callProvider.overrideWith(_Idle.new),
                callPronModelRefProvider.overrideWith(_Pron.new),
                turnAudioSeamProvider.overrideWithValue(_Audio()),
              ],
              child: MaterialApp(
                locale: locale,
                theme: AppTheme.dark(),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(
                  body: SingleChildScrollView(
                    child: CallBubble(
                      turn: CallTurn(
                        id: 'u',
                        role: Role.user,
                        text: 'I visited the village last weekend.',
                        audioPath: 'saved.wav',
                        pronError: storeError(error),
                        pronAttempts: 1,
                        pronModelRef: 'test/pron',
                        reviewed: true,
                        grammarAttempts: 1,
                        grammarScore: 85,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pumpAndSettle();
          final tooltip = find
              .ancestor(
                of: find.text(l10n.callPronCheckFailed),
                matching: find.byType(Tooltip),
              )
              .first;
          expect(tester.widget<Tooltip>(tooltip).message, says);
        });
      }
    });
  }
}
