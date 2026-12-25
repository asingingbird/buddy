import 'dart:async';

import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/call/call_screen.dart';
import 'package:buddy/features/call/call_settings.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'r2_d_call_support.dart';
import 'support/l10n_host.dart';

/// XC-36 line 15 (owner, 2026-11-07, A): Call's Reply, Grammar-check and
/// Pronunciation model rows read Model · Provider, as Providers & models and
/// the model picker name a model, with on-device models under On-device.
Future<void> _configure(CallHarness h) async {
  final repo = h.container.read(providerRepoProvider);
  await repo.ensureLocalProvider();
  for (final (id, name) in [('openai', 'OpenAI'), ('anthropic', 'Anthropic')]) {
    await repo.upsertProvider(
      ent.Provider(
        id: id,
        name: name,
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://api.$id.com',
        keyRef: '$id.key',
      ),
    );
  }
  await repo.upsertModel(
    const ent.Model(
      id: 'gpt41',
      providerId: 'openai',
      apiName: 'gpt-4.1',
      displayName: 'GPT-4.1',
    ),
  );
  await repo.upsertModel(
    const ent.Model(
      id: 'haiku',
      providerId: 'anthropic',
      apiName: 'claude-haiku-4-5',
      displayName: 'Claude Haiku 4.5',
    ),
  );
  await repo.upsertModel(
    const ent.Model(
      id: 'omni',
      providerId: ent.kLocalProviderId,
      apiName: 'qwen2.5-omni',
      displayName: 'Qwen2.5 Omni',
      caps: ent.ModelCapabilities(audioIn: true),
    ),
  );
  h.container.invalidate(providersControllerProvider);
  await h.container.read(providersControllerProvider.future);
  await h.container.read(callReplyModelRefProvider.notifier).set(null);
  await h.container
      .read(callGrammarModelRefProvider.notifier)
      .set('anthropic/haiku');
  await h.container
      .read(callPronModelRefProvider.notifier)
      .set('${ent.kLocalProviderId}/omni');
  h.container.read(chatControllerProvider.notifier).setModel('openai/gpt41');
}

void main() {
  for (final locale in [const Locale('en'), const Locale('zh')]) {
    testWidgets('Call model rows read Model · Provider ($locale)', (
      tester,
    ) async {
      final h = CallHarness();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        var disposed = false;
        await tester.runAsync(() async {
          unawaited(h.dispose().whenComplete(() => disposed = true));
          await pumpEventQueue();
        });
        for (var attempt = 0; attempt < 100 && !disposed; attempt++) {
          await tester.pump();
          await tester.runAsync(pumpEventQueue);
        }
        expect(disposed, isTrue, reason: 'Call resources must be released');
      });
      await tester.runAsync(() => _configure(h));
      await tester.binding.setSurfaceSize(const Size(600, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        l10nProviderHost(
          h.container,
          const CallScreen(),
          locale: locale,
          scaffold: true,
        ),
      );
      await tester.pump(const Duration(milliseconds: 500));
      final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
      await tester.tap(find.text(l10n.chatOptions));
      await tester.pump(const Duration(milliseconds: 800));

      expect(
        find.text(l10n.callFollowChatModelWith('GPT-4.1 · OpenAI')),
        findsOneWidget,
      );
      expect(find.text('Claude Haiku 4.5 · Anthropic'), findsOneWidget);
      expect(
        find.text('Qwen2.5 Omni · ${l10n.settingsVoiceOnDevice}'),
        findsOneWidget,
      );
    });
  }

  // REG-228 (owner, 2026-11-08, B): the rows' values are subtitles with no
  // line limit, so a long Model · Provider wraps instead of being cut.
  testWidgets('REG-228 at OS text 2.0 on a 390 dp phone Call\'s model rows '
      'read in full', (tester) async {
    final h = CallHarness();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      var disposed = false;
      await tester.runAsync(() async {
        unawaited(h.dispose().whenComplete(() => disposed = true));
        await pumpEventQueue();
      });
      for (var attempt = 0; attempt < 100 && !disposed; attempt++) {
        await tester.pump();
        await tester.runAsync(pumpEventQueue);
      }
      expect(disposed, isTrue, reason: 'Call resources must be released');
    });
    await tester.runAsync(() => _configure(h));
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      l10nProviderHost(h.container, const CallScreen(), scaffold: true),
    );
    await tester.pump(const Duration(milliseconds: 500));
    final l10n = AppLocalizations.of(tester.element(find.byType(CallScreen)));
    await tester.tap(find.text(l10n.chatOptions));
    await tester.pump(const Duration(milliseconds: 800));

    for (final value in [
      l10n.callFollowChatModelWith('GPT-4.1 · OpenAI'),
      'Claude Haiku 4.5 · Anthropic',
      'Qwen2.5 Omni · ${l10n.settingsVoiceOnDevice}',
    ]) {
      final text = find.text(value, skipOffstage: false);
      await tester.ensureVisible(text);
      await tester.pump();
      expect(
        tester.renderObject<RenderParagraph>(text).didExceedMaxLines,
        isFalse,
        reason: value,
      );
    }
  });
}
