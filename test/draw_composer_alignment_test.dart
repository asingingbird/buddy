import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

class _TextSize extends UiTextSizeNotifier {
  _TextSize(this.size);
  final double size;
  @override
  double build() => size;
}

void main() {
  for (final locale in const [Locale('en'), Locale('zh')]) {
    for (final size in const [14.0, 20.0]) {
      for (final workshop in [false, true]) {
        testWidgets('DRAW-28.2 guard: ${workshop ? 'Workshop' : 'Chat'} '
            'buttons stay centred (${locale.languageCode}, OS ×2, Text size '
            '$size)', (tester) async {
          tester.view.physicalSize = const Size(320, 568);
          tester.view.devicePixelRatio = 1;
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          addTearDown(tester.view.reset);
          final db = await returningUserDatabase();
          addTearDown(db.close);
          final container = ProviderContainer(
            overrides: [
              appDatabaseProvider.overrideWithValue(db),
              uiTextSizeProvider.overrideWith(() => _TextSize(size)),
            ],
          );
          addTearDown(container.dispose);
          final input = TextEditingController();
          addTearDown(input.dispose);
          final l10n = lookupAppLocalizations(locale);
          await tester.pumpWidget(
            l10nProviderHost(
              container,
              Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(textScaler: const TextScaler.linear(2)),
                  child: Scaffold(
                    body: Align(
                      alignment: Alignment.bottomCenter,
                      child: ChatInputBar(
                        controller: input,
                        sending: false,
                        canSend: true,
                        onSend: () {},
                        onStop: () {},
                        onAttach: () {},
                        onCamera: () {},
                        pendingImages: const [],
                        onRemoveImage: (_) {},
                        onReplaceImage: (_, _) {},
                        canAttach: false,
                        onAttachDoc: () {},
                        pendingDocs: const [],
                        onRemoveDoc: (_) {},
                        canAttachDoc: false,
                        hintText: workshop ? l10n.workshopHint : null,
                      ),
                    ),
                  ),
                ),
              ),
              locale: locale,
              theme: l10nTheme(themeSize: size),
            ),
          );
          await tester.pumpAndSettle();
          final shell = find.byType(ComposerShell);
          final field = find.descendant(
            of: shell,
            matching: find.byType(TextField),
          );
          final buttons = find.descendant(
            of: shell,
            matching: find.byType(IconButton),
          );
          expect(buttons, findsNWidgets(3));
          final fieldCentre = tester.getCenter(field).dy;
          for (final button in buttons.evaluate()) {
            expect(
              tester.getCenter(find.byElementPredicate((e) => e == button)).dy,
              moreOrLessEquals(fieldCentre),
            );
          }
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
