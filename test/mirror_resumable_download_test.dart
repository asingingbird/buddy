import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/speech/speech_model.dart';
import 'package:buddy/services/models/mirror/mirror_resolver.dart';
import 'package:crypto/crypto.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'mirror_download_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late AppDatabase db;
  late DownloadFixture fixture;
  final originalHttp = HttpOverrides.current;
  final originalPaths = PathProviderPlatform.instance;

  setUp(() async {
    HttpOverrides.global = null;
    root = await Directory.systemTemp.createTemp('mirror_resume_');
    PathProviderPlatform.instance = DownloadPaths(root.path);
    db = AppDatabase(NativeDatabase.memory());
    fixture = DownloadFixture(root, ProviderRepo(db));
    await fixture.start();
  });

  tearDown(() async {
    await fixture.close();
    await db.close();
    await root.delete(recursive: true);
    HttpOverrides.global = originalHttp;
    PathProviderPlatform.instance = originalPaths;
  });

  test(
    'cancel keeps bytes and metadata when a transfer is interrupted',
    () async {
      await fixture.interrupt();

      expect(await fixture.part.length(), 8192);
      expect(await fixture.sidecar.exists(), isTrue);
      expect(await fixture.installed.exists(), isFalse);
      expect(
        (await fixture.repo.downloadFor(DownloadFixture.model.id))?.status,
        ModelDownloadStatus.failed,
      );
    },
  );

  test(
    'resume requests only remaining bytes when Range is supported',
    () async {
      await fixture.interrupt();
      final offset = await fixture.part.length();
      final progressBytes = <int>[];

      await fixture.manager.download(
        DownloadFixture.model,
        onProgress: (progress) {
          if (progress.receivedBytes case final int received) {
            progressBytes.add(received);
          }
        },
      );

      expect(fixture.ranges, [null, 'bytes=$offset-']);
      expect(fixture.sentBytes.last, fixture.bytes.length - offset);
      expect(progressBytes.first, offset);
      expect(
        sha256.convert(await fixture.installed.readAsBytes()),
        sha256.convert(fixture.bytes),
      );
      expect(await fixture.part.exists(), isFalse);
      expect(await fixture.sidecar.exists(), isFalse);
    },
  );

  test('resume restarts cleanly when the server ignores Range', () async {
    await fixture.interrupt();
    final offset = await fixture.part.length();
    fixture.ignoreRange = true;

    await fixture.manager.download(DownloadFixture.model);

    expect(fixture.ranges[1], 'bytes=$offset-');
    expect(fixture.ranges, hasLength(2));
    expect(await fixture.installed.readAsBytes(), fixture.bytes);
    expect(fixture.sentBytes.last, fixture.bytes.length);
  });

  test('verification deletes a corrupt part when resume completes', () async {
    await fixture.interrupt();
    final handle = await fixture.part.open(mode: FileMode.writeOnlyAppend);
    await handle.setPosition(0);
    await handle.writeByte(255);
    await handle.close();

    await expectLater(
      fixture.manager.download(DownloadFixture.model),
      throwsA(isA<ChecksumMismatch>()),
    );

    expect(await fixture.part.exists(), isFalse);
    expect(await fixture.sidecar.exists(), isFalse);
    expect(await fixture.installed.exists(), isFalse);
    await fixture.manager.download(DownloadFixture.model);
    expect(fixture.ranges.last, isNull);
    expect(await fixture.installed.readAsBytes(), fixture.bytes);
  });

  test(
    'discard removes retained bytes when an interrupted model is discarded',
    () async {
      await fixture.interrupt();
      expect(await fixture.part.exists(), isTrue);
      expect(await fixture.sidecar.exists(), isTrue);

      await fixture.manager.discardPartial(DownloadFixture.model.id);

      expect(await fixture.part.exists(), isFalse);
      expect(await fixture.sidecar.exists(), isFalse);
      expect(await fixture.repo.downloadFor(DownloadFixture.model.id), isNull);
    },
  );

  test('a matching 200 Content-Range resumes without a full request', () async {
    await fixture.interrupt();
    fixture.rangeStatus = 200;

    await fixture.manager.download(DownloadFixture.model);

    expect(fixture.ranges, [null, 'bytes=8192-']);
    expect(await fixture.installed.readAsBytes(), fixture.bytes);
  });

  test('a changed ETag restarts before appending a response', () async {
    await fixture.interrupt();
    fixture.etag = '"v2"';

    await fixture.manager.download(DownloadFixture.model);

    expect(fixture.ranges, [null, 'bytes=8192-', null]);
    expect(await fixture.installed.readAsBytes(), fixture.bytes);
  });

  test(
    'a mismatched range restarts before writing any response bytes',
    () async {
      await fixture.interrupt();
      fixture.mismatchedRange = true;

      await fixture.manager.download(DownloadFixture.model);

      expect(fixture.ranges, [null, 'bytes=8192-', null]);
      expect(await fixture.installed.readAsBytes(), fixture.bytes);
    },
  );

  test(
    'a network interruption retains bytes for a subsequent Range request',
    () async {
      fixture.dropConnection = true;

      await expectLater(
        fixture.manager.download(
          DownloadFixture.model,
          onProgress: (progress) {
            if ((progress.receivedBytes ?? 0) >= 8192 &&
                !fixture.release.isCompleted) {
              fixture.release.complete();
            }
          },
        ),
        throwsA(anything),
      );
      final offset = await fixture.part.length();
      await fixture.manager.download(DownloadFixture.model);

      expect(fixture.ranges, [null, 'bytes=$offset-']);
      expect(await fixture.installed.readAsBytes(), fixture.bytes);
    },
  );
}
