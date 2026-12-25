import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/services/models/mirror/mirror_manifest.dart';
import 'package:buddy/services/ocr/ocr_model_catalog.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _Paths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _Paths(this.path);

  final String path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

/// What the OCR package on disk is, and how much work it costs to say so.
///
/// Two properties that both come down to the same thing — the manager must
/// describe the bytes that are ACTUALLY installed:
///
///   1. [OcrModelFiles.artifactIdentity] is the OCR worker's cache key. If it
///      cannot tell one installed copy from another, a replaced package leaves a
///      worker holding the OLD models with no way to notice.
///   2. Answering "is it installed" hashes ~45 MB. A single completed download
///      invalidates several providers, each of which asks again; re-hashing the
///      whole package for every ask is seconds of IO for an answer that cannot
///      have changed.
///
/// The digest function is injected so a valid install can be staged without
/// producing bytes that hash to the shipped manifest, and so the hashing itself
/// is countable.
void main() {
  // resolve() copies the bundled layout model over the short copy staged
  // below, which reaches for the asset bundle, so the binding must exist.
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late AppDatabase db;

  final model = OcrModelCatalog.ppOcrV6;
  final manifest = kMirroredArtifacts[model.id]!;

  setUp(() {
    root = Directory.systemTemp.createTempSync('ocr-install-identity');
    PathProviderPlatform.instance = _Paths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    // The layout model comes from the app bundle on first resolve. These 3
    // bytes fail its check, so resolve() copies the bundled model over them
    // (APP-27 line 4); the tests stay about the DOWNLOADED package.
    final layout = File(p.join(root.path, 'ocr_models', 'layout_cdla.onnx'))
      ..parent.createSync(recursive: true);
    layout.writeAsBytesSync(const [7, 7, 7]);
  });

  tearDown(() async {
    await db.close();
    if (root.existsSync()) await root.delete(recursive: true);
  });

  File installedFile(String name) =>
      File(p.join(root.path, 'ocr_models', model.id, name));

  /// Writes a full, correctly-sized package whose files carry [marker] in their
  /// first bytes, so two installs of the same VERSION can still be distinguished
  /// by content — exactly what a same-version replacement looks like.
  Future<void> installPackage({required String marker}) async {
    for (final spec in model.files) {
      final file = installedFile(spec.name);
      await file.parent.create(recursive: true);
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(spec.sizeBytes);
      await handle.setPosition(0);
      await handle.writeString('$marker:${spec.name}');
      await handle.close();
    }
  }

  /// Digests by reading the marker prefix rather than the whole file, and reports
  /// the manifest's expected digest for a file carrying [trustedMarker] — so a
  /// staged package can pass verification while remaining cheap to fake.
  ///
  /// [reads] records every file actually digested, which is what makes redundant
  /// hashing visible.
  OcrFileDigest digestTrusting(String trustedMarker, List<String> reads) =>
      (File file) async {
        reads.add(p.basename(file.path));
        final head = await file.openRead(0, 64).first;
        final marker = String.fromCharCodes(head).split(':').first;
        final expected = manifest.files
            .where((entry) => entry.relPath == p.basename(file.path))
            .firstOrNull;
        if (expected == null) return 'unknown-$marker';
        return marker == trustedMarker ? expected.sha256 : 'digest-of-$marker';
      };

  OcrModelManager managerFor(OcrFileDigest digest) =>
      OcrModelManager(ProviderRepo(db), digest: digest);

  test('two same-version installs that differ in content get different '
      'identities', () async {
    // The reachable form of "the worker keeps the replaced models". For
    // PP-OCRv6 every file has a digest in the shipped manifest, so two copies
    // that both VERIFY are necessarily byte-identical. That safety net is the
    // manifest's, not the identity's: [inspect] verifies by SIZE ALONE for any
    // file the manifest has no digest for (a live branch — it is what a catalog
    // model that has not been mirrored yet hits), and two different builds of
    // the same version routinely have identical declared sizes.
    //
    // The identity must therefore be a function of the bytes that were
    // verified, not of the catalog's declared version and sizes — which are
    // equal across both copies by construction.
    const unmirrored = OcrModel(
      id: 'ocr-not-yet-mirrored',
      displayName: 'Unmirrored',
      version: 'v1',
      files: [OcrModelFile(name: 'det.onnx', sizeBytes: 32)],
    );
    expect(
      kMirroredArtifacts.containsKey(unmirrored.id),
      isFalse,
      reason: 'the premise: no manifest digest, so verification is size-only',
    );

    final reads = <String>[];
    final manager = managerFor(digestTrusting('unused', reads));
    Future<void> installUnmirrored(String marker) async {
      final file = File(
        p.join(root.path, 'ocr_models', unmirrored.id, 'det.onnx'),
      );
      await file.parent.create(recursive: true);
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(32);
      await handle.setPosition(0);
      await handle.writeString(marker);
      await handle.close();
    }

    await installUnmirrored('build-a');
    final first = await manager.inspect(unmirrored);
    expect(first.isInstalled, isTrue, reason: 'size-only check passes');

    await installUnmirrored('build-b');
    final second = await manager.inspect(unmirrored);
    expect(second.isInstalled, isTrue);

    expect(
      second.fingerprint,
      isNot(first.fingerprint),
      reason:
          'the fingerprint becomes the OCR worker cache key: two different '
          'installs sharing a version must not look identical, or a live '
          'worker keeps the replaced models loaded with no way to notice',
    );
  });

  // IMG-3 A (owner, 2026-11-21): the package carries the Korean recognizer,
  // and the worker gets it with its own dictionary.
  test('resolve hands over the Korean recognizer and its dictionary', () async {
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', <String>[]));

    final resolved = await manager.resolve();

    expect(resolved, isNotNull);
    expect(resolved!.detPath, installedFile('ppocrv6_det.onnx').path);
    expect(resolved.recPath, installedFile('ppocrv6_rec.onnx').path);
    expect(resolved.koreanRecPath, installedFile('korean_rec.onnx').path);
    // Each dictionary from its own file: the marker heads the first line.
    expect(resolved.dict.first, startsWith('build-a:ppocrv6_dict.txt'));
    expect(resolved.koreanDict, isNotNull);
    expect(resolved.koreanDict!.first, startsWith('build-a:korean_dict.txt'));
  });

  test('the artifact identity is derived from the verified install, not from '
      'catalog constants', () async {
    // The structural half of the same property, for the shipped package: the
    // identity must CARRY the verified fingerprint. A key assembled from the
    // version string and declared sizes is a compile-time constant — it can
    // never change, whatever happens on disk — and a constant cache key cannot
    // ever tell a worker to reload.
    final reads = <String>[];
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', reads));

    final resolved = await manager.resolve();
    final report = await manager.inspect(model);

    expect(resolved, isNotNull);
    expect(report.fingerprint, isNotNull);
    expect(
      resolved!.artifactIdentity,
      contains(report.fingerprint!),
      reason:
          'the worker key must be a function of the bytes that were verified',
    );
  });

  test('the identity is stable while the installed bytes are', () async {
    // The other half of the contract: identity must not churn, or every
    // readiness check would respawn the worker and reload ~45 MB.
    final reads = <String>[];
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', reads));

    final first = await manager.resolve();
    final second = await manager.resolve();

    expect(first!.artifactIdentity, second!.artifactIdentity);
    expect(first.artifactIdentity, isNotEmpty);
  });

  test('an unchanged install is not re-hashed on every inspection', () async {
    // A completed download invalidates the catalog provider AND the typed
    // readiness provider; each re-asks the manager, and `resolve()` asks a third
    // time. Hashing the full package for each is ~45 MB of reads per ask for an
    // answer that cannot have changed since the last one.
    final reads = <String>[];
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', reads));

    expect((await manager.inspect(model)).isInstalled, isTrue);
    final afterFirst = List.of(reads);
    expect(
      afterFirst,
      isNotEmpty,
      reason: 'the first inspection must actually verify the bytes',
    );

    reads.clear();
    expect((await manager.inspect(model)).isInstalled, isTrue);
    expect(
      reads,
      isEmpty,
      reason:
          'nothing on disk changed, so a second inspection must reuse the '
          'verified result instead of re-hashing the whole package',
    );
  });

  test('a file replaced after verification is re-hashed, not trusted', () async {
    // The cache may never outlive the bytes it describes: a package that is
    // swapped, truncated, or corrupted after being verified must fail the next
    // inspection.
    final reads = <String>[];
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', reads));
    expect((await manager.inspect(model)).isInstalled, isTrue);

    // Same size, same name, different content — the case a size check cannot
    // see and a stale cache would wave through.
    await installPackage(marker: 'tampered');
    reads.clear();

    final report = await manager.inspect(model);
    expect(
      report.isInstalled,
      isFalse,
      reason: 'replaced bytes must not be reported as the verified install',
    );
    expect(reads, isNotEmpty, reason: 'changed files must be re-hashed');
  });

  test('a truncated file after verification is caught', () async {
    final reads = <String>[];
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', reads));
    expect((await manager.inspect(model)).isInstalled, isTrue);

    final rec = installedFile('ppocrv6_rec.onnx');
    final handle = await rec.open(mode: FileMode.append);
    await handle.truncate(model.files.last.sizeBytes - 1);
    await handle.close();

    expect((await manager.inspect(model)).isInstalled, isFalse);
  });

  test('a deleted file after verification is caught', () async {
    final reads = <String>[];
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', reads));
    expect((await manager.inspect(model)).isInstalled, isTrue);

    await installedFile('ppocrv6_det.onnx').delete();

    final report = await manager.inspect(model);
    expect(report.isInstalled, isFalse);
    expect(
      report.state,
      OcrInstallState.incomplete,
      reason: 'files remain, so this is debris rather than "never downloaded"',
    );
  });

  test('deleting the package clears the verified result', () async {
    final reads = <String>[];
    await installPackage(marker: 'build-a');
    final manager = managerFor(digestTrusting('build-a', reads));
    expect((await manager.inspect(model)).isInstalled, isTrue);

    await manager.delete(model);

    expect((await manager.inspect(model)).state, OcrInstallState.absent);
  });
}
