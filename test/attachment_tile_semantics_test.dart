import 'dart:ui' show Tristate;

import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/agents/agent_registry.dart';
import 'package:buddy/ui/widgets/composer_shell.dart';
import 'package:drift/native.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/semantics_stops.dart';
import 'support/tooltip_finder.dart';

/// XC-45 line 28 (Android 15 emulator, TalkBack 15, a model without
/// vision): swiping through the + panel, Photo and Camera each read only
/// "This model has no image (vision) support", twice in all, with no name,
/// role or disabled state, and File had no Button role: each tile's only
/// label was its tooltip, and the reason replaced the name on a disabled
/// one. Now each tile is one stop with its name and button role, disabled
/// with the reason once after the name. The reason is in the label, not a
/// hint, which Flutter's desktop bridges drop (REG-247 line 28: Narrator,
/// Orca and VoiceOver on a Mac heard "Photo" alone). The panel is shared by
/// Chat, Draw and the Workshop.
void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final repo = c.read(providerRepoProvider);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'P',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.com',
        keyRef: 'k',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'm1',
        displayName: 'Fake Slow',
        caps: ent.ModelCapabilities(tools: true, contextWindow: 128000),
      ),
    );
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  for (final locale in const [Locale('en'), Locale('zh')]) {
    testWidgets('the + panel reads each tile\'s name and button role, Photo '
        'and Camera disabled with the no-vision reason once '
        '(${locale.languageCode})', (tester) async {
      final semantics = tester.ensureSemantics();
      final l10n = lookupAppLocalizations(locale);
      // Logical pixels throughout, so the nodes' rects match the panel's.
      tester.view.physicalSize = const Size(411, 914);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.runAsync(() async {
        await c.read(providersControllerProvider.future);
        await c.read(agentRegistryProvider.future);
      });
      await tester.pumpWidget(
        l10nProviderHost(c, const WorkshopScreen(), locale: locale),
      );
      await tester.pumpAndSettle();
      await tester.tap(findTooltip(l10n.chatAddAttachment));
      await tester.pumpAndSettle();

      // Every stop in the panel that says something, in TalkBack's order.
      final panel = tester.getRect(find.byType(ComposerAttachmentPanel));
      final tiles =
          [
            for (final node in semanticsStops(tester))
              if (_within(node, panel)) node.getSemanticsData(),
          ].where(
            (d) =>
                d.label.isNotEmpty || d.hint.isNotEmpty || d.tooltip.isNotEmpty,
          );

      expect(
        [
          for (final d in tiles)
            (
              d.label,
              d.hint,
              d.tooltip,
              d.flagsCollection.isButton,
              d.flagsCollection.isEnabled,
            ),
        ],
        [
          (
            '${l10n.chatAttachPhoto}\n${l10n.chatNoVisionSupport}',
            '',
            '',
            true,
            Tristate.isFalse,
          ),
          (
            '${l10n.chatAttachCamera}\n${l10n.chatNoVisionSupport}',
            '',
            '',
            true,
            Tristate.isFalse,
          ),
          (l10n.chatAttachFile, '', '', true, Tristate.isTrue),
          // Owner request 28: any saved chat or Draw session, every target.
          (l10n.workshopAttachSession, '', '', true, Tristate.isTrue),
        ],
      );
      semantics.dispose();
    });
  }
}

/// Whether [node]'s rect on the screen lies inside [area].
bool _within(SemanticsNode node, Rect area) {
  var rect = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) rect = MatrixUtils.transformRect(transform, rect);
  }
  return area.inflate(0.5).contains(rect.topLeft) &&
      area.inflate(0.5).contains(rect.bottomRight);
}
