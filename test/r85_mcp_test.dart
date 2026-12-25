import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/features/settings/mcp/mcp_server_setup_screen.dart';
import 'package:buddy/features/settings/mcp/mcp_widgets.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_mcp_server.dart';
import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String ref) async => values[ref];
  @override
  Future<void> write(String ref, String value) async => values[ref] = value;
  @override
  Future<void> delete(String ref) async => values.remove(ref);
  @override
  Future<bool> has(String ref) async => values.containsKey(ref);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final _en = lookupAppLocalizations(const Locale('en'));

void main() {
  late HttpOverrides? previousOverrides;
  setUp(() {
    previousOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
  });
  tearDown(() => HttpOverrides.global = previousOverrides);

  // SET-46 line 1: the fields' controllers also notify on a click or a
  // selection, which changed no field but cleared Connect's list.
  group('SET-46 line 1: only an edit clears the listed tools', () {
    /// The custom server page with a fake server whose tools/list waits for
    /// [hold], its name and address filled in.
    Future<
      ({
        FakeMcpServer server,
        McpServerRepo repo,
        Finder fields,
        Future<void> Function(bool Function()) until,
        Future<void> Function() settle,
        Future<void> Function() close,
      })
    >
    open(WidgetTester tester, Completer<void> hold) async {
      final server = (await tester.runAsync(
        () => FakeMcpServer.start((r) async {
          if (r.method == 'tools/list') await hold.future;
          return modernHandler(
            tools: const [
              {
                'name': 'read',
                'inputSchema': {'type': 'object'},
              },
            ],
          )(r);
        }),
      ))!;
      addTearDown(() => tester.runAsync(server.close));
      late AppDatabase db;
      await tester.runAsync(() async {
        db = AppDatabase(NativeDatabase.memory());
      });
      final dio = Dio();
      final repo = McpServerRepo(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          mcpServerServiceProvider.overrideWith((ref) {
            final service = McpServerService(
              repo: repo,
              keys: _Keys(),
              dio: dio,
            );
            ref.onDispose(service.dispose);
            return service;
          }),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Scaffold()),
          GoRoute(
            path: '/add',
            builder: (_, _) =>
                const McpServerSetupScreen(entryId: mcpCustomServerId),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: l10nRouterHost(router),
        ),
      );
      await tester.pumpAndSettle();
      unawaited(router.push('/add'));
      await tester.pumpAndSettle();
      final fields = find.byType(TextField);
      await tester.enterText(fields.at(0), 'My server');
      await tester.enterText(fields.at(1), server.url);
      await tester.pumpAndSettle();
      Future<void> settle() async {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }

      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 100 && !done(); i++) {
          await settle();
        }
        expect(done(), isTrue);
      }

      Future<void> close() async {
        await tester.pumpWidget(const SizedBox());
        dio.close(force: true);
        await tester.pump(const Duration(seconds: 5));
      }

      return (
        server: server,
        repo: repo,
        fields: fields,
        until: until,
        settle: settle,
        close: close,
      );
    }

    String nameOf(WidgetTester tester, Finder field) =>
        tester.widget<TextField>(field).controller!.text;

    testWidgets('a click into Name after Connect keeps the list and Save; '
        'typing in it still clears them', (tester) async {
      final page = await open(tester, Completer<void>()..complete());
      await tester.tap(find.text(_en.mcpSettingsConnect));
      await page.until(() => find.text(_en.actionSave).evaluate().isNotEmpty);
      expect(find.text('read'), findsOneWidget);

      // A click, then a selection by keyboard: the name is as it was.
      await tester.tap(page.fields.at(0));
      await tester.pump();
      await page.settle();
      final controller = tester
          .widget<TextField>(page.fields.at(0))
          .controller!;
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );
      await tester.pump();
      await page.settle();
      expect(nameOf(tester, page.fields.at(0)), 'My server');
      expect(find.text('read'), findsOneWidget);
      expect(find.text(_en.actionSave), findsOneWidget);

      // Saved as listed.
      await tester.ensureVisible(find.text(_en.actionSave));
      await tester.pumpAndSettle();
      await tester.tap(find.text(_en.actionSave));
      for (var i = 0; i < 5; i++) {
        await page.settle();
      }
      final saved = (await tester.runAsync(page.repo.all))!;
      expect(saved.map((s) => s.title), ['My server']);
      await page.close();
    });

    testWidgets('an edit after Connect still clears the list', (tester) async {
      final page = await open(tester, Completer<void>()..complete());
      await tester.tap(find.text(_en.mcpSettingsConnect));
      await page.until(() => find.text(_en.actionSave).evaluate().isNotEmpty);
      await tester.enterText(page.fields.at(0), 'Work server');
      await tester.pump();
      await page.settle();
      expect(find.text('read'), findsNothing);
      expect(find.text(_en.actionSave), findsNothing);
      await page.close();
    });

    testWidgets('a click into Name while Connect runs keeps that Connect\'s '
        'list', (tester) async {
      final hold = Completer<void>();
      final page = await open(tester, hold);
      await tester.tap(find.text(_en.mcpSettingsConnect));
      await page.until(() => page.server.calls('tools/list').isNotEmpty);
      await tester.tap(page.fields.at(0));
      await tester.pump();
      hold.complete();
      await page.until(
        () => find.text(_en.mcpSettingsConnect).evaluate().isNotEmpty,
      );
      for (var i = 0; i < 3; i++) {
        await page.settle();
      }
      expect(nameOf(tester, page.fields.at(0)), 'My server');
      expect(find.text('read'), findsOneWidget);
      expect(find.text(_en.actionSave), findsOneWidget);
      await page.close();
    });
  });
}
