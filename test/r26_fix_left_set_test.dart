import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/core/ort_support.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/ocr/ocr_service.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/services/speech/models/unused_speech_models.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

// Follow-up of REG-247.11 (owner, 2026-11-11, recommended option A): the
// colour row is shifted back so its first circle is flush with the field, and
// that circle's whole 48 px target takes taps, its outer 10 px included, which
// lie in the dialog's start padding. Nothing moves for it.
//
// Text is drawn in the fonts a phone draws with (support/real_fonts.dart).

const _en = Locale('en');

/// One user tag, "Work".
class _WorkTag extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    tags: [ent.Tag(id: 'work', label: 'Work', colorValue: 0xFF1E88E5)],
  );
}

/// Where the title, the field, the first circle and Save are drawn, as
/// measured on the tree before this change (LTRB, logical px).
const _expected = <String, List<List<double>>>{
  // Manage tags re-measured in its two parts (owner, 2026-11-21, TAGS-1 B):
  // at ×1 its insets narrow to 27 px so the colours keep one line, and the
  // title, field, first circle and Add tag still share their edges.
  'manage ×1.0': [
    [51.0, 228.0, 339.0, 249.0],
    [51.0, 435.0, 339.0, 488.0],
    [51.0, 506.0, 79.0, 534.0],
    [241.53, 568.0, 339.0, 616.0],
  ],
  // A model's Tags dialog re-measured as Manage tags (owner, 2026-11-24,
  // SET-47 line 6 A): at ×1 its insets narrow to 27 px so the colours keep
  // one line, and the title, field, first circle and Save still share their
  // edges.
  'model ×1.0': [
    [51.0, 243.5, 339.0, 264.5],
    [51.0, 482.0, 252.0, 527.0],
    [51.0, 434.5, 79.0, 462.5],
    [260.0, 552.5, 339.0, 600.5],
  ],
  'manage ×2.0': [
    [48.0, 184.5, 342.0, 227.5],
    [48.0, 441.5, 342.0, 515.5],
    [48.0, 533.5, 76.0, 561.5],
    [219.75, 595.5, 342.0, 643.5],
  ],
  // At ×2 New tag name's hint wraps onto a second line rather than end in
  // "…", the field 42 px taller and the centred dialog with it (owner,
  // 2026-11-30, SET-57.4 A); the edges are unchanged.
  'model ×2.0': [
    [48.0, 169.5, 342.0, 212.5],
    [48.0, 478.5, 225.0, 586.5],
    [48.0, 432.5, 76.0, 460.5],
    [233.0, 610.5, 342.0, 658.5],
  ],
  'model rtl': [
    [51.0, 243.5, 339.0, 264.5],
    [138.0, 482.0, 339.0, 527.0],
    [311.0, 434.5, 339.0, 462.5],
    [51.0, 552.5, 130.0, 600.5],
  ],
};

void main() {
  setUpAll(loadRealFonts);

  /// A 390×844 Android phone with its status and gesture bars, at OS text
  /// [scale].
  void phone(WidgetTester tester, {double scale = 1}) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  /// Providers & models' Manage tags dialog, open.
  Future<AppLocalizations> openManageTags(WidgetTester tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    OrtSupport.debugOverride(true);
    addTearDown(() => OrtSupport.debugOverride(null));
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
        providersControllerProvider.overrideWith(_WorkTag.new),
        speechCatalogProvider.overrideWith(
          (ref) async => const <CatalogEntry>[],
        ),
        ocrCatalogProvider.overrideWith(
          (ref) async => const <OcrCatalogEntry>[],
        ),
        ocrInstallReadinessProvider.overrideWith(
          (ref) async => const ModelReadinessState.missing(),
        ),
        unusedSpeechModelsProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(
      l10nProviderHost(c, const ProvidersScreen(), theme: AppTheme.light()),
    );
    await tester.pumpAndSettle();
    final l10n = await AppLocalizations.delegate.load(_en);
    await tester.tap(findTooltip(l10n.providerManageTags));
    await tester.pumpAndSettle();
    return l10n;
  }

  /// A model's Tags dialog, open, in [direction].
  Future<AppLocalizations> openModelTags(
    WidgetTester tester, {
    TextDirection direction = TextDirection.ltr,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: _en,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.light(),
          builder: (_, child) =>
              Directionality(textDirection: direction, child: child!),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showModelTagsDialog(
                  context: context,
                  title: 'Tags',
                  initialSelected: const {},
                  tagsOf: (_) => const [
                    ent.Tag(id: 'work', label: 'Work', colorValue: 0xFF1E88E5),
                  ],
                  onCreateTag: (_, _, _) async {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return AppLocalizations.delegate.load(_en);
  }

  Finder inDialog(Finder matching) =>
      find.descendant(of: find.byType(AlertDialog), matching: matching);

  Finder swatch(int i) => find.byType(TagColorSwatch).at(i);

  /// The painted circle of colour [i].
  Rect circle(WidgetTester tester, int i) => tester.getRect(
    find.descendant(of: swatch(i), matching: find.byType(Material)),
  );

  bool selected(WidgetTester tester, int i) =>
      tester.widget<TagColorSwatch>(swatch(i)).selected;

  /// Selects the second colour, then taps 5 px inside the outer 10 px of the
  /// first circle's target, on the side of the dialog's start padding: the
  /// first colour is selected.
  Future<void> tapFirstTargetEdge(
    WidgetTester tester, {
    TextDirection direction = TextDirection.ltr,
  }) async {
    await tester.tap(swatch(1));
    await tester.pump();
    expect(selected(tester, 0), isFalse);
    expect(selected(tester, 1), isTrue);
    final first = circle(tester, 0);
    final target = tester.getRect(swatch(0));
    expect(target.size, const Size(48, 48), reason: 'the 48 px target stays');
    final at = direction == TextDirection.ltr
        ? Offset(first.left - 5, first.center.dy)
        : Offset(first.right + 5, first.center.dy);
    expect(target.contains(at), isTrue, reason: '$at is in its target');
    await tester.tapAt(at);
    await tester.pump();
    expect(
      selected(tester, 0),
      isTrue,
      reason: 'a tap at $at, in the first circle\'s target, selects it',
    );
    expect(selected(tester, 1), isFalse);
  }

  /// The title, the field, the first circle and Save are where they were.
  void expectUnmoved(
    WidgetTester tester,
    String key, {
    required String title,
    required Finder field,
    required String save,
  }) {
    final drawn = [
      tester.getRect(inDialog(find.text(title))),
      tester.getRect(field),
      circle(tester, 0),
      tester.getRect(inDialog(find.widgetWithText(FilledButton, save))),
    ];
    final round = [
      for (final r in drawn)
        [
          for (final v in [r.left, r.top, r.right, r.bottom])
            (v * 100).roundToDouble() / 100,
        ],
    ];
    final expected = _expected[key];
    expect(expected, isNotNull, reason: 'a before measurement for $key');
    const names = ['title', 'field', 'first circle', 'Save'];
    for (var i = 0; i < names.length; i++) {
      for (var side = 0; side < 4; side++) {
        expect(
          round[i][side],
          moreOrLessEquals(expected![i][side], epsilon: 0.01),
          reason: '$key: ${names[i]} (LTRB ${round[i]} vs ${expected[i]})',
        );
      }
    }
  }

  group(
    'REG-247.11 follow-up: the first circle\'s whole target takes taps',
    () {
      for (final scale in [1.0, 2.0]) {
        testWidgets('Manage tags at 390×844 ×$scale', (tester) async {
          phone(tester, scale: scale);
          final l10n = await openManageTags(tester);
          expectUnmoved(
            tester,
            'manage ×$scale',
            title: l10n.providerManageTags,
            field: find.widgetWithText(TextField, l10n.providerNewTagLabel),
            save: l10n.providerActionAddTag,
          );
          await tapFirstTargetEdge(tester);
          expect(tester.takeException(), isNull);
        });

        testWidgets('a model\'s Tags dialog at 390×844 ×$scale', (
          tester,
        ) async {
          phone(tester, scale: scale);
          final l10n = await openModelTags(tester);
          expectUnmoved(
            tester,
            'model ×$scale',
            title: 'Tags',
            field: inDialog(find.byType(TextField)),
            save: l10n.actionSave,
          );
          await tapFirstTargetEdge(tester);
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets('right to left: a model\'s Tags dialog, mirrored', (
        tester,
      ) async {
        phone(tester);
        final l10n = await openModelTags(tester, direction: TextDirection.rtl);
        expectUnmoved(
          tester,
          'model rtl',
          title: 'Tags',
          field: inDialog(find.byType(TextField)),
          save: l10n.actionSave,
        );
        await tapFirstTargetEdge(tester, direction: TextDirection.rtl);
        expect(tester.takeException(), isNull);
      });
    },
  );
}
