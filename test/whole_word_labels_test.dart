import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart' show CallLevel;
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// XC-44: at the largest text on a phone no label splits inside a word or is
/// cut: Scribe's modes, the Workshop's Conversation/Changes row and proposal
/// chip, and Call's Pronunciation chip. A label breaks only between words, and
/// a word wider than its segment or chip is drawn smaller to fit it (the rule
/// of TOOLS-34.3 and XC-45.2).
///
/// The test font draws every glyph a full em wide, about twice Roboto's
/// average, so OS text 1.1 measures English about as Roboto does at x2 and
/// 0.55 about as it does at the default text (as chat_history_fix_test's
/// CHAT-31.5 does); Chinese measures as on a device.
class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [ScribeEntry(id: 'note', input: 'Source text')],
  );
}

const _os = [('x1', 0.55), ('x2', 1.1)];

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  void window(WidgetTester tester, double width, double scale) {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// [label] keeps each of its words on one line, shows all of its text, and
  /// is drawn inside [box]; smaller only when a word is wider than [box].
  void expectWhole(WidgetTester tester, Finder label, Finder box) {
    final p = tester.renderObject<RenderParagraph>(label);
    final text = p.text.toPlainText();
    var start = 0;
    for (final word in text.split(' ')) {
      final boxes = p.getBoxesForSelection(
        TextSelection(baseOffset: start, extentOffset: start + word.length),
      );
      if (!RegExp(r'[\u4e00-\u9fff]').hasMatch(word)) {
        final tops = boxes.map((b) => b.top).toSet();
        expect(tops, hasLength(1), reason: '"$word" of "$text" is split');
      }
      // Shown inside the text's box (a space ending a line may hang past
      // it, so words only).
      for (final b in boxes) {
        expect(
          b.right,
          lessThanOrEqualTo(p.size.width + 0.5),
          reason: '"$word" of "$text" is cut',
        );
      }
      start += word.length + 1;
    }
    expect(p.didExceedMaxLines, isFalse, reason: '"$text" is cut');
    final drawn = tester.getRect(label);
    final room = tester.getRect(box);
    expect(drawn.left, greaterThanOrEqualTo(room.left - 0.5), reason: text);
    expect(drawn.right, lessThanOrEqualTo(room.right + 0.5), reason: text);
    final scale = drawn.width / p.size.width;
    if (RegExp(r'[\u4e00-\u9fff]').hasMatch(text)) {
      expect(scale, closeTo(1, 1e-6), reason: 'Chinese "$text" keeps its size');
    } else if (scale < 1 - 1e-6) {
      // Drawn smaller only for a word wider than the room it is drawn in.
      final longest = p.getMinIntrinsicWidth(double.infinity);
      expect(longest, greaterThan(drawn.width), reason: text);
    }
  }

  for (final width in [320.0, 360.0, 390.0]) {
    for (final (os, scale) in _os) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final tag = '${width.toInt()} px, OS text $os, ${locale.languageCode}';

        testWidgets('XC-44 Scribe\'s mode buttons keep their words whole '
            '($tag)', (tester) async {
          window(tester, width, scale);
          final c = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              scribeControllerProvider.overrideWith(_Scribe.new),
            ],
          );
          addTearDown(c.dispose);
          await tester.pumpWidget(
            l10nProviderHost(c, const ScribeScreen(), locale: locale),
          );
          await tester.runAsync(pumpEventQueue);
          await tester.pumpAndSettle();
          final l10n = AppLocalizations.of(
            tester.element(find.byType(ScribeScreen)),
          );
          for (final mode in [
            l10n.scribeModeSummarize,
            l10n.scribeModeFormat,
            l10n.scribeModeRewrite,
          ]) {
            // The mode row's, not the run button's of the same name.
            final label = find.descendant(
              of: find.byType(SegmentedButton<ScribeMode>),
              matching: find.text(mode),
            );
            expectWhole(
              tester,
              label,
              find
                  .ancestor(
                    of: label,
                    matching: find.byWidgetPredicate(
                      (w) => w is ButtonStyleButton,
                    ),
                  )
                  .first,
            );
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  /// The narrow Workshop on a saved session whose reply proposes an agent.
  Future<AppLocalizations> workshop(WidgetTester tester, Locale locale) async {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      final repo = c.read(providerRepoProvider);
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p1',
          name: 'P',
          kind: ProviderKind.openAiCompatible,
          baseUrl: 'https://example.com',
          keyRef: 'k',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm1',
          providerId: 'p1',
          apiName: 'm1',
          displayName: 'Cloud Model',
          caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
        ),
      );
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
        (1, Role.user, 'Make a coach.'),
        (2, Role.assistant, 'Here it is.'),
      ]) {
        await sessions.insertMessage(
          StoredMessage(
            id: 'w1_$i',
            sessionId: 'w1',
            createdAt: i,
            message: Message(
              role: role,
              parts: [
                TextPart(text),
                if (role == Role.assistant)
                  const ProposalPart(
                    id: 'w1_p1',
                    summary: 'A coach.',
                    document: {
                      'format': 'buddy.agent/2',
                      'agent': {
                        'identity': {'name': 'Coach'},
                        'instructions': 'Ask one question at a time.',
                      },
                    },
                  ),
              ],
            ),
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
        locale: locale,
      ),
    );
    await tester.pumpAndSettle();
    return AppLocalizations.of(tester.element(find.byType(WorkshopScreen)));
  }

  for (final width in [320.0, 360.0, 390.0]) {
    for (final (os, scale) in _os) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final tag = '${width.toInt()} px, OS text $os, ${locale.languageCode}';

        testWidgets('XC-44 the Workshop\'s Conversation and Changes keep their '
            'words whole ($tag)', (tester) async {
          window(tester, width, scale);
          final l10n = await workshop(tester, locale);
          for (final tab in [l10n.workshopConversation, l10n.workshopChanges]) {
            final label = find.text(tab);
            expectWhole(
              tester,
              label,
              find
                  .ancestor(
                    of: label,
                    matching: find.byWidgetPredicate(
                      (w) => w is ButtonStyleButton,
                    ),
                  )
                  .first,
            );
          }
          expect(tester.takeException(), isNull);
        });

        testWidgets('XC-44 a Workshop reply\'s proposal chip shows all its '
            'text ($tag)', (tester) async {
          window(tester, width, scale);
          final l10n = await workshop(tester, locale);
          final chip = find.text(
            l10n.workshopProposalState(l10n.workshopStateOpen),
          );
          await tester.ensureVisible(chip);
          await tester.pumpAndSettle();
          expectWhole(
            tester,
            chip,
            find.ancestor(of: chip, matching: find.byType(DecoratedBox)).first,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  for (final width in [320.0, 360.0, 390.0]) {
    for (final (os, scale) in _os) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        final tag = '${width.toInt()} px, OS text $os, ${locale.languageCode}';

        testWidgets('XC-44 Call\'s Pronunciation chip keeps its word whole '
            'beside its score ($tag)', (tester) async {
          window(tester, width, scale);
          final c = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          addTearDown(c.dispose);
          await tester.pumpWidget(
            l10nProviderHost(
              c,
              const SingleChildScrollView(
                child: CallBubble(
                  turn: CallTurn(
                    id: 'u1',
                    role: Role.user,
                    text: 'I would like a coffee.',
                    pronCritique: PronCritique(
                      words: [],
                      overall: 'Clear overall.',
                      score: 78,
                      level: CallLevel.intermediate,
                    ),
                  ),
                ),
              ),
              locale: locale,
              scaffold: true,
            ),
          );
          await tester.pump();
          final l10n = AppLocalizations.of(
            tester.element(find.byType(CallBubble)),
          );
          final label = find.text(l10n.callPronunciation);
          expectWhole(
            tester,
            label,
            find.ancestor(of: label, matching: find.byType(InkWell)).first,
          );
          // The score still shows whole.
          expect(find.text(l10n.callPronScoreValue(78)), findsOneWidget);
          expect(
            tester
                .renderObject<RenderParagraph>(
                  find.text(l10n.callPronScoreValue(78)),
                )
                .didExceedMaxLines,
            isFalse,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
