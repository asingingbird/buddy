# Backup and restore

Back up your setup and history to one encrypted file, then restore it on another
device or after reinstalling. **Settings → Backup & restore** is a hub with
separate Back up and Restore pages. Its **Last backup** line shows this device's
most recent successful backup date and size; it does not travel in a backup.

## When Back up and Restore are available

Back up and Restore start only when nothing else in Buddy is writing data a
backup carries, so a backup never misses something that was still being saved.
That includes a Chat, Draw or Workshop reply still being written (also in a
chat or Workshop session running in the background), a call in progress (not a
paused one), Scribe or Translate at work, a picture being read in the OCR tool,
a word lookup, a Weather load, an
**Undo** message still showing after you removed something, and a setting
being saved. While any of these runs, **Set up backup**, **Choose backup
file…**, **Save backup…** / **Back up** and **Restore** are unavailable, and one
line says what is running, for example *"Available when nothing else is
running. Running now: Chat, Lookup."* They become available as soon as that
work ends. Work that writes nothing a backup carries doesn't hold them: a model
download, a currency rate load, and the **Undo** message
of a removed notification or downloaded model. Quitting still asks about such
work while it runs (see
[Getting started](../getting-started.md#quitting-while-work-runs)).

Back up and Restore also exclude each other: while a backup is being saved, a
restore can't start, and the other way round. Work that starts by itself, such
as a chat title or a setting saved in the background, waits until the backup
or restore ends and then runs.

## Back up

Choose **Set up backup**, then choose what to include. Configuration and history
have separate cards; on wide screens, the passphrase card sits beside them:

| Item | Contains |
| --- | --- |
| **App settings** | Preferences, defaults, saved words, agents, skills and tool histories, and the proxy from Settings → Network (without its password) |
| **Providers & models** | Providers, models, tags, capabilities and MCP servers (their addresses without any query, their tool choices; never their tokens) |
| **Chat history** | Selected conversations, reply versions, reasoning, citations and all attachment types |
| **Draw history** | Selected generated images, prompts and reference images |
| **Call history** | Selected sessions, turns, learning feedback and recordings |
| **API keys** | Your provider, speech and search keys, MCP server tokens, the WAQI token and your proxy's password (with App settings). Off unless you turn it on. Without it, an MCP server address that may hold a secret is left out too. |

Every new backup needs a **Passphrase** of at least 10 characters, with upper-
and lower-case letters, a number and a symbol. The live rule checklist rejects
common passwords even without API keys. Repeat the passphrase to confirm it;
one eye button shows or hides both fields together. The rule checklist and encryption
hint explain what is required. Keep the exact passphrase: it is needed to restore.
The bottom bar shows estimated content size and what saving still needs. While
other work runs, a highlighted line at the top of the page says what is running
and **Save backup…** / **Back up** waits; the bar stays the same size.

Choose **Save backup…** on desktop, then the save location, or **Back up** on a
phone. The backup is named with the date and time you make it (for example
`buddy_20261125-153012.bbk`), so a second backup never replaces the first.
Work starts directly, with a local encryption icon, progress, percentage
and Cancel replacing setup. Byte counts appear only when they measure selected
content, not repeated internal work. Back or close asks before canceling.
The receipt card shows **Backup saved** on desktop. On a phone it shows **Backup
not shared yet**, with **Share backup** as the primary action, as soon as the file
is saved, and the share sheet opens by itself. The card changes to **Backup
saved**, and Last backup is updated, only when the share sheet reports that the
file was handed on (or can't report a status); Buddy cannot verify destination
storage. While a share sheet is opening, and until it answers, **Share backup**
waits so a second sheet can't take the file from the first; **Done** stays
available. If the sheet can't open, the card says *"Couldn’t open the share
sheet. The backup is saved; tap Share backup to try again."* On Android, Buddy
itself isn't offered in its own share sheet. The encrypted file remains available
for another share until you leave.
**Show in folder** reveals desktop files. **Done** returns to the hub; errors offer
**Try again** without losing setup choices.

Only current BDY3 backups (portable version 8) open; older BDY2, BDY1 and
plaintext backups are unsupported.

History rows show selected counts and size. Tap **Choose** or the row to search
by title and select items, or use the leading checkbox to select all or none.
The picker's circular **Select all** control selects every item; tap it again
when checked to clear the selection. A summary shows selected/total counts and size.
Every individual item also has a round check, like Share; its selection remains
independent of the Text only attachment preference.
**Text only** appears for selected entries with attachments and omits images,
files and recordings; **Text only for all** applies that option across eligible
histories. An **Attachments omitted** label records the choice. **Cancel** discards
picker changes and **Apply** commits them. Empty histories cannot be selected.

Each scope (settings, providers and keys, one chat, one Draw session or one call)
normally occupies one compressed, encrypted chunk. Scopes over 256 MB split at
record boundaries; large files span chunks and shared files are stored once.
The encrypted index lets import read only the scopes you selected and their files.
Downloaded models, regenerable caches and notifications are not included.

### Including API keys

API keys are left out unless you turn on **API keys**. This also selects and locks
**Providers & models**, with a required-content note. Restored keys can be used
without entering them again. The same strong passphrase rules apply to every backup.

Some MCP servers keep their secret in the address itself, as a long id or token
in its path or host name (ModelScope's and Zapier's hosted servers, for example).
Without **API keys**, the backup leaves out such a custom server's address too,
as it does a key: after a restore the server shows **Needs its address** in
Settings → MCP servers until you enter it again; a server already on the
device keeps its own address. The built-in servers (Context7, GitHub)
and ordinary addresses such as `…/mcp` always travel; on rare occasions an
ordinary address that looks like an id is left out as well.

!!! warning
    Anyone who has the file and its passphrase can use your keys. Keep both
    safe, and don't send the passphrase alongside the file.

## Restore

1. Choose **Choose backup file…** on the hub and pick a `.bbk` file. Canceling
   stays on the hub. **Open in Buddy** goes directly to that file's Restore page.
   On Android, if your phone closes Buddy in the background before you restore
   that file, pick another with **Change file…** or leave its Restore page,
   reopening Buddy opens the page again with the same file. Once you've picked
   another, the shared file doesn't come back; share it again if you need it.
   On a computer, as on Android, a backup that lost its `.bbk` (saved by a
   browser or chat app, for example) opens there too: Buddy knows it by its
   first bytes.
2. The file card shows name and size; **Change file…** lets you select another file
   during unlock or review. From the moment you choose **Choose backup file…**,
   **Change file…** or **Choose another file…** until the picked file opens or
   you cancel the picker, the hub's Restore card and the file card show
   *"Opening the file…"* with a spinner. That holds on every device, while a
   computer's file dialog or the iPhone's picker is still open too; on Android
   Buddy also copies the file first, which can take minutes for a large backup
   or one your cloud app must download. Meanwhile **Set up backup**, **Choose
   backup file…**, **Change file…**, **Unlock backup** and **Restore** wait.
   While the error card shows (a file that can't be read or restored), a pick
   started from its **Choose another file…** puts the spinner and
   *"Opening the file…"* under its buttons instead of in the file card; one
   from **Change file…** keeps them in the file card, under the file name,
   beside the grayed button (above it on a narrow screen, such as a phone held
   upright). There is only one line on the page, and the
   error card's **Choose another file…** and, when offered, **Try again**
   wait too. Enter the original **Passphrase** and choose **Unlock backup**.
   PBKDF2-HMAC-SHA256 key derivation has a busy state; a wrong passphrase is an
   inline error. The unlocked card adds creation date. BDY3 files keep their
   original passphrase; the encrypted format is the same for every BDY3 backup.
3. Review **What to restore**. Configuration and history have separate cards with
   counts, sizes and the same picker. **API keys** appears only when the file has
   keys and starts off. Its warning explains that restoring keys overwrites this
   device's saved keys; selecting it requires **Providers & models**.
4. Choose **Merge (recommended)** (default) or **Replace**. Merge keeps existing
   data and adds or updates from the file. Replace affects only selected sections
   (providers, models, MCP servers, tags, agents, skills and included tool
   history, which is inside App settings); absent or unselected sections stay
   local. The destructive badge and **Replace & restore** action distinguish
   replacement from **Restore**, and replacement asks for confirmation.
   Either way, an agent or skill holding a character too complex to display
   safely is left out and everything else is restored; the result lists each,
   such as **Not restored: Tutor… (Name: Contains a character too complex to
   display safely.)**.
5. After **Checking the backup…**, a **Review provider and MCP server addresses before finishing**
   checkpoint lists changed provider/search/MCP server destinations, new
   providers and new MCP servers. All rows start unchecked. **Changed URL** rows
   compare **Current on device** with **In backup**; **New provider** and **New
   MCP server** rows show the incoming **Address**. Search override details
   remain visible. Approve only trusted changes: these addresses may receive
   existing keys and requests even when backup keys are skipped. Declined new
   providers/models and MCP servers are not added; existing destinations stay
   local, and keys from declined destinations are not restored. An MCP server
   restored without its token asks for it again in Settings → MCP servers; one
   restored without its address (above) shows **Needs its address**, and its
   page's **Enter address** opens its setup page, filled in, to enter it, connect
   and save. Until then no chat or agent uses it. An
   MCP server already on this device keeps its own tool choices and authentication,
   and takes the backup's name; only a new one brings the
   backup's settings. When **API keys** restores a server's token, the server
   takes the authentication that token was made for. A token that is a whole address
   is restored only if it is the server's reviewed address. A provider or MCP
   server that keeps its key on this device also keeps its own address, even
   with the change approved, when the backup's is a plain-HTTP one a key may
   not be sent to; one without a key here takes it. The
   footer shows how many changes are approved. Choose **Continue & finish
   restore**, or **Cancel**.
   A backup whose proxy (Settings → Network) differs from this device's adds a
   **Proxy for every connection** row to the same list: **Turns a proxy on**,
   **Changed URL** or **Turns the proxy off**, with both proxies and any change
   to **Connect directly to**; the review is then headed **Review the addresses
   and the proxy before finishing**, and its note says that an approved proxy
   carries every connection Buddy makes. Left unchecked, this device keeps its
   proxy and the backup's proxy password isn't restored. Approved, every
   connection goes through the backup's proxy once the restore finishes; if this
   device can't reach it, requests fail with an error naming it until you turn
   it off in Settings → Network.
6. Restoring and finishing return to the working card. The structured result lists,
   by section, only what the restore added or changed, with drawing image and call
   session units, and the duplicate conversations skipped, when there were any. A
   backup identical to this device's data shows no counts (only **App settings**:
   **Restored** when you restored settings). The **API keys** row shows the keys
   restored; it is left out when every key was already on this device, and when the
   backup has keys but none was restored or already there it says **Skipped**,
   naming where to enter them again: Providers & models, Web access, MCP servers
   and Network, and the WAQI token in Weather's Air quality card. A search engine's
   **Endpoint override** that the backup had on, but that needs HTTPS (or has
   a username or password in it), comes back switched off, its address kept
   for you to fix in Settings → Web access, and a line under the result says
   so: *"Exa's Endpoint override was turned off: it needs HTTPS."* Choose
   **Done**: Buddy reloads in place (it does not quit) so every screen shows the restored data;
   leaving is blocked until then. Existing missing-key notices remain available.

Wide setup/review screens show two columns; narrow ones stack and scroll. The
history picker's list scrolls between its fixed controls, so it also works in
short windows; at very large text on a
phone the whole picker scrolls as one, with **Cancel** and **Apply** at its end.
When the keyboard is open, actions move to the end of the scrolling form so
passphrase fields remain reachable in landscape. Cancellation asks **Keep going**
or **Cancel**. Closing or quitting Buddy during a backup or restore asks only
this: **Cancel** cleans up, then Buddy quits, even if other work is running
too. At other times, quitting while work runs asks *Quit Buddy?* first (see
[Getting started](../getting-started.md#quitting-while-work-runs)). A backup
file opened from outside Buddy opens its Restore page right away, unless a
backup is being saved or a restore is under way, including provider-address
review: then it opens when that finishes, as agent and skill files do. While
other work runs, you can unlock and review the backup; **Restore** stays
unavailable, with a highlighted line at the top of the page saying what is running, and becomes
available by itself when that work ends. Opened files take turns: a backup file
opens **Backup & restore** with its Restore page on top, and a file opened after
it waits until you leave both; Back from Restore returns to Backup & restore
first. Queued files survive the app's reload. Imports are serialized, and a
restore waiting for another import can still be canceled.


Import streams files without a fixed size limit, including **Open in Buddy**
on Android/iOS. Large imports still need enough free staging space and time.

Supported Android, iOS and macOS devices use native AES-GCM; other platforms use
a compatible Dart implementation. The encrypted format is identical. Device
performance varies; native support does not promise a particular backup speed.

Conversations are matched against every conversation with the same opener, with
the file's conversation ID checked first. Identical conversations (including media
content) are skipped. A longer conversation updates only the same ID; otherwise
different content is kept as a copy, never deleting another conversation. The
copy is named after the conversation with *(imported)* added: *Untitled
(imported)* for a chat without a title, *New session (imported)* for a
Workshop session without one.

A picture that was already missing when the backup was made can't come back
with it. Its Translate or OCR card is still restored, with its text, and says
the image is no longer available, as on the device that made the backup.

Merge also brings back pictures this device has lost. A conversation that
differs only in pictures whose files are missing here is updated in place
with the backup's pictures, not kept as a copy; a Translate or OCR card, or a
drawing, whose picture is missing here takes the backup's, a drawing's
reference pictures and mask included when the backup has them all. A drawing
whose result is missing here takes the backup's result, when it has one, and
keeps the reference pictures and mask still on this device. A tool
history with a limit, such as the 50 pictures Translate and the OCR tool keep,
keeps all of this device's entries and fills the rest with the backup's
newest. Pins merge the same way: the models, tags and currencies pinned on
this device stay pinned, in their order, and the backup's other pins follow
them.

Leave **API keys** off if the backup came from someone else. Unsupported, newer
and damaged backups show distinct inline messages with **Choose another file…**.
Transient read/import errors offer **Try again**.

## If something goes wrong

- *"This backup format is not supported."*: choose a current BDY3 version 8 backup.
- *"Backup requires a newer Buddy version."*: update Buddy before restoring.
- *"This backup has been modified or damaged, so it can't be restored. Use another copy."*: use an intact copy.
