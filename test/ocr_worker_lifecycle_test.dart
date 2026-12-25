import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_frame.dart';
import 'package:buddy/services/ocr/ocr_isolate.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// The worker lifecycle inside [OcrService]: one worker per set of model files,
/// spawned once, retried after a failure, and never resurrected after teardown.
///
/// Driven through the injected [OcrWorkerSpawn] rather than a real [OcrIsolate]
/// because the interesting cases are the ones a real isolate cannot be asked
/// for: a spawn that THROWS (the engine failing to load its models), and a spawn
/// still in flight when the owning provider is disposed. The real worker also
/// links ONNX Runtime through sherpa, which on an unsupported host aborts the
/// process rather than throwing.
class _FakeWorker implements OcrWorker {
  _FakeWorker(this.label, [List<String>? events]) : _events = events ?? [];

  final List<String> _events;

  final String label;
  var disposeCalls = 0;
  var recognizeCalls = 0;

  bool get isDisposed => disposeCalls > 0;

  /// Flips to false when the test simulates a worker DYING mid-lifetime
  /// (a native crash) rather than being disposed — the two OcrService must
  /// tell apart: a live-but-reused worker keeps serving, a dead one must be
  /// replaced.
  var _killed = false;

  @override
  bool get isAlive => !isDisposed && !_killed;

  /// Every [recognize] call currently parked by [holdRecognize], waiting for
  /// either [killMidRequest] or [dispose] to settle it — mirrors what
  /// [OcrIsolate] does with its own `_pending` map on death/disposal.
  final _parked = <Completer<void>>[];

  /// Simulates the isolate exiting on its own: every request currently parked
  /// against THIS worker fails with [OcrWorkerDiedException], mirroring
  /// [OcrIsolate]'s real death handling, and [isAlive] flips false so
  /// [OcrService] must respawn rather than keep routing to this worker.
  void killMidRequest() {
    _killed = true;
    _rejectParked(const OcrWorkerDiedException());
  }

  /// Lets the oldest parked request finish.
  void releaseOne() {
    if (_parked.isNotEmpty) _parked.removeAt(0).complete();
  }

  void _rejectParked(Object error) {
    for (final c in _parked) {
      if (!c.isCompleted) c.completeError(error);
    }
    _parked.clear();
  }

  /// When set, [recognize] never completes on its own — it waits until
  /// [killMidRequest] or [dispose] settles it — so a test can assert what a
  /// pending request experiences AT THE MOMENT the worker is torn down rather
  /// than racing a result that already returned.
  var holdRecognize = false;

  @override
  Future<OcrDocument> recognizeDocument(
    OcrImageInput image, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    recognizeCalls++;
    if (holdRecognize) {
      final c = Completer<void>();
      _parked.add(c);
      await c.future;
    }
    return OcrDocument(
      width: 100,
      height: 100,
      lines: [
        OcrTextLine(
          id: 'l0',
          text: label,
          rect: const [0.1, 0.1, 0.6, 0.1],
          readingOrder: 0,
          estimatedLineHeight: 0.1,
          regionId: 'r0',
        ),
      ],
      regions: const [
        OcrLayoutRegion(
          id: 'r0',
          kind: OcrRegionKind.text,
          rect: [0.1, 0.1, 0.6, 0.1],
          lineIds: ['l0'],
          readingOrder: 0,
        ),
      ],
    );
  }

  @override
  void dispose() {
    _events.add('dispose $label');
    disposeCalls++;
    // Mirrors [OcrIsolate.dispose]: every request still in flight rejects
    // with an explicit cancellation, never an empty "nothing found" result.
    _rejectParked(const OcrWorkerDisposedException());
  }
}

/// A scriptable [OcrWorkerSpawn]: each call takes the next outcome, so a test
/// can make the first spawn fail and the second succeed, or hold a spawn open
/// while something else happens.
class _ScriptedSpawner {
  final spawned = <_FakeWorker>[];
  final _gates = <Completer<void>>[];
  var calls = 0;

  /// Every spawn start and worker dispose, in the order they happened.
  final events = <String>[];

  /// Set to make the NEXT [calls] spawn throw before producing a worker.
  int failuresRemaining = 0;

  /// When true, each spawn parks until [release] is called, so a test can act
  /// while a spawn is still in flight.
  bool hold = false;

  Future<OcrWorker> spawn(OcrModelFiles files) async {
    calls++;
    events.add('spawn $calls');
    if (hold) {
      final gate = Completer<void>();
      _gates.add(gate);
      await gate.future;
    }
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('OCR worker failed: engine init failed');
    }
    final worker = _FakeWorker('worker-$calls', events);
    spawned.add(worker);
    return worker;
  }

  /// Lets every parked spawn finish.
  void release() {
    for (final gate in _gates) {
      if (!gate.isCompleted) gate.complete();
    }
    _gates.clear();
  }
}

void main() {
  late _ScriptedSpawner spawner;

  setUp(() {
    // The gate short-circuits every worker path, so without this the whole
    // lifecycle is unreachable on a host whose ORT can't load.
    OrtSupport.debugOverride(true);
    spawner = _ScriptedSpawner();
  });

  tearDown(() => OrtSupport.debugOverride(null));

  const files = OcrModelFiles(
    detPath: 'det',
    recPath: 'rec',
    dict: ['a'],
    artifactIdentity: 'gen-1',
  );

  OcrService serviceFor({Future<OcrModelFiles?> Function()? resolveModel}) =>
      OcrService(
        resolveModel: resolveModel ?? (() async => files),
        spawnWorker: spawner.spawn,
      );

  final bytes = Uint8List.fromList(const [1, 2, 3]);

  // Review 2026-11-23: ten pictures picked at once were all decoded to full
  // frames at once, while the worker read them one by one.
  test('a picture waiting its turn is not decoded yet; one cancelled while '
      'it waits never is', () async {
    final decoded = <int>[];
    final service = OcrService(
      resolveModel: () async => files,
      spawnWorker: spawner.spawn,
      decodeFrame: (b) async {
        decoded.add(b.first);
        return null;
      },
    );
    addTearDown(service.dispose);
    await service.recognizeDocument(Uint8List.fromList(const [1]));
    final worker = spawner.spawned.single..holdRecognize = true;
    decoded.clear();

    final a = service.recognizeDocument(Uint8List.fromList(const [10]));
    final b = service.recognizeDocument(Uint8List.fromList(const [20]));
    final stop = Completer<void>();
    final c = service.recognizeDocument(
      Uint8List.fromList(const [30]),
      cancel: stop.future,
    );
    await pumpEventQueue();
    expect(decoded, [10], reason: 'the others wait undecoded');
    worker.releaseOne();
    await pumpEventQueue();
    expect(decoded, [10, 20]);
    stop.complete();
    await pumpEventQueue();
    worker.releaseOne();
    await pumpEventQueue();
    expect(decoded, [10, 20], reason: 'cancelled before its turn');
    expect((await c).lines, isEmpty);
    expect((await a).lines.single.text, 'worker-1');
    expect((await b).lines.single.text, 'worker-1');
  });

  test('idle worker unloads and the next request respawns', () async {
    final service = OcrService(
      resolveModel: () async => files,
      spawnWorker: spawner.spawn,
      idleTimeout: const Duration(milliseconds: 20),
    );
    addTearDown(service.dispose);
    await service.recognizeDocument(bytes);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(spawner.spawned.single.disposeCalls, 1);
    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-2',
    );
  });

  // Review 2026-11-23: the idle timer was cancelled only once a request had
  // its worker, so it could fire while a dead worker was being replaced, and
  // the dispose it ran threw the new worker away: the request came back as
  // a picture with no text.
  test(
    'the idle timer never fires while a request waits for its worker',
    () async {
      final service = OcrService(
        resolveModel: () async => files,
        spawnWorker: spawner.spawn,
        idleTimeout: const Duration(milliseconds: 30),
      );
      addTearDown(service.dispose);
      await service.recognizeDocument(bytes);
      spawner.spawned.single.killMidRequest();
      spawner.hold = true;
      final pending = service.recognizeDocument(bytes);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      spawner.release();
      expect((await pending).lines.single.text, 'worker-2');
    },
  );

  test('missing model releases the loaded worker immediately', () async {
    var installed = true;
    final service = serviceFor(
      resolveModel: () async => installed ? files : null,
    );
    addTearDown(service.dispose);
    await service.recognizeDocument(bytes);
    installed = false;
    // Review 2026-11-23: no model is an error, not a picture with no text.
    await expectLater(
      service.recognizeDocument(bytes),
      throwsA(isA<OcrUnavailableException>()),
    );
    expect(spawner.spawned.single.disposeCalls, 1);
  });

  test('a worker is spawned once and reused for the same artifact', () async {
    final service = serviceFor();
    addTearDown(service.dispose);

    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-1',
    );
    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-1',
    );

    expect(spawner.calls, 1, reason: 'the same files must reuse the worker');
  });

  test('a failed spawn is retried on the next recognize, not cached '
      'forever', () async {
    // A spawn fails for reasons that pass: the engine loses a race with a file
    // still being renamed into place, a transient allocation failure, an ORT
    // session that could not be created this once. Caching that failure means
    // OCR is dead for the entire process lifetime — every later recognize
    // awaits the SAME rejected future and returns empty, with nothing the user
    // can do (there is no "restart the worker" affordance) and no way back
    // except killing the app.
    spawner.failuresRemaining = 1;
    final service = serviceFor();
    addTearDown(service.dispose);

    // The first attempt fails. Recognition surfaces it (or returns empty) —
    // either is honest; what matters is what happens NEXT.
    await expectLater(
      service.recognizeDocument(bytes),
      throwsA(isA<StateError>()),
    );

    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-2',
      reason:
          'the second recognize must attempt a fresh spawn; a retained '
          'rejected spawn future makes the failure permanent',
    );
    expect(spawner.calls, 2);
  });

  test('a failed spawn does not leave a poisoned in-flight spawn for '
      'concurrent callers', () async {
    // Translate prewarms while the user taps recognize: both land on the same
    // spawn. When it fails, BOTH must be able to try again.
    spawner.failuresRemaining = 1;
    final service = serviceFor();
    addTearDown(service.dispose);

    final first = service.recognizeDocument(bytes);
    final second = service.recognizeDocument(bytes);
    await expectLater(first, throwsA(isA<StateError>()));
    await expectLater(second, throwsA(isA<StateError>()));
    expect(spawner.calls, 1, reason: 'concurrent callers share one spawn');

    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-2',
    );
  });

  test(
    'a new artifact waits out and replaces an older in-flight spawn',
    () async {
      spawner.hold = true;
      var current = files;
      final service = serviceFor(resolveModel: () async => current);
      addTearDown(service.dispose);

      final first = service.recognizeDocument(bytes);
      await Future<void>.delayed(Duration.zero);
      current = const OcrModelFiles(
        detPath: 'det',
        recPath: 'rec',
        dict: ['a'],
        artifactIdentity: 'gen-2',
      );
      final second = service.recognizeDocument(bytes);
      spawner.release();
      expect((await first).lines.single.text, 'worker-1');
      while (spawner.calls < 2) {
        await Future<void>.delayed(Duration.zero);
      }
      spawner.release();

      expect((await second).lines.single.text, 'worker-2');
      expect(spawner.calls, 2);
      expect(spawner.spawned.first.isDisposed, isTrue);
    },
  );

  test('disposing during a spawn does not resurrect the worker', () async {
    // The provider is disposed (the user leaves the screen / the container goes
    // away) while the worker is still coming up. The spawn cannot be unwound —
    // an isolate is already starting — so the worker it produces MUST be shut
    // down, not installed as the service's live worker. Otherwise a disposed
    // service owns a live isolate holding ONNX sessions that nothing will ever
    // free, and a later call on that same (disposed) service quietly uses it.
    spawner.hold = true;
    final service = serviceFor();

    final pending = service.recognizeDocument(bytes);
    await pumpEventQueue();
    expect(spawner.calls, 1);

    service.dispose();
    spawner.release();
    // As a request in flight when the worker is disposed (review 2026-11-23).
    await expectLater(pending, throwsA(isA<OcrWorkerDisposedException>()));
    await pumpEventQueue();

    expect(
      spawner.spawned.single.isDisposed,
      isTrue,
      reason:
          'a worker that finishes spawning after dispose must be torn down, '
          'not adopted — otherwise its isolate and ONNX sessions leak',
    );
    expect(
      spawner.spawned.single.recognizeCalls,
      0,
      reason: 'a disposed service must not run work on the late worker',
    );
  });

  test('a recognize after dispose does not reuse the pre-dispose '
      'worker', () async {
    final service = serviceFor();

    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-1',
    );
    service.dispose();
    expect(spawner.spawned.single.isDisposed, isTrue);

    // dispose() is teardown, not a pause — but if a call does arrive it must
    // not be handed the worker that was just shut down, nor read back empty
    // (TR-54 line 6): a fresh worker reads it.
    final after = await service.recognizeDocument(bytes);
    expect(
      after.lines.single.text,
      'worker-2',
      reason: 'the disposed worker must never serve another request',
    );
    expect(spawner.calls, 2);
  });

  test('the model changing tears the old worker down before the new one '
      'serves', () async {
    var identity = 'gen-1';
    final service = serviceFor(
      resolveModel: () async => OcrModelFiles(
        detPath: 'det',
        recPath: 'rec',
        dict: const ['a'],
        artifactIdentity: identity,
      ),
    );
    addTearDown(service.dispose);

    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-1',
    );

    identity = 'gen-2';
    expect(
      (await service.recognizeDocument(bytes)).lines.single.text,
      'worker-2',
    );
    expect(spawner.spawned.first.isDisposed, isTrue);
    expect(spawner.spawned.last.isDisposed, isFalse);
    // The old model's worker goes before the new one's starts, so the two
    // model sets are never in memory at once.
    expect(spawner.events, ['spawn 1', 'dispose worker-1', 'spawn 2']);
  });

  group('worker death after the handshake', () {
    // Finding: a real OcrIsolate whose native isolate exits on its own AFTER
    // the handshake (a crash mid-inference) never resolved or rejected the
    // completers it was holding — a pending [recognize] hung forever, and
    // every call after it kept being routed to the same corpse (nothing
    // cleared [OcrService]'s cached worker reference), hanging those too.
    // These tests drive the fault through [OcrWorker] directly rather than a
    // real isolate — see [OcrIsolate]'s doc comment on why a real one can't
    // be used here — but assert the exact contract [OcrIsolate] must give the
    // service: death rejects pending work, and flips [OcrWorker.isAlive]
    // false so the NEXT call respawns instead of hanging again.

    test('a request pending when the worker dies rejects instead of hanging '
        'forever', () async {
      final worker = _FakeWorker('worker-1')..holdRecognize = true;
      // Install it directly through a one-shot spawner so this test can
      // reach into the SAME worker instance the service is holding.
      final direct = OcrService(
        resolveModel: () async => files,
        spawnWorker: (_) async => worker,
      );
      addTearDown(direct.dispose);

      final pending = direct.recognizeDocument(bytes);
      await pumpEventQueue();
      expect(worker.recognizeCalls, 1);

      worker.killMidRequest();

      await expectLater(
        pending,
        throwsA(isA<OcrWorkerDiedException>()),
        reason:
            'the old contract silently completed empty OR never completed '
            'at all — a caller awaiting this must observe a distinguishable '
            'failure, not hang and not read empty success as if nothing was '
            'found',
      );
    });

    test(
      'a dead worker is never reused — the next recognize respawns',
      () async {
        final worker = _FakeWorker('worker-1');
        final replacement = _FakeWorker('worker-2');
        var spawnCalls = 0;
        final service = OcrService(
          resolveModel: () async => files,
          spawnWorker: (_) async {
            spawnCalls++;
            return spawnCalls == 1 ? worker : replacement;
          },
        );
        addTearDown(service.dispose);

        expect(
          (await service.recognizeDocument(bytes)).lines.single.text,
          'worker-1',
        );
        expect(worker.isAlive, isTrue);

        // The isolate crashes between calls — nothing about THIS call caused
        // it, so nothing else observes it until the next recognize.
        worker.killMidRequest();
        expect(worker.isAlive, isFalse);

        expect(
          (await service.recognizeDocument(bytes)).lines.single.text,
          'worker-2',
          reason:
              'a dead cached worker must be replaced, not handed the next '
              'request — the old contract kept [_worker] pointed at the '
              'corpse forever, since nothing ever cleared it on death',
        );
        expect(spawnCalls, 2);
      },
    );
  });

  group('artifact replacement while a request is in flight', () {
    // Finding: replacing the model artifact (a new download completing while
    // OCR is mid-recognize) disposed the ACTIVE worker out from under a
    // pending request. The old [OcrIsolate.dispose] resolved every pending
    // completer with an EMPTY result — indistinguishable from "the image had
    // no text" — instead of surfacing that the request was cancelled by the
    // replacement. A caller (the OCR tool, image translate) reading that
    // empty result has no way to tell "nothing to recognize" from
    // "cancelled mid-flight" and would show the wrong empty state.
    test(
      'a request active on the OLD artifact rejects with an explicit '
      'cancellation, never an empty success, when a new artifact replaces it',
      () async {
        var current = files;
        final activeWorker = _FakeWorker('worker-1')..holdRecognize = true;
        var spawnCalls = 0;
        final service = OcrService(
          resolveModel: () async => current,
          spawnWorker: (_) async {
            spawnCalls++;
            return spawnCalls == 1
                ? activeWorker
                : _FakeWorker('worker-$spawnCalls');
          },
        );
        addTearDown(service.dispose);

        final active = service.recognizeDocument(bytes);
        // Attached BEFORE the artifact swap below: a Future that completes
        // with an error and has no listener attached by the time it settles
        // reports as an unhandled zone error, so the expectation must be
        // wired up while [active] is still pending — exactly what a real
        // caller (already awaiting `recognize`) would have done.
        final activeExpectation = expectLater(
          active,
          throwsA(isA<OcrWorkerDisposedException>()),
          reason:
              'the caller that started before the swap must see an explicit '
              'cancellation, never silently read back "no text found" for '
              'work that was actually cut short',
        );
        await pumpEventQueue();
        expect(activeWorker.recognizeCalls, 1);

        // A new artifact (a completed download) lands while the request
        // above is still in flight on the old worker.
        current = const OcrModelFiles(
          detPath: 'det',
          recPath: 'rec',
          dict: ['a'],
          artifactIdentity: 'gen-2',
        );
        // The real [OcrIsolate.dispose] rejects every pending completer with
        // [OcrWorkerDisposedException] rather than completing it empty — the
        // fake's [_FakeWorker.dispose] mirrors that exact contract (see its
        // definition above), so this test proves the SERVICE path (not just
        // the isolate in isolation) surfaces it to the original caller.
        await service.recognizeDocument(bytes); // drives the artifact swap

        await activeExpectation;
      },
    );
  });
}
