import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/operation_owner.dart';
import '../../domain/speech/speech.dart';
import '../../l10n/app_localizations.dart';
import '../../services/notification/report.dart';
import '../../ui/app_icons.dart';
import '../../ui/widgets/copy_button.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/screen_operation_scope.dart';
import '../../ui/widgets/stop_controls.dart';
import 'translate_speech.dart';

/// Explicit whole-result speech, with one cancellable utterance per control.
/// Used by Translate's result, OCR's extracted text, Scribe's result and
/// Lookup's AI answer. Reading stops whenever its tool is hidden (another tab,
/// a page over it, Back), as dictation does, so its Stop is never out of view
/// while it reads.
class TranslateReadAloud extends ConsumerStatefulWidget {
  const TranslateReadAloud({
    super.key,
    required this.text,
    this.localeId,
    this.compact = false,
    this.enabled = true,
  });

  final String text;

  /// False greys the compact Read and ends a reading under way: Translate's
  /// card while it translates, whose next words would end any reading
  /// (owner, 2026-11-30, XC-73.5 A). It keeps its place, so the bar doesn't
  /// move.
  final bool enabled;

  /// The text's language when known (a translation's target); null detects it
  /// from [text], as for OCR's extracted text.
  final String? localeId;
  final bool compact;

  @override
  ConsumerState<TranslateReadAloud> createState() => _TranslateReadAloudState();
}

class _TranslateReadAloudState extends ConsumerState<TranslateReadAloud> {
  final _owner = OperationOwner<StreamSubscription<TtsEvent>>(
    cancel: (subscription) => unawaited(subscription.cancel()),
  );
  bool _speaking = false;

  void _stop() {
    _owner.supersede();
    if (mounted) setState(() => _speaking = false);
  }

  @override
  void didUpdateWidget(covariant TranslateReadAloud oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.localeId != widget.localeId ||
        (oldWidget.enabled && !widget.enabled)) {
      _stop();
    }
  }

  @override
  void dispose() {
    _owner.supersede();
    super.dispose();
  }

  Future<void> _read() async {
    if (!widget.enabled || widget.text.trim().isEmpty) return;
    final ticket = _owner.supersede();
    setState(() => _speaking = true);
    final subscription = await speakTranslateText(
      ref,
      widget.text,
      localeId: widget.localeId,
      isCurrent: () => mounted && ticket.isCurrent,
      onUnavailable: _stop,
      onDone: _stop,
      onError: (error) {
        final notice = describeErrorNotice(
          AppLocalizations.of(context),
          error,
          context: ErrorContext.tool,
        );
        if (notice.message.isNotEmpty) {
          Report.errorFrom(
            ref,
            'translate',
            notice.message,
            summary: notice.summary,
            error: error,
          );
        }
        _stop();
      },
    );
    if (subscription == null) {
      if (ticket.isCurrent) _stop();
    } else if (ticket.isStale || !mounted) {
      await subscription.cancel();
    } else {
      _owner.attach(ticket, subscription);
    }
  }

  /// The compact Read icon, in an icon button's highlight.
  static const double _compactIconSize = 20;

  @override
  Widget build(BuildContext context) => ScreenOperationScope(
    onLeave: () {
      if (_speaking) _stop();
    },
    // A menu or dialog over the tool leaves its Stop in view.
    cancelOnCover: false,
    child: StopFocusHandoff(child: _button(context)),
  );

  Widget _button(BuildContext context) {
    final label = AppLocalizations.of(context).voiceReadAloudStart;
    if (_speaking) {
      // The Stop keeps the Read button's own highlight, at its icon size.
      return widget.compact
          ? CircleStopButton.forIcon(iconSize: _compactIconSize, onStop: _stop)
          : MessageActionStop(onStop: _stop);
    }
    if (widget.compact) {
      return IconButton(
        tooltip: label,
        icon: const Icon(AppIcons.readAloud),
        iconSize: _compactIconSize,
        onPressed: !widget.enabled || widget.text.trim().isEmpty ? null : _read,
      );
    }
    return MessageActionButton(
      icon: AppIcons.readAloud,
      label: label,
      onPressed: _read,
    );
  }
}
