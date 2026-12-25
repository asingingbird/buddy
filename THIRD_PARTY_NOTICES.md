# Third-party notices

Buddy is open-source software by asingingbird, licensed under the Apache
License, Version 2.0 (see `LICENSE`). It is built from and ships with
third-party components, each under its own license. This file lists the ones a
release build bundles. All of them permit commercial use. Nothing in Buddy's
license limits your rights under these licenses for these components.

The full license text of every Dart and Flutter package, and of the Flutter
engine and its native dependencies (Skia, ICU, HarfBuzz, BoringSSL and others),
is collected by Flutter at build time and shown in the app under
**Settings > About > Open-source licenses**. Components outside that mechanism,
and additional source-availability notices for covered Dart dependencies, are
listed here and registered with the same screen.

## Source availability

| Component | License | Source availability |
| --- | --- | --- |
| dbus 0.7.15 | MPL-2.0, unmodified | Exact release: <https://pub.dev/packages/dbus/versions/0.7.15> ([source archive](https://pub.dev/api/archives/dbus-0.7.15.tar.gz)); upstream <https://github.com/canonical/dbus.dart> |
| Eigen 5.0.1, in sherpa-onnx 2.0.3 | MPL-2.0, unmodified | Exact release: <https://gitlab.com/libeigen/eigen/-/archive/5.0.1/eigen-5.0.1.tar.gz>; upstream <https://gitlab.com/libeigen/eigen> |
| Eigen at `1d8b82b0`, in ONNX Runtime 1.24.3, 1.27.0 and 1.28.2 | MPL-2.0 | Commit pinned by ONNX Runtime's `cmake/deps.txt`: <https://github.com/eigen-mirror/eigen/archive/1d8b82b0740839c0de7f1242a3585e3390ff5f33/eigen-1d8b82b0740839c0de7f1242a3585e3390ff5f33.zip> |
| Public Suffix List (`public_suffix_list.dat`) | MPL-2.0, unmodified | The bundled file is the source; its `VERSION` and `COMMIT` lines name the copy. Current release: <https://publicsuffix.org/list/public_suffix_list.dat>; upstream <https://github.com/publicsuffix/list> |

`dbus` is included transitively through `desktop_drop`. The source notice is
packaged as `assets/licenses/dbus-NOTICE.txt` and shown beside Flutter's
collected MPL-2.0 text on the Open-source licenses screen. Eigen is compiled
into the sherpa-onnx and ONNX Runtime native libraries; its source notices are
part of the two native notices below. The Public Suffix List is bundled as the
unmodified `assets/security/public_suffix_list.dat`, refreshed for each release
(`make psl`, docs/RELEASE.md §3); its notice,
`assets/licenses/public-suffix-list-NOTICE.txt`, and the MPL-2.0 text are
registered on the Open-source licenses screen.

## Native libraries

| Component | Bundled as | License | Upstream |
| --- | --- | --- | --- |
| ONNX Runtime | `libonnxruntime`, `onnxruntime.dll`, or linked into sherpa-onnx; on iOS also the `onnxruntime-c` pod, linked into the app | MIT, plus the third-party licenses in its `ThirdPartyNotices.txt` | Microsoft, <https://github.com/microsoft/onnxruntime> |
| sherpa-onnx | `libsherpa-onnx-c-api`, `sherpa-onnx-c-api.dll`, `SherpaOnnxC` | Apache-2.0; bundles Eigen (MPL-2.0), OpenFst, kaldifst, kaldi-decoder, kaldi-hmm-gmm, kaldi-native-io, kaldi-native-fbank, simple-sentencepiece (Apache-2.0), KISS FFT (BSD-3-Clause), darts-clone, fastcluster (BSD-2-Clause), utf8proc and JSON for Modern C++ (MIT) | k2-fsa, <https://github.com/k2-fsa/sherpa-onnx> |
| SQLite | `libsqlite3` | Public domain | <https://sqlite.org> |

The Dart bindings for these (`dart_onnx`, `sherpa_onnx`,
`sqlite3`) are covered by the in-app licenses screen. sherpa-onnx 2.0 and later
are built without espeak-ng.

Buddy ships sherpa-onnx 2.0.3 with its ONNX Runtime 1.28.2 on every platform,
on macOS also ONNX Runtime 1.27.0 from `dart_onnx`'s build hook, and on iOS
also ONNX Runtime 1.24.3 from the `onnxruntime-c` pod (`ios/Podfile.lock`),
which OCR uses. The code these libraries bundle is registered on the licenses
screen: `assets/licenses/onnxruntime-NOTICE.txt` with ONNX Runtime's MIT
license and its upstream `ThirdPartyNotices.txt` (identical in 1.24.3, 1.27.0
and 1.28.2), and
`assets/licenses/sherpa-onnx-NOTICE.txt` with each component's notice at the
version sherpa-onnx v2.0.3's `cmake/*.cmake` pins, followed by the MPL-2.0 and
Apache-2.0 texts.

`desktop_drop` 0.8.4 is vendored in `packages/desktop_drop` under Apache-2.0.
Its retained `LICENSE` is collected by Flutter; `NOTICE` records Buddy's
changes (the Windows long-path buffer fix, drop paths and errors kept out of
release-build output, the removed Android implementation, and the event for a
Linux portal drop that is still resolving). The transitive `dbus` source is
unmodified.

`pasteboard` 0.6.2 is vendored in `packages/pasteboard` under Apache-2.0. Its
retained `LICENSE` is collected by Flutter; `NOTICE` records Buddy's changes
(Windows reads each copied file's path into a string of its own length, not a
MAX_PATH buffer that a path of 260 to 519 characters overran, and unlocks the
clipboard data it locked; its picture read gives back the device contexts,
bitmap and bitmap header it used, which upstream kept until the app quit).

## Android libraries

The Android app also carries Java and Kotlin libraries that the Flutter
plugins and Flutter's Android embedding bring in through Gradle; Flutter's
license collection doesn't see them. The versions are the ones the release
build resolves (`:app:dependencies --configuration releaseRuntimeClasspath`),
and each license is the one the library's published Maven POM names. The
embedding itself (`io.flutter`) is part of the Flutter engine, whose license
Flutter collects.

| Component | License | Attribution |
| --- | --- | --- |
| AndroidX: activity 1.13.0; annotation and annotation-jvm 1.10.0, annotation-experimental 1.4.1; arch.core core-common and core-runtime 2.2.0; browser 1.9.0; collection and collection-jvm 1.4.2; compose.runtime runtime-annotation and runtime-annotation-android 1.9.0; concurrent-futures 1.1.0; core and core-ktx 1.18.0, core-viewtree 1.0.0; customview 1.0.0; exifinterface 1.4.2; fragment 1.7.1; interpolator 1.0.0; lifecycle-common, lifecycle-common-java8, lifecycle-livedata, lifecycle-livedata-core, lifecycle-livedata-core-ktx, lifecycle-process, lifecycle-runtime, lifecycle-viewmodel and lifecycle-viewmodel-savedstate 2.7.0; loader 1.0.0; navigationevent and navigationevent-android 1.0.0; profileinstaller 1.4.0; savedstate 1.2.1; security-crypto 1.1.0; startup-runtime 1.1.1; tracing 1.2.0; versionedparcelable 1.1.1; viewpager 1.0.0; window and window-java 1.2.0; window.extensions.core core 1.0.0 | Apache-2.0 | The Android Open Source Project, <https://developer.android.com/jetpack/androidx> |
| Kotlin standard library: kotlin-stdlib 2.4.20, kotlin-stdlib-jdk7 1.8.0 | Apache-2.0 | JetBrains, <https://kotlinlang.org/> |
| kotlinx-coroutines: kotlinx-coroutines-core, kotlinx-coroutines-core-jvm, kotlinx-coroutines-android and kotlinx-coroutines-bom 1.11.0 | Apache-2.0 | JetBrains, <https://github.com/Kotlin/kotlinx.coroutines> |
| Tink: tink-android 1.23.0 | Apache-2.0 | Google, <https://github.com/tink-crypto/tink-java> |
| Protocol Buffers: protobuf-javalite 4.33.6, inside Tink's jar, renamed to `com.google.crypto.tink.shaded.protobuf` (the version tink-java v1.23.0's `MODULE.bazel` pins) | BSD-3-Clause | Google, <https://github.com/protocolbuffers/protobuf> |
| Gson: gson 2.13.2 | Apache-2.0 | Google, <https://github.com/google/gson> |
| ReLinker: relinker 1.4.5 | Apache-2.0 | KeepSafe Software, Inc., <https://github.com/KeepSafe/ReLinker> |
| Annotations: jsr305 3.0.2, error_prone_annotations 2.41.0, org.jetbrains annotations 23.0.0, jspecify 1.0.0; and Guava's listenablefuture 1.0 | Apache-2.0 | FindBugs (<http://findbugs.sourceforge.net/>); Google (<https://errorprone.info>, <https://github.com/google/guava>); JetBrains (<https://github.com/JetBrains/java-annotations>); JSpecify (<http://jspecify.org/>) |

`assets/licenses/android-libraries-NOTICE.txt` lists each of them by its Maven
coordinates, followed by protobuf's BSD-3-Clause notice, which binary copies
must reproduce; with the Apache-2.0 text it is registered on the Open-source
licenses screen as **Android libraries**. A plugin upgrade can change the
list: `test/bundled_licenses_test.dart` checks that every library a plugin's
Gradle file asks for is named at that version or later, and the Gradle task
above gives the rest.

## Ported source code

| Component | License | Attribution |
| --- | --- | --- |
| Misaki 0.9.4 (English pronunciation rules) | Apache-2.0 | hexgrad, <https://github.com/hexgrad/misaki> |
| Kokoro 0.9.4 `pipeline.py` (phoneme chunking) | Apache-2.0 | hexgrad, <https://github.com/hexgrad/kokoro> |
| misakid 0.1.0 (Dart port of Misaki) | Apache-2.0 | ProjectKokage, <https://github.com/ProjectKokage/misakid> |

`lib/services/speech/english_g2p/` adapts their rules to read the downloaded
Kokoro pack's lexicons. Each adapted file names its source and lists its
modifications. `assets/licenses/english-g2p-NOTICE.txt` and the Apache-2.0 text
are registered on the in-app licenses screen.

## Fonts and data

| Asset | License | Attribution |
| --- | --- | --- |
| Twemoji Mozilla (`TwemojiMozilla.ttf`), modified: a flags-only subset (regional indicators U+1F1E6–U+1F1FF, U+1F3F4 and the tag characters) made with fontTools `pyftsubset`; glyphs unchanged | CC BY 4.0 (artwork), Apache-2.0 (build tooling) | Copyright 2020 Twitter, Inc and other contributors; Mozilla |
| Weather Icons (`weathericons.ttf`) | SIL OFL 1.1 | Erik Flowers; original v1 icon designs by Lukas Bischoff; <https://github.com/erikflowers/weather-icons> |
| SecLists common passwords (`common_passwords.txt.gz`) | MIT | Copyright (c) 2018 Daniel Miessler |
| Public Suffix List (`public_suffix_list.dat`), unmodified | MPL-2.0 | The Public Suffix List's contributors, <https://publicsuffix.org>; notice: `assets/licenses/public-suffix-list-NOTICE.txt` |
| Droid Sans Mono (`DroidSansMono-Regular.ttf`) | Apache-2.0 | Google / Ascender Corporation; license: `assets/licenses/apache-2.0.txt` |
| Unicode CLDR currency names | Unicode License v3 | Unicode, Inc.; license and provenance: `assets/licenses/currency-cldr-LICENSE.txt` |
| Bitcoin, Bitcoin Cash and Litecoin logos (BTC, BCH, LTC icons in Convert), traced as vector paths, not copied | Bitcoin: public domain; Bitcoin Cash: CC0 1.0; Litecoin: MIT | Bitcoin project (en.bitcoin.it Promotional graphics); Bitcoin Cash (Wikimedia Commons File:Bitcoin_Cash.png); Litecoin Foundation (Wikimedia Commons File:Litecoin_Logo.jpg); notice: `assets/licenses/currency-marks-NOTICE.txt` |
| GitHub mark and Context7 icon (`assets/brand/github-mark.svg`, `assets/brand/context7-icon.svg`; the two built-in MCP servers' logos in Settings), the owners' own SVG files; Context7's with one redundant `style` attribute dropped | MIT; the names and logos are trademarks of GitHub, Inc. and Upstash, Inc. | GitHub Inc. (Octicons `mark-github-24.svg`, <https://github.com/primer/octicons>); Upstash, Inc. (`public/context7-icon-green.svg`, <https://github.com/upstash/context7>); notice: `assets/licenses/mcp-logos-NOTICE.txt` |

Each asset's full license text is packaged under `assets/fonts/`,
`assets/security/` or `assets/licenses/` and registered on the in-app licenses
screen. Weather Icons' OFL font license is distinct from the upstream code's
MIT license and documentation's CC BY 3.0 license.

## Machine-learning models

Shipped in the app bundle:

| Model | License | Attribution |
| --- | --- | --- |
| Silero VAD (`silero_vad.onnx`) | MIT | Silero Team |
| PicoDet document layout, CDLA (`layout_cdla.onnx`) | Apache-2.0 | PaddlePaddle Authors (PaddleDetection) |

Downloaded on demand, when the user installs them:

| Model | License | Attribution |
| --- | --- | --- |
| PP-OCRv6 small, with the PP-OCRv5 Korean recognizer | Apache-2.0 | PaddlePaddle Authors (PaddleOCR); official PaddlePaddle ONNX exports; dictionary distributed by GreatV/oar-ocr v0.7.0, Korean dictionary from PaddleOCR |
| Qwen3-ASR 0.6B and 1.7B | Apache-2.0 | Qwen team, Alibaba Cloud; ONNX exports: 0.6B by sherpa-onnx (k2-fsa), 1.7B by zengshuishui (ModelScope) |
| SenseVoiceSmall | FunASR Model License v1.1 | FunAudioLLM / FunASR (Alibaba); ONNX export by sherpa-onnx. The model name SenseVoice is retained, as upstream asks |
| Kokoro-82M | Apache-2.0 | hexgrad; ONNX export by sherpa-onnx. Training data includes Koniwa (CC BY 3.0) and SIWIS (CC BY 4.0). The download also holds espeak-ng language data (GPL-3.0-or-later), which Buddy doesn't install |

Each downloaded model carries its license and provenance note beside it; the
texts are kept in `tool/model_mirror/licenses/`.
