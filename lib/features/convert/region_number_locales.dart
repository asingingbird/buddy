/// Each region (an ISO 3166 code, as a locale's country) mapped to an intl
/// locale whose separators are the ones that region writes its numbers with,
/// in Latin digits: what Convert reads and writes when the device's language
/// writes another decimal separator there (regional_amount.dart).
///
/// Derived from CLDR 48 for every region: the region's likely language there
/// (und-DE is de-DE, und-CH de-CH, und-IN hi-IN), its numbers in Latin digits
/// (de-DE-u-nu-latn writes 1.234,5), and the intl 0.20.3 locale below with
/// the same decimal and grouping separators.
final Map<String, String> regionNumberLocales = {
  for (final MapEntry(key: locale, value: regions) in _regionsWriting.entries)
    for (final region in regions.split(' ')) region: locale,
};

const _regionsWriting = {
  // 1,234.5
  'en':
      'AC AE AF AG AI AQ AS AU BB BD BH BM BQ BS BT BW BZ CA CC CK CN CP '
      'CQ CU CW CX DG DM DO EG EH ER ET FJ FK FM GB GD GG GH GI GM GS GT '
      'GU GY HK HM HN HT IE IL IM IN IO IQ IR JE JM JO JP KE KH KI KM KN '
      'KP KR KW KY LC LK LR LS MG MH ML MM MN MO MP MS MT MV MW MX MY NE '
      'NF NG NI NP NR NU NZ OM PA PE PG PH PK PN PR PS PW PY QA SA SB SD '
      'SG SH SL SO SS SV SX SY SZ TA TC TD TH TK TO TT TV TW TZ UG UM US '
      'VC VG VI VU WS YE ZM ZW',
  // 1.234,5
  'de':
      'AD AR AW AZ BA BE BI BN BO BR CF CL CO CY DE DK DZ EA EC ES FO GL '
      'GQ GR HR IC ID IS IT LA LB LU LY MA MD ME MK MR NL RO RS RW SI SM '
      'SN SR TN TR UY VA VE VN',
  // 1 234,5 with a no-break space
  'pl':
      'AL AM AO AT AX BG BV BY CR CV CZ EE FI GE GW HU KG KZ LT LV MZ NA '
      'NO PL PT RU SE SJ SK ST TJ TL TM UA UZ XK ZA',
  // 1 234,5 with a narrow no-break space
  'fr':
      'BF BJ BL CD CG CI CM DJ FR GA GF GN GP MC MF MQ MU NC PF PM RE SC '
      'TF TG WF YT',
  // 1'234.5
  'de_CH': 'CH LI',
};
