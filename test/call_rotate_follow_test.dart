import 'package:buddy/app/app.dart';
import 'package:buddy/app/minimum_size_gate.dart';
import 'package:buddy/app/router.dart';
import 'package:buddy/data/db/database_provider.dart';
import 'package:buddy/domain/llm/llm.dart' show Role;
import 'package:buddy/features/call/call_controller.dart';
import 'package:buddy/ui/widgets/following_list_view.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support/returning_user_db.dart';

const _latest =
    'That sounds wonderful. Which painting stayed with you most, and why do '
    'you think it did?';

/// A call with a conversation long enough to scroll in a tall window too,
/// ending in a tutor reply; it starts nothing.
class _Call extends CallController {
  @override
  CallState build() => const CallState(
    turns: [
      CallTurn(
        id: 'a1',
        role: Role.assistant,
        text: 'Hi! What would you like to talk about today?',
      ),
      CallTurn(id: 'u1', role: Role.user, text: 'My trip to the museum.'),
      CallTurn(
        id: 'a2',
        role: Role.assistant,
        text:
            'Lovely! Museums are a great topic. What kind of museum was it, '
            'and who did you go with? Tell me everything you remember.',
      ),
      CallTurn(
        id: 'u2',
        role: Role.user,
        text:
            'It was an art museum in the city centre. I went with my sister '
            'last Saturday and we stayed there the whole afternoon.',
      ),
      CallTurn(
        id: 'a3',
        role: Role.assistant,
        text:
            'A whole afternoon with your sister sounds like a lovely way to '
            'spend a Saturday. Was it busy, or did you have the rooms to '
            'yourselves?',
      ),
      CallTurn(
        id: 'u3',
        role: Role.user,
        text:
            'It was quiet in the morning but very busy after lunch, so we '
            'went to the top floor where the old paintings are.',
      ),
      CallTurn(id: 'a4', role: Role.assistant, text: _latest),
    ],
  );

  @override
  Future<void> start({String language = 'en'}) async {}
}

/// K1 (CALL-34 line 1, 2026-11-11): turning a phone on its side into
/// 568×320, or leaving a split screen into it, left Call's transcript strip
/// at the list's very end (the Hear again row, or nothing) until the next
/// reply. A window resized while the list follows takes it to the latest
/// words again; a reader who scrolled below them keeps their place.
void main() {
  // Some of these windows are below Buddy's least window, which the app now
  // covers with "Make the window larger" (owner, 2026-11-19, MINSIZE-1 A);
  // with the view off they keep testing the screens' own layout there.
  setUp(() => debugMinimumSizeGateEnabled = false);
  tearDown(() => debugMinimumSizeGateEnabled = true);
  late WidgetTester t;

  void window(Size size) {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    t.view.padding = const FakeViewPadding(top: 24);
    t.view.viewPadding = const FakeViewPadding(top: 24);
  }

  Future<void> pumpCall(WidgetTester tester, Size size) async {
    t = tester;
    window(size);
    addTearDown(tester.view.reset);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    FlutterSecureStorage.setMockInitialValues({});
    final db = await returningUserDatabase();
    addTearDown(db.close);
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        callProvider.overrideWith(_Call.new),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(container: container, child: const BuddyApp()),
    );
    await tester.pumpAndSettle();
    container.read(routerProvider).go('/call');
    await tester.pumpAndSettle();
  }

  Finder scrollable() => find
      .descendant(
        of: find.byType(FollowingListView<CallTurn>),
        matching: find.byType(Scrollable),
      )
      .first;

  ScrollPosition list() => t.state<ScrollableState>(scrollable()).position;

  /// The glyph lines of the latest words on screen, top to bottom.
  List<List<Rect>> glyphLines() {
    RenderEditable? editable;
    void visit(RenderObject o) {
      if (o is RenderEditable) {
        editable ??= o;
        return;
      }
      o.visitChildren(visit);
    }

    visit(t.renderObject(find.text(_latest)));
    final lines = <double, List<Rect>>{};
    for (final box in editable!.getBoxesForSelection(
      const TextSelection(baseOffset: 0, extentOffset: _latest.length),
    )) {
      final rect = MatrixUtils.transformRect(
        editable!.getTransformTo(null),
        box.toRect(),
      );
      lines.putIfAbsent(rect.top.roundToDouble(), () => []).add(rect);
    }
    return [for (final top in lines.keys.toList()..sort()) lines[top]!];
  }

  /// Whether the strip shows the latest words' last line whole.
  bool showsLastLine() {
    final view = t.getRect(scrollable());
    return glyphLines().last.every(
      (g) => g.top >= view.top - 0.01 && g.bottom <= view.bottom + 0.01,
    );
  }

  for (final (name, from) in const [
    ('turning a 411×914 phone on its side', Size(411, 914)),
    ('turning a 320×568 phone on its side', Size(320, 568)),
    ('leaving a 360×300 split screen', Size(360, 300)),
  ]) {
    testWidgets('K1: $name into 568×320, the strip shows the latest words\' '
        'last line', (tester) async {
      await pumpCall(tester, from);
      expect(showsLastLine(), isTrue, reason: 'before: ${glyphLines().last}');
      window(const Size(568, 320));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        showsLastLine(),
        isTrue,
        reason:
            'after: the strip ${tester.getRect(scrollable())} at '
            '${list().pixels} of ${list().maxScrollExtent}, the last line '
            '${glyphLines().last}',
      );
      expect(list().pixels, lessThan(list().maxScrollExtent));
    });
  }

  testWidgets('K1: a reader who scrolled below the latest words keeps their '
      'place when the window resizes', (tester) async {
    await pumpCall(tester, const Size(568, 320));
    expect(list().pixels, lessThan(list().maxScrollExtent));
    await tester.drag(scrollable(), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(list().pixels, list().maxScrollExtent);
    window(const Size(568, 330));
    await tester.pumpAndSettle();
    expect(list().pixels, list().maxScrollExtent);
  });
}
