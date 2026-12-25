# Convert

Convert changes units and currencies. It is under **Tools**; you can move it
onto the main bar in
[Settings → Navigation bar](../settings/index.md#navigation-bar).

- **Units**: pick a **Category** (length, mass, temperature, data, and more),
  then the units to convert between. From and To stay side by side when both
  unit symbols fit; at narrow widths or larger text they stack above and
  below Swap, so each symbol shows whole.
- **The result**: the converted figure keeps its number on one line, drawn
  smaller only when it is wider than the card; the currency code or unit may
  move to the next line. With no amount, Units keeps the card
  about the size a result has, with the unit (“nm =”) and “—” where the
  figure goes; a result whose unit moves to the next line makes the card
  taller.
  Figures and Copy follow your device region's decimal separator, not the app
  language, without grouping digits. The exchange-rate line uses the same
  separator; history labels use it too and group thousands.
  **Refresh exchange rate** fetches a new reference rate; while it or
  history loads, a screen reader hears **Loading…** instead of stale figures.
- **Currency**: pick two currencies. Search by code, symbol, country or currency
  name in English or Chinese.
  Pin/unpin actions keep favorites in a stable **Pinned** section shared by
  From and To, without selecting or closing the picker. Pins are saved with
  Convert preferences and included in app-settings backups. The unfiltered
  A–Z section excludes pins; search includes the entire catalog. Rows show
  currency names and regions. Flags identify unambiguous issuers, not
  a representative usage territory.
  Convert lists currencies with the flag of their country or region;
  Bitcoin (BTC), Bitcoin Cash (BCH) and Litecoin (LTC), shown with their
  official marks; and five currencies that several countries or territories
  share, each shown with its own regional mark: the West and Central African
  CFA francs (XOF, XAF), the East Caribbean dollar (XCD), the CFP franc
  (XPF) and the Caribbean guilder (XCG) of Curaçao and Sint Maarten. The
  other codes the rate sources list are left out: other digital assets such
  as Cardano (ADA), Ether (ETH) and XRP, the precious metals (XAU, XAG,
  XPT, XPD), the IMF's special drawing rights (XDR), the COMESA dollar (CMD)
  and the old Netherlands Antillean guilder (ANG). If From or To was one of
  them, it goes back to the currency Convert starts with (USD for From, EUR
  for To), and a pin of one is removed.
  A currency no longer in use that the rate sources still list says so in
  place of its region: the Croatian kuna (HRK) reads “Withdrawn in 2023,
  replaced by EUR”, and the old Sierra Leonean leone (SLL) and the Bulgarian
  lev (BGN) say so too, each with the year it was withdrawn and the currency
  that replaced it. They keep their flags, and you can still find them and
  convert with them. The old Zimbabwean dollar (ZWL) is not listed either:
  the one source still listing it quotes it at the rate of the ZiG (ZWG)
  that replaced it, though 2,498.7242 ZWL made one ZiG, so its conversions
  would be about 2,500 times too large.
  **Rate history** offers only the week, month or
  year windows covered by Frankfurter v2 for that pair; missing history is
  shown as unavailable rather than filled from a different source.
  The chart's dashed lines sit on round rates, three to five of them, each
  labeled with its rate (0.90, 0.91, 0.92, 0.93, 0.94; or 150, 155, 160;
  or, in steps of 2.5, 297.5, 300.0, 302.5, 305.0, 307.5), each the same
  step above the one under it; a rate that stays the same all the time,
  such as a currency pegged to another, gets one line at that rate
  (3.6725). Point at or touch the line to read a day's exact rate.
  Every date is shown whole under its own data point: with larger text the
  plot narrows to make room for the first and last. Dates read month/day; on
  **Last year**, when the chart spans two calendar years, the first date
  carries its year
  (11/25/25), so the two ends, often the same day a year apart, never read
  the same. When seven dates would crowd each other, as a month's do on
  narrow phones, the chart shows
  four: the first, two between and the last. When even four would, it shows
  the first and the last, and when even those two would, as with very large
  text on the narrowest phones, only the last. With large text the row of
  dates grows taller where needed, so in the default fonts no date is cut at
  the card's edge. With rate labels of ten digits or more at large app and
  system text on narrow phones the chart has no room left, and a font chosen
  in Settings may draw digits lower: there a date can still be cut.
  From/To stay side by side only when both fields fit whole. At narrow widths
  or larger text they stack instead, keeping the complete currency codes and
  identities.

The currency list is built into Buddy (168 codes), so the picker is complete
offline and from the first launch; Buddy doesn't fetch currency lists from the
rate sources.
Frankfurter v2 supplies primary spot rates, followed only by ExchangeRate-API
when v2 cannot quote the pair or fails.
Every result shows its source and reference date. Previously cached pairs
remain usable offline; fetching a new pair needs the network.
Offline, a pair's last rate stays under the error and **Retry**, and a new
amount is converted with it at once; only **Retry**, **Refresh exchange rate**
or another currency asks the network again. Some listed currencies
have no direct pair in these feeds; Buddy says the sources don't quote that pair,
not that your connection failed. Lagged history remains visible with its actual
**As of** date, including weekends and holidays. Chart windows end at that
latest observation, rather than showing an empty window after a delayed feed.
Rates are daily reference rates, not live trading quotes or the rate your bank
will charge. Currency names and country-search aliases use Unicode CLDR 47
([Unicode-3.0 license](https://www.unicode.org/license.txt)); source-specific
codes add their own translated names.

The final **Sources** footer has underlined links to the providers
actually displayed, deduplicated. History adds Frankfurter only while its chart
is open with data. ExchangeRate-API rates
retain the exact **Rates By Exchange Rate API** credit. The reference **As of**
date stays beside the result; history's actual end date stays near the chart.
Links open in your browser. Same-currency and local unit conversions have no
remote rate source.
