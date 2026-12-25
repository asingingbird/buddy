// The shared voice picker (Voice & speech › Voice, Call's Voice tab): a voice
// whose save fails keeps the tick on the stored voice and says “Could not
// save the setting.” / “未能保存该设置。”, kept in Notifications, as every
// other setting on Voice & speech does (the owner's SET-54.15 A,
// 2026-11-28).
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/call/call_voices.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Settings whose writes of the keys in [failing] throw, as a full disk's.
class _Settings extends SettingsRepo {
  _Settings(super.db);

  final failing = <String>{};

  @override
  Future<void> setString(String key, String value) async {
    if (failing.contains(key)) throw const FileSystemException('disk full');
    return super.setString(key, value);
  }
}

/// The on-device voice's store: [ttsSpeakerPref] and [callTtsSpeakerPref]
/// read it, and their setters throw while [failing].
class _Speech implements SpeechService {
  final stored = <TtsVoicePreferenceScope, int>{};
  var failing = false;

  @override
  Future<int> ttsSpeakerPref() async =>
      stored[TtsVoicePreferenceScope.readAloud]!;
  @override
  Future<int> callTtsSpeakerPref() async =>
      stored[TtsVoicePreferenceScope.call]!;
  @override
  Future<void> setTtsSpeakerPref(int sid) async {
    if (failing) throw const FileSystemException('disk full');
    stored[TtsVoicePreferenceScope.readAloud] = sid;
  }

  @override
  Future<void> setCallTtsSpeakerPref(int sid) async {
    if (failing) throw const FileSystemException('disk full');
    stored[TtsVoicePreferenceScope.call] = sid;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late AppDatabase db;
  late _Settings settings;
  late _Speech speech;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    settings = _Settings(db);
    speech = _Speech();
  });

  Future<void> pumpPicker(
    WidgetTester tester,
    TtsVoicePreferenceScope scope,
    Locale locale,
  ) async {
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(settings),
        speechServiceProvider.overrideWithValue(speech),
        // The app's language, which words the notice.
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(locale),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        TtsVoicePicker(scope: scope, onSelected: () => selections++),
        locale: locale,
        scaffold: true,
      ),
    );
    await tester.runAsync(() => pumpEventQueue(times: 50));
    await tester.pumpAndSettle();
  }

  Future<void> closeDb(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  }

  List<String> notices() => [
    for (final n in container.read(notificationServiceProvider)) n.message,
  ];

  /// The names of the ticked rows.
  List<String> ticked(WidgetTester tester) => [
    for (final tile in tester.widgetList<ListTile>(find.byType(ListTile)))
      if (tile.selected)
        for (final t in tester.widgetList<Text>(
          find.descendant(of: find.byWidget(tile), matching: find.byType(Text)),
        ))
          ?t.data,
  ];

  for (final scope in TtsVoicePreferenceScope.values) {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      final name = '${scope.name}, ${locale.languageCode}';

      testWidgets('a cloud voice whose save fails keeps the stored voice '
          'ticked and says so ($name)', (tester) async {
        selections = 0;
        await tester.runAsync(() async {
          final models = ProviderContainer(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
          );
          final repo = models.read(providerRepoProvider);
          await repo.upsertProvider(
            const ent.Provider(
              id: 'p-cloud',
              name: 'ElevenLabs',
              kind: ProviderKind.openAiCompatible,
              baseUrl: 'https://api.elevenlabs.io',
              keyRef: 'k',
              extraHeaders: {'x-voice-vendor': 'elevenlabs'},
            ),
          );
          await repo.upsertModel(
            const ent.Model(
              id: 'm-tts',
              providerId: 'p-cloud',
              apiName: 'eleven_multilingual_v2',
              displayName: 'Multilingual v2',
              kind: ModelKind.tts,
            ),
          );
          models.dispose();
          await settings.setString(
            SpeechBackendResolver.kReadAloudModel,
            'p-cloud/m-tts',
          );
          await settings.setString(
            'model.m-tts.speakers',
            '[{"voiceId":"v-rachel","name":"Rachel"},'
                '{"voiceId":"v-adam","name":"Adam"}]',
          );
          await settings.setString('model.m-tts.speaker.selected', 'v-rachel');
          await settings.setString('call.tts.voice.m-tts', 'v-rachel');
        });
        final key = scope == TtsVoicePreferenceScope.call
            ? 'call.tts.voice.m-tts'
            : 'model.m-tts.speaker.selected';
        await pumpPicker(tester, scope, locale);
        expect(ticked(tester), ['Rachel']);

        settings.failing.add(key);
        await tester.tap(find.text('Adam'));
        await tester.runAsync(() => pumpEventQueue(times: 50));
        await tester.pumpAndSettle();
        // Before: an uncaught error, no word, and the tick on Rachel.
        expect(tester.takeException(), isNull);
        expect(ticked(tester), ['Rachel']);
        expect(
          find.descendant(
            of: find.widgetWithText(ListTile, 'Rachel'),
            matching: find.byIcon(AppIcons.statusCheck),
          ),
          findsOneWidget,
        );
        expect(
          await tester.runAsync(() => settings.getString(key)),
          'v-rachel',
        );
        expect(notices(), [l10n.settingSaveFailed]);
        expect(selections, 0, reason: 'the sheet stays open on a failure');

        // A save that works moves the tick.
        settings.failing.clear();
        await tester.tap(find.text('Adam'));
        await tester.runAsync(() => pumpEventQueue(times: 50));
        await tester.pumpAndSettle();
        expect(ticked(tester), ['Adam']);
        expect(await tester.runAsync(() => settings.getString(key)), 'v-adam');
        expect(selections, 1);
        await closeDb(tester);
      });

      testWidgets('an on-device voice whose save fails keeps the stored voice '
          'ticked and says so ($name)', (tester) async {
        selections = 0;
        final first = kCallVoicesEn.first;
        final other = kCallVoicesEn[1];
        speech.stored[scope] = first.sid;
        await pumpPicker(tester, scope, locale);
        bool tickedRow(CallVoice v) => tester
            .widgetList<ListTile>(find.byType(ListTile))
            .elementAt(kCallVoicesEn.indexOf(v))
            .selected;
        expect(tickedRow(first), isTrue);

        speech.failing = true;
        await tester.tap(find.byType(ListTile).at(1));
        await tester.runAsync(() => pumpEventQueue(times: 50));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(tickedRow(first), isTrue);
        expect(tickedRow(other), isFalse);
        expect(speech.stored[scope], first.sid);
        expect(notices(), [l10n.settingSaveFailed]);
        expect(selections, 0);

        speech.failing = false;
        await tester.tap(find.byType(ListTile).at(1));
        await tester.runAsync(() => pumpEventQueue(times: 50));
        await tester.pumpAndSettle();
        expect(tickedRow(other), isTrue);
        expect(speech.stored[scope], other.sid);
        expect(selections, 1);
        await closeDb(tester);
      });
    }
  }
}

var selections = 0;
