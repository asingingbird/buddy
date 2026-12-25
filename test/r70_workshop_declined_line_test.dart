import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Llm extends Fake implements LlmService {}

/// C67-6 A in the Workshop (owner, 2026-11-15): a helper reply whose page
/// the user declined, reopened, reads "Declined: page reading" in the
/// secondary grey, not "Could not complete: page reading" in red; a page
/// that failed still reads so.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'M',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    c.listen(workshopControllerProvider, (_, _) {});
    final sessions = c.read(sessionRepoProvider);
    await sessions.upsertSession(
      const SessionRow(
        id: 'w1',
        title: 'Riverpod',
        defaultModelRef: 'p/m',
        createdAt: 1,
        updatedAt: 1,
        kind: SessionKind.workshop,
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 'u1',
        sessionId: 'w1',
        createdAt: 1,
        message: Message(
          role: Role.user,
          parts: const [TextPart('How do I use riverpod?')],
        ),
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: 'a1',
        sessionId: 'w1',
        createdAt: 2,
        message: Message(
          role: Role.assistant,
          parts: const [TextPart('Answer.')],
        ),
        versions: [
          StoredMessageVersion(
            text: 'Answer.',
            searches: [
              // As saved: "no" marks the page the user declined.
              SearchEntry.fromJson(const {
                'q': '',
                'ok': false,
                'e': 'web_fetch',
                'no': true,
              }),
              const SearchEntry(query: '', ok: false, engine: 'web_fetch'),
            ],
          ),
        ],
      ),
    );
  });

  tearDown(() async {
    await pumpEventQueue();
    c.dispose();
    await db.close();
  });

  for (final (locale, declined, failed) in [
    (
      const Locale('en'),
      'Declined: page reading',
      'Could not complete: page reading',
    ),
    (const Locale('zh'), '已拒绝：读取网页', '未能完成：读取网页'),
  ]) {
    testWidgets(locale.languageCode, (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const WorkshopScreen(sessionId: 'w1'),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      final theme = AppTheme.light();
      final line = find.text(declined);
      expect(line, findsOneWidget);
      final color = tester.widget<Text>(line).style?.color;
      expect(color, tester.element(line).appSecondaryText);
      expect(color, isNot(theme.colorScheme.error));
      // The page that failed keeps its red line.
      final failedLine = find.text(failed);
      expect(failedLine, findsOneWidget);
      expect(
        tester.widget<Text>(failedLine).style?.color,
        theme.colorScheme.error,
      );
    });
  }
}
