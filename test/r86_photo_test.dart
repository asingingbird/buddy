import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase, Attachment;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/ocr/ocr_screen_controller.dart';
import 'package:buddy/features/ocr/ocr_settings.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'r80_photo_test.dart' show Capture, CaptureChat;
import 'support/hidden_details_samples.dart';

// The owner's answer of 2026-11-27 ("change of idea, let's just send the
// original arttachment, do not remove anything, keep it original, because
// sometimes it might be useful like when user explicitly ask the model when
// and where this photo is taken"), reversing that of 2026-11-26 (DATA-59
// lines 8 and 9, "Photo and video details" A and "PDF details" A): every
// picture, video and PDF that goes to a model goes as the user attached it,
// every detail in it included, and a file Buddy can't read goes as it is.

/// One stored file, as a saved Chat or Workshop attachment.
class _Stored extends AttachmentStore {
  _Stored(super.db, this.bytes, this.mime);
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

/// [path]'s text with line breaks folded, so a sentence is found however the
/// file wraps it.
String _prose(String path) =>
    File(path).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late ProviderRepo repo;
  late KeyringSecureKeyStore keys;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    repo = ProviderRepo(db);
    keys = KeyringSecureKeyStore();
    await keys.write('key', 'fake');
  });
  tearDown(() => db.close());

  Future<void> addModel(
    ProviderKind kind, {
    String apiName = 'claude-sonnet-5-5',
    ent.ModelCapabilities caps = const ent.ModelCapabilities(),
  }) async {
    await repo.upsertProvider(
      ent.Provider(
        id: 'p',
        name: 'local',
        kind: kind,
        baseUrl: 'http://127.0.0.1:9999',
        keyRef: 'key',
      ),
    );
    await repo.upsertModel(
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: apiName,
        displayName: 'model',
        caps: caps,
      ),
    );
  }

  /// What Chat or the Workshop sends for [message] with [stored] saved.
  Future<LlmRequest> chatSends(
    Message message, {
    Uint8List? stored,
    String mime = 'image/jpeg',
  }) async {
    await addModel(
      ProviderKind.anthropic,
      caps: const ent.ModelCapabilities(
        vision: true,
        documents: true,
        video: true,
      ),
    );
    final adapter = CaptureChat();
    final service = LlmService(
      adapters: {ProviderKind.anthropic: adapter},
      providers: repo,
      keys: keys,
      attachments: _Stored(db, stored ?? Uint8List(0), mime),
    );
    await service
        .chat(ChatTurnRequest(modelRef: 'p/m', messages: [message]))
        .toList();
    return adapter.request!;
  }

  group('a model gets every picture, video and PDF as the user attached '
      'it (owner, 2026-11-27)', () {
    final photos = <String, (Uint8List, String)>{
      'a JPEG with GPS EXIF, XMP, IPTC and a comment': (
        jpegWithDetails(),
        'image/jpeg',
      ),
      'a PNG with text, XMP and EXIF chunks': (pngWithDetails(), 'image/png'),
      'a WebP with EXIF and XMP': (webpWithDetails(), 'image/webp'),
      'a GIF with XMP and a comment': (gifWithDetails(), 'image/gif'),
    };

    for (final MapEntry(key: name, value: (stored, mime)) in photos.entries) {
      test('Chat and the Workshop: $name goes out as saved, its details '
          'included', () async {
        final request = await chatSends(
          const Message(role: Role.user, parts: [ImagePart('saved')]),
          stored: stored,
          mime: mime,
        );
        final sent = request.messages.single.parts
            .whereType<InlineImagePart>()
            .single;
        expect(sent.mime, mime);
        expect(sent.bytes, stored);
        expect(detailsIn(sent.bytes), isNotEmpty);
      });
    }

    for (final kind in [
      ProviderKind.openai,
      ProviderKind.openAiCompatible,
      ProviderKind.googleGenAI,
    ]) {
      test('Draw ($kind): a reference goes out as attached, its GPS EXIF '
          'and the rest included', () async {
        await addModel(
          kind,
          apiName: 'gpt-image-2',
          caps: const ent.ModelCapabilities(imageGen: true, imageEdit: true),
        );
        final backend = Capture(kind);
        final service = ImageService(
          backends: {kind: backend},
          providers: repo,
          keys: keys,
          attachments: AttachmentStore(db),
        );
        final input = jpegWithDetails();
        await service
            .generate(
              ImageRequest(
                modelRef: 'p/m',
                prompt: 'blue',
                references: [ReferenceImage(bytes: input, mime: 'image/jpeg')],
              ),
            )
            .toList();
        final sent = backend.request!.references.single;
        expect(sent.bytes, input);
        expect(detailsIn(sent.bytes), isNotEmpty);
        if (kind != ProviderKind.openai) {
          expect(base64Decode(sent.encoded!), input);
        }
      });
    }

    test('Draw: a reference Buddy can\'t read goes as it is', () async {
      await addModel(
        ProviderKind.openai,
        apiName: 'gpt-image-2',
        caps: const ent.ModelCapabilities(imageGen: true, imageEdit: true),
      );
      final backend = Capture(ProviderKind.openai);
      final service = ImageService(
        backends: {ProviderKind.openai: backend},
        providers: repo,
        keys: keys,
        attachments: AttachmentStore(db),
      );
      final damaged = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe1, 0, 9]);
      final events = await service
          .generate(
            ImageRequest(
              modelRef: 'p/m',
              prompt: 'blue',
              references: [ReferenceImage(bytes: damaged, mime: 'image/jpeg')],
            ),
          )
          .toList();
      expect(backend.request!.references.single.bytes, damaged);
      expect(events.whereType<ImageServiceError>(), isEmpty);
    });

    ProviderContainer ocr(LlmService llm) {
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
      return c;
    }

    /// What OCR Vision sends of [input], through the real LlmService.
    Future<InlineImagePart> ocrSends(Uint8List input) async {
      await addModel(
        ProviderKind.anthropic,
        caps: const ent.ModelCapabilities(vision: true),
      );
      final adapter = CaptureChat();
      final service = LlmService(
        adapters: {ProviderKind.anthropic: adapter},
        providers: repo,
        keys: keys,
        attachments: AttachmentStore(db),
      );
      await ocr(service)
          .read(ocrToolControllerProvider.notifier)
          .recognize(input, mime: 'image/jpeg');
      return adapter.request!.messages
          .expand((m) => m.parts)
          .whereType<InlineImagePart>()
          .single;
    }

    test('OCR Vision: a JPEG within the limits goes out as picked, its GPS '
        'EXIF and the rest included', () async {
      final input = jpegWithDetails();
      final sent = await ocrSends(input);
      expect(sent.mime, 'image/jpeg');
      expect(sent.bytes, input);
    });

    test('OCR Vision: a picture Buddy can\'t read for its details goes as '
        'it is', () async {
      final bmp = img.encodeBmp(samplePicture());
      final sent = await ocrSends(bmp);
      expect(sent.bytes, bmp);
    });

    // The owner, 2026-11-27: a picture Buddy makes again carries nothing
    // copied from the original ("we should not copy anything to that
    // photo").
    test('OCR Vision: a JPEG over the limits goes out as the fit made it, '
        'with nothing of the original\'s GPS EXIF or camera', () async {
      final picture = img.Image(width: 8001, height: 2);
      picture.exif.gpsIfd.setGpsLocation(
        latitude: 40.7829,
        longitude: -73.9654,
      );
      picture.exif.imageIfd.make = hiddenCamera;
      final input = img.encodeJpg(picture);
      final fitted = fitVisionImage(input);
      final sent = Uint8List.fromList((await ocrSends(input)).bytes);
      expect(sent, fitted);
      expect(img.decodeJpg(sent)!.width, 8000);
      expect(img.decodeJpgExif(sent)?.gpsIfd.gpsLatitude, isNull);
      expect(img.decodeJpgExif(sent)?.imageIfd.make, isNull);
      expect(detailsIn(sent), isEmpty);
    });

    for (final mov in [false, true]) {
      final clip = mp4WithDetails(mov: mov);
      final mime = mov ? 'video/quicktime' : 'video/mp4';

      test('Chat and the Workshop: ${mov ? 'a MOV' : 'an MP4'} goes out as '
          'attached, where and when it was recorded included', () async {
        expect(detailsIn(clip), isNotEmpty);
        final request = await chatSends(
          Message(
            role: Role.user,
            parts: [FilePart('saved', mime, mov ? 'IMG_0001.MOV' : 'clip.mp4')],
          ),
          stored: clip,
          mime: mime,
        );
        expect(
          request.messages.single.parts
              .whereType<InlineFilePart>()
              .single
              .bytes,
          clip,
        );
      });

      test('${mov ? 'a MOV' : 'an MP4'} a Chat summary carries goes out the '
          'same way', () async {
        final request = await chatSends(
          Message(
            role: Role.user,
            parts: [
              const TextPart('user — clip:'),
              InlineFilePart(clip, mime, 'clip'),
            ],
          ),
        );
        expect(
          request.messages.single.parts
              .whereType<InlineFilePart>()
              .single
              .bytes,
          same(clip),
        );
      });
    }

    final pdf = classicPdf().bytes;

    test('Chat and the Workshop: a PDF goes out as attached, its author, '
        'apps, dates and XMP included', () async {
      expect(detailsIn(pdf), isNotEmpty);
      final request = await chatSends(
        const Message(
          role: Role.user,
          parts: [FilePart('saved', 'application/pdf', 'notes.pdf')],
        ),
        stored: pdf,
        mime: 'application/pdf',
      );
      expect(
        request.messages.single.parts.whereType<InlineFilePart>().single.bytes,
        pdf,
      );
    });

    test('a PDF a Chat summary carries goes out the same way', () async {
      final request = await chatSends(
        Message(
          role: Role.user,
          parts: [
            const TextPart('user — notes.pdf:'),
            InlineFilePart(pdf, 'application/pdf', 'notes.pdf'),
          ],
        ),
      );
      expect(
        request.messages.single.parts.whereType<InlineFilePart>().single.bytes,
        same(pdf),
      );
    });

    test('a photo Buddy can\'t read goes to the model as it is, and the '
        'old wording is gone', () async {
      final bmp = img.encodeBmp(samplePicture());
      final request = await chatSends(
        const Message(role: Role.user, parts: [ImagePart('saved')]),
        stored: bmp,
      );
      expect(
        request.messages.single.parts.whereType<InlineImagePart>().single.bytes,
        bmp,
      );
      for (final language in ['en', 'zh']) {
        final arb = File('lib/l10n/app_$language.arb').readAsStringSync();
        expect(arb, isNot(contains('errorAttachmentDetails')));
      }
      expect(
        File('lib/ui/widgets/error_presenter.dart').readAsStringSync(),
        isNot(contains('attachmentDetailsUnreadable')),
      );
    });
  });

  group('the docs say so (owner, 2026-11-27)', () {
    const said = {
      'PRIVACY.md':
          'Buddy sends each file you attach to the provider exactly as you chose it, and removes nothing from it: the details a photo, video or document carries go with it, such as where and when a photo was taken or a video recorded, with which phone or camera, and who wrote a document and with which app. Buddy does not remove sensitive details from what you attach; that is left to you, so check what you attach before you send it.',
      'website/content/en/privacy.md':
          "Buddy sends each file you attach to your chosen provider exactly as you chose it, and removes nothing from it: the details a photo, video or document carries go with it, such as where and when a photo was taken or a video recorded, with which phone or camera, and who wrote a document and with which app. Buddy doesn't remove sensitive details from what you attach; that's up to you, so check what you attach before you send it.",
      'website/content/zh/privacy.md':
          'Buddy 会把你添加的每个文件按你选择时的原样发送给所选服务商，不会从中移除任何内容：照片、视频或文档带有的信息会一并发送，例如照片的拍摄地点和时间、视频的录制地点和时间、所用的手机或相机，以及文档的作者和制作它的应用。Buddy 不会替你移除所添加文件中的敏感信息，这由你自己决定，因此请在发送前检查你添加的内容。',
      // As chosen on a computer; the picker's copy on a phone (DOC-AA29).
      'website/content/en/tools/ocr.md':
          'A vision model receives the picture with the details it holds, such as where and when it was taken and with which camera; Buddy removes nothing, so check what you send. On a computer, that is the picture exactly as you chose it.',
      'website/content/zh/tools/ocr.md':
          '视觉模型收到的图片会连同其中的信息一并发送，例如拍摄地点、时间和所用的相机；Buddy 不会移除任何内容，因此请检查你发送的图片。在电脑上，收到的就是你选择的图片本身；',
      'website/content/en/tools/chat.md':
          'Buddy sends what you attach as it is and removes nothing from it: pictures, videos and PDFs go with the details they hold, such as where and when a photo was taken or a video recorded and who wrote a document, so check what you attach.',
      'website/content/zh/tools/chat.md':
          'Buddy 会原样发送你添加的内容，不会从中移除任何信息：图片、视频和 PDF 会连同其中的信息一起发送，例如照片的拍摄地点和时间、视频的录制地点和时间、文档的作者，因此请检查你添加的内容。',
      'website/content/en/tools/draw.md':
          'A reference picture goes to the model exactly as you chose it, with the details it holds, such as where and when it was taken and with which camera; Buddy removes nothing, so check what you attach.',
      'website/content/zh/tools/draw.md':
          '参考图片会按你选择时的原样发送给模型，其中的信息也会一并发送，例如拍摄地点、时间和所用的相机；Buddy 不会移除任何内容，因此请检查你添加的图片。',
    };

    test('the policy, the privacy pages and the OCR, Chat and Draw guides', () {
      for (final MapEntry(key: path, value: text) in said.entries) {
        expect(_prose(path), contains(text), reason: path);
      }
      // The date moved with this text.
      final updated = RegExp(
        r'^\*\*Last updated:\*\* (\d{4}-\d{2}-\d{2})$',
        multiLine: true,
      ).firstMatch(File('PRIVACY.md').readAsStringSync());
      expect(
        DateTime.parse(updated![1]!).isBefore(DateTime(2026, 11, 27)),
        isFalse,
      );
    });

    test('no page still says Buddy removes a file\'s details for a model', () {
      final pages = [
        'PRIVACY.md',
        'DESIGN.md',
        for (final dir in ['docs', 'website/content'])
          for (final entity in Directory(dir).listSync(recursive: true))
            if (entity is File &&
                entity.path.endsWith('.md') &&
                !entity.path.contains('docs/review/'))
              entity.path,
      ];
      const stale = [
        'it removes the details hidden in it',
        'Buddy removes their hidden details',
        'Buddy removes the details hidden',
        "can't read well enough to remove them",
        'cannot read to remove these details',
        "can't read to remove these details",
        'which drops their hidden details',
        'JPEG normalization',
        '会移除其中隐藏的信息',
        '转换会去掉图片中隐藏的信息',
        '无法读取以移除这些信息',
        '因而无法移除这些信息',
        '2048 像素 JPEG 规范化',
      ];
      for (final path in pages) {
        final text = _prose(path);
        for (final phrase in stale) {
          expect(text, isNot(contains(phrase)), reason: '$path: $phrase');
        }
      }
      final design = _prose('DESIGN.md');
      expect(
        design,
        contains(
          "let's just send the original arttachment, do not remove anything, "
          'keep it original',
        ),
      );
      expect(
        design,
        contains(
          'we do not take the responsibility to remove the sensitive data, '
          'leave that to user',
        ),
      );
    });
  });
}
