// On-device TTS coverage harness. Drives Buddy's real synthesizer worker
// (SherpaTtsSynthesizer) with model configs built the way SherpaOnnxTts builds
// them, over a fixed set of sentences, and reports how much audio each one
// produced and which English words fell back to letter-by-letter spelling.
// Each run writes the WAVs for listening and a report.tsv that a later run (for
// example after a sherpa-onnx upgrade) can be compared against. Not part of the
// app build.
//
// Run, with the extracted Kokoro model archive:
//   dart run tool/tts_debug.dart --kokoro <kokoro-multi-lang-v1_0 dir> \
//     --out <dir> [--speaker <sid>]
import 'dart:io';

import 'package:buddy/services/speech/english_g2p.dart';
import 'package:buddy/services/speech/kokoro_languages.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa_onnx;

/// English covers the inputs a lexicon-only frontend handles worst:
/// inflections, numbers, currency, acronyms, names, heteronyms, contractions.
const _english = {
  'plain': 'The quick brown fox jumps over the lazy dog.',
  'inflections':
      'I created the file and opened it, then generated new credentials for '
      'the workflows.',
  'numbers':
      'Chapter 3 has 42 pages, 1,250 readers, and a 3.5 percent error rate.',
  'money-dates': r'It costs $42.50 in 2026, or £19 on March 5th.',
  'ordinals-time': 'Meet me at 3:30 on the 21st floor.',
  'acronyms': 'Check the API docs, the LLM output, and the USA FAQ.',
  'names': 'Open GitHub, ask ChatGPT, then update Riverpod on your iPhone.',
  'heteronyms':
      'I read the book yesterday, and I read every day. They live near the '
      'live music venue.',
  'contractions':
      "It's the user's choice; don't worry, we'll handle the team's files.",
  'articles': 'A cat and an owl saw the apple in a tree.',
  'code': 'Visit example.com, then run flutter pub get.',
};

Future<void> main(List<String> args) async {
  final options = _parse(args);
  final dir = options['kokoro'];
  if (dir == null) {
    stderr.writeln('--kokoro <model dir> is required');
    exit(64);
  }
  final speaker = int.parse(options['speaker'] ?? '$kDefaultKokoroSpeaker');
  final out = Directory(options['out'] ?? 'build/tts_debug');
  await out.create(recursive: true);

  sherpa_onnx.initBindings();
  stdout.writeln('sherpa-onnx ${sherpa_onnx.getVersion()}');
  final report = StringBuffer('case\tok\tseconds\tspelled\terror\n');
  final config = _kokoro(dir);
  // The worker reports only a count; the tool lists the words.
  final g2p = EnglishG2p.load(dir);
  final synth = SherpaTtsSynthesizer();
  try {
    for (final MapEntry(key: name, value: text) in _english.entries) {
      final result = await synth.synthesize(
        text,
        config: config,
        speakerId: speaker,
        speed: 1.0,
      );
      final samples = result.samples?.length ?? 0;
      final seconds = result.sampleRate == 0
          ? 0.0
          : samples / result.sampleRate;
      if (result.ok) {
        sherpa_onnx.writeWave(
          filename: '${out.path}/$name.wav',
          samples: result.samples!,
          sampleRate: result.sampleRate,
        );
      }
      final spelled = g2p.phonemize(text).spelled.join(' ');
      final line =
          '$name\t${result.ok}\t${seconds.toStringAsFixed(2)}\t'
          '$spelled\t${result.error ?? ''}';
      stdout.writeln(line);
      report.writeln(line);
    }
  } finally {
    await synth.dispose();
  }
  await File('${out.path}/report.tsv').writeAsString(report.toString());
  stdout.writeln('report: ${out.path}/report.tsv');
  exit(0);
}

Map<String, String> _parse(List<String> args) {
  final options = <String, String>{};
  for (var i = 0; i + 1 < args.length; i += 2) {
    if (!args[i].startsWith('--')) throw ArgumentError('Unexpected ${args[i]}');
    options[args[i].substring(2)] = args[i + 1];
  }
  return options;
}

SynthModelConfig _kokoro(String dir) => SynthModelConfig(
  modelPath: '$dir/model.onnx',
  tokens: '$dir/tokens.txt',
  voices: '$dir/voices.bin',
  numThreads: 4,
  provider: 'cpu',
);
