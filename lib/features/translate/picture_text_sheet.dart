import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/settings/ui_font_size_provider.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_area.dart';
import '../../ui/widgets/copy_button.dart';
import 'translate_read_aloud.dart';

/// The text of a picture as a sheet, to read, select and copy: the OCR
/// tool's Detected text and a Translate picture's Translated text, one
/// builder so the two stay alike. Its title, then Copy and Read aloud,
/// then the text in a read-only box. The layer rule places them (owner,
/// 2026-11-27, XC-71.14 A; DESIGN.md §4): a bare title plays the top bar's
/// part, so the buttons' highlight boxes stand 8 px under it and the text
/// box 16 px under them; their 48 px targets reach past the boxes, the
/// row's top into the title's own room. The buttons stay [AppSpacing.md]
/// in from the sheet's edge, so their icons line up with the text inside
/// the box (a recorded dismissal).
class PictureTextSheet extends ConsumerWidget {
  const PictureTextSheet({
    super.key,
    required this.title,
    required this.text,
    this.localeId,
  });

  final String title;
  final String text;

  /// The text's language for Read aloud, when known (a translation's
  /// target); null detects it from [text].
  final String? localeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A bare header's title stands this far above its own bottom edge.
    const titleRoom = AppSpacing.sm;
    // The buttons' row: 48 px targets around their highlight boxes.
    const inset = MessageActions.boxInset;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            Padding(
              // Under the title, room for the row, which sits at the
              // Stack's foot with its boxes 8 px under the title.
              padding: const EdgeInsets.only(
                bottom:
                    kMinInteractiveDimension -
                    inset -
                    titleRoom +
                    AppSpacing.sm,
              ),
              child: AppPickerHeader(title: title),
            ),
            PositionedDirectional(
              start: AppSpacing.md,
              end: AppSpacing.md,
              bottom: 0,
              child: Wrap(
                spacing: AppSpacing.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  CopyButton(text: text),
                  TranslateReadAloud(text: text, localeId: localeId),
                ],
              ),
            ),
          ],
        ),
        // The text box 16 px under the buttons' boxes.
        const SizedBox(height: AppSpacing.md - inset),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: AppTextArea.readOnly(
              text,
              fontSize: ref.watch(uiTextSizeProvider),
            ),
          ),
        ),
      ],
    );
  }
}
