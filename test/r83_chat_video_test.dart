import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/services/llm/google/google_genai_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'support/hidden_details_samples.dart' show detailsIn, webmWithDetails;

/// IMP-51 A (owner, 2026-11-18) blanked a video's location entries in the
/// copy sent to the AI: QuickTime's ©xyz, the ISO 6709 location key, 3GPP's
/// loci box and ffmpeg's location key. The owner reversed it (owner,
/// 2026-11-19), then answered DATA-59 (owner, 2026-11-26, "Photo and video
/// details" A) to remove where and when it was recorded, and reversed that
/// too (owner, 2026-11-27, "let's just send the original attachment, do not
/// remove anything"): a video goes out as it was attached, byte for byte.

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);
  final String path;
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// Where a phone records the place: an ISO 6709 string.
const location = '+37.3323-122.0312+012.345/';
const otherLocation = '+35.6586+139.7454+045.000/';
const isoKey = 'com.apple.quicktime.location.ISO6709';

List<int> u32(int value) => [
  value >> 24 & 0xff,
  value >> 16 & 0xff,
  value >> 8 & 0xff,
  value & 0xff,
];
List<int> u16(int value) => [value >> 8 & 0xff, value & 0xff];

/// An ISO media box: its size, [type] and [content]. [large] writes the
/// 64-bit size form.
Uint8List box(String type, List<int> content, {bool large = false}) =>
    Uint8List.fromList([
      if (large) ...[
        ...u32(1),
        ...latin1.encode(type),
        ...u32(0),
        ...u32(16 + content.length),
      ] else ...[
        ...u32(8 + content.length),
        ...latin1.encode(type),
      ],
      ...content,
    ]);

/// QuickTime's user data text, as Android's camera writes ©xyz: the text's
/// length and language, then the text.
Uint8List xyz(String text, {bool large = false}) {
  final bytes = utf8.encode(text);
  return box('\u00a9xyz', [
    ...u16(bytes.length),
    ...u16(0x15c7),
    ...bytes,
  ], large: large);
}

/// 3GPP's location box, as ffmpeg writes it into an MP4: its version and
/// flags, language, an empty place name, role, longitude, latitude and
/// altitude (16.16 fixed point), body and notes.
Uint8List loci({bool large = false}) => box('loci', [
  ...u32(0),
  ...u16(0x15c7),
  0,
  0,
  ...u32(0xff85f804),
  ...u32(0x00255511),
  ...u32(0x000c5851),
  ...latin1.encode('earth'),
  0,
  0,
], large: large);

/// What a reader takes from [bytes] as where it was recorded: the place in
/// each 3GPP loci box (any one gives coordinates, zeros read as 0, 0), each
/// ©xyz text, and the value of each location key, a blank one's zeros left
/// out. Free space and other boxes give nothing.
List<String> locationsRead(Uint8List bytes) {
  final found = <String>[];
  final data = ByteData.sublistView(bytes);
  String text(int from, int to) =>
      utf8.decode(bytes.sublist(from, to).where((b) => b != 0).toList());
  // The values of the data boxes from [from] to [to], after their type and
  // locale.
  Iterable<String> values(int from, int to) sync* {
    var at = from;
    while (at + 16 <= to) {
      final size = data.getUint32(at);
      if (size < 16 || size > to - at) return;
      if (String.fromCharCodes(bytes, at + 4, at + 8) == 'data') {
        yield text(at + 16, at + size);
      }
      at += size;
    }
  }

  final names = <String>[];
  void walk(int from, int end, int depth) {
    var at = from;
    while (depth < 10 && at + 8 <= end) {
      var size = data.getUint32(at);
      var header = 8;
      if (size == 1) {
        size = data.getUint32(at + 12);
        header = 16;
      }
      if (size == 0) size = end - at;
      if (size < header || size > end - at) return;
      final type = String.fromCharCodes(bytes, at + 4, at + 8);
      final (start, next) = (at + header, at + size);
      switch (type) {
        case 'moov' || 'trak' || 'udta' || 'ilst':
          walk(start, next, depth + 1);
        case 'meta':
          final hdlr = String.fromCharCodes(bytes, start + 4, start + 8);
          walk(hdlr == 'hdlr' ? start : start + 4, next, depth + 1);
        case 'keys':
          names.clear();
          var key = start + 8;
          while (key + 8 <= next) {
            final length = data.getUint32(key);
            names.add(String.fromCharCodes(bytes, key + 8, key + length));
            key += length;
          }
        case 'loci':
          // Version and flags, language, the name up to its zero, the role,
          // then longitude and latitude in 16.16 fixed point.
          var at = start + 6;
          while (at < next && bytes[at] != 0) {
            at++;
          }
          at += 2;
          found.add(
            at + 8 <= next
                ? 'loci ${data.getInt32(at + 4) / 65536}, '
                      '${data.getInt32(at) / 65536}'
                : 'loci',
          );
        case '\u00a9xyz':
          found.addAll(
            [
              if (String.fromCharCodes(bytes, start + 4, start + 8) == 'data')
                ...values(start, next)
              else
                text(start + 4, next),
            ].where((value) => value.isNotEmpty),
          );
        default:
          // An item keyed by number holds its value in a data box.
          final index = type.codeUnits.fold(0, (n, unit) => n << 8 | unit);
          if (index >= 1 && index <= names.length && depth >= 3) {
            final name = names[index - 1].toLowerCase();
            if (name == 'com.apple.quicktime.location.iso6709' ||
                name == 'location' ||
                RegExp(r'^location-[a-z]{3}$').hasMatch(name)) {
              found.addAll(values(start, next).where((v) => v.isNotEmpty));
            }
          }
      }
      at = next;
    }
  }

  walk(0, bytes.length, 0);
  return found;
}

/// An item's value: its type (UTF-8) and locale, then [value].
Uint8List data(String value) =>
    box('data', [...u32(1), ...u32(0), ...utf8.encode(value)]);

/// A `keys` box naming [names], in the `mdta` namespace.
Uint8List keys(List<String> names) => box('keys', [
  ...u32(0),
  ...u32(names.length),
  for (final name in names) ...[
    ...u32(8 + name.length),
    ...latin1.encode('mdta'),
    ...latin1.encode(name),
  ],
]);

/// The `ilst` item of key number [index] (from 1).
Uint8List item(int index, List<Uint8List> values) =>
    box(String.fromCharCodes(u32(index)), [for (final v in values) ...v]);

Uint8List hdlr(String type) => box('hdlr', [
  ...u32(0),
  ...u32(0),
  ...latin1.encode(type),
  ...List.filled(13, 0),
]);

/// A `meta` box: QuickTime's, or ISO's with a version and flags ([full]).
Uint8List meta(
  List<Uint8List> children, {
  bool full = false,
  String handler = 'mdta',
  bool large = false,
}) => box('meta', [
  if (full) ...u32(0),
  ...hdlr(handler),
  for (final child in children) ...child,
], large: large);

/// iPhone-style keyed metadata: the location among the camera's other keys.
Uint8List appleMeta({bool full = false, bool large = false}) => meta(
  [
    keys([
      'com.apple.quicktime.location.accuracy.horizontal',
      isoKey,
      'com.apple.quicktime.make',
      'com.apple.quicktime.model',
      'com.apple.quicktime.creationdate',
    ]),
    box('ilst', [
      ...item(1, [data('14.000000')]),
      ...item(2, [data(location)]),
      ...item(3, [data('Apple')]),
      ...item(4, [data('iPhone 15')]),
      ...item(5, [data('2026-11-18T09:30:00+0800')]),
    ]),
  ],
  full: full,
  large: large,
);

/// Sample bytes standing in for the frames and the sound.
final frames = Uint8List.fromList([
  for (var i = 0; i < 1500; i++) (i * 37 + 11) & 0xff,
]);
final sound = Uint8List.fromList([
  for (var i = 0; i < 700; i++) (i * 91 + 5) & 0xff,
]);

/// A track whose samples, of [sizes], start at [offset] in the file.
Uint8List trak(
  String handler,
  int offset,
  List<int> sizes, [
  List<Uint8List> extras = const [],
]) => box('trak', [
  ...box('tkhd', List.filled(84, 0)),
  ...box('mdia', [
    ...box('mdhd', List.filled(24, 0)),
    ...hdlr(handler),
    ...box('minf', [
      ...box('stbl', [
        ...box('stsd', [...u32(0), ...u32(0)]),
        ...box('stts', [...u32(0), ...u32(0)]),
        ...box('stsc', [
          ...u32(0),
          ...u32(1),
          ...u32(1),
          ...u32(sizes.length),
          ...u32(1),
        ]),
        ...box('stsz', [
          ...u32(0),
          ...u32(0),
          ...u32(sizes.length),
          for (final size in sizes) ...u32(size),
        ]),
        ...box('stco', [...u32(0), ...u32(1), ...u32(offset)]),
      ]),
    ]),
  ]),
  for (final extra in extras) ...extra,
]);

/// A video as a camera records it: `ftyp`, the frames and sound in `mdat`,
/// then `moov` with a video and a sound track and [user] boxes after them.
/// [mdatContent] replaces the samples; [large] writes 64-bit sizes for
/// `mdat` and `moov`; [videoUser] goes into the video track.
Uint8List video({
  List<Uint8List> user = const [],
  List<Uint8List> videoUser = const [],
  bool mov = false,
  bool large = false,
  Uint8List? mdatContent,
}) {
  final ftyp = mov
      ? box('ftyp', [
          ...latin1.encode('qt  '),
          ...u32(0),
          ...latin1.encode('qt  '),
        ])
      : box('ftyp', [
          ...latin1.encode('isom'),
          ...u32(512),
          ...latin1.encode('isomiso2mp41'),
        ]);
  final samples = mdatContent ?? Uint8List.fromList([...frames, ...sound]);
  final mdat = box('mdat', samples, large: large);
  final first = ftyp.length + (large ? 16 : 8);
  return Uint8List.fromList([
    ...ftyp,
    if (mov) ...box('wide', const []),
    ...mdat,
    ...box('moov', [
      ...box('mvhd', List.filled(100, 0)),
      ...trak('vide', first + (mov ? 8 : 0), [600, 500, 400], videoUser),
      ...trak('soun', first + (mov ? 8 : 0) + frames.length, [350, 350]),
      for (final extra in user) ...extra,
    ], large: large),
  ]);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  late Directory root;
  late PathProviderPlatform previousPaths;
  late ProviderRepo repo;
  late AttachmentStore attachments;
  late Dio dio;
  late List<Map<String, dynamic>> bodies;
  late LlmService llm;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('r83-video');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    attachments = AttachmentStore(db);
    FlutterSecureStorage.setMockInitialValues({});
    final keys = KeyringSecureKeyStore();
    await keys.write('key', 'test-key');
    bodies = [];
    dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            bodies.add(
              jsonDecode(options.data as String) as Map<String, dynamic>,
            );
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
    await repo.upsertProvider(
      const Provider(
        id: 'p',
        name: 'Gemini',
        kind: ProviderKind.googleGenAI,
        baseUrl: 'https://example.com',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      const Model(
        id: 'm',
        providerId: 'p',
        apiName: 'gemini-2.5-flash',
        displayName: 'Gemini',
        caps: ModelCapabilities(video: true, documents: true),
      ),
    );
    llm = LlmService(
      adapters: {ProviderKind.googleGenAI: GoogleGenAiAdapter(dio: dio)},
      providers: repo,
      keys: keys,
      attachments: attachments,
    );
  });
  tearDown(() async {
    dio.close();
    await db.close();
    PathProviderPlatform.instance = previousPaths;
    root.deleteSync(recursive: true);
  });

  /// The bytes of the one video the request carried.
  Uint8List videoSent({String mime = 'video/mp4'}) {
    final parts =
        ((bodies.single['contents'] as List).single as Map)['parts'] as List;
    final inline =
        (parts.singleWhere((p) => (p as Map).containsKey('inlineData'))
                as Map)['inlineData']
            as Map;
    expect(inline['mimeType'], mime);
    return base64Decode(inline['data'] as String);
  }

  /// Sends [original] as Chat and the Workshop attach a video, and returns
  /// what went out. The stored file must stay as it was.
  Future<Uint8List> send(
    Uint8List original, {
    String mime = 'video/mp4',
    String name = 'clip.mp4',
  }) async {
    final kept = Uint8List.fromList(original);
    final id = await attachments.save(bytes: original, mime: mime);
    await llm
        .chat(
          ChatTurnRequest(
            modelRef: 'p/m',
            messages: [
              Message(role: Role.user, parts: [FilePart(id, mime, name)]),
            ],
          ),
        )
        .toList();
    expect(await attachments.bytesOf(id), kept, reason: 'the stored original');
    expect(original, kept);
    return videoSent(mime: mime);
  }

  group('a video sent to the AI goes out as it was attached (owner, '
      '2026-11-27)', () {
    // Each with its location where a camera or ffmpeg records it.
    final videos = <String, (Uint8List, String)>{
      'MP4 with ©xyz in moov/udta': (
        video(
          user: [
            box('udta', [...xyz(location), ...box('©swr', utf8.encode('x'))]),
          ],
        ),
        'video/mp4',
      ),
      'MOV with the ISO 6709 key in moov/meta': (
        video(mov: true, user: [appleMeta()]),
        'video/quicktime',
      ),
      'MOV with entries in moov and a track, as QuickTime text, iTunes items '
          'and keyed metadata with or without a version': (
        video(
          mov: true,
          videoUser: [box('udta', xyz(otherLocation))],
          user: [
            box('udta', [
              ...xyz(location),
              ...meta(
                [
                  box('ilst', [
                    ...box('©nam', data('Holiday')),
                    ...box('©xyz', [...data(location), ...data(otherLocation)]),
                  ]),
                ],
                full: true,
                handler: 'mdir',
              ),
              ...meta([
                keys([isoKey]),
                box('ilst', item(1, [data(otherLocation)])),
              ], full: true),
            ]),
            appleMeta(),
          ],
        ),
        'video/quicktime',
      ),
      'MP4 with 64-bit sizes': (
        video(
          large: true,
          user: [
            box('udta', [...xyz(location, large: true)], large: true),
            appleMeta(large: true),
          ],
        ),
        'video/mp4',
      ),
      'ffmpeg-style MP4 with a loci box and location keys': (
        video(
          user: [
            box('udta', [
              ...meta([
                keys(['location', 'location-eng', 'locations']),
                box('ilst', [
                  ...item(1, [data(location)]),
                  ...item(2, [data(location)]),
                  ...item(3, [data('Holiday')]),
                ]),
              ], full: true),
              ...loci(),
            ]),
          ],
        ),
        'video/mp4',
      ),
    };

    for (final MapEntry(key: name, value: (original, mime)) in videos.entries) {
      test('$name: byte for byte, its location included', () async {
        final read = locationsRead(original);
        expect(read, isNotEmpty);
        final sent = await send(original, mime: mime);
        expect(sent, original);
        expect(locationsRead(sent), read);
      });
    }

    test('a file cut short goes out as it is', () async {
      final whole = video(user: [box('udta', xyz(location))]);
      final cut = Uint8List.fromList(
        Uint8List.sublistView(whole, 0, whole.length - 10),
      );
      expect(await send(cut), cut);
    });

    test('a video Chat sends in a summary goes out as it is', () async {
      final original = video(user: [box('udta', xyz(location))]);
      final kept = Uint8List.fromList(original);
      await llm
          .chat(
            ChatTurnRequest(
              modelRef: 'p/m',
              messages: [
                Message(
                  role: Role.user,
                  parts: [
                    const TextPart('user — clip.mp4:'),
                    InlineFilePart(original, 'video/mp4', 'clip.mp4'),
                  ],
                ),
              ],
            ),
          )
          .toList();
      expect(original, kept);
      expect(videoSent(), original);
    });

    test('a WebM with its tags, date and apps, and a video with nothing in '
        'it, go out as they are', () async {
      final webm = webmWithDetails();
      expect(detailsIn(webm), isNotEmpty);
      expect(await send(webm, mime: 'video/webm', name: 'clip.webm'), webm);
      bodies.clear();
      final plain = video();
      expect(await send(plain), plain);
    });
  });
}
