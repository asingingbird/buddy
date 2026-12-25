// The thirteenth-review decisions on Settings, Tools, Chat and the share
// screen (owner, 2026-11-14): SET-38.1 A (the voice headings and the cloud
// speech providers stay while the on-device list loads or fails), TOOLS-40.1 A
// (Convert's Rate history header at least 48 px tall, its row centred),
// CHAT-36.1 A (the 4 px under a prompt's attachments only when something
// follows) and CHAT-36.2 A (a cut reply on the share screen fades itself, so
// the row's highlight shows through).
//
// The real app and shell where the page's layout matters, Android's 24 dp
// bars as view padding, the fonts a phone draws with
// (support/real_fonts.dart).

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/convert_screen.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/mock_fx_providers.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

const _en = Locale('en');
const _zh = Locale('zh');
const _bars = FakeViewPadding(top: 24, bottom: 24);

AppLocalizations _l10n(Locale locale) => lookupAppLocalizations(locale);

/// A phone's window ([width] × [height]) under Android's 24 dp bars.
void _window(WidgetTester tester, {double width = 390, double height = 844}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  tester.view.padding = _bars;
  tester.view.viewPadding = _bars;
  addTearDown(tester.view.reset);
}

/// The app's [dark] or light theme drawn in Roboto, Noto Sans CJK SC behind it.
ThemeData _theme({bool dark = false}) {
  final t = dark ? AppTheme.dark() : AppTheme.light();
  return t.copyWith(
    textTheme: t.textTheme.apply(
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['Noto Sans CJK SC'],
    ),
  );
}

/// An ElevenLabs provider with two cloud speech models, as the card's
/// renders have it.
Future<void> _seedElevenLabs(ProviderRepo repo) async {
  await repo.upsertProvider(
    const ent.Provider(
      id: 'p-eleven',
      name: 'ElevenLabs',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://api.elevenlabs.io',
      extraHeaders: {'x-voice-vendor': 'elevenlabs'},
      keyRef: 'k-eleven',
      enabled: true,
    ),
  );
  for (final (id, name, api, kind) in const [
    ('m-ml', 'Eleven Multilingual v2', 'eleven_multilingual_v2', ModelKind.tts),
    ('m-sc', 'Scribe v1', 'scribe_v1', ModelKind.stt),
  ]) {
    await repo.upsertModel(
      ent.Model(
        id: id,
        providerId: 'p-eleven',
        apiName: api,
        displayName: name,
        kind: kind,
        caps: const ent.ModelCapabilities(),
        tagIds: const [],
      ),
    );
  }
}

class _OfflineCurrencies extends CurrencyCatalog {
  @override
  List<String> build() => currenciesByName;
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Answers every turn "Noted.".
class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('Noted.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  // ------------------------------------------------------------- SET-38.1

  group('SET-38.1: the voice headings and the cloud speech providers stay '
      'while the on-device list loads or fails', () {
    /// The app (real router and shell) at Providers & models at 390×844
    /// with Android's bars and an ElevenLabs provider, in [locale], with the
    /// on-device speech catalog from [catalog]; OCR and Unused models empty.
    Future<void> pumpProviders(
      WidgetTester tester, {
      required Locale locale,
      required Override catalog,
    }) async {
      _window(tester);
      tester.platformDispatcher.localesTestValue = [locale];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      FlutterSecureStorage.setMockInitialValues({'k-eleven': 'sk-test'});
      final db = await returningUserDatabase();
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      await _seedElevenLabs(repo);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          catalog,
          ocrCatalogProvider.overrideWith((ref) async => []),
          unusedSpeechModelsProvider.overrideWith((ref) async => []),
        ],
        // A failed catalog stays failed: Riverpod's automatic retry would put
        // it back to loading.
        retry: (count, error) => null,
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const BuddyApp(),
        ),
      );
      await tester.pumpAndSettle();
      container.read(routerProvider).go('/settings/providers');
      // The spinners turn for as long as the catalog loads, so the page is
      // pumped for a while rather than settled; the cloud section's own
      // load runs on real time.
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    /// The top of [text]'s widget on the page.
    double top(WidgetTester tester, Finder text) => tester.getRect(text).top;

    for (final locale in [_en, _zh]) {
      final lang = locale.languageCode;
      for (final failed in [false, true]) {
        final state = failed ? 'fails' : 'loads';
        testWidgets('the on-device list $state ($lang)', (tester) async {
          final pending = Completer<List<CatalogEntry>>();
          await pumpProviders(
            tester,
            locale: locale,
            catalog: speechCatalogProvider.overrideWith(
              (ref) => failed ? Future.error('offline') : pending.future,
            ),
          );
          final l10n = _l10n(locale);
          final voiceInput = find.text(
            l10n.settingsVoiceInputStt.toUpperCase(),
          );
          final readAloud = find.text(
            l10n.settingsVoiceReadAloudTts.toUpperCase(),
          );
          final cloud = find.text(
            l10n.settingsVoiceCloudSpeechOptional.toUpperCase(),
          );
          // Before: no voice heading, no Cloud speech, no ElevenLabs card
          // until the list arrived; one spinner or failure line in their
          // place.
          expect(voiceInput, findsOneWidget, reason: 'Voice input heading');
          expect(readAloud, findsOneWidget, reason: 'Read-aloud heading');
          expect(cloud, findsOneWidget, reason: 'Cloud speech heading');
          expect(find.text('ElevenLabs'), findsOneWidget, reason: 'its card');
          final shown = failed
              ? find.text(l10n.modelCatalogLoadFailed)
              : find.byType(CircularProgressIndicator);
          expect(shown, findsNWidgets(2), reason: 'one under each heading');
          final first = tester.getRect(shown.first);
          final second = tester.getRect(shown.last);
          expect(first.top, greaterThan(top(tester, voiceInput)));
          expect(first.bottom, lessThan(top(tester, readAloud)));
          expect(second.top, greaterThan(top(tester, readAloud)));
          expect(second.bottom, lessThan(top(tester, cloud)));
          expect(
            top(tester, cloud),
            lessThan(top(tester, find.text('ElevenLabs'))),
          );
          await tester.pumpWidget(const SizedBox.shrink());
        });
      }
    }
  });

  // ----------------------------------------------------------- TOOLS-40.1

  group("TOOLS-40.1: Convert's Rate history header is at least 48 px tall", () {
    for (final locale in [_en, _zh]) {
      testWidgets('closed and open (${locale.languageCode})', (tester) async {
        _window(tester, height: 1600);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            currencyCatalogProvider.overrideWith(_OfflineCurrencies.new),
            currencyControllerProvider.overrideWith(MockCurrencyController.new),
            fxHistoryControllerProvider.overrideWith(
              MockFxHistoryController.new,
            ),
          ],
        );
        addTearDown(c.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const ConvertScreen(),
            locale: locale,
            theme: _theme(),
          ),
        );
        await tester.pumpAndSettle();
        final label = find.text(_l10n(locale).convertRateHistory);
        for (final open in [false, true]) {
          final state = open ? 'open' : 'closed';
          final header = tester.getRect(
            find.ancestor(of: label, matching: find.byType(InkWell)).first,
          );
          // Before: 358×36, 8 px above and below its 20 px row.
          expect(header.width, 358, reason: state);
          expect(header.height, 48, reason: state);
          // The row: the arrow, the title and the currency pair.
          final row = tester
              .getRect(
                find.byIcon(open ? Icons.expand_less : Icons.expand_more),
              )
              .expandToInclude(tester.getRect(label))
              .expandToInclude(tester.getRect(find.text('USD→EUR')));
          expect(
            row.top - header.top,
            moreOrLessEquals(14, epsilon: 0.5),
            reason: '$state: 14 px above the row',
          );
          expect(
            header.bottom - row.bottom,
            moreOrLessEquals(row.top - header.top, epsilon: 0.01),
            reason: '$state: as much below it',
          );
          if (!open) {
            await tester.tap(label);
            await tester.pumpAndSettle();
          }
        }
      });
    }
  });

  // ------------------------------------------------------------ CHAT-36.1

  group('CHAT-36.1: a prompt of only a file or a picture has 10 px above and '
      'below it', () {
    late AppDatabase db;
    late ProviderContainer c;
    late Directory root;
    late PathProviderPlatform oldPaths;
    setUp(() async {
      oldPaths = PathProviderPlatform.instance;
      root = await Directory.systemTemp.createTemp('chat36-');
      PathProviderPlatform.instance = _Paths(root.path);
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(_Llm()),
        ],
      );
      final repo = c.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'model',
          displayName: 'M',
          caps: ent.ModelCapabilities(
            tools: true,
            vision: true,
            documents: true,
          ),
        ),
      );
      await c.read(providersControllerProvider.future);
      await c.read(agentsProvider.future);
      await c.read(agentRegistryProvider.future);
    });
    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
      PathProviderPlatform.instance = oldPaths;
      await root.delete(recursive: true);
    });

    /// Stores session [id] of [kind] with one prompt: a file, a picture, or
    /// a file with text, each with a reply.
    Future<void> seed(String id, SessionKind kind, String prompt) async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        SessionRow(
          id: id,
          kind: kind,
          title: 'a chat',
          defaultModelRef: 'p/m',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: '${id}_u1',
          sessionId: id,
          createdAt: 1,
          message: Message(
            role: Role.user,
            parts: switch (prompt) {
              'picture' => const [ImagePart('img1')],
              'file' => const [FilePart('f1', 'application/pdf', 'notes.pdf')],
              _ => const [
                FilePart('f1', 'application/pdf', 'notes.pdf'),
                TextPart('Sum this up'),
              ],
            },
          ),
        ),
      );
      await sessions.insertMessage(
        StoredMessage(
          id: '${id}_a1',
          sessionId: id,
          createdAt: 2,
          message: const Message(
            role: Role.assistant,
            parts: [TextPart('Noted.')],
          ),
        ),
      );
    }

    /// The prompt bubble's drawn box (its decoration, without the margin
    /// above it) and the attachment's box in it.
    (Rect, Rect) measure(WidgetTester tester, {required bool picture}) {
      final attachment =
          (picture
                  ? find.byType(MessageImage)
                  : find.widgetWithText(Chip, 'notes.pdf'))
              .first;
      final bubble = find
          .descendant(
            of: find
                .ancestor(of: attachment, matching: find.byType(MessageBubble))
                .first,
            matching: find.byType(DecoratedBox),
          )
          .first;
      return (tester.getRect(bubble), tester.getRect(attachment));
    }

    Future<void> leave(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(pumpEventQueue);
    }

    /// Opens session [kind] holding [prompt] in Chat or the Workshop.
    Future<void> open(
      WidgetTester tester,
      SessionKind kind,
      String prompt,
      Locale locale,
    ) async {
      await tester.runAsync(() async {
        await seed('s1', kind, prompt);
        if (kind == SessionKind.chat) {
          await c.read(chatControllerProvider.notifier).openSession('s1');
        }
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            kind == SessionKind.chat
                ? const ChatScreen()
                : const WorkshopScreen(sessionId: 's1'),
            theme: _theme(),
            locale: locale,
          ),
        );
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
    }

    for (final locale in [_en, _zh]) {
      final lang = locale.languageCode;
      for (final (screen, kind) in [
        ('Chat', SessionKind.chat),
        ('the Workshop', SessionKind.workshop),
      ]) {
        for (final picture in [false, true]) {
          final what = picture ? 'picture' : 'file';
          testWidgets('$screen: a $what-only prompt ($lang)', (tester) async {
            _window(tester);
            await open(tester, kind, what, locale);
            final (bubble, attachment) = measure(tester, picture: picture);
            await leave(tester);
            // Before: 10 px above, 14 below (the 4 px gap for a text line
            // that isn't there). The Workshop's list starts at a fraction of
            // a pixel under its tabs, so the sums carry rounding.
            expect(
              attachment.top - bubble.top,
              closeTo(10, 1e-6),
              reason: 'above',
            );
            expect(
              bubble.bottom - attachment.bottom,
              closeTo(10, 1e-6),
              reason: 'below',
            );
          });
        }
        testWidgets('$screen: a file with text keeps its 4 px gap above the '
            'text ($lang)', (tester) async {
          _window(tester);
          await open(tester, kind, 'text', locale);
          final (bubble, attachment) = measure(tester, picture: false);
          final text = tester.getRect(
            find.text('Sum this up', findRichText: true).first,
          );
          await leave(tester);
          expect(
            attachment.top - bubble.top,
            closeTo(10, 1e-6),
            reason: 'above',
          );
          expect(
            text.top - attachment.bottom,
            closeTo(4, 1e-6),
            reason: 'the gap',
          );
          expect(
            bubble.bottom - text.bottom,
            closeTo(10, 1e-6),
            reason: 'below',
          );
        });
      }
    }
  });

  // ------------------------------------------------------------ CHAT-36.2

  group(
    "CHAT-36.2: a cut reply's fade shows the row's highlight through it",
    () {
      late AppDatabase db;
      late ProviderContainer c;
      setUp(() {
        db = AppDatabase(NativeDatabase.memory());
        c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
      });
      tearDown(() async {
        await pumpEventQueue();
        c.dispose();
        await db.close();
      });

      final cutFade = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_CutFade',
      );
      final long = [
        'Here is a plan for the week, one step a day.',
        for (var i = 1; i <= 9; i++)
          'Day $i: read one short chapter and write down three new words.',
      ].join('\n\n');

      for (final dark in [false, true]) {
        for (final selected in [false, true]) {
          final tag =
              '${dark ? 'dark' : 'light'}, '
              '${selected ? 'selected' : 'not selected'}';
          testWidgets('a hovered row ($tag)', (tester) async {
            tester.view.physicalSize = const Size(1200, 800);
            tester.view.devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            const key = ValueKey('share');
            await tester.pumpWidget(
              l10nProviderHost(
                c,
                RepaintBoundary(
                  key: key,
                  child: SharePage(
                    turns: [
                      const ShareTurn(
                        messageIds: {'u0', 'a0'},
                        prompt: 'Hi',
                        reply: 'Hello! How can I help?',
                        model: 'GPT-4o',
                      ),
                      ShareTurn(
                        messageIds: const {'u1', 'a1'},
                        prompt: 'Make me a reading plan',
                        reply: long,
                        model: 'GPT-4o',
                      ),
                    ],
                    initial: selected ? 1 : 0,
                  ),
                ),
                theme: _theme(dark: dark),
              ),
            );
            await tester.pumpAndSettle();
            final fade = tester.getRect(cutFade.last);
            expect(fade.height, greaterThan(150), reason: 'the reply is cut');
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await mouse.addPointer(location: Offset.zero);
            addTearDown(mouse.removePointer);
            await mouse.moveTo(fade.topLeft + const Offset(600, 60));
            await tester.pumpAndSettle();
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(key),
            );
            final pixels = (await tester.runAsync(() async {
              final shot = await boundary.toImage();
              final bytes = await shot.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              shot.dispose();
              return bytes;
            }))!;
            final width = boundary.size.width.toInt();
            List<int> at(double x, double y) {
              final o = (y.toInt() * width + x.toInt()) * 4;
              return [for (var i = 0; i < 3; i++) pixels.getUint8(o + i)];
            }

            // The highlight, in the row's gap above the reply, and the band's
            // background on each of its rows down to the cut: its lightest
            // pixel on a light page, its darkest on a dark one (the text is
            // the other way). Before: the band turned to the page colour
            // (light 253 over a 245 highlight; dark 1 over 10) or to the
            // selected tint.
            final highlight = at(fade.right - 40, fade.top - 4);
            final canvas = at(5, fade.top + 60);
            expect(
              highlight,
              isNot(equals(canvas)),
              reason: 'the row is highlighted',
            );
            int grey(List<int> p) => (p[0] + p[1] + p[2]) ~/ 3;
            for (var y = fade.top + 110; y < fade.top + 150; y += 2) {
              var background = dark ? 255 : 0;
              for (var x = fade.left; x < fade.right; x++) {
                final g = grey(at(x, y));
                background = dark
                    ? (g < background ? g : background)
                    : (g > background ? g : background);
              }
              expect(
                background,
                closeTo(grey(highlight), 1),
                reason: 'the band at ${y - fade.top} px is the highlight',
              );
            }
            await tester.pumpWidget(const SizedBox.shrink());
          });
        }
      }
    },
  );
}
