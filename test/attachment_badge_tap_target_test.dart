import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// The × and pencil badges on a pending picture in Chat's input bar
/// ([PendingAttachmentThumb]), measured as drawn.
///
/// Each badge is a 32 px disc in a full 48 px tap target, centred on its
/// corner of the 56 px picture, so half of each target lies outside the
/// picture (REG-238; r26_ui_draw_test checks where taps there land). These
/// pin the targets themselves: each at least Material's 48 px, and the two
/// apart, so a tap near either corner reaches that corner's button.
void main() {
  Future<AppLocalizations> pumpBar(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    final input = TextEditingController();
    addTearDown(input.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Align(
          alignment: Alignment.bottomCenter,
          child: ChatInputBar(
            controller: input,
            sending: false,
            canSend: true,
            onSend: () {},
            onStop: () {},
            onAttach: () {},
            onCamera: () {},
            pendingImages: const ['f1', 'f2'],
            onRemoveImage: (_) {},
            onReplaceImage: (_, _) {},
            canAttach: true,
            onAttachDoc: () {},
            pendingDocs: const [],
            onRemoveDoc: (_) {},
            canAttachDoc: false,
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    return lookupAppLocalizations(const Locale('en'));
  }

  /// The tap target of the badge whose tooltip is [tooltip]: the IconButton's
  /// box, which a padded tap target grows past the disc it draws.
  Rect target(WidgetTester tester, String tooltip) => tester.getRect(
    find
        .ancestor(of: findTooltip(tooltip), matching: find.byType(IconButton))
        .first,
  );

  testWidgets('each badge takes a full 48 px tap target', (tester) async {
    final l10n = await pumpBar(tester);
    for (final number in [1, 2]) {
      for (final tooltip in [
        l10n.removeImageNumbered(number),
        l10n.annotateImageNumbered(number),
      ]) {
        final rect = target(tester, tooltip);
        expect(
          rect.width,
          greaterThanOrEqualTo(kMinInteractiveDimension),
          reason: tooltip,
        );
        expect(
          rect.height,
          greaterThanOrEqualTo(kMinInteractiveDimension),
          reason: tooltip,
        );
      }
    }
  });

  testWidgets("a picture's two targets do not overlap", (tester) async {
    final l10n = await pumpBar(tester);
    for (final number in [1, 2]) {
      final remove = target(tester, l10n.removeImageNumbered(number));
      final annotate = target(tester, l10n.annotateImageNumbered(number));
      expect(
        remove.overlaps(annotate),
        isFalse,
        reason: 'overlapping targets make one of them untappable ($number)',
      );
    }
  });
}
