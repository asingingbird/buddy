import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/text_cut.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/call_repo.dart';
import 'package:buddy/features/share/share_conversation.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:buddy/ui/widgets/markdown_remote_content.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// A real one-colour 8-bit greyscale PNG of [width]×[height]; its rows of
/// zeros compress to almost nothing, as an image bomb's do.
Uint8List _greyPng(int width, int height) {
  final raw = Uint8List((width + 1) * height); // filter byte 0 + zero pixels
  final out = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String type, List<int> data) {
    final body = [...type.codeUnits, ...data];
    out
      ..add(_u32(data.length))
      ..add(body)
      ..add(_u32(_crc32(body)));
  }

  chunk('IHDR', [..._u32(width), ..._u32(height), 8, 0, 0, 0, 0]);
  chunk('IDAT', ZLibEncoder(level: 9).convert(raw));
  chunk('IEND', const []);
  return out.toBytes();
}

List<int> _u32(int v) => [v >> 24 & 255, v >> 16 & 255, v >> 8 & 255, v & 255];

/// [png] inside a one-image .ico, a format whose size the app's own header
/// parser doesn't read but the engine's codec does.
Uint8List _ico(Uint8List png) => Uint8List.fromList([
  0, 0, 1, 0, 1, 0, // ICONDIR: an icon with one image
  0, 0, 0, 0, 1, 0, 32, 0, // 256×256 in the entry (0), the PNG gives its own
  png.length & 255, png.length >> 8 & 255, png.length >> 16 & 255,
  png.length >> 24 & 255, // bytes in the image
  22, 0, 0, 0, // its offset
  ...png,
]);

int _crc32(List<int> bytes) {
  var crc = 0xFFFFFFFF;
  for (final b in bytes) {
    crc ^= b;
    for (var k = 0; k < 8; k++) {
      crc = crc & 1 != 0 ? 0xEDB88320 ^ (crc >> 1) : crc >> 1;
    }
  }
  return crc ^ 0xFFFFFFFF;
}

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

/// Taps "Load image" on a reply's web image served as [png] and waits for
/// the fetch to settle.
Future<void> _loadTappedImage(WidgetTester tester, Uint8List png) async {
  final previous = HttpOverrides.current;
  HttpOverrides.global = _ImageOverrides(png);
  addTearDown(() => HttpOverrides.global = previous);
  await tester.pumpWidget(
    l10nHost(
      const Scaffold(
        body: AppMarkdown(
          // An IP literal: the fetcher's address check needs no DNS lookup.
          data: '![chart](https://8.8.8.8/big.png)',
          fontSize: 16,
        ),
      ),
    ),
  );
  await tester.tap(find.byType(ActionChip));
  await tester.pump();
  for (
    var i = 0;
    i < 50 &&
        find
            .descendant(
              of: find.byType(MarkdownRemoteImage),
              matching: find.byType(CircularProgressIndicator),
            )
            .evaluate()
            .isNotEmpty;
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
}

void main() {
  group('CHAT-43: a tapped web image is decoded within bounds', () {
    // Its failure chip, not its bare alt text, since the owner's CHAT-54.5
    // A (2026-11-25).
    testWidgets('a 4097² picture is not decoded and shows its failure chip', (
      tester,
    ) async {
      final png = _greyPng(4097, 4097);
      expect(png.length, lessThan(100 * 1024)); // a small download
      await _loadTappedImage(tester, png);
      expect(
        find.descendant(
          of: find.byType(MarkdownRemoteImage),
          matching: find.byType(Image),
        ),
        findsNothing,
      );
      expect(find.text("Couldn't load image: chart (8.8.8.8)"), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a kept picture decodes in 256 pixel width steps', (
      tester,
    ) async {
      tester.view
        ..physicalSize = const Size(800, 600)
        ..devicePixelRatio = 2;
      addTearDown(tester.view.reset);
      await _loadTappedImage(tester, _greyPng(3000, 20));
      final image = find.descendant(
        of: find.byType(MarkdownRemoteImage),
        matching: find.byType(Image),
      );
      expect(image, findsOneWidget);
      final provider = tester.widget<Image>(image).image;
      expect(provider, isA<ResizeImage>());
      expect((provider as ResizeImage).width, 1024);
      // Decode rounds upward; drawing still fits the reply's width.
      final raw = find.descendant(of: image, matching: find.byType(RawImage));
      for (
        var i = 0;
        i < 50 && tester.widget<RawImage>(raw).image == null;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(tester.widget<RawImage>(raw).image!.width, 1024);
      // It still fills the reply's width, as the whole picture did.
      expect(tester.getSize(image).width, 400);
      final bitmap = tester.widget<RawImage>(raw).image;
      tester.view.physicalSize = const Size(780, 600);
      await tester.pump();
      expect((tester.widget<Image>(image).image as ResizeImage).width, 1024);
      expect(tester.widget<RawImage>(raw).image, same(bitmap));
      expect(tester.widget<Image>(image).gaplessPlayback, isTrue);
      expect(tester.getSize(image).width, 390);
      // Crossing a bucket keeps the old decoded picture in the first frame.
      tester.view.physicalSize = const Size(1100, 600);
      await tester.pump();
      expect((tester.widget<Image>(image).image as ResizeImage).width, 1280);
      expect(tester.widget<RawImage>(raw).image, same(bitmap));
    });

    testWidgets('an .ico picture is still shown, decoded within bounds', (
      tester,
    ) async {
      await _loadTappedImage(tester, _ico(_greyPng(300, 20)));
      final image = find.descendant(
        of: find.byType(MarkdownRemoteImage),
        matching: find.byType(Image),
      );
      expect(image, findsOneWidget);
      expect(tester.widget<Image>(image).image, isA<ResizeImage>());
      expect(find.text('chart'), findsNothing);
    });

    testWidgets('an .ico holding a 4097² picture shows its failure chip', (
      tester,
    ) async {
      await _loadTappedImage(tester, _ico(_greyPng(4097, 4097)));
      expect(
        find.descendant(
          of: find.byType(MarkdownRemoteImage),
          matching: find.byType(Image),
        ),
        findsNothing,
      );
      expect(find.text("Couldn't load image: chart (8.8.8.8)"), findsOneWidget);
    });
  });

  group('CHAT-44 line 1: cuts keep whole emoji', () {
    // The emoji's first half is the last unit before each cut.
    final emoji = '\u{1F600}';

    testWidgets('the Outline row shows the prompt, not a "�"', (tester) async {
      final prompt = '${'a' * 68}$emoji and the rest of a long prompt';
      final controller = FollowingListController();
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: FollowingListView<String>(
              items: [prompt],
              idOf: (s) => s,
              controller: controller,
              outlineOf: (s) => s,
              itemBuilder: (_, s, _) => const SizedBox(height: 40),
            ),
          ),
        ),
      );
      controller.showOutline();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('${'a' * 68}…'), findsOneWidget);
    });

    test('a share file name', () {
      expect(shareFileName('${'a' * 79}$emoji trip'), 'a' * 79);
    });

    test('a Call title', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      expect(
        CallRepo(db).callSessionTitle(const [], topic: '${'a' * 59}$emoji b'),
        '${'a' * 59}…',
      );
    });

    test('the shared cut', () {
      expect(prefixKeepingPairs('ab${emoji}c', 3), 'ab');
      expect(prefixKeepingPairs('ab${emoji}c', 4), 'ab$emoji');
      expect(prefixKeepingPairs('abc', 9), 'abc');
      expect(prefixKeepingPairs('abc', 0), '');
    });
  });
}
