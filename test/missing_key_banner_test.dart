import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/tokens.dart';
import 'package:buddy/ui/widgets/missing_key_banner.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

ent.Provider _p(String id, String name, {String keyPreview = ''}) =>
    ent.Provider(
      id: id,
      name: name,
      kind: ProviderKind.openai,
      baseUrl: 'https://example.com',
      keyRef: 'k-$id',
      keyPreview: keyPreview,
    );

void main() {
  Widget host(Widget child) => MaterialApp(
    localizationsDelegates: appLocalizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: child),
  );

  group('keylessAmong', () {
    test('keeps only providers with no key', () {
      final keyless = MissingKeyBanner.keylessAmong([
        _p('a', 'Keyed', keyPreview: 'sk-…9f2'),
        _p('b', 'Bare'),
      ]);

      expect(keyless.map((p) => p.name), ['Bare']);
    });

    test('never names the local backends, which have no key to set', () {
      // Naming them would send the user hunting for a field that does not
      // exist on those tiles.
      final keyless = MissingKeyBanner.keylessAmong([
        _p(ent.kLocalProviderId, 'Local'),
        _p('c', 'Cloud'),
      ]);

      expect(keyless.map((p) => p.name), ['Cloud']);
    });
  });

  testWidgets('renders nothing when every provider has its key', (
    tester,
  ) async {
    await tester.pumpWidget(host(const MissingKeyBanner(providers: [])));

    expect(find.byType(DecoratedBox), findsNothing);
  });

  testWidgets('names the providers to fix', (tester) async {
    await tester.pumpWidget(
      host(
        MissingKeyBanner(providers: [_p('a', 'OpenAI'), _p('b', 'Anthropic')]),
      ),
    );

    expect(find.textContaining('OpenAI'), findsOneWidget);
    expect(find.textContaining('Anthropic'), findsOneWidget);
  });

  testWidgets('section labels own the gap above the banner', (tester) async {
    await tester.pumpWidget(
      host(MissingKeyBanner(providers: [_p('a', 'OpenAI')])),
    );

    final padding = tester.widget<Padding>(
      find
          .ancestor(
            of: find.byType(DecoratedBox).first,
            matching: find.byType(Padding),
          )
          .first,
    );
    final insets = padding.padding as EdgeInsets;

    expect(insets.top, 0);
    expect(
      insets.bottom,
      AppSpacing.sm,
      reason:
          'below should match the tile-to-tile gap, so it reads as one '
          'group with the cloud providers',
    );
  });
}
