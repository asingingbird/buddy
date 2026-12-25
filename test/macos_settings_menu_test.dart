import 'dart:async';

import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// Buddy ▸ Settings… and ⌘, in the macOS app menu: AppDelegate.swift sends
/// `openSettings` over `app/menu` (owner, 2026-11-08, XC-41.7).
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
    router = container.read(routerProvider);
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> pumpMacApp(WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(router),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> chooseSettingsInMenu(WidgetTester tester) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'app/menu',
      const StandardMethodCodec().encodeMethodCall(
        const MethodCall('openSettings'),
      ),
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  testWidgets('XC-41.7 the app menu\'s Settings… opens the Settings tab', (
    tester,
  ) async {
    await pumpMacApp(tester);
    expect(router.state.uri.path, '/');
    await chooseSettingsInMenu(tester);
    expect(router.state.uri.path, '/settings');
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(ChatScreen), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'XC-41.7 the app menu\'s Settings… leaves a page or dialog over the shell',
    (tester) async {
      await pumpMacApp(tester);
      // The bar's Settings button is covered, and switching branches would
      // drop the page without asking.
      unawaited(router.push<void>('/settings/general'));
      await tester.pumpAndSettle();
      await chooseSettingsInMenu(tester);
      expect(find.byType(GeneralSettingsScreen), findsOneWidget);
      expect(router.state.uri.path, '/settings/general');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(router.state.uri.path, '/');
      expect(find.byType(ChatScreen), findsOneWidget);

      unawaited(
        showDialog<void>(
          context: tester.element(find.byType(ChatScreen)),
          builder: (_) => const AlertDialog(content: Text('Dialog draft')),
        ),
      );
      await tester.pumpAndSettle();
      await chooseSettingsInMenu(tester);
      expect(find.text('Dialog draft'), findsOneWidget);
      expect(router.state.uri.path, '/');
      expect(find.byType(ChatScreen), findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
