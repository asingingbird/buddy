/// Trims the silence in front of (and behind) a captured utterance.
///
/// Capture starts when the user taps, but speech starts when they do — often a
/// second or two later. Replaying a turn to hear your own pronunciation then
/// begins with dead air, and the scorer sees a recording whose length is mostly
/// silence.
///
/// Energy-based on purpose: the alternative is a VAD model, and a recogniser
/// running afterwards has already decided there IS speech here. All this needs
/// to answer is WHERE it starts, which short-term amplitude tells us without
/// loading anything.
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Samples per analysis window: 10 ms at 16 kHz, short enough to land close to
/// the true onset and long enough that one loud sample can't define a window.
const int _windowSamples = 160;

/// Keeps a moment of room tone before the first word and after the last, so a
/// trimmed clip doesn't begin mid-breath.
const int _padWindows = 8; // 80 ms

/// Speech has to clear the noise floor by this much to count. A ratio rather
/// than an absolute level, so it adapts to a quiet room or a hot mic.
const double _speechFactor = 3.0;

/// A floor for the threshold, so near-silent input can't make the ratio trigger
/// on noise alone (3× almost nothing is still almost nothing).
const double _minThreshold = 220.0;

/// Returns [pcm] (16-bit signed LE mono) with leading and trailing silence
/// removed, or the input unchanged when there is nothing confident to trim.
///
/// Never returns empty: a clip that reads as silence throughout is handed back
/// as-is, because dropping a user's recording entirely is worse than keeping a
/// quiet one.
Uint8List trimSilence(Uint8List pcm, {int sampleRate = 16000}) {
  if (pcm.length < 4) return pcm;
  final samples = Int16List.view(
    pcm.buffer,
    pcm.offsetInBytes,
    pcm.lengthInBytes ~/ 2,
  );
  final energies = _windowEnergies(samples);
  if (energies.length < 3) return pcm;

  final threshold = math.max(
    _minThreshold,
    _noiseFloor(energies) * _speechFactor,
  );

  final first = energies.indexWhere((e) => e >= threshold);
  if (first < 0) return pcm; // no window stands out — keep everything
  var last = energies.length - 1;
  while (last > first && energies[last] < threshold) {
    last--;
  }

  final startWindow = math.max(0, first - _padWindows);
  final endWindow = math.min(energies.length - 1, last + _padWindows);
  final startSample = startWindow * _windowSamples;
  final endSample = math.min(samples.length, (endWindow + 1) * _windowSamples);
  if (endSample - startSample < _windowSamples) return pcm;
  if (startSample == 0 && endSample == samples.length) return pcm;

  return Uint8List.sublistView(pcm, startSample * 2, endSample * 2);
}

/// Mean absolute amplitude per window — cheaper than RMS and ranks windows the
/// same way, which is all the comparison needs.
List<double> _windowEnergies(Int16List samples) {
  final out = <double>[];
  for (var i = 0; i + _windowSamples <= samples.length; i += _windowSamples) {
    var sum = 0;
    for (var j = i; j < i + _windowSamples; j++) {
      sum += samples[j].abs();
    }
    out.add(sum / _windowSamples);
  }
  return out;
}

/// The noise floor, taken as the 20th percentile of window energy.
///
/// Not the minimum: a single freak-quiet window would drag the floor to zero and
/// with it the threshold. Not the mean either, which speech itself inflates. A
/// low percentile describes the room while ignoring both.
double _noiseFloor(List<double> energies) {
  final sorted = [...energies]..sort();
  return sorted[(sorted.length * 0.2).floor().clamp(0, sorted.length - 1)];
}
