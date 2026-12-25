import 'package:flutter/foundation.dart';

import 'tokens.dart';

/// The font the app's text is drawn in: [family] for all text (null: the
/// platform's own typography), with the system Chinese fonts after it, so
/// Chinese in an English UI still shows.
@immutable
class AppFont {
  const AppFont({this.family});

  static const system = AppFont();

  final String? family;

  /// The fonts tried, in order, for a letter [family] lacks: the system CJK
  /// list, behind a Linux desktop's Latin fonts there
  /// ([AppTypography.systemFallback]).
  List<String> get fallback => AppTypography.systemFallback;

  @override
  bool operator ==(Object other) => other is AppFont && other.family == family;

  @override
  int get hashCode => family.hashCode;
}
