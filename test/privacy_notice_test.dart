import 'package:buddy/app/privacy_notice.dart';
import 'package:buddy/core/support_config.dart';
import 'package:buddy/core/support_launcher.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The first-run notice tells a new user where their requests go before they
/// type anything. It shows once, and again only after the data is erased.
void main() {
  late AppDatabase db;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<ProviderContainer> pump(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        Consumer(
          builder: (context, ref, _) => Center(
            child: TextButton(
              onPressed: () => showPrivacyNoticeIfNeeded(context, ref),
              child: const Text('open'),
            ),
          ),
        ),
        scaffold: true,
        locale: locale,
      ),
    );
    return c;
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('shows on first launch and records acknowledgement', (
    tester,
  ) async {
    final c = await pump(tester);
    await open(tester);

    expect(find.text('Before you start'), findsOneWidget);
    expect(
      find.textContaining('asingingbird runs no server that receives'),
      findsOneWidget,
    );

    await tester.tap(find.text('Continue'));
    await tester.pumpAndSettle();
    expect(find.text('Before you start'), findsNothing);
    expect(
      await c.read(settingsRepoProvider).getBool(kPrivacyNoticeSeenKey),
      isTrue,
    );
  });

  testWidgets('cannot be dismissed by tapping outside it', (tester) async {
    await pump(tester);
    await open(tester);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Before you start'), findsOneWidget);
  });

  testWidgets('does not show again once acknowledged', (tester) async {
    final c = await pump(tester);
    await c.read(settingsRepoProvider).setBool(kPrivacyNoticeSeenKey, true);
    await open(tester);
    expect(find.text('Before you start'), findsNothing);
  });

  // The owner's APP-32.2 A (2026-11-27): only the asingingbird sentence changes, to
  // the privacy policy's first point; the proxy stays out of the notice.
  for (final (locale, said, gone) in [
    (
      const Locale('en'),
      'Buddy has no analytics or tracking, and asingingbird runs no server that '
          'receives what you use in Buddy.',
      'sends nothing to asingingbird',
    ),
    (
      const Locale('zh'),
      'Buddy 没有任何分析或追踪，asingingbird 也没有接收你在 Buddy 中所用内容的服务器。',
      '不会向 asingingbird 发送任何内容',
    ),
  ]) {
    testWidgets('says asingingbird runs no server for what you use '
        '(${locale.languageCode})', (tester) async {
      await pump(tester, locale: locale);
      await open(tester);
      expect(find.text(said), findsOneWidget);
      expect(find.textContaining(gone), findsNothing);
    });
  }

  // The owner's APP-32.6 A (2026-11-27): Privacy policy says so when no app
  // opens the page, as About's row does, and the notice stays open.
  for (final (locale, message, title) in [
    (const Locale('en'), 'No app is set up to open that.', 'Before you start'),
    (const Locale('zh'), '没有可以打开该内容的应用。', '开始之前'),
  ]) {
    testWidgets('Privacy policy says no app opened it '
        '(${locale.languageCode})', (tester) async {
      SupportConfig.debugRunAs(
        SupportConfig(
          privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
        ),
      );
      addTearDown(SupportConfig.debugReset);
      final opened = <Uri>[];
      supportUriLauncher = (uri) async {
        opened.add(uri);
        return false;
      };
      addTearDown(() => supportUriLauncher = null);
      await pump(tester, locale: locale);
      await open(tester);

      final policy = locale.languageCode == 'en' ? 'Privacy policy' : '隐私政策';
      await tester.tap(find.text(policy));
      await tester.pumpAndSettle();

      expect(opened, [Uri.parse('https://example.com/privacy')]);
      expect(find.text(message), findsOneWidget);
      expect(find.text(title), findsOneWidget);
    });
  }

  testWidgets('Privacy policy says nothing when an app opens it', (
    tester,
  ) async {
    SupportConfig.debugRunAs(
      SupportConfig(
        privacyPolicy: PolicyUrl.tryParse('https://example.com/privacy'),
      ),
    );
    addTearDown(SupportConfig.debugReset);
    supportUriLauncher = (uri) async => true;
    addTearDown(() => supportUriLauncher = null);
    await pump(tester);
    await open(tester);
    await tester.tap(find.text('Privacy policy'));
    await tester.pumpAndSettle();
    expect(find.text('No app is set up to open that.'), findsNothing);
    expect(find.text('Before you start'), findsOneWidget);
  });
}
