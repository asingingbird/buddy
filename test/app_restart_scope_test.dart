import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/database_gate.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/drift.dart'
    show ApplyInterceptor, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

/// Keeps each launch recount the app starts, so the test can wait for it.
class _RecordingStore extends AttachmentStore {
  _RecordingStore(super.db);
  final runs = <Future<int>>[];
  @override
  Future<int> recountReferences() {
    final run = super.recountReferences();
    runs.add(run);
    return run;
  }
}

/// Holds the recount on its first page of messages once armed.
class _SnapshotPause extends QueryInterceptor {
  bool armed = false;
  final paused = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String statement,
    List<Object?> args,
  ) async {
    final rows = await super.runSelect(executor, statement, args);
    if (armed && statement.contains('FROM messages') && !paused.isCompleted) {
      paused.complete();
      await resume.future;
    }
    return rows;
  }
}

final _counter = NotifierProvider<_Counter, int>(_Counter.new);

class _Counter extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

/// "Delete all data" restarts the app and must then report the result from
/// INSIDE the new app, so the restart has to rebuild every provider and still
/// reach the caller once the new app can show something.
void main() {
  Widget host() => AppRestartScope(
    child: AppRestartReady(
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Consumer(
          builder: (context, ref, _) => Text('count ${ref.watch(_counter)}'),
        ),
      ),
    ),
  );

  testWidgets('a restart rebuilds every provider from scratch', (tester) async {
    await tester.pumpWidget(host());
    final context = tester.element(find.textContaining('count'));
    ProviderScope.containerOf(context).read(_counter.notifier).bump();
    await tester.pump();
    expect(find.text('count 1'), findsOneWidget);

    AppRestartScope.restart(tester.element(find.textContaining('count')));
    await tester.pump();
    expect(find.text('count 0'), findsOneWidget);
  });

  Widget gatedHost(List<Future<void>> readiness) {
    var load = 0;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    return AppRestartScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        databaseReadyProvider.overrideWith((ref) => readiness[load++]),
      ],
      child: DatabaseGate(
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) =>
              NotificationToastScope(child: AppRestartReady(child: child!)),
          home: const Scaffold(body: Text('Ready')),
        ),
      ),
    );
  }

  testWidgets(
    'result waits beyond 35 startup frames for the real toast scope',
    (tester) async {
      final ready = Completer<void>();
      await tester.pumpWidget(gatedHost([Future.value(), ready.future]));
      await tester.pumpAndSettle();
      var calls = 0;
      AppRestartScope.restart(
        tester.element(find.text('Ready')),
        afterRestart: (context) {
          calls++;
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(notificationServiceProvider.notifier).flash('Import complete');
          return true;
        },
      );
      for (var frame = 0; frame < 35; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(calls, 0);
      ready.complete();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(find.text('Import complete'), findsOneWidget);
      await tester.pump();
      expect(calls, 1);
    },
  );

  testWidgets('a second restart supersedes an undelivered result', (
    tester,
  ) async {
    final first = Completer<void>();
    final second = Completer<void>();
    await tester.pumpWidget(
      gatedHost([Future.value(), first.future, second.future]),
    );
    await tester.pumpAndSettle();
    final delivered = <String>[];
    AppRestartScope.restart(
      tester.element(find.text('Ready')),
      afterRestart: (_) {
        delivered.add('old');
        return true;
      },
    );
    await tester.pump();
    AppRestartScope.restart(
      tester.element(find.byType(CircularProgressIndicator)),
      afterRestart: (_) {
        delivered.add('new');
        return true;
      },
    );
    await tester.pump();
    first.complete();
    await tester.pump();
    expect(delivered, isEmpty);
    second.complete();
    await tester.pump();
    await tester.pump();
    expect(delivered, ['new']);
  });

  testWidgets('afterRestart gets a context inside the NEW scope', (
    tester,
  ) async {
    await tester.pumpWidget(host());
    final oldContext = tester.element(find.textContaining('count'));
    final oldContainer = ProviderScope.containerOf(oldContext);
    ProviderContainer? seen;
    AppRestartScope.restart(
      oldContext,
      afterRestart: (context) {
        seen = ProviderScope.containerOf(context, listen: false);
        return true;
      },
    );
    await tester.pump();
    await tester.pump();
    expect(seen, isNotNull);
    expect(seen, isNot(same(oldContainer)));
  });

  testWidgets('CHAT-34: the recount after an in-place reload reclaims a draft '
      'the app before it left, and keeps the new app\'s draft', (tester) async {
    final root = Directory.systemTemp.createTempSync('restart-recount-');
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    final probe = _SnapshotPause();
    final db = AppDatabase(NativeDatabase.memory().interceptWith(probe));
    addTearDown(() async {
      await db.close();
      PathProviderPlatform.instance = paths;
      root.deleteSync(recursive: true);
    });
    final store = _RecordingStore(db);
    // The recount and the attachment files run on real I/O and an isolate.
    Future<T> settle<T extends Object>(Future<T>? Function() pending) async {
      for (var i = 0; i < 500; i++) {
        final future = pending();
        if (future != null) {
          final value = await tester.runAsync(
            () => future
                .then<T?>((value) => value)
                .timeout(
                  const Duration(milliseconds: 10),
                  onTimeout: () => null,
                ),
          );
          if (value != null) return value;
        }
        await tester.pump();
      }
      fail('still pending');
    }

    Future<int> recount(int run) =>
        settle(() => store.runs.length > run ? store.runs[run] : null);
    Future<String> draft(int byte) async => (await tester.runAsync(
      () => store.save(bytes: Uint8List.fromList([byte]), mime: 'image/png'),
    ))!;

    await tester.pumpWidget(
      AppRestartScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(store),
        ],
        child: const DatabaseGate(
          child: MaterialApp(home: Scaffold(body: Text('Ready'))),
        ),
      ),
    );
    expect(await recount(0), 0);
    await tester.pump();
    // Chat's attach stages a draft (refCount 0); then Done after a restore,
    // or Delete all data, reloads Buddy in place, which drops that draft.
    final left = await draft(1);
    probe.armed = true;
    AppRestartScope.restart(tester.element(find.text('Ready')));
    // The new app stages a draft of its own while its recount reads its
    // snapshot (the row is in it), so only the run's mark keeps it.
    await settle(() => probe.paused.future.then((_) => true));
    expect(store.runs, hasLength(2));
    final live = await draft(2);
    probe.resume.complete();
    expect(await recount(1), 1);
    await tester.pump();
    expect(find.text('Ready'), findsOneWidget);
    expect(await tester.runAsync(() => store.bytesOf(left)), isNull);
    expect(await tester.runAsync(() => store.bytesOf(live)), [2]);
    expect(
      (await tester.runAsync(() => store.metadata(live)))!.refCount,
      0,
      reason: 'still a draft: Send gives it its reference',
    );
  });
}
