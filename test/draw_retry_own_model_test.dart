import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart' show ImageEndpoint;
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// DRAW-RETRY-OWNMODEL B (owner, 2026-11-29): when a Draw edit's own model,
/// still there, was set since to take no mask (its Image endpoint changed to
/// Chat), Retry uses the prompt box's model, as after a deleted model, so
/// the refusal's advice works: choose a model that takes a mask, then
/// retry. The check comes before Retry's dialog opens, so nothing typed
/// there is lost with a refusal.
const _chat = 'p/chat';
const _gpt = 'p/gpt';

/// GPT Image 1, and the same model on a gateway whose Image endpoint was set
/// to Chat after the edit (no mask).
class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'gpt',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image 1',
        caps: ent.ModelCapabilities.infer('gpt-image-1'),
      ),
      ent.Model(
        id: 'chat',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'My image model',
        caps: ent.ModelCapabilities.infer(
          'gpt-image-1',
        ).copyWith(imageEndpoint: ImageEndpoint.chat),
      ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

class _Images extends Fake implements ImageService {
  final requests = <ImageRequest>[];
  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(req);
    yield const ImageServiceDone();
  }
}

Uint8List _png(int shade) {
  final image = img.Image(width: 40, height: 30);
  img.fill(image, color: img.ColorRgb8(shade, shade, shade));
  return Uint8List.fromList(img.encodePng(image));
}

/// The card's result, there.
class _Results extends AttachmentStore {
  _Results(super.db);
  static final result = _png(90);
  @override
  Future<Uint8List?> bytesOf(String id) async => id == 'out' ? result : null;
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

/// A masked edit made on [_chat], with the prompt box on [promptBox].
class _Draw extends DrawController {
  _Draw(this.promptBox);
  final String promptBox;
  @override
  DrawState build() => DrawState(
    draft: DrawDraft(modelRef: promptBox),
    capabilities: ImageCapabilities(
      maxReferences: 4,
      supportsMask: promptBox == _gpt,
    ),
    attempts: [
      DrawAttempt(
        id: 'card',
        request: ImageRequest(
          modelRef: _chat,
          prompt: 'Make the sky purple',
          references: [ReferenceImage(bytes: _png(120), mime: 'image/png')],
          mask: _png(255),
        ),
        candidates: const [
          DrawCandidate(fileId: 'out', mime: 'image/png', index: 0),
        ],
      ),
    ],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late _Images images;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    images = _Images();
  });

  Future<ProviderContainer> show(
    WidgetTester tester, {
    required String promptBox,
    required Locale locale,
  }) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Results(db)),
        imageServiceProvider.overrideWithValue(images),
        drawControllerProvider.overrideWith(() => _Draw(promptBox)),
        chatControllerProvider.overrideWith(_EmptyChat.new),
        providersControllerProvider.overrideWith(_Models.new),
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(locale),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    tester.view.physicalSize = const Size(1100, 880);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const DrawScreen(), locale: locale),
    );
    await _settle(tester);
    return container;
  }

  for (final (locale, l10n) in [
    (const Locale('en'), lookupAppLocalizations(const Locale('en'))),
    (const Locale('zh'), lookupAppLocalizations(const Locale('zh'))),
  ]) {
    testWidgets('with the prompt box on the edit\'s own model too, Retry '
        'refuses at once, with no dialog (${locale.languageCode})', (
      tester,
    ) async {
      final c = await show(tester, promptBox: _chat, locale: locale);
      await tester.tap(findTooltip(l10n.actionRetry).first);
      await _settle(tester);
      expect(
        find.text(l10n.drawEditHint),
        findsNothing,
        reason: 'no Retry dialog',
      );
      expect(find.text(l10n.drawRetryMaskUnsupported), findsOneWidget);
      expect(images.requests, isEmpty);
      expect(c.read(drawControllerProvider).attempts.single.versions, isEmpty);
    });

    testWidgets('with the prompt box on a model that takes a mask, Retry '
        'asks, then sends what was typed with that model '
        '(${locale.languageCode})', (tester) async {
      final c = await show(tester, promptBox: _gpt, locale: locale);
      await tester.tap(findTooltip(l10n.actionRetry).first);
      await _settle(tester);
      expect(find.text(l10n.drawEditHint), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'Brighter');
      await tester.tap(find.widgetWithText(FilledButton, l10n.actionRetry));
      await _settle(tester);
      final sent = images.requests.single;
      expect(sent.modelRef, _gpt);
      expect(sent.mask, isNotNull);
      expect(sent.references, hasLength(1));
      expect(sent.prompt, startsWith('Brighter'));
      expect(find.text(l10n.drawRetryMaskUnsupported), findsNothing);
      final card = c.read(drawControllerProvider).attempts.single;
      expect(
        [for (final v in card.versions) v.request.modelRef],
        [_chat, _gpt],
      );
    });
  }
}

/// Pumps frames with real time between them.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}
