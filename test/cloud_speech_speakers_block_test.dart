import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/llm_error.dart';
import 'package:buddy/domain/speech/speaker.dart';
import 'package:buddy/features/settings/cloud_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/cloud/adapters/elevenlabs_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/adapters/openai_speech_adapter.dart';
import 'package:buddy/services/speech/cloud/cloud_speech_adapter.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/pill_list_editor.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

// The Speakers block of a cloud text-to-speech model: importing and browsing
// the vendor's voices, the speaker form, and the model dialog writing the
// staged speakers only on Save.

Future<void> _pumpWireUntil(
  WidgetTester tester,
  bool Function() ready,
  String reason,
) async {
  // Dio and repository work can enqueue fake-clock timers before handing off
  // to the wire. A runAsync-only wait does not advance those timers.
  for (var frame = 0; frame < 500 && !ready(); frame++) {
    await tester.pump(const Duration(milliseconds: 10));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 1)),
    );
  }
  expect(ready(), isTrue, reason: reason);
}

/// Holds every voices request open until the test answers it.
class _HeldVoiceWire implements HttpClientAdapter {
  final responses = <Completer<ResponseBody>>[];
  final cancelled = <bool>[];
  final arrived = Completer<void>();

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final index = responses.length;
    final response = Completer<ResponseBody>();
    responses.add(response);
    cancelled.add(false);
    cancelFuture?.then((_) => cancelled[index] = true);
    if (!arrived.isCompleted) arrived.complete();
    return response.future;
  }

  void complete(int index, {bool failure = false}) {
    responses[index].complete(
      ResponseBody.fromString(
        failure
            ? '{"error":"late private failure"}'
            : '{"voices":[{"voice_id":"late","name":"Late voice","labels":{"gender":"female"}}]}',
        failure ? 500 : 200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      ),
    );
  }

  @override
  void close({bool force = false}) {}
}

/// The real OpenAI voice list (fixed, so no network), counting requests.
class _CountingOpenAiSpeech extends OpenAiSpeechAdapter {
  var voiceRequests = 0;

  @override
  Future<List<CloudVoiceInfo>> listVoices(
    CloudSpeechConfig cfg, {
    CancelToken? cancelToken,
  }) {
    voiceRequests++;
    return super.listVoices(cfg, cancelToken: cancelToken);
  }
}

void main() {
  late AppDatabase db;
  late ProviderRepo repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
  });

  tearDown(() async {
    await db.close();
  });

  for (final action in ['import', 'browse']) {
    for (final exit in ['stop', 'dispose', if (action == 'browse') 'dismiss']) {
      for (final failure in [false, true]) {
        testWidgets(
          '$action voices $exit cancels HTTP and rejects late ${failure ? 'failure' : 'voices'}',
          (tester) async {
            FlutterSecureStorage.setMockInitialValues({
              'buddy.secret.voice.key': 'secret',
            });
            final wire = _HeldVoiceWire();
            final dio = Dio()..httpClientAdapter = wire;
            addTearDown(() => dio.close(force: true));
            final container = ProviderContainer(
              overrides: [
                appDatabaseProvider.overrideWithValue(db),
                secureKeyStoreProvider.overrideWithValue(
                  KeyringSecureKeyStore(),
                ),
                cloudSpeechAdaptersProvider.overrideWithValue({
                  'elevenlabs': ElevenLabsSpeechAdapter(dio: dio),
                }),
              ],
            );
            addTearDown(container.dispose);
            final locale = exit == 'stop'
                ? const Locale('zh')
                : const Locale('en');
            final l10n = await AppLocalizations.delegate.load(locale);
            var changes = 0;
            await tester.pumpWidget(
              l10nProviderHost(
                container,
                SpeakersBlock(
                  modelId: 'cancelled-voices',
                  provider: const ent.Provider(
                    id: 'cloud',
                    name: 'ElevenLabs',
                    kind: ProviderKind.openAiCompatible,
                    baseUrl: 'https://api.elevenlabs.io',
                    keyRef: 'voice.key',
                    extraHeaders: {'x-voice-vendor': 'elevenlabs'},
                  ),
                  onChanged: (_, _) => changes++,
                ),
                locale: locale,
                scaffold: true,
              ),
            );
            await tester.pumpAndSettle();
            final baseline = changes;
            await tester.tap(
              findTooltip(
                action == 'import'
                    ? l10n.settingsVoiceImportTopVoices
                    : l10n.settingsVoiceBrowseVoices,
              ),
            );
            await _pumpWireUntil(
              tester,
              () => wire.arrived.isCompleted,
              'The GUI action must start the actual Dio transport before Stop',
            );
            await tester.pump(const Duration(milliseconds: 300));
            expect(find.byType(CircleStopButton), findsOneWidget);
            if (action == 'browse') {
              final importButton = tester.widget<IconButton>(
                find.byWidgetPredicate(
                  (widget) =>
                      widget is IconButton &&
                      widget.tooltip == l10n.settingsVoiceImportTopVoices,
                ),
              );
              expect(
                importButton.onPressed,
                isNotNull,
                reason: 'Browse is not the quick-import busy state',
              );
            }
            if (exit == 'stop') {
              await tester.tap(find.byType(CircleStopButton));
            } else if (exit == 'dismiss') {
              Navigator.of(tester.element(find.byType(CircleStopButton))).pop();
            } else {
              await tester.pumpWidget(
                l10nProviderHost(container, const SizedBox(), locale: locale),
              );
            }
            await _pumpWireUntil(
              tester,
              () => wire.cancelled.single,
              'Stop/dispose/dismiss must cancel the held Dio transport',
            );
            await tester.pumpAndSettle();
            expect(
              wire.cancelled.single,
              isTrue,
              reason: 'Stop/dispose/dismiss must reach Dio transport',
            );
            wire.complete(0, failure: failure);
            await tester.pumpAndSettle();
            expect(changes, baseline);
            expect(
              await container
                  .read(settingsRepoProvider)
                  .getString('model.cancelled-voices.speakers'),
              isNull,
            );
            expect(
              await container
                  .read(settingsRepoProvider)
                  .getString('model.cancelled-voices.speaker.selected'),
              isNull,
            );
            expect(container.read(notificationServiceProvider), isEmpty);
            expect(
              container.read(notificationServiceProvider.notifier).pendingToast,
              isNull,
            );
            expect(find.text(l10n.speechVoicesImportNone), findsNothing);
            expect(find.text('Late voice'), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  for (final action in ['import', 'browse']) {
    testWidgets('REG171 $action voices explains a refused redirect', (
      tester,
    ) async {
      final container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
      final l10n = await AppLocalizations.delegate.load(const Locale('en'));
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          SpeakersBlock(
            modelId: 'redirected-voices',
            fetchVoices: ({cancelToken}) async => throw const LlmError(
              LlmErrorKind.network,
              'https://elsewhere.example',
              httpStatus: 302,
              providerCode: 'endpoint_redirect',
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        findTooltip(
          action == 'import'
              ? l10n.settingsVoiceImportTopVoices
              : l10n.settingsVoiceBrowseVoices,
        ),
      );
      await tester.pumpAndSettle();
      final remedy = l10n.endpointRedirectRefused('https://elsewhere.example');
      if (action == 'import') {
        expect(
          container.read(notificationServiceProvider).single.message,
          remedy,
        );
      } else {
        expect(find.text(remedy), findsOneWidget);
        expect(find.text(l10n.settingsVoiceNoVoicesForProvider), findsNothing);
      }
    });
  }

  testWidgets('Browse selection uses FilledButton and stages chosen voices', (
    tester,
  ) async {
    final result = Completer<List<CloudVoiceInfo>>();
    LlmCancelToken? token;
    List<Speaker>? staged;
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        SpeakersBlock(
          modelId: 'chosen-voices',
          onChanged: (speakers, _) => staged = speakers,
          fetchVoices: ({cancelToken}) {
            token = cancelToken;
            return result.future;
          },
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(findTooltip(l10n.settingsVoiceBrowseVoices));
    await tester.pump(const Duration(milliseconds: 300));
    expect(token, isNotNull);
    result.complete(const [
      CloudVoiceInfo(voiceId: 'selected', name: 'Selected voice'),
    ]);
    await tester.pumpAndSettle();
    expect(find.byType(ElevatedButton), findsNothing);
    expect(
      find.widgetWithText(FilledButton, l10n.speechVoicesImportAction(0)),
      findsOneWidget,
    );
    await tester.tap(find.text('Selected voice'));
    await tester.pump();
    await tester.tap(
      find.widgetWithText(FilledButton, l10n.speechVoicesImportAction(1)),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TagPill, 'Selected voice'), findsOneWidget);
    expect(staged?.map((s) => s.voiceId), ['selected']);
    expect(
      await container
          .read(settingsRepoProvider)
          .getString('model.chosen-voices.speakers'),
      isNull,
      reason: 'the model dialog Save writes the staged voices',
    );
  });

  const speechProvider = ent.Provider(
    id: 'p-tts',
    name: 'Speech Voices',
    kind: ProviderKind.openAiCompatible,
    baseUrl: 'https://api.openai.com',
    keyRef: 'k-tts',
    extraHeaders: {'x-voice-vendor': 'openai'},
  );

  testWidgets('Speaker form primary action is FilledButton', (tester) async {
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const SpeakersBlock(
          modelId: 'speaker-form',
          provider: speechProvider,
          initialSpeakers: [],
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ActionChip, 'Add'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ElevatedButton),
      ),
      findsNothing,
    );
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
  });

  const speechModel = ent.Model(
    id: 'm-tts',
    providerId: 'p-tts',
    apiName: 'tts-1',
    displayName: 'Read aloud',
    kind: ModelKind.tts,
    tagIds: ['custom-tag-1'],
  );

  const alloy = Speaker(
    name: 'Alloy',
    voiceId: 'alloy',
    gender: SpeakerGender.neutral,
    description: 'Original voice',
  );

  const echo = Speaker(
    name: 'Echo',
    voiceId: 'echo',
    gender: SpeakerGender.male,
    description: 'Second voice',
  );

  /// OpenAI's fixed voice list, in its order.
  const openAiVoices = ['alloy', 'echo', 'fable', 'onyx', 'nova', 'shimmer'];

  late AppLocalizations en;
  setUpAll(() async {
    en = await AppLocalizations.delegate.load(const Locale('en'));
  });

  /// Pumps the cloud speech section with [speechProvider] expanded, holding
  /// [speechModel] (unless [withModel] is false) with its saved [speakers] and
  /// [selected] voice.
  Future<(ProviderContainer, _CountingOpenAiSpeech)> pumpSection(
    WidgetTester tester, {
    bool withModel = true,
    List<Speaker> speakers = const [],
    String? selected,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final voices = _CountingOpenAiSpeech();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        cloudSpeechAdaptersProvider.overrideWithValue({'openai': voices}),
      ],
    );
    addTearDown(container.dispose);
    await repo.upsertProvider(speechProvider);
    if (withModel) await repo.upsertModel(speechModel);
    final settings = container.read(settingsRepoProvider);
    if (speakers.isNotEmpty) {
      await settings.setString(
        'model.${speechModel.id}.speakers',
        jsonEncode([for (final s in speakers) s.toJson()]),
      );
    }
    if (selected != null) {
      await settings.setString(
        'model.${speechModel.id}.speaker.selected',
        selected,
      );
    }
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const SingleChildScrollView(child: CloudSpeechModelsSection()),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(speechProvider.name));
    await tester.pumpAndSettle();
    return (container, voices);
  }

  Future<void> tapVisible(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> openEditDialog(WidgetTester tester) async {
    await tapVisible(tester, findTooltip(en.modelActionEdit).hitTestable());
    expect(find.text(en.settingsVoiceEditSpeechModel), findsOneWidget);
  }

  Finder dialogSave() => find.widgetWithText(FilledButton, en.actionSave);

  Future<List<String>> savedVoiceIds(
    ProviderContainer c,
    String modelId,
  ) async {
    final json = await c
        .read(settingsRepoProvider)
        .getString('model.$modelId.speakers');
    return [for (final s in Speaker.parseList(json)) s.voiceId];
  }

  Future<String?> savedVoice(ProviderContainer c, String modelId) =>
      c.read(settingsRepoProvider).getString('model.$modelId.speaker.selected');

  for (final save in [false, true]) {
    testWidgets(
      'speech model dialog keeps quick-imported voices and the chosen one '
      'staged until Save (save=$save)',
      (tester) async {
        final (container, voices) = await pumpSection(
          tester,
          speakers: [alloy],
          selected: 'alloy',
        );
        await openEditDialog(tester);
        expect(
          voices.voiceRequests,
          0,
          reason: 'opening the dialog does not wait on the voice catalog',
        );
        await tapVisible(tester, findTooltip(en.settingsVoiceImportTopVoices));
        expect(voices.voiceRequests, 1);
        for (final voice in openAiVoices.skip(1)) {
          expect(find.widgetWithText(TagPill, voice), findsOneWidget);
        }
        await tapVisible(tester, find.widgetWithText(TagPill, 'echo'));
        expect(
          await savedVoice(container, speechModel.id),
          'alloy',
          reason: 'nothing is written before the dialog is submitted',
        );
        await tapVisible(
          tester,
          save
              ? dialogSave()
              : find.widgetWithText(TextButton, en.actionCancel),
        );
        expect(find.text(en.settingsVoiceEditSpeechModel), findsNothing);
        expect(
          await savedVoice(container, speechModel.id),
          save ? 'echo' : 'alloy',
        );
        expect(
          await savedVoiceIds(container, speechModel.id),
          save ? openAiVoices : ['alloy'],
        );
        final stored = (await repo.allModels()).singleWhere(
          (m) => m.id == speechModel.id,
        );
        expect(stored.tagIds, contains('custom-tag-1'));
      },
    );
  }

  testWidgets('Add speech model saves its imported voices and the chosen one', (
    tester,
  ) async {
    final (container, _) = await pumpSection(tester, withModel: false);
    await tapVisible(tester, find.widgetWithText(TextButton, en.providerModel));
    expect(
      find.text(en.settingsVoiceAddSpeechModel(speechProvider.name)),
      findsOneWidget,
    );
    await tapVisible(tester, find.text(en.settingsVoiceStt));
    await tapVisible(tester, find.text(en.settingsVoiceTts).last);
    await tester.enterText(
      find.widgetWithText(TextField, en.settingsVoiceDisplayName),
      'Story voice',
    );
    await tester.enterText(
      find.widgetWithText(TextField, en.modelApiName),
      'tts-1',
    );
    await tester.pumpAndSettle();
    await tapVisible(tester, findTooltip(en.settingsVoiceImportTopVoices));
    await tapVisible(tester, find.widgetWithText(TagPill, 'shimmer'));
    await tapVisible(tester, find.widgetWithText(FilledButton, en.actionAdd));

    final added = (await repo.allModels()).singleWhere(
      (m) => m.providerId == speechProvider.id,
    );
    expect(added.displayName, 'Story voice');
    expect(added.apiName, 'tts-1');
    expect(added.kind, ModelKind.tts);
    expect(await savedVoiceIds(container, added.id), openAiVoices);
    expect(await savedVoice(container, added.id), 'shimmer');
  });

  testWidgets('speech model dialog saves a speaker added by hand as chosen', (
    tester,
  ) async {
    final (container, _) = await pumpSection(tester);
    await openEditDialog(tester);
    await tapVisible(tester, find.widgetWithText(ActionChip, en.actionAdd));
    // Sentence case, like every other title (XC-05).
    expect(find.text(en.settingsVoiceAddSpeaker), findsOneWidget);
    final form = find.descendant(
      of: find.byType(AlertDialog).last,
      matching: find.byType(TextField),
    );
    // Name, Voice ID, Description.
    await tester.enterText(form.at(0), 'Custom Voice');
    await tester.enterText(form.at(1), 'custom-voice-id');
    await tester.pumpAndSettle();
    await tapVisible(
      tester,
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.widgetWithText(FilledButton, en.actionSave),
      ),
    );
    expect(find.text(en.settingsVoiceAddSpeaker), findsNothing);
    final chip = find.widgetWithText(TagPill, 'Custom Voice');
    expect(tester.widget<TagPill>(chip).selected, isTrue);
    expect(await savedVoiceIds(container, speechModel.id), isEmpty);
    await tapVisible(tester, dialogSave());

    expect(await savedVoice(container, speechModel.id), 'custom-voice-id');
    expect(await savedVoiceIds(container, speechModel.id), ['custom-voice-id']);
  });

  testWidgets(
    'removing the chosen speaker in the editor sheet chooses the next and '
    'saves',
    (tester) async {
      final (container, _) = await pumpSection(
        tester,
        speakers: [alloy, echo],
        selected: 'alloy',
      );
      await openEditDialog(tester);
      // The pencil raises the shared pill editor (owner, 2026-11-20).
      await tapVisible(tester, findTooltip(en.settingsVoiceEditSpeakers));
      final remove = find.descendant(
        of: find.byType(PillListEditor),
        matching: findTooltip(en.removeNamed('Alloy')),
      );
      expect(remove, findsOneWidget);
      expect(findTooltip(en.removeNamed('Echo')), findsOneWidget);
      await tapVisible(tester, remove);
      Navigator.of(tester.element(find.byType(PillListEditor))).pop();
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TagPill, 'Alloy'), findsNothing);
      expect(
        tester.widget<TagPill>(find.widgetWithText(TagPill, 'Echo')).selected,
        isTrue,
      );
      expect(await savedVoiceIds(container, speechModel.id), ['alloy', 'echo']);
      await tapVisible(tester, dialogSave());

      expect(await savedVoice(container, speechModel.id), 'echo');
      expect(await savedVoiceIds(container, speechModel.id), ['echo']);
    },
  );

  testWidgets(
    'speech model dialog Browse imports the ticked voice and Save keeps it',
    (tester) async {
      final (container, voices) = await pumpSection(
        tester,
        speakers: [alloy],
        selected: 'alloy',
      );
      await openEditDialog(tester);
      await tapVisible(tester, findTooltip(en.settingsVoiceBrowseVoices));
      expect(voices.voiceRequests, 1);
      expect(
        find.text(en.settingsVoiceVoicesForProvider(speechProvider.name)),
        findsOneWidget,
      );
      // Its name and its id read 'fable'; one tile holds both.
      await tapVisible(
        tester,
        find.widgetWithText(CheckboxListTile, 'fable').first,
      );
      await tapVisible(
        tester,
        find.widgetWithText(FilledButton, en.speechVoicesImportAction(1)),
      );
      expect(
        find.widgetWithText(TagPill, 'echo'),
        findsNothing,
        reason: 'only the ticked voice is imported',
      );
      await tapVisible(tester, find.widgetWithText(TagPill, 'fable'));
      await tapVisible(tester, dialogSave());

      expect(await savedVoice(container, speechModel.id), 'fable');
      expect(await savedVoiceIds(container, speechModel.id), [
        'alloy',
        'fable',
      ]);
    },
  );
}
