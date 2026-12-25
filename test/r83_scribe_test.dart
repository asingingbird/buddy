import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/scribe/scribe_controller.dart';
import 'package:buddy/features/scribe/scribe_screen.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/list_search.dart';
import 'support/real_fonts.dart';

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(id: 'one', source: 'Hello', order: 0),
      TranslationEntry(id: 'blank'),
    ],
    imageEntries: [],
  );
  @override
  void settleEmptiedCards() {}
}

class _Scribe extends ScribeController {
  @override
  ScribeState build() => const ScribeState(
    entries: [
      ScribeEntry(
        id: 'one',
        input: 'Hello',
        mode: ScribeMode.format,
        titleEdited: true,
      ),
    ],
  );
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  late AppDatabase db;
  late ProviderContainer c;
  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(_Translate.new),
        scribeControllerProvider.overrideWith(_Scribe.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  // The search field, "No matches" and the "+" circle under them, once a
  // search hides every note or card.
  Future<({Rect field, Rect message, Rect add})> noMatches(
    WidgetTester tester,
    Widget screen,
    Finder add,
    String language,
  ) async {
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        screen,
        locale: Locale(language),
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await tester.pumpAndSettle();
    await openListSearch(tester);
    final field = find.byType(HistorySearchField);
    await tester.enterText(
      find.descendant(of: field, matching: find.byType(TextField)),
      'zebra',
    );
    await tester.pumpAndSettle();
    final message = find.text(language == 'en' ? 'No matches' : '没有匹配结果');
    expect(message, findsOneWidget);
    return (
      field: tester.getRect(field),
      message: tester.getRect(message),
      // The drawn 40 px circle inside the button's 48 px target.
      add: tester.getRect(
        find
            .descendant(
              of: find.ancestor(of: add, matching: find.byType(IconButton)),
              matching: find.byType(Material),
            )
            .first,
      ),
    );
  }

  for (final language in ['en', 'zh']) {
    for (final width in [390.0, 360.0]) {
      testWidgets('REG-303.26 A $language ${width.toInt()} px: Scribe\'s '
          'No matches sits 8 px under the field, as Translate\'s', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 844);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final scribe = await noMatches(
          tester,
          const ScribeScreen(),
          find.byIcon(AppIcons.add),
          language,
        );
        final translate = await noMatches(
          tester,
          const TranslateScreen(),
          find.descendant(
            of: find.byKey(const ValueKey('translate.add')),
            matching: find.byIcon(AppIcons.add),
          ),
          language,
        );
        expect(translate.message.top - translate.field.bottom, 8);
        expect(
          scribe.message.top - scribe.field.bottom,
          translate.message.top - translate.field.bottom,
        );
        // The message is part of Search's layer: "+" is the cards' 16 px
        // under it, measured to its drawn circle (the layer rule,
        // DESIGN.md §4; owner, 2026-11-28, XC-72.2 A: it was 4 more).
        expect(scribe.add.top - scribe.message.bottom, 16);
        expect(
          scribe.add.top - scribe.field.bottom,
          scribe.message.height + 24,
        );
        // Still centred under the field.
        expect(scribe.message.center.dx, closeTo(scribe.field.center.dx, 0.01));
        expect(tester.takeException(), isNull);
      });
    }
  }
}
