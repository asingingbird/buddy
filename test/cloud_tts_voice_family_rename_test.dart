import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// OpenAI TTS and Gemini TTS behind one OpenAI-compatible gateway take
/// different voice names, and each rejects the other's. Renaming a model across
/// the two families clears its voices, its pick and its Call voice on Save
/// (owner, 2026-11-06, SPEECH-27.5).
void main() {
  const modelId = 'reader';
  const speakersKey = 'model.$modelId.speakers';
  const selectedKey = 'model.$modelId.speaker.selected';
  const callVoiceKey = '${SpeechBackendResolver.kCallTtsVoicePrefix}.$modelId';

  Future<(ProviderContainer, AppDatabase)> pumpSection(
    WidgetTester tester, {
    required String apiName,
    required List<String> voices,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    final scope = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final repo = scope.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'gateway',
        name: 'Cloud Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://gateway.example.com/v1',
        keyRef: 'gateway.key',
        extraHeaders: {'x-voice-vendor': 'openai'},
      ),
    );
    await repo.upsertModel(
      ent.Model(
        id: modelId,
        providerId: 'gateway',
        apiName: apiName,
        displayName: 'Reading voice',
        kind: ModelKind.tts,
      ),
    );
    final settings = scope.read(settingsRepoProvider);
    await settings.setString(
      speakersKey,
      jsonEncode([
        for (final voice in voices)
          Speaker(
            name: voice,
            voiceId: voice,
            gender: SpeakerGender.unspecified,
            description: '',
          ).toJson(),
      ]),
    );
    await settings.setString(selectedKey, voices.first);
    await settings.setString(callVoiceKey, voices.first);
    await scope.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(
        scope,
        const SingleChildScrollView(child: CloudSpeechModelsSection()),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cloud Gateway'));
    await tester.pumpAndSettle();
    return (scope, db);
  }

  Future<void> renameAndSave(WidgetTester tester, String apiName) async {
    await tester.tap(findTooltip('Edit model'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'API name'), apiName);
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
  }

  for (final (from, to, voices) in [
    ('tts-1', 'gateway/google/gemini-3.8-flash-tts', ['alloy', 'echo', 'nova']),
    ('gemini-3.8-flash-lite-tts', 'gpt-4o-mini-tts', ['Kore', 'Puck']),
  ]) {
    testWidgets(
      'renaming $from to $to clears its voices, pick and Call voice',
      (tester) async {
        final (scope, db) = await pumpSection(
          tester,
          apiName: from,
          voices: voices,
        );
        await renameAndSave(tester, to);

        final settings = scope.read(settingsRepoProvider);
        expect(
          Speaker.parseList(await settings.getString(speakersKey)),
          isEmpty,
        );
        expect(await settings.getString(selectedKey), isNull);
        expect(await settings.getString(callVoiceKey), isNull);
        // Read-aloud now sends no voice, so the adapter picks one the new
        // model accepts.
        expect(
          await SpeechBackendResolver.readAloudVoiceOf(settings, modelId),
          isNull,
        );

        // Reopened, the dialog lists none of the old family's voices.
        await tester.tap(findTooltip('Edit model'));
        await tester.pumpAndSettle();
        for (final voice in voices) {
          expect(find.text(voice), findsNothing, reason: voice);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        scope.dispose();
        await db.close();
      },
    );
  }

  testWidgets('renaming within one voice family keeps its voices', (
    tester,
  ) async {
    final (scope, db) = await pumpSection(
      tester,
      apiName: 'tts-1',
      voices: ['alloy', 'echo'],
    );
    await renameAndSave(tester, 'tts-1-hd');

    final settings = scope.read(settingsRepoProvider);
    expect(
      [
        for (final speaker in Speaker.parseList(
          await settings.getString(speakersKey),
        ))
          speaker.voiceId,
      ],
      ['alloy', 'echo'],
    );
    expect(await settings.getString(selectedKey), 'alloy');
    expect(await settings.getString(callVoiceKey), 'alloy');
    await tester.pumpWidget(const SizedBox.shrink());
    scope.dispose();
    await db.close();
  });
}
