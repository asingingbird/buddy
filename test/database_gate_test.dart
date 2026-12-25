import 'dart:async';
import 'dart:io';

import 'package:buddy/app/data_folder.dart';
import 'package:buddy/app/database_gate.dart';
import 'package:buddy/app/instance_lock.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/features/agents/workshop/workshop_layout.dart';
import 'package:buddy/features/call/call_free_talk.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:drift/isolate.dart' show DriftRemoteException;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart' show sqlite3;

class _UnwritableCache extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _UnwritableCache(this.support);
  final String support;
  int cacheCalls = 0;
  @override
  Future<String?> getApplicationSupportPath() async => support;
  @override
  Future<String?> getApplicationCachePath() async {
    cacheCalls++;
    throw const FileSystemException('Cache unavailable');
  }
}

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async => '/test/buddy-support';
}

/// A platform whose data folder can't be found.
class _NoSupportPath extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  @override
  Future<String?> getApplicationSupportPath() async =>
      throw const FileSystemException('No support folder');
}

class _StartupStore extends AttachmentStore {
  _StartupStore(super.db);
  @override
  Future<int> recountReferences() async => 0;
}

/// Holds the read of [key] until [release] completes.
class _HeldRead extends SettingsRepo {
  _HeldRead(super.db, this.key);
  final String key;
  final release = Completer<void>();
  var reached = false;

  @override
  Future<bool?> getBool(String key) async {
    if (key == this.key) {
      reached = true;
      await release.future;
    }
    return super.getBool(key);
  }
}

void main() {
  setUp(() {
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths();
    addTearDown(() => PathProviderPlatform.instance = paths);
  });

  test(
    'database opens writable support without requiring writable cache',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'database-cache-failure-',
      );
      final paths = _UnwritableCache(root.path);
      PathProviderPlatform.instance = paths;
      final db = AppDatabase();
      try {
        await SettingsRepo(db).setString('history', 'kept');
        expect(await SettingsRepo(db).getString('history'), 'kept');
        expect(paths.cacheCalls, 0);
      } finally {
        await db.close();
        await root.delete(recursive: true);
      }
    },
  );

  testWidgets(
    'newer schema through background Drift keeps localized recovery cause',
    (tester) async {
      late Directory root;
      late File file;
      late AppDatabase db;
      Object? remoteError;
      final futureVersion = AppDatabase.currentSchemaVersion + 1;
      await tester.runAsync(() async {
        root = await Directory.systemTemp.createTemp('database-newer-');
        file = File('${root.path}/buddy.sqlite');
        final raw = sqlite3.open(file.path);
        raw.userVersion = futureVersion;
        raw.close();
        db = AppDatabase(NativeDatabase.createInBackground(file));
        try {
          await db.customSelect('SELECT 1').get();
        } on Object catch (error) {
          remoteError = error;
        }
      });
      expect(remoteError, isNotNull);
      expect(remoteError, isA<DriftRemoteException>());
      var cause = remoteError!;
      while (cause is DriftRemoteException) {
        cause = cause.remoteCause;
      }
      expect(cause, isA<DatabaseTooNewException>());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            databaseReadyProvider.overrideWith(
              (ref) async => throw remoteError!,
            ),
          ],
          child: const DatabaseGate(
            child: MaterialApp(home: Text('normal UI')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              widget.data ==
                  'This data was made by a newer version of Buddy. Open it with that version or a newer one.',
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is SelectableText &&
              (widget.data?.startsWith('Database schema') ?? false),
        ),
        findsNothing,
      );
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await db.close();
        final preserved = sqlite3.open(file.path);
        expect(preserved.userVersion, futureVersion);
        preserved.close();
        await root.delete(recursive: true);
      });
    },
  );
  testWidgets('loads appearance before the first normal app build', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final settings = SettingsRepo(db);
    await settings.setString('ui.themeMode', 'dark');
    await settings.setDouble('ui.textSize', 18);
    // The Workshop's remembered layout too, so its first frame has it
    // (owner request 25, 2026-11-16).
    await settings.setBool(WorkshopUnifiedViewNotifier.key, true);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_StartupStore(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final appearances = <(ThemeMode, double, bool)>[];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: DatabaseGate(
          child: Consumer(
            builder: (context, ref, child) {
              appearances.add((
                ref.watch(uiThemeModeProvider),
                ref.watch(uiTextSizeProvider),
                ref.watch(workshopUnifiedViewProvider),
              ));
              return const MaterialApp(home: SizedBox());
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(appearances, isNotEmpty);
    expect(appearances, everyElement((ThemeMode.dark, 18.0, true)));
  });
  // REG-312 line 11: Call's level decides its top bar (Free talk's or the
  // tutor's), so it is read before the app's first frame too.
  testWidgets('loads the Call level before the first normal app build', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      final settings = SettingsRepo(db);
      await settings.setString('call.level', 'free');
      await settings.setString('call.tutorLevel', 'advanced');
    });
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_StartupStore(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final levels = <(CallLevel, CallLevel)>[];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: DatabaseGate(
          child: Consumer(
            builder: (context, ref, child) {
              levels.add((
                ref.watch(callLevelProvider),
                ref.read(callLevelProvider.notifier).tutorLevel,
              ));
              return const MaterialApp(home: SizedBox());
            },
          ),
        ),
      ),
    );
    for (var i = 0; i < 50 && levels.isEmpty; i++) {
      await tester.runAsync(() => pumpEventQueue(times: 5));
      await tester.pump();
    }
    expect(levels, isNotEmpty);
    expect(levels, everyElement((CallLevel.free, CallLevel.advanced)));
  });
  // CALL-50 line 4: Call's language names its tutor bar, and Free talk's
  // options fill its bar, its model among them, so they are read before the
  // first frame too. Free talk follows no other model (owner, 2026-11-26).
  testWidgets("loads Call's language and Free talk's options before the "
      'first normal app build', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() async {
      final settings = SettingsRepo(db);
      await settings.setString('call.language', 'zh');
      await settings.setString(
        'call.freeTalk.options',
        '{"modelRef": "p1/m1", "webEnabled": false}',
      );
    });
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_StartupStore(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final seen = <(String, String?, bool)>[];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: DatabaseGate(
          child: Consumer(
            builder: (context, ref, child) {
              final options = ref.watch(callFreeTalkOptionsProvider);
              seen.add((
                ref.watch(callLanguageProvider),
                options.modelRef,
                options.webEnabled,
              ));
              return const MaterialApp(home: SizedBox());
            },
          ),
        ),
      ),
    );
    for (var i = 0; i < 50 && seen.isEmpty; i++) {
      await tester.runAsync(() => pumpEventQueue(times: 5));
      await tester.pump();
    }
    await tester.runAsync(() => pumpEventQueue(times: 20));
    await tester.pump();
    expect(seen, isNotEmpty);
    expect(seen, everyElement(('zh', 'p1/m1', false)));
  });
  // Call's Tips setting lights or dims the tutor bar's bulb, so it is read
  // before the first frame too: the app waits for it, even when it is the
  // last launch read to finish.
  testWidgets("loads Call's Tips setting before the first normal app build", (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    await tester.runAsync(() => SettingsRepo(db).setBool('call.hints', false));
    final settings = _HeldRead(db, 'call.hints');
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        settingsRepoProvider.overrideWithValue(settings),
        attachmentStoreProvider.overrideWithValue(_StartupStore(db)),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    final seen = <bool>[];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: DatabaseGate(
          child: Consumer(
            builder: (context, ref, child) {
              seen.add(ref.watch(callHintsProvider));
              return const MaterialApp(home: SizedBox());
            },
          ),
        ),
      ),
    );
    // Every other launch read finishes; Tips' is held.
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(() => pumpEventQueue(times: 5));
      await tester.pump();
    }
    expect(settings.reached, isTrue);
    expect(seen, isEmpty, reason: 'the app waits for Tips');
    settings.release.complete();
    for (var i = 0; i < 50 && seen.isEmpty; i++) {
      await tester.runAsync(() => pumpEventQueue(times: 5));
      await tester.pump();
    }
    await tester.runAsync(() => pumpEventQueue(times: 20));
    await tester.pump();
    expect(seen, isNotEmpty);
    expect(seen, everyElement(isFalse));
  });

  testWidgets('shows recovery instead of normal UI when the executor fails', (
    tester,
  ) async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (_) => throw StateError('database unavailable'),
      ),
    );
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const DatabaseGate(child: MaterialApp(home: Text('normal UI'))),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('database-recovery')), findsOneWidget);
    expect(find.text('normal UI'), findsNothing);
    expect(find.textContaining('database unavailable'), findsOneWidget);
  });

  testWidgets('retries with a new executor when the first opening fails', (
    tester,
  ) async {
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((ref) {
            attempts++;
            final db = AppDatabase(
              NativeDatabase.memory(
                setup: (_) {
                  if (attempts == 1) throw StateError('first open failed');
                },
              ),
            );
            ref.onDispose(db.close);
            return db;
          }),
        ],
        child: const DatabaseGate(child: MaterialApp(home: Text('normal UI'))),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('database-retry')));
    await tester.pumpAndSettle();

    expect(attempts, 2);
    expect(find.text('normal UI'), findsOneWidget);
    expect(find.byKey(const ValueKey('database-recovery')), findsNothing);
  });

  testWidgets('keeps the path selectable when opening the data folder fails', (
    tester,
  ) async {
    // A computer: only there does the screen offer Open data folder
    // (APP-34.1 A).
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    String? opened;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      final arguments = call.arguments as Map<Object?, Object?>;
      opened = arguments['url'] as String;
      return false;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (_) => throw const FileSystemException('unreadable'),
      ),
    );
    addTearDown(db.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
        child: const DatabaseGate(child: MaterialApp(home: Text('normal UI'))),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('database-open-folder')));
    await tester.pumpAndSettle();

    expect(opened, 'file:///test/buddy-support/');
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText && widget.data == '/test/buddy-support',
      ),
      findsOneWidget,
    );
    expect(
      find.text(
        'Could not open the folder. Copy the path above to open it '
        'manually.',
      ),
      findsOneWidget,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  // The owner's XC-72.9 A (2026-11-28): the recovery screen names Buddy's
  // data folder one way, as its hint and its Open data folder button do;
  // it said "The app-support folder could not be located." when the
  // folder couldn't be found.
  for (final (language, unavailable, hint, button, platformName) in [
    (
      'en',
      "Buddy couldn't find its data folder.",
      'in the data folder below',
      'Open data folder',
      'app-support',
    ),
    ('zh', 'Buddy 找不到它的数据目录。', '下方的数据目录中', '打开数据目录', '应用支持'),
  ]) {
    testWidgets('XC-72.9 A $language: a data folder that cannot be found is '
        'called the data folder', (tester) async {
      // A computer, where the screen has Open data folder (APP-34.1 A).
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      PathProviderPlatform.instance = _NoSupportPath();
      tester.platformDispatcher.localesTestValue = [Locale(language)];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (_) => throw StateError('database unavailable'),
        ),
      );
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const DatabaseGate(
            child: MaterialApp(home: Text('normal UI')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('database-recovery')), findsOneWidget);
      expect(find.text(unavailable), findsOneWidget);
      expect(find.textContaining(hint), findsOneWidget);
      expect(find.text(button), findsOneWidget);
      expect(
        tester
            .widget<OutlinedButton>(
              find.byKey(const ValueKey('database-open-folder')),
            )
            .onPressed,
        isNull,
      );
      final shown = [
        for (final widget in tester.widgetList(find.byType(Text)))
          (widget as Text).data ?? '',
      ].join('\n');
      expect(shown, isNot(contains(platformName)));
      debugDefaultTargetPlatformOverride = null;
    });
  }

  // The owner's APP-32.5 A (2026-11-27): iOS ignores a request to close the
  // app, so on an iPhone or iPad the recovery screen has no Quit; the user
  // leaves with the Home gesture. Every other platform keeps it.
  for (final platform in TargetPlatform.values) {
    testWidgets('the recovery screen offers Quit only off iOS '
        '(${platform.name})', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        final db = AppDatabase(
          NativeDatabase.memory(
            setup: (_) => throw StateError('database unavailable'),
          ),
        );
        addTearDown(db.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: const DatabaseGate(
              child: MaterialApp(home: Text('normal UI')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('database-recovery')), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(
          find.text('Quit'),
          platform == TargetPlatform.iOS ? findsNothing : findsOneWidget,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  // The owner's APP-33 A (2026-11-30): on Android the runner answers
  // SystemNavigator.pop by sending Buddy to the background, as Back at
  // Chat's main screen does on every Android. Quit there still closes
  // Buddy, through the runner's own buddy/app quit.
  testWidgets('Quit on the recovery screen closes Buddy on Android through '
      "the runner's buddy/app quit, not SystemNavigator.pop", (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final calls = <String>[];
    const app = MethodChannel('buddy/app');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(app, (call) async {
      calls.add('buddy/app ${call.method}');
      return null;
    });
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      calls.add(call.method);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(app, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    try {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (_) => throw StateError('database unavailable'),
        ),
      );
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const DatabaseGate(
            child: MaterialApp(home: Text('normal UI')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      calls.clear();

      await tester.tap(find.text('Quit'));
      await tester.pumpAndSettle();
      expect(calls, contains('buddy/app quit'));
      expect(calls, isNot(contains('SystemNavigator.pop')));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The owner's APP-34.1 A (2026-11-30): Buddy's data folder is its own on
  // Android and iOS, out of the Files app's reach, so Open data folder could
  // only fail there and say to open the path by hand, which no phone lets
  // the user do. Phones show the error, the hint, the path and Retry (and
  // Quit on Android); computers keep the button.
  for (final platform in TargetPlatform.values) {
    final computer = const {
      TargetPlatform.linux,
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }.contains(platform);
    testWidgets('APP-34.1 A: the recovery screen offers Open data folder '
        '${computer ? 'on a computer' : 'nowhere off a computer'} '
        '(${platform.name})', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      // An unpackaged Windows build: the runner names no package, so the
      // screen shows the app-support folder (PLAT-44.2 A, data_folder.dart).
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        windowsPackageChannel,
        (call) async => null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          windowsPackageChannel,
          null,
        ),
      );
      try {
        final db = AppDatabase(
          NativeDatabase.memory(
            setup: (_) => throw StateError('database unavailable'),
          ),
        );
        addTearDown(db.close);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [appDatabaseProvider.overrideWithValue(db)],
            child: const DatabaseGate(
              child: MaterialApp(home: Text('normal UI')),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('database-recovery')), findsOneWidget);
        expect(find.textContaining('database unavailable'), findsOneWidget);
        expect(find.textContaining('buddy.ba.v<N>.bak'), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is SelectableText &&
                widget.data == '/test/buddy-support',
          ),
          findsOneWidget,
        );
        expect(find.text('Retry'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('database-open-folder')),
          computer ? findsOneWidget : findsNothing,
        );
        expect(
          find.text('Open data folder'),
          computer ? findsOneWidget : findsNothing,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  // Device check 954 (2026-11-28): on a Mac, quitting from the recovery and
  // "already running" screens took 7.5-8 s whichever way (⌘Q, Quit, the close
  // button, the Dock's Quit): the runner's 2 s and 5 s limits, since nothing
  // answered its `app/lifecycle` requests before BuddyApp is built.
  group("the start-up screens answer the Mac runner's quit at once", () {
    /// The runner's call and Dart's answer: whether one came, and its value.
    Future<(bool, Object?)> runner(WidgetTester tester, String method) async {
      const codec = StandardMethodCodec();
      var answered = false;
      Object? value;
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'app/lifecycle',
        codec.encodeMethodCall(MethodCall(method)),
        (data) {
          answered = true;
          value = data == null ? null : codec.decodeEnvelope(data);
        },
      );
      await tester.pump();
      return (answered, value);
    }

    Future<void> expectAnswers(WidgetTester tester) async {
      // The close button and AppKit's terminate ask first: quitting may go.
      expect(await runner(tester, 'canShutdown'), (true, true));
      // Then the shutdown, which has nothing to wait for.
      expect(await runner(tester, 'performShutdown'), (true, null));
    }

    testWidgets('on the recovery screen', (tester) async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (_) => throw StateError('database unavailable'),
        ),
      );
      addTearDown(db.close);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
          child: const DatabaseGate(
            child: MaterialApp(home: Text('normal UI')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('database-recovery')), findsOneWidget);

      await expectAnswers(tester);
    });

    testWidgets('on the already-running screen', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            startupPreparationProvider.overrideWith(
              (ref) => throw const InstanceAlreadyRunningException(),
            ),
          ],
          child: const DatabaseGate(
            child: MaterialApp(home: Text('normal UI')),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('instance-already-running')),
        findsOneWidget,
      );

      await expectAnswers(tester);
    });
  });
}
