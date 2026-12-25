import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final platform in [TargetPlatform.linux, TargetPlatform.windows]) {
    testWidgets('$platform cold and warm paths wait for ordered consumption', (
      tester,
    ) async {
      final previous = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = platform;
      const channel = MethodChannel('incoming_file');
      const codec = StandardMethodCodec();
      late Completer<List<String>> ready;
      var pulls = 0;
      final nativeQueue = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        expectSync(call.method, 'getPendingFiles');
        if (++pulls == 1) return ready.future;
        final paths = nativeQueue.toList();
        nativeQueue.clear();
        return paths;
      });
      late Directory root;
      late List<File> files;
      late AppDatabase db;
      ProviderContainer newScope() => ProviderContainer(
        overrides: [appDatabaseProvider.overrideWithValue(db)],
      );
      await tester.runAsync(() async {
        ready = Completer<List<String>>();
        db = AppDatabase(NativeDatabase.memory());
        root = await Directory.systemTemp.createTemp('fix2-incoming-');
        files = [
          for (final name in ['first.bbk', 'second.bs', 'third.bbk'])
            await File('${root.path}/$name').writeAsString('fixture'),
        ];
      });
      var container = newScope();
      addTearDown(() async {
        container.dispose();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        debugDefaultTargetPlatformOverride = previous;
        incomingStartupPaths.clear();
        await tester.runAsync(() async {
          await db.close();
          await root.delete(recursive: true);
        });
      });
      await tester.runAsync(() async {
        container.read(incomingFileProvider);
        await Future<void>.delayed(Duration.zero);
      });
      for (var frame = 0; frame < 40; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(container.read(incomingFileProvider), isNull);
      // Native may finish draining an inbox owned by a retired scope.
      await tester.runAsync(() async {
        container.dispose();
        container = newScope();
        container.read(incomingFileProvider);
        await Future<void>.delayed(Duration.zero);
        ready.complete([files[0].path, files[1].path]);
        for (
          var turn = 0;
          turn < 100 && container.read(incomingFileProvider) == null;
          turn++
        ) {
          await Future<void>.delayed(Duration.zero);
        }
      });
      expect(
        container.read(incomingFileProvider)?.path,
        files[0].absolute.path,
      );
      await tester.runAsync(() async {
        nativeQueue.add(files[2].path);
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'incoming_file',
          codec.encodeMethodCall(const MethodCall('pendingFilesAvailable')),
          (_) {},
        );
      });
      expect(
        container.read(incomingFileProvider)?.path,
        files[0].absolute.path,
        reason: 'a warm enqueue must not replace an unconsumed import',
      );
      // The importer takes the active path before opening its UI. A successful
      // import can then restart the scope without redelivering that owned path.
      await tester.runAsync(() async {
        container.read(incomingFileProvider.notifier).take();
        container.dispose();
        container = newScope();
        container.read(incomingFileProvider);
        for (
          var turn = 0;
          turn < 100 && container.read(incomingFileProvider) == null;
          turn++
        ) {
          await Future<void>.delayed(Duration.zero);
        }
      });
      expect(
        container.read(incomingFileProvider)?.path,
        files[1].absolute.path,
      );
      for (final file in files.skip(2)) {
        await tester.runAsync(() async {
          container.read(incomingFileProvider.notifier).consume();
          for (
            var turn = 0;
            turn < 100 && container.read(incomingFileProvider) == null;
            turn++
          ) {
            await Future<void>.delayed(Duration.zero);
          }
        });
        expect(container.read(incomingFileProvider)?.path, file.absolute.path);
      }
      await tester.runAsync(() async {
        container.read(incomingFileProvider.notifier).consume();
        await Future<void>.delayed(Duration.zero);
        for (final file in files) {
          expect(await file.exists(), isTrue);
        }
      });
      expect(container.read(incomingFileProvider), isNull);
      debugDefaultTargetPlatformOverride = previous;
    });
  }
}
