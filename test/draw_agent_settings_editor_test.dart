import 'package:buddy/data/repos/agent_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/agents/draw_agent_settings_editor.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';

class _Canvas extends DrawController {
  @override
  DrawState build() => const DrawState(draft: DrawDraft(modelRef: 'p/size'));
}

class _Models extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    models: [
      ent.Model(
        id: 'size',
        providerId: 'p',
        apiName: 'gpt-image-1',
        displayName: 'Size',
        caps: ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.images,
          imageParamStyle: ImageParamStyle.size,
          imageSizes: ['1024x1024', '1536x1024', 'auto'],
        ),
      ),
      ent.Model(
        id: 'aspect',
        providerId: 'p',
        apiName: 'gemini-image',
        displayName: 'Aspect',
        caps: ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.chat,
          imageParamStyle: ImageParamStyle.imageConfig,
          imageAspectRatios: ['1:1', '16:9'],
          imageResolutions: ['1K', '4K'],
        ),
      ),
    ],
  );
}

void main() {
  late ProviderContainer c;
  late AgentSettings settings;
  String? modelRef;

  setUp(() {
    c = ProviderContainer(
      overrides: [
        providersControllerProvider.overrideWith(_Models.new),
        drawControllerProvider.overrideWith(_Canvas.new),
      ],
    );
    c.read(drawControllerProvider);
    settings = AgentSettings.empty;
    modelRef = 'p/size';
  });
  tearDown(() => c.dispose());

  Future<void> pump(
    WidgetTester tester, {
    Locale locale = const Locale('en'),
  }) async {
    await c.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        StatefulBuilder(
          builder: (context, setState) => Scaffold(
            body: SingleChildScrollView(
              child: DrawAgentSettingsEditor(
                settings: settings,
                modelRef: modelRef,
                onChanged: (next) => setState(() => settings = next),
                onModelChanged: (next) => setState(() => modelRef = next),
              ),
            ),
          ),
        ),
        locale: locale,
      ),
    );
    await tester.pump();
  }

  Finder row(String field) => find.byKey(ValueKey('draw-agent-$field'));
  Finder choice(String value) =>
      find.byKey(ValueKey('draw-agent-choice:$value'));
  Future<void> open(WidgetTester tester, String field) async {
    await tester.ensureVisible(row(field));
    await tester.tap(row(field));
    await tester.pumpAndSettle();
  }

  List<String> choices(WidgetTester tester) => tester
      .widgetList<ListTile>(
        find.byWidgetPredicate(
          (w) =>
              w is ListTile &&
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(
                'draw-agent-choice:',
              ),
        ),
      )
      .map(
        (w) => (w.key! as ValueKey<String>).value.substring(
          'draw-agent-choice:'.length,
        ),
      )
      .toList();
  Future<void> pick(WidgetTester tester, String field, String value) async {
    await open(tester, field);
    await tester.ensureVisible(choice(value));
    await tester.tap(choice(value));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    Navigator.of(tester.element(choice('keep'))).pop();
    await tester.pumpAndSettle();
  }

  testWidgets(
    'family settings follow model capabilities without provider credentials',
    (tester) async {
      await pump(tester);
      // The model's own `auto` is the one Auto entry, in Model default's
      // place, not a second Auto at the end.
      for (final (field, values) in [
        ('size', ['value:1024x1024', 'value:1536x1024']),
        ('quality', ['value:low', 'value:medium', 'value:high']),
      ]) {
        await open(tester, field);
        expect(choices(tester), ['keep', 'default', ...values]);
        expect(
          find.descendant(of: choice('default'), matching: find.text('Auto')),
          findsOneWidget,
        );
        await close(tester);
      }
      expect(row('aspectRatio'), findsNothing);
      modelRef = 'p/aspect';
      await pump(tester);
      await open(tester, 'aspectRatio');
      expect(choices(tester), ['keep', 'default', 'value:1:1', 'value:16:9']);
      await close(tester);
      await open(tester, 'imageSize');
      expect(choices(tester), ['keep', 'default', 'value:1K', 'value:4K']);
      await close(tester);
      expect(row('size'), findsNothing);
      expect(row('quality'), findsNothing);
      await open(tester, 'n');
      expect(choices(tester), [
        'keep',
        'default',
        'value:1',
        'value:2',
        'value:3',
        'value:4',
      ]);
      await close(tester);
    },
  );

  testWidgets(
    'Keep removes a key, Default saves null, explicit count saves int',
    (tester) async {
      settings = const AgentSettings(draw: {'size': '1536x1024'});
      await pump(tester);
      await pick(tester, 'size', 'keep');
      expect(settings.draw.containsKey('size'), isFalse);
      await pick(tester, 'size', 'default');
      expect(settings.draw.containsKey('size'), isTrue);
      expect(settings.draw['size'], isNull);
      await pick(tester, 'n', 'value:3');
      expect(settings.draw['n'], 3);
      await pick(tester, 'n', 'value:4');
      expect(settings.draw['n'], 4);
      expect(settings.draw['n'], isA<int>());
    },
  );

  testWidgets(
    'unsupported saved values remain visible and editable across model changes',
    (tester) async {
      settings = const AgentSettings(
        draw: {'size': 'future-size', 'quality': 'high', 'n': '1'},
      );
      modelRef = 'p/aspect';
      await pump(tester);
      await open(tester, 'size');
      expect(tester.widget<ListTile>(choice('stored')).enabled, isFalse);
      await close(tester);
      await open(tester, 'quality');
      expect(tester.widget<ListTile>(choice('stored')).enabled, isFalse);
      await close(tester);
      await open(tester, 'n');
      expect(
        choices(tester).where((value) => value == 'value:1'),
        hasLength(1),
      );
      expect(tester.widget<ListTile>(choice('stored')).enabled, isFalse);
      await close(tester);
      await pick(tester, 'quality', 'default');
      expect(settings.draw['quality'], isNull);
      expect(settings.draw['size'], 'future-size');
      expect(settings.draw['n'], '1');
    },
  );

  testWidgets('AGT-27.1 removed model label preserves pin until replacement', (
    tester,
  ) async {
    modelRef = 'deleted-provider/deleted-model';
    await pump(tester);
    expect(find.text('Removed model'), findsOneWidget);
    expect(find.textContaining('saved pin stays unchanged'), findsOneWidget);
    expect(find.textContaining('deleted-provider'), findsNothing);
    expect(modelRef, 'deleted-provider/deleted-model');
    await open(tester, 'model');
    await tester.tap(choice('model'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Size').last);
    await tester.pumpAndSettle();
    expect(modelRef, 'p/size');
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('REG-196.17 removed-model help names the menu option as shown '
        '(${locale.languageCode})', (tester) async {
      final l10n = lookupAppLocalizations(locale);
      modelRef = 'deleted-provider/deleted-model';
      await pump(tester, locale: locale);
      expect(find.text(l10n.agentDrawRemovedModelHelp), findsOneWidget);
      await open(tester, 'model');
      final shown = tester
          .widget<Text>(
            find
                .descendant(of: choice('model'), matching: find.byType(Text))
                .first,
          )
          .data!;
      expect(
        l10n.agentDrawRemovedModelHelp,
        contains(
          locale.languageCode == 'zh' ? '点击“$shown”' : 'choose $shown to',
        ),
      );
    });
  }

  testWidgets('model picker keeps null distinct from empty and explicit refs', (
    tester,
  ) async {
    await pump(tester);
    await open(tester, 'model');
    expect(choices(tester), ['keep', 'default', 'model']);
    await close(tester);
    await pick(tester, 'model', 'keep');
    expect(modelRef, isNull);
    await pick(tester, 'model', 'default');
    expect(modelRef, '');
  });

  testWidgets('opening an editor with a pin never creates the Draw canvas', (
    tester,
  ) async {
    final isolated = ProviderContainer(
      overrides: [
        providersControllerProvider.overrideWith(_Models.new),
        drawControllerProvider.overrideWith(_UnexpectedCanvas.new),
      ],
    );
    addTearDown(isolated.dispose);
    await isolated.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(
        isolated,
        Scaffold(
          body: DrawAgentSettingsEditor(
            settings: AgentSettings.empty,
            modelRef: 'p/size',
            onChanged: (_) {},
            onModelChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(isolated.read(drawControllerProvider.exists), isFalse);
    expect(tester.takeException(), isNull);
  });

  // REG-228 (owner, 2026-11-08, B): Model · Provider reads under the Image
  // model label at the row's width, and no row cuts its text.
  for (final scale in const [1.0, 2.0]) {
    testWidgets('REG-228 on a 360 dp phone the Image model value reads in '
        'full under its label and every row grows with its value '
        '(text ×$scale)', (tester) async {
      final gemini = ProviderContainer(
        overrides: [
          providersControllerProvider.overrideWith(_Gemini.new),
          drawControllerProvider.overrideWith(_Canvas.new),
        ],
      );
      addTearDown(gemini.dispose);
      await gemini.read(providersControllerProvider.future);
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpWidget(
        l10nProviderHost(
          gemini,
          Scaffold(
            body: SingleChildScrollView(
              child: DrawAgentSettingsEditor(
                settings: AgentSettings.empty,
                modelRef: 'g/flash',
                onChanged: (_) {},
                onModelChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      final label = tester.getRect(
        find.descendant(of: row('model'), matching: find.text('Image model')),
      );
      final value = tester.getRect(
        find.descendant(
          of: row('model'),
          matching: find.text('Gemini 2.5 Flash Image · Google GenAI'),
        ),
      );
      expect(value.top, greaterThanOrEqualTo(label.bottom));
      expect(value.left, label.left, reason: 'a subtitle, not a trailing box');
      for (final field in ['model', 'aspectRatio', 'n']) {
        final tile = tester.getRect(row(field));
        final texts = find.descendant(
          of: row(field),
          matching: find.byType(Text),
        );
        for (final element in texts.evaluate()) {
          final text = find.byElementPredicate((e) => e == element);
          final rect = tester.getRect(text);
          expect(
            tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
            isFalse,
            reason: '$field: ${tester.widget<Text>(text).data}',
          );
          expect(
            rect.top >= tile.top && rect.bottom <= tile.bottom,
            isTrue,
            reason: '$field: ${tester.widget<Text>(text).data} inside its row',
          );
        }
      }
    });
  }
}

class _UnexpectedCanvas extends DrawController {
  @override
  DrawState build() =>
      throw StateError('Editing an agent must not create a canvas');
}

class _Gemini extends ProvidersController {
  @override
  Future<ProvidersState> build() async => const ProvidersState(
    providers: [
      ent.Provider(
        id: 'g',
        name: 'Google GenAI',
        kind: ProviderKind.googleGenAI,
        baseUrl: '',
        keyRef: 'k',
      ),
    ],
    models: [
      ent.Model(
        id: 'flash',
        providerId: 'g',
        apiName: 'gemini-2.5-flash-image',
        displayName: 'Gemini 2.5 Flash Image',
        caps: ent.ModelCapabilities(
          imageGen: true,
          imageEndpoint: ImageEndpoint.chat,
          imageParamStyle: ImageParamStyle.imageConfig,
          imageAspectRatios: ['1:1', '16:9'],
        ),
      ),
    ],
  );
}
