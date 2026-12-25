import 'package:buddy/data/attachments/attachment_store.dart';
import 'package:buddy/data/attachments/attachment_store_provider.dart';
import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/image/image.dart';
import 'package:buddy/features/draw/draw_controller.dart';
import 'package:buddy/features/draw/draw_lightbox.dart';
import 'package:buddy/l10n/app_localizations_en.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

import 'support/l10n_host.dart';
import 'support/tooltip_finder.dart';

final _en = AppLocalizationsEn();

/// Every picture is a small grey square.
class _Store extends AttachmentStore {
  _Store(super.db);

  @override
  Future<Uint8List?> bytesOf(String id) async =>
      Uint8List.fromList(img.encodePng(img.Image(width: 40, height: 40)));
}

DrawCandidate _picture(String id, int index) =>
    DrawCandidate(fileId: id, mime: 'image/png', index: index);

DrawAttempt _card(List<DrawCandidate> candidates, {bool generating = true}) =>
    DrawAttempt(
      id: 'card',
      request: const ImageRequest(modelRef: 'p/m', prompt: 'Hills', n: 2),
      candidates: candidates,
      generating: generating,
    );

/// Draw with one card; [arrive] brings it the pictures a fan-out model's
/// later calls make.
class _Draw extends DrawController {
  _Draw(this.opened);
  final DrawAttempt opened;

  @override
  DrawState build() => DrawState(
    draft: const DrawDraft(modelRef: 'p/m'),
    capabilities: const ImageCapabilities(maxReferences: 4),
    attempts: [opened],
  );

  void arrive(DrawAttempt card) => state = state.copyWith(attempts: [card]);
}

/// Draw's picture viewer follows its card, so pictures that arrive while
/// it is open show there too (owner, 2026-11-27, DRAW-44.1 A).
void main() {
  Future<_Draw> open(WidgetTester tester, DrawAttempt card, int index) async {
    final db = AppDatabase(NativeDatabase.memory());
    final draw = _Draw(card);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        drawControllerProvider.overrideWith(() => draw),
        attachmentStoreProvider.overrideWithValue(_Store(db)),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      container.dispose();
      await tester.runAsync(db.close);
    });
    container.read(drawControllerProvider);
    await tester.pumpWidget(
      l10nProviderHost(
        container,
        DrawLightbox(attempt: card, initialIndex: index),
      ),
    );
    await settle(tester);
    return draw;
  }

  int page(WidgetTester tester) =>
      tester.widget<PageView>(find.byType(PageView)).controller!.page!.round();

  testWidgets('a picture arriving while the viewer is open shows: "1 / 2", '
      'Next, the picture shown staying in place', (tester) async {
    final draw = await open(tester, _card([_picture('a', 0)]), 0);
    expect(find.text('1 / 2'), findsNothing);
    expect(findTooltip(_en.actionNext), findsNothing);

    draw.arrive(_card([_picture('a', 0), _picture('b', 1)], generating: false));
    await settle(tester);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(findTooltip(_en.actionNext), findsOneWidget);
    expect(page(tester), 0);

    await tester.tap(findTooltip(_en.actionNext));
    await settle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(page(tester), 1);
    expect(findTooltip(_en.actionPrevious), findsOneWidget);
  });

  testWidgets('a picture arriving ahead of the one shown keeps that one in '
      'view', (tester) async {
    final draw = await open(tester, _card([_picture('b', 1)]), 0);
    draw.arrive(_card([_picture('a', 0), _picture('b', 1)], generating: false));
    await settle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
    expect(page(tester), 1);
    expect(findTooltip(_en.actionPrevious), findsOneWidget);
    expect(findTooltip(_en.actionNext), findsNothing);
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}
