import 'dart:convert';

import 'call_turn.dart';

String? encodeGrammarState(CallTurn turn) {
  return jsonEncode({
    'attempts': turn.grammarAttempts,
    'failed': turn.grammarFailed,
    'reviewed': turn.reviewed,
    'error': turn.grammarError,
    'alternatives': [for (final a in turn.grammarAlternatives) a.toJson()],
    if (turn.grammarModelRef != null) 'modelRef': turn.grammarModelRef,
    if (turn.grammarHidden) 'hidden': true,
    // Spoken at Free talk: never to be checked (CallTurn.freeTalk).
    if (turn.freeTalk) 'freeTalk': true,
    // What a Free talk reply took in (CallTurn.evidence).
    if (turn.evidence case final e?)
      'evidence': {'outside': e.outside, 'thirdParty': e.thirdParty},
  });
}

({
  int attempts,
  bool failed,
  bool reviewed,
  String? error,
  String? modelRef,
  bool hidden,
  bool freeTalk,
  ({bool outside, bool thirdParty})? evidence,
})
decodeGrammarState(String? raw) {
  if (raw != null) {
    try {
      final value = jsonDecode(raw);
      if (value is Map<String, dynamic>) {
        final attempts = value['attempts'];
        final error = value['error'];
        final modelRef = value['modelRef'];
        return (
          attempts: attempts is int ? attempts : 0,
          failed: value['failed'] == true,
          reviewed: value['reviewed'] == true,
          error: error is String ? error : null,
          modelRef: modelRef is String ? modelRef : null,
          hidden: value['hidden'] == true,
          freeTalk: value['freeTalk'] == true,
          evidence: _evidence(value['evidence']),
        );
      }
    } on FormatException {
      return _none;
    }
  }
  return _none;
}

/// A saved [CallTurn.evidence], or null where none was saved or it is not
/// one.
({bool outside, bool thirdParty})? _evidence(Object? raw) {
  if (raw is! Map) return null;
  final outside = raw['outside'], thirdParty = raw['thirdParty'];
  if (outside is! bool || thirdParty is! bool) return null;
  return (outside: outside, thirdParty: thirdParty);
}

const _none = (
  attempts: 0,
  failed: false,
  reviewed: false,
  error: null,
  modelRef: null,
  hidden: false,
  freeTalk: false,
  evidence: null,
);
