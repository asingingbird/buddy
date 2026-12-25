// The remaining-decisions page's UI cards (owner, 2026-11-13, recommended
// options): AGT-40.4 A (the Workshop's sent files drawn as Chat's), SET-36.3 A
// (the Unused models' load failure shown while it retries) and XC-52.5 B (the
// Edit {country} sheet's Chinese title and Add city button spaced).
//
// Roboto and Noto Sans CJK SC (support/real_fonts.dart), a phone's status and
// gesture bars as view padding.

import 'dart:io';

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';

const _en = Locale('en');
const _zh = Locale('zh');
const _bars = FakeViewPadding(top: 24, bottom: 24);

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Never asked: the conversations here are seeded.
class _Llm implements LlmService {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _request = 'Make me an agent that reads these';
const _long = 'itinerary-for-the-whole-family-summer-2026.pdf';
const _files = ['notes.pdf', 'plan.txt', _long];

/// The app's theme in Roboto with Noto Sans CJK SC behind it, as a device
/// draws it.
ThemeData _theme() {
  final t = AppTheme.light();
  return t.copyWith(
    textTheme: t.textTheme.apply(
      fontFamily: 'Roboto',
      fontFamilyFallback: const ['Noto Sans CJK SC'],
    ),
  );
}

/// A phone's [size] window under 24 px status and gesture bars, or a
/// computer's with none.
void _window(WidgetTester tester, Size size, {bool bars = true}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  if (bars) {
    tester.view.padding = _bars;
    tester.view.viewPadding = _bars;
  }
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(() async {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    await loadRealFonts(materialIcons: true);
  });

  group('AGT-40.4', () {
    late AppDatabase db;
    late ProviderContainer c;
    late Directory root;
    late PathProviderPlatform oldPaths;
    setUp(() async {
      oldPaths = PathProviderPlatform.instance;
      root = await Directory.systemTemp.createTemp('r39-ui-');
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
    });
    tearDown(() async {
      await pumpEventQueue();
      c.dispose();
      await db.close();
      PathProviderPlatform.instance = oldPaths;
      await root.delete(recursive: true);
    });

    Future<void> leave(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(pumpEventQueue);
    }

    /// A saved conversation [id] of [kind]: the request with the three
    /// files, then a reply.
    Future<void> seed(String id, SessionKind kind) async {
      final sessions = c.read(sessionRepoProvider);
      await sessions.upsertSession(
        SessionRow(
          id: id,
          kind: kind,
          title: 'Reader',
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
          message: const Message(
            role: Role.user,
            parts: [
              TextPart(_request),
              FilePart('f1', 'application/pdf', 'notes.pdf'),
              FilePart('f2', 'text/plain', 'plan.txt'),
              FilePart('f3', 'application/pdf', _long),
            ],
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

    Future<void> openChat(WidgetTester tester) async {
      await tester.runAsync(() async {
        await seed('s1', SessionKind.chat);
        await c.read(chatControllerProvider.notifier).openSession('s1');
        await tester.pumpWidget(
          l10nProviderHost(c, const ChatScreen(), theme: _theme()),
        );
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
    }

    Future<void> openWorkshop(WidgetTester tester) async {
      await tester.runAsync(() async {
        await seed('w1', SessionKind.workshop);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const WorkshopScreen(sessionId: 'w1'),
            theme: _theme(),
          ),
        );
        await pumpEventQueue();
      });
      await tester.pumpAndSettle();
    }

    Finder bubble() => find.ancestor(
      of: find.text(_request),
      matching: find.byType(MessageBubble),
    );

    /// The drawn outlines of the three file chips in the request's bubble,
    /// then the box of its text.
    List<Rect> layout(WidgetTester tester) => [
      for (final name in _files)
        tester.getRect(
          find
              .descendant(
                of: find.descendant(
                  of: bubble(),
                  matching: find.widgetWithText(Chip, name),
                ),
                matching: find.byType(Material),
              )
              .first,
        ),
      tester.getRect(
        find.descendant(of: bubble(), matching: find.text(_request)),
      ),
    ];

    RenderParagraph longLabel(WidgetTester tester) =>
        tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.descendant(of: bubble(), matching: find.byType(Chip)),
            matching: find.text(_long),
          ),
        );

    testWidgets('the Workshop\'s sent files at 390×844 are drawn as Chat '
        'draws them: two small chips side by side 4 px apart, the long name '
        'on the next row ending in "…", the text 7 px below', (tester) async {
      _window(tester, const Size(390, 844));
      await openChat(tester);
      final chat = layout(tester);
      final chatBubble = tester.getRect(bubble());
      await leave(tester);

      await openWorkshop(tester);
      final workshop = layout(tester);
      final [notes, plan, long, text] = workshop;
      expect(notes.height, moreOrLessEquals(34), reason: 'Chat\'s small chip');
      expect(plan.top, notes.top, reason: 'side by side');
      // Before: three rows 10 px apart (324, 368, 412), the bubble 180 px.
      expect(plan.left - notes.right, moreOrLessEquals(4));
      expect(long.top - notes.bottom, moreOrLessEquals(10, epsilon: 0.5));
      expect(text.top - long.bottom, moreOrLessEquals(7, epsilon: 0.5));
      for (final (i, rect) in workshop.indexed) {
        final chatRect = chat[i];
        expect(
          [rect.top - notes.top, rect.left - notes.left, rect.size],
          [
            moreOrLessEquals(chatRect.top - chat[0].top, epsilon: 0.5),
            moreOrLessEquals(chatRect.left - chat[0].left, epsilon: 0.5),
            within(distance: 0.5, from: chatRect.size),
          ],
          reason: 'as in Chat: ${i < 3 ? _files[i] : 'the text'}',
        );
      }
      expect(
        tester.getRect(bubble()).height,
        moreOrLessEquals(chatBubble.height, epsilon: 0.5),
        reason: 'Chat\'s bubble height',
      );
      final label = longLabel(tester);
      expect(label.overflow, TextOverflow.ellipsis);
      expect(label.maxLines, 1);
      expect(
        label.getMaxIntrinsicWidth(double.infinity),
        greaterThan(label.size.width),
        reason: 'the long name is cut, ending in "…"',
      );
      await leave(tester);
    });

    testWidgets('the wide Workshop puts the two short chips side by side and '
        'the long name whole on the next row', (tester) async {
      _window(tester, const Size(1200, 800), bars: false);
      await openWorkshop(tester);
      final [notes, plan, long, _] = layout(tester);
      // Before: one chip per row at every width.
      expect(plan.top, notes.top);
      expect(plan.left - notes.right, moreOrLessEquals(4));
      expect(long.top - notes.bottom, moreOrLessEquals(10, epsilon: 0.5));
      final label = longLabel(tester);
      expect(
        label.getMaxIntrinsicWidth(double.infinity),
        moreOrLessEquals(label.size.width, epsilon: 0.5),
        reason: 'the long name shown whole',
      );
      await leave(tester);
    });
  });

  group('SET-36.3', () {
    /// The app (real router and shell) at Providers & models at 390×844
    /// with Android's bars, in [locale], with Riverpod's default retry (the
    /// app sets none). The Unused models list fails on every load, each load
    /// noted in [loads] by the test clock; the speech and OCR lists are
    /// empty.
    Future<void> pumpProviders(
      WidgetTester tester,
      Locale locale,
      List<DateTime> loads,
    ) async {
      _window(tester, const Size(390, 844));
      tester.platformDispatcher.localesTestValue = [locale];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      FlutterSecureStorage.setMockInitialValues({});
      final db = await returningUserDatabase();
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
          speechCatalogProvider.overrideWith((ref) async => []),
          ocrCatalogProvider.overrideWith((ref) async => []),
          unusedSpeechModelsProvider.overrideWith((ref) {
            loads.add(tester.binding.clock.now());
            return Future.error('offline');
          }),
        ],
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
      await tester.pumpAndSettle();
    }

    /// Pumps until [seconds] after the first load.
    Future<void> pumpTo(WidgetTester tester, DateTime first, double seconds) {
      final at = first.add(Duration(milliseconds: (seconds * 1000).round()));
      return tester.pump(at.difference(tester.binding.clock.now()));
    }

    for (final locale in [_en, _zh]) {
      testWidgets('the Unused models\' failure shows 1 s after the first load '
          'and still at 40 s, while the retries go on '
          '(${locale.languageCode})', (tester) async {
        final loads = <DateTime>[];
        await pumpProviders(tester, locale, loads);
        final l10n = lookupAppLocalizations(locale);
        // The Read-aloud heading just above the section, which section
        // labels draw in capitals.
        final heading = find.text(l10n.settingsVoiceReadAloudTts.toUpperCase());
        await tester.scrollUntilVisible(
          heading,
          100,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.ensureVisible(heading);
        await tester.pumpAndSettle();
        expect(loads, isNotEmpty);
        final first = loads.first;
        final message = find.text(l10n.modelCatalogLoadFailed);

        await pumpTo(tester, first, 1);
        // Before: nothing until the last retry, at 38.2 s.
        expect(message, findsOneWidget, reason: 'at 1 s');
        expect(
          tester.getRect(message).top,
          greaterThan(tester.getRect(heading).bottom),
          reason: 'under the Read-aloud heading',
        );
        expect(
          tester.getRect(message).bottom,
          lessThanOrEqualTo(844 - 24),
          reason: 'on screen',
        );
        expect(loads.length, greaterThan(1), reason: 'retrying by 1 s');

        await pumpTo(tester, first, 40);
        expect(message, findsOneWidget, reason: 'at 40 s');
        // Riverpod's default: the first load and 10 retries, the last at
        // 38.2 s.
        expect(loads.length, 11, reason: 'the retries went on');
        expect(
          loads.last.difference(first).inMilliseconds,
          closeTo(38200, 100),
        );
      });
    }
  });

  group('XC-52.5', () {
    test('the Edit {country} sheet\'s Chinese title and Add city button part '
        'the name from the words around it; English unchanged', () {
      final zh = lookupAppLocalizations(_zh);
      // Before: 编辑France and 向France添加城市.
      expect(zh.weatherEditCountry('France'), '编辑 France');
      expect(zh.weatherAddCityToCountry('France'), '向 France 添加城市');
      expect(zh.weatherEditCountry('United Kingdom'), '编辑 United Kingdom');
      expect(
        zh.weatherAddCityToCountry('United Kingdom'),
        '向 United Kingdom 添加城市',
      );
      final en = lookupAppLocalizations(_en);
      expect(en.weatherEditCountry('France'), 'Edit France');
      expect(en.weatherAddCityToCountry('France'), 'Add city to France');
    });
  });
}
