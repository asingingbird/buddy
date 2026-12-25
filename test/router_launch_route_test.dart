import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// Any Android app can start Buddy with a `route` extra, which the engine
/// hands Dart as the platform's default route. A cold start still opens Chat:
/// never Call, which would start a call and listen, and never a page that
/// needs what only Buddy itself passes.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late GoRouter router;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await returningUserDatabase();
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pumpApp(WidgetTester tester) async {
    router = container.read(routerProvider);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(router),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final route in ['/call?lang=en', '/settings/backup/restore']) {
    testWidgets('a cold start at the platform route $route opens Chat', (
      tester,
    ) async {
      tester.binding.platformDispatcher.defaultRouteNameTestValue = route;
      addTearDown(
        tester.binding.platformDispatcher.clearDefaultRouteNameTestValue,
      );
      await pumpApp(tester);
      expect(tester.takeException(), isNull);
      expect(router.state.uri.toString(), '/');
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(find.byType(CallScreen, skipOffstage: false), findsNothing);
    });
  }

  testWidgets('Restore without a backup file goes to Back up & restore', (
    tester,
  ) async {
    await pumpApp(tester);
    router.go('/settings/backup/restore');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(router.state.uri.path, '/settings/backup');
    expect(find.byType(BackupSettingsScreen), findsOneWidget);
  });
}
