import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:buddy/core/bundled_licenses.dart';
import 'package:buddy/core/public_suffix_list.dart';
import 'package:buddy/domain/llm/message.dart';
import 'package:buddy/services/mcp/mcp_server_proposal.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../tool/check_release_metadata.dart' as release;
import '../tool/release/update_public_suffix_list.dart';

/// Round 83, the owner's answer of 2026-11-18, REG-272.psl A: the bundled
/// Public Suffix List, read on first use and refreshed each release; its
/// rules (wildcards and exceptions too); Buddy's own lists before it is
/// read; the Open-source licenses entry; the release gate and `make psl`.
/// (The verdicts the helper and the card get: r83_mcp_trust_test.dart.)
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final bundled = File(PublicSuffixList.asset);
  final bundledText = bundled.readAsStringSync();
  // Whichever copy `make psl` last wrote: the dates below count from it,
  // so a refresh changes no test.
  final bundledVersion = release.publicSuffixListVersion(bundledText)!;
  String day(DateTime d) => d.toIso8601String().substring(0, 10);

  McpServerProposal said(String host, String domain) => McpServerProposal(
    id: 'p',
    title: 'Acme',
    url: 'https://$host/mcp',
    authKind: 'bearer',
    publisher: 'Acme',
    official: true,
    publisherDomain: domain,
    sourceUrl: 'https://$host/',
    summary: 'Notes.',
  );

  group('the rules', () {
    final list = PublicSuffixList.parse('''
// A comment line; the next is blank.

com
co.uk extra words after whitespace are ignored
*.ck
!www.ck
// ===BEGIN PRIVATE DOMAINS===
github.io
*.awsapprunner.com
// ===END PRIVATE DOMAINS===
''');

    test('names, wildcards and exceptions, by section', () {
      expect(list.length, 6);
      expect(list.suffixOf('mcp.notion.com'), (labels: 1, private: false));
      expect(list.suffixOf('mcp.acme.co.uk'), (labels: 2, private: false));
      // Every name one label under ck is a suffix…
      expect(list.suffixOf('mcp.acme.co.ck'), (labels: 2, private: false));
      // …but www.ck is a domain: its suffix is ck.
      expect(list.suffixOf('mcp.www.ck'), (labels: 1, private: false));
      expect(list.suffixOf('www.ck'), (labels: 1, private: false));
      expect(list.suffixOf('acme.github.io'), (labels: 2, private: true));
      expect(list.suffixOf('x.abc.us-east-1.awsapprunner.com'), (
        labels: 3,
        private: true,
      ));
      // No rule: the last label (the implied *).
      expect(list.suffixOf('mcp.example.zz'), (labels: 1, private: false));
    });

    test('the bundled list is a whole copy, with its VERSION', () {
      expect(release.publicSuffixListProblems(bundledText), isEmpty);
      expect(release.publicSuffixListVersion(bundledText), isNotNull);
      final list = PublicSuffixList.parse(bundledText);
      expect(list.length, greaterThan(10000));
      // Its own exceptions and a platform's wildcard.
      expect(list.suffixOf('mcp.city.kawasaki.jp'), (
        labels: 2,
        private: false,
      ));
      expect(list.suffixOf('mcp.foo.kawasaki.jp'), (labels: 3, private: false));
      expect(list.suffixOf('abc.us-east-1.awsapprunner.com'), (
        labels: 3,
        private: true,
      ));
      expect(list.suffixOf('x.vic.gov.au'), (labels: 3, private: false));
    });

    test('read once, quickly, and a check costs little', () {
      final read = Stopwatch()..start();
      final list = PublicSuffixList.parse(bundledText);
      read.stop();
      final check = Stopwatch()..start();
      for (var i = 0; i < 10000; i++) {
        list.suffixOf('mcp-$i.eu-west-1.lambda-url.on.aws');
      }
      check.stop();
      debugPrint(
        'PSL parse ${read.elapsedMilliseconds} ms; 10,000 checks '
        '${check.elapsedMilliseconds} ms',
      );
      expect(read.elapsed, lessThan(const Duration(seconds: 1)));
      expect(check.elapsed, lessThan(const Duration(seconds: 1)));
    });
  });

  group('the bundled asset', () {
    tearDown(() => PublicSuffixList.debugSetForTesting(null));

    test('is read through the asset bundle on first use only', () async {
      PublicSuffixList.debugSetForTesting(null);
      expect(PublicSuffixList.loadedOrNull, isNull);
      // pubspec.yaml bundles it.
      final list = await PublicSuffixList.load();
      expect(PublicSuffixList.loadedOrNull, same(list));
      expect(list.length, PublicSuffixList.parse(bundledText).length);
      expect(await PublicSuffixList.load(), same(list));
    });

    test('callers at the same time share one read', () async {
      PublicSuffixList.debugSetForTesting(null);
      final bundle = _Gated();
      final first = PublicSuffixList.load(bundle: bundle);
      final second = PublicSuffixList.load(bundle: bundle);
      expect(identical(first, second), isTrue);
      bundle.open.complete();
      expect(await second, same(await first));
      expect(bundle.reads, 1);
    });

    test('a read that fails is tried again', () async {
      PublicSuffixList.debugSetForTesting(null);
      final bundle = _FailsOnce();
      await expectLater(
        PublicSuffixList.load(bundle: bundle),
        throwsA(isA<FlutterError>()),
      );
      expect(PublicSuffixList.loadedOrNull, isNull);
      final list = await PublicSuffixList.load(bundle: bundle);
      expect(bundle.reads, 2);
      expect(list.suffixOf('acme.github.io'), (labels: 2, private: true));
      // The card's reader says null rather than throw, and reads it once the
      // bundle answers.
      PublicSuffixList.debugSetForTesting(null);
      expect(await mcpReadPublicSuffixList(bundle: _FailsOnce()), isNull);
      expect(PublicSuffixList.loadedOrNull, isNull);
      expect(await mcpReadPublicSuffixList(), isNotNull);
    });

    test('until it is read, Buddy\'s own lists decide alone', () async {
      PublicSuffixList.debugSetForTesting(null);
      // A platform only the list names: Official, as before the list.
      expect(
        mcpProposalTrust(said('abc.webflow.io', 'abc.webflow.io')),
        McpProposalTrust.official,
      );
      // Platforms only Buddy's lists name: Third-party before the read too.
      for (final (host, domain) in [
        ('abc-8080.app.github.dev', 'github.dev'),
        ('abc.share.zrok.io', 'zrok.io'),
        ('1.2.3.4.nip.io', 'nip.io'),
        ('abc.oss-cn-hangzhou.aliyuncs.com', 'oss-cn-hangzhou.aliyuncs.com'),
      ]) {
        expect(
          mcpProposalTrust(said(host, domain)),
          McpProposalTrust.thirdParty,
          reason: host,
        );
      }
      expect(await mcpReadPublicSuffixList(), isNotNull);
      expect(
        mcpProposalTrust(said('abc.webflow.io', 'abc.webflow.io')),
        McpProposalTrust.thirdParty,
      );
      expect(
        mcpProposalTrust(said('mcp.notion.com', 'notion.com')),
        McpProposalTrust.official,
      );
    });
  });

  test('the Open-source licenses page lists it, with the MPL', () async {
    registerBundledLicenses();
    final registered = <String, String>{};
    await for (final entry in LicenseRegistry.licenses) {
      final text = entry.paragraphs.map((p) => p.text).join('\n');
      for (final package in entry.packages) {
        registered[package] = text;
      }
    }
    final psl = registered['Public Suffix List']!;
    expect(psl, contains('Mozilla Public License Version 2.0'));
    expect(
      psl,
      contains('https://publicsuffix.org/list/public_suffix_list.dat'),
    );
    expect(psl, contains(PublicSuffixList.asset));
    expect(
      File('THIRD_PARTY_NOTICES.md').readAsStringSync(),
      contains('| Public Suffix List'),
    );
  });

  group('the release keeps it fresh', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('r83-psl-');
      File('${root.path}/pubspec.yaml').writeAsStringSync(
        'description: A sufficiently descriptive fixture application\n'
        'version: 1.2.3+4\n',
      );
      File('${root.path}/lib/core/app_build_info.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          "const String appVersionName = '1.2.3';\n"
          'const int appBuildNumber = 4;\n',
        );
      File(
          '${root.path}/linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
        )
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '<component>\n  <releases>\n'
          '    <release version="1.2.3" '
          'date="${day(bundledVersion.add(const Duration(days: 14)))}"/>\n'
          '    <release version="1.2.2" date="2026-09-26"/>\n'
          '  </releases>\n</component>\n',
        );
    });
    tearDown(() => root.deleteSync(recursive: true));

    File list() => File('${root.path}/${release.publicSuffixListPath}');

    /// The bundled copy published on [d] instead.
    String withVersion(DateTime d) => bundledText.replaceFirst(
      RegExp(r'^// VERSION: .*$', multiLine: true),
      '// VERSION: ${day(d)}_00-00-00_UTC',
    );
    final older = bundledVersion.subtract(const Duration(days: 1));
    final newer = bundledVersion.add(const Duration(days: 1));

    test(
      'the gate wants a list at most two weeks older than the release',
      () async {
        Future<List<String>> gate() => release.checkReleaseMetadata(root: root);
        expect(await gate(), isEmpty, reason: 'no list in a fixture: skipped');
        list()
          ..createSync(recursive: true)
          ..writeAsStringSync(bundledText);
        // Published 14 days before the release: just fresh enough.
        expect(await gate(), isEmpty);
        list().writeAsStringSync(withVersion(older));
        expect(await gate(), [
          allOf(
            contains(release.publicSuffixListPath),
            contains('make psl'),
            contains(day(older)),
          ),
        ]);
        // Cut short: it says so, whatever its date.
        list().writeAsStringSync(
          bundledText.substring(0, bundledText.indexOf('// ===END ICANN')),
        );
        expect(await gate(), [contains('cut short')]);
      },
    );

    test('the repository\'s own list passes its gate', () async {
      expect(
        (await release.checkReleaseMetadata()).where(
          (f) => f.contains(release.publicSuffixListPath),
        ),
        isEmpty,
      );
    });

    test('make psl writes a whole, newer copy unmodified', () async {
      final bytes = utf8.encode(withVersion(newer));
      final requested = <Uri>[];
      final message = await updatePublicSuffixList(
        root,
        fetch: (uri) async {
          requested.add(uri);
          return bytes;
        },
      );
      expect(requested, [Uri.parse(release.publicSuffixListUrl)]);
      expect(list().readAsBytesSync(), bytes);
      expect(message, contains('Commit it'));
      expect(await release.checkReleaseMetadata(root: root), isEmpty);

      // Older than the one there, cut short or not text: nothing written.
      for (final bad in [
        utf8.encode(withVersion(older)),
        utf8.encode(bundledText.substring(0, 200000)),
        [0xC3, 0x28],
      ]) {
        await expectLater(
          updatePublicSuffixList(root, fetch: (_) async => bad),
          throwsA(isA<StateError>()),
        );
        expect(list().readAsBytesSync(), bytes);
      }
    });

    test('make psl and the runbook name the step', () {
      expect(File('Makefile').readAsStringSync(), contains('\npsl: ##'));
      expect(
        File('tool/run.dart').readAsStringSync(),
        contains("'tool/release/update_public_suffix_list.dart'"),
      );
      final runbook = File('docs/RELEASE.md').readAsStringSync();
      expect(runbook, contains('make psl'));
      // A hotfix refreshes it too, after its bump, or the gate stops it.
      final hotfix = runbook.split('### 9.3').last.split('### 9.4').first;
      expect(
        hotfix.indexOf('make psl'),
        greaterThan(hotfix.indexOf('make bump TO=')),
      );
      expect(
        hotfix.indexOf('make psl'),
        lessThan(hotfix.indexOf('check_release_metadata.dart')),
      );
    });
  });
}

/// An asset bundle whose first read of the list fails.
class _FailsOnce extends CachingAssetBundle {
  var reads = 0;
  @override
  Future<ByteData> load(String key) async {
    reads++;
    if (reads == 1) throw FlutterError('Unable to load asset: "$key".');
    return rootBundle.load(key);
  }
}

/// An asset bundle that answers once [open] completes.
class _Gated extends CachingAssetBundle {
  final open = Completer<void>();
  var reads = 0;
  @override
  Future<ByteData> load(String key) async {
    reads++;
    await open.future;
    return rootBundle.load(key);
  }
}
