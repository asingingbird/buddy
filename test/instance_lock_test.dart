import 'dart:convert';
import 'dart:io';

import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/database_gate.dart';
import 'package:buddy/app/instance_lock.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Future<Process> holdLock(Directory directory) async {
  final child = await Process.start('dart', [
    'run',
    'test/support/instance_lock_process.dart',
    directory.path,
    'hold',
  ]);
  final ready = await child.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .first
      .timeout(const Duration(seconds: 30));
  expect(ready, 'ready');
  return child;
}

Future<void> expectLocked(Directory directory) async {
  final result = await Process.run('dart', [
    'run',
    'test/support/instance_lock_process.dart',
    directory.path,
    'probe',
  ]);
  expect(result.exitCode, 0, reason: result.stderr.toString());
  expect(result.stdout.toString().trim(), 'busy');
}

Future<void> settleStartup(WidgetTester tester) async {
  await tester.runAsync(() async {
    final container = ProviderScope.containerOf(
      tester.element(find.byType(DatabaseGate)),
    );
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (container.read(databaseReadyProvider).isLoading) {
      if (DateTime.now().isAfter(deadline)) {
        fail('Startup did not settle');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 10));
    }
  });
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'another process blocks startup before any database is created; retry acquires ownership',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('buddy-instance'),
      ))!;
      final child = (await tester.runAsync(() => holdLock(directory)))!;
      final lock = AppInstanceLock();
      addTearDown(
        () => tester.runAsync(() async {
          child.kill();
          await child.exitCode;
          await lock.close();
          await directory.delete(recursive: true);
        }),
      );
      Future<void>? preparation;
      var databaseOpens = 0;
      await tester.runAsync(() async {
        await tester.pumpWidget(
          AppRestartScope(
            overrides: [
              startupPreparationProvider.overrideWith((ref) {
                return preparation = lock.acquire(directory);
              }),
              appDatabaseProvider.overrideWith((ref) {
                databaseOpens++;
                final db = AppDatabase(NativeDatabase.memory());
                ref.onDispose(db.close);
                return db;
              }),
            ],
            child: const DatabaseGate(
              child: MaterialApp(home: Text('normal UI')),
            ),
          ),
        );
        try {
          await preparation;
        } on InstanceAlreadyRunningException {
          // The gate, not the test, presents the startup failure.
        }
      });
      await settleStartup(tester);
      expect(databaseOpens, 0);
      expect(
        find.byKey(const ValueKey('instance-already-running')),
        findsOneWidget,
      );
      expect(find.text('Buddy is already running'), findsOneWidget);
      expect(find.text('Quit'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(find.byKey(const ValueKey('database-open-folder')), findsNothing);
      expect(find.text('normal UI'), findsNothing);
      await tester.runAsync(() async {
        expect(await File('${directory.path}/buddy.ba').exists(), isFalse);
        expect(
          await File('${directory.path}/secure_store.enc').exists(),
          isFalse,
        );
        child.stdin.writeln('exit');
        expect(await child.exitCode, 0);
      });
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('instance-retry')));
        await tester.pump();
        await preparation;
      });
      await settleStartup(tester);
      expect(databaseOpens, 1);
      expect(find.text('normal UI'), findsOneWidget);
      await tester.runAsync(() => expectLocked(directory));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'normal startup owns the folder and in-app reload retains the lock',
    (tester) async {
      final directory = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('buddy-instance-reload'),
      ))!;
      final lock = AppInstanceLock();
      addTearDown(
        () => tester.runAsync(() async {
          await lock.close();
          await directory.delete(recursive: true);
        }),
      );
      Future<void>? preparation;
      var databaseOpens = 0;
      await tester.runAsync(() async {
        await tester.pumpWidget(
          AppRestartScope(
            overrides: [
              startupPreparationProvider.overrideWith((ref) {
                return preparation = lock.acquire(directory);
              }),
              appDatabaseProvider.overrideWith((ref) {
                databaseOpens++;
                final db = AppDatabase(NativeDatabase.memory());
                ref.onDispose(db.close);
                return db;
              }),
            ],
            child: DatabaseGate(
              child: MaterialApp(
                home: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => AppRestartScope.restart(context),
                    child: const Text('Reload'),
                  ),
                ),
              ),
            ),
          ),
        );
        await preparation;
      });
      await settleStartup(tester);
      expect(databaseOpens, 1);
      await tester.runAsync(() => expectLocked(directory));
      await tester.runAsync(() async {
        await tester.tap(find.text('Reload'));
        await tester.pump();
        await preparation;
      });
      await settleStartup(tester);
      expect(databaseOpens, 2);
      await tester.runAsync(() => expectLocked(directory));
      await tester.pumpWidget(const SizedBox());
    },
  );
}
