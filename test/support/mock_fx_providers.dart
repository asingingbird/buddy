import 'dart:async';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/fx_history_controller.dart';

class MockCurrencyController extends CurrencyController {
  @override
  FxState build() {
    return const FxState();
  }

  @override
  Future<void> convert({
    required double amount,
    required String from,
    required String to,
    bool force = false,
  }) async {
    state = const FxState(phase: FxPhase.done);
  }

  @override
  void recompute({
    required double amount,
    required String from,
    required String to,
  }) {}
}

class MockFxHistoryController extends FxHistoryController {
  @override
  FxHistoryState build() {
    return const FxHistoryState();
  }

  @override
  Future<void> load(String from, String to, FxRange range) async {}
}
