import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/ocr/ocr_history_card.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_card_bars.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_document.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/following_list_view.dart'
    show ScrollToBottomButton;
import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/ocr_tool_document.dart';
import 'support/tooltip_finder.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
);

class _Local extends OcrService {
  _Local(this.document) : super(resolveModel: () async => null);
  final OcrDocument document;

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
  }) async => document;
}

class _Vision implements LlmService {
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    requests.add(req);
    return Stream.value(const TextDelta('Read by vision'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    providers: [
      ent.Provider(
        id: 'cloud',
        name: 'Cloud',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.invalid',
        keyRef: 'cloud.key',
      ),
    ],
    models: [
      ent.Model(
        id: 'vision',
        providerId: 'cloud',
        apiName: 'vision',
        displayName: 'Vision Reader',
        kind: ModelKind.chat,
        caps: ent.ModelCapabilities(vision: true),
      ),
    ],
  );
}

class _SaveTo extends FileSelectorPlatform {
  _SaveTo(this.path);
  final String path;
  String? name;
  List<XTypeGroup>? groups;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    name = options.suggestedName;
    groups = acceptedTypeGroups;
    return FileSaveLocation(path);
  }
}

/// Review 2026-11-23, the OCR tool's ideas: what it read can be saved as a
/// text file, and when on-device OCR finds nothing, the vision model the user
/// set is offered. Its text goes to Translate by Copy and paste (owner,
/// 2026-11-24: the card's Translate went).
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Vision vision;

  ProviderContainer containerFor(OcrDocument read) => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      ocrServiceProvider.overrideWithValue(_Local(read)),
      llmServiceProvider.overrideWithValue(vision),
      providersControllerProvider.overrideWith(_Providers.new),
    ],
  );

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    vision = _Vision();
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// The OCR tool at /ocr.
  Future<GoRouter> pumpTool(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/ocr',
      routes: [GoRoute(path: '/ocr', builder: (_, _) => const OcrScreen())],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ),
    );
    return router;
  }

  Future<void> read(WidgetTester tester) async {
    await tester.runAsync(
      () => container.read(ocrToolControllerProvider.notifier).recognize(_png),
    );
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  testWidgets('Save keeps the text as it is shown in a text file', (
    tester,
  ) async {
    container = containerFor(
      ocrDocumentOfBlocks([
        ['First line', 'second line'],
        ['Another'],
      ]),
    );
    final dir = Directory.systemTemp.createTempSync('ocr-save');
    addTearDown(() => dir.deleteSync(recursive: true));
    final files = _SaveTo('${dir.path}/read.txt');
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = files;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() {
      FileSelectorPlatform.instance = old;
      debugDefaultTargetPlatformOverride = null;
    });
    await pumpTool(tester);
    await read(tester);
    await tester.tap(findTooltip('Save'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    // With the save's date and time (TR-41 line 11 B).
    expect(files.name, matches(RegExp(r'^buddy_ocr_\d{8}-\d{6}\.txt$')));
    expect(files.groups?.single.extensions, ['txt']);
    // Each block a paragraph, as the detected text shows it (owner,
    // 2026-11-24).
    expect(
      File('${dir.path}/read.txt').readAsStringSync(),
      'First line second line\n\nAnother',
    );
    debugDefaultTargetPlatformOverride = null;
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets("a read card's bar has no action that sends its text to "
      'Translate: it is copied and pasted there (owner, 2026-11-24)', (
    tester,
  ) async {
    container = containerFor(
      ocrDocumentOfBlocks([
        ['Hello', 'world'],
      ]),
    );
    await pumpTool(tester);
    await read(tester);
    final card = find.byType(OcrHistoryCard);
    expect(card, findsOneWidget);
    expect(
      find.descendant(of: card, matching: findTooltip('Copy all')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: card, matching: find.byIcon(AppIcons.navTranslate)),
      findsNothing,
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('when on-device OCR finds nothing, the vision model set is '
      'offered, and reads that picture alone: the tool stays on the device '
      'for the next (TR-41 line 5 A)', (tester) async {
    container = containerFor(const OcrDocument.empty());
    await container.read(ocrVisionModelProvider.notifier).set('cloud/vision');
    await container.read(providersControllerProvider.future);
    await pumpTool(tester);
    await read(tester);
    final offer = find.byKey(const ValueKey('ocr-try-vision'));
    expect(offer, findsOneWidget);
    expect(find.text('Try with Vision Reader'), findsOneWidget);
    await tester.tap(offer);
    for (var i = 0; i < 50 && vision.requests.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(vision.requests, hasLength(1));
    expect(
      container.read(ocrToolControllerProvider).latest?.text,
      'Read by vision',
    );
    // The choice is not changed, nor saved.
    expect(container.read(ocrEngineProvider), OcrEngineKind.local);
    expect(
      await tester.runAsync(
        () => container.read(settingsRepoProvider).getString('ocr.engine'),
      ),
      isNot('vision'),
    );
    // The next picture is read on the device.
    await read(tester);
    expect(vision.requests, hasLength(1));
    expect(container.read(ocrToolControllerProvider).entries, hasLength(2));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Scroll to bottom never covers a card\'s Try with '
      '(XC-69.7 A)', (tester) async {
    container = containerFor(const OcrDocument.empty());
    await container.read(ocrVisionModelProvider.notifier).set('cloud/vision');
    await container.read(providersControllerProvider.future);
    await pumpTool(tester);
    // A window the two cards overflow.
    tester.view.physicalSize = const Size(900, 1000);
    await tester.pump();
    await read(tester);
    await read(tester);
    final offers = find.byKey(const ValueKey('ocr-try-vision'));
    // The newest card's offer (the list's last: it is read down) moved down
    // to the foot of the list, the add card under it out of view: the arrow
    // shows, in the offer's row, and the card's Delete, under it, is out of
    // that row.
    final list = tester.getRect(find.byType(ListView));
    final offer = tester.getRect(offers.last);
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    position.jumpTo(position.pixels - (list.bottom - 24 - offer.bottom));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(offers.last).bottom,
      moreOrLessEquals(list.bottom - 24),
      reason: "in the arrow's row",
    );
    final arrow = find.byType(ScrollToBottomButton);
    expect(arrow.hitTestable(), findsOneWidget);
    final at = tester.getRect(arrow);
    for (final offer in tester.widgetList(offers)) {
      final rect = tester.getRect(find.byWidget(offer));
      expect(rect.overlaps(at), isFalse, reason: '$rect under $at');
    }
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('no offer without a vision model', (tester) async {
    container = containerFor(const OcrDocument.empty());
    await pumpTool(tester);
    await read(tester);
    expect(find.text('No text found in the image.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ocr-try-vision')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final width in const [320.0, 360.0, 390.0]) {
      testWidgets("a read card's bar is one row of 48 px targets side by "
          'side at $width px ($locale) (TR-41 line 7 A)', (tester) async {
        container = containerFor(
          ocrDocumentOfBlocks([
            ['A line of text'],
          ]),
        );
        tester.view.physicalSize = Size(width, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              localizationsDelegates: const [
                AppLocalizations.delegate,
                GlobalMaterialLocalizations.delegate,
                GlobalWidgetsLocalizations.delegate,
                GlobalCupertinoLocalizations.delegate,
              ],
              supportedLocales: AppLocalizations.supportedLocales,
              locale: locale,
              home: const OcrScreen(),
            ),
          ),
        );
        await read(tester);
        final card = find.byType(OcrHistoryCard);
        final picture = tester.getRect(
          find.descendant(of: card, matching: find.byType(ImageViewerButton)),
        );
        final bar =
            [
                for (final control in tester.widgetList<TranslateCardControl>(
                  find.descendant(
                    of: card,
                    matching: find.byType(TranslateCardControl),
                  ),
                ))
                  tester.getRect(find.byWidget(control)),
              ].where((rect) => rect.bottom <= picture.top).toList()
              ..sort((a, b) => a.left.compareTo(b.left));
        expect(bar, hasLength(5));
        for (final rect in bar) {
          expect(rect.size, const Size(48, 48));
          expect(rect.top, bar.first.top, reason: 'one row');
        }
        for (var i = 1; i < bar.length; i++) {
          expect(bar[i].left - bar[i - 1].left, 48, reason: 'no gap');
        }
        await tester.pumpWidget(const SizedBox());
      });
    }
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('the heading and its actions fit a 320 px phone at text '
        '×2.0 ($locale)', (tester) async {
      container = containerFor(
        ocrDocumentOfBlocks([
          ['A line of text'],
        ]),
      );
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            locale: locale,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: const OcrScreen(),
          ),
        ),
      );
      await read(tester);
      expect(
        find.byKey(const ValueKey('ocr-detected-text')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
