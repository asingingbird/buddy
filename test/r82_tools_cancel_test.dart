import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// Each request a stream the test drives; removing a model cancels every
/// running request's token, as [LlmService.cancelRequestsFor] does, and the
/// request then ends as the adapter's cancelled transport ends it.
class _Llm implements LlmService {
  final streams = <StreamController<LlmStreamEvent>>[];
  final tokens = <LlmCancelToken?>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final stream = StreamController<LlmStreamEvent>();
    streams.add(stream);
    tokens.add(cancel);
    return stream.stream;
  }

  Future<void> started(int count) async {
    for (var i = 0; i < 200 && streams.length < count; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(streams, hasLength(count));
  }

  @override
  void cancelRequestsFor(String modelRef) {
    for (final (i, token) in tokens.indexed) {
      if (token == null || token.isCancelled) continue;
      token.cancel();
      streams[i]
        ..add(const StreamError(LlmError(LlmErrorKind.cancelled, 'cancelled')))
        ..close();
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Speech implements SpeechService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _NoDictionary extends YoudaoDictionaryService {
  _NoDictionary() : super(Dio());
  @override
  Future<YoudaoEntry?> lookup(String word, {LlmCancelToken? cancel}) async =>
      null;
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();
  @override
  Future<void> prewarm() async {}
  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async => const OcrDocument(
    width: 100,
    height: 100,
    lines: [
      OcrTextLine(
        id: 'line',
        text: 'Hello',
        rect: [0.1, 0.1, 0.5, 0.1],
        readingOrder: 0,
        estimatedLineHeight: 0.1,
      ),
    ],
    regions: [],
  );
}

final _image = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Llm llm;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        llmServiceProvider.overrideWithValue(llm),
        translateModelRefProvider.overrideWith(_Model.new),
        speechServiceProvider.overrideWithValue(_Speech()),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
        youdaoDictionaryServiceProvider.overrideWithValue(_NoDictionary()),
      ],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  group('XC-68 line 1: removing the model mid-run leaves what Stop leaves', () {
    test('Translate: the partial words, Stopped, no Stop spinning', () async {
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      ctl.setSourceText('initial', 'Hello, how are you today?');
      final run = ctl.translate('initial');
      await llm.started(1);
      llm.streams.single.add(const TextDelta('Hola, ¿cómo'));
      await pumpEventQueue();
      llm.cancelRequestsFor('p/m');
      await run;
      final entry = c.read(translateControllerProvider).entries.single;
      expect(entry.phase, TranslatePhase.idle);
      expect(entry.stopped, isTrue);
      expect(entry.translation, 'Hola, ¿cómo');
      expect(entry.error, isNull);
    });

    test('Translate: the user\'s Stop is unchanged', () async {
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      ctl.setSourceText('initial', 'Hello, how are you today?');
      final run = ctl.translate('initial');
      await llm.started(1);
      llm.streams.single.add(const TextDelta('Hola'));
      await pumpEventQueue();
      ctl.cancelText('initial');
      await llm.streams.single.close();
      await run;
      final entry = c.read(translateControllerProvider).entries.single;
      expect(
        (entry.phase, entry.stopped, entry.translation),
        (TranslatePhase.idle, true, 'Hola'),
      );
    });

    test('Translate a picture: idle, as its Stop leaves it', () async {
      final dir = Directory.systemTemp.createTempSync('r82-translate');
      addTearDown(() => dir.deleteSync(recursive: true));
      final previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(dir.path);
      addTearDown(() => PathProviderPlatform.instance = previousPaths);
      final store = AttachmentStore(db);
      final pc = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(store),
          ocrServiceProvider.overrideWithValue(_Ocr()),
          llmServiceProvider.overrideWithValue(llm),
          translateModelRefProvider.overrideWith(_Model.new),
        ],
      );
      addTearDown(pc.dispose);
      final ctl = pc.read(translateControllerProvider.notifier);
      await pumpEventQueue(times: 50);
      final id = ctl.state.imageEntries.single.id;
      final file = await store.save(
        bytes: Uint8List.fromList(
          image.encodePng(image.Image(width: 32, height: 32)),
        ),
        mime: 'image/png',
      );
      final run = ctl.setImage(id, file);
      await llm.started(1);
      llm.cancelRequestsFor('p/m');
      await run;
      await pumpEventQueue(times: 20);
      expect(ctl.state.imageEntries.single.phase, TranslatePhase.idle);
    });

    for (final mode in [ScribeMode.format, ScribeMode.rewrite]) {
      test('Scribe ${mode.name}: the partial result, Stopped', () async {
        await c.read(scribeModelProvider.notifier).set('p/m');
        final ctl = c.read(scribeControllerProvider.notifier);
        // Saved notes load first.
        await pumpEventQueue(times: 50);
        final id = c.read(scribeControllerProvider).entries.first.id;
        ctl.setInput(id, 'Meeting notes: the meeting moved to Thursday.');
        ctl.setMode(id, mode);
        final run = ctl.run(id);
        await llm.started(1);
        llm.streams.single.add(const TextDelta('## Some notes'));
        await pumpEventQueue();
        llm.cancelRequestsFor('p/m');
        await run;
        final entry = c.read(scribeControllerProvider).entries.first;
        expect(entry.phase, ScribePhase.stopped);
        expect(entry.output, '## Some notes');
        expect(entry.error, isNull);
      });
    }

    test('Lookup: the AI definition so far, Stopped', () async {
      await c.read(dictionaryModelProvider.notifier).set('p/m');
      final run = c
          .read(dictionaryControllerProvider.notifier)
          .lookup('kaleidoscope');
      await llm.started(1);
      llm.streams.single.add(const TextDelta('## kaleidoscope\n\nA tube'));
      await pumpEventQueue();
      llm.cancelRequestsFor('p/m');
      await run;
      final state = c.read(dictionaryControllerProvider);
      expect(state.phase, DictPhase.stopped);
      expect(state.markdown, contains('A tube'));
      expect(state.error, isNull);
    });

    test('OCR Vision: Stopped', () async {
      c.read(ocrEngineProvider);
      c.read(ocrVisionModelProvider);
      await Future<void>.delayed(Duration.zero);
      await c.read(ocrEngineProvider.notifier).set(OcrEngineKind.vision);
      await c.read(ocrVisionModelProvider.notifier).set('p/m');
      final run = c.read(ocrToolControllerProvider.notifier).recognize(_image);
      await llm.started(1);
      llm.streams.single.add(const TextDelta('First line'));
      await pumpEventQueue();
      llm.cancelRequestsFor('p/m');
      await run;
      final state = c.read(ocrToolControllerProvider);
      expect(state.phase, OcrPhase.stopped);
      expect(state.error, isNull);
    });
  });
}
