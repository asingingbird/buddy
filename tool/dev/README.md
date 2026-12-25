# Developer tools (not shipped)

## Inspecting a backup file

`inspect_backup.dart` reports what a `.bbk` backup holds, so a restore that
goes wrong can be traced to the file or to the restore:

- when and by which data version the file was made, and which sections it has;
- how many chats, drawings and calls it carries (counted, not decrypted);
- every provider: name, ID, kind, address, model count, Buddy's routing
  headers, and whether its API key is in the file;
- every secret by name (provider keys, web search keys, credential settings);
- the web search engines and how many keys each has in the file;
- settings that point at a provider or model, and whether that provider is in
  the file;
- checks: providers without a key, secrets or models without a provider, the
  header's secret count, credentials in plain-text settings.

It never prints a key value, the passphrase, a message or a chat title, and it
hides the value of any extra header that is not one of Buddy's own routing
markers. It decrypts only the settings and providers parts, into a private
temporary folder it deletes afterwards. It does not change the file or any
Buddy install.

Run it from the repository root, on any machine with Flutter (macOS, Linux or
Windows):

```sh
dart run tool/dev/inspect_backup.dart ~/Desktop/buddy-2026-11-01.bbk
```

It asks for the backup's passphrase without showing it, then needs 10-30
seconds. Add `--out report.txt` to also save the report. `make inspect-backup
FILE=<path>` and `dart run tool/run.dart inspect-backup <path>` do the same.
Exit code 1 means a wrong passphrase or a damaged file; the report says which.

The reader needs the Flutter engine, so the launcher runs
`inspect_backup_report.dart` under `flutter test` and hands it the file,
passphrase and report path in environment variables inherited by the whole
Flutter process tree (the shell, Flutter tool, test process and their children).
Running `flutter test` on that file directly fails with a hint to use the
launcher.

Ctrl+C at the passphrase prompt restores the terminal's previous echo setting
on macOS and Linux. An interrupted report run or a killed process can skip
cleanup and leave a `buddy-inspect-*` folder under the system temporary
directory. That folder can contain decrypted settings and provider data;
remove it after an interrupted run. A force-kill cannot restore terminal echo;
use `stty echo` if needed.

## Moving data from a pre-release build

Older pre-release builds used a different app ID and a database schema numbered
up to 23. The app now uses `io.github.asingingbird.buddy` and restarts the
schema at 1. Buddy carries no code for either change, so a machine with data
from an earlier build is moved once, by hand.

The data (database, models, attachments, call recordings, key file) is safe to
copy between builds only on the **same machine**: the Linux key file is tied to
the machine's hardware.

### Linux desktop (a `.deb` or `flutter run` build)

1. Quit Buddy.
2. Copy `tool/dev/move_dev_data.py` and `tool/dev/schema_v1.sql` to the
   device, into one folder (the script reads `schema_v1.sql` beside it), then
   check first, then move:

   ```sh
   python3 move_dev_data.py --old ~/.local/share/<old-app-id> --dry-run
   python3 move_dev_data.py --old ~/.local/share/<old-app-id>
   ```

   The script backs up the database and key file to
   `~/buddy-data-backup-<time>-move`, copies
   `~/.local/share/<old-app-id>` to `~/.local/share/io.github.asingingbird.buddy`,
   with the database under the name the app opens, `buddy.ba`, and makes the
   copied database the app's schema 1. The obsolete nullable
   Call pronunciation score is removed from the copy; recordings and review
   feedback are kept. The old database is compared with schema 1
   (`schema_v1.sql`, dumped from `de2a8a88`, the last build at schema 1), not
   with the current build's schema: a schema-23 database is schema 1 plus that
   score. Any other difference stops the move before anything is copied,
   without changing the source. For builds older than schema 23, open that
   build once first, or start fresh. Removing the score needs a Python whose
   SQLite is 3.35 or later (`python3 -c 'import sqlite3;
   print(sqlite3.sqlite_version)'`); with an older one the move stops before
   copying too.

3. Install and open the new build. It upgrades the copy from schema 1 to its
   own schema, as it upgrades any older database. Check that chats, providers,
   API keys and downloaded models are all there.
4. Delete `~/.local/share/<old-app-id>` and the old desktop entry, if a `.deb`
   installed one.

A database still in `~/Documents/buddy.sqlite` (from a build before
`ec29a1a`) is moved the same way: pass `--old` a folder holding that
`buddy.sqlite` together with the models from
`~/.local/share/<old-app-id>`.

### Flatpak

The data lives in `~/.var/app/<old-app-id>/data/<old-app-id>`
and moves to `~/.var/app/io.github.asingingbird.buddy/data/io.github.asingingbird.buddy`. Run the script
with `--old` and `--new` set to those folders, then
`flatpak uninstall <old-app-id>`.

### Android, iOS, macOS and Windows

- **Android, iOS:** the new package or bundle ID installs as a separate app
  with its own empty storage; the system does not let one app read another's
  data. Export a backup in the old app (Settings → Backup & restore) only if
  it already uses the current backup format; otherwise start fresh, then
  uninstall the old app.
- **macOS:** move
  `~/Library/Containers/<old-bundle-id>/Data/Library/Application Support/<old-bundle-id>`
  to `~/Library/Containers/io.github.asingingbird.Buddy/Data/Library/Application Support/io.github.asingingbird.Buddy`,
  using the script with `--old`/`--new`.
  Do not run the new build first: its destination must be absent or empty.
  The script creates the target directory; it refuses any existing database.
- **Windows:** the data folder `%APPDATA%\asingingbird\Buddy` does not contain the
  app ID, so it uses the publisher name from `Runner.rc`. If moving an older
  database, run the script with `--old` and `--new` pointing at copies of the
  old and new folders, then put the prepared copy back.

The script retains a private `~/buddy-data-backup-<time>-move` folder containing
history and decryptable key material, as well as the original data folder.
After checking that the new install works, delete both retained copies yourself.
On Windows the backup folder grants access only to the account running the script.

### Trying the move on scratch data

A device check of the move (CHK-26 step 3, the Mac work list's M4 step 3)
needs no pre-release install. From the repository root, with Python 3 whose
SQLite is 3.35 or later (3.34 for the search index's trigram tokenizer, 3.35
for removing the obsolete score; `python3 -c 'import sqlite3;
print(sqlite3.sqlite_version)'`), make a database shaped like
a pre-release one (schema 1, the obsolete score, version 23) in a scratch
folder outside the clone, so `git status` stays clean:

```sh
S=$(mktemp -d)
mkdir "$S/old" "$S/home" "$S/busy"
touch "$S/busy/notes.txt"
PYTHONDONTWRITEBYTECODE=1 python3 -c 'import sys; sys.path.insert(0, "tool/dev")
from test_move_dev_data import pre_release_database
pre_release_database(sys.argv[1]).close()' "$S/old/buddy.sqlite"
```

Then, with `HOME` in the scratch folder so the backup lands there:

- a non-empty destination is refused, with nothing copied (exit 1, `$S/home`
  stays empty):
  `HOME="$S/home" python3 tool/dev/move_dev_data.py --old "$S/old" --new "$S/busy"`
  prints `error: …/busy is not empty; refusing to merge or overwrite it`;
- a good move:
  `HOME="$S/home" python3 tool/dev/move_dev_data.py --old "$S/old" --new "$S/new"`
  ends with `schema version 1, integrity ok` and `done.`, leaves a private
  `buddy-data-backup-<time>-move` folder in `$S/home`, and `$S/old` unchanged.

Delete `$S` afterwards (`rm -rf "$S"`). The script's tests need only Python's
standard library:

```sh
python3 -m unittest discover -s tool/dev -p test_move_dev_data.py -v
```

## Removing realtime Call data

Builds made before realtime Call was removed (2026-11-07) saved realtime
providers, their models and Interrupt by voice. The current build carries no
code for those rows: a realtime provider shows up as an ordinary language-model
provider and its models as chat models. `remove_realtime_data.py` removes them
from a database once, by hand:

- providers whose extra headers carry `x-realtime-vendor` or
  `x-realtime-compatible`, with all their models;
- models of kind `realtime`, under any provider;
- the settings `realtime.profileId`, `call.voiceInterruption` and every
  `call.usage.<call>` (only realtime calls recorded usage), and the
  `model.<id>.*` voice settings of each removed model;
- the STS voice tag (`vseed_sts`) those builds seeded for realtime models,
  taken off any model that carries it. On such a database the app's
  once-only prune of retired voice tags ran while STS was still current, so
  the app never removes it.

Past calls stay in History: realtime calls were saved as ordinary calls.

1. Quit Buddy.
2. Check first, then remove:

   ```sh
   python3 tool/dev/remove_realtime_data.py --dry-run
   python3 tool/dev/remove_realtime_data.py
   ```

   The default data folder is `~/.local/share/io.github.asingingbird.buddy` (Linux). Pass
   `--data` for another: `~/.var/app/io.github.asingingbird.buddy/data/io.github.asingingbird.buddy`
   (Flatpak),
   `~/Library/Containers/io.github.asingingbird.Buddy/Data/Library/Application Support/io.github.asingingbird.Buddy`
   (macOS) or `%APPDATA%\asingingbird\Buddy` (Windows).

   The dry run lists the providers, models, tag and setting keys it would remove,
   and any other setting (such as a utility model) that still names a removed
   provider; it changes nothing. The real run first copies the database to a
   private `~/buddy-data-backup-<time>-realtime` folder, then removes the rows
   in one transaction and checks the database's integrity.
3. Open Buddy and check Providers & models and Call History. Choose another
   model for any setting the script named. Delete the backup folder once the
   app works.

The removed providers' API keys stay, unused, in Buddy's encrypted key store:
the script does not open it, and prints their key references instead. Revoke
those keys with the vendor if you no longer need them.

On Android and iOS the script cannot reach the app's database. Remove the
realtime providers in **Settings → Providers & models**, where they now appear
among the language-model providers; their models go with them, and the
leftover settings are unused. A backup made by an earlier build still carries
its realtime providers: after restoring one on a computer, run the script
again.

Its tests need only Python's standard library:

```sh
python3 -m unittest discover -s tool/dev -p test_remove_realtime_data.py -v
```

## A fake model server

`fake_llm_server.py` is a stand-in for an OpenAI-compatible provider, for
device checks that need a reply which streams for a while: leaving Buddy while
it arrives, two chats streaming at once, a Stop or a quit mid-reply. It needs
only Python's standard library and sends nothing anywhere:

- `GET /v1/models` lists one chat model, `fake-slow`;
- `POST /v1/chat/completions` streams the same made-up text, 120 words at 0.5
  seconds a word by default. Buddy asks for a stream on every request, so it
  never gets the other branch: a request without `"stream": true` receives the
  whole text as one JSON reply after 2 seconds (four word delays, at most 3);
- Buddy's title request, sent after the first reply of a new chat, Workshop
  session, drawing or call (the system prompt "Generate a short title …" and a
  last user turn ending in a line `Title:`: a chat's and a session's is
  `Title:` alone, while a drawing's and a call's, which have no assistant
  turn, reach the server as the user's text, a blank line and `Title:`), gets
  the title "Fake slow reply" at once. While a reply streams, its tool counts
  as running: Settings → Backup & restore greys out its buttons, and on a
  computer quitting asks "Quit Buddy?";
- each request is printed with its time, its path, `title` for a title request
  and the first 80 characters of the last user message.

Start it on the machine that runs Buddy or the simulator:

```sh
python3 tool/dev/fake_llm_server.py   # --host 127.0.0.1 --port 8790 --words 120 --delay 0.5
```

In Buddy, open **Settings → Providers & models → Add provider**, choose the
kind **OpenAI-compatible**, enter the base URL `http://localhost:8790/v1` and
leave **API key** empty: the server takes none, and an OpenAI-compatible
provider adds without one. Then press the provider's **Browse** and the +
beside `fake-slow`: Buddy saves it as "Fake Slow" with the capabilities it
guesses from the name (no image, file, video or audio input) and sends it
nothing to test. Pick it in Chat.

Don't run **Auto-detect** on it (Edit model → Capabilities): the server
answers any request with text, so Auto-detect would mark vision, documents,
video and audio as accepted. A check that needs a model with image input
(Photo and Camera enabled) takes a second one: the provider's **+ Model**,
Display name "Fake Vision", API name `fake-slow`, and tick **Vision (image
input)** by hand.

- **Mac app and iOS Simulator:** they reach the server directly at that URL.
- **Android emulator, or an Android phone on USB:** run
  `adb -s <serial> reverse tcp:8790 tcp:8790` first.
- **A real iPhone or iPad** on the same network: start the server with
  `--host 0.0.0.0` and enter the computer's address on your local network
  instead, such as `http://192.168.1.5:8790/v1`, with **API key** empty:
  Buddy uses plain HTTP to a local-network address only for a provider
  without a key. Allow Buddy's Local Network access when the phone asks (or
  later in Settings → Privacy & Security → Local Network); without it, Buddy
  can't reach the server.

The server listens on 127.0.0.1 unless `--host` says otherwise (with
`--host 0.0.0.0`, any device on your network can reach it while it runs) and
stops with Ctrl+C. It makes no tool calls, proposals or images, and knows
nothing of speech. Its tests need only Python's standard library:

```sh
python3 -m unittest discover -s tool/dev -p test_fake_llm_server.py -v
```

## Trying Check for updates against your own latest.json

A debug or profile build reads the release file from another address:

```sh
flutter run --profile --dart-define=DIST_CHANNEL=apk \
  --dart-define=UPDATE_URL=http://192.168.1.5:8000/latest.json
```

`DIST_CHANNEL` is needed too: a build without a channel has no Check for
updates row. A release build ignores `UPDATE_URL`, and without the define
nothing changes. Serve a file shaped as `tool/release/latest_json.py` writes
it, for example `python3 -m http.server 8000` beside it. The file's own
address may be plain `http`, as it is read with Buddy's ordinary HTTP client
(not tried on a phone); the links inside it (`notes`, `downloads`) must
still be `https` on `github.com` or `asingingbird.github.io`, or they are ignored.
For device check DC-029 (REG-315.7: no APK for this phone opens the release
page), list no APK for the phone's ABI under `downloads.apk`.

## A made-up big library

`make_library.dart` writes a library of the size you ask for, for the device
checks that need one: a Linux data folder well over 512 MiB (DC-160, DC-161)
and a backup that takes an iPhone more than 10 seconds to export or import
(DC-050). The same size and seed write the same library, byte for byte. It
writes through Buddy's own code (the app's database and repositories, its
attachment and Call folders, `ConfigService.exportBackup`), so it follows the
schema as the app changes it, and it needs no change to the app:

- chats with long histories (hundreds of messages of made-up text), most of
  the size as random pictures attached to their messages (uncompressed PNGs, so
  a backup can't shrink them), and Call sessions whose learner turns have a
  random-sample WAV clip. No provider, key or setting is made.
- the size is the size of the whole data folder, to about 1% (the database and
  the search index count). Run it from the repository root, with Flutter:

```sh
# a disposable XDG data home, for Buddy built for Linux (DC-160, DC-161)
dart run tool/dev/make_library.dart library /tmp/buddy-big/data --size-mib 700 --seed 1 --chats 2
# quit Buddy first: while it runs, a new launch only brings it forward, on its own library
XDG_DATA_HOME=/tmp/buddy-big/data XDG_CACHE_HOME=/tmp/buddy-big/cache <Buddy>

# a big .bbk with your passphrase, to import on an iPhone (DC-050)
BUDDY_LIBRARY_PASSPHRASE='…' dart run tool/dev/make_library.dart backup /tmp/big.bbk --size-mib 700
```

`library` writes `<folder>/io.github.asingingbird.buddy` (the folder name Buddy uses inside
an XDG data home); `backup` asks for the passphrase without echo when
`BUDDY_LIBRARY_PASSPHRASE` is not set, and the app's own rule applies to it (at
least 10 characters with upper and lower case, a digit and a symbol). The
backup holds the chats, pictures and clips but no provider, key or setting, and
is made with the app's normal 600,000 key rounds, so a phone spends the same
time unlocking it as on a real backup. It builds the library in a temporary
folder first (the size again, in disk) and removes that folder.

Both print what they wrote: sizes, chat, message, picture and clip counts and,
for a backup, its size and the chunk count read back from its header. Buddy
cuts a backup into chunks of at most 256 MiB, but each chat and each Call
session is cut on its own, and the file's chunk count is the number of
histories plus the extra chunks of any history over 256 MiB. A check that wants
a history to split into several chunks needs few, big chats: `--chats 2` with
a size over 512 MiB. The default is one chat per 8 MiB.

It never touches Buddy's real data. A path it writes to must be empty or
missing (a backup file must not exist), and it refuses Buddy's data folders
(`~/.local/share/io.github.asingingbird.buddy`, `~/.local/share/io.github.asingingbird.buddy`,
`$XDG_DATA_HOME/<those>`, the Flatpak, macOS and Windows folders) and any path
inside one or holding one, also through `..` and symbolic links, before it
writes anything; the writer checks again. Don't set `XDG_DATA_HOME` when you
run it: it is then taken as a real data home and its `io.github.asingingbird.buddy` is
refused. It reads nothing outside the path you pass.

The tool's tests (`test/tool_make_library_test.dart`) run with the rest of
the suite: each refusal, the same seed giving the same library, the size, and a
backup opened with Buddy's own import and its passphrase.

## The tests' Chinese font

Widget tests that measure real widths draw the app's text with
`loadRealFonts()` (`test/support/real_fonts.dart`): the SDK's Roboto, as
Android draws Latin text, and Noto Sans CJK SC for Chinese, so a Chinese
character is 1 em wide as on a phone rather than Roboto's 0.44 em
missing-glyph box. The Chinese font is a 1.2 MB subset of Noto Sans CJK SC
Regular 2.004 kept in `test/fonts/` (SIL Open Font License, beside it), so
`flutter test` needs no font installed on macOS, Linux, Windows or CI.

`make_test_cjk_font.py` makes that subset: every non-ASCII character in
`lib/`, `test/` and `assets/`, the 3,755 common characters of GB 2312, kana,
CJK punctuation and full-width forms. `test/real_fonts_test.dart` fails when a
Chinese character the repository uses isn't in it; then run, on a machine with
fontTools and Debian/Ubuntu's `fonts-noto-cjk` (or any copy of the font, with
`--source` and `--font-number`):

```sh
python3 tool/dev/make_test_cjk_font.py
```

## Debug-only log lines and the Windows start delay

Both need a debug build: one you build and run yourself with `flutter run`
(not `--profile` or `--release`) or `flutter build … --debug`. A profile build
has neither (`AppLog` logs only when `kDebugMode`, and the delay is compiled
only with `_DEBUG`, which Profile doesn't define), and neither has a release or
store build (the website never mentions them).

### Log lines for the device checks

Written through `AppLog` (a no-op in profile and release; the lazy form never
builds the message) to the console and `<appSupport>/logs/buddy.log`. Numbers
only, never audio or text. Grep for the prefix:

| Prefix | Meaning | Check |
| --- | --- | --- |
| `[tts] first-audio ms=` | milliseconds from a read-aloud request to its first clip playing (once per read; includes debug overhead) | DC-010 |
| `[call] meter-rms ` | the level meter's RMS, 0 to 1, about every half second | DC-011, DC-145 |
| `[speech] worker-shutdown ms=` | how long a speech worker took to shut down, then `timedOut=true` or `timedOut=false` (the 30 s wait ran out) | DC-143 |

### Windows: BUDDY_START_DELAY_MS

In a Debug build of the Windows runner (`#ifdef _DEBUG`,
`windows/runner/debug_start_delay.h`), setting the environment variable
`BUDDY_START_DELAY_MS` makes the first Buddy sleep that many milliseconds
before its window is created and again before Dart is started, so second
launches pile up as in DC-110. Example in PowerShell:

```
$env:BUDDY_START_DELAY_MS = "8000"
$buddy = (Resolve-Path .\build\windows\x64\runner\Debug\buddy.exe).Path
Start-Process $buddy
# within the first seconds, start the same buddy.exe again with a file each:
Start-Process $buddy -ArgumentList '"C:\checks\agent1.bs"'
Start-Process $buddy -ArgumentList '"C:\checks\agent2.bs"'
Start-Process $buddy -ArgumentList '"C:\checks\agent3.bs"'
```

Each later launch hands its file to the first Buddy and quits. Name the
Debug `buddy.exe` as above, with a file Buddy opens (shared agents or skills,
`.bs`): `Start-Process file.bs` would start whichever Buddy the file types
were registered for, and a type Buddy isn't the default for (a `.png`) opens
in its own app and never reaches Buddy. Start three in the first delay and one
in the second, then expect all four to arrive in order. The code was written
without a Windows machine: if the Debug build fails to compile or the delay
does nothing, report it.
