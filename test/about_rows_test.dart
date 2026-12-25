// About's rows with the fonts a phone draws (owner, 2026-11-27): Download
// version's wrapped label centred, the button taller (SET-51.19 A); every
// row 72 px or more, a press or hover highlighting all of it, so Check for
// updates keeps its height through every state (SET-51.17 A). Owner,
// 2026-11-28: Release notes on a line of its own starts its label on the
// row's text (SET-54.1 A); Check for updates keeps the height its first
// grey line needs through every state, at 320 px too (SET-54.3 A); a store
// build's row keeps the floor (SET-54.17 A).
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;

import 'package:buddy/core/apk_abi.dart';
import 'package:buddy/core/support_config.dart';
import 'package:buddy/core/support_launcher.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/settings/about_settings_screen.dart';
import 'package:buddy/features/settings/update_check_controller.dart';
import 'package:buddy/features/settings/widgets/update_check_row.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/update/update_checker.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/min_row_height.dart';
import 'package:buddy/ui/widgets/stop_controls.dart';
import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// The website's latest.json, naming [version]; while [hold] is set its
/// answer waits for [release].
class _Latest implements HttpClientAdapter {
  _Latest(this.version);
  final String version;
  bool hold = false;
  final _held = <Completer<void>>[];

  void release() {
    hold = false;
    for (final gate in _held) {
      gate.complete();
    }
    _held.clear();
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (hold) {
      final gate = Completer<void>();
      _held.add(gate);
      await gate.future;
    }
    const download = 'https://example.test/releases/v9.2.0';
    return ResponseBody.fromString(
      jsonEncode({
        'version': version,
        'notes': 'https://example.test/releases/tag/v9.2.0',
        'downloads': {
          'apk': {for (final abi in apkAbis) abi: '$download/app-$abi.apk'},
          'flatpak': '$download/io.github.asingingbird.buddy-$version.flatpak',
          'deb': 'https://example.test/apt',
        },
      }),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));
  tearDown(SupportConfig.debugReset);

  /// About in a build on [channel], in [locale], its check answered by
  /// [latest] (9.2.0 by default).
  Future<void> pumpAbout(
    WidgetTester tester,
    Size size, {
    DistChannel channel = DistChannel.apk,
    Locale locale = const Locale('en'),
    _Latest? latest,
    double textScale = 1,
  }) async {
    SupportConfig.debugRunAs(
      SupportConfig(
        channel: channel,
        msStoreProductId: MsStoreProductId.tryParse('9NBLGGH4NNS1'),
      ),
    );
    final db = AppDatabase(NativeDatabase.memory());
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        updateCheckerProvider.overrideWithValue(
          UpdateChecker(
            adapter: latest ?? _Latest('9.2.0'),
            abi: Abi.androidArm64,
          ),
        ),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: l10nProviderHost(
          c,
          const AboutSettingsScreen(),
          locale: locale,
          theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// The visible row [text] names: from the divider above it to the one
  /// under it.
  Rect rowBox(WidgetTester tester, String text) {
    final tile = tester.getRect(
      find.ancestor(of: find.text(text), matching: find.byType(ListTile)),
    );
    final dividers = [
      for (final e in find.byType(Divider).evaluate())
        tester.getRect(find.byWidget(e.widget)),
    ]..sort((a, b) => a.top.compareTo(b.top));
    final above = dividers.lastWhere((d) => d.bottom <= tile.top + 0.5);
    final below = dividers.firstWhere((d) => d.top >= tile.bottom - 0.5);
    return Rect.fromLTRB(tile.left, above.bottom, tile.right, below.top);
  }

  group('SET-51.19 A: Download version\'s label', () {
    const label = 'Download version 9.2.0';
    Future<(Rect, RenderParagraph)> download(
      WidgetTester tester,
      double width,
    ) async {
      await pumpAbout(tester, Size(width, 1600));
      await tester.tap(find.text('Check for updates'));
      await tester.pumpAndSettle();
      final button = tester.getRect(
        find.ancestor(
          of: find.text(label),
          matching: find.byType(OutlinedButton),
        ),
      );
      return (button, tester.renderObject<RenderParagraph>(find.text(label)));
    }

    testWidgets('wrapped at 320 px, each line is centred and the button '
        'grows with its padding', (tester) async {
      final (button, text) = await download(tester, 320);
      final lines = text.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: label.length),
      );
      final tops = {for (final b in lines) b.top.round()};
      expect(tops, hasLength(2), reason: 'the label wraps at 320 px');
      expect(text.textAlign, TextAlign.center);
      // Each line's middle is the label's middle ("Download version" over
      // "9.2.0"; the space between them, where it breaks, isn't drawn).
      for (final (start, end) in [(0, 16), (17, label.length)]) {
        final line = text.getBoxesForSelection(
          TextSelection(baseOffset: start, extentOffset: end),
        );
        final left = line.map((b) => b.left).reduce((a, b) => a < b ? a : b);
        final right = line.map((b) => b.right).reduce((a, b) => a > b ? a : b);
        expect((left + right) / 2, closeTo(text.size.width / 2, 1));
      }
      // The button holds the two lines with 8 px above and below.
      final label0 = tester.getRect(find.text(label));
      // The drawn outline is the 48 px tap target's middle, or all of it.
      final outlineTop = button.height > 48 ? button.top : button.top + 4;
      final outlineBottom = button.height > 48
          ? button.bottom
          : button.bottom - 4;
      expect(label0.top - outlineTop, greaterThanOrEqualTo(8 - 0.5));
      expect(outlineBottom - label0.bottom, greaterThanOrEqualTo(8 - 0.5));
    });

    testWidgets('on one line at 390 px the button is 40 px, as before', (
      tester,
    ) async {
      final (button, text) = await download(tester, 390);
      final lines = text.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: label.length),
      );
      expect({for (final b in lines) b.top.round()}, hasLength(1));
      // 40 px drawn in its 48 px tap target.
      expect(button.height, 48);
    });
  });

  group('SET-51.17 A: About\'s rows keep 72 px, their highlight all of it', () {
    // At 320 px in English the first grey line takes three lines, so the
    // row keeps that height through Checking…, Stop and a result (owner,
    // 2026-11-28, SET-54.3 A); elsewhere it is 72 px throughout.
    for (final (width, scale) in const [
      (320.0, 1.0),
      (360.0, 1.0),
      (390.0, 1.0),
      (390.0, 1.5),
    ]) {
      for (final locale in const [Locale('en'), Locale('zh')]) {
        testWidgets('${width.toInt()} px${scale == 1 ? '' : ', text ×$scale'} '
            '(${locale.languageCode}): Check for updates keeps its height '
            'through Checking…, Stop and a result, and nothing under it '
            'moves', (tester) async {
          final l10n = lookupAppLocalizations(locale);
          final latest = _Latest('0.0.1')..hold = true;
          await pumpAbout(
            tester,
            Size(width, 1600),
            locale: locale,
            latest: latest,
            textScale: scale,
          );
          final check = l10n.aboutCheckForUpdates;
          double licences() =>
              tester.getTopLeft(find.text(l10n.aboutLicenses)).dy;
          final rest = rowBox(tester, check);
          final at = licences();
          expect(rest.height, greaterThanOrEqualTo(72 - 0.5));
          expect(
            rowBox(tester, l10n.aboutLicenses).height,
            greaterThanOrEqualTo(72 - 0.5),
          );
          await tester.tap(find.text(check));
          await tester.pump();
          expect(find.text(l10n.statusChecking), findsOneWidget);
          expect(rowBox(tester, check).height, rest.height);
          expect(licences(), at, reason: 'Checking…');
          // Stop puts the first grey line back.
          await tester.tap(find.byType(CircleStopButton));
          await tester.pumpAndSettle();
          expect(find.text(l10n.statusChecking), findsNothing);
          expect(licences(), at, reason: 'after Stop');
          await tester.tap(find.text(check));
          await tester.pump();
          expect(licences(), at, reason: 'Checking… again');
          latest.release();
          await tester.pumpAndSettle();
          expect(find.text(l10n.aboutUpdateUpToDate), findsOneWidget);
          expect(rowBox(tester, check).height, rest.height);
          expect(licences(), at, reason: 'up to date');
        });
      }
    }

    for (final width in const [320.0, 390.0]) {
      testWidgets('${width.toInt()} px: with a newer version the row keeps '
          'its height, the way to get it under it', (tester) async {
        await pumpAbout(tester, Size(width, 1600));
        final rest = rowBox(tester, 'Check for updates');
        await tester.tap(find.text('Check for updates'));
        await tester.pumpAndSettle();
        expect(find.text('Version 9.2.0 is available.'), findsOneWidget);
        final row = tester.getRect(
          find.descendant(
            of: find.byType(UpdateCheckRow),
            matching: find.byType(FilledMinRow),
          ),
        );
        expect(row.height, rest.height);
        expect(
          tester.getTopLeft(find.text('Download version 9.2.0')).dy,
          greaterThan(row.bottom),
        );
      });
    }

    testWidgets('390 px: a hover highlights the whole 72 px row', (
      tester,
    ) async {
      await pumpAbout(tester, const Size(390, 1600));
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      for (final text in ['Open-source licenses', 'Check for updates']) {
        final box = rowBox(tester, text);
        await mouse.moveTo(box.center);
        await tester.pumpAndSettle();
        final ink = Material.of(tester.element(find.text(text)));
        final origin = (ink as RenderBox).localToGlobal(Offset.zero);
        final local = box.shift(-origin);
        expect(
          ink,
          paints..clipPath(
            pathMatcher: isPathThat(
              includes: [
                local.center,
                local.topLeft + const Offset(1, 1),
                local.bottomRight + const Offset(-1, -1),
              ],
            ),
          ),
          reason: text,
        );
      }
    });
  });

  // A store build's row is a row like About's others (owner, 2026-11-28,
  // SET-54.17 A).
  group('SET-54.17 A: a store build\'s Check for updates keeps 72 px', () {
    for (final channel in const [
      DistChannel.play,
      DistChannel.msstore,
      DistChannel.flathub,
    ]) {
      for (final width in const [320.0, 360.0, 390.0]) {
        for (final locale in const [Locale('en'), Locale('zh')]) {
          testWidgets('${channel.name}, ${width.toInt()} px '
              '(${locale.languageCode})', (tester) async {
            await pumpAbout(
              tester,
              Size(width, 1600),
              channel: channel,
              locale: locale,
            );
            final check = lookupAppLocalizations(locale).aboutCheckForUpdates;
            final row = rowBox(tester, check);
            final tile = tester.getRect(
              find.ancestor(
                of: find.text(check),
                matching: find.byType(ListTile),
              ),
            );
            expect(row.height, greaterThanOrEqualTo(72 - 0.5));
            expect(tile.center.dy, closeTo(row.center.dy, 0.5));
          });
        }
      }
    }

    testWidgets('Google Play, 360 px: a hover highlights the whole row, and '
        'a tap anywhere in it opens the store', (tester) async {
      final launched = <Uri>[];
      supportUriLauncher = (uri) async {
        launched.add(uri);
        return true;
      };
      addTearDown(() => supportUriLauncher = null);
      await pumpAbout(tester, const Size(360, 1600), channel: DistChannel.play);
      const check = 'Check for updates';
      final row = rowBox(tester, check);
      final tile = tester.getRect(
        find.ancestor(of: find.text(check), matching: find.byType(ListTile)),
      );
      expect(tile.height, lessThan(row.height), reason: 'a 62 px tile');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      addTearDown(mouse.removePointer);
      await mouse.moveTo(row.center);
      await tester.pumpAndSettle();
      final ink = Material.of(tester.element(find.text(check)));
      final local = row.shift(-(ink as RenderBox).localToGlobal(Offset.zero));
      expect(
        ink,
        paints..clipPath(
          pathMatcher: isPathThat(
            includes: [
              local.center,
              local.topLeft + const Offset(1, 1),
              local.bottomRight + const Offset(-1, -1),
            ],
          ),
        ),
      );
      // In the band above the tile, inside the row.
      await tester.tapAt(Offset(row.center.dx, (row.top + tile.top) / 2));
      await tester.pumpAndSettle();
      expect(launched.map((u) => '$u'), [
        'market://details?id=io.github.asingingbird.buddy',
      ]);
    });
  });

  // Release notes on a line of its own starts its label on the row's text,
  // under the Download button's edge or the command box; beside Download
  // version it stays 8 px after the button (owner, 2026-11-28, SET-54.1 A).
  group('SET-54.1 A: where Release notes stands', () {
    Future<AppLocalizations> available(
      WidgetTester tester,
      double width,
      DistChannel channel,
      Locale locale,
    ) async {
      await pumpAbout(
        tester,
        Size(width, 1600),
        channel: channel,
        locale: locale,
      );
      final l10n = lookupAppLocalizations(locale);
      await tester.tap(find.text(l10n.aboutCheckForUpdates));
      await tester.pumpAndSettle();
      expect(find.text(l10n.aboutUpdateAvailable('9.2.0')), findsOneWidget);
      return l10n;
    }

    for (final (width, channel, locale) in const [
      (390.0, DistChannel.apk, Locale('en')),
      (320.0, DistChannel.apk, Locale('en')),
      (320.0, DistChannel.apk, Locale('zh')),
      (320.0, DistChannel.flatpak, Locale('en')),
      (390.0, DistChannel.deb, Locale('en')),
      (1280.0, DistChannel.deb, Locale('en')),
      (1280.0, DistChannel.deb, Locale('zh')),
    ]) {
      testWidgets('${channel.name}, ${width.toInt()} px '
          '(${locale.languageCode}): on a line of its own, its label starts '
          'on the row\'s text', (tester) async {
        final l10n = await available(tester, width, channel, locale);
        final title = tester.getRect(find.text(l10n.aboutCheckForUpdates));
        final notes = find.text(l10n.aboutUpdateReleaseNotes);
        final label = tester.getRect(notes);
        expect(label.left, closeTo(title.left, 0.5));
        // Under what comes before it: the Download button or the command.
        final above = tester.getRect(
          channel == DistChannel.deb
              ? find
                    .ancestor(
                      of: find.byType(SelectableText),
                      matching: find.byType(DecoratedBox),
                    )
                    .first
              : find.byType(OutlinedButton),
        );
        expect(label.top, greaterThan(above.bottom));
        expect(above.left, closeTo(title.left, 0.5));
      });
    }

    for (final (width, locale) in const [
      (1280.0, Locale('en')),
      (1280.0, Locale('zh')),
      (390.0, Locale('zh')),
    ]) {
      testWidgets('apk, ${width.toInt()} px (${locale.languageCode}): beside '
          'Download version, 8 px after the button', (tester) async {
        final l10n = await available(tester, width, DistChannel.apk, locale);
        final download = tester.getRect(find.byType(OutlinedButton));
        final notes = tester.getRect(
          find.ancestor(
            of: find.text(l10n.aboutUpdateReleaseNotes),
            matching: find.byType(TextButton),
          ),
        );
        expect(notes.left - download.right, closeTo(8, 0.5));
        expect(notes.center.dy, closeTo(download.center.dy, 0.5));
      });
    }
  });
}
