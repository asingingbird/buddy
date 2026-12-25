import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_backend_resolver.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/tts_voice_picker.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

/// The voice screen reconciles installed models from the app-support dir:
/// point it at an empty temp dir.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

/// The gap between [trailing]'s right edge and the right edge of the
/// [ListTile] it ends.
double _inset(WidgetTester tester, Finder trailing) {
  final tile = find.ancestor(of: trailing, matching: find.byType(ListTile));
  return tester.getRect(tile.first).right - tester.getRect(trailing).right;
}

/// UNC-214 + CALL-39.10 (owner, 2026-11-11, A): the voice picker and Call's
/// Language and Level tabs ended their ✓ 8 px from the sheet's edge, where
/// the model, agent and Convert pickers, Call's own Models tab and every
/// other list end their ✓ or chevron at the theme's 16 px. They now take the
/// theme's 16 px too.
void main() {
  testWidgets('UNC-214: Call\'s Language, Voice and Level ✓ end 16 px from '
      'the sheet\'s edge, as its Models chevrons do', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
      ],
    );
    addTearDown(container.dispose);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const CallScreen(),
        scaffold: true,
        theme: AppTheme.light(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();

    final sheet = find.byType(TabBarView);
    final chevrons = find.descendant(
      of: sheet,
      matching: find.byIcon(AppIcons.chevron),
    );
    expect(chevrons, findsWidgets);
    for (var i = 0; i < chevrons.evaluate().length; i++) {
      expect(
        _inset(tester, chevrons.at(i)),
        moreOrLessEquals(16, epsilon: 0.01),
        reason: 'Models',
      );
    }
    for (final tab in [l10n.callLanguage, l10n.callVoice, l10n.callLevel]) {
      await tester.tap(find.text(tab));
      await tester.pumpAndSettle();
      final tick = find.descendant(
        of: sheet,
        matching: find.byIcon(AppIcons.statusCheck),
      );
      expect(tick, findsOneWidget, reason: tab);
      expect(
        _inset(tester, tick),
        moreOrLessEquals(16, epsilon: 0.01),
        reason: tab,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('UNC-214: a cloud model\'s voice list ends its ✓ 16 px from '
      'the sheet\'s edge', (tester) async {
    final dir = Directory.systemTemp.createTempSync('tickinset');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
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
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(container.dispose);
    final settings = container.read(settingsRepoProvider);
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
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const VoiceSettingsScreen(),
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();
    for (var i = 0; i < 12; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -400));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.text('Voice'));
    await tester.pumpAndSettle();

    final tick = find.descendant(
      of: find.byType(TtsVoicePicker),
      matching: find.byIcon(AppIcons.statusCheck),
    );
    expect(tick, findsOneWidget);
    expect(_inset(tester, tick), moreOrLessEquals(16, epsilon: 0.01));
    expect(tester.takeException(), isNull);
  });

  // The owner (2026-11-14): an inset divider stops 16 px from both of its
  // card's edges, not the left one only; Voice & speech's input card has the
  // app's other inset dividers.
  testWidgets('Voice & speech: the input card\'s dividers stop 16 px from '
      'both of its edges', (tester) async {
    final dir = Directory.systemTemp.createTempSync('dividerinset');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const VoiceSettingsScreen(),
        theme: AppTheme.light(),
      ),
    );
    await tester.pumpAndSettle();

    final inset = find.byWidgetPredicate(
      (w) => w is Divider && (w.indent ?? 0) > 0,
    );
    expect(inset, findsNWidgets(2));
    for (final element in inset.evaluate()) {
      final divider = find.byElementPredicate((e) => e == element);
      final line = tester.getRect(
        find.descendant(of: divider, matching: find.byType(DecoratedBox)),
      );
      final card = tester.getRect(
        find.ancestor(of: divider, matching: find.byType(SettingsCard)),
      );
      expect(line.left - card.left, moreOrLessEquals(16), reason: '$line');
      expect(card.right - line.right, moreOrLessEquals(16), reason: '$line');
    }
    expect(tester.takeException(), isNull);
  });
}
