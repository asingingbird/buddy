import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'app_text_context_menu.dart';
import 'form_dialog.dart';

/// Asks for a new title, prefilled with [current].
///
/// One dialog for every title Buddy writes on the user's behalf --- a chat,
/// call, drawing session, Workshop session or Scribe note --- so renaming
/// works and reads the same wherever a generated name turned out wrong.
///
/// Returns the trimmed new title, or null when the dialog is cancelled, left
/// empty, or submitted unchanged: none of those is a rename, and an empty
/// title would leave the row with nothing to tell it apart.
Future<String?> showRenameDialog(
  BuildContext context, {
  required String current,
}) async {
  final result = await showDialog<Object?>(
    context: context,
    builder: (context) => _RenameDialog(current: current),
  );
  if (result is! String || result.isEmpty || result == current.trim()) {
    return null;
  }
  return result;
}

/// Owns its text controller, so the field is disposed with the dialog rather
/// than while its closing animation still shows it.
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.current});

  final String current;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.current)
    ..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.current.length,
    );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Whether the field holds a rename: more than spaces, and not the
  /// current title. Save is greyed out until it does, and Enter does nothing
  /// (owner, 2026-11-25, XC-70.5 A): before, both closed the dialog with
  /// nothing renamed and no word.
  bool get _renames {
    final title = _controller.text.trim();
    return title.isNotEmpty && title != widget.current.trim();
  }

  void _submit() {
    if (!_renames) return;
    Navigator.of(context).pop(_controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return FormDialog(
      title: l10n.actionRename,
      submitLabel: l10n.actionSave,
      cancelLabel: l10n.actionCancel,
      submitEnabled: _renames,
      onSubmit: _submit,
      children: [
        TextField(
          controller: _controller,
          autofocus: true,
          decoration: InputDecoration(labelText: l10n.renameTitleLabel),
          textInputAction: TextInputAction.done,
          onChanged: (_) => setState(() {}),
          onSubmitted: (_) => _submit(),
          contextMenuBuilder: appTextContextMenu,
        ),
      ],
    );
  }
}
