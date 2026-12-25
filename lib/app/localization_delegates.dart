import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/widgets.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;

import '../l10n/app_localizations.dart';

/// Buddy's localization delegates: its own strings, then Material's and
/// Cupertino's from material_ui and cupertino_ui, and the widgets layer's.
///
/// Not the generated `AppLocalizations.localizationsDelegates`: Flutter
/// 3.50.1's gen-l10n still lists flutter_localizations' Material and
/// Cupertino delegates, which serve the framework's deprecated copies of
/// those libraries, so a material_ui MaterialApp given them finds no
/// Material strings in Chinese.
const List<LocalizationsDelegate<Object?>> appLocalizationsDelegates = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];
