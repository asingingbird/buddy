import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderContainer container;
  const order = ['tavily', 'brave', 'exa', 'parallel', 'perplexity'];

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    final repo = container.read(searchConfigRepoProvider);
    await repo.setEngineOrder(order);
    await repo.setKeys('tavily', ['first-key', 'second-key']);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Finder item(String engine) => find.byKey(ValueKey('engine-$engine'));
  Finder card(String engine) =>
      find.descendant(of: item(engine), matching: find.byType(SettingsCard));

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(container, const WebSearchSettingsScreen()),
    );
    await tester.pumpAndSettle();
  }

  for (final (engine, expanded) in [
    ('tavily', false),
    ('tavily', true),
    ('exa', false),
  ]) {
    testWidgets('$engine expanded=$expanded lifts only the visible card', (
      tester,
    ) async {
      await pump(tester);
      if (expanded) {
        await tester.tap(
          find.descendant(of: item(engine), matching: find.text('API keys')),
        );
        await tester.pumpAndSettle();
      }
      final cardRect = tester.getRect(card(engine));
      final itemRect = tester.getRect(item(engine));
      expect(itemRect.height, cardRect.height + AppSpacing.sm);
      for (var i = 1; i < order.length; i++) {
        expect(
          tester.getRect(card(order[i])).top -
              tester.getRect(card(order[i - 1])).bottom,
          AppSpacing.sm,
          reason: 'keep the original inter-card spacing',
        );
      }
      final handle = find
          .descendant(
            of: item(engine),
            matching: find.byType(ReorderableDragStartListener),
          )
          .first;
      final gesture = await tester.startGesture(tester.getCenter(handle));
      await tester.pump(const Duration(milliseconds: 30));
      await gesture.moveBy(const Offset(0, 30));
      await tester.pump(const Duration(milliseconds: 250));
      final proxy = find.byWidgetPredicate(
        (w) => w is Material && w.elevation == 4,
      );
      expect(
        proxy,
        findsOneWidget,
        reason: 'a real handle drag must be active',
      );
      expect(tester.getSize(proxy), cardRect.size);
      final liftedCard = find.descendant(
        of: proxy,
        matching: find.byType(SettingsCard),
      );
      expect(tester.getRect(proxy), tester.getRect(liftedCard));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(card(engine)), cardRect);
      expect(tester.getRect(item(engine)), itemRect);
      expect(
        (await container.read(searchConfigRepoProvider).load()).engineOrder,
        order,
      );
    });
  }

  testWidgets('the real engine handle still reorders and persists', (
    tester,
  ) async {
    await pump(tester);
    final handle = find
        .descendant(
          of: item('tavily'),
          matching: find.byType(ReorderableDragStartListener),
        )
        .first;
    final start = tester.getCenter(handle);
    final target = Offset(start.dx, tester.getRect(card('brave')).center.dy);
    final gesture = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 30));
    for (var i = 1; i <= 12; i++) {
      await gesture.moveTo(Offset.lerp(start, target, i / 12)!);
      await tester.pump(const Duration(milliseconds: 30));
    }
    await gesture.up();
    await tester.pumpAndSettle();
    final saved =
        (await container.read(searchConfigRepoProvider).load()).engineOrder;
    expect(saved, ['brave', 'exa', 'tavily', 'parallel', 'perplexity']);
    expect(
      tester.getRect(card('tavily')).top,
      tester.getRect(card('exa')).bottom + AppSpacing.sm,
    );
  });
}
