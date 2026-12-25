import 'dart:ui' show CheckedState, PointerDeviceKind;

import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/beside_or_below.dart';
import 'package:buddy/ui/widgets/round_check.dart';
import 'package:buddy/ui/widgets/search_box.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const _entries = <Map<String, dynamic>>[
  {
    'id': 'chat',
    'kind': 'chat',
    'title': 'A chat',
    'bytes': 4096,
    'textBytes': 1024,
  },
  {
    'id': 'drawing',
    'kind': 'drawing',
    'title': 'A drawing',
    'bytes': 8192,
    'textBytes': 2048,
  },
  {
    'id': 'plain',
    'kind': 'call',
    'title': 'Text transcript',
    'bytes': 1024,
    'textBytes': 1024,
  },
];

Future<void> _openPicker(
  WidgetTester tester, {
  List<Map<String, dynamic>> entries = _entries,
  Set<String> selected = const {'chat'},
  Set<String> textOnly = const {},
  bool allowTextOnly = true,
  required ValueChanged<BackupHistorySelection?> onResult,
}) async {
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    l10nHost(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => onResult(
              await showBackupHistoryPicker(
                context,
                title: 'History',
                entries: entries,
                selected: selected,
                textOnly: textOnly,
                allowTextOnly: allowTextOnly,
              ),
            ),
            child: const Text('Pick'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Pick'));
  await tester.pumpAndSettle();
}

AppLocalizations _copy(WidgetTester tester) =>
    AppLocalizations.of(tester.element(find.byType(TextField)));

void main() {
  testWidgets(
    'round select-all reports selection and includes filtered items',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        BackupHistorySelection? result;
        await _openPicker(tester, onResult: (value) => result = value);
        final l10n = _copy(tester);
        final toggle = find.byType(SelectAllButton);
        expect(
          tester.getSemantics(toggle),
          matchesSemantics(
            hasCheckedState: true,
            isChecked: false,
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            isFocusable: true,
            hasTapAction: true,
            hasFocusAction: true,
            label: l10n.historyPickerSelectAll,
          ),
        );
        await tester.enterText(find.byType(TextField), 'A chat');
        await tester.pump();
        await tester.tap(toggle);
        await tester.pump();
        expect(tester.widget<SelectAllButton>(toggle).checked, isTrue);
        expect(
          tester.getSemantics(toggle),
          matchesSemantics(
            hasCheckedState: true,
            isChecked: true,
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            isFocusable: true,
            hasTapAction: true,
            hasFocusAction: true,
            label: l10n.historyPickerSelectAll,
          ),
        );
        await tester.tap(find.text(l10n.backupSelectionApply));
        await tester.pumpAndSettle();
        expect(result!.ids, {'chat', 'drawing', 'plain'});
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('empty history leaves select-all unchecked and disabled', (
    tester,
  ) async {
    await _openPicker(
      tester,
      entries: const [],
      selected: const {},
      onResult: (_) {},
    );
    final toggle = tester.widget<SelectAllButton>(find.byType(SelectAllButton));
    expect(toggle.checked, isFalse);
    expect(toggle.onPressed, isNull);
  });
  testWidgets(
    'outlined search and single rows expose only selected media chips',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        BackupHistorySelection? result;
        await _openPicker(tester, onResult: (value) => result = value);
        final l10n = _copy(tester);
        // The app's one search box (owner, 2026-12-01), outlined by the
        // app's theme, which owns the outline.
        expect(find.byType(SearchBox), findsOneWidget);
        final search = tester.widget<TextField>(find.byType(TextField));
        expect(search.decoration!.border, isNull);
        expect(find.byIcon(AppIcons.search), findsOneWidget);
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(find.byType(Checkbox), findsNothing);
        expect(find.byType(RoundCheck), findsNWidgets(4));
        final rowCheck = find.widgetWithIcon(IconButton, AppIcons.roundCheckOn);
        expect(rowCheck, findsOneWidget);
        expect(
          tester
              .getSemantics(
                find
                    .ancestor(
                      of: rowCheck,
                      matching: find.byType(MergeSemantics),
                    )
                    .first,
              )
              .flagsCollection
              .isChecked,
          CheckedState.isTrue,
        );
        expect(find.byType(Divider), findsNWidgets(4));
        expect(find.text(l10n.backupTextOnlyShort), findsOneWidget);
        expect(
          find.text(l10n.backupSelectionCountAndTotal(1, 3, '4.0 KB')),
          findsOneWidget,
        );
        await tester.tap(find.text(l10n.backupTextOnlyShort));
        await tester.pump();
        expect(
          find.text('1.0 KB · ${l10n.backupAttachmentsOmitted}'),
          findsOneWidget,
        );
        expect(
          find.text(l10n.backupSelectionCountAndTotal(1, 3, '1.0 KB')),
          findsOneWidget,
        );
        await tester.tap(find.text('A chat'));
        await tester.pump();
        expect(find.text(l10n.backupTextOnlyShort), findsNothing);
        await tester.tap(find.text('Text transcript'));
        await tester.pump();
        expect(find.text(l10n.backupTextOnlyShort), findsNothing);
        await tester.tap(find.text('A chat'));
        await tester.pump();
        expect(
          tester
              .widget<FilterChip>(
                find.widgetWithText(FilterChip, l10n.backupTextOnlyShort),
              )
              .selected,
          isTrue,
        );
        await tester.tap(find.text(l10n.backupSelectionApply));
        await tester.pumpAndSettle();
        expect(result!.ids, {'chat', 'plain'});
        expect(result!.textOnly, {'chat:chat'});
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('bulk text-only toggles media preferences across all items', (
    tester,
  ) async {
    BackupHistorySelection? result;
    await _openPicker(tester, onResult: (value) => result = value);
    final l10n = _copy(tester);
    await tester.tap(find.text(l10n.backupTextOnlyAll));
    await tester.pump();
    await tester.tap(find.text(l10n.historyPickerSelectAll));
    await tester.pump();
    expect(find.text(l10n.backupTextOnlyShort), findsNWidgets(2));
    expect(
      find.text(l10n.backupSelectionCountAndTotal(3, 3, '4.0 KB')),
      findsOneWidget,
    );
    await tester.tap(find.text(l10n.backupTextOnlyShort).first);
    await tester.pump();
    expect(
      tester
          .widget<FilterChip>(
            find.widgetWithText(FilterChip, l10n.backupTextOnlyAll),
          )
          .selected,
      isFalse,
    );
    await tester.tap(find.text(l10n.backupTextOnlyAll));
    await tester.pump();
    await tester.tap(find.text(l10n.backupTextOnlyAll));
    await tester.pump();
    expect(
      find.text(l10n.backupSelectionCountAndTotal(3, 3, '13.0 KB')),
      findsOneWidget,
    );
    await tester.tap(find.text(l10n.historyPickerSelectAll));
    await tester.pump();
    expect(find.text(l10n.backupTextOnlyShort), findsNothing);
    expect(
      find.text(l10n.backupSelectionCountAndTotal(0, 3, '0 B')),
      findsOneWidget,
    );
    await tester.tap(find.text(l10n.backupSelectionApply));
    await tester.pumpAndSettle();
    expect(result!.ids, isEmpty);
    expect(result!.textOnly, isEmpty);
  });

  for (final allowTextOnly in [false, true]) {
    testWidgets(
      'no media controls for ${allowTextOnly ? 'text-only history' : 'restore'}',
      (tester) async {
        await _openPicker(
          tester,
          entries: allowTextOnly ? [_entries.last] : _entries,
          selected: {'chat', 'drawing', 'plain'},
          allowTextOnly: allowTextOnly,
          onResult: (_) {},
        );
        expect(find.byType(FilterChip), findsNothing);
      },
    );
  }

  testWidgets(
    'cancel discards item and bulk changes without mutating caller sets',
    (tester) async {
      final selected = {'chat'};
      final text = <String>{};
      BackupHistorySelection? result;
      await _openPicker(
        tester,
        selected: selected,
        textOnly: text,
        onResult: (value) => result = value,
      );
      final l10n = _copy(tester);
      await tester.tap(find.text(l10n.backupTextOnlyShort));
      await tester.pump();
      await tester.tap(find.text(l10n.backupTextOnlyAll));
      await tester.pump();
      await tester.tap(find.text(l10n.historyPickerSelectAll));
      await tester.pump();
      await tester.tap(find.text(l10n.historyPickerSelectAll));
      await tester.pump();
      await tester.tap(find.text(l10n.backupSelectionCancel));
      await tester.pumpAndSettle();
      expect(result, isNull);
      expect(selected, {'chat'});
      expect(text, isEmpty);
    },
  );
  testWidgets('a hovered title draws a 10 px rounded highlight with 12 px '
      'beside the text (owner, 2026-11-15)', (tester) async {
    await _openPicker(tester, onResult: (_) {});
    // 'A chat' has Text only beside it; 'Text transcript' has nothing.
    for (final title in ['A chat', 'Text transcript']) {
      final ink = tester.getRect(
        find
            .ancestor(of: find.text(title), matching: find.byType(InkWell))
            .first,
      );
      final text = tester.getRect(
        find
            .ancestor(of: find.text(title), matching: find.byType(Column))
            .first,
      );
      expect(text.left - ink.left, 12, reason: title);
      expect(ink.right - text.right, 12, reason: title);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: ink.center);
      await tester.pumpAndSettle();
      final material = Material.of(tester.element(find.text(title)));
      final origin = (material as RenderBox).localToGlobal(Offset.zero);
      final want = ink.shift(-origin);
      expect(
        material,
        paints..something((method, args) {
          if (method != #drawRRect) return false;
          final r = args.first as RRect;
          return (r.left - want.left).abs() < 0.5 &&
              (r.top - want.top).abs() < 0.5 &&
              (r.right - want.right).abs() < 0.5 &&
              (r.bottom - want.bottom).abs() < 0.5 &&
              r.tlRadiusX == 10 &&
              r.brRadiusX == 10;
        }),
        reason: title,
      );
      await mouse.removePointer();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('Text only goes under a title whose word fits the row only '
      'without the highlight padding, so the word stays whole', (tester) async {
    const word = 'Neighbourhood';
    tester.view.physicalSize = const Size(480, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nHost(
        Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showBackupHistoryPicker(
                context,
                title: 'History',
                entries: const [
                  {
                    'id': 'chat',
                    'kind': 'chat',
                    'title': word,
                    'bytes': 4096,
                    'textBytes': 1024,
                  },
                ],
                selected: {'chat'},
                textOnly: {},
              ),
              child: const Text('Pick'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Pick'));
    await tester.pumpAndSettle();
    final title = tester.renderObject<RenderParagraph>(find.text(word));
    final wordWidth = title.getMaxIntrinsicWidth(double.infinity);
    // The row's own Text only, not the header's Text only for all.
    final rowChip = find.descendant(
      of: find.byType(BesideOrBelow),
      matching: find.byType(FilterChip),
    );
    final chip = tester.getRect(rowChip).width;
    final row = tester.getRect(find.byType(BesideOrBelow)).width;
    // Leave the title's place beside Text only (the row less the chip and
    // its 8 px gap) 12 px wider than the word: room for the word alone, not
    // for the word and the highlight's 12 px on each side.
    final grow = wordWidth + 12 - (row - chip - 8);
    tester.view.physicalSize = Size(480 + grow, 900);
    await tester.pumpAndSettle();

    final label = tester.getRect(find.text(word));
    expect(tester.getRect(rowChip).top, greaterThan(label.bottom));
    expect(
      tester.renderObject<RenderParagraph>(find.text(word)).size.width,
      greaterThanOrEqualTo(wordWidth - 0.5),
    );
  });

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    for (final apply in [false, true]) {
      testWidgets(
        'short keyboard sheet keeps search, selection and ${apply ? 'Apply' : 'Cancel'} reachable (${locale.languageCode})',
        (tester) async {
          tester.view.physicalSize = const Size(320, 568);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          BackupHistorySelection? result;
          final english = locale.languageCode == 'en';
          await tester.pumpWidget(
            l10nHost(
              Builder(
                builder: (context) => Scaffold(
                  body: TextButton(
                    onPressed: () async =>
                        result = await showBackupHistoryPicker(
                          context,
                          title: 'History',
                          entries: [
                            for (var i = 0; i < 20; i++)
                              {
                                'id': '$i',
                                'kind': 'chat',
                                'title': 'Chat $i',
                                'bytes': 4096,
                                'textBytes': 1024,
                              },
                          ],
                          selected: {'0'},
                          textOnly: {},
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
          final search = find.byType(TextField);
          await tester.tap(search);
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await tester.pumpAndSettle();
          await tester.enterText(search, 'Chat 19');
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          final all = find.byType(SelectAllButton);
          await tester.ensureVisible(all);
          await tester.pumpAndSettle();
          await tester.tap(all);
          await tester.pump();
          await tester.tap(all);
          await tester.pump();
          final row = find.text('Chat 19').last;
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          await tester.tap(row);
          await tester.pump();
          final l10n = _copy(tester);
          final textOnly = find.text(l10n.backupTextOnlyShort);
          await tester.ensureVisible(textOnly);
          await tester.pumpAndSettle();
          await tester.tap(textOnly);
          await tester.pump();
          final summary = find.text(
            l10n.backupSelectionCountAndTotal(1, 20, '1.0 KB'),
          );
          await tester.ensureVisible(summary);
          await tester.pumpAndSettle();
          expect(summary, findsOneWidget);
          final action = find.text(
            apply ? (english ? 'Apply' : '应用') : (english ? 'Cancel' : '取消'),
          );
          await tester.ensureVisible(action);
          await tester.pumpAndSettle();
          await tester.tap(action);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          if (apply) {
            expect(result!.ids, {'19'});
            expect(result!.textOnly, {'chat:19'});
          } else {
            expect(result, isNull);
          }
        },
      );
    }
  }
}
