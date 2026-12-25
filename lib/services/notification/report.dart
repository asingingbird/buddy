import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/log.dart';
import 'notification_service.dart';

export 'notification_service.dart'
    show NoticeText, ToastAction, ToastDismissReason;

/// One entrance for pop-up messages: transient feedback or reviewable problems.
/// All levels also enter the log; only errors and persistent warnings are saved.
class Report {
  const Report._();

  static NotificationService? _sink({
    BuildContext? context,
    Ref? ref,
    WidgetRef? widgetRef,
  }) {
    if (ref != null) return ref.read(notificationServiceProvider.notifier);
    if (widgetRef != null) {
      return widgetRef.read(notificationServiceProvider.notifier);
    }
    if (context == null || !context.mounted) return null;
    return ProviderScope.containerOf(
      context,
      listen: false,
    ).read(notificationServiceProvider.notifier);
  }

  /// An actionable failure is saved as well as shown immediately. A long
  /// [message] has a short [summary] for the toast; the centre keeps it whole,
  /// its phrase naming [action]'s place a link there. With [oncePerRun], only
  /// the first with [dedupeKey] in an app run is raised
  /// ([NotificationService.push]); every one is logged. Gives the pop-up
  /// raised, or null when none was ([NotificationService.raise]).
  static NotificationToast? error(
    Ref ref,
    String tag,
    String message, {
    String? summary,
    Object? error,
    StackTrace? stack,
    String? dedupeKey,
    NotificationAction? action,
    bool oncePerRun = false,
  }) {
    AppLog.error(tag, message, error, stack);
    return ref
        .read(notificationServiceProvider.notifier)
        .raise(
          message,
          summary: summary,
          level: NotificationLevel.error,
          dedupeKey: dedupeKey,
          action: action,
          oncePerRun: oncePerRun,
        );
  }

  static void warn(
    Ref ref,
    String tag,
    String message, {
    String? summary,
    String? dedupeKey,
  }) {
    AppLog.warn(tag, message);
    ref
        .read(notificationServiceProvider.notifier)
        .push(
          message,
          summary: summary,
          level: NotificationLevel.warning,
          dedupeKey: dedupeKey,
        );
  }

  /// Confirmations and rejected user actions expire without becoming unread.
  /// The pop-up has only ✕: a removal's Undo is
  /// [NotificationService.flashUndo] (owner, 2026-11-29, XC723-320 C).
  static NotificationToast? info(
    String tag,
    String message, {
    BuildContext? context,
    Ref? ref,
    WidgetRef? widgetRef,
    bool warning = false,
  }) {
    AppLog.log(tag, message);
    return _sink(context: context, ref: ref, widgetRef: widgetRef)?.flash(
      message,
      level: warning ? NotificationLevel.warning : NotificationLevel.info,
    );
  }

  static void hide({BuildContext? context, Ref? ref, WidgetRef? widgetRef}) =>
      _sink(context: context, ref: ref, widgetRef: widgetRef)?.hideToast();

  static void errorFrom(
    WidgetRef ref,
    String tag,
    String message, {
    String? summary,
    Object? error,
    StackTrace? stack,
    String? dedupeKey,
  }) {
    AppLog.error(tag, message, error, stack);
    ref
        .read(notificationServiceProvider.notifier)
        .push(
          message,
          summary: summary,
          level: NotificationLevel.error,
          dedupeKey: dedupeKey,
        );
  }

  /// For non-Consumer widgets; callers retain the context's mounted guard.
  static void errorContext(
    BuildContext context,
    String tag,
    String message, {
    String? summary,
    Object? error,
    StackTrace? stack,
    String? dedupeKey,
  }) {
    AppLog.error(tag, message, error, stack);
    _sink(context: context)?.push(
      message,
      summary: summary,
      level: NotificationLevel.error,
      dedupeKey: dedupeKey,
    );
  }
}
