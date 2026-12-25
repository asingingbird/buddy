import 'dart:io';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/unused_speech_models_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/l10n/app_localizations_zh.dart';
import 'package:buddy/services/notification/durable_removal.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/widgets/confirm_destructive_dialog.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _LockedDirectory extends Fake implements Directory {
  @override
  String get path => '/locked-model';
  @override
  Future<bool> exists() async => true;
  @override
  Future<Directory> delete({bool recursive = false}) async =>
      throw const FileSystemException('Permission denied');
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!ready() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(ready(), isTrue);
}

void main() {
  for (final locale in ['en', 'zh']) {
    final AppLocalizations l10n = locale == 'zh'
        ? AppLocalizationsZh()
        : AppLocalizationsEn();
    for (final count in [1, 2, 5]) {
      testWidgets('$locale clear all names its actual count $count and failure', (
        tester,
      ) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            appLocalizationsProvider.overrideWithValue(l10n),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(c, const Scaffold(), locale: Locale(locale)),
        );
        final notices = c.read(notificationServiceProvider.notifier);
        await tester.runAsync(() async {
          await pumpEventQueue();
          for (var i = 0; i < count; i++) {
            notices.push('Notice $i');
          }
          await pumpEventQueue();
        });
        notices.clearAll();
        await tester.pumpAndSettle();
        final success = locale == 'zh'
            ? '已清除 $count 条通知'
            : '$count notification${count == 1 ? '' : 's'} cleared';
        expect(find.text(success), findsOneWidget);
        expect(find.text(l10n.actionUndo), findsOneWidget);
        expect(c.read(notificationServiceProvider), isEmpty);
        await tester.runAsync(() async {
          await db.customStatement(
            "CREATE TRIGGER fail_save BEFORE INSERT ON app_meta BEGIN SELECT RAISE(ABORT, 'disk full'); END",
          );
        });
        await tester.tap(findTooltip(l10n.actionDismiss));
        await tester.pumpAndSettle();
        await _waitFor(
          tester,
          () => c
              .read(notificationServiceProvider)
              .any((n) => n.level == NotificationLevel.error),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(
            locale == 'zh' ? '未能清除这些通知。' : 'Could not clear the notifications.',
          ),
          findsOneWidget,
        );
        expect(
          c
              .read(notificationServiceProvider)
              .where((n) => n.level != NotificationLevel.error),
          hasLength(count),
        );
      });
    }

    testWidgets(
      '$locale unused model confirmation and failed delete name the action',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            appLocalizationsProvider.overrideWithValue(l10n),
            unusedSpeechModelsProvider.overrideWith(
              (ref) async => [
                UnusedSpeechModel(
                  subpath: 'Locked model',
                  sizeBytes: 123,
                  directory: _LockedDirectory(),
                ),
              ],
            ),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const Scaffold(body: UnusedSpeechModelsSection()),
            locale: Locale(locale),
          ),
        );
        await tester.runAsync(() => pumpEventQueue());
        await tester.pumpAndSettle();
        await tester.tap(findTooltip(l10n.modelActionDelete));
        await tester.pumpAndSettle();
        final body = tester.widget<Text>(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(l10n.confirmDestructiveModel),
          ),
        );
        expect(
          body.data,
          contains(locale == 'zh' ? '八秒内撤销' : 'Undo for eight seconds'),
        );
        await tester.tap(find.widgetWithText(FilledButton, l10n.actionDelete));
        await tester.pumpAndSettle();
        expect(find.text(l10n.historyItemDeleted), findsOneWidget);
        expect(find.text('Locked model'), findsNothing);
        await tester.tap(findTooltip(l10n.actionDismiss));
        await tester.pumpAndSettle();
        await _waitFor(
          tester,
          () => c.read(deferredItemRemovalsProvider).isEmpty,
        );
        await tester.pumpAndSettle();
        expect(find.text(l10n.removalModelFilesFailed), findsOneWidget);
        expect(find.text('Locked model'), findsOneWidget);
      },
    );

    for (final kind in [
      'provider',
      'partial',
      'tag',
      'model',
      'key',
      'agent',
      'skill',
      'unused skill',
    ]) {
      testWidgets('$locale $kind confirmation explains Undo', (tester) async {
        await tester.pumpWidget(
          l10nHost(
            Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () {
                    if (kind == 'partial') {
                      confirmDiscardPartialDownload(context, 'Fixture');
                      return;
                    }
                    final body = switch (kind) {
                      'provider' => l10n.confirmDestructiveProvider,
                      'tag' => l10n.confirmDestructiveTag,
                      'model' => l10n.confirmDestructiveModel,
                      'key' => l10n.confirmDestructiveSearchKey,
                      'agent' => l10n.agentDeleteConfirm('Fixture'),
                      'skill' => l10n.skillDeleteConfirm('Fixture', 'Agent'),
                      _ => l10n.skillDeleteConfirmUnused('Fixture'),
                    };
                    confirmDestructive(context, title: 'Fixture', body: body);
                  },
                  child: const Text('Confirm'),
                ),
              ),
            ),
            locale: Locale(locale),
          ),
        );
        await tester.tap(find.text('Confirm'));
        await tester.pumpAndSettle();
        final dialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
        expect(
          (dialog.content! as Text).data,
          contains(locale == 'zh' ? '八秒内撤销' : 'Undo for eight seconds'),
        );
        await tester.tap(find.text(l10n.actionCancel));
        await tester.pumpAndSettle();
      });
    }
  }
}
