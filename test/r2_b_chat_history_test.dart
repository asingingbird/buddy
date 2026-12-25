import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Chat extends ChatController {
  int opens = 0;
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'current';
  @override
  Future<void> openSession(String sessionId) async {
    opens++;
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Chat chat;
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    chat = _Chat();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        chatControllerProvider.overrideWith(() => chat),
      ],
    );
    final repo = container.read(sessionRepoProvider);
    for (final id in ['current', 'other']) {
      await repo.upsertSession(
        SessionRow(id: id, title: id, createdAt: 1, updatedAt: 1),
      );
    }
    await container.read(sessionsControllerProvider.future);
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> host(WidgetTester tester) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          drawer: const HistoryDrawer(),
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => Scaffold.of(context).openDrawer(),
              child: const Text('open'),
            ),
          ),
        ),
        theme: l10nTheme(),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('tapping the open conversation only closes History', (
    tester,
  ) async {
    await host(tester);
    await tester.tap(find.text('current'));
    await tester.pumpAndSettle();
    expect(chat.opens, 0);
    expect(find.byType(HistoryDrawer), findsNothing);
  });

  testWidgets('reopened History keeps its query visible', (tester) async {
    await container.read(sessionsControllerProvider.notifier).search('other');
    await host(tester);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, 'other');
    expect(find.text('current'), findsNothing);
  });
}
