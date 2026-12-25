import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_remote_content.dart';
import 'package:buddy/ui/widgets/sources_section.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher_platform_interface/link.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _RecordingLauncher extends UrlLauncherPlatform {
  final opened = <String>[];
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    opened.add(url);
    return true;
  }
}

class _FailedLauncher extends UrlLauncherPlatform {
  _FailedLauncher(this.throws);
  final bool throws;
  @override
  LinkDelegate? get linkDelegate => null;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    if (throws) throw StateError('platform failure');
    return false;
  }
}

void main() {
  for (final url in [
    'docs/arch.png',
    'data:image/png;base64,AA==',
    'file:///tmp/image',
  ]) {
    testWidgets('unsupported $url keeps image alt text without an asset load', (
      tester,
    ) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: AppMarkdown(
              data: 'See ![architecture diagram]($url) here.',
              fontSize: 16,
            ),
          ),
        ),
      );
      expect(find.text('architecture diagram'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final throws in [false, true]) {
    testWidgets(
      'link launch failure reports a localized top toast throws=$throws',
      (tester) async {
        final original = UrlLauncherPlatform.instance;
        UrlLauncherPlatform.instance = _FailedLauncher(throws);
        addTearDown(() => UrlLauncherPlatform.instance = original);
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      openMarkdownLink(context, 'https://example.com'),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        // No View on a saved toast (owner, 2026-11-13, TOAST-2 A); Dismiss
        // keeps its 48 px target.
        final l10n = lookupAppLocalizations(const Locale('en'));
        expect(find.text(l10n.actionView), findsNothing);
        final dismiss = find.ancestor(
          of: findTooltip(l10n.actionDismiss),
          matching: find.byType(IconButton),
        );
        expect(tester.getSize(dismiss).height, greaterThanOrEqualTo(48));
        expect(
          container.read(notificationServiceProvider).single.message,
          'No app is set up to open that.',
        );
        expect(find.text('No app is set up to open that.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  // A link in a reply, a Sources row or the Air quality sheet's token button
  // that no app opens says what the rest of the app says for the same
  // failure: About's sentence, or for an email link Report's, naming the
  // address (owner, 2026-11-28, XC-72.4 A).
  group('no app opens it', () {
    late ProviderContainer container;
    setUp(() {
      final original = UrlLauncherPlatform.instance;
      UrlLauncherPlatform.instance = _FailedLauncher(false);
      addTearDown(() => UrlLauncherPlatform.instance = original);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      container = ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      addTearDown(container.dispose);
    });

    for (final (locale, web, mail) in [
      (
        'en',
        'No app is set up to open that.',
        'No email app is set up. Write to someone@example.com instead.',
      ),
      ('zh', '没有可以打开该内容的应用。', '没有可以发送邮件的应用。你可以直接发邮件至 someone@example.com。'),
    ]) {
      for (final (what, link, said) in [
        ('a web link', '[the report](https://example.com/r)', web),
        ('an email link', '[the report](mailto:someone@example.com)', mail),
        (
          'an email link with a subject',
          '[the report](mailto:someone@example.com?subject=Hi)',
          mail,
        ),
      ]) {
        testWidgets('$locale: $what in a reply says “$said”', (tester) async {
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              Scaffold(
                body: AppMarkdown(data: 'Read $link here.', fontSize: 16),
              ),
              locale: Locale(locale),
            ),
          );
          await tester.tapOnText(find.textRange.ofSubstring('the report'));
          await tester.pumpAndSettle();
          expect(
            container.read(notificationServiceProvider).single.message,
            said,
          );
          expect(find.text(said), findsOneWidget);
        });
      }

      testWidgets('$locale: a Sources row says “$web”', (tester) async {
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const SourcesSection(
              sources: [
                SourceAttribution(
                  title: 'Open-Meteo',
                  url: 'https://open-meteo.com',
                  contribution: SourceContribution.forecast,
                ),
              ],
            ),
            locale: Locale(locale),
            scaffold: true,
          ),
        );
        await tester.tap(find.text('Open-Meteo'));
        await tester.pumpAndSettle();
        expect(container.read(notificationServiceProvider).single.message, web);
      });
    }
  });
  testWidgets(
    'remote markdown images do not create network images on rendering',
    (tester) async {
      await tester.pumpWidget(
        l10nHost(
          const Scaffold(
            body: AppMarkdown(
              data:
                  '![photo](https://example.com/image.png) ![insecure](http://example.com/x)',
              fontSize: 16,
            ),
          ),
        ),
      );
      expect(find.byType(MarkdownRemoteImage), findsNWidgets(2));
      expect(find.byType(Image), findsNothing);
    },
  );
  for (final url in [
    'http://example.com',
    'file://host/share',
    'smb://host/share',
  ]) {
    testWidgets('$url requires confirmation before launch', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => openMarkdownLink(context, url),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text(url), findsOneWidget);
    });

    // The dialog is all that stands between a reply's link (a model's text,
    // which can repeat a web page's) and opening it (CHAT-65 line 8).
    testWidgets('$url in a reply: Cancel opens nothing, Open link opens it', (
      tester,
    ) async {
      final previous = UrlLauncherPlatform.instance;
      final launcher = _RecordingLauncher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = previous);
      await tester.pumpWidget(
        l10nHost(
          Scaffold(
            body: AppMarkdown(data: 'See [the page]($url) here.', fontSize: 16),
          ),
        ),
      );
      await tester.tapOnText(find.textRange.ofSubstring('the page'));
      await tester.pumpAndSettle();
      expect(find.text('Open this link?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(launcher.opened, isEmpty);

      await tester.tapOnText(find.textRange.ofSubstring('the page'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open link'));
      await tester.pumpAndSettle();
      expect(launcher.opened, [url]);
    });
  }
}
