import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/saved_words_repo.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/pronunciation_critic.dart';
import 'package:buddy/features/dictionary/dictionary_controller.dart';
import 'package:buddy/features/dictionary/dictionary_entry.dart';
import 'package:buddy/features/dictionary/dictionary_screen.dart';
import 'package:buddy/features/dictionary/saved_words_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/dictionary/dictionary_cache.dart';
import 'package:buddy/services/dictionary/youdao_dictionary_service.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// CHK-8 step 2: a pronunciation clip that fails while it plays (the stream
/// breaks off after playback started) gets the feedback a clip that fails to
/// start gets: Lookup's and Saved words' notice; in Call the mic handed
/// back, then Lookup's notice (owner, 2026-11-27, CALL-54.2 A). The player
/// is stopped, so the next tap plays again.
///
/// The native players report such a failure on the player's event stream
/// after `play()` has returned; this double does the same. Buddy downloads
/// the recording itself and hands the player the local copy (PA-api-1).
class _Audio extends AudioplayersPlatformInterface {
  final _events = <String, StreamController<AudioEvent>>{};
  String? player;
  int resumed = 0;
  int stops = 0;

  /// What each clip was played from, and whether the player was told it is
  /// a local file.
  final sources = <(String, bool?)>[];

  /// The next source fails to open: an error event, and no `prepared`.
  bool failSource = false;

  /// The next clip is accepted, then fails as it starts: the error comes
  /// while `play()` is still returning.
  bool failOnStart = false;

  /// The stream breaks off mid-clip, as a native player reports it.
  void breakPlayback() => _events[player]!.addError(
    PlatformException(code: 'LinuxAudioError', message: 'stream broke off'),
  );

  void finishPlayback() => _events[player]!.add(
    const AudioEvent(eventType: AudioEventType.complete),
  );

  @override
  Future<void> create(String playerId) async {
    player = playerId;
    _events[playerId] = StreamController<AudioEvent>.broadcast();
  }

  @override
  Stream<AudioEvent> getEventStream(String playerId) =>
      _events[playerId]!.stream;

  @override
  Future<void> dispose(String playerId) async =>
      _events.remove(playerId)?.close();

  @override
  Future<void> setSourceUrl(
    String playerId,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    sources.add((url, isLocal));
    if (failSource) {
      failSource = false;
      _events[playerId]!.addError(
        PlatformException(code: 'LinuxAudioError', message: 'no network'),
      );
      return;
    }
    _events[playerId]!.add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> resume(String playerId) async {
    resumed++;
    if (failOnStart) {
      failOnStart = false;
      _events[playerId]!.addError(
        PlatformException(code: 'LinuxAudioError', message: 'cannot decode'),
      );
      // The reply to the start comes after the error.
      await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  Future<void> stop(String playerId) async => stops++;
  @override
  Future<void> pause(String playerId) async {}
  @override
  Future<void> release(String playerId) async {}
  @override
  Future<void> seek(String playerId, Duration position) async {}
  @override
  Future<void> setVolume(String playerId, double volume) async {}
  @override
  Future<void> setAudioContext(String playerId, AudioContext ctx) async {}
  @override
  Future<void> setBalance(String playerId, double balance) async {}
  @override
  Future<void> setPlaybackRate(String playerId, double rate) async {}
  @override
  Future<void> setPlayerMode(String playerId, PlayerMode mode) async {}
  @override
  Future<void> setReleaseMode(String playerId, ReleaseMode mode) async {}
  @override
  Future<void> setSourceBytes(
    String playerId,
    Uint8List bytes, {
    String? mimeType,
  }) async {}
  @override
  Future<int?> getDuration(String playerId) async => null;
  @override
  Future<int?> getCurrentPosition(String playerId) async => null;
  @override
  Future<void> emitLog(String playerId, String message) async {}
  @override
  Future<void> emitError(String playerId, String code, String message) async {}
}

class _GlobalAudio extends GlobalAudioplayersPlatformInterface {
  @override
  Future<void> init() async {}
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
}

const _entry = YoudaoEntry(
  word: 'harbour',
  direction: DictDirection.en2zh,
  definitions: ['n. 港口'],
  ipaUk: '/ˈhɑːbə/',
  ipaUs: '/ˈhɑːrbər/',
  audioUk: 'https://dict.youdao.com/dictvoice?audio=harbour&type=1',
  audioUs: 'https://dict.youdao.com/dictvoice?audio=harbour&type=2',
);

/// Youdao's recordings, "downloaded" to a path the fake player never reads.
class _Youdao extends YoudaoDictionaryService {
  _Youdao() : super(Dio());
  final downloads = <String>[];
  Object? fail;

  @override
  Future<File> downloadAudio(String url) async {
    downloads.add(url);
    if (fail case final error?) throw error;
    return File('/buddy-test/clip-${downloads.length}.mp3');
  }
}

class _Lookup extends DictionaryController {
  @override
  DictState build() {
    super.build();
    return const DictState(
      phase: DictPhase.done,
      word: 'harbour',
      source: DictSource.youdao,
      entry: _entry,
    );
  }
}

class _Cache extends DictionaryCache {
  _Cache(super.ref);
  @override
  Future<void> pruneExpired() async {}
  @override
  Future<YoudaoEntry?> get(String word, DictDirection dir) async => _entry;
}

/// A Call whose mic hold is generation 7, recording each hand-back.
class _Call extends CallController {
  final released = <int>[];
  @override
  CallState build() => const CallState();
  @override
  Future<int?> beginLocalPlayback() async => 7;
  @override
  void endLocalPlayback(int generation) => released.add(generation);
}

void main() {
  late _Audio audio;
  late _Youdao youdao;
  late AppDatabase db;
  final l10n = lookupAppLocalizations(const Locale('en'));

  setUp(() {
    audio = _Audio();
    AudioplayersPlatformInterface.instance = audio;
    GlobalAudioplayersPlatformInterface.instance = _GlobalAudio();
    youdao = _Youdao();
    db = AppDatabase(NativeDatabase.memory());
  });
  tearDown(() => db.close());

  /// Lets the player's platform calls and events run, frame by frame (a
  /// playing player redraws every frame, so it never settles).
  Future<void> drain(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
  }

  /// Leaves the screen, lets its toasts run out and its saved notices reach
  /// the database, whose writes finish on the real event loop.
  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 500));
    }
  }

  Future<ProviderContainer> open(
    WidgetTester tester,
    Widget screen, {
    List<Override> overrides = const [],
  }) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        youdaoDictionaryServiceProvider.overrideWithValue(youdao),
        ...overrides,
      ],
    );
    addTearDown(c.dispose);
    await tester.runAsync(() async {
      c.read(notificationServiceProvider);
      await pumpEventQueue();
    });
    await tester.pumpWidget(l10nProviderHost(c, screen));
    for (var i = 0; i < 100 && find.text('harbour').evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pump();
    return c;
  }

  List<String> notices(ProviderContainer c) => [
    for (final n in c.read(notificationServiceProvider)) n.message,
  ];

  Future<ProviderContainer> openLookup(WidgetTester tester) => open(
    tester,
    const DictionaryScreen(),
    overrides: [dictionaryControllerProvider.overrideWith(_Lookup.new)],
  );

  Future<ProviderContainer> openSaved(WidgetTester tester) async {
    await tester.runAsync(() async {
      final c = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await c
          .read(settingsRepoProvider)
          .setBool('dictionary.savedWords.cardView', true);
      await c
          .read(savedWordsRepoProvider)
          .upsert(SavedWord('harbour', 'en2zh', DateTime(2026, 11, 26)));
      c.dispose();
    });
    return open(
      tester,
      const SavedWordsScreen(),
      overrides: [dictionaryCacheProvider.overrideWith(_Cache.new)],
    );
  }

  final speaker = find.byIcon(AppIcons.readAloud);

  for (final (name, openScreen) in [
    ('Lookup', openLookup),
    ('Saved words', openSaved),
  ]) {
    testWidgets('$name: a clip that breaks off while it plays gives the '
        'notice a clip that cannot start gives, and plays again', (
      tester,
    ) async {
      final c = await openScreen(tester);
      try {
        expect(speaker, findsNWidgets(2));

        await tester.tap(speaker.first);
        await drain(tester);
        expect(audio.resumed, 1, reason: 'the clip started');
        expect(notices(c), isEmpty);
        // Buddy fetched the recording; the player was given its copy.
        expect(youdao.downloads, [_entry.audioUk]);
        expect(audio.sources, [('/buddy-test/clip-1.mp3', true)]);
        final stopsWhilePlaying = audio.stops;

        audio.breakPlayback();
        await drain(tester);
        expect(notices(c), [l10n.toolsDictionaryAudioFailed]);
        expect(find.text(l10n.toolsDictionaryAudioFailed), findsOneWidget);
        expect(
          audio.stops,
          greaterThan(stopsWhilePlaying),
          reason: 'the broken clip is stopped, so nothing is left playing',
        );

        // The control is idle again: the next tap plays from the start.
        await tester.tap(speaker.last);
        await drain(tester);
        expect(audio.resumed, 2);
        expect(notices(c), hasLength(1));
      } finally {
        await leave(tester);
      }
    });
  }

  // A recording the user's proxy couldn't fetch names the proxy, not the
  // connection; any other failure keeps its sentence (owner, 2026-11-27,
  // SET-51.7 A).
  for (final (name, openScreen) in [
    ('Lookup', openLookup),
    ('Saved words', openSaved),
  ]) {
    testWidgets('$name: a recording the proxy couldn\'t fetch names the '
        'proxy', (tester) async {
      final c = await openScreen(tester);
      try {
        youdao.fail = DioException.connectionError(
          requestOptions: RequestOptions(path: _entry.audioUk!),
          reason: 'proxy',
          error: ProxyException(ProxyFailureKind.unreachable, '127.0.0.1:7890'),
        );
        await tester.tap(speaker.first);
        await drain(tester);
        expect(audio.sources, isEmpty);
        final proxied = l10n.proxyErrorRemedy(
          l10n.proxyProblemUnreachable('127.0.0.1:7890'),
        );
        expect(notices(c), [proxied]);
        expect(
          c.read(notificationServiceProvider).single.summary,
          l10n.proxyErrorShort,
        );

        youdao.fail = const FormatException('not a recording');
        await tester.tap(speaker.last);
        await drain(tester);
        expect(notices(c), [l10n.toolsDictionaryAudioFailed, proxied]);
      } finally {
        await leave(tester);
      }
    });
  }

  testWidgets('Lookup: a clip that cannot start gives its notice once', (
    tester,
  ) async {
    final c = await openLookup(tester);
    try {
      audio.failSource = true;
      await tester.tap(speaker.first);
      await drain(tester);
      expect(audio.resumed, 0);
      expect(notices(c), [l10n.toolsDictionaryAudioFailed]);
    } finally {
      await leave(tester);
    }
  });

  testWidgets('Lookup: a recording that cannot be downloaded gives the '
      'notice once, and nothing plays', (tester) async {
    final c = await openLookup(tester);
    try {
      youdao.fail = DioException.connectionError(
        requestOptions: RequestOptions(path: _entry.audioUs!),
        reason: 'no network',
      );
      await tester.tap(speaker.last);
      await drain(tester);
      expect(youdao.downloads, [_entry.audioUs]);
      expect(audio.sources, isEmpty);
      expect(notices(c), [l10n.toolsDictionaryAudioFailed]);
    } finally {
      await leave(tester);
    }
  });

  testWidgets('Lookup: a clip that fails as it starts gives its notice once, '
      'though play() returned', (tester) async {
    final c = await openLookup(tester);
    try {
      audio.failOnStart = true;
      await tester.tap(speaker.first);
      await drain(tester);
      expect(audio.resumed, 1);
      expect(notices(c), [l10n.toolsDictionaryAudioFailed]);
    } finally {
      await leave(tester);
    }
  });

  testWidgets('Lookup: a failure reported after the clip played out gives '
      'no notice', (tester) async {
    final c = await openLookup(tester);
    try {
      await tester.tap(speaker.first);
      await drain(tester);
      audio.finishPlayback();
      await drain(tester);
      audio.breakPlayback();
      await drain(tester);
      expect(notices(c), isEmpty);
    } finally {
      await leave(tester);
    }
  });

  /// Call's pronunciation panel for a turn whose note names "harbour", open,
  /// in [locale]; [released] is what the mic hand-backs were when the first
  /// notice came.
  Future<({ProviderContainer c, _Call call, List<int>? Function() released})>
  openCall(WidgetTester tester, {Locale locale = const Locale('en')}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late _Call call;
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        youdaoDictionaryServiceProvider.overrideWithValue(youdao),
        callProvider.overrideWith(() => call = _Call()),
      ],
    );
    addTearDown(c.dispose);
    List<int>? releasedAtNotice;
    c.listen(notificationServiceProvider, (_, next) {
      if (next.isNotEmpty) releasedAtNotice ??= [...call.released];
    });
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const SingleChildScrollView(
          child: CallBubble(
            turn: CallTurn(
              id: 'u1',
              role: Role.user,
              text: 'I visit the harbour',
              pronCritique: PronCritique(
                words: [
                  PronWordNote(
                    word: 'harbour',
                    issue: PronIssue.unclear,
                    detail: 'The vowel was swallowed.',
                    how: '',
                  ),
                ],
                overall: 'Clear overall.',
              ),
            ),
          ),
        ),
        locale: locale,
        scaffold: true,
      ),
    );
    await tester.pump();
    final words = lookupAppLocalizations(locale);
    await tester.tap(find.text(words.callPronunciation));
    await tester.pump();
    return (c: c, call: call, released: () => releasedAtNotice);
  }

  // CALL-54.2 A (owner, 2026-11-27): a US or UK recording that can't play
  // gives the mic back, then Lookup's notice, as Read beside it does.
  testWidgets('Call: a word clip that breaks off while it plays gives the mic '
      "back, then Lookup's notice, and plays again", (tester) async {
    final (:c, :call, :released) = await openCall(tester);
    try {
      await tester.tap(find.text(l10n.callPronHearUs));
      await drain(tester);
      expect(audio.resumed, 1, reason: 'the clip started');
      expect(youdao.downloads, [
        YoudaoDictionaryService.audioUrl('harbour', us: true),
      ]);
      expect(audio.sources, [('/buddy-test/clip-1.mp3', true)]);
      expect(call.released, isEmpty, reason: 'the mic stays shut meanwhile');
      expect(notices(c), isEmpty);

      audio.breakPlayback();
      await drain(tester);
      expect(call.released, [7], reason: 'the mic is handed back');
      expect(notices(c), [l10n.toolsDictionaryAudioFailed]);
      expect(released(), [7], reason: 'the mic was handed back first');

      // The next tap holds the mic and plays again; this one plays out.
      await tester.tap(find.text(l10n.callPronHearUs));
      await drain(tester);
      expect(audio.resumed, 2);
      audio.finishPlayback();
      await drain(tester);
      expect(call.released, [7, 7]);
      expect(notices(c), hasLength(1), reason: 'one played out');
    } finally {
      await leave(tester);
    }
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('Call: a recording that cannot be downloaded gives the mic '
        "back and Lookup's notice (${locale.languageCode})", (tester) async {
      final words = lookupAppLocalizations(locale);
      final (:c, :call, :released) = await openCall(tester, locale: locale);
      try {
        youdao.fail = DioException.connectionError(
          requestOptions: RequestOptions(path: _entry.audioUk!),
          reason: 'no network',
        );
        await tester.tap(find.text(words.callPronHearUk));
        await drain(tester);
        expect(youdao.downloads, [
          YoudaoDictionaryService.audioUrl('harbour', us: false),
        ]);
        expect(audio.sources, isEmpty, reason: 'nothing plays');
        expect(call.released, [7]);
        expect(released(), [7], reason: 'the mic was handed back first');
        expect(notices(c), [words.toolsDictionaryAudioFailed]);
      } finally {
        await leave(tester);
      }
    });
  }

  testWidgets('Call: a recording the proxy could not fetch names the proxy', (
    tester,
  ) async {
    final (:c, :call, released: _) = await openCall(tester);
    try {
      youdao.fail = DioException.connectionError(
        requestOptions: RequestOptions(path: _entry.audioUs!),
        reason: 'proxy',
        error: ProxyException(ProxyFailureKind.unreachable, '127.0.0.1:7890'),
      );
      await tester.tap(find.text(l10n.callPronHearUs));
      await drain(tester);
      expect(call.released, [7]);
      final notice = c.read(notificationServiceProvider).single;
      expect(
        notice.message,
        l10n.proxyErrorRemedy(l10n.proxyProblemUnreachable('127.0.0.1:7890')),
      );
      expect(notice.summary, l10n.proxyErrorShort);
    } finally {
      await leave(tester);
    }
  });
}
