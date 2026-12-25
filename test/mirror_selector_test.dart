import 'package:buddy/services/models/mirror/mirror_selector.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:flutter_test/flutter_test.dart';

const _sha = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

MirroredFile _file() => const MirroredFile(
  relPath: 'model.gguf',
  sizeBytes: 2497281120,
  sha256: _sha,
  sources: [
    MirrorSource(host: MirrorHost.modelScopeCn, url: 'https://cn/model'),
    MirrorSource(host: MirrorHost.modelScopeAi, url: 'https://ai/model'),
  ],
);

MirrorProbe _ok(
  MirrorSource source, {
  required double bytesPerSecond,
  int millis = 50,
  int? totalBytes,
}) => MirrorProbe(
  source: source,
  reachable: true,
  supportsRange: true,
  timeToFirstByte: Duration(milliseconds: millis),
  bytesPerSecond: bytesPerSecond,
  totalBytes: totalBytes ?? 2497281120,
);

/// Which mirror a download uses is decided by measurement, never by guessing
/// where the user is. Locale, timezone and IP geolocation are all deliberately
/// ignored: a user in China behind an overseas VPN may reach the international
/// site faster, and someone elsewhere may route better to the domestic one.
void main() {
  test('the fastest reachable mirror wins', () async {
    final selector = MirrorSelector(
      probe: (source, total) async => switch (source.host) {
        MirrorHost.modelScopeCn => _ok(source, bytesPerSecond: 1e6),
        MirrorHost.modelScopeAi => _ok(source, bytesPerSecond: 9e6),
      },
    );

    final choice = await selector.select(_file());

    expect(choice!.source.host, MirrorHost.modelScopeAi);
    expect(choice.source.url, 'https://ai/model');
  });

  test('an unreachable host is never chosen', () async {
    final selector = MirrorSelector(
      probe: (source, total) async => switch (source.host) {
        MirrorHost.modelScopeCn => MirrorProbe.unreachable(source),
        MirrorHost.modelScopeAi => _ok(source, bytesPerSecond: 1e6),
      },
    );

    final choice = await selector.select(_file());

    expect(choice!.source.host, MirrorHost.modelScopeAi);
  });

  test('a host that ignores Range is not usable for resume', () async {
    // Resume across mirrors depends on it, so a fast host that cannot serve a
    // range is worse than a slow one that can.
    final selector = MirrorSelector(
      probe: (source, total) async => MirrorProbe(
        source: source,
        reachable: true,
        supportsRange: source.host == MirrorHost.modelScopeCn,
        bytesPerSecond: source.host == MirrorHost.modelScopeCn ? 1e6 : 9e9,
      ),
    );

    final choice = await selector.select(_file());

    expect(choice!.source.host, MirrorHost.modelScopeCn);
  });

  test('a mirror advertising a different size is rejected', () async {
    // A different total means a different artifact, whatever it is named.
    final selector = MirrorSelector(
      probe: (source, total) async => MirrorProbe(
        source: source,
        reachable: source.host == MirrorHost.modelScopeCn ? false : true,
        supportsRange: source.host != MirrorHost.modelScopeCn,
        bytesPerSecond: 1e6,
        totalBytes: total,
      ),
    );

    final choice = await selector.select(_file());

    expect(choice!.source.host, isNot(MirrorHost.modelScopeCn));
  });

  test('a probe that throws is treated as unreachable', () async {
    final selector = MirrorSelector(
      probe: (source, total) async {
        if (source.host == MirrorHost.modelScopeCn) {
          throw Exception('connection reset');
        }
        return _ok(source, bytesPerSecond: 1e6);
      },
    );

    final choice = await selector.select(_file());

    expect(choice, isNotNull);
    expect(choice!.source.host, isNot(MirrorHost.modelScopeCn));
  });

  test('no usable mirror yields no choice rather than a bad one', () async {
    final selector = MirrorSelector(
      probe: (source, total) async => MirrorProbe.unreachable(source),
    );

    expect(await selector.select(_file()), isNull);
  });

  test('a fresh winner is reused instead of re-probing', () async {
    var probes = 0;
    final selector = MirrorSelector(
      probe: (source, total) async {
        probes++;
        return _ok(source, bytesPerSecond: 1e6);
      },
    );

    await selector.select(_file());
    final first = probes;
    await selector.select(_file());

    expect(probes, first, reason: 'the cached winner must be reused');
  });

  test('the preference expires so the network is measured again', () async {
    var now = DateTime(2026, 8, 17, 12);
    var probes = 0;
    final selector = MirrorSelector(
      cacheFor: const Duration(minutes: 15),
      probe: (source, total) async {
        probes++;
        return _ok(source, bytesPerSecond: 1e6);
      },
      now: () => now,
    );

    await selector.select(_file());
    final first = probes;
    now = now.add(const Duration(minutes: 16));
    await selector.select(_file());

    expect(probes, greaterThan(first));
  });

  test('a network change drops the preference immediately', () async {
    // A VPN going up or down can invert which host is fastest; a stale
    // preference would keep using the slow one.
    var probes = 0;
    final selector = MirrorSelector(
      probe: (source, total) async {
        probes++;
        return _ok(source, bytesPerSecond: 1e6);
      },
    );

    await selector.select(_file());
    final first = probes;
    selector.invalidate();
    await selector.select(_file());

    expect(selector.preferredHost, isNotNull);
    expect(probes, greaterThan(first));
  });

  test('a marginally faster challenger does not displace the winner', () async {
    // Without hysteresis the choice flaps between two mirrors of similar
    // speed, restarting connections for no gain.
    var now = DateTime(2026, 8, 17, 12);
    var round = 0;
    final selector = MirrorSelector(
      cacheFor: const Duration(minutes: 15),
      switchMargin: 0.2,
      probe: (source, total) async {
        final cnSpeed = round == 0 ? 5e6 : 5e6;
        final aiSpeed = round == 0 ? 1e6 : 5.5e6;
        return switch (source.host) {
          MirrorHost.modelScopeCn => _ok(source, bytesPerSecond: cnSpeed),
          MirrorHost.modelScopeAi => _ok(source, bytesPerSecond: aiSpeed),
        };
      },
      now: () => now,
    );

    final first = await selector.select(_file());
    expect(first!.source.host, MirrorHost.modelScopeCn);

    round = 1;
    now = now.add(const Duration(minutes: 16));
    final second = await selector.select(_file());

    expect(
      second!.source.host,
      MirrorHost.modelScopeCn,
      reason: '10% faster is not worth dropping the connection',
    );
  });

  test('a decisively faster challenger does displace the winner', () async {
    var now = DateTime(2026, 8, 17, 12);
    var round = 0;
    final selector = MirrorSelector(
      cacheFor: const Duration(minutes: 15),
      switchMargin: 0.2,
      probe: (source, total) async {
        final aiSpeed = round == 0 ? 1e6 : 5e7;
        return switch (source.host) {
          MirrorHost.modelScopeCn => _ok(source, bytesPerSecond: 5e6),
          MirrorHost.modelScopeAi => _ok(source, bytesPerSecond: aiSpeed),
        };
      },
      now: () => now,
    );

    await selector.select(_file());
    round = 1;
    now = now.add(const Duration(minutes: 16));
    final second = await selector.select(_file());

    expect(second!.source.host, MirrorHost.modelScopeAi);
  });

  test('neither mirror answering yields no choice at all', () async {
    // Buddy publishes to both sites and nowhere else, so "no mirror" means the
    // download cannot proceed — it must not quietly reach somewhere unverified.
    final selector = MirrorSelector(
      probe: (source, total) async => MirrorProbe.unreachable(source),
    );

    expect(await selector.select(_file()), isNull);
  });

  test('lower latency breaks a tie when throughput is unmeasured', () async {
    final selector = MirrorSelector(
      probe: (source, total) async => MirrorProbe(
        source: source,
        reachable: true,
        supportsRange: true,
        timeToFirstByte: Duration(
          milliseconds: source.host == MirrorHost.modelScopeAi ? 20 : 400,
        ),
      ),
    );

    final choice = await selector.select(_file());

    expect(choice!.source.host, MirrorHost.modelScopeAi);
  });
}
