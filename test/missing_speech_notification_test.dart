import 'dart:async';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/settings/notifications_screen.dart';
import 'package:buddy/features/translate/translate_speech.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show ReplyRef;
import 'support/tooltip_finder.dart';

class _Speech implements SpeechService {
  SpeechRemedy remedy = SpeechRemedy.downloadModel;
  int sessions = 0;
  @override
  Future<SpeechAvailability> sttAvailability({
    String? language,
    bool live = false,
  }) async => SpeechAvailability.unavailable(remedy);
  @override
  Future<SpeechAvailability> ttsAvailability({String language = 'en'}) async =>
      const SpeechAvailability.available('test');
  @override
  Future<bool> hasVoiceInputDevice() async => true;
  @override
  Future<bool> requestMicPermission() async => false;
  @override
  Stream<SttRescored> get rescored => const Stream.empty();
  @override
  Future<void> cancelListening() async {}
  @override
  Future<void> stopSpeaking() async {}
  @override
  Future<String?> sttLocalePref() async => 'en';
  @override
  Future<List<SttLocale>> sttLocales() async => const [SttLocale('en')];
  @override
  SpeechInputSession listenSession({String? localeId, bool live = false}) {
    sessions++;
    throw StateError('Missing input must not start capture');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Speech speech;
  setUp(() async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    db = AppDatabase(NativeDatabase.memory());
    speech = _Speech();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(speech),
        appLocalizationsProvider.overrideWithValue(l10n),
        // This test isolates missing input; IMP-37 refuses a model-less call first.
        callReplyModelRefProvider.overrideWith(ReplyRef.new),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  for (final remedy in [
    SpeechRemedy.addCloudKey,
    SpeechRemedy.connectMicrophone,
    SpeechRemedy.grantPermission,
  ]) {
    test('Translate preserves the non-model remedy: $remedy', () async {
      speech.remedy = remedy;
      final prepare = Provider<Future<SpeechInputSession?>>(
        (ref) => prepareTranslateDictation(
          ref,
          localeId: 'en',
          isCurrent: () => true,
        ),
      );
      expect(await container.read(prepare), isNull);
      expect(container.read(notificationServiceProvider).single.action, isNull);
      expect(speech.sessions, 0);
    });
  }

  for (final language in ['en', 'zh']) {
    for (final feature in ['mic', 'translate', 'call']) {
      testWidgets(
        '$feature missing input saves one routed warning ($language)',
        (tester) async {
          final l10n = await AppLocalizations.delegate.load(Locale(language));
          container.updateOverrides([
            appDatabaseProvider.overrideWithValue(db),
            speechServiceProvider.overrideWithValue(speech),
            appLocalizationsProvider.overrideWithValue(l10n),
            callReplyModelRefProvider.overrideWith(ReplyRef.new),
          ]);
          final text = TextEditingController(text: 'untouched');
          addTearDown(text.dispose);
          final translate = Provider<Future<SpeechInputSession?>>(
            (ref) => prepareTranslateDictation(
              ref,
              localeId: 'en',
              isCurrent: () => true,
            ),
          );
          Uri? visited;
          final router = GoRouter(
            routes: [
              GoRoute(
                path: '/',
                builder: (_, _) => Scaffold(
                  appBar: AppBar(title: Text(feature)),
                  body: feature == 'mic'
                      ? MicButton(controller: text, enabled: true)
                      : TextButton(
                          onPressed: () async {
                            if (feature == 'translate') {
                              await container.read(translate);
                            } else {
                              await container
                                  .read(callProvider.notifier)
                                  .start();
                            }
                          },
                          child: const Text('Input'),
                        ),
                ),
              ),
              GoRoute(
                path: '/settings/notifications',
                builder: (_, _) => const NotificationsScreen(),
              ),
              GoRoute(
                path: '/settings/providers',
                builder: (_, state) {
                  visited = state.uri;
                  return Scaffold(
                    appBar: AppBar(title: const Text('Destination')),
                    body: Text(state.uri.queryParameters['section'] ?? ''),
                  );
                },
              ),
            ],
          );
          addTearDown(router.dispose);
          tester.view.physicalSize = const Size(390, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: MaterialApp.router(
                key: UniqueKey(),
                routerConfig: router,
                locale: Locale(language),
                theme: AppTheme.light(),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (_, child) =>
                    NotificationToastScope(router: router, child: child!),
              ),
            ),
          );
          await tester.pumpAndSettle();
          Future<void> input() async {
            if (feature == 'translate') container.invalidate(translate);
            await tester.tap(
              feature == 'mic' ? find.byType(MicButton) : find.text('Input'),
            );
            await tester.runAsync(() => pumpEventQueue(times: 30));
            await tester.pumpAndSettle();
          }

          await input();
          expect(container.read(notificationServiceProvider), hasLength(1));
          expect(
            container.read(notificationServiceProvider).single.action,
            NotificationAction.speechModels,
          );
          expect(speech.sessions, 0);
          expect(text.text, 'untouched');
          if (feature == 'call') {
            // Said under the conversation too (owner, 2026-11-24, CALL-52
            // line 2 A).
            expect(
              container.read(callProvider).error,
              l10n.voiceNoInputModelRemedy,
            );
            expect(container.read(callProvider).active, isFalse);
          }
          // The toast has no View or Download and keeps Dismiss's 48 px
          // target (owner, 2026-11-13, TOAST-2 A). It says the whole
          // sentence, which has no short text (owner, 2026-11-14, owner
          // requests item 2).
          final toast = l10n.voiceNoInputModelRemedy;
          expect(find.text(toast), findsOneWidget);
          expect(find.text(l10n.modelActionDownload), findsNothing);
          expect(find.text(l10n.actionView), findsNothing);
          expect(
            tester
                .getSize(
                  find.ancestor(
                    of: findTooltip(l10n.actionDismiss),
                    matching: find.byType(IconButton),
                  ),
                )
                .height,
            greaterThanOrEqualTo(48),
          );
          expect(
            tester
                .widgetList<Semantics>(find.byType(Semantics))
                .any((widget) => widget.properties.liveRegion == true),
            isTrue,
          );
          await tester.pump(const Duration(seconds: 8));
          await tester.pumpAndSettle();
          expect(find.text(toast), findsNothing);
          expect(container.read(notificationServiceProvider), hasLength(1));
          await input();
          expect(container.read(notificationServiceProvider), hasLength(1));
          if (feature == 'call') {
            // Call's start pops it up once a run; its line under the
            // conversation says it each time (CALL-52 line 2 A).
            expect(find.text(toast), findsNothing);
            unawaited(router.push('/settings/notifications'));
            await tester.pumpAndSettle();
          } else {
            // Tapping the toast opens the notification centre.
            await tester.tap(find.text(toast));
            await tester.pumpAndSettle();
          }
          expect(find.byType(NotificationsScreen), findsOneWidget);
          expect(
            tester
                .getSize(
                  find
                      .ancestor(
                        of: findTooltip(l10n.actionCopy),
                        matching: find.byType(IconButton),
                      )
                      .first,
                )
                .width,
            greaterThanOrEqualTo(48),
          );
          expect(
            tester
                .getSize(
                  find
                      .ancestor(
                        of: findTooltip(l10n.notificationsClearTooltip),
                        matching: find.byType(IconButton),
                      )
                      .first,
                )
                .height,
            greaterThanOrEqualTo(48),
          );
          // The centre's remedy is the underlined phrase, not a Download
          // button (owner, 2026-11-13, NOTIF-2 A).
          final message = tester.renderObject<RenderParagraph>(
            find.byWidgetPredicate(
              (w) =>
                  w is RichText &&
                  w.text.toPlainText(includeSemanticsLabels: false) ==
                      l10n.voiceNoInputModelRemedy,
            ),
          );
          final link =
              l10n.voiceNoInputModelRemedy.indexOf(
                l10n.notificationsLinkDownloadModel,
              ) +
              1;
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
          await tester.pumpAndSettle();
          expect(visited.toString(), '/settings/providers?section=speech');
          expect(speech.sessions, 0);
          router.go('/');
          await tester.pumpAndSettle();
          await input();
          expect(find.text(l10n.modelActionDownload), findsNothing);
          if (feature == 'call') {
            expect(find.text(toast), findsNothing, reason: 'once a run');
            unawaited(router.push('/settings/notifications'));
          } else {
            await tester.tap(find.text(toast));
          }
          await tester.pumpAndSettle();
          expect(find.byType(NotificationsScreen), findsOneWidget);
          expect(findTooltip(l10n.actionDismiss), findsNothing);
          expect(speech.sessions, 0);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
