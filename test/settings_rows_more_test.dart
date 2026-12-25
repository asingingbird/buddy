// Settings rows SET51.17-SCOPE B's build missed keep the 72 px floor (owner,
// 2026-11-28): Voice & speech's Dictation, Live, Read-aloud model and Voice
// rows and General's Font and Title model rows, whose grey line wraps (a
// cloud model's "model · provider" on a phone, a font that isn't
// installed, Title model's hint in a 600 px window), are 72 px or more,
// their text centred and their highlight and tap filling the row
// (SET-54.2 A). The whole app, with the fonts a phone draws, in English and
// Chinese; each row measured on its whole visible box.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/settings/font_picker_sheet.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/unused_ocr_models.dart';
import 'package:buddy/services/settings/title_model_provider.dart';
import 'package:buddy/services/settings/ui_font_provider.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show SemanticsAction;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/layer_spacing_app.dart';

const _p320 = LayerWindow(
  '320x640',
  Size(320, 640),
  TargetPlatform.android,
  24,
  16,
);
const _p390 = LayerWindow(
  '390x844',
  Size(390, 844),
  TargetPlatform.android,
  24,
  16,
);

const _p360 = LayerWindow(
  '360x780',
  Size(360, 780),
  TargetPlatform.android,
  24,
  16,
);
const _d1280 = LayerWindow(
  '1280x800',
  Size(1280, 800),
  TargetPlatform.linux,
  0,
  0,
);

/// A window about 600 px wide, where Title model's hint takes two lines.
const _w600 = LayerWindow(
  '600x800',
  Size(600, 800),
  TargetPlatform.linux,
  0,
  0,
);

/// The visible box of the row [title] names: from the divider above it in
/// its card (or the card's top) to the one under it (or the card's end).
Rect _rowBox(WidgetTester tester, Finder title) {
  final tile = find.ancestor(of: title, matching: find.byType(ListTile)).first;
  final card = find.ancestor(of: tile, matching: find.byType(SettingsCard));
  final t = tester.getRect(tile);
  final c = tester.getRect(card.first);
  final dividers = [
    for (final e
        in find
            .descendant(of: card.first, matching: find.byType(Divider))
            .evaluate())
      tester.getRect(find.byElementPredicate((x) => x == e)),
  ];
  final top = dividers
      .where((d) => d.bottom <= t.top + 0.5)
      .fold(c.top, (a, d) => math.max(a, d.bottom));
  final bottom = dividers
      .where((d) => d.top >= t.bottom - 0.5)
      .fold(c.bottom, (a, d) => math.min(a, d.top));
  return Rect.fromLTRB(c.left, top, c.right, bottom);
}

/// A row's title: [text] as a ListTile's words (Voice & speech's note
/// under its card names the rows too).
Finder _title(String text) =>
    find.descendant(of: find.byType(ListTile), matching: find.text(text));

/// Scrolls the page until [finder] is in view.
Future<void> _reveal(WidgetTester tester, Finder finder) async {
  final page = find.byWidgetPredicate(
    (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
  );
  await tester.scrollUntilVisible(finder, 120, scrollable: page.first);
  await tester.pump();
  await tester.ensureVisible(finder);
  await tester.pump(const Duration(milliseconds: 100));
}

/// [title]'s row is 72 px or more, its tile centred in it.
Future<Rect> _expectFloor(
  WidgetTester tester,
  Finder title,
  String where,
) async {
  await _reveal(tester, title);
  final row = _rowBox(tester, title);
  final tile = tester.getRect(
    find.ancestor(of: title, matching: find.byType(ListTile)).first,
  );
  expect(row.height, greaterThanOrEqualTo(72 - 0.5), reason: where);
  expect(
    tile.center.dy,
    closeTo(row.center.dy, 0.5),
    reason: '$where: centred',
  );
  return row;
}

/// Lets the page's reads end and its spinner go.
Future<void> _loaded(WidgetTester tester) async {
  for (var i = 0; i < 120; i++) {
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _zh(WidgetTester tester, String lang) async {
  if (lang != 'zh') return;
  tester.platformDispatcher.localesTestValue = [const Locale('zh', 'CN')];
  await settleLayerApp(tester);
}

/// A speech provider whose model names wrap on a phone, chosen for
/// Dictation, Live and Read-aloud, and a read-aloud voice whose name wraps.
Future<void> _seedCloudSpeech(ProviderContainer c, AppDatabase db) async {
  final repo = c.read(providerRepoProvider);
  await repo.upsertProvider(
    const ent.Provider(
      id: 'p4',
      name: 'ElevenLabs',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://elevenlabs.example.test',
      extraHeaders: {'x-voice-vendor': 'elevenlabs'},
      keyRef: 'k4',
      enabled: true,
    ),
  );
  for (final (id, name, kind) in const [
    ('m7', 'Eleven Multilingual v2', ModelKind.tts),
    ('m8', 'Scribe v1 realtime', ModelKind.stt),
    ('m9', 'Scribe v1 experimental', ModelKind.stt),
  ]) {
    await repo.upsertModel(
      ent.Model(
        id: id,
        providerId: 'p4',
        apiName: id,
        displayName: name,
        kind: kind,
        tagIds: const [],
      ),
    );
  }
  final settings = c.read(settingsRepoProvider);
  await settings.setString(SpeechBackendResolver.kDictationModel, 'p4/m9');
  await settings.setString(SpeechBackendResolver.kLiveModel, 'p4/m8');
  await settings.setString(SpeechBackendResolver.kReadAloudModel, 'p4/m7');
  // An imported voice whose name wraps on a phone, chosen.
  await settings.setString(
    'model.m7.speakers',
    jsonEncode([
      {'name': 'Charlotte, a warm British narrator', 'voiceId': 'v1'},
    ]),
  );
  await settings.setString('model.m7.speaker.selected', 'v1');
}

void main() {
  setUpAll(setUpLayerApp);

  group('SET-54.2 A', () {
    for (final lang in ['en', 'zh']) {
      testWidgets("320 px ($lang): Voice & speech's model rows and Voice "
          'keep 72 px', (tester) async {
        final app = await pumpLayerApp(
          tester,
          _p320,
          '/settings/voice',
          seed: _seedCloudSpeech,
        );
        await _zh(tester, lang);
        await _loaded(tester);
        final l10n = lookupAppLocalizations(Locale(lang));
        for (final title in [
          l10n.settingsVoiceDictationModel,
          l10n.settingsVoiceLiveSttModel,
          l10n.settingsVoiceReadAloudModel,
          l10n.callVoice,
        ]) {
          await _expectFloor(tester, _title(title), title);
        }
        // A tap in the band over the tile, inside the row, opens the
        // picker, and a hover highlights the whole row.
        final title = _title(l10n.settingsVoiceReadAloudModel);
        final row = await _expectFloor(tester, title, 'Read-aloud');
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: row.center);
        addTearDown(mouse.removePointer);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        final ink = Material.of(tester.element(title));
        final local = row.shift(-(ink as RenderBox).localToGlobal(Offset.zero));
        expect(
          ink,
          paints..clipPath(
            pathMatcher: isPathThat(
              includes: [
                local.center,
                local.topCenter + const Offset(0, 1),
                local.bottomCenter + const Offset(0, -1),
              ],
            ),
          ),
        );
        await mouse.moveTo(Offset.zero);
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byType(BottomSheet), findsNothing);
        await tester.tapAt(Offset(row.center.dx, row.top + 2));
        await settleLayerApp(tester);
        expect(find.byType(BottomSheet), findsOneWidget);
        await closeLayerApp(tester, app);
      });
    }

    for (final lang in ['en', 'zh']) {
      testWidgets('390 px ($lang): Font names a font that isn\'t installed '
          'in 72 px, and a tap anywhere opens the picker', (tester) async {
        final app = await pumpLayerApp(
          tester,
          _p390,
          '/settings/general',
          overrides: [
            uiFontStateProvider.overrideWithValue(
              const UiFontState(
                family: 'Noto Serif Display',
                familyMissing: true,
                listed: true,
              ),
            ),
          ],
        );
        await _zh(tester, lang);
        final title = _title('Noto Serif Display');
        final row = await _expectFloor(tester, title, 'Font');
        await tester.tapAt(Offset(row.center.dx, row.top + 2));
        await settleLayerApp(tester);
        expect(find.byType(FontPickerSheet), findsOneWidget);
        await closeLayerApp(tester, app);
      });
    }

    for (final lang in ['en', 'zh']) {
      testWidgets('600 px ($lang): Title model keeps 72 px, Clear a control '
          'of its own', (tester) async {
        final app = await pumpLayerApp(tester, _w600, '/settings/general');
        await _zh(tester, lang);
        final l10n = lookupAppLocalizations(Locale(lang));
        await _expectFloor(
          tester,
          _title(l10n.titleModelNotSet),
          'Title model',
        );
        // A model chosen: the row keeps its floor, and Clear is a stop of
        // its own beside the row's.
        await tester.runAsync(
          () => app.container.read(titleModelRefProvider.notifier).set('p1/m1'),
        );
        await settleLayerApp(tester);
        final chosen = _title('GPT Test · Test');
        await _expectFloor(tester, chosen, 'Title model, chosen');
        final clear = find.descendant(
          of: find.ancestor(of: chosen, matching: find.byType(SettingsCard)),
          matching: find.byType(IconButton),
        );
        final rowNode = tester.getSemantics(chosen);
        final clearNode = tester.getSemantics(clear);
        expect(clearNode.id, isNot(rowNode.id));
        expect(
          rowNode.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        expect(
          clearNode.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        await closeLayerApp(tester, app);
      });
    }
  });

  group('SET-54.12 A', () {
    for (final win in [_p360, _d1280]) {
      for (final lang in ['en', 'zh']) {
        testWidgets('${win.name} ($lang): each Unused models on disk card '
            'keeps 72 px, its text centred and Delete at its end', (
          tester,
        ) async {
          final app = await pumpLayerApp(
            tester,
            win,
            null,
            overrides: [
              unusedSpeechModelsProvider.overrideWith(
                (ref) async => [
                  UnusedSpeechModel(
                    subpath: 'speech_models/sherpa-onnx-whisper-tiny.en',
                    sizeBytes: 117 * 1024 * 1024,
                    directory: Directory('/nonexistent/unused-speech'),
                  ),
                ],
              ),
              unusedOcrModelsProvider.overrideWith(
                (ref) async => [
                  UnusedOcrModel(
                    id: 'pp-ocrv5-mobile',
                    directories: [Directory('/nonexistent/unused-ocr')],
                    sizeBytes: 16 * 1024 * 1024,
                  ),
                ],
              ),
            ],
          );
          await _zh(tester, lang);
          await app.go(tester, '/settings/providers');
          for (final name in [
            'sherpa-onnx-whisper-tiny.en',
            'pp-ocrv5-mobile',
          ]) {
            final title = _title(name);
            final card = await _expectFloor(tester, title, name);
            // Delete keeps its place: the card's end, 8 px in, centred.
            final delete = tester.getRect(
              find.descendant(
                of: find.ancestor(of: title, matching: find.byType(ListTile)),
                matching: find.byType(IconButton),
              ),
            );
            expect(delete.right, closeTo(card.right - 8, 0.5), reason: name);
            expect(delete.center.dy, closeTo(card.center.dy, 0.5));
          }
          await closeLayerApp(tester, app);
        });
      }
    }
  });
}
