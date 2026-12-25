// The owner's tenth-review UI cards on the pickers, built with their
// recommended options (owner, 2026-11-11, "the rest just use your
// recommanded options"): XC-50.3 (header glyphs on the title's centre line),
// XC-50.9 (currency and skill pickers under a phone's keyboard on its side)
// and XC-50.14 (the model picker's search hint wraps). The fonts a phone
// draws with, Roboto and Noto Sans CJK SC (support/real_fonts.dart), so sizes
// are real.

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/skill_picker.dart';
import 'package:buddy/features/convert/convert_controller.dart';
import 'package:buddy/features/convert/currency_catalog.dart';
import 'package:buddy/features/convert/currency_picker.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_markdown.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    providers: const [
      ent.Provider(
        id: 'p',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com/v1',
        keyRef: 'k',
      ),
    ],
    models: [
      for (var i = 0; i < 6; i++)
        ent.Model(
          id: '$i',
          providerId: 'p',
          apiName: 'model-$i',
          displayName: 'Model $i',
        ),
    ],
  );
}

class _Catalog extends CurrencyCatalog {
  @override
  List<String> build() => [
    'USD',
    'EUR',
    'CNY',
    'JPY',
    'GBP',
    'CHF',
    'AUD',
    'CAD',
    'HKD',
    'SGD',
  ];
}

class _EmptyRegistry extends AgentRegistry {
  @override
  Future<AgentLibrary> build() async => AgentLibrary.empty;
}

void main() {
  setUpAll(loadRealFonts);

  const statusBar = 24.0;
  const gestureBar = 24.0;

  /// A [size] window under Android's status and gesture bars, at OS text
  /// [scale].
  void window(WidgetTester tester, Size size, {double scale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    tester.view.viewPadding = const FakeViewPadding(
      top: statusBar,
      bottom: gestureBar,
    );
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// Opens a picker with [open] from a button in [container]'s app.
  Future<void> openSheet(
    WidgetTester tester,
    ProviderContainer container,
    Future<Object?> Function(BuildContext) open, {
    Locale locale = const Locale('en'),
  }) async {
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => open(context),
              child: const Text('open'),
            ),
          ),
        ),
        locale: locale,
        theme: AppTheme.light(),
        scaffold: true,
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  group('XC-50.3: header buttons sit on the title\'s centre line', () {
    for (final scale in const [1.0, 2.0]) {
      testWidgets('the skill picker\'s + at ×$scale, in the app theme', (
        tester,
      ) async {
        window(tester, const Size(390, 844), scale: scale);
        final container = ProviderContainer(
          overrides: [
            agentLibraryProvider.overrideWithValue(AgentLibrary.empty),
            agentRegistryProvider.overrideWith(_EmptyRegistry.new),
          ],
        );
        addTearDown(container.dispose);
        await openSheet(tester, container, showSkillPicker);
        final l10n = lookupAppLocalizations(const Locale('en'));
        final title = tester.getRect(find.text(l10n.skillPickerTitle));
        final glyph = tester.getRect(find.byIcon(AppIcons.add));
        expect(
          glyph.center.dy,
          moreOrLessEquals(title.center.dy, epsilon: 0.1),
          reason: 'the + glyph shares the title\'s centre line',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the code panel\'s chips share the title\'s centre line', (
      tester,
    ) async {
      window(tester, const Size(390, 844));
      final code = List.generate(20, (i) => 'line ${i + 1}').join('\n');
      await tester.pumpWidget(
        l10nHost(
          SingleChildScrollView(
            child: AppMarkdown(
              data: '```python\n$code\n```',
              fontSize: 14,
              collapsibleCodeBlocks: true,
            ),
          ),
          theme: AppTheme.light(),
          scaffold: true,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('code-block-show-all')));
      await tester.pumpAndSettle();
      final panel = find.byType(AppPickerSheet);
      final title = tester.getRect(
        find.descendant(of: panel, matching: find.text('Python')),
      );
      final search = tester.getRect(
        find.descendant(of: panel, matching: find.byIcon(AppIcons.search)),
      );
      expect(
        search.center.dy,
        moreOrLessEquals(title.center.dy, epsilon: 0.1),
        reason: 'Search\'s glyph shares the title\'s centre line',
      );
    });
  });

  group('XC-50.9: the currency and skill pickers under a keyboard on a '
      'phone on its side', () {
    const landscape = Size(640, 360);
    const keyboard = 235.0;
    final l10n = lookupAppLocalizations(const Locale('en'));

    Future<ProviderContainer> currencyContainer(WidgetTester tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          // No network: a fixed catalog of the common currencies.
          currencyCatalogProvider.overrideWith(_Catalog.new),
        ],
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        container.read(convertPrefsProvider);
        await pumpEventQueue();
      });
      return container;
    }

    ProviderContainer skillContainer() {
      final container = ProviderContainer(
        overrides: [
          agentLibraryProvider.overrideWithValue(
            AgentLibrary(
              skills: [
                for (final (i, name) in const [
                  'Cite sources',
                  'Grammar coach',
                  'Short answers',
                  'Ask follow-ups',
                  'Plain words',
                  'Step by step',
                ].indexed)
                  Skill(
                    id: 's$i',
                    name: name,
                    description: 'What $name does, in a sentence or two.',
                    instructions: name,
                  ),
              ],
            ),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    /// Types into the picker's field with the keyboard up and checks what
    /// shows above it: no overflow, the title folded, the field whole and the
    /// first result starting right under it, readable above the keyboard.
    Future<void> typeUnderKeyboard(
      WidgetTester tester, {
      required Finder picker,
      required String title,
      required Finder firstResult,
    }) async {
      final field = find.descendant(
        of: picker,
        matching: find.byType(TextField),
      );
      await tester.tap(field);
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: 'no overflow');
      expect(find.text(title), findsNothing, reason: 'the title folds');
      final keyboardTop = landscape.height - keyboard;
      final fieldRect = tester.getRect(field);
      expect(fieldRect.top, greaterThanOrEqualTo(statusBar - 0.01));
      expect(fieldRect.bottom, lessThanOrEqualTo(keyboardTop + 0.01));
      final result = tester.getRect(firstResult);
      expect(
        result.top,
        moreOrLessEquals(fieldRect.bottom, epsilon: 0.5),
        reason: 'the results start right under the compact search',
      );
      expect(result.top, lessThan(keyboardTop), reason: 'it shows');
      // The field keeps its focus, so the keyboard, as the layout folds, and
      // what is typed filters the list.
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(
        tester
            .widget<EditableText>(
              find.descendant(of: field, matching: find.byType(EditableText)),
            )
            .focusNode
            .hasFocus,
        isTrue,
        reason: 'the field keeps the keyboard',
      );
      await tester.enterText(field, 'e');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(title), findsNothing, reason: 'still folded');
      // The title returns when the keyboard closes.
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    for (final scale in const [1.0, 2.0]) {
      testWidgets('currency picker, 640×360 ×$scale, 235 dp keyboard', (
        tester,
      ) async {
        window(tester, landscape, scale: scale);
        final container = await currencyContainer(tester);
        await openSheet(
          tester,
          container,
          (context) => showAppPickerSheet<String>(
            context: context,
            builder: (_) => const CurrencyPicker(value: 'USD'),
          ),
        );
        await typeUnderKeyboard(
          tester,
          picker: find.byType(CurrencyPicker),
          title: l10n.convertCurrencyTab,
          firstResult: find
              .byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith(
                      'currency-row-',
                    ),
              )
              .first,
        );
      });

      testWidgets('skill picker, 640×360 ×$scale, 235 dp keyboard: New '
          'skill folds with the title', (tester) async {
        window(tester, landscape, scale: scale);
        await openSheet(tester, skillContainer(), showSkillPicker);
        expect(findTooltip(l10n.skillNew), findsOneWidget);
        final field = find.descendant(
          of: find.byType(AppPickerSheet),
          matching: find.byType(TextField),
        );
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
        addTearDown(tester.view.resetViewInsets);
        await tester.pumpAndSettle();
        expect(findTooltip(l10n.skillNew), findsNothing);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        await typeUnderKeyboard(
          tester,
          picker: find.byType(AppPickerSheet),
          title: l10n.skillPickerTitle,
          firstResult: find.byType(ListTile).first,
        );
      });
    }

    testWidgets('currency picker, 568×320 ×2 without a keyboard: scrolls as '
        'one page instead of overflowing', (tester) async {
      window(tester, const Size(568, 320), scale: 2);
      final container = await currencyContainer(tester);
      await openSheet(
        tester,
        container,
        (context) => showAppPickerSheet<String>(
          context: context,
          builder: (_) => const CurrencyPicker(value: 'USD'),
        ),
      );
      expect(tester.takeException(), isNull, reason: 'no overflow');
      final title = find.text(l10n.convertCurrencyTab);
      final before = tester.getRect(title).top;
      await tester.drag(
        find.byType(CurrencyPicker),
        const Offset(0, -120),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(
        title.evaluate().isEmpty || tester.getRect(title).top < before,
        isTrue,
        reason: 'the title scrolls away with the list, as one page',
      );
      expect(tester.takeException(), isNull);
    });
  });

  // Its hint is now "Search" (owner, 2026-12-01), which fits one line where
  // "Search models, providers, tags…" took two.
  group('XC-50.14: the model picker\'s search hint is whole', () {
    for (final (locale, size, scale) in const [
      (Locale('en'), Size(320, 640), 1.3),
      (Locale('en'), Size(360, 740), 1.3),
      (Locale('zh'), Size(390, 844), 2.0),
    ]) {
      testWidgets('${locale.languageCode} ${size.width.toInt()} px '
          '×$scale: the whole hint on one line', (tester) async {
        window(tester, size, scale: scale);
        final container = ProviderContainer(
          overrides: [providersControllerProvider.overrideWith(_Models.new)],
        );
        addTearDown(container.dispose);
        await container.read(providersControllerProvider.future);
        await openSheet(
          tester,
          container,
          (context) => showAppPickerSheet<void>(
            context: context,
            builder: (_) =>
                ModelPickerSheet(currentRef: '', onSelected: (_) {}),
          ),
          locale: locale,
        );
        final hint = lookupAppLocalizations(locale).commonSearch;
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: find.byType(ModelPickerSheet),
            matching: find.text(hint),
          ),
        );
        expect(
          paragraph.didExceedMaxLines,
          isFalse,
          reason: 'the hint is not cut',
        );
        final line = paragraph.getFullHeightForCaret(
          const TextPosition(offset: 0),
        );
        final lines = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: hint.length),
        );
        final rows = {
          for (final box in lines) ((box.top + box.bottom) / 2 / line).floor(),
        };
        expect(rows, hasLength(1), reason: 'one line');
        expect(tester.takeException(), isNull);
      });
    }
  });
}
