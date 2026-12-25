import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

class _NoKeys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => false;
}

/// A reply that is read aloud (Call's Free talk) names its sources instead of
/// citing them as `[n]`, in the search tool's description and in the rule
/// sent back with the results. A written reply keeps `[n]`.
void main() {
  final now = DateTime.utc(2026, 11, 24, 12);

  test('a written answer cites [n]; a read-aloud one names its sources', () {
    final written = LlmService.answerFromSourcesRule(now);
    expect(written, contains('Cite inline as [n]'));
    expect(written, isNot(contains('read aloud')));

    final spoken = LlmService.answerFromSourcesRule(now, readAloud: true);
    expect(spoken, isNot(contains('Cite inline as [n]')));
    expect(spoken, contains('Your answer is read aloud'));
    expect(spoken, contains('name a source briefly'));
    expect(spoken, contains('never write a source number like [n], a URL'));
    // The grounding rules stay the same.
    for (final rule in [
      'Today (UTC) is November 24, 2026.',
      'Use ONLY these results.',
      'Be brief.',
    ]) {
      expect(written, contains(rule));
      expect(spoken, contains(rule));
    }
  });

  test('the search tool says how to give sources', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final service = LlmService(
      adapters: const {},
      providers: ProviderRepo(db),
      keys: _NoKeys(),
      attachments: AttachmentStore(db),
    );
    final written = service.webSearchTool().description;
    expect(written, contains('cite a source as [n]'));
    expect(written, isNot(contains('read aloud')));

    final spoken = service.webSearchTool(readAloud: true).description;
    expect(spoken, isNot(contains('cite a source as [n]')));
    expect(spoken, contains('is read aloud'));
    expect(spoken, contains('never say a source number or a URL'));
    expect(spoken, contains('BATCHING'));
  });

  test('a request is written unless it says otherwise', () {
    const request = ChatTurnRequest(modelRef: 'p/m', messages: []);
    expect(request.readAloud, isFalse);
  });
}
