import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/chat/chat_controller.dart';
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
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/image_picking.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Ocr extends OcrService {
  _Ocr() : super(resolveModel: () async => null);
  int calls = 0;
  @override
  Future<ModelReadinessState> readiness() async =>
      const ModelReadinessState.ready();
  @override
  Future<void> prewarm() async {}
  @override
  Future<OcrDocument> recognizeDocument(
    Uint8List bytes, {
    Future<void>? cancel,
    OcrScript script = OcrScript.auto,
  }) async {
    calls++;
    return const OcrDocument(
      width: 100,
      height: 100,
      lines: [
        OcrTextLine(
          id: 'line',
          text: 'Hello',
          rect: [0.1, 0.1, 0.5, 0.1],
          readingOrder: 0,
          estimatedLineHeight: 0.1,
        ),
      ],
      regions: [],
    );
  }
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

class _Llm implements LlmService {
  final requests = <String>[];
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    final payload = request.messages.last.text;
    requests.add(payload);
    yield TextDelta(
      jsonEncode([
        for (final block in jsonDecode(payload) as List)
          for (final line in (block as Map)['lines'] as List)
            {
              'ids': [(line as List).first],
              't': 'Bonjour',
            },
      ]),
    );
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
  void delta(int i) => state = state.copyWith(sending: i.isEven);
  void model(String model) => state = state.copyWith(modelRef: model);
}

class _Translations extends TranslateController {
  @override
  TranslateState build() => const TranslateState();
  @override
  void settleEmptiedCards() {}
}

/// A text card and the blank card, and a way to set the cards.
class _TwoCards extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(
        id: 'a',
        source: 'Good morning',
        translation: '早上好',
        order: 10,
      ),
      TranslationEntry(id: 'blank'),
    ],
    imageEntries: [],
  );

  void seed(List<TranslationEntry> entries) =>
      state = state.copyWith(entries: entries);

  @override
  void settleEmptiedCards() {}
}

class _Done extends OcrToolController {
  _Done(this.bytes);
  final Uint8List bytes;
  @override
  OcrToolState build() => ocrToolStateOf(
    imageBytes: bytes,
    phase: OcrPhase.done,
    blocks: const [
      ['Hello'],
    ],
  );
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

class _EmptyLlm implements LlmService {
  _EmptyLlm(this.reason, this.thinking);
  final FinishReason reason;
  final bool thinking;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield StreamDone(reason, thinkingUsedOutputLimit: thinking);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('IMP-39 reads only the header for an in-limit picture', () {
    // A complete PNG header, but no raster: decoding it cannot succeed.
    // Returning the same buffer therefore proves this path did not decode.
    final bytes = Uint8List.fromList(
      image.encodePng(image.Image(width: 32, height: 16)).take(33).toList(),
    );
    expect(fitVisionImage(bytes), same(bytes));
  });

  group('Translate image work', () {
    late AppDatabase db;
    late Directory dir;
    late AttachmentStore store;
    late _Ocr ocr;
    late _Llm llm;
    late Uint8List bytes;
    ProviderContainer container() => ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        ocrServiceProvider.overrideWithValue(ocr),
        llmServiceProvider.overrideWithValue(llm),
        translateModelRefProvider.overrideWith(_Model.new),
      ],
    );
    late PathProviderPlatform previousPaths;
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      dir = Directory.systemTemp.createTempSync('r80-translate');
      previousPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(dir.path);
      store = AttachmentStore(db);
      ocr = _Ocr();
      llm = _Llm();
      bytes = Uint8List.fromList(
        image.encodePng(image.Image(width: 32, height: 32)),
      );
    });
    tearDown(() async {
      await db.close();
      // Put back, or a later group's picture is saved into the folder
      // deleted here, which makes it again.
      PathProviderPlatform.instance = previousPaths;
      dir.deleteSync(recursive: true);
    });

    test('IMP-36 changing the target keeps OCR but retranslates', () async {
      final c = container();
      addTearDown(c.dispose);
      final ctl = c.read(translateControllerProvider.notifier);
      await pumpEventQueue(times: 50);
      final id = ctl.state.imageEntries.single.id;
      final file = await store.save(bytes: bytes, mime: 'image/png');
      await ctl.setImage(id, file);
      expect(ocr.calls, 1);
      final firstRequests = llm.requests.length;
      // Translated whole, Retry asks the model again, OCR kept (owner,
      // 2026-11-23).
      await ctl.translateImage(id);
      expect(ocr.calls, 1);
      expect(llm.requests.length, greaterThan(firstRequests));
      final afterRetry = llm.requests.length;
      ctl.setTarget(TranslateLang.fr);
      await ctl.translateImage(id);
      expect(ocr.calls, 1);
      expect(llm.requests.length, greaterThan(afterRetry));
      expect(
        ctl.state.imageEntries.single.translationLanguage,
        TranslateLang.fr,
      );
      final afterTarget = llm.requests.length;
      ctl.setSource(TranslateLang.en);
      await ctl.translateImage(id);
      expect(ocr.calls, 1);
      expect(llm.requests.length, greaterThan(afterTarget));
      final afterSource = llm.requests.length;
      await c.read(translateModelRefProvider.notifier).set('p/other');
      await ctl.translateImage(id);
      expect(ocr.calls, 1);
      expect(llm.requests.length, greaterThan(afterSource));
      final replacement = await store.save(
        bytes: Uint8List.fromList(
          image.encodePng(image.Image(width: 40, height: 20)),
        ),
        mime: 'image/png',
      );
      await ctl.setImage(id, replacement);
      expect(ocr.calls, 2, reason: 'replacing the picture invalidates OCR');
    });

    test('TR-32.5 a pick during startup keeps saved and new cards', () async {
      final old = await store.save(bytes: bytes, mime: 'image/png');
      await store.incRef(old);
      final seed = container();
      await seed
          .read(settingsRepoProvider)
          .setString(
            'translate.imageHistory',
            jsonEncode([ImageEntry(id: 'old', attachmentId: old).toJson()]),
          );
      seed.dispose();
      final c = container();
      addTearDown(c.dispose);
      final ctl = c.read(translateControllerProvider.notifier);
      await ctl.addImages([PickedImage(bytes: bytes, mime: 'image/png')]);
      for (var i = 0; i < 100; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
        if (ctl.state.imageEntries
                    .where((e) => e.attachmentId != null)
                    .length ==
                2 &&
            ctl.state.imageEntries.every(
              (e) => e.phase != TranslatePhase.working,
            )) {
          break;
        }
      }
      final attached = ctl.state.imageEntries
          .where((e) => e.attachmentId != null)
          .toList();
      expect(attached, hasLength(2));
      expect(attached.any((e) => e.id == 'old'), isTrue);
      await pumpEventQueue(times: 50);
      final saved = await c
          .read(settingsRepoProvider)
          .getString('translate.imageHistory');
      expect(jsonDecode(saved!) as List, hasLength(2));
      AttachmentStore.startNewRun();
      await store.recountReferences();
      for (final entry in attached) {
        expect(await store.bytesOf(entry.attachmentId!), isNotNull);
      }
    });
  });

  testWidgets('TR-33 background chat deltas do not rebuild Translate', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final chat = _Chat();
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(() => chat),
        translateControllerProvider.overrideWith(_Translations.new),
      ],
    );
    addTearDown(() async {
      // Unmounted first; closed on real time, after the OCR tool's
      // picture and history writes.
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(c, const TranslateScreen()));
    await tester.pumpAndSettle();
    var rebuilds = 0;
    final old = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is TranslateScreen) rebuilds++;
      old?.call(element, builtOnce);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = old);
    for (var i = 0; i < 30; i++) {
      chat.delta(i);
      await tester.pump();
    }
    expect(rebuilds, 0);
    chat.model('p/other');
    await tester.pump();
    expect(rebuilds, 1, reason: 'a real followed-model change still rebuilds');
  });

  // TR-44 line 12: each caret move published the card's unchanged text, and
  // the page watched the whole Translate state, so every caret move,
  // keystroke and streamed word built the page again.
  testWidgets('TR-44 line 12: a caret move changes nothing, and a card\'s '
      'text does not rebuild the page', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(_Chat.new),
        translateControllerProvider.overrideWith(_TwoCards.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(c, const TranslateScreen()));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == 'Good morning',
      ),
    );
    await tester.pumpAndSettle();
    var changes = 0;
    final sub = c.listen(translateControllerProvider, (_, _) => changes++);
    addTearDown(sub.close);
    var rebuilds = 0;
    final old = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      if (element.widget is TranslateScreen) rebuilds++;
      old?.call(element, builtOnce);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = old);
    for (var i = 0; i < 12; i++) {
      tester.testTextInput.updateEditingValue(
        TextEditingValue(
          text: 'Good morning',
          selection: TextSelection.collapsed(offset: i),
        ),
      );
      await tester.pump();
    }
    expect(changes, 0, reason: 'the text is unchanged');

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'Good morning!',
        selection: TextSelection.collapsed(offset: 13),
      ),
    );
    await tester.pump();
    expect(changes, 1);
    expect(
      c.read(translateControllerProvider).entries.first.source,
      'Good morning!',
    );
    expect(rebuilds, 0, reason: "a card's text is the card's");

    // What Search has to look through still rebuilds the page.
    final ctl = c.read(translateControllerProvider.notifier) as _TwoCards;
    ctl.seed(const [TranslationEntry(id: 'blank')]);
    await tester.pump();
    expect(rebuilds, 1);
    expect(
      tester
          .widget<HistorySearchToggle>(find.byType(HistorySearchToggle))
          .enabled,
      isFalse,
    );
  });

  testWidgets('REG-291.19 twenty window widths use at most two preview keys', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final bytes = Uint8List.fromList(
      image.encodePng(image.Image(width: 32, height: 24)),
    );
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrServiceProvider.overrideWithValue(_Ocr()),
        ocrToolControllerProvider.overrideWith(() => _Done(bytes)),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    addTearDown(() async {
      // Unmounted first; closed on real time, after the OCR tool's
      // picture and history writes.
      await tester.pumpWidget(const SizedBox());
      c.dispose();
      await tester.runAsync(db.close);
    });
    await tester.pumpWidget(l10nProviderHost(c, const OcrScreen()));
    await tester.pumpAndSettle();
    final keys = <Object>{};
    for (var w = 900.0; w <= 1300; w += 20) {
      tester.view.physicalSize = Size(w, 800);
      await tester.pump();
      final picture = tester.widget<Image>(find.byType(Image).first).image;
      keys.add(await picture.obtainKey(const ImageConfiguration()));
    }
    expect(keys.length, lessThanOrEqualTo(2));
  });
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final (reason, thinking) in [
      (FinishReason.length, false),
      (FinishReason.contentFilter, false),
      (FinishReason.length, true),
    ]) {
      testWidgets(
        'TR-34.1 empty Vision result warns: $locale $reason thinking=$thinking',
        (tester) async {
          final db = AppDatabase(NativeDatabase.memory());
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              ocrEngineProvider.overrideWith(_Vision.new),
              ocrVisionModelProvider.overrideWith(_VisionModel.new),
              llmServiceProvider.overrideWithValue(_EmptyLlm(reason, thinking)),
            ],
          );
          addTearDown(() async {
            // Unmounted first; closed on real time, after the OCR tool's
            // picture and history writes.
            await tester.pumpWidget(const SizedBox());
            c.dispose();
            await tester.runAsync(db.close);
          });
          final bytes = Uint8List.fromList(
            image.encodePng(image.Image(width: 32, height: 24)),
          );
          await tester.runAsync(
            () => c.read(ocrToolControllerProvider.notifier).recognize(bytes),
          );
          await tester.pumpWidget(
            l10nProviderHost(c, const OcrScreen(), locale: locale),
          );
          await tester.pumpAndSettle();
          final l10n = AppLocalizations.of(
            tester.element(find.byType(OcrScreen)),
          );
          expect(find.text(l10n.ocrErrorNoText), findsNothing);
          expect(
            find.text(
              reason == FinishReason.length
                  ? thinking
                        ? l10n.chatThinkingUsedOutputLimit
                        : l10n.chatReplyLimit
                  : l10n.chatReplySafety,
            ),
            findsOneWidget,
          );
        },
      );
    }
  }
}
