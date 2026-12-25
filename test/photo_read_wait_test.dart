import 'dart:async';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/send_key_handler.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

// CHAT-62 A (owner, 2026-11-30): a photo still being read when Send was
// pressed was left out of the message and landed in the empty box for the
// next one; the box showed nothing of it and Send stayed on. Now each photo
// being read shows as a tile with a ring and Send waits until it is added
// (or refused): Photo, Camera, File, a drop and a paste, in Chat, the
// Workshop and Draw.

final _en = lookupAppLocalizations(const Locale('en'));

/// A small JPEG of the repository's.
final _jpeg = File('test/fixtures/pictures/gps_small.jpg').readAsBytesSync();

/// A photo whose reading waits for [gate]: its length and bytes come once
/// the gate opens, as a large photo's do on a slow phone.
class _Held extends XFile {
  _Held(this.gate, String name, {Uint8List? bytes})
    : _bytes = bytes ?? _jpeg,
      super(name, name: name);
  final Completer<void> gate;
  final Uint8List _bytes;

  @override
  Future<int> length() async {
    await gate.future;
    return _bytes.length;
  }

  @override
  Future<Uint8List> readAsBytes() async {
    await gate.future;
    return _bytes;
  }
}

/// The attachment store, in memory: nothing is written to disk.
class _Store extends AttachmentStore {
  _Store(super.db);
  final kept = <String, Uint8List>{};

  @override
  Future<String> save({
    required Uint8List bytes,
    required String mime,
    int? width,
    int? height,
  }) async {
    final id = 'photo${kept.length}';
    kept[id] = bytes;
    return id;
  }

  @override
  Future<Uint8List?> bytesOf(String id) async => kept[id];

  @override
  Future<void> discardIfUnreferenced(String id) async {}
}

/// Chat with a model chosen; what Send sent.
class _Chat extends ChatController {
  final sent = <(String, List<String>)>[];

  @override
  ChatState build() => const ChatState(modelRef: 'p/m');

  @override
  Future<void> send(
    String text, {
    List<String> imageFileIds = const [],
    List<DocAttachment> docFiles = const [],
  }) async => sent.add((text, imageFileIds));
}

/// file_selector on a computer: hands back [files] for every dialog.
class _Selector extends FileSelectorPlatform {
  List<XFile> files = const [];

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => files;
}

/// image_picker on a phone: hands back [files] for Photo and the first for
/// Camera. Photo hands them over once [handing] completes, when set, as
/// Android's picker does once it has copied them all.
class _Photos extends ImagePickerPlatform {
  List<XFile> files = const [];
  Completer<void>? handing;

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    await handing?.future;
    return files;
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async => files.firstOrNull;
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState(
    draft: DrawDraft(modelRef: 'p/m'),
    capabilities: ImageCapabilities(maxReferences: 4, supportsMask: true),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderContainer c;
  late _Selector selector;
  late FileSelectorPlatform oldSelector;
  late _Photos photos;
  late ImagePickerPlatform oldPhotos;

  setUp(() async {
    oldSelector = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = selector = _Selector();
    oldPhotos = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = photos = _Photos();
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
        chatControllerProvider.overrideWith(_Chat.new),
        drawControllerProvider.overrideWith(_Draw.new),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'm',
        displayName: 'M',
        caps: ent.ModelCapabilities(vision: true, documents: true, tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    await c.read(agentRegistryProvider.future);
  });

  tearDown(() async {
    c.dispose();
    await db.close();
    FileSelectorPlatform.instance = oldSelector;
    ImagePickerPlatform.instance = oldPhotos;
  });

  Future<void> show(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, screen));
    await tester.pumpAndSettle();
    if (screen is WorkshopScreen) {
      c.read(workshopControllerProvider.notifier).setModel('p/m');
      await tester.pumpAndSettle();
    }
  }

  /// A few frames, and real time for the isolates: the rings never settle.
  Future<void> frames(WidgetTester tester, [int count = 30]) async {
    for (var i = 0; i < count; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> choose(WidgetTester tester, String option) async {
    if (find.byType(ComposerAttachmentPanel).evaluate().isEmpty) {
      await tester.tap(findTooltip(_en.chatAddAttachment));
      await tester.pumpAndSettle();
    }
    tester
        .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
        .options
        .singleWhere((o) => o.label == option)
        .onTap();
    await frames(tester, 5);
  }

  ChatInputBar bar(WidgetTester tester) =>
      tester.widget<ChatInputBar>(find.byType(ChatInputBar));

  /// The message box's Send (or Draw's Generate), by its tooltip.
  IconButton button(WidgetTester tester, String tooltip) =>
      tester.widget<IconButton>(
        find.ancestor(
          of: findTooltip(tooltip),
          matching: find.byType(IconButton),
        ),
      );

  Finder rings() => find.byType(PendingAttachmentProgress);

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(EditableText).last, text);
    await tester.pump();
  }

  for (final screen in ['chat', 'workshop']) {
    Widget screenOf() =>
        screen == 'chat' ? const ChatScreen() : const WorkshopScreen();

    testWidgets(
      '$screen on a computer: a photo being read shows a tile with a ring '
      'and Send waits; once it is added Send sends it',
      (tester) async {
        await show(tester, screenOf());
        final gate = Completer<void>();
        selector.files = [_Held(gate, 'photo.jpg')];
        await type(tester, 'What is in this photo?');
        await choose(tester, _en.chatAttachPhoto);

        final semantics = tester.ensureSemantics();
        expect(rings(), findsOneWidget);
        expect(bar(tester).readingImages, 1);
        expect(bar(tester).pendingImages, isEmpty);
        expect(
          find.bySemanticsLabel(_en.addingImageNumbered(1)),
          findsOneWidget,
        );
        semantics.dispose();
        expect(button(tester, _en.actionSend).onPressed, isNull);
        // Enter, set to send, sends nothing either: the text stays.
        await c.read(sendKeySettingProvider.notifier).set(true);
        await tester.tap(find.byType(TextField).last);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await frames(tester, 3);
        if (screen == 'chat') {
          expect(
            (c.read(chatControllerProvider.notifier) as _Chat).sent,
            isEmpty,
          );
        }
        expect(find.textContaining('What is in this photo?'), findsOneWidget);

        gate.complete();
        await frames(tester);
        expect(rings(), findsNothing);
        expect(bar(tester).pendingImages, hasLength(1));
        expect(button(tester, _en.actionSend).onPressed, isNotNull);
        if (screen == 'chat') {
          await tester.tap(findTooltip(_en.actionSend));
          await frames(tester, 3);
          final sent = (c.read(chatControllerProvider.notifier) as _Chat).sent;
          expect(sent.single.$1, 'What is in this photo?');
          expect(sent.single.$2, hasLength(1));
        }
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      '$screen on a computer: two photos dropped show two tiles at once, '
      'each replaced as it is added',
      (tester) async {
        await show(tester, screenOf());
        final first = Completer<void>();
        final second = Completer<void>();
        final drop = tester
            .widget<ComposerShell>(find.byType(ComposerShell))
            .drop!;
        unawaited(
          drop.onFiles!([_Held(first, 'a.jpg'), _Held(second, 'b.jpg')]),
        );
        await frames(tester, 5);
        expect(rings(), findsNWidgets(2));
        expect(button(tester, _en.actionSend).onPressed, isNull);

        first.complete();
        await frames(tester);
        expect(bar(tester).pendingImages, hasLength(1));
        expect(rings(), findsOneWidget);
        expect(button(tester, _en.actionSend).onPressed, isNull);

        second.complete();
        await frames(tester);
        expect(bar(tester).pendingImages, hasLength(2));
        expect(rings(), findsNothing);
        expect(button(tester, _en.actionSend).onPressed, isNotNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      '$screen on a computer: a photo refused while read takes its tile '
      'away and Send comes back',
      (tester) async {
        await show(tester, screenOf());
        final gate = Completer<void>();
        selector.files = [_Held(gate, 'scan.jpg', bytes: Uint8List(8))];
        await type(tester, 'Hello');
        await choose(tester, _en.chatAttachPhoto);
        expect(rings(), findsOneWidget);
        gate.complete();
        await frames(tester);
        expect(rings(), findsNothing);
        expect(bar(tester).pendingImages, isEmpty);
        expect(find.text(_en.chatAttachmentLimit), findsOneWidget);
        expect(button(tester, _en.actionSend).onPressed, isNotNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.linux),
    );

    testWidgets(
      '$screen on an Android phone: Photo and Camera show the tile while '
      'the photo is read',
      (tester) async {
        await show(tester, screenOf());
        for (final option in [_en.chatAttachPhoto, _en.chatAttachCamera]) {
          final gate = Completer<void>();
          photos.files = [_Held(gate, 'PXL_$option.jpg')];
          await choose(tester, option);
          expect(rings(), findsOneWidget, reason: option);
          expect(button(tester, _en.actionSend).onPressed, isNull);
          gate.complete();
          await frames(tester);
          expect(rings(), findsNothing, reason: option);
        }
        expect(bar(tester).pendingImages, hasLength(2));
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      '$screen on an iPhone: the photos picked show as tiles while the '
      'runner copies them, then as they are read',
      (tester) async {
        final copied = Completer<Object?>();
        const channel = MethodChannel('chat_photo_originals');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          // As the runner does once its sheet closes, before copying.
          await messenger.handlePlatformMessage(
            'chat_photo_originals',
            const StandardMethodCodec().encodeMethodCall(
              const MethodCall('picked', 2),
            ),
            (_) {},
          );
          return copied.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await show(tester, screenOf());
        await choose(tester, _en.chatAttachPhoto);
        expect(rings(), findsNWidgets(2));
        expect(button(tester, _en.actionSend).onPressed, isNull);

        copied.complete({
          'paths': ['test/fixtures/pictures/gps_small.jpg'],
          'notLoaded': 1,
        });
        await frames(tester);
        expect(rings(), findsNothing);
        expect(bar(tester).pendingImages, hasLength(1));
        expect(find.text(_en.chatPhotosNotLoaded(1)), findsOneWidget);
        expect(button(tester, _en.actionSend).onPressed, isNotNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.iOS),
    );

    // BD-CHAT-62 B (owner, 2026-12-01): Android's picker says nothing until
    // it has copied every photo picked, so one tile shows from the moment
    // Photo opens it until Buddy has them, then one tile each.
    testWidgets(
      '$screen on an Android phone: one tile while the picker hands the '
      'photos over, then one for each photo',
      (tester) async {
        await show(tester, screenOf());
        await type(tester, 'What is in these?');
        final handing = photos.handing = Completer<void>();
        final first = Completer<void>();
        final second = Completer<void>();
        photos.files = [_Held(first, 'PXL_1.jpg'), _Held(second, 'PXL_2.jpg')];
        await choose(tester, _en.chatAttachPhoto);
        expect(rings(), findsOneWidget);
        expect(bar(tester).readingImages, 1);
        expect(button(tester, _en.actionSend).onPressed, isNull);

        handing.complete();
        await frames(tester, 5);
        expect(rings(), findsNWidgets(2));
        expect(button(tester, _en.actionSend).onPressed, isNull);

        first.complete();
        second.complete();
        await frames(tester);
        expect(rings(), findsNothing);
        expect(bar(tester).pendingImages, hasLength(2));
        expect(button(tester, _en.actionSend).onPressed, isNotNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets(
      '$screen on an Android phone: the tile goes when no photo was picked',
      (tester) async {
        await show(tester, screenOf());
        await type(tester, 'Hello');
        final handing = photos.handing = Completer<void>();
        photos.files = const [];
        await choose(tester, _en.chatAttachPhoto);
        expect(rings(), findsOneWidget);
        expect(button(tester, _en.actionSend).onPressed, isNull);

        handing.complete();
        await frames(tester, 5);
        expect(rings(), findsNothing);
        expect(bar(tester).pendingImages, isEmpty);
        expect(button(tester, _en.actionSend).onPressed, isNotNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  testWidgets(
    'Draw on an Android phone: one tile while the picker hands the photos '
    'over, and Generate waits (BD-CHAT-62 B)',
    (tester) async {
      await show(tester, const DrawScreen());
      await type(tester, 'A cat in a hat');
      final handing = photos.handing = Completer<void>();
      final gate = Completer<void>();
      photos.files = [_Held(gate, 'PXL_1.jpg')];
      await tester.tap(findTooltip(_en.drawAddReference));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(_en.chatAttachPhoto));
      await frames(tester, 5);
      expect(rings(), findsOneWidget);
      expect(button(tester, _en.actionGenerate).onPressed, isNull);

      handing.complete();
      await frames(tester, 5);
      expect(rings(), findsOneWidget);
      expect(button(tester, _en.actionGenerate).onPressed, isNull);

      gate.complete();
      await frames(tester);
      expect(rings(), findsNothing);
      expect(c.read(drawControllerProvider).draft.references, hasLength(1));
      expect(button(tester, _en.actionGenerate).onPressed, isNotNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'Draw on a computer: the files chosen show a tile each while they are '
    'read, and Generate waits for them (BD-CHAT-62 B)',
    (tester) async {
      await show(tester, const DrawScreen());
      await type(tester, 'A cat in a hat');
      final first = Completer<void>();
      final second = Completer<void>();
      selector.files = [_Held(first, 'a.jpg'), _Held(second, 'b.jpg')];
      await tester.tap(findTooltip(_en.drawAddReference));
      await tester.pumpAndSettle();
      if (findTooltip(_en.chatAttachPhoto).evaluate().isNotEmpty) {
        await tester.tap(findTooltip(_en.chatAttachPhoto));
      }
      await frames(tester, 5);
      expect(rings(), findsNWidgets(2));
      expect(button(tester, _en.actionGenerate).onPressed, isNull);

      first.complete();
      await frames(tester);
      expect(rings(), findsOneWidget);
      expect(c.read(drawControllerProvider).draft.references, hasLength(1));
      expect(button(tester, _en.actionGenerate).onPressed, isNull);

      second.complete();
      await frames(tester);
      expect(rings(), findsNothing);
      expect(c.read(drawControllerProvider).draft.references, hasLength(2));
      expect(button(tester, _en.actionGenerate).onPressed, isNotNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'Draw on a phone: a reference being read shows a tile with a ring and '
    'Generate waits for it',
    (tester) async {
      await show(tester, const DrawScreen());
      await type(tester, 'A cat in a hat');
      final gate = Completer<void>();
      photos.files = [_Held(gate, 'PXL_1.jpg')];
      await tester.tap(findTooltip(_en.drawAddReference));
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(_en.chatAttachPhoto));
      await frames(tester, 5);
      final semantics = tester.ensureSemantics();
      expect(rings(), findsOneWidget);
      expect(find.bySemanticsLabel(_en.addingImageNumbered(1)), findsOneWidget);
      semantics.dispose();
      expect(button(tester, _en.actionGenerate).onPressed, isNull);

      gate.complete();
      await frames(tester);
      expect(rings(), findsNothing);
      expect(c.read(drawControllerProvider).draft.references, hasLength(1));
      expect(button(tester, _en.actionGenerate).onPressed, isNotNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
