import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Scribe's action buttons (owner, 2026-11-16): a button with an icon (the
/// sparkle, or Stop's square) holds its icon and label on its middle, the
/// default padding's sum split evenly (REG-267 line 2, REG-267.2 A); and
/// Refine, Elaborate and Shorten stack wherever the row with the sparkle
/// doesn't fit, so widening the window changes stacked to a row once (REG-267
/// line 13, REG-267.13 B).

class _Scribe extends ScribeController {
  _Scribe(this.mode, this.phase);

  final ScribeMode mode;
  final ScribePhase phase;

  @override
  ScribeState build() => ScribeState(
    entries: [
      ScribeEntry(
        id: 'note',
        mode: mode,
        input: 'Meeting notes',
        output: phase == ScribePhase.working ? 'A first line' : '',
        title: 'Note',
        titleEdited: true,
        phase: phase,
      ),
    ],
  );
}

void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(
    WidgetTester tester, {
    required Size size,
    required Locale locale,
    ScribeMode mode = ScribeMode.rewrite,
    ScribePhase phase = ScribePhase.idle,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        scribeControllerProvider.overrideWith(() => _Scribe(mode, phase)),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const ScribeScreen(),
        locale: locale,
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The filled action button showing [label] (the mode selector above it
  /// shows the mode's name too).
  Finder buttonOf(String label) => find
      .ancestor(
        of: find.text(label),
        matching: find.byWidgetPredicate((w) => w is FilledButton),
      )
      .first;

  /// The icon and label of the button with [label] sit on its middle.
  void expectCentred(WidgetTester tester, String label) {
    final button = buttonOf(label);
    final icon = find.descendant(of: button, matching: find.byType(Icon));
    expect(icon, findsOneWidget, reason: '$label has an icon');
    final group = tester
        .getRect(icon)
        .expandToInclude(
          tester.getRect(
            find.descendant(of: button, matching: find.text(label)),
          ),
        );
    expect(
      group.center.dx,
      closeTo(tester.getRect(button).center.dx, 0.5),
      reason: label,
    );
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;
    for (final size in const [
      Size(1280, 800),
      Size(900, 600),
      Size(844, 390),
    ]) {
      final window = '${size.width.toInt()}×${size.height.toInt()}, $lang';
      testWidgets('Refine, Elaborate and Shorten: sparkle and label centred '
          '($window)', (tester) async {
        await pump(tester, size: size, locale: locale);
        for (final label in [
          l10n.scribeActionRefine,
          l10n.scribeActionElaborate,
          l10n.scribeActionShorten,
        ]) {
          expectCentred(tester, label);
        }
        expect(find.byIcon(AppIcons.aiAction), findsNWidgets(3));
        expect(tester.takeException(), isNull);
      });

      testWidgets('Summarize: sparkle and label centred ($window)', (
        tester,
      ) async {
        await pump(
          tester,
          size: size,
          locale: locale,
          mode: ScribeMode.summarize,
        );
        expectCentred(tester, l10n.scribeModeSummarize);
        expect(tester.takeException(), isNull);
      });
    }

    for (final size in const [
      Size(1280, 800),
      Size(900, 600),
      Size(844, 390),
      Size(390, 844),
    ]) {
      testWidgets('Stop while it works: square and label centred '
          '(${size.width.toInt()}×${size.height.toInt()}, $lang)', (
        tester,
      ) async {
        await pump(
          tester,
          size: size,
          locale: locale,
          mode: ScribeMode.summarize,
          phase: ScribePhase.working,
        );
        expectCentred(tester, l10n.actionStop);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('widening the window, the rewrite buttons go from stacked to '
        'a row once ($lang)', (tester) async {
      final stacked = <int, bool>{};
      for (var width = 320; width <= 520; width += 2) {
        await pump(tester, size: Size(width.toDouble(), 844), locale: locale);
        final refine = tester.getRect(buttonOf(l10n.scribeActionRefine));
        final elaborate = tester.getRect(buttonOf(l10n.scribeActionElaborate));
        stacked[width] = elaborate.top > refine.bottom;
        expect(tester.takeException(), isNull);
      }
      final changes = [
        for (var width = 322; width <= 520; width += 2)
          if (stacked[width] != stacked[width - 2]) width,
      ];
      expect(changes.length, lessThanOrEqualTo(1), reason: '$changes');
      for (final width in changes) {
        expect(stacked[width], isFalse, reason: 'stacked again at $width');
      }
      if (lang == 'en') {
        // Every phone, the 412 and 414 px ones too; a row by 460 px.
        expect(stacked[412], isTrue);
        expect(stacked[414], isTrue);
        expect(stacked[460], isFalse);
      } else {
        expect(stacked[360], isFalse);
      }
    });
  }
}
