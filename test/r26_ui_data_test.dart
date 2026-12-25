import 'dart:async';
import 'dart:io';

import 'package:buddy/core/activity_registry.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_file_picker.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/features/settings/backup/backup_progress.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/backup/widgets/backup_history_scope_row.dart';
import 'package:buddy/features/settings/backup/widgets/backup_layout.dart';
import 'package:buddy/features/settings/backup/widgets/backup_passphrase_rules_grid.dart';
import 'package:buddy/features/settings/backup_settings_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_backup.dart';
import 'package:buddy/services/config/backup_v3.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/round_check.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Ref;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The tenth-review decision page's backup cards, built with the owner's
/// recommended options (owner, 2026-11-11): REG-239, REG-247.3, REG-247.20 C,
/// DATA-44, DATA-45 and DATA-46.1 to DATA-46.6 and DATA-46.9.
///
/// Its own file: where words wrap depends on the font, so the app's text is
/// drawn in the fonts a phone draws it with, Roboto and Noto Sans CJK SC
/// (support/real_fonts.dart), for every test here.
void main() {
  setUpAll(loadRealFonts);
  tearDown(ActivityRegistry.instance.reset);

  _hub();
  _restorePick();
  _keyCache();
  _historyGap();
  _share();
  _picker();
  _words();
  _running();
  _rows();
  _review();
  _workshopCopy();
}

const _pass = 'Tr0ubad0ur&3';

/// REG-239's busy line (en), as the card gives it.
const _opening = 'Opening the file…';

/// The app's own theme, as the app draws it (the fixture's default is
/// Flutter's).
final _theme = AppTheme.light();

/// OS text at [scale] (linear, as Android before 14).
void _textScale(WidgetTester tester, double scale) {
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
}

AppLocalizations _l10n(WidgetTester tester, Type screen) =>
    AppLocalizations.of(tester.element(find.byType(screen)));

/// Android's backup picker, answering only when the test says so.
class _Runner {
  final answers = <Completer<String?>>[];

  void install(WidgetTester tester) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      backupPickerChannel,
      (call) async {
        if (call.method != 'pickBackup') return null;
        final answer = Completer<String?>();
        answers.add(answer);
        return answer.future;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        backupPickerChannel,
        null,
      ),
    );
  }

  Future<void> land(WidgetTester tester, String? path) async {
    await tester.runAsync(() async {
      answers.last.complete(path);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
  }
}

/// [count] chats with one message each, titled [titles] in turn.
Future<void> _chats(
  WidgetTester tester,
  BackupUiFixture fixture,
  List<String> titles, {
  SessionKind kind = SessionKind.chat,
}) => tester.runAsync(() async {
  final sessions = fixture.container.read(sessionRepoProvider);
  for (var i = 0; i < titles.length; i++) {
    final id = '${kind.name}$i';
    await sessions.upsertSession(
      SessionRow(
        id: id,
        title: titles[i],
        createdAt: 1,
        updatedAt: 2,
        kind: kind,
      ),
    );
    await sessions.insertMessage(
      StoredMessage(
        id: '$id-1',
        sessionId: id,
        createdAt: 1,
        message: Message(role: Role.user, parts: [TextPart('Turn of $id')]),
      ),
    );
  }
});

/// Enters the passphrase and unlocks, up to What to restore.
Future<void> _unlock(WidgetTester tester, AppLocalizations l10n) async {
  await tester.enterText(find.byType(TextField), _pass);
  await tester.pump();
  await backupStart(
    tester,
    find.widgetWithText(FilledButton, l10n.backupUnlock),
  );
  await backupWait(
    tester,
    () => backupSection(l10n.backupRestoreInclude).evaluate().isNotEmpty,
  );
}

VoidCallback? _onPressed(WidgetTester tester, Finder button) =>
    tester.widget<ButtonStyleButton>(button).onPressed;

/// Every place a paragraph breaks a line between two letters ("hist|ory").
List<String> _splits(WidgetTester tester, Finder within) {
  final letter = RegExp('[A-Za-z]');
  final splits = <String>[];
  for (final paragraph in tester.renderObjectList<RenderParagraph>(
    find.descendant(of: within, matching: find.byType(RichText)),
  )) {
    final text = paragraph.text.toPlainText();
    double? top(int i) => paragraph
        .getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1))
        .firstOrNull
        ?.top;
    for (var i = 1; i < text.length; i++) {
      if (!letter.hasMatch(text[i - 1]) || !letter.hasMatch(text[i])) {
        continue;
      }
      // Two letters on different lines: a word split between them.
      if (top(i - 1) != top(i)) {
        final from = text.lastIndexOf(RegExp(r'\s'), i - 1) + 1;
        splits.add('${text.substring(from, i)}|${text[i]}');
      }
    }
  }
  return splits;
}

Provider _provider(String id, String url) => Provider(
  id: id,
  name: id,
  kind: ProviderKind.openAiCompatible,
  baseUrl: url,
  keyRef: '$id.key',
);

/// Holds a restore once its key is derived: [key] is the very list the
/// import's cipher reads, as the phones' native cipher holds it.
class _HeldKeyCache extends BackupKeyCache {
  _HeldKeyCache(this.inner, this.gate);
  final BackupKeyCache inner;
  final Completer<void> gate;
  List<int>? key;

  @override
  Future<List<int>> derive(
    String passphrase,
    List<int> salt,
    int rounds,
    List<int> context,
  ) async {
    final derived = await inner.derive(passphrase, salt, rounds, context);
    key = derived;
    await gate.future;
    return derived;
  }

  @override
  void clear() => inner.clear();
}

class _HeldRestoreConfig extends ConfigService {
  _HeldRestoreConfig(Ref ref)
    : super(
        ref.read(providerRepoProvider),
        ref.read(sessionRepoProvider),
        ref.read(drawingsRepoProvider),
        ref.read(attachmentStoreProvider),
        null,
        ref.read(settingsRepoProvider),
      );
  final gate = Completer<void>();
  final done = Completer<void>();
  _HeldKeyCache? held;

  @override
  Future<ImportResult> importBackup(
    File file,
    String passphrase,
    AppDatabase database, {
    ImportMode mode = ImportMode.merge,
    bool restoreSecrets = true,
    Set<String>? scopes,
    Directory? supportDirectory,
    BackupKeyCache? keyCache,
    BackupCancellation? cancellation,
    void Function(BackupProgress)? onProgress,
    void Function(ImportResult)? onComplete,
    SkillConflictResolver? resolveSkillConflicts,
    BackupDestinationResolver? resolveDestinations,
    BackupDecodeObserver? onDecode,
    // Either copy-title signature, so this file also runs on the tree before
    // DATA-46.9; nothing here forks a chat, so the copy title isn't passed.
    Function? copyTitle,
  }) async {
    final cache = held = _HeldKeyCache(keyCache!, gate);
    try {
      return await super.importBackup(
        file,
        passphrase,
        database,
        mode: mode,
        restoreSecrets: restoreSecrets,
        scopes: scopes,
        supportDirectory: supportDirectory,
        keyCache: cache,
        cancellation: cancellation,
        onProgress: onProgress,
        onComplete: onComplete,
        resolveSkillConflicts: resolveSkillConflicts,
        resolveDestinations: resolveDestinations,
        onDecode: onDecode,
      );
    } finally {
      done.complete();
    }
  }
}

/// A restore page held mid-restore, unlocked first; returns its service.
Future<_HeldRestoreConfig> _heldRestore(
  WidgetTester tester, {
  Size size = const Size(390, 844),
  TargetPlatform platform = TargetPlatform.android,
  void Function(AppLocalizations l10n)? idle,
}) async {
  late _HeldRestoreConfig service;
  final fixture = BackupUiFixture();
  await fixture.init(
    tester,
    overrides: [
      configServiceProvider.overrideWith(
        (ref) => service = _HeldRestoreConfig(ref),
      ),
    ],
  );
  final file = await fixture.backup(tester);
  debugDefaultTargetPlatformOverride = platform;
  await fixture.pump(
    tester,
    BackupRestoreScreen(filePath: file.path),
    size: size,
    theme: _theme,
  );
  final l10n = _l10n(tester, BackupRestoreScreen);
  await _unlock(tester, l10n);
  idle?.call(l10n);
  await backupStart(
    tester,
    find.widgetWithText(FilledButton, l10n.backupRestoreSection),
  );
  await backupWait(tester, () => service.held?.key != null);
  await tester.pump();
  expect(find.byType(BackupWorkingView), findsOneWidget);
  addTearDown(() {
    if (!service.gate.isCompleted) service.gate.complete();
  });
  return service;
}

/// REG-239 A: the hub says a picked file is on its way and holds its
/// buttons, and a copy that lands once the hub is covered is dropped.
void _hub() => backupTestWidgets(
  'REG-239: the hub shows "Opening the file…" while the pick copies, holds '
  'both actions, and drops a copy that lands under another page',
  (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    final file = await fixture.backup(tester);
    final runner = _Runner()..install(tester);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await fixture.pump(
      tester,
      const BackupSettingsScreen(),
      size: const Size(390, 844),
      theme: _theme,
    );
    final l10n = _l10n(tester, BackupSettingsScreen);
    final setUp = find.widgetWithText(FilledButton, l10n.backupBackUpOpen);
    final choose = find.widgetWithText(OutlinedButton, l10n.backupChooseFile);
    await tester.tap(choose);
    await tester.pump();
    expect(runner.answers, hasLength(1));
    final restoreCard = find
        .ancestor(
          of: find.text(l10n.backupRestoreDesc),
          matching: find.byType(SettingsCard),
        )
        .first;
    expect(
      find.descendant(of: restoreCard, matching: find.text(_opening)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: restoreCard,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.backupRestoreFormatHint), findsNothing);
    expect(_onPressed(tester, setUp), isNull);
    expect(_onPressed(tester, choose), isNull);
    // Another page covers the hub (an opened backup's Restore page, say)
    // before the copy lands: the copy is dropped, not opened over it.
    unawaited(
      Navigator.of(tester.element(find.byType(BackupSettingsScreen))).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Covering page')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await runner.land(tester, file.path);
    expect(find.byType(BackupRestoreScreen), findsNothing);
    expect(find.text('Covering page'), findsOneWidget);
    Navigator.of(tester.element(find.text('Covering page'))).pop();
    await tester.pumpAndSettle();
    expect(find.text(_opening), findsNothing);
    expect(find.text(l10n.backupRestoreFormatHint), findsOneWidget);
    expect(_onPressed(tester, setUp), isNotNull);
    expect(_onPressed(tester, choose), isNotNull);
  },
);

/// REG-239 A on the Restore page: the file card says so, Change file…,
/// Unlock backup and Restore wait, and the copy then opens as before.
void _restorePick() => backupTestWidgets(
  'REG-239: Change file… shows "Opening the file…" under the file name and '
  'holds Change file…, Unlock backup and Restore until the copy lands',
  (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    final file = await fixture.backup(tester);
    late File other;
    await tester.runAsync(
      () async => other = await file.copy('${fixture.root.path}/other.bbk'),
    );
    final runner = _Runner()..install(tester);
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await fixture.pump(
      tester,
      BackupRestoreScreen(filePath: file.path),
      size: const Size(390, 844),
      theme: _theme,
    );
    final l10n = _l10n(tester, BackupRestoreScreen);
    final change = find.widgetWithText(TextButton, l10n.backupChangeFile);
    // During unlock: Unlock backup waits for the copy.
    await tester.enterText(find.byType(TextField), _pass);
    await tester.tap(change);
    await tester.pump();
    final fileCard = find
        .ancestor(
          of: find.text('restore.bbk'),
          matching: find.byType(SettingsCard),
        )
        .first;
    expect(
      find.descendant(of: fileCard, matching: find.text(_opening)),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: fileCard,
        matching: find.byType(CircularProgressIndicator),
      ),
      findsOneWidget,
    );
    expect(_onPressed(tester, change), isNull);
    expect(
      _onPressed(tester, find.widgetWithText(FilledButton, l10n.backupUnlock)),
      isNull,
    );
    await runner.land(tester, null);
    expect(find.text(_opening), findsNothing);
    // During review: Restore waits for the copy.
    await _unlock(tester, l10n);
    final restore = find.widgetWithText(FilledButton, l10n.backupRestoreAction);
    expect(_onPressed(tester, restore), isNotNull);
    await tester.tap(change);
    await tester.pump();
    expect(find.text(_opening), findsOneWidget);
    expect(_onPressed(tester, restore), isNull);
    expect(_onPressed(tester, change), isNull);
    await runner.land(tester, other.path);
    expect(find.text('other.bbk'), findsOneWidget);
    expect(find.text(_opening), findsNothing);
    expect(
      find.widgetWithText(FilledButton, l10n.backupUnlock),
      findsOneWidget,
    );
  },
);

/// REG-239 A's key cache: closing the page while a restore reads the derived
/// key no longer zeroes the key under it; it is cleared once the restore ends.
void _keyCache() => backupTestWidgets(
  'REG-239: a running restore keeps its key until it ends, even when the '
  'page closes',
  (tester) async {
    final service = await _heldRestore(tester);
    final key = service.held!.key!;
    expect(key.any((byte) => byte != 0), isTrue);
    await tester.runAsync(() async {
      await tester.pumpWidget(const SizedBox());
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(
      key.any((byte) => byte != 0),
      isTrue,
      reason: 'the restore still reads this key',
    );
    await tester.runAsync(() async {
      service.gate.complete();
      await service.done.future;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(key.every((byte) => byte == 0), isTrue);
  },
);

/// REG-247.3 A: Restore's History label sits 24 px under the card above, as
/// every other section label does.
void _historyGap() => backupTestWidgets(
  'REG-247.3: Restore\'s HISTORY label sits 24 px below What to restore',
  (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await _chats(tester, fixture, ['Museum visit']);
    final file = await fixture.backup(tester);
    for (final (size, scale) in [
      (const Size(390, 844), 1.0),
      (const Size(320, 640), 2.0),
    ]) {
      if (scale != 1) _textScale(tester, scale);
      await fixture.pump(
        tester,
        // A page of its own at each size, starting locked.
        BackupRestoreScreen(key: ValueKey(size), filePath: file.path),
        size: size,
        theme: _theme,
      );
      final l10n = _l10n(tester, BackupRestoreScreen);
      await _unlock(tester, l10n);
      Rect sectionCard(String label) => tester.getRect(
        find
            .ancestor(of: find.text(label), matching: find.byType(SettingsCard))
            .first,
      );
      double labelTop(String label) =>
          tester.getTopLeft(backupSection(label)).dy;
      expect(
        labelTop(l10n.backupHistorySection) -
            sectionCard(l10n.backupAppSettings).bottom,
        24,
        reason: 'at $size ×$scale',
      );
      // As Restore mode's label below its own card.
      expect(
        labelTop(l10n.backupHow) - sectionCard(l10n.backupChatHistory).bottom,
        24,
        reason: 'at $size ×$scale',
      );
    }
  },
);

const _shareChannel = MethodChannel('dev.fluttercommunity.plus/share');

/// A phone export whose share sheet answers only when told, or fails.
Future<List<Completer<String?>>> _phoneExport(
  WidgetTester tester,
  BackupUiFixture fixture, {
  bool fail = false,
  Locale locale = const Locale('en'),
}) async {
  final answers = <Completer<String?>>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    _shareChannel,
    (call) async {
      if (fail) throw PlatformException(code: 'share', message: 'No sheet');
      final answer = Completer<String?>();
      answers.add(answer);
      return answer.future;
    },
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      _shareChannel,
      null,
    ),
  );
  debugDefaultTargetPlatformOverride = TargetPlatform.android;
  await fixture.pump(
    tester,
    const BackupExportScreen(),
    locale: locale,
    size: const Size(390, 844),
    theme: _theme,
  );
  final l10n = _l10n(tester, BackupExportScreen);
  await tester.enterText(find.byType(TextField).first, _pass);
  await tester.enterText(find.byType(TextField).at(1), _pass);
  await tester.pump();
  await backupStart(
    tester,
    find.widgetWithText(FilledButton, l10n.backupExportBtnMobile),
  );
  await backupWait(
    tester,
    () => find.text(l10n.backupNotShared).evaluate().isNotEmpty,
  );
  await tester.pump();
  return answers;
}

/// REG-247.20 C: the done card shows at once, with Share backup held until
/// the sheet answers and Done available; a sheet that fails to open says so.
void _share() {
  backupTestWidgets(
    'REG-247.20: Share backup waits for the first sheet; Done does not',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      final answers = await _phoneExport(tester, fixture);
      final l10n = _l10n(tester, BackupExportScreen);
      final share = find.widgetWithText(FilledButton, l10n.backupShare);
      final done = find.widgetWithText(OutlinedButton, l10n.backupDone);
      expect(answers, hasLength(1));
      expect(_onPressed(tester, share), isNull);
      expect(_onPressed(tester, done), isNotNull);
      expect(find.textContaining('share sheet'), findsNothing);
      // Dismissed: Share backup offers the sheet again.
      await tester.runAsync(() async {
        answers.single.complete('');
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(_onPressed(tester, share), isNotNull);
      await tester.tap(share);
      await tester.pump();
      expect(answers, hasLength(2));
      expect(_onPressed(tester, share), isNull);
    },
  );

  for (final (locale, failed) in [
    (
      const Locale('en'),
      'Couldn’t open the share sheet. The backup is saved; tap Share backup '
          'to try again.',
    ),
    // 点击, Chinese's one term for tap (DESIGN.md's one-term rule; REG-249.12).
    (const Locale('zh'), '无法打开分享面板。备份已保存，点击“分享备份”可重试。'),
  ]) {
    backupTestWidgets(
      'REG-247.20: a share sheet that fails to open says so on the done card '
      '(${locale.languageCode})',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await _phoneExport(tester, fixture, fail: true, locale: locale);
        final l10n = _l10n(tester, BackupExportScreen);
        expect(find.text(failed), findsOneWidget);
        expect(find.text(l10n.backupNotShared), findsOneWidget);
        expect(
          _onPressed(
            tester,
            find.widgetWithText(FilledButton, l10n.backupShare),
          ),
          isNotNull,
        );
      },
    );
  }
}

List<Map<String, dynamic>> _pickerEntries() => [
  for (final (i, title, media) in [
    (0, 'Photos from the museum visit', true),
    (1, 'Weekend plans', false),
    (2, 'Recipe ideas', true),
    (3, 'Language practice', false),
  ])
    {
      'id': 'c$i',
      'kind': 'chat',
      'title': title,
      'bytes': media ? 4404019 : 1200,
      'textBytes': 1200,
    },
];

/// The real history picker over a page, as Back up opens it.
Future<void> _openPicker(
  WidgetTester tester,
  Size size, {
  double scale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  if (scale != 1) _textScale(tester, scale);
  await tester.pumpWidget(
    l10nHost(
      Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showBackupHistoryPicker(
                context,
                title: 'Chat history',
                entries: _pickerEntries(),
                selected: const {'c0', 'c1', 'c2'},
                textOnly: const {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
      theme: _theme,
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

/// DATA-44 A and DATA-46.6 A in the history picker.
void _picker() {
  for (final (size, scale) in [
    (const Size(320, 640), 2.0),
    (const Size(360, 640), 2.0),
  ]) {
    testWidgets(
      'DATA-44: at OS text ×2 on a ${size.width.toInt()}×'
      '${size.height.toInt()} phone the picker scrolls as one, rows showing',
      (tester) async {
        await _openPicker(tester, size, scale: scale);
        expect(tester.takeException(), isNull);
        // Header, rows and footer share one scroll view: rows show under the
        // header, and Apply is reached by scrolling.
        final row = find.text('Photos from the museum visit');
        expect(row, findsOneWidget);
        final rect = tester.getRect(row);
        expect(
          rect.top,
          greaterThan(tester.getRect(find.text('Select all')).bottom),
        );
        // At least its first line shows above the window's bottom.
        expect(rect.top + 32, lessThanOrEqualTo(size.height));
        expect(
          find.ancestor(
            of: find.text('Select all'),
            matching: find.byType(CustomScrollView),
          ),
          findsOneWidget,
        );
        final apply = find.text('Apply');
        await tester.scrollUntilVisible(
          apply,
          100,
          scrollable: find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(tester.getRect(apply).bottom, lessThanOrEqualTo(size.height));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'DATA-44: at the default text the picker keeps its fixed header and footer',
    (tester) async {
      await _openPicker(tester, const Size(390, 844));
      expect(
        find.ancestor(
          of: find.text('Apply'),
          matching: find.byType(CustomScrollView),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'DATA-46.6: Select all\'s circle lines up with the items\' circles and '
    'the search icon',
    (tester) async {
      await _openPicker(tester, const Size(390, 844));
      final all = tester.getCenter(
        find.descendant(
          of: find.byType(SelectAllButton),
          matching: find.byType(RoundCheck),
        ),
      );
      final item = tester.getCenter(
        find
            .descendant(
              of: find.byType(IconButton),
              matching: find.byType(RoundCheck),
            )
            .first,
      );
      final search = tester.getCenter(find.byIcon(AppIcons.search));
      expect(all.dx, item.dx);
      expect(all.dx, search.dx);
    },
  );
}

/// DATA-45 A: at OS text ×2 on small phones the passphrase rules, the
/// History rows, the restore summary and the picker's rows keep every word
/// whole; at the default text they look as before.
void _words() {
  backupTestWidgets(
    'DATA-45: Back up\'s passphrase rules and History rows split no word at '
    'OS text ×2',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await _chats(tester, fixture, ['A', 'B', 'C', 'D', 'E']);
      _textScale(tester, 2);
      for (final size in [const Size(360, 640), const Size(320, 640)]) {
        await fixture.pump(
          tester,
          const BackupExportScreen(),
          size: size,
          theme: _theme,
        );
        final l10n = _l10n(tester, BackupExportScreen);
        expect(
          _splits(tester, find.byType(BackupPassphraseRulesGrid)),
          isEmpty,
          reason: 'rules at $size',
        );
        expect(
          _splits(tester, find.byType(BackupHistoryScopeRow)),
          isEmpty,
          reason: 'History rows at $size',
        );
        // The chevron stays: the row still opens the picker.
        expect(find.byIcon(AppIcons.chevron), findsWidgets);
        expect(find.text(l10n.backupChatHistory), findsWidgets);
      }
    },
  );

  backupTestWidgets(
    'DATA-45: at the default text the rules keep two columns and the rows '
    'their Choose',
    (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await _chats(tester, fixture, ['A']);
      await fixture.pump(
        tester,
        const BackupExportScreen(),
        size: const Size(390, 844),
        theme: _theme,
      );
      final l10n = _l10n(tester, BackupExportScreen);
      expect(
        tester.getTopLeft(find.text(l10n.backupPassphraseRuleLower)).dy,
        tester.getTopLeft(find.text(l10n.backupPassphraseRuleDigit)).dy,
      );
      // The one history with items keeps its Choose.
      expect(find.text(l10n.backupChooseItems), findsOneWidget);
    },
  );

  testWidgets('DATA-45: the restore summary splits no word at OS text ×2', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    _textScale(tester, 2);
    await tester.pumpWidget(
      l10nHost(
        BackupFlowScaffold(
          title: 'Restore',
          canLeave: false,
          child: BackupRestoreResultView(
            result: const ImportResult(
              providers: 2,
              models: 14,
              tags: 3,
              agents: 1,
              skills: 3,
              savedWords: 12,
              sessionsNew: 5,
              drawings: 4,
              callSessions: 2,
            ),
            settingsRestored: true,
            onRestart: () {},
          ),
        ),
        theme: _theme,
      ),
    );
    await tester.pump();
    expect(find.byType(BackupSummaryRow), findsWidgets);
    expect(_splits(tester, find.byType(BackupSummaryRow)), isEmpty);
  });

  testWidgets(
    'DATA-45: a picker row puts Text only under a title it would split',
    (tester) async {
      await _openPicker(tester, const Size(320, 1000), scale: 2);
      final title = find.text('Photos from the museum visit');
      expect(title, findsOneWidget);
      expect(_splits(tester, title), isEmpty);
      // The first row's chip, under its title.
      final chip = find.widgetWithText(FilterChip, 'Text only').first;
      expect(
        tester.getTopLeft(chip).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(title).dy),
      );
    },
  );
}

/// DATA-46.1 A and DATA-46.3 A on Restore held mid-restore.
void _running() {
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    backupTestWidgets(
      'DATA-46.1: the back button keeps its place and shape while a restore '
      'runs (${platform.name})',
      (tester) async {
        late Rect idle;
        Finder glyph() => find.descendant(
          of: find.byType(AppBar),
          matching: find.byType(BackButtonIcon),
        );
        await _heldRestore(
          tester,
          platform: platform,
          idle: (_) => idle = tester.getRect(glyph()),
        );
        expect(glyph(), findsOneWidget);
        expect(tester.getRect(glyph()), idle);
        // Its tap still asks before cancelling.
        await tester.tap(glyph());
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
      },
    );
  }

  for (final (size, platform) in [
    (const Size(390, 844), TargetPlatform.android),
    (const Size(1280, 800), TargetPlatform.linux),
  ]) {
    backupTestWidgets(
      'DATA-46.3: the working card\'s Cancel takes the done card\'s action '
      'layout at ${size.width.toInt()} px',
      (tester) async {
        await _heldRestore(tester, size: size, platform: platform);
        final cancel = find.descendant(
          of: find.byType(BackupWorkingView),
          matching: find.byType(OutlinedButton),
        );
        final column = find.descendant(
          of: find.byType(BackupWorkingView),
          matching: find.byType(BackupProgressView),
        );
        if (size.width < 420) {
          expect(tester.getSize(cancel).width, tester.getSize(column).width);
        } else {
          expect(tester.getSize(cancel).width, 160);
          expect(
            tester.getCenter(cancel).dx,
            moreOrLessEquals(tester.getCenter(column).dx),
          );
        }
      },
    );
  }
}

/// DATA-46.2 A: the History rows' boxes and titles line up with the Include
/// card's, on Back up and on Restore.
void _rows() => backupTestWidgets(
  'DATA-46.2: History rows line up with the list tiles above',
  (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await _chats(tester, fixture, ['Museum visit']);
    final file = await fixture.backup(tester);
    for (final screen in <Widget>[
      const BackupExportScreen(),
      BackupRestoreScreen(filePath: file.path),
    ]) {
      await fixture.pump(
        tester,
        screen,
        size: const Size(390, 844),
        theme: _theme,
      );
      final l10n = _l10n(tester, screen.runtimeType);
      if (screen is BackupRestoreScreen) await _unlock(tester, l10n);
      final tile = backupCheckbox(l10n.backupAppSettings);
      final row = backupCheckbox(l10n.backupChatHistory);
      expect(
        tester.getCenter(row).dx,
        tester.getCenter(tile).dx,
        reason: '${screen.runtimeType}',
      );
      expect(
        tester.getTopLeft(find.text(l10n.backupChatHistory)).dx,
        tester.getTopLeft(find.text(l10n.backupAppSettings)).dx,
        reason: '${screen.runtimeType}',
      );
    }
  },
);

/// Restore up to its provider-address review (one changed, one new).
Future<AppLocalizations> _addressReview(
  WidgetTester tester,
  Size size,
  double scale,
) async {
  final fixture = BackupUiFixture();
  await fixture.init(tester);
  await tester.runAsync(() async {
    final repo = fixture.container.read(providerRepoProvider);
    await repo.upsertProvider(
      _provider('Existing', 'https://backup.example/v1'),
    );
    await repo.upsertProvider(_provider('New', 'https://new.example/v1'));
  });
  final file = await fixture.backup(tester, providers: true);
  await tester.runAsync(() async {
    final repo = fixture.container.read(providerRepoProvider);
    await repo.upsertProvider(
      _provider('Existing', 'https://local.example/v1'),
    );
    await repo.deleteProvider('New');
  });
  _textScale(tester, scale);
  await fixture.pump(
    tester,
    BackupRestoreScreen(filePath: file.path),
    size: size,
    theme: _theme,
  );
  final l10n = _l10n(tester, BackupRestoreScreen);
  await _unlock(tester, l10n);
  await backupStart(
    tester,
    find.widgetWithText(FilledButton, l10n.backupRestoreSection),
  );
  await backupWait(
    tester,
    () => backupSection(l10n.backupNeedsOk).evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
  return l10n;
}

/// DATA-46.4 A and DATA-46.5 A on the address review.
void _review() {
  for (final (size, scale) in [
    (const Size(320, 640), 1.0),
    (const Size(320, 640), 2.0),
  ]) {
    backupTestWidgets(
      'DATA-46.4: the review heading\'s icon sits on its first line at '
      '${size.width.toInt()}×${size.height.toInt()} ×$scale',
      (tester) async {
        final l10n = await _addressReview(tester, size, scale);
        final heading = find.text(l10n.backupNeedsOkTitle);
        final paragraph = tester.renderObject<RenderParagraph>(heading);
        final lines = {
          for (final box in paragraph.getBoxesForSelection(
            TextSelection(
              baseOffset: 0,
              extentOffset: l10n.backupNeedsOkTitle.length,
            ),
          ))
            box.top,
        };
        expect(lines.length, greaterThan(1), reason: 'the heading wraps');
        final firstLine = paragraph
            .getBoxesForSelection(
              const TextSelection(baseOffset: 0, extentOffset: 1),
            )
            .first
            .toRect();
        final lineCentre = paragraph.localToGlobal(firstLine.center).dy;
        final icon = find.descendant(
          of: find.ancestor(of: heading, matching: find.byType(Row)).first,
          matching: find.byIcon(AppIcons.statusWarning),
        );
        expect(
          tester.getCenter(icon).dy,
          moreOrLessEquals(lineCentre, epsilon: 0.5),
        );
      },
    );
  }

  backupTestWidgets(
    'DATA-46.5: wrapped review actions end together at 568×320 ×1.3',
    (tester) async {
      final l10n = await _addressReview(tester, const Size(568, 320), 1.3);
      final cancel = find.widgetWithText(
        OutlinedButton,
        l10n.backupImportCancel,
      );
      final go = find.widgetWithText(
        FilledButton,
        l10n.backupDestinationContinue,
      );
      expect(
        tester.getTopLeft(cancel).dy,
        lessThan(tester.getTopLeft(go).dy),
        reason: 'the two actions wrap at this size',
      );
      expect(tester.getTopRight(cancel).dx, tester.getTopRight(go).dx);
    },
  );
}

/// DATA-46.9 A: an untitled Workshop session Merge keeps as a copy is named
/// as the Workshop names it; an untitled chat keeps History's name.
void _workshopCopy() {
  for (final (locale, workshop, chat) in [
    (const Locale('en'), 'New session (imported)', 'Untitled (imported)'),
    (const Locale('zh'), '新会话（导入）', '未命名（导入）'),
  ]) {
    backupTestWidgets('DATA-46.9: an untitled Workshop copy is a "new session" '
        '(${locale.languageCode})', (tester) async {
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await _chats(tester, fixture, ['']);
      await _chats(tester, fixture, [''], kind: SessionKind.workshop);
      final file = await fixture.backup(tester);
      // Both change on this device, so Merge keeps the backup's as copies.
      await tester.runAsync(() async {
        final sessions = fixture.container.read(sessionRepoProvider);
        for (final id in ['chat0', 'workshop0']) {
          await sessions.insertMessage(
            StoredMessage(
              id: '$id-1',
              sessionId: id,
              createdAt: 1,
              message: Message(
                role: Role.user,
                parts: [TextPart('A different turn of $id')],
              ),
            ),
          );
        }
      });
      await fixture.pump(
        tester,
        BackupRestoreScreen(filePath: file.path),
        locale: locale,
        theme: _theme,
      );
      final l10n = _l10n(tester, BackupRestoreScreen);
      await _unlock(tester, l10n);
      await backupStart(
        tester,
        find.widgetWithText(FilledButton, l10n.backupRestoreSection),
      );
      await backupWait(
        tester,
        () => find.text(l10n.backupRestored).evaluate().isNotEmpty,
      );
      late List<SessionRow> rows;
      await tester.runAsync(() async {
        rows = await fixture.container
            .read(sessionRepoProvider)
            .allSessions(kind: null);
      });
      String copyOf(SessionKind kind) =>
          rows.where((s) => s.kind == kind && s.title.isNotEmpty).single.title;
      expect(copyOf(SessionKind.workshop), workshop);
      expect(copyOf(SessionKind.chat), chat);
    });
  }
}
