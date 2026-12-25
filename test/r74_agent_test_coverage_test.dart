import 'dart:io';

import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  late AppDatabase db;
  late ProviderContainer container;
  late Directory root;
  late PathProviderPlatform oldPaths;
  setUp(() async {
    oldPaths = PathProviderPlatform.instance;
    root = await Directory.systemTemp.createTemp('r74-agent-test-coverage-');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final providers = container.read(providerRepoProvider);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'M',
        caps: ent.ModelCapabilities(vision: true, documents: true),
      ),
    );
    await container.read(providersControllerProvider.future);
  });
  tearDown(() async {
    await pumpEventQueue();
    container.dispose();
    await db.close();
    PathProviderPlatform.instance = oldPaths;
    await root.delete(recursive: true);
  });

  for (final (size, beside) in const [
    (Size(1200, 1200), true),
    (Size(390, 844), false),
  ]) {
    testWidgets('AGT-40.3 sent pictures at ${size.width.toInt()} px '
        '${beside ? 'sit side by side' : 'stack'} 4 px apart '
        '(Chat; ported from agent Test, request 31)', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      if (!beside) {
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
      }
      addTearDown(tester.view.reset);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(pumpEventQueue);
      });

      // Use the saved-message Chat fixture from r37/r39, with the original
      // test's two 200×150 pictures and file chips rendered in the real Chat.
      await tester.runAsync(() async {
        final store = container.read(attachmentStoreProvider);
        final picture = await store.saveReference(
          bytes: image.encodePng(image.Image(width: 200, height: 150)),
          mime: 'image/png',
        );
        await store.incRef(picture);
        final sessions = container.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 's1',
            title: 'a chat',
            defaultModelRef: 'p/m',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        await sessions.insertMessage(
          StoredMessage(
            id: 's1_u1',
            sessionId: 's1',
            createdAt: 1,
            message: Message(
              role: Role.user,
              parts: [
                ImagePart(picture),
                ImagePart(picture),
                const FilePart('f1', 'application/pdf', 'notes.pdf'),
                const FilePart('f2', 'text/plain', 'plan.txt'),
                const TextPart('Read these'),
              ],
            ),
          ),
        );
        await container.read(chatControllerProvider.notifier).openSession('s1');
        final theme = AppTheme.light();
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const ChatScreen(),
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(
                fontFamily: 'Roboto',
                fontFamilyFallback: const ['Noto Sans CJK SC'],
              ),
            ),
          ),
        );
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();

      final bubble = find.ancestor(
        of: find.text('Read these'),
        matching: find.byType(MessageBubble),
      );
      final pictures = find.descendant(
        of: bubble,
        matching: find.byType(MessageImage),
      );
      expect(pictures, findsNWidgets(2));
      final first = tester.getRect(pictures.first);
      final second = tester.getRect(pictures.last);
      if (beside) {
        expect(second.top, first.top);
        expect(second.left - first.right, moreOrLessEquals(4));
      } else {
        expect(second.left, first.left);
        expect(second.top - first.bottom, moreOrLessEquals(4));
      }
      Rect chipOutline(String name) => tester.getRect(
        find
            .descendant(
              of: find.descendant(
                of: bubble,
                matching: find.widgetWithText(Chip, name),
              ),
              matching: find.byType(Material),
            )
            .first,
      );
      final notes = chipOutline('notes.pdf');
      final plan = chipOutline('plan.txt');
      expect(notes.top - second.bottom, greaterThanOrEqualTo(4));
      expect(plan.left - notes.right, moreOrLessEquals(4));
    });
  }
}
