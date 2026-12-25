import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/web/web_fetcher.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// DATA-64 line 3 (twenty-third review): after a Summarize run Scribe asks
/// the title model for the folded card's name, and sent the summary under
/// the app's headings (要点, 行动事项, 来源 in a Chinese app), which named
/// the app's language to the model (owner, 2026-11-26: nothing implicit
/// about the user goes to a model). The title model reads them in English,
/// as Lookup's headings (DATA-59 line 6) and Chat's summary seed (DATA-62
/// line 4); the card still shows the app's headings.
const _titleAsk = 'Generate a concise title';
const _reply =
    '{"title":"Shipping plan","tldr":"We ship on Friday.",'
    '"key_points":["Ship Friday"],"action_items":["Tell QA"],'
    '"sources":[{"title":"Plan","url":"https://example.test/plan"}]}';

/// What an English app sent for the title before the fix, and what every
/// app sends now.
const _englishSummary =
    '# Shipping plan\n\n'
    'We ship on Friday.\n\n'
    '## Key points\n'
    '- Ship Friday\n\n'
    '## Action items\n'
    '- [ ] Tell QA\n\n'
    '## Sources\n'
    '- [Plan](https://example.test/plan)';

String _sent(ChatTurnRequest request) => [
  for (final m in request.messages)
    for (final p in m.parts.whereType<TextPart>()) p.text,
].join('\n');

/// Answers the summary with [_reply] and the title request with a title,
/// keeping every request.
class _Llm extends Fake implements LlmService {
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    requests.add(request);
    yield TextDelta(
      _sent(request).contains(_titleAsk) ? 'Shipping plan' : _reply,
    );
    yield const StreamDone(FinishReason.stop);
  }
}

class _Pages extends WebFetcher {
  @override
  Future<WebPage> fetchPage(
    String rawUrl, {
    int maxChars = WebFetcher.maxChunkChars,
    WebFetchCancel? cancel,
  }) async => const WebPage(
    url: 'https://example.test/plan',
    title: 'Plan',
    markdown: 'We ship on Friday. Tell QA first.',
    totalChars: 33,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final zh in [true, false]) {
    for (final input in [
      'We ship on Friday. Tell QA first.',
      'https://example.test/plan',
    ]) {
      final language = zh ? 'zh' : 'en';
      final kind = input.startsWith('https') ? 'a URL' : 'text';
      test('a $language app summarizing $kind asks for the title with '
          'English headings', () async {
        final db = AppDatabase(NativeDatabase.memory());
        final llm = _Llm();
        final l10n = zh ? AppLocalizationsZh() : AppLocalizationsEn();
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            llmServiceProvider.overrideWithValue(llm),
            webFetcherProvider.overrideWithValue(_Pages()),
            appLocalizationsProvider.overrideWithValue(l10n),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        final ctl = c.read(scribeControllerProvider.notifier);
        await pumpEventQueue();
        await c.read(scribeModelProvider.notifier).set('p/m');
        final id = c.read(scribeControllerProvider).entries.single.id;
        ctl
          ..setMode(id, ScribeMode.summarize)
          ..setInput(id, input);
        await ctl.run(id);
        for (var i = 0; i < 100; i++) {
          if (llm.requests.any((r) => _sent(r).contains(_titleAsk))) break;
          await pumpEventQueue();
        }
        final title = llm.requests.singleWhere(
          (r) => _sent(r).contains(_titleAsk),
        );
        final asked = [
          for (final m in title.messages)
            if (m.role == Role.user) m.text,
        ].join('\n');

        expect(asked, _englishSummary);
        for (final heading in ['要点', '行动事项', '来源']) {
          expect(_sent(title), isNot(contains(heading)));
        }
        // The card itself keeps the app's headings.
        final entry = c.read(scribeControllerProvider).entries.single;
        expect(entry.title, 'Shipping plan');
        final shown = entry.renderedOutput(l10n);
        expect(shown, contains('## ${l10n.scribeKeyPoints}'));
        expect(shown, contains('## ${l10n.scribeActionItems}'));
        expect(shown, contains('## ${l10n.shareSources}'));
        if (zh) expect(shown, contains('## 要点'));
      });
    }
  }
}
