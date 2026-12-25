import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';

class _Incoming extends IncomingFileController {
  @override
  IncomingFile? build() => null;
  void receive(String path) =>
      state = (path: path, kind: incomingFileKind(path)!);

  @override
  void take() {}
  @override
  void consume() => state = null;
}

Future<void> _waitFor(WidgetTester tester, bool Function() outcome) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!outcome() && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
  expect(outcome(), isTrue);
}

/// Lets the app run for a while, real file reads included.
Future<void> _run(WidgetTester tester) async {
  for (var frame = 0; frame < 30; frame++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
  }
}

/// A desktop `incoming_file` channel with an empty native inbox. The test
/// resets [debugDefaultTargetPlatformOverride] at its end.
void _desktopInbox(WidgetTester tester) {
  debugDefaultTargetPlatformOverride = TargetPlatform.linux;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel('incoming_file'),
    (_) async => <String>[],
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('incoming_file'),
      null,
    ),
  );
}

/// The OS opens [path] in the running app.
void _open(WidgetTester tester, String path) => unawaited(
  tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'incoming_file',
    const StandardMethodCodec().encodeMethodCall(MethodCall('openFile', path)),
    (_) {},
  ),
);

/// The (name, content) [files] in a fresh folder.
Future<List<File>> _files(
  WidgetTester tester,
  List<(String, String)> files,
) async {
  final root = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('incoming-queue-'),
  ))!;
  addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
  return (await tester.runAsync(
    () => Future.wait([
      for (final (name, content) in files)
        File('${root.path}/$name').writeAsString(content),
    ]),
  ))!;
}

void main() {
  testWidgets(
    'queued incoming backup survives disposal while its data operation is held',
    (tester) async {
      _desktopInbox(tester);
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('incoming-reload-'),
      ))!;
      addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
      final source = File('${root.path}/Second.BBK');
      await tester.runAsync(() => source.writeAsString('backup fixture'));
      final db = (await tester.runAsync(returningUserDatabase))!;
      addTearDown(db.close);
      GoRouter makeRouter() => GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(body: Text('Home')),
          ),
          GoRoute(
            path: '/settings/backup',
            builder: (_, state) => Scaffold(body: Text(state.extra! as String)),
          ),
        ],
      );
      final firstRouter = makeRouter();
      final secondRouter = makeRouter();
      addTearDown(firstRouter.dispose);
      addTearDown(secondRouter.dispose);
      ProviderContainer scope(GoRouter router) => ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          routerProvider.overrideWithValue(router),
        ],
      );
      final first = scope(firstRouter);
      final second = scope(secondRouter);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final restore = ActivityRegistry.instance.beginExclusive(
        Activity.restore,
      )!;
      addTearDown(restore.release);
      incomingStartupPaths.add(source.path);
      await tester.pumpWidget(
        UncontrolledProviderScope(container: first, child: const BuddyApp()),
      );
      // A restore runs, so the offered backup waits for it to end.
      await _waitFor(
        tester,
        () => first.read(incomingFileProvider)?.path == source.path,
      );
      await _run(tester);
      expect(firstRouter.state.uri.path, '/');
      await tester.pumpWidget(const SizedBox.shrink());
      first.dispose();
      await tester.pumpWidget(
        UncontrolledProviderScope(container: second, child: const BuddyApp()),
      );
      await _waitFor(
        tester,
        () => second.read(incomingFileProvider)?.path == source.path,
      );
      await _run(tester);
      expect(secondRouter.state.uri.path, '/');
      restore.release();
      await _waitFor(
        tester,
        () => find.text(source.path).evaluate().isNotEmpty,
      );
      expect(secondRouter.state.uri.path, '/settings/backup');
      secondRouter.pop();
      await tester.pumpAndSettle();
      expect(second.read(incomingFileProvider), isNull);
      expect(await tester.runAsync(source.exists), isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  for (final extension in ['BS', 'bS', 'JsOn', 'mD', 'MaRkDoWn', 'TxT']) {
    testWidgets(
      'incoming .$extension uses agent importer without changing the original path',
      (tester) async {
        final directory = (await tester.runAsync(
          () => Directory.systemTemp.createTemp('buddy-incoming-case-'),
        ))!;
        addTearDown(
          () => tester.runAsync(() => directory.delete(recursive: true)),
        );
        final source = File('${directory.path}/MixedCase.$extension');
        // An invalid agent document produces a localized agent-import message.
        // Backup routing would instead show our backup route, and lowercasing the
        // actual path would fail to read this file on case-sensitive filesystems.
        await tester.runAsync(
          () => source.writeAsString(
            ['mD', 'MaRkDoWn', 'TxT'].contains(extension)
                ? '# Mixed case skill\n\nUse these instructions.'
                : '{}',
          ),
        );
        // Opening SQLite can load native assets, which must finish outside the
        // widget test's fake clock.
        final AppDatabase db = (await tester.runAsync(returningUserDatabase))!;
        addTearDown(db.close);
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => const Scaffold(body: Text('Home')),
            ),
            GoRoute(
              path: '/settings/backup',
              builder: (_, _) => const Scaffold(body: Text('Backup route')),
            ),
          ],
        );
        addTearDown(router.dispose);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            routerProvider.overrideWithValue(router),
            incomingFileProvider.overrideWith(_Incoming.new),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const BuddyApp(),
          ),
        );
        await tester.pumpAndSettle();
        final l10n = AppLocalizations.of(tester.element(find.text('Home')));
        final incoming =
            container.read(incomingFileProvider.notifier) as _Incoming;
        incoming.receive(source.path);
        final markdown = ['mD', 'MaRkDoWn', 'TxT'].contains(extension);
        // A share file that holds none of the three says so.
        final refusal = extension.toLowerCase() == 'bs'
            ? l10n.shareImportNotValid
            : l10n.importNotValid;
        for (var frame = 0; frame < 500; frame++) {
          // Pump in FakeAsync; only the importer's real file I/O runs outside it.
          // A pump awaited inside runAsync can park fake-zone continuations.
          await tester.pump(const Duration(milliseconds: 10));
          if (find
              .text(markdown ? l10n.importPreviewTitle : refusal)
              .evaluate()
              .isNotEmpty) {
            break;
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
        }
        expect(
          markdown
              ? find.byWidgetPredicate(
                  (widget) =>
                      widget is AlertDialog &&
                      widget.title is Text &&
                      (widget.title! as Text).data == l10n.importPreviewTitle,
                )
              : find.text(refusal),
          findsOneWidget,
        );
        expect(find.text('Backup route'), findsNothing);
        expect(router.state.uri.path, '/');
        expect(
          await tester.runAsync(source.exists),
          isTrue,
          reason: 'desktop originals stay owned by the user',
        );
        if (markdown) {
          await tester.tap(find.text(l10n.actionCancel));
          await tester.pumpAndSettle();
        }
        expect(container.read(incomingFileProvider), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  /// Home, and a Restore page that shows the file it was opened with.
  GoRouter restoreRouter() => GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: Text('Home')),
      ),
      GoRoute(
        path: '/settings/backup',
        builder: (_, state) => Scaffold(body: Text(state.extra! as String)),
      ),
    ],
  );

  testWidgets(
    'queued desktop backup opens wait for a running export and current route',
    (tester) async {
      _desktopInbox(tester);
      final [first, second] = await _files(tester, [
        ('First.bbk', 'backup fixture'),
        ('Second.bbk', 'backup fixture'),
      ]);
      final AppDatabase db = (await tester.runAsync(returningUserDatabase))!;
      addTearDown(db.close);
      final router = restoreRouter();
      addTearDown(router.dispose);
      // What the export holds from its save dialog until the file is written.
      final export = ActivityRegistry.instance.beginExclusive(Activity.backup)!;
      addTearDown(export.release);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          routerProvider.overrideWithValue(router),
        ],
      );
      addTearDown(container.dispose);
      incomingStartupPaths.addAll([first.path, second.path]);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BuddyApp(),
        ),
      );
      await _run(tester);
      expect(find.text(first.path), findsNothing);
      expect(find.text(second.path), findsNothing);
      expect(router.state.uri.path, '/');
      export.release();
      await _waitFor(tester, () => find.text(first.path).evaluate().isNotEmpty);
      await _run(tester);
      expect(find.text(second.path), findsNothing);
      expect(container.read(incomingFileProvider)?.path, first.path);
      router.pop();
      await _waitFor(
        tester,
        () => find.text(second.path).evaluate().isNotEmpty,
      );
      router.pop();
      await _waitFor(
        tester,
        () => container.read(incomingFileProvider) == null,
      );
      await tester.pumpAndSettle();
      expect(find.text('Home'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'a backup opens Restore while other work runs; an agent after it waits '
    'only for that Restore page',
    (tester) async {
      _desktopInbox(tester);
      final [backup, agent] = await _files(tester, [
        ('Reply.bbk', 'backup fixture'),
        ('Helper.json', '{}'),
      ]);
      final AppDatabase db = (await tester.runAsync(returningUserDatabase))!;
      addTearDown(db.close);
      final router = restoreRouter();
      addTearDown(router.dispose);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          routerProvider.overrideWithValue(router),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BuddyApp(),
        ),
      );
      await _run(tester);
      final l10n = AppLocalizations.of(tester.element(find.text('Home')));
      final reply = ActivityRegistry.instance.begin(Activity.chat);
      addTearDown(reply.release);
      // The page keeps Restore unavailable while the reply runs.
      _open(tester, backup.path);
      await _waitFor(
        tester,
        () => find.text(backup.path).evaluate().isNotEmpty,
      );
      expect(router.state.uri.path, '/settings/backup');
      // One import at a time: the agent waits for this page, not the reply.
      _open(tester, agent.path);
      await _run(tester);
      expect(find.text(l10n.importNotValid), findsNothing);
      router.pop();
      await _waitFor(
        tester,
        () => find.text(l10n.importNotValid).evaluate().isNotEmpty,
      );
      expect(ActivityRegistry.instance.running, [Activity.chat]);
      expect(router.state.uri.path, '/');
      await _waitFor(
        tester,
        () => container.read(incomingFileProvider) == null,
      );
      reply.release();
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
