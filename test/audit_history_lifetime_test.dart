import 'dart:io';

import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/drawing.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Chat extends ChatController {
  final stoppedSessions = <String>[];
  @override
  void stopSession(String sessionId) => stoppedSessions.add(sessionId);
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'current';
}

class _Call extends CallController {
  @override
  CallState build() => const CallState();
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('audit-history-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.llfbandit.record/messages'),
          (_) async => null,
        );
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(_Chat.new),
        callProvider.overrideWith(_Call.new),
      ],
    );
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.llfbandit.record/messages'),
          null,
        );
    container.dispose();
    await db.close();
    root.deleteSync(recursive: true);
  });

  for (final kind in ['Chat', 'Draw', 'Call']) {
    for (final failing in [false, true]) {
      testWidgets(
        '$kind ${failing ? 'reports a failed deletion' : 'deletes from the database'} when History closes before Undo expires',
        (tester) async {
          tester.view.physicalSize = const Size(1000, 1400);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.runAsync(() async {
            switch (kind) {
              case 'Chat':
                await container
                    .read(sessionRepoProvider)
                    .upsertSession(
                      const SessionRow(
                        id: 'victim',
                        title: 'Victim',
                        createdAt: 1,
                        updatedAt: 1,
                      ),
                    );
                await container.read(sessionsControllerProvider.future);
              case 'Draw':
                await db
                    .into(db.attachments)
                    .insert(
                      AttachmentsCompanion.insert(
                        id: 'image',
                        path: '${root.path}/missing.png',
                        mime: 'image/png',
                        bytes: 1,
                        createdAt: 1,
                      ),
                    );
                await container
                    .read(drawingsRepoProvider)
                    .insert(
                      const Drawing(
                        id: 'drawing',
                        sessionId: 'victim',
                        prompt: 'Victim',
                        modelRef: 'p/m',
                        attachmentId: 'image',
                        createdAt: 1,
                      ),
                    );
                await container.read(drawHistoryProvider.future);
              case 'Call':
                await container
                    .read(callRepoProvider)
                    .saveSession(
                      sessionId: 'victim',
                      language: 'en',
                      turns: [
                        const CallTurn(
                          id: 'turn',
                          role: Role.user,
                          text: 'Victim',
                        ),
                      ],
                    );
            }
          });
          if (failing) {
            await tester.runAsync(
              () => db.customStatement(
                'CREATE TRIGGER fail_delete BEFORE DELETE ON ${switch (kind) {
                  'Chat' => 'sessions',
                  'Draw' => 'drawings',
                  _ => 'call_turns',
                }} BEGIN SELECT RAISE(ABORT, \'disk full\'); END',
              ),
            );
          }
          final home = kind == 'Call'
              ? const CallScreen()
              : Scaffold(
                  drawer: kind == 'Chat'
                      ? const HistoryDrawer()
                      : const DrawHistoryDrawer(),
                );
          await tester.pumpWidget(
            l10nProviderHost(container, home, theme: l10nTheme()),
          );
          await tester.pumpAndSettle();
          final scaffold = tester.state<ScaffoldState>(
            find.byType(Scaffold).first,
          );
          scaffold.openDrawer();
          await tester.pumpAndSettle();
          await tester.runAsync(() async {
            await pumpEventQueue();
          });
          await tester.pumpAndSettle();
          final delete = find.descendant(
            of: find.byType(Drawer),
            // A row's Delete names it (XC-50.13).
            matching: find.byWidgetPredicate(
              (w) => w is Tooltip && (w.message ?? '').startsWith('Delete '),
            ),
          );
          expect(delete, findsOneWidget);

          await tester.tap(delete);
          await tester.pumpAndSettle();
          if (kind == 'Chat') {
            expect(
              (container.read(chatControllerProvider.notifier) as _Chat)
                  .stoppedSessions,
              ['victim'],
            );
          }
          expect(find.text('Item deleted'), findsOneWidget);
          scaffold.closeDrawer();
          await tester.pumpAndSettle();
          expect(find.byType(Drawer), findsNothing);
          await tester.pump(const Duration(seconds: 9));
          await tester.pump(const Duration(seconds: 1));
          await tester.pumpAndSettle();
          expect(find.text('Undo'), findsNothing);
          if (failing) {
            final deadline = DateTime.now().add(const Duration(seconds: 8));
            while (!container
                    .read(notificationServiceProvider)
                    .any((n) => n.level == NotificationLevel.error) &&
                DateTime.now().isBefore(deadline)) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 10)),
              );
              await tester.pump();
            }
            await tester.pumpAndSettle();
            expect(
              find.text('Could not delete the history item.'),
              findsOneWidget,
            );
          }
          for (var i = 0; i < 100; i++) {
            await tester.runAsync(() => pumpEventQueue(times: 20));
            await tester.pump();
            if (failing ||
                kind != 'Draw' ||
                !(container.read(drawHistoryProvider).value ?? []).any(
                  (entry) => entry.sessionId == 'victim',
                )) {
              break;
            }
          }

          expect(tester.takeException(), isNull);
          final remaining = await tester.runAsync(
            () async => switch (kind) {
              'Chat' =>
                (await container.read(sessionRepoProvider).allSessions())
                    .length,
              'Draw' =>
                (await container.read(drawingsRepoProvider).all()).length,
              _ =>
                (await container.read(callRepoProvider).listSessions()).length,
            },
          );
          expect(remaining, failing ? 1 : 0);
        },
      );
    }
  }
}
