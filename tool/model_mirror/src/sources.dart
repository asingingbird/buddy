import 'dart:convert';
import 'dart:io';

/// Where a mirrored file's bytes come from.
enum MirrorOrigin {
  /// Fetched from the artifact's current authoritative URL.
  download,

  /// Copied from an asset that ships inside this repository.
  repoAsset,

  /// Made by a conversion script kept in another repository (picos's
  /// `tool/upscale/convert.py`), since upstream publishes no file that can
  /// be mirrored as it is; staged from the script's output folder, which
  /// `prepare --from` names, and pinned by its size and SHA-256.
  converted,
}

/// Which Buddy catalog an artifact belongs to.
enum MirrorCatalog {
  onDevice,
  speech,
  ocr,
  bundled,

  /// Published for another app that downloads from the same mirror (picos);
  /// no Buddy catalog lists it, so it has no `catalogId`.
  external,
}

/// How an archive holding a mirrored file is packed, read from its URL.
enum MirrorArchiveFormat { zip, tarGz }

/// The archive a mirrored file is extracted from, when upstream publishes it
/// only inside one.
class MirrorSourceArchive {
  const MirrorSourceArchive({
    required this.format,
    required this.member,
    required this.bytes,
    required this.sha256,
  });

  final MirrorArchiveFormat format;

  /// Path of the file inside the archive.
  final String member;

  /// The archive's exact size in bytes, so an interrupted download resumes.
  final int bytes;

  /// The archive's digest. Required: it is what vouches for the member until
  /// the member's own digest is recorded.
  final String sha256;
}

/// One publishable ModelScope site.
class MirrorSite {
  const MirrorSite({
    required this.key,
    required this.endpoint,
    required this.namespace,
  });

  /// `cn` or `ai`.
  final String key;

  /// The site's API/base endpoint, e.g. `https://modelscope.cn`.
  final String endpoint;

  /// The account that owns the repository on THIS site. The two sites are
  /// independent, so the namespaces legitimately differ.
  final String namespace;

  String repoId(String repo) => '$namespace/$repo';
}

/// One file inside a mirrored artifact.
class MirrorSourceFile {
  const MirrorSourceFile({
    required this.relPath,
    required this.expectedBytes,
    this.url,
    this.assetPath,
    this.convertedBy,
    this.knownSha256,
    this.archive,
  });

  /// Path of the file INSIDE the artifact's versioned directory.
  final String relPath;

  /// Exact size in bytes. Measured, never estimated.
  final int expectedBytes;

  /// Authoritative download URL, for [MirrorOrigin.download] artifacts. For a
  /// file in an [archive], the archive's URL.
  final String? url;

  /// Repository-relative asset path, for [MirrorOrigin.repoAsset] artifacts.
  final String? assetPath;

  /// What makes the file, for [MirrorOrigin.converted] artifacts: the
  /// script and the repository it is in.
  final String? convertedBy;

  /// Digest recorded upstream, when one is published. Preparation always
  /// computes the real digest; this only pins what we already know.
  final String? knownSha256;

  /// The archive at [url] this file is one member of, if any.
  final MirrorSourceArchive? archive;
}

/// One mirrored artifact: a versioned directory of files published under the
/// same id on every site.
class MirrorArtifact {
  const MirrorArtifact({
    required this.id,
    required this.catalog,
    required this.version,
    required this.origin,
    required this.license,
    required this.licenseDir,
    required this.files,
    this.catalogId,
  });

  /// Stable mirror id, e.g. `speech/kokoro-en`. Also the path prefix.
  final String id;

  final MirrorCatalog catalog;

  /// Immutable version segment, e.g. `v1`.
  final String version;

  final MirrorOrigin origin;

  /// SPDX id or license name carried with the artifact.
  final String license;

  /// Directory under `tool/model_mirror/licenses/` holding this artifact's
  /// license and provenance files.
  final String licenseDir;

  /// The Buddy catalog id this artifact serves, when it has one. Bundled
  /// assets and external artifacts have no catalog entry.
  final String? catalogId;

  final List<MirrorSourceFile> files;

  /// Path of this artifact's directory inside the published repository.
  String get repoPath => 'models/$id/$version';

  int get totalBytes => files.fold(0, (sum, f) => sum + f.expectedBytes);
}

/// The checked-in inventory of everything Buddy mirrors.
class MirrorSources {
  const MirrorSources({
    required this.repo,
    required this.sites,
    required this.artifacts,
  });

  /// Repository name, identical on both sites.
  final String repo;

  final List<MirrorSite> sites;
  final List<MirrorArtifact> artifacts;

  static const defaultPath = 'tool/model_mirror/sources.json';

  MirrorSite site(String key) => sites.firstWhere(
    (s) => s.key == key,
    orElse: () => throw FormatException('unknown site: $key'),
  );

  MirrorArtifact? byId(String id) {
    for (final a in artifacts) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// Just the artifacts named in [ids], for `--only`. An unknown id is an
  /// error rather than an empty selection.
  MirrorSources only(Iterable<String> ids) {
    final wanted = ids.toSet();
    for (final id in wanted) {
      if (byId(id) == null) throw FormatException('unknown artifact: $id');
    }
    return MirrorSources(
      repo: repo,
      sites: sites,
      artifacts: [
        for (final artifact in artifacts)
          if (wanted.contains(artifact.id)) artifact,
      ],
    );
  }

  static MirrorSources load([String path = defaultPath]) {
    final file = File(path);
    if (!file.existsSync()) {
      throw FormatException('missing source manifest: $path');
    }
    return parse(file.readAsStringSync());
  }

  static MirrorSources parse(String jsonText) {
    final root = jsonDecode(jsonText);
    if (root is! Map<String, dynamic>) {
      throw const FormatException('sources.json must be a JSON object');
    }
    final repo = _string(root, 'repo');
    final sites = _parseSites(root['sites']);
    final rawArtifacts = root['artifacts'];
    if (rawArtifacts is! List || rawArtifacts.isEmpty) {
      throw const FormatException('artifacts must be a non-empty list');
    }

    final artifacts = <MirrorArtifact>[];
    final ids = <String>{};
    for (final raw in rawArtifacts) {
      final artifact = _parseArtifact(raw);
      if (!ids.add(artifact.id)) {
        throw FormatException('duplicate artifact id: ${artifact.id}');
      }
      artifacts.add(artifact);
    }
    return MirrorSources(repo: repo, sites: sites, artifacts: artifacts);
  }

  static List<MirrorSite> _parseSites(Object? raw) {
    if (raw is! Map<String, dynamic> || raw.isEmpty) {
      throw const FormatException('sites must be a non-empty object');
    }
    final sites = <MirrorSite>[];
    for (final entry in raw.entries) {
      final value = entry.value;
      if (value is! Map<String, dynamic>) {
        throw FormatException('site ${entry.key} must be an object');
      }
      final endpoint = _string(value, 'endpoint');
      if (!endpoint.startsWith('https://')) {
        throw FormatException('site ${entry.key} endpoint must be https');
      }
      sites.add(
        MirrorSite(
          key: entry.key,
          endpoint: endpoint,
          namespace: _string(value, 'namespace'),
        ),
      );
    }
    return sites;
  }

  static MirrorArtifact _parseArtifact(Object? raw) {
    if (raw is! Map<String, dynamic>) {
      throw const FormatException('each artifact must be an object');
    }
    final id = _string(raw, 'id');
    _checkRelative(id, 'artifact id');
    final origin = switch (_string(raw, 'origin')) {
      'download' => MirrorOrigin.download,
      'repoAsset' => MirrorOrigin.repoAsset,
      'converted' => MirrorOrigin.converted,
      final other => throw FormatException('unknown origin: $other'),
    };
    final catalog = switch (_string(raw, 'catalog')) {
      'onDevice' => MirrorCatalog.onDevice,
      'speech' => MirrorCatalog.speech,
      'ocr' => MirrorCatalog.ocr,
      'bundled' => MirrorCatalog.bundled,
      'external' => MirrorCatalog.external,
      final other => throw FormatException('unknown catalog: $other'),
    };
    final rawFiles = raw['files'];
    if (rawFiles is! List || rawFiles.isEmpty) {
      throw FormatException('artifact $id needs a non-empty files list');
    }

    final files = <MirrorSourceFile>[];
    final paths = <String>{};
    for (final rawFile in rawFiles) {
      final file = _parseFile(rawFile, id: id, origin: origin);
      if (!paths.add(file.relPath)) {
        throw FormatException('duplicate file ${file.relPath} in $id');
      }
      files.add(file);
    }

    final catalogId = raw['catalogId'];
    if (catalogId != null && catalogId is! String) {
      throw FormatException('artifact $id has a non-string catalogId');
    }
    final listed =
        catalog != MirrorCatalog.bundled && catalog != MirrorCatalog.external;
    if (!listed && catalogId != null) {
      throw FormatException(
        '${catalog.name} artifact $id must not set catalogId',
      );
    }
    if (listed && catalogId == null) {
      throw FormatException('artifact $id must name its catalog entry');
    }

    return MirrorArtifact(
      id: id,
      catalog: catalog,
      version: _version(raw, id),
      origin: origin,
      license: _string(raw, 'license'),
      licenseDir: _string(raw, 'licenseDir'),
      catalogId: catalogId as String?,
      files: files,
    );
  }

  static MirrorSourceFile _parseFile(
    Object? raw, {
    required String id,
    required MirrorOrigin origin,
  }) {
    if (raw is! Map<String, dynamic>) {
      throw FormatException('artifact $id has a malformed file entry');
    }
    final relPath = _string(raw, 'relPath');
    _checkRelative(relPath, 'file path in $id');

    final bytes = raw['expectedBytes'];
    if (bytes is! int || bytes <= 0) {
      throw FormatException('$id/$relPath needs a positive expectedBytes');
    }

    final url = raw['url'];
    final assetPath = raw['assetPath'];
    final convertedBy = raw['convertedBy'];
    if (origin != MirrorOrigin.converted && convertedBy != null) {
      throw FormatException('$id/$relPath must not set convertedBy');
    }
    switch (origin) {
      case MirrorOrigin.download:
        if (url is! String || !_isFetchable(url)) {
          throw FormatException('$id/$relPath needs an https url');
        }
        if (assetPath != null) {
          throw FormatException('$id/$relPath must not set assetPath');
        }
      case MirrorOrigin.repoAsset:
        if (assetPath is! String || assetPath.isEmpty) {
          throw FormatException('$id/$relPath needs an assetPath');
        }
        _checkRelative(assetPath, 'asset path in $id');
        if (url != null) {
          throw FormatException('$id/$relPath must not set url');
        }
      case MirrorOrigin.converted:
        if (convertedBy is! String || convertedBy.isEmpty) {
          throw FormatException('$id/$relPath needs convertedBy');
        }
        // Nothing but the digest vouches for the bytes of a converted file.
        if (raw['knownSha256'] == null) {
          throw FormatException('$id/$relPath needs a knownSha256');
        }
        if (url != null || assetPath != null) {
          throw FormatException('$id/$relPath must not set url or assetPath');
        }
    }

    return MirrorSourceFile(
      relPath: relPath,
      expectedBytes: bytes,
      url: url as String?,
      assetPath: assetPath as String?,
      convertedBy: convertedBy as String?,
      knownSha256: _sha(raw['knownSha256'], '$id/$relPath'),
      archive: _parseArchive(raw, where: '$id/$relPath', origin: origin),
    );
  }

  /// The archive a download is extracted from, when the entry names one of
  /// its members: the file's `url` is then the archive's.
  static MirrorSourceArchive? _parseArchive(
    Map<String, dynamic> raw, {
    required String where,
    required MirrorOrigin origin,
  }) {
    final member = raw['archiveMember'];
    if (member == null) {
      if (raw['archiveBytes'] != null || raw['archiveSha256'] != null) {
        throw FormatException('$where describes an archive but no member');
      }
      return null;
    }
    if (origin != MirrorOrigin.download) {
      throw FormatException('$where: only a download can come from an archive');
    }
    if (member is! String || member.isEmpty) {
      throw FormatException('$where has a malformed archiveMember');
    }
    _checkRelative(member, 'archive member in $where');

    final bytes = raw['archiveBytes'];
    if (bytes is! int || bytes <= 0) {
      throw FormatException('$where needs a positive archiveBytes');
    }
    final sha = _sha(raw['archiveSha256'], '$where archive');
    if (sha == null) throw FormatException('$where needs an archiveSha256');

    final path = Uri.parse(raw['url'] as String).path;
    final format = path.endsWith('.zip')
        ? MirrorArchiveFormat.zip
        : path.endsWith('.tgz') || path.endsWith('.tar.gz')
        ? MirrorArchiveFormat.tarGz
        : throw FormatException('$where: the archive is not .zip or .tgz');
    return MirrorSourceArchive(
      format: format,
      member: member,
      bytes: bytes,
      sha256: sha,
    );
  }

  static String _version(Map<String, dynamic> raw, String id) {
    final version = _string(raw, 'version');
    if (!RegExp(r'^v\d+$').hasMatch(version)) {
      throw FormatException('artifact $id has a non-versioned segment');
    }
    return version;
  }

  static String? _sha(Object? raw, String where) {
    if (raw == null) return null;
    if (raw is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(raw)) {
      throw FormatException('$where has a malformed sha256');
    }
    return raw;
  }

  /// Real sources must be HTTPS. A loopback HTTP URL is allowed so tests can
  /// drive preparation against a local fixture server.
  static bool _isFetchable(String url) {
    if (url.startsWith('https://')) return true;
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.scheme == 'http' &&
        (uri.host == '127.0.0.1' || uri.host == 'localhost');
  }

  static String _string(Map<String, dynamic> raw, String key) {
    final value = raw[key];
    if (value is! String || value.isEmpty) {
      throw FormatException('missing string field: $key');
    }
    return value;
  }

  /// Rejects absolute paths and traversal, so a manifest can never write or
  /// publish outside the tree it declares.
  static void _checkRelative(String value, String where) {
    if (value.startsWith('/') ||
        value.startsWith('\\') ||
        value.contains('..') ||
        value.contains('//') ||
        RegExp(r'^[a-zA-Z]:').hasMatch(value)) {
      throw FormatException('unsafe $where: $value');
    }
  }
}
