// The compact (dense) rows whose titles the tile itself sized follow Text
// size: 13/14 of the body text, 13 px at the default 14 as before, about
// 18.6 at 20 and 9.3 at 10 (owner, 2026-11-30, SET-57.1 A). A dense
// ListTile sets 13 px over the theme whatever Text size says, so each title
// carries its own size: Add model's and Edit model's capability rows,
// Browse voices' voice names, Chat's outline rows and Draw's Provider
// details heading.
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_failure_panel.dart';
import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/features/providers/capability_levels_row.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/image/image_provider_error.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The size [text] is drawn at: its paragraph's own style, or the first
/// span that names one.
double? _drawnSize(WidgetTester tester, String text) {
  for (final e in find.byType(RichText).evaluate()) {
    final p = e.renderObject! as RenderParagraph;
    if (p.text.toPlainText() != text) continue;
    double? found = p.text.style?.fontSize;
    p.text.visitChildren((span) {
      found ??= span.style?.fontSize;
      return found == null;
    });
    return found;
  }
  return null;
}

void main() {
  for (final size in [10.0, 14.0, 20.0]) {
    final expected = size * 13 / 14;
    final theme = AppTheme.light(themeSize: size);

    testWidgets('a capability row\'s label is 13/14 of the body text at '
        'Text size $size', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          Column(
            children: [
              CapabilityCheckRow(
                label: 'Vision',
                value: false,
                onChanged: (_) {},
              ),
              CapabilityLevelsRow(
                label: 'Thinking levels',
                onView: () {},
                onProbe: () async {},
              ),
            ],
          ),
          theme: theme,
          scaffold: true,
        ),
      );
      expect(_drawnSize(tester, 'Vision'), closeTo(expected, 0.01));
      expect(_drawnSize(tester, 'Thinking levels'), closeTo(expected, 0.01));
    });

    testWidgets('Browse voices\' voice names are 13/14 of the body text at '
        'Text size $size', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          SpeakersBlock(
            modelId: 'm',
            onChanged: (_, _) {},
            fetchVoices: ({cancelToken}) async => const [
              CloudVoiceInfo(voiceId: 'v', name: 'Aria'),
            ],
          ),
          theme: theme,
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.settingsVoiceBrowseVoices));
      await tester.pumpAndSettle();
      expect(_drawnSize(tester, 'Aria'), closeTo(expected, 0.01));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Chat\'s outline rows are 13/14 of the body text at Text '
        'size $size', (tester) async {
      final controller = FollowingListController();
      await tester.pumpWidget(
        l10nHost(
          FollowingListView<String>(
            items: const ['Plan a trip'],
            idOf: (s) => s,
            itemBuilder: (context, item, flash) => Text('row $item'),
            controller: controller,
            outlineOf: (s) => s,
          ),
          theme: theme,
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      controller.showOutline();
      await tester.pumpAndSettle();
      expect(_drawnSize(tester, 'Plan a trip'), closeTo(expected, 0.01));
    });

    testWidgets('Draw\'s Provider details heading is 13/14 of the body text '
        'at Text size $size', (tester) async {
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.pumpWidget(
        l10nHost(
          const DrawFailurePanel(
            failure: DrawBackendFailure(
              ImageProviderError(
                LlmErrorKind.badRequest,
                'refused',
                httpStatus: 400,
                providerDetails: 'Unsupported size 1792x1024',
              ),
            ),
          ),
          theme: theme,
          scaffold: true,
        ),
      );
      expect(
        _drawnSize(tester, l10n.drawProviderDetails),
        closeTo(expected, 0.01),
      );
    });
  }
}
