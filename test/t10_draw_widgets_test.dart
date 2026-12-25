import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:buddy/data/attachments/attachment_image.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_attachment_image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

class _Draw extends DrawController {
  bool stopped = false;
  @override
  void stop() {
    stopped = true;
    state = state.copyWith(generating: false);
  }

  @override
  DrawState build() => DrawState(
    draft: DrawDraft(
      modelRef: 'p/m',
      aspectRatio: kAutoImageOption,
      imageSize: kAutoImageOption,
      references: [ReferenceImage(bytes: _png, mime: 'image/jpeg')],
    ),
    capabilities: const ImageCapabilities(
      aspectRatios: ['1:1'],
      imageSizes: ['1K'],
      maxReferences: 4,
    ),
    attempts: [
      DrawAttempt(
        id: 'card',
        request: ImageRequest(
          modelRef: 'p/m',
          prompt: 'picture',
          references: [ReferenceImage(bytes: _png, mime: 'image/jpeg')],
        ),
        candidates: const [
          DrawCandidate(fileId: 'file', mime: 'image/jpeg', index: 0),
        ],
      ),
    ],
  );
}

class _History extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async => const [
    DrawSessionEntry(
      sessionId: 'saved',
      title: 'picture',
      imageCount: 1,
      updatedAt: 100,
      thumbnailId: 'file',
    ),
  ];
}

class _Store extends AttachmentStore {
  _Store(super.db);
  int reads = 0;
  @override
  Future<Uint8List?> bytesOf(String id) async {
    reads++;
    return _png;
  }
}

void main() {
  late ProviderContainer container;
  late AppDatabase db;
  late _Store store;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    store = _Store(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(store),
        drawControllerProvider.overrideWith(_Draw.new),
        drawHistoryProvider.overrideWith(_History.new),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> draw(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const DrawScreen(),
        locale: const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'Generate becomes a matching circle Stop and restores on cancel',
    (tester) async {
      await draw(tester);
      final l10n = AppLocalizations.of(tester.element(find.byType(DrawScreen)));
      final generate = find.ancestor(
        of: findTooltip(l10n.actionGenerate),
        matching: find.byType(IconButton),
      );
      final slot = tester.getRect(generate);
      final paint = find
          .descendant(of: generate, matching: find.byType(Material))
          .last;
      expect(tester.getSize(paint), const Size(40, 40));
      final controller =
          container.read(drawControllerProvider.notifier) as _Draw;
      controller.state = controller.state.copyWith(generating: true);
      await tester.pump();
      expect(generate, findsNothing);
      final stop = find.byType(CircleStopButton);
      expect(tester.getRect(stop), slot);
      expect(tester.widget<CircleStopButton>(stop).diameter, 40);
      await tester.tap(stop);
      await tester.pump();
      expect(controller.stopped, isTrue);
      expect(stop, findsNothing);
      expect(tester.getRect(generate), slot);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('Auto settings render localized labels in the config bar', (
    tester,
  ) async {
    await draw(tester);
    final l10n = await AppLocalizations.delegate.load(const Locale('zh'));

    final bar = tester.widget<CapabilityBar>(find.byType(CapabilityBar));

    final labels = bar.cells
        .map((c) => c.status)
        .whereType<CapText>()
        .map((c) => c.value);
    expect(labels.where((s) => s == l10n.levelAuto), hasLength(2));
  });

  testWidgets('XC24 Draw unselected options use stronger secondary ink', (
    tester,
  ) async {
    await draw(tester);
    await tester.tap(find.byType(CapabilityBar));
    await tester.pumpAndSettle();
    final segments = tester.widgetList<SegmentedButton<int>>(
      find.byType(SegmentedButton<int>),
    );
    expect(segments, isNotEmpty);
    for (final segment in segments) {
      final context = tester.element(find.byWidget(segment));
      expect(
        segment.style!.foregroundColor!.resolve({}),
        context.appOptionText,
      );
    }
  });

  testWidgets('thumbnail decodes use physical display size', (tester) async {
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    await draw(tester);

    final images = tester.widgetList<Image>(find.byType(Image));

    expect(images, hasLength(3));
    for (final image in images) {
      final provider = image.image;
      if (provider is DrawAttachmentImage) {
        // Rounded up to 64 physical pixels (REG-303 line 20).
        expect(provider.pixels, (image.width! * 2 / 64).ceil() * 64);
      } else {
        expect(provider, isA<ResizeImage>());
        expect((provider as ResizeImage).width, (image.width! * 2).round());
      }
    }
  });

  testWidgets('reference viewer receives its MIME instead of the PNG default', (
    tester,
  ) async {
    await draw(tester);

    await tester.tap(find.byType(Image).first);
    await tester.pumpAndSettle();

    expect(
      tester.widget<ImageViewerPage>(find.byType(ImageViewerPage)).mimeType,
      'image/jpeg',
    );
  });

  testWidgets('history search rebuilds read no thumbnail again', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(container, const Scaffold(body: DrawHistoryDrawer())),
    );
    await tester.pumpAndSettle();
    final before = store.reads;

    await tester.enterText(find.byType(TextField), 'pic');
    await tester.pumpAndSettle();

    expect(store.reads, before);
    // Drawn from its attachment, so the rebuilt row finds its decoded
    // thumbnail in the image cache (DRAW-41 line 3).
    expect(
      tester.widget<Image>(find.byType(Image)).image,
      isA<AttachmentImage>(),
    );
  });

  testWidgets('invalid annotation ends loading and reports decode failure', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        AnnotationEditor(imageBytes: Uint8List.fromList([1, 2, 3])),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(
      container.read(notificationServiceProvider).single.level,
      NotificationLevel.error,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('annotation releases its decoded image when the editor closes', (
    tester,
  ) async {
    final valid = img.encodePng(img.Image(width: 16, height: 16));
    final created = <ui.Image>[];
    final disposed = <ui.Image>[];
    final oldCreate = ui.Image.onCreate;
    final oldDispose = ui.Image.onDispose;
    ui.Image.onCreate = created.add;
    ui.Image.onDispose = disposed.add;
    addTearDown(() {
      ui.Image.onCreate = oldCreate;
      ui.Image.onDispose = oldDispose;
    });
    await tester.pumpWidget(
      l10nProviderHost(container, AnnotationEditor(imageBytes: valid)),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    expect(created, isNotEmpty);

    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();

    expect(disposed, containsAll(created));
    expect(tester.takeException(), isNull);
  });

  testWidgets('annotation Apply exports PNG and releases temporary images', (
    tester,
  ) async {
    final valid = img.encodePng(img.Image(width: 16, height: 16));
    final created = <ui.Image>[];
    final disposed = <ui.Image>[];
    final pictures = <ui.Picture>[];
    final releasedPictures = <ui.Picture>[];
    final oldCreate = ui.Image.onCreate;
    final oldDispose = ui.Image.onDispose;
    final oldPictureCreate = ui.Picture.onCreate;
    final oldPictureDispose = ui.Picture.onDispose;
    ui.Image.onCreate = created.add;
    ui.Image.onDispose = disposed.add;
    ui.Picture.onCreate = pictures.add;
    ui.Picture.onDispose = releasedPictures.add;
    addTearDown(() {
      ui.Image.onCreate = oldCreate;
      ui.Image.onDispose = oldDispose;
      ui.Picture.onCreate = oldPictureCreate;
      ui.Picture.onDispose = oldPictureDispose;
    });
    AnnotationResult? result;
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<AnnotationResult>(
                  MaterialPageRoute(
                    builder: (_) => AnnotationEditor(imageBytes: valid),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pumpAndSettle();
    final canvas = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint &&
          widget.painter.runtimeType.toString() == '_EditorPainter',
    );
    await tester.drag(canvas, const Offset(20, 20));

    await tester.tap(find.text('Apply'));
    await tester.pump();
    // The PNG is encoded on a worker isolate, which takes longer than any
    // fixed delay when the whole suite runs in parallel: wait for the result.
    for (var i = 0; i < 200 && result == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    expect(result?.mode, AnnotationMode.annotate);
    final output = img.decodePng(result!.bytes);
    expect((output?.width, output?.height), (16, 16));
    expect(created.length, greaterThanOrEqualTo(2));
    expect(disposed, containsAll(created));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(releasedPictures, containsAll(pictures));
    expect(tester.takeException(), isNull);
  });
}
