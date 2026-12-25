// Three fields whose hint or resting label was cut with "…" where it could
// wrap now wrap between words onto a second line, the field growing (owner,
// 2026-11-30, SET-57.4 A; DESIGN.md §7): Web access's Endpoint override,
// whose hint is the engine's official address, a model's Tags dialog's New
// tag name, and Back up's two passphrase fields. Drawn in Roboto, Noto Sans
// CJK SC and Droid Sans Mono, as an Android phone draws them.
import 'dart:io';

import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/features/settings/backup/backup_export_screen.dart';
import 'package:buddy/features/settings/web_search_settings_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/search/search_service_provider.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/model_tags_dialog.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/backup_ui_fixture.dart';
import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

final _theme = AppTheme.light(font: const AppFont(family: 'Roboto'));

/// The paragraphs drawing [text]: none may be cut, and each is drawn whole.
void _whole(WidgetTester tester, String text, {int? lines}) {
  final paragraphs = tester
      .renderObjectList<RenderParagraph>(find.byType(RichText))
      .where((p) => p.text.toPlainText() == text)
      .toList();
  expect(paragraphs, isNotEmpty, reason: text);
  for (final p in paragraphs) {
    expect(p.didExceedMaxLines, isFalse, reason: '"$text" is cut');
    if (lines != null) {
      final drawn = p
          .getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: text.length),
          )
          .map((b) => b.top.round())
          .toSet()
          .length;
      expect(drawn, lines, reason: text);
    }
  }
}

void main() {
  setUpAll(() async {
    await loadRealFonts();
    // Android's monospace, which the Endpoint override field asks for.
    final mono = File('assets/fonts/DroidSansMono-Regular.ttf');
    await (FontLoader('monospace')
          ..addFont(Future.value(ByteData.sublistView(mono.readAsBytesSync()))))
        .load();
  });

  void window(WidgetTester tester, Size size) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  for (final width in [320.0, 360.0, 390.0]) {
    for (final language in ['en', 'zh']) {
      testWidgets('every key-based engine\'s official address shows whole '
          'at $width px ($language)', (tester) async {
        FlutterSecureStorage.setMockInitialValues({});
        final db = AppDatabase(NativeDatabase.memory());
        final c = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
          ],
        );
        addTearDown(() async {
          c.dispose();
          await tester.runAsync(db.close);
        });
        window(tester, Size(width, 6000));
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        await tester.pumpWidget(
          l10nProviderHost(
            c,
            const WebSearchSettingsScreen(),
            locale: Locale(language),
            theme: _theme,
          ),
        );
        await tester.pumpAndSettle();
        final folds = find.text(l10n.webSearchEndpointOverride);
        final count = folds.evaluate().length;
        expect(count, greaterThan(0));
        for (var i = 0; i < count; i++) {
          await tester.tap(folds.at(i));
          await tester.pumpAndSettle();
        }
        final addresses = {
          for (final backend in c.read(searchBackendsProvider).values)
            if (backend.defaultEndpoint.isNotEmpty) backend.defaultEndpoint,
        };
        var shown = 0;
        for (final address in addresses) {
          if (find.text(address).evaluate().isEmpty) continue;
          shown++;
          _whole(tester, address);
        }
        expect(shown, count, reason: 'one address hint per open fold');
        // Brave's, the longest, takes two lines at 360 and 390 px, and three
        // on a 320 px phone, where its host alone fills a line.
        _whole(
          tester,
          'https://api.search.brave.com/res/v1/web/search',
          lines: width == 320 ? 3 : 2,
        );
        await tester.pumpWidget(const SizedBox());
      });

      testWidgets('a model\'s Tags dialog shows New tag name whole at '
          '$width px ($language)', (tester) async {
        window(tester, Size(width, 844));
        final l10n = await AppLocalizations.delegate.load(Locale(language));
        await tester.pumpWidget(
          ProviderScope(
            child: l10nHost(
              Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModelTagsDialog(
                    context: context,
                    title: 'Tags',
                    initialSelected: const {},
                    tagsOf: (_) => const [],
                    onCreateTag: (_, _, _) async {},
                  ),
                  child: const Text('open'),
                ),
              ),
              locale: Locale(language),
              theme: _theme,
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        _whole(tester, l10n.modelTagsNewName);
      });
    }
  }

  for (final language in ['en', 'zh']) {
    backupTestWidgets('Back up\'s passphrase labels show whole on an 800 dp '
        'tablet at OS text x2 ($language)', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final fixture = BackupUiFixture();
      await fixture.init(tester);
      await fixture.pump(
        tester,
        const BackupExportScreen(),
        locale: Locale(language),
        size: const Size(800, 1280),
        theme: _theme,
      );
      final l10n = await AppLocalizations.delegate.load(Locale(language));
      // English wraps onto a second line; Chinese fits on one.
      final lines = language == 'en' ? 2 : 1;
      _whole(tester, l10n.backupPassphraseRequired, lines: lines);
      _whole(tester, l10n.backupRepeatPassphrase, lines: lines);
      // The field grows to hold its resting label: the label lies inside
      // the field's outline, 8 px or more from its top and bottom.
      for (final label in [
        l10n.backupPassphraseRequired,
        l10n.backupRepeatPassphrase,
      ]) {
        final text = find.text(label);
        final field = tester.getRect(
          find.ancestor(of: text, matching: find.byType(InputDecorator)),
        );
        final drawn = tester.getRect(text);
        expect(drawn.top - field.top, greaterThanOrEqualTo(8), reason: label);
        expect(
          field.bottom - drawn.bottom,
          greaterThanOrEqualTo(8),
          reason: label,
        );
      }
    });
  }

  // Where the label fits, nothing changes: the default window and text.
  backupTestWidgets('Back up\'s passphrase fields keep their height where '
      'the labels fit', (tester) async {
    final fixture = BackupUiFixture();
    await fixture.init(tester);
    await fixture.pump(tester, const BackupExportScreen(), theme: _theme);
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    for (final label in [
      l10n.backupPassphraseRequired,
      l10n.backupRepeatPassphrase,
    ]) {
      _whole(tester, label, lines: 1);
      final decorator = tester.widget<InputDecorator>(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(InputDecorator),
        ),
      );
      expect(
        decorator.decoration.contentPadding,
        const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      );
    }
  });
}
