import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A cloud voice row's secondary line, measured on the rendered picker.
///
/// The gender half of that line used to come from `SpeakerGender.name` — the
/// Dart identifier, which is what `model.<id>.speakers` persists and what the
/// vendor ranking matches — so a Chinese picker listed "female • Calm narrator".
/// The same identifier, Title-cased, was the whole tooltip on the speaker pills
/// in the cloud model dialog.
///
/// A resolver unit test proves `speakerGenderLabel` returns Chinese; this proves
/// the row calls it, and that the DESCRIPTION beside it — the vendor's own words —
/// is passed through untranslated.
void main() {
  /// The picker with two imported voices, at [locale].
  Future<AppLocalizations> pumpPicker(
    WidgetTester tester, {
    required String locale,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);

    final settings = container.read(settingsRepoProvider);
    // The selected model exists: a deleted one is no cloud choice and lists the
    // on-device voices (owner, 2026-11-06, SET-25).
    final models = container.read(providerRepoProvider);
    await models.upsertProvider(
      const ent.Provider(
        id: 'p-cloud',
        name: 'ElevenLabs',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.elevenlabs.io',
        keyRef: 'k',
        extraHeaders: {'x-voice-vendor': 'elevenlabs'},
      ),
    );
    await models.upsertModel(
      const ent.Model(
        id: 'm-tts',
        providerId: 'p-cloud',
        apiName: 'eleven_multilingual_v2',
        displayName: 'Multilingual v2',
        kind: ModelKind.tts,
      ),
    );
    await settings.setString(
      SpeechBackendResolver.kReadAloudModel,
      'p-cloud/m-tts',
    );
    await settings.setString(
      'model.m-tts.speakers',
      '[{"voiceId":"v-rachel","name":"Rachel","gender":"female",'
          '"description":"Calm narrator"},'
          '{"voiceId":"v-adam","name":"Adam","gender":"male",'
          '"description":"Deep timbre"}]',
    );
    await settings.setString('model.m-tts.speaker.selected', 'v-rachel');

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const TtsVoicePicker(),
        locale: Locale(locale),
        scaffold: true,
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    return AppLocalizations.delegate.load(Locale(locale));
  }

  testWidgets('a zh row names the gender in Chinese, the voice as imported', (
    tester,
  ) async {
    final zh = await pumpPicker(tester, locale: 'zh');

    // The rows are there, named by what the vendor called each voice.
    expect(find.text('Rachel'), findsOneWidget);
    expect(find.text('Adam'), findsOneWidget);
    // The secondary line resolves the gender and keeps the vendor's own words.
    expect(
      find.text(
        '${speakerGenderLabel(zh, SpeakerGender.female)} • '
        'Calm narrator',
      ),
      findsOneWidget,
      reason: 'the row must render through speakerGenderLabel',
    );
    expect(
      find.text('${speakerGenderLabel(zh, SpeakerGender.male)} • Deep timbre'),
      findsOneWidget,
    );
    // Neither the identifier nor its Title-cased form — the two shapes that
    // shipped — appears anywhere on the Chinese screen.
    for (final gone in ['female • Calm narrator', 'Female • Calm narrator']) {
      expect(
        find.text(gone),
        findsNothing,
        reason: '"$gone" is the stored value, not copy',
      );
    }
  });

  testWidgets('the en row reads as English', (tester) async {
    await pumpPicker(tester, locale: 'en');

    expect(find.text('Female • Calm narrator'), findsOneWidget);
    expect(find.text('Male • Deep timbre'), findsOneWidget);
  });
}
