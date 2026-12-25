import 'package:material_ui/material_ui.dart';

import '../../core/text_cut.dart';
import '../../l10n/app_localizations.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/app_picker_sheet.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/owned_controllers.dart';

/// First visible character; image avatars use the existing fallback.
String avatarGlyph(String avatar) =>
    avatar.trim().startsWith('file:') ? '' : _firstGrapheme(avatar);

/// An agent's or skill's avatar: its emoji, else the name's first letter in a
/// tinted circle, else [fallback].
class AgentAvatar extends StatelessWidget {
  const AgentAvatar({
    super.key,
    required this.avatar,
    required this.name,
    required this.fallback,
    this.size = defaultSize,
    this.excludeFromSemantics = true,
  });

  /// A row's avatar width, which a row without an avatar gives its glyph so
  /// every name in a list starts at one place (REG-263.8).
  static const double defaultSize = 36;

  final String avatar;
  final String name;
  final IconData fallback;
  final double size;

  /// Whether a screen reader skips the emoji or letter: it is decorative
  /// where the name is beside it (a row reads "Agent 1, Any model", not "A,
  /// Agent 1, Any model"; AGT-39.2). The editors' Avatar button, whose
  /// emoji is the setting's value, reads it.
  final bool excludeFromSemantics;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final emoji = avatarGlyph(avatar);
    final initial = _firstGrapheme(name).toUpperCase();
    // The emoji or letter follows the OS text size, drawn smaller where it
    // would outgrow the circle, so it stays centred and whole inside a 15 %
    // margin at any size (owner, 2026-11-11, AGT-37).
    Widget fitted(Widget text) => Padding(
      padding: EdgeInsets.all(size * 0.15),
      child: FittedBox(fit: BoxFit.scaleDown, child: text),
    );
    return ExcludeSemantics(
      excluding: excludeFromSemantics,
      child: Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: cs.primaryContainer.withValues(alpha: 0.6),
          shape: BoxShape.circle,
        ),
        child: emoji.isNotEmpty
            ? fitted(
                Text(emoji, style: TextStyle(fontSize: size * 0.55, height: 1)),
              )
            : initial.isNotEmpty
            ? fitted(
                Text(
                  initial,
                  style: TextStyle(
                    fontSize: size * 0.45,
                    fontWeight: FontWeight.w600,
                    color: cs.onPrimaryContainer,
                    height: 1,
                  ),
                ),
              )
            : Icon(fallback, size: size * 0.55, color: cs.onPrimaryContainer),
      ),
    );
  }
}

/// A compact emoji picker. Returns the chosen emoji, '' for none, or null when
/// dismissed. A small curated set keeps it dependency-free; any emoji can also
/// be typed into the field. A saved avatar too complex to display safely
/// opens it empty (owner, 2026-11-18, AGT-48 A).
Future<String?> pickAvatar(BuildContext context, {String current = ''}) {
  final l10n = AppLocalizations.of(context);
  final custom = TextEditingController(
    text: current.startsWith('file:') || hasOversizedCharacter(current)
        ? ''
        : current,
  );
  return showAppPickerSheet<String>(
    context: context,
    fitContent: true,
    builder: (context) => OwnedControllers(
      controllers: [custom],
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppPickerHeader(title: l10n.agentAvatar),
          // Scrolls rather than overflows when the keyboard leaves the sheet
          // less room than the emoji grid needs.
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.sm,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: AppSpacing.xs,
                    runSpacing: AppSpacing.xs,
                    children: [
                      for (final e in _emojis)
                        InkWell(
                          borderRadius: BorderRadius.circular(AppRadius.sm),
                          onTap: () => Navigator.of(context).pop(e),
                          child: Padding(
                            padding: const EdgeInsets.all(AppSpacing.xs),
                            child: Text(
                              e,
                              style: Theme.of(context).textTheme.headlineSmall,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: custom,
                          decoration: InputDecoration(
                            labelText: l10n.agentAvatar,
                          ),
                          onSubmitted: (v) =>
                              Navigator.of(context).pop(_firstGrapheme(v)),
                          contextMenuBuilder: appTextContextMenu,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(''),
                        child: Text(l10n.agentAvatarNone),
                      ),
                      FilledButton(
                        onPressed: () => Navigator.of(
                          context,
                        ).pop(_firstGrapheme(custom.text)),
                        child: Text(l10n.actionSave),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

String _firstGrapheme(String v) {
  final t = v.trim();
  if (t.isEmpty) return '';
  final first = t.characters.first;
  return first.length > maxDrawableCharacterUnits ? '' : first;
}

const _emojis = [
  '🧑‍🏫',
  '🧑‍💻',
  '🧑‍🔬',
  '🧑‍⚕️',
  '🧑‍🍳',
  '🧑‍🎨',
  '🎤',
  '📚',
  '✍️',
  '🔎',
  '🧠',
  '💡',
  '🗣️',
  '🌍',
  '📈',
  '⚖️',
  '🧾',
  '🎯',
  '🛠️',
  '🧩',
  '🤖',
  '🦉',
  '🐙',
  '🌱',
  '⭐',
  '🎓',
  '📝',
  '💬',
  '🧭',
  '🎵',
];
