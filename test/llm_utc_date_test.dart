import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// A device clock at UTC+14 (Kiritimati), whatever zone the suite runs in:
/// its own fields are the local wall time, Wednesday 1 January 2031, 02:30,
/// while the instant is Tuesday 31 December 2030, 12:30 UTC, so the local
/// weekday, day, month and year all differ from UTC's. Only what the service
/// reads is answered; anything else throws, so a new read shows up.
class _ClockAtPlus14 implements DateTime {
  static final _utc = DateTime.utc(2030, 12, 31, 12, 30);

  @override
  bool get isUtc => false;
  @override
  int get year => 2031;
  @override
  int get month => 1;
  @override
  int get day => 1;
  @override
  int get weekday => DateTime.wednesday;
  @override
  int get hour => 2;
  @override
  int get minute => 30;
  @override
  Duration get timeZoneOffset => const Duration(hours: 14);
  @override
  String get timeZoneName => '+14';
  @override
  DateTime toUtc() => _utc;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => 'sk-x';
  @override
  Future<void> delete(String keyRef) async {}
  @override
  Future<bool> has(String keyRef) async => true;
}

class _Search implements SearchService {
  @override
  Future<bool> get isConfigured async => true;
  @override
  Future<SearchOutcome> run(
    String query, {
    int maxResults = 5,
    CancelToken? cancelToken,
  }) async => SearchOutcome(
    query: query,
    ok: true,
    engineId: 'fake',
    text: '',
    results: const [
      SearchResult(title: 'T', url: 'https://example.com/a', snippet: 'S'),
    ],
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Calls web_search on its first turn and answers on the second, keeping
/// every request it was sent.
class _SearchingAdapter extends APIClient {
  final requests = <LlmRequest>[];

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    requests.add(request);
    if (requests.length == 1) {
      yield const ToolCallStart('call_1', 'web_search');
      yield const ToolCallArgsDelta('call_1', '{"query":"news"}');
      yield const ToolCallEnd('call_1');
      yield const StreamDone(FinishReason.toolCalls);
    } else {
      yield const TextDelta('ok [1]');
      yield const StreamDone(FinishReason.stop);
    }
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// PA-llm-1: the date Buddy adds to a web-search turn (the tool's
/// description and the rule sent back with the results) is the UTC date,
/// labelled as UTC, never the device's local date, which would narrow down
/// the user's time zone (owner, 2026-11-26).
void main() {
  late AppDatabase db;
  late ProviderRepo repo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    await repo.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'GW',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://x/v1',
        keyRef: 'p1.key',
      ),
    );
    await repo.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model-x',
        displayName: 'X',
        caps: ModelCapabilities(tools: true),
      ),
    );
  });
  tearDown(() => db.close());

  LlmService service({APIClient? adapter}) => LlmService(
    adapters: {ProviderKind.openAiCompatible: ?adapter},
    providers: repo,
    keys: _Keys(),
    attachments: AttachmentStore(db),
    search: _Search(),
    now: _ClockAtPlus14.new,
  );

  test('the web_search tool gives the UTC date, labelled as UTC', () {
    for (final readAloud in [false, true]) {
      final description = service()
          .webSearchTool(readAloud: readAloud)
          .description;
      expect(
        description,
        contains("Today's date (UTC) is Tuesday, December 31, 2030."),
      );
      expect(description, contains("prefer '2030'"));
      expect(description, isNot(contains('2031')));
      expect(description, isNot(contains('January')));
      expect(description, isNot(contains('Wednesday')));
    }
  });

  test('the rule sent back with search results gives the UTC date', () {
    for (final readAloud in [false, true]) {
      final rule = LlmService.answerFromSourcesRule(
        _ClockAtPlus14(),
        readAloud: readAloud,
      );
      expect(rule, startsWith('Today (UTC) is December 31, 2030. '));
      expect(rule, isNot(contains('January 1, 2031')));
    }
  });

  test(
    'a search turn sends only the UTC date, in its tool and its results',
    () async {
      final adapter = _SearchingAdapter();
      final events = await service(adapter: adapter)
          .chat(
            const ChatTurnRequest(
              modelRef: 'p1/m1',
              webSearch: true,
              messages: [
                Message(role: Role.user, parts: [TextPart('any news?')]),
              ],
            ),
          )
          .toList();
      expect(events.whereType<StreamError>(), isEmpty);
      expect(adapter.requests, hasLength(2));
      for (final request in adapter.requests) {
        final tool = request.tools.singleWhere((t) => t.name == 'web_search');
        expect(
          tool.description,
          contains("Today's date (UTC) is Tuesday, December 31, 2030."),
        );
      }
      final results = adapter.requests.last.messages
          .where((m) => m.role == Role.tool)
          .expand((m) => m.parts)
          .whereType<ToolResultPart>()
          .single
          .result;
      expect(results, contains('Today (UTC) is December 31, 2030.'));
      expect(results, isNot(contains('January 1, 2031')));
    },
  );
}
