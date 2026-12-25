import 'package:buddy/data/db/database.dart' show AppDatabase;
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm_enums.dart';
import 'package:buddy/features/agents/workshop/workshop_screen.dart';
import 'package:buddy/features/chat/chat_controller.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/ui/widgets/app_picker_sheet.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/returning_user_db.dart';
import 'support/tooltip_finder.dart';

/// Owner, 2026-11-17: "rename \"attach a chat or call session\" to \"attach
/// a session\"": the Workshop's + panel tile reads Attach a session… / 附加会话…
/// (its tooltip and spoken name) and the sheet it opens Attach a session /
/// 附加会话, in place of Attach a chat or Draw session / 附加对话或画图; the
/// sheet's tabs still say which kinds it lists.

/// Lets the sheet's route finish and its lists load.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
}

void main() {
  late AppDatabase db;
  late ProviderContainer c;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    await markWorkshopIntroSeen(db);
    c = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p1',
        name: 'OpenAI',
        kind: ProviderKind.openai,
        baseUrl: 'https://api.openai.com',
        keyRef: 'k1',
      ),
    );
    await repo.upsertModel(
      const ent.Model(
        id: 'm1',
        providerId: 'p1',
        apiName: 'gpt-4.1',
        displayName: 'GPT-4.1',
        caps: ent.ModelCapabilities(tools: true),
      ),
    );
    await c.read(providersControllerProvider.future);
    c.read(chatControllerProvider.notifier).setModel('p1/m1');
  });

  tearDown(() async {
    c.dispose();
    await db.close();
  });

  for (final (locale, item, title, oldItem, oldTitle) in const [
    (
      Locale('en'),
      'Attach a session…',
      'Attach a session',
      'Attach a chat or Draw session…',
      'Attach a chat or Draw session',
    ),
    (Locale('zh'), '附加会话…', '附加会话', '附加对话或画图…', '附加对话或画图'),
  ]) {
    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      testWidgets('the + panel reads "$item" and its sheet "$title" '
          '(${locale.languageCode}, ${size.width.toInt()}×'
          '${size.height.toInt()})', (tester) async {
        final l10n = lookupAppLocalizations(locale);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          l10nProviderHost(c, const WorkshopScreen(), locale: locale),
        );
        await _settle(tester);
        await tester.tap(findTooltip(l10n.chatAddAttachment));
        await _settle(tester);

        // The tile: its tooltip and its spoken name.
        final tile = findTooltip(item);
        expect(tile, findsOneWidget);
        expect(find.bySemanticsLabel(item), findsOneWidget);
        expect(findTooltip(oldItem), findsNothing);
        expect(find.bySemanticsLabel(oldItem), findsNothing);

        // The sheet's title.
        await tester.tap(tile);
        await _settle(tester);
        expect(
          find.descendant(
            of: find.byType(AppPickerHeader),
            matching: find.text(title),
          ),
          findsOneWidget,
        );
        expect(find.text(oldTitle), findsNothing);
        // The tabs still name what it lists.
        expect(
          find.widgetWithText(Tab, l10n.workshopAttachTabChats),
          findsOneWidget,
        );
        expect(
          find.widgetWithText(Tab, l10n.workshopAttachTabDraw),
          findsOneWidget,
        );
        semantics.dispose();
      });
    }
  }
}
