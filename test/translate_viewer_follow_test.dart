import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_viewer.dart';
import 'package:buddy/features/translate/translate_overlay.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _Held extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    imageEntries: [
      ImageEntry(id: 'pic', attachmentId: 'att', phase: TranslatePhase.working),
    ],
  );
}

const _box = OcrBox(
  box: [0.1, 0.1, 0.5, 0.2],
  sourceBoxes: [
    [0.1, 0.1, 0.5, 0.2],
  ],
  src: 'Hello',
  tgt: 'Hallo',
);

/// Owner, 2026-11-23: a viewer opened while its picture is translated shows
/// the translations as they arrive, as the card does, and saves only once
/// the picture is done.
void main() {
  testWidgets('opened mid-run, the viewer follows its card and saves once '
      'it is done', (tester) async {
    final container = ProviderContainer(
      overrides: [translateControllerProvider.overrideWith(_Held.new)],
    );
    addTearDown(container.dispose);
    final bytes = img.encodePng(img.Image(width: 40, height: 20));
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        TranslateImageViewer(
          bytes: bytes,
          entryId: 'pic',
          boxes: const [],
          obstacles: const [],
          initialShowOriginal: false,
        ),
      ),
    );
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    IconButton save() => tester.widget<IconButton>(
      find
          .ancestor(
            of: findTooltip(l10n.drawSaveToDevice),
            matching: find.byType(IconButton),
          )
          .first,
    );
    List<OcrBox> drawn() => tester
        .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay))
        .boxes;
    expect(drawn(), isEmpty);
    // Shown at most 4096 px on its longer side (review 2026-11-23).
    expect(
      tester
          .widget<TranslateImageOverlay>(find.byType(TranslateImageOverlay))
          .displaySize,
      const Size(4096, 4096),
    );
    expect(save().onPressed, isNull, reason: 'half-drawn: nothing to save');

    final ctl = container.read(translateControllerProvider.notifier);
    ctl.state = ctl.state.copyWith(
      imageEntries: [
        ctl.state.imageEntries.single.copyWith(boxes: const [_box]),
      ],
    );
    await tester.pump();
    expect(drawn(), [_box], reason: 'a batch arrived');
    expect(save().onPressed, isNull);

    ctl.state = ctl.state.copyWith(
      imageEntries: [
        ctl.state.imageEntries.single.copyWith(phase: TranslatePhase.done),
      ],
    );
    await tester.pump();
    expect(drawn(), [_box]);
    expect(save().onPressed, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });
}
