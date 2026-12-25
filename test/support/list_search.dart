import 'package:buddy/ui/widgets/history_search_field.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens Translate's or Scribe's Search from its top bar: the field shows
/// only once it is opened there (owner, 2026-11-22, as Chat and Draw). Does
/// nothing while it shows.
Future<void> openListSearch(WidgetTester tester) async {
  if (find.byType(HistorySearchField).evaluate().isNotEmpty) return;
  await tester.tap(find.byType(HistorySearchToggle).first);
  await tester.pump();
}
