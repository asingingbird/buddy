import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import '../../ui/app_icons.dart';
import '../../ui/widgets/app_text_context_menu.dart';
import '../../ui/widgets/stop_controls.dart';

class ProbeTextField extends StatelessWidget {
  const ProbeTextField({
    super.key,
    required this.controller,
    required this.label,
    required this.hint,
    required this.probeLabel,
    required this.onProbe,
    this.onStop,
    this.probing = false,
    this.busy = false,
  });

  final TextEditingController controller;
  final String label;
  final String hint;
  final String probeLabel;
  final Future<void> Function() onProbe;
  final VoidCallback? onStop;
  final bool probing;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      // Digits only, as Context window: "16,384", the hint's own form, would
      // otherwise parse as nothing and save Buddy's default (SET-42 line 3).
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        suffixIcon: StopFocusHandoff(
          child: probing
              ? CircleStopButton.forIcon(onStop: onStop!, iconSize: 18)
              // The button's own tooltip, so a screen reader finds the button
              // itself named (SET-29 line 3; SET-42 line 2).
              : IconButton(
                  tooltip: l10n.modelAutoDetectOne(probeLabel),
                  onPressed: busy ? null : onProbe,
                  icon: const Icon(AppIcons.connectivityOk, size: 18),
                ),
        ),
      ),
      contextMenuBuilder: appTextContextMenu,
    );
  }
}
