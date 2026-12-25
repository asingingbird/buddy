import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

class _FailedTranslation extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [
      TranslationEntry(
        id: 'failed',
        source: 'hello',
        phase: TranslatePhase.error,
        error: 'recorded translation failure',
      ),
    ],
  );
}

void main() {
  testWidgets('renders the recorded error when text translation fails', (
    tester,
  ) async {
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        translateControllerProvider.overrideWith(_FailedTranslation.new),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();

    final error = find.text('recorded translation failure');
    expect(error, findsOneWidget);
    final text = tester.widget<Text>(error);
    expect(
      text.style?.color,
      Theme.of(tester.element(error)).colorScheme.error,
    );
  });
}
