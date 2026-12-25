import 'package:buddy/data/db/database.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/data/repos/repos_provider.dart';
import 'package:buddy/features/translate/translate_controller.dart';
import 'package:buddy/services/notification/notification_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Translate's cards keep their creation order and move only when the user
/// drags them; the blank card for new input stays last.
void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late TranslateController ctl;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(
      overrides: [appDatabaseProvider.overrideWithValue(db)],
    );
    ctl = container.read(translateControllerProvider.notifier);
    // Let the startup restore finish before the test sets its own cards.
    await pumpEventQueue();
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  TranslationEntry text(String id, double order) => TranslationEntry(
    id: id,
    source: 's$id',
    translation: 't$id',
    order: order,
  );

  /// The cards' ids in list order, as the screen sorts them: by position,
  /// text cards before image cards on a tie, each kind in list order.
  List<String> listed() {
    final cards =
        [
          ...[...ctl.state.entries, ...ctl.state.imageEntries].indexed,
        ]..sort((a, b) {
          final position = cardOrderOf(a.$2).compareTo(cardOrderOf(b.$2));
          return position != 0 ? position : a.$1.compareTo(b.$1);
        });
    return [
      for (final (_, card) in cards)
        switch (card) {
          TranslationEntry(:final id) => id,
          ImageEntry(:final id, :final attachmentId) =>
            attachmentId == null ? '' : id,
          _ => '',
        },
    ].where((id) => id.isNotEmpty).toList();
  }

  /// Taps Undo on the deletion toast.
  void undo() => container
      .read(notificationServiceProvider.notifier)
      .pendingToast!
      .action!
      .onPressed();

  /// Every card has its own position: none ties with another.
  void expectNoTies() {
    final positions = [
      for (final card in [...ctl.state.entries, ...ctl.state.imageEntries])
        if (cardOrderOf(card).isFinite) cardOrderOf(card),
    ];
    expect(positions.toSet(), hasLength(positions.length));
  }

  test('typing into the blank card keeps it below an image added after it '
      'was created', () {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('old', 1000),
        const TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    ctl.addImageEntry();
    final image = ctl.state.imageEntries.last;
    ctl.state = ctl.state.copyWith(
      imageEntries: [image.copyWith(attachmentId: 'att')],
    );
    expect(listed(), ['old', image.id, 'blank']);

    ctl.setSourceText('blank', 'Where is the train?');
    expect(listed(), ['old', image.id, 'blank']);
    expect(isBlankCard(ctl.state.entries.last), isFalse);
  });

  test('a card cleared of its last text returns to the bottom as the input '
      'card', () {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('old', 1000),
        const TranslationEntry(id: 'typed'),
      ],
      imageEntries: const [],
    );
    ctl.setSourceText('typed', 'Where is the airport train?');
    ctl.state = ctl.state.copyWith(
      entries: [
        for (final e in ctl.state.entries)
          e.id == 'typed' ? e.copyWith(translation: '机场列车在哪里？') : e,
      ],
    );
    ctl.addImageEntry();
    final image = ctl.state.imageEntries.last;
    ctl.state = ctl.state.copyWith(
      imageEntries: [image.copyWith(attachmentId: 'att')],
    );
    expect(listed(), ['old', 'typed', image.id]);

    // Its translation is still text, so clearing the source keeps its place.
    ctl.clearEntry('typed');
    expect(listed(), ['old', 'typed', image.id]);
    ctl.clearTranslation('typed');
    expect(listed(), ['old', image.id, 'typed']);
    expect(ctl.state.entries.last.id, 'typed');
    expect(ctl.state.entries.where(isBlankCard).map((e) => e.id), ['typed']);
  });

  test('a card cleared of its last text goes away when an input card '
      'already exists', () {
    ctl.state = ctl.state.copyWith(
      entries: [
        const TranslationEntry(id: 'a', source: 'Alpha', order: 1000),
        text('b', 2000),
        const TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    ctl.clearEntry('a');
    expect(ctl.state.entries.map((e) => e.id), ['b', 'blank']);
  });

  test('a moved card stays moved, and a new image still goes last', () {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('a', 1000),
        text('b', 2000),
        const TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    ctl.moveCard('b', beforeId: 'a');
    expect(listed(), ['b', 'a', 'blank']);

    ctl.addImageEntry();
    final image = ctl.state.imageEntries.last;
    ctl.state = ctl.state.copyWith(
      imageEntries: [image.copyWith(attachmentId: 'att')],
    );
    expect(listed(), ['b', 'a', image.id, 'blank']);

    ctl.moveCard('b', afterId: image.id);
    expect(listed(), ['a', image.id, 'b', 'blank']);
  });

  test('repeated moves into one gap keep every card in place', () {
    ctl.state = ctl.state.copyWith(
      entries: [for (var i = 0; i <= 40; i++) text('c$i', i.toDouble())],
      imageEntries: const [],
    );
    // Each move halves the gap after c0, until it has no room left and the
    // cards are spread out again.
    for (var i = 2; i <= 40; i++) {
      ctl.moveCard('c$i', afterId: 'c0', beforeId: i == 2 ? 'c1' : 'c${i - 1}');
    }
    expect(listed(), ['c0', for (var i = 40; i >= 1; i--) 'c$i']);
  });

  test('blank and emptied text cards reject every direct move', () {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('a', 1000),
        const TranslationEntry(id: 'empty', source: '  ', order: 2000),
        text('b', 3000),
        const TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    for (final id in ['blank', 'empty']) {
      ctl.moveCard(id, beforeId: 'a');
      ctl.moveCard(id, afterId: 'b');
    }
    ctl.moveCard('a', afterId: 'blank');
    expect(listed(), ['a', 'empty', 'b', 'blank']);
    expect(isBlankCard(ctl.state.entries.last), isTrue);
    expect(ctl.state.entries.map((e) => e.order), [1000, 2000, 3000, null]);
  });

  test(
    'epoch-scale repeated gap moves keep distinct persisted positions',
    () async {
      ctl.state = ctl.state.copyWith(
        entries: [
          for (var i = 0; i <= 40; i++) text('c$i', 1730000000000.0 + i),
          const TranslationEntry(id: 'blank'),
        ],
        imageEntries: const [],
      );
      for (var i = 2; i <= 40; i++) {
        ctl.moveCard(
          'c$i',
          afterId: 'c0',
          beforeId: i == 2 ? 'c1' : 'c${i - 1}',
        );
        expect(listed().take(i + 1), [
          'c0',
          for (var j = i; j >= 1; j--) 'c$j',
        ]);
        final positions = ctl.state.entries
            .where((e) => !isBlankCard(e))
            .map(cardOrderOf);
        expect(positions.toSet().length, 41);
      }
      final expected = ['c0', for (var i = 40; i >= 1; i--) 'c$i'];
      List<TranslationEntry> restored = [];
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (DateTime.now().isBefore(deadline)) {
        final raw = await container
            .read(settingsRepoProvider)
            .getString('translate.history');
        if (raw != null) {
          restored = parseTranslationHistoryJson(raw)
            ..sort((a, b) => cardOrderOf(a).compareTo(cardOrderOf(b)));
          if (restored.map((e) => e.id).join(',') == expected.join(',')) break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(restored.map((e) => e.id), expected);
      expect(restored.map(cardOrderOf).toSet().length, restored.length);
      for (var i = 1; i < restored.length; i++) {
        expect(
          cardOrderOf(restored[i - 1]),
          lessThan(cardOrderOf(restored[i])),
        );
      }
      expect(isBlankCard(ctl.state.entries.last), isTrue);
    },
  );

  test('a moved order is saved, and history saved before positions keeps '
      'its creation order', () async {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('1730000000000', 1730000000000),
        text('1730000100000', 1730000100000),
      ],
      imageEntries: const [],
    );
    ctl.moveCard('1730000100000', beforeId: '1730000000000');
    await pumpEventQueue();
    final raw = await container
        .read(settingsRepoProvider)
        .getString('translate.history');
    final restored = parseTranslationHistoryJson(raw!)
      ..sort((a, b) => cardOrderOf(a).compareTo(cardOrderOf(b)));
    expect(restored.map((e) => e.id), ['1730000100000', '1730000000000']);

    final legacy = parseTranslationHistoryJson(
      '[{"id":"1730000100000","src":"newer","tgt":"新"},'
      '{"id":"1730000000000","src":"older","tgt":"旧"}]',
    )..sort((a, b) => cardOrderOf(a).compareTo(cardOrderOf(b)));
    expect(legacy.map((e) => e.source), ['older', 'newer']);
  });

  test('a card dropped past a card hidden by Search lands right after the '
      'visible card above, or right before the one below at the top', () {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('p', 1000),
        text('q', 2000),
        text('r', 3000),
        text('s', 4000),
        const TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    // Search hides q: the screen shows p, r, s and s is dropped between p
    // and r. Clearing Search shows it where it was dropped, after p.
    ctl.moveCard('s', afterId: 'p', beforeId: 'r');
    expect(listed(), ['p', 's', 'q', 'r', 'blank']);
    expectNoTies();

    // At the top: h was moved to the top earlier, just above p, and Search
    // hides it. q dropped at the top of the visible cards lands just before
    // p, still below h.
    ctl.state = ctl.state.copyWith(
      entries: [
        text('p', 1000),
        text('q', 2000),
        text('h', 3000),
        const TranslationEntry(id: 'blank'),
      ],
    );
    ctl.moveCard('h', beforeId: 'p');
    ctl.moveCard('q', beforeId: 'p');
    expect(listed(), ['h', 'q', 'p', 'blank']);
    expectNoTies();
  });

  test('a card dropped past a card waiting for Undo lands right after the '
      'visible card above', () async {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('a', 1000),
        text('b', 2000),
        text('c', 3000),
        text('d', 4000),
        const TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    ctl.deleteEntry('b');
    ctl.moveCard('d', afterId: 'a', beforeId: 'c');
    await pumpEventQueue();
    undo();
    expect(listed(), ['a', 'd', 'b', 'c', 'blank']);
    expectNoTies();
  });

  test('renumbering during an Undo window keeps the deleted card in its '
      'place', () async {
    ctl.state = ctl.state.copyWith(
      entries: [
        text('a', 1000),
        text('b', 2000),
        text('c', 2000),
        text('d', 3000),
        text('e', 4000),
        const TranslationEntry(id: 'blank'),
      ],
      imageEntries: const [],
    );
    ctl.deleteEntry('a');
    // b and c share a position, so the gap after b has no room left and every
    // card is renumbered before e lands in it.
    ctl.moveCard('e', afterId: 'b', beforeId: 'c');
    await pumpEventQueue();
    undo();
    expect(listed(), ['a', 'b', 'e', 'c', 'd', 'blank']);
    expectNoTies();
  });
}
