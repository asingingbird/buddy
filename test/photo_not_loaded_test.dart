import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_image_picker.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

// CHAT-65.6 A (owner, 2026-11-30): on iPhone and iPad a picked photo whose
// file can't be loaded (an iCloud-only photo with no network, a failed
// copy) was left out without a word, and a pick of only such photos did
// nothing at all, as if cancelled. The runner now counts them, and Chat,
// the Workshop and Draw say how many after adding the others: "1 photo
// couldn't be loaded." / "3 photos couldn't be loaded."

/// A small JPEG of the repository's, a photo the runner copied.
const _photo = 'test/fixtures/pictures/gps_small.jpg';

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

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

/// Answers the iPhone runner's picker with [paths] and [notLoaded].
List<MethodCall> _runner(List<String> paths, int notLoaded) {
  final calls = <MethodCall>[];
  const channel = MethodChannel('chat_photo_originals');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    calls.add(call);
    return {'paths': paths, 'notLoaded': notLoaded};
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  return calls;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the picker hands over the runner\'s count of photos it couldn\'t '
      'load', () async {
    _runner([_photo], 2);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      final picked = await pickChatImages();
      expect(picked.files.map((f) => f.path), [_photo]);
      expect(picked.notLoaded, 2);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  test('the words, en and zh', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final zh = lookupAppLocalizations(const Locale('zh'));
    expect(en.chatPhotosNotLoaded(1), "1 photo couldn't be loaded.");
    expect(en.chatPhotosNotLoaded(3), "3 photos couldn't be loaded.");
    expect(zh.chatPhotosNotLoaded(1), '有 1 张照片无法加载。');
    expect(zh.chatPhotosNotLoaded(3), '有 3 张照片无法加载。');
  });

  group('Chat and the Workshop on an iPhone', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await markWorkshopIntroSeen(db);
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_Store(db)),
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
          caps: ent.ModelCapabilities(vision: true, tools: true),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentRegistryProvider.future);
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<void> show(WidgetTester tester, String screen, String locale) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          screen == 'chat' ? const ChatScreen() : const WorkshopScreen(),
          locale: Locale(locale),
        ),
      );
      await tester.pumpAndSettle();
      if (screen == 'workshop') {
        c.read(workshopControllerProvider.notifier).setModel('p/m');
        await tester.pumpAndSettle();
      }
    }

    List<String> pending(WidgetTester tester) =>
        tester.widget<ChatInputBar>(find.byType(ChatInputBar)).pendingImages;

    /// Taps Photo, then gives the photos real time to be read.
    Future<void> photo(WidgetTester tester, AppLocalizations l10n) async {
      if (find.byType(ComposerAttachmentPanel).evaluate().isEmpty) {
        await tester.tap(findTooltip(l10n.chatAddAttachment));
        await tester.pumpAndSettle();
      }
      tester
          .widget<ComposerAttachmentPanel>(find.byType(ComposerAttachmentPanel))
          .options
          .singleWhere((o) => o.label == l10n.chatAttachPhoto)
          .onTap();
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
    }

    for (final screen in ['chat', 'workshop']) {
      for (final locale in ['en', 'zh']) {
        final l10n = lookupAppLocalizations(Locale(locale));
        testWidgets('$screen ($locale): a pick with one photo that couldn\'t '
            'be loaded adds the others and says so once', (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          try {
            final calls = _runner([_photo], 1);
            await show(tester, screen, locale);
            await photo(tester, l10n);
            expect(calls.single.method, 'pick');
            expect(pending(tester), hasLength(1));
            expect(find.text(l10n.chatPhotosNotLoaded(1)), findsOneWidget);
            expect(tester.takeException(), isNull);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        });

        testWidgets('$screen ($locale): a pick of photos none of which '
            'could be loaded says how many', (tester) async {
          debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
          try {
            _runner(const [], 3);
            await show(tester, screen, locale);
            await photo(tester, l10n);
            expect(pending(tester), isEmpty);
            expect(find.text(l10n.chatPhotosNotLoaded(3)), findsOneWidget);
          } finally {
            debugDefaultTargetPlatformOverride = null;
          }
        });
      }

      testWidgets('$screen: a pick that loaded every photo says nothing', (
        tester,
      ) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          _runner([_photo], 0);
          await show(tester, screen, 'en');
          await photo(tester, lookupAppLocalizations(const Locale('en')));
          expect(pending(tester), hasLength(1));
          expect(find.textContaining("couldn't be loaded"), findsNothing);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  });
}
