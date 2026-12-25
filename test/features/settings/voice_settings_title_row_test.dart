import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../support/l10n_host.dart';

/// The Voice input card's two STT model rows stay plain — a title and the
/// chosen model — and a note under the card says what each is for, always
/// visible.

/// path_provider stub so the screen's `_load()` — which reaches the speech
/// resolver, and through it the app-support dir — resolves instead of throwing
/// the whole load away and leaving the rows unbuilt. An empty temp dir means no
/// model is installed, which is the narrowest case: the labels render with their
/// "not installed" subtitles rather than a short model name.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  late AppDatabase lastDb;
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('voice_title_row');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
  });

  /// Pumps Voice & Speech at [width] / [textScale] / [locale] and returns the
  /// catalog it rendered with, so the assertions name keys rather than copy.
  ///
  /// The surface is deliberately TALL: the STT rows sit below a banner and a
  /// Models card in a lazy `ListView`, and at a 1.5 text scale on an 800px-tall
  /// phone they are off-screen and never built. Height is not what is under
  /// test, so giving the list room to build every row leaves the width as the
  /// only constraint that matters.
  Future<AppLocalizations> pumpVoiceSettings(
    WidgetTester tester, {
    required double width,
    required double textScale,
    required String locale,
  }) async {
    const height = 2400.0;
    final db = lastDb = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(Size(width, height));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        MediaQuery(
          data: MediaQueryData(
            size: Size(width, height),
            textScaler: TextScaler.linear(textScale),
          ),
          child: const VoiceSettingsScreen(),
        ),
        locale: Locale(locale),
      ),
    );
    // `_load()` awaits the settings repo and the speech resolver; pump until the
    // rows are built rather than assuming one frame is enough.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    return AppLocalizations.delegate.load(Locale(locale));
  }

  /// The note under the card: a key column of model names beside their
  /// explanations.
  Finder note(AppLocalizations l10n) => find.ancestor(
    of: find.text(l10n.settingsVoiceDictationInfo),
    matching: find.byType(Table),
  );

  testWidgets('the note under the card says what each model is for', (
    tester,
  ) async {
    final l10n = await pumpVoiceSettings(
      tester,
      width: 375,
      textScale: 1.0,
      locale: 'en',
    );
    expect(note(l10n), findsOneWidget, reason: 'always visible, no tap needed');
    // The model names form a key column: both explanations start at the same
    // x, right of the longer name, each on its name's line.
    final noteFinder = note(l10n);
    Rect inNote(String text) => tester.getRect(
      find.descendant(of: noteFinder, matching: find.text(text)),
    );
    final dictation = inNote(l10n.settingsVoiceDictationModel);
    final live = inNote(l10n.settingsVoiceLiveSttModel);
    final dictationInfo = inNote(l10n.settingsVoiceDictationInfo);
    final liveInfo = inNote(l10n.settingsVoiceLiveInfo);
    expect(dictationInfo.left, liveInfo.left);
    expect(dictation.left, live.left);
    final keyRight = dictation.right > live.right
        ? dictation.right
        : live.right;
    expect(dictationInfo.left, greaterThan(keyRight));
    expect(dictationInfo.top, closeTo(dictation.top, 2));
    expect(liveInfo.top, closeTo(live.top, 2));
    expect(liveInfo.top, greaterThan(dictationInfo.bottom - 1));
    final shown = noteFinder;
    // It sits under the Voice input card, after its last row.
    expect(
      tester.getTopLeft(shown).dy,
      greaterThan(
        tester.getBottomLeft(find.text(l10n.voiceRecognitionLanguage)).dy,
      ),
    );
  });

  testWidgets('a tap on a model row still opens its picker', (tester) async {
    final l10n = await pumpVoiceSettings(
      tester,
      width: 375,
      textScale: 1.0,
      locale: 'en',
    );
    // The row comes first; the note below repeats the name as its key.
    await tester.tap(find.text(l10n.settingsVoiceDictationModel).first);
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerSheet), findsOneWidget);
  });

  testWidgets('recognition dropdown exposes selection and persists language', (
    tester,
  ) async {
    final l10n = await pumpVoiceSettings(
      tester,
      width: 390,
      textScale: 1,
      locale: 'en',
    );
    await tester.tap(find.byType(MenuPickerField<String>));
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.selected == true,
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.settingsVoiceLanguageKo), findsOneWidget);
    await tester.tap(find.text(l10n.settingsVoiceLanguageZh));
    await tester.pumpAndSettle();
    final saved = await (lastDb.select(
      lastDb.appMeta,
    )..where((m) => m.key.equals('voice.stt.locale'))).getSingle();
    expect(saved.value, 'zh');
    expect(find.byType(CompositedTransformFollower), findsNothing);
    expect(find.text(l10n.settingsVoiceLanguageZh), findsOneWidget);
  });

  group('the model rows and the note never overflow', () {
    // 320 is the narrowest phone still shipped, 360 the Android median, 375 the
    // iPhone mini/SE. 1.0 / 1.3 / 1.5 are the default, the common large-text
    // setting, and one step below the OS's largest. Chinese is checked too:
    // every glyph is full-width.
    for (final width in [320.0, 360.0, 375.0]) {
      for (final textScale in [1.0, 1.3, 1.5]) {
        for (final locale in ['en', 'zh']) {
          final at = '${width.toInt()}px, ${textScale}x, $locale';
          testWidgets('at $at', (tester) async {
            final l10n = await pumpVoiceSettings(
              tester,
              width: width,
              textScale: textScale,
              locale: locale,
            );
            for (final title in [
              l10n.settingsVoiceDictationModel,
              l10n.settingsVoiceLiveSttModel,
            ]) {
              // The row title, and the same name keying the note below it.
              expect(find.text(title), findsNWidgets(2), reason: 'row at $at');
            }
            expect(note(l10n), findsOneWidget, reason: 'note at $at');
            expect(tester.takeException(), isNull, reason: 'fits at $at');
          });
        }
      }
    }
  });
}
