import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// Twelve models from two providers, all tagged Coding.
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
      ent.Provider(
        id: 'q',
        name: 'Anthropic',
        kind: ProviderKind.anthropic,
        baseUrl: 'https://api.anthropic.com',
        keyRef: 'k2',
      ),
    ],
    tags: const [
      ent.Tag(id: 'coding', label: 'Coding', colorValue: 0xFF1E88E5),
    ],
    // The picker sorts its list in place.
    models: [
      for (var i = 0; i < 12; i++)
        ent.Model(
          id: '${100 + i}',
          providerId: i.isEven ? 'p' : 'q',
          apiName: 'model-$i',
          displayName: 'Model $i',
          tagIds: const ['coding'],
        ),
    ],
  );
}

/// No models yet.
class _NoModels extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(models: []);
}

/// XC-41.18: the model picker in a sheet too short for it, as on a phone on
/// its side at large text or with the keyboard up. Where the title and search
/// field leave the list a row but the group chips don't, the chips scroll
/// with the list below them; where even the title and field leave less,
/// everything below the drag handle scrolls as one page; a roomy sheet looks
/// as before.
void main() {
  /// Opens the picker in a [size] window under a 24 px status bar, at OS text
  /// [scale] and Buddy's Text size [textSize]; returns what is picked.
  Future<List<String>> openPicker(
    WidgetTester tester, {
    required Locale locale,
    Size size = const Size(568, 320),
    double scale = 2,
    double textSize = UiTextSizeNotifier.defaultSize,
    ProvidersController Function() models = _Models.new,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = ProviderContainer(
      overrides: [providersControllerProvider.overrideWith(models)],
    );
    addTearDown(c.dispose);
    await c.read(providersControllerProvider.future);
    final picked = <String>[];
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showAppPickerSheet<void>(
                context: context,
                builder: (_) =>
                    ModelPickerSheet(currentRef: '', onSelected: picked.add),
              ),
              child: const Text('open'),
            ),
          ),
          locale: locale,
          theme: AppTheme.light(themeSize: textSize),
          scaffold: true,
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return picked;
  }

  /// The sheet's content, below its drag handle.
  Rect content(WidgetTester tester) =>
      tester.getRect(find.byType(ModelPickerSheet));

  /// Whether [finder] takes a tap and shows in the sheet: all of it, or as
  /// much as the sheet holds.
  bool shows(WidgetTester tester, Finder finder) {
    if (finder.hitTestable().evaluate().isEmpty) return false;
    final rect = tester.getRect(finder);
    final area = content(tester);
    final inside =
        rect.top >= area.top - 0.01 && rect.bottom <= area.bottom + 0.01;
    final fills =
        rect.top <= area.top + 0.01 && rect.bottom >= area.bottom - 0.01;
    return inside || fills;
  }

  /// Drags the sheet's content from near its foot, clear of the search
  /// field, in steps of 24 px past the touch slop until [finder] shows:
  /// toward it when it is above or below the sheet; else, while it isn't
  /// built or is under what stays fixed, toward the end, or with [up] toward
  /// the start until the page is at its start and then toward the end (a
  /// two-line search hint, at OS text ×2 and Text size 20, can leave the
  /// group chips below the sheet when it opens; XC-50.14).
  Future<void> reveal(
    WidgetTester tester,
    Finder finder, {
    bool up = false,
  }) async {
    // How far the sheet's vertical scrolls have gone: a drag toward the
    // start that moves none of them has reached the start.
    double scrolled() => [
      for (final state in tester.stateList<ScrollableState>(
        find.descendant(
          of: find.byType(ModelPickerSheet),
          matching: find.byType(Scrollable),
        ),
      ))
        if (state.position.axis == Axis.vertical) state.position.pixels,
    ].fold(0.0, (a, b) => a + b);
    var atStart = false;
    for (var i = 0; i < 120 && !shows(tester, finder); i++) {
      final area = content(tester);
      final rect = finder.evaluate().isEmpty
          ? null
          : tester.getRect(finder.first);
      final above = rect == null
          ? up && !atStart
          : rect.top < area.top || (rect.bottom <= area.bottom && up);
      final before = scrolled();
      await tester.dragFrom(
        Offset(area.left + 4, area.bottom - 4),
        Offset(0, (kDragSlopDefault + 24) * (above ? 1 : -1)),
      );
      await tester.pumpAndSettle();
      if (rect == null && above && scrolled() == before) atStart = true;
    }
    expect(shows(tester, finder), isTrue, reason: '$finder');
  }

  Finder row(String name) => find.widgetWithText(ListTile, name);
  Finder chip(String label) => find.widgetWithText(ActionChip, label);

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final back = findTooltip(l10n.actionBack);
    final title = find.text(l10n.modelSelect);
    final field = find.byType(TextField);
    final chips = [
      l10n.modelRecentlyAdded,
      l10n.modelGroupByProvider,
      l10n.modelGroupByTag,
    ];

    for (final scale in const [1.0, 2.0]) {
      for (final textSize in const [
        UiTextSizeNotifier.defaultSize,
        UiTextSizeNotifier.maxSize,
      ]) {
        testWidgets('XC-41.18 a phone on its side at OS text x$scale and Text '
            'size $textSize opens the model picker with nothing cut: each '
            'group chip is reachable and opens its view, and a model can be '
            'picked (${locale.languageCode})', (tester) async {
          final picked = await openPicker(
            tester,
            locale: locale,
            scale: scale,
            textSize: textSize,
          );
          expect(tester.takeException(), isNull);
          for (final (label, last) in [
            (l10n.modelRecentlyAdded, row('Model 0')),
            (l10n.modelGroupByProvider, row('Anthropic')),
            (l10n.modelGroupByTag, row('Coding')),
          ]) {
            await reveal(tester, chip(label), up: true);
            await tester.tap(chip(label));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull, reason: label);
            // The view opens at its title; its last row can be reached.
            expect(shows(tester, find.text(label)), isTrue, reason: label);
            await reveal(tester, last);
            expect(tester.takeException(), isNull, reason: label);
            await reveal(tester, back, up: true);
            await tester.tap(back);
            await tester.pumpAndSettle();
          }
          await reveal(tester, row('Model 5'));
          await tester.tap(row('Model 5'));
          await tester.pumpAndSettle();
          expect(picked, ['q/105']);
          expect(find.byType(ModelPickerSheet), findsNothing);
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('XC-41.18 at OS text x1 and Text size 20 on a phone on its '
        'side the group chips scroll with the list below the title and search '
        'field, which stay (${locale.languageCode})', (tester) async {
      await openPicker(
        tester,
        locale: locale,
        scale: 1,
        textSize: UiTextSizeNotifier.maxSize,
      );
      expect(tester.takeException(), isNull);
      final above = [tester.getRect(title), tester.getRect(field)];
      expect(shows(tester, chip(l10n.modelRecentlyAdded)), isTrue);
      await reveal(tester, row('Model 7'));
      for (final label in chips) {
        expect(shows(tester, chip(label)), isFalse, reason: label);
      }
      expect([tester.getRect(title), tester.getRect(field)], above);
      await reveal(tester, chip(l10n.modelGroupByTag), up: true);
      expect(tester.takeException(), isNull);
    });

    testWidgets('XC-41.18 at OS text x2 and Text size 20 on a phone on its '
        'side the title and search field leave the list less than a row, so '
        'everything below the drag handle scrolls as one page '
        '(${locale.languageCode})', (tester) async {
      await openPicker(
        tester,
        locale: locale,
        textSize: UiTextSizeNotifier.maxSize,
      );
      expect(tester.takeException(), isNull);
      expect(shows(tester, title), isTrue);
      // The field may open running past the sheet's foot; it is reached by
      // scrolling the one page.
      await reveal(tester, field);
      await reveal(tester, row('Model 7'));
      expect(shows(tester, title), isFalse);
      expect(shows(tester, field), isFalse);
      await reveal(tester, field, up: true);
      await reveal(tester, title, up: true);
      expect(tester.takeException(), isNull);
    });

    // At Text size 14 the one-line "Search" box (owner, 2026-12-01; its hint
    // took two lines there before) leaves the list a row: the title and the
    // field stay while the list scrolls under them.
    testWidgets('XC-41.18 at OS text x2 and Text size 14 on a phone on its '
        'side the title and the one-line search field stay above the list as '
        'it scrolls (${locale.languageCode})', (tester) async {
      await openPicker(tester, locale: locale);
      expect(tester.takeException(), isNull);
      expect(shows(tester, title), isTrue);
      expect(shows(tester, field), isTrue);
      final above = [tester.getRect(title), tester.getRect(field)];
      await reveal(tester, row('Model 7'));
      expect([tester.getRect(title), tester.getRect(field)], above);
      expect(shows(tester, field), isTrue);
      expect(tester.takeException(), isNull);
    });

    for (final scale in const [1.0, 2.0]) {
      testWidgets('XC-41.18 with the keyboard up on a phone on its side at OS '
          'text x$scale the focused search field stays in view as it takes '
          'text and its results update, and the results below it can be '
          'reached and picked (${locale.languageCode})', (tester) async {
        final picked = await openPicker(tester, locale: locale, scale: scale);
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = const FakeViewPadding(bottom: 160);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final text = find.byType(EditableText);
        expect(shows(tester, text), isTrue);
        for (final typed in ['M', 'Mod', 'Model', 'Model 5']) {
          await tester.enterText(field, typed);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: typed);
          expect(shows(tester, text), isTrue, reason: typed);
          expect(
            tester.testTextInput.hasAnyClients,
            isTrue,
            reason: '$typed: the field keeps the keyboard',
          );
          // The best match, at the top of the results.
          final result = find.byType(ListTile, skipOffstage: false).first;
          expect(result, findsOneWidget, reason: typed);
          expect(
            tester.getRect(result).top,
            greaterThanOrEqualTo(tester.getRect(text).bottom),
            reason: '$typed: results below the field',
          );
        }
        await reveal(tester, row('Model 5'));
        await tester.tap(row('Model 5'));
        await tester.pumpAndSettle();
        expect(picked, ['q/105']);
        expect(tester.takeException(), isNull);
      });
    }

    for (final textSize in const [
      UiTextSizeNotifier.defaultSize,
      UiTextSizeNotifier.maxSize,
    ]) {
      testWidgets('XC-41.18 an empty picker on a phone on its side at OS text '
          'x2 and Text size $textSize keeps its setup button reachable '
          '(${locale.languageCode})', (tester) async {
        await openPicker(
          tester,
          locale: locale,
          textSize: textSize,
          models: _NoModels.new,
        );
        expect(tester.takeException(), isNull);
        await reveal(tester, chip(l10n.modelGroupByTag));
        await reveal(tester, find.text(l10n.modelNone));
        await reveal(
          tester,
          find.widgetWithText(FilledButton, l10n.providerTitle),
        );
        expect(tester.takeException(), isNull);
      });
    }

    for (final (scale, textSize) in const [
      (1.0, UiTextSizeNotifier.defaultSize),
      (1.0, UiTextSizeNotifier.maxSize),
      (2.0, UiTextSizeNotifier.defaultSize),
    ]) {
      testWidgets('XC-41.18 a 390x844 phone at OS text x$scale and Text size '
          '$textSize keeps the title, search field and group chips above the '
          'list as it scrolls, as before (${locale.languageCode})', (
        tester,
      ) async {
        await openPicker(
          tester,
          locale: locale,
          size: const Size(390, 844),
          scale: scale,
          textSize: textSize,
        );
        expect(tester.takeException(), isNull);
        final fixed = [title, field, for (final label in chips) chip(label)];
        for (final f in fixed) {
          expect(shows(tester, f), isTrue, reason: '$f');
        }
        final before = [for (final f in fixed) tester.getRect(f)];
        final first = find.byType(ListTile).evaluate().first;
        Rect firstRow() => tester.getRect(
          find.byElementPredicate((e) => e == first, skipOffstage: false),
        );
        final top = firstRow().top;
        await tester.dragFrom(
          Offset(content(tester).left + 4, content(tester).bottom - 4),
          const Offset(0, -120),
        );
        await tester.pumpAndSettle();
        expect(firstRow().top, lessThan(top - 50));
        expect([for (final f in fixed) tester.getRect(f)], before);
        await reveal(tester, row('Model 7'));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
