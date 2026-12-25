import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/ocr/ocr_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

void main() {
  testWidgets('CallScreen renders zh copy', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() => tester.runAsync(db.close));
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    });
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const CallScreen(),
        locale: const Locale('zh'),
        scaffold: true,
      ),
    );
    await settleIdleCall(tester, container);
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    expect(find.text(l10n.actionRedo), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DrawScreen renders zh copy', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const DrawScreen(),
        locale: const Locale('zh'),
        scaffold: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('添加一个图像模型即可开始创作'),
      findsOneWidget,
    ); // l10n.drawNoModelTitle
  });

  testWidgets('OcrScreen renders zh copy', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const OcrScreen(),
        locale: const Locale('zh'),
        scaffold: false,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('选择照片以提取文字。'),
      findsOneWidget,
    ); // l10n.ocrToolPickerGuidance
  });
}
