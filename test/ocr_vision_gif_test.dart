import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_engine.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/hidden_details_samples.dart';
import 'support/photo_samples.dart';

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    providers: [
      ent.Provider(
        id: 'cloud',
        name: 'Cloud',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.invalid',
        keyRef: 'cloud.key',
      ),
    ],
    models: [
      ent.Model(
        id: 'vision',
        providerId: 'cloud',
        apiName: 'vision',
        displayName: 'Vision Reader',
        kind: ModelKind.chat,
        caps: ent.ModelCapabilities(vision: true),
      ),
    ],
  );
}

/// Keeps pictures in memory.
class _Store extends AttachmentStore {
  _Store(super.db);
  final _pictures = <String, Uint8List>{};
  @override
  Future<String> saveReference({
    required Uint8List bytes,
    required String mime,
  }) async {
    final id = 'picture-${_pictures.length}';
    _pictures[id] = bytes;
    return id;
  }

  @override
  Future<Uint8List?> bytesOf(String id) async => _pictures[id];
  @override
  Future<void> incRef(String id) async {}
  @override
  Future<void> decRef(String id) async {}
}

class _Local extends OcrService {
  _Local() : super(resolveModel: () async => null);
  @override
  Future<void> prewarm() async {}
}

class _Vision implements LlmService {
  final requests = <ChatTurnRequest>[];

  @override
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {LlmCancelToken? cancel}) {
    requests.add(req);
    return Stream.value(const TextDelta('Sale'));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// [gif] with [extensions] after its screen descriptor and colour table.
Uint8List _withExtensions(Uint8List gif, List<List<int>> extensions) {
  final colours = gif[10] & 0x80 != 0 ? 3 << ((gif[10] & 7) + 1) : 0;
  final head = 13 + colours;
  return Uint8List.fromList([
    ...gif.take(head),
    for (final extension in extensions) ...extension,
    ...gif.skip(head),
  ]);
}

/// A GIF application extension named [name] holding [data] in sub-blocks.
List<int> _application(String name, List<int> data) => [
  0x21,
  0xff,
  11,
  ...ascii.encode(name),
  for (var at = 0; at < data.length; at += 255) ...[
    (data.length - at).clamp(0, 255),
    ...data.skip(at).take(255),
  ],
  0,
];

/// The extensions [gifWithDetails] adds: XMP as GIFs hold it (the packet,
/// then its magic trailer) and a comment.
final _details = [
  [
    ..._application('XMP DataXMP', []).take(14),
    ...utf8.encode('<x:xmpmeta>New York $hiddenTime</x:xmpmeta>'),
    1,
    for (var i = 255; i >= 0; i--) i,
    0,
  ],
  [0x21, 0xfe, 10, ...ascii.encode(hiddenCamera), 0],
];

/// A 64 x 32 GIF of two frames: the first a gradient, as text on a sign or
/// a screen recording's first frame; the second black.
Uint8List _animatedGif() {
  final first = img.Image(width: 64, height: 32);
  for (final pixel in first) {
    pixel
      ..r = pixel.x * 4
      ..g = pixel.y * 8
      ..b = 255 - pixel.x * 4;
  }
  final second = img.Image(width: 64, height: 32)
    ..clear(img.ColorRgb8(0, 0, 0));
  first.addFrame(second);
  return img.encodeGif(first);
}

/// A 40 x 20 GIF of two frames, each 20 x 20 on the canvas's right half.
Uint8List _halfFrameGif() {
  final frame = img.Image(width: 20, height: 20)
    ..clear(img.ColorRgb8(0, 0, 255));
  final one = img.encodeGif(frame);
  final at = [
    for (var i = 13; i < one.length - 1; i++)
      if (one[i] == 0x21 && one[i + 1] == 0xf9) i,
  ].first;
  ByteData.sublistView(one)
    ..setUint16(6, 40, Endian.little)
    ..setUint16(at + 9, 20, Endian.little);
  final block = one.sublist(at, one.length - 1);
  return Uint8List.fromList([
    ...one.sublist(0, one.length - 1),
    ...block,
    0x3b,
  ]);
}

/// Checks on-device OCR reads [sent] as it reads [picked]: the same
/// colour at every pixel.
void _expectReadAlike(List<int> sent, Uint8List picked) {
  final a = decodeOcrImage(Uint8List.fromList(sent))!;
  final b = decodeOcrImage(picked)!;
  _expectSamePixels(a, b);
}

/// Whether [sent] and [read] have the same colour at every pixel.
void _expectSamePixels(img.Image sent, img.Image read) {
  expect([sent.width, sent.height], [read.width, read.height]);
  for (var y = 0; y < read.height; y++) {
    for (var x = 0; x < read.width; x++) {
      final a = sent.getPixel(x, y), b = read.getPixel(x, y);
      expect([a.r, a.g, a.b], [b.r, b.g, b.b], reason: 'pixel ($x, $y)');
    }
  }
}

/// The owner's TR-49.3 A (2026-11-28): OCR's vision engine sent a GIF as
/// picked, as image/gif, which Gemini doesn't take and OpenAI takes only
/// still; it now sends a PNG of its first frame, the frame on-device OCR
/// reads, carrying only its pixels and colour profile, as every picture
/// Buddy makes again. A JPEG, PNG or WebP still goes as picked.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late _Vision vision;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    vision = _Vision();
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
        providersControllerProvider.overrideWith(_Providers.new),
        ocrServiceProvider.overrideWithValue(_Local()),
        llmServiceProvider.overrideWithValue(vision),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.ready()),
        ),
      ],
    );
    container.read(appLocalizationsProvider);
    container.read(notificationServiceProvider);
    await container.read(ocrEngineProvider.notifier).ready;
    await container.read(ocrVisionModelProvider.notifier).set('cloud/vision');
    await container.read(ocrEngineProvider.notifier).set(OcrEngineKind.vision);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  /// What the vision model is sent for [picture], picked as [mime].
  Future<InlineImagePart> sends(Uint8List picture, String mime) async {
    vision.requests.clear();
    await container
        .read(ocrToolControllerProvider.notifier)
        .recognize(picture, mime: mime);
    expect(container.read(ocrToolControllerProvider).latest!.text, 'Sale');
    return vision.requests.single.messages
        .expand((m) => m.parts)
        .whereType<InlineImagePart>()
        .single;
  }

  /// Checks [sent] is a still PNG: its picture's chunks and [chunks] only,
  /// one frame, nothing of [_details].
  img.Image expectStillPng(
    InlineImagePart sent, {
    Set<String> chunks = const {},
  }) {
    final bytes = Uint8List.fromList(sent.bytes);
    expect(sent.mime, 'image/png');
    expect(bytes.sublist(0, 8), [
      0x89,
      0x50,
      0x4E,
      0x47,
      0x0D,
      0x0A,
      0x1A,
      0x0A,
    ]);
    final types = {for (final (type, _) in chunksOf(bytes, png: true)) type};
    expect(
      types.difference({'IHDR', 'PLTE', 'tRNS', 'IDAT', 'IEND', ...chunks}),
      isEmpty,
      reason: '$types',
    );
    expect(types, containsAll(chunks));
    final png = img.decodePng(bytes)!;
    expect(png.numFrames, 1);
    expect(detailsIn(bytes), isEmpty);
    return png;
  }

  test('an animated GIF with XMP and a comment goes as a PNG of the frame '
      'on-device OCR reads, with nothing else of it', () async {
    final gif = _withExtensions(_animatedGif(), _details);
    expect(img.decodeGif(gif)!.numFrames, 2);
    expect(detailsIn(gif), isNotEmpty);
    final sent = await sends(gif, 'image/gif');
    expectStillPng(sent);
    _expectReadAlike(sent.bytes, gif);
    // The card keeps the GIF as picked.
    final card = container.read(ocrToolControllerProvider).latest!;
    expect(card.imageMime, 'image/gif');
  });

  for (final (where, tagged) in [
    (
      'before its frames, after its XMP and comment',
      () => _withExtensions(_animatedGif(), [
        ..._details,
        _application('ICCRGBG1012', adobeRgbProfile),
      ]),
    ),
    (
      'after its frames',
      () {
        final gif = _withExtensions(_animatedGif(), _details);
        return Uint8List.fromList([
          ...gif.take(gif.length - 1),
          ..._application('ICCRGBG1012', adobeRgbProfile),
          0x3b,
        ]);
      },
    ),
  ]) {
    test('a GIF tagged Adobe RGB ($where) keeps that profile, the one '
        'detail a picture Buddy makes again keeps', () async {
      final gif = tagged();
      expect(img.decodeGif(gif)!.numFrames, 2);
      final sent = await sends(gif, 'image/gif');
      expectStillPng(sent, chunks: {'iCCP'});
      expect(profileOf(Uint8List.fromList(sent.bytes)), adobeRgbProfile);
      _expectReadAlike(sent.bytes, gif);
    });
  }

  test('a GIF tagged with a profile for other pixels (CMYK) goes without '
      'it', () async {
    final gif = _withExtensions(_animatedGif(), [
      _application('ICCRGBG1012', cmykProfile),
    ]);
    expectStillPng(await sends(gif, 'image/gif'));
  });

  test('a GIF the image package can\'t read goes as it was picked, as any '
      'picture within the limits', () {
    final gif = _animatedGif();
    // Its screen descriptor and colour table, and no frame.
    final colours = gif[10] & 0x80 != 0 ? 3 << ((gif[10] & 7) + 1) : 0;
    final damaged = Uint8List.fromList([...gif.take(13 + colours), 0x3b]);
    expect(img.decodeGif(damaged), isNull);
    expect(fitVisionImage(damaged), same(damaged));
  });

  test('a GIF whose first frame covers half its canvas goes as that canvas, '
      'one frame', () async {
    final gif = _halfFrameGif();
    expect(img.decodeGif(gif)!.numFrames, 2);
    final sent = await sends(gif, 'image/gif');
    final png = expectStillPng(sent);
    expect([png.width, png.height], [40, 20]);
    _expectReadAlike(sent.bytes, gif);
  });

  test('a long GIF is decoded as far as its first frame', () async {
    final gif = _animatedGif();
    final budget = img.Decoder.defaultMaxPixels;
    // Room for one canvas: decoding both frames fails.
    img.Decoder.defaultMaxPixels = 64 * 32;
    addTearDown(() => img.Decoder.defaultMaxPixels = budget);
    expect(() => img.decodeImage(gif), throwsA(isA<img.ImageException>()));
    final png = img.decodePng(Uint8List.fromList(fitVisionImage(gif)))!;
    expect([png.width, png.height, png.numFrames], [64, 32, 1]);
  });

  test('a GIF over 8000 px goes as a PNG at 8000 px', () {
    final gif = img.encodeGif(
      img.Image(width: 8100, height: 4)..clear(img.ColorRgb8(0, 0, 255)),
    );
    final fitted = fitVisionImage(gif);
    expect(fitted.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
    final png = img.decodePng(fitted)!;
    expect([png.width, png.numFrames], [8000, 1]);
    final pixel = png.getPixel(4000, 1);
    expect([pixel.r, pixel.g, pixel.b], [0, 0, 255]);
  });

  for (final (name, picture, mime) in [
    ('a JPEG', jpegWithDetails(), 'image/jpeg'),
    ('a PNG', pngWithDetails(), 'image/png'),
    ('a WebP', webpWithDetails(), 'image/webp'),
  ]) {
    test(
      '$name within the limits still goes as picked, byte for byte',
      () async {
        final sent = await sends(picture, mime);
        expect(sent.mime, mime);
        expect(sent.bytes, picture);
      },
    );
  }
}
