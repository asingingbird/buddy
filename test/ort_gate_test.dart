import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/ort_support.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';

/// The ORT gate: on a macOS older than the bundled ONNX Runtime supports, every
/// on-device speech/OCR path must refuse BEFORE it touches sherpa.
///
/// This is not a graceful-degradation nicety. `libsherpa-onnx-c-api.dylib` links
/// `libonnxruntime` NON-weakly, so on macOS < 15.5 dyld aborts the PROCESS the
/// moment that dylib loads — it cannot be caught with a try. The gate therefore
/// has to be airtight: one unguarded path is a crash, not a degraded feature.
///
/// The `minos 15.5` itself is an upstream packaging regression (sherpa_onnx_macos
/// 1.12.37 shipped ORT with minos 13.4; 1.12.38 bumped it to 15.5), which is why
/// this is gated rather than fixed by raising the deployment target — six of the
/// eleven tools need no ORT at all.
void main() {
  tearDown(() => OrtSupport.debugOverride(null));

  group('OrtSupport', () {
    test('non-macOS hosts are always supported (their ORT loads)', () {
      // Guarded so the assertion is meaningful on whichever host runs the suite.
      if (OrtSupport.currentMacOsVersion == null) {
        expect(OrtSupport.isAvailable, isTrue);
      }
    });

    test('reports the required version for the message', () {
      expect(OrtSupport.requiredMacOsVersion, '15.5');
    });

    test('the 15.4-vs-15.5 boundary falls exactly on the dylib\'s minos', () {
      // THE property the whole gate rests on. It can only be asserted through
      // the pure seam: a test host is whatever Mac CI happens to be, so an
      // inline Platform read would leave this permanently unverified.
      String os(String v) => 'Version $v (Build 24F74)';

      for (final tooOld in ['11.0', '13.4', '14.7', '15.0', '15.4']) {
        expect(
          OrtSupport.supportsMacOsVersion(os(tooOld)),
          isFalse,
          reason: '$tooOld cannot load an ORT built for 15.5',
        );
      }
      for (final ok in ['15.5', '15.6', '15.10', '16.0', '26.6']) {
        expect(
          OrtSupport.supportsMacOsVersion(os(ok)),
          isTrue,
          reason: '$ok satisfies minos 15.5',
        );
      }
    });

    test('minor versions compare numerically, not as text', () {
      // '15.10' < '15.5' as strings — the bug this guards against.
      expect(OrtSupport.parseMacOsVersion('Version 15.10 (Build x)'), (
        major: 15,
        minor: 10,
      ));
      expect(
        OrtSupport.supportsMacOsVersion('Version 15.10 (Build x)'),
        isTrue,
      );
    });

    test('an unreadable version assumes capable, so we never disable a working '
        'feature on a macOS we failed to parse', () {
      expect(
        OrtSupport.parseMacOsVersion('Version Tahoe (Build 25G72)'),
        isNull,
      );
      expect(
        OrtSupport.supportsMacOsVersion('Version Tahoe (Build 25G72)'),
        isTrue,
      );
    });

    test('the real host string parses (the format assumption is live)', () {
      final parsed = OrtSupport.parseMacOsVersion(
        Platform.operatingSystemVersion,
      );
      if (Platform.isMacOS) {
        expect(
          parsed,
          isNotNull,
          reason: 'macOS reports "Version <major>.<minor> (Build …)"',
        );
        expect(
          OrtSupport.currentMacOsVersion,
          '${parsed!.major}.${parsed.minor}',
        );
      }
    });

    test(
      'the override drives the gate, so features can be tested both ways',
      () {
        OrtSupport.debugOverride(false);
        expect(OrtSupport.isAvailable, isFalse);
        OrtSupport.debugOverride(true);
        expect(OrtSupport.isAvailable, isTrue);
      },
    );
  });

  group('OCR is gated, and never spawns the ORT-linked isolate', () {
    test('status() reports unsupported — not needsModel, which would prompt a '
        'download that cannot help', () async {
      OrtSupport.debugOverride(false);
      // resolveModel would say "installed"; the OS is the real blocker.
      final svc = OcrService(
        resolveModel: () async =>
            const OcrModelFiles(detPath: 'det', recPath: 'rec', dict: ['a']),
      );

      expect(await svc.status(), OcrStatus.unsupported);
    });

    test('recognizing says OCR cannot run instead of spawning the '
        'worker', () async {
      OrtSupport.debugOverride(false);
      var resolved = 0;
      final svc = OcrService(
        resolveModel: () async {
          resolved++;
          return const OcrModelFiles(
            detPath: 'det',
            recPath: 'rec',
            dict: ['a'],
          );
        },
      );

      // Reaching the isolate spawn here would abort the process on a real
      // unsupported host, so stopping short of it IS the safety property:
      // each request says OCR cannot run (review 2026-11-23: it came back
      // as a picture with no text).
      await expectLater(
        svc.recognizeDocument(_bytes),
        throwsA(isA<OcrUnavailableException>()),
      );
      await svc.prewarm(); // must not spawn either

      expect(
        resolved,
        0,
        reason: 'the gate must short-circuit BEFORE resolving/loading models',
      );
    });

    test('with ORT available the gate is transparent (needsModel still '
        'reported when no model is installed)', () async {
      OrtSupport.debugOverride(true);
      final svc = OcrService(resolveModel: () async => null);

      expect(await svc.status(), OcrStatus.needsModel);
    });
  });

  group('the message tells the user what actually happened', () {
    late AppLocalizations en;
    late AppLocalizations zh;

    setUpAll(() async {
      en = await AppLocalizations.delegate.load(const Locale('en'));
      zh = await AppLocalizations.delegate.load(const Locale('zh'));
    });

    test(
      'it names both versions and the cloud alternative, in both locales',
      () {
        for (final l10n in [en, zh]) {
          final msg = l10n.speechRemedyUnsupportedOs(
            speechCapabilityLabel(l10n, SpeechCapability.readAloud),
            '15.5',
            '14.6',
          );
          expect(msg, contains('15.5'));
          expect(msg, contains('14.6'));
          expect(msg, contains('macOS'));
        }
      },
    );

    test('the Chinese message is actually Chinese', () {
      final msg = zh.speechRemedyUnsupportedOs('朗读', '15.5', '14.6');
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(msg), isTrue);
    });

    test('the OCR tool is told about the vision engine; image translation, '
        'which has no fallback, is not', () {
      final tool = en.ocrErrorUnsupportedOsUseVision('15.5', '14.6');
      final translate = en.ocrErrorUnsupportedOs('15.5', '14.6');

      expect(
        tool.toLowerCase(),
        contains('vision'),
        reason: 'the OCR tool has a working non-ORT engine to point at',
      );
      expect(
        translate.toLowerCase(),
        isNot(contains('vision')),
        reason: 'image translation has no vision path — offering one lies',
      );
      expect(translate, contains('15.5'));
    });
  });
}

final _bytes = Uint8List.fromList(const [1, 2, 3]);
