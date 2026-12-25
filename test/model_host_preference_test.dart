import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:buddy/services/models/mirror/mirror_selector.dart';
import 'package:buddy/services/models/mirror/mirror_source.dart';
import 'package:buddy/services/settings/model_host_provider.dart';
import 'package:flutter_test/flutter_test.dart';

MirrorProbe _ok(MirrorSource source, double speed) => MirrorProbe(
  source: source,
  reachable: true,
  supportsRange: true,
  bytesPerSecond: speed,
);

void main() {
  group('the stored value', () {
    test('survives a reordering of the enum', () {
      // Ids are written down so a future edit to the enum's order cannot
      // silently move someone from one site to the other.
      expect(ModelHostPreference.auto.id, 'auto');
      expect(ModelHostPreference.modelScopeCn.id, 'modelscope-cn');
      expect(ModelHostPreference.modelScopeAi.id, 'modelscope-ai');
    });

    test('round-trips through storage', () {
      for (final preference in ModelHostPreference.values) {
        expect(ModelHostPreference.fromId(preference.id), preference);
      }
    });

    test('an unknown or missing value falls back to automatic', () {
      // A downgrade, a corrupt row, or a value from a future release must not
      // leave the app unable to download anything.
      expect(ModelHostPreference.fromId(null), ModelHostPreference.auto);
      expect(ModelHostPreference.fromId(''), ModelHostPreference.auto);
      expect(
        ModelHostPreference.fromId('huggingface'),
        ModelHostPreference.auto,
      );
    });

    test('automatic means measure, the rest name a host', () {
      expect(ModelHostPreference.auto.host, isNull);
      expect(ModelHostPreference.modelScopeCn.host, MirrorHost.modelScopeCn);
      expect(ModelHostPreference.modelScopeAi.host, MirrorHost.modelScopeAi);
    });
  });

  group('a chosen host', () {
    test('is used even when the other measures faster', () async {
      // The point of the setting: someone who can only reach one site should
      // not be overruled by a probe that reaches both.
      var probed = false;
      final resolver = MirrorResolver(
        pinnedHost: MirrorHost.modelScopeCn,
        selector: MirrorSelector(
          probe: (source, total) async {
            probed = true;
            return _ok(
              source,
              source.host == MirrorHost.modelScopeAi ? 9e9 : 1,
            );
          },
        ),
      );

      final resolved = await resolver.resolveSingle(catalogId: _single);

      expect(resolved.primary, contains('modelscope.cn'));
      expect(probed, isFalse, reason: 'a chosen host needs no measuring');
    });

    test('still leaves the other mirror as a fallback', () async {
      // A pinned site that is down should not strand a download the other
      // could finish.
      const resolver = MirrorResolver(pinnedHost: MirrorHost.modelScopeAi);

      final resolved = await resolver.resolveSingle(catalogId: _single);

      expect(resolved.primary, contains('modelscope.ai'));
      expect(resolved.urls, hasLength(2));
      expect(resolved.urls.last, contains('modelscope.cn'));
    });
  });

  group('automatic', () {
    test('measures instead of pinning', () async {
      final resolver = MirrorResolver(
        selector: MirrorSelector(
          probe: (source, total) async =>
              _ok(source, source.host == MirrorHost.modelScopeAi ? 9e6 : 1e6),
        ),
      );

      final resolved = await resolver.resolveSingle(catalogId: _single);

      expect(resolved.primary, contains('modelscope.ai'));
    });
  });
}

/// A mirrored artifact that is a single file.
const _single = 'sherpa-sensevoice-int8';
