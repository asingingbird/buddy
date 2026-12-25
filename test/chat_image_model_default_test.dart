import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/settings/general_settings_screen.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 't2_chat_widgets_test.dart' show RecordingVoice;

/// Draw's image model, as Providers → Browse saves it: the chat kind, with
/// image generation inferred from its name.
final _image = ent.Model(
  id: 'image',
  providerId: 'p',
  apiName: 'gpt-image-1',
  displayName: 'GPT Image 1',
  caps: ent.ModelCapabilities.infer('gpt-image-1'),
  // Draw used it last.
  lastUsedAt: 2,
);

const _chat = ent.Model(
  id: 'chat',
  providerId: 'p',
  apiName: 'fake-slow',
  displayName: 'Fake Slow',
  lastUsedAt: 1,
);

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async =>
      ProvidersState(models: [_image, _chat]);
}

/// A new chat with no model chosen yet, as on a cold start.
class _NewChat extends ChatController {
  @override
  String get currentSessionId => 'new';
  @override
  ChatState build() => const ChatState();
  @override
  void setModel(String modelRef) => state = state.copyWith(modelRef: modelRef);
}

void main() {
  test('an image model is no chat model', () {
    expect(_image.kind, ModelKind.chat);
    expect(_image.caps.imageGen, isTrue);
    expect(isChatModel(_image), isFalse);
    expect(isChatModel(_chat), isTrue);
    expect(
      isChatModel(
        const ent.Model(
          id: 's',
          providerId: 'p',
          apiName: 'nova-3',
          displayName: 'Nova 3',
          kind: ModelKind.stt,
        ),
      ),
      isFalse,
    );
  });

  testWidgets('Chat neither defaults to nor lists the image model Draw used '
      'last', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(_Providers.new),
        chatControllerProvider.overrideWith(_NewChat.new),
        voiceStatusProvider.overrideWith(RecordingVoice.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.runAsync(() async {
      await db.customSelect('SELECT 1').get();
      await tester.pumpWidget(l10nProviderHost(container, const ChatScreen()));
      await container.read(providersControllerProvider.future);
    });
    await tester.pump();
    await tester.pump();
    expect(container.read(chatControllerProvider).modelRef, 'p/chat');
    expect(find.text('Fake Slow'), findsWidgets);
    expect(find.text('GPT Image 1'), findsNothing);
    // The bar's picker offers Chat's models only.
    await tester.tap(find.text('Fake Slow').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Fake Slow'), findsWidgets);
    expect(find.textContaining('GPT Image 1'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the Title model picker leaves the image model out', (
    tester,
  ) async {
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providersControllerProvider.overrideWith(_Providers.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await tester.runAsync(db.close);
    });
    await tester.runAsync(() async {
      await db.customSelect('SELECT 1').get();
      await tester.pumpWidget(
        l10nProviderHost(container, const GeneralSettingsScreen()),
      );
      await container.read(providersControllerProvider.future);
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('Not set'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Fake Slow'), findsWidgets);
    expect(find.textContaining('GPT Image 1'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
