// CALL-41 line 2: the failed Grammar check's chip retries the check when
// tapped and folds nothing out, so it carries no expanded state (a reader
// that speaks Android 16's expanded state would call it collapsed). The
// fold-out chips, Pronunciation and a Grammar chip with a result, keep
// theirs and SET-35.1's Collapsed / Expanded hint, and speak the new state
// after a tap as an ExpansionTile does; the retry chip says nothing after a
// tap. CALL-42.1 A: while it can retry it ends in ↻ instead of the ▾ and is
// heard with the hint Retry; out of retries it has neither.

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_correction_service.dart'
    show GrammarAlternative;
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fold_out_spoken.dart';
import 'support/l10n_host.dart';

const _en = Locale('en');
const _zh = Locale('zh');

/// Material's spoken Collapsed / Expanded, as an ExpansionTile says them.
String _collapsed(Locale locale) => locale == _zh ? '已收起' : 'Collapsed';
String _expanded(Locale locale) => locale == _zh ? '已展开' : 'Expanded';

/// Where SET-35.1's spoken state is checked: ExpansionTile's three ways.
const _platforms = TargetPlatformVariant({
  TargetPlatform.android,
  TargetPlatform.iOS,
  TargetPlatform.linux,
});

const _turns = [
  CallTurn(
    id: 'u1',
    role: Role.user,
    text: 'I want a coffee',
    pronCritique: PronCritique(words: [], overall: 'Clear overall.'),
    reviewed: true,
    grammarScore: 100,
    grammarAlternatives: [
      GrammarAlternative(
        text: "I'd love a coffee.",
        note: 'Warmer, among friends.',
      ),
    ],
  ),
  // Retries when tapped.
  CallTurn(
    id: 'u2',
    role: Role.user,
    text: 'Hello',
    grammarFailed: true,
    grammarError: 'call.grammar:interrupted',
  ),
  // Out of retries: no tap, as before.
  CallTurn(
    id: 'u3',
    role: Role.user,
    text: 'Bye',
    grammarFailed: true,
    grammarAttempts: 3,
    grammarError: 'call.grammar:interrupted',
  ),
];

Future<AppLocalizations> _pump(WidgetTester tester, Locale locale) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
      child: l10nHost(
        SingleChildScrollView(
          child: Column(
            children: [
              for (final turn in _turns)
                CallBubble(key: ValueKey(turn.id), turn: turn),
            ],
          ),
        ),
        locale: locale,
        scaffold: true,
      ),
    ),
  );
  await tester.pump();
  return lookupAppLocalizations(locale);
}

Finder _failedChip(String turnId, AppLocalizations l10n) => find.descendant(
  of: find.byKey(ValueKey(turnId)),
  matching: find.text(l10n.callGrammarCheckFailed),
);

void main() {
  group('CALL-41 line 2: the retry chip has no expanded state', () {
    for (final locale in [_en, _zh]) {
      final tag = locale.languageCode;

      testWidgets('retry chip and fold-out chips ($tag)', (tester) async {
        final semantics = tester.ensureSemantics();
        final l10n = await _pump(tester, locale);

        // The retry chip: a tappable button with no expanded state, heard
        // with the hint Retry (CALL-42.1 A).
        final retry = _failedChip('u2', l10n);
        expect(
          tester.getSemantics(retry),
          isSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            hasTapAction: true,
            hasExpandedState: false,
            isExpanded: false,
            hint: l10n.actionRetry,
          ),
          reason: 'the retry chip',
        );
        // It ends in ↻, in the ▾'s place, and draws no ▾.
        Finder iconIn(String turnId, IconData icon) => find.descendant(
          of: find.byKey(ValueKey(turnId)),
          matching: find.byIcon(icon),
        );
        expect(iconIn('u2', Icons.refresh), findsOneWidget, reason: '↻');
        expect(iconIn('u2', Icons.expand_more), findsNothing, reason: 'no ▾');
        // Out of retries: neither.
        expect(iconIn('u3', Icons.refresh), findsNothing);
        expect(iconIn('u3', Icons.expand_more), findsNothing);
        // The fold-out chips keep their ▾.
        expect(iconIn('u1', Icons.expand_more), findsNWidgets(2));
        expect(iconIn('u1', Icons.refresh), findsNothing);

        // Out of retries: disabled, no expanded state, as before.
        expect(
          tester.getSemantics(_failedChip('u3', l10n)),
          isSemantics(
            isButton: true,
            hasEnabledState: true,
            isEnabled: false,
            hasExpandedState: false,
            hint: '',
          ),
          reason: 'the retry chip out of retries',
        );

        // The fold-out chips keep their expanded state and hint.
        for (final label in [l10n.callPronunciation, l10n.callGrammar]) {
          final chip = find.descendant(
            of: find.byKey(const ValueKey('u1')),
            matching: find.text(label),
          );
          expect(
            tester.getSemantics(chip),
            isSemantics(
              isButton: true,
              hasExpandedState: true,
              isExpanded: false,
              hint: _collapsed(locale),
            ),
            reason: '$label, closed',
          );
          await tester.tap(chip);
          await tester.pump();
          expect(
            tester.getSemantics(chip),
            isSemantics(
              isButton: true,
              hasExpandedState: true,
              isExpanded: true,
              hint: _expanded(locale),
            ),
            reason: '$label, open',
          );
        }

        // Still none on the retry chip with both panels open.
        expect(
          tester.getSemantics(retry),
          isSemantics(
            isButton: true,
            hasExpandedState: false,
            hint: l10n.actionRetry,
          ),
          reason: 'the retry chip, panels open',
        );
        semantics.dispose();
      });
    }
  });

  group('SET-35.1: the fold-out chips speak the new state after a tap, as '
      'an ExpansionTile does; the retry chip does not', () {
    // Before: nothing was said after a tap on any platform.
    for (final locale in [_en, _zh]) {
      final tag = locale.languageCode;

      testWidgets('Pronunciation, Grammar and the retry chip ($tag)', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        final said = recordAnnouncements(tester);
        final l10n = await _pump(tester, locale);
        for (final label in [l10n.callPronunciation, l10n.callGrammar]) {
          await expectStateSpokenAfterTaps(
            tester,
            find.descendant(
              of: find.byKey(const ValueKey('u1')),
              matching: find.text(label),
            ),
            collapsed: _collapsed(locale),
            expanded: _expanded(locale),
            said: said,
            settle: tester.pump,
            reason: label,
          );
        }

        // The retry chip: no live region, and nothing said after its tap.
        final retry = _failedChip('u2', l10n);
        expect(liveRegionsOver(tester, retry), isEmpty, reason: 'retry chip');
        said.clear();
        await tester.tap(retry);
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(said, isEmpty, reason: 'the retry chip, after its tap');
        semantics.dispose();
      }, variant: _platforms);
    }
  });
}
