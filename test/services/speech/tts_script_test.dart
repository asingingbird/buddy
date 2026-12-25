import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/sherpa_onnx_tts.dart';
import 'package:buddy/services/speech/sherpa_tts_isolate.dart';
import 'package:buddy/services/speech/tts_script.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// The exact assistant message that crashed the app at 07:28 (Chinese news
/// digest read aloud with the English-only voice). Regression anchor.
const _realChineseMessage = '''
今天是**2026年7月6日（星期一）**，为您整理了今天国内外各领域最值得关注的头条和重要新闻：

### 一、 军事与国防
* **中国海军成功组织潜射战略导弹试射：**
  今日12时01分，中国人民解放军海军一艘战略核潜艇向太平洋相关公海海域，成功发射1发携载训练模拟弹头的潜射战略导弹，准确落入预定海域 [9]。
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('dominantScript', () {
    test('pure English is latin', () {
      expect(
        dominantScript('Hello world, this is a test.'),
        SpeechScript.latin,
      );
    });

    test('pure Chinese is han', () {
      expect(dominantScript('今天天气很好'), SpeechScript.han);
    });

    test('digits + punctuation only is neutral', () {
      expect(dominantScript('[9]'), SpeechScript.neutral);
      expect(dominantScript('2026'), SpeechScript.neutral);
      expect(dominantScript('[5, 9].'), SpeechScript.neutral);
      expect(dominantScript('   ...  '), SpeechScript.neutral);
    });

    test('fullwidth punctuation + digits does not vote latin', () {
      // 2026年（星期一） — digits & fullwidth parens are neutral; 年星期一 are Han.
      expect(dominantScript('2026年（星期一）'), SpeechScript.han);
    });

    test('mostly Chinese with a few English words is han (CJK bias)', () {
      expect(dominantScript('今天我们讨论 Flutter 和 Dart 的区别'), SpeechScript.han);
    });

    test(
      'mostly English with a stray Han char is still han (dense CJK bias)',
      () {
        // >=20% han among script-bearing runes → han. Here 1 han vs 3 latin words
        // is below threshold, so it stays latin.
        expect(
          dominantScript('the quick brown fox jumps 好'),
          SpeechScript.latin,
        );
      },
    );

    test('Japanese kana is kana', () {
      expect(dominantScript('こんにちは世界'), SpeechScript.kana);
    });

    test('Korean hangul is hangul', () {
      expect(dominantScript('안녕하세요 세계'), SpeechScript.hangul);
    });

    test('Cyrillic / Greek / Arabic are other', () {
      expect(dominantScript('Привет мир'), SpeechScript.other);
      expect(dominantScript('Γειά σου κόσμε'), SpeechScript.other);
      expect(dominantScript('مرحبا بالعالم'), SpeechScript.other);
    });

    test('letters of other scripts are other, so Kokoro warns', () {
      for (final text in [
        'আজ আবহাওয়া খুব ভালো', // Bengali
        'இன்று வானிலை நன்றாக உள்ளது', // Tamil
        'დილა მშვიდობისა', // Georgian
        'Բարի լույս', // Armenian
        'እንደምን አደርክ', // Ethiopic
        'ｺﾝﾆﾁﾊ', // halfwidth katakana
        'Ӕ ԁ', // Cyrillic Supplement
      ]) {
        expect(dominantScript(text), SpeechScript.other, reason: text);
        expect(SupportedScripts.english.hasUnsupported(text), isTrue);
      }
    });

    test('Vietnamese letters with tone marks are Latin', () {
      expect(dominantScript('ở ữ ế ạ'), SpeechScript.latin);
    });

    test('fullwidth Latin, IPA and common letters stay readable', () {
      expect(SupportedScripts.english.hasUnsupported('Ｆｌｕｔｔｅｒ'), isFalse);
      expect(SupportedScripts.english.hasUnsupported('/ˈrɪŋɪŋ/'), isFalse);
      expect(
        SupportedScripts.english.hasUnsupported('It takes 120 µs.'),
        isFalse,
      );
    });

    test('empty is neutral', () {
      expect(dominantScript(''), SpeechScript.neutral);
      expect(dominantScript('   '), SpeechScript.neutral);
    });
  });

  group('SupportedScripts', () {
    test('english allows latin + neutral only', () {
      expect(SupportedScripts.english.allows(SpeechScript.latin), isTrue);
      expect(SupportedScripts.english.allows(SpeechScript.neutral), isTrue);
      expect(SupportedScripts.english.allows(SpeechScript.han), isFalse);
      expect(SupportedScripts.english.allows(SpeechScript.hangul), isFalse);
      expect(SupportedScripts.english.allows(SpeechScript.kana), isFalse);
      expect(SupportedScripts.english.allows(SpeechScript.other), isFalse);
    });
  });

  group('scriptLanguageName', () {
    // The label is resolved through the catalog, so a Chinese UI names the
    // script in Chinese — the old `scriptLabel` returned 'Chinese' in every
    // locale, which then landed inside the translated notice sentence.
    Future<AppLocalizations> l10nFor(String locale) =>
        AppLocalizations.delegate.load(Locale(locale));

    test(
      'names each CJK script from the catalog; latin/neutral have no name',
      () async {
        final en = await l10nFor('en');
        expect(
          scriptLanguageName(en, SpeechScript.han),
          en.settingsVoiceLanguageZh,
        );
        expect(
          scriptLanguageName(en, SpeechScript.hangul),
          en.settingsVoiceLanguageKo,
        );
        expect(
          scriptLanguageName(en, SpeechScript.kana),
          en.settingsVoiceLanguageJa,
        );
        expect(
          scriptLanguageName(en, SpeechScript.other),
          en.voiceScriptThisLanguage,
        );
        // Always speakable, so never surfaced — there is nothing to name.
        expect(scriptLanguageName(en, SpeechScript.latin), isNull);
        expect(scriptLanguageName(en, SpeechScript.neutral), isNull);
      },
    );

    test('a Chinese UI gets Chinese names, not English ones', () async {
      final zh = await l10nFor('zh');
      for (final script in [
        SpeechScript.han,
        SpeechScript.hangul,
        SpeechScript.kana,
        SpeechScript.other,
      ]) {
        final name = scriptLanguageName(zh, script)!;
        expect(
          RegExp(r'[A-Za-z]').hasMatch(name),
          isFalse,
          reason: '$script named in English on a zh screen: $name',
        );
      }
      // And the whole notice sentence stays Chinese end to end, apart from the
      // model's own name.
      final notice = zh.voiceReadAloudEnglishOnly(
        scriptLanguageName(zh, SpeechScript.hangul)!,
      );
      expect(
        RegExp(r'[A-Za-z]').hasMatch(notice.replaceAll('Kokoro', '')),
        isFalse,
        reason: notice,
      );
    });
  });

  group('containment: the real crash message under the English voice', () {
    // Through SherpaOnnxTts itself, the English (Kokoro) voice: its gate
    // refuses a segment holding ANY rune the voice can't read, not only one
    // whose dominant script it can't. Synthesis is a fake that records what
    // it is given, and fails, so nothing is played.
    late Directory directory;
    late _Synth synth;
    late SherpaOnnxTts tts;
    setUp(() async {
      AudioplayersPlatformInterface.instance = _Audio();
      GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
      directory = await Directory.systemTemp.createTemp('tts_script_gate_');
      PathProviderPlatform.instance = _Paths(directory.path);
      await File(
        '${directory.path}/model.onnx',
      ).writeAsBytes(Uint8List(110000));
      await File('${directory.path}/tokens.txt').writeAsString('tokens');
      await File('${directory.path}/voices.bin').writeAsString('voices');
      synth = _Synth();
      tts = SherpaOnnxTts(modelDir: directory.path, synthesizer: synth);
    });
    tearDown(() async {
      tts.dispose();
      await pumpEventQueue();
      await deleteBuddyTempDir();
      await directory.delete(recursive: true);
    });

    bool isCjk(int r) =>
        (r >= 0x4E00 && r <= 0x9FFF) ||
        (r >= 0x3400 && r <= 0x4DBF) ||
        (r >= 0xAC00 && r <= 0xD7A3) ||
        (r >= 0x3040 && r <= 0x30FF);

    test(
      'every Han segment is rejected; nothing Han reaches the English voice',
      () async {
        final events = await tts.speak(_realChineseMessage).toList();

        // The skip is reported once, as Han (the message is Chinese).
        expect(
          events.whereType<TtsUnsupportedScript>().single.script,
          SpeechScript.han,
        );
        // PROPERTY (containment proof): no text handed to the English voice
        // holds a Han/Hangul/Kana rune — the crash-prone path is unreachable.
        for (final s in synth.texts) {
          expect(
            s.runes.where(isCjk),
            isEmpty,
            reason: 'CJK leaked to the English voice in "$s"',
          );
        }
      },
    );

    test('a mostly English segment with one Han rune is refused too', () async {
      final events = await tts
          .speak('Good morning.\n\nMeet me at the 东 gate.\n\nSee you.')
          .toList();
      expect(synth.texts, ['Good morning.', 'See you.']);
      expect(
        events.whereType<TtsUnsupportedScript>().single.script,
        SpeechScript.han,
      );
    });
  });
}

/// Records each segment handed to synthesis, and fails it.
class _Synth extends SherpaTtsSynthesizer {
  final texts = <String>[];
  @override
  Future<SynthResult> synthesize(
    String text, {
    required SynthModelConfig config,
    required int speakerId,
    required double speed,
  }) async {
    texts.add(text);
    return const SynthResult(id: 1, error: 'not synthesized in a test');
  }
}

class _Audio extends AudioplayersPlatformInterface {
  final _events = StreamController<AudioEvent>.broadcast();
  @override
  Stream<AudioEvent> getEventStream(String playerId) => _events.stream;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationCachePath() async => path;
}
