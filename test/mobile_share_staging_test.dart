import 'dart:io';
import 'dart:typed_data';

import 'package:buddy/core/buddy_temp_dir.dart';
import 'package:buddy/ui/widgets/mobile_share_staging_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

class _Paths extends PathProviderPlatform {
  _Paths(this.root);
  final String root;

  @override
  Future<String?> getApplicationCachePath() async => root;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late PathProviderPlatform original;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('buddy-share-test-');
    original = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Paths(root.path);
  });
  tearDown(() async {
    await deleteBuddyTempDir();
    PathProviderPlatform.instance = original;
    await root.delete(recursive: true);
  });

  test('removes stale staged files when staging the next document', () async {
    final old = File(await stageForShare('Old.html', Uint8List.fromList([1])));
    await old.setLastModified(DateTime(2000));
    final unrelated = File(p.join(root.path, 'unrelated.txt'));
    await unrelated.writeAsString('Keep');

    final current = File(
      await stageForShare('Current.pdf', Uint8List.fromList([2])),
    );

    expect(await old.exists(), isFalse);
    expect(await current.readAsBytes(), [2]);
    expect(p.dirname(current.path), isNot(root.path));
    expect(await unrelated.readAsString(), 'Keep');
  });

  test(
    'keeps recent files available when another document is staged',
    () async {
      final first = File(
        await stageForShare('Same.html', Uint8List.fromList([1])),
      );

      final second = File(
        await stageForShare('Same.html', Uint8List.fromList([2])),
      );

      expect(await first.readAsBytes(), [1]);
      expect(await second.readAsBytes(), [2]);
      expect(p.basename(second.path), 'Same.html');
    },
  );
}
