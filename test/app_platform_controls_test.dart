import 'dart:async';

import 'package:buddy/app/privacy_notice.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/app_switch.dart';
import 'package:buddy/ui/widgets/confirm_destructive_dialog.dart';
import 'package:buddy/ui/widgets/provider_actions_footer.dart';
import 'package:buddy/ui/widgets/top_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _FixedThemeSize extends UiTextSizeNotifier {
  _FixedThemeSize(this.size);
  final double size;
  @override
  double build() => size;
}

double _contrast(Color a, Color b) {
  final first = a.computeLuminance();
  final second = b.computeLuminance();
  return first > second
      ? (first + .05) / (second + .05)
      : (second + .05) / (first + .05);
}

void main() {
  for (final size in [10.0, 12.8, 20.0]) {
    testWidgets('named switch has a 48px target at theme size $size', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        var value = false;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              uiTextSizeProvider.overrideWith(() => _FixedThemeSize(size)),
            ],
            child: l10nHost(
              Scaffold(
                body: Center(
                  child: AppSwitch(
                    label: 'Keep context',
                    value: value,
                    onChanged: (next) => value = next,
                  ),
                ),
              ),
            ),
          ),
        );
        final target = find.byType(AppSwitch);
        expect(tester.getSize(target), const Size(48, 48));
        expect(
          tester.getSemantics(target),
          matchesSemantics(
            label: 'Keep context',
            hasToggledState: true,
            isToggled: false,
            hasEnabledState: true,
            isEnabled: true,
            hasTapAction: true,
          ),
        );
        await tester.tapAt(tester.getBottomRight(target) - const Offset(1, 1));
        expect(value, isTrue);
        final visual = tester.getSize(
          find.descendant(of: target, matching: find.byType(FittedBox)),
        );
        expect(visual.height, lessThan(48));
      } finally {
        semantics.dispose();
      }
    });
  }

  testWidgets('adjacent topbar targets are 48px with a compact visual', (
    tester,
  ) async {
    var first = 0;
    var second = 0;
    await tester.pumpWidget(
      l10nHost(
        Scaffold(
          appBar: AppBar(
            leadingWidth: topBarLeadingWidth(2),
            leading: TopBarCluster.leading(
              children: [
                TopBarIconButton(
                  icon: const Icon(AppIcons.history),
                  tooltip: 'History',
                  onPressed: () => first++,
                ),
                TopBarIconButton(
                  icon: const Icon(AppIcons.add),
                  tooltip: 'New',
                  onPressed: () => second++,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final targets = find.byType(TopBarIconButton);
    final firstRect = tester.getRect(targets.at(0));
    final secondRect = tester.getRect(targets.at(1));
    expect(firstRect.size, const Size(48, 48));
    expect(secondRect.size, const Size(48, 48));
    expect(secondRect.left - firstRect.right, 4);
    // The painted circle is the shared icon-button highlight, not the target.
    expect(
      tester.getSize(
        find
            .descendant(of: targets.at(0), matching: find.byType(Material))
            .last,
      ),
      const Size.square(kIconButtonHighlight),
    );
    await tester.tapAt(firstRect.bottomRight - const Offset(1, 1));
    expect(first, 1);
    expect(second, 0);
    await tester.tapAt(secondRect.topLeft + const Offset(1, 1));
    expect(first, 1);
    expect(second, 1);
  });
  testWidgets('XC05 provider Browse has a catalog-purpose glyph', (
    tester,
  ) async {
    await tester.pumpWidget(
      l10nHost(
        ProviderActionsFooter(
          editLabel: 'Edit',
          browseLabel: 'Browse',
          modelLabel: 'Model',
          removeLabel: 'Remove',
          onBrowse: () {},
        ),
        scaffold: true,
      ),
    );
    expect(find.byIcon(AppIcons.browseModels), findsOneWidget);
    expect(find.byIcon(AppIcons.webSearch), findsNothing);
    expect(AppIcons.resetAgent, isNot(AppIcons.retry));
  });

  for (final brightness in Brightness.values) {
    final theme = brightness == Brightness.light
        ? AppTheme.light()
        : AppTheme.dark();
    test(
      'REG62 selected container text meets AA over page card and menu in $brightness',
      () {
        final scheme = theme.colorScheme;
        for (final background in [
          theme.scaffoldBackgroundColor,
          theme.dialogTheme.backgroundColor!,
          scheme.surfaceContainerHigh,
        ]) {
          final fill = Color.alphaBlend(scheme.primaryContainer, background);
          expect(
            _contrast(scheme.onPrimaryContainer, fill),
            greaterThanOrEqualTo(4.5),
          );
        }
      },
    );

    test(
      'error, destructive, slider and dialog-text colors meet AA in $brightness',
      () {
        final scheme = theme.colorScheme;
        final dialog = theme.dialogTheme.backgroundColor!;
        for (final pair in [
          (scheme.error, theme.scaffoldBackgroundColor),
          (scheme.error, dialog),
          (scheme.onError, scheme.error),
          (scheme.onPrimary, scheme.primary),
          (scheme.primary, dialog),
        ]) {
          expect(
            _contrast(pair.$1, pair.$2),
            greaterThanOrEqualTo(4.5),
            reason: '$pair',
          );
        }
        expect(
          theme.filledButtonTheme.style!.foregroundColor!.resolve({}),
          scheme.onPrimary,
        );
      },
    );

    testWidgets(
      'destructive confirmation uses the accessible error foreground in $brightness',
      (tester) async {
        await tester.pumpWidget(
          l10nHost(
            Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => unawaited(
                    confirmDestructive(
                      context,
                      title: 'Delete item?',
                      body: 'Delete permanently?',
                    ),
                  ),
                  child: const Text('Open confirmation'),
                ),
              ),
            ),
            theme: theme,
          ),
        );
        await tester.tap(find.text('Open confirmation'));
        await tester.pumpAndSettle();
        final button = tester.widget<FilledButton>(find.byType(FilledButton));
        final foreground = button.style!.foregroundColor!.resolve({})!;
        final background = button.style!.backgroundColor!.resolve({})!;
        expect(_contrast(foreground, background), greaterThanOrEqualTo(4.5));
        expect(foreground, theme.colorScheme.onError);
      },
    );
  }

  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets(
      'privacy notice describes user keys and public services in $locale',
      (tester) async {
        await tester.pumpWidget(
          l10nHost(const PrivacyNoticeDialog(), locale: locale),
        );
        final l10n = AppLocalizations.of(
          tester.element(find.byType(PrivacyNoticeDialog)),
        );
        expect(find.text(l10n.privacyNoticeProviders), findsOneWidget);
        expect(
          l10n.privacyNoticeProviders,
          isNot(contains('your own account')),
        );
        expect(
          l10n.privacyNoticeProviders,
          contains(locale.languageCode == 'en' ? 'Each service' : '各服务'),
        );
        expect(
          l10n.dictionaryFormsSynonyms,
          locale.languageCode == 'en' ? 'Forms & synonyms' : '形态与近义词',
        );
        expect(
          l10n.settingsVoiceSameAsDictation,
          locale.languageCode == 'en' ? 'Same as dictation' : '与听写相同',
        );
        if (locale.languageCode == 'zh') {
          expect(l10n.chatReplyLimit, contains('Token'));
          expect(l10n.weatherGetFreeToken, contains('令牌'));
          expect(l10n.weatherAqiTooltipModelNoToken, contains('令牌'));
          expect(l10n.weatherAqiTooltipTokenRejected, contains('令牌'));
          expect(l10n.confirmDestructiveProvider, contains('服务商'));
        }
      },
    );
  }
}
