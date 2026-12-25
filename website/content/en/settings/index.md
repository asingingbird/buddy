# Settings

Everything in **Settings**, and what each page is for.

On a Mac, **Buddy → Settings…** in the menu bar or ++cmd+comma++ opens
Settings, as its button on the bar does; while a page or dialog covers the bar,
it does nothing.

| Page | What it's for |
| --- | --- |
| **General** | Title model, message input, app language, theme, font, model downloads and text size |
| **Notifications** | Recent errors and warnings |
| **Providers & models** | API keys, plus on-device voice and OCR models: see [Providers and models](../providers.md) |
| **Voice & speech** | Voice input and read-aloud: see [Voice and speech](voice.md) |
| **Agents** | Saved instructions for Chat, Draw and Free talk: see [Agents](../tools/agents.md) |
| **Skills** | The skill library, know-how you turn on in a chat or in Draw, or add to an agent: see [Agents → Skills and the Workshop](../tools/agents.md#skills-and-the-workshop) |
| **MCP servers** | Online services that give your chats and agents tools to use, such as looking up documentation or working with your apps and files online: see [MCP servers](mcp-servers.md) |
| **Web access** | The search engines Web access uses in Chat, the Workshop and Call's Free talk: see [Web access](web-search.md) |
| **Network** | A proxy that every connection Buddy makes goes through: see [Network](#network) |
| **Navigation bar** | Which tools appear on the bar |
| **Backup & restore** | Save or restore encrypted data: see [Backup and restore](backup.md) |
| **About** | Version, Check for updates, help, privacy policy, support, open-source licenses and Delete all data |

The [Workshop](../tools/workshop.md), where a helper builds agents with you,
is a tool of its own (under **Tools** until you add it to the bar), not a
Settings page.

## General

- **Title model**: the text model for automatic titles. A small, inexpensive
  model works best. Clear it to use each session's own model; Draw needs a
  Title model and reminds you once per new canvas when none is set.
- **Message input**: set **Enter key** to **Send message** or **New line**, and
  choose one **Modifier key** (Ctrl, Shift or Alt; Shift by default). On desktop,
  that modifier with Enter does the opposite of Enter alone. The card lists the
  actual shortcuts. On a phone Enter adds a line by default and you tap Send;
  modifier shortcuts depend on the platform and connected keyboard. The
  connected-keyboard qualifier is softly highlighted when it applies. While
  an input method is composing, Enter still confirms the text rather than sending.
- **App language**: English, Chinese, or **System default**.
- **Theme**: **System** follows your device appearance (the default); **Light**
  and **Dark** keep Buddy in that appearance. Call keeps its dark canvas.
- **Font**: the font for all app text, chosen from the fonts installed on
  your device. Tap the row to open the list: **System default** (Buddy's
  usual look) comes first, then the fonts that can show Buddy's language,
  A to Z, each name shown in its own font: in English the fonts with Latin
  letters, in Chinese the fonts with Chinese letters. On Android the list has
  the font families the system names, not their other names (such as arial
  for sans-serif). Where no other font can show Buddy's language (on many
  Android phones in Chinese, whose Chinese fonts have no name to pick), a line
  under **System default** says so. Type to search by name.
  Emoji, symbol and icon fonts aren't listed. Chinese in an English Buddy
  still shows, in the system's Chinese font where yours has none. Code and
  Japanese text keep their own fonts. If you switch App language to one your
  font can't show, or Buddy opens in such a language because your device's
  language changed, Buddy goes back to **System default** and a notice says so;
  in **Notifications**, tap **Settings → General** in it to choose another. If
  the
  chosen font isn't on this device (you uninstalled it, or restored a backup
  from another device), Buddy uses the system default and the row says so;
  installing it again brings it back when you return to Buddy or open the
  list (if it can't show Buddy's language, Buddy goes back to **System
  default** and a notice says so, as above). If it still shows in another
  font, restart Buddy.
- **Text size**: one setting for all app text, including messages, menus and
  input fields. Icons and the tool names inside navigation and launcher buttons
  keep their fixed size. Your system text scaling still applies. Drag the
  slider, or tap **A−** (Smaller text) or **A+** (Larger text) at the end of
  the line under it to change the size by 0.1 at a time, from 10 to 20. The
  default base text size is 14 logical pixels; **Reset to default** restores
  it.
- **Model downloads**: where on-device models download from. **Automatic** picks
  the faster mirror.

App language, Download from and Theme show the current value in a dropdown
pill. Tap the pill to choose; Automatic's download explanation appears below
the row while it is selected.
Every setting here applies as soon as you change it. If one can't be saved, it
goes back to what Buddy has stored and the message *"Could not save the
setting."* appears; it stays in **Notifications**.
With a keyboard, each switch takes one Tab stop. Opening a settings menu from the
keyboard and closing or choosing from it returns focus to its button, so the next
Tab advances to the next setting; a tap or click leaves no focus mark on the pill.
Screen readers announce each setting's name and current value once, as a button
(for example, Theme, System), the Message input **Modifier key** included;
sliders use real values and units (for example, Text size, 14 pixels), not a
percentage of their range.


Buddy bundles English and Simplified Chinese for its iOS/macOS permission
descriptions and macOS menu bar, and Chinese launcher descriptions on Linux.
These native surfaces follow the operating system's preferred language, not
**App language**. System permission buttons are translated by the OS.
Native file-picker filter names follow **App language**, including Images, Documents, Markdown, Text, Buddy backup and Buddy agent or skill. Chinese macOS menus use 复制 and 智能复制/粘贴; both Linux launchers use 使用自备 API 密钥的 AI 助手.

Chat, Call, Workshop and Scribe use the Title model when set, falling back to
their own model otherwise (Call keeps its existing text-capable fallback).
Draw only names sessions automatically when a Title model is set. To use your
own name instead, choose **Rename** on the row in history (on the note's header
in Scribe); a name you give is never replaced by a generated one.

## Network { #network }

**Network** sets a proxy for Buddy; it's off until you turn it on. With **Use
a proxy** on, every connection Buddy makes goes through the proxy: to your
providers and speech services, search engines and MCP servers, the pages and
pictures Buddy reads, weather, currency rates, the dictionary and its word
recordings, and model downloads.

- **Type**: **HTTP** or **SOCKS5**. Either way, the proxy looks up the names
  of the sites Buddy connects to, and https stays encrypted from Buddy to the
  site. Through an HTTP proxy, an http:// address is requested from the proxy
  as an ordinary proxy request, and https:// through a tunnel (CONNECT), as
  browsers do.
- **Host** and **Port**: the proxy's address, such as 127.0.0.1 and 7890 for
  a proxy app on this device. Enter only the host name or IP address, without
  http:// or a port.
- **Username** and **Password**: only if your proxy asks for them. The
  password is kept in your device's secure key store, as API keys are. An
  HTTP proxy's password can't be empty, contain a semicolon or start or end
  with a space: Buddy sends it with every http:// request in a form that
  can't carry those. A SOCKS5 proxy takes any password.
- **Connect directly to**: hosts that skip the proxy, separated by commas or
  lines: a host name (example.com, that host only), its subdomains
  (*.example.com), an IP address or a range (10.0.0.0/8). A range matches
  addresses written as numbers: Buddy doesn't look a name up to compare it.
  This device's own addresses (localhost, 127.0.0.1, ::1) and servers on
  your local network (such as 192.168.1.10, 10.0.0.5 or a name ending in
  .local) always connect directly, so servers on this device and your
  network keep working, and what Buddy sends them never goes to a proxy.

Turning **Use a proxy** on saves what you typed; it stays off, and says under
each field what's missing or wrong, until **Host** and **Port** are filled in
and every field is valid. Turning it off keeps the fields. To change them later, edit them and tap **Save**; leaving the page with
changes unsaved asks first. A change closes the connections already open, so
nothing keeps going the old way: a reply that is still arriving stops, as if
the network dropped.

**Test proxy** checks the fields as typed, before you save them: Buddy
connects through the proxy to example.com and says how long it took to answer,
or what went wrong. It contacts example.com only when you tap it.

Some proxies, often a company's, inspect https: they answer for every site
with a security certificate of their own. Where this device doesn't trust
that certificate, every https connection through the proxy fails, and Test
proxy says so: *"The proxy works, but example.com's security certificate
isn't trusted on this device. The proxy may inspect https: use another
proxy, or have it pass Buddy's connections through."*

If Buddy can't reach the proxy, the request fails with an error that names it
(*"Can't reach the proxy at 127.0.0.1:7890."*) instead of going around it; so
do a proxy that refuses your username or password and one that can't connect
onward. A proxy that accepts the connection but doesn't answer most often has
the wrong type or port, such as SOCKS5 chosen with an HTTP proxy's port: the
error then says to check them. What the system does for Buddy doesn't go through the proxy: links you
open in your browser, the system's file and photo pickers, sharing and app
store updates use the system's own network settings.

On an iPhone, iPad or Mac, a proxy on another device of your network needs
Local Network access: allow it when Buddy asks, or later in the iPhone's
Settings → Privacy & Security → Local Network (on a Mac, System Settings →
Privacy & Security → Local Network). Without it, every request fails with
*"Can't reach the proxy at…"*.

Backups include the proxy with the other settings, and its password only when
the backup includes those settings and **API keys**. Restoring a backup asks before it changes
this device's proxy, in the same review as a provider's new address: see
[Backup and restore](backup.md). A restored proxy takes effect when the
restore finishes; if this device can't reach it, every request fails with an
error that names it. Settings → Network needs no network: open it and turn the
proxy off. With the proxy off, a phone or tablet connects directly. On a
computer, Buddy goes through the proxy the `http_proxy` and `https_proxy`
environment variables name, if they name one, except when it reads pages and
pictures, which always connect directly. This device's own addresses and
servers on your local network connect directly then too, whatever `no_proxy`
lists.

## Navigation bar { #navigation-bar }

Choose which tools appear on the bar and in what order. Tap **+** to add a tool
and **−** to take it off. **+** is disabled for a tool the bar has no room for
(a longer name needs more room, more so with large text); remove another tool
first. At very large text a phone's bar may have room only for Chat, Tools and
Settings; then every **+** is disabled and the other tools stay under **Tools**.
A tool on your bar that has no room shows under **Tools** and is listed
first on this page, with **−**.
Unselected tools remain under **Tools**. Chat and Settings always stay on the bar.
Each change is saved at once; if one can't be saved, the bar goes back to what
Buddy has stored and *"Could not save the setting."* appears; it stays in
**Notifications**.
At iOS's larger accessibility text sizes, a short side rail keeps Chat, Tools
and Settings in three equal squares when their full-size squares do not fit.
Only a name wider than its square is drawn smaller; other names keep the chosen
OS size. The rail may become narrower. This preview follows the same layout.
A tool opened from Tools while it isn't on the bar opens as a page over Tools,
which Back, its back arrow and (on iOS) a left-edge swipe slide away; other tab
roots return to Chat, and pushed pages, drawers and dropdowns close first.
Adding a tool to the bar while its page is open makes that page its tab; taking
a tool off the bar closes its tab, so Tools then opens it as a page.
Switching tabs or leaving a tool's page keeps its ongoing work; Call retains
its separate pause-on-hide behavior.

## Notifications

Most errors and warnings from anywhere in Buddy are saved here until you clear
them; a few about what you just did, such as a dropped file Buddy can't use,
only show their pop-up.
**Clear all**, at the top of the list beside its count, dismisses them. While
any alert is saved, the **Notifications** row in Settings shows how many
(“3 alerts”), and the Settings button on the bottom bar or side rail shows a
red dot, on every tab; a screen reader hears “Settings, 3 alerts”. Both go
once every alert is cleared: reading an alert doesn't remove the dot, and it
is red for warnings too. Each
alert shows its level (**Voice input** instead, for the missing voice-input
model), how long ago it was raised, **Copy** and **Clear** (✕), then
its full message, which you can select. Where the message names its fix, such
as **Settings → Web access** or “Download a free on-device model”, that phrase
is underlined: tap it to open that page. Call's **Options → Models** opens
Call with its options on the Models tab, to choose a reply model: its tab when
Call is on the navigation bar, otherwise its page over Tools. If you opened
Notifications over another page, the pages under it close first, one by one,
as Back closes them: a page with unsaved changes, or a backup or restore still
running, asks first, and if you stay on it, Call doesn't open.
Saved notices retain the language in which they were raised as a historical
diagnostic record. Switching app language does not translate old notices, so
you may see entries in more than one language; new notices use the current language.
Tapping the pop-up of an alert saved here opens Notifications and closes the
pop-up; tapping the message of any other pop-up does nothing. Swipe a pop-up
up with a finger or pen to dismiss it; an Undo pop-up swiped away completes
its removal. Where an alert's full message would take more than two lines in
its pop-up, the pop-up can show a shorter version of it; the full message is kept
here. On an Undo pop-up, Undo and Dismiss (✕) sit beside a message that fits
on one line and move to a row under it when the message wraps, at any window
or text size.
Pop-up messages appear below the complete top bar, including its model row or
tabs, so those controls remain usable while a message is shown. Where the room
between the bar and the keyboard is too short for a pop-up's first line and its
buttons, the pop-up rises over the bar; on a phone on its side with the keyboard
open at large text, Dismiss (with Undo, on an Undo pop-up) moves to a row of
its own under the message, which scrolls above it.
Only one pop-up shows at a time. A new message, even the same one again (for
example tapping Read twice quickly), replaces the current pop-up at once and
starts its own eight seconds; the notification center keeps its entries as
before. A newer pop-up also closes an Undo pop-up, which then completes its
removal.
Timestamps use relative time for less than seven days, then YYYY-MM-DD dates,
matching History and Saved words. Hover over a timestamp for its full date and time.

## Undo a saved-list removal { #undo }

Removing a saved item offers **Undo** in the shared eight-second pop-up. This
includes saved words, Translate text/images, Scribe notes, agents and skills, MCP servers,
providers/models/tags, search engines' API keys, Weather cities and country cards,
recent-place pins, currency pins, notifications (also **Clear all**), Workshop
sessions and pins, installed or unused speech/OCR packages and partial
downloads.
The row disappears and its work stops immediately. Undo restores its saved data
and position, but does not restart canceled work. Storage, keys and unshared
files are deleted only when the pop-up closes without Undo. The removal always
happens: the pop-up closes after its eight seconds even while Buddy is
minimized or hidden; on a phone or tablet, leaving Buddy (Home, another app,
the lock screen) completes it at once, so Undo is gone when you come back; and
quitting on a computer completes it first, without asking. Only if Buddy is
ended unexpectedly before then (a crash or a force quit) does the item return
on restart. **Delete all data** is a separate confirmed wipe, not an Undo
action.
The pop-up names what happened: **Removed**, **Unpinned**, **Partial download
discarded**, or **Item deleted** for deletions. Clearing notifications shows the
actual count, such as **1 notification cleared** or **2 notifications cleared**.
Removal confirmations explain the same Undo window. If a delayed removal fails,
the item returns and the error names the action that could not be completed.
Re-adding an item cancels its pending removal. Removing it again gives the new
removal its own Undo; the older pop-up cannot delete the re-added item.

## About

About lists, in order, **Application**, **Help**, **Privacy & support** and
**Your data**.

- **Version**: which Buddy you're running.
- **Check for updates**, under **Version**, asks whether a newer Buddy is
  out: see [Check for updates](#check-for-updates) below.
- **Open-source licenses** lists third-party notices.
- **Help & user guide**, under **Help**, opens this guide in your browser.
- **Privacy policy** opens the privacy policy. For bugs or questions, use
  [GitHub Issues](https://github.com/asingingbird/buddy/issues) (see
  [Support](../support.md)); builds that set a support email also show
  **Contact support**.
- Whatever Buddy's language, **Help & user guide** and **Privacy policy**
  open the English pages; choose 简体中文 in the language menu at the top of
  the page for the Chinese ones.
- **Delete all data**, under **Your data**, removes active app data after confirmation. A non-dismissible progress dialog blocks navigation during deletion; old in-flight saves cannot repopulate cleared data. Buddy reloads a fresh app scope when the wipe finishes.
  The blocking dialog shows a spinner above **Deleting all data…**, with the same screen-reader activity name and no cancel action.
  While deletion runs, orderly quit is refused and pop-up actions are hidden.
  Files opened from outside Buddy wait and are preserved through the reload.

Pre-upgrade recovery copies may still contain items you later delete. Buddy keeps each copy for 7 days after its upgrade succeeds, then removes it on the next successful database open; Delete all data removes them immediately.

### Check for updates { #check-for-updates }

**Check for updates** asks only the place you got Buddy from, and only when
you tap it: Buddy never checks by itself (see [Privacy](../privacy.md)).

- **Google Play, the Microsoft Store or Flathub** keep Buddy up to date
  themselves. The row says so, asks nothing, and opens Buddy's page there:
  in Google Play, the Microsoft Store, or your software center.
- **The App Store**: the row asks the App Store of your account's country or
  region, the store you got Buddy from (so the request names that country),
  then says **Buddy is up to date** or **Version 1.2.0 is available**, and
  **Open the App Store** opens Buddy's page there, where it updates.
- **A download from this website** (Android, Mac, or the Linux
  `.flatpak`) **or the apt repository**: the row asks this website. When a
  newer version is out, **Download version 1.2.0** opens its download in your
  browser, to install as you installed Buddy, and **Release notes** shows what
  changed. On Android it first asks which APK to download: the release has
  one for each kind of processor, the one best for your device is marked
  **Best for this device**, and those it can't run are grayed out; tap one to
  download it. An APK Android won't install over the Buddy you have
  installed, such as the 32-bit one where you have the 64-bit one, is grayed
  out too and says **Can't replace this install**.
  If the release lists none, or none your device can run, it opens the
  release page instead, to pick a file there. The `.flatpak` also
  shows the command that
  installs the downloaded file, named for its version, in the folder you
  saved it to (`flatpak install --user io.github.asingingbird.buddy-1.2.0.flatpak`). The
  `.deb` updates in your software center or
  with `sudo apt update && sudo apt install --only-upgrade buddy`, which
  updates only Buddy, shown to copy with its **Copy** button.

The row says **Checking…** while it asks, with a spinning **Stop** at its
end: tap it to stop asking. Buddy itself downloads and
installs nothing. If the check fails, a notice says why, such as
*"Couldn't check for updates: Network error. Check your connection."* with no
connection, and stays in **Notifications**; tap the row to try again.
