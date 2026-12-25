import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/models/ocr_readiness.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/features/translate/translate_image_toolbar.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/translate/translate_settings.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:buddy/services/llm/llm_service.dart';
import 'package:buddy/services/llm/llm_service_provider.dart';
import 'package:buddy/services/models/model_readiness.dart';
import 'package:buddy/ui/app_icons.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

class _CutoffLlm implements LlmService {
  _CutoffLlm(this.reason);
  final FinishReason reason;
  @override
  Stream<LlmStreamEvent> chat(
    ChatTurnRequest request, {
    LlmCancelToken? cancel,
  }) async* {
    yield const TextDelta('Partial translation');
    yield StreamDone(reason);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Translate extends TranslateController {
  @override
  TranslateState build() => const TranslateState(
    entries: [TranslationEntry(id: 'text', source: 'Source')],
  );
}

class _Model extends TranslateModelRefNotifier {
  @override
  String? build() => 'p/m';
}

void main() {
  testWidgets('Translate screen localized to zh', (tester) async {
    final container = ProviderContainer(
      overrides: [
        translateSourceProvider.overrideWith(() => TranslateSourceNotifier()),
        translateTargetProvider.overrideWith(() => TranslateTargetNotifier()),
        translateControllerProvider.overrideWith(() => TranslateController()),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      l10nProviderHost(
        container,
        const TranslateScreen(),
        locale: const Locale('zh'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TabBar), findsNothing);
    expect(find.text('Image'), findsNothing);
    expect(findTooltip('选取图片'), findsOneWidget);
  });

  testWidgets('text panes render between the top bars and the bottom bar', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [
        translateControllerProvider.overrideWith(_Translate.new),
        ocrReadinessProvider.overrideWithValue(
          const AsyncData(ModelReadinessState.checking()),
        ),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      l10nProviderHost(container, const TranslateScreen()),
    );
    await tester.pumpAndSettle();
    final add = find.byIcon(AppIcons.add);
    final addButton = tester.widget<IconButton>(
      find.ancestor(of: add, matching: find.byType(IconButton)),
    );
    expect(
      addButton.style!.foregroundColor!.resolve({}),
      Theme.of(tester.element(add)).colorScheme.onPrimaryContainer,
    );
    final delete = tester.getRect(findTooltip('Delete'));
    final input = tester.getRect(find.byType(TextField).last);
    final translate = tester.getRect(findTooltip('Translate'));
    final card = tester.getRect(
      find
          .ancestor(
            of: findTooltip('Delete'),
            matching: find.byWidgetPredicate(
              (w) => w is Container && w.decoration is BoxDecoration,
            ),
          )
          .first,
    );
    // The panes sit between the bars; the delete is under them, centred.
    expect(input.top, greaterThanOrEqualTo(translate.bottom));
    expect(input.bottom, lessThanOrEqualTo(delete.top));
    expect(delete.center.dx, closeTo(translate.center.dx, 0.5));
    // The top and bottom bars mirror each other: the arrow and the delete,
    // both 34 px circles, sit equally far from the card's top and bottom.
    expect(translate.size, delete.size);
    expect(card.bottom - delete.bottom, closeTo(translate.top - card.top, 0.5));
  });

  for (final reason in [FinishReason.length, FinishReason.contentFilter]) {
    testWidgets(
      'XC09 Translate keeps partial ${reason.name} warning across history round trip',
      (tester) async {
        final db = AppDatabase(NativeDatabase.memory());
        final container = ProviderContainer(
          overrides: [
            appDatabaseProvider.overrideWithValue(db),
            translateControllerProvider.overrideWith(_Translate.new),
            translateModelRefProvider.overrideWith(_Model.new),
            llmServiceProvider.overrideWithValue(_CutoffLlm(reason)),
            ocrReadinessProvider.overrideWithValue(
              const AsyncData(ModelReadinessState.checking()),
            ),
          ],
        );
        addTearDown(() async {
          container.dispose();
          await db.close();
        });
        await tester.pumpWidget(
          l10nProviderHost(container, const TranslateScreen()),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => container
              .read(translateControllerProvider.notifier)
              .translate('text'),
        );
        await tester.pumpAndSettle();
        final entry = container
            .read(translateControllerProvider)
            .entries
            .single;
        expect(entry.translation, 'Partial translation');
        expect(entry.phase, TranslatePhase.error);
        final restored = TranslationEntry.fromJson(entry.toJson());
        expect(restored.finishReason, reason);
        expect(restored.phase, TranslatePhase.error);
        expect(
          find.text(
            reason == FinishReason.length
                ? AppLocalizationsEn().chatReplyLimit
                : AppLocalizationsEn().chatReplySafety,
          ),
          findsOneWidget,
        );
        expect(find.text('Partial translation'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'XC04 XC05 XC10 Translate image actions have named distinct-purpose glyphs',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(
            body: TranslateImageToolbar(
              entry: const ImageEntry(
                id: 'image',
                boxes: [
                  OcrBox(box: [0, 0, 1, 1], src: 'a', tgt: 'b'),
                ],
              ),
              actions: TranslateImageActions(view: () {}, save: () {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        findTooltip(AppLocalizationsEn().drawSaveToDevice),
        findsOneWidget,
      );
      expect(find.byIcon(AppIcons.download), findsOneWidget);
      expect(
        findTooltip(AppLocalizationsEn().translateTitleText),
        findsOneWidget,
      );
      expect(find.byIcon(AppIcons.extractedText), findsOneWidget);
      expect(find.byIcon(AppIcons.outline), findsNothing);
      expect(AppIcons.extractedText, isNot(AppIcons.outline));
      // Retry re-translates (say, into another language); delete sits at the
      // foot of the card instead.
      expect(findTooltip(AppLocalizationsEn().actionRetry), findsOneWidget);
      expect(findTooltip('Delete'), findsNothing);
    },
  );

  testWidgets(
    'XC04 XC10 shared scroll action exposes name and following-list chrome',
    (tester) async {
      var taps = 0;
      final container = ProviderContainer();
      addTearDown(container.dispose);
      await tester.pumpWidget(
        l10nProviderHost(
          container,
          Scaffold(body: ScrollToBottomButton(onPressed: () => taps++)),
        ),
      );
      final label = AppLocalizationsEn().conversationScrollToBottom;
      expect(findTooltip(label), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Semantics &&
              w.properties.label == label &&
              w.properties.button == true,
        ),
        findsOneWidget,
      );
      final material = tester.widget<Material>(
        find.descendant(
          of: find.byType(ScrollToBottomButton),
          matching: find.byType(Material),
        ),
      );
      expect(material.elevation, 1);
      expect(material.color!.a, closeTo(0.6, 0.01));
      await tester.tap(find.byIcon(AppIcons.scrollToBottom));
      expect(taps, 1);
    },
  );
}
