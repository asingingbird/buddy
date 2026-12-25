import 'dart:io';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/features/providers/ocr_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/unused_ocr_models.dart';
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

/// The owner, 2026-11-24: "for the on-device models we retired, do not
/// delete them on launch, we should mark them as retired so user can delete
/// them by themselves like we used to do". A retired OCR package is listed
/// under Unused models on disk, as a retired speech model is, and goes only
/// when the user deletes it there.
void main() {
  late Directory support;
  late PathProviderPlatform paths;
  late AppDatabase db;

  final medium = p.join('ocr_models', 'pp-ocrv6-medium');
  final small = p.join('ocr_models', OcrModelCatalog.ppOcrV6.id);

  setUp(() {
    support = Directory.systemTemp.createTempSync('buddy-unused-ocr-');
    paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(support.path);
    db = AppDatabase(NativeDatabase.memory());
  });

  tearDown(() async {
    PathProviderPlatform.instance = paths;
    await db.close();
    if (support.existsSync()) await support.delete(recursive: true);
  });

  File write(String name, int bytes) {
    final file = File(p.join(support.path, name))
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(List.filled(bytes, 1));
    return file;
  }

  Future<void> rowFor(String id) => ProviderRepo(db).upsertDownload(
    ModelDownload(
      modelId: id,
      downloadUrl: '',
      archiveFormat: 'files',
      extractSubpath: 'ocr_models/$id',
      status: ModelDownloadStatus.ready,
    ),
  );

  test('a working folder belongs to its package', () {
    String id(String name) => UnusedOcrModelStorage.packageIdOf(name);
    expect(id('pp-ocrv6-medium'), 'pp-ocrv6-medium');
    expect(id('pp-ocrv6-medium.partial'), 'pp-ocrv6-medium');
    expect(id('pp-ocrv6-medium.download.3'), 'pp-ocrv6-medium');
    expect(id('pp-ocrv6-medium.replaced.12'), 'pp-ocrv6-medium');
    expect(id('pp-ocrv6-medium-notes'), 'pp-ocrv6-medium-notes');
  });

  test('the retired package is one entry with what replaced it; the offered '
      "package, its working folders and the layout model's copy are not "
      'listed', () async {
    write(p.join(medium, 'ppocrv6_rec.onnx'), 300);
    write(p.join('$medium.partial', 'ppocrv6_det.onnx.part'), 20);
    write(p.join('$medium.download.3', 'ppocrv6_dict.txt'), 5);
    write(p.join(small, 'ppocrv6_rec.onnx'), 7);
    write(p.join('$small.partial', 'ppocrv6_det.onnx.part'), 7);
    write(p.join('$small.replaced.2', 'ppocrv6_det.onnx'), 7);
    write(p.join('ocr_models', 'layout_cdla.onnx'), 7);
    write(p.join('ocr_models', '.staging', 'x'), 7);
    write(p.join('ocr_models', 'old-tier', 'model.onnx'), 9);

    final models = await const UnusedOcrModelStorage().list();

    expect(models.map((model) => model.id), ['old-tier', 'pp-ocrv6-medium']);
    final retired = models.last;
    expect(retired.sizeBytes, 325, reason: 'its three folders together');
    expect(retired.directories.map((dir) => p.basename(dir.path)), [
      'pp-ocrv6-medium',
      'pp-ocrv6-medium.download.3',
      'pp-ocrv6-medium.partial',
    ]);
    expect(retired.replacedBy, OcrModelCatalog.ppOcrV6);
    expect(models.first.replacedBy, isNull, reason: 'not a retired id');
  });

  test('nothing is listed without an OCR folder', () async {
    expect(await const UnusedOcrModelStorage().list(), isEmpty);
  });

  test('Delete removes its folders and its download row, and nothing '
      'else', () async {
    write(p.join(medium, 'ppocrv6_rec.onnx'), 3);
    write(p.join('$medium.replaced.2', 'ppocrv6_det.onnx'), 3);
    final current = write(p.join(small, 'ppocrv6_rec.onnx'), 3);
    final layout = write(p.join('ocr_models', 'layout_cdla.onnx'), 3);
    await rowFor('pp-ocrv6-medium');
    await rowFor(OcrModelCatalog.ppOcrV6.id);
    final model = (await const UnusedOcrModelStorage().list()).single;

    await const UnusedOcrModelStorage().delete(model, ProviderRepo(db));

    expect(Directory(p.join(support.path, medium)).existsSync(), isFalse);
    expect(
      Directory(p.join(support.path, '$medium.replaced.2')).existsSync(),
      isFalse,
    );
    expect(await ProviderRepo(db).downloadFor('pp-ocrv6-medium'), isNull);
    expect(current.existsSync(), isTrue);
    expect(layout.existsSync(), isTrue);
    expect(
      await ProviderRepo(db).downloadFor(OcrModelCatalog.ppOcrV6.id),
      isNotNull,
    );
  });

  testWidgets('Settings lists it under Unused models on disk, and Delete '
      'asks, offers Undo, then removes it', (tester) async {
    final kept = write(p.join(medium, 'ppocrv6_rec.onnx'), 3);
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        ocrCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(container.dispose);
    await tester.runAsync(() => rowFor('pp-ocrv6-medium'));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => NotificationToastScope(child: child!),
          home: const Scaffold(body: OcrModelsSection()),
        ),
      ),
    );
    final en = AppLocalizationsEn();
    final title = find.text(en.speechUnusedModelsTitle.toUpperCase());
    // Listed from disk when the section opens.
    final opened = DateTime.now().add(const Duration(seconds: 10));
    while (title.evaluate().isEmpty && DateTime.now().isBefore(opened)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    final row = find.ancestor(
      of: find.text('pp-ocrv6-medium'),
      matching: find.byType(ListTile),
    );
    expect(row, findsOneWidget);
    expect(
      find.descendant(
        of: row,
        matching: find.textContaining(
          en.speechUnusedModelReplacedBy(OcrModelCatalog.ppOcrV6.displayName),
        ),
      ),
      findsOneWidget,
    );

    Future<void> delete() async {
      await tester.tap(
        find.descendant(of: row, matching: find.byType(IconButton)),
      );
      await tester.pumpAndSettle();
      expect(kept.existsSync(), isTrue, reason: 'Delete asks first');
      await tester.tap(find.widgetWithText(FilledButton, en.actionDelete));
      await tester.pumpAndSettle();
    }

    await delete();
    expect(find.text('pp-ocrv6-medium'), findsNothing);
    expect(kept.existsSync(), isTrue, reason: 'kept while Undo is offered');
    await tester.tap(find.text(en.actionUndo));
    await tester.pumpAndSettle();
    expect(find.text('pp-ocrv6-medium'), findsOneWidget);

    await delete();
    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    // The files go first, then the row.
    Future<bool> rowLeft() async =>
        await tester.runAsync(
          () => ProviderRepo(db).downloadFor('pp-ocrv6-medium'),
        ) !=
        null;
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while ((kept.existsSync() || await rowLeft()) &&
        DateTime.now().isBefore(deadline)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(kept.existsSync(), isFalse);
    expect(await rowLeft(), isFalse);
    // Listed again from disk: the heading goes with its last row.
    final listed = DateTime.now().add(const Duration(seconds: 10));
    while (title.evaluate().isNotEmpty && DateTime.now().isBefore(listed)) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(title, findsNothing);
    expect(find.text('pp-ocrv6-medium'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
