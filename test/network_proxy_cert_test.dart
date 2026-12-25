// Settings › Network › Test proxy through a proxy that inspects https: the
// proxy reaches example.com, but the certificate that comes back through it
// is the proxy's own, which this device doesn't trust. Test proxy says so
// and what to do, “The proxy works, but example.com's security certificate
// isn't trusted on this device. …” (the owner's SET-54.8 A, 2026-11-28),
// where it said the proxy couldn't reach example.com. Only local fakes.
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/network_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/network/network_proxy.dart';
import 'package:buddy/services/network/proxy_settings.dart';
import 'package:buddy/services/network/proxy_settings_store.dart';
import 'package:buddy/services/network/proxy_tunnel.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'proxy_fakes.dart';
import 'support/l10n_host.dart';

class _Keys implements SecureKeyStore {
  final values = <String, String>{};
  @override
  Future<void> write(String keyRef, String secret) async =>
      values[keyRef] = secret;
  @override
  Future<String?> read(String keyRef) async => values[keyRef];
  @override
  Future<bool> has(String keyRef) async => values.containsKey(keyRef);
  @override
  Future<void> delete(String keyRef) async => values.remove(keyRef);
}

void main() {
  group('NetworkProxy.test', () {
    late Directory temp;
    late ({SecurityContext server, SecurityContext client}) certs;
    late HttpServer tls;
    late HttpServer plain;

    setUpAll(() async {
      temp = await Directory.systemTemp.createTemp('buddy-proxy-cert-');
      certs = await testCertificates(temp);
      Future<void> answer(HttpRequest r) async {
        r.response.write('ok');
        await r.response.close();
      }

      tls = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        certs.server,
      );
      tls.listen(answer);
      plain = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      plain.listen(answer);
    });

    // The real HttpClient, not flutter_test's, which answers 400 to all.
    final previous = HttpOverrides.current;
    setUp(() => HttpOverrides.global = null);
    tearDown(() => HttpOverrides.global = previous);

    tearDownAll(() async {
      await tls.close(force: true);
      await plain.close(force: true);
      await temp.delete(recursive: true);
    });

    for (final kind in ProxyKind.values) {
      group('through a ${kind.name} proxy', () {
        late FakeProxy fake;
        setUp(() async {
          fake = await FakeProxy.start(
            kind,
            routes: {
              'llm.example.test': tls.port,
              'plain.example.test': plain.port,
            },
          );
        });
        tearDown(() => fake.close());

        test('a certificate this device doesn\'t trust, the site reached, '
            'fails as untrusted', () async {
          final proxy = NetworkProxy();
          addTearDown(proxy.closeOpenConnections);
          await expectLater(
            proxy.test(
              fake.settings(),
              target: Uri.parse('https://llm.example.test/'),
              // Trusts nothing: the certificate is the proxy's own, as an
              // inspecting proxy sends where its root isn't installed.
              context: SecurityContext(withTrustedRoots: false),
            ),
            throwsA(isA<ProxyUntrustedCertificateException>()),
          );
          expect(fake.requested, ['llm.example.test:443']);
        });

        test('the same certificate trusted passes', () async {
          final proxy = NetworkProxy();
          addTearDown(proxy.closeOpenConnections);
          final took = await proxy.test(
            fake.settings(),
            target: Uri.parse('https://llm.example.test/'),
            context: certs.client,
          );
          expect(took, greaterThan(Duration.zero));
        });

        test('a TLS failure that is no certificate\'s (plain http where '
            'https was asked) is not called untrusted', () async {
          final proxy = NetworkProxy();
          addTearDown(proxy.closeOpenConnections);
          Object? error;
          try {
            await proxy.test(
              fake.settings(),
              target: Uri.parse('https://plain.example.test/'),
              context: SecurityContext(withTrustedRoots: false),
              timeout: const Duration(seconds: 5),
            );
          } on Object catch (e) {
            error = e;
          }
          expect(error, isNotNull);
          expect(error, isNot(isA<ProxyUntrustedCertificateException>()));
          expect(fake.requested, ['plain.example.test:443']);
        });
      });
    }
  });

  group('the page', () {
    late AppDatabase db;
    late Object Function() failure;

    setUp(() => db = AppDatabase(NativeDatabase.memory()));

    Future<void> pumpPage(WidgetTester tester, Locale locale) async {
      tester.view.physicalSize = const Size(390, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Keys()),
          networkProxyProvider.overrideWithValue(NetworkProxy()),
          proxyTesterProvider.overrideWithValue(
            (draft, cancel) async => throw failure(),
          ),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(c, const NetworkSettingsScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
    }

    for (final locale in const [Locale('en'), Locale('zh')]) {
      final l10n = lookupAppLocalizations(locale);
      testWidgets('Test proxy names an untrusted certificate and what to do, '
          'other failures keep their words (${locale.languageCode})', (
        tester,
      ) async {
        await pumpPage(tester, locale);
        await tester.enterText(
          find.widgetWithText(TextField, l10n.networkProxyHost),
          '127.0.0.1',
        );
        await tester.enterText(
          find.widgetWithText(TextField, l10n.networkProxyPort),
          '7890',
        );
        await tester.pumpAndSettle();
        Future<void> runTest() async {
          await tester.tap(find.text(l10n.networkProxyTest));
          await tester.pumpAndSettle();
        }

        failure = () => const ProxyUntrustedCertificateException(
          HandshakeException('CERTIFICATE_VERIFY_FAILED'),
        );
        await runTest();
        expect(
          find.text(l10n.networkProxyTestUntrustedCertificate),
          findsOneWidget,
        );
        expect(find.text(l10n.networkProxyTestFailed), findsNothing);

        // A proxy failure still names the proxy.
        failure = () =>
            ProxyException(ProxyFailureKind.unreachable, '127.0.0.1:7890');
        await runTest();
        expect(
          find.text(l10n.proxyProblemUnreachable('127.0.0.1:7890')),
          findsOneWidget,
        );

        // Any other failure, a TLS one that is no certificate's included,
        // keeps “Couldn't reach example.com through the proxy.”
        failure = () => const HandshakeException('WRONG_VERSION_NUMBER');
        await runTest();
        expect(find.text(l10n.networkProxyTestFailed), findsOneWidget);
        expect(
          find.text(l10n.networkProxyTestUntrustedCertificate),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(db.close);
      });
    }
  });
}
