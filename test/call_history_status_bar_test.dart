import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

/// A call that starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState();

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// The icon brightness Flutter last asked the status bar for.
Brightness? get _statusIcons =>
    SystemChrome.latestStyle?.statusBarIconBrightness;

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<AppLocalizations> pumpCall(
    WidgetTester tester, {
    required Size size,
    required ThemeData theme,
    Locale locale = const Locale('en'),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(_Call.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const CallScreen(),
        locale: locale,
        theme: theme,
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    return AppLocalizations.of(tester.element(find.byType(CallScreen)));
  }

  Future<void> openHistory(WidgetTester tester, AppLocalizations l10n) async {
    await tester.tap(findTooltip(l10n.chatHistory));
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsOneWidget);
  }

  Future<void> closeHistory(WidgetTester tester) async {
    Scaffold.of(tester.element(find.byType(Drawer))).closeDrawer();
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
  }

  group("AndChk19Chat3 L1: the status bar reads over Call's History", () {
    for (final (size, locale) in const [
      (Size(411, 914), Locale('en')),
      (Size(568, 320), Locale('zh')),
    ]) {
      testWidgets('light theme: light icons over the dark canvas, dark icons '
          'while the light drawer is open, light again once it closes '
          '(${size.width.toInt()}×${size.height.toInt()}, '
          '${locale.languageCode})', (tester) async {
        final l10n = await pumpCall(
          tester,
          size: size,
          theme: AppTheme.light(),
          locale: locale,
        );
        expect(_statusIcons, Brightness.light);

        await openHistory(tester, l10n);
        expect(_statusIcons, Brightness.dark);

        await closeHistory(tester);
        expect(_statusIcons, Brightness.light);

        // A row tap or the system Back closes it the same way.
        await openHistory(tester, l10n);
        expect(_statusIcons, Brightness.dark);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(Drawer), findsNothing);
        expect(_statusIcons, Brightness.light);
      });
    }

    testWidgets('dark theme: the dark drawer keeps light icons', (
      tester,
    ) async {
      final l10n = await pumpCall(
        tester,
        size: const Size(411, 914),
        theme: AppTheme.dark(),
      );
      expect(_statusIcons, Brightness.light);
      await openHistory(tester, l10n);
      expect(_statusIcons, Brightness.light);
    });
  });
}
