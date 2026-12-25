import 'package:buddy/app/app_exit_guard.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/notification/report.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> host(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1;
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    tester.view.padding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          appBar: AppBar(title: const Text('Buddy')),
          body: const Text('Home'),
        ),
        locale: locale,
        theme: l10nTheme(),
      ),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => pumpEventQueue(times: 20));
    await tester.pumpAndSettle();
  }

  // The toast's card (its rounded Material) around [text], where it is drawn.
  Rect toastRect(WidgetTester tester, String text) => tester.getRect(
    find.ancestor(of: find.text(text), matching: find.byType(Material)).first,
  );

  // Only a removal's Undo puts a button on a passing pop-up: flash and
  // Report.info take none (owner, 2026-11-29, XC723-320 C).
  testWidgets('wipe hides active toast actions and defers new ones', (
    tester,
  ) async {
    await host(tester);
    final notices = container.read(notificationServiceProvider.notifier);
    var existing = 0;
    var queued = 0;
    notices.flashUndo('Existing operation', onUndo: () => existing++);
    await settle(tester);
    expect(find.text('Existing operation'), findsOneWidget);
    expect(find.text('Undo'), findsOneWidget);
    AppExitGuard.blockingDataOperation.value = true;
    addTearDown(() => AppExitGuard.blockingDataOperation.value = false);
    await settle(tester);
    expect(find.text('Undo'), findsNothing);
    notices.flashUndo('Queued operation', onUndo: () => queued++);
    await settle(tester);
    expect(find.text('Queued operation'), findsNothing);
    expect(find.text('Undo'), findsNothing);
    expect(existing + queued, 0);
    AppExitGuard.blockingDataOperation.value = false;
    await settle(tester);
    expect(find.text('Queued operation'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(queued, 1);
    expect(existing, 0);
  });

  test('flash and Report.info take no button: only flashUndo puts one on a '
      'passing pop-up', () {
    final notices = container.read(notificationServiceProvider.notifier);
    final undo = ToastAction(label: 'Undo', onPressed: () {});
    expect(
      () => Function.apply(notices.flash, ['Copied'], {#action: undo}),
      throwsNoSuchMethodError,
    );
    expect(
      () => Function.apply(Report.info, ['test', 'Copied'], {#action: undo}),
      throwsNoSuchMethodError,
    );
    expect(notices.pendingToast, isNull, reason: 'nothing raised');
  });

  testWidgets('a passing pop-up from Report.info has only ✕', (tester) async {
    await host(tester);
    final toast = Report.info(
      'test',
      'Copied',
      context: tester.element(find.text('Home')),
    );
    await settle(tester);
    expect(toast!.action, isNull);
    final card = find
        .ancestor(of: find.text('Copied'), matching: find.byType(Material))
        .first;
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      find.descendant(of: card, matching: findTooltip(l10n.actionDismiss)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: card,
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      ),
      findsOneWidget,
      reason: '✕ alone',
    );
    await tester.pump(const Duration(seconds: 8));
    await tester.pumpAndSettle();
  });

  for (final withAction in [false, true]) {
    testWidgets(
      'REG120 toast expires after eight seconds (action: $withAction)',
      (tester) async {
        await host(tester);
        final toast = withAction
            ? container
                  .read(notificationServiceProvider.notifier)
                  .flashUndo('Duration policy', onUndo: () {})
            : Report.info(
                'test',
                'Duration policy',
                context: tester.element(find.text('Home')),
              );
        await settle(tester);
        await tester.pump(const Duration(seconds: 7));
        expect(find.text('Duration policy'), findsOneWidget);
        if (withAction) expect(find.text('Undo'), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        expect(find.text('Duration policy'), findsNothing);
        expect(await toast?.closed, ToastDismissReason.dismissed);
      },
    );
  }

  testWidgets('toast ignores a covered route with a taller appbar', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          appBar: AppBar(
            title: const Text('Tall page'),
            bottom: const PreferredSize(
              preferredSize: Size.fromHeight(80),
              child: SizedBox(height: 80),
            ),
          ),
          body: const Text('Old body'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.text('Old body'))).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: const Text('Short page')),
          body: const Text('New body'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.text('New body'));
    Report.info('test', 'Saved', context: context);
    await settle(tester);
    final visibleBar = tester.getRect(find.byType(AppBar).hitTestable());
    expect(toastRect(tester, 'Saved').top, visibleBar.bottom + AppSpacing.sm);
    Report.hide(context: context);
    await settle(tester);
  });

  testWidgets('toast follows a deliberately dark canvas in a light app', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          backgroundColor: AppTheme.dark().colorScheme.surface,
          appBar: AppBar(title: const Text('Call')),
          body: const Text('Dark canvas'),
        ),
        theme: AppTheme.light(),
      ),
    );
    Report.info(
      'test',
      'Warning',
      warning: true,
      context: tester.element(find.text('Dark canvas')),
    );
    await settle(tester);
    final card = tester.widget<Material>(
      find
          .ancestor(of: find.text('Warning'), matching: find.byType(Material))
          .first,
    );
    expect(card.color, AppTheme.dark().colorScheme.surfaceContainerHigh);
  });

  testWidgets(
    'info appears below the app bar in the top half, without saving',
    (tester) async {
      await host(tester);
      final context = tester.element(find.text('Home'));
      Report.info('test', 'Saved', context: context);
      await settle(tester);
      final rect = tester.getRect(find.text('Saved'));
      expect(
        rect.top,
        greaterThanOrEqualTo(24 + kToolbarHeight + AppSpacing.sm),
      );
      expect(rect.bottom, lessThan(350));
      // Placed from the top, under the bar, and as tall as its message.
      final box = toastRect(tester, 'Saved');
      expect(box.top, 24 + kToolbarHeight + AppSpacing.sm);
      expect(box.bottom, lessThan(350));
      expect(container.read(notificationServiceProvider), isEmpty);
      expect(find.text('View'), findsNothing);
      expect(
        tester
            .widgetList<Semantics>(find.byType(Semantics))
            .any((s) => s.properties.liveRegion == true),
        isTrue,
      );
      await tester.pump(const Duration(seconds: 4));
      expect(find.text('Saved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsNothing);
      await tester.runAsync(() async {
        expect(
          await container
              .read(settingsRepoProvider)
              .getString('notifications.unread'),
          isNull,
        );
      });
    },
  );

  for (final bottomHeight in [32.0, 48.0, 72.0]) {
    testWidgets('toast clears appbar bottom row of $bottomHeight pixels', (
      tester,
    ) async {
      var tapped = false;
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            appBar: AppBar(
              title: const Text('Buddy'),
              bottom: PreferredSize(
                preferredSize: Size.fromHeight(bottomHeight),
                child: SizedBox(
                  height: bottomHeight,
                  child: TextButton(
                    onPressed: () => tapped = true,
                    child: const Text('Model or tabs'),
                  ),
                ),
              ),
            ),
            body: const Text('Home'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      Report.info('test', 'Saved', context: tester.element(find.text('Home')));
      await settle(tester);
      expect(
        toastRect(tester, 'Saved').top,
        greaterThanOrEqualTo(
          tester.getRect(find.byType(AppBar)).bottom + AppSpacing.sm,
        ),
      );
      await tester.tap(find.text('Model or tabs'));
      expect(tapped, isTrue);
      Report.hide(context: tester.element(find.text('Home')));
      await settle(tester);
    });
  }

  testWidgets(
    'error is saved and its toast has no View; persistent warning also toasts',
    (tester) async {
      await host(tester);
      Report.errorContext(
        tester.element(find.text('Home')),
        'test',
        'Could not save.',
      );
      await settle(tester);
      expect(find.text('Could not save.'), findsOneWidget);
      expect(find.text('View'), findsNothing);
      expect(find.byIcon(AppIcons.viewOriginal), findsNothing);
      expect(
        container.read(notificationServiceProvider).single.level,
        NotificationLevel.error,
      );
      await tester.runAsync(() async {
        expect(
          await container
              .read(settingsRepoProvider)
              .getString('notifications.unread'),
          contains('Could not save.'),
        );
      });
      final warning = Provider<VoidCallback>(
        (ref) =>
            () => Report.warn(ref, 'test', 'Check your key.'),
      );
      container.read(warning)();
      await settle(tester);
      expect(find.text('Check your key.'), findsOneWidget);
      expect(container.read(notificationServiceProvider), hasLength(2));
    },
  );

  testWidgets('toast action runs once and dismisses', (tester) async {
    await host(tester);
    var calls = 0;
    final closed = container
        .read(notificationServiceProvider.notifier)
        .flashUndo('Deleted', onUndo: () => calls++);
    await settle(tester);
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Undo'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(await closed.closed, ToastDismissReason.action);
    expect(find.text('Deleted'), findsNothing);
    expect(container.read(notificationServiceProvider), isEmpty);
  });

  testWidgets(
    'toast never moves when keyboard insets change; hide removes it',
    (tester) async {
      await host(tester);
      Report.info('test', 'Saved', context: tester.element(find.text('Home')));
      await settle(tester);
      final before = tester.getRect(find.text('Saved'));
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text('Saved')), before);
      Report.hide(context: tester.element(find.text('Home')));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsNothing);
    },
  );

  testWidgets('Chinese notice and its Undo fit at 360 pixels without View', (
    tester,
  ) async {
    await host(tester, locale: const Locale('zh'));
    tester.view.physicalSize = const Size(360, 700);
    await tester.pump();
    final context = tester.element(find.text('Home'));
    final l10n = AppLocalizations.of(context);
    // Undo's label comes from the app's language: Chinese here too.
    container.read(systemLocalesProvider.notifier).update(const [Locale('zh')]);
    container
        .read(notificationServiceProvider.notifier)
        .flashUndo(l10n.chatAttachmentLimit, onUndo: () {});
    await settle(tester);
    expect(find.text(l10n.chatAttachmentLimit), findsOneWidget);
    expect(find.text(l10n.actionUndo), findsOneWidget);
    expect(
      tester.getRect(find.text(l10n.chatAttachmentLimit)).right,
      lessThan(360),
    );
    expect(tester.getRect(find.text(l10n.actionUndo)).right, lessThan(360));
    expect(findTooltip(l10n.actionView), findsNothing);
    expect(container.read(notificationServiceProvider), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'real History screen Undo restores the stored chat and active session',
    (tester) async {
      await tester.runAsync(() async {
        await container
            .read(sessionRepoProvider)
            .upsertSession(
              const SessionRow(
                id: 'saved-chat',
                title: 'Saved conversation',
                createdAt: 1,
                updatedAt: 1,
              ),
            );
        await container
            .read(chatControllerProvider.notifier)
            .openSession('saved-chat');
        await container.read(sessionsControllerProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            appBar: AppBar(title: const Text('Chat')),
            body: const HistoryDrawer(),
          ),
          theme: l10nTheme(),
        ),
      );
      await settle(tester);
      await tester.tap(findTooltip('Delete Saved conversation'));
      await tester.pumpAndSettle();
      expect(find.text('Saved conversation'), findsNothing);
      expect(
        container.read(chatControllerProvider.notifier).currentSessionId,
        isNot('saved-chat'),
      );
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(find.text('Saved conversation'), findsOneWidget);
      expect(
        container.read(chatControllerProvider.notifier).currentSessionId,
        'saved-chat',
      );
      await tester.runAsync(() async {
        expect(
          await container.read(sessionRepoProvider).sessionById('saved-chat'),
          isNotNull,
        );
      });
      expect(container.read(notificationServiceProvider), isEmpty);
    },
  );
}
