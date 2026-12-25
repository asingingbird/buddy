import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/message_bubble.dart';
import 'package:buddy/ui/widgets/round_check.dart';
import 'package:buddy/ui/widgets/searches_block.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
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

/// Answers by the prompt's first word: "search" runs two web searches over
/// two turns and reads one page, "fail" fails as an unreachable provider,
/// "cut" is cut off at the output limit; anything else is a short reply.
class _ScriptedLlm implements LlmService {
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest req, {
    LlmCancelToken? cancel,
  }) async* {
    final prompt = req.messages.lastWhere((m) => m.role == Role.user).text;
    await Future<void>.delayed(const Duration(milliseconds: 10));
    if (prompt.startsWith('search')) {
      yield const ToolRan(
        'web_search',
        query: 'Tokyo weather today',
        ok: true,
        engineId: 'brave',
        detail: '',
      );
      yield const ToolRan(
        'web_search',
        query: 'Tokyo weather tomorrow',
        ok: true,
        engineId: 'brave',
        detail: '',
        turn: 2,
      );
      yield const ToolRan(
        'web_fetch',
        query: 'Tokyo forecast',
        ok: true,
        engineId: '',
        detail: '',
        turn: 2,
      );
      yield const TextDelta('Sunny, 21 degrees, and clear tomorrow.');
      yield const StreamDone(FinishReason.stop);
    } else if (prompt.startsWith('fail')) {
      yield const StreamError(
        LlmError(
          LlmErrorKind.network,
          'Could not reach the provider. Check your connection and try '
          'again.',
        ),
      );
    } else if (prompt.startsWith('cut')) {
      yield const TextDelta('The first part of a longer answer that');
      yield const StreamDone(FinishReason.length);
    } else {
      yield const TextDelta('Noted.');
      yield const StreamDone(FinishReason.stop);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

enum _Models { none, chat, image }

const _en = Locale('en');
const _zh = Locale('zh');

AppLocalizations _l10n(Locale locale) => lookupAppLocalizations(locale);

/// The tenth review's Chat cards (owner, 2026-11-11, recommended options):
/// REG-247.1, CHAT-33.1 to CHAT-33.6, REG-247.22, REG-247.33, REG-247.37.
///
/// The real app and shell; the fonts a phone draws with, Roboto and Noto Sans
/// CJK SC (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  /// The app (real router and shell) in a [size] window under a 24 px status
  /// bar, at OS text [scale] and Buddy's Text size [textSize], in [locale],
  /// with [models]: none, one chat model (files allowed) or one image model.
  Future<ProviderContainer> pumpApp(
    WidgetTester tester, {
    required Size size,
    double scale = 1,
    double? textSize,
    Locale locale = _en,
    _Models models = _Models.chat,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues(
      models == _Models.none ? {} : {'k1': 'sk-test'},
    );
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    if (models != _Models.none) {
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
        models == _Models.chat
            ? const ent.Model(
                id: 'm1',
                providerId: 'p1',
                apiName: 'gpt-test',
                displayName: 'GPT Test',
                caps: ent.ModelCapabilities(vision: true, documents: true),
                tagIds: [],
              )
            : const ent.Model(
                id: 'm2',
                providerId: 'p1',
                apiName: 'gpt-image-1',
                displayName: 'GPT Image',
                caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
                tagIds: [],
              ),
      );
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        llmServiceProvider.overrideWithValue(_ScriptedLlm()),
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

  Future<void> send(WidgetTester tester, String text, Locale locale) async {
    final field = find.descendant(
      of: find.byType(ChatInputBar),
      matching: find.byType(TextField),
    );
    await tester.enterText(field, text);
    await tester.pumpAndSettle();
    final button = findTooltip(_l10n(locale).actionSend);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 15));
    }
    await tester.pumpAndSettle();
  }

  /// Chat's (or Draw's) top bar.
  Rect bar(WidgetTester tester, Type screen) => tester.getRect(
    find
        .descendant(of: find.byType(screen), matching: find.byType(AppBar))
        .first,
  );

  /// The global box of [paragraph]'s first line: every run on it, Latin and
  /// Chinese alike, as the line is as tall as its tallest run.
  Rect firstLine(RenderParagraph paragraph) {
    final boxes = paragraph
        .getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: paragraph.text.toPlainText().length,
          ),
        )
        .map((b) => b.toRect())
        .toList();
    final first = boxes.first;
    final line = boxes
        .where((b) => b.center.dy > first.top && b.center.dy < first.bottom)
        .reduce((a, b) => a.expandToInclude(b));
    return line.shift(paragraph.localToGlobal(Offset.zero));
  }

  /// How many lines [paragraph] draws: runs whose middles share a line count
  /// once, whatever font each is in.
  int lineCount(RenderParagraph paragraph) {
    final middles =
        paragraph
            .getBoxesForSelection(
              TextSelection(
                baseOffset: 0,
                extentOffset: paragraph.text.toPlainText().length,
              ),
            )
            .map((b) => b.toRect())
            .toList()
          ..sort((a, b) => a.center.dy.compareTo(b.center.dy));
    var lines = 0;
    var bottom = double.negativeInfinity;
    for (final box in middles) {
      if (box.center.dy > bottom) {
        lines++;
        bottom = box.bottom;
      }
    }
    return lines;
  }

  for (final locale in [_en, _zh]) {
    testWidgets('REG-247.1: the web-search header wraps between words at full '
        'size before the arrow at OS text ×2, its icon on the first line '
        '(${locale.languageCode})', (tester) async {
      final l10n = _l10n(locale);
      await pumpApp(
        tester,
        size: const Size(390, 844),
        scale: 2,
        locale: locale,
      );
      await send(tester, 'search the weather', locale);
      // Before: "A RenderFlex overflowed by 47 pixels" (51 in Chinese).
      expect(tester.takeException(), isNull);
      final block = find.byType(SearchesBlock);
      final label = find.descendant(
        of: block,
        matching: find.text(
          '${l10n.chatWebAccess} · ${l10n.chatSearchCount(2)} · '
          '${l10n.chatFetchCount(1)}',
        ),
      );
      expect(label, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(label);
      final arrow = tester.getRect(
        find.descendant(of: block, matching: find.byIcon(Icons.expand_more)),
      );
      // Whole, on more than one line, and clear of the arrow.
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(lineCount(paragraph), greaterThan(1));
      expect(tester.getRect(label).right, lessThanOrEqualTo(arrow.left));
      expect(
        paragraph.size.width,
        lessThanOrEqualTo(paragraph.getMaxIntrinsicWidth(double.infinity)),
      );
      // At full size: nothing draws it smaller.
      expect(
        find.ancestor(of: label, matching: find.byType(FittedBox)),
        findsNothing,
      );
      final icon = tester.getRect(
        find.descendant(of: block, matching: find.byIcon(AppIcons.webSearch)),
      );
      expect(
        icon.center.dy,
        moreOrLessEquals(firstLine(paragraph).center.dy, epsilon: 0.5),
      );
    });
  }

  for (final locale in [_en, _zh]) {
    testWidgets('CHAT-33.1: an opened web-search list starts its turn '
        'headings at its rows\' edge (${locale.languageCode})', (tester) async {
      final l10n = _l10n(locale);
      await pumpApp(tester, size: const Size(390, 844), locale: locale);
      await send(tester, 'search the weather', locale);
      final block = find.byType(SearchesBlock);
      await tester.tap(
        find.descendant(
          of: block,
          matching: find.text(
            '${l10n.chatWebAccess} · ${l10n.chatSearchCount(2)} · '
            '${l10n.chatFetchCount(1)}',
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rowStart = tester
          .getRect(
            find
                .descendant(
                  of: block,
                  matching: find.byIcon(AppIcons.statusSuccess),
                )
                .first,
          )
          .left;
      for (final turn in [1, 2]) {
        // Before: centred on the tile, x 195 at 390 px against rows at 24.
        expect(
          tester
              .getRect(
                find.descendant(
                  of: block,
                  matching: find.text(l10n.chatSearchTurn(turn)),
                ),
              )
              .left,
          moreOrLessEquals(rowStart, epsilon: 0.5),
        );
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('CHAT-33.2: the draft\'s photos start at the file chips\' left '
      'edge', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final input = TextEditingController();
    addTearDown(input.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatInputBar(
            controller: input,
            sending: false,
            canSend: true,
            onSend: () {},
            onStop: () {},
            onAttach: () {},
            onCamera: () {},
            pendingImages: const ['i1', 'i2'],
            onRemoveImage: (_) {},
            onReplaceImage: (_, _) {},
            canAttach: true,
            onAttachDoc: () {},
            pendingDocs: const [
              DocAttachment('d1', 'application/pdf', 'Quarterly report.pdf'),
            ],
            onRemoveDoc: (_) {},
            canAttachDoc: true,
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    final photo = tester.getRect(find.byType(PendingAttachmentThumb).first);
    final chip = tester.getRect(
      find.descendant(
        of: find.byType(ChatInputBar),
        matching: find.byType(Chip),
      ),
    );
    // Before: the photo started 8 px further right (x 29 against 21).
    expect(photo.left, moreOrLessEquals(chip.left));
    expect(tester.takeException(), isNull);
  });

  testWidgets('CHAT-33.6: a sent file\'s long name ends in "…" on one line, '
      'as in the message box', (tester) async {
    const name =
        'Annual_financial_statement_and_auditors_report_2026_final_v3.pdf';
    final container = await pumpApp(tester, size: const Size(320, 640));
    await tester.runAsync(
      () => container
          .read(chatControllerProvider.notifier)
          .send(
            'Summarise this',
            docFiles: const [DocAttachment('f1', 'application/pdf', name)],
          ),
    );
    await tester.pumpAndSettle();
    final label = find.descendant(
      of: find.descendant(
        of: find.byType(ChatScreen),
        matching: find.byType(Chip),
      ),
      matching: find.text(name),
    );
    expect(label, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(label);
    // Too long for the chip, so cut: before, faded out mid-letter.
    expect(
      paragraph.getMaxIntrinsicWidth(double.infinity),
      greaterThan(paragraph.size.width),
    );
    expect(paragraph.overflow, TextOverflow.ellipsis);
    expect(lineCount(paragraph), 1);
    expect(tester.takeException(), isNull);
  });

  /// Shares the conversation from its first reply's Share, scrolling the
  /// conversation back to it where a later turn pushed it out of view.
  Future<void> openShare(WidgetTester tester, Locale locale) async {
    final shares = findTooltip(_l10n(locale).actionShare);
    final share = shares.first;
    for (var i = 0; i < 20 && shares.evaluate().isEmpty; i++) {
      await tester.drag(
        find.byType(FollowingListView<ChatMessage>),
        const Offset(0, 200),
      );
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(share);
    await tester.pumpAndSettle();
    await tester.tap(share);
    await tester.pumpAndSettle();
    expect(find.byType(SharePage), findsOneWidget);
  }

  for (final locale in [_en, _zh]) {
    testWidgets('CHAT-33.3: on the share screen a failed turn\'s error icon '
        'sits on its message\'s first line at 320 px, OS text ×2 '
        '(${locale.languageCode})', (tester) async {
      await pumpApp(
        tester,
        size: const Size(320, 640),
        scale: 2,
        locale: locale,
      );
      await send(tester, 'hello', locale);
      await send(tester, 'fail now', locale);
      await openShare(tester, locale);
      final icon = find.descendant(
        of: find.byType(SharePage),
        matching: find.byIcon(AppIcons.statusError),
      );
      expect(icon, findsOneWidget);
      final message = find.descendant(
        of: find.ancestor(of: icon, matching: find.byType(Row)).first,
        matching: find.byType(Text),
      );
      final paragraph = tester.renderObject<RenderParagraph>(message);
      expect(lineCount(paragraph), greaterThan(1));
      // Before: on the paragraph's middle, lines below the first.
      expect(
        tester.getRect(icon).center.dy,
        moreOrLessEquals(firstLine(paragraph).center.dy, epsilon: 0.5),
      );
      expect(tester.takeException(), isNull);
    });
  }

  // REG-249 line 11: at the default text size the 24 px icon's box is taller
  // than the message's 20 px line, and the icon's centre sat 2 px below the
  // line's. The icon keeps its 24 px; a one-line message moves down to it.
  for (final (locale, size) in const [
    (_en, Size(390, 844)),
    (_zh, Size(390, 844)),
    (_en, Size(1280, 800)),
  ]) {
    testWidgets('CHAT-33.3: at OS text ×1 the 24 px error icon sits on its '
        'message\'s first line, ${size.width.toInt()} px '
        '(${locale.languageCode})', (tester) async {
      await pumpApp(tester, size: size, locale: locale);
      await send(tester, 'hello', locale);
      await send(tester, 'fail now', locale);
      await openShare(tester, locale);
      final icon = find.descendant(
        of: find.byType(SharePage),
        matching: find.byIcon(AppIcons.statusError),
      );
      expect(icon, findsOneWidget);
      final message = find.descendant(
        of: find.ancestor(of: icon, matching: find.byType(Row)).first,
        matching: find.byType(Text),
      );
      final paragraph = tester.renderObject<RenderParagraph>(message);
      expect(tester.getSize(icon).height, 24);
      // Before: y 276 against 274.
      expect(
        tester.getRect(icon).center.dy,
        moreOrLessEquals(firstLine(paragraph).center.dy, epsilon: 0.5),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('CHAT-33.4: the share screen keeps one gap each side: 8 px '
      'outside and inside the cards, 16 px in the bar', (tester) async {
    await pumpApp(tester, size: const Size(390, 844));
    await send(tester, 'hello', _en);
    await openShare(tester, _en);
    final page = find.byType(SharePage);
    final check = tester.getRect(
      find.descendant(of: page, matching: find.byType(RoundCheck)).first,
    );
    final card = tester.getRect(
      find
          .ancestor(
            of: find.descendant(of: page, matching: find.byType(RoundCheck)),
            matching: find.byType(InkWell),
          )
          .first,
    );
    final bubble = tester.getRect(
      find.descendant(of: page, matching: find.byType(MessageBubble)).first,
    );
    final count = tester.getRect(
      find.descendant(
        of: page,
        matching: find.textContaining(_l10n(_en).shareTurnCount(1)),
      ),
    );
    final share = tester.getRect(
      find.descendant(of: page, matching: find.byType(FilledButton)),
    );
    // Before: cards x 8-378, the check 4 px in, the bar 16 / 12.
    expect(card.left, moreOrLessEquals(8));
    expect(card.right, moreOrLessEquals(390 - 8));
    expect(check.left - card.left, moreOrLessEquals(8));
    expect(card.right - bubble.right, moreOrLessEquals(8));
    expect(count.left, moreOrLessEquals(check.left));
    expect(share.right, moreOrLessEquals(bubble.right));
    expect(tester.takeException(), isNull);
  });

  for (final textSize in [null, UiTextSizeNotifier.maxSize]) {
    testWidgets('CHAT-33.5: the share screen\'s title shows whole at 320 px, '
        'OS text ×2${textSize == null ? '' : ', Text size 20, on its own row '
                  'under the buttons'}', (tester) async {
      await pumpApp(
        tester,
        size: const Size(320, 640),
        scale: 2,
        textSize: textSize,
      );
      await send(tester, 'hello', _en);
      await openShare(tester, _en);
      await tester.pumpAndSettle();
      final page = find.byType(SharePage);
      final title = find.descendant(
        of: page,
        matching: find.text(_l10n(_en).shareSelectedCount(1)),
      );
      expect(title, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(title);
      // Before: "1 sele…", laid out narrower than its text.
      expect(
        paragraph.size.width,
        moreOrLessEquals(paragraph.getMaxIntrinsicWidth(double.infinity)),
      );
      final rect = tester.getRect(title);
      final back = tester.getRect(
        find.descendant(of: page, matching: find.byType(TopBarBackButton)),
      );
      final selectAll = tester.getRect(
        find.descendant(of: page, matching: find.byType(SelectAllButton)),
      );
      if (textSize == null) {
        // Drawn smaller between the buttons.
        expect(rect.left, greaterThanOrEqualTo(back.right));
        expect(rect.right, lessThanOrEqualTo(selectAll.left));
      } else {
        expect(rect.top, greaterThanOrEqualTo(selectAll.bottom));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
      }
      expect(tester.takeException(), isNull);
    });
  }

  group('REG-247.22: an empty Chat or Draw on a 568×320 phone on its side '
      'shows its content in the strip above the box', () {
    for (final (screen, models, locale) in [
      (ChatScreen, _Models.chat, _en),
      (ChatScreen, _Models.none, _en),
      (DrawScreen, _Models.image, _zh),
      (DrawScreen, _Models.none, _en),
    ]) {
      testWidgets('$screen, ${models.name}, ${locale.languageCode}', (
        tester,
      ) async {
        final l10n = _l10n(locale);
        final container = await pumpApp(
          tester,
          size: const Size(568, 320),
          locale: locale,
          models: models,
        );
        if (screen == DrawScreen) {
          container.read(routerProvider).go('/draw');
          await tester.pumpAndSettle();
        }
        final top = bar(tester, screen).bottom;
        final box = tester
            .getRect(
              find.descendant(
                of: find.byType(screen),
                matching: find.byType(ComposerShell),
              ),
            )
            .top;
        if (models == _Models.none) {
          // The setup's button, last, shows above the box and takes a tap
          // below the bar; the rest of the setup is a scroll up.
          final button = tester.getRect(
            find.descendant(
              of: find.byType(screen),
              matching: find.byType(ModelSetupButton),
            ),
          );
          expect(button.bottom, lessThanOrEqualTo(box + 0.01));
          expect(button.center.dy, greaterThan(top));
        } else {
          // Before: above the window, under the 133 px bar.
          final greeting = tester.getRect(
            find.text(
              screen == ChatScreen
                  ? l10n.chatEmptyGreeting
                  : l10n.drawEmptyState,
            ),
          );
          expect(greeting.top, greaterThanOrEqualTo(top - 0.01));
          expect(greeting.bottom, lessThanOrEqualTo(box + 0.01));
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  for (final locale in [_en, _zh]) {
    testWidgets('REG-247.33: a cut-off reply\'s six buttons continue on a '
        'second line at 320 px, every one whole and 48 px '
        '(${locale.languageCode})', (tester) async {
      final l10n = _l10n(locale);
      await pumpApp(tester, size: const Size(320, 640), locale: locale);
      await send(tester, 'cut it short', locale);
      // Before: "A RenderFlex overflowed by 20 pixels".
      expect(tester.takeException(), isNull);
      final reply = findTooltip(l10n.chatContinueReply);
      expect(reply, findsOneWidget);
      final copy = tester.getRect(findTooltip(l10n.actionCopy).last);
      final report = tester.getRect(findTooltip(l10n.actionReport));
      final screen = tester.getRect(find.byType(ChatScreen));
      expect(report.top, greaterThanOrEqualTo(copy.bottom - 0.01));
      expect(report.left, moreOrLessEquals(copy.left));
      for (final label in [
        l10n.actionCopy,
        l10n.actionRetry,
        l10n.chatContinueReply,
        l10n.actionShare,
        l10n.actionReport,
      ]) {
        final rect = tester.getRect(findTooltip(label).last);
        expect(rect.width, greaterThanOrEqualTo(48), reason: label);
        expect(rect.height, greaterThanOrEqualTo(48), reason: label);
        expect(rect.right, lessThanOrEqualTo(screen.right), reason: label);
      }
    });
  }

  group('REG-247.37: with no model Chat\'s options button is named for the '
      'agent picker it opens', () {
    for (final locale in [_en, _zh]) {
      testWidgets('narrow, ${locale.languageCode}', (tester) async {
        final l10n = _l10n(locale);
        await pumpApp(
          tester,
          size: const Size(390, 844),
          locale: locale,
          models: _Models.none,
        );
        final button = find.descendant(
          of: find.byType(FoldedCapabilityButton),
          matching: findTooltip(l10n.agentChoose),
        );
        // Before: "Model settings" / 模型设置.
        expect(button, findsOneWidget);
        expect(findTooltip(l10n.chatModelSettings), findsNothing);
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.text(l10n.agentNone), findsWidgets);
      });

      testWidgets('wide, ${locale.languageCode}', (tester) async {
        final l10n = _l10n(locale);
        final semantics = tester.ensureSemantics();
        await pumpApp(
          tester,
          size: const Size(1000, 760),
          locale: locale,
          models: _Models.none,
        );
        final data = tester
            .getSemantics(
              find.descendant(
                of: find.byType(CapabilityBar),
                matching: find.byType(TextButton),
              ),
            )
            .getSemanticsData();
        // Before: read as "Model settings", no hint.
        expect(data.label, contains(l10n.agentNone));
        expect(data.label, isNot(contains(l10n.chatModelSettings)));
        expect(data.hint, l10n.agentChoose);
        semantics.dispose();
      });
    }
  });
}
