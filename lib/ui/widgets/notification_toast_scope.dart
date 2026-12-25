import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/app_exit_guard.dart';
import '../../services/notification/notification_service.dart';
import '../../services/settings/app_localizations_provider.dart';
import '../theme.dart';
import 'fade_toast.dart';
import 'notice_badge.dart';

/// App-level delivery also covers routes outside the navigation shell and keeps
/// feedback queued while the fresh app's overlay attaches after a data reload.
class NotificationToastScope extends ConsumerStatefulWidget {
  const NotificationToastScope({super.key, required this.child, this.router});

  final Widget child;
  final GoRouter? router;

  /// Insert a transient control above app content but below existing toasts.
  /// Later toasts are inserted on top as usual. The caller owns its lifetime.
  static void insertBelowToasts(BuildContext context, OverlayEntry entry) {
    final scope = context
        .findAncestorStateOfType<_NotificationToastScopeState>();
    if (scope == null) {
      Overlay.of(context, rootOverlay: true).insert(entry);
    } else {
      scope._overlayKey.currentState!.insert(entry, above: scope._content);
    }
  }

  @override
  ConsumerState<NotificationToastScope> createState() =>
      _NotificationToastScopeState();
}

class _NotificationToastScopeState
    extends ConsumerState<NotificationToastScope> {
  static final _darkScheme = AppTheme.dark().colorScheme;
  static final _lightScheme = AppTheme.light().colorScheme;
  final _overlayKey = GlobalKey<OverlayState>();
  late final _content = OverlayEntry(builder: (_) => widget.child);
  bool _scheduled = false;
  final _shown = <NotificationToast>{};
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    widget.router?.routerDelegate.addListener(_reposition);
    AppExitGuard.blockingDataOperation.addListener(_operationChanged);
    // A phone sent to the background (Home, another app, the lock screen)
    // may end Buddy before it is shown again: open removals go ahead now
    // rather than come back at the next start (owner, 2026-11-08, REG-213).
    _lifecycle = AppLifecycleListener(
      onHide: () {
        if (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) {
          ref.read(notificationServiceProvider.notifier).closeUndoWindows();
        }
      },
    );
    _scheduleDelivery();
  }

  @override
  void didUpdateWidget(NotificationToastScope oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.router != widget.router) {
      oldWidget.router?.routerDelegate.removeListener(_reposition);
      widget.router?.routerDelegate.addListener(_reposition);
    }
    _content.markNeedsBuild();
  }

  void _operationChanged() {
    if (AppExitGuard.blockingDataOperation.value) {
      hideFadeToast();
    } else {
      _scheduleDelivery();
    }
  }

  void _reposition() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) repositionFadeToast();
    });
  }

  void _scheduleDelivery() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) _deliver();
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// The theme of the page the toast shows over. Like top-bar positioning,
  /// it skips retained/covered branches. Call keeps a dark canvas without
  /// changing the whole app's inherited appearance: the toast takes that
  /// canvas's colours, with the page's type.
  ThemeData _visibleTheme(OverlayState overlay) {
    var theme = Theme.of(context);
    void visit(Element element) {
      if (element.widget case Offstage(offstage: true)) return;
      if (element.widget case TickerMode(enabled: false)) return;
      if (element is StatefulElement && element.state is ScaffoldState) {
        final scaffold = element.state as ScaffoldState;
        if (scaffold.widget.appBar != null) {
          theme = Theme.of(element);
          final background = scaffold.widget.backgroundColor;
          if (background != null) {
            final brightness = ThemeData.estimateBrightnessForColor(background);
            if (brightness != theme.brightness) {
              theme = theme.copyWith(
                colorScheme: brightness == Brightness.dark
                    ? _darkScheme
                    : _lightScheme,
              );
            }
          }
        }
      }
      element.visitChildElements(visit);
    }

    (overlay.context as Element).visitChildElements(visit);
    return theme;
  }

  void _deliver() {
    if (AppExitGuard.blockingDataOperation.value) return;
    if (ref.read(notificationToastSignalProvider) == 0) return;
    final overlay = _overlayKey.currentState;
    if (overlay == null) return;
    final service = ref.read(notificationServiceProvider.notifier);
    if (service.hideRequested) {
      service.clearHideRequest();
      hideFadeToast();
    }
    final toast = service.pendingToast;
    if (toast == null) return;
    service.clearPendingToast();
    final notice = toast.notice;
    final router = widget.router;
    final l10n = ref.read(appLocalizationsProvider);
    _shown.add(toast);
    unawaited(
      showFadeToast(
        overlay,
        message: notice.message,
        summary: notice.summary,
        // Said first to a screen reader: a saved notice's title in the
        // centre; a passing error or warning its level, a passing info
        // (Copied, an Undo) nothing (XC-55).
        title: toast.saved
            ? noticeTitle(l10n, notice)
            : notice.level == NotificationLevel.info
            ? null
            : noticeLevelWord(l10n, notice.level),
        level: notice.level,
        theme: _visibleTheme(overlay),
        duration: const Duration(seconds: 8),
        action: toast.action,
        // A saved notice's toast opens the notification centre, where its
        // whole text and its remedy are (owner, 2026-11-13); a passing
        // notice or an Undo has nowhere to go.
        onTap: toast.saved
            ? () {
                if (AppExitGuard.blockingDataOperation.value) return;
                const centre = '/settings/notifications';
                if (router == null || router.state.uri.path == centre) return;
                router.push(centre);
              }
            : null,
        tapHint: l10n.toastOpenNotificationsHint,
        // An Undo window closed from outside leaves the screen at once.
        removeWhen: toast.closed,
      ).then((reason) {
        _shown.remove(toast);
        toast.complete(reason);
      }),
    );
  }

  @override
  void dispose() {
    _lifecycle?.dispose();
    AppExitGuard.blockingDataOperation.removeListener(_operationChanged);
    widget.router?.routerDelegate.removeListener(_reposition);
    for (final toast in _shown) {
      toast.complete(ToastDismissReason.replaced);
    }
    _content.remove();
    _content.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(notificationToastSignalProvider, (_, _) => _scheduleDelivery());
    return Overlay(key: _overlayKey, initialEntries: [_content]);
  }
}
