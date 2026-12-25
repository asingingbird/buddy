# Weather

Weather is under **Tools**; you can move it onto the main bar in
[Settings → Navigation bar](../settings/index.md#navigation-bar).

Type a city name and tap **Get weather**, the filled round button beside the
field, or add your favorites with **Add city**.
Buddy never reads your device's location. Each city shows the current
conditions, an hourly and daily forecast, and air quality.

Saved cities are grouped by country. A card's pencil (**Edit cities in
France** on France's card) opens **Edit France**, where you drag a city to
reorder it, pin it, remove it or add one; pinned cities come first in their
card, each marked with a small pin in its corner. The **Recently used** card's
pencil (**Edit recently used**) does the same for the places you've viewed:
pinned places come first and are never removed by that card's size cap.
Removing or unpinning shows **Undo**.
The city page scrolls when it doesn't fit, such as on a phone on its side or
at the largest text, and so do an error and the loading line, so the message,
**Retry**, **Add city** and every saved city can be reached. City names and
country names wrap between words instead of being cut, here and in the edit
sheets, and so does the place's whole name at the top of its report, country
included. A long reading on a detail card, such as **130 · Unhealthy
(sensitive)** for air quality on a phone, takes a second line rather than
being cut.
For an unresolved custom city, choose its correct match once to save coordinates.
Custom country-card labels can be in your own language. Fetches show progress
only and are canceled by a new request; leaving Weather doesn't cancel one.

Tap the **Air quality** card in the weather report to choose **WAQI** and add a
free token: select **Get a free token**, then paste it into the token field.
WAQI supplies the nearest station's reading; Buddy does not name the station.
Otherwise, Buddy shows Open-Meteo's computed estimate, labeled **Estimate**.
After you save a different source or a new WAQI token, the **Air quality**
card shows a spinning circle until the new reading arrives, and a screen
reader reads **Loading…**; if the weather can't be loaded, the card shows
**—** under the error and **Retry**.
If the token or the source can't be saved, the sheet stays open with your
token, so you can save again, and *"Could not save the setting."* appears; it
stays in **Notifications**. Weather keeps the token and source saved before.
The detail cards come in pairs: **Humidity** and **Pressure**, **UV index**
and **Wind**, **Visibility** and **Cloud cover**, **Dew point** and
**Air quality**, **Sunrise** and **Sunset**. Under the current reading,
**UV index** shows today's maximum and **Wind** today's strongest gust.
**Pressure** is the pressure reduced to sea level, as weather reports give
it, also for a city high in the mountains.
**Visibility** reads in km or mi, and in meters or feet when it is very
short, as in thick fog; **Cloud cover** shows how much of the sky is cloud,
such as 75%. Each day's low and high stay on one line at every text size.

Buddy remembers your °C/°F choice. Each report is fetched in both °C and °F,
so changing units shows Open-Meteo's own figures in the other unit without
fetching again, and the request never says which unit you use. If one unit
can't be loaded, the report shows in the other, with a line saying so and
**Retry**. If your choice can't be saved, the report stays in the unit it
was in and *"Could not save the setting."* appears; it stays in
**Notifications**. Reports can be reused for 15 minutes; **Refresh** requests a fresh
report. A WAQI token is stored in your device's key store and
sent only to WAQI with the selected city's coordinates, not to an AI provider.
While refreshing, a same-sized spinner replaces the Refresh icon and prevents
duplicate taps. The previous report stays fully readable, without dimming.
A screen reader still calls the button **Refresh** and reads **Loading…** as
its state.

The final **Sources** footer follows the weather-icon legend. It
credits only the providers actually used, with underlined links and known
licenses attached: Open-Meteo (CC BY 4.0), © OpenStreetMap contributors, and
WAQI (the World Air Quality Index project). Photon and
terms links are omitted. No contribution, forecast-time or observation-time
rows are shown. Links open in your browser.
