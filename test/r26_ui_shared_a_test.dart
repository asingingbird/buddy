import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/agent_avatar.dart';
import 'package:buddy/features/agents/agent_bar_button.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/dictionary/widgets/explore_panel.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/compact_tab.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/confirm_destructive_dialog.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Answers every prompt with the same short reply.
class _Llm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    yield const TextDelta('Noted.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A drawing whose one card has [count] versions.
class _VersionedDraw extends DrawController {
  _VersionedDraw(this.count);
  final int count;

  @override
  DrawState build() {
    final versions = [
      for (var i = 0; i < count; i++)
        DrawAttempt(
          id: 'a1',
          request: ImageRequest(modelRef: 'p1/m2', prompt: 'A lighthouse $i'),
          candidates: [
            DrawCandidate(fileId: 'f$i', mime: 'image/png', index: 0),
          ],
        ),
    ];
    return DrawState(
      attempts: [
        versions.last.copyWith(versions: versions, selectedVersion: count - 1),
      ],
    );
  }
}

const _en = Locale('en');
const _zh = Locale('zh');

AppLocalizations _l10n(Locale locale) => lookupAppLocalizations(locale);

/// The tenth review's shared cards XC-47, XC-49, XC-45.20, REG-247.8,
/// REG-247.9 and REG-247.23 (owner, 2026-11-11, recommended options; XC-46
/// is in r26_ui_shared_a_side_test.dart).
///
/// The real app and shell where the shell matters; the fonts a phone draws
/// with, Roboto and Noto Sans CJK SC (support/real_fonts.dart).
void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  /// The app (real router and shell) in a [size] window with system bars
  /// [padding], at OS text [scale] and Buddy's Text size [textSize], in
  /// [locale], with one chat model unless [models] is false.
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    required Size size,
    double scale = 1,
    double? textSize,
    Locale locale = _en,
    bool models = true,
    FakeViewPadding padding = const FakeViewPadding(top: 24),
    List<Object> overrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = padding;
    tester.view.viewPadding = padding;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues(models ? {'k1': 'sk-test'} : {});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    if (models) {
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'Test',
          kind: ProviderKind.openai,
          baseUrl: 'https://example.test',
          extraHeaders: {},
          keyRef: 'k1',
          enabled: true,
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-test',
          displayName: 'GPT Test',
          caps: ent.ModelCapabilities(
            acceptsReasoningEffort: true,
            tools: true,
          ),
          tagIds: [],
        ),
      );
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(_Llm()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    if (textSize != null) {
      await tester.runAsync(
        () => container.read(uiTextSizeProvider.notifier).set(textSize),
      );
      await tester.pumpAndSettle();
    }
    return container;
  }

  Future<void> go(WidgetTester tester, ProviderContainer c, String to) async {
    c.read(routerProvider).go(to);
    await tester.pumpAndSettle();
  }

  /// Scrolls the top page until [finder] is built and on screen.
  Future<void> reveal(WidgetTester tester, Finder finder) async {
    await tester.scrollUntilVisible(
      finder,
      100,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.pumpAndSettle();
  }

  /// [paragraph]'s lines, top to bottom: each line's text and the global box
  /// of its characters other than spaces (a line's trailing space, which
  /// centring leaves out, is left out too).
  List<({String text, Rect box})> lines(RenderParagraph paragraph) {
    final text = paragraph.text.toPlainText();
    final rows =
        <({double top, double bottom, StringBuffer text, Rect? ink})>[];
    for (var i = 0; i < text.length; i++) {
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: i, extentOffset: i + 1),
      );
      if (boxes.isEmpty) continue;
      final box = boxes.first.toRect();
      final row = rows.indexWhere(
        (r) => box.center.dy > r.top && box.center.dy < r.bottom,
      );
      final ink = text[i].trim().isEmpty ? null : box;
      if (row < 0) {
        rows.add((
          top: box.top,
          bottom: box.bottom,
          text: StringBuffer(text[i]),
          ink: ink,
        ));
      } else {
        final r = rows[row];
        r.text.write(text[i]);
        if (ink != null) {
          rows[row] = (
            top: r.top,
            bottom: r.bottom,
            text: r.text,
            ink: r.ink?.expandToInclude(ink) ?? ink,
          );
        }
      }
    }
    rows.sort((a, b) => a.top.compareTo(b.top));
    return [
      for (final r in rows)
        if (r.ink case final ink?)
          (
            text: r.text.toString().trim(),
            box: Rect.fromPoints(
              paragraph.localToGlobal(ink.topLeft),
              paragraph.localToGlobal(ink.bottomRight),
            ),
          ),
    ];
  }

  /// [text] takes at least [minLines] lines, and each of them is centred on
  /// [centre].
  void expectCentredLines(
    WidgetTester tester,
    Finder text,
    double centre, {
    String? reason,
    int minLines = 2,
  }) {
    final all = lines(tester.renderObject<RenderParagraph>(text));
    expect(all.length, greaterThanOrEqualTo(minLines), reason: '$reason');
    for (final line in all) {
      expect(
        line.box.center.dx,
        moreOrLessEquals(centre, epsilon: 1.5),
        reason: '$reason: "${line.text}" ${line.box} not centred on $centre',
      );
    }
  }

  // ---------------------------------------------------------------- XC-47

  for (final locale in [_en, _zh]) {
    testWidgets('XC-47: Discard partial download\'s wrapped lines are centred '
        'in the red pill at 320 px, OS text ×2 (${locale.languageCode})', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => confirmDiscardPartialDownload(
                  context,
                  'Whisper Large v3 Turbo',
                ),
                child: const Text('open'),
              ),
            ),
          ),
          locale: locale,
          theme: l10nTheme(themeSize: UiTextSizeNotifier.defaultSize),
          scaffold: true,
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      final label = find.text(_l10n(locale).modelActionDiscard);
      final pill = tester.getRect(
        find.ancestor(of: label, matching: find.byType(FilledButton)),
      );
      // Before: every line from the pill's left padding (12.1 | 77.1 …), the
      // first and last letters out on the rounded ends.
      expectCentredLines(tester, label, pill.center.dx, reason: 'Discard');
    });

    testWidgets('XC-47: the Enter key\'s Send message keeps its word whole, '
        'centred, 4 px clear of the border at OS text ×2 '
        '(${locale.languageCode})', (tester) async {
      final c = await pumpApp(
        tester,
        size: const Size(320, 640),
        scale: 2,
        locale: locale,
      );
      await go(tester, c, '/settings/general');
      final l10n = _l10n(locale);
      final send = find.descendant(
        of: find.byType(SegmentedButton<bool>),
        matching: find.text(l10n.chatSendKeyActionSend),
      );
      await reveal(tester, send);
      // The segment as drawn: its Material, inside the tap target.
      final segment = tester.getRect(
        find
            .descendant(
              of: find
                  .ancestor(of: send, matching: find.byType(TextButton))
                  .first,
              matching: find.byType(Material),
            )
            .first,
      );
      final drawn = lines(tester.renderObject<RenderParagraph>(send));
      if (locale == _en) {
        // Before: "Send / messag / e".
        expect([for (final l in drawn) l.text], ['Send', 'message']);
      }
      expectCentredLines(tester, send, segment.center.dx, reason: 'Send');
      // Before: the lines ran from the segment's top border to its bottom.
      expect(drawn.first.box.top - segment.top, greaterThanOrEqualTo(4));
      expect(segment.bottom - drawn.last.box.bottom, greaterThanOrEqualTo(4));
    });
  }

  testWidgets('XC-47: Chat with no provider centres Providers & models\' '
      'wrapped lines in its pill at 320 px, OS text ×2', (tester) async {
    await pumpApp(tester, size: const Size(320, 640), scale: 2, models: false);
    final button = find.byType(ModelSetupButton);
    await reveal(tester, button);
    final label = find.descendant(
      of: button,
      matching: find.text(_l10n(_en).providerTitle),
    );
    final pill = tester.getRect(
      find.descendant(of: button, matching: find.byType(Material)).first,
    );
    // Before: 12.1 | 91.8 and 12.1 | 150.6.
    expectCentredLines(tester, label, pill.center.dx, reason: 'setup');
  });

  testWidgets('XC-47: Choose backup file… centres its wrapped lines at '
      '320 px, OS text ×2', (tester) async {
    final c = await pumpApp(tester, size: const Size(320, 640), scale: 2);
    await go(tester, c, '/settings/backup');
    final label = find.text(_l10n(_en).backupChooseFile);
    await reveal(tester, label);
    final button = tester.getRect(
      find.ancestor(of: label, matching: find.byType(OutlinedButton)),
    );
    // Before: 24.1 | 113.1 and 24.1 | 57.3.
    expectCentredLines(tester, label, button.center.dx, reason: 'backup');
  });

  // ---------------------------------------------------------------- XC-49

  for (final locale in [_en, _zh]) {
    testWidgets('XC-49: Lookup\'s hint centres its wrapped lines at 320 px, '
        'OS text ×2 (${locale.languageCode})', (tester) async {
      final c = await pumpApp(
        tester,
        size: const Size(320, 640),
        scale: 2,
        locale: locale,
      );
      await go(tester, c, '/tools/dictionary');
      final hint = find.text(_l10n(locale).dictionaryExploreHint);
      await reveal(tester, hint);
      // Before: "Type a word to / explore." from the left (0.1 | 59.9 …).
      expectCentredLines(
        tester,
        hint,
        tester.getRect(find.byType(ExplorePanel)).center.dx,
        reason: 'Lookup',
      );
    });
  }

  testWidgets('XC-49: Notifications\' empty title is "No / notifications", '
      'its lines starting with the line under it, at 320 px, OS text ×2, '
      'Text size 20', (tester) async {
    final c = await pumpApp(
      tester,
      size: const Size(320, 640),
      scale: 2,
      textSize: UiTextSizeNotifier.maxSize,
    );
    await go(tester, c, '/settings/notifications');
    final title = find.text(_l10n(_en).notificationsEmpty);
    await reveal(tester, title);
    final drawn = lines(tester.renderObject<RenderParagraph>(title));
    // Before: "No / notification / s".
    expect([for (final l in drawn) l.text], ['No', 'notifications']);
    // The empty card is a row since NOTIF-2 A (owner, 2026-11-13): a badge,
    // then the title over its detail line, both from one edge. Before
    // XC-49's fix the wrapped lines of a centred title fell to the left of
    // its centre; here every line starts where the detail's lines do.
    final detail = lines(
      tester.renderObject<RenderParagraph>(
        find.text(_l10n(_en).notificationsEmptyDetail),
      ),
    );
    for (final line in [...drawn, ...detail]) {
      expect(line.box.left, closeTo(detail.first.box.left, 0.5));
    }
  });

  testWidgets('XC-49: the on-device speech list\'s failure centres its lines '
      'at 320 px, OS text ×2', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        // The headings, Unused models and Cloud speech stay with the
        // failure (SET-38.1), so the section scrolls at OS text ×2.
        const SingleChildScrollView(
          padding: EdgeInsets.all(24),
          child: VoiceModelsSection(
            catalog: AsyncValue.error('offline', StackTrace.empty),
          ),
        ),
        theme: l10nTheme(themeSize: UiTextSizeNotifier.defaultSize),
        scaffold: true,
      ),
    );
    await tester.pump();
    // Before: three lines from the left (0.1 | 80.8 …). One failure line
    // under each voice heading since SET-38.1.
    final failure = find.text(_l10n(_en).modelCatalogLoadFailed);
    expect(failure, findsNWidgets(2));
    for (final (reason, line) in [
      ('Voice input', failure.first),
      ('Read-aloud', failure.last),
    ]) {
      expectCentredLines(tester, line, 160, reason: reason);
    }
  });

  for (final (size, scale, wraps) in [
    (const Size(320, 640), 2.0, true),
    (const Size(1024, 768), 1.0, false),
  ]) {
    testWidgets('XC-49: a Workshop session whose model was removed centres '
        'its pick-a-model note (${size.width.toInt()} px, OS text ×$scale)', (
      tester,
    ) async {
      final c = await pumpApp(tester, size: size, scale: scale);
      await tester.runAsync(() async {
        await c
            .read(agentsProvider.notifier)
            .save(
              const Agent(
                id: 'a1',
                name: 'Researcher',
                surface: AgentSurface.chat,
              ),
            );
        final sessions = c.read(sessionRepoProvider);
        await sessions.upsertSession(
          const SessionRow(
            id: 'w1',
            kind: SessionKind.workshop,
            title: 'S',
            defaultModelRef: 'p1/gone',
            target: '{"type":"agent","id":"a1"}',
            createdAt: 1,
            updatedAt: 1,
          ),
        );
      });
      await go(tester, c, '/settings/agents');
      Navigator.of(tester.element(find.byType(Scaffold).last)).push(
        MaterialPageRoute<void>(
          builder: (_) => const WorkshopScreen(sessionId: 'w1'),
        ),
      );
      await tester.pumpAndSettle();
      final note = find.text(_l10n(_en).workshopPickModel);
      // Before: from the left on the phone (16.1 | 23.0 …), centred only on
      // one line in a wide window.
      expectCentredLines(
        tester,
        note,
        tester.getRect(note).center.dx,
        reason: 'Workshop note',
        minLines: wraps ? 2 : 1,
      );
    });
  }

  // -------------------------------------------------------------- XC-45.20

  /// Every tab label of the bar is whole, inside its tab: drawn smaller where
  /// it is wider than the tab, never cut at its end.
  void expectWholeTabLabels(WidgetTester tester, List<String> labels) {
    for (final label in labels) {
      final text = find.descendant(
        of: find.byType(TabBar),
        matching: find.text(label),
      );
      final paragraph = tester.renderObject<RenderParagraph>(text);
      // Before: 智能体 laid out 120.3 px wide in a 77.3 px box, its 体 cut.
      expect(
        paragraph.textSize.width,
        lessThanOrEqualTo(paragraph.size.width + 0.01),
        reason: '$label: cut at its end',
      );
      expect(paragraph.didExceedMaxLines, isFalse, reason: label);
      final tab = tester.getRect(
        find.ancestor(of: text, matching: find.byType(Tab)),
      );
      final drawn = tester.getRect(text);
      expect(drawn.left, greaterThanOrEqualTo(tab.left - 0.01), reason: label);
      expect(drawn.right, lessThanOrEqualTo(tab.right + 0.01), reason: label);
    }
  }

  // The Agents page's tabs, where 智能体 was cut, are gone (owner, 2026-11-14:
  // Agents, Skills and the Workshop each on their own); a bar of compact tabs
  // still draws those Chinese words whole.
  testWidgets('XC-45.20: Chinese compact tabs are drawn smaller, whole, at '
      '360 px, OS text ×2, Text size 20', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final l10n = _l10n(_zh);
    final labels = [
      l10n.agentsTabAgents,
      l10n.agentsTabSkills,
      l10n.agentsTabWorkshop,
    ];
    // The Agents page's bar as it was: 38 px tabs, 16 px in from each side.
    await tester.pumpWidget(
      l10nHost(
        DefaultTabController(
          length: labels.length,
          child: Builder(
            builder: (context) => Align(
              alignment: Alignment.topCenter,
              child: TabBar(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                tabs: compactTabs(context, height: 38, labels: labels),
              ),
            ),
          ),
        ),
        locale: _zh,
        theme: l10nTheme(themeSize: UiTextSizeNotifier.maxSize),
        scaffold: true,
      ),
    );
    expectWholeTabLabels(tester, labels);
  });

  for (final (locale, labels) in [
    (_zh, ['语音识别（12）', '语音合成（128）']),
    (_en, ['STT (12)', 'TTS (128)']),
  ]) {
    testWidgets('XC-45.20: a tab label with a count keeps its count, drawn '
        'smaller, at 360 px, OS text ×2, Text size 20 '
        '(${locale.languageCode})', (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      // The speech Browse sheet's bar: its labels, 32 px tabs and padding.
      await tester.pumpWidget(
        l10nHost(
          DefaultTabController(
            length: 2,
            child: Builder(
              builder: (context) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: TabBar(
                    tabs: compactTabs(context, height: 32, labels: labels),
                  ),
                ),
              ),
            ),
          ),
          locale: locale,
          theme: l10nTheme(themeSize: UiTextSizeNotifier.maxSize),
          scaffold: true,
        ),
      );
      expectWholeTabLabels(tester, labels);
    });
  }

  // ------------------------------------------------------------- REG-247.8

  /// The pager's ‹ and › targets under [page].
  ({Rect prev, Rect next}) pager(WidgetTester tester, Finder page) => (
    prev: tester.getRect(
      find.descendant(
        of: page,
        matching: find.widgetWithIcon(IconButton, AppIcons.navPrev),
      ),
    ),
    next: tester.getRect(
      find.descendant(
        of: page,
        matching: find.widgetWithIcon(IconButton, AppIcons.navNext),
      ),
    ),
  );

  testWidgets('REG-247.8: on a 390 px phone a reply\'s version pager takes its '
      'own line under the actions, at the right', (tester) async {
    await pumpApp(tester, size: const Size(390, 844));
    final field = find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, 'Hello');
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(_l10n(_en).actionSend));
    await tester.pumpAndSettle();
    final retry = find.descendant(
      of: find.byType(ChatScreen),
      matching: find.byIcon(AppIcons.retry),
    );
    await tester.tap(retry.last);
    await tester.pumpAndSettle();
    final arrows = pager(tester, find.byType(ChatScreen));
    // The reply's actions, Retry among them.
    final copy = tester.getRect(retry.last);
    // Under the actions, on a line of its own…
    expect(arrows.prev.top, greaterThanOrEqualTo(copy.bottom - 0.01));
    // …at the right, as on one line: › 26 px from the edge, its target at
    // the page's 16 px edge. Before: its ‹ at x 26, under the first action.
    expect(arrows.next.right, moreOrLessEquals(390 - 16, epsilon: 0.5));
    expect(arrows.prev.left, greaterThan(390 / 2));
  });

  for (final (width, oneLine) in [(320.0, false), (390.0, true)]) {
    testWidgets('REG-247.8: Draw\'s pager at ${width.toInt()} px sits at the '
        'right, ${oneLine ? 'beside' : 'under'} Retry, Share and Report', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          drawControllerProvider.overrideWith(() => _VersionedDraw(3)),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const DrawScreen(),
          theme: l10nTheme(themeSize: UiTextSizeNotifier.defaultSize),
        ),
      );
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 200));
      final page = find.byType(DrawScreen);
      final arrows = pager(tester, page);
      final retry = tester.getRect(
        find.descendant(of: page, matching: find.byIcon(AppIcons.retry)),
      );
      // The › target at the page's 16 px edge, the arrow 26 px from it, as
      // on one line. Before at 320: ‹ at x 26, under Retry.
      expect(arrows.next.right, moreOrLessEquals(width - 16, epsilon: 0.5));
      // The actions stay on one line: Report beside Retry.
      final report = tester.getRect(
        find.descendant(of: page, matching: find.byIcon(AppIcons.report)),
      );
      expect(report.center.dy, moreOrLessEquals(retry.center.dy, epsilon: 1));
      if (oneLine) {
        expect(
          arrows.next.center.dy,
          moreOrLessEquals(retry.center.dy, epsilon: 1),
        );
      } else {
        // On a line of its own: its arrows below Retry's.
        expect(arrows.prev.center.dy, greaterThan(retry.bottom));
      }
    });
  }

  // ------------------------------------------------------------- REG-247.9

  group('REG-247.9: Chat\'s options panel keeps its icons in one 24 px '
      'column', () {
    late AppDatabase db;
    late ProviderContainer c;

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      final repo = ProviderRepo(db);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'OpenAI',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://api.openai.com',
          keyRef: 'k1',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'gpt-4o',
          displayName: 'GPT-4o',
          caps: ent.ModelCapabilities(
            acceptsTemperature: true,
            acceptsReasoningEffort: true,
          ),
        ),
      );
      await c.read(providersControllerProvider.future);
      c.read(chatControllerProvider.notifier).setModel('p1/m1');
      await c
          .read(agentsProvider.notifier)
          .save(
            const Agent(
              id: 'a1',
              name: 'Translator',
              surface: AgentSurface.chat,
            ),
          );
    });

    tearDown(() async {
      c.dispose();
      await db.close();
    });

    Future<void> openPanel(WidgetTester tester) async {
      const size = Size(1200, 1600);
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          const ChatScreen(),
          theme: l10nTheme(themeSize: UiTextSizeNotifier.defaultSize),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(CapabilityBar));
      await tester.pumpAndSettle();
    }

    double centre(WidgetTester tester, IconData icon) =>
        tester.getRect(find.byIcon(icon).last).center.dx;

    testWidgets('No agent, Reasoning effort and Temperature on the switches\' '
        'column; the effort value on its card\'s centre', (tester) async {
      await openPanel(tester);
      final column = centre(tester, AppIcons.showReasoning);
      // Before: 2-3 px left of it (61, 61, 60 against 63).
      for (final icon in [
        AppIcons.agentNone,
        AppIcons.reasoningEffort,
        AppIcons.temperature,
      ]) {
        expect(centre(tester, icon), moreOrLessEquals(column, epsilon: 0.01));
      }
      final effort = find.byType(PanelDropdown<ReasoningEffort?>);
      final card = tester.getRect(
        find.descendant(of: effort, matching: find.byType(SettingsCard)),
      );
      final value = lines(
        tester.renderObject<RenderParagraph>(
          find.descendant(of: effort, matching: find.byType(Text)),
        ),
      ).single;
      // Before: 2.0 px left of the card's centre.
      expect(
        value.box.center.dx,
        moreOrLessEquals(card.center.dx, epsilon: 0.6),
      );
    });

    testWidgets('an agent\'s picture is centred on the column and its name '
        'starts in line with the switch labels', (tester) async {
      c.read(chatControllerProvider.notifier).setAgent('a1');
      await openPanel(tester);
      final column = centre(tester, AppIcons.showReasoning);
      final avatar = tester.getRect(
        find.descendant(
          of: find.byType(AgentOptionRow),
          matching: find.byType(AgentAvatar),
        ),
      );
      // Before: 65 against 63; the name 95 against 91.
      expect(avatar.width, 28);
      expect(avatar.center.dx, moreOrLessEquals(column, epsilon: 0.01));
      expect(
        tester.getRect(find.text('Translator').last).left,
        moreOrLessEquals(
          tester.getRect(find.text(_l10n(_en).chatShowReasoning)).left,
          epsilon: 0.01,
        ),
      );
    });
  });

  // ------------------------------------------------------------ REG-247.23

  for (final size in [const Size(411, 914), const Size(360, 640)]) {
    testWidgets('REG-247.23: Chat\'s model picker keeps its height when a '
        'hardware keyboard\'s strip comes up (${size.width.toInt()}×'
        '${size.height.toInt()})', (tester) async {
      await pumpApp(
        tester,
        size: size,
        padding: const FakeViewPadding(top: 24, bottom: 24),
      );
      await tester.tap(find.byType(ScrollableModelBar).first);
      await tester.pumpAndSettle();
      final sheet = find.byType(AppPickerSheet);
      final before = tester.getRect(sheet);
      await tester.tap(
        find.descendant(of: sheet, matching: find.byType(TextField)),
      );
      await tester.pumpAndSettle();
      // Gboard with a hardware keyboard: a 48 dp strip, the gesture bar's
      // padding given way to it.
      tester.view.viewInsets = const FakeViewPadding(bottom: 48);
      tester.view.padding = const FakeViewPadding(top: 24);
      await tester.pumpAndSettle();
      // Before: 76 px taller (488.9 → 564.9 at 411×914), its top 52 px up.
      expect(
        tester.getRect(sheet).height,
        moreOrLessEquals(before.height, epsilon: 0.01),
      );
    });
  }
}
