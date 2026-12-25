import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/settings/voice_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import '../../support/l10n_host.dart';

/// path_provider stub so any real speech-catalog read (which reconciles from
/// the app-support dir) resolves instead of hanging pumpAndSettle. Empty dir =
/// nothing reconciles.
class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    final dir = Directory.systemTemp.createTempSync('vmodels');
    addTearDown(() => dir.delete(recursive: true));
    PathProviderPlatform.instance = _FakePathProvider(dir.path);
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechCatalogProvider.overrideWith(
          (ref) => Future.value([
            CatalogEntry(
              model: const SpeechModel(
                id: 'test-stt',
                kind: ModelKind.stt,
                family: 'test',
                displayName: 'Test STT',
                summary: 'Test',
                sizeBytes: 100,
                languages: [],
                strengths: [],
                limitations: [],
                streaming: false,
              ),
            ),
            CatalogEntry(
              model: const SpeechModel(
                id: 'test-tts',
                kind: ModelKind.tts,
                family: 'test',
                displayName: 'Test TTS',
                summary: 'Test',
                sizeBytes: 100,
                languages: [],
                strengths: [],
                limitations: [],
                streaming: false,
              ),
            ),
          ]),
        ),
      ],
    );
  });

  tearDown(() async {
    await db.close();
    container.dispose();
  });

  testWidgets('voice settings no longer owns model installation', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation: '/voice',
      routes: [
        GoRoute(
          path: '/voice',
          builder: (context, state) => const VoiceSettingsScreen(),
        ),
      ],
    );

    // Hosted localized: both screens' copy is queued for AppLocalizations, and
    // this test navigates for real, so it needs the router flavour of the host.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nRouterHost(router),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    // The page drew its own model rows, so the absence checks below are
    // made on a page that rendered, not an empty one, a spinner or a load
    // error (SET-57 line 12). Read-aloud model sits below the 800x600 view.
    final l10n = lookupAppLocalizations(const Locale('en'));
    expect(
      find.widgetWithText(ListTile, l10n.settingsVoiceDictationModel),
      findsOneWidget,
    );
    final readAloud = find.widgetWithText(
      ListTile,
      l10n.settingsVoiceReadAloudModel,
    );
    await tester.scrollUntilVisible(
      readAloud,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(readAloud, findsOneWidget);

    // Verify old labels are gone
    expect(find.text('On-device models'), findsNothing);
    expect(find.text('CLOUD SPEECH (OPTIONAL)'), findsNothing);

    expect(find.text('Models'), findsNothing);
    expect(find.text('Manage on-device and cloud speech models'), findsNothing);
  });
}
