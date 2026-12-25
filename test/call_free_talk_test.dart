import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Tristate;

import 'package:buddy/app/database_gate.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/domain/search/search.dart';
import 'package:buddy/domain/speech/speech.dart';
import 'package:buddy/features/agents/agents_controller.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_free_talk.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/call/turn_audio_seam.dart';
import 'package:buddy/features/chat/chat_controller.dart'
    show chatControllerProvider;
import 'package:buddy/features/chat/chat_options.dart';
import 'package:buddy/features/chat/chat_options_bar.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart'
    show PendingToolApproval;
import 'package:buddy/features/chat/mcp_tool_widgets.dart' show McpApprovalCard;
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/models/model_setup_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/notifications_screen.dart'
    show remedyLinkIn;
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/services/llm/api_client.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/llm/tools/buddy_tool.dart';
import 'package:buddy/services/mcp/mcp_providers.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/search/search_backend.dart';
import 'package:buddy/services/search/search_config.dart';
import 'package:buddy/services/search/search_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/capability_bar.dart';
import 'package:buddy/ui/widgets/config_panel_widgets.dart';
import 'package:buddy/ui/widgets/linked_text.dart';
import 'package:buddy/ui/widgets/settings_paths.dart' show SettingsPathText;
import 'package:buddy/ui/widgets/tool_app_bar_title.dart'
    show ScrollableModelBar;
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' hide Provider;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/idle_call_speech.dart';
import 'support/kiritimati_clock.dart';
import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Call's Free talk level (owner, 2026-11-24): a spoken conversation set up
/// like a chat. Chat's two-line top bar edits its options (model, agent,
/// skills, MCP servers, web access, reasoning, temperature, keep context),
/// and the reply is asked for as Chat asks, with Call's spoken-reply rules
/// after the agent's. No tutor: no level directive, tips, topics, grammar or
/// pronunciation checks, and no Redo; Read, Replay and Hear again stay, and
/// so does the greeting. History marks a Free talk call with its own icon.

String _promptOf(ChatTurnRequest request) => request.messages
    .expand((message) => message.parts)
    .whereType<TextPart>()
    .map((part) => part.text)
    .join('\n');

String _systemOf(ChatTurnRequest request) =>
    request.messages.firstWhere((m) => m.role == Role.system).text;

bool _isReply(ChatTurnRequest request) =>
    request.modelRef == 'test/reply' &&
    request.messages.any((message) => message.role == Role.system);

/// The reply model's provider and model, with [caps].
Future<void> _replyModel(
  AppDatabase db, {
  bool tools = false,
  bool reasoning = false,
}) async {
  final repo = ProviderRepo(db);
  await repo.upsertProvider(
    const Provider(
      id: 'test',
      name: 'Test',
      kind: ProviderKind.openAiCompatible,
      baseUrl: 'https://example.invalid/v1',
      keyRef: 'test.key',
    ),
  );
  await repo.upsertModel(
    Model(
      id: 'reply',
      providerId: 'test',
      apiName: 'reply-model',
      displayName: 'Reply',
      caps: ModelCapabilities(tools: tools, acceptsReasoningEffort: reasoning),
    ),
  );
}

/// Free talk's own model, [modelRef], as chosen in its top bar: Free talk
/// talks with no other (owner, 2026-11-26).
Future<void> _chooseFreeTalkModel(
  AppDatabase db, [
  String modelRef = 'test/reply',
]) => SettingsRepo(db).setString(
  'call.freeTalk.options',
  jsonEncode(
    CallFreeTalkOptionsNotifier.defaults.copyWith(modelRef: modelRef).toJson(),
  ),
);

Future<void> _say(CallHarness h, String text) async {
  h.speech.events.add(SttFinal(text));
  await pumpEventQueue(times: 60);
}

class _PronRef extends CallPronModelRefNotifier {
  @override
  String? build() => 'test/pron';
}

/// The turn-audio store, in memory: notes each recording saved.
class _Recordings extends TurnAudioSeam {
  final saved = <String>[];
  @override
  Future<String?> save(String turnId, List<int> pcm) async {
    saved.add(turnId);
    return 'call_audio/$turnId.wav';
  }

  @override
  Future<Uint8List?> read(String audioRef) async => Uint8List(64);

  @override
  Future<void> delete(String audioRef) async {}
}

const _skill = Skill(
  id: 'sk1',
  name: 'Plain words',
  instructions: 'Prefer short, plain words.',
);
const _agent = Agent(
  id: 'ag1',
  name: 'News buddy',
  surface: AgentSurface.chat,
  systemPrompt: 'You are News buddy, who follows the local news.',
  skillIds: ['sk1'],
);

class _Agents extends AgentsNotifier {
  @override
  Future<List<Agent>> build() async => const [_agent];
}

/// An MCP server offering one tool, or [offered], as `McpServerService`
/// hands it over.
class _Mcp implements McpServerService {
  final asked = <Set<String>>[];
  int offered = 1;
  @override
  Future<List<ThirdPartyTool>> toolsForTurn(
    Iterable<String> serverIds, {
    Set<String> reserved = const {},
  }) async {
    asked.add(serverIds.toSet());
    return [for (var i = 0; i < offered; i++) _McpTool()];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _McpTool implements ThirdPartyTool {
  _McpTool([this.approval = ToolApprovalPolicy.alwaysAsk]);
  @override
  final ToolApprovalPolicy approval;
  @override
  String get name => 'transit_status';
  @override
  String get serverId => 's1';
  @override
  String get serverTitle => 'Transit';
  @override
  String get mcpName => 'status';
  @override
  String get toolTitle => 'Line status';
  @override
  bool get readOnly => true;
  @override
  bool get fromGallery => true;
  @override
  bool get destructiveHint => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('the level', () {
    test('Free talk is a level of its own, and the only non-tutor', () {
      expect(CallLevel.values, contains(CallLevel.free));
      expect(CallLevel.free.name, 'free');
      expect(
        [for (final level in CallLevel.values) level.isTutor],
        [true, true, true, false],
      );
      // It instructs no tutor: there is no directive to append.
      expect(CallLevel.free.promptDirective, isEmpty);
    });

    test('Free talk is saved as call.level and restored, and the last tutor '
        'level is remembered', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      ProviderContainer open() => ProviderContainer(
        overrides: [settingsRepoProvider.overrideWithValue(SettingsRepo(db))],
      );
      final first = open();
      await first.read(callLevelProvider.notifier).set(CallLevel.advanced);
      await first.read(callLevelProvider.notifier).set(CallLevel.free);
      expect(await SettingsRepo(db).getString('call.level'), 'free');
      first.dispose();

      final second = open();
      addTearDown(second.dispose);
      second.read(callLevelProvider);
      final level = second.read(callLevelProvider.notifier);
      await level.ready;
      expect(second.read(callLevelProvider), CallLevel.free);
      expect(level.tutorLevel, CallLevel.advanced);
      // A tutor call opened at Free talk goes back to it; a Free talk call
      // at a tutor level, to Free talk.
      await level.matchSession(freeTalk: false);
      expect(second.read(callLevelProvider), CallLevel.advanced);
      await level.matchSession(freeTalk: true);
      expect(second.read(callLevelProvider), CallLevel.free);
    });

    test('a tutor level saved before Free talk came is the last tutor level '
        '(REG-312 line 4)', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      // What a build without Free talk saved: the level, no tutor key.
      await SettingsRepo(db).setString('call.level', 'advanced');
      final c = ProviderContainer(
        overrides: [settingsRepoProvider.overrideWithValue(SettingsRepo(db))],
      );
      addTearDown(c.dispose);
      c.read(callLevelProvider);
      final level = c.read(callLevelProvider.notifier);
      await level.ready;
      expect(c.read(callLevelProvider), CallLevel.advanced);
      // Options → Level → Free talk, then a tutor call opened from History.
      await level.set(CallLevel.free);
      expect(level.tutorLevel, CallLevel.advanced);
      await level.matchSession(freeTalk: false);
      expect(c.read(callLevelProvider), CallLevel.advanced);
      expect(await SettingsRepo(db).getString('call.tutorLevel'), 'advanced');
    });

    // FREE-1 A (owner, 2026-11-24): one saved option set for every Free
    // talk call, so the options set in one run are the next run's.
    test('the options are kept for the next Free talk call', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      ProviderContainer open() => ProviderContainer(
        overrides: [settingsRepoProvider.overrideWithValue(SettingsRepo(db))],
      );
      final first = open();
      first.read(callFreeTalkOptionsProvider);
      final options = first.read(callFreeTalkOptionsProvider.notifier);
      await options.ready;
      options
        ..setModel('test/other')
        ..setWebEnabled(false)
        ..setTemperature(0.3)
        ..setReasoningEffort(ReasoningEffort.high)
        ..setKeepContext(false);
      await pumpEventQueue();
      first.dispose();

      final second = open();
      addTearDown(second.dispose);
      // A new run starts from the defaults until the saved set is read.
      expect(second.read(callFreeTalkOptionsProvider).webEnabled, isTrue);
      await second.read(callFreeTalkOptionsProvider.notifier).ready;
      final back = second.read(callFreeTalkOptionsProvider);
      expect(back.modelRef, 'test/other');
      expect(back.webEnabled, isFalse);
      expect(back.temperature, 0.3);
      expect(back.reasoningEffort, ReasoningEffort.high);
      expect(back.keepContext, isFalse);
    });
  });

  group('the prompt', () {
    test('is spoken-reply rules, not a tutor', () {
      final prompt = CallController.freeTalkPrompt('en');
      for (final level in CallLevel.values.where((l) => l.isTutor)) {
        expect(
          prompt,
          isNot(contains(level.promptDirective)),
          reason: '$level',
        );
      }
      expect(prompt, contains('This conversation is spoken'));
      expect(prompt, contains('It is not a language lesson'));
      expect(prompt, contains('do not correct their grammar or pronunciation'));
      // None of the tutor's rules or aids, and no persona of its own.
      expect(prompt, isNot(contains('practice speaking')));
      expect(prompt, isNot(contains('40 words')));
      expect(prompt, isNot(contains('[hints]')));
      expect(prompt, isNot(contains('You are')));
    });

    test('asks for replies that read well aloud', () {
      final prompt = CallController.freeTalkPrompt('en');
      expect(prompt, contains('read aloud'));
      expect(prompt, contains('short paragraphs'));
      expect(prompt, contains('No Markdown'));
      expect(prompt, contains('numbered lists, tables, code blocks or links'));
      expect(prompt, contains('no emoji'));
      expect(prompt, contains('the way a person says them'));
      expect(prompt, contains('Never read out a URL'));
      expect(prompt, contains('give the gist'));
      expect(prompt, contains('offer to go on'));
      // The voice's tone tag, as every Call reply has.
      expect(prompt, contains('[tone: <a few words>]'));
    });

    // The owner (2026-11-25): blocks like tables and charts should be
    // avoided; read-aloud drops a table or code block whole, so its point
    // must come in words.
    test(
      'asks for no tables, charts or diagrams, and their point in words',
      () {
        final prompt = CallController.freeTalkPrompt('en');
        expect(prompt, contains('No tables, charts or diagrams, in any form.'));
        expect(prompt, contains('say in a few sentences what it shows'));
      },
    );

    // The owner (2026-11-25): an agent's or skill's own instructions are the
    // user's choice; Free talk's rules don't claim to override them.
    test('does not override the agent\'s instructions', () {
      final prompt = CallController.freeTalkPrompt('en');
      expect(prompt, isNot(contains('override')));
      expect(prompt, isNot(contains('ignore any')));
    });

    test('uses its tools quietly and names sources aloud', () {
      final prompt = CallController.freeTalkPrompt('en');
      expect(prompt, contains('If you have tools'));
      expect(prompt, contains('With a web_search tool'));
      expect(prompt, contains('news'));
      expect(prompt, contains('rather than announcing it'));
      expect(prompt, contains('never raw output'));
      expect(prompt, contains('Name a source briefly'));
      expect(prompt, contains('If you have no search tool'));
    });

    test("answers in the call's language unless they clearly switch", () {
      expect(
        CallController.freeTalkPrompt('en'),
        contains('Reply in English, unless they clearly switch'),
      );
      expect(
        CallController.freeTalkPrompt('zh'),
        contains('Reply in Mandarin Chinese, unless they clearly switch'),
      );
      expect(
        CallController.freeTalkPrompt('auto'),
        contains('Reply in the language of their latest turn'),
      );
    });

    test('knows the date and time, in UTC, for the news', () {
      final prompt = CallController.freeTalkPrompt(
        'en',
        now: DateTime.utc(2026, 11, 24, 21, 5),
      );
      expect(prompt, contains('Tuesday, 2026-11-24, 21:05 UTC'));
    });

    // DATA-59 line 7, "Call clock" A (owner, 2026-11-26).
    test('a device at UTC+14 sends the UTC time and says the local time is '
        'unknown', () {
      for (final lang in ['en', 'zh', 'auto']) {
        final prompt = CallController.freeTalkPrompt(
          lang,
          now: ClockAtPlus14(),
        );
        expect(
          prompt,
          contains('It is now Tuesday, 2030-12-31, 12:30 UTC.'),
          reason: lang,
        );
        expect(
          prompt,
          contains(
            'You do not know the local time or time zone of the person you '
            'are talking to',
          ),
          reason: lang,
        );
        for (final local in plus14LocalWords) {
          expect(prompt, isNot(contains(local)), reason: '$lang: $local');
        }
      }
    });

    // CALL-54.3 A (owner, 2026-11-27).
    test("says the learner's date may differ: asked the day or the date, it "
        "gives UTC's and says so", () {
      for (final lang in ['en', 'zh', 'auto']) {
        final prompt = CallController.freeTalkPrompt(
          lang,
          now: ClockAtPlus14(),
        );
        expect(
          prompt,
          contains(
            'Use the date when it is relevant and ignore it otherwise. Their '
            'date may be a day earlier or later than this; if they ask the '
            "day or the date, give it as UTC's and say it may differ where "
            'they are. Never announce the time unprompted.',
          ),
          reason: lang,
        );
      }
    });
  });

  group('the reply text', () {
    test('drops source numbers and a tone tag written again', () {
      expect(
        CallController.freeTalkText(
          '[tone: warm]\nRates rose [1]. Then [2, 3] they fell [4-5].',
          done: true,
        ),
        'Rates rose. Then they fell.',
      );
      expect(
        CallController.freeTalkText(
          'Let me see.\n\n[tone: calm]\nIt rained.',
          done: true,
        ),
        'Let me see.\n\nIt rained.',
      );
    });

    test('holds back a tag or a number still arriving', () {
      expect(
        CallController.freeTalkText('The park opens [1', done: false),
        'The park opens',
      );
      expect(CallController.freeTalkText('[tone: wa', done: false), '');
      expect(CallController.freeTalkText('Sure.\n[to', done: false), 'Sure.\n');
      // Once the reply has ended, only a tag that says it is one goes.
      expect(
        CallController.freeTalkText('Sure.\n[tone: warm', done: true),
        'Sure.\n',
      );
      expect(
        CallController.freeTalkText('Plain words.', done: true),
        'Plain words.',
      );
    });
  });

  group('the reply request', () {
    late CallHarness h;
    late _Mcp mcp;
    setUp(() async {
      mcp = _Mcp();
      h = CallHarness(
        overrides: [
          agentsProvider.overrideWith(_Agents.new),
          agentLibraryProvider.overrideWithValue(
            const AgentLibrary(agents: [_agent], skills: [_skill]),
          ),
          mcpServerServiceProvider.overrideWithValue(mcp),
        ],
      );
      await _chooseFreeTalkModel(h.db);
    });
    tearDown(() => h.dispose());

    CallFreeTalkOptionsNotifier options() =>
        h.container.read(callFreeTalkOptionsProvider.notifier);

    Future<ChatTurnRequest> replyAt(CallLevel level) async {
      await h.container.read(callLevelProvider.notifier).set(level);
      await h.ctl.start();
      await pumpEventQueue();
      await _say(h, 'What happened in the news today?');
      return h.llm.calls.map((c) => c.request).lastWhere(_isReply);
    }

    test("Free talk asks with Chat's defaults and the spoken rules, no "
        'tutor', () async {
      final request = await replyAt(CallLevel.free);
      expect(h.state.freeTalk, isTrue);
      final system = _systemOf(request);
      expect(system, startsWith('This conversation is spoken'));
      for (final level in CallLevel.values.where((l) => l.isTutor)) {
        expect(
          system,
          isNot(contains(level.promptDirective)),
          reason: '$level',
        );
      }
      expect(system, isNot(contains('[hints]')));
      // Chat's defaults: the provider's reasoning and temperature.
      expect(request.temperature, isNull);
      expect(request.reasoning, isNull);
      expect(request.maxOutputTokens, isNull);
      expect(request.readAloud, isTrue);
      expect(request.extraTools, isEmpty);
      expect(request.startsUntrusted, isFalse);
    });

    // DATA-59 line 7, "Call clock" A (owner, 2026-11-26): the request a
    // reply goes out with, as the controller builds it from the device's
    // clock, says the UTC time; where this run's zone isn't UTC (run it
    // under TZ=Pacific/Kiritimati to see it), the local time goes nowhere.
    for (final level in [CallLevel.intermediate, CallLevel.free]) {
      test('a ${level.name} reply tells the UTC time, never the local '
          'time', () async {
        final before = DateTime.now();
        final request = await replyAt(level);
        final after = DateTime.now();
        final all = _promptOf(request);
        final sent = RegExp(
          r'It is now (\w+, \d{4}-\d{2}-\d{2}, \d{2}:\d{2}) UTC\.',
        ).allMatches(all).map((m) => m.group(1)).toList();
        expect(sent, hasLength(1), reason: all);
        const days = [
          'Monday',
          'Tuesday',
          'Wednesday',
          'Thursday',
          'Friday',
          'Saturday',
          'Sunday',
        ];
        String two(int n) => n.toString().padLeft(2, '0');
        String date(DateTime t) => '${t.year}-${two(t.month)}-${two(t.day)}';
        String clock(DateTime t) => '${two(t.hour)}:${two(t.minute)}';
        final minutes = <DateTime>[];
        for (
          var t = before.subtract(Duration(seconds: before.second));
          !t.isAfter(after);
          t = t.add(const Duration(minutes: 1))
        ) {
          minutes.add(t);
        }
        expect(
          sent.single,
          isIn([
            for (final t in minutes.map((t) => t.toUtc()))
              '${days[t.weekday - 1]}, ${date(t)}, ${clock(t)}',
          ]),
        );
        if (before.timeZoneOffset != Duration.zero) {
          for (final t in minutes) {
            expect(all, isNot(contains('${date(t)}, ${clock(t)}')));
            expect(all, isNot(contains(' ${clock(t)} ')));
          }
        }
        expect(all, contains('You do not know the local time'));
      });
    }

    test('a tutor level is unchanged: its directive, minimal reasoning, no '
        'tools', () async {
      await _replyModel(h.db, tools: true, reasoning: true);
      final request = await replyAt(CallLevel.intermediate);
      expect(h.state.freeTalk, isFalse);
      expect(
        _promptOf(request),
        contains(CallLevel.intermediate.promptDirective),
      );
      expect(
        _promptOf(request),
        isNot(contains('This conversation is spoken')),
      );
      expect(request.reasoning, ReasoningEffort.minimal);
      expect(request.temperature, isNull);
      expect(request.webSearch, isFalse);
      expect(request.webFetch, isFalse);
      expect(request.extraTools, isEmpty);
      expect(request.approveTool, isNull);
      expect(request.readAloud, isFalse);
    });

    test("the top bar's reasoning, temperature and web access reach the "
        'request where the model takes them', () async {
      await _replyModel(h.db, tools: true, reasoning: true);
      await options().ready;
      options()
        ..setReasoningEffort(ReasoningEffort.high)
        ..setTemperature(0.3);
      final request = await replyAt(CallLevel.free);
      expect(request.reasoning, ReasoningEffort.high);
      expect(request.temperature, 0.3);
      // Web access is on by default, as both of Chat's tools.
      expect(request.webSearch, isTrue);
      expect(request.webFetch, isTrue);
      expect(request.approveTool, isNotNull);
    });

    test(
      'a model without tools or reasoning gets neither, as in Chat',
      () async {
        await _replyModel(h.db);
        await options().ready;
        options().setReasoningEffort(ReasoningEffort.high);
        final request = await replyAt(CallLevel.free);
        expect(request.reasoning, isNull);
        expect(request.webSearch, isFalse);
        expect(request.webFetch, isFalse);
        // The call still answers.
        expect(h.state.turns.last.text, 'A useful reply.');
        expect(h.state.error, isNull);
      },
    );

    test(
      "an agent's instructions and skills lead the system message",
      () async {
        await h.container.read(agentsProvider.future);
        await options().ready;
        options().setAgent('ag1');
        final request = await replyAt(CallLevel.free);
        final system = _systemOf(request);
        expect(system, startsWith(_agent.systemPrompt));
        expect(system, contains('Prefer short, plain words.'));
        expect(
          system.indexOf('Prefer short, plain words.'),
          lessThan(system.indexOf('This conversation is spoken')),
        );
      },
    );

    test("the MCP servers' tools are offered, and a call to one waits for "
        "Chat's approval card in the reply", () async {
      await _replyModel(h.db, tools: true);
      await options().ready;
      options().setMcpServer('s1', true);
      final request = await replyAt(CallLevel.free);
      expect(mcp.asked, [
        {'s1'},
      ]);
      expect(request.extraTools.single.name, 'transit_status');

      final reply = h.state.turns.last;
      final answer = request.approveTool!(
        ToolApprovalRequest.thirdParty(_McpTool(), const {'line': '4'}),
      );
      await pumpEventQueue();
      expect(h.state.approval, isNotNull);
      expect(h.state.approvalTurnId, reply.id);
      h.state.approval!.answer(ToolApprovalAnswer.allowOnce);
      expect(await answer, ToolApprovalAnswer.allowOnce);
      await pumpEventQueue();
      expect(h.state.approval, isNull);
    });

    // REG-314 line 5, REG-314.5 A (owner, 2026-11-27): Chat's "This chat's
    // … with a message" said in a call; Free talk says "This call's … with
    // each reply", as CHAT-54.2 A gave it "This call" elsewhere.
    test('more than 40 MCP tools: the warning speaks of this call and each '
        'reply', () async {
      await _replyModel(h.db, tools: true);
      await options().ready;
      options().setMcpServer('s1', true);
      mcp.offered = 52;
      final l10n = h.container.read(appLocalizationsProvider);
      final notifications = h.container.read(
        notificationServiceProvider.notifier,
      );
      final warnings = <String>[];
      final signal = h.container.listen(notificationToastSignalProvider, (
        _,
        _,
      ) {
        final toast = notifications.pendingToast;
        if (toast != null &&
            toast.notice.level == NotificationLevel.warning &&
            !warnings.contains(toast.notice.message)) {
          warnings.add(toast.notice.message);
        }
      });
      addTearDown(signal.close);
      final request = await replyAt(CallLevel.free);
      expect(request.extraTools, hasLength(40));
      expect(warnings, [l10n.mcpCallToolCap(52, 40, 12)]);
      expect(
        warnings.single,
        "This call's MCP servers offer 52 tools. Buddy sends at most 40 "
        'with each reply, so 12 were left out. Turn some tools off in '
        'Settings → MCP servers.',
      );
    });

    test('in Chinese 此对话 stays and 每次回复 says each reply', () {
      final zh = lookupAppLocalizations(const Locale('zh'));
      expect(
        zh.mcpCallToolCap(52, 40, 12),
        '此对话的 MCP 服务器提供 52 个工具。Buddy 每次回复最多发送 40 个，因此有 12 个未发送。'
        '请在“设置 → MCP 服务器”中关闭一些工具。',
      );
      // Chat keeps its own (the Workshop says this session, DOC-AA15.14
      // B).
      expect(zh.mcpChatToolCap(52, 40, 12), contains('每条消息'));
      expect(
        lookupAppLocalizations(const Locale('en')).mcpChatToolCap(52, 40, 12),
        startsWith("This chat's MCP servers"),
      );
    });

    Future<int> historyOfSixthTurn(CallLevel level) async {
      await h.container.read(callLevelProvider.notifier).set(level);
      await h.ctl.start();
      await pumpEventQueue();
      for (var i = 1; i <= 6; i++) {
        await _say(h, 'Turn number $i');
      }
      final last = h.llm.calls.map((c) => c.request).lastWhere(_isReply);
      expect(_promptOf(last), contains('Turn number 6'));
      return last.messages.where((m) => m.role != Role.system).length;
    }

    test('Free talk keeps the whole conversation as context', () async {
      // Five exchanges and the sixth question: all eleven lines.
      expect(await historyOfSixthTurn(CallLevel.free), 11);
      final last = h.llm.calls.map((c) => c.request).lastWhere(_isReply);
      expect(_promptOf(last), contains('Turn number 1'));
    });

    test('and only the latest turn with Keep context off, as Chat', () async {
      await options().ready;
      options().setKeepContext(false);
      expect(await historyOfSixthTurn(CallLevel.free), 1);
    });

    test('a tutor level still keeps the last eight', () async {
      expect(await historyOfSixthTurn(CallLevel.advanced), 8);
    });
  });

  // Owner, 2026-11-26: "we need user to choose a model, otherwise show a
  // message like what's in chat and refuse to start". Free talk talks only
  // with a model chosen for it in its top bar: with none it follows neither
  // Call's reply model nor Chat's, and nothing starts, no greeting, nothing
  // heard or sent. A model chosen there starts the call, as opening Call
  // does; a model saved for it before stays its model.
  group('the model', () {
    final en = lookupAppLocalizations(const Locale('en'));
    late CallHarness h;
    setUp(
      () => h = CallHarness(
        l10n: en,
        overrides: [
          notificationDedupeWindowProvider.overrideWithValue(Duration.zero),
        ],
      ),
    );
    tearDown(() => h.dispose());

    Iterable<ChatTurnRequest> replies() => h.llm.calls
        .map((c) => c.request)
        .where((r) => r.messages.any((m) => m.role == Role.system));
    List<AppNotification> notices(String message) => h.container
        .read(notificationServiceProvider)
        .where((n) => n.message == message)
        .toList();
    void nothingStarted() {
      expect(h.state.active, isFalse);
      expect(h.state.phase, CallPhase.idle);
      expect(h.state.turns, isEmpty, reason: 'no greeting');
      expect(h.speech.listens, 0, reason: 'nothing heard');
      expect(h.llm.calls, isEmpty, reason: 'nothing sent');
    }

    test(
      "with none of its own it follows neither the reply model nor Chat's: "
      'nothing starts, and with a chat model set up nothing pops up',
      () async {
        await _replyModel(h.db);
        h.container
            .read(chatControllerProvider.notifier)
            .setModel('test/reply');
        await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
        expect(h.container.read(callReplyModelRefProvider), 'test/reply');
        for (var visit = 0; visit < 2; visit++) {
          await h.ctl.start();
          await pumpEventQueue(times: 30);
          nothingStarted();
          // The Call screen says why, as Chat's empty chat does.
          expect(h.state.error, isNull, reason: '$visit');
        }
        expect(notices(en.callErrorNoModelFreeTalk), isEmpty);
        expect(notices(en.callErrorNoReplyModel), isEmpty);
        expect(h.container.read(callFreeTalkOptionsProvider).modelRef, isNull);

        // A tutor level still follows the reply model.
        await h.container
            .read(callLevelProvider.notifier)
            .set(CallLevel.intermediate);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        expect(h.state.active, isTrue);
        expect(h.state.freeTalk, isFalse);
      },
    );

    test('a model chosen in its top bar then starts the call, which talks '
        'with that model', () async {
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await h.ctl.start();
      await pumpEventQueue(times: 30);
      nothingStarted();

      h.container
          .read(callFreeTalkOptionsProvider.notifier)
          .setModel('test/talk');
      await pumpEventQueue(times: 30);
      expect(h.state.active, isTrue);
      expect(h.state.freeTalk, isTrue);
      expect(h.state.turns.single.opener, isTrue, reason: 'the greeting');
      await _say(h, 'What is new in town?');
      expect(replies(), isNotEmpty);
      expect(replies().map((r) => r.modelRef).toSet(), {'test/talk'});
    });

    test('one chosen after Call was left starts nothing', () async {
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await h.ctl.start();
      await pumpEventQueue(times: 30);
      h.ctl.pause();
      h.container
          .read(callFreeTalkOptionsProvider.notifier)
          .setModel('test/talk');
      await pumpEventQueue(times: 30);
      nothingStarted();
    });

    test('a model saved for it before stays its model', () async {
      await SettingsRepo(h.db).setString(
        'call.freeTalk.options',
        jsonEncode(
          CallFreeTalkOptionsNotifier.defaults
              .copyWith(modelRef: 'test/talk')
              .toJson(),
        ),
      );
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await h.ctl.start();
      await pumpEventQueue(times: 30);
      expect(h.state.active, isTrue);
      await _say(h, 'What is new in town?');
      expect(replies().map((r) => r.modelRef).toSet(), {'test/talk'});
    });

    // REG-314 line 3: the tutor's model check ran for Free talk too, so a
    // Free talk call with a model of its own was refused with the tutor's
    // "No model is set to reply" when neither Call's reply model nor
    // Chat's was set.
    test("with a model of its own it starts with no reply or Chat's model, "
        "and nothing says the tutor's is missing", () async {
      await _chooseFreeTalkModel(h.db, 'test/talk');
      await h.container.read(callReplyModelRefProvider.notifier).set(null);
      expect(h.container.read(chatControllerProvider).modelRef, isNull);
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await h.ctl.start();
      await pumpEventQueue(times: 30);
      expect(h.state.active, isTrue);
      expect(h.state.error, isNull);
      expect(h.state.turns.single.opener, isTrue, reason: 'the greeting');
      expect(h.speech.listens, greaterThan(0));
      expect(notices(en.callErrorNoReplyModel), isEmpty);
      await _say(h, 'What is new in town?');
      expect(replies().map((r) => r.modelRef).toSet(), {'test/talk'});

      // A tutor call with neither model still refuses, as before.
      await h.ctl.stop();
      await h.container
          .read(callLevelProvider.notifier)
          .set(CallLevel.intermediate);
      await h.ctl.newSession(restart: false);
      await h.ctl.start();
      await pumpEventQueue(times: 30);
      expect(h.state.active, isFalse);
      expect(h.state.error, en.callErrorNoReplyModel);
      expect(notices(en.callErrorNoReplyModel), hasLength(1));
    });

    // REG-314 line 4: the start a chosen model makes took the language of
    // the refused start, so a language picked in Options meanwhile was lost.
    test('a model chosen after Options → Language starts the call in the '
        'language picked', () async {
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await h.ctl.start(language: 'en');
      await pumpEventQueue(times: 30);
      nothingStarted();
      // What Options' language pick does on the idle, empty call.
      await h.container.read(callLanguageProvider.notifier).set('es');
      await h.ctl.newSession(language: 'es', restart: false);
      expect(h.state.active, isFalse);

      h.container
          .read(callFreeTalkOptionsProvider.notifier)
          .setModel('test/talk');
      await pumpEventQueue(times: 30);
      expect(h.state.active, isTrue);
      expect(h.state.language, 'es');
      expect(h.speech.spokenLocales, ['es'], reason: 'the greeting');
    });

    test('a call opened from History refuses as well, and once a model is '
        'chosen waits for a tap, as it does when opened', () async {
      await h.container
          .read(callRepoProvider)
          .saveSession(
            sessionId: 'free',
            language: 'en',
            turns: const [
              CallTurn(
                id: 'free-u',
                role: Role.user,
                text: 'What is new in town?',
                freeTalk: true,
              ),
            ],
          );
      await h.ctl.loadSession('free');
      await pumpEventQueue();
      expect(h.state.freeTalk, isTrue);
      await h.ctl.start();
      await pumpEventQueue(times: 30);
      expect(h.state.active, isFalse);
      expect(h.speech.listens, 0);
      expect(h.llm.calls, isEmpty);

      h.container
          .read(callFreeTalkOptionsProvider.notifier)
          .setModel('test/talk');
      await pumpEventQueue(times: 30);
      expect(h.state.active, isFalse, reason: 'waits for a tap');
      await h.ctl.start();
      await pumpEventQueue(times: 30);
      expect(h.state.active, isTrue);
      expect(h.speech.listens, greaterThan(0));
    });

    // REG-312.1 A (owner, 2026-11-25) stays: with no chat model set up at
    // all, Free talk's own notice pops up once a run, linking Settings →
    // Providers & models.
    test('with no chat model set up, its notice pops up once a run', () async {
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      for (var visit = 0; visit < 3; visit++) {
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        nothingStarted();
        expect(h.state.error, isNull, reason: '$visit');
      }
      final notice = notices(en.callErrorNoModelFreeTalk).single;
      expect(notice.action, NotificationAction.providers);
      expect(notices(en.callErrorNoReplyModel), isEmpty);
    });
  });

  // REG-314 lines 1 and 2 (owner, 2026-11-27): Free talk's model is chosen
  // in its top bar, never in Options → Models, which is greyed there.
  for (final lang in ['en', 'zh']) {
    group('no Options → Models at Free talk ($lang)', () {
      final l10n = lookupAppLocalizations(Locale(lang));
      late CallHarness h;
      setUp(
        () => h = CallHarness(
          l10n: l10n,
          overrides: [
            notificationDedupeWindowProvider.overrideWithValue(Duration.zero),
          ],
        ),
      );
      tearDown(() => h.dispose());

      List<AppNotification> notices(String message) => h.container
          .read(notificationServiceProvider)
          .where((n) => n.message == message)
          .toList();

      // REG-314.1 A: an empty reply at Free talk points to the top bar.
      test('an empty reply at Free talk says to choose another model in the '
          'top bar, with no link and no Options action', () async {
        await _chooseFreeTalkModel(h.db, 'test/talk');
        await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        expect(h.state.active, isTrue);
        h.llm.reply = '';
        await _say(h, 'What is new in town?');
        expect(h.state.error, l10n.callErrorEmptyReplyFreeTalk);
        expect(
          h.state.error,
          lang == 'en'
              ? 'The model returned no reply. Choose another model in the top '
                    'bar.'
              : '模型没有返回任何回复。请在顶部栏换一个模型。',
        );
        expect(
          remedyLinkIn(h.state.error!, [
            for (final action in NotificationAction.values) action.location,
          ]),
          isNull,
          reason: 'no path in it, so no link',
        );
        final notice = notices(l10n.callErrorEmptyReplyFreeTalk).single;
        expect(notice.action, isNull, reason: 'no Options action');
        expect(notices(l10n.callErrorEmptyReply), isEmpty);
      });

      test(
        "a tutor level's empty reply keeps its sentence and its link",
        () async {
          await h.ctl.start();
          await pumpEventQueue(times: 30);
          expect(h.state.freeTalk, isFalse);
          h.llm.reply = '';
          await _say(h, 'I like quiet mornings');
          expect(h.state.error, l10n.callErrorEmptyReply);
          final notice = notices(l10n.callErrorEmptyReply).single;
          expect(notice.action, NotificationAction.callModels);
          expect(notices(l10n.callErrorEmptyReplyFreeTalk), isEmpty);
        },
      );

      // REG-314.2 A: the tutor's refusal is dropped on the switch.
      test('a tutor call refused with no reply model, switched to Free talk: '
          "the tutor's error goes, and a model chosen in the top bar starts "
          'the call', () async {
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        expect(h.container.read(chatControllerProvider).modelRef, isNull);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        expect(h.state.active, isFalse);
        expect(h.state.error, l10n.callErrorNoReplyModel);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(h.state.freeTalk, isTrue);
        expect(h.state.active, isFalse);
        expect(h.state.error, isNull, reason: "only Free talk's message shows");

        h.container
            .read(callFreeTalkOptionsProvider.notifier)
            .setModel('test/talk');
        await pumpEventQueue(times: 30);
        expect(h.state.active, isTrue);
        expect(h.state.freeTalk, isTrue);
        expect(h.state.error, isNull);
        expect(h.state.turns.single.opener, isTrue, reason: 'the greeting');
        expect(h.speech.listens, greaterThan(0));
      });

      test('with a Free talk model saved, the switch drops the error and a '
          'tap starts the call', () async {
        await _chooseFreeTalkModel(h.db, 'test/talk');
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        expect(h.state.error, l10n.callErrorNoReplyModel);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(h.state.error, isNull);
        expect(h.state.active, isFalse, reason: 'it waits for a tap');
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        expect(h.state.active, isTrue);
        expect(h.state.freeTalk, isTrue);
      });

      // CALL-TOAST B (owner, 2026-11-27): the refusal's pop-up goes too.
      test("the refusal's pop-up, not shown yet, goes at the switch; "
          'Notifications keeps the error', () async {
        final service = h.container.read(notificationServiceProvider.notifier);
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        final toast = service.pendingToast!;
        expect(toast.notice.message, l10n.callErrorNoReplyModel);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(service.pendingToast, isNull, reason: 'it never shows');
        expect(toast.completion.isCompleted, isTrue);
        expect(await toast.closed, ToastDismissReason.dismissed);
        expect(notices(l10n.callErrorNoReplyModel), hasLength(1));
      });

      test('a different pop-up raised since stays', () async {
        final service = h.container.read(notificationServiceProvider.notifier);
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        final refusal = service.pendingToast!;
        final other = service.flash('Copied');
        expect(await refusal.closed, ToastDismissReason.replaced);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(service.pendingToast, same(other));
        expect(other.completion.isCompleted, isFalse);
      });

      // CALL-55 line 5: CALL-TOAST B was built for an empty call only; a
      // refused call with turns on screen gives way to an empty Free talk
      // call through newSession, which dropped the error but left the
      // pop-up up its 8 s.
      test("a refused call opened from History: the refusal's pop-up goes "
          'at the switch; Notifications keeps the error', () async {
        final service = h.container.read(notificationServiceProvider.notifier);
        await h.save('ps1');
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.loadSession('ps1');
        await pumpEventQueue(times: 30);
        expect(h.state.turns, isNotEmpty);
        await h.ctl.start(language: h.state.language);
        await pumpEventQueue(times: 30);
        expect(h.state.active, isFalse);
        expect(h.state.error, l10n.callErrorNoReplyModel);
        final toast = service.pendingToast!;
        expect(toast.notice.message, l10n.callErrorNoReplyModel);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(h.state.freeTalk, isTrue);
        expect(h.state.turns, isEmpty, reason: 'an empty call');
        expect(h.state.error, isNull);
        expect(service.pendingToast, isNull, reason: 'it never shows');
        expect(await toast.closed, ToastDismissReason.dismissed);
        expect(notices(l10n.callErrorNoReplyModel), hasLength(1));
      });

      // CALL-59 line 4 (UNC-401): as REG-314.2 A has it for an empty call.
      test('a refused call opened from History, switched to Free talk: a '
          'model chosen in the top bar starts the empty call', () async {
        await h.save('ps1');
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.loadSession('ps1');
        await pumpEventQueue(times: 30);
        await h.ctl.start(language: h.state.language);
        await pumpEventQueue(times: 30);
        expect(h.state.error, l10n.callErrorNoReplyModel);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(h.state.turns, isEmpty, reason: 'an empty call');
        expect(h.state.active, isFalse);

        h.container
            .read(callFreeTalkOptionsProvider.notifier)
            .setModel('test/talk');
        await pumpEventQueue(times: 30);
        expect(h.state.active, isTrue);
        expect(h.state.phase, CallPhase.listening);
        expect(h.state.freeTalk, isTrue);
        expect(h.state.turns.single.opener, isTrue, reason: 'the greeting');
      });

      test("a call whose reply model went away mid-call: the refusal's "
          'pop-up goes at the switch', () async {
        final service = h.container.read(notificationServiceProvider.notifier);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        expect(h.state.active, isTrue);
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await _say(h, 'I like quiet mornings');
        expect(h.state.active, isFalse);
        expect(h.state.turns, isNotEmpty);
        expect(h.state.error, l10n.callErrorNoReplyModel);
        final toast = service.pendingToast!;
        expect(toast.notice.message, l10n.callErrorNoReplyModel);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(h.state.error, isNull);
        expect(service.pendingToast, isNull);
        expect(await toast.closed, ToastDismissReason.dismissed);
      });

      test('a call with turns refused, a different pop-up raised since '
          'stays at the switch', () async {
        final service = h.container.read(notificationServiceProvider.notifier);
        await h.save('ps1');
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.loadSession('ps1');
        await pumpEventQueue(times: 30);
        await h.ctl.start(language: h.state.language);
        await pumpEventQueue(times: 30);
        final refusal = service.pendingToast!;
        final other = service.flash('Copied');
        expect(await refusal.closed, ToastDismissReason.replaced);

        await h.ctl.changeLevel(CallLevel.free);
        await pumpEventQueue(times: 30);
        expect(service.pendingToast, same(other));
        expect(other.completion.isCompleted, isFalse);
      });

      testWidgets("the refusal's pop-up on screen goes at once at the "
          'switch, a different one raised since stays', (tester) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: h.container,
            child: l10nHost(
              Scaffold(appBar: AppBar(title: const Text('Call'))),
              locale: Locale(lang),
              messages: true,
            ),
          ),
        );
        Future<void> refuse() => tester.runAsync(() async {
          await h.container.read(callReplyModelRefProvider.notifier).set(null);
          await h.ctl.start();
          await pumpEventQueue(times: 30);
        });
        Future<void> toFreeTalk() => tester.runAsync(() async {
          await h.ctl.changeLevel(CallLevel.free);
          await pumpEventQueue(times: 30);
        });
        final popUp = find.textContaining(
          l10n.callErrorNoReplyModel.substring(0, 8),
          findRichText: true,
        );
        await refuse();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(popUp, findsOneWidget);

        await toFreeTalk();
        await tester.pump();
        expect(popUp, findsNothing, reason: 'at once, well inside its 8 s');
        expect(notices(l10n.callErrorNoReplyModel), hasLength(1));

        // Back at a tutor level the refusal raises no pop-up again this
        // run; one raised by another notice in between stays at the switch.
        await tester.runAsync(() => h.ctl.changeLevel(CallLevel.beginner));
        await refuse();
        h.container.read(notificationServiceProvider.notifier).flash('Copied');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text('Copied'), findsOneWidget);
        await toFreeTalk();
        await tester.pump();
        expect(find.text('Copied'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 9));
      });

      test('back at a tutor level the refusal is the tutor\'s again', () async {
        await h.container.read(callReplyModelRefProvider.notifier).set(null);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        await h.ctl.changeLevel(CallLevel.free);
        await h.ctl.changeLevel(CallLevel.beginner);
        await pumpEventQueue(times: 30);
        expect(h.state.freeTalk, isFalse);
        expect(h.state.error, isNull);
        await h.ctl.start();
        await pumpEventQueue(times: 30);
        expect(h.state.active, isFalse);
        expect(h.state.error, l10n.callErrorNoReplyModel);
      });
    });
  }

  group('the tutor features', () {
    late CallHarness h;
    late _Recordings recordings;
    setUp(() async {
      recordings = _Recordings();
      h = CallHarness(
        overrides: [
          callPronModelRefProvider.overrideWith(_PronRef.new),
          turnAudioSeamProvider.overrideWithValue(recordings),
        ],
      );
      await _chooseFreeTalkModel(h.db);
    });
    tearDown(() => h.dispose());

    Iterable<String> prompts() => h.llm.calls.map((c) => _promptOf(c.request));
    int pronRequests() =>
        h.llm.calls.where((c) => c.request.modelRef == 'test/pron').length;

    // A turn with its recording, as a recognizer that keeps one gives it.
    Future<void> sayAloud(String text) async {
      h.speech.events.add(SttFinal(text, pcm16k: List.filled(3200, 0)));
      await pumpEventQueue(times: 60);
    }

    test('are off at Free talk: no topics, tips, grammar, pronunciation or '
        'Redo, now or later; the greeting and Replay stay', () async {
      await h.container.read(callLevelProvider.notifier).set(CallLevel.free);
      var reviewed = false;
      h.container.listen(
        callProvider,
        (_, next) => reviewed = reviewed || next.reviewing,
      );
      await h.ctl.start();
      await pumpEventQueue();
      expect(h.state.turns.single.opener, isTrue, reason: 'the greeting');
      await sayAloud('Tell me something interesting');

      expect(prompts().where((p) => p.contains('TOPIC:')), isEmpty);
      expect(prompts().where((p) => p.contains('has gone quiet')), isEmpty);
      expect(h.llm.grammarRequests, 0);
      expect(pronRequests(), 0);
      expect(h.state.topics, isEmpty);
      expect(h.state.hints, isEmpty);
      expect(h.ctl.canRedoLastTurn, isFalse);
      final user = h.state.turns.singleWhere((t) => t.role == Role.user);
      expect(user.freeTalk, isTrue);
      expect(user.pronModelRef, isNull, reason: 'no pronunciation check');
      // Its recording is kept, for Replay.
      expect(recordings.saved, [user.id]);
      expect(user.audioPath, 'call_audio/${user.id}.wav');

      // Redo does nothing; tips asked for, End's review, and a review at a
      // tutor level check nothing said at Free talk.
      h.ctl.cancelLastExchange();
      expect(h.state.turns.any((t) => t.cancelled), isFalse);
      h.ctl.requestHints();
      await h.ctl.endCall();
      await h.container
          .read(callLevelProvider.notifier)
          .set(CallLevel.intermediate);
      await h.ctl.reviewCorrections();
      await pumpEventQueue();
      expect(h.llm.grammarRequests, 0);
      expect(prompts().where((p) => p.contains('has gone quiet')), isEmpty);
      expect(reviewed, isFalse);

      // Saved so: a reopened call keeps the mark, and History knows it.
      final repo = h.container.read(callRepoProvider);
      final id = h.ctl.currentSessionId!;
      final saved = await repo.loadTurns(id);
      expect(saved.singleWhere((t) => t.role == Role.user).freeTalk, isTrue);
      expect((await repo.listSessions()).single.freeTalk, isTrue);
      expect((await repo.sessionById(id))!.freeTalk, isTrue);
    });

    test('are unchanged at a tutor level', () async {
      await h.container
          .read(callLevelProvider.notifier)
          .set(CallLevel.intermediate);
      await h.ctl.start();
      await pumpEventQueue();
      await sayAloud('Tell me something interesting');

      expect(prompts().where((p) => p.contains('TOPIC:')), hasLength(1));
      expect(prompts().where((p) => p.contains('has gone quiet')), isNotEmpty);
      expect(h.llm.grammarRequests, 1);
      expect(h.ctl.canRedoLastTurn, isTrue);
      final user = h.state.turns.singleWhere((t) => t.role == Role.user);
      expect(user.freeTalk, isFalse);
      expect(user.pronModelRef, 'test/pron');
      expect(user.reviewed, isTrue);
      expect(recordings.saved, [user.id]);
      expect(pronRequests(), 1);
      await h.ctl.endCall();
      expect(
        (await h.container.read(callRepoProvider).listSessions())
            .single
            .freeTalk,
        isFalse,
      );
    });
  });

  group('changing the level', () {
    late CallHarness h;
    setUp(() async {
      h = CallHarness();
      await _chooseFreeTalkModel(h.db);
    });
    tearDown(() => h.dispose());

    test('within the tutor levels the call goes on', () async {
      await h.ctl.start();
      await pumpEventQueue();
      await _say(h, 'I like quiet mornings');
      final id = h.ctl.currentSessionId;
      final turns = h.state.turns.length;

      await h.ctl.changeLevel(CallLevel.advanced);
      expect(h.ctl.currentSessionId, id);
      expect(h.state.turns, hasLength(turns));
      expect(h.state.freeTalk, isFalse);
      expect(h.container.read(callLevelProvider), CallLevel.advanced);
    });

    test('across Free talk a new call of that kind starts, greeting '
        'first', () async {
      await h.ctl.start();
      await pumpEventQueue();
      await _say(h, 'I like quiet mornings');
      final tutorCall = h.ctl.currentSessionId;

      await h.ctl.changeLevel(CallLevel.free);
      await pumpEventQueue(times: 30);
      expect(h.ctl.currentSessionId, isNot(tutorCall));
      expect(h.state.freeTalk, isTrue);
      expect(h.state.active, isTrue);
      expect(h.state.turns.single.opener, isTrue);

      await _say(h, 'What is new in town?');
      final freeCall = h.ctl.currentSessionId;
      await h.ctl.changeLevel(CallLevel.beginner);
      await pumpEventQueue(times: 30);
      expect(h.ctl.currentSessionId, isNot(freeCall));
      expect(h.state.freeTalk, isFalse);

      // Each call kept its kind, and opening one sets the level to match.
      await h.ctl.endCall();
      await h.ctl.loadSession(freeCall!);
      await pumpEventQueue();
      expect(h.state.freeTalk, isTrue);
      expect(h.container.read(callLevelProvider), CallLevel.free);
      await h.ctl.loadSession(tutorCall!);
      await pumpEventQueue();
      expect(h.state.freeTalk, isFalse);
      expect(h.container.read(callLevelProvider), CallLevel.beginner);
    });

    test('an idle empty call just takes the new kind', () async {
      await h.ctl.changeLevel(CallLevel.free);
      expect(h.state.active, isFalse);
      expect(h.state.freeTalk, isTrue);
      expect(callIsFreeTalk(h.state, CallLevel.free), isTrue);
    });

    // REG-312.2 A (owner, 2026-11-25): a call still starting is the kind
    // its level starts, and a level change across Free talk then starts it
    // again as the new kind; on the first call of a run, too, whose state
    // still says tutor.
    for (final (from, to) in [
      (CallLevel.free, CallLevel.intermediate),
      (CallLevel.beginner, CallLevel.free),
    ]) {
      test('a change from ${from.name} to ${to.name} while the call starts '
          'starts it as that kind', () async {
        await h.container.read(callLevelProvider.notifier).set(from);
        final hold = Completer<void>();
        h.speech.liveAvailabilityGate = hold;
        final starting = h.ctl.start();
        await pumpEventQueue(times: 50);
        expect(h.state.starting, isTrue);
        CallLevel level() => h.container.read(callLevelProvider);
        expect(callIsFreeTalk(h.state, level()), !from.isTutor);

        final changing = h.ctl.changeLevel(to);
        await pumpEventQueue(times: 50);
        expect(level(), to);
        expect(callIsFreeTalk(h.state, level()), !to.isTutor);
        hold.complete();
        await starting;
        await changing;
        await pumpEventQueue(times: 50);
        expect(h.state.active, isTrue);
        expect(h.state.freeTalk, !to.isTutor);
        expect(callIsFreeTalk(h.state, level()), !to.isTutor);
      });
    }
  });

  // REG-312.3 A (owner, 2026-11-25): each Free talk reply saves what it
  // took in, as a chat's reply saves its tool steps, so a call opened from
  // History in a later run asks before a page read only where a reply really
  // took in MCP output. A reply saved before Buddy kept that counts as
  // untrusted only, as DESIGN.md says: risky MCP tools ask, page reads don't.
  group('a call opened from History, a later run', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    /// Free talk call `old` from an earlier run: a greeting answered, and a
    /// reply that took in [evidence] (null: saved before Buddy kept it).
    Future<void> saved(({bool outside, bool thirdParty})? evidence) =>
        CallRepo(db).saveSession(
          sessionId: 'old',
          language: 'en',
          turns: [
            const CallTurn(
              id: 'old-u1',
              role: Role.user,
              text: 'Good morning.',
              freeTalk: true,
            ),
            CallTurn(
              id: 'old-a1',
              role: Role.assistant,
              text: 'Good morning! What is on your mind?',
              modelRef: 'p1/m1',
              evidence: evidence,
            ),
          ],
        );

    for (final (name, evidence) in [
      ('saved before Buddy kept what it took in', null),
      ('that used no tool', (outside: false, thirdParty: false)),
      ('that searched the web', (outside: true, thirdParty: false)),
    ]) {
      test('a reply $name: the next page is read unasked', () async {
        await saved(evidence);
        final run = await _ReadingCall.open(db);
        addTearDown(run.dispose);
        await run.ctl.loadSession('old');
        await pumpEventQueue();
        expect(run.state.freeTalk, isTrue);
        await run.ctl.start();
        await pumpEventQueue();
        await run.say('What is new at the town park?');
        expect(run.asked, isEmpty);
        expect(run.fetch.urls, ['https://news.example/town']);
      });
    }

    test('a reply that took in MCP output: the next page read asks', () async {
      await saved((outside: true, thirdParty: true));
      final run = await _ReadingCall.open(db);
      addTearDown(run.dispose);
      await run.ctl.loadSession('old');
      await pumpEventQueue();
      await run.ctl.start();
      await pumpEventQueue();
      run.speech.events.add(const SttFinal('What is new at the town park?'));
      for (var i = 0; i < 200 && run.state.approval == null; i++) {
        await pumpEventQueue();
      }
      expect(run.asked, ['web_fetch']);
      expect(run.fetch.urls, isEmpty);
    });

    test('what a reply took in is saved with it and read back in the next '
        'run, which then reads pages unasked', () async {
      final first = await _ReadingCall.open(db);
      addTearDown(first.dispose);
      await first.container
          .read(callLevelProvider.notifier)
          .set(CallLevel.free);
      await first.ctl.start();
      await pumpEventQueue();
      await first.say('What is new at the town park?');
      expect(first.asked, isEmpty);
      final reply = first.state.turns.last;
      expect(reply.evidence, (outside: true, thirdParty: false));
      final id = first.ctl.currentSessionId!;
      await first.ctl.endCall();
      await first.dispose();
      final stored = await CallRepo(db).loadTurns(id);
      expect(stored.singleWhere((t) => t.id == reply.id).evidence, (
        outside: true,
        thirdParty: false,
      ));

      final next = await _ReadingCall.open(db);
      addTearDown(next.dispose);
      await next.ctl.loadSession(id);
      await pumpEventQueue();
      await next.ctl.start();
      await pumpEventQueue();
      await next.say('And the library?');
      expect(next.asked, isEmpty);
      expect(next.fetch.urls, ['https://news.example/town']);
    });
  });

  group('web search', () {
    test('runs through the tool loop and is answered before the reply is '
        'spoken', () async {
      final run = await _SearchingCall.open();
      addTearDown(run.dispose);
      await run.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await run.ctl.start();
      await pumpEventQueue();
      run.speech.events.add(const SttFinal('What is new in town today?'));
      await run.untilAnswered();

      // The model's search ran, while the call showed its working state,
      // and before a word of the reply was spoken.
      expect(run.backend.queries, ['town news today']);
      expect(run.log.first, 'search town news today (thinking)');
      expect(run.log.skip(1), everyElement(startsWith('speak ')));
      expect(
        run.log.skip(1).map((l) => l.substring(6)).join(' '),
        'The council approved the new park. Work starts in spring.',
      );
      expect(run.speech.instruct, 'calm');

      // Its result went back to the model with the spoken rule.
      final requests = run.adapter.requests;
      final tool = requests.first.tools.singleWhere(
        (t) => t.name == 'web_search',
      );
      expect(tool.description, contains('is read aloud'));
      expect(tool.description, isNot(contains('cite a source as [n]')));
      final result = requests[1].messages
          .expand((m) => m.parts)
          .whereType<ToolResultPart>()
          .single
          .result;
      expect(result, contains('r:town news today'));
      expect(result, contains('never write a source number'));
      expect(result, isNot(contains('Cite inline as [n]')));

      // Shown without the second tone tag or the source number.
      final reply = run.state.turns.last;
      expect(reply.role, Role.assistant);
      expect(reply.streaming, isFalse);
      expect(
        reply.text,
        'The council approved the new park. Work starts in spring.',
      );
    });

    test('with no search set up the call answers without it', () async {
      final run = await _SearchingCall.open(searchKey: false);
      addTearDown(run.dispose);
      await run.container.read(callLevelProvider.notifier).set(CallLevel.free);
      await run.ctl.start();
      await pumpEventQueue();
      run.speech.events.add(const SttFinal('What is new in town today?'));
      await run.untilAnswered();

      expect(run.adapter.requests.first.tools, isEmpty);
      expect(run.backend.queries, isEmpty);
      expect(run.state.turns.last.text, 'I cannot look that up right now.');
      expect(run.state.error, isNull);
    });
  });

  group('the screen', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase(NativeDatabase.memory()));
    tearDown(() => db.close());

    Future<(AppLocalizations, ProviderContainer)> pumpCall(
      WidgetTester tester, {
      required CallLevel level,
      required CallState state,
      Locale locale = const Locale('en'),
      Size size = const Size(900, 1400),
      ThemeData? theme,
      String? chatModel,
      String? freeTalkModel,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      if (freeTalkModel != null) {
        await tester.runAsync(() => _chooseFreeTalkModel(db, freeTalkModel));
      }
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(IdleCallSpeech()),
          callProvider.overrideWith(() => _Call(state)),
          callLevelProvider.overrideWith(() => _FixedLevel(level)),
        ],
      );
      addTearDown(container.dispose);
      // Chat's model, as Chat's model row picks it as soon as a chat model
      // exists; Free talk doesn't follow it (owner, 2026-11-26).
      if (chatModel != null) {
        container.read(chatControllerProvider.notifier).setModel(chatModel);
      }
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          const CallScreen(),
          locale: locale,
          theme: theme,
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pump();
      return (
        AppLocalizations.of(tester.element(find.byType(CallScreen))),
        container,
      );
    }

    CallState callWith({required bool freeTalk}) => CallState(
      phase: CallPhase.paused,
      muted: true,
      freeTalk: freeTalk,
      hints: const ['I would rather stay in, mostly because'],
      turns: [
        CallTurn(
          id: 'u1',
          role: Role.user,
          text: 'What is the latest on the city marathon?',
          freeTalk: freeTalk,
        ),
        const CallTurn(
          id: 'a1',
          role: Role.assistant,
          text: 'It moved to the twelfth of April, a week later than planned.',
          modelRef: 'test/reply',
        ),
      ],
    );

    // Redo's tile, drawn faded (0.4) and announced disabled when it can't
    // be used, as End and Mute are before a call starts.
    bool redoEnabled(WidgetTester tester, AppLocalizations l10n) {
      final tile = find.ancestor(
        of: find.text(l10n.actionRedo),
        matching: find.byType(Opacity),
      );
      expect(tile, findsOneWidget);
      final faded = tester.widget<Opacity>(tile).opacity < 1;
      final enabled =
          tester
              .getSemantics(find.text(l10n.actionRedo))
              .flagsCollection
              .isEnabled ==
          Tristate.isTrue;
      expect(enabled, !faded);
      return enabled;
    }

    testWidgets("Free talk shows Chat's top bar, no tips, a greyed Redo, and "
        'keeps Read and Hear again', (tester) async {
      final semantics = tester.ensureSemantics();
      final (l10n, _) = await pumpCall(
        tester,
        level: CallLevel.free,
        state: callWith(freeTalk: true),
      );
      expect(find.byType(ChatOptionsBar), findsOneWidget);
      expect(find.byType(ChatModelBar), findsOneWidget);
      expect(findTooltip(l10n.callHintsShow), findsNothing);
      expect(findTooltip(l10n.callHintsHide), findsNothing);
      expect(find.text(l10n.callHintsLabel), findsNothing);
      expect(find.text(l10n.callHearCorrect), findsOneWidget);
      expect(find.text(l10n.callHearAgain), findsOneWidget);
      expect(find.text(l10n.callGrammar), findsNothing);
      expect(find.text(l10n.callPronunciation), findsNothing);
      expect(redoEnabled(tester, l10n), isFalse);
      semantics.dispose();
    });

    testWidgets('a tutor level keeps its bar, tips and Redo', (tester) async {
      final semantics = tester.ensureSemantics();
      final (l10n, _) = await pumpCall(
        tester,
        level: CallLevel.intermediate,
        state: callWith(freeTalk: false),
      );
      expect(find.byType(ChatOptionsBar), findsNothing);
      expect(find.byType(ChatModelBar), findsNothing);
      expect(
        findTooltip(l10n.callHintsHide).evaluate().length +
            findTooltip(l10n.callHintsShow).evaluate().length,
        1,
      );
      expect(find.text(l10n.callHintsLabel), findsOneWidget);
      expect(find.text(l10n.callHearCorrect), findsOneWidget);
      expect(redoEnabled(tester, l10n), isTrue);
      semantics.dispose();
    });

    testWidgets('a tool call waiting on approval shows Chat\'s card in the '
        'reply', (tester) async {
      final pending = PendingToolApproval(
        ToolApprovalRequest.thirdParty(_McpTool(), const {'line': '4'}),
      );
      final state = callWith(
        freeTalk: true,
      ).copyWith(approval: pending, approvalTurnId: 'a1');
      await pumpCall(tester, level: CallLevel.free, state: state);
      expect(find.byType(McpApprovalCard), findsOneWidget);
    });

    // CHAT-54.2 A (owner, 2026-11-25): the card's notes name the call in
    // English; Chinese keeps 此对话, which fits a call. Chat's are unchanged.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      testWidgets('the approval card\'s notes name the call '
          '(${locale.languageCode})', (tester) async {
        Future<AppLocalizations> card(ToolApprovalRequest request) async {
          final state = callWith(freeTalk: true).copyWith(
            approval: PendingToolApproval(request),
            approvalTurnId: 'a1',
          );
          final (l10n, _) = await pumpCall(
            tester,
            level: CallLevel.free,
            state: state,
            locale: locale,
          );
          expect(find.byType(McpApprovalCard), findsOneWidget);
          return l10n;
        }

        // A page asked for once the call holds MCP output.
        var l10n = await card(
          const ToolApprovalRequest(
            toolName: 'web_fetch',
            toolTitle: 'web_fetch',
            input: {'url': 'https://news.example/town'},
          ),
        );
        expect(find.text(l10n.mcpApprovalOpenNoteCall), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        // A tool on Ask when risky, asked for the outside content.
        l10n = await card(
          ToolApprovalRequest.thirdParty(
            _McpTool(ToolApprovalPolicy.askWhenRisky),
            const {'line': '4'},
          ),
        );
        expect(find.text(l10n.mcpApprovalOutsideNoteCall), findsOneWidget);
        if (locale.languageCode == 'en') {
          expect(find.text(l10n.mcpApprovalOutsideNote), findsNothing);
          expect(
            l10n.mcpApprovalOutsideNoteCall,
            'This call has read outside content, so Buddy asks before '
            'running this tool.',
          );
          expect(
            l10n.mcpApprovalOpenNoteCall,
            'This call uses an MCP server, whose text can ask for a page. '
            'Opening a page can send parts of the call to that site.',
          );
          expect(l10n.mcpApprovalOutsideNote, startsWith('This chat '));
        } else {
          expect(l10n.mcpApprovalOutsideNoteCall, l10n.mcpApprovalOutsideNote);
          expect(l10n.mcpApprovalOpenNoteCall, l10n.mcpApprovalOpenNote);
        }
      });

      // CHAT-54.2 A: Free talk keeps one set of options for every Free talk
      // call (FREE-1 A), so its Skills sheet says a change there affects
      // every Free talk call, not "only this chat".
      testWidgets('the Skills sheet says what a change affects '
          '(${locale.languageCode})', (tester) async {
        // A model, so the bar opens its dropdown rather than the agent
        // picker.
        await tester.runAsync(() => _replyModel(db, tools: true));
        final (l10n, _) = await pumpCall(
          tester,
          level: CallLevel.free,
          state: callWith(freeTalk: true),
          locale: locale,
          freeTalkModel: 'test/reply',
        );
        final bar = find.byType(CapabilityBar);
        expect(bar, findsOneWidget);
        tester.widget<CapabilityBar>(bar).onTap!();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text(l10n.chatSkills).last);
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.text(l10n.chatSkillsHintFreeTalk), findsOneWidget);
        expect(find.text(l10n.chatSkillsHint), findsNothing);
        expect(
          l10n.chatSkillsHintFreeTalk,
          locale.languageCode == 'en'
              ? 'Each skill you turn on is sent with every turn of a Free '
                    "talk call, after the agent's instructions. An agent's "
                    'skills turn on when you pick it and sit beside your own; '
                    'changing them here changes every Free talk call, never '
                    'the agent.'
              : '你开启的每个技能都会随自由对话的每轮发言发送，放在智能体指令之后。'
                    '选择智能体时会开启它的技能，与你自己开启的技能并存；'
                    '在这里改动会影响之后的每次自由对话，不会改动智能体。',
        );
      });
    }

    // CHAT-57.4 A (owner, 2026-11-28): the warning under the agent's card,
    // that the agent needs tools the model can't use, follows the agent of
    // the dropdown it is in: Free talk's own, never Chat's.
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final own in [false, true]) {
        testWidgets(
          own
              ? "Free talk's own agent turning Web on, on a model without "
                    'tools, gets the warning (${locale.languageCode})'
              : "Chat's agent turning Web on gives Free talk with no agent "
                    'no warning (${locale.languageCode})',
          (tester) async {
            await tester.runAsync(() async {
              // Free talk's model can't use tools.
              await _replyModel(db);
              final agents = AgentRepo(db);
              for (final (id, name) in [
                ('researcher', 'Researcher'),
                ('talker', 'Talker'),
              ]) {
                await agents.upsert(
                  Agent(
                    id: id,
                    name: name,
                    surface: AgentSurface.chat,
                    settings: const AgentSettings(
                      tools: {AgentToolIds.web: true},
                    ),
                  ),
                );
              }
            });
            final (l10n, container) = await pumpCall(
              tester,
              level: CallLevel.free,
              state: callWith(freeTalk: true),
              locale: locale,
              freeTalkModel: 'test/reply',
            );
            if (own) {
              container
                  .read(callFreeTalkOptionsProvider.notifier)
                  .setAgent('talker');
            } else {
              container
                  .read(chatControllerProvider.notifier)
                  .setAgent('researcher');
            }
            await tester.pump(const Duration(milliseconds: 500));
            final bar = find.byType(CapabilityBar);
            expect(bar, findsOneWidget);
            tester.widget<CapabilityBar>(bar).onTap!();
            await tester.pump(const Duration(milliseconds: 500));
            await tester.pump(const Duration(milliseconds: 500));
            // The dropdown is open on Free talk's agent row.
            expect(find.text(l10n.chatSkills), findsWidgets);
            expect(
              find.text(l10n.agentNeedsToolsWarning('Researcher')),
              findsNothing,
            );
            expect(
              find.text(l10n.agentNeedsToolsWarning('Talker')),
              own ? findsOneWidget : findsNothing,
            );
            if (own) {
              expect(
                l10n.agentNeedsToolsWarning('Talker'),
                locale.languageCode == 'en'
                    ? "Talker needs tools; this model can't use them"
                    : 'Talker 需要工具，但当前模型无法使用',
              );
            }
          },
        );
      }
    }

    // CALL-53.3 A (owner, 2026-11-25): Call's canvas, Free talk's bar and
    // its options dropdown stay dark; every sheet the bar opens follows the
    // app's appearance, Select model included, as Choose agent, Skills, MCP
    // servers, Call's Options and History do.
    for (final dark in [false, true]) {
      testWidgets('Select model follows the app\'s appearance '
          '(${dark ? 'dark' : 'light'}); the bar and its dropdown stay '
          'dark', (tester) async {
        await tester.runAsync(() => _replyModel(db, tools: true));
        final app = dark ? AppTheme.dark() : AppTheme.light();
        await pumpCall(
          tester,
          level: CallLevel.free,
          state: callWith(freeTalk: true),
          theme: app,
          freeTalkModel: 'test/reply',
        );
        Brightness themeOf(Finder f) =>
            Theme.of(tester.element(f.first)).brightness;
        expect(themeOf(find.byType(ChatModelBar)), Brightness.dark);
        expect(themeOf(find.byType(ChatOptionsBar)), Brightness.dark);

        await tester.tap(find.byType(ScrollableModelBar));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump(const Duration(milliseconds: 500));
        final sheet = find.byType(ModelPickerSheet);
        expect(sheet, findsOneWidget);
        expect(themeOf(sheet), app.brightness);
        expect(
          Theme.of(tester.element(sheet)).colorScheme.surface,
          app.colorScheme.surface,
        );
        Navigator.of(tester.element(sheet)).pop();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));

        // The dropdown still drops down dark.
        tester.widget<CapabilityBar>(find.byType(CapabilityBar)).onTap!();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        expect(themeOf(find.byType(PanelTemperatureRow)), Brightness.dark);
      });
    }

    // REG-312 line 11: at launch the database gate reads the saved level
    // before the app draws, so the Call screen's first frame is the saved
    // level's: Free talk's bar, never the tutor's first.
    for (final saved in [CallLevel.free, CallLevel.advanced]) {
      testWidgets('at launch with ${saved.name} saved, the first frame of '
          'Call shows its bar', (tester) async {
        await tester.runAsync(
          () => SettingsRepo(db).setString('call.level', saved.name),
        );
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            attachmentStoreProvider.overrideWithValue(_StartupStore(db)),
            speechServiceProvider.overrideWithValue(IdleCallSpeech()),
            callProvider.overrideWith(() => _Call(const CallState())),
          ],
        );
        addTearDown(container.dispose);
        tester.view.physicalSize = const Size(900, 1400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: DatabaseGate(child: l10nHost(const CallScreen())),
          ),
        );
        // Until the gate opens, no Call screen; its first frame is checked.
        for (var i = 0; i < 50 && find.byType(CallScreen).evaluate().isEmpty;) {
          await tester.runAsync(() => pumpEventQueue(times: 5));
          await tester.pump();
          i++;
        }
        expect(find.byType(CallScreen), findsOneWidget);
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        bool tipsButton() =>
            findTooltip(l10n.callHintsShow).evaluate().isNotEmpty ||
            findTooltip(l10n.callHintsHide).evaluate().isNotEmpty;
        final free = saved == CallLevel.free;
        expect(
          find.byType(ChatOptionsBar),
          free ? findsOneWidget : findsNothing,
          reason: 'first frame',
        );
        expect(tipsButton(), !free, reason: 'first frame');
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.byType(ChatOptionsBar),
          free ? findsOneWidget : findsNothing,
        );
        expect(tipsButton(), !free);
      });
    }

    // CALL-50 line 4: Call's language and Free talk's own options are read
    // before the app draws too, so a Call screen opened at launch shows the
    // saved language in the tutor's title, and Free talk's saved options in
    // its bar, from its first frame. The call is the app's own.
    Future<AppLocalizations> launchCall(
      WidgetTester tester, {
      bool modelsLoaded = false,
    }) async {
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          attachmentStoreProvider.overrideWithValue(_StartupStore(db)),
          speechServiceProvider.overrideWithValue(IdleCallSpeech()),
        ],
      );
      addTearDown(container.dispose);
      // As when another screen loaded the model list before Call opens.
      if (modelsLoaded) {
        await tester.runAsync(
          () => container.read(providersControllerProvider.future),
        );
      }
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: DatabaseGate(child: l10nHost(const CallScreen())),
        ),
      );
      for (var i = 0; i < 50 && find.byType(CallScreen).evaluate().isEmpty;) {
        await tester.runAsync(() => pumpEventQueue(times: 5));
        await tester.pump();
        i++;
      }
      expect(find.byType(CallScreen), findsOneWidget);
      return AppLocalizations.of(tester.element(find.byType(CallScreen)));
    }

    Future<void> settleLaunch(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    testWidgets('at launch with Chinese saved, the first frame of a tutor '
        "Call's title names it", (tester) async {
      await tester.runAsync(
        () => SettingsRepo(db).setString('call.language', 'zh'),
      );
      final l10n = await launchCall(tester);
      expect(
        find.text(l10n.callLanguageChinese),
        findsOneWidget,
        reason: 'first frame',
      );
      expect(
        find.text(l10n.callLanguageEnglish),
        findsNothing,
        reason: 'first frame',
      );
      await settleLaunch(tester);
      expect(find.text(l10n.callLanguageChinese), findsOneWidget);
      expect(find.text(l10n.callLanguageEnglish), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    // The Tips setting lights or dims the tutor bar's bulb, so it is read
    // before the app draws too: with Tips off the bulb is never lit, not
    // even in the first frame.
    testWidgets('at launch with Tips off, the first frame of a tutor Call '
        'shows the bulb dimmed', (tester) async {
      await tester.runAsync(
        () => SettingsRepo(db).setBool('call.hints', false),
      );
      final l10n = await launchCall(tester);
      expect(
        findTooltip(l10n.callHintsShow),
        findsOneWidget,
        reason: 'first frame',
      );
      expect(
        findTooltip(l10n.callHintsHide),
        findsNothing,
        reason: 'first frame',
      );
      expect(find.byIcon(Icons.lightbulb), findsNothing, reason: 'first frame');
      await settleLaunch(tester);
      expect(findTooltip(l10n.callHintsShow), findsOneWidget);
      expect(findTooltip(l10n.callHintsHide), findsNothing);
      expect(find.byIcon(Icons.lightbulb_outline), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('at launch with Free talk options saved, the first frame of '
        "Call's Free talk bar shows them", (tester) async {
      await tester.runAsync(() async {
        final settings = SettingsRepo(db);
        await settings.setString('call.level', CallLevel.free.name);
        await settings.setString(
          'call.freeTalk.options',
          jsonEncode(
            CallFreeTalkOptionsNotifier.defaults
                .copyWith(
                  modelRef: 'p1/m1',
                  webEnabled: false,
                  keepContext: false,
                )
                .toJson(),
          ),
        );
      });
      await launchCall(tester);
      ChatOptions shown() =>
          tester.widget<ChatOptionsBar>(find.byType(ChatOptionsBar)).options;
      expect(shown().modelRef, 'p1/m1', reason: 'first frame');
      expect(shown().webEnabled, isFalse, reason: 'first frame');
      expect(shown().keepContext, isFalse, reason: 'first frame');
      await settleLaunch(tester);
      expect(shown().modelRef, 'p1/m1');
      expect(shown().webEnabled, isFalse);
      expect(shown().keepContext, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    // Free talk's model row picked a model when it was given none
    // (ChatModelBar) and saved it in Free talk's options. With the model
    // list already loaded as Call opened, it did so before the saved options
    // loaded, saving the defaults over the user's (CALL-50 line 4).
    Future<void> twoModels() async {
      await _replyModel(db);
      await ProviderRepo(db).upsertModel(
        const Model(
          id: 'talk',
          providerId: 'test',
          apiName: 'talk-model',
          displayName: 'Talk',
        ),
      );
    }

    Future<ChatOptions> savedFreeTalk(WidgetTester tester) async =>
        ChatOptions.fromJson(
          await tester.runAsync<String?>(
            () => SettingsRepo(db).getString('call.freeTalk.options'),
          ),
          fallback: CallFreeTalkOptionsNotifier.defaults,
        );

    // Free talk's model row's words; Call's error line; a sentence that
    // names a settings page.
    Finder modelRow(String label) => find.descendant(
      of: find.byType(ChatModelBar),
      matching: find.text(label),
    );
    Finder errorLine(String text) =>
        find.byWidgetPredicate((w) => w is LinkedText && w.text == text);
    Finder pathText(String text) =>
        find.byWidgetPredicate((w) => w is SettingsPathText && w.text == text);

    testWidgets('Free talk opened with the model list loaded keeps its saved '
        'options', (tester) async {
      await tester.runAsync(() async {
        await twoModels();
        final settings = SettingsRepo(db);
        await settings.setString('call.level', CallLevel.free.name);
        await settings.setString(
          'call.freeTalk.options',
          jsonEncode(
            CallFreeTalkOptionsNotifier.defaults
                .copyWith(
                  modelRef: 'test/talk',
                  webEnabled: false,
                  keepContext: false,
                )
                .toJson(),
          ),
        );
      });
      await launchCall(tester, modelsLoaded: true);
      expect(find.text('Talk'), findsOneWidget, reason: 'first frame');
      await settleLaunch(tester);
      expect(find.text('Talk'), findsOneWidget);
      final saved = await savedFreeTalk(tester);
      expect(saved.modelRef, 'test/talk');
      expect(saved.webEnabled, isFalse);
      expect(saved.keepContext, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    // Owner, 2026-11-26: Free talk talks only with a model chosen for it.
    // With none, opened with the model list loaded and a reply model saved,
    // it follows neither, from the first frame, and saves none.
    testWidgets('Free talk with no model of its own, opened with the model '
        "list loaded, follows neither the reply model nor Chat's", (
      tester,
    ) async {
      await tester.runAsync(() async {
        await twoModels();
        final settings = SettingsRepo(db);
        await settings.setString('call.level', CallLevel.free.name);
        await settings.setString('call.replyModelRef', 'test/talk');
        await settings.setString(
          'call.freeTalk.options',
          jsonEncode(
            CallFreeTalkOptionsNotifier.defaults
                .copyWith(webEnabled: false)
                .toJson(),
          ),
        );
      });
      final l10n = await launchCall(tester, modelsLoaded: true);
      expect(modelRow(l10n.modelSelect), findsOneWidget, reason: 'first frame');
      expect(find.text('Talk'), findsNothing, reason: 'first frame');
      expect(
        find.text(l10n.toolErrorNoModel),
        findsOneWidget,
        reason: 'first frame',
      );
      await settleLaunch(tester);
      expect(modelRow(l10n.modelSelect), findsOneWidget);
      expect(find.text('Talk'), findsNothing);
      final saved = await savedFreeTalk(tester);
      expect(saved.modelRef, isNull);
      expect(saved.webEnabled, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    // Opened with no model anywhere, it says so as Chat does; models added
    // after, and a Chat model picked, are not followed, and nothing is
    // saved for it: its model row asks for one (owner, 2026-11-26; before,
    // it followed Chat's, and once saved the default it showed, 95a84596).
    testWidgets('Free talk opened with no model anywhere follows neither '
        'models added later nor a Chat model picked', (tester) async {
      await tester.runAsync(
        () => SettingsRepo(db).setString('call.level', CallLevel.free.name),
      );
      final l10n = await launchCall(tester);
      await settleLaunch(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(CallScreen)),
      );
      String shown() => tester
          .widget<Text>(
            find.descendant(
              of: find.byType(ChatModelBar),
              matching: find.byType(Text),
            ),
          )
          .data!;
      expect(shown(), l10n.appTitle, reason: 'no model yet');
      expect(find.text(l10n.chatNoProviderTitle), findsOneWidget);

      // Models are added, as in Settings → Providers & models.
      await tester.runAsync(twoModels);
      container.invalidate(providersControllerProvider);
      await settleLaunch(tester);
      expect(shown(), l10n.modelSelect);
      expect(find.text(l10n.toolErrorNoModel), findsOneWidget);
      expect(find.text(l10n.chatNoProviderTitle), findsNothing);
      expect(container.read(callFreeTalkOptionsProvider).modelRef, isNull);
      expect((await savedFreeTalk(tester)).modelRef, isNull);

      // A Chat model is picked.
      container.read(chatControllerProvider.notifier).setModel('test/talk');
      await settleLaunch(tester);
      expect(shown(), l10n.modelSelect);
      expect(
        tester
            .widget<ChatOptionsBar>(find.byType(ChatOptionsBar))
            .options
            .modelRef,
        isNull,
      );
      expect(find.text(l10n.toolErrorNoModel), findsOneWidget);
      expect(container.read(callFreeTalkOptionsProvider).modelRef, isNull);
      expect((await savedFreeTalk(tester)).modelRef, isNull);
      await tester.pumpWidget(const SizedBox());
    });

    // Owner, 2026-11-26: with no model chosen for it, Free talk says so as
    // Chat's empty chat does, where the conversation goes and in Chat's
    // look, and its top bar's model row picks nothing for it. With chat
    // models set up it asks for one to be chosen in the top bar; with none
    // it is Chat's own message and Providers & models button.

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final lang = locale.languageCode;
      testWidgets('Free talk with chat models but none chosen for it: Select '
          'model, and the conversation says to choose one ($lang)', (
        tester,
      ) async {
        await tester.runAsync(() => _replyModel(db));
        final (l10n, container) = await pumpCall(
          tester,
          level: CallLevel.free,
          state: const CallState(),
          locale: locale,
          // Chat's model and the reply model, neither followed.
          chatModel: 'test/reply',
        );
        await tester.runAsync(
          () => container
              .read(callReplyModelRefProvider.notifier)
              .set('test/reply'),
        );
        await tester.pump();
        expect(modelRow(l10n.modelSelect), findsOneWidget);
        expect(modelRow('Reply'), findsNothing);
        final message = find.text(l10n.toolErrorNoModel);
        expect(message, findsOneWidget);
        expect(
          l10n.toolErrorNoModel,
          lang == 'en'
              ? 'Choose a model in the top bar first.'
              : '请先在顶部栏选择一个模型。',
        );
        // Chat's look, in Call's dark colours.
        final icon = find.byIcon(AppIcons.settingsProviders);
        expect(icon, findsOneWidget);
        expect(tester.widget<Icon>(icon).size, 32);
        final theme = Theme.of(tester.element(message));
        expect(theme.brightness, Brightness.dark);
        expect(
          tester.widget<Text>(message).style?.fontSize,
          theme.textTheme.bodyLarge?.fontSize,
        );
        expect(tester.getCenter(message).dx, moreOrLessEquals(450, epsilon: 1));
        expect(find.text(l10n.callEmptyHint), findsNothing);
        expect(find.text(l10n.chatNoProviderTitle), findsNothing);
        expect(find.byType(ModelSetupButton), findsNothing);
        expect(errorLine(l10n.toolErrorNoModel), findsNothing);
        // Nothing is picked or saved for it.
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump();
        expect(container.read(callFreeTalkOptionsProvider).modelRef, isNull);
        expect((await savedFreeTalk(tester)).modelRef, isNull);

        // Chosen in the top bar: the call's empty hint, as ever.
        container
            .read(callFreeTalkOptionsProvider.notifier)
            .setModel('test/reply');
        await tester.pump();
        expect(modelRow('Reply'), findsOneWidget);
        expect(find.text(l10n.toolErrorNoModel), findsNothing);
        expect(find.text(l10n.callEmptyHint), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('Free talk with no model set up shows Chat\'s message and '
          'its Providers & models ($lang)', (tester) async {
        final (l10n, _) = await pumpCall(
          tester,
          level: CallLevel.free,
          state: const CallState(),
          locale: locale,
        );
        expect(modelRow(l10n.appTitle), findsOneWidget);
        final title = find.text(l10n.chatNoProviderTitle);
        expect(title, findsOneWidget);
        expect(pathText(l10n.chatNoProviderBody), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ModelSetupButton),
            matching: find.text(l10n.providerTitle),
          ),
          findsOneWidget,
        );
        expect(
          [l10n.chatNoProviderTitle, l10n.chatNoProviderBody],
          lang == 'en'
              ? [
                  'Add a provider and model to get started',
                  'Open Settings → Providers & models to connect one.',
                ]
              : ['先添加一个服务商和模型即可开始', '前往“设置 → 服务商与模型”进行连接。'],
        );
        final icon = find.byIcon(AppIcons.settingsProviders);
        expect(tester.widget<Icon>(icon).size, 32);
        expect(Theme.of(tester.element(title)).brightness, Brightness.dark);
        // Icon, title, text and button in Chat's order, top to bottom.
        final tops = [
          tester.getTopLeft(icon).dy,
          tester.getTopLeft(title).dy,
          tester.getTopLeft(pathText(l10n.chatNoProviderBody)).dy,
          tester.getTopLeft(find.byType(ModelSetupButton)).dy,
        ];
        expect(tops, orderedEquals([...tops]..sort()));
        expect(find.text(l10n.callEmptyHint), findsNothing);
        expect(find.text(l10n.toolErrorNoModel), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('a Free talk call from History with no model says why '
          'under the conversation ($lang)', (tester) async {
        final idle = CallState(
          freeTalk: true,
          turns: [
            CallTurn(
              id: 'u1',
              role: Role.user,
              text: 'What is new in town?',
              freeTalk: true,
            ),
          ],
        );
        final (l10n, _) = await pumpCall(
          tester,
          level: CallLevel.free,
          state: idle,
          locale: locale,
        );
        final line = errorLine(l10n.callErrorNoModelFreeTalk);
        expect(line, findsOneWidget);
        // Its Settings → Providers & models is the link that opens that
        // page (REG-312.1 A).
        expect(
          tester
              .widget<LinkedText>(line)
              .link!
              .textInside(l10n.callErrorNoModelFreeTalk),
          lang == 'en' ? 'Settings → Providers & models' : '设置 → 服务商与模型',
        );
        expect(find.text(l10n.chatNoProviderTitle), findsNothing);
        await tester.pumpWidget(const SizedBox());

        await tester.runAsync(() => _replyModel(db));
        await pumpCall(
          tester,
          level: CallLevel.free,
          state: idle,
          locale: locale,
        );
        expect(errorLine(l10n.toolErrorNoModel), findsOneWidget);
        expect(errorLine(l10n.callErrorNoModelFreeTalk), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    }

    // Free talk's bar is Chat's, drawn in Call's dark colours: text it
    // writes without a style of its own, as the model row's app name with
    // no chat model set up, is in the dark theme's ink, as Chat's is in the
    // app's, not the light app's dark ink on Call's black.
    testWidgets("Free talk's bar writes the app's name in Call's ink with no "
        'model set up', (tester) async {
      final (l10n, _) = await pumpCall(
        tester,
        level: CallLevel.free,
        state: const CallState(),
        theme: AppTheme.light(),
      );
      final name = modelRow(l10n.appTitle);
      expect(name, findsOneWidget);
      expect(tester.widget<Text>(name).style, isNull);
      expect(
        DefaultTextStyle.of(tester.element(name)).style.color,
        AppTheme.dark().textTheme.bodyMedium!.color,
      );
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Free talk with a model chosen for it shows neither', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await _replyModel(db);
        await SettingsRepo(db).setString(
          'call.freeTalk.options',
          jsonEncode(
            CallFreeTalkOptionsNotifier.defaults
                .copyWith(modelRef: 'test/reply')
                .toJson(),
          ),
        );
      });
      final (l10n, _) = await pumpCall(
        tester,
        level: CallLevel.free,
        state: const CallState(),
      );
      expect(modelRow('Reply'), findsOneWidget);
      expect(find.text(l10n.callEmptyHint), findsOneWidget);
      expect(find.text(l10n.toolErrorNoModel), findsNothing);
      expect(find.text(l10n.chatNoProviderTitle), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    // REG-312.2 A (owner, 2026-11-25): a call with no turns takes its kind
    // from the level until it is live, so a Free talk call shows its own bar
    // while it starts, whatever kind the last call was.
    testWidgets('while a Free talk call starts, its own bar shows', (
      tester,
    ) async {
      final (l10n, _) = await pumpCall(
        tester,
        level: CallLevel.free,
        state: const CallState(starting: true),
      );
      expect(find.byType(ChatOptionsBar), findsOneWidget);
      expect(find.byType(ChatModelBar), findsOneWidget);
      expect(findTooltip(l10n.callHintsShow), findsNothing);
      expect(findTooltip(l10n.callHintsHide), findsNothing);
      await tester.pumpWidget(const SizedBox());
      // And a tutor call starting after a Free talk one shows the tutor's.
      await pumpCall(
        tester,
        level: CallLevel.intermediate,
        state: const CallState(starting: true, freeTalk: true),
      );
      expect(find.byType(ChatOptionsBar), findsNothing);
      expect(
        findTooltip(l10n.callHintsShow).evaluate().length +
            findTooltip(l10n.callHintsHide).evaluate().length,
        1,
      );
    });

    testWidgets('Options → Models is greyed at Free talk, with why', (
      tester,
    ) async {
      for (final (level, free) in [
        (CallLevel.free, true),
        (CallLevel.advanced, false),
      ]) {
        final (l10n, _) = await pumpCall(
          tester,
          level: level,
          state: CallState(freeTalk: free),
        );
        await tester.tap(find.text(l10n.chatOptions));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        final reply = find.ancestor(
          of: find.text(l10n.callReplyModel),
          matching: find.byType(ListTile),
        );
        final grammar = find.ancestor(
          of: find.text(l10n.callGrammarModel),
          matching: find.byType(ListTile),
        );
        final pron = find.ancestor(
          of: find.text(l10n.callPronModel),
          matching: find.byType(ListTile),
        );
        for (final tile in [reply, grammar, pron]) {
          expect(
            tester.widget<ListTile>(tile).enabled,
            !free,
            reason: '$level',
          );
        }
        expect(
          find.text(l10n.callModelsFreeTalk),
          free ? findsOneWidget : findsNothing,
        );
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('History marks a Free talk call with its own icon', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final repo = CallRepo(db);
        await repo.saveSession(
          sessionId: 'free',
          language: 'en',
          turns: const [
            CallTurn(
              id: 'free-u',
              role: Role.user,
              text: 'What is new in town?',
              freeTalk: true,
            ),
          ],
        );
        await repo.saveSession(
          sessionId: 'tutor',
          language: 'en',
          turns: const [
            CallTurn(id: 'tutor-u', role: Role.user, text: 'I like tea'),
          ],
        );
      });
      final (l10n, _) = await pumpCall(
        tester,
        level: CallLevel.intermediate,
        state: const CallState(),
      );
      await tester.tap(findTooltip(l10n.chatHistory));
      await tester.pump(const Duration(milliseconds: 500));
      await tester.runAsync(() => pumpEventQueue(times: 30));
      await tester.pump(const Duration(milliseconds: 500));
      Finder rowIcon(String id, IconData icon) => find.descendant(
        of: find.byKey(ValueKey('call-history-row:$id')),
        matching: find.byIcon(icon),
      );
      expect(rowIcon('free', AppIcons.callFreeTalk), findsOneWidget);
      expect(rowIcon('tutor', AppIcons.callFreeTalk), findsNothing);
      expect(
        rowIcon('tutor', Icons.record_voice_over_outlined),
        findsOneWidget,
      );
    });

    for (final locale in ['en', 'zh']) {
      testWidgets('the Level tab offers Free talk and saves it ($locale)', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(600, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            speechServiceProvider.overrideWithValue(IdleCallSpeech()),
            callProvider.overrideWith(() => _Call(const CallState())),
          ],
        );
        addTearDown(container.dispose);
        final l10n = await AppLocalizations.delegate.load(Locale(locale));
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const CallScreen(),
            locale: Locale(locale),
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text(l10n.chatOptions));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.text(l10n.callLevel));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pump(const Duration(milliseconds: 500));

        expect(find.text(l10n.callLevelFreeTitle), findsOneWidget);
        expect(find.text(l10n.callLevelFree), findsOneWidget);
        expect(l10n.callLevelFreeTitle, locale == 'zh' ? '自由对话' : 'Free talk');
        await tester.tap(find.text(l10n.callLevelFreeTitle));
        await tester.pump();
        await tester.runAsync(() => pumpEventQueue(times: 20));
        await tester.pump();

        expect(container.read(callLevelProvider), CallLevel.free);
        expect(container.read(callProvider).freeTalk, isTrue);
        expect(
          await tester.runAsync(() => SettingsRepo(db).getString('call.level')),
          'free',
        );
        // Its row now carries the tick.
        final row = find.ancestor(
          of: find.text(l10n.callLevelFreeTitle),
          matching: find.byType(ListTile),
        );
        expect(tester.widget<ListTile>(row).selected, isTrue);
      });
    }
  });
}

/// A call whose state the test sets; it starts, resumes and mutes nothing.
/// The attachment store the database gate recounts at launch, idle.
class _StartupStore extends AttachmentStore {
  _StartupStore(super.db);
  @override
  Future<int> recountReferences() async => 0;
}

class _Call extends CallController {
  _Call(this.initial);
  final CallState initial;
  @override
  CallState build() => initial;
  @override
  Future<void> start({String language = 'en'}) async {}
  @override
  void resume() {}
  @override
  void pause({bool hidden = false}) {}
  @override
  void requestHints() {}
}

class _FixedLevel extends CallLevelNotifier {
  _FixedLevel(this.level);
  final CallLevel level;
  @override
  CallLevel build() => level;
}

class _ReplyP1 extends CallReplyModelRefNotifier {
  @override
  String? build() => 'p1/m1';
}

/// Keys in memory, for the provider and the search engine.
class _Keys implements SecureKeyStore {
  final _keys = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      _keys[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => _keys[keyRef];
  @override
  Future<void> delete(String keyRef) async => _keys.remove(keyRef);
  @override
  Future<bool> has(String keyRef) async => _keys.containsKey(keyRef);
}

/// A model that, offered web search, says its tone and searches first, then
/// answers from what it found with a source number and its tone again, in
/// pieces; offered no tools, it answers at once.
class _SearchingModel extends APIClient {
  final requests = <LlmRequest>[];
  var _searched = false;

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    requests.add(request);
    if (request.tools.isEmpty) {
      yield const TextDelta('[tone: calm]\nI cannot look that up right now.');
      yield const StreamDone(FinishReason.stop);
      return;
    }
    if (!_searched) {
      _searched = true;
      yield const TextDelta('[tone: calm]\n');
      yield const ToolCallStart('call_1', 'web_search');
      yield const ToolCallArgsDelta('call_1', '{"query":"town news today"}');
      yield const ToolCallEnd('call_1');
      yield const StreamDone(FinishReason.toolCalls);
      return;
    }
    for (final piece in const [
      '[tone: wa',
      'rm]\nThe council approved the new park [',
      '1]. Work starts',
      ' in spring.',
    ]) {
      yield TextDelta(piece);
      await Future<void>.delayed(Duration.zero);
    }
    yield const StreamDone(FinishReason.stop);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// A search engine with canned results, which notes each query with the
/// call's phase at that moment.
class _FakeSearch implements SearchBackend {
  _FakeSearch(this.log);
  final List<String> log;
  CallPhase Function()? phase;
  final queries = <String>[];
  @override
  String get id => 'tavily';
  @override
  String get label => 'Tavily';
  @override
  bool get requiresKey => true;
  @override
  String get defaultEndpoint => 'https://api.tavily.com/search';
  @override
  Future<SearchResponse> search(
    SearchQuery query, {
    required String apiKey,
    String? baseUrlOverride,
    CancelToken? cancelToken,
  }) async {
    queries.add(query.query);
    log.add('search ${query.query} (${phase?.call().name})');
    return SearchResponse(
      results: [
        SearchResult(
          title: 'r:${query.query}',
          url: 'https://news.example/${query.hashCode}',
          snippet: 'The council approved the new park on Monday.',
        ),
      ],
    );
  }
}

/// Call's speech, noting each sentence the voice is given.
class _RecordingSpeech extends TestSpeech {
  _RecordingSpeech(super.db, this.log);
  final List<String> log;
  String? instruct;

  @override
  Stream<TtsEvent> speakCallStream(
    Stream<String> sentences, {
    String? languageHint,
    String? instruct,
  }) {
    this.instruct = instruct;
    final events = StreamController<TtsEvent>();
    var started = false;
    final input = sentences.listen((sentence) {
      log.add('speak $sentence');
      if (!started) {
        started = true;
        events.add(const TtsStarted());
      }
    }, onDone: events.close);
    events.onCancel = input.cancel;
    return events.stream;
  }
}

/// A call on the real [LlmService], its tool loop and [SearchService], with
/// a scripted model and search engine.
class _SearchingCall {
  _SearchingCall._(this.db, this.log, this.speech, this.adapter, this.backend);

  final AppDatabase db;
  final List<String> log;
  final _RecordingSpeech speech;
  final _SearchingModel adapter;
  final _FakeSearch backend;
  late final ProviderContainer container;

  CallController get ctl => container.read(callProvider.notifier);
  CallState get state => container.read(callProvider);

  static Future<_SearchingCall> open({bool searchKey = true}) async {
    final db = AppDatabase(NativeDatabase.memory());
    final log = <String>[];
    final keys = _Keys();
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.invalid/v1',
        keyRef: 'p1.key',
      ),
    );
    await providers.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model-x',
        displayName: 'X',
        caps: ModelCapabilities(tools: true),
      ),
    );
    await keys.write('p1.key', 'sk-test');
    await _chooseFreeTalkModel(db, 'p1/m1');
    final searchConfig = SearchConfigRepo(SettingsRepo(db), keys);
    if (searchKey) await searchConfig.addKey('tavily', 'tvly-test');
    final adapter = _SearchingModel();
    final backend = _FakeSearch(log);
    final service = LlmService(
      adapters: {ProviderKind.openAiCompatible: adapter},
      providers: providers,
      keys: keys,
      attachments: AttachmentStore(db),
      search: SearchService(
        backends: {'tavily': backend},
        config: searchConfig,
      ),
    );
    final run = _SearchingCall._(
      db,
      log,
      _RecordingSpeech(db, log),
      adapter,
      backend,
    );
    run.container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        callRepoProvider.overrideWithValue(CallRepo(db)),
        audioSourceProvider.overrideWithValue(TestAudio()),
        speechServiceProvider.overrideWithValue(run.speech),
        llmServiceProvider.overrideWithValue(service),
        callReplyModelRefProvider.overrideWith(_ReplyP1.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
      ],
    );
    backend.phase = () => run.state.phase;
    return run;
  }

  /// Waits for the reply to finish streaming.
  Future<void> untilAnswered() async {
    for (var i = 0; i < 200; i++) {
      await pumpEventQueue();
      final last = state.turns.lastOrNull;
      if (last != null &&
          last.role == Role.assistant &&
          !last.opener &&
          !last.streaming &&
          last.text.isNotEmpty) {
        await pumpEventQueue();
        return;
      }
    }
    fail('the reply never finished: ${state.turns.map((t) => t.text)}');
  }

  Future<void> dispose() async {
    await ctl.stop();
    await pumpEventQueue();
    container.dispose();
    await speech.events.close();
    await db.close();
  }
}

/// A model that, offered page reading, reads a page first, then answers
/// from it; once per run.
class _ReadingModel extends APIClient {
  var _read = false;

  @override
  ProviderKind get kind => ProviderKind.openAiCompatible;

  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest request,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    if (!_read && request.tools.any((t) => t.name == 'web_fetch')) {
      _read = true;
      yield const TextDelta('[tone: calm]\n');
      yield const ToolCallStart('call_1', 'web_fetch');
      yield const ToolCallArgsDelta(
        'call_1',
        '{"url":"https://news.example/town"}',
      );
      yield const ToolCallEnd('call_1');
      yield const StreamDone(FinishReason.toolCalls);
      return;
    }
    yield const TextDelta('[tone: calm]\nThe park opens in spring.');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  Future<ProviderProbeResult> probe(
    ProviderCredentials creds, {
    CancelToken? cancelToken,
  }) async => const ProviderProbeResult(ok: true);
}

/// Page reading without the network: notes each page asked for.
class _FakeFetch implements BuddyTool {
  final urls = <String>[];
  @override
  String get name => 'web_fetch';
  @override
  ToolNetwork get network => ToolNetwork.openWeb;
  @override
  ToolSpec spec(ToolContext ctx) => const ToolSpec(
    name: 'web_fetch',
    description: 'Read a web page.',
    parameters: {
      'type': 'object',
      'properties': {
        'url': {'type': 'string'},
      },
      'required': ['url'],
    },
  );
  @override
  Future<ToolResult> run(Map<String, dynamic> input, ToolContext ctx) async {
    urls.add('${input['url']}');
    return const ToolResult('The park opens in spring.');
  }
}

/// One run of Buddy on [db]: a call on the real [LlmService] and its tool
/// loop, with a model that reads a page and [_FakeFetch]. Every approval
/// card it shows is noted ([asked]) and denied at the end.
class _ReadingCall {
  _ReadingCall._(this.db, this.speech, this.fetch);

  final AppDatabase db;
  final _RecordingSpeech speech;
  final _FakeFetch fetch;
  late final ProviderContainer container;

  /// The tool each approval card asked about, in order.
  final asked = <String>[];

  CallController get ctl => container.read(callProvider.notifier);
  CallState get state => container.read(callProvider);

  static Future<_ReadingCall> open(AppDatabase db) async {
    final keys = _Keys();
    final providers = ProviderRepo(db);
    await providers.upsertProvider(
      const Provider(
        id: 'p1',
        name: 'Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.invalid/v1',
        keyRef: 'p1.key',
      ),
    );
    await providers.upsertModel(
      const Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'model-x',
        displayName: 'X',
        caps: ModelCapabilities(tools: true),
      ),
    );
    await keys.write('p1.key', 'sk-test');
    await _chooseFreeTalkModel(db, 'p1/m1');
    final fetch = _FakeFetch();
    final service = LlmService(
      adapters: {ProviderKind.openAiCompatible: _ReadingModel()},
      providers: providers,
      keys: keys,
      attachments: AttachmentStore(db),
      webFetch: fetch,
    );
    final run = _ReadingCall._(db, _RecordingSpeech(db, <String>[]), fetch);
    run.container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(SettingsRepo(db)),
        callRepoProvider.overrideWithValue(CallRepo(db)),
        audioSourceProvider.overrideWithValue(TestAudio()),
        speechServiceProvider.overrideWithValue(run.speech),
        llmServiceProvider.overrideWithValue(service),
        callReplyModelRefProvider.overrideWith(_ReplyP1.new),
        callGrammarModelRefProvider.overrideWith(GrammarRef.new),
      ],
    );
    run.container.listen(callProvider, (previous, next) {
      final request = next.approval?.request;
      if (request != null && previous?.approval?.request != request) {
        run.asked.add(request.toolName);
      }
    });
    return run;
  }

  /// Says [text] and waits for the reply to it to finish streaming.
  Future<void> say(String text) async {
    final before = state.turns.length;
    speech.events.add(SttFinal(text));
    for (var i = 0; i < 200; i++) {
      await pumpEventQueue();
      final last = state.turns.lastOrNull;
      if (state.turns.length >= before + 2 &&
          last != null &&
          last.role == Role.assistant &&
          !last.streaming &&
          last.text.isNotEmpty) {
        await pumpEventQueue();
        return;
      }
    }
    fail('the reply never finished: ${state.turns.map((t) => t.text)}');
  }

  var _disposed = false;

  /// Ends this run; the database stays, for the next.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    state.approval?.answer(ToolApprovalAnswer.deny);
    await ctl.stop();
    await pumpEventQueue();
    container.dispose();
    await speech.events.close();
  }
}
