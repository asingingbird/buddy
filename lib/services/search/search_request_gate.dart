import 'dart:async';

class SearchRequestGate {
  var _active = 0;
  final _waiting = <Completer<void>>[];

  Future<T> run<T>(Future<T> Function() request) async {
    if (_active < 2) {
      _active++;
    } else {
      final ready = Completer<void>();
      _waiting.add(ready);
      await ready.future;
    }
    try {
      return await request();
    } finally {
      if (_waiting.isEmpty) {
        _active--;
      } else {
        _waiting.removeAt(0).complete();
      }
    }
  }
}
