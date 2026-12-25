import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// DRAW-41.2 (owner, 2026-11-25, A): a painted mask stays in the draft when
/// the user switches to a model that takes no mask, as the references stay
/// (DRAW-25 A). Generate waits, with a note above the prompt, and switching
/// back restores the masked edit.
const _gpt = 'gpt-image-1';
const _gemini = 'gemini-2.5-flash-image';
const _imagen = 'imagen-4.0-generate-001';
const _dalle = 'dall-e-3';
const _prompt = 'Make the sky purple';

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      for (final name in [_gpt, _gemini, _imagen, _dalle])
        ent.Model(
          id: name,
          providerId: 'p',
          apiName: name,
          displayName: name,
          caps: ent.ModelCapabilities.infer(name),
        ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

/// Each model's capabilities as Buddy infers them; keeps every request.
class _Images extends Fake implements ImageService {
  final requests = <ImageRequest>[];
  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async {
    final name = modelRef.substring(modelRef.indexOf('/') + 1);
    return ImageService.capabilitiesFromConfig(
      ent.ModelCapabilities.infer(name),
      name,
    );
  }

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const ImageServiceDone();
  }
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

Uint8List _png(int w, int h, int shade) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(shade, shade, shade));
  return Uint8List.fromList(img.encodePng(image));
}

final _reference = _png(40, 30, 120);
final _mask = _png(40, 30, 255);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _Images images;
  late ProviderContainer c;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    images = _Images();
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        imageServiceProvider.overrideWithValue(images),
        providersControllerProvider.overrideWith(_Models.new),
        chatControllerProvider.overrideWith(_EmptyChat.new),
      ],
    );
  });
  tearDown(() async {
    await pumpEventQueue(times: 20);
    c.dispose();
    await db.close();
  });

  DrawController draw() => c.read(drawControllerProvider.notifier);
  DrawState state() => c.read(drawControllerProvider);

  /// GPT Image 1 with a reference whose sky is masked, and a prompt.
  Future<void> maskedEdit() async {
    await c.read(providersControllerProvider.future);
    await pumpEventQueue(times: 20);
    await draw().setModel('p/$_gpt');
    draw().addReference(ReferenceImage(bytes: _reference, mime: 'image/png'));
    draw().setMask(_mask);
    draw().setPrompt(_prompt);
    expect(state().capabilities!.supportsMask, isTrue);
  }

  for (final model in [_gemini, _imagen]) {
    test('a switch to $model keeps the mask, Generate sends nothing, and '
        'switching back sends the masked edit', () async {
      await maskedEdit();
      await draw().setModel('p/$model');
      expect(state().capabilities!.supportsMask, isFalse);
      expect(state().draft.mask, _mask);
      expect(state().draft.references, hasLength(1));
      expect(state().maskUnsupported, isTrue);
      expect(state().referencesBlockGenerate, isTrue);
      await draw().generate();
      expect(images.requests, isEmpty);
      expect(state().attempts, isEmpty);

      await draw().setModel('p/$_gpt');
      expect(state().maskUnsupported, isFalse);
      expect(state().referencesBlockGenerate, isFalse);
      await draw().generate();
      await pumpEventQueue(times: 20);
      expect(images.requests.single.mask, _mask);
      expect(images.requests.single.references.single.bytes, _reference);
    });
  }

  test('on Gemini, removing the mask lets the edit go without it', () async {
    await maskedEdit();
    await draw().setModel('p/$_gemini');
    draw().setMask(null);
    expect(state().maskUnsupported, isFalse);
    await draw().generate();
    await pumpEventQueue(times: 20);
    expect(images.requests.single.mask, isNull);
    expect(images.requests.single.references, hasLength(1));
  });

  test('DALL-E 3 takes a mask: the mask is not what holds Generate', () async {
    await maskedEdit();
    await draw().setModel('p/$_dalle');
    expect(state().maskUnsupported, isFalse);
    expect(state().referencesUnsupported, isTrue);
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('the note says why Generate waits for a kept mask '
        '(${locale.languageCode})', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final l10n = lookupAppLocalizations(locale);
      final maskNote = locale.languageCode == 'en'
          ? "This model doesn't take a mask. Remove it or choose another model."
          : '此模型不支持蒙版。请移除蒙版或选择其他模型。';
      expect(l10n.drawMaskUnsupportedNote, maskNote);
      await tester.pumpWidget(
        l10nProviderHost(c, const DrawScreen(), locale: locale),
      );
      await tester.runAsync(maskedEdit);
      await tester.pump();
      await tester.enterText(
        find.descendant(
          of: find.byType(GrowingInputField),
          matching: find.byType(TextField),
        ),
        _prompt,
      );
      await tester.pump();
      IconButton generate() => tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(AppIcons.send),
          matching: find.byType(IconButton),
        ),
      );
      final chip = find.widgetWithText(InputChip, l10n.drawMaskChip);
      expect(generate().onPressed, isNotNull);
      expect(generate().tooltip, l10n.actionGenerate);
      expect(find.text(maskNote), findsNothing);
      expect(chip, findsOneWidget);

      await tester.runAsync(() => draw().setModel('p/$_gemini'));
      await tester.pump();
      expect(generate().onPressed, isNull);
      expect(find.text(maskNote), findsOneWidget);
      expect(chip, findsOneWidget, reason: 'the mask is kept');
      // DRAW-41.2 B: the tooltip gives the note's sentence, shown on hover.
      expect(generate().tooltip, maskNote);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(findTooltip(maskNote)));
      await tester.pump(const Duration(seconds: 2));
      expect(find.text(maskNote), findsNWidgets(2), reason: 'note + tooltip');
      await mouse.moveTo(Offset.zero);
      await tester.pump(const Duration(seconds: 2));

      // A model that takes neither: the references' note covers both, as
      // removing the references removes their mask.
      await tester.runAsync(() => draw().setModel('p/$_imagen'));
      await tester.pump();
      expect(find.text(maskNote), findsNothing);
      expect(find.text(l10n.drawReferencesUnsupportedNote), findsOneWidget);
      expect(generate().onPressed, isNull);
      // Both reasons: the references' first, as in the note.
      expect(generate().tooltip, l10n.drawReferenceUnsupported);

      await tester.runAsync(() => draw().setModel('p/$_gpt'));
      await tester.pump();
      expect(find.text(maskNote), findsNothing);
      expect(find.text(l10n.drawReferencesUnsupportedNote), findsNothing);
      expect(generate().onPressed, isNotNull);
      expect(generate().tooltip, l10n.actionGenerate);
      expect(chip, findsOneWidget);

      // Mask removed on a model that takes none: the tooltip is back.
      await tester.runAsync(() => draw().setModel('p/$_gemini'));
      await tester.pump();
      expect(generate().tooltip, maskNote);
      draw().setMask(null);
      await tester.pump();
      expect(generate().onPressed, isNotNull);
      expect(generate().tooltip, l10n.actionGenerate);
      expect(images.requests, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });
  }

  test('the Draw guides and DESIGN.md say a mask is kept and quote the '
      'note', () {
    String prose(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    final en = prose('website/content/en/tools/draw.md');
    final zh = prose('website/content/zh/tools/draw.md');
    expect(
      en,
      contains(
        'A mask you painted stays too when you switch to a model that takes '
        'no mask.',
      ),
    );
    expect(
      en,
      contains(
        "“This model doesn't take a mask. Remove it or choose another model.” "
        "The same sentence is **Generate**'s tooltip. Switching back to a model that takes a mask restores the masked "
        'edit.',
      ),
    );
    expect(zh, contains('切换到不支持蒙版的模型时，已绘制的蒙版同样保留。'));
    expect(
      zh,
      contains('“此模型不支持蒙版。请移除蒙版或选择其他模型。”**生成**的提示文字也是这句话。切换回支持蒙版的模型即可继续带蒙版编辑。'),
    );
    expect(prose('DESIGN.md'), contains('DRAW-41.2 A'));
    expect(prose('DESIGN.md'), contains('DRAW-41.2 B'));
  });
}
