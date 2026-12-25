import 'package:buddy/features/settings/backup/backup_history_picker.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

const _drawing = <String, dynamic>{
  'id': 'drawing',
  'kind': 'drawing',
  'title': 'Untitled drawing',
  'bytes': 8192,
  'textBytes': 2048,
};

Future<void> _open(
  WidgetTester tester, {
  required List<Map<String, dynamic>> entries,
  required Size size,
  Locale locale = const Locale('en'),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    l10nHost(
      Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showBackupHistoryPicker(
              context,
              title: 'Draw history',
              entries: entries,
              selected: {for (final e in entries) e['id'] as String},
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
}

void main() {
  // A tall sheet keeps a fixed header and footer; a keyboard-height one (under
  // 360 dp) scrolls everything as one list. Both show the same line.
  for (final size in const [Size(800, 900), Size(800, 500)]) {
    testWidgets('a search matching no history says so, not "nothing to export" '
        '(${size.height.toInt()} px)', (tester) async {
      await _open(tester, entries: const [_drawing], size: size);
      expect(find.text('Untitled drawing'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'cat');
      await tester.pumpAndSettle();
      expect(find.text('No matches'), findsOneWidget);
      expect(find.text('Nothing to export yet.'), findsNothing);
      // Clearing the search brings the item back.
      await tester.enterText(find.byType(TextField), '');
      await tester.pumpAndSettle();
      expect(find.text('Untitled drawing'), findsOneWidget);
      expect(find.text('No matches'), findsNothing);
    });
  }

  testWidgets('a search with no match reads 没有匹配结果 in Chinese', (tester) async {
    await _open(
      tester,
      entries: const [_drawing],
      size: const Size(800, 900),
      locale: const Locale('zh'),
    );
    await tester.enterText(find.byType(TextField), 'cat');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配结果'), findsOneWidget);
    expect(find.text('暂无内容可导出。'), findsNothing);
  });

  testWidgets('an empty history still says there is nothing to export', (
    tester,
  ) async {
    await _open(tester, entries: const [], size: const Size(800, 900));
    expect(find.text('Nothing to export yet.'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'cat');
    await tester.pumpAndSettle();
    expect(find.text('Nothing to export yet.'), findsOneWidget);
    expect(find.text('No matches'), findsNothing);
  });

  // DATA-46 line 8: the search matches what each row shows, as the History
  // drawers do: the query without the space a keyboard leaves after a word,
  // and an untitled item by the label it is shown with.
  const untitled = <String, dynamic>{
    'id': 'blank',
    'kind': 'drawing',
    'title': '',
    'bytes': 8192,
    'textBytes': 2048,
  };
  const cats = <String, dynamic>{
    'id': 'cats',
    'kind': 'chat',
    'title': 'Names for the cat',
    'bytes': 4096,
    'textBytes': 1024,
  };

  testWidgets('a trailing space still finds the item', (tester) async {
    await _open(
      tester,
      entries: const [cats, untitled],
      size: const Size(800, 900),
    );
    await tester.enterText(find.byType(TextField), 'cat ');
    await tester.pumpAndSettle();
    expect(find.text('Names for the cat'), findsOneWidget);
    expect(find.text('Untitled drawing'), findsNothing);
    expect(find.text('No matches'), findsNothing);
  });

  for (final (locale, query, label) in const [
    (Locale('en'), 'untitled', 'Untitled drawing'),
    (Locale('zh'), '未命名', null),
  ]) {
    testWidgets('an untitled item is found by the label it shows '
        '(${locale.languageCode})', (tester) async {
      await _open(
        tester,
        entries: const [cats, untitled],
        size: const Size(800, 900),
        locale: locale,
      );
      final shown = label ?? _untitledDrawLabel(tester);
      expect(shown.toLowerCase(), contains(query));
      await tester.enterText(find.byType(TextField), query);
      await tester.pumpAndSettle();
      expect(find.text(shown), findsOneWidget);
      expect(find.text('Names for the cat'), findsNothing);
    });
  }
}

String _untitledDrawLabel(WidgetTester tester) => AppLocalizations.of(
  tester.element(find.byType(TextField)),
).backupItemUntitledDraw;
