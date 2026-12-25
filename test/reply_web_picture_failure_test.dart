import 'dart:async';
import 'dart:io';

import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_remote_content.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// The owner's CHAT-54.5 A (2026-11-25): a reply's web picture that fails
/// to load after Load image is pressed comes back as a chip, "Couldn't load
/// image: chart (host)" with the broken-picture icon the other viewers use,
/// and a tap on it fetches again. With no alt text the chips read "Load
/// image (host)" and "Couldn't load image (host)", with no double space. A
/// picture over the pixel limit gets the same chip instead of its alt text.

/// Answers each request with the next of [answers]: a status code, and for
/// 200 a small PNG. Counts the requests.
class _Site extends HttpOverrides {
  _Site(this.answers);
  final List<int> answers;
  var requests = 0;
  List<int> png = img.encodePng(img.Image(width: 40, height: 30));

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(this);
}

class _Client implements HttpClient {
  _Client(this.site);
  final _Site site;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    final status =
        site.answers[site.requests.clamp(0, site.answers.length - 1)];
    site.requests++;
    return _Request(status, status == 200 ? site.png : const []);
  }

  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.status, this.bytes);
  final int status;
  final List<int> bytes;
  @override
  Future<HttpClientResponse> close() async => _Response(status, bytes);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.statusCode, this.bytes);
  @override
  final int statusCode;
  final List<int> bytes;
  @override
  HttpHeaders get headers => _Headers();
  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(bytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Headers implements HttpHeaders {
  @override
  ContentType? get contentType => ContentType('image', 'png');
  @override
  String? value(String name) => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  Future<_Site> show(
    WidgetTester tester,
    String alt,
    List<int> answers, {
    String lang = 'en',
  }) async {
    final site = _Site(answers);
    final previous = HttpOverrides.current;
    HttpOverrides.global = site;
    addTearDown(() => HttpOverrides.global = previous);
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          body: AppMarkdown(
            // An IP literal: the fetcher's address check needs no DNS lookup.
            data: '![$alt](https://8.8.8.8/chart.png)',
            fontSize: 16,
          ),
        ),
        locale: Locale(lang),
      ),
    );
    return site;
  }

  Finder inPicture(Finder finder) =>
      find.descendant(of: find.byType(MarkdownRemoteImage), matching: finder);

  /// Taps the picture's chip and lets the fetch settle.
  Future<void> tapChip(WidgetTester tester) async {
    await tester.tap(find.byType(ActionChip));
    await tester.pump();
    for (
      var i = 0;
      i < 100 &&
          inPicture(
            find.byType(CircularProgressIndicator),
          ).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    // A fast failure must not be reported as an unhandled error.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }

  ActionChip chip(WidgetTester tester) =>
      tester.widget<ActionChip>(inPicture(find.byType(ActionChip)));

  for (final (lang, before, beforeNoAlt, failed, failedNoAlt) in [
    (
      'en',
      'Load image: chart (8.8.8.8)',
      'Load image (8.8.8.8)',
      "Couldn't load image: chart (8.8.8.8)",
      "Couldn't load image (8.8.8.8)",
    ),
    (
      'zh',
      '加载图片：chart（8.8.8.8）',
      '加载图片（8.8.8.8）',
      '无法加载图片：chart（8.8.8.8）',
      '无法加载图片（8.8.8.8）',
    ),
  ]) {
    testWidgets('$lang: a failed load comes back as a chip with the '
        'broken-picture icon, not the bare alt text', (tester) async {
      await show(tester, 'chart', [404], lang: lang);
      expect(find.text(before), findsOneWidget);
      await tapChip(tester);
      expect(find.text(failed), findsOneWidget);
      expect(find.text('chart'), findsNothing);
      final avatar = chip(tester).avatar! as Icon;
      expect(avatar.icon, AppIcons.pictureMissing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$lang: with no alt text the chips name only the site, with '
        'no double space, and a failure leaves the chip', (tester) async {
      await show(tester, '', [404], lang: lang);
      expect(find.text(beforeNoAlt), findsOneWidget);
      expect(find.textContaining('  '), findsNothing);
      await tapChip(tester);
      expect(find.text(failedNoAlt), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a tap on the failure chip fetches again, and a picture that '
      'comes shows', (tester) async {
    final site = await show(tester, 'chart', [404, 200]);
    await tapChip(tester);
    expect(site.requests, 1);
    expect(find.text("Couldn't load image: chart (8.8.8.8)"), findsOneWidget);
    await tapChip(tester);
    expect(site.requests, 2);
    expect(inPicture(find.byType(Image)), findsOneWidget);
    expect(inPicture(find.byType(ActionChip)), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a picture that fails again keeps its failure chip', (
    tester,
  ) async {
    final site = await show(tester, 'chart', [404]);
    await tapChip(tester);
    await tapChip(tester);
    expect(site.requests, 2);
    expect(find.text("Couldn't load image: chart (8.8.8.8)"), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a picture the engine cannot decode gets the failure chip too', (
    tester,
  ) async {
    final site = _Site([200]);
    final previous = HttpOverrides.current;
    HttpOverrides.global = site;
    addTearDown(() => HttpOverrides.global = previous);
    // Served as a PNG, but its pixels are cut off: the header reads, the
    // decode fails in the Image's errorBuilder.
    final whole = img.encodePng(img.Image(width: 40, height: 30));
    site.png = whole.sublist(0, 60);
    await tester.pumpWidget(
      l10nHost(
        const Scaffold(
          body: AppMarkdown(
            data: '![chart](https://8.8.8.8/chart.png)',
            fontSize: 16,
          ),
        ),
      ),
    );
    await tapChip(tester);
    for (var i = 0; i < 50; i++) {
      if (find
          .text("Couldn't load image: chart (8.8.8.8)")
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(find.text("Couldn't load image: chart (8.8.8.8)"), findsOneWidget);
    expect(find.text('chart'), findsNothing);
  });
}
