import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/repos/repos_provider.dart';
import '../../data/repos/settings_repo.dart';
import '../../services/settings/setting_save.dart';

bool get mobileSendKey => switch (defaultTargetPlatform) {
  TargetPlatform.android || TargetPlatform.iOS => true,
  _ => false,
};

class SendKeySetting extends Notifier<bool> {
  static const key = 'chat.enterSends';
  @override
  bool build() {
    Future.microtask(() async {
      final saved = await ref.read(settingsRepoProvider).getBool(key);
      if (ref.mounted && saved != null) state = saved;
    });
    return !mobileSendKey;
  }

  int _revision = 0;

  Future<void> set(bool value) async {
    final revision = ++_revision;
    state = value;
    final settings = ref.read(settingsRepoProvider);
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => settings.setBool(key, value),
      // A newer choice decides for itself.
      restore: () async {
        final stored = await settings.getBool(key);
        if (ref.mounted && revision == _revision) {
          state = stored ?? !mobileSendKey;
        }
      },
    );
  }
}

final sendKeySettingProvider = NotifierProvider<SendKeySetting, bool>(
  SendKeySetting.new,
);

/// The one modifier key that, held with Enter, does the opposite of plain
/// Enter: a new line when Enter sends, a send when Enter adds a line.
///
/// Exactly one, chosen in Settings → General. Accepting any of the three
/// meant a shortcut the user relies on elsewhere (Ctrl+Enter in an editor,
/// Alt+Enter in a terminal) could do the opposite of what they expected.
enum SendModifier {
  ctrl,
  shift,
  alt;

  /// The key's name as printed on a keyboard, the same in every language.
  String get label => switch (this) {
    SendModifier.ctrl => 'Ctrl',
    SendModifier.shift => 'Shift',
    SendModifier.alt => 'Alt',
  };

  bool get isPressed {
    final keys = HardwareKeyboard.instance;
    return switch (this) {
      SendModifier.ctrl => keys.isControlPressed,
      SendModifier.shift => keys.isShiftPressed,
      SendModifier.alt => keys.isAltPressed,
    };
  }
}

class SendModifierSetting extends Notifier<SendModifier> {
  static const key = 'chat.sendModifier';

  /// Shift: the convention most chat apps share for a new line.
  static const defaultModifier = SendModifier.shift;

  @override
  SendModifier build() {
    Future.microtask(() async {
      final saved = await _stored(ref.read(settingsRepoProvider));
      if (ref.mounted && saved != null) state = saved;
    });
    return defaultModifier;
  }

  static Future<SendModifier?> _stored(SettingsRepo settings) async {
    final saved = await settings.getString(key);
    return SendModifier.values.where((m) => m.name == saved).firstOrNull;
  }

  int _revision = 0;

  Future<void> set(SendModifier value) async {
    final revision = ++_revision;
    state = value;
    final settings = ref.read(settingsRepoProvider);
    await saveShownSetting(
      ref.container,
      () => ref.mounted,
      () => settings.setString(key, value.name),
      // A newer choice decides for itself.
      restore: () async {
        final stored = await _stored(settings);
        if (ref.mounted && revision == _revision) {
          state = stored ?? defaultModifier;
        }
      },
    );
  }
}

final sendModifierSettingProvider =
    NotifierProvider<SendModifierSetting, SendModifier>(
      SendModifierSetting.new,
    );

class SendKeyHandler extends ConsumerWidget {
  const SendKeyHandler({
    super.key,
    required this.controller,
    required this.onSend,
    this.child,
    this.fieldBuilder,
  });
  final TextEditingController controller;
  final VoidCallback? onSend;
  final Widget? child;
  final Widget Function(bool enterSends)? fieldBuilder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enterSends = ref.watch(sendKeySettingProvider);
    final modifier = ref.watch(sendModifierSettingProvider);
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event.logicalKey != LogicalKeyboardKey.enter &&
            event.logicalKey != LogicalKeyboardKey.numpadEnter) {
          return KeyEventResult.ignored;
        }
        if (controller.value.composing.isValid &&
            !controller.value.composing.isCollapsed) {
          return KeyEventResult.ignored;
        }
        final modified = modifier.isPressed;
        final sends = mobileSendKey
            ? enterSends && !modified
            : enterSends != modified;
        if (event is KeyUpEvent) return KeyEventResult.ignored;
        // A held Enter sends once; a held new-line key adds a line for each
        // repeat, as in any text box (CHAT-65 line 10).
        if (event is KeyRepeatEvent && sends) return KeyEventResult.handled;
        if (sends) {
          onSend?.call();
        } else {
          final value = controller.value;
          final selection = value.selection;
          final start = selection.isValid ? selection.start : value.text.length;
          final end = selection.isValid ? selection.end : start;
          final next = TextEditingValue(
            text: value.text.replaceRange(start, end, '\n'),
            selection: TextSelection.collapsed(offset: start + 1),
          );
          // Written as the user's own edit, so the field brings the new
          // line into view as it does for typing, which a write to the
          // controller doesn't: in a box grown to its line limit the line
          // stayed hidden until the next key (CHAT-57 line 11).
          final editable = FocusManager.instance.primaryFocus?.context
              ?.findAncestorStateOfType<EditableTextState>();
          if (editable != null && editable.widget.controller == controller) {
            editable.userUpdateTextEditingValue(
              next,
              SelectionChangedCause.keyboard,
            );
          } else {
            controller.value = next;
          }
        }
        return KeyEventResult.handled;
      },
      child: fieldBuilder?.call(enterSends) ?? child!,
    );
  }
}
