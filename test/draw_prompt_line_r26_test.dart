import 'dart:math' as math;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:buddy/ui/widgets/whole_words_text.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Draw's prompt on its buttons' line (REG-247.5, owner, 2026-11-11): +,
/// the microphone and Generate sit at the field's foot (DRAW-28.2), and a
/// one-line hint or prompt sat 3.5 px (hint) and 4.6 px ("A fox") below
/// their centre at the default text, 5.0 px in Chinese; at OS text ×2 the
/// English hint takes two lines and the field kept that height once typed
/// in, so "A fox" sat 46.7 px above the buttons. Now the field is at least a
/// button tall with its line centred there, and once text is typed it is as
/// tall as that text: the hint shows whole while the box is empty, and the
/// box grows back to it when cleared.
///
/// A 390×844 phone; the fonts a phone draws with, Roboto and Noto Sans CJK SC
/// (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  Future<void> pumpDraw(WidgetTester tester, Locale locale, double os) async {
    tester.view.physicalSize = const Size(780, 1688);
    tester.view.devicePixelRatio = 2;
    tester.view.padding = const FakeViewPadding(top: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 48);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = os;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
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
        id: 'm2',
        providerId: 'p1',
        apiName: 'gpt-image-1',
        displayName: 'GPT Image',
        caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
        tagIds: [],
      ),
    );
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/draw');
    await tester.pumpAndSettle();
  }

  final shell = find.descendant(
    of: find.byType(DrawScreen),
    matching: find.byType(ComposerShell),
  );
  final field = find.descendant(of: shell, matching: find.byType(TextField));
  final hint = find.descendant(
    of: field,
    matching: find.byType(WholeWordsText),
  );

  RenderEditable editable(WidgetTester tester) => tester
      .state<EditableTextState>(
        find.descendant(of: field, matching: find.byType(EditableText)),
      )
      .renderEditable;

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final typed = locale.languageCode == 'zh' ? '狐狸' : 'A fox';
    for (final os in const [1.0, 2.0]) {
      final run = '${locale.languageCode}, OS text ×${os.toStringAsFixed(0)}';
      testWidgets('$run: the hint shows whole, one typed line sits on the '
          'buttons\' line in a field as tall as it, and clearing brings '
          'the hint back', (tester) async {
        await pumpDraw(tester, locale, os);
        final generate = find.descendant(
          of: shell,
          matching: findTooltip(l10n.actionGenerate),
        );
        final buttons = tester.getCenter(generate).dy;

        // A line and the field's 10 px above and below it fit a button's
        // height: centred on the buttons. A taller one (Chinese at ×2) still
        // spans their centre, the buttons at the foot (DRAW-28.2).
        void expectOnButtonsLine(Rect line, double epsilon, String what) {
          final offset = line.center.dy - buttons;
          if (line.height + 20 <= kMinInteractiveDimension) {
            expect(
              offset,
              moreOrLessEquals(0, epsilon: epsilon),
              reason: '$what is centred on the buttons',
            );
          } else {
            expect(
              offset.abs(),
              lessThan(line.height / 2),
              reason: '$what spans the buttons\' centre',
            );
          }
        }

        // Boxes in text order; a line starts below the box before it (a
        // Chinese line's Roboto "…" has a top of its own).
        int lineCount(List<TextBox> boxes) =>
            [
              for (var i = 1; i < boxes.length; i++)
                if (boxes[i].top >= boxes[i - 1].bottom - 0.5) i,
            ].length +
            1;

        // Empty: the hint whole, a one-line hint on the buttons' line.
        final text = tester.widget<WholeWordsText>(hint);
        expect(text.data, l10n.drawComposerHint);
        expect(text.maxLines, isNull);
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: hint, matching: find.byType(RichText)),
        );
        expect(paragraph.didExceedMaxLines, isFalse);
        final hintLines = lineCount(
          paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: text.data.length),
          ),
        );
        // Two lines only in English at ×2 ("Describe an image…").
        expect(hintLines, locale.languageCode == 'en' && os == 2 ? 2 : 1);
        final hintRect = tester.getRect(hint);
        final emptyBox = tester.getSize(shell).height;
        final emptyField = tester.getSize(field).height;
        expect(emptyField, moreOrLessEquals(hintRect.height, epsilon: 0.01));
        if (hintLines == 1) expectOnButtonsLine(hintRect, 0.5, 'the hint');

        // Typed: the field as tall as the one typed line, on the buttons'
        // line.
        await tester.enterText(field, typed);
        await tester.pumpAndSettle();
        final typedEditable = editable(tester);
        expect(
          lineCount(
            typedEditable.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: typed.length),
            ),
          ),
          1,
        );
        final lineRect =
            typedEditable.localToGlobal(Offset.zero) & typedEditable.size;
        final typedField = tester.getSize(field).height;
        final typedBox = tester.getSize(shell).height;
        expect(typedField, moreOrLessEquals(lineRect.height, epsilon: 0.01));
        expectOnButtonsLine(lineRect, 1.5, 'the typed line');
        // The box follows the field, its row at least a button tall: it
        // loses the hint's second line at the first letter in English at ×2
        // (42 px) and, in Chinese at ×2, the 5 px its one hint line is
        // taller than the typed one; nothing at ×1.
        double row(double field) =>
            math.max(field + 20, kMinInteractiveDimension);
        expect(
          emptyBox - typedBox,
          moreOrLessEquals(row(emptyField) - row(typedField), epsilon: 0.01),
        );
        if (hintLines > 1) {
          expect(emptyBox - typedBox, moreOrLessEquals(42, epsilon: 0.01));
        } else if (os == 1) {
          expect(typedBox, emptyBox);
        }

        // Cleared: the hint and its height come back.
        await tester.enterText(field, '');
        await tester.pumpAndSettle();
        expect(hint, findsOneWidget);
        expect(tester.getSize(field).height, emptyField);
        expect(tester.getSize(shell).height, emptyBox);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
