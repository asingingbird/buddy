import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/services/settings/model_host_provider.dart';
import 'package:buddy/services/settings/ui_language_provider.dart';
import 'package:buddy/ui/widgets/menu_picker_field.dart';
import 'package:buddy/ui/widgets/quiet_notice.dart';
import 'package:buddy/ui/widgets/send_key_handler.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

/// General holds message input, language, downloads, appearance and Title model.
void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<void> pump(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    final c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    addTearDown(c.dispose);
    tester.view.physicalSize = const Size(900, 1800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    // The screen reads its copy from AppLocalizations, so it needs the shared
    // localized host (which also pins the locale, keeping the English
    // assertions below stable on any machine).
    await tester.pumpWidget(
      l10nProviderHost(c, const GeneralSettingsScreen(), locale: locale),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'generalBanner uses refined copy and omits option-listing fragments in en',
    (tester) async {
      await pump(tester, locale: const Locale('en'));
      expect(
        find.text(
          'App-wide preferences that shape how Buddy looks and behaves.',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('Language, background helpers'), findsNothing);
      expect(find.textContaining('utility model is a small'), findsNothing);
    },
  );

  testWidgets(
    'generalBanner uses refined copy and omits option-listing fragments in zh',
    (tester) async {
      await pump(tester, locale: const Locale('zh'));
      expect(find.text('影响 Buddy 外观与行为的全局偏好设置。'), findsOneWidget);
      expect(find.textContaining('语言、后台助手和文字大小'), findsNothing);
      expect(find.textContaining('辅助模型是一个小而快的模型'), findsNothing);
    },
  );

  testWidgets('has message input, one text size, theme and the Title model', (
    tester,
  ) async {
    await pump(tester);
    // SettingsSectionLabel uppercases its label.
    expect(find.text('MESSAGE INPUT'), findsOneWidget);
    expect(find.text('UTILITY MODEL'), findsNothing);
    expect(find.text('TITLE MODEL'), findsOneWidget);
    expect(find.text('Not set'), findsOneWidget);
    expect(
      find.textContaining('A small, inexpensive model works best.'),
      findsOneWidget,
    );
    expect(find.text('APPEARANCE'), findsOneWidget);
    expect(find.text('Theme'), findsOneWidget);
    expect(find.text('TEXT SIZE'), findsOneWidget);
    expect(find.byType(Slider), findsOneWidget);
  });

  testWidgets('text slider steps 0.1 across 10-20', (tester) async {
    await pump(tester);
    for (final s in tester.widgetList<Slider>(find.byType(Slider))) {
      expect(s.min, 10.0);
      expect(s.max, 20.0);
      expect(s.divisions, 100, reason: '0.1 steps over a range of 10');
    }
  });

  testWidgets('theme picker persists dark and exposes selected semantics', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byType(MenuPickerField<ThemeMode>));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected == true,
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    final saved = await (db.select(
      db.appMeta,
    )..where((m) => m.key.equals('ui.themeMode'))).getSingleOrNull();
    expect(saved?.value, ThemeMode.dark.name);
    expect(find.text('Dark'), findsOneWidget);
  });

  testWidgets('app language and download host dropdowns persist choices', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byType(MenuPickerField<UiLanguage>));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(CompositedTransformFollower),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.selected == true,
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('English').last);
    await tester.pumpAndSettle();
    final language = await (db.select(
      db.appMeta,
    )..where((m) => m.key.equals('ui.language'))).getSingle();
    expect(language.value, 'en');
    await tester.tap(find.byType(MenuPickerField<ModelHostPreference>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ModelScope (International)').last);
    await tester.pumpAndSettle();
    final host = await (db.select(
      db.appMeta,
    )..where((m) => m.key.equals('models.host'))).getSingle();
    expect(host.value, 'modelscope-ai');
    expect(find.text('ModelScope (China)'), findsNothing);
  });

  Finder segment(String label) => find.descendant(
    of: find.byType(SegmentedButton<bool>),
    matching: find.text(label),
  );

  bool enterSendsSelected(WidgetTester tester) => tester
      .widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>))
      .selected
      .single;

  /// The key caps of one shortcut row, joined, mapped to what it does.
  Map<String, String> shortcuts(WidgetTester tester) {
    final rows = <String, String>{};
    for (final row in tester.widgetList<Wrap>(find.byType(Wrap))) {
      final texts = [
        for (final child in row.children)
          if (child is Text)
            child.data!
          else if (child is QuietNotice)
            child.text,
      ];
      final caps = [
        for (final e
            in find
                .descendant(of: find.byWidget(row), matching: find.byType(Text))
                .evaluate())
          (e.widget as Text).data!,
      ].where((t) => !texts.contains(t)).join('+');
      if (texts.isEmpty || caps.isEmpty) continue;
      rows[caps] = texts.last;
    }
    return rows;
  }

  testWidgets('message input: Enter is a two-way choice and the keys follow', (
    tester,
  ) async {
    // Widget tests run as Android by default; this checks the desktop pair.
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await pump(tester);
    expect(find.text('Enter key'), findsOneWidget);
    expect(find.byType(Switch), findsNothing, reason: 'not a lone toggle');
    // Desktop: Enter sends by default, the modifier adds a line.
    expect(enterSendsSelected(tester), isTrue);
    expect(shortcuts(tester), {
      'Enter': 'Send message',
      'Shift+Enter': 'New line',
    });

    await tester.tap(segment('New line'));
    await tester.pumpAndSettle();
    expect(enterSendsSelected(tester), isFalse);
    expect(shortcuts(tester), {
      'Enter': 'New line',
      'Shift+Enter': 'Send message',
    });
    final saved = await (db.select(
      db.appMeta,
    )..where((m) => m.key.equals('chat.enterSends'))).getSingleOrNull();
    expect(saved?.value, 'false');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('one modifier key, picked from a Ctrl, Shift and Alt dropdown', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await pump(tester);
    expect(find.text('Modifier key'), findsOneWidget);

    await tester.tap(find.byType(MenuPickerField<SendModifier>));
    await tester.pumpAndSettle();
    for (final key in ['Ctrl', 'Shift', 'Alt']) {
      expect(find.text(key), findsWidgets, reason: '$key is offered');
    }
    await tester.tap(find.text('Alt').last);
    await tester.pumpAndSettle();

    expect(shortcuts(tester), {
      'Enter': 'Send message',
      'Alt+Enter': 'New line',
    });
    final saved = await (db.select(
      db.appMeta,
    )..where((m) => m.key.equals('chat.sendModifier'))).getSingleOrNull();
    expect(saved?.value, 'alt');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('message input reads naturally in Chinese', (tester) async {
    await pump(tester, locale: const Locale('zh'));
    expect(find.text('消息输入'), findsOneWidget);
    expect(find.text('回车键'), findsOneWidget);
    expect(segment('发送消息'), findsOneWidget);
    expect(segment('换行'), findsOneWidget);
  });

  testWidgets('on a phone, Enter adds a line and the Send button sends; the '
      'modifier appears only once Enter sends', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await pump(tester);
    expect(enterSendsSelected(tester), isFalse);
    expect(find.text('Modifier key'), findsNothing);
    expect(find.byType(QuietNotice), findsNothing);
    expect(shortcuts(tester), {
      'Enter': 'New line',
      'Send button': 'Send message',
    });

    await tester.tap(segment('Send message'));
    await tester.pumpAndSettle();
    expect(find.text('Modifier key'), findsOneWidget);
    expect(find.byType(QuietNotice), findsOneWidget);
    expect(shortcuts(tester), {
      'Enter': 'Send message',
      'Shift+Enter': 'New line (connected keyboard)',
    });
    debugDefaultTargetPlatformOverride = null;
  });
}
