import 'package:buddy/app/app.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

class _IdleCall extends CallController {
  @override
  CallState build() => const CallState();

  @override
  Future<void> start({String language = 'en'}) async {}
}

void main() {
  for (final (name, size) in [
    ('a phone', const Size(390, 844)),
    ('a desktop', const Size(1280, 800)),
  ]) {
    testWidgets('on $name, the top-bar buttons Chat, Draw and Call share '
        'stay put when switching between them', (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      FlutterSecureStorage.setMockInitialValues({});
      final db = await returningUserDatabase();
      addTearDown(db.close);
      // A chat model, so Chat shows its model line as Draw does.
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'Test',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          extraHeaders: {},
          keyRef: 'k1',
          enabled: true,
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-test',
          displayName: 'GPT Test',
          caps: ent.ModelCapabilities(),
          tagIds: [],
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            providerRepoProvider.overrideWithValue(repo),
            callProvider.overrideWith(_IdleCall.new),
          ],
          child: const BuddyApp(),
        ),
      );
      await tester.pumpAndSettle();

      /// Where each button of [tool]'s bar sits, by what it does.
      Future<Map<String, Rect>> bar(String tool, String newTooltip) async {
        ProviderScope.containerOf(tester.element(find.byType(MaterialApp)))
            .read(routerProvider)
            .go(navRegistry.firstWhere((d) => d.id == tool).route);
        await tester.pumpAndSettle();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        Rect at(String tooltip) =>
            tester.getRect(findTooltip(tooltip).hitTestable());
        return {
          'History': at('History'),
          'New': at(newTooltip),
          'Search': at('Search'),
          'Outline': at('Outline'),
        };
      }

      final chat = await bar('chat', 'New chat');
      final draw = await bar('draw', 'New canvas');
      final call = await bar('call', 'New session');
      expect(draw, chat);
      expect(call, chat);
    });
  }
}
