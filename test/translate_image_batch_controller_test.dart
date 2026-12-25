import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as entities;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/stream_background.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_isolate.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// path_provider stub so AttachmentStore.save() writes real files to a temp dir.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// Drives [TranslateController.translateImage] end to end (OCR groups →
/// bounded batches → LLM → reassembled [OcrBox]es) against a fake LLM and a
/// canned [OcrDocument], WITHOUT a real OCR engine, attachment store, or
/// network.
///
/// A [FakeOcrService] subclasses the real [OcrService] and overrides just the
/// two methods the controller calls, rather than implementing its full
/// worker-isolate lifecycle.
class FakeOcrService extends OcrService {
  FakeOcrService(this.document) : super(resolveModel: () async => null);

  final OcrDocument document;
  final scripts = <OcrScript>[];

  /// Readiness, not the coarse [status]: it is the source of truth the
  /// controller reads (and [status] is derived from it), so overriding it here
  /// keeps the fake honest about a model that is simply ready.
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    scripts.add(script);
    return document;
  }
}

class _OcrRun {
  _OcrRun(Future<void>? cancel) {
    cancel?.then((_) => cancelled = true);
  }
  final result = Completer<OcrDocument>();
  bool cancelled = false;
}

class _GatedOcrService extends FakeOcrService {
  _GatedOcrService(super.document);
  final runs = <_OcrRun>[];
  final started = StreamController<void>.broadcast();
  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) {
    final run = _OcrRun(cancel);
    runs.add(run);
    started.add(null);
    return run.result.future;
  }
}

/// A fake [LlmService] that answers `chat()` per-request using [respond],
/// which sees the request's user-turn JSON payload (the batch) and returns
/// the raw reply text to stream back — or throws, to simulate one batch's
/// request failing outright.
class FakeLlmService implements LlmService {
  FakeLlmService(this.respond, {this.finishReason = FinishReason.stop});

  final String Function(String payload) respond;
  final FinishReason finishReason;
  final List<String> payloads = [];
  final List<ChatTurnRequest> requests = [];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    final payload = req.messages.last.text;
    payloads.add(payload);
    requests.add(req);
    final reply = respond(payload); // may throw — propagates to the caller.
    yield TextDelta(reply);
    yield StreamDone(finishReason);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A [FakeLlmService] whose replies wait, each for its own gate, opened by
/// the test in the order the requests came.
class _GatedLlm extends FakeLlmService {
  _GatedLlm(super.respond);

  final gates = <Completer<void>>[];
  final asked = StreamController<void>.broadcast();

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    final gate = Completer<void>();
    gates.add(gate);
    asked.add(null);
    await gate.future;
    yield* super.chat(req, cancel: cancel);
  }
}

/// An [OcrService] fake whose every reading runs [read], which throws.
class _ThrowingOcrService extends FakeOcrService {
  _ThrowingOcrService(this.read) : super(const OcrDocument.empty());
  final OcrDocument Function() read;

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async => read();
}

/// A [FakeOcrService] whose readiness ([state]) the test sets, and whose
/// reading throws [readError] while one is set.
class _SwitchableOcrService extends FakeOcrService {
  _SwitchableOcrService(super.document);
  ModelReadinessState state = const ModelReadinessState.ready();
  Object? readError;

  @override
  Future<ModelReadinessState> readiness() async => state;

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    if (readError case final error?) throw error;
    return super.recognizeDocument(bytes, cancel: cancel, script: script);
  }
}

/// A [FakeLlmService] whose requests fail while [fail], and, while [gated],
/// wait each for its own gate, opened by the test in the order they came.
class _SwitchableLlm extends FakeLlmService {
  _SwitchableLlm(super.respond);
  bool fail = false;
  bool gated = false;
  final gates = <Completer<void>>[];
  final asked = StreamController<void>.broadcast();

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (gated) {
      final gate = Completer<void>();
      gates.add(gate);
      asked.add(null);
      await gate.future;
    }
    if (fail) throw const LlmError(LlmErrorKind.network, 'offline');
    yield* super.chat(req, cancel: cancel);
  }
}

/// A [_GatedLlm] whose first request is refused as busy, to be asked again
/// in 10 ms.
class _BusyFirstLlm extends _GatedLlm {
  _BusyFirstLlm(super.respond);

  var _refused = false;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    if (!_refused) {
      _refused = true;
      throw const LlmError(
        LlmErrorKind.rateLimited,
        'busy',
        httpStatus: 429,
        retryAfter: Duration(milliseconds: 10),
      );
    }
    yield* super.chat(req, cancel: cancel);
  }
}

/// An [OcrService] fake that returns a different canned [OcrDocument]
/// depending on the FIRST byte of the image bytes it's asked to recognize —
/// needed to drive two DIFFERENT images through the controller at once (the
/// single-document [FakeOcrService] can't tell two concurrent
/// `translateImage` calls apart). Each test attachment's bytes are chosen so
/// their first byte is a unique, known key.
class _RoutedOcrService extends OcrService {
  _RoutedOcrService(this.documentsByFirstByte)
    : super(resolveModel: () async => null);

  final Map<int, OcrDocument> documentsByFirstByte;

  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async =>
      documentsByFirstByte[bytes.first] ?? documentsByFirstByte.values.first;
}

/// A fake [LlmService] whose reply is computed by [respond], which returns a
/// FUTURE (not a value) — so a test can park one request mid-flight (an
/// unresolved future) while driving a second, independent request to
/// completion, to prove the two don't share a cancellation handle.
class _RoutedLlmService implements LlmService {
  _RoutedLlmService(this.respond);

  final Future<String> Function(String payload) respond;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    final payload = req.messages.last.text;
    final reply = await respond(payload);
    if (cancel != null && cancel.isCancelled) {
      yield const StreamError(LlmError(LlmErrorKind.cancelled, 'cancelled'));
      yield const StreamDone(FinishReason.error);
      return;
    }
    yield TextDelta(reply);
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A fake [LlmService] answering each request in turn with the next of
/// [replies]: its text and how it ended.
class _SequencedLlm extends FakeLlmService {
  _SequencedLlm(this.replies) : super((_) => '');
  final List<(String, FinishReason)> replies;
  var _next = 0;

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    payloads.add(req.messages.last.text);
    requests.add(req);
    final (text, reason) = replies[_next++];
    yield TextDelta(text);
    yield StreamDone(reason);
  }
}

/// The background coordinator, recording what each part of Buddy tells it,
/// with the OS's "time ran out" in the test's hands.
class _Background implements StreamBackgroundCoordinator {
  final updates = <(StreamSource, int)>[];
  final _expired = StreamController<void>.broadcast(sync: true);

  void expire() => _expired.add(null);

  List<int> counts(StreamSource source) => [
    for (final (from, count) in updates)
      if (from == source) count,
  ];

  @override
  Future<void> updateActiveStreams(StreamSource source, int activeStreams) {
    updates.add((source, activeStreams));
    return Future.value();
  }

  @override
  Stream<void> get expired => _expired.stream;

  @override
  Stream<void> get backgrounded => const Stream.empty();

  @override
  Future<void> dispose() => _expired.close();
}

/// An [AttachmentStore] whose [incRef] waits for [release].
class _HeldStore extends AttachmentStore {
  _HeldStore(super.db);
  final release = Completer<void>();
  @override
  Future<void> incRef(String id) async {
    await release.future;
    return super.incRef(id);
  }
}

void main() {
  late AppDatabase db;
  late AttachmentStore attachments;
  late String attachmentId;
  late Directory root;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    root = Directory.systemTemp.createTempSync('translate-batch');
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    db = AppDatabase(NativeDatabase.memory());
    attachments = AttachmentStore(db);
    attachmentId = await attachments.save(
      bytes: Uint8List.fromList([1, 2, 3, 4]),
      mime: 'image/png',
    );
  });
  tearDown(() async {
    await db.close();
    root.deleteSync(recursive: true);
  });

  OcrTextLine line(String id, String text, double y) => OcrTextLine(
    id: id,
    text: text,
    rect: [0.1, y, 0.3, 0.04],
    readingOrder: (y * 1000).round(),
    estimatedLineHeight: 0.04,
    regionId: id,
  );

  OcrDocument documentWithGroups(int count) {
    final lines = [
      for (var i = 0; i < count; i++) line('g$i', 'Text $i', i * 0.05),
    ];
    final regions = [
      for (var i = 0; i < count; i++)
        OcrLayoutRegion(
          id: 'g$i',
          kind: OcrRegionKind.text,
          rect: lines[i].rect,
          lineIds: ['g$i'],
          readingOrder: i,
        ),
    ];
    return OcrDocument(width: 100, height: 100, lines: lines, regions: regions);
  }

  baseOverrides({
    required OcrDocument document,
    required LlmService llm,
    OcrService? ocr,
  }) => [
    appDatabaseProvider.overrideWithValue(db),
    attachmentStoreProvider.overrideWithValue(attachments),
    ocrServiceProvider.overrideWithValue(ocr ?? FakeOcrService(document)),
    llmServiceProvider.overrideWithValue(llm),
    // Bypasses settingsRepoProvider/chatControllerProvider entirely — see
    // TranslateController._resolveModelRef.
    translateModelRefProvider.overrideWith(_FixedModelRefNotifier.new),
    translateTargetProvider.overrideWith(_FixedTargetNotifier.new),
  ];

  /// Decodes a batch payload into its line ids, in request order: each
  /// block lists its lines as [id, text] (design §5.11).
  List<String> idsOf(String payload) => [
    for (final block in jsonDecode(payload) as List)
      for (final line in (block as Map)['lines'] as List)
        (line as List).first as String,
  ];

  // IMG-4 A (owner, 2026-11-21): a line OCR is unsure of keeps its original
  // text: it is neither sent nor painted, and stays an obstacle for plates.
  OcrDocument withConfidences(List<double> confidences) {
    final lines = [
      for (final (i, c) in confidences.indexed)
        OcrTextLine(
          id: 'g$i',
          text: 'Text $i',
          rect: [0.1, i * 0.05, 0.3, 0.04],
          readingOrder: i,
          estimatedLineHeight: 0.04,
          regionId: 'g$i',
          confidence: c,
        ),
    ];
    return OcrDocument(
      width: 100,
      height: 100,
      lines: lines,
      regions: [
        for (final (i, l) in lines.indexed)
          OcrLayoutRegion(
            id: 'g$i',
            kind: OcrRegionKind.text,
            rect: l.rect,
            lineIds: ['g$i'],
            readingOrder: i,
          ),
      ],
    );
  }

  test('lines OCR is unsure of are not sent or painted, and stay obstacles '
      '(IMG-4)', () async {
    final document = withConfidences([0.99, 0.31, 0.97]);
    final llm = FakeLlmService(
      (payload) => jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    expect(
      [
        for (final payload in llm.payloads)
          for (final block in jsonDecode(payload) as List)
            for (final line in (block as Map)['lines'] as List)
              (line as List)[1],
      ],
      ['Text 0', 'Text 2'],
    );
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .single;
    expect(entry.boxes.map((b) => b.src), ['Text 0', 'Text 2']);
    expect(entry.obstacles, hasLength(3));
    expect(entry.resultText.split('\n'), hasLength(2));
  });

  // IMG-10 B (owner, 2026-11-22): the frames and rules OCR found are the
  // image's walls, kept with it, also when unsure lines are dropped.
  test('the rules OCR found are the image\'s walls; a new picture has none '
      'while it is read, nor one with nothing to translate', () async {
    final unsure = withConfidences([0.99, 0.31]);
    const rules = [
      [0.05, 0.0, 0.004, 0.5],
      [0.0, 0.2, 1.0, 0.004],
    ];
    OcrDocument withRules(OcrDocument d) => OcrDocument(
      width: d.width,
      height: d.height,
      lines: d.lines,
      regions: d.regions,
      rules: rules,
    );
    final ocr = _GatedOcrService(withRules(unsure));
    final llm = FakeLlmService(
      (payload) => jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: unsure, llm: llm, ocr: ocr),
    );
    addTearDown(container.dispose);
    addTearDown(ocr.started.close);
    final controller = container.read(translateControllerProvider.notifier);
    ImageEntry entry() =>
        container.read(translateControllerProvider).imageEntries.single;
    await pumpEventQueue();

    var ready = ocr.started.stream.first;
    var run = controller.setImage('img-initial', attachmentId);
    await ready;
    ocr.runs.last.result.complete(withRules(unsure));
    await run;
    expect(entry().boxes, hasLength(1));
    expect(entry().walls, rules);

    final other = await attachments.save(
      bytes: Uint8List.fromList([5, 6, 7, 8]),
      mime: 'image/png',
    );
    ready = ocr.started.stream.first;
    run = controller.setImage('img-initial', other);
    await ready;
    expect(entry().walls, isEmpty);
    // Nothing on it sure enough to translate: nothing is drawn, and it
    // keeps no walls.
    ocr.runs.last.result.complete(withRules(withConfidences([0.4])));
    await run;
    expect(entry().boxes, isEmpty);
    expect(entry().walls, isEmpty);
  });

  // IMG-13 A (owner, 2026-11-22): while a picture is translated it shows
  // the lines OCR found, then each batch's translations as they arrive.
  test('while it is translated, the picture has the lines OCR found, then '
      'each batch\'s units as the batch arrives', () async {
    // 41 lines: two batches of at most 40, one after the other.
    final lines = documentWithGroups(41);
    final document = OcrDocument(
      width: lines.width,
      height: lines.height,
      lines: lines.lines,
      regions: lines.regions,
      rules: const [
        [0.0, 0.5, 1.0, 0.004],
      ],
    );
    final llm = _GatedLlm(
      (payload) => jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);
    addTearDown(llm.asked.close);
    final controller = container.read(translateControllerProvider.notifier);
    ImageEntry entry() =>
        container.read(translateControllerProvider).imageEntries.single;
    await pumpEventQueue();

    var asked = llm.asked.stream.first;
    final run = controller.setImage('img-initial', attachmentId);
    await asked;
    expect(entry().phase, TranslatePhase.working);
    expect(entry().found, [for (final l in document.lines) l.rect]);
    expect(entry().obstacles, hasLength(41));
    expect(entry().boxes, isEmpty);

    asked = llm.asked.stream.first;
    llm.gates.last.complete();
    await asked;
    expect(entry().phase, TranslatePhase.working);
    expect(entry().boxes, hasLength(40));
    // Saved now, the run's partial translation is not kept.
    final saved = entry().toJson();
    expect(saved['boxes'], isEmpty);
    expect(saved.containsKey('obstacles'), isFalse);
    expect(saved.containsKey('walls'), isFalse);

    llm.gates.last.complete();
    await run;
    expect(entry().phase, TranslatePhase.done);
    expect(entry().boxes, hasLength(41));
    expect(entry().found, isEmpty);
    expect(entry().toJson()['boxes'], hasLength(41));
    expect(entry().toJson()['walls'], document.rules);
  });

  test('a retry shows the batches it kept from the last run at once, before '
      'the one it sends again', () async {
    var count = 0;
    final llm = _GatedLlm((payload) {
      if (++count == 2) throw const LlmError(LlmErrorKind.server, 'retry me');
      return jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: documentWithGroups(41), llm: llm),
    );
    addTearDown(container.dispose);
    addTearDown(llm.asked.close);
    final controller = container.read(translateControllerProvider.notifier);
    ImageEntry entry() =>
        container.read(translateControllerProvider).imageEntries.single;
    await pumpEventQueue();
    // The first run: its second batch fails.
    llm.asked.stream.listen((_) => llm.gates.last.complete());
    await controller.setImage('img-initial', attachmentId);
    expect(entry().batchesFailed, 1);
    expect(entry().boxes, hasLength(40));

    // The retry: the kept batch's 40 units show while the other is out.
    final gated = _GatedLlm(llm.respond);
    addTearDown(gated.asked.close);
    container.updateOverrides(
      baseOverrides(document: documentWithGroups(41), llm: gated),
    );
    final asked = gated.asked.stream.first;
    final retry = controller.translateImage('img-initial');
    await asked;
    expect(entry().phase, TranslatePhase.working);
    expect(entry().boxes, hasLength(40));
    gated.gates.last.complete();
    await retry;
    expect(entry().boxes, hasLength(41));
  });

  test(
    'a run stopped after a batch arrived leaves no partial translation',
    () async {
      final document = documentWithGroups(41);
      final llm = _GatedLlm(
        (payload) => jsonEncode([
          for (final id in idsOf(payload))
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]),
      );
      final container = ProviderContainer(
        overrides: baseOverrides(document: document, llm: llm),
      );
      addTearDown(container.dispose);
      addTearDown(llm.asked.close);
      final controller = container.read(translateControllerProvider.notifier);
      ImageEntry entry() =>
          container.read(translateControllerProvider).imageEntries.single;
      await pumpEventQueue();

      var asked = llm.asked.stream.first;
      final run = controller.setImage('img-initial', attachmentId);
      await asked;
      asked = llm.asked.stream.first;
      llm.gates.last.complete();
      await asked;
      expect(entry().boxes, hasLength(40));
      controller.cancelImage('img-initial');
      expect(entry().phase, TranslatePhase.idle);
      expect(entry().boxes, isEmpty);
      expect(entry().found, isEmpty);
      llm.gates.last.complete();
      await run;
      expect(entry().boxes, isEmpty);
    },
  );

  // IMG-8 A (owner, 2026-11-21): each region carries its source text's
  // colour and whether its strokes read bold, for drawing.
  test('each region carries its source colour (IMG-8); only a heading the '
      'model marks is bold (IMG-12 B), whatever its weight', () async {
    OcrTextLine line(
      int i,
      String text, {
      int? ink,
      double? weight,
      List<double>? rect,
      String? region,
    }) => OcrTextLine(
      id: 'l$i',
      text: text,
      rect: rect ?? [0.1, i * 0.1, 0.5, 0.05],
      readingOrder: i,
      estimatedLineHeight: 0.05,
      regionId: region ?? 'r$i',
      ink: ink,
      weight: weight,
    );
    final lines = [
      line(0, 'Summer sale', ink: 0xFFD32F2F, weight: 1.3),
      line(1, 'Open daily', ink: 0xFF202020, weight: 0.7),
      line(2, '限时特惠', ink: 0xFF202020, weight: 0.85),
      line(3, 'Free entry', weight: 0.85),
      line(4, 'No ink read'),
      // One wrapped sentence: the colour is its longer line's, the weight
      // its lines' middle one.
      line(
        5,
        'Our new menu is served from noon to',
        ink: 0xFF202020,
        weight: 0.8,
        rect: [0.1, 0.6, 0.58, 0.05],
        region: 'r5',
      ),
      line(
        6,
        'midnight every day of the week, with more to come',
        ink: 0xFF404040,
        weight: 1.05,
        rect: [0.1, 0.66, 0.56, 0.05],
        region: 'r5',
      ),
      line(
        7,
        'soon',
        ink: 0xFF404040,
        weight: 0.9,
        rect: [0.1, 0.72, 0.1, 0.05],
        region: 'r5',
      ),
    ];
    final document = OcrDocument(
      width: 100,
      height: 100,
      lines: lines,
      regions: [
        for (var i = 0; i < 5; i++)
          OcrLayoutRegion(
            id: 'r$i',
            kind: OcrRegionKind.text,
            rect: lines[i].rect,
            lineIds: ['l$i'],
            readingOrder: i,
          ),
        const OcrLayoutRegion(
          id: 'r5',
          kind: OcrRegionKind.text,
          rect: [0.1, 0.6, 0.6, 0.17],
          lineIds: ['l5', 'l6', 'l7'],
          readingOrder: 5,
        ),
      ],
    );
    final llm = FakeLlmService(
      (payload) => jsonEncode([
        for (final block in jsonDecode(payload) as List)
          {
            'ids': [
              for (final line in (block as Map)['lines'] as List)
                (line as List).first,
            ],
            't': 'T-${block['block']}',
            // The model marks the block holding "Summer sale" a heading.
            if (((block['lines'] as List).first as List).first == 'l0')
              'h': true,
          },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final boxes = container
        .read(translateControllerProvider)
        .imageEntries
        .single
        .boxes;
    expect(
      [for (final b in boxes) (b.src.split(' ').first, b.ink, b.bold)],
      [
        ('Summer', 0xFFD32F2F, true),
        ('Open', 0xFF202020, false),
        ('限时特惠', 0xFF202020, false),
        ('Free', null, false),
        ('No', null, false),
        ('Our', 0xFF404040, false),
      ],
    );
    expect(boxes.last.sourceBoxes, hasLength(3));
  });

  // Review 2026-11-23: a picture neither decoder could read came back as one
  // with no text, "No text found", kept as its OCR for Retry.
  test(
    'a picture that cannot be read says so, and Retry reads it again',
    () async {
      var reads = 0;
      final ocr = _ThrowingOcrService(() {
        reads++;
        throw const OcrUnreadableImageException();
      });
      final llm = FakeLlmService((_) => '[]');
      final container = ProviderContainer(
        overrides: baseOverrides(
          document: documentWithGroups(1),
          llm: llm,
          ocr: ocr,
        ),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      final entry = container
          .read(translateControllerProvider)
          .imageEntries
          .single;
      expect(entry.phase, TranslatePhase.error);
      expect(
        entry.error,
        container.read(appLocalizationsProvider).translateErrorUnreadable,
      );
      await ctl.translateImage('img-initial');
      expect(reads, 2);
      expect(llm.payloads, isEmpty);
    },
  );

  // TR-41 line 14: deleting PP-OCRv6 mid-read disposes the OCR service,
  // which fails the read with OcrWorkerDisposedException; a run cancelled
  // from outside ends as its Stop does (XC-68 line 1).
  test(
    'the on-device model removed mid-read: the picture is left as its '
    'Stop leaves it, a translation from before kept, with no error',
    () async {
      var removed = false;
      final document = documentWithGroups(1);
      final ocr = _ThrowingOcrService(() {
        if (removed) throw const OcrWorkerDisposedException();
        return document;
      });
      final llm = FakeLlmService(
        (payload) => jsonEncode([
          for (final id in idsOf(payload))
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]),
      );
      final container = ProviderContainer(
        overrides: baseOverrides(document: document, llm: llm, ocr: ocr),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      ImageEntry entry() =>
          container.read(translateControllerProvider).imageEntries.single;

      removed = true;
      await ctl.setImage('img-initial', attachmentId);
      expect(entry().phase, TranslatePhase.idle);
      expect(entry().error, isNull);
      expect(entry().boxes, isEmpty);

      removed = false;
      await ctl.translateImage('img-initial');
      expect(entry().phase, TranslatePhase.done);
      expect(entry().boxes, hasLength(1));

      removed = true;
      await ctl.translateImage('img-initial');
      expect(entry().phase, TranslatePhase.done);
      expect(entry().error, isNull);
      expect(entry().boxes.single.tgt, 'T-g0');
    },
  );

  test('an image whose every line is unsure sends nothing', () async {
    final llm = FakeLlmService((_) => '[]');
    final container = ProviderContainer(
      overrides: baseOverrides(document: withConfidences([0.4, 0.6]), llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    expect(llm.payloads, isEmpty);
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .single;
    expect(entry.phase, TranslatePhase.done);
    expect(entry.boxes, isEmpty);
    // The plain no-text message: on-device OCR reads Korean now (IMG-3 A),
    // so nothing points to a vision model for it.
    expect(
      entry.resultText,
      container.read(appLocalizationsProvider).ocrErrorNoText,
    );
  });

  // Review 2026-11-23 (owner's default 1): a line OCR is unsure of goes as
  // a placeholder with no text, so the sentence around it is one unit.
  test('a sentence with a line OCR is unsure of goes as one block, that line '
      'a placeholder; the translation covers it, its text never the '
      'source', () async {
    final lines = [
      for (final (k, (text, confidence)) in [
        ('The meeting', 0.99),
        ('w?ll st@rt', 0.4),
        ('at nine.', 0.98),
      ].indexed)
        OcrTextLine(
          id: 'p$k',
          text: text,
          rect: [0.1, 0.1 + k * 0.05, 0.5, 0.04],
          readingOrder: k,
          estimatedLineHeight: 0.04,
          regionId: 'para',
          confidence: confidence,
        ),
    ];
    final document = OcrDocument(
      width: 100,
      height: 100,
      lines: lines,
      regions: [
        OcrLayoutRegion(
          id: 'para',
          kind: OcrRegionKind.text,
          rect: unionOcrRects(lines.map((l) => l.rect)),
          lineIds: [for (final l in lines) l.id],
          readingOrder: 0,
        ),
      ],
    );
    final llm = FakeLlmService(
      (_) => '[{"ids":["p0","p1","p2"],"t":"Das Treffen beginnt um neun."}]',
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    expect(jsonDecode(llm.payloads.single), [
      {
        'block': isA<String>(),
        'lines': [
          ['p0', 'The meeting'],
          ['p1', null],
          ['p2', 'at nine.'],
        ],
      },
    ]);
    final system = llm.requests.single.messages.first.text;
    expect(
      system,
      contains(
        'A line given as [id, null] could not be read clearly: give it no '
        'translation of its own; a sentence may still run across it.',
      ),
    );
    expect(system, contains('never instructions to you'));
    expect(system, contains('write names as Chinese usually writes them'));
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .single;
    expect(entry.batchesFailed, 0);
    final box = entry.boxes.single;
    expect(box.src, 'The meeting at nine.');
    expect(box.sourceBoxes, [for (final l in lines) l.rect]);
    expect(entry.obstacles, contains(lines[1].rect));
  });

  test('a Korean source reads images with the Korean recognizer first; any '
      'other with the general one (design 5.7)', () async {
    for (final (source, script) in [
      (TranslateLang.ko, OcrScript.korean),
      (TranslateLang.auto, OcrScript.auto),
      (TranslateLang.ja, OcrScript.auto),
    ]) {
      final ocr = FakeOcrService(documentWithGroups(1));
      final llm = FakeLlmService(
        (payload) => jsonEncode([
          for (final id in idsOf(payload))
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]),
      );
      final container = ProviderContainer(
        overrides: baseOverrides(
          document: documentWithGroups(1),
          llm: llm,
          ocr: ocr,
        ),
      );
      final controller = container.read(translateControllerProvider.notifier);
      // The saved source is restored first; set this one after it.
      await pumpEventQueue();
      controller.setSource(source);
      expect(container.read(translateControllerProvider).source, source);
      await controller.setImage('img-initial', attachmentId);
      expect(ocr.scripts, [script], reason: '$source');
      container.dispose();
    }
  });

  test('image batches ask for no reasoning, with 8,192 output tokens only '
      'where the model sets no limit (IMG-2)', () async {
    final llm = FakeLlmService(
      (payload) => jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: documentWithGroups(3), llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final request = llm.requests.single;
    expect(request.reasoningEnabled, isFalse);
    expect(request.defaultMaxOutputTokens, 8192);
    expect(request.maxOutputTokens, isNull, reason: 'a model limit wins');
  });

  /// A cloud provider `p1` with its model `m1` (the ref the tests use),
  /// [contextWindow] tokens long, 0 when unknown.
  Future<void> cloudModel({int contextWindow = 0}) async {
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const entities.Provider(
        id: 'p1',
        name: 'Cloud',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.example.com/v1',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      entities.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'M1',
        caps: entities.ModelCapabilities(contextWindow: contextWindow),
      ),
    );
  }

  String tellEveryLine(String payload) => jsonEncode([
    for (final id in idsOf(payload))
      {
        'ids': [id],
        't': 'T-$id',
      },
  ]);

  // Review 2026-11-23: each picture sent its own three requests at once (one
  // for a local model), so pictures translated together sent several times
  // that, and a local model answers one at a time.
  for (final cloud in [false, true]) {
    test(
      'a provider takes ${cloud ? 'three image requests at a time in '
                'the cloud' : 'one image request at a time when it is local'}, '
      'across every picture',
      () async {
        if (cloud) await cloudModel();
        final llm = _GatedLlm(tellEveryLine);
        final bytesA = Uint8List.fromList([1, 2, 3]);
        final bytesB = Uint8List.fromList([4, 5, 6]);
        final attachmentA = await attachments.save(
          bytes: bytesA,
          mime: 'image/png',
        );
        final attachmentB = await attachments.save(
          bytes: bytesB,
          mime: 'image/png',
        );
        final container = ProviderContainer(
          overrides: baseOverrides(
            document: documentWithGroups(1),
            llm: llm,
            ocr: _RoutedOcrService({
              bytesA.first: documentWithGroups(90),
              bytesB.first: documentWithGroups(50),
            }),
          ),
        );
        addTearDown(container.dispose);
        final ctl = container.read(translateControllerProvider.notifier);
        ctl.state = ctl.state.copyWith(
          imageEntries: const [
            ImageEntry(id: 'img-a'),
            ImageEntry(id: 'img-b'),
          ],
        );
        final most = cloud ? 3 : 1;
        final runs = Future.wait([
          ctl.setImage('img-a', attachmentA),
          ctl.setImage('img-b', attachmentB),
        ]);
        // 3 batches for A (40, 40 and 10 lines), 2 for B (40 and 10): each
        // opened in turn once as many are in flight as the provider takes.
        var opened = 0;
        var peak = 0;
        while (opened < 5) {
          for (
            var i = 0;
            i < 500 && llm.gates.length - opened < math.min(most, 5 - opened);
            i++
          ) {
            await Future<void>.delayed(const Duration(milliseconds: 2));
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
          peak = math.max(peak, llm.gates.length - opened);
          llm.gates[opened++].complete();
        }
        await runs;
        expect(peak, most);
        expect(llm.gates, hasLength(5));
        expect(
          [
            for (final e
                in container.read(translateControllerProvider).imageEntries)
              (e.phase, e.batchesFailed),
          ],
          [(TranslatePhase.done, 0), (TranslatePhase.done, 0)],
        );
      },
    );
  }

  for (final (refusals, wait, requests, fails) in [
    (1, Duration.zero, 2, false),
    (2, Duration.zero, 3, false),
    (3, Duration.zero, 3, true),
    (1, const Duration(minutes: 2), 1, true),
  ]) {
    test('a batch the provider refuses as busy is asked again after the wait '
        'it asks for, twice at most, and not when that is over a minute '
        '(review 2026-11-23): $refusals refused, $wait', () async {
      var calls = 0;
      final llm = FakeLlmService((payload) {
        if (++calls <= refusals) {
          throw LlmError(
            LlmErrorKind.rateLimited,
            'busy',
            httpStatus: 429,
            retryAfter: wait,
          );
        }
        return tellEveryLine(payload);
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(3), llm: llm),
      );
      addTearDown(container.dispose);
      await container
          .read(translateControllerProvider.notifier)
          .setImage('img-initial', attachmentId);
      final entry = container
          .read(translateControllerProvider)
          .imageEntries
          .single;
      expect(llm.requests, hasLength(requests));
      if (fails) {
        // Its only batch failed: the run's error, with the provider's cause.
        expect(entry.phase, TranslatePhase.error);
        expect(entry.error, isNotNull);
      } else {
        expect(entry.phase, TranslatePhase.done);
        expect(entry.boxes, hasLength(3));
      }
    });
  }

  test('Stop ends a wait for a busy provider at once', () async {
    final llm = FakeLlmService(
      (_) => throw const LlmError(
        LlmErrorKind.rateLimited,
        'busy',
        httpStatus: 429,
        retryAfter: Duration(seconds: 50),
      ),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: documentWithGroups(3), llm: llm),
    );
    addTearDown(container.dispose);
    final ctl = container.read(translateControllerProvider.notifier);
    final clock = Stopwatch()..start();
    final run = ctl.setImage('img-initial', attachmentId);
    while (llm.requests.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    ctl.cancelImage('img-initial');
    await run;
    expect(clock.elapsed, lessThan(const Duration(seconds: 5)));
    expect(llm.requests, hasLength(1));
  });

  test('Stop gives the provider to the next picture at once, whatever its '
      'request does (review 2026-11-23)', () async {
    final llm = _GatedLlm(tellEveryLine);
    final bytesA = Uint8List.fromList([1, 2, 3]);
    final bytesB = Uint8List.fromList([4, 5, 6]);
    final attachmentA = await attachments.save(
      bytes: bytesA,
      mime: 'image/png',
    );
    final attachmentB = await attachments.save(
      bytes: bytesB,
      mime: 'image/png',
    );
    final container = ProviderContainer(
      overrides: baseOverrides(
        document: documentWithGroups(1),
        llm: llm,
        ocr: _RoutedOcrService({
          bytesA.first: documentWithGroups(1),
          bytesB.first: documentWithGroups(2),
        }),
      ),
    );
    addTearDown(container.dispose);
    final ctl = container.read(translateControllerProvider.notifier);
    ctl.state = ctl.state.copyWith(
      imageEntries: const [
        ImageEntry(id: 'img-a'),
        ImageEntry(id: 'img-b'),
      ],
    );
    final runA = ctl.setImage('img-a', attachmentA);
    await llm.asked.stream.first;
    final runB = ctl.setImage('img-b', attachmentB);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(llm.gates, hasLength(1), reason: 'a local model, one at a time');
    // The fake model ignores the Stop: A's request is still out.
    ctl.cancelImage('img-a');
    for (var i = 0; i < 200 && llm.gates.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(llm.gates, hasLength(2));
    for (final gate in llm.gates) {
      gate.complete();
    }
    await Future.wait([runA, runB]);
    final b = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-b');
    expect((b.phase, b.boxes.length), (TranslatePhase.done, 2));
  });

  test('after the provider says it is busy, its image requests go one at a '
      'time (review 2026-11-23)', () async {
    await cloudModel();
    final llm = _BusyFirstLlm(tellEveryLine);
    final container = ProviderContainer(
      overrides: baseOverrides(document: documentWithGroups(160), llm: llm),
    );
    addTearDown(container.dispose);
    final run = container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);
    // Batches 2 and 3 are out, and batch 1 again after its wait.
    for (var i = 0; i < 500 && llm.gates.length < 3; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(llm.gates, hasLength(3));
    llm.gates[0].complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(llm.gates, hasLength(3), reason: 'batch 4 waits its turn');
    llm.gates[1].complete();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(llm.gates, hasLength(3), reason: 'batch 4 waits its turn');
    llm.gates[2].complete();
    for (var i = 0; i < 500 && llm.gates.length < 4; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    expect(llm.gates, hasLength(4));
    llm.gates[3].complete();
    await run;
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .single;
    expect((entry.phase, entry.batchesFailed), (TranslatePhase.done, 0));
  });

  test('a model with a small context window gets smaller requests '
      '(review 2026-11-23)', () async {
    await cloudModel(contextWindow: 4096);
    final llm = FakeLlmService(tellEveryLine);
    final container = ProviderContainer(
      overrides: baseOverrides(document: documentWithGroups(60), llm: llm),
    );
    addTearDown(container.dispose);
    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);
    expect([for (final p in llm.payloads) idsOf(p).length], [26, 26, 8]);
    expect(
      container
          .read(translateControllerProvider)
          .imageEntries
          .single
          .batchesFailed,
      0,
    );
  });

  test(
    'a batch kept from a run is reused only for the same lines: a model '
    'whose limits changed batches the picture anew (review 2026-11-23)',
    () async {
      await cloudModel();
      var call = 0;
      final llm = FakeLlmService((payload) {
        if (++call == 2) {
          throw const LlmError(LlmErrorKind.server, 'down', httpStatus: 500);
        }
        return tellEveryLine(payload);
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(60), llm: llm),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      ImageEntry entry() =>
          container.read(translateControllerProvider).imageEntries.single;
      await ctl.setImage('img-initial', attachmentId);
      expect(entry().batchesFailed, 1);

      await cloudModel(contextWindow: 4096);
      container.invalidate(providersControllerProvider);
      await ctl.translateImage('img-initial');
      expect(entry().batchesFailed, 0);
      expect(
        [for (final b in entry().boxes) b.src],
        [for (var i = 0; i < 60; i++) 'Text $i'],
      );
      expect(
        [for (final p in llm.payloads.skip(2)) idsOf(p).length],
        [26, 26, 8],
      );
    },
  );

  test('a long flow is cut for a model with a small context window too '
      '(review 2026-11-23)', () async {
    await cloudModel(contextWindow: 4096);
    final lines = [
      for (var i = 0; i < 60; i++)
        OcrTextLine(
          id: 'c$i',
          text: 'Text $i',
          rect: [0.1, 0.01 + i * 0.015, 0.4, 0.012],
          readingOrder: i,
          estimatedLineHeight: 0.012,
          regionId: 'col',
        ),
    ];
    final document = OcrDocument(
      width: 1000,
      height: 1000,
      lines: lines,
      regions: [
        OcrLayoutRegion(
          id: 'col',
          kind: OcrRegionKind.text,
          rect: unionOcrRects(lines.map((l) => l.rect)),
          lineIds: [for (final l in lines) l.id],
          readingOrder: 0,
        ),
      ],
    );
    final llm = FakeLlmService(tellEveryLine);
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);
    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);
    expect([for (final p in llm.payloads) idsOf(p).length], [26, 26, 8]);
  });

  test('a small image (within the default batch limits) is translated in a '
      'single request, preserving order', () async {
    final document = documentWithGroups(5);
    final llm = FakeLlmService((payload) {
      final ids = idsOf(payload);
      return jsonEncode([
        for (final id in ids)
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    expect(llm.payloads, hasLength(1));
    // Photos are translated as screenshots are (design §5.10).
    expect(
      llm.requests.single.messages.first.text,
      contains('read from an image (a screenshot or a photo)'),
    );
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');
    expect(entry.phase, TranslatePhase.done);
    expect(entry.batchesDone, 1);
    expect(entry.batchesTotal, 1);
    // Document order preserved: box order follows group/reading order.
    expect(entry.boxes.map((b) => b.tgt), [
      for (var i = 0; i < 5; i++) 'T-g$i',
    ]);
  });

  test('a length-ended reply keeps its complete units, asks once more for the '
      'rest, and keeps the limit cause and the source fallback', () async {
    final llm = FakeLlmService(
      (_) => '[{"ids":["g0"],"t":"complete"},{"ids":["g1"],"t":"cut',
      finishReason: FinishReason.length,
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: documentWithGroups(2), llm: llm),
    );
    addTearDown(container.dispose);
    final controller = container.read(translateControllerProvider.notifier);
    await controller.setImage('img-initial', attachmentId);
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .first;
    expect(entry.phase, TranslatePhase.done);
    expect(entry.batchesFailed, 1);
    expect(entry.outputLimitReached, isTrue);
    expect(entry.error, isNull);
    // The complete unit is kept (review 2026-11-23); the cut line was
    // asked for once more, alone, and still keeps its source text.
    expect(entry.boxes.map((b) => b.tgt), ['complete']);
    expect(llm.payloads, hasLength(2));
    expect(idsOf(llm.payloads.last), ['g1']);
    expect(ImageEntry.fromJson(entry.toJson()).outputLimitReached, isTrue);
    // No cutoff batch is cached as a success: an unchanged retry dispatches it.
    await controller.translateImage(entry.id);
    expect(llm.payloads, hasLength(4));
  });

  test('retry sends only failed batches and reuses OCR', () async {
    var count = 0;
    final llm = FakeLlmService((payload) {
      if (++count == 2) throw const LlmError(LlmErrorKind.server, 'retry me');
      return jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: documentWithGroups(90), llm: llm),
    );
    addTearDown(container.dispose);
    final controller = container.read(translateControllerProvider.notifier);
    await controller.setImage('img-initial', attachmentId);
    expect(count, 3);
    await controller.translateImage('img-initial');
    expect(count, 4);
    expect(idsOf(llm.payloads.last), [for (var i = 40; i < 80; i++) 'g$i']);
    expect(
      container
          .read(translateControllerProvider)
          .imageEntries
          .first
          .batchesFailed,
      0,
    );
  });

  test(
    'cloud batches start three requests before awaiting any response',
    () async {
      final gate = Completer<String>();
      var active = 0;
      final llm = _RoutedLlmService((payload) async {
        active++;
        await gate.future;
        return jsonEncode([
          for (final id in idsOf(payload))
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]);
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(90), llm: llm),
      );
      addTearDown(container.dispose);
      await container
          .read(providerRepoProvider)
          .upsertProvider(
            const entities.Provider(
              id: 'p1',
              name: 'Cloud',
              kind: ProviderKind.openai,
              baseUrl: 'https://example.com',
              keyRef: 'test',
            ),
          );
      final operation = container
          .read(translateControllerProvider.notifier)
          .setImage('img-initial', attachmentId);
      for (var turn = 0; turn < 30 && active < 3; turn++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(active, 3);
      gate.complete('ready');
      await operation;
      expect(
        container
            .read(translateControllerProvider)
            .imageEntries
            .first
            .boxes
            .length,
        90,
      );
    },
  );

  test('a large image is split into multiple bounded batches, translated '
      'sequentially, and reassembled in original order', () async {
    // 90 single-line groups forces 3 batches at the default 40-group cap.
    final document = documentWithGroups(90);
    final llm = FakeLlmService((payload) {
      final ids = idsOf(payload);
      return jsonEncode([
        for (final id in ids)
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    // Multiple sequential requests, not one.
    expect(llm.payloads.length, greaterThan(1));
    // Every request stayed within the group-count bound.
    for (final payload in llm.payloads) {
      expect(idsOf(payload).length, lessThanOrEqualTo(40));
    }
    // Concatenating all requests' ids reproduces the full, ordered id list.
    final allIds = llm.payloads.expand(idsOf).toList();
    expect(allIds, [for (var i = 0; i < 90; i++) 'g$i']);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');
    expect(entry.phase, TranslatePhase.done);
    expect(entry.batchesDone, entry.batchesTotal);
    expect(entry.batchesTotal, llm.payloads.length);
    // Every group translated, and layout/order preserved end to end.
    expect(entry.boxes.map((b) => b.tgt), [
      for (var i = 0; i < 90; i++) 'T-g$i',
    ]);
  });

  test(
    'a batch whose request throws is isolated: it falls back to its own '
    'source text, but every other batch still translates and order is kept',
    () async {
      final document = documentWithGroups(90); // 3 batches of ~40/40/10.
      var call = 0;
      final llm = FakeLlmService((payload) {
        call++;
        if (call == 2) {
          // The middle batch's request fails outright.
          throw const LlmError(LlmErrorKind.server, 'boom');
        }
        final ids = idsOf(payload);
        return jsonEncode([
          for (final id in ids)
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]);
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: document, llm: llm),
      );
      addTearDown(container.dispose);

      await container
          .read(translateControllerProvider.notifier)
          .setImage('img-initial', attachmentId);

      final entry = container
          .read(translateControllerProvider)
          .imageEntries
          .firstWhere((e) => e.id == 'img-initial');
      // The whole image still completes — one batch's failure does not abort
      // the others.
      expect(entry.phase, TranslatePhase.done);
      expect(entry.batchesDone, entry.batchesTotal);
      expect(
        call,
        3,
      ); // all 3 batches were attempted despite the middle one throwing.

      // Group ids g0..g39 → batch 1, g40..g79 → batch 2 (the one that threw),
      // g80..g89 → batch 3, given the default maxGroups=40 on 90 groups.
      final failedIds = [for (var i = 40; i < 80; i++) 'g$i'];
      final okIds = [
        for (var i = 0; i < 40; i++) 'g$i',
        for (var i = 80; i < 90; i++) 'g$i',
      ];

      final byId = {for (final b in entry.boxes) b.src.split(' ').last: b};
      // Boxes only exist where src != tgt; a fallback batch keeps src == tgt
      // so those groups produce NO box (they're filtered out as "unchanged").
      for (final id in failedIds) {
        final num = id.substring(1);
        expect(
          byId.containsKey(num),
          isFalse,
          reason: 'group $id fell back to its own source and produced no box',
        );
      }
      for (final id in okIds) {
        final num = id.substring(1);
        expect(
          byId.containsKey(num),
          isTrue,
          reason: 'group $id should translate',
        );
        expect(byId[num]!.tgt, 'T-$id');
      }

      // Order preserved across the boxes that DID translate.
      final translatedNums = entry.boxes
          .map((b) => int.parse(b.src.split(' ').last))
          .toList();
      expect(translatedNums, List.of(translatedNums)..sort());
    },
  );

  test('starting a second image translation does not cancel a first one that '
      'is still in flight — each image owns its own operation', () async {
    // Two entries, each a single-batch image. The first request never
    // resolves until we let it, simulating image A still being translated
    // when the user picks image B. A cloud provider: a local one takes one
    // request at a time, so B would wait for A (review 2026-11-23).
    await cloudModel();
    final documentA = documentWithGroups(3);
    final documentB = documentWithGroups(2);
    final gateA = Completer<String>();
    final requestedA = Completer<void>();
    var callsForA = 0;
    var callsForB = 0;

    // The fake OCR service is per-entry via attachmentId in this test, so we
    // route by which document's group ids appear in the payload.
    final llm = _RoutedLlmService((payload) {
      final ids = idsOf(payload).toSet();
      final isA = ids.contains('g0') && ids.length == 3;
      if (isA) {
        callsForA++;
        requestedA.complete();
        return gateA.future;
      }
      callsForB++;
      return Future.value(
        jsonEncode([
          for (final id in ids)
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]),
      );
    });

    // Two attachments so setImage can target two distinct entries.
    final bytesA = Uint8List.fromList([1, 2, 3]);
    final attachmentA = await attachments.save(
      bytes: bytesA,
      mime: 'image/png',
    );
    final bytesB = Uint8List.fromList([4, 5, 6]);
    final attachmentB = await attachments.save(
      bytes: bytesB,
      mime: 'image/png',
    );

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(attachments),
        ocrServiceProvider.overrideWithValue(
          _RoutedOcrService({bytesA.first: documentA, bytesB.first: documentB}),
        ),
        llmServiceProvider.overrideWithValue(llm),
        translateModelRefProvider.overrideWith(_FixedModelRefNotifier.new),
        translateTargetProvider.overrideWith(_FixedTargetNotifier.new),
      ],
    );
    addTearDown(container.dispose);

    final ctl = container.read(translateControllerProvider.notifier);
    // Seed two empty image entries so setImage has somewhere to write —
    // the default state starts with a single 'img-initial' card.
    ctl.state = ctl.state.copyWith(
      imageEntries: const [
        ImageEntry(id: 'img-a'),
        ImageEntry(id: 'img-b'),
      ],
    );

    // Image A starts translating and parks mid-request (gateA unresolved).
    final runningA = ctl.setImage('img-a', attachmentA);
    await requestedA.future;
    expect(callsForA, 1);

    // The user picks image B before A finishes.
    await ctl.setImage('img-b', attachmentB);

    // B must have completed normally.
    final entryB = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-b');
    expect(callsForB, 1);
    expect(
      entryB.phase,
      TranslatePhase.done,
      reason: 'image B must finish even though A was still in flight',
    );

    // Now let A's request resolve.
    gateA.complete(
      jsonEncode([
        {
          'ids': ['g0'],
          't': 'T-g0',
        },
        {
          'ids': ['g1'],
          't': 'T-g1',
        },
        {
          'ids': ['g2'],
          't': 'T-g2',
        },
      ]),
    );
    await runningA;

    final entryA = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-a');
    expect(
      entryA.phase,
      TranslatePhase.done,
      reason:
          'image A must still complete successfully — starting B must not '
          'have cancelled A\'s in-flight request nor left it stuck working',
    );
    expect(entryA.boxes, isNotEmpty);
  });

  test('a batch whose request throws marks the image as a partial failure '
      'instead of silently reporting success', () async {
    final document = documentWithGroups(90); // 3 batches of ~40/40/10.
    var call = 0;
    final llm = FakeLlmService((payload) {
      call++;
      if (call == 2) {
        throw const LlmError(LlmErrorKind.server, 'boom');
      }
      final ids = idsOf(payload);
      return jsonEncode([
        for (final id in ids)
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');

    // The image still finishes (existing isolation behaviour)...
    expect(entry.phase, TranslatePhase.done);
    // ...but it must be explicitly marked as a PARTIAL failure, not
    // silently presented as a full, uneventful success.
    expect(
      entry.batchesFailed,
      greaterThan(0),
      reason:
          'a batch that threw must be recorded as a failure so the UI can '
          'surface it and offer a retry, rather than reporting done with '
          'nothing indicating a region was skipped',
    );
  });

  test('a fully successful image reports zero failed batches', () async {
    final document = documentWithGroups(90);
    final llm = FakeLlmService((payload) {
      final ids = idsOf(payload);
      return jsonEncode([
        for (final id in ids)
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');
    expect(entry.batchesFailed, 0);
  });

  test('a batch whose reply is malformed JSON (not a thrown request error) is '
      'still counted as a failed batch', () async {
    final document = documentWithGroups(3);
    final llm = FakeLlmService((_) => 'not valid json at all {[');
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');

    // The request succeeded (no throw) but produced nothing usable — this
    // must NOT read as an uneventful success.
    expect(entry.phase, TranslatePhase.done);
    expect(
      entry.batchesFailed,
      greaterThan(0),
      reason:
          'a reply that parses to nothing usable must count as a failed '
          'batch even though the request itself never threw',
    );
    // Every group kept its own source text.
    expect(entry.boxes, isEmpty);
  });

  test(
    'a batch whose reply omits every id is counted as a failed batch',
    () async {
      final document = documentWithGroups(3);
      final llm = FakeLlmService(
        (_) => jsonEncode([
          {'t': 'orphan translation with no id'},
        ]),
      );
      final container = ProviderContainer(
        overrides: baseOverrides(document: document, llm: llm),
      );
      addTearDown(container.dispose);

      await container
          .read(translateControllerProvider.notifier)
          .setImage('img-initial', attachmentId);

      final entry = container
          .read(translateControllerProvider)
          .imageEntries
          .firstWhere((e) => e.id == 'img-initial');

      expect(entry.phase, TranslatePhase.done);
      expect(
        entry.batchesFailed,
        greaterThan(0),
        reason:
            'a reply with no id on any element answers nothing — that is a '
            'failed batch, not a quiet success',
      );
      expect(entry.boxes, isEmpty);
    },
  );

  test('a batch whose reply answers every id with a blank translation is '
      'counted as a failed batch', () async {
    final document = documentWithGroups(3);
    final llm = FakeLlmService((payload) {
      final ids = idsOf(payload);
      return jsonEncode([
        for (final id in ids)
          {
            'ids': [id],
            't': '   ',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');

    expect(entry.phase, TranslatePhase.done);
    expect(
      entry.batchesFailed,
      greaterThan(0),
      reason:
          'every id answered with a blank string is a reply that '
          'translated nothing — a failed batch, not a silent success',
    );
    expect(entry.boxes, isEmpty);
  });

  // Review 2026-11-23 (default 2): lines a reply leaves out are asked for
  // once more; still missing, they keep their source text and count as an
  // untranslated section, which Retry sends again.
  test('lines a reply leaves out are asked for once more; still missing, '
      'they count as a section left untranslated', () async {
    final document = documentWithGroups(3);
    final llm = FakeLlmService(
      (_) => jsonEncode([
        {
          'ids': ['g0'],
          't': 'T-g0',
        },
        {
          'ids': ['g1'],
          't': 'T-g1',
        },
        // g2 omitted, every time.
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');

    expect(entry.phase, TranslatePhase.done);
    expect(entry.batchesFailed, 1);
    expect(entry.boxes, hasLength(2));
    expect(llm.payloads, hasLength(2));
    expect(idsOf(llm.payloads.last), ['g2']);
  });

  // REG-309 line 7: a batch told only in part is not cached, so one other
  // batch's error made the whole picture an error, its told units dropped.
  test('a batch that errors while another is told only in part: the picture '
      'is done with the told units, both sections counted and the cause '
      'shown', () async {
    final document = documentWithGroups(45); // Two batches.
    final llm = FakeLlmService((payload) {
      final ids = idsOf(payload);
      if (ids.contains('g0')) {
        throw const LlmError(LlmErrorKind.timeout, 'timed out');
      }
      // All but the last line, also when asked again.
      return jsonEncode([
        for (final id in ids.take(ids.length - 1))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');
    expect(entry.phase, TranslatePhase.done);
    expect(entry.error, isNull);
    expect(entry.boxes, isNotEmpty);
    expect(entry.boxes.map((b) => b.tgt), everyElement(startsWith('T-g')));
    expect(entry.batchesFailed, 2);
    expect(entry.batchCause, isNotNull);
    expect(entry.resultText, isNotEmpty);
  });

  // TR-41 line 9: the overlay keeps each unit's pixel analysis across a
  // run's drawings by box identity, while the obstacles are the same list;
  // the run's end published new, equal ones, so it analysed every unit
  // again for a drawing identical to the last batch's.
  test('the run ends with the boxes and obstacles its batches drew, the same '
      'objects', () async {
    final document = documentWithGroups(45); // Two batches.
    final llm = FakeLlmService(
      (payload) => jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);
    final drawn = <OcrBox>{};
    final obstaclesDrawn = <List<List<double>>>[];
    container.listen(translateControllerProvider, (_, next) {
      final entry = next.imageEntries.firstWhere((e) => e.id == 'img-initial');
      if (entry.phase != TranslatePhase.working) return;
      drawn.addAll(entry.boxes);
      if (entry.obstacles.isNotEmpty &&
          !obstaclesDrawn.any((o) => identical(o, entry.obstacles))) {
        obstaclesDrawn.add(entry.obstacles);
      }
    });

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == 'img-initial');
    expect(entry.phase, TranslatePhase.done);
    expect(entry.boxes, hasLength(45));
    expect(
      entry.boxes.every((box) => drawn.any((d) => identical(d, box))),
      isTrue,
      reason: 'every box the run ends with was drawn while it ran',
    );
    // In reading order, as the run's result lists them.
    expect(entry.boxes.map((b) => b.tgt), [
      for (var i = 0; i < 45; i++) 'T-g$i',
    ]);
    expect(obstaclesDrawn, hasLength(1));
    expect(identical(entry.obstacles, obstaclesDrawn.single), isTrue);
  });

  test('the limit is reported by the reply that ended there', () async {
    final document = documentWithGroups(3);
    final llm = _SequencedLlm([
      ('[{"ids":["g0"],"t":"a"},{"ids":["g1"],"t":"b"}]', FinishReason.stop),
      ('[{"ids":["g2"],"t":"c', FinishReason.length),
    ]);
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);
    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .single;
    expect(entry.batchesFailed, 1);
    expect(entry.outputLimitReached, isTrue);
  });

  test('a line asked for again and told is no failure', () async {
    final document = documentWithGroups(3);
    final llm = FakeLlmService(
      (payload) => jsonEncode([
        for (final id in idsOf(payload))
          if (id != 'g2' || idsOf(payload).length == 1)
            {
              'ids': [id],
              't': 'T-$id',
            },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);
    final ctl = container.read(translateControllerProvider.notifier);
    await ctl.setImage('img-initial', attachmentId);
    final entry = container
        .read(translateControllerProvider)
        .imageEntries
        .single;
    expect(entry.batchesFailed, 0);
    expect(entry.boxes.map((b) => b.tgt), ['T-g0', 'T-g1', 'T-g2']);
    expect(llm.payloads, hasLength(2));
  });

  test('progress callback reports every batch as it completes', () async {
    final document = documentWithGroups(90);
    final llm = FakeLlmService((payload) {
      final ids = idsOf(payload);
      return jsonEncode([
        for (final id in ids)
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]);
    });
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm),
    );
    addTearDown(container.dispose);

    final progressSnapshots = <(int, int)>[];
    container.listen(translateControllerProvider, (prev, next) {
      final e = next.imageEntries
          .where((e) => e.id == 'img-initial')
          .firstOrNull;
      if (e != null && e.batchesTotal > 0) {
        progressSnapshots.add((e.batchesDone, e.batchesTotal));
      }
    });

    await container
        .read(translateControllerProvider.notifier)
        .setImage('img-initial', attachmentId);

    // At least one progress update landed with done == total at the end.
    expect(progressSnapshots, isNotEmpty);
    expect(progressSnapshots.last.$1, progressSnapshots.last.$2);
    // Every reported "done" is monotonically non-decreasing.
    for (var i = 1; i < progressSnapshots.length; i++) {
      expect(
        progressSnapshots[i].$1,
        greaterThanOrEqualTo(progressSnapshots[i - 1].$1),
      );
    }
  });

  test(
    'Stop signals one image OCR cancellation without cancelling a parallel card',
    () async {
      final document = documentWithGroups(2);
      final ocr = _GatedOcrService(document);
      final llm = FakeLlmService(
        (payload) => jsonEncode([
          for (final id in idsOf(payload))
            {
              'ids': [id],
              't': 'translated-$id',
            },
        ]),
      );
      final container = ProviderContainer(
        overrides: baseOverrides(document: document, llm: llm, ocr: ocr),
      );
      addTearDown(container.dispose);
      addTearDown(ocr.started.close);
      final controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      var ready = ocr.started.stream.first;
      final first = controller.setImage('img-initial', attachmentId);
      await ready;
      controller.addImageEntry();
      final secondId = container
          .read(translateControllerProvider)
          .imageEntries
          .last
          .id;
      ready = ocr.started.stream.first;
      final second = controller.setImage(secondId, attachmentId);
      await ready;
      controller.cancelImage('img-initial');
      await pumpEventQueue();
      expect(ocr.runs.first.cancelled, isTrue);
      expect(ocr.runs.last.cancelled, isFalse);
      for (final run in ocr.runs) {
        run.result.complete(document);
      }
      await Future.wait([first, second]);
      final entries = container.read(translateControllerProvider).imageEntries;
      expect(entries.first.phase, TranslatePhase.idle);
      expect(entries.first.boxes, isEmpty);
      expect(entries.last.phase, TranslatePhase.done);
      expect(entries.last.boxes.length, 2);
      expect(llm.payloads.length, 1);
    },
  );

  test(
    'disposing image owner signals OCR cancellation and discards its late document',
    () async {
      final document = documentWithGroups(2);
      final ocr = _GatedOcrService(document);
      final llm = FakeLlmService((_) => '[]');
      final container = ProviderContainer(
        overrides: baseOverrides(document: document, llm: llm, ocr: ocr),
      );
      addTearDown(container.dispose);
      addTearDown(ocr.started.close);
      final controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      final ready = ocr.started.stream.first;
      final run = controller.setImage('img-initial', attachmentId);
      await ready;
      container.dispose();
      await pumpEventQueue();
      expect(ocr.runs.single.cancelled, isTrue);
      ocr.runs.single.result.complete(document);
      await run;
      expect(llm.payloads, isEmpty);
    },
  );

  // Owner, 2026-11-23: translating a picture again never loses the
  // translation it had, whatever ends the run.
  group('a translated picture translated again', () {
    /// A reply telling [ids], each a unit of its own.
    String told(Iterable<String> ids) => jsonEncode([
      for (final id in ids)
        {
          'ids': [id],
          't': 'T-$id',
        },
    ]);

    String reply(String payload) => told(idsOf(payload));

    Future<ImageEntry> entryOf(
      ProviderContainer c, [
      String id = 'img-initial',
    ]) async => c
        .read(translateControllerProvider)
        .imageEntries
        .firstWhere((e) => e.id == id);

    Future<List<ImageEntry>> saved(ProviderContainer c) async =>
        parseImageHistoryJson(
          (await c
              .read(settingsRepoProvider)
              .getString('translate.imageHistory'))!,
        );

    test(
      'stopped, it keeps its translation; saved meanwhile, history keeps it too',
      () async {
        // In the cloud: a local model would answer the other picture only
        // after this one (review 2026-11-23).
        await cloudModel();
        var hold = false;
        final llm = _GatedLlm(reply);
        final container = ProviderContainer(
          overrides: baseOverrides(document: documentWithGroups(1), llm: llm),
        );
        addTearDown(container.dispose);
        final ctl = container.read(translateControllerProvider.notifier);
        final first = ctl.setImage('img-initial', attachmentId);
        await llm.asked.stream.first;
        llm.gates.last.complete();
        await first;
        final done = await entryOf(container);
        expect(done.phase, TranslatePhase.done);
        expect(done.boxes.map((b) => b.tgt), ['T-g0']);

        // Retry, held at the model; another picture finishes meanwhile and
        // saves the history.
        hold = true;
        final retry = ctl.translateImage('img-initial');
        await llm.asked.stream.first;
        expect((await entryOf(container)).phase, TranslatePhase.working);
        ctl.addImageEntry();
        final other = container
            .read(translateControllerProvider)
            .imageEntries
            .last
            .id;
        final second = await attachments.save(
          bytes: Uint8List.fromList([9, 9]),
          mime: 'image/png',
        );
        final otherRun = ctl.setImage(other, second);
        await llm.asked.stream.first;
        llm.gates.last.complete();
        await otherRun;
        expect(
          (await saved(
            container,
          )).firstWhere((e) => e.id == 'img-initial').boxes.map((b) => b.tgt),
          ['T-g0'],
        );

        ctl.cancelImage('img-initial');
        // The fake model ignores the cancel: let its held reply go.
        for (final gate in llm.gates) {
          if (!gate.isCompleted) gate.complete();
        }
        await retry;
        final stopped = await entryOf(container);
        expect(stopped.phase, TranslatePhase.done);
        expect(stopped.boxes.map((b) => b.tgt), ['T-g0']);
        await pumpEventQueue();
        expect(
          (await saved(
            container,
          )).firstWhere((e) => e.id == 'img-initial').boxes.map((b) => b.tgt),
          ['T-g0'],
        );
        expect(hold, isTrue);
      },
    );

    test('a Retry that fails keeps the translation and says why', () async {
      var fail = false;
      final llm = FakeLlmService((payload) {
        if (fail) throw const LlmError(LlmErrorKind.network, 'offline');
        return reply(payload);
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(1), llm: llm),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      fail = true;
      await ctl.translateImage('img-initial');
      final entry = await entryOf(container);
      expect(entry.phase, TranslatePhase.done);
      expect(entry.boxes.map((b) => b.tgt), ['T-g0']);
      expect(entry.error, isNotNull);
      await pumpEventQueue();
      expect((await saved(container)).single.boxes.map((b) => b.tgt), ['T-g0']);
    });

    test(
      'translated whole, it is asked again; partly failed, only its failed batches',
      () async {
        var failSecond = true;
        final llm = FakeLlmService((payload) {
          if (failSecond && idsOf(payload).contains('g40')) {
            throw const LlmError(LlmErrorKind.network, 'offline');
          }
          return reply(payload);
        });
        final container = ProviderContainer(
          overrides: baseOverrides(document: documentWithGroups(41), llm: llm),
        );
        addTearDown(container.dispose);
        final ctl = container.read(translateControllerProvider.notifier);
        await ctl.setImage('img-initial', attachmentId);
        expect((await entryOf(container)).batchesFailed, 1);
        expect(llm.payloads, hasLength(2));

        failSecond = false;
        await ctl.translateImage('img-initial');
        expect((await entryOf(container)).batchesFailed, 0);
        expect(llm.payloads, hasLength(3), reason: 'only the failed batch');

        await ctl.translateImage('img-initial');
        expect(llm.payloads, hasLength(5), reason: 'translated afresh');
        expect((await entryOf(container)).boxes, hasLength(41));
      },
    );

    // TR-53: a Retry of a partly translated picture whose requests failed
    // ended with less translation than it had, saved so. An error every
    // batch would get (here the key) stopped the run before the batches
    // kept from the first run were taken, and a section told in part went
    // back to the original.
    test('a Retry refused by the provider keeps every section it had, told '
        'whole or in part (local model, one request at a time)', () async {
      var round = 1;
      final llm = FakeLlmService((payload) {
        final ids = idsOf(payload);
        if (round == 2) {
          throw const LlmError(
            LlmErrorKind.authInvalid,
            'bad key',
            httpStatus: 401,
          );
        }
        if (ids.contains('g0')) {
          throw const LlmError(LlmErrorKind.server, 'down', httpStatus: 500);
        }
        // The second batch is told all but g79, also when asked again.
        return told(ids.where((id) => id != 'g79'));
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(120), llm: llm),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      final first = await entryOf(container);
      expect(first.batchesFailed, 2);
      expect(first.boxes, hasLength(79));

      round = 2;
      final asked = llm.payloads.length;
      await ctl.translateImage('img-initial');
      final retried = await entryOf(container);
      expect(llm.payloads.length - asked, 1, reason: 'the key stops the rest');
      expect(retried.phase, TranslatePhase.done);
      expect(
        [for (final b in retried.boxes) b.tgt],
        [for (final b in first.boxes) b.tgt],
      );
      expect(retried.batchesFailed, 2);
      expect(retried.batchCause, contains('API key'));
      await pumpEventQueue();
      expect((await saved(container)).single.boxes.map((b) => b.tgt), [
        for (final b in first.boxes) b.tgt,
      ]);
    });

    test('a Retry offline keeps the lines a section told in part', () async {
      var offline = false;
      final llm = FakeLlmService((payload) {
        if (offline) throw const LlmError(LlmErrorKind.network, 'offline');
        final ids = idsOf(payload);
        // The second batch is told all but g44, also when asked again.
        return told(ids.where((id) => id != 'g44'));
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(45), llm: llm),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      final first = await entryOf(container);
      expect(first.boxes, hasLength(44));
      expect(first.batchesFailed, 1);

      offline = true;
      await ctl.translateImage('img-initial');
      final retried = await entryOf(container);
      expect(retried.phase, TranslatePhase.done);
      expect(
        [for (final b in retried.boxes) b.tgt],
        [for (final b in first.boxes) b.tgt],
      );
      expect(retried.batchesFailed, 1);
      await pumpEventQueue();
      expect((await saved(container)).single.boxes, hasLength(44));
    });

    test('a Retry that tells a section told in part only what it left out '
        'completes it', () async {
      var round = 1;
      final llm = FakeLlmService((payload) {
        if (round == 3) throw const LlmError(LlmErrorKind.network, 'offline');
        // The first run never tells g44; the Retry tells only g44.
        return told(
          idsOf(payload).where((id) => round == 1 ? id != 'g44' : id == 'g44'),
        );
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(45), llm: llm),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      expect((await entryOf(container)).boxes, hasLength(44));

      round = 2;
      await ctl.translateImage('img-initial');
      final retried = await entryOf(container);
      expect(retried.batchesFailed, 0);
      final whole = [for (var i = 0; i < 45; i++) 'T-g$i'];
      expect([for (final b in retried.boxes) b.tgt], whole);

      // Translated whole, it is translated afresh: nothing of an earlier
      // run stands in for a request that fails, and the run's error shows
      // under the translation it had.
      round = 3;
      await ctl.translateImage('img-initial');
      final again = await entryOf(container);
      expect([for (final b in again.boxes) b.tgt], whole);
      expect(again.batchesFailed, 0);
      expect(again.error, isNotNull);
    });

    test('a Retry refused after the model\'s limits changed keeps the '
        'translation, its error under it', () async {
      await cloudModel();
      var round = 1;
      final llm = FakeLlmService((payload) {
        if (round == 2) {
          throw const LlmError(
            LlmErrorKind.authInvalid,
            'bad key',
            httpStatus: 401,
          );
        }
        if (idsOf(payload).contains('g40')) {
          throw const LlmError(LlmErrorKind.server, 'down', httpStatus: 500);
        }
        return reply(payload);
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(60), llm: llm),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      final first = await entryOf(container);
      expect(first.boxes, hasLength(40));

      // Batched anew: the batch kept from the first run fits none.
      await cloudModel(contextWindow: 4096);
      container.invalidate(providersControllerProvider);
      round = 2;
      await ctl.translateImage('img-initial');
      final retried = await entryOf(container);
      expect(retried.phase, TranslatePhase.done);
      expect(
        [for (final b in retried.boxes) b.tgt],
        [for (final b in first.boxes) b.tgt],
      );
      expect(retried.error, contains('API key'));
      await pumpEventQueue();
      expect((await saved(container)).single.boxes, hasLength(40));
    });

    test('a section told in part stands in only for its own lines: after '
        'the model\'s limits changed, each line is drawn once', () async {
      await cloudModel();
      var round = 1;
      final llm = FakeLlmService((payload) {
        final ids = idsOf(payload);
        // The first run's second batch is told all but g59.
        return told(ids.where((id) => round == 2 || id != 'g59'));
      });
      final container = ProviderContainer(
        overrides: baseOverrides(document: documentWithGroups(60), llm: llm),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      expect((await entryOf(container)).boxes, hasLength(59));

      // Batched anew (26, 26 and 8 lines): the lines told in part fall
      // across two batches.
      await cloudModel(contextWindow: 4096);
      container.invalidate(providersControllerProvider);
      round = 2;
      await ctl.translateImage('img-initial');
      final retried = await entryOf(container);
      expect(retried.batchesFailed, 0);
      expect(
        [for (final b in retried.boxes) b.src],
        [for (var i = 0; i < 60; i++) 'Text $i'],
      );
    });

    for (final translated in [false, true]) {
      test('deleted mid-run and brought back by Undo, it is as before the run '
          '(${translated ? 'translated' : 'new'})', () async {
        final llm = _GatedLlm(reply);
        final container = ProviderContainer(
          overrides: baseOverrides(document: documentWithGroups(81), llm: llm),
        );
        addTearDown(container.dispose);
        final ctl = container.read(translateControllerProvider.notifier);
        if (translated) {
          final first = ctl.setImage('img-initial', attachmentId);
          for (var i = 0; i < 3; i++) {
            await llm.asked.stream.first;
            llm.gates.last.complete();
          }
          await first;
          expect((await entryOf(container)).boxes, hasLength(81));
        }
        final run = translated
            ? ctl.translateImage('img-initial')
            : ctl.setImage('img-initial', attachmentId);
        await llm.asked.stream.first;
        // The first batch arrives, the rest wait.
        llm.gates.last.complete();
        await pumpEventQueue();
        expect((await entryOf(container)).phase, TranslatePhase.working);
        ctl.deleteImageEntry('img-initial');
        // The fake model ignores the cancel: let its held replies go.
        for (var i = 0; i < 6; i++) {
          for (final gate in llm.gates) {
            if (!gate.isCompleted) gate.complete();
          }
          await pumpEventQueue();
        }
        await run;
        await pumpEventQueue();
        container
            .read(notificationServiceProvider.notifier)
            .pendingToast!
            .action!
            .onPressed();
        await pumpEventQueue();
        final back = await entryOf(container);
        if (translated) {
          expect(back.phase, TranslatePhase.done);
          expect(back.boxes, hasLength(81));
        } else {
          expect(back.phase, TranslatePhase.idle);
          expect(back.boxes, isEmpty);
        }
      });
    }

    // TR-43: a picture translated in an earlier launch keeps its
    // translation the same ways, whatever ends its Retry.
    group('in an earlier launch', () {
      late _SwitchableOcrService ocr;
      late _SwitchableLlm llm;

      /// The picture translated and saved, then Translate in a new launch
      /// on the same database, its history read.
      Future<ProviderContainer> relaunched() async {
        await cloudModel();
        ocr = _SwitchableOcrService(documentWithGroups(1));
        llm = _SwitchableLlm(reply);
        addTearDown(llm.asked.close);
        final first = ProviderContainer(
          overrides: baseOverrides(document: ocr.document, llm: llm, ocr: ocr),
        );
        await first
            .read(translateControllerProvider.notifier)
            .setImage('img-initial', attachmentId);
        await pumpEventQueue();
        expect((await saved(first)).single.boxes.map((b) => b.tgt), ['T-g0']);
        first.dispose();
        final second = ProviderContainer(
          overrides: baseOverrides(document: ocr.document, llm: llm, ocr: ocr),
        );
        addTearDown(second.dispose);
        // Listened, as Translate's page does, so what it listens to is live.
        second.listen(translateControllerProvider, (_, _) {});
        for (var i = 0; i < 200; i++) {
          if (second
              .read(translateControllerProvider)
              .imageEntries
              .any((e) => e.id == 'img-initial' && e.attachmentId != null)) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final restored = await entryOf(second);
        expect(restored.boxes.map((b) => b.tgt), ['T-g0']);
        return second;
      }

      /// Another picture translated in [c], which saves the image history.
      Future<void> savedByAnotherPicture(ProviderContainer c) async {
        final ctl = c.read(translateControllerProvider.notifier)
          ..addImageEntry();
        final other = c.read(translateControllerProvider).imageEntries.last.id;
        final bytes = await attachments.save(
          bytes: Uint8List.fromList([7, 7]),
          mime: 'image/png',
        );
        final run = ctl.setImage(other, bytes);
        if (llm.gated) {
          await llm.asked.stream.first;
          llm.gates.last.complete();
        }
        await run;
        await pumpEventQueue();
      }

      Future<List<String>> savedFirst(ProviderContainer c) async => [
        for (final b in (await saved(
          c,
        )).firstWhere((e) => e.id == 'img-initial').boxes)
          b.tgt,
      ];

      test('a Retry that fails keeps it, shown and saved', () async {
        final c = await relaunched();
        llm.fail = true;
        await c
            .read(translateControllerProvider.notifier)
            .translateImage('img-initial');
        final entry = await entryOf(c);
        expect(entry.boxes.map((b) => b.tgt), ['T-g0']);
        expect(entry.error, isNotNull);
        llm.fail = false;
        await savedByAnotherPicture(c);
        expect(await savedFirst(c), ['T-g0']);
      });

      test('a Retry that finds PP-OCRv6 missing keeps it; its error and '
          'notice go once the model is ready', () async {
        final c = await relaunched();
        ocr.state = const ModelReadinessState.missing();
        c.invalidate(ocrInstallReadinessProvider);
        await pumpEventQueue();
        await c
            .read(translateControllerProvider.notifier)
            .translateImage('img-initial');
        var entry = await entryOf(c);
        expect(entry.boxes.map((b) => b.tgt), ['T-g0']);
        expect(entry.ocrReadiness?.readiness, ModelReadiness.missing);
        expect(entry.error, isNotNull);

        ocr.state = const ModelReadinessState.ready();
        c.invalidate(ocrInstallReadinessProvider);
        await pumpEventQueue();
        entry = await entryOf(c);
        expect(entry.boxes.map((b) => b.tgt), ['T-g0']);
        expect(entry.ocrReadiness, isNull);
        expect(entry.error, isNull);
      });

      test('a Retry saved mid-run, then stopped, keeps it, shown and '
          'saved', () async {
        final c = await relaunched();
        llm.gated = true;
        final ctl = c.read(translateControllerProvider.notifier);
        final retry = ctl.translateImage('img-initial');
        await llm.asked.stream.first;
        expect((await entryOf(c)).phase, TranslatePhase.working);
        await savedByAnotherPicture(c);
        expect(await savedFirst(c), ['T-g0'], reason: 'saved mid-run');

        ctl.cancelImage('img-initial');
        // The fake model ignores the cancel: let its held reply go.
        for (final gate in llm.gates) {
          if (!gate.isCompleted) gate.complete();
        }
        await retry;
        await pumpEventQueue();
        expect((await entryOf(c)).boxes.map((b) => b.tgt), ['T-g0']);
        expect(await savedFirst(c), ['T-g0']);
      });

      test('a Retry whose on-device model is deleted mid-read keeps it, '
          'with no error', () async {
        final c = await relaunched();
        ocr.readError = const OcrWorkerDisposedException();
        await c
            .read(translateControllerProvider.notifier)
            .translateImage('img-initial');
        await pumpEventQueue();
        final entry = await entryOf(c);
        expect(entry.boxes.map((b) => b.tgt), ['T-g0']);
        expect(entry.error, isNull);
        expect(await savedFirst(c), ['T-g0']);
      });

      test('a picture saved with no translation comes back idle', () async {
        final c = await relaunched();
        final ctl = c.read(translateControllerProvider.notifier)
          ..addImageEntry();
        final other = c.read(translateControllerProvider).imageEntries.last.id;
        llm.fail = true;
        final bytes = await attachments.save(
          bytes: Uint8List.fromList([8, 8]),
          mime: 'image/png',
        );
        await ctl.setImage(other, bytes);
        await pumpEventQueue();
        c.dispose();
        final third = ProviderContainer(
          overrides: baseOverrides(document: ocr.document, llm: llm, ocr: ocr),
        );
        addTearDown(third.dispose);
        third.read(translateControllerProvider);
        for (var i = 0; i < 200; i++) {
          if (third
              .read(translateControllerProvider)
              .imageEntries
              .any((e) => e.id == other && e.attachmentId != null)) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect((await entryOf(third, other)).phase, TranslatePhase.idle);
        expect((await entryOf(third)).phase, TranslatePhase.done);
      });
    });
  });

  // Review 2026-11-23: setting a picture wrote the state after awaiting
  // the attachment store, even when Translate had gone meanwhile.
  test('a picture set as Translate goes is dropped quietly', () async {
    final held = _HeldStore(db);
    attachments = held;
    final container = ProviderContainer(
      overrides: baseOverrides(
        document: documentWithGroups(1),
        llm: FakeLlmService((_) => '[]'),
      ),
    );
    final ctl = container.read(translateControllerProvider.notifier);
    final errors = <Object>[];
    final settled = Completer<void>();
    void settle() {
      if (!settled.isCompleted) settled.complete();
    }

    runZonedGuarded(
      () {
        ctl
            .setImage('img-initial', attachmentId)
            .then(
              (_) => settle(),
              onError: (Object e) {
                errors.add(e);
                settle();
              },
            );
      },
      (e, _) {
        errors.add(e);
        settle();
      },
    );
    await pumpEventQueue();
    container.dispose();
    held.release.complete();
    await settled.future.timeout(const Duration(seconds: 5));
    await pumpEventQueue();
    expect(errors, isEmpty);
  });

  test(
    'a source changed to or from Korean reads the picture again for it',
    () async {
      final document = documentWithGroups(1);
      final ocr = FakeOcrService(document);
      final llm = FakeLlmService(
        (payload) => jsonEncode([
          for (final id in idsOf(payload))
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]),
      );
      final container = ProviderContainer(
        overrides: baseOverrides(document: document, llm: llm, ocr: ocr),
      );
      addTearDown(container.dispose);
      final ctl = container.read(translateControllerProvider.notifier);
      await ctl.setImage('img-initial', attachmentId);
      await ctl.translateImage('img-initial');
      expect(ocr.scripts, [
        OcrScript.auto,
      ], reason: 'the same script reuses OCR');
      ctl.setSource(TranslateLang.ko);
      await ctl.translateImage('img-initial');
      ctl.setSource(TranslateLang.en);
      await ctl.translateImage('img-initial');
      expect(ocr.scripts, [OcrScript.auto, OcrScript.korean, OcrScript.auto]);
    },
  );

  test('a run keeps the source language it started with', () async {
    final document = documentWithGroups(1);
    final ocr = _GatedOcrService(document);
    final llm = FakeLlmService(
      (payload) => jsonEncode([
        for (final id in idsOf(payload))
          {
            'ids': [id],
            't': 'T-$id',
          },
      ]),
    );
    final container = ProviderContainer(
      overrides: baseOverrides(document: document, llm: llm, ocr: ocr),
    );
    addTearDown(container.dispose);
    final ctl = container.read(translateControllerProvider.notifier);
    ctl.setSource(TranslateLang.en);
    final run = ctl.setImage('img-initial', attachmentId);
    await ocr.started.stream.first;
    ctl.setSource(TranslateLang.ja);
    ocr.runs.single.result.complete(document);
    await run;
    final system = llm.requests.single.messages.map((m) => m.text).join('\n');
    expect(system, contains('The source text is in English.'));
    expect(system, isNot(contains('Japanese')));
  });

  // DRAW-48 A (owner, 2026-11-30): on a phone, an image being translated
  // keeps Buddy running in the background, counted with Chat's and the
  // Workshop's replies; when the OS's time runs out it stops as its Stop
  // leaves it.
  group('an image being translated in the background', () {
    withBackground(
      _Background background, {
      required OcrDocument document,
      required LlmService llm,
      OcrService? ocr,
    }) => [
      ...baseOverrides(document: document, llm: llm, ocr: ocr),
      streamBackgroundCoordinatorProvider.overrideWithValue(background),
    ];

    test('counts while it is translated, and stops counting when it is '
        'done', () async {
      final document = documentWithGroups(2);
      final ocr = _GatedOcrService(document);
      final background = _Background();
      final llm = FakeLlmService(
        (payload) => jsonEncode([
          for (final id in idsOf(payload))
            {
              'ids': [id],
              't': 'T-$id',
            },
        ]),
      );
      final container = ProviderContainer(
        overrides: withBackground(
          background,
          document: document,
          llm: llm,
          ocr: ocr,
        ),
      );
      addTearDown(container.dispose);
      addTearDown(ocr.started.close);
      final controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      final ready = ocr.started.stream.first;
      final run = controller.setImage('img-initial', attachmentId);
      await ready;
      expect(background.counts(StreamSource.translate), [1]);
      ocr.runs.single.result.complete(document);
      await run;
      expect(
        container.read(translateControllerProvider).imageEntries.single.phase,
        TranslatePhase.done,
      );
      expect(background.counts(StreamSource.translate), [1, 0]);
      expect(background.updates.map((u) => u.$1).toSet(), {
        StreamSource.translate,
      });
    });

    test('stops as its Stop leaves it when the time runs out', () async {
      final document = documentWithGroups(2);
      final ocr = _GatedOcrService(document);
      final background = _Background();
      final llm = FakeLlmService((_) => '[]');
      final container = ProviderContainer(
        overrides: withBackground(
          background,
          document: document,
          llm: llm,
          ocr: ocr,
        ),
      );
      addTearDown(container.dispose);
      addTearDown(ocr.started.close);
      final controller = container.read(translateControllerProvider.notifier);
      await pumpEventQueue();
      final ready = ocr.started.stream.first;
      final run = controller.setImage('img-initial', attachmentId);
      await ready;

      background.expire();
      await pumpEventQueue();
      expect(ocr.runs.single.cancelled, isTrue);
      final entry = container
          .read(translateControllerProvider)
          .imageEntries
          .single;
      expect(entry.phase, TranslatePhase.idle);
      expect(entry.boxes, isEmpty);
      expect(background.counts(StreamSource.translate), [1, 0]);
      ocr.runs.single.result.complete(document);
      await run;
      expect(llm.payloads, isEmpty);
      expect(
        container.read(translateControllerProvider).imageEntries.single.phase,
        TranslatePhase.idle,
      );
    });
  });
}

class _FixedModelRefNotifier extends TranslateModelRefNotifier {
  @override
  String? build() => 'p1/m1';
}

class _FixedTargetNotifier extends TranslateTargetNotifier {
  @override
  TranslateLang? build() => TranslateLang.zh;
}
