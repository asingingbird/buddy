import 'dart:async';

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/chat/chat_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/voice/voice_status_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 't2_chat_widgets_test.dart' show RecordingVoice;

class _SavedChat extends ChatController {
  @override
  String get currentSessionId => 'saved';
  @override
  ChatState build() => const ChatState(
    modelRef: 'p/m',
    messages: [
      ChatMessage(
        id: 'reply',
        role: Role.assistant,
        text: 'Saved answer',
        modelRef: 'p/m',
      ),
    ],
  );
}

class _LoadingProviders extends ProvidersController {
  final ready = Completer<ProvidersState>();
  @override
  Future<ProvidersState> build() => ready.future;
}

/// A reply the user stopped, saved with the model that wrote it.
class _StoppedChat extends ChatController {
  @override
  String get currentSessionId => 'saved';
  @override
  ChatState build() => const ChatState(
    modelRef: 'p/m',
    messages: [
      ChatMessage(
        id: 'reply',
        role: Role.assistant,
        text: 'Stopped answer',
        modelRef: 'p/earlier',
        incomplete: true,
      ),
    ],
  );
}

/// Replies a provider error and the context limit cut off, both incomplete.
class _FailedChat extends ChatController {
  @override
  String get currentSessionId => 'saved';
  @override
  ChatState build() => const ChatState(
    modelRef: 'p/m',
    messages: [
      ChatMessage(
        id: 'failed',
        role: Role.assistant,
        text: 'Half an answer',
        modelRef: 'p/earlier',
        incomplete: true,
        error: 'Connection reset by peer',
      ),
      ChatMessage(
        id: 'overflow',
        role: Role.assistant,
        text: '',
        modelRef: 'p/earlier',
        incomplete: true,
        error: chatContextOverflowMarker,
      ),
    ],
  );
}

class _Providers extends ProvidersController {
  @override
  Future<ProvidersState> build() async => ProvidersState(
    models: const [
      ent.Model(
        id: 'm',
        providerId: 'p',
        apiName: 'model',
        displayName: 'Configured model',
      ),
      ent.Model(
        id: 'earlier',
        providerId: 'p',
        apiName: 'earlier',
        displayName: 'Earlier model',
      ),
    ],
  );
}

double _contrast(Color a, Color b) {
  final x = a.computeLuminance();
  final y = b.computeLuminance();
  return x > y ? (x + .05) / (y + .05) : (y + .05) / (x + .05);
}

void main() {
  for (final exists in [true, false]) {
    testWidgets('saved reply caption resolves catalog loading exists=$exists', (
      tester,
    ) async {
      final db = AppDatabase(NativeDatabase.memory());
      final providers = _LoadingProviders();
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(() => providers),
          chatControllerProvider.overrideWith(_SavedChat.new),
          voiceStatusProvider.overrideWith(RecordingVoice.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        await db.customSelect('SELECT 1').get();
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen()),
        );
        await db.customSelect('SELECT 1').get();
      });
      await tester.pump();
      expect(find.text('Saved answer'), findsOneWidget);
      expect(find.text('Removed model'), findsNothing);
      final messages = container.read(chatControllerProvider).messages;
      providers.ready.complete(
        ProvidersState(
          models: exists
              ? const [
                  ent.Model(
                    id: 'm',
                    providerId: 'p',
                    apiName: 'model',
                    displayName: 'Configured model',
                  ),
                ]
              : const [],
        ),
      );
      await tester.runAsync(
        () => container.read(providersControllerProvider.future),
      );
      await tester.pump();
      await tester.pump();
      expect(container.read(chatControllerProvider).messages, same(messages));
      expect(
        find.text('Removed model'),
        exists ? findsNothing : findsOneWidget,
      );
      // The selected model bar also uses the name; the saved assistant bubble
      // must gain its own caption without needing a message mutation.
      expect(
        find.text('Configured model'),
        exists ? findsNWidgets(2) : findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  // XC-45.3: the model name under a reply and "Stopped" are secondary text on
  // the page, and reach 4.5:1 there in both themes.
  for (final dark in [false, true]) {
    testWidgets('XC-45.3 a reply\'s model name and Stopped reach 4.5:1 on the '
        'page (${dark ? 'dark' : 'light'})', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(_Providers.new),
          chatControllerProvider.overrideWith(_StoppedChat.new),
          voiceStatusProvider.overrideWith(RecordingVoice.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      final theme = dark ? AppTheme.dark() : AppTheme.light();
      await tester.runAsync(() async {
        await db.customSelect('SELECT 1').get();
        await container.read(providersControllerProvider.future);
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen(), theme: theme),
        );
        await db.customSelect('SELECT 1').get();
      });
      await tester.pump();
      await tester.pump();
      final l10n = lookupAppLocalizations(const Locale('en'));
      final scaffold = tester.widget<Scaffold>(
        find
            .ancestor(
              of: find.text('Earlier model'),
              matching: find.byType(Scaffold),
            )
            .first,
      );
      final page = scaffold.backgroundColor ?? theme.scaffoldBackgroundColor;
      for (final text in ['Earlier model', l10n.chatStopped]) {
        final ink = tester
            .renderObject<RenderParagraph>(find.text(text))
            .text
            .style!
            .color!;
        expect(
          _contrast(ink, page),
          greaterThanOrEqualTo(4.5),
          reason: '"$text" on the page',
        );
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final (name, chat, stopped) in [
    ('a reply the user stopped shows Stopped', _StoppedChat.new, true),
    (
      'replies that failed with an error show no Stopped',
      _FailedChat.new,
      false,
    ),
  ]) {
    testWidgets(name, (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      final container = ProviderContainer(
        overrides: [
          appDatabaseProvider.overrideWithValue(db),
          providersControllerProvider.overrideWith(_Providers.new),
          chatControllerProvider.overrideWith(chat),
          voiceStatusProvider.overrideWith(RecordingVoice.new),
        ],
      );
      addTearDown(() async {
        container.dispose();
        await tester.runAsync(db.close);
      });
      await tester.runAsync(() async {
        await db.customSelect('SELECT 1').get();
        await container.read(providersControllerProvider.future);
        await tester.pumpWidget(
          l10nProviderHost(container, const ChatScreen()),
        );
        await db.customSelect('SELECT 1').get();
      });
      await tester.pump();
      await tester.pump();
      final l10n = lookupAppLocalizations(const Locale('en'));
      expect(find.text('Earlier model'), findsWidgets);
      expect(
        find.text(l10n.chatStopped),
        stopped ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
