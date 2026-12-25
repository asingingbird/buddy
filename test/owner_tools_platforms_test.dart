import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/convert/currency_info.dart';
import 'package:buddy/features/convert/unit_convert.dart';
import 'package:buddy/features/dictionary/widgets/youdao_result_card.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/weather/weather_controller.dart';
import 'package:buddy/features/weather/weather_location.dart';
import 'package:buddy/features/weather/weather_report.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/weather/tool_service_failure.dart';
import 'package:buddy/services/weather/weather_openmeteo.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/weather_reports.dart';

class _Weather extends OpenMeteoClient {
  _Weather() : super(Dio());
  bool fail = false;
  final places = <GeoCity>[];
  @override
  Future<WeatherReports?> fetchReports(
    GeoCity place, {
    LlmCancelToken? cancel,
  }) async {
    places.add(place);
    if (fail) throw const ToolServiceFailure('offline');
    return bothUnits(
      (unit) => WeatherReport(
        city: place.name,
        unit: unit,
        current: const CurrentWeather(temp: 20),
      ),
    );
  }
}

class _Llm implements LlmService {
  final started = Completer<void>();
  final stream = StreamController<LlmStreamEvent>();
  LlmCancelToken? token;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) {
    token = cancel;
    started.complete();
    return stream.stream;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('all remote mirror sources carry independently verified digests', () {
    final manifest =
        jsonDecode(File('tool/model_mirror/sources.json').readAsStringSync())
            as Map;
    for (final artifact in manifest['artifacts'] as List) {
      for (final file in (artifact as Map)['files'] as List) {
        if ((file as Map)['url'] != null) {
          expect(file['knownSha256'], matches(r'^[a-f0-9]{64}$'));
        }
      }
    }
  });
  test('all quick picks have persisted coordinate and country identity', () {
    expect(defaultCities.length, 16);
    for (final chip in defaultCities) {
      expect(chip.place, isNotNull, reason: chip.city);
      expect(chip.countryCode, isNotEmpty);
      final restored = CityChip.fromJson(chip.toJson())!;
      expect(restored.place!.lat, chip.place!.lat);
      expect(restored.place!.lon, chip.place!.lon);
    }
  });

  test(
    'Weather refresh retains report and retries exact failed place',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      final service = _Weather();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          openMeteoClientProvider.overrideWithValue(service),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await db.close();
      });
      const place = GeoCity(
        name: 'Mountain View',
        lat: 37.4,
        lon: -122.1,
        county: 'Santa Clara',
      );
      final controller = container.read(weatherControllerProvider.notifier);
      await controller.fetchAt(place);
      final report = container.read(weatherControllerProvider).report;
      service.fail = true;
      await controller.refresh();
      expect(container.read(weatherControllerProvider).report, same(report));
      service.fail = false;
      await controller.retry();
      expect(service.places.length, 3);
      expect(service.places.last, same(place));
      expect(
        container.read(weatherControllerProvider).phase,
        WeatherPhase.done,
      );
    },
  );

  test('Scribe Stop retains partial text and persists stopped state', () async {
    final db = AppDatabase(NativeDatabase.memory());
    final llm = _Llm();
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        llmServiceProvider.overrideWithValue(llm),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final controller = container.read(scribeControllerProvider.notifier);
    await pumpEventQueue();
    await container.read(scribeModelProvider.notifier).set('p/m');
    final id = container.read(scribeControllerProvider).entries.single.id;
    controller.setMode(id, ScribeMode.format);
    controller.setInput(id, 'my source');
    final running = controller.run(id);
    await llm.started.future;
    llm.stream.add(const TextDelta('partial output'));
    await pumpEventQueue();
    controller.stop(id);
    expect(llm.token!.isCancelled, isTrue);
    llm.stream.add(const TextDelta(' must be discarded'));
    await llm.stream.close();
    await running;
    await pumpEventQueue();
    final entry = container.read(scribeControllerProvider).entries.single;
    expect(entry.input, 'my source');
    expect(entry.output, 'partial output');
    expect(entry.phase, ScribePhase.stopped);
    final saved =
        jsonDecode(
              (await container
                  .read(settingsRepoProvider)
                  .getString('scribe.history'))!,
            )
            as List;
    final restored = ScribeEntry.fromJson(saved.single as Map<String, dynamic>);
    expect(restored.phase, ScribePhase.stopped);
    expect(restored.output, 'partial output');
  });

  testWidgets('AI word save stores its Markdown on the saved row', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const Scaffold(
          body: SaveWordStar(
            word: 'rareword',
            direction: 'en2zh',
            markdown: 'AI definition',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    final word = (await container.read(savedWordsRepoProvider).all()).single;
    expect(
      (jsonDecode(word.enrichment!) as Map)['aiMarkdown'],
      'AI definition',
    );
  });

  testWidgets('XC37 a re-star while the removal is written shows it saved', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    await container.read(savedWordsRepoProvider).add('word', 'en2zh');
    // No toast scope, so the Undo toast stays pending for the test to close.
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: l10nHost(
          const SaveWordStar(word: 'word', direction: 'en2zh'),
          scaffold: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(IconButton));
    await tester.pumpAndSettle();
    final toast = container
        .read(notificationServiceProvider.notifier)
        .pendingToast!;
    // Hold the database so the removal's delete waits, as a slow write does.
    final gate = Completer<void>();
    final holding = Completer<void>();
    final held = db.transaction(() async {
      await db.customSelect('SELECT 1').get();
      holding.complete();
      await gate.future;
    });
    await holding.future;
    toast.complete(ToastDismissReason.dismissed);
    await tester.pump();
    await tester.tap(find.byType(IconButton));
    await tester.pump();
    gate.complete();
    await held;
    await tester.pumpAndSettle();
    expect(
      await container.read(savedWordsRepoProvider).isSaved('word', 'en2zh'),
      isTrue,
    );
    expect(find.byIcon(AppIcons.starFilled), findsOneWidget);
  });

  test('China currencies: a flag each, names, and one search for all', () {
    // Taiwan used a globe instead of its flag; the bundled flag font has it.
    for (final code in chinaCurrencies) {
      final flag = currencyInfoOf(code).flag;
      expect(flag.runes.length, 2, reason: '$code has a two-letter flag');
      expect(
        flag.runes.every((r) => r >= 0x1F1E6 && r <= 0x1F1FF),
        isTrue,
        reason: '$code flag is made of regional indicators',
      );
    }
    expect(currencyInfoOf('TWD').flag, '🇹🇼');
    expect(currencyInfoOf('HKD').country, 'Hong Kong, China');
    expect(currencyInfoOf('MOP').country, 'Macao, China');
    expect(currencyInfoOf('TWD').country, 'Taiwan, China');
    expect(chinaCurrencies, {'CNY', 'HKD', 'MOP', 'TWD'});
  });

  test('currency names cover both languages and units stay ascending', () {
    expect(currencyInfoOf('USD').currencyNames.join(' '), contains('美元'));
    expect(currencyInfoOf('JPY').currencyNames.join(' '), contains('yen'));
    expect(currencyInfoOf('JPY').currencyNames.join(' '), contains('日元'));
    // The 168 currencies with a flag or a mark (owner,
    // 2026-11-26), not only the 40 with their own names.
    expect(currencyInfo.length, greaterThanOrEqualTo(160));
    for (final category in [
      UnitCategory.mass,
      UnitCategory.volume,
      UnitCategory.energy,
      UnitCategory.area,
    ]) {
      final values = UnitConverter.units[category]!
          .map((unit) => unit.toBase)
          .toList();
      expect(values, orderedEquals([...values]..sort()));
    }
  });

  test('Android opts out of backup and pulls cold-start files', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    expect(manifest, contains('android:allowBackup="false"'));
    expect(
      manifest,
      contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
    );
    expect(manifest, contains('application/octet-stream'));
    expect(manifest, contains('flutter_deeplinking_enabled'));
    final native = File(
      'android/app/src/main/kotlin/io/github/asingingbird/buddy/MainActivity.kt',
    ).readAsStringSync();
    expect(native, contains('getPendingFile'));
    // Open with's and Share's copies run on the inbox's copy thread
    // (`CopyThreads.incoming`, REG-247 line 25), not on the main thread.
    expect(native, contains('copies.incoming'));
    final types = File(
      'android/app/src/main/kotlin/io/github/asingingbird/buddy/IncomingFileType.kt',
    ).readAsStringSync();
    expect(types, contains('setOf("bs", "bbk", "json")'));
  });

  test('phones take every kind desktop opens; Share stays files only', () {
    const kinds = ['bbk', 'bs', 'json', 'md', 'markdown', 'txt'];
    final kotlin = File(
      'android/app/src/main/kotlin/io/github/asingingbird/buddy/IncomingFileType.kt',
    ).readAsStringSync();
    final swift = File('ios/Runner/SceneDelegate.swift').readAsStringSync();
    for (final kind in kinds) {
      expect(incomingFileKind('skill.$kind'), isNotNull, reason: kind);
      expect(kotlin, contains('"$kind"'), reason: kind);
      expect(swift, contains('"$kind"'), reason: kind);
    }
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();
    final filters = RegExp(
      r'<intent-filter>(.*?)</intent-filter>',
      dotAll: true,
    ).allMatches(manifest).map((match) => match[1]!);
    final view = filters.singleWhere((f) => f.contains('action.VIEW'));
    final send = filters.singleWhere((f) => f.contains('action.SEND'));
    for (final type in [
      'application/json',
      'text/markdown',
      'text/x-markdown',
    ]) {
      expect(view, contains('"$type"'));
      expect(send, contains('"$type"'));
    }
    expect(view, contains('"text/plain"'));
    // Apps share links and text snippets as text/plain.
    expect(send, isNot(contains('text/plain')));
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(plist, contains('<string>net.daringfireball.markdown</string>'));
    expect(plist, contains('<string>public.plain-text</string>'));
  });

  test('PLAT-22.3 computers list Buddy for skills and agents, never as the '
      'default app', () {
    // macOS takes the phone's registration: Buddy owns only its own kinds and
    // is an Alternate handler for Markdown, plain text and JSON.
    for (final path in ['ios/Runner/Info.plist', 'macos/Runner/Info.plist']) {
      final plist = File(path).readAsStringSync();
      final ranks = {
        for (final type in RegExp(
          r'<key>LSHandlerRank</key>\s*<string>(\w+)</string>\s*'
          r'<key>LSItemContentTypes</key>\s*<array>(.*?)</array>',
          dotAll: true,
        ).allMatches(plist))
          for (final uti in RegExp(
            r'<string>([^<]+)</string>',
          ).allMatches(type[2]!))
            uti[1]!: type[1]!,
      };
      expect(ranks, {
        'io.github.asingingbird.buddy.backup': 'Owner',
        // A Buddy share file: an agent, a skill or a server (owner,
        // 2026-11-21).
        'io.github.asingingbird.buddy.share': 'Owner',
        'net.daringfireball.markdown': 'Alternate',
        'public.plain-text': 'Alternate',
        'public.json': 'Alternate',
      }, reason: path);
      // Both import Markdown: older systems don't declare it themselves.
      final imported = plist.indexOf('<key>UTImportedTypeDeclarations</key>');
      expect(imported, isNonNegative, reason: path);
      expect(
        plist.substring(imported),
        contains('<string>net.daringfireball.markdown</string>'),
        reason: path,
      );
    }
    // Windows adds Buddy's ProgIDs to Open with and keeps the default app for
    // its own kinds.
    final windows = File('windows/register_file_types.ps1').readAsStringSync();
    Map<String, String> table(String name) => {
      for (final entry in RegExp(r"'(\.\w+)' = '([\w.]+)'").allMatches(
        RegExp(
          '\\\$$name = @\\{(.*?)\\}',
          dotAll: true,
        ).firstMatch(windows)![1]!,
      ))
        entry[1]!: entry[2]!,
    };
    expect(table('types'), {
      '.bbk': 'io.github.asingingbird.buddy.backup',
      // A Buddy share file: an agent, a skill or a server (owner,
      // 2026-11-21).
      '.bs': 'io.github.asingingbird.buddy.share',
    });
    expect(table('openWith'), {
      '.md': 'io.github.asingingbird.buddy.share',
      '.markdown': 'io.github.asingingbird.buddy.share',
      '.txt': 'io.github.asingingbird.buddy.share',
      '.json': 'io.github.asingingbird.buddy.share',
    });
    expect(windows, contains(r'"$RegistryRoot\$extension\OpenWithProgids"'));
    // A launcher's MimeType has no Alternate rank: GNOME opens a file with an
    // app that lists its exact type before the parent type's default, so
    // Linux lists only Buddy's own kinds.
    final desktop = File(
      'linux/runner/resources/io.github.asingingbird.buddy.desktop',
    ).readAsStringSync();
    expect(
      RegExp(r'^MimeType=(.*)$', multiLine: true).firstMatch(desktop)![1],
      'application/x-buddy-backup;application/x-buddy-share;',
    );
  });

  test('desktop forwarding retains the authoritative data-folder guard', () {
    final linux = File('linux/runner/my_application.cc').readAsStringSync();
    expect(linux, contains('G_APPLICATION_NON_UNIQUE'));
    expect(linux, contains('continuing without desktop uniqueness'));
    expect(linux, contains('g_application_command_line_get_is_remote'));
    final startup = File('lib/main.dart').readAsStringSync();
    expect(
      startup.indexOf('await instanceLock.acquire(directory)'),
      lessThan(startup.indexOf('await AppLog.init()')),
    );
    final lock = File('lib/app/instance_lock.dart').readAsStringSync();
    expect(lock, contains("fileName = 'instance.lock'"));
    expect(lock, contains('handle.lock(FileLock.exclusive)'));
    expect(linux, contains('gtk_window_present(existing)'));
    final windows = File('windows/runner/main.cpp').readAsStringSync();
    expect(windows, contains('CreateMutexW'));
    expect(windows, contains('SetForegroundWindow(existing)'));
  });

  // PLAT-44 line 1: dpkg-shlibdeps sees only linked libraries, never the
  // GStreamer plugins audioplayers' playbin loads at run time. WAV (on-device
  // voices, Call's turns, the default cloud format) is parsed by wavparse,
  // MP3 decoded by mpg123audiodec and played through autoaudiosink and
  // pulsesink, all in gstreamer1.0-plugins-good; plugins-base alone plays
  // nothing on a minimal install.
  test('the .deb depends on the GStreamer plugins every sound needs', () {
    final script = File('linux/packaging/build_deb.sh').readAsStringSync();
    final added = RegExp(
      r'^depends="\$depends, (.*)"$',
      multiLine: true,
    ).firstMatch(script)![1]!.split(', ');
    expect(
      added,
      containsAll(['gstreamer1.0-plugins-base', 'gstreamer1.0-plugins-good']),
    );
    expect(script, contains('#   gstreamer1.0-plugins-good '));
  });

  test(
    'CI uses glibc ceiling and enforces release secrets and locks',
    () async {
      final release = File('.github/workflows/release.yml').readAsStringSync();
      expect(release, contains('Check Linux glibc ceiling'));
      expect(release, contains('flutter pub get --enforce-lockfile'));
      expect(
        File('linux/packaging/build_apt_repo.sh').readAsStringSync(),
        contains('--passphrase-fd 3'),
      );
      expect(
        File('.github/workflows/docs.yml').readAsStringSync(),
        contains('--require-hashes'),
      );
      if (!Platform.isWindows) {
        for (final version in ['2.38', '2.39', '2.40']) {
          final result = await Process.run('bash', [
            'linux/packaging/check_glibc.sh',
            '--depends',
            'libc6 (>= $version)',
          ]);
          expect(result.exitCode, version == '2.40' ? 1 : 0);
        }
      }
    },
  );
}
