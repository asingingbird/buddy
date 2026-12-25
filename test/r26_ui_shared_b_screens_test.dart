// The owner's tenth-review UI cards seen in the real screens, built with
// their recommended options (owner, 2026-11-11, "the rest just use your
// recommanded options"): XC-50.1 (the Workshop's prompt bubbles take
// Chat's padding), XC-50.5 (Chat's notes keep the box's edges),
// XC-50.13 and XC-50.15 (History's buttons name their row; its messages keep
// 32 px sides and whole words), XC-50.14 (Lookup's hint wraps), XC-50.19
// (Chinese save errors without a space between sentences) and XC-50.21 (OCR
// keeps words whole). The fonts a phone draws with, Roboto and Noto Sans CJK
// SC (support/real_fonts.dart), so sizes are real.
import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_editor_screen.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/explore_panel_controller.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_history_controller.dart';
import 'package:buddy/features/draw/draw_history_drawer.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/models/ocr_readiness_notice.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/sessions/history_drawer.dart';
import 'package:buddy/features/sessions/sessions_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_checker.dart';
import 'package:buddy/services/agents/agent_loader.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:buddy/ui/widgets/quiet_notice.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart' show CallHarness;
import 'support/l10n_host.dart';
import 'support/ocr_tool_state.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

const _provider = ent.Provider(
  id: 'p1',
  name: 'P',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://example.com',
  keyRef: 'k',
);

const _model = ent.Model(
  id: 'm1',
  providerId: 'p1',
  apiName: 'm1',
  displayName: 'Cloud Model',
  caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
);

/// Each Workshop turn answers only as the test says; nothing is sent.
class _HeldLlm extends Fake implements LlmService {
  final turns = <StreamController<LlmStreamEvent>>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    final turn = StreamController<LlmStreamEvent>();
    turns.add(turn);
    return turn.stream;
  }
}

/// History's sessions: one titled, one untitled.
class _Sessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => const [
    SessionRow(id: 'a', title: 'Spanish verbs', createdAt: 1, updatedAt: 2),
    SessionRow(id: 'b', title: '', createdAt: 1, updatedAt: 1),
  ];
}

class _NoSessions extends SessionsController {
  @override
  Future<List<SessionRow>> build() async => const [];
}

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState();
  @override
  String get currentSessionId => 'none';
}

class _Drawings extends DrawHistoryController {
  _Drawings(this.entries);
  final List<DrawSessionEntry> entries;
  @override
  Future<List<DrawSessionEntry>> build() async => entries;
}

class _Canvas extends DrawController {
  @override
  String get currentSessionId => 'none';
  @override
  DrawState build() => const DrawState();
}

/// Saving an agent is refused for two reasons, as the loader refuses one
/// whose name and description are too long.
class _RefusingAgents extends AgentsNotifier {
  @override
  Future<List<Agent>> build() async => const [];
  @override
  Future<void> save(
    Agent agent, {
    RevisionSource source = RevisionSource.manual,
    String note = '',
  }) async => throw const AgentLoadException([
    CheckIssue('agent.name', 'At most 60 characters.'),
    CheckIssue('agent.description', 'At most 160 characters.'),
  ]);
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async =>
      const ProvidersState(providers: [_provider], models: [_model]);
}

class _Lookup extends DictionaryModelNotifier {
  @override
  String? build() => 'p1/m1';
}

class _NoSentence extends DailySentenceController {
  @override
  Future<DailySentence?> build() async => null;
}

class _Vision extends OcrVisionModelNotifier {
  @override
  String? build() => 'p1/m1';
}

class _VisionEngine extends OcrEngineNotifier {
  @override
  OcrEngineKind build() {
    ready = Future.value();
    return OcrEngineKind.vision;
  }
}

/// OCR with a picture read into text.
class _OcrWithPicture extends OcrToolController {
  @override
  OcrToolState build() => ocrToolStateOf(
    imageBytes: Uint8List.fromList(
      img.encodePng(
        img.Image(width: 400, height: 300)..clear(img.ColorRgb8(40, 90, 160)),
      ),
    ),
    phase: OcrPhase.done,
    blocks: const [
      ['Hello'],
    ],
  );
}

void main() {
  setUpAll(loadRealFonts);

  const statusBar = 24.0;

  /// A [size] window under Android's status bar, at OS text [scale].
  void window(WidgetTester tester, Size size, {double scale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewPadding = const FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// [text]'s glyph run from [start] to [end] lies on one line.
  bool oneLine(WidgetTester tester, Finder text, int start, int end) {
    final paragraph = tester.renderObject<RenderParagraph>(text);
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: end),
    );
    return {for (final box in boxes) box.top.round()}.length == 1;
  }

  /// How far [text] sits inside the bubble around it: left and top.
  (double, double) bubbleInset(WidgetTester tester, Finder text) {
    final bubble = tester.getRect(
      find.ancestor(of: text, matching: find.byType(MessageBubble)).first,
    );
    final rect = tester.getRect(text);
    return (rect.left - bubble.left, rect.top - bubble.top);
  }

  group('XC-50.1: the Workshop\'s prompt bubbles take Chat\'s padding', () {
    late AppDatabase db;
    late ProviderContainer c;
    late _HeldLlm llm;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      llm = _HeldLlm();
      c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          llmServiceProvider.overrideWithValue(llm),
        ],
      );
      final repo = c.read(providerRepoProvider);
      await repo.upsertProvider(_provider);
      await repo.upsertModel(_model);
    });

    tearDown(() async {
      for (final turn in llm.turns) {
        if (!turn.isClosed) unawaited(turn.close());
      }
      c.dispose();
      await db.close();
    });

    testWidgets('the Workshop at 390 px: 16 px sides', (tester) async {
      window(tester, const Size(390, 844));
      await tester.runAsync(() async {
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 'w1',
            kind: SessionKind.workshop,
            title: 'Coach',
            defaultModelRef: 'p1/m1',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
        for (final (i, role, text) in const [
          (1, Role.user, 'Keep the follow-up questions short.'),
          (2, Role.assistant, 'Done: each follow-up stays on the topic.'),
        ]) {
          await sessions.insertMessage(
            StoredMessage(
              id: 'w1_$i',
              sessionId: 'w1',
              createdAt: i,
              message: Message(role: role, parts: [TextPart(text)]),
            ),
          );
        }
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const WorkshopScreen(sessionId: 'w1'),
          theme: AppTheme.light(),
        ),
      );
      await tester.pumpAndSettle();
      final (left, _) = bubbleInset(
        tester,
        find
            .textContaining(
              'Keep the follow-up questions short.',
              findRichText: true,
            )
            .first,
      );
      expect(left, moreOrLessEquals(16, epsilon: 0.5));
    });
  });

  group('XC-50.5: Chat\'s Incognito note keeps the message box\'s edges', () {
    for (final (locale, size) in const [
      (Locale('en'), Size(390, 844)),
      (Locale('zh'), Size(320, 640)),
    ]) {
      testWidgets('${locale.languageCode} ${size.width.toInt()} px ×2: '
          'wrapped, 8 px in from each side, its lines centred', (tester) async {
        window(tester, size, scale: 2);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          c.dispose();
          await tester.runAsync(db.close);
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const ChatScreen(),
            locale: locale,
            theme: AppTheme.light(),
          ),
        );
        await tester.pumpAndSettle();
        c.read(chatControllerProvider.notifier).setIncognito(true);
        await tester.pumpAndSettle();
        final note = find.byType(QuietNotice);
        final rect = tester.getRect(note);
        final text = find.descendant(
          of: note,
          matching: find.text(
            lookupAppLocalizations(locale).chatIncognitoBanner,
          ),
        );
        final paragraph = tester.renderObject<RenderParagraph>(text);
        final line = paragraph.getFullHeightForCaret(
          const TextPosition(offset: 0),
        );
        expect(
          paragraph.size.height,
          greaterThan(line * 1.5),
          reason: 'the note wraps here',
        );
        expect(rect.left, moreOrLessEquals(8, epsilon: 0.5));
        expect(rect.right, moreOrLessEquals(size.width - 8, epsilon: 0.5));
        // Every line's glyphs sit on the paragraph's centre (the space a
        // line ends at is not drawn).
        final plain = paragraph.text.toPlainText();
        final rows = <int, (double, double)>{};
        for (var i = 0; i < plain.length; i++) {
          if (plain[i].trim().isEmpty) continue;
          for (final box in paragraph.getBoxesForSelection(
            TextSelection(baseOffset: i, extentOffset: i + 1),
          )) {
            final row = ((box.top + box.bottom) / 2 / line).floor();
            final (left, right) = rows[row] ?? (box.left, box.right);
            rows[row] = (
              left < box.left ? left : box.left,
              right > box.right ? right : box.right,
            );
          }
        }
        expect(rows.length, greaterThan(1));
        for (final (left, right) in rows.values) {
          expect(
            (left + right) / 2,
            moreOrLessEquals(paragraph.size.width / 2, epsilon: 1),
            reason: 'a line centred like the one-line pill',
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('XC-50.13: History\'s Open, Rename and Delete name their row', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final words = {
        'en': ('Open ', 'Rename ', 'Delete ', 'Untitled'),
        'zh': ('打开 ', '重命名 ', '删除 ', '未命名'),
      }[locale.languageCode]!;
      final (open, rename, delete, untitled) = words;

      testWidgets('Chat, ${locale.languageCode}', (tester) async {
        window(tester, const Size(390, 844));
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            chatControllerProvider.overrideWith(_Chat.new),
            sessionsControllerProvider.overrideWith(_Sessions.new),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          c.dispose();
          await tester.runAsync(db.close);
        });
        await c.read(sessionsControllerProvider.future);
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const Scaffold(body: HistoryDrawer()),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        expect(lookupAppLocalizations(locale).commonUntitled, untitled);
        for (final title in ['Spanish verbs', untitled]) {
          for (final verb in [open, rename, delete]) {
            expect(findTooltip('$verb$title'), findsOneWidget);
          }
        }
      });

      testWidgets('Draw, ${locale.languageCode}', (tester) async {
        window(tester, const Size(390, 844));
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            drawControllerProvider.overrideWith(_Canvas.new),
            drawHistoryProvider.overrideWith(
              () => _Drawings(const [
                DrawSessionEntry(
                  sessionId: 'a',
                  title: 'Spanish verbs',
                  imageCount: 1,
                  updatedAt: 2,
                  thumbnailId: '',
                ),
                DrawSessionEntry(
                  sessionId: 'b',
                  title: '',
                  imageCount: 1,
                  updatedAt: 1,
                  thumbnailId: '',
                ),
              ]),
            ),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          c.dispose();
          await tester.runAsync(db.close);
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const Scaffold(body: DrawHistoryDrawer()),
            locale: locale,
          ),
        );
        await tester.pumpAndSettle();
        for (final title in ['Spanish verbs', untitled]) {
          for (final verb in [rename, delete]) {
            expect(findTooltip('$verb$title'), findsOneWidget);
          }
        }
      });

      testWidgets('Call, ${locale.languageCode}', (tester) async {
        window(tester, const Size(390, 844));
        late CallRepo repo;
        final h = CallHarness(callRepoFactory: (db) => repo = CallRepo(db));
        await tester.runAsync(() async {
          await h.save('a');
          await repo.setTitle('a', 'Spanish verbs');
          // Opened on a saved call, as History leaves it, so no call starts.
          await h.ctl.loadSession('a');
        });
        await tester.pumpWidget(
          l10nProviderHost(
            h.container,
            const CallScreen(),
            locale: locale,
            scaffold: true,
          ),
        );
        await tester.pump();
        tester
            .state<ScaffoldState>(
              find
                  .descendant(
                    of: find.byType(CallScreen),
                    matching: find.byType(Scaffold),
                  )
                  .first,
            )
            .openDrawer();
        for (var i = 0; i < 50; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 50));
          if (find.text('Spanish verbs').evaluate().isNotEmpty) break;
        }
        await tester.pump(const Duration(milliseconds: 400));
        for (final verb in [open, rename, delete]) {
          expect(findTooltip('${verb}Spanish verbs'), findsOneWidget);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(h.dispose);
      });
    }
  });

  group('XC-50.15: History\'s message keeps 32 px sides and whole words', () {
    Future<void> pumpChat(WidgetTester tester, double textSize) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          chatControllerProvider.overrideWith(_Chat.new),
          sessionsControllerProvider.overrideWith(_NoSessions.new),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        c.dispose();
        await tester.runAsync(db.close);
      });
      await c.read(sessionsControllerProvider.future);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const Scaffold(drawer: HistoryDrawer(), body: SizedBox()),
          theme: AppTheme.light(themeSize: textSize),
        ),
      );
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();
    }

    Future<void> pumpDraw(WidgetTester tester, double textSize) async {
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(_Canvas.new),
          drawHistoryProvider.overrideWith(() => _Drawings(const [])),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        c.dispose();
        await tester.runAsync(db.close);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const Scaffold(drawer: DrawHistoryDrawer(), body: SizedBox()),
          theme: AppTheme.light(themeSize: textSize),
        ),
      );
      await tester.runAsync(
        () => c.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();
    }

    for (final (what, textSize, message, word) in const [
      ('Chat', 20.0, 'No conversations yet', 'conversations'),
      ('Chat', 14.0, 'No conversations yet', 'conversations'),
      ('Draw', 20.0, 'No drawings yet', 'drawings'),
    ]) {
      testWidgets('$what, 320 px ×2, Text size ${textSize.toInt()}: 32 px '
          'from each edge, centred, "$word" whole', (tester) async {
        window(tester, const Size(320, 640), scale: 2);
        await (what == 'Chat' ? pumpChat : pumpDraw)(tester, textSize);
        final drawer = tester.getRect(find.byType(Drawer));
        final text = find.text(message, findRichText: true).first;
        final paragraph = tester.renderObject<RenderParagraph>(text);
        final rect = tester.getRect(text);
        expect(rect.left - drawer.left, greaterThanOrEqualTo(32 - 0.5));
        expect(drawer.right - rect.right, greaterThanOrEqualTo(32 - 0.5));
        expect(paragraph.textAlign, TextAlign.center);
        final start = message.indexOf(word);
        expect(
          oneLine(tester, text, start, start + word.length),
          isTrue,
          reason: '"$word" is not split',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('XC-50.14: Lookup\'s search hint wraps between words', () {
    testWidgets('320 px ×2: "Word or" / "phrase", not cut', (tester) async {
      window(tester, const Size(320, 640), scale: 2);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(_Providers.new),
          dictionaryModelProvider.overrideWith(_Lookup.new),
          dailySentenceProvider.overrideWith(_NoSentence.new),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
        c.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() => c.read(providersControllerProvider.future));
      await tester.pumpWidget(
        l10nProviderHost(c, const DictionaryScreen(), theme: AppTheme.light()),
      );
      await tester.pumpAndSettle();
      final hint = lookupAppLocalizations(
        const Locale('en'),
      ).dictionaryInputHint;
      final paragraph = tester.renderObject<RenderParagraph>(
        find.text(hint).first,
      );
      expect(paragraph.didExceedMaxLines, isFalse, reason: 'not cut');
      final start = hint.indexOf('phrase');
      expect(
        oneLine(tester, find.text(hint).first, start, hint.length),
        isTrue,
      );
      expect(
        oneLine(tester, find.text(hint).first, 0, hint.length),
        isFalse,
        reason: 'two lines',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('XC-50.19: save errors join their sentences as the language does', () {
    for (final (locale, expected) in const [
      (Locale('zh'), '无法保存：名称：最多 60 个字符。描述：最多 160 个字符。'),
      (Locale('en'), null),
    ]) {
      testWidgets('the agent editor, ${locale.languageCode}', (tester) async {
        window(tester, const Size(390, 844));
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            agentsProvider.overrideWith(_RefusingAgents.new),
          ],
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 10));
          c.dispose();
          await tester.runAsync(db.close);
        });
        await tester.runAsync(() => c.read(agentRegistryProvider.future));
        await tester.pumpWidget(
          l10nProviderHost(c, const AgentEditorScreen(), locale: locale),
        );
        await tester.pumpAndSettle();
        final l10n = lookupAppLocalizations(locale);
        await tester.enterText(find.byType(TextField).first, 'Coach');
        await tester.pump();
        await tester.tap(find.text(l10n.actionSave).last);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        // The saved notice keeps the whole sentence; its toast may say the
        // short text (owner, 2026-11-13).
        final text = ProviderScope.containerOf(
          tester.element(find.byType(Scaffold).first),
        ).read(notificationServiceProvider).first.message;
        expect(text, startsWith(l10n.agentSaveFailed('')));
        if (expected != null) {
          expect(text, contains(expected));
          expect(text, isNot(contains('。 ')));
        } else {
          expect(text, contains('characters. '), reason: 'English unchanged');
        }
      });
    }
  });

  group('XC-50.21: OCR keeps words whole at the largest text', () {
    testWidgets('Detected text at 320 px ×2, Text size 20: the words whole', (
      tester,
    ) async {
      window(tester, const Size(320, 640), scale: 2);
      final db = AppDatabase(NativeDatabase.memory());
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(_Providers.new),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
          ocrServiceProvider.overrideWithValue(
            OcrService(resolveModel: () async => null),
          ),
          ocrVisionModelProvider.overrideWith(_Vision.new),
          ocrEngineProvider.overrideWith(_VisionEngine.new),
          ocrToolControllerProvider.overrideWith(_OcrWithPicture.new),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 2));
        c.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        await c.read(providersControllerProvider.future);
        await c.read(uiTextSizeProvider.notifier).set(20);
      });
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const OcrScreen(),
          theme: AppTheme.light(themeSize: 20),
        ),
      );
      await tester.pumpAndSettle();
      // The heading went with the history's cards (owner, 2026-11-23), and
      // Lines and Paragraphs with the text beside the picture (2026-11-24):
      // the text's sheet, opened from the card's bar, is titled with it.
      final label = lookupAppLocalizations(const Locale('en')).ocrDetectedText;
      await tester.tap(findTooltip(label));
      await tester.pumpAndSettle();
      final text = find
          .descendant(
            of: find.byKey(const ValueKey('ocr-detected-text-sheet')),
            matching: find.text(label, findRichText: true),
          )
          .first;
      expect(oneLine(tester, text, 0, 'Detected'.length), isTrue);
      expect(oneLine(tester, text, 'Detected '.length, label.length), isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the readiness message at 320 px ×2, Text size 20: '
        '"Downloading…" whole', (tester) async {
      window(tester, const Size(320, 640), scale: 2);
      final c = ProviderContainer();
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: OcrReadinessNotice(
              state: ModelReadinessState.preparing(),
              unsupportedMessage: '',
            ),
          ),
          theme: AppTheme.light(themeSize: 20),
          scaffold: true,
        ),
      );
      await tester.pump();
      const word = 'Downloading…';
      final text = find.textContaining(word, findRichText: true).first;
      final plain = (tester.widget(text) as RichText).text.toPlainText();
      final start = plain.indexOf(word);
      expect(start, isNonNegative);
      expect(oneLine(tester, text, start, start + word.length), isTrue);
    });
  });
}
