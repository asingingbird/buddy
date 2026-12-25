import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/mcp_server_repo.dart';
import 'package:buddy/data/secure/file_secure_key_store.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/mcp_chat_tools.dart';
import 'package:buddy/features/chat/mcp_tool_widgets.dart';
import 'package:buddy/services/mcp/mcp_server_service.dart';
import 'package:buddy/services/mcp/mcp_tool_source.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// Fourteenth-review fixes in MCP data: the details sheet's images decode at
/// the size they are drawn (REG-260), and a missing token is not a key the
/// store failed to read (REG-263 line 15).
void main() {
  group('a step image in the details sheet', () {
    Future<(Size decoded, Size box)> show(
      WidgetTester tester,
      int width,
      int height,
    ) async {
      final png = await tester.runAsync(() async {
        final image = img.Image(width: width, height: height, numChannels: 1);
        img.fill(image, color: img.ColorUint8.rgb(200, 200, 200));
        return Uint8List.fromList(img.encodePng(image, level: 1));
      });
      final step = ToolStep.of(
        serverId: 's',
        server: 'Pictures',
        tool: 'pic',
        ok: true,
        images: [ToolImage(data: base64Encode(png!), mime: 'image/png')],
      );
      expect(step.images, hasLength(1));
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        l10nHost(
          SizedBox(
            height: 844,
            child: McpToolStepDetails(step: step, fontSize: 15),
          ),
          scaffold: true,
        ),
      );
      await tester.pump();
      final finder = find.byType(Image);
      final widget = tester.widget<Image>(finder);
      final info = await tester.runAsync(() {
        final done = Completer<ImageInfo>();
        widget.image
            .resolve(createLocalImageConfiguration(tester.element(finder)))
            .addListener(
              ImageStreamListener(
                (info, _) => done.complete(info),
                onError: done.completeError,
              ),
            );
        return done.future.timeout(const Duration(seconds: 60));
      });
      await tester.pump();
      final decoded = Size(
        info!.image.width.toDouble(),
        info.image.height.toDouble(),
      );
      return (decoded, tester.getSize(finder));
    }

    // The sheet's column is 358 px wide at 390 px; images are at most 320 px
    // high, painted to fit their box (BoxFit.contain). At DPR 3 the box is at
    // most 1074 × 960 pixels. The boxes asserted are the ones the code before
    // the fix laid out, so nothing drawn changes.
    testWidgets('a large image decodes no larger than its box at the screen '
        "'s pixel ratio, and is laid out as before (REG-260)", (tester) async {
      final (decoded, box) = await show(tester, 2400, 1600);
      expect(box.width, moreOrLessEquals(358));
      expect(box.height, moreOrLessEquals(358 / 1.5));
      expect(decoded.width, lessThanOrEqualTo(358 * 3));
      expect(decoded.height, lessThanOrEqualTo(320 * 3));
      expect(
        decoded.width / decoded.height,
        moreOrLessEquals(1.5, epsilon: .01),
      );
    });

    testWidgets('a tall image keeps its 320 px high box and decodes at most '
        '960 pixels high', (tester) async {
      final (decoded, box) = await show(tester, 400, 4000);
      expect(box, const Size(358, 320));
      expect(decoded.height, lessThanOrEqualTo(320 * 3));
      expect(
        decoded.width / decoded.height,
        moreOrLessEquals(.1, epsilon: .01),
      );
    });

    testWidgets('a small image decodes at its own size, in the same box', (
      tester,
    ) async {
      final (decoded, box) = await show(tester, 200, 100);
      expect(decoded, const Size(200, 100));
      expect(box, const Size(358, 179));
    });

    // Each build decoded the picture again, and the image cache keys a
    // MemoryImage by its bytes' identity, so each return to Output and each
    // opening added a cache entry per picture holding its whole file
    // (CHAT-57 line 7, as CHAT-52 for stored pictures).
    testWidgets('each picture keeps one cache key over Input, Output and a '
        'second opening', (tester) async {
      final png = await tester.runAsync(
        () async => Uint8List.fromList(
          img.encodePng(img.Image(width: 60, height: 40), level: 1),
        ),
      );
      final step = ToolStep.of(
        serverId: 's',
        server: 'Pictures',
        tool: 'pic',
        ok: true,
        output: 'Here they are.',
        images: [
          for (var i = 0; i < 2; i++)
            ToolImage(data: base64Encode(png!), mime: 'image/png'),
        ],
      );
      List<ImageProvider> shown() => [
        for (final image in tester.widgetList<Image>(find.byType(Image)))
          image.image,
      ];
      Future<void> open() async {
        await tester.pumpWidget(
          l10nHost(
            SizedBox(
              height: 844,
              child: McpToolStepDetails(step: step, fontSize: 15),
            ),
            scaffold: true,
          ),
        );
        await tester.pump();
      }

      await open();
      final first = shown();
      expect(first, hasLength(2));
      expect(first[0], isNot(first[1]));
      await tester.tap(find.textContaining('Input'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Output'));
      await tester.pumpAndSettle();
      expect(shown(), first);
      await tester.pumpWidget(const SizedBox());
      await open();
      expect(shown(), first);
    });
  });

  // Follow-up R2: a PNG has no scaled decode, so a picture with too many
  // pixels is never decoded. Only its header is read; these files are
  // headers alone, as cheap as such a picture's compressed bytes.
  group('a step image with too many pixels', () {
    Uint8List png(int width, int height) {
      final bytes = BytesBuilder()
        ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        ..add(const [0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
      final size = ByteData(8)
        ..setUint32(0, width)
        ..setUint32(4, height);
      bytes
        ..add(size.buffer.asUint8List())
        ..add(const [8, 6, 0, 0, 0, 0, 0, 0, 0]);
      return bytes.takeBytes();
    }

    String header(int width, int height) => base64Encode(png(width, height));

    // An .ico of one entry holding a PNG, the checker's shape (R4). The
    // entry's 0 × 0 means "256 or more"; the real size is the PNG's.
    String ico(int width, int height) {
      final inner = png(width, height);
      final entry = ByteData(16)
        ..setUint16(4, 1, Endian.little)
        ..setUint16(6, 32, Endian.little)
        ..setUint32(8, inner.length, Endian.little)
        ..setUint32(12, 22, Endian.little);
      return base64Encode([
        0, 0, 1, 0, 1, 0, //
        ...entry.buffer.asUint8List(),
        ...inner,
      ]);
    }

    test('is not kept with a new step and counts as left out', () {
      final step = mcpStepOf(
        ToolRan(
          'pics__draw',
          query: '',
          ok: true,
          engineId: '',
          detail: '',
          serverId: 's',
          toolTitle: 'Draw',
          images: [
            ToolImage(data: header(8000, 8000), mime: 'image/png'),
            ToolImage(data: header(4096, 4096), mime: 'image/png'),
          ],
        ),
        const {'s': 'Pictures'},
      )!;
      expect(step.images.map((i) => i.data), [header(4096, 4096)]);
      expect(step.imagesLeftOut, 1);
    });

    testWidgets('a saved one shows nothing, like an image that cannot be '
        'read', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          SizedBox(
            height: 844,
            child: McpToolStepDetails(
              step: ToolStep(
                serverId: 's',
                server: 'Pictures',
                tool: 'Draw',
                ok: true,
                images: [
                  ToolImage(data: header(16384, 16384), mime: 'image/png'),
                ],
              ),
              fontSize: 15,
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pump();
      expect(find.byType(Image), findsNothing);
    });

    // Second follow-up R4: a picture whose size Buddy can't read from its
    // header (an .ico, or any format it doesn't parse) is never decoded: the
    // engine would decode it whole to find out. Third follow-up: it is left
    // out silently, as the sheet draws nothing for an unreadable image.
    test('one whose size its header does not give, like an .ico, is not kept '
        'either, and is not called too large', () {
      final step = mcpStepOf(
        ToolRan(
          'pics__draw',
          query: '',
          ok: true,
          engineId: '',
          detail: '',
          serverId: 's',
          toolTitle: 'Draw',
          images: [
            ToolImage(data: ico(6000, 6000), mime: 'image/x-icon'),
            ToolImage(data: ico(16, 16), mime: 'image/x-icon'),
            ToolImage(data: header(16, 16), mime: 'image/png'),
          ],
        ),
        const {'s': 'Pictures'},
      )!;
      expect(step.images.map((i) => i.data), [header(16, 16)]);
      expect(step.imagesLeftOut, 0);
    });

    // Third follow-up R5: a GIF's frame can be larger than its logical
    // screen, and decoders grow the canvas to it. The checker's shape: a
    // 16 × 16 screen holding a 6000 × 6000 frame.
    String gif(int screen, int frame) => base64Encode([
      ...'GIF89a'.codeUnits,
      screen & 0xFF, screen >> 8, screen & 0xFF, screen >> 8, 0, 0, 0, //
      0x2C, 0, 0, 0, 0, frame & 0xFF, frame >> 8, frame & 0xFF, frame >> 8, 0,
      8, 0, // LZW minimum code size, then no data
      0x3B,
    ]);

    test('a GIF whose frame is over the cap is left out as too large, '
        'whatever its screen says', () {
      final step = mcpStepOf(
        ToolRan(
          'pics__draw',
          query: '',
          ok: true,
          engineId: '',
          detail: '',
          serverId: 's',
          toolTitle: 'Draw',
          images: [
            ToolImage(data: gif(16, 6000), mime: 'image/gif'),
            ToolImage(data: gif(64, 64), mime: 'image/gif'),
          ],
        ),
        const {'s': 'Pictures'},
      )!;
      expect(step.images.map((i) => i.data), [gif(64, 64)]);
      expect(step.imagesLeftOut, 1);
    });

    testWidgets('an SVG step image gets no "too large" note', (tester) async {
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
          '<rect width="40" height="20"/></svg>';
      final step = mcpStepOf(
        ToolRan(
          'charts__draw',
          query: '',
          ok: true,
          engineId: '',
          detail: '',
          serverId: 's',
          toolTitle: 'Chart',
          images: [
            ToolImage(
              data: base64Encode(utf8.encode(svg)),
              mime: 'image/svg+xml',
            ),
          ],
        ),
        const {'s': 'Charts'},
      )!;
      expect(step.images, isEmpty);
      expect(step.imagesLeftOut, 0);
      await tester.pumpWidget(
        l10nHost(
          SizedBox(
            height: 844,
            child: McpToolStepDetails(step: step, fontSize: 15),
          ),
          scaffold: true,
        ),
      );
      await tester.pump();
      expect(find.textContaining('too large'), findsNothing);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('a saved .ico shows nothing', (tester) async {
      await tester.pumpWidget(
        l10nHost(
          SizedBox(
            height: 844,
            child: McpToolStepDetails(
              step: ToolStep(
                serverId: 's',
                server: 'Pictures',
                tool: 'Draw',
                ok: true,
                images: [
                  ToolImage(data: ico(6000, 6000), mime: 'image/x-icon'),
                ],
              ),
              fontSize: 15,
            ),
          ),
          scaffold: true,
        ),
      );
      await tester.pump();
      expect(find.byType(Image), findsNothing);
    });
  });

  test('a server whose token is missing offers nothing and raises no '
      'key-store notice (REG-263 line 15)', () async {
    final root = await Directory.systemTemp.createTemp('r67-mcp-keys-');
    addTearDown(() => root.delete(recursive: true));
    var notices = 0;
    final keys = FileSecureKeyStore(
      resolvePath: () async => '${root.path}/secure_store.enc',
      onKeyMissing: () => notices++,
    );
    // Another key is saved, so the store's file exists.
    await keys.write('provider.p.key', 'sk-x');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = McpServerRepo(db);
    final github = McpServerConfig(
      id: 'mcp-617417417417',
      title: 'GitHub',
      url: 'https://api.githubcopilot.com/mcp/',
      authKind: McpAuthKind.bearer,
      toolPolicy: const {'t': McpToolPolicy(on: true, hash: 'h')},
      createdAt: DateTime(2026),
    );
    await repo.upsert(github);
    final requests = <Uri>[];
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options.uri);
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
    final service = McpServerService(repo: repo, keys: keys, dio: dio);
    addTearDown(service.dispose);

    expect(await service.toolsForTurn({github.id}), isEmpty);
    expect(await service.toolsForTurn({github.id}), isEmpty);
    await expectLater(
      service.tools(github),
      throwsA(isA<McpMissingSecretException>()),
    );
    expect(notices, 0);
    expect(requests, isEmpty);

    // A token that is there is still read.
    await keys.write(github.keyRef, 'github_pat_X');
    await service.toolsForTurn({github.id});
    expect(requests, isNotEmpty);
    expect(notices, 0);
  });
}
