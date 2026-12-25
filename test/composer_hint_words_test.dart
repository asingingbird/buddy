import 'dart:ui' show BoxHeightStyle;

import 'package:buddy/app/app.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/data/secure/keyring_secure_key_store.dart';
import 'package:buddy/data/secure/secure_key_store_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_composer.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/settings/ui_font_size_provider.dart';
import 'package:buddy/ui/widgets/growing_input_field.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';

class _LargestText extends UiTextSizeNotifier {
  @override
  double build() => UiTextSizeNotifier.maxSize;
}

/// XC-45.12 (owner, 2026-11-10): the hint of the message box Chat, Draw and
/// the Workshop share (`GrowingInputField`) breaks only between words, as
/// every label does; a word wider than the field is drawn smaller, and
/// Chinese, which may break between any two characters, keeps its size.
void main() {
  /// The app (real router and shell) on [tool] with a chat and an image
  /// model, on a 320×568 phone at OS text ×2 and Text size 20.
  Future<void> pumpTool(WidgetTester tester, String tool, Locale locale) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 24);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({'k1': 'sk-test'});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'Test',
        kind: ProviderKind.openai,
        baseUrl: 'https://example.test',
        extraHeaders: {},
        keyRef: 'k1',
        enabled: true,
      ),
    );
    for (final (id, caps) in const [
      ('m1', ent.ModelCapabilities()),
      ('m2', ent.ModelCapabilities(imageGen: true, imageEdit: true)),
    ]) {
      await repo.upsertModel(
        ent.Model(
          id: id,
          providerId: 'p1',
          apiName: 'model-$id',
          displayName: 'Model $id',
          caps: caps,
          tagIds: const [],
        ),
      );
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        secureKeyStoreProvider.overrideWithValue(KeyringSecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => container
          .read(uiTextSizeProvider.notifier)
          .set(UiTextSizeNotifier.maxSize),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/$tool');
    await tester.pumpAndSettle();
  }

  /// Checks [hint], shown in the empty field below [screen]: in English each
  /// word on one line and the hint within the field, in Chinese drawn at its
  /// full size; in the field's hint colour, and read with the field.
  void expectWholeWords(
    WidgetTester tester,
    Finder screen,
    String hint,
    Locale locale,
  ) {
    final field = find.descendant(
      of: find.descendant(of: screen, matching: find.byType(GrowingInputField)),
      matching: find.byType(TextField),
    );
    final text = find.descendant(of: field, matching: find.text(hint));
    expect(text, findsOneWidget);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: text, matching: find.byType(RichText)),
    );
    int linesOf(String word) {
      final start = hint.indexOf(word);
      return paragraph
          .getBoxesForSelection(
            TextSelection(baseOffset: start, extentOffset: start + word.length),
            boxHeightStyle: BoxHeightStyle.max,
          )
          .map((box) => box.top)
          .toSet()
          .length;
    }

    final drawn = tester.getRect(text).width;
    if (locale.languageCode == 'en') {
      for (final word in hint.split(' ')) {
        expect(linesOf(word), 1, reason: '"$word" of "$hint"');
      }
      expect(drawn, lessThanOrEqualTo(tester.getRect(field).width + 0.01));
    } else {
      expect(drawn, moreOrLessEquals(paragraph.size.width));
    }
    final colors = Theme.of(tester.element(field)).colorScheme;
    expect(tester.widget<Text>(text).style?.color, colors.onSurfaceVariant);
    final semantics = tester.getSemantics(field).getSemanticsData();
    expect('${semantics.label} ${semantics.hint}', contains(hint));
    expect(tester.takeException(), isNull);
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);

    testWidgets(
      'XC-45.12: Draw\'s prompt hint breaks only between words on a '
      '320 px phone at OS text ×2 and Text size 20 (${locale.languageCode})',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpTool(tester, 'draw', locale);
        expectWholeWords(
          tester,
          find.byType(DrawScreen),
          l10n.drawComposerHint,
          locale,
        );
        semantics.dispose();
      },
    );

    testWidgets('XC-45.12: Chat\'s message hint breaks only between words on '
        'a 320 px phone at OS text ×2 and Text size 20 '
        '(${locale.languageCode})', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpTool(tester, 'chat', locale);
      expectWholeWords(
        tester,
        find.byType(ChatScreen),
        l10n.chatComposerHint,
        locale,
      );
      semantics.dispose();
    });

    testWidgets('XC-45.12: the Workshop\'s message hint breaks only between '
        'words on a 320 px phone at OS text ×2 and Text size 20 '
        '(${locale.languageCode})', (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(320, 568);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = await returningUserDatabase();
      addTearDown(db.close);
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          uiTextSizeProvider.overrideWith(_LargestText.new),
        ],
      );
      addTearDown(container.dispose);
      final input = TextEditingController();
      addTearDown(input.dispose);
      // The Workshop's message box: Chat's, with the Workshop's hint.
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
                    hintText: l10n.workshopHint,
                  ),
                ),
              ),
            ),
          ),
          locale: locale,
          theme: l10nTheme(themeSize: UiTextSizeNotifier.maxSize),
        ),
      );
      await tester.pumpAndSettle();
      expectWholeWords(
        tester,
        find.byType(ChatInputBar),
        l10n.workshopHint,
        locale,
      );
      semantics.dispose();
    });
  }
}
