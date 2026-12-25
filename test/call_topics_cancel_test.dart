import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'r2_d_call_support.dart';

/// A provider whose topic suggestions fail with [error] (thrown or sent as a
/// stream error).
class _TopicsFail extends TestLlm {
  _TopicsFail(this.error, {required this.thrown});
  final Object error;
  final bool thrown;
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
      if (thrown) throw error;
      yield StreamError(error as LlmError);
      return;
    }
    yield* super.chat(request, cancel: cancel);
  }
}

Future<List<String>> _topicsNotices(
  AppLocalizations l10n,
  Object error, {
  required bool thrown,
}) async {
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
      llmServiceProvider.overrideWithValue(_TopicsFail(error, thrown: thrown)),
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

/// CALL-50 line 3: a topics request that fails with a cancel Call didn't
/// make itself (the provider's, or Dio's) raises no notice, rather than a
/// saved error with no words.
void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;

    test('a provider-side cancelled error raises no notice ($lang)', () async {
      final notices = await _topicsNotices(
        l10n,
        const LlmError(LlmErrorKind.cancelled, 'cancelled'),
        thrown: false,
      );
      expect(notices, isEmpty);
    });

    test('a Dio cancel raises no notice ($lang)', () async {
      final notices = await _topicsNotices(
        l10n,
        DioException(
          requestOptions: RequestOptions(path: '/x'),
          type: DioExceptionType.cancel,
        ),
        thrown: true,
      );
      expect(notices, isEmpty);
    });

    test('a network error still raises its notice ($lang)', () async {
      final notices = await _topicsNotices(
        l10n,
        const LlmError(LlmErrorKind.network, 'down'),
        thrown: false,
      );
      expect(notices, [l10n.errorNetwork]);
    });
  }
}
