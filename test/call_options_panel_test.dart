import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/services/speech/speech_service_provider.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/idle_call_speech.dart';
import 'support/l10n_host.dart';

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'Call options show two complete rows at 360 px and Text size 20 (${locale.languageCode})',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            uiTextSizeProvider.overrideWith(_Text20.new),
            speechServiceProvider.overrideWithValue(IdleCallSpeech()),
          ],
        );
        addTearDown(container.dispose);
        await tester.binding.setSurfaceSize(const Size(360, 844));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nProviderHost(
            container,
            const CallScreen(),
            locale: locale,
            theme: l10nTheme(themeSize: 20),
            scaffold: true,
          ),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() => pumpEventQueue(times: 30));
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        await tester.tap(find.text(l10n.chatOptions));
        await tester.runAsync(() => pumpEventQueue(times: 30));
        await tester.pumpAndSettle();
        final labels = [
          l10n.callModels,
          l10n.callLanguage,
          l10n.callVoice,
          l10n.callSpeed,
          l10n.callLevel,
        ];
        final rows = <double>{};
        for (final label in labels) {
          final text = find.text(label);
          final rect = tester.getRect(text);
          rows.add(rect.top);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(360));
          expect(
            tester.widget<Text>(text).overflow,
            isNot(TextOverflow.ellipsis),
          );
          expect(
            tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
            isFalse,
          );
        }
        expect(rows, hasLength(2));
        await tester.tap(find.text(l10n.callLevel));
        await tester.pumpAndSettle();
        expect(find.text(l10n.callLevelBeginner), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('picking a Call language keeps the options panel open', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        // A cloud read-aloud model offers more than English (owner, REG-196.8).
        speechServiceProvider.overrideWithValue(
          IdleCallSpeech()..cloudReadAloud = true,
        ),
      ],
    );
    addTearDown(container.dispose);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));

    await tester.tap(find.text(l10n.chatOptions));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.callLanguage));
    await tester.pumpAndSettle();
    expect(find.text(l10n.callLanguageFrench), findsNothing);
    expect(find.text(l10n.callLanguageFr), findsOneWidget);
    await tester.tap(find.text(l10n.callLanguageChinese));
    await tester.pump();

    expect(find.text(l10n.callModels), findsOneWidget);
    expect(find.text(l10n.callLanguageChinese), findsWidgets);
  });

  testWidgets('Call option content rows share the Models panel left inset', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
      ],
    );
    addTearDown(container.dispose);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));

    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();

    final modelsX = tester.getTopLeft(find.byType(TabBarView)).dx + 16;
    await tester.tap(find.text(l10n.callLanguage));
    await tester.pumpAndSettle();
    final languageX = tester
        .getTopLeft(find.text(l10n.callLanguageEnglish).last)
        .dx;

    expect(languageX, moreOrLessEquals(modelsX, epsilon: 1));

    await tester.tap(find.text(l10n.callVoice));
    await tester.pumpAndSettle();
    final voiceX = tester
        .getTopLeft(find.text(l10n.callVoiceGenderFemale).first)
        .dx;
    expect(voiceX, moreOrLessEquals(modelsX, epsilon: 1));

    await tester.tap(find.text(l10n.callLevel));
    await tester.pumpAndSettle();
    final levelX = tester.getTopLeft(find.text(l10n.callLevelBeginner)).dx;
    expect(levelX, moreOrLessEquals(modelsX, epsilon: 1));
  });

  testWidgets(
    'Call options header precedes tabs and selected semantics follow taps',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          speechServiceProvider.overrideWithValue(IdleCallSpeech()),
        ],
      );
      addTearDown(container.dispose);
      final semantics = tester.ensureSemantics();
      try {
        await tester.binding.setSurfaceSize(const Size(600, 1000));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          l10nProviderHost(container, const CallScreen(), scaffold: true),
        );
        await tester.pump(const Duration(milliseconds: 500));
        await tester.runAsync(() => pumpEventQueue(times: 30));
        final l10n = AppLocalizations.of(
          tester.element(find.byType(CallScreen)),
        );
        await tester.tap(find.text(l10n.chatOptions));
        await tester.runAsync(() => pumpEventQueue(times: 30));
        await tester.pumpAndSettle();
        expect(find.byType(AppPickerHeader), findsOneWidget);
        expect(
          tester.getBottomLeft(find.byType(AppPickerHeader)).dy,
          lessThanOrEqualTo(tester.getTopLeft(find.text(l10n.callModels)).dy),
        );
        Finder selectedTab(String label) => find.ancestor(
          of: find.text(label),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Semantics && widget.properties.selected == true,
          ),
        );
        expect(selectedTab(l10n.callModels), findsOneWidget);
        expect(selectedTab(l10n.callLanguage), findsNothing);
        await tester.tap(find.text(l10n.callLanguage));
        await tester.pumpAndSettle();
        expect(selectedTab(l10n.callModels), findsNothing);
        expect(selectedTab(l10n.callLanguage), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets('every Call options tab button has a visible border', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
      ],
    );
    addTearDown(container.dispose);

    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();

    final labels = [
      l10n.callModels,
      l10n.callLanguage,
      l10n.callVoice,
      l10n.callSpeed,
      l10n.callLevel,
    ];
    for (final label in labels) {
      final text = find.text(label);
      final decorated = find.ancestor(
        of: text,
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is AnimatedContainer &&
              widget.decoration is BoxDecoration &&
              (widget.decoration! as BoxDecoration).border != null,
        ),
      );
      expect(decorated, findsOneWidget, reason: label);
    }
  });

  // XC-45.5: a tab's focus tint follows the keyboard-highlight mode, as the
  // message chips' fill does: a touch hides it while the tab keeps focus (so
  // the strip never shows two tinted tabs), and the next key brings it back.
  testWidgets('XC-45.5 a Call options tab shows its focus tint only after a '
      'key', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        speechServiceProvider.overrideWithValue(IdleCallSpeech()),
      ],
    );
    addTearDown(container.dispose);
    await tester.binding.setSurfaceSize(const Size(600, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      l10nProviderHost(container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.runAsync(() => pumpEventQueue(times: 30));
    await tester.pumpAndSettle();

    final speed = find.text(l10n.callSpeed);
    Color? tint() =>
        (tester
                    .widget<AnimatedContainer>(
                      find.ancestor(
                        of: speed,
                        matching: find.byType(AnimatedContainer),
                      ),
                    )
                    .decoration!
                as BoxDecoration)
            .color;
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    Focus.of(tester.element(speed)).requestFocus();
    await tester.pumpAndSettle();
    expect(tint(), isNot(Colors.transparent), reason: 'focused by key');
    // A touch on the strip's own label row, which does nothing.
    await tester.tapAt(tester.getTopLeft(speed) - const Offset(0, 40));
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(speed)).hasFocus, isTrue);
    expect(tint(), Colors.transparent, reason: 'after a touch');
    await tester.sendKeyEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(tint(), isNot(Colors.transparent), reason: 'after a key');
  });

  // The test font draws every glyph a full em wide, so English at Text size
  // 10 measures about what Roboto gives it at the default 14 on a phone: five
  // slots fit, and the strip must be one row of whole labels.
  for (final width in const [460.0, 600.0]) {
    testWidgets(
      'Call options tabs are one row of unwrapped labels when five fit '
      '($width px)',
      (tester) async {
        final l10n = await _openOptions(
          tester,
          size: Size(width, 1000),
          textSize: 10,
        );
        final lineHeight = tester.getSize(find.text(l10n.callVoice)).height;
        final tops = <double>{};
        for (final label in _tabLabels(l10n)) {
          final text = find.text(label);
          tops.add(tester.getRect(text).top);
          expect(tester.getSize(text).height, lineHeight, reason: label);
        }
        expect(tops, hasLength(1));
      },
    );
  }

  testWidgets('Call options tabs are 34 px tall at the default text size', (
    tester,
  ) async {
    final l10n = await _openOptions(
      tester,
      size: const Size(600, 1000),
      textSize: UiTextSizeNotifier.defaultSize,
    );
    for (final label in _tabLabels(l10n)) {
      final tab = find.ancestor(
        of: find.text(label),
        matching: find.byType(AnimatedContainer),
      );
      expect(
        tester.getSize(tab).height,
        moreOrLessEquals(34, epsilon: 0.5),
        reason: label,
      );
    }
  });
}

class _Text20 extends UiTextSizeNotifier {
  @override
  double build() => 20;
}

class _TextSize extends UiTextSizeNotifier {
  _TextSize(this.size);
  final double size;
  @override
  double build() => size;
}

List<String> _tabLabels(AppLocalizations l10n) => [
  l10n.callModels,
  l10n.callLanguage,
  l10n.callVoice,
  l10n.callSpeed,
  l10n.callLevel,
];

/// Opens Call's options sheet at [size] with the app and theme at [textSize].
Future<AppLocalizations> _openOptions(
  WidgetTester tester, {
  required Size size,
  required double textSize,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final container = ProviderContainer(
    overrides: [
      appDatabaseProvider.overrideWithValue(db),
      uiTextSizeProvider.overrideWith(() => _TextSize(textSize)),
      speechServiceProvider.overrideWithValue(IdleCallSpeech()),
    ],
  );
  addTearDown(container.dispose);
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    l10nProviderHost(
      container,
      const CallScreen(),
      theme: l10nTheme(themeSize: textSize),
      scaffold: true,
    ),
  );
  await tester.pump(const Duration(milliseconds: 500));
  await tester.runAsync(() => pumpEventQueue(times: 30));
  final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
  await tester.tap(find.text(l10n.chatOptions));
  await tester.runAsync(() => pumpEventQueue(times: 30));
  await tester.pumpAndSettle();
  return l10n;
}
