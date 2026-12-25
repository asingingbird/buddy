import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/features/settings/widgets/delete_all_data_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> delete(String keyRef) async {}
}

class _GatedWipe extends DataWipe {
  _GatedWipe(AppDatabase db) : super(db: db, keys: _Keys());
  final started = Completer<void>();
  final finished = Completer<int>();
  @override
  Future<int> run() {
    started.complete();
    return finished.future;
  }
}

void main() {
  testWidgets('popping the initiating page cannot skip the wipe restart', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final wipe = _GatedWipe(db);
    final identity = Provider<Object>((ref) => Object());
    var navigator = GlobalKey<NavigatorState>();
    Object? firstIdentity;
    Object? lastIdentity;
    await tester.pumpWidget(
      AppRestartScope(
        overrides: [
          dataWipeProvider.overrideWithValue(wipe),
          appDatabaseProvider.overrideWithValue(db),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            final nextIdentity = ref.watch(identity);
            if (lastIdentity != null &&
                !identical(lastIdentity, nextIdentity)) {
              navigator = GlobalKey<NavigatorState>();
            }
            lastIdentity = nextIdentity;
            firstIdentity ??= lastIdentity;
            return MaterialApp(
              navigatorKey: navigator,
              builder: (_, child) =>
                  NotificationToastScope(child: AppRestartReady(child: child!)),
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(body: Text('Home')),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      navigator.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: DeleteAllDataSection()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete all data'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'DELETE');
    await tester.pump();
    await tester.tap(find.text('Delete everything'));
    await tester.pump();
    await wipe.started.future;
    expect(ActivityRegistry.instance.running, contains(Activity.erase));
    expect(AppExitGuard.blockingDataOperation.value, isTrue);
    expect(AppExitGuard.mayExit(), isFalse);
    await navigator.currentState!.maybePop();
    await tester.pump();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(find.byType(DeleteAllDataSection), findsOneWidget);
    expect(lastIdentity, same(firstIdentity));
    wipe.finished.complete(0);
    await tester.pumpAndSettle();
    expect(lastIdentity, isNot(same(firstIdentity)));
    expect(ActivityRegistry.instance.running, isNot(contains(Activity.erase)));
    expect(AppExitGuard.blockingDataOperation.value, isFalse);
    expect(AppExitGuard.mayExit(), isTrue);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('All data deleted.'), findsOneWidget);
  });

  testWidgets('the wipe stays registered when its card is disposed mid-wipe', (
    tester,
  ) async {
    // About's lazy list disposes the card when an OS text-size change moves
    // it out of the cache area; the wipe and its restart continue.
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final wipe = _GatedWipe(db);
    final card = ValueNotifier(true);
    addTearDown(card.dispose);
    await tester.pumpWidget(
      AppRestartScope(
        overrides: [
          dataWipeProvider.overrideWithValue(wipe),
          appDatabaseProvider.overrideWithValue(db),
        ],
        child: MaterialApp(
          builder: (_, child) =>
              NotificationToastScope(child: AppRestartReady(child: child!)),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: card,
              builder: (_, shown, _) => shown
                  ? const DeleteAllDataSection()
                  : const Text('Scrolled away'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete all data'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'DELETE');
    await tester.pump();
    await tester.tap(find.text('Delete everything'));
    await tester.pump();
    await wipe.started.future;
    card.value = false;
    await tester.pump();
    expect(find.byType(DeleteAllDataSection), findsNothing);
    expect(ActivityRegistry.instance.running, contains(Activity.erase));
    expect(AppExitGuard.blockingDataOperation.value, isTrue);
    expect(AppExitGuard.mayExit(), isFalse);
    wipe.finished.complete(0);
    await tester.pumpAndSettle();
    expect(ActivityRegistry.instance.running, isNot(contains(Activity.erase)));
    expect(AppExitGuard.blockingDataOperation.value, isFalse);
    expect(AppExitGuard.handlers, isEmpty);
    expect(find.text('All data deleted.'), findsOneWidget);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
      'OS-opened backup survives real wipe cache cleanup and reload ($platform)',
      (tester) async {
        debugDefaultTargetPlatformOverride = platform;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final root = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('wipe-incoming-'),
        ))!;
        addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
        final inbox = Directory('${root.path}/incoming');
        await tester.runAsync(inbox.create);
        final backup = File('${inbox.path}/Waiting.bbk');
        await tester.runAsync(() => backup.writeAsString('backup fixture'));
        await tester.runAsync(
          () => File('${root.path}/old-profile.wav').writeAsString('old audio'),
        );
        final started = Completer<void>();
        final release = Completer<void>();
        final wipe = DataWipe(
          db: db,
          keys: _Keys(),
          supportDir: () async => root,
          tempDir: () async {
            started.complete();
            await release.future;
            return root;
          },
          tempIsPrivate: (_) => true,
        );
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('incoming_file'),
          (call) async => call.method == 'getPendingFiles' ? <String>[] : null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            const MethodChannel('incoming_file'),
            null,
          ),
        );
        await tester.pumpWidget(
          AppRestartScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              dataWipeProvider.overrideWithValue(wipe),
              routerProvider.overrideWith((ref) {
                final router = GoRouter(
                  routes: [
                    GoRoute(
                      path: '/',
                      builder: (_, _) =>
                          const Scaffold(body: DeleteAllDataSection()),
                    ),
                    GoRoute(
                      path: '/settings/backup',
                      builder: (_, state) =>
                          Scaffold(body: Text(state.extra! as String)),
                    ),
                  ],
                );
                ref.onDispose(router.dispose);
                return router;
              }),
            ],
            child: const BuddyApp(),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete all data'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'DELETE');
        await tester.pump();
        await tester.tap(find.text('Delete everything'));
        await tester.pump();
        final startedBy = DateTime.now().add(const Duration(seconds: 8));
        while (!started.isCompleted && DateTime.now().isBefore(startedBy)) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(started.isCompleted, isTrue);
        final replied = Completer<void>();
        const channel = MethodChannel('incoming_file');
        tester.binding.channelBuffers.push(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('openFile', backup.path)),
          (_) => replied.complete(),
        );
        final receivedBy = DateTime.now().add(const Duration(seconds: 8));
        while (!replied.isCompleted && DateTime.now().isBefore(receivedBy)) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(replied.isCompleted, isTrue);
        expect(find.text(backup.path), findsNothing);
        expect(AppExitGuard.mayExit(), isFalse);
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(CircularProgressIndicator),
          ),
          findsOneWidget,
        );
        // A native stream may still be copying when cache cleanup starts.
        final lateCopy = File('${inbox.path}/Arriving.bbk');
        final output = (await tester.runAsync(
          () => lateCopy.open(mode: FileMode.write),
        ))!;
        await tester.runAsync(() => output.writeString('first half'));
        release.complete();
        final deadline = DateTime.now().add(const Duration(seconds: 8));
        while (find.text(backup.path).evaluate().isEmpty &&
            DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 10));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(find.text(backup.path), findsOneWidget);
        expect(
          ActivityRegistry.instance.running,
          isNot(contains(Activity.erase)),
        );
        expect(AppExitGuard.mayExit(), isTrue);
        expect(await tester.runAsync(backup.readAsString), 'backup fixture');
        expect(
          await tester.runAsync(
            () => File('${root.path}/old-profile.wav').exists(),
          ),
          isFalse,
        );
        await tester.runAsync(() async {
          await output.writeString(' second half');
          await output.close();
          expect(await lateCopy.readAsString(), 'first half second half');
        });
        await tester.pumpWidget(const SizedBox.shrink());
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
}
