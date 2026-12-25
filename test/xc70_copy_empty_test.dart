import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();
final _zh = AppLocalizationsZh();

class _Chat extends ChatController {
  @override
  ChatState build() => const ChatState(modelRef: 'p/m');
}

class _Blank extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [TranslationEntry(id: 'blank')],
    imageEntries: [],
  );

  @override
  void settleEmptiedCards() {}
}

/// XC-70.4 A (owner, 2026-11-25): a Copy with nothing to copy was live,
/// wrote an empty text over the clipboard and said Copied. It is greyed
/// and does nothing, in the shared CopyButton, so every Copy follows: a
/// blank Translate card's two, and Chat's under a reply with no text.
void main() {
  late List<String?> written;

  void fakeClipboard(WidgetTester tester) {
    written = [];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          written.add((call.arguments as Map)['text'] as String?);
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
  }

  Widget host(Widget child, {Locale locale = const Locale('en')}) =>
      l10nHost(Center(child: child), locale: locale, scaffold: true);

  // Its tooltip, and a boxed Copy's, says Copied once it has copied.
  final copied = find.byWidgetPredicate(
    (w) => w is Tooltip && w.message == _en.actionCopied,
  );

  for (final compact in [true, false]) {
    final kind = compact ? 'compact' : 'boxed';
    for (final text in ['', '  \n']) {
      testWidgets(
        'a $kind Copy with ${text.isEmpty ? 'no text' : 'only '
                  'spaces'} is greyed and writes nothing',
        (tester) async {
          fakeClipboard(tester);
          await tester.pumpWidget(
            host(CopyButton(text: text, compact: compact)),
          );
          if (compact) {
            expect(
              tester.widget<IconButton>(find.byType(IconButton)).onPressed,
              isNull,
            );
          } else {
            final semantics = tester.widget<Semantics>(
              find.descendant(
                of: find.byType(CopyButton),
                matching: find.byWidgetPredicate(
                  (w) => w is Semantics && w.properties.button == true,
                ),
              ),
            );
            expect(semantics.properties.enabled, isFalse);
            expect(tester.widget<InkWell>(find.byType(InkWell)).onTap, isNull);
            final icon = tester.widget<IconTheme>(
              find
                  .ancestor(
                    of: find.byType(Icon),
                    matching: find.byType(IconTheme),
                  )
                  .first,
            );
            final scheme = Theme.of(
              tester.element(find.byType(Icon)),
            ).colorScheme;
            expect(icon.data.color, scheme.onSurface.withValues(alpha: 0.38));
          }
          // The glyph as drawn: an Icon's own colour wins over the theme
          // around it, so the drawn one is read, for both kinds (the
          // compact one's disabled colour is stored in 8 bits).
          final glyph = tester.widget<RichText>(
            find.descendant(
              of: find.byType(Icon),
              matching: find.byType(RichText),
            ),
          );
          expect(
            glyph.text.style!.color,
            isSameColorAs(
              Theme.of(
                tester.element(find.byType(Icon)),
              ).colorScheme.onSurface.withValues(alpha: 0.38),
            ),
          );
          await tester.tap(find.byType(CopyButton), warnIfMissed: false);
          await tester.pump();
          expect(written, isEmpty, reason: 'the clipboard is left as it was');
          expect(copied, findsNothing);
          await tester.pump(const Duration(seconds: 2));
        },
      );
    }

    testWidgets('a $kind Copy with text copies it and says Copied', (
      tester,
    ) async {
      fakeClipboard(tester);
      await tester.pumpWidget(host(CopyButton(text: 'Hi', compact: compact)));
      await tester.tap(find.byType(CopyButton));
      await tester.pump();
      expect(written, ['Hi']);
      expect(copied, findsOneWidget);
      // Emptied while it shows Copied: greyed at once.
      await tester.pumpWidget(host(CopyButton(text: '', compact: compact)));
      await tester.pump();
      expect(copied, findsNothing);
      await tester.pump(const Duration(seconds: 2));
    });
  }

  // The blank card greyed its Read and Delete, not its two Copy buttons.
  for (final (locale, l10n) in [
    (const Locale('en'), _en),
    (const Locale('zh'), _zh),
  ]) {
    testWidgets("a blank Translate card's two Copy buttons are greyed until "
        'their pane has text ($locale)', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      fakeClipboard(tester);
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          chatControllerProvider.overrideWith(_Chat.new),
          translateControllerProvider.overrideWith(_Blank.new),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.ready()),
          ),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.pumpWidget(
        l10nProviderHost(container, const TranslateScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      List<VoidCallback?> copies() => [
        for (final button in tester.widgetList<IconButton>(
          find.descendant(
            of: find.byType(CopyButton),
            matching: find.byType(IconButton),
          ),
        ))
          button.onPressed,
      ];
      expect(findTooltip(l10n.actionCopy), findsNWidgets(2));
      expect(copies(), [isNull, isNull]);
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byType(CopyButton).at(i), warnIfMissed: false);
      }
      await tester.pump();
      expect(written, isEmpty);

      // A word typed: the source pane's Copy copies it; the translation's
      // stays greyed.
      await tester.enterText(find.byType(TextField), 'Hello');
      await tester.pumpAndSettle();
      expect(copies(), [isNotNull, isNull]);
      await tester.tap(find.byType(CopyButton).first);
      await tester.pump();
      expect(written, ['Hello']);
      await tester.pump(const Duration(seconds: 2));
    });
  }
}
