import '../../l10n/app_localizations.dart';
import '../../services/convert/currency_metadata.dart';

/// Catalog names and territories. CurrencyIdentity draws the flag or mark.
class CurrencyInfo {
  const CurrencyInfo(this.code, this.flag, this.country);
  final String code;
  final String flag;
  final String country;
  static final _countrySeparator = RegExp(r',\s*|、');

  List<String> get currencyNames {
    final names = currencyMetadata[code];
    return names == null ? [code, code] : [names[0], names[1]];
  }

  List<String> searchTerms(AppLocalizations l10n) => [
    code,
    ...currencyNames,
    ...switch (code) {
      'USD' => [r'$', r'US$'],
      'AUD' => [r'$', r'A$'],
      'CAD' => [r'$', r'C$'],
      'NZD' => [r'$', r'NZ$'],
      'HKD' => [r'$', r'HK$'],
      'SGD' => [r'$', r'S$'],
      'TWD' => [r'$', r'NT$'],
      'ARS' || 'CLP' || 'COP' || 'MXN' => [r'$'],
      'BRL' => [r'R$'],
      'EUR' => ['€'],
      'GBP' => ['£'],
      'CNY' || 'CNH' => ['¥', '￥'],
      'JPY' => ['¥', '￥'],
      'INR' => ['₹'],
      'KRW' => ['₩'],
      'RUB' => ['₽'],
      'VND' => ['₫'],
      'THB' => ['฿'],
      'PHP' => ['₱'],
      'TRY' => ['₺'],
      'ILS' => ['₪'],
      'UAH' => ['₴'],
      'NGN' => ['₦'],
      'KZT' => ['₸'],
      'BDT' => ['৳'],
      'LAK' => ['₭'],
      'MNT' => ['₮'],
      'CRC' => ['₡'],
      'PYG' => ['₲'],
      'GHS' => ['₵'],
      'KHR' => ['៛'],
      'IRR' => ['﷼'],
      'IDR' => ['Rp'],
      'MYR' => ['RM'],
      'ZAR' => ['R'],
      'CHF' => ['Fr'],
      'SEK' || 'NOK' || 'DKK' || 'ISK' => ['kr'],
      'BTC' => ['bitcoin', '₿', '比特币'],
      'BCH' => ['bitcoin cash', '比特币现金'],
      'LTC' => ['litecoin', '莱特币'],
      _ => const <String>[],
    },
    // Score each territory separately: matching across a long joined list
    // could make "China" find USD using letters from unrelated countries.
    for (final countries in [
      country,
      nameLocal(l10n),
      ...?currencyMetadata[code]?.sublist(2, 4),
    ])
      ...countries.split(_countrySeparator),
    // CLDR uses formal names; retain the shorter names people already search.
    ...switch (code) {
      'AUD' => ['澳元'],
      'CAD' => ['加元'],
      'CNY' => ['renminbi'],
      'GBP' => ['sterling'],
      'IDR' => ['印尼盾'],
      'MOP' => ['澳门元'],
      _ => const <String>[],
    },
    if (chinaCurrencies.contains(code)) ...['China', '中国'],
  ];

  /// The picker row's second line, read with the row by a screen reader:
  /// where the currency is used ([nameLocal]), or, for a withdrawn one, when
  /// it stopped and what replaced it. Search keeps reading the territories.
  String subtitle(AppLocalizations l10n) {
    final withdrawal = withdrawnCurrencies[code];
    return withdrawal == null
        ? nameLocal(l10n)
        : l10n.convertCurrencyWithdrawn(
            '${withdrawal.year}',
            withdrawal.successor,
          );
  }

  /// The country/region name in the app language, e.g. "日本" for JPY in zh.
  String nameLocal(AppLocalizations l10n) {
    final metadata = currencyMetadata[code];
    // The marks' currencies have no territory of their own: a digital
    // asset, or a currency several countries or territories share.
    final identityRegion = switch (code) {
      _ when markedCurrencies.contains(code) =>
        l10n.convertCurrencyIdentityDigital,
      'XAF' => l10n.convertCurrencyIdentityXaf,
      'XOF' => l10n.convertCurrencyIdentityXof,
      'XCD' => l10n.convertCurrencyIdentityXcd,
      'XPF' => l10n.convertCurrencyIdentityXpf,
      _ => null,
    };
    if (identityRegion != null) return identityRegion;
    return switch (code.toLowerCase()) {
      'aed' => l10n.convertCurrencyName_aed,
      'ars' => l10n.convertCurrencyName_ars,
      'aud' => l10n.convertCurrencyName_aud,
      'brl' => l10n.convertCurrencyName_brl,
      'cad' => l10n.convertCurrencyName_cad,
      'chf' => l10n.convertCurrencyName_chf,
      'clp' => l10n.convertCurrencyName_clp,
      'cny' => l10n.convertCurrencyName_cny,
      'cop' => l10n.convertCurrencyName_cop,
      'czk' => l10n.convertCurrencyName_czk,
      'dkk' => l10n.convertCurrencyName_dkk,
      'egp' => l10n.convertCurrencyName_egp,
      'eur' => l10n.convertCurrencyName_eur,
      'gbp' => l10n.convertCurrencyName_gbp,
      'hkd' => l10n.convertCurrencyName_hkd,
      'huf' => l10n.convertCurrencyName_huf,
      'idr' => l10n.convertCurrencyName_idr,
      'ils' => l10n.convertCurrencyName_ils,
      'inr' => l10n.convertCurrencyName_inr,
      'jpy' => l10n.convertCurrencyName_jpy,
      'krw' => l10n.convertCurrencyName_krw,
      'mop' => l10n.convertCurrencyName_mop,
      'mxn' => l10n.convertCurrencyName_mxn,
      'myr' => l10n.convertCurrencyName_myr,
      'ngn' => l10n.convertCurrencyName_ngn,
      'nok' => l10n.convertCurrencyName_nok,
      'nzd' => l10n.convertCurrencyName_nzd,
      'php' => l10n.convertCurrencyName_php,
      'pkr' => l10n.convertCurrencyName_pkr,
      'pln' => l10n.convertCurrencyName_pln,
      'rub' => l10n.convertCurrencyName_rub,
      'sar' => l10n.convertCurrencyName_sar,
      'sek' => l10n.convertCurrencyName_sek,
      'sgd' => l10n.convertCurrencyName_sgd,
      'thb' => l10n.convertCurrencyName_thb,
      'try' => l10n.convertCurrencyName_try,
      'twd' => l10n.convertCurrencyName_twd,
      'usd' => l10n.convertCurrencyName_usd,
      'vnd' => l10n.convertCurrencyName_vnd,
      'zar' => l10n.convertCurrencyName_zar,
      _ =>
        metadata == null
            ? country
            : metadata[l10n.localeName.startsWith('zh') ? 3 : 2],
    };
  }
}

/// The currencies Convert draws with their official mark, as they have no
/// flag: Bitcoin, Bitcoin Cash and Litecoin (`CurrencyMarkPainter`).
const Set<String> markedCurrencies = {'BTC', 'BCH', 'LTC'};

/// Currencies in daily use that several countries or territories share, so
/// no one flag is theirs: the West and Central African CFA francs, the East
/// Caribbean dollar, the CFP franc and the Caribbean guilder of Curaçao and
/// Sint Maarten. Convert lists them with a regional mark of Buddy's own
/// (`CurrencyMarkPainter`), the one exception to [convertListsCurrency]'s
/// rule (owner, 2026-11-26, Everyday currencies B).
const Set<String> regionalCurrencies = {'XOF', 'XAF', 'XCD', 'XPF', 'XCG'};

/// Whether [flag] is the flag of a country or region: not empty, and not
/// 🇿🇿, the placeholder of an unknown region.
bool isRegionFlag(String flag) => flag.isNotEmpty && flag != '🇿🇿';

/// Whether Convert lists [code], and so finds, keeps and converts with it:
/// only a currency it draws with the flag of its country or region (the
/// built-in list's issuer flag) or one of the [markedCurrencies] (owner,
/// 2026-11-26: "in convert currency, let's remove those without a flag or
/// official marker, like ADA / ANG / etc."), and the [regionalCurrencies],
/// the one exception. Every other code goes: the other digital assets the
/// rate sources list (ADA, ETH, XRP...), the metals, the SDR, ANG, CMD,
/// and ZWL, which the built-in list leaves out as its quoted rate is
/// wrong. A saved From, To or pin of one is read as none.
bool convertListsCurrency(String code) =>
    markedCurrencies.contains(code) ||
    regionalCurrencies.contains(code) ||
    isRegionFlag(currencyMetadata[code]?[4] ?? '');

/// Convert's currency list, built in: no source refreshes it (owner,
/// 2026-11-26, Currency list refresh B), as under [convertListsCurrency]
/// the rate sources could add no currency it lacks.
final Map<String, CurrencyInfo> currencyInfo = {
  for (final entry in currencyMetadata.entries)
    entry.key: CurrencyInfo(entry.key, entry.value[4], entry.value[2]),
  ...const {
    'AED': CurrencyInfo('AED', '🇦🇪', 'United Arab Emirates'),
    'ARS': CurrencyInfo('ARS', '🇦🇷', 'Argentina'),
    'AUD': CurrencyInfo('AUD', '🇦🇺', 'Australia'),
    'BRL': CurrencyInfo('BRL', '🇧🇷', 'Brazil'),
    'CAD': CurrencyInfo('CAD', '🇨🇦', 'Canada'),
    'CHF': CurrencyInfo('CHF', '🇨🇭', 'Switzerland'),
    'CLP': CurrencyInfo('CLP', '🇨🇱', 'Chile'),
    'CNY': CurrencyInfo('CNY', '🇨🇳', 'China'),
    'COP': CurrencyInfo('COP', '🇨🇴', 'Colombia'),
    'CZK': CurrencyInfo('CZK', '🇨🇿', 'Czechia'),
    'DKK': CurrencyInfo('DKK', '🇩🇰', 'Denmark'),
    'EGP': CurrencyInfo('EGP', '🇪🇬', 'Egypt'),
    'EUR': CurrencyInfo('EUR', '🇪🇺', 'Eurozone'),
    'GBP': CurrencyInfo('GBP', '🇬🇧', 'United Kingdom'),
    'HKD': CurrencyInfo('HKD', '🇭🇰', 'Hong Kong, China'),
    'HUF': CurrencyInfo('HUF', '🇭🇺', 'Hungary'),
    'IDR': CurrencyInfo('IDR', '🇮🇩', 'Indonesia'),
    'ILS': CurrencyInfo('ILS', '🇮🇱', 'Israel'),
    'INR': CurrencyInfo('INR', '🇮🇳', 'India'),
    'JPY': CurrencyInfo('JPY', '🇯🇵', 'Japan'),
    'KRW': CurrencyInfo('KRW', '🇰🇷', 'South Korea'),
    'MOP': CurrencyInfo('MOP', '🇲🇴', 'Macao, China'),
    'MXN': CurrencyInfo('MXN', '🇲🇽', 'Mexico'),
    'MYR': CurrencyInfo('MYR', '🇲🇾', 'Malaysia'),
    'NGN': CurrencyInfo('NGN', '🇳🇬', 'Nigeria'),
    'NOK': CurrencyInfo('NOK', '🇳🇴', 'Norway'),
    'NZD': CurrencyInfo('NZD', '🇳🇿', 'New Zealand'),
    'PHP': CurrencyInfo('PHP', '🇵🇭', 'Philippines'),
    'PKR': CurrencyInfo('PKR', '🇵🇰', 'Pakistan'),
    'PLN': CurrencyInfo('PLN', '🇵🇱', 'Poland'),
    'RUB': CurrencyInfo('RUB', '🇷🇺', 'Russia'),
    'SAR': CurrencyInfo('SAR', '🇸🇦', 'Saudi Arabia'),
    'SEK': CurrencyInfo('SEK', '🇸🇪', 'Sweden'),
    'SGD': CurrencyInfo('SGD', '🇸🇬', 'Singapore'),
    'THB': CurrencyInfo('THB', '🇹🇭', 'Thailand'),
    'TRY': CurrencyInfo('TRY', '🇹🇷', 'Türkiye'),
    'TWD': CurrencyInfo('TWD', '🇹🇼', 'Taiwan, China'),
    'USD': CurrencyInfo('USD', '🇺🇸', 'United States'),
    'VND': CurrencyInfo('VND', '🇻🇳', 'Vietnam'),
    'ZAR': CurrencyInfo('ZAR', '🇿🇦', 'South Africa'),
  },
};

/// The currencies of China: the yuan and those of Hong Kong, Macao and
/// Taiwan. Searching "China" or "中国" finds all of them.
const Set<String> chinaCurrencies = {'CNY', 'HKD', 'MOP', 'TWD'};

/// Currencies no longer legal tender that the rate sources still list: the
/// year each stopped being legal tender and the code that replaced it. Each
/// stays in the picker and its search, keeps its flag and converts as
/// before; its row says it was withdrawn in place of its territory, as the
/// owner chose for ANG and then for BGN, HRK and SLL (2026-11-26, ANG B).
/// ANG and ZWL are not here: ANG has no flag and ZWL a wrong rate, so
/// Convert lists neither ([convertListsCurrency]).
const Map<String, ({int year, String successor})> withdrawnCurrencies = {
  // Of the rate sources, only open.er-api.com still lists BGN, HRK and SLL
  // (2026-11-26).
  // The euro replaced Bulgaria's lev on 1 January 2026; lev cash could be
  // used beside it until 31 January 2026.
  'BGN': (year: 2026, successor: 'EUR'),
  // The euro replaced Croatia's kuna on 1 January 2023; kuna cash stayed
  // legal tender beside it until 14 January 2023.
  'HRK': (year: 2023, successor: 'EUR'),
  // The new leone (SLE, 1000 old leones) came on 1 July 2022; the old notes
  // stopped being legal tender on 1 January 2024 (Bank of Sierra Leone).
  'SLL': (year: 2024, successor: 'SLE'),
};

/// Metadata for [code], or a bare fallback (no flag) for unknown codes.
CurrencyInfo currencyInfoOf(String code) =>
    currencyInfo[code] ?? CurrencyInfo(code, '', code);

/// The currencies Convert lists, by code: the built-in list, the only one.
final List<String> currenciesByName = [
  for (final code in currencyInfo.keys)
    if (convertListsCurrency(code)) code,
]..sort();
