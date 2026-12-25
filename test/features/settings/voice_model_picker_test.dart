import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../support/l10n_host.dart';

/// The Dictation and Live STT pickers are the shared model picker: one list,
/// no On-device/Cloud tabs, each row with its provider and its automatic voice
/// tags. Cloud models keep their vendor's mode: Dictation offers batch models,
/// Live STT streaming ones, and a model whose mode is unknown is offered to
/// both.

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

const _provider = ent.Provider(
  id: 'p-stt',
  name: 'Nova Speech',
  kind: ProviderKind.openAiCompatible,
  baseUrl: 'https://speech.example.com',
  extraHeaders: {'x-voice-vendor': 'openai'},
  keyRef: 'k-p-stt',
  enabled: true,
);

ent.Model _stt(String id, String name, [List<String> tagIds = const []]) =>
    ent.Model(
      id: id,
      providerId: _provider.id,
      apiName: id,
      displayName: name,
      kind: ModelKind.stt,
      tagIds: tagIds,
    );

void main() {
  setUp(() {
    final dir = Directory.systemTemp.createTempSync('voice_mode_label');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
  });

  Future<AppLocalizations> openPicker(
    WidgetTester tester, {
    required String locale,
    bool live = false,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(_provider);
    for (final model in [
      _stt('both', 'Nova 2', ['mode:batch+streaming']),
      _stt('batch', 'Nova Batch', ['mode:batch']),
      _stt('stream', 'Nova Stream', ['mode:streaming']),
      _stt('unknown', 'Whisper'),
    ]) {
      await repo.upsertModel(model);
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
      ],
    );
    addTearDown(container.dispose);
    await tester.binding.setSurfaceSize(const Size(900, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const VoiceSettingsScreen(),
        locale: Locale(locale),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(Locale(locale));
    await tester.tap(
      find
          .text(
            live
                ? l10n.settingsVoiceLiveSttModel
                : l10n.settingsVoiceDictationModel,
          )
          .first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(ModelPickerSheet), findsOneWidget);
    expect(find.byType(TabBar), findsNothing);
    return l10n;
  }

  // The sheet is shorter than its list, so rows below the fold are built but
  // offstage: look at all of them.
  Finder row(String name) => find.ancestor(
    of: find.descendant(
      of: find.byType(ModelPickerSheet),
      matching: find.text(name, skipOffstage: false),
      skipOffstage: false,
    ),
    matching: find.byType(ListTile, skipOffstage: false),
  );

  Finder inRow(String name, String text) => find.descendant(
    of: row(name),
    matching: find.text(text, skipOffstage: false),
    skipOffstage: false,
  );

  for (final locale in ['en', 'zh']) {
    testWidgets('a row shows its provider and localized voice tags ($locale)', (
      tester,
    ) async {
      final l10n = await openPicker(tester, locale: locale);
      expect(find.textContaining(_provider.name), findsWidgets);
      for (final tag in ['STT', l10n.tagLabelLive, l10n.tagLabelBatch]) {
        expect(inRow('Nova 2', tag), findsOneWidget);
      }
      if (locale == 'zh') {
        expect(find.text('Live'), findsNothing);
        expect(find.text('Batch'), findsNothing);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Dictation offers batch and unknown-mode cloud models', (
    tester,
  ) async {
    await openPicker(tester, locale: 'en');
    expect(row('Nova 2'), findsOneWidget);
    expect(row('Nova Batch'), findsOneWidget);
    expect(row('Whisper'), findsOneWidget);
    expect(row('Nova Stream'), findsNothing);
  });

  testWidgets('Live STT offers streaming and unknown-mode cloud models', (
    tester,
  ) async {
    final l10n = await openPicker(tester, locale: 'en', live: true);
    expect(row(l10n.settingsVoiceSameAsDictation), findsOneWidget);
    expect(row('Nova 2'), findsOneWidget);
    expect(row('Nova Stream'), findsOneWidget);
    expect(row('Whisper'), findsOneWidget);
    expect(row('Nova Batch'), findsNothing);
  });
}
