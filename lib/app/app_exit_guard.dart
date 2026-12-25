import 'dart:async';
import 'dart:ui' show AppExitType;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/activity_registry.dart';
import '../l10n/app_localizations.dart';
import '../services/notification/notification_service.dart';
import '../ui/activity_names.dart';
import '../ui/tokens.dart';
import 'quit_cleanup.dart';

/// Decides whether an orderly quit (closing the desktop window, ⌘Q or the
/// Dock's Quit on macOS, Alt+F4) goes ahead now or asks first.
///
/// A running backup or restore adds a [handlers] entry that asks to cancel
/// and clean up first, and a data wipe one that refuses; they are asked
/// first, and while one holds quitting nothing else asks. Otherwise, while
/// other work that saves something is registered in the activity registry
/// (`core/activity_registry.dart`): a reply, a call, a lookup, a download, a
/// settings write…, quitting asks once, naming it, and Quit lets that work
/// stop with the app (owner, 2026-11-07, DATA-41). An open Undo window is
/// not asked about: quitting closes it and completes its removal first
/// (owner, 2026-11-08, REG-213). Nor is a save a debounce holds back
/// (Scribe's typing): quitting writes it first (REG-303 line 24). Phones
/// have no quit path.
abstract final class AppExitGuard {
  static final handlers = <bool Function()>[];

  /// Non-cancellable erasure owns input until the retiring scope is replaced.
  static final blockingDataOperation = ValueNotifier<bool>(false);

  /// The root navigator's context, where the quit question opens; the app
  /// sets it. Without one (startup, recovery) registered work does not hold
  /// quitting: an unfinished startup must never trap the user.
  static BuildContext? Function()? promptContext;

  /// Each of these has its own [handlers] entry.
  static const _ownGuards = {Activity.backup, Activity.restore, Activity.erase};

  /// The navigator context the open activity question was asked in, and
  /// which question that is: a forgotten one's end clears no newer one.
  static BuildContext? _askingIn;
  static int _asked = 0;
  static bool _completing = false;
  static bool _quitting = false;

  /// The open quit question's route (see [showQuitQuestion]), and what it
  /// returns when [mayExit] takes it down to show it again on top.
  static Route<Object?>? _question;
  static final _shownAgain = Object();

  /// The runner's side of quitting: macOS's `exitAfterBackup`, and on Linux
  /// and Windows `raise`, which brings Buddy's window forward (see
  /// [_raiseWindow]).
  static const _lifecycle = MethodChannel('app/lifecycle');

  // Native callers need an immediate answer, never a future held by a dialog.
  static bool mayExit() {
    // A restart (a restore's Done) disposes the navigator holding an open
    // question without answering it: it no longer holds quitting (REG-245).
    if (_askingIn case final askingIn? when !askingIn.mounted) {
      _askingIn = null;
    }
    // The handlers have their say first: one that asks its own question now
    // takes the open one down (see [showQuitQuestion]); one whose question
    // is open already has it brought back (REG-247).
    final allowed = _handlersAllow();
    _bringQuestionBack();
    if (!allowed) {
      _raiseWindow();
      return false;
    }
    if (_quitting) return true;
    // A quit request while removals complete before the quit neither asks
    // nor goes ahead: the quit follows them.
    if (_completing) return false;
    // One question, which the user answers: a quit request while it is open
    // neither stacks another nor goes ahead, even once the work has ended.
    if (_askingIn != null) {
      _raiseWindow();
      return false;
    }
    final registered = ActivityRegistry.instance.running;
    final running = [
      for (final activity in registered)
        if (!_ownGuards.contains(activity) && activity != Activity.undo)
          activity,
    ];
    final context = promptContext?.call();
    if (context == null || !context.mounted) return true;
    if (running.isEmpty) {
      if (!registered.contains(Activity.undo)) return true;
      // Only removals are open: they complete, then Buddy quits unasked.
      unawaited(exitConfirmed());
      return false;
    }
    _askingIn = context;
    _raiseWindow();
    unawaited(_ask(context, running));
    return false;
  }

  /// An open quit question still answers for every quit request, so one
  /// that a page opened over (a backup file opened in Buddy, a pop-up's View,
  /// Download or Voice & speech) comes back on top: the covered one is taken
  /// down and the same question shown again, never two (REG-236).
  static void _bringQuestionBack() {
    final question = _question;
    if (question == null || !question.isActive || question.isCurrent) return;
    question.navigator?.removeRoute(question, _shownAgain);
  }

  /// Brings Buddy's window forward when a quit is refused for a question
  /// being shown or already open: closing a minimized Buddy from the Windows
  /// taskbar or GNOME's overview leaves it minimized, so the question would
  /// wait out of sight (REG-217). macOS brings it forward itself (owner,
  /// 2026-11-10). A runner without the handler (tests) changes nothing.
  static void _raiseWindow() {
    if (defaultTargetPlatform != TargetPlatform.linux &&
        defaultTargetPlatform != TargetPlatform.windows) {
      return;
    }
    _lifecycle.invokeMethod<void>('raise').ignore();
  }

  /// Quits once the user has agreed in a quit question (the activity one or
  /// a backup flow's), or once only open removals were left: the handlers
  /// still have their say, open Undo windows close and their removals are
  /// stored, held-back saves are written, then registered work no longer
  /// holds quitting and stops with the app.
  static Future<void> exitConfirmed() async {
    if (!_handlersAllow() || _completing) return;
    if (ActivityRegistry.instance.running.contains(Activity.undo)) {
      _completing = true;
      try {
        await _completeRemovals();
      } finally {
        _completing = false;
      }
    }
    // A quit that goes ahead here skips the app's orderly shutdown on Linux
    // and Windows, which writes them too.
    if (ActivityRegistry.instance.pendingSaves) {
      _completing = true;
      try {
        await ActivityRegistry.instance.flushPending();
      } finally {
        _completing = false;
      }
    }
    _quitting = true;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      // Preserve the native _exit(0) teardown instead of invoking libc exit().
      await _lifecycle.invokeMethod<void>('exitAfterBackup');
    } else {
      // This quit skips the app's orderly shutdown, which starts it there.
      QuitCleanup.start();
      await ServicesBinding.instance.exitApplication(AppExitType.required);
    }
  }

  /// Closes the open Undo windows, as their eight seconds would, and waits
  /// until their removals are stored.
  static Future<void> _completeRemovals() async {
    final context = promptContext?.call();
    if (context != null && context.mounted) {
      // Every Undo window is one of its toasts; none exists without it.
      final container = ProviderScope.containerOf(context, listen: false);
      if (container.read(notificationServiceProvider.exists)) {
        container.read(notificationServiceProvider.notifier).closeUndoWindows();
      }
    }
    await ActivityRegistry.instance.untilNone(const {Activity.undo});
  }

  static bool _handlersAllow() {
    for (final handler in handlers.reversed) {
      if (!handler()) return false;
    }
    return true;
  }

  static Future<void> _ask(BuildContext context, List<Activity> running) async {
    final asked = ++_asked;
    final bool quit;
    try {
      quit = await _confirmQuit(context, running);
    } finally {
      if (asked == _asked) _askingIn = null;
    }
    if (quit) await exitConfirmed();
  }

  /// Forgets a confirmed quit or an open question, for tests that go on.
  @visibleForTesting
  static void reset() {
    _askingIn = null;
    _completing = false;
    _quitting = false;
    _question = null;
  }
}

/// Shows a quit question that [builder] builds (the activity one, or a backup
/// flow's "Cancel this operation?" when a quit asks it) and returns the
/// answer, null when it is dismissed. While it is open it answers for every
/// quit request, so [AppExitGuard.mayExit] brings it back on top when a page
/// opens over it (REG-236): this then shows it again. A new one takes the
/// open one down, which answers null: one question per quit (REG-247).
Future<bool?> showQuitQuestion(
  BuildContext context,
  WidgetBuilder builder,
) async {
  final open = AppExitGuard._question;
  if (open != null && open.isActive) {
    AppExitGuard._question = null;
    open.navigator?.removeRoute(open);
  }
  while (context.mounted) {
    Route<Object?>? shown;
    final answer = await showDialog<Object>(
      context: context,
      builder: (dialogContext) {
        shown = AppExitGuard._question = ModalRoute.of(dialogContext);
        return builder(dialogContext);
      },
    );
    if (identical(AppExitGuard._question, shown)) AppExitGuard._question = null;
    if (!identical(answer, AppExitGuard._shownAgain)) return answer as bool?;
  }
  return null;
}

Future<bool> _confirmQuit(BuildContext context, List<Activity> running) async {
  final l10n = AppLocalizations.of(context);
  return await showQuitQuestion(
        context,
        (context) => AlertDialog(
          // A short window at large text scrolls the question; the answers
          // stay in place (owner, 2026-11-08, REG-230).
          scrollable: true,
          title: Text(l10n.quitBusyTitle),
          content: Text(l10n.quitBusyBody(activityNames(l10n, running))),
          actions: [
            TextButton(
              // The focus tint stays; the accent label reads only 4.1:1 on
              // it, so while focused the label takes the accent text colour.
              style: ButtonStyle(
                foregroundColor: WidgetStateProperty.resolveWith(
                  (states) => states.contains(WidgetState.focused)
                      ? context.appAccentText
                      : null,
                ),
              ),
              // The safe answer is the default: Enter keeps the work running.
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.quitBusyKeepRunning),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(l10n.quitBusyQuit),
            ),
          ],
        ),
      ) ==
      true;
}
