import 'dart:convert';
import 'dart:ui' show CheckedState;

import 'package:buddy/app/localization_delegates.dart';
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
import 'package:buddy/features/share/html_pdf.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:buddy/ui/widgets/save_document_action.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// The owner's answers of 2026-11-18 on Chat's share list and Copy:
/// CHAT-48.4 A (a cut-short reply carries its own line in shares and Copy,
/// Stopped in grey with no icon, per the owner's note), CHAT-41.1 A (the
/// model's name is said after the reply) and CHAT-38.4 A (a code block's
/// language name is left out of a selection).

/// Prints by handing back a stand-in PDF, keeping each page it was given.
class _Printer extends HtmlPdf {
  final pages = <String>[];

  @override
  Future<PrintedPdf> printToPdf(String html) async {
    pages.add(html);
    return (bytes: Uint8List.fromList(utf8.encode('%PDF-')), pages: 1);
  }
}

/// One chat in [locale]: a stopped reply, one cut at the token limit, one the
/// safety filter blocked, and a finished one.
({
  String museums,
  String stoppedReply,
  String story,
  String limitReply,
  String describe,
  String safetyReply,
  String hi,
  String finished,
})
_words(String locale) => locale == 'zh'
    ? (
        museums: '推荐巴黎的博物馆',
        stoppedReply: '巴黎有三座值得一去的博物馆：卢浮宫、奥赛博物馆，以及',
        story: '写一个长故事',
        limitReply: '很久很久以前',
        describe: '描述一下',
        safetyReply: '它是',
        hi: '你好',
        finished: '你好！',
      )
    : (
        museums: 'Recommend museums in Paris',
        stoppedReply:
            'Three museums worth a visit in Paris: the Louvre, the Musée '
            'd’Orsay and',
        story: 'Write a long story',
        limitReply: 'Once upon a time',
        describe: 'Describe it',
        safetyReply: 'It is',
        hi: 'Hi',
        finished: 'Hello.',
      );

List<ChatMessage> _messages(String locale) {
  final w = _words(locale);
  return [
    ChatMessage(id: 'u1', role: Role.user, text: w.museums),
    ChatMessage(
      id: 'a1',
      role: Role.assistant,
      text: w.stoppedReply,
      modelRef: 'p/m',
      incomplete: true,
    ),
    ChatMessage(id: 'u2', role: Role.user, text: w.story),
    ChatMessage(
      id: 'a2',
      role: Role.assistant,
      text: w.limitReply,
      modelRef: 'p/m',
      incomplete: true,
      error: 'chat.finish:length',
    ),
    ChatMessage(id: 'u3', role: Role.user, text: w.describe),
    ChatMessage(
      id: 'a3',
      role: Role.assistant,
      text: w.safetyReply,
      modelRef: 'p/m',
      incomplete: true,
      error: 'chat.finish:contentFilter',
    ),
    ChatMessage(id: 'u4', role: Role.user, text: w.hi),
    ChatMessage(
      id: 'a4',
      role: Role.assistant,
      text: w.finished,
      modelRef: 'p/m',
    ),
  ];
}

List<ShareTurn> _turns(String locale, AppLocalizations l10n) => chatShareTurns(
  _messages(locale),
  modelName: (_) => 'gpt-4o',
  errorText: (e) => presentChatError(l10n, e),
);

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  Future<void> pumpShare(
    WidgetTester tester,
    Widget page, {
    required String locale,
    HtmlPdf? printer,
    Size size = const Size(390, 1600),
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          htmlPdfProvider.overrideWithValue(printer),
        ],
        child: MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: page,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('CHAT-48.4 A: a cut-short reply carries its own line', () {
    for (final locale in ['en', 'zh']) {
      final l10n = lookupAppLocalizations(Locale(locale));
      final w = _words(locale);

      testWidgets('the share list: Stopped in grey with no icon, the token '
          'limit and safety lines in the failure row, under the reply and '
          'above the model ($locale)', (tester) async {
        await pumpShare(
          tester,
          SharePage(turns: _turns(locale, l10n), initial: 0),
          locale: locale,
        );
        final stopped = find.text(l10n.chatStopped);
        expect(stopped, findsOneWidget);
        expect(find.text(l10n.chatReplyLimit), findsOneWidget);
        expect(find.text(l10n.chatReplySafety), findsOneWidget);
        // Only the two failure rows draw the error icon: Stopped has none.
        expect(find.byIcon(AppIcons.statusError), findsNWidgets(2));
        // The same grey and size as the model's name, as Chat's card
        // draws Stopped and the model alike.
        final stoppedStyle = tester.widget<Text>(stopped).style!;
        final model = tester.widget<Text>(find.text('gpt-4o').first).style!;
        expect(stoppedStyle.color, AppColors.secondaryText(Brightness.light));
        expect(stoppedStyle.color, model.color);
        expect(stoppedStyle.fontSize, model.fontSize);
        // Under its reply, above its model: each turn in drawn order.
        final models = find.text('gpt-4o');
        expect(models, findsNWidgets(4));
        for (final (i, reply, line) in [
          (0, w.stoppedReply, l10n.chatStopped),
          (1, w.limitReply, l10n.chatReplyLimit),
          (2, w.safetyReply, l10n.chatReplySafety),
        ]) {
          final replyRect = tester.getRect(
            find.textContaining(reply, findRichText: true).first,
          );
          final lineRect = tester.getRect(find.text(line));
          final modelRect = tester.getRect(models.at(i));
          expect(lineRect.top, greaterThanOrEqualTo(replyRect.bottom));
          expect(modelRect.top, greaterThanOrEqualTo(lineRect.bottom - 0.5));
        }
        // The finished reply has no line between it and its model.
        final finished = tester.getRect(
          find.textContaining(w.finished, findRichText: true).first,
        );
        final lastModel = tester.getRect(models.at(3));
        expect(lastModel.top - finished.bottom, lessThan(16));
        expect(tester.takeException(), isNull);
      });

      testWidgets('the web page and the PDF say it under the reply, Stopped '
          'in the muted grey ($locale)', (tester) async {
        final printer = _Printer();
        final delivered = <ShareFile>[];
        await pumpShare(
          tester,
          SharePage(
            turns: _turns(locale, l10n),
            initial: 0,
            title: 'Trip',
            deliver: (share) async {
              delivered.add(share);
              return SaveDocumentOutcome.saved;
            },
          ),
          locale: locale,
          printer: printer,
        );
        await tester.tap(find.text(l10n.shareSelectAll));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.actionShare));
        await tester.pumpAndSettle();
        final ready = find.textContaining(RegExp(r'\d+(?:\.\d+)? (?:KB|MB)$'));
        await tester.runAsync(() async {
          final deadline = DateTime.now().add(const Duration(seconds: 10));
          while (ready.evaluate().length != 2 &&
              DateTime.now().isBefore(deadline)) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
          }
        });
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.shareFormatWeb));
        await tester.pumpAndSettle();
        await tester.tap(find.text(l10n.actionShare).last);
        await tester.pumpAndSettle();
        final html = utf8.decode(delivered.single.bytes);
        for (final page in [html, printer.pages.single]) {
          final articles = page
              .split('<article class="turn">')
              .skip(1)
              .toList();
          expect(articles, hasLength(4));
          void under(String article, String reply, String line) {
            final at = article.indexOf(line);
            expect(at, greaterThan(article.indexOf(reply)), reason: line);
            expect(at, lessThan(article.indexOf('class="model"')));
          }

          under(
            articles[0],
            w.stoppedReply.split(' ').first,
            '<p class="stopped">${l10n.chatStopped}</p>',
          );
          under(
            articles[1],
            w.limitReply,
            '<p class="failure">${l10n.chatReplyLimit}</p>',
          );
          under(
            articles[2],
            w.safetyReply,
            '<p class="failure">${l10n.chatReplySafety}</p>',
          );
          expect(articles[3], isNot(contains('class="stopped"')));
          expect(articles[3], isNot(contains('class="failure"')));
          expect(
            page,
            contains(
              '.stopped{margin:8px 0 0;font-size:12px;'
              'color:var(--muted)}',
            ),
          );
        }
      });

      testWidgets('Copy puts the line after the text ($locale)', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        final sessions = container.read(sessionRepoProvider);
        await tester.runAsync(() async {
          await sessions.upsertSession(
            const SessionRow(
              id: 's1',
              title: 'Trip',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          var t = 0;
          for (final m in _messages(locale)) {
            t++;
            await sessions.insertMessage(
              StoredMessage(
                id: m.id,
                sessionId: 's1',
                createdAt: t,
                incomplete: m.incomplete,
                message: Message(
                  role: m.role,
                  parts: [TextPart(m.text)],
                  modelRef: m.modelRef,
                ),
                versions: m.role == Role.user
                    ? null
                    : [
                        StoredMessageVersion(
                          text: m.text,
                          modelRef: m.modelRef,
                          incomplete: m.incomplete,
                          error: m.error,
                        ),
                      ],
              ),
            );
          }
          await container
              .read(chatControllerProvider.notifier)
              .openSession('s1');
        });
        tester.view.physicalSize = const Size(900, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        String? copied;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String?;
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: Locale(locale),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              theme: AppTheme.light(),
              home: const ChatScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final texts = [
          for (final b in tester.widgetList<CopyButton>(
            find.byType(CopyButton),
          ))
            b.text,
        ];
        expect(texts, [
          w.museums,
          '${w.stoppedReply}\n\n${l10n.chatStopped}',
          w.story,
          '${w.limitReply}\n\n${l10n.chatReplyLimit}',
          w.describe,
          '${w.safetyReply}\n\n${l10n.chatReplySafety}',
          w.hi,
          w.finished,
        ]);
        // What the button puts on the clipboard.
        await tester.tap(find.byType(CopyButton).at(1));
        await tester.pump();
        expect(copied, '${w.stoppedReply}\n\n${l10n.chatStopped}');
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  // The Workshop's Attach a session borrows the share list to pick turns:
  // a saved stopped reply is marked there as Share marks it (owner,
  // 2026-11-18, CHAT-48.4 A; the saved reply's cut-off mark).
  group('CHAT-48.4 A: the Workshop\'s pick list', () {
    for (final locale in ['en', 'zh']) {
      final l10n = lookupAppLocalizations(Locale(locale));
      final w = _words(locale);

      testWidgets('marks a saved stopped reply Stopped, as Share does '
          '($locale)', (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.runAsync(() async {
          await markWorkshopIntroSeen(db);
          final repo = ProviderRepo(db);
          await repo.upsertProvider(
            const ent.Provider(
              id: 'p1',
              name: 'OpenAI',
              kind: ProviderKind.openai,
              baseUrl: 'https://api.openai.com',
              keyRef: 'k1',
            ),
          );
          await repo.upsertModel(
            const ent.Model(
              id: 'm1',
              providerId: 'p1',
              apiName: 'gpt-4.1',
              displayName: 'GPT-4.1',
              caps: ent.ModelCapabilities(tools: true),
            ),
          );
          await c.read(providersControllerProvider.future);
          c.read(chatControllerProvider.notifier).setModel('p1/m1');
          final sessions = c.read(sessionRepoProvider);
          await sessions.upsertSession(
            const SessionRow(
              id: 's1',
              title: 'Trip',
              createdAt: 1,
              updatedAt: 1,
            ),
          );
          var t = 0;
          for (final m in _messages(locale).take(4)) {
            t++;
            await sessions.insertMessage(
              StoredMessage(
                id: m.id,
                sessionId: 's1',
                createdAt: t,
                incomplete: m.incomplete,
                message: Message(
                  role: m.role,
                  parts: [TextPart(m.text)],
                  modelRef: m.modelRef,
                ),
                versions: m.role == Role.user
                    ? null
                    : [
                        StoredMessageVersion(
                          text: m.text,
                          modelRef: m.modelRef,
                          incomplete: m.incomplete,
                          error: m.error,
                        ),
                      ],
              ),
            );
          }
        });
        Future<void> settle() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 500));
          for (var i = 0; i < 10; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 30)),
            );
            await tester.pump(const Duration(milliseconds: 30));
          }
        }

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nProviderHost(c, const WorkshopScreen(), locale: Locale(locale)),
        );
        await settle();
        await tester.tap(findTooltip(l10n.chatAddAttachment));
        await settle();
        await tester.tap(findTooltip(l10n.workshopAttachSession));
        await settle();
        await tester.tap(find.text('Trip'));
        await settle();
        expect(find.byType(SharePage), findsOneWidget);
        expect(
          find.textContaining(w.stoppedReply, findRichText: true),
          findsWidgets,
        );
        // Stopped under the stopped reply; the token-limit reply keeps its
        // own line.
        expect(find.text(l10n.chatStopped), findsOneWidget);
        expect(find.text(l10n.chatReplyLimit), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });
    }
  });

  group('CHAT-41.1 A: the share list says the model after the reply', () {
    /// What is said for the turn whose reply is [reply]: its row's (the node
    /// with its check) own label, then its children's, in reading order.
    List<String> heard(WidgetTester tester, String reply) {
      SemanticsNode? row = tester.getSemantics(
        find.textContaining(reply, findRichText: true).first,
      );
      while (row != null &&
          row.getSemanticsData().flagsCollection.isChecked ==
              CheckedState.none) {
        row = row.parent;
      }
      final said = <String>[];
      void read(SemanticsNode node) {
        if (node.label.isNotEmpty) said.add(node.label);
        node
            .debugListChildrenInOrder(DebugSemanticsDumpOrder.traversalOrder)
            .forEach(read);
      }

      read(row!);
      return said;
    }

    for (final locale in ['en', 'zh']) {
      final l10n = lookupAppLocalizations(Locale(locale));
      final zh = locale == 'zh';
      final prompt = zh ? '比较这两份' : 'Compare these';
      final reply = zh ? '它们不同。' : 'They differ.';
      for (final pick in [false, true]) {
        testWidgets('${pick ? 'pick' : 'share'} mode, $locale', (tester) async {
          final handle = tester.ensureSemantics();
          final turns = [
            ShareTurn(
              messageIds: const {'u1', 'a1'},
              prompt: prompt,
              reply: reply,
              model: 'gpt-4o',
            ),
            ..._turns(locale, l10n).take(2),
            // A failed turn with no reply keeps one label, as before.
            ShareTurn(
              messageIds: const {'u9', 'a9'},
              prompt: 'Q',
              failure: l10n.errorNetwork,
              model: 'gpt-4o',
            ),
          ];
          await pumpShare(
            tester,
            SharePage(
              turns: turns,
              initial: 0,
              pick: pick
                  ? (label: l10n.workshopAttachTurns, icon: AppIcons.attachChat)
                  : null,
            ),
            locale: locale,
          );
          expect(heard(tester, reply), [prompt, reply, 'gpt-4o']);
          final w = _words(locale);
          // CHAT-48.4's lines are said where they are drawn too.
          expect(heard(tester, w.stoppedReply), [
            w.museums,
            w.stoppedReply,
            l10n.chatStopped,
            'gpt-4o',
          ]);
          expect(heard(tester, w.limitReply), [
            w.story,
            w.limitReply,
            l10n.chatReplyLimit,
            'gpt-4o',
          ]);
          expect(heard(tester, 'Q'), ['Q\n${l10n.errorNetwork}\ngpt-4o']);
          handle.dispose();
        });
      }
    }
  });

  group('CHAT-38.4 A: a code block\'s language name is left out of a '
      'selection', () {
    Future<String?> dragAndCopy(
      WidgetTester tester,
      String data, {
      required String from,
      required String to,
      required String locale,
      bool collapsible = false,
    }) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      tester.view.physicalSize = const Size(390, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: AppMarkdown(
                data: data,
                fontSize: 16,
                collapsibleCodeBlocks: collapsible,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final start =
          tester.getTopLeft(find.textContaining(from).first) +
          const Offset(1, 6);
      final end =
          tester.getTopRight(find.textContaining(to).last) +
          const Offset(-1, 6);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(end);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      return copied;
    }

    for (final locale in ['en', 'zh']) {
      final l10n = lookupAppLocalizations(Locale(locale));
      final (first, last) = locale == 'zh'
          ? ('Alpha 第一段', 'Omega 最后一段')
          : ('Alpha paragraph', 'Omega paragraph');
      for (final collapsible in [false, true]) {
        for (final (fence, title) in [
          ('dart', 'Dart'),
          ('python', 'Python'),
          ('', l10n.codeBlockTitle),
        ]) {
          testWidgets('$locale, ${fence.isEmpty ? 'no language' : fence}, '
              'collapsible $collapsible', (tester) async {
            final copied = await dragAndCopy(
              tester,
              '$first\n\n```$fence\nfinal x = 1;\nfinal y = 2;\n```\n\n$last',
              from: first,
              to: last,
              locale: locale,
              collapsible: collapsible,
            );
            // The code and the paragraphs copy as before; the name doesn't.
            expect(copied, '$first\nfinal x = 1;\nfinal y = 2;\n$last');
            // Not selectable, so never highlighted: the header's label has
            // no selection to draw.
            final label = find.descendant(
              of: find.byKey(const ValueKey('code-block-header')),
              matching: find.text(title),
            );
            expect(label, findsOneWidget);
            expect(
              tester.renderObject<RenderParagraph>(label).registrar,
              isNull,
            );
          });
        }
      }
    }
  });
}
