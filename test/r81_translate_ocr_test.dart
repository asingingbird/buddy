import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';

import 'r80_photo_test.dart' show photo;
import 'r82_photo_metadata_test.dart' show chunk;
import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';

/// Keeps pictures in memory, so a read picture is saved as on a device: one
/// that can't be saved raises a warning (owner, 2026-11-30, TR-54.4 A).
class _Store extends AttachmentStore {
  _Store(super.db);
  final _pictures = <String, Uint8List>{};
  @override
  Future<String> saveReference({
    required Uint8List bytes,
    required String mime,
  }) async {
    final id = 'picture-${_pictures.length}';
    _pictures[id] = bytes;
    return id;
  }

  @override
  Future<Uint8List?> bytesOf(String id) async => _pictures[id];
  @override
  Future<void> incRef(String id) async {}
  @override
  Future<void> decRef(String id) async {}
}

class _Vision extends OcrEngineNotifier {
  @override
  OcrEngineKind build() {
    ready = Future<void>.value();
    return OcrEngineKind.vision;
  }
}

class _VisionModel extends OcrVisionModelNotifier {
  @override
  String? build() => 'p/m';
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _Llm implements LlmService {
  String text = '';
  bool thinking = true;
  FinishReason reason = FinishReason.length;
  final pictures = <Uint8List>[];
  Completer<void>? gate;
  LlmError? error;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    for (final message in request.messages) {
      for (final part in message.parts.whereType<InlineImagePart>()) {
        pictures.add(Uint8List.fromList(part.bytes));
      }
    }
    if (error case final cause?) {
      yield StreamError(cause);
      return;
    }
    if (text.isNotEmpty) yield TextDelta(text);
    if (gate case final pending?) await pending.future;
    yield StreamDone(reason, thinkingUsedOutputLimit: thinking);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late _Llm llm;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    llm = _Llm();
  });
  tearDown(() => db.close());
  ProviderContainer host({AppLocalizations? l10n}) => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      attachmentStoreProvider.overrideWithValue(_Store(db)),
      if (l10n != null) appLocalizationsProvider.overrideWithValue(l10n),
      ocrEngineProvider.overrideWith(_Vision.new),
      ocrVisionModelProvider.overrideWith(_VisionModel.new),
      translateModelRefProvider.overrideWith(_Model.new),
      llmServiceProvider.overrideWithValue(llm),
      ocrReadinessProvider.overrideWithValue(
        const AsyncData(ModelReadinessState.checking()),
      ),
    ],
  );
  Uint8List png() => image.encodePng(image.Image(width: 32, height: 24));

  for (final language in ['en', 'zh']) {
    test('XC-66.2 OCR $language context advice stays tool neutral', () async {
      final l10n = await AppLocalizations.delegate.load(Locale(language));
      final c = host(l10n: l10n);
      addTearDown(c.dispose);
      llm.error = const LlmError(
        LlmErrorKind.contextLengthExceeded,
        'private cause',
      );
      final controller = c.read(ocrToolControllerProvider.notifier);
      await controller.recognize(png());
      // Kept as its cause, worded when shown (XC-69.5).
      expect(
        ocrErrorText(l10n, controller.state.latest!),
        language == 'en'
            ? 'This text is too long for the current model. Choose a model that handles longer text.'
            : '当前模型放不下这么长的文字。请换用能处理更长文字的模型。',
      );
    });
    for (final partial in ['', 'Partial words']) {
      testWidgets('TR-34.1-thinking $language output=$partial resets', (
        tester,
      ) async {
        final c = host();
        addTearDown(c.dispose);
        llm.text = partial;
        final controller = c.read(ocrToolControllerProvider.notifier);
        final original = png();
        await tester.runAsync(() async {
          // Loaded on real time, as the delete below offers Undo.
          c.read(notificationServiceProvider);
          await controller.recognize(original);
        });
        await tester.pumpWidget(
          l10nProviderHost(c, const OcrScreen(), locale: Locale(language)),
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(OcrScreen)),
        );
        expect(find.text(l10n.chatThinkingUsedOutputLimit), findsOneWidget);
        expect(find.text(l10n.chatReplyLimit), findsNothing);
        expect(controller.state.text, partial);
        expect(controller.state.imageBytes, same(original));
        llm.thinking = false;
        // The same picture read again: its card's Run again.
        await tester.runAsync(
          () => controller.rerun(controller.state.latest!.id),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.chatThinkingUsedOutputLimit), findsNothing);
        expect(find.text(l10n.chatReplyLimit), findsOneWidget);
        llm.reason = FinishReason.contentFilter;
        llm.thinking = true;
        await tester.runAsync(
          () => controller.rerun(controller.state.latest!.id),
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.chatReplySafety), findsOneWidget);
        expect(find.text(l10n.chatThinkingUsedOutputLimit), findsNothing);
        controller.delete(controller.state.latest!.id);
        await tester.pumpAndSettle();
        expect(find.text(l10n.chatReplySafety), findsNothing);
        expect(controller.state.imageBytes, isNull);
        await tester.pumpWidget(const SizedBox());
        await settleOcrHistory(tester);
      });
    }
    testWidgets(
      'TR-34.2 $language Stop preserves words and history, clears on run',
      (tester) async {
        final c = host();
        addTearDown(c.dispose);
        final controller = c.read(translateControllerProvider.notifier);
        await tester.runAsync(() => pumpEventQueue());
        controller.setSourceText('initial', 'Source');
        llm.text = 'Partial translation';
        llm.gate = Completer<void>();
        final run = controller.translate('initial');
        await tester.runAsync(() => pumpEventQueue());
        controller.cancelText('initial');
        llm.gate!.complete();
        await tester.runAsync(() => run);
        final entry = controller.state.entries.first;
        expect(entry.translation, 'Partial translation');
        expect(entry.toJson()['stopped'], true);
        expect(
          TranslationEntry.fromJson(entry.toJson()).toJson()['stopped'],
          true,
        );
        expect(
          TranslationEntry.fromJson({
            'id': 'old',
            'src': 'old',
          }).toJson()['stopped'],
          isNull,
        );
        await tester.runAsync(() => pumpEventQueue());
        final raw = await tester.runAsync(
          () => c.read(settingsRepoProvider).getString('translate.history'),
        );
        expect(
          parseTranslationHistoryJson(raw!).first.toJson()['stopped'],
          true,
        );
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const TranslateScreen(),
            locale: Locale(language),
          ),
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(
          tester.element(find.byType(TranslateScreen)),
        );
        expect(find.text(l10n.actionStopped), findsOneWidget);
        expect(find.text('Partial translation'), findsOneWidget);
        final stoppedRestore = host();
        addTearDown(stoppedRestore.dispose);
        final stoppedController = stoppedRestore.read(
          translateControllerProvider.notifier,
        );
        await tester.runAsync(() => pumpEventQueue());
        expect(stoppedController.state.entries.first.toJson()['stopped'], true);
        expect(
          stoppedController.state.entries.first.translation,
          'Partial translation',
        );
        final stopped = tester.widget<Text>(find.text(l10n.actionStopped));
        expect(
          stopped.style?.color,
          Theme.of(
            tester.element(find.text(l10n.actionStopped)),
          ).colorScheme.onSurfaceVariant,
        );
        controller.cancelText('initial');
        expect(controller.state.entries.first.toJson()['stopped'], true);
        llm.gate = Completer<void>();
        final next = controller.translate('initial');
        await tester.runAsync(() => pumpEventQueue());
        await tester.pump();
        // The run clears the card's mark; saved while it runs, the card
        // reads Stopped, as its Stop would leave it (TR-44.8 A).
        expect(controller.state.entries.first.stopped, isFalse);
        expect(controller.state.entries.first.toJson()['stopped'], true);
        expect(find.text(l10n.actionStopped), findsNothing);
        llm.gate!.complete();
        await tester.runAsync(() => next);
        final restored = host();
        addTearDown(restored.dispose);
        final restoredController = restored.read(
          translateControllerProvider.notifier,
        );
        await tester.runAsync(() => pumpEventQueue());
        expect(
          restoredController.state.entries.first.translation,
          'Partial translation',
        );
        // A completed replacement is not stopped; cancellation never marks idle cards.
        restoredController.cancelText(
          restoredController.state.entries.first.id,
        );
        expect(
          restoredController.state.entries.first.toJson()['stopped'],
          isNull,
        );
      },
    );
  }
  for (final pngFormat in [true, false]) {
    test('OCR sends a ${pngFormat ? "PNG" : "WebP"} as it was picked, its '
        'metadata included (owner, 2026-11-27)', () async {
      final c = host();
      addTearDown(c.dispose);
      final picture = image.Image(width: 2, height: 1, numChannels: 4)
        ..setPixelRgba(0, 0, 10, 20, 30, 40)
        ..setPixelRgba(1, 0, 50, 60, 70, 80);
      final ordinary = pngFormat
          ? image.encodePng(picture)
          : image.encodeWebP(picture);
      final hidden = chunk(
        pngFormat ? 'tEXt' : 'EXIF',
        utf8.encode('GPS private camera'),
        pngFormat,
      );
      final original = Uint8List.fromList([
        ...ordinary.take(pngFormat ? 33 : 12),
        if (pngFormat) ...hidden,
        ...ordinary.skip(pngFormat ? 33 : 12),
        if (!pngFormat) ...hidden,
      ]);
      if (!pngFormat) {
        ByteData.sublistView(
          original,
        ).setUint32(4, original.length - 8, Endian.little);
      }
      final controller = c.read(ocrToolControllerProvider.notifier);
      await controller.recognize(
        original,
        mime: pngFormat ? 'image/png' : 'image/webp',
      );
      final sent = llm.pictures.single;
      expect(sent, original);
      expect(controller.state.imageBytes, same(original));
      expect(latin1.decode(original), contains('GPS private camera'));
    });
  }

  test('an ordinary OCR photo goes out as it was picked, its location, camera '
      'and orientation included (owner, 2026-11-27)', () async {
    final c = host();
    addTearDown(c.dispose);
    final original = photo();
    final controller = c.read(ocrToolControllerProvider.notifier);
    await controller.recognize(original, mime: 'image/jpeg');
    final sent = llm.pictures.single;
    expect(sent, original);
    expect(controller.state.imageBytes, same(original));
    expect(controller.state.imageMime, 'image/jpeg');
    expect(
      image.decodeJpgExif(original)?.gpsIfd.gpsLatitude,
      closeTo(40.7829, 0.001),
    );
  });

  test('a fitted OCR image goes out as the fit made it, leaves the preview '
      'unchanged (owner, 2026-11-27)', () async {
    final c = host();
    addTearDown(c.dispose);
    final picture = image.Image(width: 8001, height: 2);
    picture.exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
    picture.exif.imageIfd.orientation = 6;
    picture.exif.imageIfd.make = 'private camera';
    final original = image.encodeJpg(picture);
    final expected = fitVisionImage(original);
    final controller = c.read(ocrToolControllerProvider.notifier);
    await controller.recognize(original, mime: 'image/jpeg');
    final sent = llm.pictures.single;
    expect(sent, expected);
    final decoded = image.decodeJpg(sent)!;
    expect(decoded.width, 2);
    expect(decoded.height, 8000);
    expect(decoded.getBytes(), image.decodeJpg(expected)!.getBytes());
    expect(controller.state.imageBytes, same(original));
    expect(image.decodeJpgExif(original)?.gpsIfd.gpsLatitude, isNotNull);
  });
}
