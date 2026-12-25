import 'dart:async';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A removal always happens: its Undo window closes after eight seconds
/// whether or not Buddy is visible, and a phone sent to the background
/// completes it at once (owner, 2026-11-08, REG-213).
void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(AppLocalizationsEn()),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    ActivityRegistry.instance.reset();
    await db.close();
  });

  /// A removal whose commit the test watches.
  ({bool Function() committed}) remove() {
    var committed = false;
    unawaited(
      container
          .read(durableRemovalServiceProvider)
          .offer(
            successMessage: 'Removed',
            failureMessage: 'Could not remove it.',
            restore: () {},
            commit: () async => committed = true,
          ),
    );
    return (committed: () => committed);
  }

  Future<void> host(WidgetTester tester) => tester.pumpWidget(
    l10nProviderHost(container, const Scaffold(body: Text('Home'))),
  );

  void sendToBackground(WidgetTester tester) {
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  }

  void bringBack(WidgetTester tester) {
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  testWidgets(
    'on a computer, an Undo window closes after eight seconds while Buddy is '
    'hidden and draws no frames',
    (tester) async {
      await host(tester);
      final removal = remove();
      await tester.pump();
      await tester.pump();
      // Fully faded in, as a toast is by the time anyone leaves Buddy.
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Removed'), findsOneWidget);
      // Minimised: nothing is drawn from here on.
      sendToBackground(tester);
      await tester.binding.delayed(const Duration(seconds: 7));
      expect(removal.committed(), isFalse, reason: 'Undo is still offered');
      expect(ActivityRegistry.instance.running, [Activity.undo]);
      await tester.binding.delayed(const Duration(seconds: 2));
      expect(removal.committed(), isTrue);
      expect(ActivityRegistry.instance.idle, isTrue);
      bringBack(tester);
      await tester.pumpAndSettle();
      expect(find.text('Removed'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.linux),
  );

  testWidgets(
    'a phone sent to the background completes its open removal at once, and '
    'Undo is gone when Buddy is back',
    (tester) async {
      await host(tester);
      final removal = remove();
      await tester.pump();
      await tester.pump();
      expect(find.text('Undo'), findsOneWidget);
      sendToBackground(tester);
      await tester.binding.delayed(Duration.zero);
      expect(removal.committed(), isTrue);
      expect(ActivityRegistry.instance.idle, isTrue);
      bringBack(tester);
      await tester.pump();
      expect(find.text('Removed'), findsNothing);
      expect(find.text('Undo'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets(
    'a removal whose Undo was not shown yet completes too, and never shows',
    (tester) async {
      await host(tester);
      final removal = remove();
      sendToBackground(tester);
      await tester.binding.delayed(Duration.zero);
      expect(removal.committed(), isTrue);
      bringBack(tester);
      await tester.pump();
      await tester.pump();
      expect(find.text('Removed'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );
}
