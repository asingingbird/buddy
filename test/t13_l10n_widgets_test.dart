import 'package:buddy/app/localization_delegates.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  for (final locale in ['en', 'zh']) {
    testWidgets('photo-only outline uses $locale empty label', (tester) async {
      final controller = FollowingListController();
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: FollowingListView<String>(
              items: const ['photo'],
              idOf: (item) => item,
              outlineOf: (item) => '',
              itemBuilder: (context, item, flash) => Text(item),
              controller: controller,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      controller.showOutline();
      await tester.pumpAndSettle();

      final context = tester.element(find.byType(FollowingListView<String>));
      expect(
        find.text(AppLocalizations.of(context).chatOutlinePromptEmpty),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      controller.searchOpen.dispose();
    });
  }
}
