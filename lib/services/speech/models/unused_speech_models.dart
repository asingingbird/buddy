import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../../data/repos/repos_provider.dart';
import 'speech_model_catalog.dart';
import 'speech_model_manager.dart';

class UnusedSpeechModel {
  const UnusedSpeechModel({
    required this.subpath,
    required this.sizeBytes,
    required this.directory,
    this.modelId,
  });
  final String subpath;
  final int sizeBytes;
  final Directory directory;
  final String? modelId;
  String get id => modelId ?? name;
  String get name => p.basename(subpath);
}

/// The catalog subpath of the model folder at [entryPath], under [folder]:
/// the folder's name, read in [paths]' style (the platform's), joined with
/// '/' on every platform, as expectedSubpath and the download rows'
/// extractSubpath are. A Windows '\' would match no catalog model and list
/// every installed one as unused (SPEECH-46).
@visibleForTesting
String speechModelSubpath(String folder, String entryPath, p.Context paths) =>
    p.posix.join(folder, paths.basename(entryPath));

class UnusedSpeechModelStorage {
  const UnusedSpeechModelStorage();

  Future<List<UnusedSpeechModel>> list(
    SpeechModelManager manager, {
    Map<String, String> modelIdsBySubpath = const {},
    @visibleForTesting p.Context? pathContext,
  }) async {
    final paths = pathContext ?? p.context;
    final base = await getApplicationSupportDirectory();
    final current = SpeechModelCatalog.all.map(manager.expectedSubpath).toSet();
    final models = <UnusedSpeechModel>[];
    for (final folder in const ['speech_models']) {
      final root = Directory(p.join(base.path, folder));
      if (!await root.exists()) continue;
      await for (final entity in root.list(followLinks: false)) {
        final name = paths.basename(entity.path);
        if (entity is! Directory || name.startsWith('.')) continue;
        final subpath = speechModelSubpath(folder, entity.path, paths);
        if (current.contains(subpath)) continue;
        var bytes = 0;
        await for (final file in entity.list(
          recursive: true,
          followLinks: false,
        )) {
          if (file is File) bytes += await file.length();
        }
        models.add(
          UnusedSpeechModel(
            subpath: subpath,
            sizeBytes: bytes,
            directory: entity,
            modelId: modelIdsBySubpath[subpath],
          ),
        );
      }
    }
    models.sort((first, second) => first.subpath.compareTo(second.subpath));
    return models;
  }

  Future<void> delete(UnusedSpeechModel model) async {
    if (await model.directory.exists()) {
      await model.directory.delete(recursive: true);
    }
  }
}

final unusedSpeechModelsProvider = FutureProvider<List<UnusedSpeechModel>>((
  ref,
) async {
  final manager = ref.watch(speechModelManagerProvider);
  final downloads = await ref.read(providerRepoProvider).allDownloads();
  return const UnusedSpeechModelStorage().list(
    manager,
    modelIdsBySubpath: {
      for (final download in downloads)
        if (download.extractSubpath != null)
          download.extractSubpath!: download.modelId,
    },
  );
});
