import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/attachments/attachment_store_provider.dart';
import '../../data/repos/repos_provider.dart';
import '../../data/secure/secure_key_store_provider.dart';
import '../search/search_service_provider.dart';
import 'backup_v3.dart';
import 'config_service.dart';

final configServiceProvider = Provider<ConfigService>((ref) {
  return ConfigService(
    ref.watch(providerRepoProvider),
    ref.watch(sessionRepoProvider),
    ref.watch(drawingsRepoProvider),
    ref.watch(attachmentStoreProvider),
    ref.watch(searchConfigRepoProvider),
    ref.watch(settingsRepoProvider),
    ref.watch(savedWordsRepoProvider),
    ref.watch(callRepoProvider),
    ref.watch(secureKeyStoreProvider),
    ref.watch(agentRepoProvider),
    ref.watch(mcpServerRepoProvider),
  );
});

/// Key-derivation rounds Back up writes with ([backupDefaultIterations]).
final backupExportIterationsProvider = Provider<int>(
  (ref) => backupDefaultIterations,
);
