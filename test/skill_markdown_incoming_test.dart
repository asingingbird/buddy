import 'dart:io';

import 'package:buddy/services/incoming/incoming_file_service.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'already-received Markdown files are queued without changing associations',
    (tester) async {
      const channel = MethodChannel('incoming_file');
      final previous = debugDefaultTargetPlatformOverride;
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      final container = ProviderContainer();
      late Directory root;
      late List<File> files;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (_) async => <String>[],
      );
      addTearDown(() async {
        container.dispose();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        );
        incomingStartupPaths.clear();
        await root.delete(recursive: true);
      });
      try {
        await tester.runAsync(() async {
          root = await Directory.systemTemp.createTemp('skill-incoming-');
          files = [
            for (final ext in ['md', 'markdown', 'txt'])
              await File('${root.path}/skill.$ext').writeAsString('# Markdown'),
          ];
          incomingStartupPaths.addAll(files.map((file) => file.path));
          container.read(incomingFileProvider);
          for (
            var turn = 0;
            turn < 100 && container.read(incomingFileProvider) == null;
            turn++
          ) {
            await Future<void>.delayed(Duration.zero);
          }
        });
        for (final file in files) {
          expect(container.read(incomingFileProvider), (
            path: file.absolute.path,
            kind: IncomingFileKind.agentOrSkill,
          ));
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
        }
        expect(container.read(incomingFileProvider), isNull);
        expect(
          files.every((file) => file.existsSync()),
          isTrue,
          reason: 'desktop incoming paths remain user-owned',
        );
      } finally {
        debugDefaultTargetPlatformOverride = previous;
      }
    },
  );
}
