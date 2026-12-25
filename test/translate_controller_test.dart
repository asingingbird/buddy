import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:buddy/services/speech/audio_source.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAudioSource implements AudioSource {
  @override
  Stream<Uint8List> start({int sampleRate = 16000}) => const Stream.empty();

  @override
  Future<void> stop() async {}

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<bool> requestPermission() async => true;
}

class _FakeSpeechService extends SpeechService {
  _FakeSpeechService({
    required super.resolver,
    required super.settings,
    required super.audioSource,
  });

  final StreamController<SttEvent> sttController =
      StreamController<SttEvent>.broadcast();
  bool stopListeningCalled = false;
  String? lastLocaleId;

  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');

  @override
  Future<bool> requestMicPermission() async => true;

  @override
  SpeechInputSession listenSession({bool live = false, String? localeId}) {
    lastLocaleId = localeId;
    return SpeechInputSession(
      events: sttController.stream,
      stop: () async {
        stopListeningCalled = true;
      },
      cancel: () async {},
      pause: () async {},
      resume: () async {},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('OcrBox', () {
    // Every OcrTextRole must round-trip through toJson/fromJson using its
    // stable wire name, so history entries always reload with the role they
    // were saved with — a silently dropped or renamed role would misalign
    // overlay typography (alignment, wrapping) on reload.
    const wireNames = {
      OcrTextRole.label: 'label',
      OcrTextRole.button: 'button',
      OcrTextRole.paragraph: 'paragraph',
      OcrTextRole.metadata: 'metadata',
      OcrTextRole.code: 'code',
    };

    for (final role in OcrTextRole.values) {
      test('JSON round-trips role ${role.name}', () {
        final box = OcrBox(
          box: const [0.1, 0.2, 0.3, 0.4],
          regionRect: const [0.05, 0.1, 0.8, 0.6],
          src: 'src',
          tgt: 'tgt',
          role: role,
        );
        final json = box.toJson();
        if (role == OcrTextRole.paragraph) {
          // paragraph is the default, so it's omitted from the wire format
          // entirely rather than written redundantly.
          expect(json.containsKey('role'), false);
        } else {
          expect(json['role'], wireNames[role]);
        }

        final restored = OcrBox.fromJson(json);
        expect(restored.role, role);
        expect(restored.box, [0.1, 0.2, 0.3, 0.4]);
        expect(restored.regionRect, [0.05, 0.1, 0.8, 0.6]);
        expect(restored.src, 'src');
        expect(restored.tgt, 'tgt');
      });
    }

    test('JSON deserialization defaults to paragraph for a legacy missing role '
        '(pre-role history)', () {
      final json = {
        'b': [0.1, 0.2, 0.3, 0.4],
        's': 'src',
        't': 'tgt',
      };
      final restored = OcrBox.fromJson(json);
      expect(restored.role, OcrTextRole.paragraph);
    });

    test('legacy JSON without a region rectangle remains readable', () {
      final restored = OcrBox.fromJson({
        'b': [0.1, 0.2, 0.3, 0.4],
        's': 'src',
        't': 'tgt',
      });
      expect(restored.regionRect, isEmpty);
      expect(restored.box, [0.1, 0.2, 0.3, 0.4]);
    });

    test('corrupt and non-finite rectangles are rejected without throwing', () {
      final restored = OcrBox.fromJson({
        'b': [0.1, 0.2, double.nan],
        'rr': [0.0, double.infinity, 1.0, 1.0],
        'sb': [
          [0.1, 0.2],
          [0.1, 0.2, double.negativeInfinity, 0.1],
          [0.2, 0.3, 0.4, 0.1],
        ],
        's': 'src',
        't': 'tgt',
      });

      expect(restored.box, isEmpty);
      expect(restored.regionRect, isEmpty);
      expect(restored.sourceBoxes, [
        [0.2, 0.3, 0.4, 0.1],
      ]);
    });

    test('JSON deserialization defaults to paragraph for an unrecognized role '
        'wire value', () {
      final json = {
        'b': [0.1, 0.2, 0.3, 0.4],
        's': 'src',
        't': 'tgt',
        'role': 'not-a-real-role',
      };
      final restored = OcrBox.fromJson(json);
      expect(restored.role, OcrTextRole.paragraph);
    });
  });

  group('TranslateController speech dictation', () {
    late AppDatabase db;
    late _FakeSpeechService fakeSpeech;
    late ProviderContainer container;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          audioSourceProvider.overrideWithValue(_FakeAudioSource()),
          speechServiceProvider.overrideWith(
            (ref) => _FakeSpeechService(
              resolver: ref.watch(speechBackendResolverProvider),
              settings: ref.watch(settingsRepoProvider),
              audioSource: ref.watch(audioSourceProvider),
            ),
          ),
        ],
      );
      fakeSpeech = container.read(speechServiceProvider) as _FakeSpeechService;
      container.read(translateControllerProvider);
      await Future<void>.delayed(Duration.zero);
    });

    tearDown(() async {
      container.dispose();
      await db.close();
    });

    test(
      'startDictation captures speech partials and final transcript',
      () async {
        final notifier = container.read(translateControllerProvider.notifier);
        final initialEntryId = container
            .read(translateControllerProvider)
            .entries
            .first
            .id;

        await notifier.startDictation(initialEntryId);

        expect(container.read(translateControllerProvider).listening, isTrue);
        expect(
          container.read(translateControllerProvider).listeningEntryId,
          initialEntryId,
        );

        fakeSpeech.sttController.add(const SttPartial('hello'));
        await Future<void>.delayed(Duration.zero);
        expect(
          container.read(translateControllerProvider).entries.first.source,
          'hello',
        );

        fakeSpeech.sttController.add(const SttFinal('hello world'));
        await Future<void>.delayed(Duration.zero);
        expect(
          container.read(translateControllerProvider).entries.first.source,
          'hello world',
        );
        expect(container.read(translateControllerProvider).listening, isFalse);
        expect(
          container.read(translateControllerProvider).listeningEntryId,
          isNull,
        );
      },
    );

    test(
      'stopDictation retains a final arriving after stop completes',
      () async {
        final notifier = container.read(translateControllerProvider.notifier);
        final initialEntryId = container
            .read(translateControllerProvider)
            .entries
            .first
            .id;

        await notifier.startDictation(initialEntryId);
        expect(container.read(translateControllerProvider).listening, isTrue);

        await notifier.stopDictation();
        expect(fakeSpeech.stopListeningCalled, isTrue);
        fakeSpeech.sttController.add(const SttFinal('the delayed final'));
        await Future<void>.delayed(Duration.zero);
        expect(
          container.read(translateControllerProvider).entries.first.source,
          'the delayed final',
        );
        expect(container.read(translateControllerProvider).listening, isFalse);
      },
    );

    // Each source names its language to speech recognition, as Call does:
    // Auto-detect is `auto` (Deepgram's multilingual mode), and Spanish,
    // French and German are no longer sent as "no language", which Deepgram
    // heard as English (CALL-32 line 6, owner 2026-11-09).
    test('startDictation sends the source language to recognition', () async {
      final notifier = container.read(translateControllerProvider.notifier);
      final id = container.read(translateControllerProvider).entries.first.id;
      for (final (source, expected) in [
        (TranslateLang.auto, 'auto'),
        (TranslateLang.es, 'es'),
        (TranslateLang.fr, 'fr'),
        (TranslateLang.de, 'de'),
        (TranslateLang.ja, 'ja'),
      ]) {
        notifier.setSource(source);
        expect(container.read(translateControllerProvider).source, source);
        await notifier.startDictation(id);
        expect(fakeSpeech.lastLocaleId, expected, reason: source.name);
        fakeSpeech.sttController.add(const SttFinal(''));
        await Future<void>.delayed(Duration.zero);
        expect(container.read(translateControllerProvider).listening, isFalse);
      }
    });
  });
}
