import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:buddy/ui/widgets/image_picker_buttons.dart';
import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets(
      'image buttons fit the maximum UI font in ${locale.languageCode}',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            locale: locale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.light(themeSize: 20),
            home: Scaffold(
              body: MediaQuery(
                data: const MediaQueryData(
                  size: Size(320, 640),
                  textScaler: TextScaler.linear(1.6),
                ),
                child: SizedBox(
                  width: 320,
                  child: Center(
                    child: Wrap(
                      spacing: 12,
                      runSpacing: 12,
                      children: [
                        TakePhotoButton(onPressed: () {}),
                        ChooseImageButton(onPressed: () {}),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        for (final button in find.byType(FilledButton).evaluate()) {
          expect(button.size!.height, greaterThanOrEqualTo(44));
        }
        final sizes = find
            .byType(FilledButton)
            .evaluate()
            .map((element) => element.size!)
            .toList();
        expect(sizes, hasLength(2));
        expect(
          sizes[0].width,
          sizes[1].width,
          reason: 'the two image-source actions are one matched pair',
        );
        expect(sizes.first.width, lessThanOrEqualTo(320 - 2 * 16));
        final chooseButton = tester.getRect(find.byType(FilledButton).last);
        final chooseText = tester.getRect(
          find.text(
            AppLocalizations.of(
              tester.element(find.byType(ChooseImageButton)),
            ).ocrActionChooseImage,
          ),
        );
        expect(
          chooseText.center.dy,
          closeTo(chooseButton.center.dy, 1),
          reason: 'Choose image text must be vertically centred',
        );
      },
    );
  }
}
