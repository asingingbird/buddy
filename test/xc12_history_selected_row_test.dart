import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show TestSpeech;
import 'support/l10n_host.dart';

/// XC-12: Chat, Call and Draw mark the open history item the same way.
class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'open';
}

class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => const [
    SessionRow(id: 'open', title: 'Open item', createdAt: 2, updatedAt: 2),
    SessionRow(id: 'other', title: 'Other item', createdAt: 1, updatedAt: 1),
  ];
}

class _Call extends CallController {
  @override
  CallState build() => const CallState();
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  String? get currentSessionId => 'open';
}

class _Draw extends DrawController {
  @override
  DrawState build() => const DrawState();
}

class _DrawHistory extends DrawHistoryController {
  _DrawHistory(this.open);
  final String open;
  @override
  Future<List<DrawSessionEntry>> build() async => [
    DrawSessionEntry(
      sessionId: open,
      title: 'Open item',
      imageCount: 1,
      updatedAt: 2,
      thumbnailId: '',
    ),
    const DrawSessionEntry(
      sessionId: 'other',
      title: 'Other item',
      imageCount: 1,
      updatedAt: 1,
      thumbnailId: '',
    ),
  ];
}

/// How a drawer marks its open row.
typedef _Marking = ({
  Color? wash,
  BorderRadiusGeometry? radius,
  double washWidth,
  double rowWidth,
  double gap,
  int hairlines,
});

_Marking _marking(WidgetTester tester) {
  Finder row(String title) =>
      find.ancestor(of: find.text(title), matching: find.byType(InkWell)).first;
  final open = row('Open item');
  final wash = find
      .descendant(of: open, matching: find.byType(DecoratedBox))
      .first;
  final decoration =
      tester.widget<DecoratedBox>(wash).decoration as BoxDecoration;
  final rows = [tester.getRect(open), tester.getRect(row('Other item'))]
    ..sort((a, b) => a.top.compareTo(b.top));
  return (
    wash: decoration.color,
    radius: decoration.borderRadius,
    washWidth: tester.getSize(wash).width,
    rowWidth: rows.first.width,
    gap: rows.last.top - rows.first.bottom,
    hairlines: find
        .descendant(of: find.byType(Drawer), matching: find.byType(Divider))
        .evaluate()
        .length,
  );
}

void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Future<_Marking> chat(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(_Chat.new),
        sessionsControllerProvider.overrideWith(_Sessions.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(body: HistoryDrawer()),
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
    return _marking(tester);
  }

  Future<_Marking> call(WidgetTester tester) async {
    final speech = TestSpeech(db);
    addTearDown(speech.events.close);
    await tester.runAsync(() async {
      final repo = CallRepo(db);
      for (final id in ['other', 'open']) {
        await repo.saveSession(
          sessionId: id,
          language: 'en',
          turns: [CallTurn(id: '$id-u', role: Role.user, text: 'Hello')],
        );
        // Saved second, the open call is listed first, as in the others.
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await repo.setTitle('open', 'Open item');
      await repo.setTitle('other', 'Other item');
    });
    // Its own scope, last: leaving Call pauses the controller as it unmounts.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          callProvider.overrideWith(_Call.new),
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
    tester.state<ScaffoldState>(find.byType(Scaffold).first).openDrawer();
    for (
      var i = 0;
      i < 100 && find.text('Other item').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    return _marking(tester);
  }

  Future<_Marking> draw(WidgetTester tester) async {
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(_Draw.new),
      ],
    );
    final open = container
        .read(drawControllerProvider.notifier)
        .currentSessionId;
    final history = ProviderContainer(
      parent: container,
      overrides: [drawHistoryProvider.overrideWith(() => _DrawHistory(open))],
    );
    addTearDown(() {
      history.dispose();
      container.dispose();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        history,
        const Scaffold(body: DrawHistoryDrawer()),
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
    return _marking(tester);
  }

  testWidgets(
    'XC-12 Draw marks the open drawing as Chat and Call mark their open item',
    (tester) async {
      phone(tester);
      final markings = {
        'Chat': await chat(tester),
        'Draw': await draw(tester),
        'Call': await call(tester),
      };
      final accent = AppTheme.light().colorScheme.primary.withValues(
        alpha: 0.12,
      );
      for (final MapEntry(key: panel, value: m) in markings.entries) {
        expect(m.wash, accent, reason: '$panel wash');
        expect(m.radius, BorderRadius.circular(AppRadius.sm), reason: panel);
        expect(m.washWidth, m.rowWidth, reason: '$panel wash spans the row');
        expect(m.gap, AppSpacing.xs, reason: '$panel gap between rows');
        expect(m.hairlines, 0, reason: '$panel hairlines');
      }
    },
  );
}
