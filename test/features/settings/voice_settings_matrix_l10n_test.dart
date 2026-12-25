import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../support/l10n_host.dart';

/// Voice & Speech across the STATE MATRIX its copy branches on, in both locales.
///
/// The screen's other tests cover geometry (`voice_settings_title_row_test.dart`)
/// and the pickers it opens. What none of them pump is the screen's own
/// BRANCHING copy: `_modelLabel` uses `<model> · <provider>` for each selected
/// model, and the Voice row's
/// subtitle has four mutually exclusive shapes — on-device speaker, Deepgram
/// "set by the model", a chosen cloud speaker's name, and the two cloud empty
/// states. Every one of those is reached only through a specific combination of
/// stored prefs, so a single default pump exercises exactly one of them and the
/// other five keys render nowhere in the suite.
///
/// That is the shape of the leak this wave was fixing: a key that exists,
/// translates, and is never rendered, so nothing fails when the branch that
/// reads it is deleted or reverted to a literal. These tests pin each branch on
/// the real widget tree at a real locale.
///
/// No network: nothing here probes a provider — the cloud rows are driven purely
/// by rows written into the in-memory repos plus the settings prefs the screen
/// reads on load.

/// path_provider stub so `_load()` — which reaches the speech resolver, and
/// through it the app-support dir — resolves rather than throwing the whole load
/// away and leaving every row unbuilt. An empty temp dir means no on-device
/// model is installed, which is the branch each cloud case wants: on-device
/// availability must not be what puts the cloud copy on screen.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// A cloud speech provider. The `x-voice-vendor` header is what the screen
/// filters `_cloudProviders` on, and what `SpeechBackendResolver.vendorId` reads
/// to decide the Deepgram branch — so the vendor is passed in rather than
/// inferred from a URL.
ent.Provider _cloudProvider({
  required String id,
  required String name,
  required String vendor,
}) => ent.Provider(
  id: id,
  // The provider's own NAME is what the user typed. It is not copy, and the
  // assertions below pin that it survives untranslated in both locales.
  name: name,
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://speech.example.com',
  extraHeaders: {'x-voice-vendor': vendor},
  keyRef: 'k-$id',
  enabled: true,
);

void main() {
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('voice_settings_matrix');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
  });

  /// Pumps Voice & Speech at [locale] after seeding [providers] / [models] into
  /// the repos and [prefs] into settings, and returns the catalog it rendered
  /// with so assertions name keys rather than copy.
  ///
  /// The surface is deliberately TALL: the rows sit in a lazy `ListView` below a
  /// banner and a Models card, and the Voice row is last of all — on a phone
  /// height it is never built and an assertion about it would prove nothing.
  Future<AppLocalizations> pumpVoiceSettings(
    WidgetTester tester, {
    required String locale,
    List<ent.Provider> providers = const [],
    List<ent.Model> models = const [],
    Map<String, String> prefs = const {},
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    for (final p in providers) {
      await repo.upsertProvider(p);
    }
    for (final m in models) {
      await repo.upsertModel(m);
    }

    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(container.dispose);

    final settings = container.read(settingsRepoProvider);
    for (final e in prefs.entries) {
      await settings.setString(e.key, e.value);
    }

    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const VoiceSettingsScreen(),
        locale: Locale(locale),
      ),
    );
    // `_load()` awaits the settings repo, the provider repo and the speech
    // resolver; pump until the rows are built rather than assuming one frame.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    return AppLocalizations.delegate.load(Locale(locale));
  }

  /// The single `Text` a `ListTile` titled [title] carries as its subtitle.
  String subtitleOf(WidgetTester tester, String title) {
    final tile = find.ancestor(
      of: find.text(title),
      matching: find.byType(ListTile),
    );
    expect(
      tile,
      findsWidgets,
      reason: '"$title" is not inside a ListTile — the row changed shape',
    );
    final subtitle = tester.widget<ListTile>(tile.first).subtitle;
    expect(
      subtitle,
      isA<Text>(),
      reason: 'the "$title" row lost its plain-text subtitle',
    );
    return (subtitle! as Text).data!;
  }

  group('the three model rows label their selection', () {
    // `_modelLabel` is one function behind three rows, and its two branches are
    // selected by the STORED PREF rather than by anything visible. Both are
    // pinned, in both locales, because the fallback ("On-device") is what a
    // reverted or mis-parsed cloud ref renders — a silent downgrade.

    for (final locale in ['en', 'zh']) {
      testWidgets('with nothing selected Dictation and Read-aloud read '
          'On-device, and Live follows Dictation ($locale)', (tester) async {
        final l10n = await pumpVoiceSettings(tester, locale: locale);

        for (final title in [
          l10n.settingsVoiceDictationModel,
          l10n.settingsVoiceReadAloudModel,
        ]) {
          expect(
            subtitleOf(tester, title),
            l10n.settingsVoiceOnDevice,
            reason: 'the "$title" row must fall back through the catalog',
          );
        }
        expect(
          subtitleOf(tester, l10n.settingsVoiceLiveSttModel),
          l10n.settingsVoiceSameAsDictation,
        );
      });

      testWidgets('a cloud selection reads "<model> · <provider>" ($locale)', (
        tester,
      ) async {
        final l10n = await pumpVoiceSettings(
          tester,
          locale: locale,
          providers: [
            _cloudProvider(id: 'p-stt', name: 'My Whisper', vendor: 'openai'),
          ],
          models: [
            const ent.Model(
              id: 'm-stt',
              providerId: 'p-stt',
              apiName: 'whisper-1',
              displayName: 'Whisper Large',
              kind: ModelKind.stt,
            ),
          ],
          prefs: {SpeechBackendResolver.kDictationModel: 'p-stt/m-stt'},
        );

        // The provider's name and the model's display name are user/vendor data:
        // identical in both locales, and joined by the row itself.
        expect(
          subtitleOf(tester, l10n.settingsVoiceDictationModel),
          'Whisper Large · My Whisper',
        );
        // Live has no choice of its own, so it says it follows Dictation —
        // never "On-device", which would hide that its audio goes to the
        // cloud model above.
        expect(
          subtitleOf(tester, l10n.settingsVoiceLiveSttModel),
          l10n.settingsVoiceSameAsDictation,
        );
      });

      testWidgets('a cloud ref whose model is gone falls back ($locale)', (
        tester,
      ) async {
        // The pref outlives the model row it names (a deleted model, a restored
        // backup). `_modelLabel` returns the on-device label rather than
        // rendering the raw ref — pinned here because the raw ref is exactly the
        // kind of wire value that used to leak onto the screen.
        final l10n = await pumpVoiceSettings(
          tester,
          locale: locale,
          providers: [
            _cloudProvider(id: 'p-stt', name: 'My Whisper', vendor: 'openai'),
          ],
          prefs: {SpeechBackendResolver.kDictationModel: 'p-stt/m-vanished'},
        );

        expect(
          subtitleOf(tester, l10n.settingsVoiceDictationModel),
          l10n.settingsVoiceOnDevice,
        );
        expect(find.textContaining('m-vanished'), findsNothing);
      });
    }
  });

  group('the Voice row picks one of four subtitles', () {
    /// The read-aloud model rows for a cloud [vendor], plus the pref selecting
    /// it — the setup every cloud case below shares.
    ({
      List<ent.Provider> providers,
      List<ent.Model> models,
      Map<String, String> prefs,
    })
    cloudReadAloud({
      required String vendor,
      Map<String, String> extra = const {},
    }) => (
      providers: [
        _cloudProvider(id: 'p-tts', name: 'My Voices', vendor: vendor),
      ],
      models: [
        const ent.Model(
          id: 'm-tts',
          providerId: 'p-tts',
          apiName: 'tts-1',
          displayName: 'Speech HD',
          kind: ModelKind.tts,
        ),
      ],
      prefs: {SpeechBackendResolver.kReadAloudModel: 'p-tts/m-tts', ...extra},
    );

    for (final locale in ['en', 'zh']) {
      testWidgets('Deepgram says the model decides the voice ($locale)', (
        tester,
      ) async {
        final setup = cloudReadAloud(vendor: 'deepgram');
        final l10n = await pumpVoiceSettings(
          tester,
          locale: locale,
          providers: setup.providers,
          models: setup.models,
          prefs: setup.prefs,
        );

        // Voice detail help names the same readable model as its value row.
        expect(find.text(l10n.callVoice), findsOneWidget);
        expect(
          subtitleOf(tester, l10n.callVoice),
          l10n.settingsVoiceSetByModel('Speech HD'),
        );
        expect(
          subtitleOf(tester, l10n.settingsVoiceReadAloudModel),
          'Speech HD · My Voices',
        );
        expect(find.textContaining('tts-1'), findsNothing);
      });

      testWidgets('a cloud model with no speakers says so ($locale)', (
        tester,
      ) async {
        // An empty imported-speakers list is the state right after adding a
        // model, and its own key. `[]` (not absent) is what distinguishes it
        // from "choose a voice" below.
        final setup = cloudReadAloud(
          vendor: 'openai',
          extra: const {'model.m-tts.speakers': '[]'},
        );
        final l10n = await pumpVoiceSettings(
          tester,
          locale: locale,
          providers: setup.providers,
          models: setup.models,
          prefs: setup.prefs,
        );

        expect(
          subtitleOf(tester, l10n.callVoice),
          l10n.settingsVoiceNoVoicesImported,
        );
      });

      testWidgets('imported speakers with none selected prompt a pick '
          '($locale)', (tester) async {
        final setup = cloudReadAloud(
          vendor: 'openai',
          extra: const {
            'model.m-tts.speakers':
                '[{"voiceId":"v-rachel","name":"Rachel","gender":"female",'
                '"description":"Calm narrator"}]',
          },
        );
        final l10n = await pumpVoiceSettings(
          tester,
          locale: locale,
          providers: setup.providers,
          models: setup.models,
          prefs: setup.prefs,
        );

        // Distinct from the empty state: voices exist, none is chosen.
        expect(
          subtitleOf(tester, l10n.callVoice),
          l10n.settingsVoiceChooseVoice,
        );
        expect(
          l10n.settingsVoiceChooseVoice,
          isNot(l10n.settingsVoiceNoVoicesImported),
          reason: 'the two cloud empty states must not collapse into one',
        );
      });

      testWidgets('a selected speaker is named as the vendor named it '
          '($locale)', (tester) async {
        final setup = cloudReadAloud(
          vendor: 'openai',
          extra: const {
            'model.m-tts.speakers':
                '[{"voiceId":"v-rachel","name":"Rachel","gender":"female",'
                '"description":"Calm narrator"}]',
            'model.m-tts.speaker.selected': 'v-rachel',
          },
        );
        final l10n = await pumpVoiceSettings(
          tester,
          locale: locale,
          providers: setup.providers,
          models: setup.models,
          prefs: setup.prefs,
        );

        // The speaker's name is vendor data and must NOT be translated — and
        // neither empty-state key may appear once a voice is chosen.
        expect(subtitleOf(tester, l10n.callVoice), 'Rachel');
        for (final gone in [
          l10n.settingsVoiceChooseVoice,
          l10n.settingsVoiceNoVoicesImported,
        ]) {
          expect(find.text(gone), findsNothing);
        }
      });
    }
  });

  group('the unavailable cards are the only copy when nothing is installed', () {
    // With no on-device model and no cloud selection, both "no model yet" cards
    // show. They are the screen's failure copy, and the branch a default pump
    // lands in — pinned in both locales so the pair cannot silently swap.
    for (final locale in ['en', 'zh']) {
      testWidgets('both prompts render ($locale)', (tester) async {
        final l10n = await pumpVoiceSettings(tester, locale: locale);

        expect(find.text(l10n.settingsVoiceNoInputModel), findsOneWidget);
        expect(find.text(l10n.settingsVoiceNoReadAloudVoice), findsOneWidget);
        // No read-aloud voice means no speed control and no Voice row, so the
        // cards are not sitting beside the controls they replace.
        expect(find.text(l10n.settingsVoiceSpeakingSpeed), findsNothing);
        expect(find.text(l10n.callVoice), findsNothing);
      });
    }

    testWidgets('a cloud read-aloud model brings back the speed control', (
      tester,
    ) async {
      // `ttsSupported` counts a cloud selection, not just an installed on-device
      // voice: the regression this pins is a cloud-only setup being told to
      // download a model and never seeing the speed slider at all.
      final l10n = await pumpVoiceSettings(
        tester,
        locale: 'zh',
        providers: [
          _cloudProvider(id: 'p-tts', name: 'My Voices', vendor: 'openai'),
        ],
        models: [
          const ent.Model(
            id: 'm-tts',
            providerId: 'p-tts',
            apiName: 'tts-1',
            displayName: 'Speech HD',
            kind: ModelKind.tts,
          ),
        ],
        prefs: {SpeechBackendResolver.kReadAloudModel: 'p-tts/m-tts'},
      );

      expect(find.text(l10n.settingsVoiceSpeakingSpeed), findsOneWidget);
      expect(find.text(l10n.settingsVoiceNoReadAloudVoice), findsNothing);
      // The STT half is independent — still unavailable.
      expect(find.text(l10n.settingsVoiceNoInputModel), findsOneWidget);
    });
  });

  group('the section labels and static copy come from the catalog', () {
    // The chrome around the behavioral rows: the title, explanation, and the
    // two section labels. Asserted per locale, and the Chinese case also
    // asserts the ENGLISH set is absent — a delegate that silently fell back to
    // the template would pass every English assertion above.

    /// Every chrome string as it is RENDERED, for [l10n].
    ///
    /// `SettingsSectionLabel` upper-cases its own label, so a section heading is
    /// on screen as `VOICE INPUT (STT)`, not as the catalog spells it. Modelled
    /// here rather than asserted loosely, so the check stays exact — and note
    /// `toUpperCase()` is a no-op on Chinese, which is why the two locales can
    /// share one shape.
    List<String> chromeOf(AppLocalizations l10n) => [
      l10n.settingsVoice,
      l10n.settingsVoiceExplanation,
      l10n.settingsVoiceInputSttShort.toUpperCase(),
      l10n.settingsVoiceReadAloudTtsShort.toUpperCase(),
    ];

    testWidgets('the en screen renders the en chrome', (tester) async {
      final en = await pumpVoiceSettings(tester, locale: 'en');
      for (final s in chromeOf(en)) {
        expect(find.text(s), findsWidgets, reason: '"$s" is missing in en');
      }
    });

    testWidgets('the zh screen renders the zh chrome and no en chrome', (
      tester,
    ) async {
      final zh = await pumpVoiceSettings(tester, locale: 'zh');
      for (final s in chromeOf(zh)) {
        expect(find.text(s), findsWidgets, reason: '"$s" is missing in zh');
      }
      // The English catalog is read through the delegate rather than by pumping
      // a second screen: one test opens one database.
      final en = await AppLocalizations.delegate.load(const Locale('en'));
      for (final s in chromeOf(en)) {
        expect(
          find.text(s),
          findsNothing,
          reason: '"$s" is English copy still on the Chinese screen',
        );
      }
    });
  });
}
