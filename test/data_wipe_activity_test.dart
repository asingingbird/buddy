import 'dart:async';
import 'dart:io';

import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/features/settings/widgets/delete_all_data_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> delete(String keyRef) async {}
}

class _Wipe extends DataWipe {
  _Wipe(AppDatabase db) : super(db: db, keys: _Keys());
  final finished = Completer<int>();
  @override
  Future<int> run() => finished.future;
}

/// Opens the real blocking route, keeping its work pending until teardown.
Future<void> openWipeActivity(
  WidgetTester tester,
  Locale locale, {
  ThemeData? theme,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  final wipe = _Wipe(db);
  addTearDown(() async {
    wipe.finished.complete(0);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await db.close();
  });
  await tester.pumpWidget(
    AppRestartScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        dataWipeProvider.overrideWithValue(wipe),
      ],
      child: MaterialApp(
        locale: locale,
        theme: theme,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(body: DeleteAllDataSection()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final l10n = lookupAppLocalizations(locale);
  await tester.tap(find.text(l10n.aboutDeleteAll));
  await tester.pumpAndSettle();
  await tester.enterText(
    find.byType(TextField),
    l10n.aboutDeleteAllConfirmWord,
  );
  await tester.pump();
  await tester.tap(find.text(l10n.aboutDeleteAllConfirmAction));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('wipe names its blocking activity in ${locale.languageCode}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await openWipeActivity(tester, locale);
      final label = lookupAppLocalizations(locale).aboutDeletingAllData;
      expect(find.text(label), findsOneWidget);
      final spinner = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(CircularProgressIndicator),
      );
      expect(tester.getSize(spinner), const Size(32, 32));
      expect(
        tester.widget<CircularProgressIndicator>(spinner).semanticsLabel,
        label,
      );
      expect(tester.getSemantics(spinner).label, label);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextButton),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(FilledButton),
        ),
        findsNothing,
      );
      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(find.text(label), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }

  test('native Chinese menu and launchers use the agreed wording', () {
    final menu = File(
      'macos/Runner/zh-Hans.lproj/MainMenu.strings',
    ).readAsStringSync();
    expect(menu, contains('"x3v-GG-iWU.title" = "复制";'));
    expect(menu, contains('"9yt-4B-nSM.title" = "智能复制/粘贴";'));
    final desktop = File(
      'linux/runner/resources/io.github.asingingbird.buddy.desktop',
    ).readAsStringSync();
    expect(desktop, contains('Comment[zh_CN]=使用自备 API 密钥的 AI 助手'));
    expect(desktop, contains('Comment=Bring-your-own-key AI assistant'));
    final meta = File(
      'linux/packaging/flatpak/io.github.asingingbird.buddy.metainfo.xml',
    ).readAsStringSync();
    expect(
      meta,
      contains('<summary xml:lang="zh-CN">使用自备 API 密钥的 AI 助手</summary>'),
    );
    expect(
      meta,
      contains('<summary>Bring-your-own-key AI assistant</summary>'),
    );
  });
}
