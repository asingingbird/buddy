import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/voice/mic_button.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

/// Dictation writes to the message box's controller programmatically, which
/// does not reveal the caret the way typing does, so after each write
/// MicButton asks Chat's input bar to scroll (onRevealCaret) and the bar
/// scrolls its box itself. The box caps at 4 visible lines; past that the
/// newest words used to land below the fold and stay there. These run Chat's
/// input bar and dictate through its MicButton, as speech does.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late TextEditingController input;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = await returningUserDatabase();
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    input = TextEditingController();
  });
  tearDown(() async {
    input.dispose();
    container.dispose();
    await db.close();
  });

  final bar = find.byType(ChatInputBar);
  final mic = find.descendant(of: bar, matching: find.byType(MicButton));

  /// Chat's input bar on a 300 px wide page.
  Future<void> pumpBar(WidgetTester tester) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 300,
              child: ChatInputBar(
                controller: input,
                sending: false,
                canSend: true,
                onSend: () {},
                onStop: () {},
                onAttach: () {},
                onCamera: () {},
                pendingImages: const [],
                onRemoveImage: (_) {},
                onReplaceImage: (_, _) {},
                canAttach: false,
                onAttachDoc: () {},
                pendingDocs: const [],
                onRemoveDoc: (_) {},
                canAttachDoc: false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The box's own scroll, which the bar drives.
  ScrollPosition boxScroll(WidgetTester tester) => tester
      .widget<GrowingInputField>(
        find.descendant(of: bar, matching: find.byType(GrowingInputField)),
      )
      .scrollController!
      .position;

  /// Writes [text] with the caret at [caret] (its end when null) as MicButton
  /// does, and asks the bar to reveal it.
  Future<void> dictate(WidgetTester tester, String text, {int? caret}) async {
    final button = tester.widget<MicButton>(mic);
    button.controller.text = text;
    button.controller.selection = TextSelection.collapsed(
      offset: caret ?? text.length,
    );
    button.onRevealCaret!();
    await tester.pumpAndSettle();
  }

  /// [lines] lines of dictated speech.
  String speech(int lines) => [
    for (var n = 0; n < lines; n++) 'line ${n + 1} of dictated speech',
  ].join('\n');

  testWidgets('the caret stays visible well past the 4-line cap', (
    tester,
  ) async {
    await pumpBar(tester);
    var scrolled = false;
    for (var lines = 1; lines <= 8; lines++) {
      await dictate(tester, speech(lines));
      final pos = boxScroll(tester);
      scrolled |= pos.maxScrollExtent > 0;
      // Below the cap the whole text fits and nothing scrolls, so this asks
      // that the newest line is in view rather than for an offset.
      final contentBottom = pos.maxScrollExtent + pos.viewportDimension;
      final windowBottom = pos.pixels + pos.viewportDimension;
      expect(
        windowBottom,
        greaterThanOrEqualTo(contentBottom - 0.5),
        reason:
            'at $lines lines the newest line sits below the fold '
            '(window ends $windowBottom, content ends $contentBottom)',
      );
    }
    expect(scrolled, isTrue, reason: 'the text outgrew the box');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a caret in the MIDDLE scrolls up to it, not to the end', (
    tester,
  ) async {
    await pumpBar(tester);
    await dictate(tester, speech(10));
    var pos = boxScroll(tester);
    expect(pos.maxScrollExtent, greaterThan(0));
    expect(pos.pixels, closeTo(pos.maxScrollExtent, 0.5));

    // Speech is inserted at the user's caret after a manual edit, so the
    // caret is not always at the end: at the very start, the box scrolls up.
    await dictate(tester, speech(10), caret: 0);
    pos = boxScroll(tester);
    expect(
      pos.pixels,
      closeTo(0, 0.5),
      reason: 'scrolled back up to a caret near the top',
    );
    expect(tester.takeException(), isNull);
  });
}
