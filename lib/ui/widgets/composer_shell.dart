import 'dart:io';

import 'package:file_selector/file_selector.dart' show XFile;
import 'package:material_ui/material_ui.dart';
import '../tokens.dart';
import 'control_hit_target.dart';
import 'file_drop_target.dart';
import 'picture_paste.dart';

class ComposerShell extends StatelessWidget {
  const ComposerShell({
    super.key,
    required this.textField,
    required this.actions,
    this.leadingActions,
    this.attachments,
    this.panel,
    this.drop,
    this.actionAlignment = CrossAxisAlignment.center,
  });

  final Widget textField;
  final List<Widget> actions;
  final List<Widget>? leadingActions;
  final Widget? attachments;
  final Widget? panel;

  /// Draw keeps its controls at the field's foot when a short page opens
  /// there. Chat and Workshop retain their centred controls.
  final CrossAxisAlignment actionAlignment;

  /// Accepts files dropped from the OS onto this box, highlighting exactly its
  /// rounded outline while they hover. A picture pasted into the field with
  /// Ctrl+V (⌘V) goes the same way when the clipboard holds no text, and so
  /// does every file copied in a file manager where the drop takes every kind
  /// of file (Chat, the Workshop; owner, 2026-11-29, PASTE-TXT B).
  final FileDropHandler? drop;

  /// The pasted [pictures], taken as dropped ones are.
  static Future<void> _paste(FileDropHandler drop, List<XFile> pictures) async {
    try {
      if (drop.onImages case final onImages?) {
        await onImages(pictures, ignored: false);
      } else {
        await drop.onFiles!(pictures);
      }
    } catch (error, stack) {
      drop.onError(error, stack);
    }
  }

  /// Files copied in a file manager and pasted into a box whose drop takes
  /// every kind of file, taken as a drop of them is: each folder refused
  /// with the drop's own message, the files handed over together, in
  /// order, for its size and type checks (owner, 2026-11-29, PASTE-TXT B).
  static Future<void> _pasteFiles(
    FileDropHandler drop,
    List<String> paths,
  ) async {
    try {
      final files = <XFile>[];
      for (final path in paths) {
        if (await FileSystemEntity.isDirectory(path)) {
          drop.onError(
            const FormatException('Unsupported file'),
            StackTrace.current,
          );
        } else {
          files.add(XFile(path));
        }
      }
      if (files.isNotEmpty) await drop.onFiles!(files);
    } catch (error, stack) {
      drop.onError(error, stack);
    }
  }

  @override
  Widget build(BuildContext context) {
    final drop = this.drop;
    final box = Container(
      decoration: BoxDecoration(
        color: context.appSurfaceSecondary,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: context.appHairline, width: 1),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: AppSpacing.xs,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (panel != null) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: panel!,
            ),
          ],
          if (attachments != null) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.sm,
                AppSpacing.sm,
                AppSpacing.sm,
                AppSpacing.xs,
              ),
              child: attachments!,
            ),
          ],
          Row(
            crossAxisAlignment: actionAlignment,
            children: [
              if (leadingActions != null && leadingActions!.isNotEmpty) ...[
                Wrap(children: leadingActions!),
                const SizedBox(width: AppSpacing.xs),
              ] else
                const SizedBox(width: AppSpacing.sm),
              Expanded(
                // At least a button tall, its line centred there, so a line
                // that fits sits on the buttons' centre when Draw keeps them
                // at the foot; centred buttons are unchanged by it
                // (REG-247.5, owner, 2026-11-11).
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: kMinInteractiveDimension,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        vertical: AppSpacing.sm + 2,
                      ),
                      // A node of its own: a field's node otherwise takes in
                      // the box around it, its chips and buttons too, one
                      // stop taller than a short page, which TalkBack, once
                      // it has scrolled it into view, can neither enter nor
                      // pass (XC-45 line 27).
                      child: Semantics(
                        container: true,
                        // Always in place, so the field keeps its state when
                        // pictures stop being taken.
                        child: PicturePaste.field(
                          enabled: drop?.enabled ?? false,
                          onPictures: (pictures) async {
                            if (drop != null) await _paste(drop, pictures);
                          },
                          // Draw's drop takes only pictures: its prompt
                          // pastes other copied files' names as text.
                          onFiles: drop == null || drop.imagesOnly
                              ? null
                              : (paths) => _pasteFiles(drop, paths),
                          child: textField,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Wrap(
                spacing: 16,
                runSpacing: 16,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: actions,
              ),
            ],
          ),
        ],
      ),
    );
    if (drop == null) return box;
    return FileDropTarget(
      hint: drop.hint,
      onFiles: drop.onFiles,
      onImages: drop.onImages,
      onError: drop.onError,
      enabled: drop.enabled,
      imagesOnly: drop.imagesOnly,
      radius: AppRadius.sm,
      inset: EdgeInsets.zero,
      child: box,
    );
  }
}

class ComposerAttachmentOption {
  const ComposerAttachmentOption({
    required this.icon,
    required this.label,
    required this.onTap,
    this.enabled = true,
    this.disabledHint,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// When false the tile is shown greyed and non-interactive (e.g. Photo when
  /// the model has no vision support).
  final bool enabled;

  /// Optional tooltip shown on a disabled tile explaining why.
  final String? disabledHint;
}

class ComposerAttachmentPanel extends StatelessWidget {
  const ComposerAttachmentPanel({super.key, required this.options});

  final List<ComposerAttachmentOption> options;

  /// Around the tiles, inside a rounded composer box (Chat, Draw).
  static const padding = EdgeInsets.fromLTRB(
    AppSpacing.xs,
    AppSpacing.xs,
    AppSpacing.xs,
    0,
  );

  @override
  Widget build(BuildContext context) {
    if (options.isEmpty) return const SizedBox.shrink();

    return Padding(
      padding: padding,
      child: Wrap(
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: options
            .map((opt) => _ComposerAttachmentTile(option: opt))
            .toList(),
      ),
    );
  }
}

class _ComposerAttachmentTile extends StatelessWidget {
  const _ComposerAttachmentTile({required this.option});

  final ComposerAttachmentOption option;

  @override
  Widget build(BuildContext context) {
    final enabled = option.enabled;
    final fg = enabled ? context.appAccent : context.appSecondaryText;
    // Icon-only square tile; the label is now a hover tooltip. Smaller since the
    // text is gone.
    final tile = ControlHitTarget(
      child: Opacity(
        opacity: enabled ? 1.0 : 0.5,
        child: Material(
          color: context.appSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(color: context.appHairline),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: enabled ? option.onTap : null,
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: SizedBox(
              width: 40,
              height: 40,
              child: Icon(option.icon, color: fg, size: 22),
            ),
          ),
        ),
      ),
    );
    // Tooltip: the label always, or the disabled reason when disabled.
    final tip = (!enabled && option.disabledHint != null)
        ? option.disabledHint!
        : option.label;
    // One stop per tile: its name and button role, disabled with the reason
    // after the name, in the label, not a hint, which desktop readers drop;
    // the tooltip is for the pointer only, or a disabled tile read just the
    // reason, twice (XC-45 line 28; REG-247 line 28). The two are joined as
    // Flutter joins merged labels.
    return Tooltip(
      message: tip,
      excludeFromSemantics: true,
      child: Semantics(
        container: true,
        button: true,
        enabled: enabled,
        label: [
          option.label,
          if (!enabled && option.disabledHint != null) option.disabledHint!,
        ].join('\n'),
        child: tile,
      ),
    );
  }
}
