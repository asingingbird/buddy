import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/models/model_picker_sheet.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// Twelve models from two providers.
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
    // The picker sorts its list in place.
    models: [
      for (var i = 0; i < 12; i++)
        ent.Model(
          id: '${100 + i}',
          providerId: i.isEven ? 'p' : 'q',
          apiName: 'model-$i',
          displayName: 'Model $i',
        ),
    ],
  );
}

final _en = lookupAppLocalizations(const Locale('en'));

/// XC-41 line 21 (run (h), checking line 18; Android 15 emulator, Gboard):
/// the model picker on a phone on its side with the on-screen keyboard up
/// left 8-15 dp of its top result under the search field, since Gboard's
/// 235 dp (616 px) left the sheet 53 dp under its 48 dp drag handle: a
/// result couldn't be read or picked while typing. Now, while an on-screen
/// keyboard leaves a sheet below its minimum height, the drag handle folds
/// (every picker), and the model picker folds its title and group chips
/// too, its field at the sheet's top with the results scrolling under it;
/// all return when the keyboard closes. A roomy sheet and a hardware
/// keyboard fold nothing, and the one-page picker without the keyboard
/// (XC-41.18) stays. A picker opened under the shell (Chat's chip) folds as
/// one on a pushed route does (XC-41 line 21, buddy_e5).
///
/// The fonts a phone draws with (support/real_fonts.dart).
void main() {
  setUpAll(loadRealFonts);

  const statusBar = 24.0;

  /// Opens the picker in a [size] window under the status bar, at OS text
  /// [scale] and Buddy's Text size [textSize]; returns what is picked. With
  /// [underShell] it opens from a Navigator in a Scaffold's body, as the
  /// shell's pages do: the body is lifted above the keyboard and its
  /// MediaQuery has the keyboard's inset taken out.
  Future<List<String>> openPicker(
    WidgetTester tester, {
    required Size size,
    double scale = 1,
    required double textSize,
    bool underShell = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: statusBar);
    tester.view.viewPadding = const FakeViewPadding(top: statusBar);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = ProviderContainer(
      overrides: [providersControllerProvider.overrideWith(_Models.new)],
    );
    addTearDown(c.dispose);
    await c.read(providersControllerProvider.future);
    final picked = <String>[];
    final opener = Builder(
      builder: (context) => TextButton(
        onPressed: () => showAppPickerSheet<void>(
          context: context,
          builder: (_) =>
              ModelPickerSheet(currentRef: '', onSelected: picked.add),
        ),
        child: const Text('open'),
      ),
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: l10nHost(
          underShell
              ? Navigator(
                  onGenerateRoute: (_) => MaterialPageRoute<void>(
                    builder: (_) => Scaffold(body: opener),
                  ),
                )
              : opener,
          theme: AppTheme.light(themeSize: textSize),
          scaffold: true,
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return picked;
  }

  final field = find.descendant(
    of: find.byType(ModelPickerSheet),
    matching: find.byType(TextField),
  );
  final title = find.text(_en.modelSelect);
  final chips = find.text(_en.modelGroupByProvider);
  // The drag handle: a 48 px target that reads as dismissing the sheet.
  final handle = find.byWidgetPredicate(
    (w) =>
        w is Semantics &&
        w.properties.label ==
            const DefaultMaterialLocalizations().modalBarrierDismissLabel,
  );
  Finder row(String name) => find.descendant(
    of: find.byType(ListTile),
    matching: find.textContaining(name, findRichText: true),
  );

  /// Whether [finder] is wholly between [top] and [bottom] and takes a tap.
  bool whole(WidgetTester tester, Finder finder, double top, double bottom) {
    if (finder.hitTestable().evaluate().isEmpty) return false;
    final rect = tester.getRect(finder.first);
    return rect.top >= top - 0.01 && rect.bottom <= bottom + 0.01;
  }

  for (final (size, keyboard) in const [
    // buddy_e5 on its side (wm size 945x1680): Gboard's inset 616 px.
    (Size(640, 360), 235.0),
    // 568×320 (wm size 1080x1917, density 540): Gboard 210 dp.
    (Size(568, 320), 210.0),
  ]) {
    final window = '${size.width.toInt()}×${size.height.toInt()}';
    for (final textSize in const [14.0, 20.0]) {
      testWidgets('$window, ×1 Text size ${textSize.toInt()}: with a '
          '${keyboard.toInt()} px keyboard the search field and the top '
          'result show above it and the result can be picked; the title, '
          'chips and handle return when it closes', (tester) async {
        final picked = await openPicker(tester, size: size, textSize: textSize);
        expect(title, findsOneWidget);
        expect(handle, findsOneWidget);
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final keyboardTop = size.height - keyboard;
        expect(title, findsNothing);
        expect(handle, findsNothing);
        expect(chips, findsNothing);
        for (final typed in ['M', 'Model', 'Model 5']) {
          await tester.enterText(field, typed);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: typed);
          expect(
            whole(
              tester,
              find.descendant(of: field, matching: find.byType(EditableText)),
              statusBar,
              keyboardTop,
            ),
            isTrue,
            reason: '$typed: the field shows above the keyboard',
          );
          expect(
            tester.testTextInput.hasAnyClients,
            isTrue,
            reason: '$typed: the field keeps the keyboard',
          );
        }
        // The best match, whole below the field and above the keyboard.
        final result = row('Model 5');
        expect(
          whole(tester, result, tester.getRect(field).bottom, keyboardTop),
          isTrue,
          reason: 'the top result can be read while typing',
        );
        await tester.tap(result.hitTestable().first);
        await tester.pumpAndSettle();
        expect(picked, ['q/105']);
        expect(tester.takeException(), isNull);
      });

      testWidgets('$window, ×1 Text size ${textSize.toInt()}: the title and '
          'handle return when the keyboard closes, the text kept', (
        tester,
      ) async {
        await openPicker(tester, size: size, textSize: textSize);
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        await tester.enterText(field, 'Model');
        await tester.pumpAndSettle();
        expect(handle, findsNothing);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(handle, findsOneWidget);
        expect(find.text(_en.modelSearchResults), findsOneWidget);
        expect(find.text('Model'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      // buddy_e5 (XC-41 line 21, 2026-11-11): from Chat's model chip the
      // handle stayed and no result showed above Gboard, while agent Test's
      // picker (a pushed route) folded. A sheet under the shell builds in a
      // Navigator whose MediaQuery has the keyboard's inset taken out.
      testWidgets('$window, ×1 Text size ${textSize.toInt()}: opened under '
          'the shell, the picker folds as on a pushed route and its top '
          'result can be read and picked while typing', (tester) async {
        final picked = await openPicker(
          tester,
          size: size,
          textSize: textSize,
          underShell: true,
        );
        expect(handle, findsOneWidget);
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        await tester.enterText(field, 'Model 5');
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(handle, findsNothing);
        expect(title, findsNothing);
        expect(chips, findsNothing);
        final keyboardTop = size.height - keyboard;
        expect(
          whole(
            tester,
            find.descendant(of: field, matching: find.byType(EditableText)),
            statusBar,
            keyboardTop,
          ),
          isTrue,
          reason: 'the field shows below the status bar, above the keyboard',
        );
        expect(
          tester.getRect(find.byType(AppPickerSheet)).top,
          greaterThanOrEqualTo(statusBar - 0.01),
          reason: 'the sheet stays under the status bar',
        );
        final result = row('Model 5');
        expect(
          whole(tester, result, tester.getRect(field).bottom, keyboardTop),
          isTrue,
          reason: 'the top result can be read while typing',
        );
        await tester.tap(result.hitTestable().first);
        await tester.pumpAndSettle();
        expect(picked, ['q/105']);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });

      testWidgets('$window, ×1 Text size ${textSize.toInt()}: opened under '
          'the shell, the handle and title return when the keyboard closes, '
          'the text kept', (tester) async {
        await openPicker(
          tester,
          size: size,
          textSize: textSize,
          underShell: true,
        );
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        await tester.enterText(field, 'Model');
        await tester.pumpAndSettle();
        expect(handle, findsNothing);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        expect(handle, findsOneWidget);
        expect(find.text(_en.modelSearchResults), findsOneWidget);
        expect(find.text('Model'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    for (final textSize in const [14.0, 20.0]) {
      testWidgets('$window, ×2 Text size ${textSize.toInt()}: with the '
          'keyboard up the folded picker keeps its field above it without '
          'an overflow', (tester) async {
        await openPicker(tester, size: size, scale: 2, textSize: textSize);
        await tester.tap(field);
        await tester.pump();
        tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
        await tester.pumpAndSettle();
        await tester.enterText(field, 'Model 5');
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(title, findsNothing);
        expect(
          whole(
            tester,
            find.descendant(of: field, matching: find.byType(EditableText)),
            statusBar,
            size.height - keyboard,
          ),
          isTrue,
        );
      });
    }

    testWidgets('$window: the field\'s focus without a keyboard (a hardware '
        'keyboard) folds nothing', (tester) async {
      await openPicker(tester, size: size, textSize: 14);
      await tester.tap(field);
      await tester.pumpAndSettle();
      expect(title, findsOneWidget);
      expect(handle, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a 390×844 phone keeps the picker\'s handle, title and chips '
      'with the keyboard up', (tester) async {
    await openPicker(tester, size: const Size(390, 844), textSize: 20);
    await tester.tap(field);
    await tester.pump();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(handle, findsOneWidget);
    expect(chips, findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
