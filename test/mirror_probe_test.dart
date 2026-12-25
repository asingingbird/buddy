import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:buddy/services/models/mirror/mirror_probe.dart';
import 'package:buddy/services/models/mirror/mirror_selector.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:flutter_test/flutter_test.dart';

/// A stand-in for one mirror, so failover and probing can be exercised without
/// reaching the real hosts.
class _Host {
  _Host(this.server, this.body, {this.honoursRange = true, this.status = 206});

  final HttpServer server;
  final List<int> body;
  final bool honoursRange;
  final int status;
  int requests = 0;

  /// With [trickle] the host answers at once, then sends its body 1 KiB per
  /// [trickle]; [silent] answers and sends nothing.
  static Future<_Host> start(
    String text, {
    bool honoursRange = true,
    int status = 206,
    int? advertisedTotal,
    Duration? trickle,
    bool silent = false,
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final host = _Host(
      server,
      utf8.encode(text),
      honoursRange: honoursRange,
      status: status,
    );
    server.listen((request) async {
      host.requests++;
      final range = request.headers.value(HttpHeaders.rangeHeader);
      final total = advertisedTotal ?? host.body.length;

      if (range == null || !honoursRange) {
        request.response.add(host.body);
        await request.response.close();
        return;
      }

      final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range)!;
      final start = int.parse(match.group(1)!);
      final endGroup = match.group(2)!;
      final end = endGroup.isEmpty
          ? host.body.length - 1
          : int.parse(endGroup).clamp(0, host.body.length - 1);

      request.response.statusCode = status;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/$total',
      );
      final slice = host.body.sublist(start, end + 1);
      if (trickle == null && !silent) {
        request.response.add(slice);
        await request.response.close();
        return;
      }
      request.response.contentLength = slice.length;
      try {
        if (silent) {
          // The headers go out; the body never comes.
          host._held.add(await request.response.detachSocket());
          return;
        }
        for (var i = 0; i < slice.length; i += 1024) {
          request.response.add(slice.sublist(i, min(i + 1024, slice.length)));
          await request.response.flush();
          await Future<void>.delayed(trickle!);
        }
        await request.response.close();
      } on Object {
        // The client hung up.
      }
    });
    return host;
  }

  String get url => 'http://${server.address.address}:${server.port}/model.bin';

  /// Connections a [silent] host answered and holds open.
  final _held = <Socket>[];

  Future<void> stop() {
    for (final socket in _held) {
      socket.destroy();
    }
    return server.close(force: true);
  }
}

void main() {
  test('a healthy host is measured and usable', () async {
    final host = await _Host.start('buddy model bytes');
    addTearDown(host.stop);

    final probe = await probeMirror(
      MirrorSource(host: MirrorHost.modelScopeCn, url: host.url),
      17,
    );

    expect(probe.reachable, isTrue);
    expect(probe.supportsRange, isTrue);
    expect(probe.usable, isTrue);
    expect(probe.totalBytes, 17);
    expect(probe.timeToFirstByte, isNotNull);
  });

  test('a host that ignores Range cannot be used for resume', () async {
    final host = await _Host.start('buddy model bytes', honoursRange: false);
    addTearDown(host.stop);

    final probe = await probeMirror(
      MirrorSource(host: MirrorHost.modelScopeCn, url: host.url),
      17,
    );

    expect(probe.usable, isFalse);
  });

  test('a host serving a different size is rejected', () async {
    // A different total means a different artifact, whatever it is named.
    final host = await _Host.start('buddy model bytes', advertisedTotal: 999);
    addTearDown(host.stop);

    final probe = await probeMirror(
      MirrorSource(host: MirrorHost.modelScopeCn, url: host.url),
      17,
    );

    expect(probe.usable, isFalse);
  });

  test('an unreachable host is reported, not thrown', () async {
    final probe = await probeMirror(
      const MirrorSource(
        host: MirrorHost.modelScopeCn,
        url: 'http://127.0.0.1:1/model.bin',
      ),
      17,
    );

    expect(probe.reachable, isFalse);
    expect(probe.usable, isFalse);
  });

  test('selection picks a live host over a dead one', () async {
    final live = await _Host.start('buddy model bytes');
    addTearDown(live.stop);

    final file = MirroredFile(
      relPath: 'model.bin',
      sizeBytes: 17,
      sha256: 'a' * 64,
      sources: [
        const MirrorSource(
          host: MirrorHost.modelScopeCn,
          url: 'http://127.0.0.1:1/model.bin',
        ),
        MirrorSource(host: MirrorHost.modelScopeAi, url: live.url),
      ],
    );

    final choice = await MirrorSelector(probe: probeMirror).select(file);

    expect(choice, isNotNull);
    expect(choice!.source.host, MirrorHost.modelScopeAi);
  });

  test('no reachable host yields no choice rather than a bad one', () async {
    final file = MirroredFile(
      relPath: 'model.bin',
      sizeBytes: 17,
      sha256: 'a' * 64,
      sources: const [
        MirrorSource(
          host: MirrorHost.modelScopeCn,
          url: 'http://127.0.0.1:1/a.bin',
        ),
        MirrorSource(
          host: MirrorHost.modelScopeAi,
          url: 'http://127.0.0.1:2/b.bin',
        ),
      ],
    );

    expect(await MirrorSelector(probe: probeMirror).select(file), isNull);
  });

  // SPEECH-57 line 2: the sample's limit applied only between chunks, so a
  // host that answered slowly but steadily held the selection, and the start
  // of every download, until its whole sample came: about a minute at 1 KB/s.
  group('the sample has a deadline of its own', () {
    const deadline = Duration(seconds: 1);
    Future<MirrorProbe> probeBriefly(MirrorSource source, int total) =>
        probeMirror(source, total, timeout: deadline);
    // 1 KiB per 100 ms: its 64 KiB sample would take 6.4 s.
    const trickle = Duration(milliseconds: 100);
    final text = 'm' * 70000;

    test('a trickling host is timed on what came by then', () async {
      final slow = await _Host.start(text, trickle: trickle);
      addTearDown(slow.stop);
      final watch = Stopwatch()..start();
      final probe = await probeBriefly(
        MirrorSource(host: MirrorHost.modelScopeAi, url: slow.url),
        text.length,
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(probe.usable, isTrue, reason: 'it answered, and honours Range');
      expect(probe.bytesPerSecond, lessThan(32 * 1024));
    });

    test('a host that sends nothing by then is unreachable', () async {
      final silent = await _Host.start(text, silent: true);
      addTearDown(silent.stop);
      final probe = await probeBriefly(
        MirrorSource(host: MirrorHost.modelScopeAi, url: silent.url),
        text.length,
      );
      expect(probe.usable, isFalse);
    });

    test('selection takes the host that answered at once without waiting '
        'for the trickling one', () async {
      final fast = await _Host.start(text);
      final slow = await _Host.start(text, trickle: trickle);
      addTearDown(fast.stop);
      addTearDown(slow.stop);
      final file = MirroredFile(
        relPath: 'model.bin',
        sizeBytes: text.length,
        sha256: 'a' * 64,
        sources: [
          MirrorSource(host: MirrorHost.modelScopeAi, url: slow.url),
          MirrorSource(host: MirrorHost.modelScopeCn, url: fast.url),
        ],
      );
      final watch = Stopwatch()..start();
      final choice = await MirrorSelector(probe: probeBriefly).select(file);
      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(choice!.source.host, MirrorHost.modelScopeCn);
    });
  });
}
