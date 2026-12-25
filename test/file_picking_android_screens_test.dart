import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/agent_sharing.dart';
import 'package:buddy/features/agents/skill_editor_screen.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/mcp/mcp_sharing.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/photo_samples.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// PLAT-23: on Android, file_selector read every picked file whole into
/// memory, so a 64 MiB PDF, or six 15 MiB ones picked together, ended Buddy
/// before Chat could refuse them. Chat's and the Workshop's File,
/// Agents → Import and the skill editor's import now pick through the
/// runner (`pickFiles` on `incoming_file`), which streams each file into its
/// inbox and copies none over the caller's limit; the screens refuse those by
/// size as before and attach the rest.
class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// file_selector, which must not open on Android.
class _Selector extends FileSelectorPlatform {
  int opens = 0;
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opens++;
    return const [];
  }

  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    opens++;
    return null;
  }
}

/// image_picker on Android, handing back [files] for Photo.
class _Photos extends ImagePickerPlatform {
  _Photos(this.files);
  final List<XFile> files;

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => files;
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

void main() {
  const channel = MethodChannel('incoming_file');
  const mib = 1024 * 1024;
  late AppDatabase db;
  late ProviderContainer c;
  late Directory dir;
  late _Selector selector;
  late FileSelectorPlatform oldSelector;
  late PathProviderPlatform oldPaths;
  final en = lookupAppLocalizations(const Locale('en'));
  final calls = <MethodCall>[];
  var answer = <Map<String, Object?>>[];

  setUp(() async {
    oldSelector = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = selector = _Selector();
    oldPaths = PathProviderPlatform.instance;
    dir = await Directory.systemTemp.createTemp('plat23');
    PathProviderPlatform.instance = _Paths(dir.path);
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call);
          return call.method == 'pickFiles' ? answer : null;
        });
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(AttachmentStore(db)),
        chatControllerProvider.overrideWith(_Chat.new),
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    c.dispose();
    await db.close();
    await dir.delete(recursive: true);
    FileSelectorPlatform.instance = oldSelector;
    PathProviderPlatform.instance = oldPaths;
  });

  /// A picked file's inbox copy, as the runner makes it.
  Future<String> copy(WidgetTester tester, String name, List<int> bytes) async {
    late String path;
    await tester.runAsync(() async {
      final folder = Directory('${dir.path}/incoming/picked/${name.hashCode}')
        ..createSync(recursive: true);
      path = (await File('${folder.path}/$name').writeAsBytes(bytes)).path;
    });
    return path;
  }

  Future<void> pump(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1100, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, child));
    await tester.pumpAndSettle();
  }

  /// Real time for the disk and the attachment store between frames.
  Future<void> settle(WidgetTester tester, bool Function() until) async {
    for (var frame = 0; frame < 100 && !until(); frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
  }

  Future<void> pickDocuments(WidgetTester tester) async {
    if (find.byType(ComposerAttachmentPanel).evaluate().isEmpty) {
      await tester.tap(findTooltip(en.chatAddAttachment));
      await tester.pumpAndSettle();
    }
    tester
        .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
        .options
        .singleWhere((o) => o.label == en.chatAttachFile)
        .onTap();
    await tester.pump();
  }

  for (final screen in ['chat', 'workshop']) {
    testWidgets(
      '$screen: File refuses a 64 MiB PDF by its size without reading it and '
      'attaches the rest',
      (tester) async {
        await pump(
          tester,
          screen == 'chat' ? const ChatScreen() : const WorkshopScreen(),
        );
        if (screen == 'workshop') {
          c.read(workshopControllerProvider.notifier).setModel('p/m');
          await tester.pumpAndSettle();
        }
        final notes = await copy(tester, 'notes.pdf', '%PDF-1.7'.codeUnits);
        answer = [
          {'name': 'big.pdf', 'path': null, 'size': 64 * mib},
          {'name': 'notes.pdf', 'path': notes, 'size': 8},
        ];
        await pickDocuments(tester);
        await settle(
          tester,
          () => find.text('notes.pdf').evaluate().isNotEmpty,
        );

        expect(selector.opens, 0, reason: 'file_selector reads it whole');
        final pick = calls.singleWhere((call) => call.method == 'pickFiles');
        final args = (pick.arguments as Map).cast<String, Object?>();
        expect(args['multiple'], isTrue);
        expect(args['limit'], 20 * mib);
        expect(args['mimeTypes'], contains('application/pdf'));
        expect(args['extensions'], contains('pdf'));
        expect(find.text(en.chatAttachmentLimit), findsOneWidget);
        expect(find.text('notes.pdf'), findsWidgets);
        expect(find.text('big.pdf'), findsNothing);
        final rows = await tester.runAsync(db.select(db.attachments).get);
        expect(rows, hasLength(1));
        // REG-249 line 5: the attachment has the bytes; Buddy's copy of the
        // user's document goes, with its folder.
        final saved = await tester.runAsync(
          () => c.read(attachmentStoreProvider).bytesOf(rows!.single.id),
        );
        expect(String.fromCharCodes(saved!), '%PDF-1.7');
        await settle(tester, () => !File(notes).parent.existsSync());
        expect(File(notes).existsSync(), isFalse);
        expect(File(notes).parent.existsSync(), isFalse);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  // ANDROID-LOC B (owner, 2026-11-27): no new permission; Android's photo
  // picker removes a photo's location, so File, the document picker, lists
  // pictures too (the owner's ANDROID-FILE A, 2026-11-27, kept as built: the
  // card had assumed File already did), and one picked there is added as a
  // photo with every detail when it goes as it is (at most 2048 px and
  // 3.75 MB, PHOTO-DETAILS-UNREAD B, below).
  for (final screen in ['chat', 'workshop']) {
    testWidgets(
      '$screen: File lists pictures on Android and adds one as a photo, its '
      'place kept',
      (tester) async {
        await pump(
          tester,
          screen == 'chat' ? const ChatScreen() : const WorkshopScreen(),
        );
        if (screen == 'workshop') {
          c.read(workshopControllerProvider.notifier).setModel('p/m');
          await tester.pumpAndSettle();
        }
        final photo = File(
          'test/fixtures/pictures/gps_small.jpg',
        ).readAsBytesSync();
        final path = await copy(tester, 'PXL_20261127.jpg', photo);
        final notes = await copy(tester, 'notes.pdf', '%PDF-1.7'.codeUnits);
        answer = [
          {'name': 'PXL_20261127.jpg', 'path': path, 'size': photo.length},
          {'name': 'notes.pdf', 'path': notes, 'size': 8},
        ];
        await pickDocuments(tester);
        await settle(
          tester,
          () => find.text('notes.pdf').evaluate().isNotEmpty,
        );
        await settle(tester, () => !File(path).parent.existsSync());

        final pick = calls.singleWhere((call) => call.method == 'pickFiles');
        final args = (pick.arguments as Map).cast<String, Object?>();
        expect(
          args['mimeTypes'],
          containsAll([
            'application/pdf',
            'image/jpeg',
            'image/png',
            'image/webp',
            'image/gif',
            'image/heic',
            'image/heif',
          ]),
        );
        expect(args['extensions'], containsAll(['pdf', 'jpg', 'jpeg', 'heic']));
        final rows = await tester.runAsync(db.select(db.attachments).get);
        expect(
          rows!.map((r) => r.mime),
          unorderedEquals(['image/jpeg', 'application/pdf']),
        );
        final image = rows.singleWhere((r) => r.mime == 'image/jpeg');
        final saved = await tester.runAsync(
          () => c.read(attachmentStoreProvider).bytesOf(image.id),
        );
        // The photo as chosen, its GPS with it.
        expect(saved, photo);
        expect(find.text('PXL_20261127.jpg'), findsNothing);
        expect(File(path).existsSync(), isFalse);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  // PHOTO-DETAILS-UNREAD B (owner, 2026-11-27, reversing PHOTO-ASIS-SIZE
  // B): a photo goes as it is only up to 2048 px and 3.75 MB, so a camera's
  // photo is made again at 2048 px, its colour profile kept and its place
  // and time left out.
  for (final screen in ['chat', 'workshop']) {
    testWidgets(
      '$screen: Photo stores a camera\'s photo of 4000 x 3000 px and 2.5 MB '
      'as Buddy\'s JPEG of 2048 px, its colour profile in it and no place',
      (tester) async {
        final previous = ImagePickerPlatform.instance;
        ImagePickerPlatform.instance = _Photos([
          XFile.fromData(cameraPhoto, name: 'PXL_20261127.jpg'),
        ]);
        addTearDown(() => ImagePickerPlatform.instance = previous);
        await pump(
          tester,
          screen == 'chat' ? const ChatScreen() : const WorkshopScreen(),
        );
        if (screen == 'workshop') {
          c.read(workshopControllerProvider.notifier).setModel('p/m');
          await tester.pumpAndSettle();
        }
        await tester.tap(findTooltip(en.chatAddAttachment));
        await tester.pumpAndSettle();
        tester
            .widget<ComposerAttachmentPanel>(
              find.byType(ComposerAttachmentPanel),
            )
            .options
            .singleWhere((o) => o.label == en.chatAttachPhoto)
            .onTap();
        await tester.pump();
        // Its decode takes a while in the isolate; the database is read
        // once the photo is pending, as a read while it is saved would wait
        // on frames that can't come.
        bool pending() => tester
            .widget<ChatInputBar>(find.byType(ChatInputBar))
            .pendingImages
            .isNotEmpty;
        for (var i = 0; i < 300 && !pending(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(pending(), isTrue);

        final row = await tester.runAsync(
          () => (db.select(db.attachments)).getSingle(),
        );
        expect(row!.mime, 'image/jpeg');
        final saved = await tester.runAsync(
          () => c.read(attachmentStoreProvider).bytesOf(row.id),
        );
        final picture = img.decodeJpg(saved!)!;
        expect((picture.width, picture.height), (2048, 1536));
        expect(img.decodeJpgExif(saved)?.isEmpty ?? true, isTrue);
        expect(profileOf(saved), adobeRgbProfile);
        expect(latin1.decode(saved), isNot(contains('xmpmeta')));
        expect(find.text(en.chatAttachmentLimit), findsNothing);
        expect(tester.takeException(), isNull);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );
  }

  test('File lists pictures on Android only; a picture is one by its name', () {
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      final types = chatFileTypes();
      debugDefaultTargetPlatformOverride = null;
      expect(
        types.mimeTypes,
        platform == TargetPlatform.android
            ? containsAll(['application/pdf', 'image/jpeg', 'image/heic'])
            : isNot(contains('image/jpeg')),
        reason: '$platform',
      );
    }
    expect(chatFileIsPicture('IMG_0001.HEIC'), isTrue);
    expect(chatFileIsPicture('PXL_20261127.jpg'), isTrue);
    expect(chatFileIsPicture('notes.pdf'), isFalse);
    expect(chatFileIsPicture('clip.mp4'), isFalse);
  });

  testWidgets(
    'Agents → Import refuses a file over 20 MiB by its size without reading it',
    (tester) async {
      answer = [
        {'name': 'Huge.json', 'path': null, 'size': 64 * mib},
      ];
      await pump(
        tester,
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => importAgentOrSkill(context, ref),
            child: const Text('Go'),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await settle(
        tester,
        () => find.text(en.importNotValid).evaluate().isNotEmpty,
      );
      expect(selector.opens, 0);
      final pick = calls.singleWhere((call) => call.method == 'pickFiles');
      final args = (pick.arguments as Map).cast<String, Object?>();
      expect(args['multiple'], isFalse);
      expect(args['limit'], 20 * mib);
      expect(find.text(en.importNotValid), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  // REG-309 line 4: MCP servers' Import sends an agent's or skill's .bs to
  // the Agents import, which takes 20 MiB, but asked the runner for 64 KiB:
  // a larger agent was not copied, its read threw, and nothing was said.
  testWidgets(
    "MCP servers → Import asks for a share file's 20 MiB, so an agent .bs "
    'over 64 KiB opens the Agents import',
    (tester) async {
      final text =
          '{"format":"buddy.agent/1","agent":{"identity":{"name":"Tutor"},'
          '"instructions":"${'Explain each step. ' * 5000}",'
          '"model":{"name":"m","kind":"openAiCompatible"}}}';
      expect(text.length, greaterThan(64 * 1024));
      final tutor = await copy(tester, 'Tutor.bs', text.codeUnits);
      // As MainActivity answers: a file over the caller's limit is not
      // copied, and only its name and size come back.
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method != 'pickFiles') return null;
            final limit = (call.arguments as Map)['limit'] as int?;
            final fits = limit == null || text.length <= limit;
            return [
              {
                'name': 'Tutor.bs',
                'path': fits ? tutor : null,
                'size': fits ? text.length : (limit + 1),
              },
            ];
          });
      Object? failed;
      var done = false;
      await pump(
        tester,
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => importMcpServer(context, ref).then<void>(
              (_) => done = true,
              onError: (Object e) {
                failed = e;
                done = true;
              },
            ),
            child: const Text('Go'),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await settle(
        tester,
        () =>
            failed != null ||
            find
                .widgetWithText(FilledButton, en.importAction)
                .evaluate()
                .isNotEmpty,
      );
      final pick = calls.singleWhere((call) => call.method == 'pickFiles');
      final args = (pick.arguments as Map).cast<String, Object?>();
      expect(args['limit'], 20 * mib);
      expect(failed, isNull);
      expect(find.textContaining('Tutor'), findsWidgets);
      expect(
        find.widgetWithText(FilledButton, en.importAction),
        findsOneWidget,
      );
      // Leave the preview, so the import finishes.
      await tester.tap(find.text(en.actionCancel).last);
      await settle(tester, () => done);
      expect(failed, isNull);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'REG-249.5: Agents → Import deletes its picked copy once it has read it',
    (tester) async {
      final picked = await copy(tester, 'Notes.json', 'not an agent'.codeUnits);
      answer = [
        {'name': 'Notes.json', 'path': picked, 'size': 12},
      ];
      await pump(
        tester,
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => importAgentOrSkill(context, ref),
            child: const Text('Go'),
          ),
        ),
      );
      await tester.tap(find.text('Go'));
      await settle(
        tester,
        () => find.text(en.importNotValid).evaluate().isNotEmpty,
      );
      expect(find.text(en.importNotValid), findsOneWidget);
      await settle(tester, () => !File(picked).parent.existsSync());
      expect(File(picked).existsSync(), isFalse);
      expect(File(picked).parent.existsSync(), isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'the skill editor imports a picked text file through the runner',
    (tester) async {
      await pump(tester, const SkillEditorScreen());
      final tone = await copy(tester, 'Tone.md', 'Answer kindly.'.codeUnits);
      answer = [
        {'name': 'Tone.md', 'path': tone, 'size': 14},
      ];
      await tester.tap(find.text(en.skillImportFile));
      await settle(
        tester,
        () => find.textContaining('Answer kindly.').evaluate().isNotEmpty,
      );
      expect(selector.opens, 0);
      final pick = calls.singleWhere((call) => call.method == 'pickFiles');
      final args = (pick.arguments as Map).cast<String, Object?>();
      expect(args['multiple'], isFalse);
      expect(args['limit'], isNull);
      expect(find.textContaining('Answer kindly.'), findsWidgets);
      // REG-249 line 5: read, then Buddy's copy goes.
      await settle(tester, () => !File(tone).existsSync());
      expect(File(tone).existsSync(), isFalse);
      expect(tester.takeException(), isNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
