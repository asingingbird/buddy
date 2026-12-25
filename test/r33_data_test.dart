import 'dart:async';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/session_repo.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/backup/backup_file_picker.dart';
import 'package:buddy/features/settings/backup/backup_flow.dart';
import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/features/settings/backup/backup_restore_screen.dart';
import 'package:buddy/features/settings/widgets/settings_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/config/backup_selection.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/config/config_service_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The eleventh-review decision page's backup cards, built with the owner's
/// recommended options (owner, 2026-11-12): DATA-47.1 A and REG-249.2 A.
/// (UNC-221 A changes no code.)
void main() {
  setUpAll(loadRealFonts);

  _workshopMark();
  _workshopLabel();
  _busyLine();
}

const _pass = 'Tr0ubad0ur&3';

final _theme = AppTheme.light();

AppLocalizations _l10n(WidgetTester tester, Type screen) =>
    AppLocalizations.of(tester.element(find.byType(screen)));

/// One session per title, of [kind], with one message each.
Future<void> _sessions(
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
        updatedAt: 2 + i,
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

/// Two untitled chats' worth of history: an untitled chat, a titled one and
/// an untitled Workshop session.
Future<void> _history(WidgetTester tester, BackupUiFixture fixture) async {
  await _sessions(tester, fixture, ['', 'Weekly plan']);
  await _sessions(tester, fixture, [''], kind: SessionKind.workshop);
}

/// DATA-47.1 A in the file: a Workshop session's preview entry carries
/// `sessionKind: workshop`, a chat's carries no such field, and the entries
/// Back up reuses for its estimate keep it.
void _workshopMark() => backupTestWidgets(
  'DATA-47.1: Back up marks only Workshop sessions\' entries, also from its '
  'cached sizes',
  (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await _history(tester, fixture);
    late List<Map<String, dynamic>> fresh;
    late List<Map<String, dynamic>> cached;
    await tester.runAsync(() async {
      final service = fixture.container.read(configServiceProvider);
      const selection = BackupSelection(settings: false, chatIds: null);
      fresh = [
        ...(await service.prepareBackup(selection)).header['entries'] as List,
      ].cast();
      cached = [
        ...(await service.prepareBackup(
              selection,
              previewSizes: {
                for (final e in fresh) '${e['kind']}:${e['id']}': e,
              },
            )).header['entries']
            as List,
      ].cast();
    });
    for (final entries in [fresh, cached]) {
      final byId = {for (final e in entries) e['id']: e};
      expect(byId['workshop0']?['kind'], 'chat');
      expect(byId['workshop0']?['sessionKind'], 'workshop');
      expect(byId['chat0']?.containsKey('sessionKind'), isFalse);
      expect(byId['chat1']?.containsKey('sessionKind'), isFalse);
    }
  },
);

Finder _sheetText(String text) =>
    find.descendant(of: find.byType(BottomSheet), matching: find.text(text));

/// Opens the Chat history picker of the page on screen ([screen]).
Future<void> _openChatPicker(WidgetTester tester, Type screen) async {
  final l10n = _l10n(tester, screen);
  final row = find.text(l10n.backupChatHistory).last;
  await tester.ensureVisible(row);
  await tester.pumpAndSettle();
  await tester.tap(row);
  await tester.pumpAndSettle();
  expect(find.byType(BottomSheet), findsOneWidget);
}

/// The picker's rows and its search: an untitled Workshop session is "New
/// session", an untitled chat "Untitled chat", and searching the Workshop's
/// name finds it.
void _expectLabels(
  WidgetTester tester, {
  required String workshop,
  required String chat,
}) {
  expect(_sheetText(workshop), findsOneWidget);
  expect(_sheetText(chat), findsOneWidget);
  expect(_sheetText('Weekly plan'), findsOneWidget);
}

Future<void> _expectSearch(
  WidgetTester tester, {
  required String workshop,
  required String chat,
}) async {
  await tester.enterText(
    find.descendant(
      of: find.byType(BottomSheet),
      matching: find.byType(TextField),
    ),
    workshop,
  );
  await tester.pumpAndSettle();
  // The query is in the field too; the row is the other match.
  expect(_sheetText(workshop), findsNWidgets(2));
  expect(_sheetText(chat), findsNothing);
  expect(_sheetText('Weekly plan'), findsNothing);
}

/// DATA-47.1 A in the list: on Back up, on Restore of a new backup, and for
/// an entry without the mark (a backup made before it).
void _workshopLabel() {
  for (final (locale, workshop, chat) in [
    (const Locale('en'), 'New session', 'Untitled chat'),
    (const Locale('zh'), '新会话', '未命名对话'),
  ]) {
    final lang = locale.languageCode;
    backupTestWidgets(
      'DATA-47.1: Back up\'s Chat history names an untitled Workshop session '
      '"$workshop" and finds it ($lang)',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await _history(tester, fixture);
        await fixture.pump(
          tester,
          const BackupExportScreen(),
          size: const Size(390, 844),
          locale: locale,
          theme: _theme,
        );
        await _openChatPicker(tester, BackupExportScreen);
        _expectLabels(tester, workshop: workshop, chat: chat);
        await _expectSearch(tester, workshop: workshop, chat: chat);
      },
    );

    backupTestWidgets(
      'DATA-47.1: Restore of a new backup names its untitled Workshop session '
      '"$workshop" ($lang)',
      (tester) async {
        final fixture = BackupUiFixture();
        await fixture.init(tester);
        await _history(tester, fixture);
        final file = await fixture.backup(tester);
        await fixture.pump(
          tester,
          BackupRestoreScreen(filePath: file.path),
          size: const Size(390, 844),
          locale: locale,
          theme: _theme,
        );
        final l10n = _l10n(tester, BackupRestoreScreen);
        await tester.enterText(find.byType(TextField), _pass);
        await tester.pump();
        await backupStart(
          tester,
          find.widgetWithText(FilledButton, l10n.backupUnlock),
        );
        await backupWait(
          tester,
          () => find
              .byWidgetPredicate(
                (w) =>
                    w is SettingsSectionLabel &&
                    w.label == l10n.backupRestoreInclude,
              )
              .evaluate()
              .isNotEmpty,
        );
        await _openChatPicker(tester, BackupRestoreScreen);
        _expectLabels(tester, workshop: workshop, chat: chat);
        await _expectSearch(tester, workshop: workshop, chat: chat);
      },
    );

    testWidgets('DATA-47.1: an entry without the mark keeps "$chat" ($lang)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final entries = [
        // A Workshop session in a backup made before DATA-47.1.
        {'id': 'workshop0', 'kind': 'chat', 'title': '', 'bytes': 157},
        {'id': 'chat0', 'kind': 'chat', 'title': '', 'bytes': 141},
      ];
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showBackupHistoryPicker(
                  context,
                  title: 'Chat history',
                  entries: entries,
                  selected: const {},
                  textOnly: const {},
                ),
                child: const Text('Pick'),
              ),
            ),
          ),
          locale: locale,
        ),
      );
      await tester.tap(find.text('Pick'));
      await tester.pumpAndSettle();
      expect(_sheetText(chat), findsNWidgets(2));
      expect(_sheetText(workshop), findsNothing);
    });
  }
}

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

/// REG-249.2 A: while Restore's error card shows, Choose another file…
/// puts the spinner and "Opening the file…" centred under the card's
/// buttons, in view on a phone on its side and upright, and the file card
/// shows none: one line on the page.
void _busyLine() {
  for (final (locale, opening) in [
    (const Locale('en'), 'Opening the file…'),
    (const Locale('zh'), '正在打开文件…'),
  ]) {
    for (final (name, size, padding) in [
      // 24 dp status bar, 48 dp three-button bar on the right.
      ('on its side', const Size(844, 390), const (24.0, 48.0, 0.0)),
      // 24 dp status bar, 48 dp navigation bar at the bottom.
      ('upright', const Size(390, 844), const (24.0, 0.0, 48.0)),
    ]) {
      backupTestWidgets(
        'REG-249.2: on a phone $name, "$opening" sits centred under the '
        'error card\'s buttons (${locale.languageCode})',
        (tester) async {
          final fixture = BackupUiFixture();
          await fixture.init(tester);
          final runner = _Runner()..install(tester);
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          final (top, right, bottom) = padding;
          final bars = FakeViewPadding(top: top, right: right, bottom: bottom);
          tester.view.padding = bars;
          tester.view.viewPadding = bars;
          await fixture.pump(
            tester,
            BackupRestoreScreen(
              filePath: '${fixture.root.path}/missing-2026-11-11.bbk',
            ),
            size: size,
            locale: locale,
            theme: _theme,
          );
          await backupWait(
            tester,
            () => find.byType(BackupDoneView).evaluate().isNotEmpty,
          );
          final l10n = _l10n(tester, BackupRestoreScreen);
          final another = find.widgetWithText(
            OutlinedButton,
            l10n.backupChooseAnother,
          );
          final again = find.widgetWithText(FilledButton, l10n.backupTryAgain);
          // As the user does: scroll to the buttons, then tap.
          await tester.ensureVisible(again);
          await tester.pumpAndSettle();
          await tester.tap(another);
          await tester.pump();
          expect(runner.answers, hasLength(1));
          expect(find.text(opening), findsOneWidget);
          expect(find.byType(CircularProgressIndicator), findsOneWidget);
          final card = find.byType(BackupDoneView);
          expect(
            find.descendant(of: card, matching: find.text(opening)),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: card,
              matching: find.byType(CircularProgressIndicator),
            ),
            findsOneWidget,
          );
          expect(tester.widget<ButtonStyleButton>(another).onPressed, isNull);
          expect(tester.widget<ButtonStyleButton>(again).onPressed, isNull);
          final spinner = tester.getRect(
            find.byType(CircularProgressIndicator),
          );
          final text = tester.getRect(find.text(opening));
          // Under the lowest button.
          final buttons = [another, again]
              .map((b) => tester.getRect(b).bottom)
              .reduce((a, b) => a > b ? a : b);
          expect(spinner.top, greaterThan(buttons));
          // Centred in the card: the spinner and its text as one.
          final cardRect = tester.getRect(card);
          expect(
            (spinner.left + text.right) / 2,
            moreOrLessEquals(cardRect.center.dx, epsilon: 1),
          );
          // In view: below the top bar, above the bottom edge and bar.
          final list = tester.getRect(
            find
                .descendant(
                  of: find.byType(BackupRestoreScreen),
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          expect(spinner.top, greaterThanOrEqualTo(list.top));
          expect(text.bottom, lessThanOrEqualTo(size.height - bottom));
          // The picker answers: the line goes and the buttons come back.
          await runner.land(tester, null);
          expect(find.text(opening), findsNothing);
          expect(
            tester.widget<ButtonStyleButton>(another).onPressed,
            isNotNull,
          );
        },
      );
    }
  }
}
