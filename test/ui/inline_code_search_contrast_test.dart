import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/text_search.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

double _contrast(Color ink, Color background) {
  final paintedInk = Color.alphaBlend(ink, background);
  final a = paintedInk.computeLuminance();
  final b = background.computeLuminance();
  return a > b ? (a + .05) / (b + .05) : (b + .05) / (a + .05);
}

Iterable<(String, TextStyle)> _runs(
  InlineSpan span,
  TextStyle inherited,
) sync* {
  if (span is! TextSpan) return;
  final style = inherited.merge(span.style);
  if (span.text?.isNotEmpty == true) yield (span.text!, style);
  for (final child in span.children ?? const <InlineSpan>[]) {
    yield* _runs(child, style);
  }
}

void main() {
  for (final brightness in Brightness.values) {
    for (final current in [0, 1]) {
      testWidgets(
        'inline code search ink contrasts with its painted host in $brightness, current $current',
        (tester) async {
          final theme = brightness == Brightness.dark
              ? AppTheme.dark()
              : AppTheme.light();
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: Scaffold(
                body: SearchHighlight(
                  query: 'needle',
                  current: current,
                  child: const AppMarkdown(
                    data: '`before needle after` plus needle',
                    fontSize: 16,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          // This is the real WidgetSpan chip, not a separately reconstructed
          // palette pair. Its border-only decoration lets the host show through.
          final chip = find.byWidgetPredicate(
            (widget) =>
                widget is RichText &&
                widget.text.toPlainText() == 'before needle after',
          );
          expect(chip, findsOneWidget);
          final rich = tester.widget<RichText>(chip);
          final material = tester.widget<Material>(
            find.ancestor(of: chip, matching: find.byType(Material)).first,
          );
          final host = material.color!;
          final runs = _runs(rich.text, const TextStyle()).toList();
          final hit = runs.singleWhere((run) => run.$1 == 'needle').$2;
          // The current match is the solid orange with the dark text in both
          // themes, as everywhere (owner, 2026-12-01, SEARCH-CURRENT B); it
          // was a stronger fill in the dark theme alone (DOC-S03).
          expect(
            hit.backgroundColor,
            current == 0 ? AppColors.systemOrange : SearchMarks.match,
          );
          if (current == 0) {
            expect(hit.color, AppColors.ink(Brightness.light));
          }
          // The fills are painted over the host, not over the chip border or
          // an assumed opaque orange background.
          final painted = Color.alphaBlend(hit.backgroundColor!, host);
          expect(_contrast(hit.color!, painted), greaterThanOrEqualTo(4.5));
          for (final run in runs.where((run) => run.$1 != 'needle')) {
            expect(_contrast(run.$2.color!, host), greaterThanOrEqualTo(4.5));
          }
        },
      );
    }
  }
}
