import 'dart:convert';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_image.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/image_viewer_page.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/error_presenter.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/image_viewer_button.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:drift/native.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _MalformedFiles extends FileSelectorPlatform {
  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => [
    XFile.fromData(Uint8List.fromList([1, 2, 3]), name: 'broken.png'),
  ];
}

class EditableChat extends ChatController {
  @override
  String get currentSessionId => 'test';
  @override
  ChatState build() => const ChatState(modelRef: 'p1/m1', webEnabled: true);
  void show(List<ChatMessage> messages) =>
      state = state.copyWith(messages: messages);
  void configure(String? modelRef) => state = ChatState(modelRef: modelRef);
  @override
  void setTemperature(double? value) => state = state.copyWith(
    temperature: value,
    clearTemperature: value == null,
  );
}

class RecordingVoice extends VoiceStatusController {
  final reads = <(String, String)>[];
  int stops = 0;
  void startReading() => state = const VoiceStatus(
    activity: VoiceActivity.reading,
    autoRead: true,
    playingMessageId: 'reading',
  );
  @override
  Future<void> stop() async {
    stops++;
    state = const VoiceStatus(autoRead: true);
  }

  @override
  VoiceStatus build() => const VoiceStatus(autoRead: true);
  @override
  void maybeAutoRead(String messageId, String text) =>
      reads.add((messageId, text));
}

class CountingImages extends AttachmentStore {
  CountingImages(super.db);
  final reads = <String, int>{};
  // A 16x16 RGB PNG, which the test engine decodes.
  final bytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAIAAACQkWg2AAAAFklEQVR42mO4o6FBEmIY1TCqYfhqAAAyBCwQhCQ/2gAAAABJRU5ErkJggg==',
  );
  @override
  Future<Uint8List?> bytesOf(String id) async {
    reads.update(id, (count) => count + 1, ifAbsent: () => 1);
    return bytes;
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late EditableChat chat;
  late RecordingVoice voice;
  late CountingImages images;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    chat = EditableChat();
    voice = RecordingVoice();
    images = CountingImages(db);
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(() => chat),
        voiceStatusProvider.overrideWith(() => voice),
        attachmentStoreProvider.overrideWithValue(images),
      ],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'test',
        displayName: 'Test',
        caps: ent.ModelCapabilities(tools: false, acceptsTemperature: true),
      ),
    );
    await container.read(providersControllerProvider.future);
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pumpScreen(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1200, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const ChatScreen(), locale: locale),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('persistent Chat speech toolbar uses shared Stop', (
    tester,
  ) async {
    await pumpScreen(tester);
    final l10n = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
    final idle = find.ancestor(
      of: findTooltip(l10n.chatAutoReadOn),
      matching: find.byType(IconButton),
    );
    final slot = tester.getRect(idle);
    final highlights = <Size>{};
    for (final tooltip in [l10n.chatAutoReadOn, l10n.chatOutline]) {
      final button = find.ancestor(
        of: findTooltip(tooltip),
        matching: find.byType(IconButton),
      );
      final paint = find
          .descendant(of: button, matching: find.byType(Material))
          .last;
      highlights.add(tester.getSize(paint));
    }
    // Every top-bar button paints the same compact highlight.
    expect(highlights, hasLength(1));
    voice.startReading();
    await tester.pump();
    expect(find.byType(CircleStopButton), findsOneWidget);
    // The Stop paints at its neighbours' highlight size.
    expect(
      tester.widget<CircleStopButton>(find.byType(CircleStopButton)).diameter,
      highlights.single.width,
    );
    expect(tester.getSize(find.byType(CircleStopButton)), const Size(48, 48));
    expect(tester.getRect(find.byType(CircleStopButton)), slot);
    await tester.tap(find.byType(CircleStopButton));
    await tester.pump();
    expect(voice.stops, 1);
    expect(find.byType(CircleStopButton), findsNothing);
    expect(tester.getRect(idle), slot);
  });

  testWidgets(
    'composer Stop replaces Send at matching paint size and restores it',
    (tester) async {
      final text = TextEditingController(text: 'question');
      addTearDown(text.dispose);
      var stopped = false;
      Future<void> pumpComposer(bool sending) => tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: ChatInputBar(
              controller: text,
              sending: sending,
              canSend: true,
              onSend: () {},
              onStop: () => stopped = true,
              onAttach: () {},
              onCamera: () {},
              pendingImages: const [],
              onRemoveImage: (_) {},
              onReplaceImage: (_, _) {},
              canAttach: true,
              onAttachDoc: () {},
              pendingDocs: const [],
              onRemoveDoc: (_) {},
              canAttachDoc: true,
            ),
          ),
        ),
      );
      await pumpComposer(false);
      final send = find.ancestor(
        of: findTooltip('Send'),
        matching: find.byType(IconButton),
      );
      final slot = tester.getRect(send);
      final paintedSend = find
          .descendant(of: send, matching: find.byType(Material))
          .last;
      expect(tester.getSize(paintedSend), const Size(40, 40));
      await pumpComposer(true);
      expect(send, findsNothing);
      expect(find.text('Stop'), findsNothing);
      final stop = find.byType(CircleStopButton);
      expect(tester.getRect(stop), slot);
      expect(tester.widget<CircleStopButton>(stop).diameter, 40);
      await tester.tap(stop);
      expect(stopped, isTrue);
      await pumpComposer(false);
      expect(stop, findsNothing);
      expect(tester.getRect(send), slot);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('desktop malformed image shows rejection instead of escaping', (
    tester,
  ) async {
    final files = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = _MalformedFiles();
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() {
      FileSelectorPlatform.instance = files;
    });
    try {
      await tester.runAsync(() async {
        await ProviderRepo(db).upsertModel(
          const ent.Model(
            id: 'm1',
            providerId: 'p1',
            apiName: 'm1',
            displayName: 'Vision',
            caps: ent.ModelCapabilities(vision: true),
          ),
        );
        container.invalidate(providersControllerProvider);
        await container.read(providersControllerProvider.future);
      });
      await pumpScreen(tester);
      await tester.runAsync(() async {
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).onAttach();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Attachment too large or unsupported.'),
        findsOneWidget,
      );
      expect(
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  for (final earlier in [false, true]) {
    testWidgets(
      'auto-read reads completed ${earlier ? 'earlier retry' : 'new reply'} once',
      (tester) async {
        await pumpScreen(tester);
        final later = earlier
            ? [
                const ChatMessage(
                  id: 'later',
                  role: Role.assistant,
                  text: 'history',
                ),
              ]
            : <ChatMessage>[];
        chat.show([
          const ChatMessage(
            id: 'reply',
            role: Role.assistant,
            text: '',
            streaming: true,
          ),
          ...later,
        ]);
        await tester.pump();
        chat.show([
          const ChatMessage(
            id: 'reply',
            role: Role.assistant,
            text: 'new text',
            streaming: true,
          ),
          ...later,
        ]);
        await tester.pump();
        chat.show([
          const ChatMessage(
            id: 'reply',
            role: Role.assistant,
            text: 'new text',
          ),
          ...later,
        ]);
        await tester.pump();
        chat.show([
          const ChatMessage(
            id: 'reply',
            role: Role.assistant,
            text: 'new text',
          ),
          ...later,
        ]);
        await tester.pumpAndSettle();
        expect(voice.reads, [('reply', 'new text')]);
      },
    );
  }

  testWidgets('history and empty completed replies are not auto-read', (
    tester,
  ) async {
    await pumpScreen(tester);
    chat.show([
      const ChatMessage(id: 'history', role: Role.assistant, text: 'old'),
    ]);
    chat.show([
      const ChatMessage(
        id: 'empty',
        role: Role.assistant,
        text: '',
        streaming: true,
      ),
    ]);
    chat.show([const ChatMessage(id: 'empty', role: Role.assistant, text: '')]);
    await tester.pumpAndSettle();
    expect(voice.reads, isEmpty);
  });

  testWidgets(
    'unsupported web search is off and disabled without clearing preference',
    (tester) async {
      await pumpScreen(tester);
      final bar = tester.widget<CapabilityBar>(find.byType(CapabilityBar));
      expect(
        bar.cells.singleWhere((c) => c.icon == AppIcons.webSearch).available,
        isFalse,
      );
      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
      final search = tester.widget<AppSwitch>(find.byType(AppSwitch).at(1));
      expect(search.value, isFalse);
      expect(search.onChanged, isNull);
      expect(container.read(chatControllerProvider).webEnabled, isTrue);
    },
  );

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'temperature default displays localized Auto in ${locale.languageCode}',
      (tester) async {
        await pumpScreen(tester, locale: locale);
        final bar = tester.widget<CapabilityBar>(find.byType(CapabilityBar));
        expect(
          (bar.cells.singleWhere((c) => c.icon == AppIcons.temperature).status
                  as CapText)
              .value,
          locale.languageCode == 'en' ? 'Auto' : '自动',
        );
        await tester.tap(find.byType(CapabilityBar));
        await tester.pumpAndSettle();
        expect(find.text('1.0'), findsNothing);
      },
    );
  }

  testWidgets(
    'pending images reuse reads on typing and decode at display size',
    (tester) async {
      final input = TextEditingController();
      addTearDown(input.dispose);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          ChatInputBar(
            controller: input,
            sending: false,
            canSend: true,
            onSend: () {},
            onStop: () {},
            onAttach: () {},
            onCamera: () {},
            pendingImages: const ['first', 'second'],
            onRemoveImage: (_) {},
            onReplaceImage: (_, _) {},
            canAttach: true,
            onAttachDoc: () {},
            pendingDocs: const [],
            onRemoveDoc: (_) {},
            canAttachDoc: true,
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'typing');
      await tester.pumpAndSettle();
      expect(images.reads, {'first': 1, 'second': 1});
      final image = tester.widget<Image>(find.byType(Image).first);
      // Drawn from its attachment, never keyed by its bytes (CHAT-52).
      expect(image.image, isA<AttachmentImage>());
      final picture = image.image as AttachmentImage;
      // Only the short side is bound, so the photo keeps its aspect ratio
      // (REG-10): 56 px at DPR 2.
      expect(picture.fileId, 'first');
      expect(picture.width, 112);
      expect(picture.height, isNull);
    },
  );

  testWidgets(
    'message image decodes at display size but retains original bytes',
    (tester) async {
      await db
          .into(db.attachments)
          .insert(
            AttachmentsCompanion.insert(
              id: 'first',
              path: 'first.png',
              mime: 'image/png',
              bytes: images.bytes.length,
              createdAt: 0,
            ),
          );
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const MessageImage(fileId: 'first'),
          scaffold: true,
        ),
      );
      // The picture decodes off the test's fake clock.
      for (
        var i = 0;
        i < 50 && find.byType(ImageViewerButton).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      final image = tester.widget<Image>(find.byType(Image));
      // Drawn from its attachment, keyed by its id and size, not its bytes
      // (CHAT-52).
      expect(image.image, isA<AttachmentImage>());
      final picture = image.image as AttachmentImage;
      expect(picture.fileId, 'first');
      // Short side only, aspect ratio kept (REG-10); square fixture.
      expect(picture.width, 400);
      expect(picture.height, isNull);
      await tester.tap(find.byType(Image));
      // The file and its row are read as the viewer opens.
      for (
        var i = 0;
        i < 50 && find.byType(ImageViewerPage).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();
      final viewer = tester.widget<ImageViewerPage>(
        find.byType(ImageViewerPage),
      );
      // The viewer gets the file's bytes, read when it opens.
      expect(viewer.bytes, images.bytes);
      final fullImage = tester.widget<Image>(
        find.descendant(
          of: find.byType(ImageViewerPage),
          matching: find.byType(Image),
        ),
      );
      expect(fullImage.image, isA<MemoryImage>());
    },
  );
  testWidgets(
    'XC14 model override warnings render friendly localized settings',
    (tester) async {
      for (final locale in [const Locale('en'), const Locale('zh')]) {
        await tester.pumpWidget(
          l10nHost(
            Builder(
              builder: (context) {
                final l10n = AppLocalizations.of(context);
                return ListView(
                  children: [
                    for (final parameter in [
                      'reasoning:high',
                      'temperature:medium',
                      'raw_api_key',
                    ])
                      Text(
                        modelOverrideWarning(
                          l10n,
                          'Friendly model',
                          parameter,
                        ).message,
                      ),
                  ],
                );
              },
            ),
            locale: locale,
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();
        final labels = tester
            .widgetList<Text>(find.byType(Text))
            .map((w) => w.data!)
            .join();
        expect(labels, contains('Friendly model'));
        expect(labels, isNot(contains('raw_api_key')));
        expect(labels, isNot(contains('temperature:')));
        expect(labels, isNot(contains('reasoning:')));
        if (locale.languageCode == 'zh') {
          expect(labels, contains('思考强度（高）'));
          expect(labels, contains('随机度'));
          expect(labels, isNot(contains('thinking')));
        }
      }
    },
  );

  testWidgets(
    'XC19 saved Chat failure rerenders language and preserves legacy markers',
    (tester) async {
      final stored = storeError(
        const LlmError(LlmErrorKind.authInvalid, 'private provider detail'),
      );
      container.read(chatControllerProvider);
      chat.show([
        ChatMessage(id: 'u', role: Role.user, text: 'Question'),
        ChatMessage(id: 'a', role: Role.assistant, text: '', error: stored),
      ]);
      await pumpScreen(tester);
      final en = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
      expect(find.text(en.chatErrorPrefix(en.errorAuth)), findsOneWidget);
      await pumpScreen(tester, locale: const Locale('zh'));
      final zh = AppLocalizations.of(tester.element(find.byType(ChatScreen)));
      expect(find.text(zh.chatErrorPrefix(zh.errorAuth)), findsOneWidget);
      expect(find.textContaining('private provider detail'), findsNothing);
      expect(
        presentChatError(zh, 'legacy diagnostic sentence'),
        zh.chatErrorPrefix('legacy diagnostic sentence'),
      );
      expect(
        presentChatError(zh, chatThinkingLimitMarker),
        zh.chatThinkingUsedOutputLimit,
      );
      expect(
        presentChatError(zh, 'chat.attachmentRejected:legacy detail'),
        zh.chatAttachmentRejected,
      );
      expect(
        presentStoredError(
          zh,
          'buddy.error:1:invalid',
          context: ErrorContext.chat,
        ),
        'buddy.error:1:invalid',
      );
    },
  );

  testWidgets('XC23.19 unconfigured Chat opens Providers from setup action', (
    tester,
  ) async {
    await ProviderRepo(db).deleteModel('m1');
    container.invalidate(providersControllerProvider);
    await container.read(providersControllerProvider.future);
    container.read(chatControllerProvider);
    chat.configure(null);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const ChatScreen()),
        GoRoute(
          path: '/settings/providers',
          builder: (_, _) => const Scaffold(body: Text('Provider destination')),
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
    await tester.tap(find.text('Providers & models'));
    await tester.pumpAndSettle();
    expect(find.text('Provider destination'), findsOneWidget);
  });

  testWidgets(
    'XC04 Chat Auto exposes selected semantics and toggles selection',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await pumpScreen(tester);
        await tester.tap(find.byType(CapabilityBar));
        await tester.pumpAndSettle();
        final auto = find.text('Auto');
        final selected = find.ancestor(
          of: auto,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.selected == true,
          ),
        );
        expect(selected, findsOneWidget);
        await tester.drag(find.byType(Slider).last, const Offset(40, 0));
        await tester.pumpAndSettle();
        expect(selected, findsNothing);
        final unselected = find.ancestor(
          of: auto,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.selected == false,
          ),
        );
        expect(unselected, findsOneWidget);
        await tester.tap(unselected);
        await tester.pumpAndSettle();
        expect(selected, findsOneWidget);
      } finally {
        handle.dispose();
      }
    },
  );

  testWidgets(
    'XC04 latest-message scroll action has localized accessible name',
    (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          l10nHost(
            Scaffold(
              body: FollowingListView<int>(
                controller: FollowingListController(),
                items: List.generate(30, (i) => i),
                idOf: (i) => '$i',
                itemBuilder: (_, i, _) =>
                    SizedBox(height: 100, child: Text('Message $i')),
              ),
            ),
            locale: const Locale('zh'),
          ),
        );
        await tester.pumpAndSettle();
        await tester.drag(find.byType(ListView), const Offset(0, 500));
        await tester.pumpAndSettle();
        expect(findTooltip('滚动到最新消息'), findsOneWidget);
        final node = tester.getSemantics(
          find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.label == '滚动到最新消息',
          ),
        );
        expect(
          node,
          matchesSemantics(
            label: '滚动到最新消息',
            isButton: true,
            isFocusable: true,
            hasFocusAction: true,
            hasTapAction: true,
          ),
        );
        await tester.tap(findTooltip('滚动到最新消息'));
        await tester.pumpAndSettle();
        expect(findTooltip('滚动到最新消息'), findsNothing);
      } finally {
        handle.dispose();
      }
    },
  );
}
