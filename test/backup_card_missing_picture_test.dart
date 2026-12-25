import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart'
    show AppDatabase, AttachmentsCompanion;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/drawings_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/ocr/ocr_text_role.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/backup_consent.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

/// A Translate or OCR card whose picture file was already gone when the
/// backup was made: the backup carries the card and not the picture, and a
/// restore, Merge or Replace, keeps the card with its text, its picture's
/// place naming nothing here, so it shows its picture missing, as on the
/// device that made the backup (owner, 2026-11-28, DATA-63 A). Merge still
/// keeps this device's copy of such a card when it has its picture.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase source;
  late AppDatabase target;
  late PathProviderPlatform previous;
  late _Paths paths;
  late _Keys keys;
  ConfigService config(AppDatabase db) => ConfigService(
    ProviderRepo(db),
    SessionRepo(db),
    DrawingsRepo(db),
    AttachmentStore(db),
    null,
    SettingsRepo(db),
    null,
    CallRepo(db),
    keys,
  );

  setUp(() async {
    root = await Directory.systemTemp.createTemp('backup-card-missing-');
    await Directory('${root.path}/source').create();
    await Directory('${root.path}/target').create();
    previous = PathProviderPlatform.instance;
    paths = _Paths('${root.path}/source');
    PathProviderPlatform.instance = paths;
    source = AppDatabase(NativeDatabase.memory());
    target = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
  });
  tearDown(() async {
    await source.close();
    await target.close();
    PathProviderPlatform.instance = previous;
    await root.delete(recursive: true);
  });

  Future<String> picture(AppDatabase db, List<int> bytes) async {
    final store = AttachmentStore(db);
    final id = await store.save(
      bytes: Uint8List.fromList(bytes),
      mime: 'image/png',
    );
    await store.incRef(id);
    return id;
  }

  /// A picture whose row is kept and whose file is gone, as a cleared folder
  /// or REG-305's window left them: its row names a file that isn't there.
  Future<String> lostPicture(AppDatabase db, String id) async {
    await db
        .into(db.attachments)
        .insert(
          AttachmentsCompanion.insert(
            id: id,
            path: '$id.png',
            mime: 'image/png',
            bytes: 3,
            createdAt: 0,
            refCount: const Value(1),
          ),
        );
    expect(await AttachmentStore(db).bytesOf(id), isNull);
    return id;
  }

  Map<String, Object?> ocrCard(String id, String att, String text) => {
    'id': id,
    'att': att,
    'mime': 'image/png',
    'blocks': [
      [text],
    ],
    'phase': 'done',
  };

  /// A translated picture card as Translate stores it.
  Map<String, Object?> translateCard(String id, String att, String text) =>
      ImageEntry(
        id: id,
        attachmentId: att,
        boxes: [
          OcrBox(
            box: const [0.1, 0.1, 0.6, 0.15],
            regionRect: const [0.1, 0.1, 0.6, 0.15],
            sourceBoxes: const [
              [0.1, 0.1, 0.6, 0.15],
            ],
            lineHeight: 0.12,
            src: '营业时间',
            tgt: text,
            role: OcrTextRole.label,
          ),
        ],
        resultText: text,
        translationLanguage: TranslateLang.en,
        phase: TranslatePhase.done,
        order: 5,
      ).toJson();

  /// Backs up [source]'s settings and restores them into [target] in
  /// [mode], as on a new device: the target's own data folder.
  Future<void> restore(ImportMode mode) async {
    paths.path = '${root.path}/source';
    final plan = await config(
      source,
    ).prepareBackup(const BackupSelection(providers: false, chatIds: {}));
    final file = File('${root.path}/backup.bbk');
    await BackupV3.write(
      file,
      passphrase: 'Tr0ubad0ur&3',
      header: plan.header,
      entries: Stream.fromIterable(plan.entries),
      secrets: plan.secrets,
      iterations: 100000,
    );
    paths.path = '${root.path}/target';
    await config(target).importBackup(
      file,
      'Tr0ubad0ur&3',
      target,
      mode: mode,
      resolveDestinations: approveBackupDestinations,
    );
  }

  Future<List<Map<String, Object?>>> history(String key) async => [
    for (final entry
        in jsonDecode(await SettingsRepo(target).getString(key) ?? '[]')
            as List)
      (entry as Map).cast<String, Object?>(),
  ];

  for (final mode in ImportMode.values) {
    test(
      '$mode keeps a card whose picture the backup lacks, with its text, '
      'its picture missing here, and a card with its picture as before',
      () async {
        final kept = await picture(source, [1, 2, 3]);
        final lost = await lostPicture(source, 'lost-source-picture');
        await SettingsRepo(source).setString(
          'ocr.history',
          jsonEncode([
            ocrCard('ocr-lost', lost, 'Last train 23:40'),
            ocrCard('ocr-kept', kept, 'Opening hours'),
          ]),
        );
        await SettingsRepo(source).setString(
          'translate.imageHistory',
          jsonEncode([
            translateCard('tr-lost', lost, 'Platform 3'),
            translateCard('tr-kept', kept, 'Opening hours'),
          ]),
        );

        await restore(mode);

        final store = AttachmentStore(target);
        final ocr = await history('ocr.history');
        expect([for (final e in ocr) e['id']], ['ocr-lost', 'ocr-kept']);
        final translate = await history('translate.imageHistory');
        expect([for (final e in translate) e['id']], ['tr-lost', 'tr-kept']);
        // The card with its picture points at the restored file.
        expect(ocr.last['att'], isNot(kept));
        expect(await store.bytesOf(ocr.last['att']! as String), [1, 2, 3]);
        expect(translate.last['att'], ocr.last['att']);
        // The other keeps its text, and its picture's place names nothing
        // this device holds, so each card shows its picture missing.
        for (final card in [ocr.first, translate.first]) {
          final att = card['att'];
          expect(att, isA<String>().having((a) => a.isNotEmpty, 'named', true));
          expect(await store.metadata(att! as String), isNull);
          expect(await store.bytesOf(att as String), isNull);
        }
        // Both tools read them back as cards with their text.
        final ocrCards = [for (final e in ocr) OcrEntry.fromJson(e)];
        expect(ocrCards.first, isNotNull);
        expect(ocrCards.first!.blocks, [
          ['Last train 23:40'],
        ]);
        final images = parseImageHistoryJson(jsonEncode(translate));
        expect(images.first.attachmentId, translate.first['att']);
        expect(images.first.resultText, 'Platform 3');
        expect(images.first.boxes.single.tgt, 'Platform 3');
        // Only the restored file is pinned; a new launch's recount keeps it.
        AttachmentStore.startNewRun();
        await store.recountReferences();
        expect(
          (await target.select(target.attachments).get()).map((r) => r.id),
          [ocr.last['att']],
        );
        expect(await store.bytesOf(ocr.last['att']! as String), [1, 2, 3]);
      },
    );
  }

  test('Merge keeps this device\'s copy of a card whose picture is here over '
      'the backup\'s that lacks it, and one lost on both sides as it is '
      'here', () async {
    // The backup's two cards both lost their picture.
    final lost = await lostPicture(source, 'lost-source-picture');
    await SettingsRepo(source).setString(
      'ocr.history',
      jsonEncode([
        ocrCard('whole-here', lost, 'backup text'),
        ocrCard('lost-both', lost, 'backup text'),
      ]),
    );
    // Here one card has its picture, the other lost its own too.
    paths.path = '${root.path}/target';
    final here = await picture(target, [7, 8]);
    final lostHere = await lostPicture(target, 'lost-here-picture');
    final store = AttachmentStore(target);
    final mine = [
      ocrCard('whole-here', here, 'text here'),
      ocrCard('lost-both', lostHere, 'text here'),
    ];
    await SettingsRepo(target).setString('ocr.history', jsonEncode(mine));

    await restore(ImportMode.merge);

    expect(await history('ocr.history'), mine);
    expect(await store.bytesOf(here), [7, 8]);
  });

  test('the Backup guide says such a card comes back with its text, in '
      'English and Chinese', () {
    String page(String path) =>
        File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
    expect(
      page('website/content/en/settings/backup.md'),
      contains(
        "A picture that was already missing when the backup was made can't "
        'come back with it. Its Translate or OCR card is still restored, '
        'with its text, and says the image is no longer available',
      ),
    );
    expect(
      page('website/content/zh/settings/backup.md'),
      contains('备份时已经丢失的图片无法随备份恢复。它所在的翻译或 OCR 卡片仍会连同文字一起恢复'),
    );
  });
}
