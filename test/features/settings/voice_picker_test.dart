import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../support/l10n_host.dart';

/// The Voice & Speech "Voice" row must open the SAME picker the Call voice tab
/// uses ([TtsVoicePicker]), listing the selected cloud model's imported voices.
///
/// Regression guard: a refactor once replaced this row with a dead-end
/// "Configured in Models" label, so a cloud user could no longer pick a voice
/// from settings at all.

/// path_provider stub: the voice screen renders the speech catalog, which now
/// reconciles installed models from the app-support dir. Point it at an empty
/// temp dir so nothing reconciles (this test is about the picker, not installs)
/// and the platform channel resolves instead of hanging pumpAndSettle.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  late AppDatabase db;
  late ProviderRepo repo;

  setUp(() async {
    final dir = Directory.systemTemp.createTempSync('vpick');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    // A cloud speech provider + TTS model, marked the way the resolver detects.
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p-cloud',
        name: 'ElevenLabs',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.elevenlabs.io',
        extraHeaders: {'x-voice-vendor': 'elevenlabs'},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm-tts',
        providerId: 'p-cloud',
        apiName: 'eleven_multilingual_v2',
        displayName: 'Multilingual v2',
        kind: ModelKind.tts,
        caps: ent.ModelCapabilities(),
        tagIds: [],
      ),
    );
  });
  tearDown(() => db.close());

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    required String speakersJson,
    ThemeData? theme,
  }) async {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(c.dispose);

    final settings = c.read(settingsRepoProvider);
    // Select the cloud TTS model for read-aloud.
    await settings.setString(
      SpeechBackendResolver.kReadAloudModel,
      'p-cloud/m-tts',
    );
    await settings.setString('model.m-tts.speakers', speakersJson);
    await settings.setString('model.m-tts.speaker.selected', 'v-rachel');

    // Hosted localized: this screen's copy is queued for AppLocalizations,
    // which would otherwise break this test.
    await tester.pumpWidget(
      l10nProviderHost(c, const VoiceSettingsScreen(), theme: theme),
    );
    await tester.pumpAndSettle();
    // The Read-aloud section is near the bottom of a lazy ListView, so scroll it
    // into existence before asserting on it.
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    return c;
  }

  testWidgets('the Voice row names the selected cloud voice, not a dead end', (
    tester,
  ) async {
    await pump(
      tester,
      speakersJson:
          '[{"voiceId":"v-rachel","name":"Rachel"},'
          '{"voiceId":"v-adam","name":"Adam"}]',
    );

    expect(find.text('Voice'), findsOneWidget);
    expect(
      find.text('Rachel'),
      findsOneWidget,
      reason: 'the row must show the active voice',
    );
    expect(
      find.text('Configured in Models'),
      findsNothing,
      reason: 'the picker must not be replaced by a label',
    );
  });

  testWidgets(
    'tapping it opens the shared TtsVoicePicker with the model voices',
    (tester) async {
      await pump(
        tester,
        speakersJson:
            '[{"voiceId":"v-rachel","name":"Rachel"},'
            '{"voiceId":"v-adam","name":"Adam"}]',
      );

      await tester.tap(find.text('Voice'));
      await tester.pumpAndSettle();

      // The SAME widget the Call voice tab renders.
      expect(find.byType(TtsVoicePicker), findsOneWidget);
      // …listing the selected model's imported voices.
      expect(find.text('Adam'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('XC-41.13: the selected cloud voice reads like the others and '
      'is still announced as selected', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(
      tester,
      speakersJson:
          '[{"voiceId":"v-rachel","name":"Rachel","gender":"female",'
          '"description":"Calm"},'
          '{"voiceId":"v-adam","name":"Adam","gender":"male",'
          '"description":"Deep"}]',
      theme: AppTheme.light(),
    );
    await tester.tap(find.text('Voice'));
    await tester.pumpAndSettle();

    final picker = find.byType(TtsVoicePicker);
    Finder row(String title) => find.ancestor(
      of: find.descendant(of: picker, matching: find.text(title)),
      matching: find.byType(ListTile),
    );
    Color? ink(String text) => tester
        .renderObject<RenderParagraph>(
          find.descendant(of: picker, matching: find.text(text)),
        )
        .text
        .style
        ?.color;

    expect(ink('Rachel'), ink('Adam'));
    expect(ink('Female • Calm'), ink('Male • Deep'));
    expect(
      ink('Female • Calm'),
      isNot(ink('Rachel')),
      reason: 'the detail stays grey',
    );
    // The tick marks the choice, in the primary colour.
    expect(
      tester
          .widget<Icon>(
            find.descendant(
              of: row('Rachel'),
              matching: find.byIcon(AppIcons.statusCheck),
            ),
          )
          .color,
      AppTheme.light().colorScheme.primary,
    );
    expect(
      tester.getSemantics(row('Rachel')).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    expect(
      tester.getSemantics(row('Adam')).flagsCollection.isSelected,
      Tristate.isFalse,
    );
    semantics.dispose();
  });

  testWidgets('with no imported voices it says so instead of naming one', (
    tester,
  ) async {
    await pump(tester, speakersJson: '[]');

    expect(find.text('No voices imported yet'), findsOneWidget);
    expect(find.text('Configured in Models'), findsNothing);
  });

  testWidgets('a cloud-only setup still gets the read-aloud controls', (
    tester,
  ) async {
    // hasAnyTts() counts only INSTALLED on-device voices, and this test has
    // none. A selected cloud model must still count as supported, otherwise the
    // whole section collapses to "download a voice" and the picker is
    // unreachable for anyone using cloud TTS exclusively.
    await pump(
      tester,
      speakersJson: '[{"voiceId":"v-rachel","name":"Rachel"}]',
    );

    expect(find.text('Voice'), findsOneWidget);
    expect(find.text('Speaking speed'), findsOneWidget);
    expect(
      find.textContaining('No read-aloud voice yet'),
      findsNothing,
      reason: 'a cloud voice IS a usable read-aloud voice',
    );
  });

  testWidgets('the Automatic voice explainer card is gone', (tester) async {
    await pump(
      tester,
      speakersJson: '[{"voiceId":"v-rachel","name":"Rachel"}]',
    );

    expect(find.text('Automatic voice'), findsNothing);
    expect(find.textContaining('Kokoro'), findsNothing);
    // The controls it sat above are untouched.
    expect(find.text('Voice'), findsOneWidget);
    expect(find.text('Speaking speed'), findsOneWidget);
  });

  // CALL-55.1 A (owner, 2026-11-28): while the voices load, and when the
  // cloud model has none imported, the spinner and the line stand where the
  // first voice row will: the list's top, 16 px in, at the start of the line.
  for (final (where, padding) in const [
    ('the Voice sheet', EdgeInsets.symmetric(vertical: 4)),
    ("Call's Voice tab", EdgeInsets.fromLTRB(0, 16, 0, 4)),
  ]) {
    testWidgets('$where: the loading spinner and the no-voices line take the '
        "first row's place", (tester) async {
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providerRepoProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(c.dispose);
      await tester.runAsync(() async {
        final settings = c.read(settingsRepoProvider);
        await settings.setString(
          SpeechBackendResolver.kReadAloudModel,
          'p-cloud/m-tts',
        );
        await settings.setString('model.m-tts.speakers', '[]');
      });
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nProviderHost(
          c,
          // A centring parent, as the Voice sheet's column is.
          Center(
            child: SizedBox(
              width: 600,
              height: 400,
              child: Column(
                children: [Expanded(child: TtsVoicePicker(padding: padding))],
              ),
            ),
          ),
        ),
      );
      final picker = tester.getRect(find.byType(TtsVoicePicker));
      final place = picker.topLeft + Offset(16, padding.top);
      final spinner = find.byType(CircularProgressIndicator);
      expect(spinner, findsOneWidget);
      expect(tester.getRect(spinner).topLeft, place);

      for (var i = 0; i < 5; i++) {
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump();
      }
      expect(spinner, findsNothing);
      final line = find.text(
        'No voices imported for this model yet. Add them in Settings → '
        'Voice & speech.',
        findRichText: true,
      );
      expect(line, findsOneWidget);
      expect(tester.getRect(line).topLeft, place);
    });
  }
}
