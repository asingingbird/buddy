import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/annotation_editor.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/file_drop_target.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Store extends Fake implements AttachmentStore {
  @override
  Future<Uint8List?> bytesOf(String id) async => null;
}

class _Draw extends DrawController {
  _Draw({this.generating = false, this.references = 4});
  final bool generating;
  final int references;
  int generates = 0;
  @override
  DrawState build() => DrawState(
    generating: generating,
    capabilities: ImageCapabilities(maxReferences: references),
    draft: const DrawDraft(modelRef: 'p/a', prompt: 'First picture'),
    attempts: [
      DrawAttempt(
        id: 'a',
        generating: generating,
        request: const ImageRequest(modelRef: 'p/a', prompt: 'First picture'),
        candidates: const [
          DrawCandidate(fileId: 'one', mime: 'image/png', index: 0),
          DrawCandidate(fileId: 'two', mime: 'image/png', index: 1),
          DrawCandidate(fileId: 'three', mime: 'image/png', index: 2),
        ],
      ),
    ],
  );
  @override
  Future<void> generate() async {
    generates++;
  }

  @override
  void setPrompt(String prompt) =>
      state = state.copyWith(draft: state.draft.copyWith(prompt: prompt));
}

void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('DRAW-33.4 three pictures have numbered action names $locale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Store()),
          drawControllerProvider.overrideWith(_Draw.new),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const DrawScreen(),
          locale: locale,
          theme: AppTheme.light(),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      for (var n = 1; n <= 3; n++) {
        final save = locale.languageCode == 'en'
            ? 'Save image $n to device'
            : '将图片 $n 保存到设备';
        final use = locale.languageCode == 'en'
            ? 'Use image $n as reference'
            : '将图片 $n 作为参考使用';
        expect(findTooltip(save), findsOneWidget);
        expect(findTooltip(use), findsOneWidget);
      }
    });
  }

  testWidgets(
    'DRAW-33.2 prompt and drops stay on while generating; Enter off',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final draw = _Draw(generating: true);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Store()),
          drawControllerProvider.overrideWith(() => draw),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
      await tester.pump(const Duration(milliseconds: 300));
      final field = tester.widget<GrowingInputField>(
        find.byType(GrowingInputField),
      );
      expect(field.enabled, isTrue);
      expect(field.onSubmitted, isNull);
      final drop = tester.widget<FileDropTarget>(find.byType(FileDropTarget));
      expect(drop.enabled, isTrue);
      expect(tester.widget<MicButton>(find.byType(MicButton)).enabled, isFalse);
      await tester.enterText(find.byType(TextField).last, 'Next picture');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(draw.generates, 0);
      expect(c.read(drawControllerProvider).draft.prompt, 'Next picture');
      expect(
        c.read(drawControllerProvider).attempts.single.request.prompt,
        'First picture',
      );
    },
  );

  for (final size in const [
    Size(390, 844),
    Size(360, 800),
    Size(844, 390),
    Size(1280, 800),
  ]) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('DRAW-33.5 Apply ends 16px from visible edge $size $locale', (
        tester,
      ) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final sideInset = size.width == 844 ? 24.0 : 0.0;
        tester.view.padding = FakeViewPadding(
          left: sideInset,
          right: sideInset,
        );
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            AnnotationEditor(
              imageBytes: Uint8List.fromList(
                img.encodePng(img.Image(width: 2, height: 2)),
              ),
            ),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
        final label = locale.languageCode == 'en' ? 'Apply' : '应用';
        final button = find.widgetWithText(TextButton, label);
        expect(
          tester.getRect(button).right,
          closeTo(size.width - sideInset - 16, 0.01),
        );
        final cancel = find.byIcon(AppIcons.close).first;
        expect(tester.getRect(cancel).center.dx, closeTo(sideInset + 32, 0.01));
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
