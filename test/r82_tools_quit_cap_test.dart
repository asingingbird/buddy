import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

/// REG-303 line 24: a held-back save that never finishes writing holds a
/// quit for its two-second limit only (ActivityRegistry.flushPending).
void main() {
  tearDown(() {
    ActivityRegistry.instance.reset();
    AppExitGuard.reset();
  });

  backupTestWidgets('a held-back save that never finishes holds the quit '
      'about two seconds', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
      ],
    );
    addTearDown(router.dispose);
    final fixture = BackupUiFixture();
    await fixture.init(
      tester,
      overrides: [routerProvider.overrideWithValue(router)],
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: fixture.container,
          child: const BuddyApp(),
        ),
      );
      await tester.pump();
      await fixture.db.customSelect('SELECT 1').get();
    });
    await backupWait(tester, () => ActivityRegistry.instance.idle);
    await tester.pumpAndSettle();

    var flushes = 0;
    ActivityRegistry.instance.begin(
      Activity.scribe,
      flush: () {
        flushes++;
        return Completer<void>().future;
      },
    );
    final watch = Stopwatch()..start();
    // Without the limit the quit would wait for ever; give up after six.
    final response = await tester.runAsync(
      () => tester.binding.handleRequestAppExit().timeout(
        const Duration(seconds: 6),
        onTimeout: () => AppExitResponse.cancel,
      ),
    );
    watch.stop();
    await tester.pump();
    expect(find.byType(AlertDialog), findsNothing);
    expect(flushes, 1);
    expect(response, AppExitResponse.exit, reason: 'took ${watch.elapsed}');
    expect(watch.elapsed, greaterThanOrEqualTo(const Duration(seconds: 2)));
    expect(watch.elapsed, lessThan(const Duration(milliseconds: 2600)));
  });
}
