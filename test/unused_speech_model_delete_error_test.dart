import 'dart:async';
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/unused_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _FailingDirectory implements Directory {
  @override
  String get path => '/fixture/speech_models/retired';
  @override
  Future<bool> exists() async => true;
  final result = Completer<Directory>();
  bool deleting = false;
  @override
  Future<Directory> delete({bool recursive = false}) {
    deleting = true;
    return result.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'unused-model delete closes red confirmation before async failure and keeps retryable row',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final directory = _FailingDirectory();
      final model = UnusedSpeechModel(
        subpath: 'speech_models/retired',
        sizeBytes: 10,
        directory: directory,
      );
      final scope = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          unusedSpeechModelsProvider.overrideWith((ref) async => [model]),
        ],
      );
      await tester.pumpWidget(
        l10nProviderHost(
          scope,
          const UnusedSpeechModelsSection(),
          scaffold: true,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(IconButton));
      await tester.pumpAndSettle();
      final l10n = AppLocalizations.of(
        tester.element(find.byType(AlertDialog)),
      );
      final confirm = find.widgetWithText(FilledButton, l10n.actionDelete);
      final button = tester.widget<FilledButton>(confirm);
      final colors = Theme.of(tester.element(confirm)).colorScheme;
      expect(button.style!.backgroundColor!.resolve({}), colors.error);
      expect(button.style!.foregroundColor!.resolve({}), colors.onError);
      await tester.tap(confirm);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(directory.deleting, isFalse, reason: 'Undo retains the files');
      expect(find.text('retired'), findsNothing);
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(directory.deleting, isTrue);
      directory.result.completeError(TimeoutException('delete timeout'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('retired'), findsOneWidget);
      expect(
        scope.read(notificationServiceProvider).last.level,
        NotificationLevel.error,
      );
      // REG-156: a delayed removal failure names the action that failed.
      expect(
        scope.read(notificationServiceProvider).last.message,
        l10n.removalModelFilesFailed,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      scope.dispose();
      await db.close();
    },
  );
}
