// Settings › Network's layout with the fonts a phone draws (owner,
// 2026-11-27): Test proxy's help right under its buttons, a result between
// them with all its lines (SET-51.18 A); Host's hint and error whole on every
// phone, Port under Host where Host would be too narrow (SET-51.5 A).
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
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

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
  setUpAll(() => loadRealFonts(materialIcons: true));

  late AppDatabase db;
  Object? failure;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    failure = null;
  });

  Future<AppLocalizations> pumpPage(
    WidgetTester tester,
    double width,
    Locale locale,
  ) async {
    tester.view.physicalSize = Size(width, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Keys()),
        networkProxyProvider.overrideWithValue(NetworkProxy()),
        proxyTesterProvider.overrideWithValue((ProxySettings _, _) async {
          if (failure case final f?) throw f;
          return const Duration(milliseconds: 42);
        }),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const NetworkSettingsScreen(),
        locale: locale,
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await tester.pumpAndSettle();
    return lookupAppLocalizations(locale);
  }

  Future<void> closeDb(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  RenderParagraph paragraph(WidgetTester tester, Finder text) =>
      tester.renderObject<RenderParagraph>(text);

  group('SET-51.18 A: Test proxy\'s help and result', () {
    for (final width in const [390.0, 1280.0]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('${width.toInt()} px ${locale.languageCode}', (
          tester,
        ) async {
          final l10n = await pumpPage(tester, width, locale);
          Rect button() => tester.getRect(
            find.ancestor(
              of: find.text(l10n.networkProxyTest),
              matching: find.byType(OutlinedButton),
            ),
          );
          Rect help() => tester.getRect(find.text(l10n.networkProxyTestHelp));
          // The drawn outline is 40 px, centred in its 48 px target: the
          // help 8 px under the outline, 4 under the target.
          expect(help().top - button().bottom, closeTo(4, 0.5));

          await tester.enterText(
            field(l10n.networkProxyHost),
            'proxy.office.example.com',
          );
          await tester.enterText(field(l10n.networkProxyPort), '3128');
          await tester.pumpAndSettle();
          failure = ProxyException(
            ProxyFailureKind.refused,
            'proxy.office.example.com:3128',
            target: 'example.com:443',
          );
          await tester.ensureVisible(find.text(l10n.networkProxyTest));
          await tester.tap(find.text(l10n.networkProxyTest));
          await tester.pumpAndSettle();
          final message = l10n.proxyProblemRefused(
            'proxy.office.example.com:3128',
          );
          final result = find.text(message);
          expect(result, findsOneWidget);
          // Whole: no line cut, no ellipsis.
          expect(paragraph(tester, result).didExceedMaxLines, isFalse);
          expect(paragraph(tester, result).maxLines, isNull);
          final at = tester.getRect(result);
          expect(at.top, greaterThan(button().bottom));
          expect(help().top, greaterThanOrEqualTo(at.bottom));
          await closeDb(tester);
        });
      }
    }
  });

  group('SET-51.5 A: Host\'s hint and error whole on every phone', () {
    for (final width in const [320.0, 360.0, 390.0]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('${width.toInt()} px ${locale.languageCode}', (
          tester,
        ) async {
          final l10n = await pumpPage(tester, width, locale);
          void wholeUnder(String label) {
            for (final e
                in find
                    .descendant(
                      of: field(label),
                      matching: find.byType(RichText),
                    )
                    .evaluate()) {
              final p = e.renderObject! as RenderParagraph;
              expect(
                p.didExceedMaxLines,
                isFalse,
                reason: '$label: "${p.text.toPlainText()}"',
              );
            }
          }

          // The hint, in an empty Host.
          expect(find.text(l10n.networkProxyHostHint), findsOneWidget);
          wholeUnder(l10n.networkProxyHost);
          await tester.enterText(
            field(l10n.networkProxyHost),
            'http://127.0.0.1:7890',
          );
          await tester.enterText(field(l10n.networkProxyPort), '0');
          await tester.pumpAndSettle();
          await tester.tap(find.byType(AppSwitch));
          await tester.pumpAndSettle();
          expect(find.text(l10n.networkProxyHostInvalid), findsOneWidget);
          expect(find.text(l10n.networkProxyPortInvalid), findsOneWidget);
          wholeUnder(l10n.networkProxyHost);
          wholeUnder(l10n.networkProxyPort);
          final host = tester.getRect(field(l10n.networkProxyHost));
          final port = tester.getRect(field(l10n.networkProxyPort));
          if (width >= 390) {
            // Side by side, as built.
            expect(port.top, host.top);
            expect(port.left, greaterThan(host.right));
          } else if (port.top != host.top) {
            // Stacked: each the card's width, Port 8 px under Host.
            expect(port.left, host.left);
            expect(port.width, host.width);
            expect(port.top, greaterThan(host.bottom));
          }
          await closeDb(tester);
        });
      }
    }
  });
}
