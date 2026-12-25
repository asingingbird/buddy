import 'dart:async';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_lightbox.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class ReviewDraw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m', n: 3),
    capabilities: ImageCapabilities(maxReferences: 0),
    attempts: [
      DrawAttempt(
        id: 'a',
        request: ImageRequest(modelRef: 'p/m', prompt: 'A landscape'),
        candidates: [
          DrawCandidate(fileId: 'image', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );
}

class ReviewStore extends AttachmentStore {
  ReviewStore(super.db);
  @override
  Future<Uint8List?> bytesOf(String id) async =>
      Uint8List.fromList(img.encodePng(img.Image(width: 20, height: 20)));
}

class RecordingSpeech implements SpeechService {
  final events = StreamController<SttEvent>.broadcast();
  int pauses = 0;
  int stops = 0;
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => const SpeechAvailability.available('test');
  @override
  Future<String?> sttLocalePref() async => 'en';
  @override
  Future<List<SttLocale>> sttLocales() async => const [
    SttLocale('en'),
    SttLocale('zh'),
  ];
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) =>
      SpeechInputSession(
        events: events.stream,
        stop: () async {
          stops++;
        },
        cancel: () async {},
        pause: () async {
          pauses++;
        },
        resume: () async {},
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer reviewContainer(AppDatabase db, {RecordingSpeech? speech}) =>
    ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(ReviewStore(db)),
        drawControllerProvider.overrideWith(ReviewDraw.new),
        if (speech != null) speechServiceProvider.overrideWithValue(speech),
      ],
    );

Future<void> startDrawRecording(
  WidgetTester tester,
  RecordingSpeech speech,
) async {
  await tester.tap(
    find.descendant(
      of: find.byType(MicButton),
      matching: find.byType(IconButton),
    ),
  );
  await tester.pump();
  speech.events.add(const SttStateChanged(SttListenState.listening));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'DRAW24.2 disabled reference actions in grid and lightbox ${locale.languageCode}',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = reviewContainer(db);
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        final l10n = lookupAppLocalizations(locale);
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            l10nProviderHost(container, const DrawScreen(), locale: locale),
          );
          await tester.pumpAndSettle();
          final action = findTooltip(l10n.drawReferenceUnsupported);
          expect(action, findsOneWidget);
          final gridButton = find.byWidgetPredicate(
            (widget) =>
                widget is IconButton &&
                widget.tooltip == l10n.drawReferenceUnsupported,
          );
          expect(tester.widget<IconButton>(gridButton).onPressed, isNull);
          expect(
            tester.getSemantics(gridButton),
            matchesSemantics(
              tooltip: l10n.drawReferenceUnsupported,
              isButton: true,
              hasEnabledState: true,
              isEnabled: false,
            ),
          );
          await tester.tap(action, warnIfMissed: false);
          expect(
            container.read(drawControllerProvider).draft.references,
            isEmpty,
          );
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              DrawLightbox(
                attempt: container.read(drawControllerProvider).attempts.single,
                initialIndex: 0,
              ),
              locale: locale,
            ),
          );
          await tester.pumpAndSettle();
          final button = find.byWidgetPredicate(
            (widget) =>
                widget is IconButton &&
                widget.tooltip == l10n.drawReferenceUnsupported,
          );
          expect(tester.widget<IconButton>(button).onPressed, isNull);
          expect(
            tester.getSemantics(button),
            matchesSemantics(
              tooltip: l10n.drawReferenceUnsupported,
              isButton: true,
              hasEnabledState: true,
              isEnabled: false,
            ),
          );
          expect(
            container.read(drawControllerProvider).draft.references,
            isEmpty,
          );
          final ctl = container.read(drawControllerProvider.notifier);
          ctl.state = ctl.state.copyWith(
            capabilities: const ImageCapabilities(maxReferences: 4),
          );
          await tester.pumpAndSettle();
          expect(findTooltip(l10n.drawReferenceUnsupported), findsNothing);
          expect(findTooltip(l10n.drawUseAsReference), findsWidgets);
        } finally {
          semantics.dispose();
        }
      },
    );
  }

  testWidgets(
    'REG-196.14 unresolved capabilities disable Use as reference with its '
    'ordinary label in grid and lightbox',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = reviewContainer(db);
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      final l10n = lookupAppLocalizations(const Locale('en'));
      final ctl = container.read(drawControllerProvider.notifier);
      // GPT Image 1 on a provider without a saved key: no capabilities.
      ctl.state = ctl.state.copyWith(clearCapabilities: true);
      final action = find.byWidgetPredicate(
        (widget) =>
            widget is IconButton &&
            widget.tooltip == l10n.drawUseImageAsReferenceNumbered(1),
      );
      await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(action).onPressed, isNull);
      expect(findTooltip(l10n.drawReferenceUnsupported), findsNothing);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          DrawLightbox(
            attempt: container.read(drawControllerProvider).attempts.single,
            initialIndex: 0,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final viewerAction = find.byWidgetPredicate(
        (widget) =>
            widget is IconButton && widget.tooltip == l10n.drawUseAsReference,
      );
      expect(tester.widget<IconButton>(viewerAction).onPressed, isNull);
      expect(findTooltip(l10n.drawReferenceUnsupported), findsNothing);
    },
  );

  testWidgets('DRAW24.1 all four variation segments include saved three', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = reviewContainer(db);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(AppIcons.variations).first);
    await tester.pumpAndSettle();
    final picker = find.byType(SegmentedButton<int>);
    final control = tester.widget<SegmentedButton<int>>(picker);
    expect(control.segments.map((s) => s.value), [1, 2, 3, 4]);
    expect(control.selected, {3});
    for (final n in [1, 2, 4, 3]) {
      await tester.tap(find.descendant(of: picker, matching: find.text('$n')));
      await tester.pumpAndSettle();
      expect(container.read(drawControllerProvider).draft.n, n);
      expect(tester.widget<SegmentedButton<int>>(picker).selected, {n});
    }
  });

  testWidgets(
    'REG130 recording controls keep Draw prompt normal width at 360 px',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      final speech = RecordingSpeech();
      final container = reviewContainer(db, speech: speech);
      addTearDown(() async {
        container.dispose();
        await speech.events.close();
        await db.close();
      });
      await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
      await tester.pumpAndSettle();
      final field = find.byType(TextField);
      final width = tester.getSize(field).width;
      await tester.enterText(field, 'A watercolor landscape with mountains');
      await startDrawRecording(tester, speech);
      expect(tester.getSize(field).width, width);
      expect(width, greaterThan(180));
      for (final tooltip in ['Pause', 'Recognition language', 'Stop']) {
        final action = findTooltip(tooltip);
        expect(action, findsOneWidget);
        expect(
          tester.getBottomLeft(action).dy,
          lessThanOrEqualTo(tester.getTopLeft(field).dy),
        );
      }
      expect(find.byType(ComposerAttachmentPanel), findsNothing);
      await tester.tap(findTooltip('Pause'));
      await tester.pump();
      expect(speech.pauses, 1);
      expect(findTooltip('Resume'), findsOneWidget);
      expect(
        tester.widget<TextField>(field).controller!.text,
        'A watercolor landscape with mountains',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
