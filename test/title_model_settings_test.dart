import 'dart:async';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

Future<void> _finishIo(
  WidgetTester tester,
  Future<void> Function() operation,
) async {
  var finished = false;
  Object? failure;
  await tester.runAsync(() async {
    unawaited(
      operation().then(
        (_) => finished = true,
        onError: (Object error) {
          failure = error;
          finished = true;
        },
      ),
    );
  });
  for (var i = 0; i < 50 && !finished; i++) {
    await tester.runAsync(pumpEventQueue);
    await tester.pump();
  }
  expect(finished, true, reason: 'widget I/O did not finish');
  if (failure != null) throw failure!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Title model restores the former utility key and clearing removes it',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final settings = c.read(settingsRepoProvider);
      await settings.setString(titleModelSettingKey, 'p/small');
      final providers = c.read(providerRepoProvider);
      await providers.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'Provider',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          keyRef: 'k',
        ),
      );
      await providers.upsertModel(
        const ent.Model(
          id: 'small',
          providerId: 'p',
          apiName: 'small',
          displayName: 'Small',
        ),
      );
      c.read(titleModelRefProvider);
      await pumpEventQueue();
      expect(c.read(titleModelRefProvider), 'p/small');
      expect(
        await sessionTitleModel(
          settings,
          providers: providers,
          fallback: 'p/session',
        ),
        'p/small',
      );
      await c.read(titleModelRefProvider.notifier).set(null);
      expect(await settings.getString(titleModelSettingKey), isNull);
      expect(
        await sessionTitleModel(
          settings,
          providers: providers,
          fallback: 'p/session',
        ),
        'p/session',
      );
      expect(await sessionTitleModel(settings, providers: providers), isNull);
    },
  );

  test('deleted title model and provider use the session fallback', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final settings = c.read(settingsRepoProvider);
    final providers = c.read(providerRepoProvider);
    await settings.setString(titleModelSettingKey, 'p/gone');
    await providers.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Provider',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        keyRef: 'k',
      ),
    );
    expect(
      await sessionTitleModel(
        settings,
        providers: providers,
        fallback: 'p/session',
      ),
      'p/session',
    );
    expect(await sessionTitleModel(settings, providers: providers), isNull);
    await providers.upsertModel(
      const ent.Model(
        id: 'gone',
        providerId: 'p',
        apiName: 'gone',
        displayName: 'Small',
      ),
    );
    expect(await sessionTitleModel(settings, providers: providers), 'p/gone');
    await providers.deleteProvider('p');
    expect(
      await sessionTitleModel(
        settings,
        providers: providers,
        fallback: 'p/session',
      ),
      'p/session',
    );
    expect(await settings.getString(titleModelSettingKey), 'p/gone');
  });
  testWidgets(
    'General selects only text title models and can clear the choice',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        c.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        final repo = c.read(providerRepoProvider);
        await repo.upsertProvider(
          const ent.Provider(
            id: 'p',
            name: 'Provider',
            kind: ProviderKind.openai,
            baseUrl: 'https://example.test',
            keyRef: 'k',
          ),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'text',
            providerId: 'p',
            apiName: 'text',
            displayName: 'Small text',
          ),
        );
        await repo.upsertModel(
          const ent.Model(
            id: 'image',
            providerId: 'p',
            apiName: 'image',
            displayName: 'Image only',
            kind: ModelKind.image,
            caps: ent.ModelCapabilities(imageGen: true),
          ),
        );
        await c.read(providersControllerProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const GeneralSettingsScreen()),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Not set'));
      await tester.pumpAndSettle();
      expect(find.text('Small text'), findsOneWidget);
      expect(find.text('Image only'), findsNothing);
      await tester.tap(find.text('Small text'));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(c.read(titleModelRefProvider), 'p/text');
      expect(find.text('Small text · Provider'), findsOneWidget);
      await tester.tap(findTooltip('Clear'));
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      expect(c.read(titleModelRefProvider), isNull);
      expect(find.text('Not set'), findsOneWidget);
      await tester.runAsync(() async {
        expect(
          await c.read(settingsRepoProvider).getString(titleModelSettingKey),
          isNull,
        );
      });
    },
  );

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'Draw title notification action opens General in ${locale.languageCode}',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        final router = GoRouter(
          routes: [
            GoRoute(path: '/', builder: (_, _) => const NotificationsScreen()),
            GoRoute(
              path: '/settings/general',
              builder: (_, _) => const GeneralSettingsScreen(),
            ),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          router.dispose();
          c.dispose();
          await tester.runAsync(db.close);
        });
        final l10n = lookupAppLocalizations(locale);
        await tester.runAsync(() async {
          c
              .read(notificationServiceProvider.notifier)
              .push(
                l10n.drawTitleModelWarning,
                level: NotificationLevel.warning,
                action: NotificationAction.generalSettings,
              );
          await pumpEventQueue();
        });
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: l10nRouterHost(router, locale: locale),
          ),
        );
        await tester.pumpAndSettle();
        // The underlined “Settings → General” in the message, not a General
        // button (owner, 2026-11-13, NOTIF-2 A); drawn with word joiners and
        // no-break spaces so it wraps whole (owner, 2026-11-15, REG-263.22 B).
        final message = tester.renderObject<RenderParagraph>(
          find.byWidgetPredicate(
            (w) =>
                w is RichText &&
                w.text
                        .toPlainText(includeSemanticsLabels: false)
                        .replaceAll(RegExp('[\u2060\u200b]'), '')
                        .replaceAll('\u00a0', ' ') ==
                    l10n.drawTitleModelWarning,
          ),
        );
        // The path's first letter, found in the text as drawn: joined by
        // U+2060 where it moved to stay whole, else as written.
        final drawn = message.text.toPlainText(includeSemanticsLabels: false);
        final joined = drawn.indexOf(
          '${l10n.settingsTitle[0]}\u2060${l10n.settingsTitle[1]}',
        );
        final link = joined >= 0
            ? joined
            : drawn.indexOf('${l10n.settingsTitle} → ${l10n.generalTitle}');
        await tester.tapAt(
          message.localToGlobal(
            message
                .getBoxesForSelection(
                  TextSelection(baseOffset: link, extentOffset: link + 1),
                )
                .first
                .toRect()
                .center,
          ),
        );
        await tester.pump();
        await tester.runAsync(pumpEventQueue);
        await tester.pumpAndSettle();
        expect(find.byType(GeneralSettingsScreen), findsOneWidget);
        expect(
          GoRouterState.of(
            tester.element(find.byType(GeneralSettingsScreen)),
          ).uri.path,
          '/settings/general',
        );
        expect(find.text(l10n.titleModelHint), findsOneWidget);
      },
    );

    testWidgets(
      'idle Call labels a displayed History conversation honestly in ${locale.languageCode}',
      (tester) async {
        final h = CallHarness(l10n: lookupAppLocalizations(locale));
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await _finishIo(tester, h.dispose);
        });
        await tester.binding.setSurfaceSize(const Size(600, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.runAsync(() async {
          await h.save('saved');
          await h.ctl.loadSession('saved');
        });
        await tester.pumpWidget(
          l10nProviderHost(h.container, const CallScreen(), locale: locale),
        );
        await tester.pump(const Duration(milliseconds: 400));
        await tester.runAsync(pumpEventQueue);
        await tester.pump();
        final l10n = lookupAppLocalizations(locale);
        expect(findTooltip(l10n.callTapToContinue), findsOneWidget);
        expect(findTooltip(l10n.callTapToStart), findsNothing);
        await _finishIo(tester, h.ctl.endCall);
        await tester.pump();
        expect(findTooltip(l10n.callTapToContinue), findsOneWidget);
        await _finishIo(tester, () => h.ctl.newSession(restart: false));
        await tester.pump();
        expect(findTooltip(l10n.callTapToStart), findsOneWidget);
      },
    );
  }
}
