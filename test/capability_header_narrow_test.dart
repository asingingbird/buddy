import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/provider_repo.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/domain/entities/provider.dart' as ent;
import 'package:buddy/domain/llm/llm.dart';
import 'package:buddy/features/providers/capability_check_row.dart';
import 'package:buddy/features/providers/capability_levels_row.dart';
import 'package:buddy/features/providers/capability_probe_header.dart';
import 'package:buddy/features/providers/probe_progress_button.dart';
import 'package:buddy/features/providers/providers_controller.dart';
import 'package:buddy/features/providers/providers_screen.dart';
import 'package:buddy/l10n/app_localizations.dart';
import 'package:buddy/services/ocr/ocr_model_manager.dart';
import 'package:buddy/services/speech/models/speech_model_manager.dart';
import 'package:buddy/ui/app_font.dart';
import 'package:buddy/ui/theme.dart';
import 'package:drift/native.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/real_fonts.dart';

/// On a 320 px phone Add model and Edit model split "Capabil" / "ities",
/// "Document" / "s (PDF)" and "Temperatu" / "re". Built as the owner's
/// SET-49 line 11 B (2026-11-25), with their note "but should align the
/// auto detect button and the word Capabilities": where Capabilities doesn't
/// fit beside Auto-detect, Auto-detect goes on its own line under the
/// full-size heading, its button's box (and its Stop's outline) starting
/// where the heading's text does, the icon 12 px in (owner, 2026-11-27,
/// SET-51.15 B); each capability label draws a word too wide for its room
/// smaller (§7).

/// [paragraph]'s lines, top to bottom, as the text of each.
List<String> _lines(RenderParagraph paragraph) {
  final text = paragraph.text.toPlainText();
  final rows = <double, StringBuffer>{};
  for (var i = 0; i < text.length; i++) {
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: i, extentOffset: i + 1),
    );
    if (boxes.isEmpty) continue;
    final top = rows.keys.firstWhere(
      (t) => (t - boxes.first.top).abs() < 2,
      orElse: () => boxes.first.top,
    );
    (rows[top] ??= StringBuffer()).write(text[i]);
  }
  final tops = rows.keys.toList()..sort();
  return [for (final t in tops) rows[t].toString().trim()];
}

void main() {
  setUpAll(() => loadRealFonts(materialIcons: true));

  Future<AppLocalizations> openAddModel(
    WidgetTester tester,
    double width,
    Locale locale, {
    double textScale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = AppDatabase(NativeDatabase.memory());
    final repo = ProviderRepo(db);
    await repo.upsertProvider(
      const ent.Provider(
        id: 'p',
        name: 'Gateway',
        kind: ProviderKind.openAiCompatible,
        baseUrl: 'https://example.test',
        keyRef: 'key',
      ),
    );
    final c = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        providerRepoProvider.overrideWithValue(repo),
        speechCatalogProvider.overrideWith((ref) async => const []),
        ocrCatalogProvider.overrideWith((ref) async => const []),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await db.close();
    });
    await c.read(providersControllerProvider.future);
    await tester.pumpWidget(
      l10nProviderHost(
        c,
        const ProvidersScreen(),
        locale: locale,
        // Roboto, as an Android phone draws the system font.
        theme: AppTheme.light(font: const AppFont(family: 'Roboto')),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = lookupAppLocalizations(locale);
    await tester.scrollUntilVisible(
      find.text('Gateway'),
      100,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Gateway'));
    await tester.pumpAndSettle();
    final add = find.widgetWithText(TextButton, l10n.providerModel);
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();
    await tester.tap(add);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CapabilityProbeHeader));
    await tester.pumpAndSettle();
    return l10n;
  }

  for (final locale in const [Locale('en'), Locale('zh')]) {
    final lang = locale.languageCode;
    for (final width in const [320.0, 360.0, 390.0]) {
      final narrow = width == 320;
      testWidgets('${width.toInt()} px ($lang): Capabilities full size, '
          'Auto-detect ${narrow ? 'under it, lined up' : 'beside it'}', (
        tester,
      ) async {
        final l10n = await openAddModel(tester, width, locale);
        final header = find.byType(CapabilityProbeHeader);
        final heading = tester.renderObject<RenderParagraph>(
          find.descendant(
            of: header,
            matching: find.text(l10n.modelCapabilities),
          ),
        );
        expect(_lines(heading), [l10n.modelCapabilities], reason: 'one line');
        expect(
          heading.text.style?.fontSize,
          AppTheme.light().textTheme.labelLarge?.fontSize,
          reason: 'full size',
        );
        final text = tester.getRect(
          find.descendant(
            of: header,
            matching: find.text(l10n.modelCapabilities),
          ),
        );
        final icon = tester.getRect(
          find.descendant(of: header, matching: find.byType(Icon)),
        );
        final button = tester.getRect(
          find.descendant(of: header, matching: find.byType(TextButton)),
        );
        if (narrow) {
          expect(
            button.top,
            greaterThanOrEqualTo(text.bottom),
            reason: 'under',
          );
          // The owner's note, as SET-51.15 B reads it: Auto-detect's box
          // lines up with Capabilities, its icon 12 px in.
          expect(button.left, moreOrLessEquals(text.left, epsilon: 0.5));
          expect(icon.left, moreOrLessEquals(text.left + 12, epsilon: 0.5));
          // Taps in its padding, before the icon, reach it.
          final hit = tester.hitTestOnBinding(
            Offset(button.left + 4, button.center.dy),
          );
          final target = tester.renderObject(
            find.descendant(of: header, matching: find.byType(TextButton)),
          );
          expect(hit.path.any((e) => e.target == target), isTrue);
        } else {
          expect(
            icon.center.dy,
            moreOrLessEquals(text.center.dy, epsilon: 2),
            reason: 'beside',
          );
          expect(icon.left, greaterThan(text.right));
        }
      });
    }

    for (final scale in const [1.0, 2.0]) {
      testWidgets('320 px ($lang, text ×$scale): no capability label splits a '
          'word', (tester) async {
        final l10n = await openAddModel(tester, 320, locale, textScale: scale);
        final labels = [
          ...tester
              .widgetList<CapabilityCheckRow>(find.byType(CapabilityCheckRow))
              .map((r) => r.label),
          ...tester
              .widgetList<CapabilityLevelsRow>(find.byType(CapabilityLevelsRow))
              .map((r) => r.label),
        ];
        expect(labels, contains(l10n.modelCapTemperature));
        expect(labels, contains(l10n.modelCapDocs));
        for (final label in labels) {
          final paragraph = tester.renderObject<RenderParagraph>(
            find.text(label).first,
          );
          final lines = _lines(paragraph);
          if (lang == 'en') {
            expect(lines.join(' '), label, reason: '"$label" splits: $lines');
          }
        }
      });
    }
  }

  testWidgets('Auto-detect and its Stop put their icon at the same place', (
    tester,
  ) async {
    Future<double> iconLeft({required bool probing}) async {
      await tester.pumpWidget(
        l10nHost(
          Align(
            alignment: Alignment.topLeft,
            child: ProbeProgressButton(
              label: 'Auto-detect',
              onPressed: () {},
              onStop: probing ? () {} : null,
              percent: probing ? 42 : null,
            ),
          ),
        ),
      );
      return tester.getRect(find.byType(Icon)).left;
    }

    final idle = await iconLeft(probing: false);
    final stop = await iconLeft(probing: true);
    expect(stop, idle);
    expect(idle, 12, reason: "a TextButton.icon's start padding");
  });
}
