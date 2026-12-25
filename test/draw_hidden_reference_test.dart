import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show ChatController, ChatState, chatControllerProvider;
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/draw/draw_thumbnail.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/image/image_service_provider.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// DRAW-27.1 (owner, 2026-11-08, C): a picture hidden through Report → Hide
/// is covered where a copy of it was used as a reference image — a later
/// card's prompt and the prompt box — and left out of Share, while Retry and
/// Generate still send it.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  @override
  Future<String?> read(String keyRef) async => 'key';
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => true;
}

Uint8List _png(int red, int green, int blue) => Uint8List.fromList(
  img.encodePng(
    img.Image(width: 8, height: 8)..clear(img.ColorRgb8(red, green, blue)),
  ),
);

/// The pictures the model makes, one per request, in turn.
final _sunset = _png(240, 140, 60);
final _night = _png(20, 40, 90);
final _later = _png(90, 160, 90);

/// A picture of the user's own, attached beside the copy.
final _sketch = _png(200, 200, 200);

class _Images extends ImageService {
  _Images(AppDatabase db, this.store)
    : super(
        backends: {},
        providers: ProviderRepo(db),
        keys: _Keys(),
        attachments: store,
      );
  final AttachmentStore store;
  final requests = <ImageRequest>[];

  @override
  Future<ImageCapabilities?> capabilitiesFor(String modelRef) async =>
      const ImageCapabilities(
        sizes: ['1024x1024'],
        qualities: [ImageQuality.auto],
        maxReferences: 4,
        supportsMask: true,
        supportsEdit: true,
      );

  @override
  Stream<ImageServiceEvent> generate(
    ImageRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    final picture = [_sunset, _night, _later][requests.length % 3];
    requests.add(req);
    final id = await store.save(bytes: picture, mime: 'image/png');
    yield ImageSaved(SavedImage(fileId: id, mime: 'image/png', index: 0));
  }
}

class _Titles extends Fake implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('Lighthouses');
    yield const StreamDone(FinishReason.stop);
  }
}

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: [
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image 1',
        caps: const ent.ModelCapabilities(imageGen: true, imageEdit: true),
      ),
    ],
  );
  @override
  Future<void> markModelUsed(String modelRef) async {}
}

class _EmptyChat extends ChatController {
  @override
  ChatState build() => const ChatState();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final l10n = lookupAppLocalizations(const Locale('en'));
  late Directory root;
  late AppDatabase db;
  late AttachmentStore store;
  late _Images images;
  late ProviderContainer container;

  ProviderContainer open() => ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      imageServiceProvider.overrideWithValue(images),
      llmServiceProvider.overrideWithValue(_Titles()),
      providersControllerProvider.overrideWith(_Models.new),
      chatControllerProvider.overrideWith(_EmptyChat.new),
    ],
  );

  setUp(() async {
    root = Directory.systemTemp.createTempSync('draw-hidden-reference-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    store = AttachmentStore(db);
    images = _Images(db, store);
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'title',
        providerId: 'p',
        apiName: 'gpt-4.1-mini',
        displayName: 'GPT-4.1 mini',
      ),
    );
    // A Title model is set, so no title warning sits over the canvas.
    await SettingsRepo(db).setString(titleModelSettingKey, 'p/title');
    container = open();
  });

  tearDown(() async {
    container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  });

  DrawController draw() => container.read(drawControllerProvider.notifier);
  DrawState state() => container.read(drawControllerProvider);

  /// Card 1 makes the sunset picture. Use as reference puts a copy of it in
  /// the prompt box beside a sketch of the user's own, and card 2 is made
  /// from both, which stay in the box.
  Future<void> seed() async {
    await draw().setModel('p/m');
    draw().setPrompt('A red and white lighthouse on a cliff at sunset');
    await draw().generate();
    final picture = state().attempts.single.candidates.single;
    final copy = await store.bytesOf(picture.fileId);
    expect(listEquals(copy, _sunset), isTrue);
    draw().addReference(ReferenceImage(bytes: copy!, mime: picture.mime));
    draw().addReference(ReferenceImage(bytes: _sketch, mime: 'image/png'));
    draw().setPrompt('The same lighthouse at night, under the northern lights');
    await draw().generate();
    expect(state().attempts, hasLength(2));
    expect(state().draft.references, hasLength(2));
  }

  Future<void> hideFirstCard() =>
      draw().setHidden(state().attempts.first.id, true);

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(container, const DrawScreen()));
    await tester.pump();
  }

  /// A thumbnail of [bytes]: a prompt's or the prompt box's reference, and
  /// a picture of the card once its file is read.
  Finder thumbnailOf(Uint8List bytes) => find.byWidgetPredicate(
    (widget) => widget is DrawThumbnail && listEquals(widget.bytes, bytes),
  );
  final covered = findTooltip(l10n.reportHiddenImage);

  testWidgets('a hidden picture is covered in a later prompt and in the '
      'prompt box, keeping only Remove there; Show brings it back', (
    tester,
  ) async {
    await tester.runAsync(seed);
    await pumpScreen(tester);
    expect(covered, findsNothing);
    expect(thumbnailOf(_sunset), findsAtLeastNWidgets(2));
    // Each pencil names its picture (XC-50.13).
    expect(findTooltip(l10n.annotateImageNumbered(1)), findsOneWidget);
    expect(findTooltip(l10n.annotateImageNumbered(2)), findsOneWidget);

    await tester.runAsync(hideFirstCard);
    await tester.pump();
    expect(covered, findsNWidgets(2), reason: 'card 2 and the prompt box');
    expect(thumbnailOf(_sunset), findsNothing);
    expect(thumbnailOf(_sketch), findsNWidgets(2), reason: 'not a copy');
    expect(findTooltip(l10n.removeImageNumbered(1)), findsOneWidget);
    expect(findTooltip(l10n.removeImageNumbered(2)), findsOneWidget);
    expect(findTooltip(l10n.annotateImageNumbered(1)), findsNothing);
    expect(findTooltip(l10n.annotateImageNumbered(2)), findsOneWidget);

    await tester.tap(covered.first);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing, reason: 'no viewer');

    await tester.runAsync(
      () => draw().setHidden(state().attempts.first.id, false),
    );
    await tester.pump();
    expect(covered, findsNothing);
    expect(thumbnailOf(_sunset), findsAtLeastNWidgets(2));
    expect(findTooltip(l10n.annotateImageNumbered(1)), findsOneWidget);
    expect(findTooltip(l10n.annotateImageNumbered(2)), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Share leaves the covered copy out of that prompt', (
    tester,
  ) async {
    await tester.runAsync(seed);
    await tester.runAsync(hideFirstCard);
    await pumpScreen(tester);

    await tester.tap(findTooltip(l10n.actionShare));
    await tester.pumpAndSettle();
    final turns = tester.widget<SharePage>(find.byType(SharePage)).turns;
    expect(turns.first.pictures, isEmpty, reason: 'the hidden card');
    expect([for (final i in turns.last.promptImages) i.bytes], [_sketch]);
    expect(turns.last.pictures, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  test('Retry and Generate still send a covered copy', () async {
    await seed();
    await hideFirstCard();
    final second = state().attempts[1];

    await draw().regenerate(second);
    expect(images.requests.last.references.map((r) => r.bytes), [
      _sunset,
      _sketch,
    ]);
    await draw().generate();
    expect(images.requests.last.references.map((r) => r.bytes), [
      _sunset,
      _sketch,
    ]);
    expect(images.requests, hasLength(4));
  });

  testWidgets('a reopened conversation covers the copy from its first frame', (
    tester,
  ) async {
    await tester.runAsync(seed);
    await tester.runAsync(hideFirstCard);
    final session = draw().currentSessionId;
    container.dispose();
    container = open();
    await tester.runAsync(() => draw().openSession(session));
    await pumpScreen(tester);
    expect(state().attempts, hasLength(2));
    expect(covered, findsOneWidget, reason: "card 2's prompt");
    expect(thumbnailOf(_sunset), findsNothing);
    expect(thumbnailOf(_sketch), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a saved copy attached after the Hide is covered too', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await draw().setModel('p/m');
      draw().setPrompt('A red and white lighthouse on a cliff at sunset');
      await draw().generate();
      await hideFirstCard();
      draw().addReference(
        ReferenceImage(bytes: Uint8List.fromList(_sunset), mime: 'image/png'),
      );
    });
    await pumpScreen(tester);
    // The hidden picture's content is read once the copy is attached.
    for (var i = 0; i < 100 && covered.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(covered, findsOneWidget);
    expect(thumbnailOf(_sunset), findsNothing);
    expect(findTooltip(l10n.removeImageNumbered(1)), findsOneWidget);
    expect(findTooltip(l10n.annotateImageNumbered(1)), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
