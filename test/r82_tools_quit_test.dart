import 'dart:async';
import 'dart:convert';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';

class _ExitTestBinding extends AutomatedTestWidgetsFlutterBinding {
  final exitRequests = <(AppExitType, int)>[];

  /// What held Back up when Buddy was asked to exit.
  final heldAtExit = <List<Activity>>[];

  @override
  Future<AppExitResponse> exitApplication(
    AppExitType type, [
    int exitCode = 0,
  ]) async {
    exitRequests.add((type, exitCode));
    heldAtExit.add(ActivityRegistry.instance.blockingBackup);
    return AppExitResponse.exit;
  }
}

/// REG-303 line 24: a Scribe save waiting for typing to pause holds Back up,
/// but quitting doesn't ask about it: the quit writes it first.
void main() {
  final binding = _ExitTestBinding();
  setUp(() {
    binding.exitRequests.clear();
    binding.heldAtExit.clear();
  });
  tearDown(() {
    ActivityRegistry.instance.reset();
    AppExitGuard.reset();
  });

  Future<BackupUiFixture> launch(WidgetTester tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => const Scaffold(body: Text('Home')),
        ),
      ],
    );
    addTearDown(router.dispose);
    final fixture = BackupUiFixture();
    await fixture.init(
      tester,
      overrides: [routerProvider.overrideWithValue(router)],
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: fixture.container,
          child: const BuddyApp(),
        ),
      );
      await tester.pump();
      await fixture.db.customSelect('SELECT 1').get();
    });
    await backupWait(tester, () => ActivityRegistry.instance.idle);
    await tester.pumpAndSettle();
    return fixture;
  }

  /// Two keys within half a second: the first is saved at once, the second
  /// waits for typing to pause.
  Future<void> type(WidgetTester tester, BackupUiFixture fixture) async {
    final scribe = fixture.container.read(scribeControllerProvider.notifier);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    final id = fixture.container.read(scribeControllerProvider).entries[0].id;
    scribe.setInput(id, 'Meeting notes');
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    scribe.setInput(id, 'Meeting notes for Monday');
  }

  Future<String?> savedNote(BackupUiFixture fixture, WidgetTester tester) =>
      tester.runAsync<String?>(() async {
        final raw = await fixture.container
            .read(settingsRepoProvider)
            .getString('scribe.history');
        return (jsonDecode(raw!) as List).first['input'] as String?;
      });

  backupTestWidgets('quitting just after typing in Scribe asks nothing and '
      'saves the note first', (tester) async {
    final fixture = await launch(tester);
    await type(tester, fixture);
    expect(
      ActivityRegistry.instance.beginExclusive(Activity.backup),
      isNull,
      reason: 'the waiting save still holds Back up',
    );

    final response = await tester.runAsync(
      () => tester.binding.handleRequestAppExit(),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(response, AppExitResponse.exit);
    expect(await savedNote(fixture, tester), 'Meeting notes for Monday');
    expect(ActivityRegistry.instance.blockingBackup, isEmpty);
    await tester.pump(const Duration(milliseconds: 600));
  });

  backupTestWidgets('a quit the question confirms for other work saves the '
      'note before Buddy exits', (tester) async {
    final fixture = await launch(tester);
    final chat = ActivityRegistry.instance.begin(Activity.chat);
    addTearDown(chat.release);
    await type(tester, fixture);

    expect(
      await tester.runAsync(() => tester.binding.handleRequestAppExit()),
      AppExitResponse.cancel,
    );
    // Less than the half second the note waits, so it still waits at Quit.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text(
        'Running now: Chat. Quitting stops this work before it finishes.',
      ),
      findsOneWidget,
    );
    expect(ActivityRegistry.instance.blockingBackup, [
      Activity.chat,
      Activity.scribe,
    ]);
    await tester.tap(find.widgetWithText(FilledButton, 'Quit'));
    await backupWait(tester, () => binding.exitRequests.isNotEmpty);
    await tester.pumpAndSettle();
    expect(binding.exitRequests, [(AppExitType.required, 0)]);
    expect(binding.heldAtExit, [
      [Activity.chat],
    ], reason: 'the note was written before Buddy exited');
    expect(await savedNote(fixture, tester), 'Meeting notes for Monday');
    await tester.pump(const Duration(milliseconds: 600));
  });

  backupTestWidgets('a second close while the quit writes the note asks '
      'nothing', (tester) async {
    final fixture = await launch(tester);
    await type(tester, fixture);
    // The second close arrives while the first one's write of the note runs.
    final responses = await tester.runAsync(() async {
      final first = tester.binding.handleRequestAppExit();
      final second = tester.binding.handleRequestAppExit();
      return [await first, await second];
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(responses, [AppExitResponse.exit, AppExitResponse.cancel]);
    expect(await savedNote(fixture, tester), 'Meeting notes for Monday');
  });

  backupTestWidgets('on macOS a window close while the quit writes the note '
      'asks nothing', (tester) async {
    final fixture = await launch(tester);
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    await type(tester, fixture);
    Future<Object?> native(String method) async {
      const codec = StandardMethodCodec();
      final reply = Completer<ByteData?>();
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'app/lifecycle',
        codec.encodeMethodCall(MethodCall(method)),
        reply.complete,
      );
      final data = await reply.future;
      return data == null ? null : codec.decodeEnvelope(data);
    }

    final closing = await tester.runAsync(() async {
      final shutdown = native('performShutdown');
      final close = await native('canShutdown');
      await shutdown;
      return close;
    });
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(closing, isFalse);
    expect(await savedNote(fixture, tester), 'Meeting notes for Monday');
  });
}
