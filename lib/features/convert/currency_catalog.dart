import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'currency_info.dart';

/// The currencies the picker lists: Convert's built-in list
/// ([currenciesByName]), whole offline and from the first launch. No rate
/// source is asked for its currency list (owner, 2026-11-26, Currency list
/// refresh B): under [convertListsCurrency] none could add a currency the
/// built-in list lacks. A list an earlier run saved is a retired setting
/// (`SettingsRepo.retiredKeys`). Tests give the picker a shorter list.
class CurrencyCatalog extends Notifier<List<String>> {
  @override
  List<String> build() => currenciesByName;
}

final currencyCatalogProvider = NotifierProvider<CurrencyCatalog, List<String>>(
  CurrencyCatalog.new,
);
