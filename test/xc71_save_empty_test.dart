import 'dart:io';

import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/copy_button.dart';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A save dialog that records the names it offered; the user backs out.
class _SaveDialog extends FileSelectorPlatform {
  final offered = <String?>[];

  /// Where the user saves; null: they back out.
  String? answer;

  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    offered.add(options.suggestedName);
    final path = answer;
    return path == null ? null : FileSaveLocation(path);
  }
}

/// XC-71.2 A (owner, 2026-11-27): Save is greyed and does nothing while its
/// text is empty or only spaces, with Copy's disabled look (XC-70.4 A), so
/// an empty code block's header no longer offers a file with no text beside
/// its greyed Copy. It lives in the shared SaveToFileButton, so every Save
/// follows.
void main() {
  late _SaveDialog dialog;
  late FileSelectorPlatform oldFiles;

  setUp(() {
    oldFiles = FileSelectorPlatform.instance;
    dialog = _SaveDialog();
    FileSelectorPlatform.instance = dialog;
  });

  tearDown(() => FileSelectorPlatform.instance = oldFiles);

  /// A desktop's save dialog; reset in the test body, before the binding
  /// checks its debug variables.
  Future<void> onLinux(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  Widget host(Widget child) => l10nHost(Center(child: child), scaffold: true);

  Color disabled(WidgetTester tester, Finder at) => Theme.of(
    tester.element(at),
  ).colorScheme.onSurface.withValues(alpha: 0.38);

  /// The glyph as drawn: an Icon's own colour wins over the theme round it.
  Color? glyph(WidgetTester tester, Finder button) => tester
      .widget<RichText>(
        find.descendant(
          of: find.descendant(of: button, matching: find.byType(Icon)),
          matching: find.byType(RichText),
        ),
      )
      .text
      .style!
      .color;

  for (final compact in [true, false]) {
    final kind = compact ? 'compact' : 'boxed';
    for (final text in ['', '  \n']) {
      testWidgets(
        'a $kind Save with ${text.isEmpty ? 'no text' : 'only '
                  'spaces'} is greyed and offers no file',
        (tester) => onLinux(() async {
          await tester.pumpWidget(
            host(
              SaveToFileButton(
                text: text,
                suggestedName: 'code.txt',
                compact: compact,
              ),
            ),
          );
          final save = find.byType(SaveToFileButton);
          if (compact) {
            expect(
              tester.widget<IconButton>(find.byType(IconButton)).onPressed,
              isNull,
            );
          } else {
            final semantics = tester.widget<Semantics>(
              find.descendant(
                of: save,
                matching: find.byWidgetPredicate(
                  (w) => w is Semantics && w.properties.button == true,
                ),
              ),
            );
            expect(semantics.properties.enabled, isFalse);
            expect(tester.widget<InkWell>(find.byType(InkWell)).onTap, isNull);
          }
          expect(glyph(tester, save), isSameColorAs(disabled(tester, save)));
          await tester.tap(save, warnIfMissed: false);
          await tester.pumpAndSettle();
          expect(dialog.offered, isEmpty, reason: 'no save dialog opened');
        }),
      );
    }

    testWidgets(
      'a $kind Save with text offers its file',
      (tester) => onLinux(() async {
        await tester.pumpWidget(
          host(
            SaveToFileButton(
              text: 'print(1)',
              suggestedName: 'code.py',
              compact: compact,
            ),
          ),
        );
        final save = find.byType(SaveToFileButton);
        expect(
          glyph(tester, save),
          isNot(isSameColorAs(disabled(tester, save))),
        );
        await tester.tap(save);
        await tester.pumpAndSettle();
        expect(dialog.offered, ['code.py']);
      }),
    );
  }

  testWidgets('Save follows its text: emptied, it greys at once', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(SaveToFileButton(text: 'Hi', suggestedName: 'a.txt')),
    );
    final save = find.byType(SaveToFileButton);
    expect(tester.widget<InkWell>(find.byType(InkWell)).onTap, isNotNull);
    await tester.pumpWidget(
      host(SaveToFileButton(text: ' ', suggestedName: 'a.txt')),
    );
    expect(tester.widget<InkWell>(find.byType(InkWell)).onTap, isNull);
    expect(glyph(tester, save), isSameColorAs(disabled(tester, save)));
  });

  testWidgets('emptied while it says Saved, it greys and drops Saved', (
    tester,
  ) async {
    final folder = Directory.systemTemp.createTempSync('xc71_save_');
    addTearDown(() => folder.deleteSync(recursive: true));
    dialog.answer = '${folder.path}/a.txt';
    await onLinux(() async {
      await tester.pumpWidget(
        host(SaveToFileButton(text: 'Hi', suggestedName: 'a.txt')),
      );
      await tester.tap(find.byType(SaveToFileButton));
      // The file is written for real.
      for (var i = 0; i < 20 && findTooltip('Saved').evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      expect(findTooltip('Saved'), findsOneWidget);
      await tester.pumpWidget(
        host(SaveToFileButton(text: '', suggestedName: 'a.txt')),
      );
      expect(findTooltip('Saved'), findsNothing);
      expect(findTooltip('Save'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
    });
  });

  testWidgets(
    "an empty code block's Copy and Save are both greyed; a "
    "filled one's are live",
    (tester) => onLinux(() async {
      await tester.pumpWidget(
        host(
          const SingleChildScrollView(
            child: AppMarkdown(
              data: '```python\n\n```\n\nThen:\n\n```python\nprint(1)\n```\n',
              fontSize: 14,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final saves = find.byType(SaveToFileButton);
      final copies = find.byType(CopyButton);
      expect(saves, findsNWidgets(2));
      expect(copies, findsNWidgets(2));
      InkWell well(Finder f) => tester.widget<InkWell>(
        find.descendant(of: f, matching: find.byType(InkWell)),
      );
      expect(well(copies.at(0)).onTap, isNull);
      expect(well(saves.at(0)).onTap, isNull);
      expect(well(copies.at(1)).onTap, isNotNull);
      expect(well(saves.at(1)).onTap, isNotNull);

      await tester.tap(saves.at(0), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(dialog.offered, isEmpty);
      await tester.tap(saves.at(1));
      await tester.pumpAndSettle();
      expect(dialog.offered.single, matches(RegExp(r'^code_.*\.py$')));
    }),
  );
}
