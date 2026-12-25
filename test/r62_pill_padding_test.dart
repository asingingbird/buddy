import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/features/share/share_page.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/round_check.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The owner's request (2026-11-15): a pill-shaped button keeps its type's
/// Material default padding inside the pill, so its label never reaches the
/// rounded ends; one that lines up its label or icon is moved out by that
/// padding rather than given less (DESIGN.md §2, buttons).

class _Scribe extends ScribeController {
  @override
  ScribeState build() => ScribeState(
    entries: [
      ScribeEntry(
        id: 'note',
        mode: ScribeMode.rewrite,
        input: 'Meeting notes',
        title: 'Note',
        titleEdited: true,
      ),
    ],
  );
}

const _provider = ent.Provider(
  id: 'p',
  name: 'P',
  kind: ProviderKind.openai,
  baseUrl: 'https://example.invalid',
  keyRef: 'k',
);

/// The phone windows: 390×844 at the default text, 320×640 at OS text ×2.
const _windows = [(Size(390, 844), 1.0), (Size(320, 640), 2.0)];

void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(
    WidgetTester tester,
    Widget home, {
    required Size size,
    required double os,
    required Locale locale,
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = os;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db), ...overrides],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(c, home, locale: locale, theme: AppTheme.light()),
    );
    await tester.pumpAndSettle();
  }

  /// The button around [first], whose highlight (its Material) holds [first]
  /// and [last] with its type's default padding before and after them.
  Finder expectDefaultPadding(
    WidgetTester tester,
    Finder first, {
    Finder? last,
  }) {
    final button = find
        .ancestor(
          of: first,
          matching: find.byWidgetPredicate((w) => w is TextButton),
        )
        .first;
    final widget = tester.widget<TextButton>(button);
    final context = tester.element(button);
    expect(widget.style?.padding, isNull);
    final padding = widget
        .defaultStyleOf(context)
        .padding!
        .resolve(const {})!
        .resolve(Directionality.of(context));
    final painted = tester.getRect(
      find.descendant(of: button, matching: find.byType(Material)).first,
    );
    expect(
      tester.getRect(first).left - painted.left,
      closeTo(padding.left, 0.5),
    );
    expect(
      painted.right - tester.getRect(last ?? first).right,
      closeTo(padding.right, 0.5),
    );
    return button;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    for (final (size, os) in _windows) {
      final window =
          '${size.width.toInt()}×${size.height.toInt()}, OS text ×$os, '
          '${locale.languageCode}';

      testWidgets('Text size\'s Reset to default: its label under the hint '
          '($window)', (tester) async {
        await pump(
          tester,
          const GeneralSettingsScreen(),
          size: size,
          os: os,
          locale: locale,
        );
        final label = find.text(l10n.actionResetToDefault);
        await tester.scrollUntilVisible(
          label,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expectDefaultPadding(tester, label);
        expect(
          tester.getRect(label).left,
          closeTo(tester.getRect(find.text(l10n.textSizeHint)).left, 0.5),
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('the backup history picker\'s Select all: its circle on '
          'the items\' circles and the search icon (DATA-46.6, $window)', (
        tester,
      ) async {
        await pump(
          tester,
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showBackupHistoryPicker(
                    context,
                    title: 'Chat history',
                    entries: [
                      for (var i = 0; i < 3; i++)
                        {
                          'id': 'c$i',
                          'kind': 'chat',
                          'title': 'Chat $i',
                          'bytes': i == 0 ? 4404019 : 1200,
                          'textBytes': 1200,
                        },
                    ],
                    selected: const {'c0'},
                    textOnly: const {},
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
          size: size,
          os: os,
          locale: locale,
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        final all = find.byType(SelectAllButton);
        final circle = find.descendant(
          of: all,
          matching: find.byType(RoundCheck),
        );
        expectDefaultPadding(
          tester,
          circle,
          last: find.descendant(
            of: all,
            matching: find.text(l10n.historyPickerSelectAll),
          ),
        );
        final item = find
            .descendant(
              of: find.byType(IconButton),
              matching: find.byType(RoundCheck),
            )
            .first;
        final x = tester.getCenter(circle).dx;
        expect(x, closeTo(tester.getCenter(item).dx, 0.5));
        expect(
          x,
          closeTo(tester.getCenter(find.byIcon(AppIcons.search)).dx, 0.5),
        );
        // Text only for all, on Select all's run, starts 8 px after its pill
        // (the pill moved out, its gap kept).
        final pill = tester.getRect(
          find.descendant(of: all, matching: find.byType(Material)).first,
        );
        final chip = tester.getRect(
          find.widgetWithText(FilterChip, l10n.backupTextOnlyAll),
        );
        if ((chip.center.dy - tester.getCenter(circle).dy).abs() < 4) {
          expect(chip.left - pill.right, closeTo(AppSpacing.sm, 0.5));
        }
        expect(tester.takeException(), isNull);
      });

      testWidgets('Share\'s Select all ($window)', (tester) async {
        await pump(
          tester,
          const SharePage(
            turns: [
              ShareTurn(messageIds: {'a'}, prompt: 'hello', reply: 'ok'),
              ShareTurn(messageIds: {'b'}, prompt: 'again', reply: 'sure'),
            ],
            initial: 0,
          ),
          size: size,
          os: os,
          locale: locale,
        );
        final all = find.byType(SelectAllButton);
        expectDefaultPadding(
          tester,
          find.descendant(of: all, matching: find.byType(RoundCheck)),
          last: find.descendant(
            of: all,
            matching: find.text(l10n.shareSelectAll),
          ),
        );
        expect(tester.takeException(), isNull);
      });

      testWidgets('Browse models\' Show all in the filter field ($window)', (
        tester,
      ) async {
        await pump(
          tester,
          Scaffold(
            body: BrowseModelsDialog.entries(
              provider: _provider,
              existing: const {},
              fetchEntries: (_) async => [
                BrowseModelEntry(apiName: 'tts-1'),
                BrowseModelEntry(apiName: 'gpt-4.1', primary: false),
                BrowseModelEntry(apiName: 'gpt-4.1-mini', primary: false),
              ],
              onAddEntry: (_) async => true,
            ),
          ),
          size: size,
          os: os,
          locale: locale,
        );
        final label = find.text(l10n.modelBrowseShowAll(2));
        final button = expectDefaultPadding(tester, label);
        // Inside the field, 8 px before its end.
        final field = tester.getRect(find.byType(TextField));
        expect(tester.getRect(button).right, lessThanOrEqualTo(field.right));
        expect(tester.takeException(), isNull);
      });

      testWidgets('Scribe\'s Add instructions ($window)', (tester) async {
        await pump(
          tester,
          const ScribeScreen(),
          size: size,
          os: os,
          locale: locale,
          overrides: [scribeControllerProvider.overrideWith(_Scribe.new)],
        );
        final add = find.text(l10n.scribeInstructionsAdd);
        final button = find.ancestor(
          of: add,
          matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
        );
        expectDefaultPadding(
          tester,
          find.descendant(
            of: button,
            matching: find.byIcon(Icons.tips_and_updates_outlined),
          ),
          last: add,
        );
        expect(tester.takeException(), isNull);
      });
    }
    // Show all's default padding leaves the hint less room. The hint wraps
    // between words onto a second line (XC-50.14), and where it can't fit
    // beside Show all on two lines, Show all moves to a row of its own under
    // the field, at its end (owner, 2026-11-15, BROWSE-1 A). Either way the
    // hint is never cut, and a tap never moves Show all.
    for (final (size, os) in const [
      (Size(390, 844), 1.0),
      (Size(320, 640), 1.15),
      (Size(320, 640), 1.3),
      (Size(320, 640), 1.5),
      (Size(320, 640), 2.0),
      (Size(360, 800), 2.0),
      (Size(390, 844), 2.0),
    ]) {
      testWidgets('Browse models\' filter hint is whole, Show all in the field '
          'or under it (${size.width.toInt()}×${size.height.toInt()}, '
          'OS text ×$os, ${locale.languageCode})', (tester) async {
        await pump(
          tester,
          Scaffold(
            body: BrowseModelsDialog.entries(
              provider: _provider,
              existing: const {},
              fetchEntries: (_) async => [
                BrowseModelEntry(apiName: 'tts-1'),
                for (var i = 0; i < 12; i++)
                  BrowseModelEntry(apiName: 'gpt-$i', primary: false),
              ],
              onAddEntry: (_) async => true,
            ),
          ),
          size: size,
          os: os,
          locale: locale,
        );
        final field = tester.getRect(find.byType(TextField));
        Rect button(String label) => tester.getRect(
          find.ancestor(
            of: find.text(label),
            matching: find.byType(TextButton),
          ),
        );
        bool inField(Rect r) => r.center.dy < field.bottom;
        void expectPlaced(Rect r) {
          if (inField(r)) {
            expect(r.right, lessThanOrEqualTo(field.right));
          } else {
            expect(r.top, greaterThanOrEqualTo(field.bottom - 0.5));
            expect(r.right, closeTo(field.right, 0.5));
          }
        }

        final before = button(l10n.modelBrowseShowAll(12));
        expectPlaced(before);
        if (size.width == 390 && os == 1.0) expect(inField(before), isTrue);
        if (size.width == 320 && os == 2.0) expect(inField(before), isFalse);
        final hint = tester.renderObject<RenderParagraph>(
          find.text(l10n.commonSearch),
        );
        expect(hint.didExceedMaxLines, isFalse);

        await tester.tap(find.text(l10n.modelBrowseShowAll(12)));
        await tester.pumpAndSettle();
        final after = button(l10n.modelBrowseSpeechOnly);
        expect(inField(after), inField(before));
        expectPlaced(after);
        expect(tester.takeException(), isNull);
      });
    }

    // Scribe's Refine, Elaborate and Shorten keep the filled buttons' default
    // padding: three in a row where each label fits one with it, otherwise
    // one under another, full width (owner, 2026-11-15, SCRIBE-1 B). With the
    // sparkle the default's sum is split evenly before the icon and after the
    // label (owner, 2026-11-16, REG-267.2 A).
    for (final (size, row) in [
      (const Size(390, 844), locale.languageCode == 'zh'),
      (const Size(1280, 800), true),
    ]) {
      testWidgets('Scribe\'s Rewrite buttons: ${row ? 'a row' : 'stacked'} '
          '(${size.width.toInt()}×${size.height.toInt()}, '
          '${locale.languageCode})', (tester) async {
        await pump(
          tester,
          const ScribeScreen(),
          size: size,
          os: 1,
          locale: locale,
          overrides: [scribeControllerProvider.overrideWith(_Scribe.new)],
        );
        final buttons = [
          for (final label in [
            l10n.scribeActionRefine,
            l10n.scribeActionElaborate,
            l10n.scribeActionShorten,
          ])
            find
                .ancestor(
                  of: find.text(label),
                  matching: find.byWidgetPredicate(
                    (w) => w is ButtonStyleButton,
                  ),
                )
                .first,
        ];
        final rects = [for (final b in buttons) tester.getRect(b)];
        for (final (i, b) in buttons.indexed) {
          final button = tester.widget<ButtonStyleButton>(b);
          if (find
              .descendant(of: b, matching: find.byType(Icon))
              .evaluate()
              .isEmpty) {
            expect(button.style?.padding, isNull);
          } else {
            final context = tester.element(b);
            final d = (button as FilledButton)
                .defaultStyleOf(context)
                .padding!
                .resolve(const {})!
                .resolve(Directionality.of(context));
            expect(
              button.style?.padding?.resolve(const {}),
              EdgeInsets.fromLTRB(
                d.horizontal / 2,
                d.top,
                d.horizontal / 2,
                d.bottom,
              ),
            );
          }
          expect(rects[i].width, closeTo(rects[0].width, 0.5));
        }
        for (final r in rects.skip(1)) {
          if (row) {
            expect(r.top, closeTo(rects[0].top, 0.5));
          } else {
            expect(r.left, closeTo(rects[0].left, 0.5));
            expect(r.top, greaterThan(rects[0].bottom));
          }
        }
        // Each label on one line inside its button.
        for (final label in [
          l10n.scribeActionRefine,
          l10n.scribeActionElaborate,
          l10n.scribeActionShorten,
        ]) {
          final text = tester.renderObject<RenderParagraph>(find.text(label));
          expect(
            text.size.width,
            closeTo(text.getMaxIntrinsicWidth(double.infinity), 0.5),
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
