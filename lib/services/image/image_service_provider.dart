import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store_provider.dart';
import '../../domain/llm/llm_enums.dart';
import 'google_image_backend.dart';
import 'image_backend.dart';
import 'image_service.dart';
import 'openai_compatible_image_backend.dart';
import 'openai_image_backend.dart';

final imageServiceProvider = Provider<ImageService>((ref) {
  final backends = <ProviderKind, ImageBackend>{
    ProviderKind.openai: OpenAiImageBackend(),
    ProviderKind.openAiCompatible: OpenAiCompatibleImageBackend(),
    ProviderKind.googleGenAI: GoogleImageBackend(),
    // Anthropic has no image gen/edit endpoints → intentionally absent.
  };
  return ImageService(
    backends: backends,
    providers: ref.watch(providerRepoProvider),
    keys: ref.watch(secureKeyStoreProvider),
    attachments: ref.watch(attachmentStoreProvider),
  );
});
