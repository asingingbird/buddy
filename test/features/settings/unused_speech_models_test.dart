import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/features/settings/unused_speech_models_section.dart';
import 'package:buddy/features/settings/voice_models_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/models/speech_model_catalog.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('shows a catalog replacement in ${locale.languageCode}', (
      tester,
    ) async {
      final replacement = SpeechModelCatalog.all.first;
      final container = ProviderContainer(
        overrides: [
          unusedSpeechModelsProvider.overrideWith(
            (ref) async => [
              UnusedSpeechModel(
                subpath: 'speech_models/archive-folder',
                modelId: 'retired-test',
                sizeBytes: 1024,
                directory: Directory('/unused'),
              ),
            ],
          ),
        ],
      );
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            builder: (_, child) => NotificationToastScope(child: child!),
            home: Scaffold(
              body: UnusedSpeechModelsSection(
                retired: {'retired-test': replacement.id},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final l10n = AppLocalizations.of(
        tester.element(find.byType(UnusedSpeechModelsSection)),
      );
      expect(
        find.textContaining(
          l10n.speechUnusedModelReplacedBy(replacement.displayName),
        ),
        findsOneWidget,
      );
    });
  }
  testWidgets('retired Kokoro English is listed without automatic deletion', (
    tester,
  ) async {
    final support = Directory.systemTemp.createTempSync(
      'buddy-retired-kokoro-',
    );
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(support.path);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      PathProviderPlatform.instance = paths;
      await db.close();
      await support.delete(recursive: true);
    });
    final retired = Directory('${support.path}/speech_models/kokoro-en-v0_19')
      ..createSync(recursive: true);
    File('${retired.path}/model.onnx').writeAsBytesSync([1, 2, 3]);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(container.dispose);
    final models = await tester.runAsync(
      () => container.read(unusedSpeechModelsProvider.future),
    );
    expect(models!.map((model) => model.name), contains('kokoro-en-v0_19'));
    expect(retired.existsSync(), isTrue);
  });
  testWidgets('a leftover pronunciation folder is listed and deleted', (
    tester,
  ) async {
    final support = Directory.systemTemp.createTempSync('buddy-unused-models-');
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(support.path);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      PathProviderPlatform.instance = paths;
      await db.close();
      await support.delete(recursive: true);
    });
    final leftover = Directory(
      '${support.path}/speech_models/pron-en-mdd-int8',
    );
    leftover.createSync(recursive: true);
    File('${leftover.path}/model.int8.onnx').writeAsBytesSync([1, 2, 3]);
    await tester.binding.setSurfaceSize(const Size(1200, 2400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechCatalogProvider.overrideWith((ref) async => []),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() => db.customSelect('SELECT 1').get());
    await tester.runAsync(
      () => container.read(unusedSpeechModelsProvider.future),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => NotificationToastScope(child: child!),
          home: const Scaffold(body: VoiceModelsSection()),
        ),
      ),
    );
    await tester.runAsync(() async {
      await pumpEventQueue(times: 100);
    });
    await tester.pumpAndSettle();
    final row = find.ancestor(
      of: find.text('pron-en-mdd-int8'),
      matching: find.byType(ListTile),
    );
    expect(row, findsOneWidget);
    expect(find.textContaining('No longer used'), findsOneWidget);

    await tester.ensureVisible(row);
    await tester.tap(
      find.descendant(of: row, matching: find.byType(IconButton)),
    );
    await tester.pumpAndSettle();
    expect(
      leftover.existsSync(),
      isTrue,
      reason: 'Downloaded models require confirmation',
    );
    final dialog = ModalRoute.of(tester.element(find.byType(AlertDialog)))!;
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => dialog.popped), isTrue);
    expect(
      leftover.existsSync(),
      isTrue,
      reason: 'files survive the Undo window',
    );
    expect(find.text('pron-en-mdd-int8'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(find.text('pron-en-mdd-int8'), findsOneWidget);
    await tester.ensureVisible(row);
    await tester.tap(
      find.descendant(of: row, matching: find.byType(IconButton)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (leftover.existsSync() && DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(leftover.existsSync(), isFalse);
    await tester.pump();
    await tester.runAsync(() => pumpEventQueue(times: 100));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });
  // SPEECH-46 without a Windows host: the folders the cases below list come
  // from this machine's file system, so on Linux their paths hold no `\`.
  // Here the subpath is built from a Windows folder path, for every model.
  test("each model folder's subpath uses / even from a Windows path", () {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final manager = SpeechModelManager(ProviderRepo(db));
    for (final model in SpeechModelCatalog.all) {
      final subpath = manager.expectedSubpath(model);
      final windows = p.windows.joinAll([
        r'C:\Users\someone\AppData\Roaming\app',
        ...p.posix.split(subpath),
      ]);
      expect(windows, contains(r'\'), reason: 'sanity: a Windows path');
      expect(
        speechModelSubpath('speech_models', windows, p.windows),
        subpath,
        reason: windows,
      );
      expect(
        speechModelSubpath(
          'speech_models',
          p.posix.join('/home/someone/.local/share/app', subpath),
          p.posix,
        ),
        subpath,
      );
    }
  });

  // SPEECH-46: on Windows a folder's path uses `\`, while the catalog's
  // subpaths and the download rows' extractSubpath use `/`.
  for (final style in [p.posix, p.windows]) {
    test(
      'installed models are not listed as unused (${style.style})',
      () async {
        final support = Directory.systemTemp.createTempSync(
          'buddy-unused-installed-',
        );
        final paths = PathProviderPlatform.instance;
        PathProviderPlatform.instance = _Paths(support.path);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(() async {
          PathProviderPlatform.instance = paths;
          await db.close();
          await support.delete(recursive: true);
        });
        final manager = SpeechModelManager(ProviderRepo(db));
        for (final model in SpeechModelCatalog.all) {
          final dir = Directory(
            '${support.path}/${manager.expectedSubpath(model)}',
          )..createSync(recursive: true);
          File('${dir.path}/model.onnx').writeAsBytesSync([1, 2, 3]);
        }
        Directory(
          '${support.path}/speech_models/old-model',
        ).createSync(recursive: true);
        final unused = await const UnusedSpeechModelStorage().list(
          manager,
          modelIdsBySubpath: const {'speech_models/old-model': 'old-id'},
          pathContext: style,
        );
        expect(unused.map((model) => model.name), ['old-model']);
        expect(unused.single.id, 'old-id');
      },
    );
  }
}
