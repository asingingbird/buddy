// Call's Options sheet by the layer rule (DESIGN.md §4): its tabs 8 px
// under the bare title "Options", and each tab's first row, or Free talk's
// greyed note on the Models tab, 16 px under the tabs. The tabs keep 8 px
// sides, the rule's named exception for this sheet, so the five share one
// row from 360 dp in English and Chinese (owner, 2026-11-27, CALL-54.4 A;
// REG-184 A). Every tab's first content stands there: the Speed tab's
// "Speaking speed" line, keeping its 24 px sides (owner, 2026-11-28,
// CALL-55.4 A), and the Voice tab's "No voices imported" line, which takes
// the first row's place, its text in line with "Options" (CALL-55.1 A).
// Raised in the whole app with real fonts at 1920×1080,
// 1280×800 and on a 390×844 phone; the gaps are measured on the visible
// boxes: the title's text, the tabs' outlines and the first row's box.
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:buddy/ui/widgets/labeled_speed_slider.dart';
import 'package:buddy/ui/widgets/settings_paths.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_rule_app.dart';
import 'support/layer_spacing_app.dart' as spacing;

final _sheet = find.byType(AppPickerSheet);

Finder _inSheet(Finder finder) => find.descendant(of: _sheet, matching: finder);

/// The title's text: the header's one Text.
Rect _title(WidgetTester tester) => rectOf(
  tester,
  find.descendant(
    of: _inSheet(find.byType(AppPickerHeader)),
    matching: find.byType(Text),
  ),
);

/// Each tab's drawn outline (its bordered box), in reading order.
List<Rect> _tabs(WidgetTester tester) => [
  for (final e
      in find
          .descendant(
            of: _inSheet(byTypeName('_CallOptionsTabs')),
            matching: find.byType(AnimatedContainer),
          )
          .evaluate())
    tester.getRect(find.byWidget(e.widget)),
];

/// The tab row as one box.
Rect _tabRow(WidgetTester tester) =>
    _tabs(tester).reduce((a, b) => a.expandToInclude(b));

/// The open tab's first row: its first ListTile.
Rect _firstRow(WidgetTester tester) => rectOf(
  tester,
  find.descendant(
    of: _inSheet(find.byType(TabBarView)),
    matching: find.byType(ListTile),
  ),
);

Future<void> _openTab(WidgetTester tester, String label) async {
  await tester.tap(_inSheet(find.text(label)));
  await settleLayerApp(tester);
}

/// The app in [win] with Call's Options sheet open on Models, at [level],
/// in [language]; with [cloudNoVoices], read-aloud on a cloud model with no
/// voices imported.
Future<LayerApp> _open(
  WidgetTester tester,
  LayerWindow win, {
  CallLevel level = CallLevel.intermediate,
  String language = 'en',
  bool cloudNoVoices = false,
}) async {
  final app = await spacing.pumpLayerApp(
    tester,
    win,
    null,
    seed: (container, _) async {
      final settings = container.read(settingsRepoProvider);
      await settings.setString('ui.language', language);
      await container.read(callLevelProvider.notifier).set(level);
      if (cloudNoVoices) {
        await container
            .read(providerRepoProvider)
            .upsertModel(
              const ent.Model(
                id: 'tts1',
                providerId: 'p1',
                apiName: 'gpt-4o-mini-tts',
                displayName: 'Mini TTS',
                kind: ModelKind.tts,
                caps: ent.ModelCapabilities(),
                tagIds: [],
              ),
            );
        await settings.setString(
          SpeechBackendResolver.kReadAloudModel,
          'p1/tts1',
        );
      }
    },
  );
  await app.go(tester, '/call?options=models');
  expect(_sheet, findsOneWidget);
  return app;
}

void main() {
  setUpAll(setUpLayerFonts);

  for (final win in layerWindows) {
    testWidgets('${win.name}: the tabs 8 px under the title and 8 px from the '
        'sides, each tab\'s first row 16 px under them', (tester) async {
      final app = await _open(tester, win);
      final l10n = AppLocalizations.of(tester.element(_sheet));
      final sheet = rectOf(tester, _sheet);
      final tabs = _tabRow(tester);
      final gaps = <String, double>{
        'title->tabs': tabs.top - _title(tester).bottom,
        'tabs start': tabs.left - sheet.left,
        'tabs end': sheet.right - tabs.right,
        'tabs->Models': _firstRow(tester).top - tabs.bottom,
      };
      for (final (name, label) in [
        ('Language', l10n.callLanguage),
        ('Voice', l10n.callVoice),
        ('Level', l10n.callLevel),
      ]) {
        await _openTab(tester, label);
        gaps['tabs->$name'] = _firstRow(tester).top - _tabRow(tester).bottom;
      }
      expectLayerGaps('Call options ${win.name}', gaps, {
        'title->tabs': 8,
        'tabs start': 8,
        'tabs end': 8,
        'tabs->Models': 16,
        'tabs->Language': 16,
        'tabs->Voice': 16,
        'tabs->Level': 16,
      });
      await app.dispose(tester);
    });

    testWidgets('${win.name}: at Free talk the Models tab\'s note is 16 px '
        'under the tabs', (tester) async {
      final app = await _open(tester, win, level: CallLevel.free);
      final l10n = AppLocalizations.of(tester.element(_sheet));
      final note = rectOf(tester, _inSheet(find.text(l10n.callModelsFreeTalk)));
      expectLayerGaps(
        'Call options at Free talk ${win.name}',
        {'tabs->note': note.top - _tabRow(tester).bottom},
        {'tabs->note': 16},
      );
      await app.dispose(tester);
    });

    // CALL-55.4 A (owner, 2026-11-28): the slider page starts 16 px under
    // the tabs like every other tab, keeping its 24 px sides.
    testWidgets('${win.name}: the Speed tab\'s first line is 16 px under the '
        'tabs, its slider 24 px from the sides', (tester) async {
      final app = await _open(tester, win);
      final l10n = AppLocalizations.of(tester.element(_sheet));
      await _openTab(tester, l10n.callVoice);
      final voice = _firstRow(tester).top - _tabRow(tester).bottom;
      await _openTab(tester, l10n.callSpeed);
      final sheet = rectOf(tester, _sheet);
      final line = rectOf(
        tester,
        _inSheet(find.text(l10n.callSpeedDisplay('1.00'))),
      );
      final slider = rectOf(tester, _inSheet(find.byType(LabeledSpeedSlider)));
      expectLayerGaps(
        'Call options Speed ${win.name}',
        {
          'tabs->Voice': voice,
          'tabs->Speed': line.top - _tabRow(tester).bottom,
          'slider start': slider.left - sheet.left,
          'slider end': sheet.right - slider.right,
        },
        {
          'tabs->Voice': 16,
          'tabs->Speed': 16,
          'slider start': 24,
          'slider end': 24,
        },
      );
      await app.dispose(tester);
    });

    // CALL-55.1 A (owner, 2026-11-28): with a cloud read-aloud model and no
    // voices imported, the Voice tab's line takes the first row's place:
    // 16 px under the tabs, 16 px in, in line with "Options".
    for (final language in ['en', 'zh']) {
      testWidgets('${win.name} ($language): with no voices imported the '
          'Voice tab\'s line is 16 px under the tabs and in line with the '
          'title', (tester) async {
        final app = await _open(
          tester,
          win,
          language: language,
          cloudNoVoices: true,
        );
        final l10n = AppLocalizations.of(tester.element(_sheet));
        expect(l10n.localeName, language);
        await _openTab(tester, l10n.callVoice);
        final text = _inSheet(find.byType(SettingsPathText));
        expect(
          tester.widget<SettingsPathText>(text).text,
          l10n.settingsVoiceNoVoicesImportedLong,
        );
        final sheet = rectOf(tester, _sheet);
        final line = rectOf(tester, text);
        expectLayerGaps(
          'Call options Voice, no voices ${win.name} $language',
          {
            'tabs->line': line.top - _tabRow(tester).bottom,
            'line start': line.left - sheet.left,
            'title start': _title(tester).left - sheet.left,
          },
          {'tabs->line': 16, 'line start': 16, 'title start': 16},
        );
        await app.dispose(tester);
      });
    }
  }

  for (final language in ['en', 'zh']) {
    testWidgets('360×780 ($language): the five tabs share one row', (
      tester,
    ) async {
      final app = await _open(
        tester,
        const LayerWindow(
          '360x780',
          Size(360, 780),
          TargetPlatform.android,
          24,
          16,
        ),
        language: language,
      );
      expect(AppLocalizations.of(tester.element(_sheet)).localeName, language);
      final tabs = _tabs(tester);
      expect(tabs, hasLength(5));
      expect({for (final t in tabs) t.top}, hasLength(1), reason: '$tabs');
      await app.dispose(tester);
    });
  }
}
