import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_servers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/returning_user_db.dart';

/// SHARE-KILLED B (owner, 2026-11-29): Buddy tells Android's runner it has a
/// file shared to it (`fileTaken`) only when that file's Import confirmation
/// or Restore page ends (imported, cancelled or closed), never while it is
/// open. Until then the runner owes the file, so an activity Android
/// re-creates after ending Buddy in the background hands it over again and
/// the same confirmation shows again (LaunchHandoffTest.kt); a file the user
/// answered is never handed over again (REG-237 line 6).
void main() {
  const channel = MethodChannel('incoming_file');
  final en = lookupAppLocalizations(const Locale('en'));

  /// Android's runner with an empty inbox; returns every `fileTaken` path.
  List<Object?> androidRunner(WidgetTester tester, {String? picks}) {
    final taken = <Object?>[];
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'fileTaken') taken.add(call.arguments);
      if (call.method == 'pickBackup') return picks;
      return null;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    return taken;
  }

  /// The runner hands Dart its inbox copy at [path], as for a Share.
  void share(WidgetTester tester, String path) => unawaited(
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'incoming_file',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('openFile', path),
      ),
      (_) {},
    ),
  );

  Future<void> run(WidgetTester tester, {int frames = 10}) async {
    for (var frame = 0; frame < frames; frame++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
  }

  Future<void> waitFor(WidgetTester tester, bool Function() outcome) async {
    for (var frame = 0; frame < 800 && !outcome(); frame++) {
      await run(tester, frames: 1);
    }
    expect(outcome(), isTrue);
  }

  /// Buddy on Android, its runner's inbox holding a copy named [name] with
  /// [content] in a folder of its own, and the routes of the pages a shared
  /// file opens ([routes]). Returns the app, its router, the copy, and every
  /// `fileTaken` path.
  Future<(ProviderContainer, GoRouter, File, List<Object?>)> app(
    WidgetTester tester,
    String name,
    String content, {
    List<RouteBase> routes = const [],
  }) async {
    final taken = androidRunner(tester);
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final root = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('incoming-answer-'),
    ))!;
    addTearDown(() => tester.runAsync(() => root.delete(recursive: true)));
    final copy = File('${root.path}/incoming/s1/$name');
    await tester.runAsync(() async {
      await copy.parent.create(recursive: true);
      await copy.writeAsString(content);
    });
    final AppDatabase db = (await tester.runAsync(returningUserDatabase))!;
    addTearDown(db.close);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
        ...routes,
      ],
    );
    addTearDown(router.dispose);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        routerProvider.overrideWithValue(router),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await run(tester);
    return (container, router, copy, taken);
  }

  for (final answer in ['Cancel', 'Import']) {
    testWidgets('a shared skill\'s Import confirmation tells the runner only '
        'once it ends ($answer)', (tester) async {
      final (container, _, skill, taken) = await app(
        tester,
        'Plain words.md',
        '---\nname: Plain words\ndescription: Short sentences.\n---\n'
            'Write plainly.\n',
      );
      share(tester, skill.path);
      await waitFor(
        tester,
        () => find.byType(AlertDialog).evaluate().isNotEmpty,
      );
      await run(tester);
      // Open: still owed, so Android ending Buddy now brings it back.
      expect(taken, isEmpty);

      await tester.tap(
        answer == 'Cancel'
            ? find.widgetWithText(TextButton, en.actionCancel)
            : find.widgetWithText(FilledButton, en.importAction),
      );
      await waitFor(tester, () => find.byType(AlertDialog).evaluate().isEmpty);
      await waitFor(tester, () => taken.isNotEmpty);
      await run(tester);
      expect(taken, [skill.path]);
      expect(container.read(incomingFileProvider), isNull);
      expect(
        container
            .read(agentLibraryProvider)
            .skills
            .any((s) => s.name == 'Plain words'),
        answer == 'Import',
      );
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('a shared MCP server file tells the runner only once its add '
      'page closes', (tester) async {
    final (container, router, server, taken) = await app(
      tester,
      'Search.bs',
      '{"format":"buddy.mcpServer/1","server":{"title":"Search",'
          '"url":"https://search.example/mcp","authKind":"none"}}',
      routes: [
        GoRoute(
          path: '${McpServersScreen.route}/add/:entry',
          builder: (_, _) => const Scaffold(body: Text('Add page')),
        ),
      ],
    );
    share(tester, server.path);
    await waitFor(tester, () => find.text('Add page').evaluate().isNotEmpty);
    await run(tester);
    expect(taken, isEmpty);
    router.pop();
    await waitFor(tester, () => taken.isNotEmpty);
    await run(tester);
    expect(taken, [server.path]);
    expect(container.read(incomingFileProvider), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  group('a shared backup\'s Restore page', () {
    /// A real backup at the runner's inbox, shared to Buddy and taken by
    /// Restore's importer (app.dart), with Restore open on it.
    Future<String> openShared(
      WidgetTester tester,
      BackupUiFixture fixture,
      List<Object?> taken,
    ) async {
      final backup = await fixture.backup(tester);
      late String path;
      await tester.runAsync(() async {
        final folder = Directory('${fixture.root.path}/incoming/b1')
          ..createSync(recursive: true);
        path = (await backup.copy('${folder.path}/shared.bbk')).path;
      });
      final incoming = fixture.container.read(incomingFileProvider.notifier);
      share(tester, path);
      await waitFor(
        tester,
        () => fixture.container.read(incomingFileProvider)?.path == path,
      );
      incoming.take();
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: path, incoming: true),
      );
      await run(tester);
      expect(taken, isEmpty, reason: 'open: still owed');
      return path;
    }

    backupTestWidgets('tells the runner once the backup is restored, before '
        'Done', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final taken = androidRunner(tester);
      final path = await openShared(tester, fixture, taken);

      await tester.enterText(find.byType(TextField), 'Tr0ubad0ur&3');
      await tester.pump();
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, en.backupUnlock),
      );
      await backupWait(
        tester,
        () => find
            .widgetWithText(FilledButton, en.backupRestoreAction)
            .evaluate()
            .isNotEmpty,
      );
      expect(taken, isEmpty, reason: 'unlocked, not yet restored');
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, en.backupRestoreAction),
      );
      await backupWait(
        tester,
        () => find.text(en.backupRestored).evaluate().isNotEmpty,
      );
      await run(tester);
      expect(find.text(en.backupDone), findsOneWidget);
      expect(taken, [path]);
      await tester.pumpWidget(const SizedBox());
      await run(tester);
      expect(taken, [path], reason: 'told once');
    });

    backupTestWidgets('tells the runner when it closes unrestored', (
      tester,
    ) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final taken = androidRunner(tester);
      final path = await openShared(tester, fixture, taken);
      await tester.pumpWidget(const SizedBox());
      await run(tester);
      expect(taken, [path]);
    });

    backupTestWidgets('Change file… answers the shared backup at once, so '
        'Android ending Buddy brings nothing back', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      late String other;
      final backup = await fixture.backup(tester);
      await tester.runAsync(() async {
        final folder = Directory('${fixture.root.path}/incoming/picked')
          ..createSync(recursive: true);
        other = (await backup.copy('${folder.path}/other.bbk')).path;
      });
      final taken = androidRunner(tester, picks: other);
      final path = await openShared(tester, fixture, taken);

      await backupTap(tester, find.text(en.backupChangeFile));
      await backupWait(
        tester,
        () => find.text('other.bbk').evaluate().isNotEmpty,
      );
      await run(tester);
      expect(taken, [path], reason: 'answered as the new file is read in');
      // Android ends Buddy: the page goes; nothing more is owed or told.
      await tester.pumpWidget(const SizedBox());
      await run(tester);
      expect(taken, [path], reason: 'told once');
    });
  });
}
