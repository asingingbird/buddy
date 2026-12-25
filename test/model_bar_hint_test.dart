import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/translate/translate_screen.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/tool_app_bar_title.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 't2_chat_widgets_test.dart' show RecordingVoice;

/// A chat model that can call tools, so Chat, Translate and the Workshop can
/// all run on it.
const _chat = ent.Model(
  id: 'chat',
  providerId: 'p',
  apiName: 'fake-slow',
  displayName: 'Fake Slow',
  caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
);

/// The same model without tools: the Workshop has nothing to run on.
const _chatNoTools = ent.Model(
  id: 'chat',
  providerId: 'p',
  apiName: 'fake-slow',
  displayName: 'Fake Slow',
);

/// Draw's image model.
final _image = ent.Model(
  id: 'image',
  providerId: 'p',
  apiName: 'gpt-image-1',
  displayName: 'Fake Image',
  caps: ent.ModelCapabilities.infer('gpt-image-1'),
);

class _Providers extends ProvidersController {
  _Providers(this.models);
  final List<ent.Model> models;
  @override
  Future<ProvidersState> build() async => ProvidersState(models: models);
}

/// A new chat whose model is [modelRef] (null: none chosen).
class _Chat extends ChatController {
  _Chat(this.modelRef);
  final String? modelRef;
  @override
  String get currentSessionId => 'new';
  @override
  ChatState build() => ChatState(modelRef: modelRef);
  @override
  void setModel(String modelRef) => state = state.copyWith(modelRef: modelRef);
}

/// Draw with [modelRef] chosen (null: none).
class _Draw extends DrawController {
  _Draw(this.modelRef);
  final String? modelRef;
  @override
  DrawState build() => DrawState(draft: DrawDraft(modelRef: modelRef));
}

/// What a screen reader gets from the one model button on screen.
SemanticsData _modelButton(WidgetTester tester) => tester
    .getSemantics(
      find.descendant(
        of: find.byType(ScrollableModelBar),
        matching: find.byType(TextButton),
      ),
    )
    .getSemanticsData();

void main() {
  // The model button says what it does after the model's name: Select model,
  // or on Draw its picker's title, Select image model. With no model chosen
  // the name already is that text, so it is not said twice (owner,
  // 2026-11-11, XC-45.31 B).
  for (final locale in const [Locale('en'), Locale('zh')]) {
    final l10n = lookupAppLocalizations(locale);
    final lang = locale.languageCode;

    Future<void> pump(
      WidgetTester tester,
      Widget screen, {
      List<ent.Model>? models,
      String? chatModel,
      String? drawModel,
    }) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(
            () => _Providers(models ?? [_chat, _image]),
          ),
          chatControllerProvider.overrideWith(() => _Chat(chatModel)),
          drawControllerProvider.overrideWith(() => _Draw(drawModel)),
          voiceStatusProvider.overrideWith(RecordingVoice.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      tester.view.physicalSize = const Size(1000, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await container.read(providersControllerProvider.future);
        await container.read(agentRegistryProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(container, screen, locale: locale),
      );
      await tester.pumpAndSettle();
    }

    void expectNamed(
      WidgetTester tester, {
      required String label,
      required String hint,
      required bool enabled,
    }) {
      final data = _modelButton(tester);
      expect(data.label, label);
      expect(data.hint, hint);
      expect(data.flagsCollection.isButton, isTrue);
      expect(data.hasAction(SemanticsAction.tap), enabled);
    }

    group('model button hint ($lang)', () {
      testWidgets('Chat: the model, then Select model', (tester) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, const ChatScreen(), chatModel: 'p/chat');
        expectNamed(
          tester,
          label: 'Fake Slow',
          hint: l10n.modelSelect,
          enabled: true,
        );
        semantics.dispose();
      });

      testWidgets('Chat: a missing model reads Select model once', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, const ChatScreen(), chatModel: 'p/gone');
        expectNamed(tester, label: l10n.modelSelect, hint: '', enabled: true);
        semantics.dispose();
      });

      testWidgets('the Workshop: the model, then Select model', (tester) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, const WorkshopScreen());
        expectNamed(
          tester,
          label: 'Fake Slow',
          hint: l10n.modelSelect,
          enabled: true,
        );
        semantics.dispose();
      });

      testWidgets('the Workshop: no model to run on reads Select model once', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pump(
          tester,
          const WorkshopScreen(),
          models: [_chatNoTools, _image],
        );
        expectNamed(tester, label: l10n.modelSelect, hint: '', enabled: false);
        semantics.dispose();
      });

      testWidgets('Draw: the model, then Select image model', (tester) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, const DrawScreen(), drawModel: 'p/image');
        expectNamed(
          tester,
          label: 'Fake Image',
          hint: l10n.drawSelectModel,
          enabled: true,
        );
        semantics.dispose();
      });

      testWidgets('Draw: no model reads Select image model once', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, const DrawScreen());
        expectNamed(
          tester,
          label: l10n.drawSelectModel,
          hint: '',
          enabled: true,
        );
        semantics.dispose();
      });

      testWidgets('Translate: the model, then Select model', (tester) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, const TranslateScreen(), chatModel: 'p/chat');
        expectNamed(
          tester,
          label: 'Fake Slow',
          hint: l10n.modelSelect,
          enabled: true,
        );
        semantics.dispose();
      });

      testWidgets('Translate: no model reads Select model once', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pump(tester, const TranslateScreen());
        expectNamed(tester, label: l10n.modelSelect, hint: '', enabled: true);
        semantics.dispose();
      });
    });
  }
}
