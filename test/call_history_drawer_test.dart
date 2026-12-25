import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/domain/speech/speech.dart' show SttFinal;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/history_drawer_page.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show CallHarness, TestSpeech;
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Call's history drawer offers a way to start a new one.
///
/// Chat and Draw both do. Call did not, so a learner who reopened an old
/// conversation had no way out of it from the panel they were already in.
class _FakeCall extends CallController {
  @override
  CallState build() => const CallState();

  // This fixture is deliberately idle; history tests do not request speech.
  @override
  Future<void> start({String language = 'en'}) async {}

  @override
  String? get currentSessionId => 'current';
}

Future<void> _settleDrawer(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 400));
  final spinner = find.descendant(
    of: find.byType(Drawer),
    matching: find.byType(CircularProgressIndicator),
  );
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (spinner.evaluate().isNotEmpty && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(
    spinner,
    findsNothing,
    reason: 'the history query must finish before asserting an idle drawer',
  );
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  late AppDatabase db;
  late TestSpeech speech;

  testWidgets('History search keeps existing rows during a held query', (
    tester,
  ) async {
    late _HeldSearch repo;
    final h = CallHarness(callRepoFactory: (db) => repo = _HeldSearch(db));
    await tester.runAsync(() async {
      await h.save('original');
      await repo.setTitle('original', 'Original call');
      await h.ctl.loadSession('original');
    });
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump();
    tester
        .state<ScaffoldState>(
          find
              .descendant(
                of: find.byType(CallScreen),
                matching: find.byType(Scaffold),
              )
              .first,
        )
        .openDrawer();
    await _settleDrawer(tester);
    expect(find.text('Original call'), findsOneWidget);
    repo.gate = Completer<void>();
    await tester.enterText(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(TextField),
      ),
      'Original',
    );
    await tester.pump();
    expect(find.text('Original call'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.byType(CircularProgressIndicator),
      ),
      findsNothing,
    );
    repo.gate!.complete();
    await tester.runAsync(pumpEventQueue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(h.dispose);
  });

  testWidgets('current History row leaves the live call running', (
    tester,
  ) async {
    final h = CallHarness();
    await tester.runAsync(() async {
      await h.ctl.start();
      await pumpEventQueue();
      h.speech.events.add(const SttFinal('My sentence'));
      await pumpEventQueue();
      await h.container
          .read(callRepoProvider)
          .setTitle(h.ctl.currentSessionId!, 'Live call');
    });
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump();
    final scaffold = tester.state<ScaffoldState>(
      find
          .descendant(
            of: find.byType(CallScreen),
            matching: find.byType(Scaffold),
          )
          .first,
    );
    scaffold.openDrawer();
    await _settleDrawer(tester);
    final id = h.ctl.currentSessionId;
    await tester.tap(find.text('Live call'));
    await tester.pump(const Duration(milliseconds: 400));
    expect(scaffold.isDrawerOpen, isFalse);
    expect(h.ctl.currentSessionId, id);
    expect(h.state.active, isTrue);
    expect(h.state.turns.any((turn) => turn.text == 'My sentence'), isTrue);
    await tester.runAsync(() => h.ctl.stop());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(h.dispose);
  });

  group('idle fixture', () {
    setUp(() {
      db = AppDatabase(NativeDatabase.memory());
      speech = TestSpeech(db);
    });
    tearDown(() async {
      await speech.events.close();
      await db.close();
    });
    testWidgets(
      'Call history shares surface radius compact actions and selected row semantics',
      (tester) async {
        await tester.runAsync(() async {
          await CallRepo(db).saveSession(
            sessionId: 'current',
            language: 'en',
            turns: [const CallTurn(id: 'u', role: Role.user, text: 'Hello')],
          );
          await CallRepo(db).setTitle('current', 'Current call');
        });
        tester.view.physicalSize = const Size(900, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              callProvider.overrideWith(_FakeCall.new),
              speechServiceProvider.overrideWithValue(speech),
            ],
            child: MaterialApp(
              theme: AppTheme.light(),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const CallScreen(),
            ),
          ),
        );
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsNothing);
        tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
        await _settleDrawer(tester);
        for (
          var i = 0;
          i < 50 && find.text('Current call').evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        final drawer = tester.widget<Drawer>(find.byType(Drawer));
        final context = tester.element(find.byType(Drawer));
        expect(drawer.backgroundColor, context.appSurface);
        expect(
          (drawer.shape! as RoundedRectangleBorder).borderRadius,
          const BorderRadius.horizontal(right: Radius.circular(AppRadius.lg)),
        );
        final row = find.byKey(const ValueKey('call-history-row:current'));
        expect(row, findsOneWidget);
        expect(tester.widget<Semantics>(row).properties.selected, isTrue);
        final ink = tester.widget<InkWell>(
          find.descendant(of: row, matching: find.byType(InkWell)).first,
        );
        expect(ink.borderRadius, BorderRadius.circular(AppRadius.sm));
        final actions = tester.widgetList<IconButton>(
          find.descendant(of: row, matching: find.byType(IconButton)),
        );
        expect(actions.length, 3);
        for (final action in actions) {
          expect((action.icon as Icon).size, 18);
          // Delete is red, as every Delete, on this open row the darker red
          // that reads 4.5:1 on its highlight (owner, 2026-11-19, MENU-2 A
          // note and its answers); open and Rename keep the grey.
          expect(
            action.color,
            (action.icon as Icon).icon == AppIcons.delete
                ? historyDeleteRed(context, onWash: true)
                : context.appSecondaryText,
          );
          expect(action.visualDensity, VisualDensity.standard);
          final target = find.byWidget(action);
          expect(tester.getSize(target).height, greaterThanOrEqualTo(48));
          expect(
            tester
                .getSize(
                  find
                      .descendant(of: target, matching: find.byType(Material))
                      .first,
                )
                .height,
            lessThan(48),
          );
        }
        expect(
          find.descendant(of: row, matching: find.byIcon(AppIcons.delete)),
          findsOneWidget,
        );
      },
    );

    testWidgets('the drawer has a new-call action', (tester) async {
      tester.view.physicalSize = const Size(900, 1600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            callProvider.overrideWith(_FakeCall.new),
            speechServiceProvider.overrideWithValue(speech),
          ],
          child: const MaterialApp(
            locale: Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: CallScreen(),
          ),
        ),
      );
      await tester.pump();

      // Open the history drawer.
      final scaffold = tester.state<ScaffoldState>(find.byType(Scaffold).first);
      scaffold.openDrawer();
      await _settleDrawer(tester);

      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      // Scoped to the DRAWER: the top bar has its own new-call action, and the
      // point here is that the history panel offers one too.
      expect(
        find.descendant(
          of: find.byType(Drawer),
          matching: findTooltip(l10n.callNewSession),
        ),
        findsOneWidget,
        reason: 'the drawer should offer a new call, as Chat and Draw do',
      );
    });
  });
}

class _HeldSearch extends CallRepo {
  _HeldSearch(super.db);
  Completer<void>? gate;
  @override
  Future<List<CallSessionInfo>> searchSessions(String query) async {
    await gate?.future;
    return super.searchSessions(query);
  }
}
