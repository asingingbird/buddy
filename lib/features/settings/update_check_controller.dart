import 'package:flutter/foundation.dart' show immutable;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/dist_channel.dart';
import '../../l10n/app_localizations.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;
import '../../services/notification/report.dart';
import '../../services/update/update_checker.dart';
import '../../ui/widgets/error_presenter.dart';

/// The checker About's Check for updates asks; a test serves its answers.
final updateCheckerProvider = Provider<UpdateChecker>((ref) => UpdateChecker());

/// About's Check for updates: idle, [checking], or the last [result].
@immutable
class UpdateCheckState {
  const UpdateCheckState._({this.checking = false, this.result});

  static const idle = UpdateCheckState._();
  static const running = UpdateCheckState._(checking: true);

  final bool checking;
  final UpdateCheckResult? result;
}

/// Runs a check when the user taps the row, and only then: Buddy never asks
/// for updates in the background or at launch (PRIVACY.md).
///
/// The last result is kept for the app's run, so About shows it again when
/// opened again. A failed check raises the app's error notice and leaves the
/// row idle, ready to be tapped again. A running check can be stopped
/// ([stop]).
class UpdateCheckController extends Notifier<UpdateCheckState> {
  /// The running check's request, which [stop] cancels.
  LlmCancelToken? _cancel;

  @override
  UpdateCheckState build() => UpdateCheckState.idle;

  Future<void> check(DistChannel channel, AppLocalizations l10n) async {
    if (state.checking) return;
    final cancel = _cancel = LlmCancelToken();
    state = UpdateCheckState.running;
    try {
      final result = await ref
          .read(updateCheckerProvider)
          .check(channel, cancel: cancel.dioToken);
      // A stopped check's answer is dropped.
      if (cancel.isCancelled) return;
      state = UpdateCheckState._(result: result);
    } catch (e, s) {
      // The user stopped it: nothing failed.
      if (cancel.isCancelled) return;
      state = UpdateCheckState.idle;
      Report.error(
        ref,
        'update',
        l10n.aboutUpdateCheckFailed(
          describeError(l10n, e, context: ErrorContext.tool),
        ),
        error: e,
        stack: s,
      );
    } finally {
      if (identical(_cancel, cancel)) _cancel = null;
    }
  }

  /// Stops the running check (the row's Stop; owner, 2026-11-27, CH-26):
  /// its request is cancelled and the row returns to its first state,
  /// saying nothing more.
  void stop() {
    final cancel = _cancel;
    if (cancel == null || !state.checking) return;
    _cancel = null;
    cancel.cancel();
    state = UpdateCheckState.idle;
  }
}

final updateCheckProvider =
    NotifierProvider<UpdateCheckController, UpdateCheckState>(
      UpdateCheckController.new,
    );
