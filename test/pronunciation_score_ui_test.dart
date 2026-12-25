import 'dart:ui' as ui;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  for (final locale in ['en', 'zh']) {
    testWidgets('pronunciation score semantics $locale', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final l10n = lookupAppLocalizations(Locale(locale));
        final label = l10n.callPronScoreSemantics(
          86,
          callLevelTitle(l10n, CallLevel.beginner),
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: l10nHost(
              const Scaffold(
                body: SingleChildScrollView(
                  padding: EdgeInsets.all(16),
                  child: CallBubble(
                    turn: CallTurn(
                      id: 'pron-score',
                      role: Role.user,
                      text: 'I visit the village.',
                      pronCritique: PronCritique(
                        score: 86,
                        level: CallLevel.beginner,
                        overall:
                            'Your vowels were clear and the meaning was easy to follow.',
                        words: [
                          PronWordNote(
                            word: 'visit',
                            issue: PronIssue.mispronounced,
                            detail: 'The first sound was closer to /w/.',
                            how:
                                'Touch your top teeth to your lower lip and let the air buzz for /v/.',
                            repeat: 'Visit the village.',
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              locale: Locale(locale),
              theme: AppTheme.light(),
            ),
          ),
        );
        await tester.pump();
        expect(find.text(l10n.callPronScoreValue(86)), findsOneWidget);
        final node = tester.getSemantics(find.bySemanticsLabel(label));
        expect(node.flagsCollection.isButton, isTrue);
        expect(
          node.getSemanticsData().hasAction(ui.SemanticsAction.tap),
          isTrue,
        );
        await tester.tap(find.bySemanticsLabel(label));
        await tester.pump();
        expect(
          find.text(
            l10n.callPronScoreContext(callLevelTitle(l10n, CallLevel.beginner)),
          ),
          findsOneWidget,
        );
        expect(
          find.text(l10n.callPronRepeat('Visit the village.')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('invalid score has no numeric UI or score semantics', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final critique = PronunciationCritic.parseCritique(
      '{"score":101,"words":[],"overall":"The audio was too faint to assess."}',
    )!;
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: l10nHost(
          Scaffold(
            body: CallBubble(
              turn: CallTurn(
                id: 'invalid',
                role: Role.user,
                text: 'Hello',
                pronCritique: critique,
              ),
            ),
          ),
          theme: AppTheme.light(),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(l10n.callPronunciation), findsOneWidget);
    expect(find.textContaining('/100'), findsNothing);
    await tester.tap(find.text(l10n.callPronunciation));
    await tester.pump();
    expect(find.text(critique.overall), findsOneWidget);
    expect(find.textContaining('Estimated for'), findsNothing);
  });
}
