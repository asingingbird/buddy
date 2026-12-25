import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_document.dart';

final _en = AppLocalizationsEn();
final _zh = AppLocalizationsZh();

Uint8List _png() =>
    Uint8List.fromList(image.encodePng(image.Image(width: 160, height: 30)));

/// On-device OCR whose readiness and reading the test sets.
class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  ModelReadinessState state = const ModelReadinessState.ready();
  Object? failure;

  @override
  Future<void> prewarm() async {}

  @override
  Future<ModelReadinessState> readiness() async => state;

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    if (failure case final failure?) throw failure;
    return ocrDocumentOfBlocks([
      ['Read'],
    ]);
  }
}

class _NoVision implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) =>
      const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// TR-44.7 A (owner, 2026-11-25): a read that ends in an error was announced
/// by nothing; its red sentence is now said, in the language shown.
void main() {
  late ProviderContainer container;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  group('a failed read', () {
    late _Local local;

    Future<void> pump(WidgetTester tester, {Locale? locale}) async {
      final database = AppDatabase(NativeDatabase.memory());
      local = _Local();
      final host = container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(database),
          ocrServiceProvider.overrideWithValue(local),
          llmServiceProvider.overrideWithValue(_NoVision()),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        host.dispose();
        await tester.runAsync(database.close);
      });
      await tester.runAsync(
        () => container.read(ocrEngineProvider.notifier).ready,
      );
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const OcrScreen(),
          locale: locale ?? const Locale('en'),
        ),
      );
      await settle(tester);
    }

    Future<List<String>> readAndHear(WidgetTester tester) async {
      tester.takeAnnouncements();
      await tester.runAsync(
        () => container
            .read(ocrToolControllerProvider.notifier)
            .recognize(_png()),
      );
      await settle(tester);
      return [for (final a in tester.takeAnnouncements()) a.message];
    }

    for (final (locale, l10n) in [
      (const Locale('en'), _en),
      (const Locale('zh'), _zh),
    ]) {
      testWidgets('with no vision model chosen, its sentence is said '
          '($locale)', (tester) async {
        await pump(tester, locale: locale);
        await tester.runAsync(
          () => container
              .read(ocrEngineProvider.notifier)
              .set(OcrEngineKind.vision),
        );
        expect(await readAndHear(tester), [l10n.ocrErrorNoVisionModel]);
        expect(find.text(l10n.ocrErrorNoVisionModel), findsOneWidget);
      });
    }

    testWidgets('with PP-OCRv6 missing, its sentence is said', (tester) async {
      await pump(tester);
      local.state = const ModelReadinessState.missing();
      expect(await readAndHear(tester), [_en.ocrErrorOcrUnavailable]);
      expect(find.text(_en.ocrErrorOcrUnavailable), findsOneWidget);
    });

    testWidgets('a read that throws says the red sentence on its card, as a '
        'read that finds text still says what it found', (tester) async {
      await pump(tester);
      local.failure = StateError('the engine broke');
      final heard = await readAndHear(tester);
      expect(heard, hasLength(1));
      // The sentence said is the card's red sentence.
      expect(find.text(heard.single), findsOneWidget);
      expect(
        tester.widget<Text>(find.text(heard.single)).style?.color,
        Theme.of(tester.element(find.text(heard.single))).colorScheme.error,
      );
      local.failure = null;
      expect(await readAndHear(tester), [_en.ocrFoundLines(1)]);
    });
  });
}
