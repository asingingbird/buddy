import 'dart:async';
import 'dart:ui' as ui;

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/draw/draw_lightbox.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/image_content_palette.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
}

class _DropdownDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m', size: '1024x1024'),
    capabilities: ImageCapabilities(sizes: ['1024x1024', '1536x1024']),
  );
}

/// OpenAI lists `auto` last among its sizes; the draft holds the sentinel.
class _OwnAutoSizeDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m', size: kAutoImageOption),
    capabilities: ImageCapabilities(
      sizes: ['1024x1024', '1536x1024', '1024x1536', 'auto'],
    ),
  );
}

class _OwnAutoAspectDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(
      modelRef: 'p/m',
      aspectRatio: kAutoImageOption,
      imageSize: kAutoImageOption,
    ),
    capabilities: ImageCapabilities(
      aspectRatios: ['16:9', 'auto', '1:1'],
      imageSizes: ['1K', 'auto', '2K'],
    ),
  );
}

class _AspectDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m', aspectRatio: '1:1'),
    capabilities: ImageCapabilities(
      aspectRatios: ['1:3', '1:2', '2:3', '1:1', '3:2', '3:1'],
    ),
  );
}

class _ReferenceDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4, supportsMask: true),
  );
}

class _LightboxImages extends AttachmentStore {
  _LightboxImages(super.db);

  @override
  Future<Uint8List?> bytesOf(String id) async =>
      Uint8List.fromList(img.encodePng(img.Image(width: 40, height: 40)));
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

class _PendingPicker extends ImagePickerPlatform {
  final result = Completer<XFile?>();

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) => result.future;
}

class _History extends DrawHistoryController {
  _History(this.session);
  final String session;
  @override
  Future<List<DrawSessionEntry>> build() async => [
    DrawSessionEntry(
      sessionId: session,
      title: 'Current session',
      imageCount: 1,
      updatedAt: 1,
      thumbnailId: '',
    ),
  ];
}

class _RetryDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    attempts: [
      DrawAttempt(
        id: 'attempt',
        request: ImageRequest(modelRef: 'p/m', prompt: 'Source'),
        candidates: [
          DrawCandidate(fileId: 'missing', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );

  // Retry's check before its dialog (DRAW-RETRY-OWNMODEL B) reads the
  // models; this card can always be retried.
  @override
  Future<bool> retryRefused(DrawAttempt attempt) async => false;
}

void main() {
  for (final size in [const Size(1200, 800), const Size(390, 480)]) {
    testWidgets(
      'Draw aspect list uses window space and absorbs outside taps at $size',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            drawControllerProvider.overrideWith(_AspectDraw.new),
            chatControllerProvider.overrideWith(_EmptyChat.new),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(container, const DrawScreen()),
        );
        await tester.pumpAndSettle();
        final settingsTrigger = find.byIcon(
          size.width < 600 ? AppIcons.modelSettings : AppIcons.aspectRatio,
        );
        await tester.tap(settingsTrigger);
        await tester.pumpAndSettle();
        final picker = find.byType(PanelDropdown<String>);
        final trigger = tester.getRect(picker);
        final anchor = tester.widget<MenuAnchor>(find.byType(MenuAnchor));
        await tester.tap(picker);
        await tester.pumpAndSettle();
        final list = find.byKey(const ValueKey('panel-dropdown-list'));
        final rect = tester.getRect(list);
        expect(rect.left, greaterThanOrEqualTo(8));
        expect(rect.right, lessThanOrEqualTo(size.width - 8));
        expect(rect.top, greaterThanOrEqualTo(8));
        expect(rect.bottom, lessThanOrEqualTo(size.height - 8));
        expect(
          rect.top >= trigger.bottom + 4 || rect.bottom <= trigger.top - 4,
          isTrue,
        );
        final scroll = find.descendant(
          of: list,
          matching: find.byType(Scrollable),
        );
        if (size.height == 800) {
          for (var i = 0; i < 7; i++) {
            final row = tester.getRect(
              find.byKey(ValueKey('panel-dropdown-option-$i')),
            );
            expect(row.height, 48);
            expect(row.top, greaterThanOrEqualTo(rect.top));
            expect(row.bottom, lessThanOrEqualTo(rect.bottom));
          }
          if (scroll.evaluate().isNotEmpty) {
            expect(
              tester.state<ScrollableState>(scroll).position.maxScrollExtent,
              0,
            );
          }
        } else {
          expect(
            tester.state<ScrollableState>(scroll).position.maxScrollExtent,
            greaterThan(0),
          );
          await tester.drag(list, const Offset(0, -336));
          await tester.pumpAndSettle();
        }
        final last = find.byKey(const ValueKey('panel-dropdown-option-6'));
        expect(last.hitTestable(), findsOneWidget);
        await tester.tap(last);
        await tester.pumpAndSettle();
        expect(container.read(drawControllerProvider).draft.aspectRatio, '3:1');
        expect(anchor.controller!.isOpen, isTrue);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        final before = container.read(drawControllerProvider).draft;
        final agentControl = find.byWidgetPredicate(
          (widget) => widget.runtimeType.toString() == 'AgentOptionRow',
        );
        final agentPoint = tester.getCenter(agentControl);
        await tester.tapAt(agentPoint);
        await tester.pumpAndSettle();
        expect(list, findsNothing);
        expect(anchor.controller!.isOpen, isTrue);
        expect(container.read(drawControllerProvider).draft, same(before));
        expect(find.byType(BottomSheet), findsNothing);
        await tester.tap(picker);
        await tester.pumpAndSettle();
        final outside = tester.getCenter(
          findTooltip(lookupAppLocalizations(const Locale('en')).drawNewCanvas),
        );
        await tester.tapAt(outside);
        await tester.pumpAndSettle();
        expect(list, findsNothing);
        expect(anchor.controller!.isOpen, isTrue);
        expect(container.read(drawControllerProvider).draft, same(before));
        await tester.tapAt(outside);
        await tester.pumpAndSettle();
        expect(anchor.controller!.isOpen, isFalse);
        expect(container.read(drawControllerProvider).draft, same(before));
        await tester.tap(settingsTrigger);
        await tester.pumpAndSettle();
        await tester.tap(picker);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(list, findsNothing);
        expect(anchor.controller!.isOpen, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'XC04 Draw dropdown exposes selected options beyond visual weight',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            drawControllerProvider.overrideWith(_DropdownDraw.new),
            chatControllerProvider.overrideWith(_EmptyChat.new),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(container, const DrawScreen()),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byIcon(AppIcons.imageSize));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining('1024').last);
        await tester.pumpAndSettle();
        final selections = tester
            .widgetList<Semantics>(find.byType(Semantics))
            .where(
              (widget) =>
                  widget.key is ValueKey<String> &&
                  (widget.key! as ValueKey<String>).value.startsWith(
                    'panel-dropdown-option-',
                  ) &&
                  widget.properties.selected == true,
            );
        expect(selections, hasLength(1));
      } finally {
        semantics.dispose();
      }
    },
  );

  group('Draw image pickers list Auto first, once', () {
    Future<void> pumpDraw(
      WidgetTester tester,
      DrawController Function() controller,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(controller),
          chatControllerProvider.overrideWith(_EmptyChat.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
      await tester.pumpAndSettle();
    }

    for (final aspect in [false, true]) {
      testWidgets(
        'Draw dropdown announces its setting and real value aspect=$aspect',
        (tester) async {
          final semantics = tester.ensureSemantics();
          await pumpDraw(tester, aspect ? _AspectDraw.new : _DropdownDraw.new);
          await tester.tap(
            find.byIcon(aspect ? AppIcons.aspectRatio : AppIcons.imageSize),
          );
          await tester.pumpAndSettle();
          final data = tester
              .getSemantics(find.byType(PanelDropdown<String>))
              .getSemanticsData();
          expect(data.label, aspect ? 'Aspect ratio' : 'Size');
          expect(data.value, aspect ? '1:1' : '1024 by 1024 pixels');
          expect(data.flagsCollection.isButton, isTrue);
          semantics.dispose();
        },
      );
    }

    /// The open dropdown's rows, top to bottom, and which one is selected.
    (List<String>, int) openList(WidgetTester tester) {
      final labels = <String>[];
      var selected = -1;
      for (var i = 0; ; i++) {
        final row = find.byKey(ValueKey('panel-dropdown-option-$i'));
        if (row.evaluate().isEmpty) return (labels, selected);
        labels.add(
          tester
              .widgetList<Text>(
                find.descendant(of: row, matching: find.byType(Text)),
              )
              .map((t) => t.data)
              .join(),
        );
        if (tester.widget<Semantics>(row).properties.selected == true) {
          selected = i;
        }
      }
    }

    testWidgets('pixel size: the model\'s own auto moves to the top', (
      tester,
    ) async {
      await pumpDraw(tester, _OwnAutoSizeDraw.new);
      await tester.tap(find.byIcon(AppIcons.imageSize));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(PanelDropdown<String>));
      await tester.pumpAndSettle();
      final (labels, selected) = openList(tester);
      expect(labels, ['Auto', '1024x1024', '1536x1024', '1024x1536']);
      expect(selected, 0);
    });

    testWidgets('aspect ratio and resolution keep a single Auto', (
      tester,
    ) async {
      await pumpDraw(tester, _OwnAutoAspectDraw.new);
      await tester.tap(find.byIcon(AppIcons.aspectRatio));
      await tester.pumpAndSettle();
      final resolution = tester.widget<SegmentedButton<String>>(
        find.byType(SegmentedButton<String>),
      );
      expect(resolution.segments.map((s) => s.value), ['auto', '1K', '2K']);
      expect(resolution.selected, {'auto'});
      await tester.tap(find.byType(PanelDropdown<String>));
      await tester.pumpAndSettle();
      final (labels, selected) = openList(tester);
      expect(labels, ['Auto', '1:1', '16:9']);
      expect(selected, 0);
    });
  });

  testWidgets('XC04 Draw lightbox navigation has localized spoken names', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_LightboxImages(db)),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const DrawLightbox(
            attempt: DrawAttempt(
              id: 'attempt',
              request: ImageRequest(modelRef: 'p/m', prompt: 'image'),
              candidates: [
                DrawCandidate(
                  fileId: 'missing-one',
                  mime: 'image/png',
                  index: 0,
                ),
                DrawCandidate(
                  fileId: 'missing-two',
                  mime: 'image/png',
                  index: 1,
                ),
              ],
            ),
            initialIndex: 0,
          ),
        ),
      );
      await tester.runAsync(() => pumpEventQueue(times: 20));
      await tester.pumpAndSettle();
      // REG-249.4: each arrow is one stop for a screen reader, a button
      // named once (its tooltip), with no extra label node around it.
      void expectOneArrowStop(String name) {
        final named = find.semantics
            .byPredicate((node) => node.label == name || node.tooltip == name)
            .evaluate()
            .toList();
        expect(named, hasLength(1), reason: '$name: one semantics node');
        final data = named.single.getSemanticsData();
        expect(data.flagsCollection.isButton, isTrue);
        expect(data.hasAction(ui.SemanticsAction.tap), isTrue);
        expect(data.label, isEmpty);
        expect(data.tooltip, name);
      }

      expect(findTooltip('Next'), findsOneWidget);
      expectOneArrowStop('Next');
      await tester.tap(findTooltip('Next'));
      await tester.pumpAndSettle();
      expect(findTooltip('Previous'), findsOneWidget);
      expectOneArrowStop('Previous');
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('history highlights the active session without interrupting it', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
      ],
    );
    final draw = container.read(drawControllerProvider.notifier);
    final history = ProviderContainer(
      parent: container,
      overrides: [
        drawHistoryProvider.overrideWith(() => _History(draw.currentSessionId)),
      ],
    );
    addTearDown(() async {
      history.dispose();
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: history,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: DrawHistoryDrawer()),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final wash = tester.widget<DecoratedBox>(
      find
          .descendant(
            of: find
                .ancestor(
                  of: find.text('Current session'),
                  matching: find.byType(InkWell),
                )
                .first,
            matching: find.byType(DecoratedBox),
          )
          .first,
    );

    expect((wash.decoration as BoxDecoration).color, isNotNull);
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.selected == true,
      ),
      findsWidgets,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('annotation width stays eight screen pixels on a large image', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final bytes = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 2000, height: 1000)),
    );
    AnnotationResult? result;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await Navigator.of(context).push<AnnotationResult>(
                    MaterialPageRoute(
                      builder: (_) =>
                          AnnotationEditor(imageBytes: bytes, allowMask: true),
                    ),
                  );
                },
                child: const Text('Edit'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Edit'));
    await tester.pump();
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      frame.image.dispose();
      codec.dispose();
    });
    // The editor decodes the image off the test clock; under a parallel suite
    // run that can outlast one settle, so give the decode real time first.
    for (var i = 0; i < 50; i++) {
      final ready = find
          .byWidgetPredicate(
            (w) =>
                w is CustomPaint &&
                w.painter?.runtimeType.toString() == '_EditorPainter',
          )
          .evaluate()
          .isNotEmpty;
      if (ready) break;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    final canvas = find
        .descendant(
          of: find.byType(GestureDetector),
          matching: find.byType(CustomPaint),
        )
        .evaluate()
        .where(
          (element) =>
              element.widget is CustomPaint &&
              (element.widget as CustomPaint).painter?.runtimeType.toString() ==
                  '_EditorPainter',
        )
        .first;
    final box = canvas.renderObject as RenderBox;
    final center = box.localToGlobal(box.size.center(Offset.zero));
    final scale =
        applyBoxFit(
          BoxFit.contain,
          const Size(2000, 1000),
          box.size,
        ).destination.width /
        2000;

    await tester.dragFrom(center - const Offset(50, 0), const Offset(100, 0));
    await tester.tap(find.text('Mask'));
    await tester.pump();
    final undo = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, AppIcons.undo),
    );
    expect(undo.onPressed, isNull);
    await tester.tap(find.text('Annotate'));
    await tester.pump();
    await tester.tap(find.text('Apply'));
    // Rendering and PNG encoding finish only while real time passes; under a
    // parallel suite run one batch of event-queue turns can be too short.
    for (var i = 0; i < 20 && result == null; i++) {
      await tester.runAsync(() => pumpEventQueue(times: 100));
      await tester.pumpAndSettle();
    }

    expect(result, isNotNull);
    await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(result!.bytes);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      );
      final rgba = data!.buffer.asUint8List();
      var redPixels = 0;
      for (var row = 0; row < frame.image.height; row++) {
        final offset = (row * frame.image.width + frame.image.width ~/ 2) * 4;
        if (rgba[offset] > 200 && rgba[offset + 1] < 100) redPixels++;
      }
      expect(redPixels * scale, closeTo(8, 1.5));
      frame.image.dispose();
      codec.dispose();
    });
  });

  testWidgets('XC04 annotation tools and colors expose names and selection', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: 40, height: 40)),
      );
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(AnnotationEditor(imageBytes: bytes, allowMask: true)),
        ),
      );
      await tester.runAsync(() => pumpEventQueue(times: 100));
      await tester.pumpAndSettle();
      for (final label in ['Brush', 'Circle', 'Arrow']) {
        expect(findTooltip(label), findsOneWidget);
        // Named once, by its tooltip: a label as well is read twice on iOS
        // (REG-303 line 18).
        final data = tester.getSemantics(findTooltip(label)).getSemanticsData();
        expect(data.tooltip, label);
        expect(data.label, isEmpty);
      }
      final brush = findTooltip('Brush');
      expect(
        tester.getSemantics(brush).flagsCollection.isSelected,
        ui.Tristate.isTrue,
      );
      await tester.tap(findTooltip('Arrow'));
      await tester.pump();
      expect(
        tester.getSemantics(findTooltip('Arrow')).flagsCollection.isSelected,
        ui.Tristate.isTrue,
      );
      expect(
        tester.getSemantics(brush).flagsCollection.isSelected,
        ui.Tristate.isFalse,
      );
      expect(
        // Named by colour, not hex (SET-54.16 A).
        find.bySemanticsLabel(RegExp(r'^Annotation color: [A-Z][a-z]+$')),
        findsNWidgets(ImageContentPalette.annotationInks.length),
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('shape tools cannot be selected in mask mode', (tester) async {
    final bytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 40, height: 40)),
    );
    await tester.pumpWidget(const ProviderScope(child: MaterialApp()));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AnnotationEditor(imageBytes: bytes, allowMask: true),
        ),
      ),
    );
    await tester.runAsync(() => pumpEventQueue(times: 100));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Mask'));
    await tester.pump();

    final arrow = tester.widget<IconButton>(
      find.widgetWithIcon(IconButton, AppIcons.toolArrow),
    );
    expect(arrow.onPressed, isNull);
  });

  for (final dispose in [false, true]) {
    testWidgets(
      'late camera reference is ignored after ${dispose ? 'disposal' : 'New canvas'}',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        try {
          final originalPicker = ImagePickerPlatform.instance;
          final picker = _PendingPicker();
          ImagePickerPlatform.instance = picker;
          final db = AppDatabase(NativeDatabase.memory());
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              drawControllerProvider.overrideWith(_ReferenceDraw.new),
              chatControllerProvider.overrideWith(_EmptyChat.new),
            ],
          );
          addTearDown(() async {
            ImagePickerPlatform.instance = originalPicker;
            debugDefaultTargetPlatformOverride = null;
            await tester.pumpWidget(const SizedBox.shrink());
            container.dispose();
            await db.close();
          });
          final ctl = container.read(drawControllerProvider.notifier);
          final l10n = lookupAppLocalizations(const Locale('en'));
          await tester.pumpWidget(
            l10nProviderHost(container, const DrawScreen()),
          );
          await tester.pumpAndSettle();
          await tester.tap(findTooltip(l10n.drawAddReference));
          await tester.pumpAndSettle();
          await tester.tap(findTooltip(l10n.chatAttachCamera));
          await tester.pump();
          if (dispose) {
            await tester.pumpWidget(
              l10nProviderHost(container, const SizedBox.shrink()),
            );
          } else {
            ctl.newCanvas();
          }
          final bytes = Uint8List.fromList(
            img.encodePng(img.Image(width: 16, height: 16)),
          );
          picker.result.complete(
            XFile.fromData(bytes, mimeType: 'image/png', name: 'picked.png'),
          );
          await tester.runAsync(pumpEventQueue);
          await tester.pump();
          expect(
            container.read(drawControllerProvider).draft.references,
            isEmpty,
          );
          expect(tester.takeException(), isNull);
        } finally {
          // Widget-binding invariants run before addTearDown callbacks.
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  testWidgets(
    'late annotation cannot replace a different reference in the same slot',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(_ReferenceDraw.new),
          chatControllerProvider.overrideWith(_EmptyChat.new),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
        await db.close();
      });
      final ctl = container.read(drawControllerProvider.notifier);
      final bytes = Uint8List.fromList(
        img.encodePng(img.Image(width: 16, height: 16)),
      );
      ctl.addReference(ReferenceImage(bytes: bytes, mime: 'image/png'));
      await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
      await tester.pumpAndSettle();
      await tester.tap(
        findTooltip(
          lookupAppLocalizations(const Locale('en')).annotateImageNumbered(1),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(find.byType(AnnotationEditor), findsOneWidget);
      final replacement = ReferenceImage(bytes: bytes, mime: 'image/png');
      ctl.replaceReference(0, replacement);
      final editor = tester.element(find.byType(AnnotationEditor));
      Navigator.of(editor).pop(
        AnnotationResult(
          mode: AnnotationMode.annotate,
          bytes: Uint8List.fromList([9]),
        ),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(
        container.read(drawControllerProvider).draft.references.single,
        same(replacement),
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('provider image failures have localized labels', () {
    final l10n = lookupAppLocalizations(const Locale('zh'));

    final label = drawFailureLabel(
      l10n,
      const DrawBackendFailure('draw:safety'),
    );

    expect(label, l10n.drawSafetyBlocked);
    expect(
      drawFailureLabel(l10n, const DrawBackendFailure('draw:no-image')),
      l10n.drawNoImageProduced,
    );
    expect(drawReferenceMime(Uint8List.fromList('GIF89a'.codeUnits)), isNull);
  });

  testWidgets('XC10 XC23.06 Draw Save to device and filled Retry dialog', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_RetryDraw.new),
        attachmentStoreProvider.overrideWithValue(_LightboxImages(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (find.bySemanticsLabel('Open image viewer').evaluate().isEmpty &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await tester.pump();
      }
    });
    final image = tester.getSemantics(
      find.bySemanticsLabel('Open image viewer'),
    );
    expect(image.flagsCollection.isButton, isTrue);
    semantics.dispose();
    expect(
      findTooltip(AppLocalizationsEn().drawSaveImageNumbered(1)),
      findsOneWidget,
    );
    expect(findTooltip('Download'), findsNothing);
    await tester.ensureVisible(findTooltip('Retry'));
    await tester.pumpAndSettle();
    await tester.tap(findTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(FilledButton, 'Retry'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Cancel'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
  });

  testWidgets('XC23.19 Draw missing-model action opens Providers and models', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (context, state) => const DrawScreen()),
        GoRoute(
          path: '/settings/providers',
          builder: (context, state) =>
              const Scaffold(body: Text('Providers destination')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(AppLocalizationsEn().providerTitle));
    await tester.pumpAndSettle();
    expect(find.text('Providers destination'), findsOneWidget);
  });
}
