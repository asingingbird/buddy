import 'dart:convert';
import 'dart:io';

/// Packs the Microsoft Store package (MSIX) of a release from the `msstore`
/// Windows build, docs/RELEASE.md §5.4 (owner, 2026-11-27, PLAT-33.1 B):
///
///     dart run tool/release/pack_msix.dart --version=1.4.0
///
/// Run on Windows from the repository, right after §5.4's
/// `flutter build windows … --dart-define=DIST_CHANNEL=msstore`, with
/// `MS_STORE_IDENTITY_NAME`, `MS_STORE_PUBLISHER`,
/// `MS_STORE_PUBLISHER_DISPLAY_NAME` and `MS_STORE_DISPLAY_NAME` set to
/// Partner Center's values (§10).
/// It lays the package out in `build/windows/msix/layout` (the build, the
/// Visual C++ runtime, the logos and the filled-in manifest) and packs it
/// with the Windows SDK's makeappx into `build/windows/msix/Buddy-<V>.msix`,
/// which is uploaded to Partner Center unsigned: the Store signs it.
///
/// It refuses any build but the last `flutter build windows` made for the
/// Store: the `windows` build asks the website for updates and offers its
/// download, which a Store install must never do (owner, 2026-11-26, "it
/// only check updates from the source it was installed").
///
/// It packs `build/windows/x64/runner/Release`, the folder that build makes,
/// and takes no other (PLAT-44 line 18: a `--release=<dir>` option let any
/// folder, a `windows` build's too, be packed past the check).
///
/// Options: `--vc-runtime=<dir>` (where msvcp140.dll, vcruntime140.dll and
/// vcruntime140_1.dll are copied from; default `%SystemRoot%\System32`, as
/// Flutter's Windows deployment notes say), `--makeappx=<path>` (default
/// makeappx on PATH, else the newest Windows 10/11 SDK's) and `--out=<file>`.
Future<void> main(List<String> args) async {
  final options = <String, String>{};
  const known = {'version', 'vc-runtime', 'makeappx', 'out'};
  for (final arg in args) {
    final match = RegExp(r'^--([a-z-]+)=(.+)$').firstMatch(arg);
    if (match == null || !known.contains(match[1])) {
      stderr.writeln(
        'usage: pack_msix.dart --version=<x.y.z> '
        '[--vc-runtime=…] [--makeappx=…] [--out=…]',
      );
      exitCode = 2;
      return;
    }
    options[match[1]!] = match[2]!;
  }
  final env = Platform.environment;
  try {
    final version = options['version'];
    if (version == null) throw const MsixPackError('--version is missing');
    final out = await packMsix(
      root: Directory.current,
      version: version,
      identity: StoreIdentity.fromEnvironment(env),
      vcRuntime:
          options['vc-runtime'] ??
          '${env['SystemRoot'] ?? r'C:\Windows'}\\System32',
      makeappx: options['makeappx'] ?? _findMakeappx(env),
      out: options['out'],
    );
    stdout.writeln(
      'Packed ${out.path}: upload it to Partner Center '
      '(docs/RELEASE.md §5.4).',
    );
  } on MsixPackError catch (error) {
    stderr.writeln('error: ${error.message}');
    exitCode = 1;
  }
}

/// Why the package wasn't made.
class MsixPackError implements Exception {
  const MsixPackError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The package identity Partner Center reserved for Buddy (Product
/// management → Product identity), and the app name reserved there, which
/// the manifest must carry exactly.
class StoreIdentity {
  const StoreIdentity({
    required this.name,
    required this.publisher,
    required this.publisherDisplayName,
    required this.displayName,
  });

  factory StoreIdentity.fromEnvironment(Map<String, String> env) {
    String read(String key) {
      final value = env[key]?.trim() ?? '';
      if (value.isEmpty) {
        throw MsixPackError('$key is not set (docs/RELEASE.md §10)');
      }
      return value;
    }

    return StoreIdentity(
      name: read('MS_STORE_IDENTITY_NAME'),
      publisher: read('MS_STORE_PUBLISHER'),
      publisherDisplayName: read('MS_STORE_PUBLISHER_DISPLAY_NAME'),
      displayName: read('MS_STORE_DISPLAY_NAME'),
    );
  }

  /// Package/Identity/Name.
  final String name;

  /// Package/Identity/Publisher, `CN=…`.
  final String publisher;

  /// Package/Properties/PublisherDisplayName.
  final String publisherDisplayName;

  /// Package/Properties/DisplayName: one of the app names reserved for
  /// Buddy in Partner Center, which refuses a package carrying another
  /// ("not one of your reserved app names"). The name Start shows,
  /// VisualElements' DisplayName, is the manifest's own.
  final String displayName;
}

/// The runtime DLLs a Flutter Windows build needs beside its .exe, which a
/// Windows without the Visual C++ Redistributable lacks.
const vcRuntimeDlls = [
  'msvcp140.dll',
  'vcruntime140.dll',
  'vcruntime140_1.dll',
];

/// Lays out and packs the Store package of [version] from the Windows build
/// in [release]; returns the .msix. [root] is the repository.
Future<File> packMsix({
  required Directory root,
  required String version,
  required StoreIdentity identity,
  required String vcRuntime,
  required String makeappx,
  String? out,
}) async {
  final parts = RegExp(r'^(\d+)\.(\d+)\.(\d+)$').firstMatch(version);
  if (parts == null || [1, 2, 3].any((i) => int.parse(parts[i]!) > 65535)) {
    throw MsixPackError(
      '--version=$version is not the release\'s build name, x.y.z',
    );
  }
  final buildDir = Directory('${root.path}/build/windows/x64/runner/Release');
  _checkStoreBuild(
    File('${root.path}/windows/flutter/ephemeral/generated_config.cmake'),
    version,
  );
  if (!File('${buildDir.path}/buddy.exe').existsSync()) {
    throw MsixPackError('${buildDir.path} has no buddy.exe: build it first');
  }
  final missing = [
    for (final dll in vcRuntimeDlls)
      if (!File('$vcRuntime/$dll').existsSync()) dll,
  ];
  if (missing.isNotEmpty) {
    throw MsixPackError(
      '$vcRuntime has no ${missing.join(', ')}: install the Visual C++ '
      'Redistributable, or pass --vc-runtime=<dir> with them',
    );
  }

  final packaging = '${root.path}/windows/packaging/msix';
  final msixDir = Directory('${root.path}/build/windows/msix');
  final layout = Directory('${msixDir.path}/layout');
  if (layout.existsSync()) await layout.delete(recursive: true);
  await layout.create(recursive: true);
  await _copyTree(buildDir, layout);
  for (final dll in vcRuntimeDlls) {
    await File('$vcRuntime/$dll').copy('${layout.path}/$dll');
  }
  await _copyTree(
    Directory('$packaging/Assets'),
    Directory('${layout.path}/Assets'),
  );
  final manifest = fillManifest(
    File('$packaging/AppxManifest.xml').readAsStringSync(),
    version: '$version.0',
    identity: identity,
  );
  await File('${layout.path}/AppxManifest.xml').writeAsString(manifest);

  final package = File(out ?? '${msixDir.path}/Buddy-$version.msix');
  await package.parent.create(recursive: true);
  final result = await Process.run(makeappx, [
    'pack',
    '/o',
    '/d',
    _native(layout.path),
    '/p',
    _native(package.path),
  ]);
  if (result.exitCode != 0 || !package.existsSync()) {
    throw MsixPackError(
      'makeappx failed (${result.exitCode}):\n${result.stdout}${result.stderr}',
    );
  }
  return package;
}

/// The manifest template with its `{{…}}` values filled, each escaped for
/// XML. The Store wants the fourth part of [version] to be 0.
String fillManifest(
  String template, {
  required String version,
  required StoreIdentity identity,
}) {
  const escape = HtmlEscape(HtmlEscapeMode.attribute);
  final values = {
    'VERSION': version,
    'IDENTITY_NAME': identity.name,
    'PUBLISHER': identity.publisher,
    'PUBLISHER_DISPLAY_NAME': identity.publisherDisplayName,
    'DISPLAY_NAME': identity.displayName,
  };
  final filled = template.replaceAllMapped(RegExp(r'\{\{([A-Z_]+)\}\}'), (m) {
    final value = values[m[1]];
    if (value == null) throw MsixPackError('the manifest asks for {{${m[1]}}}');
    return escape.convert(value);
  });
  if (filled.contains('{{')) {
    throw const MsixPackError('the manifest has a value left in double braces');
  }
  return filled;
}

/// Refuses a build that isn't the Store's: the last `flutter build windows`
/// wrote its Dart defines, base64 each, and its version into [config].
void _checkStoreBuild(File config, String version) {
  if (!config.existsSync()) {
    throw MsixPackError(
      'no ${config.path}: run §5.4\'s flutter build windows first',
    );
  }
  final text = config.readAsStringSync();
  final encoded = RegExp(r'"DART_DEFINES=([^"]*)"').firstMatch(text)?[1] ?? '';
  final defines = <String, String>{};
  for (final item in encoded.split(',')) {
    if (item.isEmpty) continue;
    final String define;
    try {
      define = utf8.decode(base64.decode(item));
    } on FormatException {
      continue;
    }
    final at = define.indexOf('=');
    if (at > 0) defines[define.substring(0, at)] = define.substring(at + 1);
  }
  final problems = [
    if (defines['DIST_CHANNEL'] != 'msstore')
      'it was built with DIST_CHANNEL=${defines['DIST_CHANNEL'] ?? '(none)'}, '
          'not msstore: the Store package is never made from the `windows` '
          'build, which asks the website for updates',
    if (!RegExp(
      r'^[0-9A-Za-z]{12}$',
    ).hasMatch(defines['MS_STORE_PRODUCT_ID']?.trim() ?? ''))
      'it has no MS_STORE_PRODUCT_ID, the Store\'s twelve-character product id '
          'that Check for updates opens',
    // The three public endpoints are compiled-in defaults, so a build need
    // not pass them; an EMPTY define is how a build hides its row.
    for (final key in ['SUPPORT_EMAIL', 'PRIVACY_POLICY_URL', 'HELP_URL'])
      if (defines[key] != null && defines[key]!.trim().isEmpty)
        'it has an empty $key define, which hides that row',
    if (!text.contains('"DART_OBFUSCATION=true"')) 'it isn\'t obfuscated',
    if (!RegExp(
      'set\\(FLUTTER_VERSION "${RegExp.escape(version)}\\+\\d+"',
    ).hasMatch(text))
      'it isn\'t version $version (--build-name=\$V)',
  ];
  if (problems.isNotEmpty) {
    throw MsixPackError(
      'the last flutter build windows is not the Store build of $version '
      '(docs/RELEASE.md §5.4): ${problems.join('; ')}',
    );
  }
}

Future<void> _copyTree(Directory from, Directory to) async {
  await to.create(recursive: true);
  await for (final entity in from.list(recursive: true, followLinks: false)) {
    final relative = entity.path.substring(from.path.length + 1);
    final target = '${to.path}/$relative';
    if (entity is Directory) {
      await Directory(target).create(recursive: true);
    } else if (entity is File) {
      await File(target).parent.create(recursive: true);
      await entity.copy(target);
    }
  }
}

/// [path] with the platform's separators, for makeappx's command line.
String _native(String path) => path.replaceAll('/', Platform.pathSeparator);

/// makeappx on PATH, else the newest x64 one under the Windows 10/11 SDK.
String _findMakeappx(Map<String, String> env) {
  final kits = Directory(
    '${env['ProgramFiles(x86)'] ?? r'C:\Program Files (x86)'}'
    r'\Windows Kits\10\bin',
  );
  if (!kits.existsSync()) return 'makeappx';
  final found = [
    for (final dir in kits.listSync().whereType<Directory>())
      if (File('${dir.path}\\x64\\makeappx.exe').existsSync())
        '${dir.path}\\x64\\makeappx.exe',
  ]..sort(_byVersion);
  final onPath = (env['PATH'] ?? '')
      .split(';')
      .any((dir) => File('$dir\\makeappx.exe').existsSync());
  return onPath || found.isEmpty ? 'makeappx' : found.last;
}

/// Orders SDK folders such as 10.0.22621.0 by their numbers.
int _byVersion(String a, String b) {
  List<int> numbers(String path) => [
    for (final part
        in RegExp(
              r'\\(\d+(?:\.\d+)*)\\x64\\',
            ).firstMatch(path)?[1]?.split('.') ??
            <String>[])
      int.parse(part),
  ];
  final x = numbers(a), y = numbers(b);
  for (var i = 0; i < x.length && i < y.length; i++) {
    if (x[i] != y[i]) return x[i].compareTo(y[i]);
  }
  return x.length.compareTo(y.length);
}
