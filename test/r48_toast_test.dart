import 'dart:async';

import 'package:buddy/app/app_restart_scope.dart';
import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/secure/secure_key_store.dart';
import 'package:buddy/features/settings/widgets/delete_all_data_section.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:buddy/services/settings/app_localizations_provider.dart';
import 'package:buddy/services/settings/data_wipe.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/notification_toast_scope.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/real_fonts.dart';
import 'support/tooltip_finder.dart';

/// The thirteenth review's toast decisions (owner, 2026-11-14):
/// - REG-254.3 A: a swipe let go short of dismissing glides back over 180 ms,
///   fast at first, fading back in; a finger coming down again catches it.
/// - XC-55.4 A: with iOS's Reduce Motion or Android's Remove animations on,
///   the toast is whole on its first visible frame and goes at once.
/// - REG-254.4 A: a partial Delete all's toast says the data was deleted and
///   how many items are left, in two lines at 320 px.
/// - REG-254.5 A: three English shorts say what their Chinese says, in two
///   lines at 320 px.
///
/// The fonts a phone draws with (support/real_fonts.dart), its bars as the
/// window's padding.
void main() {
  setUpAll(loadRealFonts);

  late AppDatabase db;
  late ProviderContainer container;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        appLocalizationsProvider.overrideWithValue(
          lookupAppLocalizations(const Locale('en')),
        ),
      ],
    );
  });
  tearDown(() async {
    container.dispose();
    await db.close();
  });

  NotificationService notices() =>
      container.read(notificationServiceProvider.notifier);

  void window(
    WidgetTester tester,
    Size size, {
    double top = 24,
    double bottom = 24,
  }) {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1
      ..padding = FakeViewPadding(top: top, bottom: bottom)
      ..viewPadding = FakeViewPadding(top: top, bottom: bottom);
    addTearDown(tester.view.reset);
  }

  /// A plain page under an app bar with the real toast, at [size].
  Future<void> pumpApp(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double top = 24,
    double bottom = 24,
    Locale locale = const Locale('en'),
  }) async {
    window(tester, size, top: top, bottom: bottom);
    container.updateOverrides([
      appDatabaseProvider.overrideWithValue(db),
      appLocalizationsProvider.overrideWithValue(
        lookupAppLocalizations(locale),
      ),
    ]);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          locale: locale,
          theme: AppTheme.light(),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (_, child) => NotificationToastScope(child: child!),
          home: Scaffold(
            appBar: AppBar(title: const Text('Buddy')),
            body: const Center(child: Text('Home')),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  /// The toast's fade in and out, around [text].
  double appear(WidgetTester tester, Finder text) => tester
      .widget<FadeTransition>(
        find.ancestor(of: text, matching: find.byType(FadeTransition)).first,
      )
      .opacity
      .value;

  /// The swipe's fade, around [text].
  double swipeFade(WidgetTester tester, Finder text) => tester
      .widget<Opacity>(
        find.ancestor(of: text, matching: find.byType(Opacity)).first,
      )
      .opacity;

  /// The lines [text]'s paragraph takes.
  int lines(WidgetTester tester, Finder text) {
    final shown = tester.renderObject<RenderParagraph>(text);
    final painter = TextPainter(
      text: shown.text,
      textDirection: shown.textDirection,
      textScaler: shown.textScaler,
      locale: shown.locale,
    )..layout(maxWidth: shown.size.width);
    final count = painter.computeLineMetrics().length;
    painter.dispose();
    return count;
  }

  /// A finger holding [text] 20 px up, moved slowly (20 px a second), so
  /// letting go is short of dismissing.
  Future<TestGesture> hold(WidgetTester tester, Finder text) async {
    final finger = await tester.startGesture(tester.getCenter(text));
    for (var i = 0; i < 4; i++) {
      await finger.moveBy(const Offset(0, -5));
      await tester.pump(const Duration(milliseconds: 250));
    }
    return finger;
  }

  const network = 'Network error. Check your connection.';

  group('REG-254.3', () {
    testWidgets('a short swipe glides back over 180 ms, fast at first and '
        'fading back in; it has left the held place 16 ms after the first '
        'frame after letting go', (tester) async {
      await pumpApp(tester);
      notices().push(network, level: NotificationLevel.error);
      await settle(tester);
      final text = find.text(network);
      final rest = tester.getRect(text).top;

      final finger = await hold(tester, text);
      final held = tester.getRect(text).top;
      expect(held, closeTo(rest - 20, 0.01));
      final heldFade = swipeFade(tester, text);
      expect(heldFade, lessThan(1));

      await finger.up();
      await tester.pump();
      expect(
        tester.getRect(text).top,
        lessThan(rest),
        reason: 'not back in one frame',
      );
      await tester.pump(const Duration(milliseconds: 16));
      final at16 = tester.getRect(text).top;
      expect(at16, greaterThan(held));
      expect(at16, lessThan(rest));
      expect(rest - at16, closeTo(15.1, 0.5));
      expect(swipeFade(tester, text), greaterThan(heldFade));
      expect(swipeFade(tester, text), lessThan(1));
      await tester.pump(const Duration(milliseconds: 16));
      expect(rest - tester.getRect(text).top, closeTo(11.1, 0.5));
      await tester.pump(const Duration(milliseconds: 148));
      expect(tester.getRect(text).top, rest);
      expect(swipeFade(tester, text), 1);
      expect(text, findsOneWidget, reason: 'a short swipe keeps the toast');
    });

    testWidgets('a finger coming down again catches the gliding toast where '
        'it is, and its swipe goes on from there', (tester) async {
      await pumpApp(tester);
      notices().push(network, level: NotificationLevel.error);
      await settle(tester);
      final text = find.text(network);
      final rest = tester.getRect(text).top;

      final first = await hold(tester, text);
      await first.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));
      final caught = tester.getRect(text).top;
      expect(caught, lessThan(rest));

      final again = await tester.startGesture(tester.getCenter(text));
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.getRect(text).top, caught);
      await again.moveBy(const Offset(0, -40));
      await tester.pump();
      expect(tester.getRect(text).top, lessThan(caught));
      await again.up();
      await tester.pumpAndSettle();
      expect(text, findsNothing, reason: 'the swipe went on past 24 px');
    });
  });

  group('XC-55.4', () {
    for (final (setting, features) in const [
      ("iOS's Reduce Motion", FakeAccessibilityFeatures(reduceMotion: true)),
      (
        "Android's Remove animations",
        FakeAccessibilityFeatures(disableAnimations: true),
      ),
    ]) {
      testWidgets('with $setting the toast is whole and in place on its first '
          'visible frame, and goes at once on ✕ and after its eight seconds; '
          'a swipe still follows the finger and fades', (tester) async {
        motion(tester, features);
        // An iPhone's size and bars.
        await pumpApp(tester, top: 47, bottom: 34);
        notices().push(network, level: NotificationLevel.error);
        await firstFrame(tester, find.text(network));
        final text = find.text(network);
        expect(appear(tester, text), 0, reason: 'unseen before it is placed');
        await tester.pump(const Duration(milliseconds: 16));
        final placed = tester.getRect(text);
        expect(appear(tester, text), 1);
        await tester.pump(const Duration(milliseconds: 24));
        expect(tester.getRect(text), placed, reason: '40 ms: unchanged');
        await settle(tester);
        expect(tester.getRect(text), placed, reason: 'settled: unchanged');

        // The finger's own motion stays; letting go, it is home at once.
        final finger = await hold(tester, text);
        expect(tester.getRect(text).top, closeTo(placed.top - 20, 0.01));
        expect(swipeFade(tester, text), lessThan(1));
        await finger.up();
        await tester.pump();
        expect(tester.getRect(text), placed);
        expect(swipeFade(tester, text), 1);

        await tester.tap(findTooltip('Dismiss'));
        await tester.pump();
        expect(text, findsNothing, reason: 'gone on the frame after ✕');

        notices().push(network, level: NotificationLevel.error, dedupeKey: '2');
        await firstFrame(tester, text);
        await tester.pump(const Duration(milliseconds: 16));
        expect(text, findsOneWidget);
        await tester.pump(const Duration(seconds: 8));
        await tester.pump();
        expect(text, findsNothing, reason: 'gone after its eight seconds');
      });
    }

    testWidgets('with neither, the toast still slides and fades in and out '
        'over 240 ms', (tester) async {
      await pumpApp(tester, top: 47, bottom: 34);
      notices().push(network, level: NotificationLevel.error);
      await firstFrame(tester, find.text(network));
      await tester.pump(const Duration(milliseconds: 16));
      final text = find.text(network);
      await tester.pump(const Duration(milliseconds: 24));
      expect(appear(tester, text), inExclusiveRange(0, 1));
      final sliding = tester.getRect(text).top;
      await settle(tester);
      expect(tester.getRect(text).top, greaterThan(sliding));
      await tester.tap(findTooltip('Dismiss'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(text, findsOneWidget, reason: 'still fading out');
      await tester.pumpAndSettle();
      expect(text, findsNothing);
    });
  });

  group('REG-254.4', () {
    for (final locale in const [Locale('en'), Locale('zh')]) {
      for (final left in const [1, 123]) {
        testWidgets('(${locale.languageCode}) at 320 px a Delete all that '
            'leaves $left item(s) says in its toast that the data was deleted '
            'and how many are left, in two lines', (tester) async {
          window(tester, const Size(320, 640));
          final l = lookupAppLocalizations(locale);
          final wipe = _GatedWipe(db);
          await tester.pumpWidget(
            AppRestartScope(
              overrides: [
                dataWipeProvider.overrideWithValue(wipe),
                appDatabaseProvider.overrideWithValue(db),
                appLocalizationsProvider.overrideWithValue(l),
              ],
              child: MaterialApp(
                locale: locale,
                theme: AppTheme.light(),
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                builder: (_, child) => NotificationToastScope(
                  child: AppRestartReady(child: child!),
                ),
                home: Scaffold(
                  appBar: AppBar(title: const Text('Buddy')),
                  body: const SingleChildScrollView(
                    child: DeleteAllDataSection(),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          await tester.tap(find.text(l.aboutDeleteAll));
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byType(TextField),
            l.aboutDeleteAllConfirmWord,
          );
          await tester.pump();
          await tester.tap(find.text(l.aboutDeleteAllConfirmAction));
          await tester.pump();
          await wipe.started.future;
          wipe.finished.complete(left);
          await settle(tester);

          final short = find.text(l.aboutDeleteAllPartialShort(left));
          expect(short, findsOneWidget);
          expect(lines(tester, short), 2);
          expect(find.text(l.aboutDeleteAllPartial(left)), findsNothing);
        });
      }
    }
  });

  group('REG-254.5', () {
    testWidgets('(en) at 320 px the missing voice and the refused username '
        'or password take two lines in the toast, each as its short text', (
      tester,
    ) async {
      final l = lookupAppLocalizations(const Locale('en'));
      final readAloud = l.speechCapabilityReadAloud;
      for (final (message, summary) in [
        (
          l.speechRemedyDownloadModel(readAloud),
          l.speechRemedyDownloadModelShort(readAloud),
        ),
        (l.endpointCredentialsRefused, l.endpointCredentialsRefusedShort),
      ]) {
        await pumpApp(tester, size: const Size(320, 640));
        notices().push(
          message,
          summary: summary,
          level: NotificationLevel.warning,
        );
        await settle(tester);
        final shown = find.text(summary);
        expect(shown, findsOneWidget, reason: summary);
        expect(lines(tester, shown), 2, reason: summary);
        notices().hideToast();
        await settle(tester);
      }
    });

    // REG-263.34 B (owner, 2026-11-15): the missing attachment has no short
    // text; the toast shows the whole message, which names the file and says
    // the chat is unchanged.
    for (final (locale, counts) in const [
      (Locale('en'), [4, 4, 5]),
      (Locale('zh'), [2, 3, 3]),
    ]) {
      testWidgets('(${locale.languageCode}) the missing attachment shows its '
          'whole message at 390, 360 and 320 px', (tester) async {
        final l = lookupAppLocalizations(locale);
        final message = l.chatSummaryAttachmentMissing('moving notes.txt');
        for (final (i, width) in const [390.0, 360.0, 320.0].indexed) {
          await pumpApp(tester, size: Size(width, 844), locale: locale);
          notices().push(message, level: NotificationLevel.warning);
          await settle(tester);
          final shown = find.text(message);
          expect(shown, findsOneWidget, reason: '$width');
          expect(lines(tester, shown), counts[i], reason: '$width');
          notices().hideToast();
          await settle(tester);
        }
      });
    }
  });
}

/// Draws frames until the toast with [text] is in one: its first frame, which
/// the notice's delivery takes a frame or two to reach.
Future<void> firstFrame(WidgetTester tester, Finder text) async {
  for (var i = 0; i < 10 && text.evaluate().isEmpty; i++) {
    await tester.pump();
  }
  expect(text, findsOneWidget);
}

/// Sets the system's motion flags for the test.
void motion(WidgetTester tester, AccessibilityFeatures features) {
  tester.platformDispatcher.accessibilityFeaturesTestValue = features;
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
}

class _Keys implements SecureKeyStore {
  @override
  Future<void> write(String keyRef, String secret) async {}
  @override
  Future<String?> read(String keyRef) async => null;
  @override
  Future<bool> has(String keyRef) async => false;
  @override
  Future<void> delete(String keyRef) async {}
}

class _GatedWipe extends DataWipe {
  _GatedWipe(AppDatabase db) : super(db: db, keys: _Keys());
  final started = Completer<void>();
  final finished = Completer<int>();
  @override
  Future<int> run() {
    started.complete();
    return finished.future;
  }
}

Future<void> settle(WidgetTester tester) async {
  await tester.runAsync(() => pumpEventQueue(times: 20));
  await tester.pumpAndSettle();
}
