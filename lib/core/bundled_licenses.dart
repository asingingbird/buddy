import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Licenses for components Flutter's generated NOTICES does not cover: the
/// native libraries fetched by build hooks, the Android app's Java and
/// Kotlin libraries, the bundled fonts and data, and the bundled or
/// downloadable models. Each license is shown on the
/// Open-source licenses page beside the ones Flutter collects from pub.
const _bundledLicenses = <(List<String>, List<String>)>[
  (
    ['ONNX Runtime'],
    [
      'assets/licenses/onnxruntime-NOTICE.txt',
      'assets/licenses/onnxruntime.txt',
      'assets/licenses/onnxruntime-ThirdPartyNotices.txt',
    ],
  ),
  (
    ['sherpa-onnx'],
    [
      'assets/licenses/sherpa-onnx-NOTICE.txt',
      'assets/licenses/mpl-2.0.txt',
      'assets/licenses/apache-2.0.txt',
    ],
  ),
  (['dbus'], ['assets/licenses/dbus-NOTICE.txt']),
  // The Java and Kotlin libraries Flutter plugins bring into the Android app
  // through Gradle, which Flutter's collection never sees (DOC-AB20 A).
  // Listed on every platform, as the screen's other entries are.
  (
    ['Android libraries'],
    [
      'assets/licenses/android-libraries-NOTICE.txt',
      'assets/licenses/apache-2.0.txt',
    ],
  ),
  (['Droid Sans Mono'], ['assets/licenses/apache-2.0.txt']),
  (['Twemoji Mozilla'], ['assets/fonts/TwemojiMozilla-LICENSE.txt']),
  (['Weather Icons'], ['assets/fonts/weathericons-LICENSE.txt']),
  (['SecLists'], ['assets/security/SECLISTS_LICENSE.txt']),
  (
    ['Public Suffix List'],
    [
      'assets/licenses/public-suffix-list-NOTICE.txt',
      'assets/licenses/mpl-2.0.txt',
    ],
  ),
  (
    ['Unicode CLDR currency names'],
    ['assets/licenses/currency-cldr-LICENSE.txt'],
  ),
  (
    ['Bitcoin, Bitcoin Cash and Litecoin logos'],
    ['assets/licenses/currency-marks-NOTICE.txt'],
  ),
  (['GitHub and Context7 logos'], ['assets/licenses/mcp-logos-NOTICE.txt']),
  (
    ['Silero VAD'],
    [
      'assets/licenses/model-silero-vad-NOTICE.txt',
      'assets/licenses/model-silero-vad-LICENSE.txt',
    ],
  ),
  (
    ['PicoDet layout (CDLA)'],
    [
      'assets/licenses/model-picodet-layout-NOTICE.txt',
      'assets/licenses/apache-2.0.txt',
    ],
  ),
  (
    ['PP-OCRv6'],
    [
      'assets/licenses/model-ppocr-NOTICE.txt',
      'assets/licenses/apache-2.0.txt',
    ],
  ),
  (
    ['Qwen3-ASR'],
    [
      'assets/licenses/model-qwen3-asr-NOTICE.txt',
      'assets/licenses/apache-2.0.txt',
    ],
  ),
  (
    ['SenseVoice'],
    [
      'assets/licenses/model-sensevoice-NOTICE.txt',
      'assets/licenses/model-sensevoice-LICENSE.txt',
    ],
  ),
  (
    ['Kokoro'],
    [
      'assets/licenses/model-kokoro-NOTICE.txt',
      'assets/licenses/apache-2.0.txt',
    ],
  ),
  (
    ['Misaki', 'misakid', 'Kokoro pipeline'],
    [
      'assets/licenses/english-g2p-NOTICE.txt',
      'assets/licenses/apache-2.0.txt',
    ],
  ),
];

/// The bundled licenses published in Chinese too, by their English asset:
/// the licenses page shows the Chinese one while Buddy is in Chinese (owner,
/// 2026-11-22). FunASR publishes its model license in both languages; the
/// others are published in English only, so they show in English.
const _chineseVersions = {
  'assets/licenses/model-sensevoice-LICENSE.txt':
      'assets/licenses/model-sensevoice-LICENSE.zh.txt',
};

/// Whether the licenses page shows [_chineseVersions]: set from Buddy's
/// language as the page opens. Flutter reads every license again each time
/// the page opens, so a page opened after a change of language follows it.
bool bundledLicensesInChinese = false;

/// Adds [_bundledLicenses] to [LicenseRegistry]. Texts load lazily, only
/// when the licenses page is opened.
void registerBundledLicenses({AssetBundle? bundle}) {
  final assets = bundle ?? rootBundle;
  LicenseRegistry.addLicense(() async* {
    for (final (packages, paths) in _bundledLicenses) {
      final texts = [
        for (final p in paths)
          await assets.loadString(
            bundledLicensesInChinese ? _chineseVersions[p] ?? p : p,
          ),
      ];
      yield LicenseEntryWithLineBreaks(packages, texts.join('\n\n'));
    }
  });
}

/// The asset paths [registerBundledLicenses] reads, for tests.
@visibleForTesting
Set<String> get bundledLicenseAssets => {
  for (final (_, paths) in _bundledLicenses) ...paths,
  ..._chineseVersions.values,
};
