import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/log.dart';
import '../settings/app_localizations_provider.dart';

/// Where active replies and pictures come from. Each part of Buddy that keeps
/// one running in the background reports its own count; the OS keeps Buddy
/// running while any of them has one. Draw's generations and Translate's
/// picture runs count with Chat's and the Workshop's replies (owner,
/// 2026-11-30, DRAW-48 A).
enum StreamSource { chat, workshop, draw, translate }

/// The chat controller and the Workshop own their streams and partial-message
/// persistence. This coordinator only keeps mobile execution alive while
/// those streams exist.
abstract interface class StreamBackgroundCoordinator {
  /// [source] now has [activeStreams] replies running; the OS is told the
  /// total of every source.
  Future<void> updateActiveStreams(StreamSource source, int activeStreams);

  /// The OS has exhausted the execution allowance: save and interrupt streams.
  Stream<void> get expired;

  /// Checkpoint immediately on mobile backgrounding, before suspension is possible.
  Stream<void> get backgrounded;

  Future<void> dispose();
}

final streamBackgroundCoordinatorProvider =
    Provider<StreamBackgroundCoordinator>(createStreamBackgroundCoordinator);

/// Keeps the selected UI locale current without replacing the stream owner.
StreamBackgroundCoordinator createStreamBackgroundCoordinator(
  Ref ref, {
  TargetPlatform? targetPlatform,
}) {
  var languageCode = ref.read(appLocalizationsProvider).localeName;
  final coordinator = MethodChannelStreamBackgroundCoordinator(
    targetPlatform: targetPlatform,
    languageCode: () => languageCode,
  );
  // Background replies outlive visible widgets: do not pause this subscription
  // when Riverpod pauses the coordinator's consumers.
  final localeSubscription = ref.container.listen(appLocalizationsProvider, (
    _,
    next,
  ) {
    languageCode = next.localeName;
    unawaited(
      coordinator.refreshLocale().catchError((Object error, StackTrace stack) {
        AppLog.error(
          'stream_background',
          'Background locale update failed',
          error,
          stack,
        );
      }),
    );
  });
  ref.onDispose(() {
    localeSubscription.close();
    unawaited(
      coordinator.dispose().catchError((Object error, StackTrace stack) {
        AppLog.error(
          'stream_background',
          'Background cleanup failed',
          error,
          stack,
        );
      }),
    );
  });
  return coordinator;
}

/// Injectable channel/platform for tests; desktop never invokes a native channel
/// or interrupts a reply because its window lost focus.
final class MethodChannelStreamBackgroundCoordinator
    with WidgetsBindingObserver
    implements StreamBackgroundCoordinator {
  MethodChannelStreamBackgroundCoordinator({
    this._channel = const MethodChannel('buddy/stream_background'),
    TargetPlatform? targetPlatform,
    WidgetsBinding? binding,
    String Function()? languageCode,
  }) : _languageCode =
           languageCode ??
           (() =>
               WidgetsBinding.instance.platformDispatcher.locale.languageCode),
       _mobile =
           !kIsWeb &&
           (targetPlatform == null
               ? Platform.isAndroid || Platform.isIOS
               : targetPlatform == TargetPlatform.android ||
                     targetPlatform == TargetPlatform.iOS) {
    if (_mobile) {
      _binding = binding ?? WidgetsBinding.instance;
      _binding!.addObserver(this);
      _channel.setMethodCallHandler(_handleNativeCall);
    }
  }

  final MethodChannel _channel;
  final bool _mobile;
  final String Function() _languageCode;
  final _sourceStreams = <StreamSource, int>{};
  int _activeStreams = 0;
  WidgetsBinding? _binding;
  final _expired = StreamController<void>.broadcast(sync: true);
  final _backgrounded = StreamController<void>.broadcast(sync: true);
  Future<void> _pending = Future<void>.value();
  Future<void>? _disposing;
  bool _disposed = false;

  @override
  Stream<void> get expired => _expired.stream;

  @override
  Stream<void> get backgrounded => _backgrounded.stream;

  Future<void> _handleNativeCall(MethodCall call) async {
    if (call.method != 'expired') throw MissingPluginException();
    if (!_disposed) _expired.add(null);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_mobile && !_disposed && state == AppLifecycleState.paused) {
      _backgrounded.add(null);
    }
  }

  @override
  Future<void> updateActiveStreams(StreamSource source, int activeStreams) {
    if (activeStreams < 0) {
      return Future<void>.error(
        ArgumentError.value(
          activeStreams,
          'activeStreams',
          'Must be nonnegative',
        ),
      );
    }
    if (_disposed) {
      return Future<void>.error(
        StateError('Stream background coordinator disposed'),
      );
    }
    if (!_mobile) return Future<void>.value();
    _sourceStreams[source] = activeStreams;
    _activeStreams = _sourceStreams.values.fold(0, (sum, n) => sum + n);
    return _updateNative(_activeStreams);
  }

  Future<void> refreshLocale() {
    if (_disposed || !_mobile || _activeStreams == 0) {
      return Future<void>.value();
    }
    return _updateNative(_activeStreams);
  }

  Future<void> _updateNative(int activeStreams) {
    // Preserve ordering even if callers do not await count updates. A failed
    // start must not prevent the subsequent zero-count cleanup from reaching OS.
    final operation = _pending.then<void>((_) async {
      await _channel.invokeMethod<void>('updateActiveStreams', {
        'activeStreams': activeStreams,
        'languageCode': _languageCode(),
      });
    });
    _pending = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  @override
  Future<void> dispose() {
    if (_disposing != null) return _disposing!;
    _disposed = true;
    if (_mobile) {
      _binding!.removeObserver(this);
      _channel.setMethodCallHandler(null);
    }
    return _disposing = _finishDisposing();
  }

  Future<void> _finishDisposing() async {
    try {
      if (_mobile) await _updateNative(0);
    } finally {
      await Future.wait([_expired.close(), _backgrounded.close()]);
    }
  }
}
