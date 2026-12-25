import 'package:flutter/widgets.dart';

/// [padding] with the system bar under the page added to its end, for a page
/// body's list: its last row then ends as far above Android's navigation bar
/// or the iPhone's home indicator as it ends above a window's foot without
/// one (owner, 2026-11-13, AGT-40.2, recommended option).
///
/// The inset is [MediaQuery.paddingOf]'s: a keyboard over the bar takes it
/// out, and so does a `Scaffold`'s own bottom bar (the app's bottom
/// navigation bar, a page's bar of buttons), which already keeps clear of the
/// system bar, so neither adds blank space; a computer has none. On a page
/// with a bar of buttons, read it with a [context] in the `Scaffold`'s body,
/// where that bar's share is already out.
EdgeInsets withSystemBarBelow(BuildContext context, EdgeInsets padding) =>
    padding.copyWith(
      bottom: padding.bottom + MediaQuery.paddingOf(context).bottom,
    );
