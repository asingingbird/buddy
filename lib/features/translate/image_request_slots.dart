import 'dart:async';
import 'dart:collection';

import '../../services/llm/llm_service.dart' show LlmCancelToken;

/// The image requests one provider has in flight, across every picture
/// (review 2026-11-23): each picture ran its own three at once (one for a
/// local model), so five pictures sent fifteen, and a local model, which
/// answers one at a time, kept the rest waiting until they timed out. After
/// the provider says it is busy, one at a time until it has nothing left in
/// flight.
class ImageRequestSlots {
  ImageRequestSlots(this.base) : capacity = base;

  /// How many requests the provider takes at once.
  final int base;

  /// How many it takes now: [base], or one after it said it was busy, until
  /// it has nothing in flight.
  int capacity;
  int _busy = 0;
  final _waiting = Queue<Completer<void>>();

  /// Takes a slot, waiting in turn for one, and returns what gives it back
  /// (once, however often it is called); null, with none taken, when
  /// [cancel] fires first.
  Future<void Function()?> take(LlmCancelToken cancel) async {
    if (_busy < capacity && _waiting.isEmpty) {
      _busy++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await Future.any([turn.future, cancel.whenCancelled]);
      if (!turn.isCompleted) {
        _waiting.remove(turn);
        return null;
      }
      if (cancel.isCancelled) {
        _give();
        return null;
      }
    }
    var given = false;
    return () {
      if (given) return;
      given = true;
      _give();
    };
  }

  /// Gives a slot back: to the request waiting longest while the provider
  /// takes that many at once.
  void _give() {
    if (_busy <= capacity && _waiting.isNotEmpty) {
      _waiting.removeFirst().complete();
      return;
    }
    _busy--;
    if (_busy == 0) capacity = base;
  }
}
