import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import '../../core/operation_owner.dart';
import '../../domain/entities/provider.dart' as ent;
import '../../domain/llm/llm_error.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/api_client.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../ui/app_icons.dart';
import '../../ui/tokens.dart';
import '../../ui/widgets/error_presenter.dart';
import '../../ui/widgets/first_line_icon.dart';
import '../../ui/widgets/stop_controls.dart';
import 'providers_controller.dart';

class ProviderTestButton extends ConsumerStatefulWidget {
  const ProviderTestButton({
    super.key,
    required this.provider,
    required this.apiKey,
    required this.baseUrl,
    this.defaultBaseUrl,
  });

  final ent.Provider provider;
  final TextEditingController apiKey;
  final TextEditingController baseUrl;

  final String? defaultBaseUrl;
  @override
  ConsumerState<ProviderTestButton> createState() => _ProviderTestButtonState();
}

class _ProviderTestButtonState extends ConsumerState<ProviderTestButton> {
  final _operation = OperationOwner<LlmCancelToken>(
    cancel: (token) => token.cancel(),
  );
  bool _busy = false;
  bool? _ok;
  Object? _error;
  bool _limited = false;

  /// How many models the successful test listed; null when it listed none,
  /// as Add words it (SET-42 line 6).
  int? _models;
  late String _lastUrl;
  late String _lastKey;

  @override
  void initState() {
    super.initState();
    _lastUrl = widget.baseUrl.text;
    _lastKey = widget.apiKey.text;
    widget.baseUrl.addListener(_urlChanged);
    widget.apiKey.addListener(_urlChanged);
  }

  @override
  void didUpdateWidget(covariant ProviderTestButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.baseUrl != widget.baseUrl) {
      oldWidget.baseUrl.removeListener(_urlChanged);
      widget.baseUrl.addListener(_urlChanged);
    }
    if (oldWidget.apiKey != widget.apiKey) {
      oldWidget.apiKey.removeListener(_urlChanged);
      widget.apiKey.addListener(_urlChanged);
    }
    if (oldWidget.provider.kind != widget.provider.kind ||
        oldWidget.provider.keyRef != widget.provider.keyRef ||
        !mapEquals(
          oldWidget.provider.extraHeaders,
          widget.provider.extraHeaders,
        ) ||
        oldWidget.baseUrl != widget.baseUrl ||
        oldWidget.apiKey != widget.apiKey ||
        oldWidget.defaultBaseUrl != widget.defaultBaseUrl) {
      _lastUrl = widget.baseUrl.text;
      _lastKey = widget.apiKey.text;
      _operation.supersede();
      _busy = false;
      _ok = null;
      _error = null;
    }
  }

  void _urlChanged() {
    final url = widget.baseUrl.text;
    final key = widget.apiKey.text;
    if (url == _lastUrl && key == _lastKey) return;
    _lastUrl = url;
    _lastKey = key;
    _operation.supersede();
    setState(() {
      _busy = false;
      _ok = null;
      _error = null;
    });
  }

  @override
  void dispose() {
    widget.baseUrl.removeListener(_urlChanged);
    widget.apiKey.removeListener(_urlChanged);
    _operation.supersede();
    super.dispose();
  }

  String get _resolvedUrl => widget.baseUrl.text.trim().isNotEmpty
      ? widget.baseUrl.text.trim()
      : widget.defaultBaseUrl ?? defaultBaseUrlFor(widget.provider.kind);

  Future<void> _test() async {
    final ticket = _operation.supersede();
    final token = LlmCancelToken();
    _operation.attach(ticket, token);
    setState(() {
      _busy = true;
      _error = null;
      _ok = null;
    });
    try {
      final result = await ref
          .read(providersControllerProvider.notifier)
          .probeEdit(
            widget.provider,
            apiKey: widget.apiKey.text.trim(),
            baseUrl: _resolvedUrl,
            cancelToken: token,
          );
      if (mounted && ticket.isCurrent && !token.isCancelled) {
        setState(() {
          _ok = result.ok;
          _limited = result is LimitedProviderProbe;
          _models = result.models?.length;
          if (!result.ok) {
            _error = result is FailedProviderProbe
                ? result.error
                : LlmError(LlmErrorKind.unknown, result.message ?? '');
          }
        });
      }
    } catch (error) {
      AppLog.logLazy('provider', () => 'connection test failed: $error');
      if (mounted && ticket.isCurrent && !token.isCancelled) {
        setState(() {
          _ok = false;
          _error = error;
        });
      }
    } finally {
      _operation.release(ticket);
      if (mounted && ticket.isCurrent) setState(() => _busy = false);
    }
  }

  void _stop() {
    _operation.supersede();
    setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ConnectionTestAction(busy: _busy, onTest: _test, onStop: _stop),
        ConnectionTestResult(
          ok: _ok,
          message: _ok == true
              ? _limited
                    ? l10n.providerTestLimited
                    : _models != null
                    ? l10n.providerTestConnectedModels(_models!)
                    : l10n.providerTestConnected
              : _error == null
              ? null
              : describeError(l10n, _error!, context: ErrorContext.tool),
        ),
      ],
    );
  }
}

/// The latest connection test's result under Test connection: a success or
/// error icon and the message, in a slot two lines tall from the start, so a
/// result never resizes or moves the dialog. A longer message is cut to two
/// lines; its tooltip has the whole text.
class ConnectionTestResult extends StatelessWidget {
  const ConnectionTestResult({
    super.key,
    this.ok,
    this.message,
    this.reserve = true,
  });

  /// True after a successful test; anything else with a [message] is an error.
  final bool? ok;
  final String? message;

  /// Whether the two-line slot is kept with no result, a longer result cut
  /// to it: a dialog's, which must not change size. A scrolling page passes
  /// false: nothing is reserved, and a result shows with all its lines
  /// (owner, 2026-11-27, SET-51.18 A).
  final bool reserve;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final style = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurface,
    );
    final text = message;
    Widget line(String text, {required bool whole}) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        FirstLineIcon(
          ok == true ? AppIcons.statusSuccess : AppIcons.statusError,
          style: style,
          size: 16,
          color: ok == true ? AppColors.systemGreen : theme.colorScheme.error,
        ),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            text,
            style: style,
            maxLines: whole ? null : 2,
            overflow: whole ? null : TextOverflow.ellipsis,
          ),
        ),
      ],
    );
    if (!reserve) {
      if (text == null) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.sm),
        child: line(text, whole: true),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Stack(
        children: [
          // Reserves the full width and two lines whether or not a result is
          // showing.
          const SizedBox(width: double.infinity),
          Visibility(
            visible: false,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: Text(' \n ', style: style, maxLines: 2),
          ),
          if (text != null)
            Positioned.fill(
              // The Text's label holds the whole result, cut or not; the
              // tooltip read too, VoiceOver would say it twice (XC-71
              // line 3, as XC-70 line 15).
              child: Tooltip(
                message: text,
                excludeFromSemantics: true,
                child: line(text, whole: false),
              ),
            ),
        ],
      ),
    );
  }
}

/// Shared draft/edit Test connection action. While a test runs, its Stop takes
/// the button's exact place and size; the hidden button keeps the box.
class ConnectionTestAction extends StatelessWidget {
  const ConnectionTestAction({
    super.key,
    required this.busy,
    required this.onTest,
    required this.onStop,
    this.label,
  });

  final bool busy;
  final VoidCallback onTest;
  final VoidCallback onStop;

  /// The button's text: Test connection unless given (Settings › Network's
  /// Test proxy).
  final String? label;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    // The hidden button can't keep the focus, so its Stop takes it.
    return StopFocusHandoff(
      child: Stack(
        children: [
          Visibility(
            visible: !busy,
            maintainSize: true,
            maintainAnimation: true,
            maintainState: true,
            child: OutlinedButton.icon(
              onPressed: onTest,
              icon: const Icon(AppIcons.connectivityOk, size: 18),
              // Wrapped onto two lines at large text on a narrow phone, each
              // line is centred in the label, so the text sits in the middle
              // of the button (owner, 2026-11-11, SET-33.2).
              label: Text(
                label ?? l10n.providerTestConnection,
                textAlign: TextAlign.center,
              ),
            ),
          ),
          if (busy)
            Positioned.fill(
              child: LayoutBuilder(
                // Centred so the Stop keeps the button's painted height
                // inside the tap-target slot, at the button's full width.
                builder: (context, constraints) => Center(
                  child: OutlinedButton.icon(
                    onPressed: onStop,
                    style: LabeledStop.style(context).copyWith(
                      fixedSize: WidgetStatePropertyAll(
                        Size.fromWidth(constraints.maxWidth),
                      ),
                    ),
                    icon: LabeledStop.icon(context),
                    label: Text(LabeledStop.label(context)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
