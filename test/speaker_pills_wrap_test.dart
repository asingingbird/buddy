import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// A cloud voice model's speakers are pills shaped like the tag pills: each
/// name whole, wrapping between words, the pill growing taller (owner,
/// 2026-11-25, SET-49 line 7 A). Flutter's chip drew one line and faded its
/// end, so at 390 px "Hope - Your conversational bestie" read "…
/// conversational be" and a 15-character Chinese name lost its end.

const _names = [
  'Hope - Your conversational bestie',
  'Mark - Natural Conversations',
  'Rachel',
  '温柔知性的女声播音员适合有声书',
];

/// The dialog body's width at a phone width: 40 px insets, 24 px padding at
/// each side (FormDialog), and the speakers block's own 16 px padding.
double _room(double window) => window - 2 * 40 - 2 * 24 - 2 * 16;

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final width in const [360.0, 390.0, 1280.0]) {
      testWidgets('every speaker name is drawn whole at ${width.toInt()} px '
          '(${locale.languageCode})', (tester) async {
        tester.view.physicalSize = Size(width, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            Center(
              child: SizedBox(
                width: width >= 600 ? 420 : _room(width) + 32,
                child: SingleChildScrollView(
                  child: SpeakersBlock(
                    modelId: 'voices',
                    initialVoice: 'id-1',
                    initialSpeakers: [
                      for (final (i, n) in _names.indexed)
                        Speaker(
                          name: n,
                          voiceId: 'id-$i',
                          gender: SpeakerGender.female,
                          description: '',
                          pinned: i == 2,
                        ),
                    ],
                    onChanged: (_, _) {},
                  ),
                ),
              ),
            ),
            locale: locale,
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
            scaffold: true,
          ),
        );
        await tester.pumpAndSettle();

        for (final name in _names) {
          final pill = find.widgetWithText(TagPill, name);
          expect(pill, findsOneWidget, reason: name);
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: pill, matching: find.text(name)),
          );
          expect(paragraph.softWrap, isTrue, reason: name);
          // Nothing drawn past the paragraph's box: no letter cut or faded.
          for (var i = 0; i < name.length; i++) {
            // A space at a line's end hangs past it, as in any paragraph.
            if (name[i] == ' ') continue;
            for (final box in paragraph.getBoxesForSelection(
              TextSelection(baseOffset: i, extentOffset: i + 1),
            )) {
              expect(
                box.right,
                lessThanOrEqualTo(paragraph.size.width + 0.5),
                reason: '"$name" cut at "${name[i]}" (${paragraph.size})',
              );
            }
          }
          // English breaks only between words.
          if (!name.contains('温')) {
            final tops = <double, StringBuffer>{};
            for (var i = 0; i < name.length; i++) {
              final boxes = paragraph.getBoxesForSelection(
                TextSelection(baseOffset: i, extentOffset: i + 1),
              );
              if (boxes.isEmpty) continue;
              final top = tops.keys.firstWhere(
                (t) => (t - boxes.first.top).abs() < 2,
                orElse: () => boxes.first.top,
              );
              (tops[top] ??= StringBuffer()).write(name[i]);
            }
            final lines = [for (final l in tops.values) l.toString().trim()];
            expect(lines.join(' '), name, reason: '$lines');
          }
        }
        if (width < 600) {
          // The long ones take two lines, their pills taller than Rachel's.
          final rachel = tester.getSize(find.widgetWithText(TagPill, 'Rachel'));
          final hope = tester.getSize(
            find.widgetWithText(TagPill, _names.first),
          );
          expect(hope.height, greaterThan(rachel.height));
        }
        // The selected one is checked; the pinned one carries its mark.
        expect(
          tester.widget<TagPill>(find.widgetWithText(TagPill, _names[1])),
          isA<TagPill>()
              .having((p) => p.selected, 'selected', isTrue)
              .having((p) => p.pinned, 'pinned', isFalse),
        );
        expect(
          tester.widget<TagPill>(find.widgetWithText(TagPill, 'Rachel')),
          isA<TagPill>()
              .having((p) => p.selected, 'selected', isFalse)
              .having((p) => p.pinned, 'pinned', isTrue),
        );
      });
    }
  }
}
