import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/markdown_remote_content.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Answers every request with [bytes] as a PNG, as a site serving the
/// picture would; the app's own fetcher runs on top unchanged.
class _ImageOverrides extends HttpOverrides {
  _ImageOverrides(this.bytes);
  final Uint8List bytes;
  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(bytes);
}

class _Client implements HttpClient {
  _Client(this.bytes);
  final Uint8List bytes;
  @override
  Future<HttpClientRequest> getUrl(Uri url) async => _Request(bytes);
  @override
  void close({bool force = false}) {}
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Request implements HttpClientRequest {
  _Request(this.bytes);
  final Uint8List bytes;
  @override
  Future<HttpClientResponse> close() async => _Response(bytes);
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(this.bytes);
  final Uint8List bytes;
  @override
  int get statusCode => 200;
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

/// Taps "Load image" on a reply's web image served as [png] and waits until
/// it is drawn.
Future<Finder> _loadTappedImage(WidgetTester tester, Uint8List png) async {
  final previous = HttpOverrides.current;
  HttpOverrides.global = _ImageOverrides(png);
  addTearDown(() => HttpOverrides.global = previous);
  await tester.pumpWidget(
    l10nHost(
      const Scaffold(
        body: SingleChildScrollView(
          child: AppMarkdown(
            // An IP literal: the fetcher's address check needs no DNS lookup.
            data: '![chart](https://8.8.8.8/chart.png)',
            fontSize: 16,
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byType(ActionChip));
  await tester.pump();
  final image = find.descendant(
    of: find.byType(MarkdownRemoteImage),
    matching: find.byType(Image),
  );
  for (var i = 0; i < 100 && image.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  return image;
}

void main() {
  testWidgets('IMP-50 a picture narrower than the window decodes once while '
      'the window grows', (tester) async {
    tester.view
      ..physicalSize = const Size(800, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(
      () async => Uint8List.fromList(
        img.encodePng(img.Image(width: 1000, height: 4000)),
      ),
    );
    final image = await _loadTappedImage(tester, png!);
    expect(image, findsOneWidget);
    final keys = <Object>{};
    final widths = <int?>{};
    for (var width = 800.0; width <= 1600; width += 40) {
      tester.view.physicalSize = Size(width, 900);
      await tester.pump();
      final provider = tester.widget<Image>(image).image as ResizeImage;
      widths.add(provider.width);
      keys.add(
        (await tester.runAsync(
          () => provider.obtainKey(ImageConfiguration.empty),
        ))!,
      );
    }
    // One decode, at the picture's own width, for the whole drag.
    expect(keys, hasLength(1), reason: 'decode widths $widths');
    expect(widths, {1000});
  });

  testWidgets('IMP-50 a picture wider than its step still decodes in steps', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(800, 900)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final png = await tester.runAsync(
      () async =>
          Uint8List.fromList(img.encodePng(img.Image(width: 3000, height: 20))),
    );
    final image = await _loadTappedImage(tester, png!);
    expect((tester.widget<Image>(image).image as ResizeImage).width, 1024);
    tester.view.physicalSize = const Size(1100, 900);
    await tester.pump();
    expect((tester.widget<Image>(image).image as ResizeImage).width, 1280);
  });
}
