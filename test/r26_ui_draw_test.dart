import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/control_hit_target.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The tenth-review page's Draw UI cards, each built with its recommended
/// option (owner, 2026-11-11): REG-238 (the reference buttons on the
/// picture's corners, in Chat too), REG-247.6 (the unavailable-model note),
/// REG-247.7 (Markup's colour dots), REG-247.34 (Draw History's line),
/// REG-247.36 ("Remove mask"), DRAW-29.1 (the prompt bubble's content at its
/// left) and DRAW-29.2 (the empty greeting's margins).
///
/// The fonts a phone draws with, Roboto and Noto Sans CJK SC
/// (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  final png = Uint8List.fromList(
    img.encodePng(
      img.Image(width: 96, height: 96)..clear(img.ColorRgb8(120, 160, 200)),
    ),
  );

  /// The real app on a phone of [size] (24 dp bars as view insets) at OS
  /// text [os], with an image model, opened at Draw.
  Future<ProviderContainer> pumpDraw(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double os = 1,
    Locale locale = const Locale('en'),
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 48, bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 48);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = os;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        extraHeaders: {},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm2',
        providerId: 'p1',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image',
        caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
        tagIds: [],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        ...overrides,
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/draw');
    await tester.pumpAndSettle();
    return container;
  }

  /// Each visual line of [paragraph] as a global box around its characters,
  /// a space at the line's end left out (a centred line is centred without
  /// it).
  List<Rect> lineBoxes(RenderParagraph paragraph) {
    final transform = paragraph.getTransformTo(null);
    final text = paragraph.text.toPlainText();
    final byTop = <double, Rect>{};
    for (var i = 0; i < text.length; i++) {
      if (text[i].trim().isEmpty) continue;
      for (final box in paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      )) {
        final rect = box.toRect();
        final top = rect.top.roundToDouble();
        byTop[top] = byTop[top]?.expandToInclude(rect) ?? rect;
      }
    }
    final tops = byTop.keys.toList()..sort();
    return [
      for (final top in tops) MatrixUtils.transformRect(transform, byTop[top]!),
    ];
  }

  /// [paragraph]'s visual lines as text, each trimmed.
  List<String> lines(RenderParagraph paragraph) {
    final text = paragraph.text.toPlainText();
    final byTop = <double, StringBuffer>{};
    for (var i = 0; i < text.length; i++) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      );
      if (boxes.isEmpty) continue;
      final top = boxes.first.top.roundToDouble();
      (byTop[top] ??= StringBuffer()).write(text[i]);
    }
    final tops = byTop.keys.toList()..sort();
    return [for (final top in tops) byTop[top].toString().trim()];
  }

  /// How much smaller than its own layout [box] is drawn.
  double drawnScale(RenderBox box) {
    final global = MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
    return global.height / box.size.height;
  }

  Set<RenderObject> renderTree(WidgetTester tester, Finder finder) {
    final out = <RenderObject>{};
    void visit(RenderObject o) {
      out.add(o);
      o.visitChildren(visit);
    }

    visit(tester.renderObject(finder));
    return out;
  }

  /// Which of [targets] a tap at [point] reaches first, or null.
  String? reached(
    WidgetTester tester,
    Offset point,
    Map<String, Set<RenderObject>> targets,
  ) {
    for (final entry in tester.hitTestOnBinding(point).path) {
      for (final target in targets.entries) {
        if (target.value.contains(entry.target)) return target.key;
      }
    }
    return null;
  }

  Finder iconButtonWithTooltip(String tooltip) => find
      .ancestor(of: findTooltip(tooltip), matching: find.byType(IconButton))
      .first;

  group('REG-238: the reference buttons sit on the picture\'s corners', () {
    testWidgets('Draw: a tap on a reference picture opens it almost '
        'everywhere; only its corners remove it or open Markup', (
      tester,
    ) async {
      final c = await pumpDraw(tester);
      final l10n = lookupAppLocalizations(const Locale('en'));
      final draw = c.read(drawControllerProvider.notifier);
      draw.addReference(ReferenceImage(bytes: png, mime: 'image/png'));
      draw.addReference(ReferenceImage(bytes: png, mime: 'image/png'));
      await tester.pumpAndSettle();

      final viewer = find.byType(ImageViewerButton).first;
      final remove = iconButtonWithTooltip(l10n.removeImageNumbered(1));
      final markup = find.widgetWithIcon(IconButton, AppIcons.annotate).first;
      final picture = tester.getRect(viewer);
      final removeRect = tester.getRect(remove);
      final markupRect = tester.getRect(markup);
      // 48 px targets, their discs centred on the corners.
      expect(removeRect.size, const Size(48, 48));
      expect(markupRect.size, const Size(48, 48));
      expect(
        (removeRect.center - picture.topRight).distance,
        lessThan(0.5),
        reason: 'the × centred on the top-right corner',
      );
      expect(
        (markupRect.center - picture.bottomRight).distance,
        lessThan(0.5),
        reason: 'the pencil centred on the bottom-right corner',
      );
      // The second picture 24 px after the first.
      final second = tester.getRect(find.byType(ImageViewerButton).at(1));
      expect(second.left - picture.right, closeTo(24, 0.5));

      final targets = {
        'viewer': renderTree(tester, viewer),
        'remove': renderTree(tester, remove),
        'markup': renderTree(tester, markup),
      };
      final counts = <String?, int>{};
      for (var row = 0; row < 16; row++) {
        for (var col = 0; col < 16; col++) {
          final point = Offset(
            picture.left + (col + 0.5) * picture.width / 16,
            picture.top + (row + 0.5) * picture.height / 16,
          );
          final what = reached(tester, point, targets);
          counts[what] = (counts[what] ?? 0) + 1;
        }
      }
      expect(
        counts['viewer'] ?? 0,
        greaterThanOrEqualTo(180),
        reason: 'of 256 points on the picture, most open it: $counts',
      );
      expect(counts['remove'] ?? 0, lessThanOrEqualTo(40), reason: '$counts');
      expect(counts['markup'] ?? 0, lessThanOrEqualTo(40), reason: '$counts');
      expect(reached(tester, picture.center, targets), 'viewer');

      // A tap 10 px below the top centre removed the picture, with no Undo.
      await tester.tapAt(picture.topCenter + const Offset(0, 10));
      await tester.pumpAndSettle();
      expect(c.read(drawControllerProvider).draft.references, hasLength(2));
      expect(find.byType(ImageViewerPage), findsOneWidget);
      expect(find.byType(AnnotationEditor), findsNothing);
    });

    testWidgets('Chat: a pending image\'s buttons sit on its corners, inside '
        'the strip, the images 24 px apart', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(c.dispose);
      final input = TextEditingController();
      addTearDown(input.dispose);
      final l10n = lookupAppLocalizations(const Locale('en'));
      final removed = <String>[];
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Align(
            alignment: Alignment.bottomCenter,
            child: ChatInputBar(
              controller: input,
              sending: false,
              canSend: true,
              onSend: () {},
              onStop: () {},
              onAttach: () {},
              onCamera: () {},
              pendingImages: const ['f1', 'f2'],
              onRemoveImage: removed.add,
              onReplaceImage: (_, _) {},
              canAttach: true,
              onAttachDoc: () {},
              pendingDocs: const [],
              onRemoveDoc: (_) {},
              canAttachDoc: false,
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();

      Rect pictureOf(int i) => tester.getRect(
        find
            .descendant(
              of: find.byType(PendingAttachmentThumb).at(i),
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      final picture = pictureOf(0);
      expect(picture.size, const Size(56, 56));
      final remove = iconButtonWithTooltip(l10n.removeImageNumbered(1));
      final markup = find.widgetWithIcon(IconButton, AppIcons.annotate).first;
      final removeRect = tester.getRect(remove);
      final markupRect = tester.getRect(markup);
      expect(
        (removeRect.center - picture.topRight).distance,
        lessThan(0.5),
        reason: 'the × centred on the top-right corner',
      );
      expect(
        (markupRect.center - picture.bottomRight).distance,
        lessThan(0.5),
        reason: 'the pencil centred on the bottom-right corner',
      );
      expect(pictureOf(1).left - picture.right, closeTo(24, 0.5));
      final strip = tester.getRect(
        find
            .ancestor(
              of: find.byType(PendingAttachmentThumb).first,
              matching: find.byType(ListView),
            )
            .first,
      );
      expect(removeRect.top, greaterThanOrEqualTo(strip.top));
      expect(markupRect.bottom, lessThanOrEqualTo(strip.bottom));

      final targets = {
        'remove': renderTree(tester, remove),
        'markup': renderTree(tester, markup),
      };
      expect(reached(tester, picture.center, targets), isNull);
      expect(
        reached(tester, picture.topCenter + const Offset(0, 10), targets),
        isNull,
      );
      // The buttons' outer halves take taps outside the picture.
      expect(
        reached(tester, picture.topRight + const Offset(12, -12), targets),
        'remove',
      );
      expect(
        reached(tester, picture.bottomRight + const Offset(12, 12), targets),
        'markup',
      );
      await tester.tapAt(picture.topRight + const Offset(12, -12));
      expect(removed, ['f1']);
    });
  });

  /// [paragraph]'s lines as global boxes, each [margin] or more from the
  /// screen's sides and centred between them.
  void expectCentred(
    WidgetTester tester,
    RenderParagraph paragraph, {
    required double margin,
  }) {
    final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(paragraph.textAlign, TextAlign.center);
    for (final box in lineBoxes(paragraph)) {
      expect(box.left, greaterThanOrEqualTo(margin), reason: '$box');
      expect(width - box.right, greaterThanOrEqualTo(margin), reason: '$box');
      expect(
        box.left - (width - box.right),
        closeTo(0, 1.5),
        reason: 'a centred line: $box in $width',
      );
    }
  }

  group('REG-247.6: the unavailable-model note is padded, centred and quiet '
      'as the note under it', () {
    for (final (locale, os) in const [
      (Locale('en'), 1.0),
      (Locale('en'), 2.0),
      (Locale('zh'), 1.0),
    ]) {
      testWidgets('${locale.languageCode}, OS text ×$os', (tester) async {
        final c = await pumpDraw(tester, os: os, locale: locale);
        await c.read(drawControllerProvider.notifier).restoreModel('p1/gone');
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(locale);
        final note = find.text(l10n.drawModelFallback);
        expect(note, findsOneWidget);
        final paragraph = tester.renderObject<RenderParagraph>(note);
        expectCentred(tester, paragraph, margin: 16);
        final theme = Theme.of(tester.element(note));
        final style = paragraph.text.style!;
        expect(style.fontSize, theme.textTheme.bodySmall!.fontSize);
        expect(style.color, theme.colorScheme.onSurfaceVariant);
      });
    }
  });

  group(
    'DRAW-29.2: the empty greeting has Chat\'s margins and centred lines',
    () {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        for (final size in const [Size(320, 568), Size(390, 844)]) {
          testWidgets('${locale.languageCode}, ${size.width.round()} px, OS '
              'text ×2', (tester) async {
            await pumpDraw(tester, size: size, os: 2, locale: locale);
            final l10n = lookupAppLocalizations(locale);
            final greeting = find.text(l10n.drawEmptyState);
            expect(greeting, findsOneWidget);
            final paragraph = tester.renderObject<RenderParagraph>(greeting);
            expectCentred(tester, paragraph, margin: 32);
            if (locale.languageCode == 'zh') {
              expect(lines(paragraph), hasLength(1));
            }
          });
        }
      }
    },
  );

  testWidgets('DRAW-29.1: the prompt and its pictures start at the bubble\'s '
      'left, the bubble at the screen\'s right', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    ReferenceImage reference() => ReferenceImage(bytes: png, mime: 'image/png');
    final attempts = [
      DrawAttempt(
        id: 'a1',
        request: ImageRequest(
          modelRef: 'p1/m2',
          prompt: 'Poster',
          references: [reference(), reference()],
        ),
      ),
      DrawAttempt(
        id: 'a2',
        request: ImageRequest(
          modelRef: 'p1/m2',
          prompt: 'A quiet harbour at dawn, fishing boats and gulls',
          references: [reference()],
        ),
      ),
    ];
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(
          () => _FixedDraw(DrawState(attempts: attempts)),
        ),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();

    for (final (i, attempt) in attempts.indexed) {
      final prompt = find.byWidgetPredicate(
        (w) => w is EditableText && w.controller.text == attempt.request.prompt,
      );
      expect(prompt, findsOneWidget);
      final bubbleFinder = find
          .ancestor(of: prompt, matching: find.byType(MessageBubble))
          .first;
      final bubble = tester.getRect(bubbleFinder);
      // The bubble's 16 px side padding.
      final contentLeft = bubble.left + 16;
      expect(bubble.right, closeTo(390 - 16, 16.5), reason: 'at the right');
      final editable = tester.state<EditableTextState>(prompt).renderEditable;
      final transform = editable.getTransformTo(null);
      final textLeft = [
        for (final box in editable.getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: editable.text!.toPlainText().length,
          ),
        ))
          MatrixUtils.transformRect(transform, box.toRect()).left,
      ].reduce((a, b) => a < b ? a : b);
      expect(textLeft, closeTo(contentLeft, 1.5), reason: 'bubble $i text');
      final pictures = find.descendant(
        of: bubbleFinder,
        matching: find.byType(ImageViewerButton),
      );
      expect(
        tester.getRect(pictures.first).left,
        closeTo(contentLeft, 0.5),
        reason: 'bubble $i pictures',
      );
    }
  });

  group('REG-247.7: Markup\'s colour dots keep one 48 px pitch on every row, '
      'from the left', () {
    for (final size in const [Size(390, 844), Size(844, 390), Size(320, 640)]) {
      testWidgets('${size.width.round()}×${size.height.round()}', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            AnnotationEditor(imageBytes: png, allowMask: true),
          ),
        );
        // The picture decodes outside the fake clock.
        await tester.runAsync(() async {
          final deadline = DateTime.now().add(const Duration(seconds: 5));
          while (find.byType(CircularProgressIndicator).evaluate().isNotEmpty &&
              DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
            await tester.pump();
          }
        });
        await tester.pumpAndSettle();

        final dotFinder = find.descendant(
          of: find.byType(Wrap),
          matching: find.byType(ControlHitTarget),
        );
        final dots = [
          for (final e in dotFinder.evaluate())
            if (find
                .ancestor(
                  of: find.byElementPredicate((x) => x == e),
                  matching: find.byType(Visibility),
                )
                .evaluate()
                .isNotEmpty)
              tester.getRect(find.byElementPredicate((x) => x == e)),
        ];
        expect(dots, hasLength(8));
        final wrap = tester.getRect(
          find.ancestor(of: dotFinder.first, matching: find.byType(Wrap)).first,
        );
        final rows = <double, List<Rect>>{};
        for (final dot in dots) {
          (rows[dot.center.dy.roundToDouble()] ??= []).add(dot);
        }
        final tops = rows.keys.toList()..sort();
        for (final (index, top) in tops.indexed) {
          final row = rows[top]!..sort((a, b) => a.left.compareTo(b.left));
          for (var i = 1; i < row.length; i++) {
            expect(
              row[i].center.dx - row[i - 1].center.dx,
              closeTo(48, 0.5),
              reason: 'row $index, dots ${i - 1} and $i',
            );
          }
          if (index > 0) {
            expect(
              row.first.left,
              closeTo(wrap.left, 0.5),
              reason: 'row $index starts at the panel\'s left',
            );
          }
        }
      });
    }
  });

  group('REG-247.34: Draw History\'s line breaks part by part, the dot '
      'ending the count\'s line and the time at full size', () {
    for (final (os, textSize) in const [
      (1.0, 14.0),
      (2.0, 14.0),
      (2.0, 20.0),
    ]) {
      testWidgets('320 px, OS text ×$os, Text size ${textSize.round()}', (
        tester,
      ) async {
        final c = await pumpDraw(
          tester,
          size: const Size(320, 640),
          os: os,
          overrides: [drawHistoryProvider.overrideWith(_DrawHistory.new)],
        );
        await c.read(uiTextSizeProvider.notifier).set(textSize);
        await tester.pumpAndSettle();
        tester
            .state<ScaffoldState>(
              find
                  .descendant(
                    of: find.byType(DrawScreen),
                    matching: find.byType(Scaffold),
                  )
                  .first,
            )
            .openDrawer();
        for (
          var i = 0;
          i < 50 && find.byType(HistoryDetailLine).evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final details = find.byType(HistoryDetailLine);
        // The rows the drawer shows (two at OS text ×2).
        expect(details, findsAtLeastNWidgets(2));
        for (var i = 0; i < details.evaluate().length; i++) {
          final paragraphs = [
            for (final e
                in find
                    .descendant(
                      of: details.at(i),
                      matching: find.byType(RichText),
                    )
                    .evaluate())
              e.renderObject! as RenderParagraph,
          ];
          final whole = paragraphs.map((p) => p.text.toPlainText()).join(' ');
          final time = whole.substring(whole.lastIndexOf('·') + 1).trim();
          expect(time, isNotEmpty);
          for (final paragraph in paragraphs) {
            for (final line in lines(paragraph)) {
              expect(
                line.startsWith('·'),
                isFalse,
                reason:
                    'row $i: no line starts with the dot: '
                    '${lines(paragraph)}',
              );
            }
            if (paragraph.text.toPlainText().contains(time)) {
              // Full size, or the size its widest word needs to fit the
              // column ("45m" at Text size 20); never the count's size.
              final column = tester.getSize(details.at(i)).width;
              var widest = 0.0;
              for (final word in time.split(' ')) {
                final painter = TextPainter(
                  text: TextSpan(text: word, style: paragraph.text.style),
                  textScaler: paragraph.textScaler,
                  textDirection: TextDirection.ltr,
                )..layout();
                if (painter.width > widest) widest = painter.width;
                painter.dispose();
              }
              final expected = widest > column ? column / widest : 1.0;
              expect(
                drawnScale(paragraph),
                closeTo(expected, 0.01),
                reason:
                    'row $i: "$time" drawn at its own size '
                    '(widest word $widest in $column)',
              );
            }
          }
        }
      });
    }
  });

  group('REG-247.36: the mask chip\'s × reads "Remove mask"', () {
    for (final (locale, name) in const [
      (Locale('en'), 'Remove mask'),
      (Locale('zh'), '移除蒙版'),
    ]) {
      testWidgets(locale.languageCode, (tester) async {
        final semantics = tester.ensureSemantics();
        final c = await pumpDraw(tester, locale: locale);
        final draw = c.read(drawControllerProvider.notifier);
        draw.addReference(ReferenceImage(bytes: png, mime: 'image/png'));
        draw.setMask(png);
        await tester.pumpAndSettle();
        expect(findTooltip(name), findsOneWidget);
        // The screen reader reads the button's tooltip.
        final spoken = tester
            .getSemantics(findTooltip(name))
            .getSemanticsData();
        expect('${spoken.label} ${spoken.tooltip}', contains(name));
        expect('${spoken.label} ${spoken.tooltip}', isNot(contains('Mask')));
        await tester.tap(findTooltip(name));
        await tester.pumpAndSettle();
        expect(c.read(drawControllerProvider).draft.mask, isNull);
        semantics.dispose();
      });
    }
  });
}

class _FixedDraw extends DrawController {
  _FixedDraw(this._state);
  final DrawState _state;

  @override
  DrawState build() => _state;
}

/// Three sessions: 12, 3 and 1 images, 5 to 45 minutes ago.
class _DrawHistory extends DrawHistoryController {
  @override
  Future<List<DrawSessionEntry>> build() async {
    final now = DateTime.now();
    return [
      for (final (i, (count, minutes)) in const [
        (12, 5),
        (3, 20),
        (1, 45),
      ].indexed)
        DrawSessionEntry(
          sessionId: 'd$i',
          title: 'Visit',
          imageCount: count,
          updatedAt: now
              .subtract(Duration(minutes: minutes))
              .millisecondsSinceEpoch,
          thumbnailId: '',
        ),
    ];
  }
}
