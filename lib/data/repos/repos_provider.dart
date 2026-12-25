import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../db/database_provider.dart';
import 'agent_repo.dart';
import 'call_repo.dart';
import 'drawings_repo.dart';
import 'mcp_server_repo.dart';
import 'provider_repo.dart';
import 'saved_words_repo.dart';
import 'session_repo.dart';
import 'settings_repo.dart';

final providerRepoProvider = Provider<ProviderRepo>((ref) {
  return ProviderRepo(ref.watch(appDatabaseProvider));
});

final savedWordsRepoProvider = Provider<SavedWordsRepo>((ref) {
  return SavedWordsRepo(ref.watch(appDatabaseProvider));
});

final settingsRepoProvider = Provider<SettingsRepo>((ref) {
  return SettingsRepo(ref.watch(appDatabaseProvider));
});

final sessionRepoProvider = Provider<SessionRepo>((ref) {
  return SessionRepo(ref.watch(appDatabaseProvider));
});

final drawingsRepoProvider = Provider<DrawingsRepo>((ref) {
  return DrawingsRepo(ref.watch(appDatabaseProvider));
});

final callRepoProvider = Provider<CallRepo>((ref) {
  return CallRepo(ref.watch(appDatabaseProvider));
});

final agentRepoProvider = Provider<AgentRepo>((ref) {
  return AgentRepo(ref.watch(appDatabaseProvider));
});

final mcpServerRepoProvider = Provider<McpServerRepo>((ref) {
  return McpServerRepo(ref.watch(appDatabaseProvider));
});
