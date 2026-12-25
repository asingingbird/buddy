import 'dart:async';

import 'mirror_source.dart';

/// How one candidate source responded to a small probe.
class MirrorProbe {
  const MirrorProbe({
    required this.source,
    required this.reachable,
    this.timeToFirstByte,
    this.bytesPerSecond,
    this.supportsRange = false,
    this.totalBytes,
  });

  const MirrorProbe.unreachable(this.source)
    : reachable = false,
      timeToFirstByte = null,
      bytesPerSecond = null,
      supportsRange = false,
      totalBytes = null;

  final MirrorSource source;

  /// False when the host failed to answer, answered with an error, or served
  /// something that does not match the file we asked for.
  final bool reachable;

  final Duration? timeToFirstByte;

  /// Throughput measured over the probe window.
  final double? bytesPerSecond;

  /// Whether the host honoured the ranged request, which resume depends on.
  final bool supportsRange;

  /// The total size the host advertised, used to reject a wrong artifact.
  final int? totalBytes;

  /// Usable only if it answered AND serves the file we expect.
  bool get usable => reachable && supportsRange;
}

/// The winning source, with the evidence that chose it.
class MirrorChoice {
  const MirrorChoice({required this.source, required this.probe});

  final MirrorSource source;
  final MirrorProbe probe;
}

/// Probes one candidate. Injected so selection is testable without a network.
typedef MirrorProbeRunner =
    Future<MirrorProbe> Function(MirrorSource source, int expectedTotal);

/// Picks the fastest healthy mirror for a file, by measurement rather than by
/// guessing where the user is.
///
/// Locale, timezone, and IP geolocation are all deliberately ignored: someone
/// in China behind an overseas VPN may reach the international site faster than
/// the domestic one, and someone elsewhere may route better to the domestic
/// one. Only what the network actually does decides.
class MirrorSelector {
  MirrorSelector({
    required this.probe,
    this.cacheFor = const Duration(minutes: 15),
    this.switchMargin = 0.2,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// Measures one candidate source.
  final MirrorProbeRunner probe;
  final DateTime Function() _now;

  /// How long a winner is reused before the hosts are measured again.
  final Duration cacheFor;

  /// How much faster a challenger must be before the incumbent is dropped, as
  /// a fraction. Without this margin the choice flaps between two mirrors of
  /// similar speed, restarting connections for no gain.
  final double switchMargin;

  _Preference? _preferred;

  /// The currently preferred host, when one is still fresh.
  MirrorHost? get preferredHost =>
      _isFresh(_preferred) ? _preferred!.choice.source.host : null;

  /// Chooses a source for [file], reusing a fresh preference when possible.
  Future<MirrorChoice?> select(MirroredFile file) async {
    final cached = _preferred;
    if (cached != null && _isFresh(cached)) {
      final match = file.sources
          .where((s) => s.host == cached.choice.source.host)
          .toList();
      if (match.isNotEmpty) {
        return MirrorChoice(source: match.first, probe: cached.choice.probe);
      }
    }

    final candidates = file.sources;
    if (candidates.isEmpty) return null;

    final probes = await Future.wait([
      for (final source in candidates) _probeSafely(source, file.sizeBytes),
    ]);

    final usable = probes.where((p) => p.usable).toList();
    if (usable.isEmpty) return null;

    usable.sort(_bySpeed);
    final winner = _applyHysteresis(usable, candidates);
    final choice = MirrorChoice(source: winner.source, probe: winner);
    _preferred = _Preference(choice: choice, at: _now());
    return choice;
  }

  /// Forgets the cached winner, so the next selection measures again.
  ///
  /// Nothing calls this today, so a network change (a VPN going up or down,
  /// which can invert which host is fastest) keeps the cached preference
  /// until it expires; see docs/MODEL_MIRROR_DESIGN.md.
  void invalidate() => _preferred = null;

  /// Keeps the incumbent unless a challenger beats it by [switchMargin].
  MirrorProbe _applyHysteresis(
    List<MirrorProbe> ranked,
    List<MirrorSource> candidates,
  ) {
    final best = ranked.first;
    final incumbent = _preferred?.choice.source.host;
    if (incumbent == null) return best;
    if (best.source.host == incumbent) return best;

    final held = ranked.where((p) => p.source.host == incumbent).toList();
    if (held.isEmpty) return best;

    final heldSpeed = held.first.bytesPerSecond ?? 0;
    final bestSpeed = best.bytesPerSecond ?? 0;
    if (heldSpeed <= 0) return best;
    return bestSpeed > heldSpeed * (1 + switchMargin) ? best : held.first;
  }

  Future<MirrorProbe> _probeSafely(
    MirrorSource source,
    int expectedTotal,
  ) async {
    try {
      return await probe(source, expectedTotal);
    } on Object {
      return MirrorProbe.unreachable(source);
    }
  }

  bool _isFresh(_Preference? preference) =>
      preference != null && _now().difference(preference.at) < cacheFor;

  /// Faster throughput first; when neither measured one, the lower latency
  /// wins; otherwise the manifest's own order decides.
  static int _bySpeed(MirrorProbe a, MirrorProbe b) {
    final aSpeed = a.bytesPerSecond;
    final bSpeed = b.bytesPerSecond;
    if (aSpeed != null && bSpeed != null && aSpeed != bSpeed) {
      return bSpeed.compareTo(aSpeed);
    }
    final aLatency = a.timeToFirstByte;
    final bLatency = b.timeToFirstByte;
    if (aLatency != null && bLatency != null) {
      return aLatency.compareTo(bLatency);
    }
    return 0;
  }
}

class _Preference {
  const _Preference({required this.choice, required this.at});

  final MirrorChoice choice;
  final DateTime at;
}
