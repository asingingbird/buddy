import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/ui/widgets/actions_pager_footer.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
  @override
  String get currentSessionId => 'fixture';
  void show(List<ChatMessage> messages, {bool sending = false}) =>
      state = state.copyWith(messages: messages, sending: sending);
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  late AppDatabase db;
  late _Chat chat;
  late ProviderContainer container;

  Future<void> setup() async {
    db = AppDatabase(NativeDatabase.memory());
    chat = _Chat();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(() => chat),
      ],
    );
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Test',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    await providers.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'test',
        displayName: 'Test model',
        caps: ent.ModelCapabilities(),
      ),
    );
    await container.read(providersControllerProvider.future);
    container.read(chatControllerProvider.notifier);
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
  }

  for (final locale in ['en', 'zh']) {
    testWidgets('REG-290: retried footer keeps its lines busy, $locale', (
      tester,
    ) async {
      await tester.runAsync(setup);
      final messages = [
        const ChatMessage(
          id: 'u1',
          role: Role.user,
          text: 'Please explain this.',
        ),
        const ChatMessage(
          id: 'a1',
          role: Role.assistant,
          text: 'A reply you are reading.',
          incomplete: true,
          versions: [
            ChatMessageVersion(text: 'First attempt.'),
            ChatMessageVersion(
              text: 'A reply you are reading.',
              incomplete: true,
            ),
          ],
          selectedVersion: 1,
        ),
        const ChatMessage(id: 'u2', role: Role.user, text: 'Another question.'),
        const ChatMessage(
          id: 'a2',
          role: Role.assistant,
          text: 'Another reply.',
        ),
      ];
      chat.show(messages);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const ChatScreen(),
          locale: Locale(locale),
          theme: l10nTheme(),
        ),
      );
      await tester.pumpAndSettle();
      final footer = find.byType(ActionsPagerFooter).first;
      final idleHeight = tester.getSize(footer).height;
      expect(idleHeight, 108);
      final belowY = tester.getTopLeft(find.text('Another question.')).dy;
      chat.show(messages, sending: true);
      await tester.pump();
      expect(tester.getSize(footer).height, closeTo(idleHeight, 0.01));
      expect(
        tester.getTopLeft(find.text('Another question.')).dy,
        closeTo(belowY, 0.01),
      );
      chat.show(messages);
      await tester.pump();
      expect(tester.getSize(footer).height, closeTo(idleHeight, 0.01));
    });
  }
}
