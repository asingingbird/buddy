// Settings › Network (owner, 2026-11-26): the proxy's page, in English and
// Chinese; the switch, Save, Test proxy and leaving with edits; and an
// Image.network picture fetched through the proxy. Only local fakes.
import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/settings_repo.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/backup/widgets/destination_consent_tile.dart';
import 'package:buddy/features/settings/network_settings_screen.dart';
import 'package:buddy/features/settings/settings_screen.dart';
import 'package:buddy/services/config/config_service.dart';
import 'package:buddy/services/network/network_proxy.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/network/proxy_settings_store.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'proxy_fakes.dart';
import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};

  /// Reads answer null, as KeyringSecureKeyStore's do after its retries on
  /// a locked keyring.
  var unreadable = false;

  /// Writes and deletes throw, as a platform key store in error does.
  var failing = false;

  /// The writes and deletes made, in order.
  final changes = <String>[];

  @override
  Future<void> write(String keyRef, String secret) async {
    if (failing) throw StateError('key store unavailable');
    changes.add('write $keyRef');
    values[keyRef] = secret;
  }

  @override
  Future<String?> read(String keyRef) async =>
      unreadable ? null : values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async {
    if (failing) throw StateError('key store unavailable');
    changes.add('delete $keyRef');
    values.remove(keyRef);
  }
}

void main() {
  late AppDatabase db;
  late _Keys keys;
  late NetworkProxy proxy;
  late List<ProxySettings> tested;
  late ProxyTester checkDraft;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    keys = _Keys();
    proxy = NetworkProxy();
    tested = [];
    checkDraft = (draft, _) async {
      tested.add(draft);
      return const Duration(milliseconds: 42);
    };
  });

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        networkProxyProvider.overrideWithValue(proxy),
        proxyTesterProvider.overrideWithValue(
          (draft, cancel) => checkDraft(draft, cancel),
        ),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  Future<void> pumpPage(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      l10nProviderHost(
        container(),
        const NetworkSettingsScreen(),
        locale: locale,
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> closeDb(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  Future<Map<String, String>> saved(WidgetTester tester) async =>
      (await tester.runAsync(
        () => SettingsRepo(db).entriesWithPrefix(SettingsRepo.proxyPrefix),
      ))!;

  testWidgets('the page in English: off by default, every field, Test and '
      'what the proxy can\'t carry', (tester) async {
    await pumpPage(tester);
    expect(find.text('Network'), findsOneWidget);
    expect(
      find.textContaining('every connection Buddy makes goes through it'),
      findsOneWidget,
    );
    expect(find.text('PROXY'), findsOneWidget);
    expect(find.text('Use a proxy'), findsOneWidget);
    // Off, Buddy adds no proxy of its own (owner, 2026-11-27, XC-71.7 A).
    expect(find.text('Buddy uses no proxy.'), findsOneWidget);
    expect(tester.widget<AppSwitch>(find.byType(AppSwitch)).value, isFalse);
    expect(find.text('HTTP'), findsOneWidget);
    for (final label in [
      'Host',
      'Port',
      'Username (optional)',
      'Password (optional)',
      'Connect directly to',
    ]) {
      expect(field(label), findsOneWidget, reason: label);
    }
    expect(find.text('Test proxy'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(find.textContaining('app store updates'), findsOneWidget);
    await closeDb(tester);
  });

  testWidgets('the page in Chinese', (tester) async {
    await pumpPage(tester, locale: const Locale('zh'));
    for (final text in ['网络', '代理', '使用代理', 'Buddy 不使用代理。', '测试代理', '保存']) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    for (final label in ['主机', '端口', '用户名（可选）', '密码（可选）', '直接连接']) {
      expect(field(label), findsOneWidget, reason: label);
    }
    expect(find.textContaining('绝不会绕过代理'), findsOneWidget);
    expect(find.textContaining('应用商店更新'), findsOneWidget);
    await closeDb(tester);
  });

  testWidgets('the switch stays off until the proxy is filled in, naming '
      'what is missing', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(find.text("Enter the proxy's host."), findsOneWidget);
    expect(find.text('Enter the port.'), findsOneWidget);
    expect(tester.widget<AppSwitch>(find.byType(AppSwitch)).value, isFalse);
    expect(await saved(tester), isEmpty);
    expect(proxy.settings.enabled, isFalse);
    await tester.enterText(field('Host'), 'http://127.0.0.1:7890');
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Enter only a host name or an IP address, without http:// or a port.',
      ),
      findsOneWidget,
    );
    await closeDb(tester);
  });

  testWidgets('switching it on saves the proxy and routes through it; the '
      'password goes to the key store, not the settings', (tester) async {
    await pumpPage(tester);
    await tester.enterText(field('Host'), ' 127.0.0.1 ');
    await tester.enterText(field('Port'), '7890');
    await tester.enterText(field('Username (optional)'), 'me');
    // The password field opens once there is a user name.
    await tester.pump();
    await tester.enterText(field('Password (optional)'), 's3cret');
    await tester.enterText(field('Connect directly to'), '*.corp.example');
    await tester.pumpAndSettle();
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(tester.widget<AppSwitch>(find.byType(AppSwitch)).value, isTrue);
    expect(
      find.text('Every connection goes through 127.0.0.1:7890.'),
      findsOneWidget,
    );
    final rows = await saved(tester);
    expect(rows[ProxySettingsStore.usernameKey], 'me');
    expect(rows[ProxySettingsStore.enabledKey], 'true');
    expect(rows[ProxySettingsStore.hostKey], '127.0.0.1');
    expect(rows[ProxySettingsStore.portKey], '7890');
    expect(rows.values, isNot(contains('s3cret')));
    expect(keys.values[ProxySettingsStore.passwordRef], 's3cret');
    expect(
      proxy.settings,
      const ProxySettings(
        enabled: true,
        host: '127.0.0.1',
        port: 7890,
        username: 'me',
        password: 's3cret',
        bypass: '*.corp.example',
      ),
    );
    // Off again: direct, the fields kept.
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(proxy.settings.enabled, isFalse);
    expect(proxy.settings.host, '127.0.0.1');
    expect((await saved(tester))[ProxySettingsStore.enabledKey], 'false');
    await closeDb(tester);
  });

  // A plain http request carries an HTTP proxy's credentials in dart:io's
  // proxy string, which can't hold an empty password, a ";" or a space at
  // either end: the page refuses those (owner, 2026-11-27, CH-9 B).
  group('CH-9 B: an HTTP proxy\'s password the page refuses', () {
    for (final (locale, error) in const [
      (
        Locale('en'),
        "An HTTP proxy's password can't be empty, contain a semicolon or "
            'start or end with a space.',
      ),
      (Locale('zh'), 'HTTP 代理的密码不能为空，不能包含分号，首尾也不能有空格。'),
    ]) {
      testWidgets('${locale.languageCode}: says why under Password, and '
          'the switch stays off', (tester) async {
        await pumpPage(tester, locale: locale);
        final en = locale.languageCode == 'en';
        await tester.enterText(field(en ? 'Host' : '主机'), '127.0.0.1');
        await tester.enterText(field(en ? 'Port' : '端口'), '7890');
        await tester.enterText(
          field(en ? 'Username (optional)' : '用户名（可选）'),
          'me',
        );
        await tester.pump();
        final password = field(en ? 'Password (optional)' : '密码（可选）');
        for (final refused in ['', 'pa;ss', ' pass', 'pass ']) {
          await tester.enterText(password, refused);
          await tester.pumpAndSettle();
          await tester.tap(find.byType(AppSwitch));
          await tester.pumpAndSettle();
          expect(
            find.descendant(of: password, matching: find.text(error)),
            findsOneWidget,
            reason: '"$refused"',
          );
          expect(proxy.settings.enabled, isFalse, reason: '"$refused"');
          expect(await saved(tester), isEmpty, reason: '"$refused"');
        }
        await tester.enterText(password, 'pa ss');
        await tester.pumpAndSettle();
        expect(find.text(error), findsNothing);
        await tester.tap(find.byType(AppSwitch));
        await tester.pumpAndSettle();
        expect(proxy.settings.enabled, isTrue);
        expect(keys.values[ProxySettingsStore.passwordRef], 'pa ss');
        await closeDb(tester);
      });
    }

    testWidgets('SOCKS5 takes such a password, as its own handshake '
        'carries it', (tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('HTTP'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('SOCKS5').last);
      await tester.pumpAndSettle();
      await tester.enterText(field('Host'), '127.0.0.1');
      await tester.enterText(field('Port'), '1080');
      await tester.enterText(field('Username (optional)'), 'me');
      await tester.pump();
      await tester.enterText(field('Password (optional)'), ' pa;ss ');
      await tester.pumpAndSettle();
      await tester.tap(find.byType(AppSwitch));
      await tester.pumpAndSettle();
      expect(proxy.settings.enabled, isTrue);
      expect(proxy.settings.password, ' pa;ss ');
      await closeDb(tester);
    });

    testWidgets('a stored password the rule refuses keeps working when '
        'another field is saved', (tester) async {
      // Saved before the page refused such passwords, or restored.
      await tester.runAsync(
        () => ProxySettingsStore(SettingsRepo(db), keys).save(
          const ProxySettings(
            enabled: true,
            host: '10.0.0.2',
            port: 3128,
            username: 'me',
            password: 'pa;ss',
          ),
        ),
      );
      await pumpPage(tester);
      await tester.enterText(field('Connect directly to'), 'printer.example');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('semicolon'), findsNothing);
      expect(proxy.settings.bypass, 'printer.example');
      expect(proxy.settings.password, 'pa;ss');
      // Typed again, the rule holds.
      await tester.enterText(field('Password (optional)'), 'pa;ss2');
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await tester.pumpAndSettle();
      expect(find.textContaining('semicolon'), findsOneWidget);
      expect(proxy.settings.password, 'pa;ss');
      await closeDb(tester);
    });

    test('a backup\'s proxy, which comes without its password, is checked '
        'without it', () {
      const http = ProxySettings(
        enabled: true,
        host: '10.0.0.8',
        port: 3128,
        username: 'me',
      );
      expect(http.validate(password: false), isEmpty);
      expect(http.validate(), {ProxyFieldError.passwordInvalid});
      expect(http.copyWith(password: 'pa;ss').validate(), {
        ProxyFieldError.passwordInvalid,
      });
      expect(http.copyWith(password: 'pa ss').validate(), isEmpty);
      expect(
        http.copyWith(kind: ProxyKind.socks5, password: '').validate(),
        isEmpty,
      );
      expect(http.copyWith(username: '').validate(), isEmpty);
    });
  });

  testWidgets('Save is there for edited fields, and applies them', (
    tester,
  ) async {
    await tester.runAsync(
      () => ProxySettingsStore(
        SettingsRepo(db),
        keys,
      ).save(const ProxySettings(enabled: true, host: '10.0.0.2', port: 3128)),
    );
    await pumpPage(tester);
    expect(field('Host'), findsOneWidget);
    expect(find.text('10.0.0.2'), findsOneWidget);
    FilledButton save() =>
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save'));
    expect(save().onPressed, isNull);
    await tester.tap(find.text('HTTP'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('SOCKS5').last);
    await tester.pumpAndSettle();
    await tester.enterText(field('Port'), '1080');
    await tester.pumpAndSettle();
    expect(save().onPressed, isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(proxy.settings.kind, ProxyKind.socks5);
    expect(proxy.settings.port, 1080);
    expect(proxy.settings.enabled, isTrue);
    expect((await saved(tester))[ProxySettingsStore.kindKey], 'socks5');
    expect(save().onPressed, isNull);
    await closeDb(tester);
  });

  // SET-57 line 8: the page read the list on every build and again for its
  // error, each read taking tens of milliseconds for thousands of entries.
  testWidgets('a long Connect directly to list is read once for each text '
      'typed', (tester) async {
    await tester.runAsync(
      () => ProxySettingsStore(
        SettingsRepo(db),
        keys,
      ).save(const ProxySettings(enabled: true, host: '10.0.0.2', port: 3128)),
    );
    await pumpPage(tester);
    final list = [
      for (var i = 0; i < 2000; i++) 'site$i.example.cn',
      'not/valid',
    ].join('\n');
    final before = ProxyBypass.parses;
    await tester.enterText(field('Connect directly to'), list);
    await tester.pumpAndSettle();
    expect(ProxyBypass.parses - before, 1);
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(
      find.text('“not/valid” isn\'t a host name, an address or a range.'),
      findsOneWidget,
    );
    expect(ProxyBypass.parses - before, 1);
    expect(proxy.settings.bypass, isEmpty);
    await closeDb(tester);
  });

  testWidgets('Test proxy checks the fields as typed, unsaved, and says how '
      'it went', (tester) async {
    await pumpPage(tester);
    await tester.enterText(field('Host'), '127.0.0.1');
    await tester.enterText(field('Port'), '7890');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test proxy'));
    await tester.pumpAndSettle();
    expect(tested.single.host, '127.0.0.1');
    expect(tested.single.port, 7890);
    expect(
      find.text('The proxy works: example.com answered in 42 ms.'),
      findsOneWidget,
    );
    expect(await saved(tester), isEmpty);
    expect(proxy.settings.enabled, isFalse);

    checkDraft = (_, _) async =>
        throw ProxyException(ProxyFailureKind.unreachable, '127.0.0.1:7890');
    await tester.tap(find.text('Test proxy'));
    await tester.pumpAndSettle();
    expect(
      find.text("Can't reach the proxy at 127.0.0.1:7890."),
      findsOneWidget,
    );

    checkDraft = (_, _) async => throw const HandshakeException('certificate');
    await tester.tap(find.text('Test proxy'));
    await tester.pumpAndSettle();
    expect(
      find.text("Couldn't reach example.com through the proxy."),
      findsOneWidget,
    );
    await closeDb(tester);
  });

  // SET-51 line 1: a controller also tells of a tap that only moves the
  // cursor; that is no edit, so Test proxy's result and run stay.
  const worked = 'The proxy works: example.com answered in 42 ms.';

  testWidgets('a tap into a field, or the same type picked again, keeps '
      'Test proxy\'s result; typing clears it', (tester) async {
    await pumpPage(tester);
    await tester.enterText(field('Host'), '127.0.0.1');
    await tester.enterText(field('Port'), '7890');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test proxy'));
    await tester.pumpAndSettle();
    expect(find.text(worked), findsOneWidget);
    await tester.tap(field('Host'));
    await tester.pumpAndSettle();
    expect(find.text(worked), findsOneWidget);
    await tester.tap(find.text('HTTP'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('HTTP').last);
    await tester.pumpAndSettle();
    expect(find.text(worked), findsOneWidget);
    await tester.enterText(field('Host'), '127.0.0.2');
    await tester.pumpAndSettle();
    expect(find.text(worked), findsNothing);
    await closeDb(tester);
  });

  testWidgets('a tap into a field while Test proxy runs leaves it running, '
      'and its answer is shown', (tester) async {
    final answer = Completer<Duration>();
    late TunnelAttempt running;
    checkDraft = (_, cancel) {
      running = cancel;
      return answer.future;
    };
    await pumpPage(tester);
    await tester.enterText(field('Host'), '127.0.0.1');
    await tester.enterText(field('Port'), '7890');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test proxy'));
    await tester.pump();
    expect(find.text('Stop'), findsOneWidget);
    await tester.tap(field('Connect directly to'));
    await tester.pump();
    expect(find.text('Stop'), findsOneWidget);
    expect(running.isCancelled, isFalse);
    answer.complete(const Duration(milliseconds: 42));
    await tester.pumpAndSettle();
    expect(find.text(worked), findsOneWidget);
    await closeDb(tester);
  });

  // SET-54 line 7: Stop, an edit and leaving the page only hid the test;
  // its request through the proxy ran on to its time-outs.
  for (final (how, end) in <(String, Future<void> Function(WidgetTester))>[
    (
      'Stop',
      (tester) async {
        await tester.tap(find.text('Stop'));
        await tester.pump();
        expect(find.text('Test proxy'), findsOneWidget);
      },
    ),
    (
      'an edit',
      (tester) async {
        await tester.enterText(field('Port'), '7891');
        await tester.pump();
        expect(find.text('Test proxy'), findsOneWidget);
      },
    ),
    ('leaving the page', (tester) => tester.pumpWidget(const SizedBox())),
  ]) {
    testWidgets('$how while Test proxy runs ends its request', (tester) async {
      final running = <TunnelAttempt>[];
      checkDraft = (_, cancel) {
        running.add(cancel);
        return Completer<Duration>().future;
      };
      await pumpPage(tester);
      await tester.enterText(field('Host'), '127.0.0.1');
      await tester.enterText(field('Port'), '7890');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Test proxy'));
      await tester.pump();
      expect(find.text('Stop'), findsOneWidget);
      expect(running.single.isCancelled, isFalse);
      await end(tester);
      expect(running.single.isCancelled, isTrue);
      await closeDb(tester);
    });
  }

  testWidgets('Stop on Test proxy closes its connection to a proxy that '
      'took it and says nothing', (tester) async {
    // The test binding's HttpOverrides answer every request 400 themselves.
    final previous = HttpOverrides.current;
    HttpOverrides.global = null;
    addTearDown(() => HttpOverrides.global = previous);
    final held = <Socket>[];
    final hungUp = Completer<void>();
    final quiet = (await tester.runAsync(() async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((socket) {
        held.add(socket);
        void close([Object? _]) {
          if (!hungUp.isCompleted) hungUp.complete();
        }

        socket.listen((_) {}, onDone: close, onError: close);
      });
      return server;
    }))!;
    // The page's own tester, through a proxy of its own.
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(keys),
        networkProxyProvider.overrideWithValue(proxy),
      ],
    );
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(l10nProviderHost(c, const NetworkSettingsScreen()));
    await tester.pumpAndSettle();
    await tester.enterText(field('Host'), '127.0.0.1');
    await tester.enterText(field('Port'), '${quiet.port}');
    await tester.pumpAndSettle();
    await tester.tap(find.text('Test proxy'));
    // Real I/O, with the page's own futures run between.
    Future<void> settle(bool Function() done) async {
      for (var i = 0; i < 100 && !done(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
    }

    await settle(() => held.isNotEmpty);
    expect(held, hasLength(1), reason: 'the check reached the proxy');
    await tester.tap(find.text('Stop'));
    await tester.pump();
    await settle(() => hungUp.isCompleted);
    expect(hungUp.isCompleted, isTrue, reason: 'Stop ended the request');
    await tester.runAsync(() async {
      for (final socket in held) {
        socket.destroy();
      }
      await quiet.close();
    });
    await closeDb(tester);
  });

  testWidgets('leaving with edits unsaved asks first', (tester) async {
    final c = container();
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
        GoRoute(
          path: NetworkSettingsScreen.route,
          builder: (_, _) => const NetworkSettingsScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: c, child: l10nRouterHost(router)),
    );
    await tester.pumpAndSettle();
    // The Settings row, after Web access.
    expect(find.text('A proxy for every connection Buddy makes'), findsOne);
    await tester.tap(find.text('Network'));
    await tester.pumpAndSettle();
    expect(find.byType(NetworkSettingsScreen), findsOneWidget);
    await tester.enterText(field('Host'), 'proxy.example.test');
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.text('Keep editing'));
    await tester.pumpAndSettle();
    expect(find.byType(NetworkSettingsScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(find.byType(NetworkSettingsScreen), findsNothing);
    expect(find.byType(SettingsScreen), findsOneWidget);
    await closeDb(tester);
  });

  testWidgets('a restored proxy this device can\'t reach can still be '
      'turned off: nothing on the way needs the network', (tester) async {
    // The proxy a backup restored, at an address nothing answers on.
    final port = (await tester.runAsync(closedPort))!;
    final restored = ProxySettings(
      enabled: true,
      host: '127.0.0.1',
      port: port,
    );
    await tester.runAsync(
      () => ProxySettingsStore(SettingsRepo(db), keys).save(restored),
    );
    proxy.apply(restored);
    final c = container();
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        GoRoute(path: '/settings', builder: (_, _) => const SettingsScreen()),
        GoRoute(
          path: NetworkSettingsScreen.route,
          builder: (_, _) => const NetworkSettingsScreen(),
        ),
      ],
    );
    addTearDown(router.dispose);
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: c, child: l10nRouterHost(router)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Network'));
    await tester.pumpAndSettle();
    expect(
      find.text('Every connection goes through 127.0.0.1:$port.'),
      findsOneWidget,
    );
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(proxy.settings.enabled, isFalse);
    expect(find.text('Buddy uses no proxy.'), findsOneWidget);
    expect((await saved(tester))[ProxySettingsStore.enabledKey], 'false');
    await closeDb(tester);
  });

  // SET-51 line 9: the key store is written or emptied only when the
  // credentials change.
  Future<void> saveWithPassword(WidgetTester tester) => tester.runAsync(
    () => ProxySettingsStore(SettingsRepo(db), keys).save(
      const ProxySettings(
        enabled: true,
        host: '10.0.0.2',
        port: 3128,
        username: 'me',
        password: 's3cret',
      ),
    ),
  );

  testWidgets('a password the key store couldn\'t read at launch stays '
      'stored when another field is saved or the proxy turned off', (
    tester,
  ) async {
    await saveWithPassword(tester);
    keys.unreadable = true;
    await pumpPage(tester);
    expect(proxy.settings.password, isEmpty);
    // The keyring opens again; the user saves another field.
    keys.unreadable = false;
    keys.changes.clear();
    await tester.enterText(field('Connect directly to'), 'printer.example');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(
      (await saved(tester))[ProxySettingsStore.bypassKey],
      'printer.example',
    );
    await tester.tap(find.byType(AppSwitch));
    await tester.pumpAndSettle();
    expect(proxy.settings.enabled, isFalse);
    expect((await saved(tester))[ProxySettingsStore.enabledKey], 'false');
    expect(keys.changes, isEmpty);
    expect(keys.values[ProxySettingsStore.passwordRef], 's3cret');
    // The next launch reads it.
    final next = await tester.runAsync(
      () => ProxySettingsStore(SettingsRepo(db), keys).load(),
    );
    expect(next!.password, 's3cret');
    await closeDb(tester);
  });

  for (final withUser in [false, true]) {
    testWidgets('a key store that can\'t write or delete doesn\'t stop the '
        'switch turning the proxy off (${withUser ? 'with' : 'no'} user '
        'name)', (tester) async {
      if (withUser) {
        await saveWithPassword(tester);
      } else {
        await tester.runAsync(
          () => ProxySettingsStore(SettingsRepo(db), keys).save(
            const ProxySettings(enabled: true, host: '10.0.0.2', port: 3128),
          ),
        );
      }
      keys.failing = true;
      await pumpPage(tester);
      expect(proxy.settings.enabled, isTrue);
      await tester.tap(find.byType(AppSwitch));
      await tester.pumpAndSettle();
      expect(proxy.settings.enabled, isFalse);
      expect(tester.widget<AppSwitch>(find.byType(AppSwitch)).value, isFalse);
      expect((await saved(tester))[ProxySettingsStore.enabledKey], 'false');
      expect(find.text("Couldn't save the proxy settings."), findsNothing);
      await closeDb(tester);
    });
  }

  testWidgets('a new password replaces the stored one, and clearing the '
      'user name deletes it', (tester) async {
    await saveWithPassword(tester);
    await pumpPage(tester);
    await tester.enterText(field('Password (optional)'), 'n3w-pass');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(keys.values[ProxySettingsStore.passwordRef], 'n3w-pass');
    expect(proxy.settings.password, 'n3w-pass');
    await tester.enterText(field('Username (optional)'), '');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save'));
    await tester.pumpAndSettle();
    expect(keys.values, isEmpty);
    expect(proxy.settings.hasCredentials, isFalse);
    await closeDb(tester);
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('a backup\'s proxy asks before it is restored '
        '(${locale.languageCode})', (tester) async {
      final en = locale.languageCode == 'en';
      const on = BackupDestinationChange(
        kind: 'proxy',
        id: 'proxy',
        name: 'proxy',
        oldUrl: null,
        newUrl: 'socks5://me@proxy.example.test:1080',
        newOverride: '*.corp.example',
      );
      const changed = BackupDestinationChange(
        kind: 'proxy',
        id: 'proxy',
        name: 'proxy',
        oldUrl: 'http://10.0.0.9:3128',
        newUrl: 'http://10.0.0.8:3128',
      );
      const off = BackupDestinationChange(
        kind: 'proxy',
        id: 'proxy',
        name: 'proxy',
        oldUrl: 'http://10.0.0.9:3128',
        newUrl: '',
      );
      var ticked = false;
      await tester.pumpWidget(
        l10nHost(
          ListView(
            children: [
              for (final change in const [on, changed, off])
                DestinationConsentTile(
                  change: change,
                  approved: false,
                  onChanged: (v) => ticked = v,
                ),
            ],
          ),
          locale: locale,
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(en ? 'Proxy for every connection' : '所有连接经过的代理'),
        findsNWidgets(3),
      );
      expect(find.text(en ? 'Turns a proxy on' : '开启代理'), findsOneWidget);
      expect(find.text(en ? 'Changed URL' : '地址变更'), findsOneWidget);
      expect(find.text(en ? 'Turns the proxy off' : '关闭代理'), findsOneWidget);
      expect(find.text('socks5://me@proxy.example.test:1080'), findsOneWidget);
      expect(
        find.text(
          en
              ? 'Connect directly to: this device only → *.corp.example'
              : '直接连接：仅本机 → *.corp.example',
        ),
        findsOneWidget,
      );
      expect(find.text(en ? 'Off: no proxy' : '关闭：不使用代理'), findsOneWidget);
      // How to get out of a proxy that can't be reached, before ticking it.
      expect(
        find.textContaining(
          en ? 'turn it off in Settings → Network' : '“设置 → 网络”',
        ),
        findsNWidgets(2),
      );
      await tester.tap(find.byType(Checkbox).first);
      expect(ticked, isTrue);
    });

    // DATA-62.11 A (owner, 2026-11-27): a review that holds the proxy says
    // so, and the proxy row's address is the proxy's (代理地址), not an API
    // address (接口地址); one without keeps the owner's REG-263.12 A words.
    testWidgets('the review names the proxy when it holds one '
        '(${locale.languageCode})', (tester) async {
      final en = locale.languageCode == 'en';
      const proxyOn = BackupDestinationChange(
        kind: 'proxy',
        id: 'proxy',
        name: 'proxy',
        oldUrl: null,
        newUrl: 'http://10.0.0.8:3128',
      );
      const provider = BackupDestinationChange(
        kind: 'provider',
        id: 'p1',
        name: 'Relay',
        oldUrl: null,
        newUrl: 'https://relay.example.test/v1',
      );
      Future<void> review(List<BackupDestinationChange> changes) =>
          tester.pumpWidget(
            l10nHost(
              ListView(
                children: [
                  DestinationReviewHeading(changes: changes),
                  for (final change in changes)
                    DestinationConsentTile(
                      change: change,
                      approved: false,
                      onChanged: (_) {},
                    ),
                ],
              ),
              locale: locale,
              scaffold: true,
            ),
          );
      final proxyTitle = en
          ? 'Review the addresses and the proxy before finishing'
          : '完成恢复前请确认地址和代理';
      final proxyHint = en
          ? "Existing addresses and this device's proxy are kept by default. "
                'Tick only the changes, new providers, new MCP servers or '
                'proxy you trust. Approved addresses may receive your API '
                'keys and requests, and an approved proxy carries every '
                'connection Buddy makes; unapproved keys are skipped.'
          : '默认保留本机现有的接口地址和代理。请仅勾选你信任的地址变更、新增服务商、'
                '新增 MCP 服务器或代理。获准的地址可能会接收你的 API 密钥与请求，'
                '获准的代理会承载 Buddy 的所有连接；未获准地址的密钥将被跳过。';
      final ownerTitle = en
          ? 'Review provider and MCP server addresses before finishing'
          : '完成恢复前请确认服务商和 MCP 服务器地址';

      for (final changes in const [
        [proxyOn],
        [provider, proxyOn],
      ]) {
        await review(changes);
        expect(find.text(proxyTitle), findsOneWidget);
        expect(find.text(proxyHint), findsOneWidget);
        expect(find.text(ownerTitle), findsNothing);
      }
      // The proxy row's address label; the provider's keeps its own.
      expect(find.text(en ? 'Address' : '代理地址'), findsNWidgets(en ? 2 : 1));
      if (!en) expect(find.text('接口地址'), findsOneWidget);

      await review(const [provider]);
      expect(find.text(ownerTitle), findsOneWidget);
      expect(find.text(proxyTitle), findsNothing);
      expect(
        find.textContaining(en ? 'new MCP servers you trust' : '或新增 MCP 服务器。'),
        findsOneWidget,
      );
    });
  }

  testWidgets('an Image.network picture comes through the proxy', (
    tester,
  ) async {
    final previous = HttpOverrides.current;
    addTearDown(() => HttpOverrides.global = previous);
    late HttpServer images;
    late FakeProxy fake;
    final png = img.encodePng(img.Image(width: 2, height: 2));
    await tester.runAsync(() async {
      images = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      images.listen((r) async {
        r.response.headers.contentType = ContentType('image', 'png');
        r.response.add(png);
        await r.response.close();
      });
      fake = await FakeProxy.start(
        ProxyKind.socks5,
        routes: {'img.example.test': images.port},
      );
    });
    proxy.apply(fake.settings());
    HttpOverrides.global = BuddyHttpOverrides(proxy);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Image.network('http://img.example.test/dot.png', width: 10),
      ),
    );
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
      final raw = tester.widget<RawImage>(find.byType(RawImage));
      if (raw.image != null) break;
    }
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    expect(fake.requested, ['img.example.test:80']);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      proxy.closeOpenConnections();
      await fake.close();
      await images.close(force: true);
    });
    await tester.runAsync(db.close);
  });
}
