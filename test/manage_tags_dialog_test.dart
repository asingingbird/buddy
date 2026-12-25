import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/widgets/form_dialog.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:buddy/ui/widgets/tag_color_swatch.dart';
import 'package:buddy/ui/widgets/tag_pill.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

class _Store implements SecureKeyStore {
  @override
  Future<String?> read(String ref) async => null;
  @override
  Future<void> write(String ref, String secret) async {}
  @override
  Future<void> delete(String ref) async {}
  @override
  Future<bool> has(String ref) async => false;
}

/// Manage tags in two parts (owner, 2026-11-21, TAGS-1 B), still the shared
/// FormDialog: Tags, its Edit tags pencil at the end of its heading, the tags
/// plain; a line; New tag, with the name and the colours. The dialog's side
/// insets narrow only where that puts the six colours on one line; otherwise
/// they stay and the colours wrap (the owner accepted the wrap).
/// The dialog's own surface, inside the inset [Dialog] pads itself by.
final surface = find
    .descendant(of: find.byType(Dialog), matching: find.byType(Material))
    .first;

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  void window(WidgetTester tester, Size size, {double scale = 1}) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = scale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  group('FormDialog.minBodyWidth', () {
    Future<Rect> dialogAt(
      WidgetTester tester,
      Size size, {
      double? minBodyWidth,
      double scale = 1,
    }) async {
      window(tester, size, scale: scale);
      // A fresh app each time, so no earlier dialog stays open underneath.
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => FormDialog(
                  title: 'Form',
                  width: 360,
                  minBodyWidth: minBodyWidth,
                  submitLabel: 'Add',
                  cancelLabel: 'Close',
                  onSubmit: () {},
                  children: const [SizedBox(height: 40)],
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return tester.getRect(surface);
    }

    testWidgets('narrows the insets just enough where that fits the body', (
      tester,
    ) async {
      final rect = await dialogAt(
        tester,
        const Size(390, 844),
        minBodyWidth: 288,
      );
      // 390 less the body's 288 and the 48 beside it, halved.
      expect(rect.left, 27);
      expect(390 - rect.right, 27);
    });

    testWidgets('keeps them where the body fits already, where narrowing to '
        'the page margin is not enough, and when not asked', (tester) async {
      expect(
        (await dialogAt(tester, const Size(430, 932), minBodyWidth: 288)).left,
        40,
      );
      expect(
        (await dialogAt(tester, const Size(360, 740), minBodyWidth: 288)).left,
        40,
      );
      expect((await dialogAt(tester, const Size(390, 844))).left, 40);
      // At OS text ×2 the dialog's own paddings shrink, so the body fits.
      expect(
        (await dialogAt(
          tester,
          const Size(390, 844),
          minBodyWidth: 288,
          scale: 2,
        )).left,
        40,
      );
    });
  });

  group('Manage tags', () {
    Future<AppLocalizations> pumpDialog(
      WidgetTester tester,
      Size size, {
      String lang = 'en',
    }) async {
      window(tester, size);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Store()),
          speechCatalogProvider.overrideWith((ref) async => const []),
          ocrCatalogProvider.overrideWith((ref) async => const []),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        l10nProviderHost(c, const ProvidersScreen(), locale: Locale(lang)),
      );
      await tester.pumpAndSettle();
      final l10n = lookupAppLocalizations(Locale(lang));
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      return l10n;
    }

    Set<double> colourLines(WidgetTester tester) => {
      for (final e in find.byType(TagColorSwatch).evaluate())
        tester.getCenter(find.byWidget(e.widget)).dy,
    };

    testWidgets('Tags with its pencil, the tags, a line, then New tag over the '
        'name and the colours', (tester) async {
      final l10n = await pumpDialog(tester, const Size(390, 844));
      final tags = tester.getRect(find.text('TAGS'));
      final pencil = tester.getRect(findTooltip(l10n.providerEditTags));
      // The pencil at the end of the Tags heading's line.
      expect(pencil.center.dy, closeTo(tags.center.dy, 1));
      expect(pencil.left, greaterThan(tags.right));
      final daily = tester.getRect(find.widgetWithText(TagPill, 'Daily'));
      expect(daily.top, greaterThan(tags.bottom));
      final line = tester.getRect(
        find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(Divider),
        ),
      );
      final newTag = tester.getRect(find.text('NEW TAG'));
      final field = tester.getRect(find.byType(TextField));
      expect(line.top, greaterThan(daily.bottom));
      expect(newTag.top, greaterThan(line.bottom));
      expect(field.top, greaterThan(newTag.bottom));
      expect(
        tester.getRect(find.byType(TagColorSwatch).first).top,
        greaterThan(field.bottom),
      );
      // Nothing beside the tags: the pencil is above them.
      expect(pencil.bottom, lessThanOrEqualTo(daily.top));
    });

    testWidgets('the six colours on one line on a 390 px phone, the dialog '
        '27 px from its sides', (tester) async {
      await pumpDialog(tester, const Size(390, 844));
      expect(find.byType(TagColorSwatch), findsNWidgets(6));
      expect(colourLines(tester), hasLength(1));
      expect(tester.getRect(surface).left, 27);
    });

    testWidgets('on a 360 px phone the insets stay and the colours wrap', (
      tester,
    ) async {
      await pumpDialog(tester, const Size(360, 740));
      expect(tester.getRect(surface).left, 40);
      expect(colourLines(tester).length, greaterThan(1));
    });

    testWidgets('zh: 标签 and 新标签', (tester) async {
      await pumpDialog(tester, const Size(390, 844), lang: 'zh');
      expect(find.text('标签'), findsOneWidget);
      expect(find.text('新标签'), findsOneWidget);
      expect(findTooltip('编辑标签'), findsOneWidget);
    });
  });

  // SET-47 line 6 (owner, 2026-11-24, A): a model's Tags dialog keeps its
  // six colours on one line as Manage tags does, its insets narrowing only
  // where that fits them.
  group("A model's Tags dialog", () {
    Future<void> pumpDialog(
      WidgetTester tester,
      Size size, {
      String lang = 'en',
    }) async {
      window(tester, size);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          child: l10nHost(
            Builder(
              builder: (context) => TextButton(
                onPressed: () => showModelTagsDialog(
                  context: context,
                  title: 'Tags',
                  initialSelected: const {},
                  tagsOf: (_) => const [
                    ent.Tag(id: 'a', label: 'Daily', colorValue: 0xFF2196F3),
                  ],
                  onCreateTag: (_, _, _) async {},
                ),
                child: const Text('open'),
              ),
            ),
            locale: Locale(lang),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Set<double> colourLines(WidgetTester tester) => {
      for (final e in find.byType(TagColorSwatch).evaluate())
        tester.getCenter(find.byWidget(e.widget)).dy,
    };

    for (final lang in ['en', 'zh']) {
      for (final width in [390.0, 412.0]) {
        testWidgets('the six colours on one line on a ${width.toInt()} px '
            'phone ($lang)', (tester) async {
          await pumpDialog(tester, Size(width, 844), lang: lang);
          expect(find.byType(TagColorSwatch), findsNWidgets(6));
          expect(colourLines(tester), hasLength(1));
          expect(tester.getRect(surface).left, lessThan(40));
        });
      }
    }

    testWidgets('a phone they fit on keeps its insets; on a 360 px phone the '
        'insets stay and the colours wrap', (tester) async {
      await pumpDialog(tester, const Size(430, 932));
      expect(tester.getRect(surface).left, 40);
      expect(colourLines(tester), hasLength(1));
      await pumpDialog(tester, const Size(360, 740));
      expect(tester.getRect(surface).left, 40);
      expect(colourLines(tester).length, greaterThan(1));
    });

    // SET-49 line 12: Add awaited the create with no guard, so a second Add
    // while it saved created the same tag again.
    group('Add', () {
      final en = lookupAppLocalizations(const Locale('en'));

      ProviderContainer container() {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(c.dispose);
        return c;
      }

      /// Opens the dialog over [c]; [create] stands in for the save.
      Future<void> open(
        WidgetTester tester,
        ProviderContainer c,
        List<ent.Tag> tags,
        Future<void> Function(String label) create,
      ) async {
        window(tester, const Size(430, 932));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: l10nHost(
              Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModelTagsDialog(
                    context: context,
                    title: 'Tags',
                    initialSelected: const {},
                    tagsOf: (_) => List.of(tags),
                    onCreateTag: (_, label, _) => create(label),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
      }

      testWidgets('tapped again while the tag saves creates it once', (
        tester,
      ) async {
        final c = container();
        final tags = <ent.Tag>[];
        final created = <String>[];
        await open(tester, c, tags, (label) async {
          created.add(label);
          await Future<void>.delayed(const Duration(milliseconds: 200));
          tags.add(ent.Tag(id: 't1', label: label, colorValue: 0xFF2196F3));
        });
        await tester.enterText(find.byType(TextField), 'Coding');
        // Add turns on once a name is typed (XC-70.5 A).
        await tester.pump();
        await tester.tap(find.text(en.modelTagsAdd));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.text(en.modelTagsAdd));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(created, ['Coding']);
        expect(find.widgetWithText(TagPill, 'Coding'), findsOneWidget);
        expect(
          tester
              .widget<TagPill>(find.widgetWithText(TagPill, 'Coding'))
              .selected,
          isTrue,
        );
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
      });

      testWidgets('a create that fails says why, and Add works again', (
        tester,
      ) async {
        final c = container();
        final tags = <ent.Tag>[];
        final created = <String>[];
        var fail = true;
        await open(tester, c, tags, (label) async {
          created.add(label);
          if (fail) throw Exception('disk full');
          tags.add(ent.Tag(id: 't1', label: label, colorValue: 0xFF2196F3));
        });
        await tester.enterText(find.byType(TextField), 'Coding');
        // Add turns on once a name is typed (XC-70.5 A).
        await tester.pump();
        await tester.tap(find.text(en.modelTagsAdd));
        await tester.pumpAndSettle();
        expect(
          c
              .read(notificationServiceProvider)
              .where((n) => n.level == NotificationLevel.error),
          hasLength(1),
        );
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Coding',
          reason: 'the name stays to try again',
        );
        fail = false;
        await tester.tap(find.text(en.modelTagsAdd));
        await tester.pumpAndSettle();
        expect(created, ['Coding', 'Coding']);
        expect(find.widgetWithText(TagPill, 'Coding'), findsOneWidget);
      });
    });

    // SET-49 line 13 A (owner, 2026-11-25): a name typed and not added was
    // dropped by Save, which then said "Tags updated", and Enter didn't add
    // it either.
    group('a typed name', () {
      ProviderContainer container() {
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        final c = ProviderContainer(
          overrides: [appDatabaseProvider.overrideWithValue(db)],
        );
        addTearDown(c.dispose);
        return c;
      }

      /// Opens the dialog over [c], with Daily selected; [create] stands in
      /// for the save, given the name and the colour. [result] gets what the
      /// dialog returns.
      Future<void> open(
        WidgetTester tester,
        ProviderContainer c,
        List<ent.Tag> tags,
        Future<void> Function(String label, int color) create,
        void Function(List<String>? ids) result, {
        Locale locale = const Locale('en'),
      }) async {
        window(tester, const Size(430, 932));
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: c,
            child: l10nHost(
              Builder(
                builder: (context) => TextButton(
                  onPressed: () async => result(
                    await showModelTagsDialog(
                      context: context,
                      title: 'Tags',
                      initialSelected: const {'a'},
                      tagsOf: (_) => List.of(tags),
                      onCreateTag: (_, label, color) => create(label, color),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
              locale: locale,
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
      }

      const daily = ent.Tag(id: 'a', label: 'Daily', colorValue: 0xFF2196F3);

      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('Save creates it in the chosen colour, selects it and '
            'closes (${locale.languageCode})', (tester) async {
          final l10n = lookupAppLocalizations(locale);
          final c = container();
          final tags = [daily];
          final created = <(String, int)>[];
          List<String>? ids = const ['pending'];
          await open(
            tester,
            c,
            tags,
            (label, color) async {
              created.add((label, color));
              tags.add(
                ent.Tag(id: 't-$label', label: label, colorValue: color),
              );
            },
            (r) => ids = r,
            locale: locale,
          );
          final third = tester
              .widgetList<TagColorSwatch>(find.byType(TagColorSwatch))
              .elementAt(2)
              .color;
          await tester.tap(find.byType(TagColorSwatch).at(2));
          await tester.enterText(find.byType(TextField), '  Travel ');
          await tester.pump();
          await tester.tap(find.widgetWithText(FilledButton, l10n.actionSave));
          await tester.pumpAndSettle();
          expect(created, [('Travel', third)]);
          expect(find.byType(Dialog), findsNothing);
          expect(ids, unorderedEquals(['a', 't-Travel']));
        });
      }

      testWidgets('Enter in the field adds it as Add does', (tester) async {
        final c = container();
        final tags = [daily];
        final created = <String>[];
        await open(tester, c, tags, (label, color) async {
          created.add(label);
          tags.add(ent.Tag(id: 't-$label', label: label, colorValue: color));
        }, (_) {});
        await tester.enterText(find.byType(TextField), 'Travel');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pumpAndSettle();
        expect(created, ['Travel']);
        expect(find.byType(Dialog), findsOneWidget, reason: 'stays open');
        expect(
          tester
              .widget<TagPill>(find.widgetWithText(TagPill, 'Travel'))
              .selected,
          isTrue,
        );
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          isEmpty,
        );
      });

      testWidgets('a create that fails keeps the dialog open and says why; '
          'Save then works', (tester) async {
        final en = lookupAppLocalizations(const Locale('en'));
        final c = container();
        final tags = [daily];
        var fail = true;
        List<String>? ids = const ['pending'];
        await open(tester, c, tags, (label, color) async {
          if (fail) throw Exception('disk full');
          tags.add(ent.Tag(id: 't-$label', label: label, colorValue: color));
        }, (r) => ids = r);
        await tester.enterText(find.byType(TextField), 'Travel');
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        expect(ids, const ['pending']);
        expect(
          c
              .read(notificationServiceProvider)
              .where((n) => n.level == NotificationLevel.error),
          hasLength(1),
        );
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Travel',
        );
        fail = false;
        await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
        await tester.pumpAndSettle();
        expect(ids, unorderedEquals(['a', 't-Travel']));
      });

      testWidgets('Save while Add saves waits for it and creates the tag '
          'once', (tester) async {
        final en = lookupAppLocalizations(const Locale('en'));
        final c = container();
        final tags = [daily];
        final created = <String>[];
        List<String>? ids = const ['pending'];
        await open(tester, c, tags, (label, color) async {
          created.add(label);
          await Future<void>.delayed(const Duration(milliseconds: 200));
          tags.add(ent.Tag(id: 't-$label', label: label, colorValue: color));
        }, (r) => ids = r);
        await tester.enterText(find.byType(TextField), 'Travel');
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, en.modelTagsAdd));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(created, ['Travel']);
        expect(ids, unorderedEquals(['a', 't-Travel']));
      });

      testWidgets('Save with the field blank creates nothing', (tester) async {
        final en = lookupAppLocalizations(const Locale('en'));
        final c = container();
        final created = <String>[];
        List<String>? ids = const ['pending'];
        await open(
          tester,
          c,
          [daily],
          (label, _) async => created.add(label),
          (r) => ids = r,
        );
        await tester.enterText(find.byType(TextField), '   ');
        await tester.pump();
        await tester.tap(find.widgetWithText(FilledButton, en.actionSave));
        await tester.pumpAndSettle();
        expect(created, isEmpty);
        expect(ids, ['a']);
      });
    });
  });

  testWidgets('Manage tags: Enter in the name adds the tag as Add tag does '
      '(XC-70.5 A)', (tester) async {
    window(tester, const Size(390, 844));
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        secureKeyStoreProvider.overrideWithValue(_Store()),
        speechCatalogProvider.overrideWith((ref) async => const []),
        ocrCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(c.dispose);
    await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(const Locale('en'));
    await tester.tap(findTooltip(l10n.providerManageTags));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Travel');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      c.read(providersControllerProvider).value!.tags.map((t) => t.label),
      contains('Travel'),
    );
    expect(find.widgetWithText(TagPill, 'Travel'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });

  // SET-51 line 2: Manage tags' Add tag, as a model's Tags dialog (SET-49
  // line 12): once while the create saves, and a failure says why.
  group("Manage tags' Add tag", () {
    Future<(ProviderContainer, AppLocalizations)> open(
      WidgetTester tester,
      _CreateTag Function() controller,
    ) async {
      window(tester, const Size(390, 844));
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final c = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          secureKeyStoreProvider.overrideWithValue(_Store()),
          speechCatalogProvider.overrideWith((ref) async => const []),
          ocrCatalogProvider.overrideWith((ref) async => const []),
          providersControllerProvider.overrideWith(controller),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(l10nProviderHost(c, const ProvidersScreen()));
      await tester.pumpAndSettle();
      final l10n = lookupAppLocalizations(const Locale('en'));
      await tester.tap(findTooltip(l10n.providerManageTags));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Travel');
      // Add tag turns on once a name is typed (XC-70.5 A).
      await tester.pump();
      return (c, l10n);
    }

    List<String> stored(ProviderContainer c) => [
      for (final t in c.read(providersControllerProvider).value!.tags)
        if (t.label == 'Travel') t.id,
    ];

    testWidgets('tapped again, or Enter pressed, while the tag saves '
        'creates it once', (tester) async {
      late _CreateTag ctl;
      final (c, l10n) = await open(
        tester,
        () => ctl = _CreateTag(hold: const Duration(milliseconds: 200)),
      );
      final add = find.widgetWithText(FilledButton, l10n.providerActionAddTag);
      await tester.tap(add);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(add);
      await tester.pump(const Duration(milliseconds: 50));
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.pumpAndSettle();
      expect(ctl.asked, ['Travel']);
      expect(stored(c), hasLength(1));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
    });

    testWidgets('a create that fails says why, keeps the name, and Add tag '
        'works again', (tester) async {
      late _CreateTag ctl;
      final (c, l10n) = await open(tester, () => ctl = _CreateTag(fail: true));
      final add = find.widgetWithText(FilledButton, l10n.providerActionAddTag);
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        c
            .read(notificationServiceProvider)
            .where((n) => n.level == NotificationLevel.error),
        hasLength(1),
      );
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Travel',
      );
      expect(stored(c), isEmpty);
      ctl.fail = false;
      await tester.tap(add);
      await tester.pumpAndSettle();
      expect(ctl.asked, ['Travel', 'Travel']);
      expect(stored(c), hasLength(1));
    });
  });
}

/// The real controller, its create held for [hold] (a slow save) or
/// failing while [fail] (a locked database).
class _CreateTag extends ProvidersController {
  _CreateTag({this.hold = Duration.zero, this.fail = false});

  final Duration hold;
  bool fail;
  final asked = <String>[];

  @override
  Future<void> createTag(String label, int colorValue) async {
    asked.add(label);
    await Future<void>.delayed(hold);
    if (fail) throw StateError('database is locked');
    return super.createTag(label, colorValue);
  }
}
