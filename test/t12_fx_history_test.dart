import 'dart:async';
import 'dart:convert';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';
import 'package:buddy/services/convert/fx_client.dart';
import 'package:buddy/services/llm/llm_service.dart' show LlmCancelToken;
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _HeldSettings extends SettingsRepo {
  _HeldSettings(super.db);
  final gate = Completer<void>();
  int reads = 0;
  @override
  Future<String?> getString(String key) async {
    if (key == 'convert.fx.history.cache.v3') {
      reads++;
      await gate.future;
    }
    return super.getString(key);
  }
}

class _HeldClient extends FxClient {
  final requests = <Completer<List<FxPoint>?>>[];
  @override
  Future<List<FxPoint>?> history(
    String from,
    String to,
    DateTime start, {
    LlmCancelToken? cancel,
  }) {
    final request = Completer<List<FxPoint>?>();
    requests.add(request);
    return request.future;
  }
}

void main() {
  test(
    'old network response cannot replace a newer cached selection',
    () async {
      // Given a loaded EUR series and a pending VND fetch.
      final db = AppDatabase(NativeDatabase.memory());
      final client = _HeldClient();
      final c = ProviderContainer(
        overrides: [
          settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
          fxHistoryClientProvider.overrideWithValue(client),
        ],
      );
      addTearDown(() async {
        c.dispose();
        await db.close();
      });
      final ctl = c.read(fxHistoryControllerProvider.notifier);
      final now = DateTime.now();
      final initial = ctl.load('USD', 'EUR', FxRange.year);
      await pumpEventQueue();
      client.requests.single.complete([
        (date: now.subtract(const Duration(days: 6)), rate: 0.9),
        (date: now, rate: 0.9),
      ]);
      await initial;
      final old = ctl.load('USD', 'VND', FxRange.week);
      await pumpEventQueue();
      // When EUR is selected again from cache before VND finishes.
      await ctl.load('USD', 'EUR', FxRange.month);
      client.requests.last.complete([(date: now, rate: 25000)]);
      await old;
      // Then the chart still belongs to EUR.
      expect(c.read(fxHistoryControllerProvider).points.last.rate, 0.9);
    },
  );

  test('new selection owns state while initial cache load is pending', () async {
    // Given a persisted series whose initial read is blocked.
    final db = AppDatabase(NativeDatabase.memory());
    final settings = _HeldSettings(db);
    final now = DateTime.now();
    await settings.setString(
      'convert.fx.history.cache.v3',
      jsonEncode({
        'day':
            '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}',
        'series': {
          'USD_EUR': [
            {'d': now.toIso8601String(), 'r': 0.9},
          ],
        },
      }),
    );
    final c = ProviderContainer(
      overrides: [settingsRepoProvider.overrideWithValue(settings)],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final ctl = c.read(fxHistoryControllerProvider.notifier);
    expect(c.read(fxHistoryControllerProvider).phase, FxHistoryPhase.loading);
    final old = ctl.load('USD', 'EUR', FxRange.week);
    await pumpEventQueue();
    // When a newer unsupported selection replaces the pending selection.
    await ctl.load('USD', 'USD', FxRange.year);
    settings.gate.complete();
    await old;
    // Then the older cache response cannot overwrite it.
    expect(
      c.read(fxHistoryControllerProvider).phase,
      FxHistoryPhase.unsupported,
    );
  });

  test('concurrent selections await the same initial cache read', () async {
    // Given a gated initial cache read, and the real client over a Dio that
    // counts each request and refuses it, so nothing reaches Frankfurter.
    final db = AppDatabase(NativeDatabase.memory());
    final settings = _HeldSettings(db);
    final fetched = <Uri>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            fetched.add(options.uri);
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
    final c = ProviderContainer(
      overrides: [
        settingsRepoProvider.overrideWithValue(settings),
        fxHistoryClientProvider.overrideWithValue(FxClient(dio)),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    final ctl = c.read(fxHistoryControllerProvider.notifier);
    final first = ctl.load('USD', 'EUR', FxRange.week);
    final second = ctl.load('USD', 'EUR', FxRange.month);
    await pumpEventQueue();
    // When both selections are waiting for settings.
    expect(settings.reads, 1);
    expect(c.read(fxHistoryControllerProvider).phase, FxHistoryPhase.loading);
    await ctl.load('USD', 'USD', FxRange.year);
    settings.gate.complete();
    await Future.wait([first, second]);
    // Then neither stale request starts a network fetch or replaces the selection.
    expect(fetched, isEmpty);
    expect(
      c.read(fxHistoryControllerProvider).phase,
      FxHistoryPhase.unsupported,
    );
  });
}
