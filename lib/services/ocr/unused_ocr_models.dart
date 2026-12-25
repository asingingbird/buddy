import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/repos/provider_repo.dart';
import '../../data/repos/repos_provider.dart';
import 'ocr_model_catalog.dart';
import 'ocr_model_manager.dart';

/// An OCR package on disk that the catalog no longer offers, such as the
/// PP-OCRv6 medium package PP-OCRv6 small replaced (IMG-1 A). Nothing reads
/// it and nothing deletes it for the user: Settings lists it under Unused
/// models on disk until the user deletes it there, as a retired speech model
/// (owner, 2026-11-24).
class UnusedOcrModel {
  const UnusedOcrModel({
    required this.id,
    required this.directories,
    required this.sizeBytes,
  });

  /// The package's id, its folder's name in `ocr_models`.
  final String id;

  /// Its folder and what an interrupted download or replacement of it left
  /// beside it (`<id>.partial`, `<id>.download.<n>`, `<id>.replaced.<n>`):
  /// one package to the user, deleted together.
  final List<Directory> directories;

  final int sizeBytes;

  String get name => id;

  /// The offered package that replaced it, when [OcrModelCatalog.retired]
  /// names one.
  OcrModel? get replacedBy {
    final replacement = OcrModelCatalog.retired[id];
    return replacement == null ? null : OcrModelCatalog.byId(replacement);
  }
}

class UnusedOcrModelStorage {
  const UnusedOcrModelStorage();

  static const _root = 'ocr_models';

  /// The package id a folder in `ocr_models` belongs to: its name without
  /// the suffix the model manager gives a download's or a replacement's
  /// working folder.
  static String packageIdOf(String folder) => folder.replaceFirst(
    RegExp(r'(\.partial|\.download\.\d+|\.replaced\.\d+)$'),
    '',
  );

  /// Every package in `ocr_models` the catalog doesn't offer. Files at its
  /// top (the bundled layout model's copy) and hidden folders are not
  /// packages; an offered package's own working folders are its manager's.
  Future<List<UnusedOcrModel>> list() async {
    final base = await getApplicationSupportDirectory();
    final root = Directory(p.join(base.path, _root));
    if (!await root.exists()) return const [];
    final offered = {for (final model in OcrModelCatalog.all) model.id};
    final folders = <String, List<Directory>>{};
    await for (final entity in root.list(followLinks: false)) {
      final name = p.basename(entity.path);
      if (entity is! Directory || name.startsWith('.')) continue;
      final id = packageIdOf(name);
      if (offered.contains(id)) continue;
      (folders[id] ??= []).add(entity);
    }
    final models = <UnusedOcrModel>[];
    for (final MapEntry(key: id, value: directories) in folders.entries) {
      var bytes = 0;
      for (final directory in directories) {
        await for (final file in directory.list(
          recursive: true,
          followLinks: false,
        )) {
          if (file is File) bytes += await file.length();
        }
      }
      directories.sort((a, b) => a.path.compareTo(b.path));
      models.add(
        UnusedOcrModel(id: id, directories: directories, sizeBytes: bytes),
      );
    }
    models.sort((first, second) => first.id.compareTo(second.id));
    return models;
  }

  /// Deletes [model]'s folders and its download row.
  Future<void> delete(UnusedOcrModel model, ProviderRepo repo) async {
    for (final directory in model.directories) {
      if (await directory.exists()) await directory.delete(recursive: true);
    }
    await repo.deleteDownload(model.id);
  }
}

/// Listed again whenever Settings opens it: a list that can't be read says
/// so under the OCR card with Retry (SET-49 line 4 A), and is logged; it is
/// not retried behind the user's back.
final unusedOcrModelsProvider =
    FutureProvider.autoDispose<List<UnusedOcrModel>>((ref) {
      // A data wipe or a test's new manager lists again.
      ref.watch(ocrModelManagerProvider);
      return const UnusedOcrModelStorage().list();
    }, retry: (retryCount, error) => null);

/// Deletes [model] and lists again; used by Settings' Delete.
Future<void> deleteUnusedOcrModel(Ref ref, UnusedOcrModel model) async {
  await const UnusedOcrModelStorage().delete(
    model,
    ref.read(providerRepoProvider),
  );
  ref.invalidate(unusedOcrModelsProvider);
}
