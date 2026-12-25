# Buddy Privacy Policy

**Last updated:** 2026-12-25

This Privacy Policy explains how asingingbird ("**asingingbird**", "**we**",
"**us**" or "**our**"), the maintainer of Buddy, handles information in
connection with the Buddy application and its related documentation and
websites (together, the "**Service**"). It should be read together with the
Apache License, Version 2.0 (`LICENSE`) and the Buddy Terms of Use
(`TERMS.md`).

Buddy is designed so that your content stays on your device and goes only to
the services used by the features you choose, including the default keyless
search engines described below. This Policy describes the Service as it
operates on the date above. If the way we handle information changes, we will
update this Policy as described in section 12.

## 1. Who is responsible

The maintainer responsible for personal information processed in connection
with the Service is:

> asingingbird
> Support & issues (public): <https://github.com/asingingbird/buddy/issues>

Please do not post personal data, API keys, backups, or other secrets in
GitHub Issues, because issues are public.

Where you configure Buddy to send information to a Third-Party Service (see
section 4), the provider of that service determines how it processes that
information and is responsible for it under its own privacy policy.

## 2. Summary

- asingingbird does not operate servers that receive the conversations, prompts,
  files, recordings or credentials you use in Buddy.
- Buddy does not include advertising, analytics, tracking or crash-reporting
  software.
- Buddy checks for a newer version only when you tap Check for updates in
  Settings → About, never by itself, and only with the source you installed
  it from.
- Your content and settings are stored on your device.
- When you use a feature that relies on a Third-Party Service, Buddy sends the
  information needed for it directly from your device to the provider you
  have chosen or the feature's documented default service, or through the
  proxy you set in Settings › Network. Credentials are used when the service
  requires them.
- You can export, back up and delete your data from within Buddy.

This summary is for convenience only; the sections below govern.

## 3. Information stored on your device

Buddy stores the following on your device in app-specific storage to provide
its features. Desktop files are accessible to programs running as your user;
they are not an operating-system isolation boundary.

| Category | Examples |
| --- | --- |
| Content | Conversations, prompts and replies, attachments, generated images, translations, saved words and call history, including retained recordings |
| Configuration | Providers, models, agents, search engines, MCP servers, preferences and navigation layout |
| Credentials | API keys and tokens you enter for Third-Party Services, and the password of a proxy you set |
| Downloaded models | On-device speech and OCR models you install; old unused models remain until you delete them |

**Credentials** use the iOS/macOS Keychain and Android Keystore-backed storage.
Windows uses a DPAPI-encrypted file in the user's application data directory.
Linux always uses a user-readable-only encrypted file, with encryption derived
from the machine ID and user account; it does not use Secret Service.
The protection depends on the security of your device and operating system.

asingingbird does not have access to information stored on your device.

The live database (`buddy.ba`, a SQLite database) and pre-upgrade copies
(`buddy.ba.v<N>.bak`) are stored in the application-support directory:
Linux uses `$XDG_DATA_HOME/io.github.asingingbird.buddy` (normally
`~/.local/share/io.github.asingingbird.buddy`); Flatpak uses
`~/.var/app/io.github.asingingbird.buddy/data/io.github.asingingbird.buddy`; Windows uses
`%APPDATA%\asingingbird\Buddy`; sandboxed macOS uses
`~/Library/Containers/io.github.asingingbird.Buddy/Data/Library/Application Support/io.github.asingingbird.Buddy`;
iOS uses the app container's `Library/Application Support`; Android uses the
app's internal files directory (`/data/user/0/io.github.asingingbird.buddy/files` for the
primary Android user). These files are not encrypted. Desktop storage
is app-specific, not isolated from other programs running as your user.

The same support folder holds `attachments/`, `call_audio/`, `speech_models/`
and `ocr_models/`. Linux credentials use `secure_store.enc`. Temporary media
and exports use private app storage; transient speech clips use an exclusive
`buddy-temp-*` directory in the per-user application cache, not shared `/tmp/buddy`.

Pictures, call recordings and files that nothing in Buddy uses any more, such
as a picture added to a message that was never sent, are not deleted at once:
at start-up Buddy moves them to `attachments/.unused/` (recordings: when a call
starts, to `call_audio/.unused/`) and deletes them there after 30 days, so the
pictures and recordings of a database that is missing or replaced for a while
come back when it is put back. Nothing moves when Buddy starts with a new,
empty database. Delete all data removes these files at once too.

On Linux, Buddy uses only `$XDG_DATA_HOME/io.github.asingingbird.buddy` for data and
`$XDG_CACHE_HOME/io.github.asingingbird.buddy` for cache (defaults: `~/.local/share` and
`~/.cache`; Flatpak uses its own XDG directories). A folder named `buddy` is
never adopted, changed or cleaned. Legacy data must be recovered through an
explicit encrypted backup exported from a compatible older build.

To restore a pre-upgrade copy manually, quit Buddy, copy the current support
folder somewhere safe, and replace `buddy.ba` with the desired
`buddy.ba.v<N>.bak` copy (keep the original `.bak`). Do not overwrite a live
database. Use a Buddy version compatible with that database; newer databases
are refused by older builds. A database-only copy does not restore credentials
or missing media. Prefer a full encrypted `.bbk` import when available.

Pre-upgrade recovery copies may still contain items you later delete. Buddy keeps each copy for 7 days after its upgrade succeeds, then removes it on the next successful database open; Delete all data removes them immediately.
Copies from older Buddy builds without a recorded creation time receive one
7-day window from their first successful open in this version. Restoring the
live database does not restart a copy's recorded window; retain its `.created`
sidecar when copying the support folder. A closed app cannot perform expiry.

## 4. Information sent to Third-Party Services

Buddy works by connecting to services that you select and configure. When you
use a feature that relies on one, Buddy transmits the information required for
that feature from your device to that provider, directly or through a proxy you
configure (see Proxy below), and not through asingingbird. asingingbird does not receive,
relay or store this information. The table below lists the services
the Service may contact; which ones it actually contacts depends on the
features you use and the providers you configure.

| Feature | Information sent | Recipient |
| --- | --- | --- |
| Chat, agents, drawing, translation, summarizing and other AI features | Your prompts, conversation context, the instructions and skills used in the conversation (an agent's and any you turn on), and any files, images or audio you attach. In drawing, also the Draw agent's prompt prefix and the skills turned on in Draw (also with no agent), with every image prompt. With MCP servers on, also the definitions of the tools you turned on for them and the output of every tool that runs (which can include private data the server holds, such as private GitHub issues). In the agent Workshop, also the agents and skills from your library that the helper reads, the names and host names of the MCP servers you added when the helper lists them (never their keys; a host name that looks like it holds a secret is shortened to its main domain), and any chat or Draw session you attach (the turns you keep checked; for a Draw session, its prompts, models, settings and the model's notes, not its pictures) | The AI provider you configured (for example OpenAI, Anthropic, Google, xAI, or any compatible endpoint you enter) |
| Get pronunciation feedback in Call | The recording of each turn and its transcript | The provider of the pronunciation model you chose |
| Play a US/UK word recording in Call | The word you tap US or UK on in pronunciation feedback | Youdao |
| Cloud speech recognition and read-aloud | Microphone audio and text to be spoken | The speech provider you configured (for example OpenAI, Deepgram or ElevenLabs) |
| Web search and page reading | Search queries; when page reading is on, a request for each page the AI asks to read | Configured search providers and built-in keyless services. Without a saved engine order, engines with usable keys are tried first. A saved order stays as you arranged it when keys change. Queries can still go to keyless Exa and Parallel on fallback. Pages are requested directly from their host website |
| Summarize a link in Scribe | A request for the page at the link you entered, whatever page reading is set to | The page's website, directly from your device; it sees your IP address |
| Load a picture shown in a reply, a result or a skill preview | A request for that picture, at the address the reply gave | The picture's website, directly from your device; it sees your IP address |
| MCP servers you turn on: the built-in Context7 (run by Upstash) and GitHub, and servers you add | The tool requests you allow, including any part of your conversation the AI puts in them; requests for the server's list of tools, made when you connect it, refresh its tools, add or change its key or review a changed tool, and for a chat, Workshop or Call Free talk message that uses it: the first such message after Buddy starts, and again once the list Buddy has is older than the server allows (24 hours if it doesn't say); with each request, the server's token and, as MCP requires, a client name and version (the name is a plain “app”, never Buddy's). The server can see your IP address and when you use Buddy, even when no tool runs | The server (Context7, GitHub or one you added), and the company that runs it |
| Weather and air quality | The city name you enter, and the coordinates of the city you pick; Photon's city search also gets Buddy's name and website in its request header, as Photon asks apps to identify themselves | Open-Meteo, Photon (OpenStreetMap) and, if you enable it, the World Air Quality Index project |
| Currency conversion | The currencies requested | Frankfurter and ExchangeRate-API (open.er-api.com) |
| Dictionary | The words you look up; when a Lookup model is set, each new word also goes to it for Forms & synonyms, and missing meanings use AI fallback; with Sentence of the day on, the first time you open Lookup each day, a request to that model for a quotation, with no word of yours in it | Youdao, Free Dictionary API and the configured Lookup model provider |
| Model downloads | A request for the model file, at an address that names Buddy's model repository | The model host (ModelScope) |
| Check for updates in Settings → About, only when you tap it | A request for the latest version of Buddy, at an address that names the app, with neither the app's name nor the version you run in its headers (Buddy compares on your device); for Buddy from the App Store, the address also names the country of your App Store account's storefront (for example, Japan), so Apple answers for the store you got Buddy from; it discloses your device's IP address. Buddy from Google Play, the Microsoft Store or Flathub sends no request: the row opens that store instead | Only the source Buddy was installed from: Buddy's website (asingingbird.github.io, hosted by GitHub Pages) for Buddy downloaded from the website or its release page or installed from its apt repository; Apple, for Buddy from the App Store |

Call tells the model the date and time in UTC, never your local time. Call's
grammar and pronunciation feedback requests name the language you get
feedback in (the app's language, English or Chinese). An Auto-detect call
names the app's language for its greeting and suggested topics.

**Proxy.** If you turn on a proxy in Settings › Network, Buddy sends every
request in the table above through it, and fails a request it can't send
that way rather than sending it directly. The proxy's operator can see the
host name of every service Buddy connects to, and when; Buddy has the proxy
look host names up, so your network's DNS server doesn't receive them. Over
https (almost every service above) what Buddy sends stays encrypted between
Buddy and the service, which sees the proxy's IP address instead of yours.
Connections to this device's own addresses, to servers on your local network
(private and link-local addresses, and names ending in .local), and to the
hosts you list under Connect directly to, don't use the proxy, so what Buddy
sends a server on your network, over plain HTTP too, never reaches it.
Links you open in your browser, the system's file and photo pickers,
sharing and app store updates use the system's own network settings, not
Buddy's proxy. **Test proxy** sends one request, through the proxy you
typed, to example.com (run by IANA), and only when you tap it.

Each request necessarily discloses your device's IP address (with a proxy,
the proxy's, while the proxy sees yours) and ordinary network metadata to the
recipient. Each recipient processes information under its own terms and
privacy policy, which asingingbird does not control. We recommend
that you review the policies of the providers you choose. Charges incurred with
a provider are between you and that provider.

Buddy sends each file you attach to the provider exactly as you chose it, and
removes nothing from it: the details a photo, video or document carries go with
it, such as where and when a photo was taken or a video recorded, with which
phone or camera, and who wrote a document and with which app. Buddy does not
remove sensitive details from what you attach; that is left to you, so check
what you attach before you send it. This applies to pictures, videos and PDFs
in Chat, the agent Workshop, a chat summary, OCR and Draw. Chat and the agent
Workshop send a JPEG, PNG or WebP photo of at most 2048 pixels and 3.75 MB as
it is; any other photo is made a JPEG of at most 2048 pixels when you attach
it, which carries none of the photo's details, such as where and when it was
taken and with which camera. On a phone, Chat and the agent Workshop take the
photo itself from the photo library or the camera, so one within those limits
goes with these details; a photo
in a format Buddy cannot read, such as HEIC, is made a JPEG of at most 2048
pixels on the device, which carries none of them. To send a photo with its
details, attach a JPEG, PNG or WebP photo of at most 2048 pixels and 3.75 MB.
A photo Buddy makes again keeps only its color profile, which says how its
colors are shown, so they look as they did.
On Android, the system photo
picker removes a photo's location first; a photo chosen with File keeps it
when it is sent as it is, within those limits. In OCR, Buddy fits only
pictures over the documented vision size limits, and sends a GIF as a PNG of
its first frame; a fitted or converted picture carries none of these details;
on a phone, OCR sends the copy the photo picker or
camera makes, not the photo's own file, which is at most 4096 pixels wide and
carries only the details that copy keeps. On-device OCR does not send the
picture.

A web page or PDF made with Share holds the photos of the turns you check as
they are stored, with the same details: Buddy removes nothing from them, so
anyone who opens the file can read where and when a photo was taken. Check
them before you share the file.

You decide which providers and MCP servers to configure, and you can remove a
provider, its credentials and its models, or an MCP server you added and its
token, at any time. The built-in MCP servers, Context7 and GitHub, stay
listed; their keys can be removed in Settings › MCP servers.

## 5. Device permissions

Buddy requests the following permissions only when you use a feature that
needs them, and you may refuse or revoke them in your device settings:

- **Microphone**: dictation, voice conversations and speaking practice.
  Speech recognition uses downloaded on-device models or your configured
  cloud provider, not the operating system's built-in speech recognizer.
- **Camera and photos**: attaching photos, OCR, image translation and saving images.
- **Notifications** (Android 13 and later): asked the first time Buddy works
  on a reply in Chat or the Workshop, or a picture in Draw or Translate, for
  the notification that keeps that work going while Buddy is in the
  background. Refusing it doesn't stop the work.
- **Local network** (iPhone, iPad and Mac): asked by the system the first
  time Buddy reaches a server or proxy you set up on your local network, such
  as Ollama or LM Studio on another computer.

Buddy does not request access to your device's location.

## 6. Backups and exports

Buddy can export selected configuration and history to a file you control.
Every new export is encrypted and requires a passphrase of at least 10 characters,
with uppercase and lowercase letters, a digit and a symbol; common passwords
are rejected. Existing BDY3 backups remain importable with their original passphrase.
Credentials are excluded unless you explicitly include them. Sharing an MCP
server as a Buddy share file (`.bs`) leaves its key or token out unless you
choose Include key; with it, anyone who gets the file can use the server as
you. Recordings and attachments are included unless the history entry is
exported as Text only.
Downloaded models, regenerable caches and notifications are excluded. The
proxy you set in Settings › Network travels with the settings, and its
password only with the credentials; restoring a backup changes this device's
proxy only if you approve it. You control the destination; asingingbird cannot
recover a lost passphrase.
Native AES-GCM is used where supported, with a compatible Dart fallback; the
encrypted format is the same either way.
Import keeps this device's provider, search and MCP server destinations by
default. Changing a destination or adding a provider or MCP server requires
separate explicit approval, including Replace imports.

Android cloud Auto Backup and device-to-device app-data extraction are disabled
in current builds. Copies made by older versions may still exist in your Google
backup; remove those using your Google account's backup controls if needed.
Use Buddy's explicit encrypted `.bbk` export to move data between devices.
Exports you save in a synced folder may be uploaded by that folder's service.

iOS excludes app-owned data and model folders from iCloud and Finder backups.
Its Keychain items are device-only, so keys do not move to another device through
OS restore; this does not promise that every Keychain backup byte is excluded.
Use an explicit encrypted `.bbk` export to transfer data, and re-enter keys unless
you explicitly exported and imported them. Older OS backups are not erased.

## 7. Diagnostics

Buddy has no in-app diagnostics recorder or automatic crash reporting.

## 8. Information asingingbird may receive

asingingbird receives personal information in connection with the Service only in the
following circumstances:

- **When you open a GitHub issue**, GitHub processes and displays what you
  submit publicly. Do not include personal data, API keys, backups, or secrets.
- **When you obtain Buddy from an app store or other distribution channel**, the
  operator of that channel may provide us with information such as download,
  purchase, refund and crash statistics, in accordance with its own terms and
  your settings with it.
- **When you pay for the Service**, our payment processor or the app store
  processes your payment details under its own terms and provides us with the
  transaction information we need to deliver and support your purchase.
- **When you visit our websites**, our hosting provider may process standard
  server logs, such as IP addresses, browser type and pages requested, for
  security and operation.

We use this information only to provide and support the Service, process
transactions, keep the Service secure, comply with legal obligations, and
establish or defend legal claims. We do not sell personal information, and we
do not share it for cross-context behavioral advertising.

## 9. Legal bases

Where the GDPR, UK GDPR or similar laws apply, we process personal information
on the following bases: to perform our contract with you (providing the
Service and support); our legitimate interests in operating, securing and
improving the Service, balanced against your rights; compliance with legal
obligations; and your consent, where we ask for it, which you may withdraw at
any time.

## 10. Retention and deletion

Information in the live database remains until deleted. Every saved-list removal,
including provider removal after confirmation, offers Undo for eight seconds.
Only after that pop-up closes without Undo are the item's stored data,
credentials and unshared media deleted. The pop-up closes after eight seconds
even while Buddy is hidden; on a phone or tablet, sending Buddy to the
background completes the removal at once, and quitting Buddy on a computer
completes it before Buddy closes. Only if Buddy crashes or is forced to quit
before then does the saved item remain, and it is available again after
restart.
Pre-upgrade recovery copies may still contain items you later delete. Buddy keeps each copy for 7 days after its upgrade succeeds, then removes it on the next successful database open; Delete all data removes them immediately.
**Settings → About → Delete all data** clears Buddy's active local data,
credentials, downloaded models and pre-upgrade copies. Exports saved elsewhere,
copies made by other applications and operating-system backups are not erased
by that action. Uninstall behavior depends on the operating system; desktop
data folders can remain and must be removed separately. Support correspondence
is kept as needed to resolve your request and meet legal obligations.

To delete information held by a Third-Party Service, contact that provider.

## 11. Your rights

Depending on where you live, you may have rights to access, correct, delete,
restrict or object to the processing of your personal information, to data
portability, and to withdraw consent. Because Buddy keeps your content on your
device, you can exercise most of these rights directly within the application.
For information held by asingingbird, open an issue at the link in section 1. You
may also lodge a complaint with your local data-protection authority.

Residents of California and other U.S. states with privacy laws: asingingbird does
not sell or share personal information as those terms are defined in such laws.

## 12. Changes to this Policy

We may update this Policy from time to time. When we do, we will revise the
"Last updated" date and make the updated Policy available within the Service or
on our website. If a change materially affects how we handle your personal
information, we will notify you before it takes effect and, where applicable
law requires, ask for your consent.

## 13. Security

We take reasonable technical and organizational measures, appropriate to the
nature of the Service, to protect the personal information we process. These
include protecting credentials with the platform-specific storage described
above and encrypting exports. No method of
storage or transmission is completely secure, and we cannot guarantee the
security of information on your device or of information you send to
Third-Party Services, which depends on those providers and on the security of
your device. If we become aware of a breach affecting personal information we
hold, we will notify you and the relevant authorities where required by law.

## 14. Children

The Service is not directed to children under 13, or under the minimum age
required in their country to consent to the processing of their personal
information, and asingingbird does not knowingly collect personal information from
them. If you believe a child has provided personal information to asingingbird,
contact us and we will delete it.

## 15. International transfers

asingingbird does not itself transfer your content between countries. Third-Party
Services you configure may process information in other countries under their
own safeguards. Where asingingbird receives personal information under section 8 and
transfers it internationally, we will use safeguards required by applicable
law.

## 16. Contact

Questions or requests about this Policy may be submitted via GitHub Issues at
<https://github.com/asingingbird/buddy/issues>. Issues are public; please do not
include personal information, API keys, backups, or secrets.
