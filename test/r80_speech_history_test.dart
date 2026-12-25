import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show CallHarness;
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

class _QuietCall extends CallController {
  @override
  Future<void> start({String language = 'en'}) async {}
}

class _Calls extends CallRepo {
  _Calls(super.db);
  Completer<void>? gate;
  @override
  Future<List<CallSessionInfo>> searchSessions(String query) async {
    await gate?.future;
    return super.searchSessions(query);
  }
}

class _Sessions extends SessionRepo {
  _Sessions(super.db);
  Completer<void>? gate;
  @override
  Future<List<SessionRow>> allSessions({
    SessionKind? kind = SessionKind.chat,
  }) async {
    await gate?.future;
    return super.allSessions(kind: kind);
  }
}

ScrollPosition _scroll(WidgetTester tester) => find
    .descendant(of: find.byType(Drawer), matching: find.byType(Scrollable))
    .evaluate()
    .map((e) => (e as StatefulElement).state as ScrollableState)
    .firstWhere((s) => s.position.maxScrollExtent > 0)
    .position;
Future<void> _drain(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
}

void _window(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  final en = lookupAppLocalizations(const Locale('en'));
  testWidgets(
    'XC-64: Call Undo and commit preserve rows and scroll during held reload',
    (tester) async {
      _window(tester);
      late _Calls repo;
      final h = CallHarness(
        callRepoFactory: (db) => repo = _Calls(db),
        overrides: [callProvider.overrideWith(_QuietCall.new)],
      );
      var disposed = false;
      addTearDown(() async {
        if (disposed) return;
        await tester.pumpWidget(const SizedBox.shrink());
        if (repo.gate != null && !repo.gate!.isCompleted) repo.gate!.complete();
        h.container.dispose();
        await h.speech.events.close();
        await h.db.close();
      });
      await tester.runAsync(() async {
        for (var i = 0; i < 30; i++) {
          await repo.saveSession(
            sessionId: 'c$i',
            language: 'en',
            turns: [CallTurn(id: 't$i', role: Role.user, text: 'hi')],
          );
          await repo.setTitle('c$i', 'Call $i');
        }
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
      await tester.pump(const Duration(milliseconds: 400));
      await _drain(tester);
      await tester.pump(const Duration(milliseconds: 400));
      _scroll(tester).jumpTo(700);
      await tester.pump();
      final deletes = find
          .descendant(
            of: find.byType(Drawer),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is IconButton &&
                  (widget.tooltip?.startsWith('Delete Call ') ?? false),
            ),
          )
          .hitTestable();
      expect(deletes, findsWidgets);
      await tester.tap(deletes.first);
      await _drain(tester);
      repo.gate = Completer<void>();
      await tester.tap(find.text(en.actionUndo));
      await tester.pump();
      await tester.pump();
      final spinner = find
          .descendant(
            of: find.byType(Drawer),
            matching: find.byType(CircularProgressIndicator),
          )
          .evaluate()
          .isNotEmpty;
      final during = spinner ? null : _scroll(tester).pixels;
      repo.gate!.complete();
      repo.gate = null;
      await _drain(tester);
      final settled = _scroll(tester).pixels;
      _scroll(tester).jumpTo(700);
      await tester.pump();
      final committedTitle = tester
          .widget<IconButton>(deletes.first)
          .tooltip!
          .substring('Delete '.length);
      await tester.tap(deletes.first);
      await _drain(tester);
      repo.gate = Completer<void>();
      await tester.pump(const Duration(seconds: 9));
      await _drain(tester);
      final commitSpinner = find
          .descendant(
            of: find.byType(Drawer),
            matching: find.byType(CircularProgressIndicator),
          )
          .evaluate()
          .isNotEmpty;
      final commitDuring = commitSpinner ? null : _scroll(tester).pixels;
      final committedRowVisible = find
          .text(committedTitle)
          .evaluate()
          .isNotEmpty;
      repo.gate!.complete();
      repo.gate = null;
      await _drain(tester);
      final commitSettled = _scroll(tester).pixels;
      await tester.pumpWidget(const SizedBox.shrink());
      h.container.dispose();
      await tester.runAsync(() async {
        await h.speech.events.close();
        await h.db.close();
      });
      disposed = true;
      expect(spinner, isFalse);
      expect(during, 700);
      expect(settled, 700);
      expect(commitSpinner, isFalse);
      expect(commitDuring, 700);
      expect(commitSettled, 700);
      expect(committedRowVisible, isFalse);
    },
  );

  testWidgets(
    'XC-64: Workshop Delete, Undo and commit preserve scrolled list during reload',
    (tester) async {
      _window(tester);
      final db = AppDatabase(NativeDatabase.memory());
      final repo = _Sessions(db);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          sessionRepoProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(() async {
        if (repo.gate != null && !repo.gate!.isCompleted) repo.gate!.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        c.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        await c.read(providersControllerProvider.future);
        for (var i = 0; i < 30; i++) {
          await repo.upsertSession(
            SessionRow(
              id: 'w$i',
              kind: SessionKind.workshop,
              title: 'Session $i',
              createdAt: 1,
              updatedAt: 100 - i,
            ),
          );
        }
      });
      final scaffold = GlobalKey<ScaffoldState>();
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          Scaffold(
            key: scaffold,
            drawer: WorkshopSessionsDrawer(
              currentId: null,
              onOpen: (_) {},
              onNew: () {},
            ),
            body: const Text('Base'),
          ),
        ),
      );
      scaffold.currentState!.openDrawer();
      await tester.pump(const Duration(milliseconds: 400));
      await _drain(tester);
      await tester.pump(const Duration(milliseconds: 400));
      _scroll(tester).jumpTo(700);
      await tester.pump();
      final visible = [for (var i = 0; i < 30; i++) 'Session $i']
          .where(
            (title) => findTooltip(
              en.moreActionsNamed(title),
            ).hitTestable().evaluate().isNotEmpty,
          )
          .toList();
      final victim = visible[visible.length ~/ 2];
      await tester.tap(findTooltip(en.moreActionsNamed(victim)));
      await tester.pumpAndSettle();
      repo.gate = Completer<void>();
      await tester.tap(find.text(en.actionDelete));
      await tester.pump();
      await _drain(tester);
      expect(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text(en.commonLoading),
        ),
        findsNothing,
      );
      expect(find.text(victim), findsNothing);
      expect(_scroll(tester).pixels, 700);
      repo.gate!.complete();
      repo.gate = null;
      await _drain(tester);
      repo.gate = Completer<void>();
      await tester.tap(find.text(en.actionUndo));
      await tester.pump();
      await _drain(tester);
      expect(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text(en.commonLoading),
        ),
        findsNothing,
      );
      expect(_scroll(tester).pixels, 700);
      repo.gate!.complete();
      repo.gate = null;
      await _drain(tester);
      expect(_scroll(tester).pixels, 700);
      await tester.tap(findTooltip(en.moreActionsNamed(victim)));
      await tester.pumpAndSettle();
      repo.gate = Completer<void>();
      await tester.tap(find.text(en.actionDelete));
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      await _drain(tester);
      expect(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.text(en.commonLoading),
        ),
        findsNothing,
      );
      expect(find.text(victim), findsNothing);
      expect(_scroll(tester).pixels, 700);
      repo.gate!.complete();
      repo.gate = null;
      await _drain(tester);
      expect(_scroll(tester).pixels, 700);
    },
  );
}
