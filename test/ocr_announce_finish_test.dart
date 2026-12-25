import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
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

Uint8List _png() =>
    Uint8List.fromList(image.encodePng(image.Image(width: 160, height: 30)));

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);

  @override
  Future<void> prewarm() async {}

  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();

  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async => const OcrDocument.empty();
}

/// A vision model that ends its reply with [events].
class _Vision implements LlmService {
  _Vision(this.events);
  final List<LlmStreamEvent> events;

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) =>
      Stream.fromIterable(events);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The owner's TR-47.3 A (2026-11-27): a vision read that stops at the
/// provider's safety filter, or whose thinking uses the output limit,
/// shows its red sentence above the picture and no "No text found", but a
/// screen reader was told "No text found in the image."; a read cut at the
/// output limit with some text was announced as "Found 2 lines" alone. It
/// now hears the card's red sentence, chosen by the code that shows it.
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

  Future<void> pump(
    WidgetTester tester,
    List<LlmStreamEvent> events,
    Locale locale,
  ) async {
    final database = AppDatabase(NativeDatabase.memory());
    final host = container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(database),
        ocrServiceProvider.overrideWithValue(_Local()),
        llmServiceProvider.overrideWithValue(_Vision(events)),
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
    await tester.runAsync(() async {
      await container.read(ocrVisionModelProvider.notifier).set('p/m');
      await container
          .read(ocrEngineProvider.notifier)
          .set(OcrEngineKind.vision);
    });
    await tester.pumpWidget(
      l10nProviderHost(container, const OcrScreen(), locale: locale),
    );
    await settle(tester);
  }

  Future<List<String>> readAndHear(WidgetTester tester) async {
    tester.takeAnnouncements();
    await tester.runAsync(
      () =>
          container.read(ocrToolControllerProvider.notifier).recognize(_png()),
    );
    await settle(tester);
    return [for (final a in tester.takeAnnouncements()) a.message];
  }

  for (final (locale, l10n) in <(Locale, AppLocalizations)>[
    (const Locale('en'), AppLocalizationsEn()),
    (const Locale('zh'), AppLocalizationsZh()),
  ]) {
    group('${locale.languageCode}:', () {
      testWidgets('a safety stop with no text is announced as the card '
          'says it', (tester) async {
        await pump(tester, const [
          StreamDone(FinishReason.contentFilter),
        ], locale);
        expect(await readAndHear(tester), [l10n.chatReplySafety]);
        expect(find.text(l10n.chatReplySafety), findsOneWidget);
        expect(find.text(l10n.ocrErrorNoText), findsNothing);
      });

      testWidgets('thinking that used the output limit, with no text, is '
          'announced as the card says it', (tester) async {
        await pump(tester, const [
          StreamDone(FinishReason.length, thinkingUsedOutputLimit: true),
        ], locale);
        expect(await readAndHear(tester), [l10n.chatThinkingUsedOutputLimit]);
        expect(find.text(l10n.chatThinkingUsedOutputLimit), findsOneWidget);
      });

      testWidgets('a read cut at the output limit is announced with its '
          'lines, then the red sentence', (tester) async {
        await pump(tester, const [
          TextDelta('Line one\nLine two'),
          StreamDone(FinishReason.length),
        ], locale);
        expect(await readAndHear(tester), [
          l10n.ocrFoundLinesThen(l10n.ocrFoundLines(2), l10n.chatReplyLimit),
        ]);
        expect(find.text(l10n.chatReplyLimit), findsOneWidget);
      });

      testWidgets('a read that ends as it should is announced as before', (
        tester,
      ) async {
        await pump(tester, const [
          TextDelta('Line one\nLine two'),
          StreamDone(FinishReason.stop),
        ], locale);
        expect(await readAndHear(tester), [l10n.ocrFoundLines(2)]);
      });
    });
  }
}
