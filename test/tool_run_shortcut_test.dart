import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Translate extends TranslateController {
  int runs = 0;
  @override
  TranslateState build() => const TranslateState(
    entries: [TranslationEntry(id: 'text', source: 'Hello')],
  );
  @override
  void setSourceText(String id, String input) {}
  @override
  Future<void> translate(String id) async {
    runs++;
  }
}

class _Scribe extends ScribeController {
  int runs = 0;
  @override
  ScribeState build() => const ScribeState(
    entries: [ScribeEntry(id: 'text', input: 'Hello')],
  );
  @override
  void setInput(String id, String input) {}
  @override
  Future<void> run(String id) async {
    runs++;
  }
}

void main() {
  for (final scribe in [false, true]) {
    for (final platform in TargetPlatform.values) {
      testWidgets(
        'XC30.21 ${platform.name} ${scribe ? 'Scribe' : 'Translate'} preserves paragraphs without running',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final translate = _Translate();
          final writing = _Scribe();
          final db = AppDatabase(NativeDatabase.memory());
          addTearDown(db.close);
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              translateControllerProvider.overrideWith(() => translate),
              scribeControllerProvider.overrideWith(() => writing),
            ],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              scribe ? const ScribeScreen() : const TranslateScreen(),
            ),
          );
          await tester.pumpAndSettle();
          if (scribe) expect(find.text('Select model'), findsOneWidget);
          final field = find.byWidgetPredicate(
            (widget) =>
                widget is TextField &&
                (scribe ? widget.minLines == 5 : widget.maxLines == null),
          );
          await tester.tap(field);
          expect(find.textContaining('Enter to run'), findsNothing);
          final controller = tester.widget<TextField>(field).controller!;
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          tester.testTextInput.updateEditingValue(
            const TextEditingValue(
              text: 'Hello\n',
              selection: TextSelection.collapsed(offset: 6),
            ),
          );
          expect(controller.text, 'Hello\n');
          for (final modifier in [
            LogicalKeyboardKey.controlLeft,
            LogicalKeyboardKey.metaLeft,
          ]) {
            await tester.sendKeyDownEvent(modifier);
            await tester.sendKeyEvent(LogicalKeyboardKey.enter);
            await tester.sendKeyUpEvent(modifier);
          }
          expect(scribe ? writing.runs : translate.runs, 0);
          expect(controller.text, 'Hello\n');
          await tester.pumpWidget(const SizedBox());
          debugDefaultTargetPlatformOverride = null;
        },
      );
    }
  }
}
