import 'dart:typed_data';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

/// A pending image thumbnail's remove (×) button in Chat's and Draw's
/// message box names the image by its place in the row ("Remove image 2"):
/// with TalkBack, a row of bare "Remove" stops left it to the order of the
/// swipe which image each one took away (AndA11y3 N3's follow-up).
void main() {
  ProviderContainer containerFor(WidgetTester tester) {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    return c;
  }

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(411, 914);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
  }

  List<String> removeStops(WidgetTester tester) => [
    for (final n in semanticsStops(tester))
      if (spokenName(n).startsWith('Remove')) spokenName(n),
  ];

  testWidgets('Chat: each pending image\'s × names it by its place', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final removed = <String>[];
    final input = TextEditingController();
    addTearDown(input.dispose);
    phone(tester);
    await tester.pumpWidget(
      l10nProviderHost(
        containerFor(tester),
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
            pendingImages: const ['i1', 'i2'],
            onRemoveImage: removed.add,
            onReplaceImage: (_, _) {},
            canAttach: false,
            onAttachDoc: () {},
            pendingDocs: const [],
            onRemoveDoc: (_) {},
            canAttachDoc: false,
          ),
        ),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();

    expect(removeStops(tester), ['Remove image 1', 'Remove image 2']);
    await tester.tap(findTooltip('Remove image 2'));
    expect(removed, ['i2']);
    semantics.dispose();
  });

  testWidgets('Draw: each reference image\'s × names it by its place', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final c = containerFor(tester);
    phone(tester);
    await tester.pumpWidget(l10nProviderHost(c, const DrawScreen()));
    await tester.runAsync(pumpEventQueue);
    await tester.pumpAndSettle();
    final draw = c.read(drawControllerProvider.notifier);
    final first = Uint8List.fromList([137, 80, 78, 71, 0, 255, 128, 64]);
    final second = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3, 4]);
    draw.addReference(ReferenceImage(bytes: first, mime: 'image/png'));
    draw.addReference(ReferenceImage(bytes: second, mime: 'image/png'));
    await tester.pump();

    expect(removeStops(tester), ['Remove image 1', 'Remove image 2']);
    await tester.tap(findTooltip('Remove image 1'));
    await tester.pump();
    final left = c.read(drawControllerProvider).draft.references;
    expect(left, hasLength(1));
    expect(left.single.bytes, second);
    expect(removeStops(tester), ['Remove image 1']);
    semantics.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  // XC-50.13: each reference image itself, which opens the viewer, names it
  // by its place too, so it isn't one more stop that reads the same for
  // every image.
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    testWidgets('Draw: each reference image names it by its place '
        '(${locale.languageCode})', (tester) async {
      final semantics = tester.ensureSemantics();
      final c = containerFor(tester);
      phone(tester);
      await tester.pumpWidget(
        l10nProviderHost(c, const DrawScreen(), locale: locale),
      );
      await tester.runAsync(pumpEventQueue);
      await tester.pumpAndSettle();
      final draw = c.read(drawControllerProvider.notifier);
      draw.addReference(
        ReferenceImage(
          bytes: Uint8List.fromList([137, 80, 78, 71, 0, 255, 128, 64]),
          mime: 'image/png',
        ),
      );
      draw.addReference(
        ReferenceImage(
          bytes: Uint8List.fromList([137, 80, 78, 71, 1, 2, 3, 4]),
          mime: 'image/png',
        ),
      );
      await tester.pump();

      final names = [for (final n in semanticsStops(tester)) spokenName(n)];
      final open = [l10n.openImageNumbered(1), l10n.openImageNumbered(2)];
      final remove = [l10n.removeImageNumbered(1), l10n.removeImageNumbered(2)];
      expect(
        [
          for (final name in names)
            if (open.contains(name) || remove.contains(name)) name,
        ],
        [open[0], remove[0], open[1], remove[1]],
      );
      expect(names, isNot(contains(l10n.openImageViewer)));
      semantics.dispose();
      await tester.pumpWidget(const SizedBox());
    });
  }
}
