import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/operation_owner.dart';
import '../../services/llm/llm_service.dart' show LlmCancelToken;

typedef DictionaryRequestOwner = KeyedOperationOwner<Object, LlmCancelToken>;

/// Lookup and its daily sentence keep independent keys on one screen owner.
/// Pushed lookup pages override this provider so their work stays isolated.
final dictionaryRequestOwnerProvider = Provider<DictionaryRequestOwner>(
  createDictionaryRequestOwner,
);

DictionaryRequestOwner createDictionaryRequestOwner(Ref ref) {
  final owner = DictionaryRequestOwner(cancel: (token) => token.cancel());
  ref.onDispose(owner.cancelAll);
  return owner;
}
