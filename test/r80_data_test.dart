import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'flutter_test_config.dart' as test_config;
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _HeldListingStore extends AttachmentStore {
  _HeldListingStore(super.db);
  final listed = Completer<void>();
  final release = Completer<void>();
  @override
  Future<List<String>> listRecountCandidates() async {
    final paths = await super.listRecountCandidates();
    listed.complete();
    await release.future;
    return paths;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => loadRealFonts(materialIcons: true));
  test(
    'DATA-52.1: disk enumeration does not block database reads or delete later files',
    () async {
      final root = Directory.systemTemp.createTempSync('r80-snapshot-');
      final oldPaths = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _Paths(root.path);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        await db.close();
        PathProviderPlatform.instance = oldPaths;
        root.deleteSync(recursive: true);
      });
      final directory = Directory('${root.path}/attachments')..createSync();
      final orphan = File('${directory.path}/old-orphan.png')
        ..writeAsBytesSync([1]);
      final store = _HeldListingStore(db);
      final sweep = store.recountReferences();
      await store.listed.future;
      try {
        await db
            .select(db.attachments)
            .get()
            .timeout(const Duration(seconds: 2));
        final later = File('${directory.path}/later-file.png')
          ..writeAsBytesSync([2]);
        final id = await store.save(
          bytes: Uint8List.fromList([3]),
          mime: 'image/png',
        );
        store.release.complete();
        await sweep;
        expect(orphan.existsSync(), isFalse);
        expect(later.existsSync(), isTrue);
        expect(await store.bytesOf(id), [3]);
      } finally {
        if (!store.release.isCompleted) store.release.complete();
        await sweep;
      }
    },
  );
  test('IMP-31: shipped PBKDF2 honors 600000 rounds', () async {
    final key = await test_config.shippedBackupKeyDerivation(
      'passwd',
      utf8.encode('salt'),
      600000,
    );
    expect(
      key.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '1074be241b7be078a90369fae10cdc0394cf64a6780904421bd79c51fd372db0',
    );
  });
  test('DATA-52.1: a steady recount writes no attachment rows', () async {
    final root = Directory.systemTemp.createTempSync('r80-attachments-');
    final oldPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async {
      await db.close();
      PathProviderPlatform.instance = oldPaths;
      root.deleteSync(recursive: true);
    });
    final store = AttachmentStore(db);
    final id = await store.save(
      bytes: Uint8List.fromList([1]),
      mime: 'image/png',
    );
    await store.incRef(id);
    await db
        .into(db.appMeta)
        .insert(
          AppMetaCompanion.insert(
            key: 'translate.imageHistory',
            value: '[{"id":"image","att":"$id"}]',
          ),
        );
    Future<int> revision() async =>
        (await db.customSelect('SELECT total_changes() AS n').getSingle())
            .read<int>('n');
    final before = await revision();
    expect(await store.recountReferences(), 0);
    expect(await revision(), before);
    expect((await store.metadata(id))!.refCount, 1);
  });
  test('DOC-V01: export comment names the production default', () {
    expect(
      File(
        'lib/services/config/config_service_provider.dart',
      ).readAsStringSync(),
      isNot(contains('tests override it to 100,000')),
    );
  });
  test('DOC-V09: backup guides use authentication terminology', () {
    expect(
      File('website/content/en/settings/backup.md').readAsStringSync(),
      isNot(contains('sign-in')),
    );
    expect(
      File('website/content/zh/settings/backup.md').readAsStringSync(),
      isNot(contains('登录方式')),
    );
  });
  for (final locale in ['en', 'zh']) {
    testWidgets(
      'DATA-51.2: restore values keep each explicit line whole at 390 $locale',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          l10nHost(
            BackupFlowScaffold(
              title: 'Backup',
              child: BackupRestoreResultView(
                result: const ImportResult(
                  providers: 1,
                  models: 3,
                  tags: 2,
                  mcpServers: 1,
                  agents: 1,
                  skills: 3,
                  savedWords: 4,
                  sessionsNew: 8,
                  drawings: 2,
                  callSessions: 1,
                  secrets: 2,
                ),
                settingsRestored: true,
                onRestart: () {},
              ),
            ),
            locale: Locale(locale),
            theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
          ),
        );
        await tester.pumpAndSettle();
        for (final row in tester.widgetList<BackupSummaryRow>(
          find.byType(BackupSummaryRow),
        )) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.byWidget(row),
              matching: find.text(row.value),
            ),
          );
          final painter = TextPainter(
            text: paragraph.text,
            textDirection: paragraph.textDirection,
            textAlign: paragraph.textAlign,
            textScaler: paragraph.textScaler,
            locale: paragraph.locale,
          )..layout(maxWidth: paragraph.size.width);
          // Each explicit line on one line, in English as in Chinese: a
          // value that would wrap beside its label goes under it (owner,
          // 2026-12-01, SE3-SKIPPED-KEYS-LENGTH C; English only kept its
          // words whole before).
          expect(
            painter.computeLineMetrics().length,
            row.value.split('\n').length,
            reason: row.value,
          );
          painter.dispose();
        }
        if (locale == 'zh') expect(find.textContaining('项技能'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
