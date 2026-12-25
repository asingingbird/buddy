import 'dart:convert';
import 'dart:typed_data';

import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase, Attachment;
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_attachment_policy.dart';
import 'package:buddy/services/image/image_backend.dart';
import 'package:buddy/services/image/image_service.dart';
import 'package:buddy/services/llm/anthropic/anthropic_adapter.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

Uint8List photo({int orientation = 6}) {
  final image = img.Image(width: 64, height: 48);
  img.fill(image, color: img.ColorRgb8(200, 120, 40));
  image.exif.gpsIfd.setGpsLocation(latitude: 40.7829, longitude: -73.9654);
  image.exif.imageIfd.orientation = orientation;
  image.exif.imageIfd.make = 'private camera';
  return img.encodeJpg(image, quality: 90);
}

class Capture implements ImageBackend {
  Capture(this.kind);
  @override
  final ProviderKind kind;
  ImageRequest? request;
  @override
  Stream<ImageGenEvent> generate(
    ImageRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    request = req;
    yield const ImageGenDone();
  }
}

class SavedPhoto extends AttachmentStore {
  SavedPhoto(super.db, this.bytes);
  final Uint8List bytes;
  @override
  Future<Uint8List?> bytesOf(String id) async => bytes;
  @override
  Future<Attachment?> metadata(String id) async => Attachment(
    id: id,
    path: 'unused',
    mime: 'image/jpeg',
    bytes: bytes.length,
    refCount: 1,
    createdAt: 0,
  );
}

class CaptureChat extends AnthropicAdapter {
  LlmRequest? request;
  @override
  Stream<LlmStreamEvent> streamChat(
    LlmRequest req,
    ProviderCredentials creds, {
    required CancelToken cancelToken,
  }) async* {
    request = req;
    yield const TextDelta('local');
    yield const StreamDone(FinishReason.stop);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('a Chat or Workshop photo every model takes is kept as chosen, its '
      'location, camera and orientation included (owner, 2026-11-27)', () {
    final input = photo();
    expect(normalizeChatImage(input), same(input));
    expect(
      img.decodeJpgExif(input)?.gpsIfd.gpsLatitude,
      closeTo(40.7829, 0.001),
    );
  });
  test('XC-63 fitter keeps ordinary source bytes, metadata included', () {
    final input = photo();
    expect(fitVisionImage(input), same(input));
    expect(
      img.decodeJpgExif(input)?.gpsIfd.gpsLatitude,
      closeTo(40.7829, 0.001),
    );
  });
  test('saved Chat/Workshop replay goes out as stored, and explicit inline '
      'parts as their caller made them (owner, 2026-11-27)', () async {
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
    final input = photo();
    final adapter = CaptureChat();
    final service = LlmService(
      adapters: {ProviderKind.anthropic: adapter},
      providers: repo,
      keys: keys,
      attachments: SavedPhoto(db, input),
    );
    for (var replay = 0; replay < 2; replay++) {
      await service
          .chat(
            const ChatTurnRequest(
              modelRef: 'p/m',
              messages: [
                Message(role: Role.user, parts: [ImagePart('saved')]),
              ],
            ),
          )
          .toList();
      final sent = adapter.request!.messages.single.parts
          .whereType<InlineImagePart>()
          .single;
      expect(sent.bytes, input);
      expect(
        img.decodeJpgExif(input)?.gpsIfd.gpsLatitude,
        closeTo(40.7829, 0.001),
      );
    }
    await service
        .chat(
          ChatTurnRequest(
            modelRef: 'p/m',
            messages: [
              Message(
                role: Role.user,
                parts: [InlineImagePart(input, 'image/jpeg')],
              ),
            ],
          ),
        )
        .toList();
    expect(
      adapter.request!.messages.single.parts
          .whereType<InlineImagePart>()
          .single
          .bytes,
      same(input),
    );
  });
  for (final kind in [
    ProviderKind.openai,
    ProviderKind.openAiCompatible,
    ProviderKind.googleGenAI,
  ]) {
    test('Draw $kind sends a reference as attached, its location included '
        '(owner, 2026-11-27)', () async {
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = ProviderRepo(db);
      final keys = KeyringSecureKeyStore();
      await keys.write('key', 'fake');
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
        const ent.Model(
          id: 'm',
          providerId: 'p',
          apiName: 'gpt-image-2',
          displayName: 'image',
          caps: ent.ModelCapabilities(imageGen: true, imageEdit: true),
        ),
      );
      final backend = Capture(kind);
      final service = ImageService(
        backends: {kind: backend},
        providers: repo,
        keys: keys,
        attachments: AttachmentStore(db),
      );
      final input = photo();
      final reference = ReferenceImage(
        bytes: input,
        mime: 'image/jpeg',
        originalBytes: input,
        encoded: base64Encode(input),
      );
      await service
          .generate(
            ImageRequest(
              modelRef: 'p/m',
              prompt: 'blue',
              references: [reference],
            ),
          )
          .toList();
      final sent = backend.request!.references.single;
      expect(sent.bytes, input);
      expect(reference.bytes, same(input));
      expect(sent.originalBytes, input);
      if (kind != ProviderKind.openai) {
        expect(base64Decode(sent.encoded!), sent.bytes);
      }
      expect(
        img.decodeJpgExif(input)?.gpsIfd.gpsLatitude,
        closeTo(40.7829, 0.001),
      );
    });
  }
}
