import 'package:buddy/app/nav_bar_capacity.dart';
import 'package:buddy/app/nav_registry.dart';
import 'package:flutter_test/flutter_test.dart';

/// The bar's slots for [visible] (Settings among them) and [hidden] tools in
/// [maxSlots] buttons, as the shell plans them ([computeNavBarSlots]).
NavBarSlots _slots(List<String> visible, List<String> hidden, int maxSlots) =>
    computeNavBarSlots(
      reorderable: [
        for (final id in visible)
          if (id != 'settings') id,
      ],
      hasSettings: visible.contains('settings'),
      hasHiddenOverflow: hidden.isNotEmpty,
      maxSlots: maxSlots,
    );

void main() {
  test('registry has stable indices and unique ids', () {
    final ids = navRegistry.map((d) => d.id).toList();
    expect(ids.toSet().length, ids.length, reason: 'ids must be unique');
    expect(navIndexOf('chat'), 0);
    expect(navIdOfIndex(0), 'chat');
    expect(navDestinationOf('tools')!.removable, false);
    expect(navDestinationOf('settings')!.pinned, true);
  });

  test('four tools and Settings at 5 slots, with tools hidden, SHOW the '
      'overflow entry', () {
    // A bar of four tools and Settings with other tools hidden (the
    // first-run bar is chat/draw/call/settings, APP-19.1; its source line is
    // pinned in r91_docs_test).
    final hidden = ['weather', 'summarize', 'dictionary', 'convert', 'ocr'];
    final l = _slots(
      ['chat', 'draw', 'call', 'translate', 'settings'],
      hidden,
      5,
    );
    expect(l.needsOverflow, true, reason: 'hidden tools exist → Tools shows');
    // 5 max - 1 settings - 1 tools = 3 tool slots.
    expect(l.shown, ['chat', 'draw', 'call']);
    expect(l.overflowing, ['translate']);
  });

  test('Settings is never pushed into overflow even when many are visible', () {
    final l = _slots(
      ['chat', 'draw', 'call', 'translate', 'ocr', 'weather', 'settings'],
      [],
      5,
    );
    expect(l.needsOverflow, true);
    expect(l.shown.contains('settings'), false);
    expect(l.overflowing.contains('settings'), false);
    expect(l.shown.length, 3);
  });

  test('no overflow when everything fits and nothing hidden', () {
    final l = _slots(['chat', 'draw', 'settings'], [], 5);
    expect(l.needsOverflow, false);
    expect(l.shown, ['chat', 'draw']);
    expect(l.overflowing, isEmpty);
  });
}
