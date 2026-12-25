import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Speech implements SpeechService {
  final events = StreamController<SttEvent>();
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('cloud');
  @override
  Future<bool> requestMicPermission() async => true;
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: events.stream,
        stop: () async {},
        cancel: () async {},
        pause: () async {},
        resume: () async {},
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'SPEECH-38.12: Translate keeps refusal final and reports following error',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final speech = _Speech();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(speech),
          translateModelRefProvider.overrideWith(_Model.new),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.checking()),
          ),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await speech.events.close();
        await db.close();
      });
      final controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      controller.setSource(TranslateLang.en);
      await controller.startDictation('initial');
      speech.events.add(
        const SttFinal('Words already heard.', terminalErrorFollows: true),
      );
      await pumpEventQueue();
      expect(
        container.read(translateControllerProvider).entries.first.source,
        'Words already heard.',
      );
      speech.events.add(
        SttError('refused', permanent: true, cause: StateError('refused')),
      );
      await pumpEventQueue();
      expect(container.read(translateControllerProvider).listening, isFalse);
      expect(container.read(notificationServiceProvider), isNotEmpty);
      expect(
        container.read(translateControllerProvider).entries.first.source,
        'Words already heard.',
      );
    },
  );
}
