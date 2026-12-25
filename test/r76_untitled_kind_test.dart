import 'package:buddy/features/agents/workshop/attached_session_chip.dart';
import 'package:buddy/features/agents/workshop/chat_evidence.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// AGT-44 line 6 A (owner): an attached chat or Draw session with no title is
/// already named by its kind, so the second line doesn't say the kind again.
/// Its preview reads "Chat" over "2 turns" (聊天 over 2 轮对话) and its
/// tooltip and spoken label "Chat, 2 turns"; an untitled Draw session's
/// "Draw" over "2 turns". A titled one keeps its kind ("Trip" over "Chat · 2
/// turns", "Trip, Chat · 2 turns"), and the chip itself still reads "Chat ·
/// 2 turns".
void main() {
  for (final (locale, label, name, kind, header, spoken) in [
    (
      const Locale('en'),
      const AttachedLabel.chat('', 2),
      'Chat',
      'Chat',
      '2 turns',
      'Chat, 2 turns',
    ),
    (
      const Locale('zh'),
      const AttachedLabel.chat('', 2),
      '聊天',
      '聊天',
      '2 轮对话',
      '聊天，2 轮对话',
    ),
    (
      const Locale('en'),
      const AttachedLabel.draw('', 2),
      'Draw',
      'Draw',
      '2 turns',
      'Draw, 2 turns',
    ),
    // A Draw session's prompts are counted as 轮 (owner, 2026-11-18,
    // REG-276.17 A).
    (
      const Locale('zh'),
      const AttachedLabel.draw('', 2),
      '画图',
      '画图',
      '2 轮',
      '画图，2 轮',
    ),
    (
      const Locale('en'),
      const AttachedLabel.chat('Trip', 2),
      'Trip',
      'Chat',
      'Chat · 2 turns',
      'Trip, Chat · 2 turns',
    ),
    (
      const Locale('zh'),
      const AttachedLabel.chat('京都之旅', 2),
      '京都之旅',
      '聊天',
      '聊天 · 2 轮对话',
      '京都之旅，聊天 · 2 轮对话',
    ),
  ]) {
    final l10n = lookupAppLocalizations(locale);
    testWidgets(
      '${label.draw ? 'Draw' : 'chat'} "${label.title}": the preview reads '
      '"$name" over "$header", the tooltip and spoken label "$spoken" '
      '(${locale.languageCode})',
      (tester) async {
        final handle = tester.ensureSemantics();
        for (final inBox in [true, false]) {
          await tester.pumpWidget(
            ProviderScope(
              child: l10nHost(
                Center(
                  child: AttachedSessionChip(
                    label: label.encoded,
                    transcript: 'User: hi\n\nAgent: hello',
                    onDeleted: inBox ? () {} : null,
                  ),
                ),
                locale: locale,
                scaffold: true,
              ),
            ),
          );
          final reason = inBox ? 'in the box' : 'on the sent request';

          // The chip as it was: its name, then "· 2 turns" (a Draw
          // session's "· 2 轮" in Chinese).
          expect(find.text(name), findsOneWidget, reason: reason);
          expect(
            find.text(
              ' · ${label.draw ? l10n.workshopAttachedDrawTurns(2) : l10n.shareTurnCount(2)}',
            ),
            findsOneWidget,
            reason: reason,
          );
          expect(
            tester.widget<Tooltip>(find.byType(Tooltip).first).message,
            spoken,
            reason: reason,
          );
          expect(
            tester.getSemantics(find.text(name)),
            isSemantics(
              label: spoken,
              hint: l10n.workshopAttachedPreviewHint,
              isButton: true,
              hasTapAction: true,
            ),
            reason: reason,
          );

          await tester.tap(find.byType(InputChip));
          await tester.pumpAndSettle();
          final h = tester.widget<AppPickerHeader>(
            find.byType(AppPickerHeader),
          );
          expect(h.title, name, reason: reason);
          expect(h.subtitle, header, reason: reason);
          expect(find.text(header), findsOneWidget, reason: reason);
          // The kind is said once: in the name, or before the turns.
          expect(
            find.descendant(
              of: find.byType(AppPickerHeader),
              matching: find.textContaining(kind),
            ),
            findsOneWidget,
            reason: reason,
          );
          // A fresh app for the sent request's chip, the preview closed.
          await tester.pumpWidget(const SizedBox());
          await tester.pumpAndSettle();
        }
        handle.dispose();
      },
    );
  }
}
