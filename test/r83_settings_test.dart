import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/model_download_coordinator.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Coordinator extends ModelDownloadCoordinator {
  @override
  Map<String, ModelDownloadState> build() {
    super.build();
    return const {};
  }
}

void main() {
  // XC-68.5 A: in Chinese a space parts the verb from the model's name in
  // the model buttons' spoken names, as in every other such button name
  // (UNC-225 C). They were joined: 删除PP-OCRv6, 查看Kokoro详情.
  group('XC-68.5 A: Chinese model button names are spaced', () {
    test('every spoken model name, and English unchanged', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(zh.modelNamedDownload('SenseVoice'), '下载 SenseVoice');
      expect(zh.modelNamedDetails('Kokoro'), '查看 Kokoro 详情');
      expect(zh.modelNamedDelete('PP-OCRv6'), '删除 PP-OCRv6');
      expect(zh.modelNamedResume('SenseVoice'), '继续下载 SenseVoice');
      // The owner's XC-72.12 A (2026-11-28): Discard's spoken name says
      // what its tooltip, dialog and pop-up say, 放弃, not 丢弃.
      expect(zh.modelNamedDiscard('SenseVoice'), '放弃 SenseVoice 的部分下载');
      expect(zh.modelNamedPause('SenseVoice'), '暂停下载 SenseVoice');
      expect(zh.modelNamedStop('SenseVoice'), '停止下载 SenseVoice');
      expect(zh.modelNamedRedownload('PP-OCRv6'), '重新下载 PP-OCRv6');
      // As the other button names already were.
      expect(zh.deleteNamed('Work'), '删除 Work');
      final en = lookupAppLocalizations(const Locale('en'));
      expect(en.modelNamedDownload('SenseVoice'), 'Download SenseVoice');
      expect(en.modelNamedDetails('Kokoro'), 'View details for Kokoro');
      expect(en.modelNamedDelete('PP-OCRv6'), 'Delete PP-OCRv6');
      expect(en.modelNamedDiscard('SenseVoice'), 'Discard SenseVoice download');
      expect(en.modelNamedRedownload('PP-OCRv6'), 'Download PP-OCRv6 again');
    });

    testWidgets('a speech model card speaks the spaced names', (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        OrtSupport.debugOverride(true);
        addTearDown(() => OrtSupport.debugOverride(null));
        final sense = SpeechModelCatalog.byId('sherpa-sensevoice-int8')!;
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            unusedSpeechModelsProvider.overrideWith((ref) async => const []),
            speechCatalogProvider.overrideWith(
              (ref) async => [CatalogEntry(model: sense, download: null)],
            ),
            modelDownloadCoordinatorProvider.overrideWith(_Coordinator.new),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              locale: const Locale('zh'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: const Scaffold(
                body: SingleChildScrollView(child: VoiceModelsSection()),
              ),
            ),
          ),
        );
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        final name = sense.displayName;
        expect(find.bySemanticsLabel('下载 $name'), findsOneWidget);
        expect(find.bySemanticsLabel('查看 $name 详情'), findsOneWidget);
        expect(find.bySemanticsLabel('下载$name'), findsNothing);
      } finally {
        semantics.dispose();
      }
    });
  });
}
