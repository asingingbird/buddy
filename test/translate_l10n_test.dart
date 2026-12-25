import 'package:buddy/features/translate/translate_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

void main() {
  testWidgets(
    'TranslateLang promptName is locale-invariant, label is localized',
    (tester) async {
      for (final lang in TranslateLang.values) {
        if (lang == TranslateLang.auto || lang == TranslateLang.empty) {
          expect(lang.promptName, isNull);
        } else {
          expect(lang.promptName, isNotNull);
          expect(lang.promptName, isNot(contains('中文')));
        }
      }

      String? labelEn;
      String? labelZh;

      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) {
              labelEn = TranslateLang.zh.label(context);
              return const SizedBox.shrink();
            },
          ),
          locale: const Locale('en'),
        ),
      );

      await tester.pumpWidget(
        l10nHost(
          Builder(
            builder: (context) {
              labelZh = TranslateLang.zh.label(context);
              return const SizedBox.shrink();
            },
          ),
          locale: const Locale('zh'),
        ),
      );

      expect(labelEn, 'Chinese');
      expect(labelZh, '中文');
    },
  );
}
