import 'package:buddy/app/app.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/returning_user_db.dart';

void main() {
  testWidgets('BuddyApp boots into the chat screen', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const BuddyApp(),
      ),
    );
    await tester.pumpAndSettle();

    // The app boots into the chat screen. (It no longer shows the "add a
    // provider" empty state by default — the built-in On-Device provider seeds
    // free local models out of the box, so there's always a model available.)
    expect(find.byType(BuddyApp), findsOneWidget);
    // The composer is present — we reached the chat UI, not an error screen
    // or another tool.
    expect(find.byType(ChatScreen), findsOneWidget);
    expect(find.byType(ChatInputBar).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
