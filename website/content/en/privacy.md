# Privacy

Buddy is built so that your data stays with you. This page describes what Buddy
stores, what leaves your device, and when.

## The short version

- **No Buddy account, no Buddy server.** Buddy talks directly to the services
  you choose.
- **No analytics, tracking or crash reporting.** Buddy contains no telemetry.
- **No update checks by itself.** Buddy asks for a newer version only when
  you tap **Check for updates** in Settings → About, and only where you got
  Buddy.
- **Your data is stored on your device.** Conversations, drawings, calls and
  settings are kept in a database in your user data folder.
- **Your API keys stay on your device** and are sent only to the provider they
  belong to, unless you include them in a backup or a shared MCP server file.

## What's stored on your device

| Data | Where |
| --- | --- |
| Conversations, drawings, calls, saved words, settings | A local database in your user data folder |
| API keys, MCP server tokens and a proxy's password | Your system's secure key store: the Keychain on iPhone, iPad and Mac, Keystore-backed storage on Android, and an encrypted file in your user data folder on Windows and Linux (see below) |
| Downloaded on-device models | Your user data folder |

On Linux, Buddy uses only `$XDG_DATA_HOME/io.github.asingingbird.buddy` for data and
`$XDG_CACHE_HOME/io.github.asingingbird.buddy` for cache, normally
`~/.local/share/io.github.asingingbird.buddy` and `~/.cache/io.github.asingingbird.buddy`.
Flatpak uses its own XDG directories. A folder named `buddy` is never adopted,
changed or cleaned. Recover legacy data through an explicit encrypted backup
exported from a compatible older build.

The folder also holds `attachments/`, `call_audio/`, `speech_models/`,
`ocr_models/` and the Linux key file `secure_store.enc`. Temporary speech
clips use a private `buddy-temp-*` directory
inside your per-user application cache, not shared `/tmp/buddy`.

Pictures, call recordings and files that nothing in Buddy uses any more, such
as a picture added to a message that was never sent, are not deleted at once:
when Buddy starts it moves them to `attachments/.unused/` (recordings: when a
call starts, to `call_audio/.unused/`) and deletes them there after 30 days.
If the database is missing or replaced for a while, its pictures and
recordings come back when it is put back. Buddy moves nothing when it starts
with a new, empty database. Delete all data removes these files at once too.

For other platform folders see [Platforms](install/other.md#data-location-and-removal).
To restore a pre-upgrade `buddy.ba.v<N>.bak`, quit Buddy first and copy
the whole current support folder somewhere safe. Copy the chosen `.bak` over
`buddy.ba`, retaining the original backup, then use a compatible Buddy
version. The name is only a name: the file is still a SQLite database, and
what keeps it from other users of the device is the data folder's own
permissions. Never replace an open database. A database-only copy cannot
restore missing media or credentials; a full `.bbk` import is preferable.
Older builds refuse newer databases; downgrading is not a recovery strategy.

Pre-upgrade recovery copies may still contain items you later delete. Buddy keeps each copy for 7 days after its upgrade succeeds, then removes it on the next successful database open; Delete all data removes them immediately.
Older copies without an age record get one 7-day window from their first
successful open. Preserve each `.bak.created` sidecar when copying the support
folder: restoring the live database does not reset the copy's age. A closed app
cannot run expiry.

Every saved-list removal, including provider removal after confirmation, offers
the shared eight-second **Undo**. Only after the pop-up closes without Undo are
its stored data, credentials and unshared media removed. The pop-up closes
after eight seconds even while Buddy is hidden, leaving Buddy on a phone
completes the removal at once, and quitting on a computer completes it first;
only a crash or a force quit before then leaves the item saved, so it returns
on restart.
Delete all data clears active Buddy data, models, credentials and pre-upgrade
copies, not exports elsewhere or system/synced backups. Desktop uninstallers
may leave this folder: remove it separately when uninstalling.

### API keys

On Linux, API keys are stored in a file that only your user account can read,
encrypted with a key derived from your computer's machine ID and your user
account. The encryption key itself is never written anywhere. If your hardware
changes, Buddy asks you to enter your keys again.

## What leaves your device

Buddy only connects to a service when you use a feature that needs it.

| When you… | Buddy contacts | What's sent |
| --- | --- | --- |
| Chat, Draw, Translate, Scribe, Call, or use a cloud model anywhere | The provider you chose (for example OpenAI, Anthropic, Google, xAI, or any compatible endpoint you enter) | Your message, attachments and the conversation so far, with your API key; with MCP servers on, also the definitions of the tools you turned on for them and the output of every tool that runs (which can include private data, such as private GitHub issues) |
| Use cloud voice input or read-aloud | The speech provider you chose (for example OpenAI, Deepgram or ElevenLabs) | Your recording, or the text to read |
| Get pronunciation feedback in Call | The provider of the pronunciation model you chose | The recording of each turn and its transcript |
| Play a US/UK word recording in Call | Youdao | The word you tap US or UK on in pronunciation feedback |
| Use web search in Chat, the Workshop or Call's Free talk, or get an AI answer for a rare word in Lookup (its model may search) | Configured search engines and built-in keyless services. Without a saved order, engines with usable keys are tried first. A saved order stays as you arranged it when keys change; keyless Exa and Parallel can still receive queries on fallback | The search query |
| Summarize a link in Scribe | The page's own website, directly from your device | A request for that page |
| Let the model read web pages in Chat, the Workshop or Call's Free talk | The websites the model chooses to read, directly from your device; they see your IP address, as when you open a link | A request for each page |
| Load a picture shown in a reply, a result or a skill preview | The picture's website, directly from your device; it sees your IP address | A request for that picture, at the address the reply gave |
| Use an MCP server you turn on: the built-in Context7 (run by Upstash) or GitHub, or one you added | That server, and the company that runs it; it sees your IP address and when you use Buddy, even when no tool runs | The tool requests you allow, including any part of your conversation the AI puts in them; a request for its tool list when you connect it, tap **Refresh tools**, add or change its key or **Review** a changed tool, and for a chat, Workshop or Call Free talk message that uses it: the first such message after Buddy starts, and again once the list Buddy has is older than the server allows (24 hours if it doesn't say); with each request, the server's token and, as MCP requires, a client name and version (the name is a plain “app”, never Buddy's) |
| Use an agent, skills or the Workshop | The provider you chose | Agent instructions and every skill on in the conversation (the agent's and those you turn on), with every message, in Incognito too; in Draw, the Draw agent's prompt prefix and every skill on in Draw (also with no agent), with every image prompt; the Workshop helper can read the full text of the Chat and Draw agents and the skills in your library, the names and host names of the MCP servers you added (never their keys; a host name that looks like it holds a secret is shortened to its main domain), and any chat or Draw session you attach (the turns you keep checked; for a Draw session, its prompts, models, settings and the model's notes, not its pictures) |
| Look up a word | Youdao and Free Dictionary API; your configured Lookup model; when the model searches for a rare word's AI answer, the search engines in the web search row | The word; every new word also goes to the model for Forms & synonyms, not only rare words; the model's search queries; with Sentence of the day on, the first time you open Lookup each day, a request to the model for a quotation, with no word of yours in it |
| Check the weather | Photon (OpenStreetMap) for city search; Open-Meteo for forecasts; WAQI if you add a token | The city name to Photon (with Buddy's name and website in its request header, as Photon asks apps to identify themselves), or to Open-Meteo if Photon fails or finds nothing; selected city coordinates to Open-Meteo and WAQI (with your WAQI token) |
| Convert currency | Frankfurter and ExchangeRate-API | The currency pair |
| Download an on-device model | Buddy's model mirrors (ModelScope) | A download request |
| Tap **Check for updates** in Settings → About | Only where you got Buddy: Buddy's website (asingingbird.github.io, hosted by GitHub Pages) for a download or the apt repository, or Apple for the App Store; it sees your IP address. Buddy from Google Play, the Microsoft Store or Flathub contacts nothing and opens that store instead | A request for the latest version, at an address that names the app, with neither the app's name nor the version you run in its headers (Buddy compares on your device); from the App Store, the address also names your App Store account's country, so Apple answers for the store you got Buddy from |

On-device models run entirely on your device: using them sends nothing.

Call tells the model the date and time in UTC, never your local time. Call's
grammar and pronunciation feedback requests name the language you get
feedback in (the app's language, English or Chinese). An **Auto-detect** call
names the app's language for its greeting and suggested topics.

Buddy sends each file you attach to your chosen provider exactly as you chose
it, and removes nothing from it: the details a photo, video or document carries
go with it, such as where and when a photo was taken or a video recorded, with
which phone or camera, and who wrote a document and with which app. Buddy
doesn't remove sensitive details from what you attach; that's up to you, so
check what you attach before you send it. This applies to pictures, videos and
PDFs in Chat, the Workshop, chat summaries, OCR and Draw. Chat and the Workshop
send a JPEG, PNG or WebP photo of at most 2048 px and 3.75 MB as it is; any
other photo becomes a JPEG of at most 2048 px when you attach it, without its
details, such as where and when it was taken and with which camera. On a
phone, Chat and the Workshop get the photo itself from the photo library or
the camera, so one within those limits goes with these details; a photo in a
format Buddy can't read, such as
HEIC, becomes a JPEG of at most 2048 px on the phone, without them. To send a
photo with its details, attach a JPEG, PNG or WebP photo of at most 2048 px and
3.75 MB. A photo Buddy makes again keeps only its color profile, which says
how its colors are shown, so they look as they did. On Android, the system's
photo picker removes a photo's location first; a photo you choose with **File** keeps it
when it goes as it is, within those limits.
In OCR, Buddy fits only images over the vision limits and sends a GIF as a PNG
of its first frame; a fitted or converted image goes without these details; on
a phone, OCR sends the copy the photo picker or
camera makes, not the photo's own file: at most 4096 px wide, with only the
details that copy keeps. On-device OCR sends nothing.

A web page or PDF you make with **Share** holds the photos of the turns you
check as they are stored, with the same details: Buddy removes nothing from
them, so anyone who opens the file can read where and when a photo was taken.
Check them before you share the file.

### Through a proxy { #proxy }

If you turn on a proxy in [Settings → Network](settings/index.md#network),
everything in the table above goes through it, and a request that can't go
through it fails rather than going directly. The proxy's operator can see the
name of every site and service Buddy connects to, and when. Buddy lets the
proxy look the names up, so your network's DNS server doesn't receive them.
Over https, which almost every service above uses, what Buddy sends stays
encrypted between Buddy and the service, and the service sees the proxy's IP
address instead of yours. This device's own addresses, servers on your local
network (such as 192.168.1.10 or a name ending in .local) and the hosts you
list under **Connect directly to** don't use the proxy, so what Buddy sends a
server on your network, over plain http too, never reaches the proxy. Links
you open in your browser, the system's file and photo pickers, sharing and
app store updates use your system's network settings, not Buddy's proxy. **Test proxy**
contacts example.com through the proxy you typed, only when you tap it.

### Location

Buddy never reads your device's location. Weather shows the cities you type or
save.

### Microphone and camera

The microphone is used for voice input and calls. The camera is used only when
you take a photo.
Your system asks for permission first.

### Notifications

On Android 13 and later, Buddy asks to show notifications the first time it
works on a reply in Chat or the Workshop, or a picture in Draw or Translate,
for the notification that keeps that work going while Buddy is in the
background. You can refuse; the work still goes on.

### Local network

On an iPhone, iPad or Mac, the system asks for Local Network access the first
time Buddy reaches a server or proxy you set up on your local network, such as
Ollama or LM Studio on another computer. Without it, Buddy can't reach that
server.

## Diagnostics

Buddy has no in-app diagnostics recorder or automatic crash reporting.

## Backups

Every new backup is encrypted and requires at least 10 characters, uppercase and
lowercase letters, a digit and a symbol, and must not use a common password.
Existing BDY3 backups remain importable with their original passphrase. Keys are
included only if you ask. Your proxy travels with the settings and its
password only with the keys; restoring a backup changes this device's proxy
only if you approve it. See [Backup and restore](settings/backup.md).
Native AES-GCM is used where supported, with a compatible Dart fallback; the
encrypted format is the same either way.
Import keeps this device's provider, search and MCP server destinations by
default. Changing a destination or adding a provider or MCP server requires
separate explicit approval, including Replace imports. MCP server tokens travel
only with the keys. A shared MCP server file (**Share** in Settings → MCP
servers) carries the server's key or token only if you choose **Include key**;
anyone who gets that file can use the server as you.

Android Auto Backup and device-to-device app-data transfer are disabled. Move
data using Buddy's explicit encrypted `.bbk` export. A file you save to a synced
folder may be uploaded by that folder's service.

The database uses app-support storage, not Documents. Desktop storage is not
isolated from other programs running as your user. Windows keys use a
DPAPI-encrypted file; iOS/macOS use Keychain, and Android uses Keystore-backed
storage. Speech recognition uses on-device models or your chosen cloud service,
not the operating system's built-in recognizer.

iOS excludes app-owned data and model folders from iCloud and Finder backups.
Keychain items are device-only: keys do not move to another device through OS
restore. This does not promise that every Keychain backup byte is excluded.
Transfer data with an explicit encrypted `.bbk` export, and re-enter keys unless
you explicitly exported and imported them. Older OS backups are not erased.
Files saved in synced folders can also leave through that service.

## The services you connect

The providers, speech services, search engines and MCP servers you connect
have their own privacy policies, which apply to what Buddy sends them on your
behalf. Review them before connecting a service.
