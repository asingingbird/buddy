import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase, Attachment;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'r80_photo_test.dart' show CaptureChat, photo;

const _gps = 'GPS 40.7829 -73.9654';

/// [upright] stored turned, as a camera stores it, in an extended WebP whose
/// EXIF holds [orientation], a location and a camera, and with an XMP chunk.
/// [flags] are its VP8X flags: by default they announce both chunks. [exif],
/// when given, is the EXIF chunk instead.
Uint8List orientedWebp(
  img.Image upright,
  int orientation, {
  int flags = 0x0c,
  List<int>? exif,
}) {
  final stored = img.copyRotate(upright, angle: -90);
  final simple = img.encodeWebP(stored);
  final written = img.ExifData()..imageIfd.orientation = orientation;
  written.imageIfd.make = 'private camera';
  written.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
  final buffer = img.OutputBuffer();
  written.write(buffer);
  final w = stored.width - 1, h = stored.height - 1;
  final body = [
    ...ascii.encode('WEBP'),
    ...chunk('VP8X', [
      flags,
      0,
      0,
      0,
      w & 0xff,
      (w >> 8) & 0xff,
      (w >> 16) & 0xff,
      h & 0xff,
      (h >> 8) & 0xff,
      (h >> 16) & 0xff,
    ], false),
    ...simple.skip(12),
    ...chunk('EXIF', exif ?? buffer.getBytes(), false),
    ...chunk('XMP ', utf8.encode('<x:xmpmeta>$_gps</x:xmpmeta>'), false),
  ];
  final size = ByteData(4)..setUint32(0, body.length, Endian.little);
  return Uint8List.fromList([
    ...ascii.encode('RIFF'),
    ...size.buffer.asUint8List(),
    ...body,
  ]);
}

/// A TIFF holding only [orientation], written by hand, as some tools write
/// one: [little] picks its byte order, [type] its field type (3 is SHORT, as
/// EXIF stores it; 4 is LONG, which EXIF doesn't allow).
Uint8List orientationTiff(
  int orientation, {
  bool little = false,
  int type = 3,
}) {
  final order = little ? Endian.little : Endian.big;
  final tiff = ByteData(26)
    ..setUint8(0, little ? 0x49 : 0x4d)
    ..setUint8(1, little ? 0x49 : 0x4d)
    ..setUint16(2, 42, order)
    ..setUint32(4, 8, order)
    ..setUint16(8, 1, order)
    ..setUint16(10, 0x0112, order)
    ..setUint16(12, type, order)
    ..setUint32(14, 1, order)
    ..setUint32(22, 0, order);
  if (type == 3) {
    tiff.setUint16(18, orientation, order);
  } else {
    tiff.setUint32(18, orientation, order);
  }
  return tiff.buffer.asUint8List();
}

/// The orientations a viewer may meet: [turned] when Flutter turns it.
const orientationVariants = [
  (
    name: 'LONG 6, little-endian',
    little: true,
    type: 4,
    value: 6,
    turned: false,
  ),
  (
    name: 'SHORT 6, little-endian',
    little: true,
    type: 3,
    value: 6,
    turned: true,
  ),
  (name: 'SHORT 6, big-endian', little: false, type: 3, value: 6, turned: true),
  (
    name: 'SHORT 8, little-endian',
    little: true,
    type: 3,
    value: 8,
    turned: true,
  ),
  (name: 'SHORT 8, big-endian', little: false, type: 3, value: 8, turned: true),
];

/// A one-frame 32x24 GIF that loops, with an exiftool-style XMP application
/// extension holding a location and capture time, and a comment.
Uint8List gifWithXmp() {
  final frame = img.Image(width: 32, height: 24, numChannels: 3);
  img.fill(frame, color: img.ColorRgb8(200, 30, 30));
  img.fillRect(
    frame,
    x1: 4,
    y1: 4,
    x2: 20,
    y2: 12,
    color: img.ColorRgb8(20, 30, 200),
  );
  final gif = img.encodeGif(frame);
  final colours = gif[10] & 0x80 != 0 ? 3 << ((gif[10] & 7) + 1) : 0;
  final head = 13 + colours;
  final xmp = utf8.encode(
    '<x:xmpmeta><exif:GPSLatitude>$_gps</exif:GPSLatitude>'
    '<exif:DateTimeOriginal>2026-11-18T09:00</exif:DateTimeOriginal>'
    '</x:xmpmeta>',
  );
  return Uint8List.fromList([
    ...gif.take(head),
    // NETSCAPE2.0: loop forever.
    0x21, 0xff, 11, ...ascii.encode('NETSCAPE2.0'), 3, 1, 0, 0, 0,
    // XMP as exiftool writes it: the raw packet, then the magic trailer that
    // lets a sub-block reader land on the terminator.
    0x21, 0xff, 11, ...ascii.encode('XMP DataXMP'), ...xmp,
    1, for (var i = 255; i >= 0; i--) i, 0,
    // A comment.
    0x21, 0xfe, 14, ...ascii.encode('private camera'), 0,
    ...gif.skip(head),
  ]);
}

/// A PNG chunk ([png]) or a RIFF chunk of [type] holding [data].
Uint8List chunk(String type, List<int> data, bool png) {
  final length = ByteData(4)
    ..setUint32(0, data.length, png ? Endian.big : Endian.little);
  final body = [...ascii.encode(type), ...data];
  final crc = ByteData(4)..setUint32(0, getCrc32(body));
  return Uint8List.fromList([
    if (png) ...length.buffer.asUint8List(),
    ...ascii.encode(type),
    if (!png) ...length.buffer.asUint8List(),
    ...data,
    if (png) ...crc.buffer.asUint8List(),
    if (!png && data.length.isOdd) 0,
  ]);
}

class _StoredAs extends AttachmentStore {
  _StoredAs(super.db, this.bytes, this.mime);
  final Uint8List bytes;
  final String mime;
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<Attachment?> metadata(String id) async => Attachment(
    id: id,
    path: 'unused',
    mime: mime,
    bytes: bytes.length,
    refCount: 1,
    createdAt: 0,
  );
}

class _Vision extends OcrEngineNotifier {
  @override
  OcrEngineKind build() {
    ready = Future<void>.value();
    return OcrEngineKind.vision;
  }
}

class _VisionModel extends OcrVisionModelNotifier {
  @override
  String? build() => 'p/m';
}

class _Capture implements LlmService {
  final sent = <InlineImagePart>[];
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    for (final message in request.messages) {
      sent.addAll(message.parts.whereType<InlineImagePart>());
    }
    yield const TextDelta('Hello');
    yield const StreamDone(FinishReason.stop);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('REG-300 a photo goes out in the format its bytes are in', () {
    test('a saved Chat photo stored as PNG but holding a JPEG goes out as a '
        'JPEG, as it was stored, its location included (owner, '
        '2026-11-27)', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final keys = KeyringSecureKeyStore();
      await keys.write('key', 'fake');
      await repo.upsertProvider(
        const ent.Provider(
          id: 'p',
          name: 'local',
          kind: ProviderKind.anthropic,
          baseUrl: 'http://127.0.0.1:9999',
          keyRef: 'key',
        ),
      );
      await repo.upsertModel(
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'claude-sonnet-5-5',
          displayName: 'Claude',
        ),
      );
      final adapter = CaptureChat();
      final stored = photo();
      final service = LlmService(
        adapters: {ProviderKind.anthropic: adapter},
        providers: repo,
        keys: keys,
        attachments: _StoredAs(db, stored, 'image/png'),
      );
      final events = await service
          .chat(
            const ChatTurnRequest(
              modelRef: 'p/m',
              messages: [
                Message(role: Role.user, parts: [ImagePart('saved')]),
              ],
            ),
          )
          .toList();
      expect(events.whereType<StreamDone>(), hasLength(1));
      final sent = adapter.request!.messages.single.parts
          .whereType<InlineImagePart>()
          .single;
      expect(sent.mime, 'image/jpeg');
      expect(sent.bytes, stored);
      expect(
        img.decodeJpgExif(Uint8List.fromList(sent.bytes))?.gpsIfd.gpsLatitude,
        isNotNull,
      );
    });
  });

  // XC-68 line 7 (owner, 2026-11-27) sent a GIF as it was picked; since
  // TR-49.3 A (owner, 2026-11-28) OCR Vision sends a PNG of its first
  // frame, as Gemini takes no GIF, its pixels only.
  group('XC-68 line 7, then TR-49.3 A: a GIF goes out as a PNG', () {
    test('OCR Vision sends a PNG of the GIF\'s first frame, without its XMP '
        'and comment; the card keeps the GIF as picked', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final llm = _Capture();
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          ocrEngineProvider.overrideWith(_Vision.new),
          ocrVisionModelProvider.overrideWith(_VisionModel.new),
          llmServiceProvider.overrideWithValue(llm),
          ocrReadinessProvider.overrideWithValue(
            const AsyncData(ModelReadinessState.checking()),
          ),
        ],
      );
      addTearDown(c.dispose);
      final input = gifWithXmp();
      final controller = c.read(ocrToolControllerProvider.notifier);
      await controller.recognize(input, mime: 'image/gif');
      final sent = llm.sent.single;
      expect(sent.mime, 'image/png');
      final png = img.decodePng(Uint8List.fromList(sent.bytes))!;
      final gif = img.decodeGif(input)!;
      expect(
        [png.width, png.height, png.numFrames],
        [gif.width, gif.height, 1],
      );
      expect(latin1.decode(input), contains(_gps));
      expect(latin1.decode(sent.bytes), isNot(contains(_gps)));
      expect(controller.state.imageBytes, same(input));
    });
  });
}
