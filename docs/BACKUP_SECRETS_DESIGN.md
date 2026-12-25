# Buddy Backup: Export and Import Design

> Format v3 (`BDY3`), the owner's design of 2026-10-30. It replaces BDY2 (export version 7), which no longer
> opens: there is no reader for older formats. Field names below are the design; the code is the reference
> for their exact spelling.

## Goals

- **Any size.** A backup is not limited by the size of the whole file; only one stored chunk has a size limit.
- **Bounded frame/staging memory and disk.** Frame reads, inflation and staging are piece-bounded, and staging
  never writes more than the authenticated index permits. Structured restore decodes only one chunk's JSON at
  a time; a split scope is never reassembled into one large transcript.
- **Read only what is needed.** The header says where every chunk starts and how long it is, so import seeks
  to the chunks it needs instead of reading the file front to back.
- **Encrypted and tamper-evident.** Every byte after the key-derivation block is encrypted and authenticated;
  an edited, truncated or extended file is refused.
- **Keys only when asked.** API keys, MCP server secrets and the proxy's password travel only when the user selects
  them, under a strong passphrase.

## Terms

| Term | Meaning |
|---|---|
| Scope | One unit the user thinks in: the settings, the providers and keys, one chat history, one Draw session, one call. |
| Chunk | One stored part of a scope. A scope is one chunk unless it is too big, then several. At most **256 MiB** of content. |
| Piece | A slice of at most **1 MiB** of a chunk's content. Each piece is compressed and encrypted on its own, so memory stays small. |
| Frame | One encrypted piece on disk: type, length, nonce, AES-GCM ciphertext and tag. |
| Index | The list in the header of every chunk: where it starts, how long it is, what it holds. |

## Scopes

| Scope | Holds | Files it may carry |
|---|---|---|
| Settings | App settings (preferences, default models, tool histories, Settings › Network's proxy without its password), agents and skills, starred words | Agent and skill avatars, Translate's and the OCR tool's pictures |
| Providers and keys | Providers, models, tags, web-search configuration, MCP servers; API keys and MCP server secrets only when selected (without them, an MCP server address that may hold a secret is left out too) | – |
| Chat history (one per chat) | The session and all its turns | Images and attachments of its turns |
| Draw session (one per session) | The session's drawings | Generated images, references, masks |
| Call (one per call) | The call and its turns | Turn recordings |

Export writes **one chunk per scope**, never one per chat turn.

## Chunk rules

1. **Size.** A chunk's content (before compression) is at most 256 MiB.
2. **Splitting.** A scope bigger than that is split into several chunks, each under 256 MiB, at record boundaries:
   a chat turn stays in one chunk together with its own files; drawings, call turns and settings items split the
   same way.
3. **Big content.** A record that cannot fit in one chunk — a single file bigger than 256 MiB, or a turn whose
   text and files together exceed it — spans consecutive chunks of its scope. The current chunk is filled and the
   record continues in the next one, split only where a chunk boundary falls. A valid history always exports;
   nothing is refused for being large.
4. **Shared files are stored once.** An image or attachment used by several scopes goes in the first chunk that
   uses it. The index records which chunk holds each file, so restoring one scope also finds its shared files.

## File layout

```text
magic        "BDY3" 0x1A                                    5 bytes
kdf length   uint32 little-endian (≤ 4 KiB)                 4 bytes
kdf block    JSON {kdf: pbkdf2-sha256, iterations, salt, format: 3}
header       frames 0 … H-1   (compressed, encrypted JSON, split into pieces)
body         chunk 0 frames, chunk 1 frames, …              (offsets are relative to the body start)
```

**Header** (decrypted JSON): `format: 3`, `exportVersion: 8`, `app`, `created`, `sections`, `entries`
(history preview titles and sizes, with each one's text-only size `textBytes`; a Workshop session's `chat` entry
adds `sessionKind: workshop`, which older readers ignore and whose absence means a chat, so the list can name an
untitled one as the Workshop does; an entry whose `title`, `bytes`, `textBytes` or `sessionKind` has another type,
or whose `bytes` or `textBytes` is negative, makes the backup damaged, REG-250 line 1),
`secretCount`, `chunkCount`, `bodyLength`, and `index`. `created` is optional, but one that isn't text makes the
backup damaged, as Restore's file card reads it as text (DATA-49 line 1):

| Index field (per chunk) | Meaning |
|---|---|
| `scope`, `kind` | Which scope this chunk belongs to (e.g. `chat:<id>`), and its kind |
| `part`, `parts` | Zero-based part number and the total chunks in its scope |
| `offset`, `length` | Where the chunk starts in the body and how many bytes it occupies on disk |
| `size`, `sha256` | Content size before compression, and its SHA-256 |
| `firstFrame`, `frames` | Frame number of its first piece and its piece count |
| `records`, `files` | The records it holds, and each file in it (id, size, byte range when a file spans chunks) |
| `usesFiles` | File ids this chunk's records reference, including files stored in another scope |

Each `records`/`files` segment contains `id` (the section/history entry or file id), `kind`, `meta`,
`record` (zero-based record ordinal), `offset` (within this chunk's plaintext), `start` (within the complete
packet/file), `length` (segment bytes), and `size` (that packet/file's plaintext bytes). Structured `meta` also
carries `packet` (unique packet number), `firstRecord`, and `jsonRecords`. A single JSON record exceeding the
chunk limit is marked `oversizedRecord: true`; only such a record may require a decoded packet larger than the limit.

Each normal structured packet is valid JSON with the scope's identity/header and only that chunk's subset of
turns, drawings, section items or settings entries. Its repeated identity bytes count toward the 256 MiB limit.
Packet/file ranges are verified independently; shared-file owner chunks never restore their unrelated records.
Section Apply/Replace runs once per section across packets; agents' skills restore before agent links.
Search packets declare their own engine subset (`partial: true`), with official defaults exported explicitly,
so chunking cannot attach a key to this device's unrelated override. The decoder never expands a partial
packet into additional unseen engine destinations.

The header JSON is cut into ≤1 MiB plaintext pieces, each compressed independently. The first header frame's
encrypted cleartext is `uint32-LE H` followed by the first compressed piece; later header frames carry only
their compressed piece. Frame types are `1` (header) and `3` (body piece); there is no separate keys or end frame.
Header frames are `0 … H-1`; body frames continue from `H`, and `firstFrame` records those absolute numbers.

Body pieces remain independent zlib streams. When at least 90% of a piece's plaintext bytes
come from already-compressed attachment MIME types, the writer uses zlib level 0 (stored),
instead of default deflation. These are JPEG/PNG/WebP/GIF/HEIC/HEIF/AVIF images, all video,
MPEG/MP4/AAC/Ogg/Opus/WebM/FLAC audio, and ZIP/gzip/7z/RAR archives. WAV call recordings,
PDF, text and JSON still use default compression. Segment byte overlap, not the chunk's
overall type, decides the level. Stored framing overhead for a 1 MiB piece is below 1 KiB,
well within the unchanged 1 MiB + 64 KiB frame limit. No reader, export-version or format
change is needed, and earlier default-deflated BDY3 files remain readable.


## Encryption

- **Key.** PBKDF2-HMAC-SHA256, 600,000 rounds, a random 16-byte salt per file. The derived key is cached only for
  one preview-and-import operation and cleared afterwards.
- **Frames.** AES-GCM. A nonce is four zero bytes followed by the frame number as uint64 little-endian.
  AAD is `magic || SHA256(kdfBlock) || uint8(type) || uint64-LE(frameNumber) || uint32-LE(boxLength) ||
  uint64-LE(chunkNumber + 1) || uint32-LE(pieceNumber)`. Header frames use chunk identity zero; body chunks
  and pieces are zero-based, so the first body chunk uses identity one. `boxLength` includes the 16-byte tag.
  Frames cannot be reordered, moved between chunks, or replayed from another file.
- **Wrong passphrase** is detected on the first header frame, before anything else is read.
- **Native AES.** `cryptography_flutter` supplies the AES-GCM channel path on supported Android, iOS and
  macOS devices. Native channel calls are asynchronous on the root isolate. One reusable worker performs
  compression/inflation and all Dart AES fallback (including Linux/Windows); no fallback isolate is spawned
  per frame. Missing/unsupported native crypto falls back, but native/authentication failures are not hidden.
  The native and Dart paths use the same key, nonce, AAD and box layout; neither the format nor KDF changes.

## When Back up and Restore can start

Back up and Restore start only while nothing else writes data a backup carries (owner, 2026-11-07; DATA-42
line 4, 2026-11-08). Work that saves something registers in one process-wide registry while it runs
(`lib/core/activity_registry.dart`); only kinds that write backed-up data hold the two back (`Activity.backedUp`,
`ActivityRegistry.blockingBackup`). Work that writes nothing a backup carries (a model download, currency caches,
notification writes) still registers, so quitting asks about it, but leaves both available.
While blocking work is registered, the hub's **Set up backup** and **Choose backup file…**, the export's
**Save backup…** / **Back up** and the restore's **Restore** are disabled, and a `BackupNotice` names what runs
("Available when nothing else is running. Running now: …"): neutral at the top of the hub's list, a warning at
the top of the export and restore pages (REG-209, REG-229). The two exclude each other: each holds the registry's
one exclusive token (`ActivityRegistry.runExclusive`), the export from its save dialog to the written file and
the restore from staging through provider-address review to the commit, and `ConfigService` export and import
share one lock. While either runs, automatic work (currency auto-refresh, titles, Undo commits, startup sweeps,
settings and notification writes) waits and then runs; nothing is dropped. DESIGN.md lists every kind that
counts.

## Export

1. From the hub's **Set up backup**, the user chooses configuration sections and histories in separate
   cards. History checkboxes toggle all/none; **Choose** opens a searchable picker with dividers, selected
   count/total/size, circular **Select all** (tap again to clear) and circular per-row checks matching Share,
   per-selected-item **Text only** and **Text only for all**. Checked semantics and 48 px tap targets remain. Attachment controls
   appear only for histories with attachments, and omitted attachments are labelled. Cancel discards picker
   edits; Apply commits them. Including API keys requires Providers & models and displays a consequence warning.
   Matching outlined passphrase fields, an encryption hint and six live policy rules gate **Save backup…**
   (desktop) or **Back up** (phones). The bottom bar shows estimated uncompressed content size.
   Desktop export asks for a save location and starts directly without preview confirmation; phones create
   a private temporary file and automatically hand it to the share sheet on completion.
2. Selection creates lazy scope descriptors, not retained transcript layouts. Only the current scope is loaded,
   planned and spooled; after its packets are encoded, its decoded/serialized records are released before the
   next scope. Between scopes, the writer holds only file ids, snapshot paths, sizes, offsets and digests.
   Oversized scopes split at record boundaries, and each file is assigned to its first user.
3. Each source entry is streamed to a private snapshot and compared with a second source read; that scope's
   planned record bytes must also match. Files resolve from the current scope's actual references. Changed
   sources fail the export. Source, JSON packet and compressed scratch files use authenticated pieces:
   native AES-GCM where available, otherwise portable ChaCha20-Poly1305, with an export-only random key
   held in memory. Scratch fallback avoids repeated slow Dart AES passes; the BDY3 archive remains AES-GCM.
   A crash leaves scratch ciphertext without its key.
   Scratch stays under private app support, never beside the chosen destination; startup removes old
   export residue after acquiring the instance lock.
4. Chunk pieces are compressed to a private spool, establishing exact stored lengths and plaintext hashes.
   The header is then built; its piece count is resolved before body encryption so absolute frame numbers are
   known. The same crypto operation writes the encrypted body to a private temporary file before the final header.
5. The chosen file receives magic, KDF block, header and body. Only that file is written: no sibling folder,
   because a sandboxed save grant may cover only the file.
6. Desktop completion shows **Backup saved**. A phone shows **Backup not shared yet**, with **Share backup**
   primary, as soon as the file is written, and opens the share sheet; the export, and its backup token, end
   with the file, and only the page waits for the sheet. The title turns to **Backup saved** only once a share
   sheet reports a successful or unavailable-status handoff; a dismissed sheet leaves it. While a sheet is
   opening, and until it answers, **Share backup** waits (`_share`, `_sharing`), so no second sheet opens over
   it. A sheet that can't open leaves the file saved and shows `backupShareFailed` under the title ("Couldn’t
   open the share sheet. The backup is saved; tap Share backup to try again."), with **Share backup**
   available again (`_shareFailed`). On Android, Buddy is left out of its own share sheets (`MainActivity`
   adds itself to every chooser's `EXTRA_EXCLUDE_COMPONENTS`): Android never answers a share Buddy sends to
   itself. A handoff records only `{at, bytes}` under device-local `backup.lastSuccess`, not guaranteed
   destination persistence. Phone staging, a `buddy-backup-*` folder in the temporary directory, survives
   repeat shares until leaving; startup removes any such folder a kill left (`clearMobileBackupCopies`).
   The receipt is excluded from settings export/import, preserved during Replace and cleared by Delete all
   data.

### Responsive presentation

All backup pages use full available width and horizontal `AppSpacing.lg` / vertical `AppSpacing.md`
padding, overriding page/state-panel caps. At >=680 available width, export content/passphrase and
restore content/mode form two columns; narrower layouts stack. Working/done/error SettingsCards remain
full width with centred contents. Sticky actions are compact beside the summary at >=520 and full width
below it. With the keyboard open, actions move into the scrolling form rather than starving its viewport.
Hub buttons share a width/right edge and stack when narrow or when action text needs over half the content
width. Only the history picker keeps its 520 cap and fixed controls.

### Progress

Export reports preparation, then settings, providers (with keys when included), selected
chat histories, Draw histories and call histories, then saving. History counters identify
scopes, not chunks: a split history counts once. Preparation reports snapshot copying,
source verification and compression byte work (roughly the first 40% of the writer's work).
The scope labels then cover the whole encryption pass in file order, weighted by plaintext
bytes (40–95%). Private assembly retains the last scope label; “Saving encrypted file…” names
only the final backpressured copy to the granted destination, with 100% after flush and close.
The screen throttles same-status updates to about ten per second. Working, done and error use full-width
SettingsCards with centred contents, a local encryption/archive icon and scrolling on short windows.
Working exposes a determinate bar, percentage, title-weight localized status and Cancel.
Service byte counters describe phase-local work, including repeated snapshot/verification/compression passes;
those internal units are not shown as content bytes. A completed/total line is shown only for exporting,
checking or restoring when its measured total equals the setup selection's content size. Unknown/mismatched
totals and preparation/saving/finishing counters are hidden, never converted using a guessed ratio.
Back/close asks whether to cancel. There is no section checklist or time-remaining estimate.


## Import

1. The hub's **Choose backup file…** opens a file picker; cancellation stays on the hub. On Android, it and
   **Change file…** don't use file_selector, which read the whole file into memory, so a backup of 48 MiB or
   more crashed Buddy at a 192 MiB heap limit (DATA-43 line 6): Buddy's runner opens the document picker itself
   (`MainActivity.pickBackup`) and streams the picked file into its inbox's picked folder,
   `cache/incoming/picked`, under the picked name. Each pick copies on a thread of its own, so an Open with or
   Share whose stream stalls holds no pick back (REG-247 line 25); Chat's and the Workshop's
   File, Agents → Import and the skill editor's import pick the same way (`pickFiles`, PLAT-23) and delete
   their copy once they have read it. The Restore page owns its copy and deletes it when it closes or another
   file replaces it; each new activity empties `cache/incoming`, except its picked folder, before taking its
   launch's file, the process's first activity empties the picked folder (a pick waits for that), and Delete
   all data empties it too (REG-249 line 5). Open in Buddy sends the incoming path directly to the Restore
   page. From the tap on **Choose backup file…**, **Change file…** or the error card's **Choose another
   file…** until the picked file opens (on Android, until its copy lands, which may take minutes for a large
   or cloud backup) or the picker is cancelled, on every platform, a computer's file dialog and the iPhone's
   picker included (UNC-221), the hub's Restore card and the Restore page's file card show a spinner and
   "Opening the file…" (`backupOpeningFile`, `BackupBusyLine`); while the Restore page's error card shows,
   a pick from its **Choose another file…** puts the spinner and line centred under that card's buttons
   instead (REG-249 line 2); one from **Change file…** keeps them in the file card, under the file name, beside the
   greyed button on a wide card and above it on a narrow one: one line on the page, never two (`_pickFromFileCard`,
   REG-249.14).
   **Set up backup**, **Choose backup file…**, **Change file…**, **Unlock backup**,
   **Restore** and the error card's **Choose another file…** and **Try again** wait until it lands or fails
   (`_picking`); there is no Cancel, as the runner can't stop the copy. A passphrase typed while the file
   opens is for that file and is kept when it lands; one typed before the tap is cleared when the new file
   lands, and a cancelled pick leaves it as it was (`_typedWhilePicking`, REG-249 line 3). A copy
   that lands after the hub was left or covered, or after an unlock or a restore started, is dropped and
   deleted, and the page's derived key is cleared only when no unlock or restore still reads it (REG-239).
   The file card shows name and size, with **Change file…** available during unlock and review when idle and
   no file is opening.
2. **Unlock backup** derives the PBKDF2-HMAC-SHA256 key with a busy state. A helper asks for the original
   passphrase; a wrong passphrase is an inline field error. Unsupported, newer and corrupt files show distinct
   inline messages with **Choose another file…**. Unlock reveals creation date.
3. Review selects settings/providers/history scopes in separate cards, with counts, sizes and the shared
   history picker. API keys appear only when present and start off, with a distinct overwrite warning;
   selecting them requires Providers & models. **Merge (recommended)** is the default `ChoiceCard`.
   Replace keeps the existing scoped service semantics, with a destructive badge, **Replace & restore**
   action and confirmation. Header groups and history identities must agree with the authenticated index;
   undeclared sections/histories never apply.
   Incoming file opens wait for the current operation, including destination and
   skill-conflict consent. Waiting files remain in the process queue through a
   scope reload until an importer takes them. Guards remain registered until
   disposal; orderly quit rechecks the remaining backup, restore and wipe
   guards after cancellation cleanup, then quits without asking again about
   other registered work: that quit's question was the backup's (DATA-41).
   Imports serialize before sweeping or unpacking shared staging; cancellation
   while waiting ends promptly without releasing any earlier import's lock.
   Skill-conflict questions are collected before the write transaction, alongside destination consent; targeted skill snapshots
   are rechecked in that transaction so a concurrent edit cannot inherit an old answer.
4. Staging: the fixed staging folder is emptied and made private (`0700`). For each needed chunk — the chosen
   scopes plus chunks holding shared files — import seeks to its offset and checks frame numbers, piece count,
   stored length, content size and SHA-256 against the index. Decrypted pieces go straight into the wanted
   entry files, never into a whole-chunk file; segments nobody selected are discarded. The secrets packet
   is assembled in memory only, so no staging file holds API keys, with keys on or off, even after a kill.
   Structured-record extraction is keyed by scope, kind, id and packet, and is restricted to the scopes the
   user selected. Shared-file dependency chunks may contribute requested file segments only; a bare record
   id matching a selected chat or file cannot admit metadata from a deselected scope.
   Split histories apply packet by packet in one transaction. Chat comparison checks the incoming ID first
   and all same-opener candidates, including media content hashes. Identical/local-longer conversations
   remain; incoming-longer data updates only its own ID, never deleting another conversation. Divergent
   data forks. A Hide on either copy of a matched message stays; a Hide alone is not divergence, and an
   otherwise identical conversation it changes counts as updated, not skipped. Calls/drawings retain scope
   identity; no complete split history is decoded at once.
5. **Destination consent, default keep.** Destination changes can only be computed from authenticated
   staged records. After Checking the backup…, a dedicated **Review provider and MCP server addresses before finishing**
   checkpoint appears before the write transaction. Every changed provider/search/MCP server destination, new
   provider and new MCP server starts unchecked, in Merge and Replace. Badges distinguish New provider and New
   MCP server (`mcpBackupNewServer`) from Changed URL; existing ones show Current on device and In backup full
   addresses, new ones show Address only. A backup whose proxy (Settings › Network) differs from this device's adds
   one row more, **Proxy for every connection**, unchecked too, badged Turns a proxy on, Changed URL or Turns the
   proxy off; with it in the list the checkpoint is headed **Review the addresses and the proxy before finishing**
   and its hint says an approved proxy carries every connection, and a proxy turned on labels its address 代理地址
   in Chinese (owner, 2026-11-27, DATA-62.11 A); declined, this device keeps its proxy and the backup's proxy
   password is not restored. An MCP
   server's destination is its URL (without a query); a server row a no-keys backup left without its address is
   none (see the MCP bullets under Secrets). A new server
   brings the backup's auth kind and header name; one already on this device keeps its own (see the MCP bullets
   under Secrets), so an unchanged address changes nothing the review step doesn't show.
   Search override values/toggles (including inactive overrides) remain visible. The footer shows the live
   approved/total count and explains unticked items, with Cancel and **Continue & finish restore**.
   Only explicitly selected changes apply. Approved destinations may receive this device's existing keys and
   requests even if backup keys are skipped. Declined new providers/models and MCP servers are not added; declined
   existing destinations stay local (an MCP server keeps this device's URL, and like every server already here its
   sign-in and tool choices, and takes the backup's title). Recheck snapshots in the transaction so intervening local
   edits don't inherit consent.
6. Database changes run in one transaction. Files move under an install log, so a crash before commit is swept
   on the next import. Provider/search/MCP keys from declined destinations are dropped; keys for accepted
   destinations are written after commit. Ordinary settings cannot bypass consent with endpoint overrides or
   credentials. Replace removes this device's MCP servers the backup does not declare, and their secrets after
   commit. A server this device uses without a secret (auth None) has its slot cleared, unless API keys are
   restored and the backup holds its key; one that uses a secret keeps its token unless API keys are restored and
   the backup holds one for it (that option warns it overwrites keys on this device).
   Replace clears a retained provider's old model set once before any incoming model packets are applied,
   while preserving the provider snapshot and destination-bound keys. It does not clear unselected sections.
   During Merge, Weather places and pins merge across all selected settings packets before the retention cap
   runs, so a later incoming pin can protect a place introduced in an earlier chunk.
   A tool history keeps every entry of this device (DATA-18); the backup's other entries follow in the backup's
   order, as many as the history's cap has room for, which are the backup's newest since each history is stored
   oldest first. A picture missing on this device (no row or no file) is repaired from the backup: a Translate
   or OCR card whose picture is missing takes the backup's copy of the card, a conversation that differs only in
   such pictures is updated in place rather than kept as a copy (its messages point at the restored files), and
   a drawing whose result is missing takes the backup's result when the backup's copy has it, keeping each
   reference picture and the mask still here (one lost here too comes from the backup's copy, matched by its
   place), and stays as it is when that copy lacks the result (DATA-57); one whose result is here is replaced
   only when the backup's copy brings its result and every picture it names (DATA-55), so a text-only backup,
   or one that lost the same picture, never costs a picture kept here (REG-20).
   A Translate or OCR card whose picture the backup has no file for (one already lost when the backup was made)
   is restored, by Merge and Replace alike, with its text and its picture's id as the backup names it, which
   nothing here holds, so the card shows its picture missing, as on the device that made the backup and as a
   chat message keeps such a place; nothing pins that id, and on Merge such a copy never replaces this
   device's card (owner, 2026-11-28, DATA-63 A).
   Receipt counts include only what the restore added or changed: before its first write, the restore
   snapshots tags, providers and models (`_RestoreBaseline`) and agents and skills (`AgentRestoreBaseline`),
   and a row counts once, only if it is new or differs from that snapshot afterwards, after destination
   filtering. Saved words count only when a write changed them, a call once with the first packet that
   changes it, and keys only when their value differed (`ConfigSecrets.restore` returns changed and
   unchanged counts).
   The already-present synthetic `local` provider remains device-owned and is not rewritten or counted;
   a missing `local` row can still be restored for on-device model references.
7. The full-width done receipt pairs section labels with plural counts of what the restore added or
   changed, accurate drawing image/call session units, and duplicate conversations skipped when any were
   (no line at 0, found 2026-12-01). An identical
   restore shows no count rows (only App settings · Restored when settings were selected). The API keys row
   shows keys restored; it is left out when every ticked key was already stored, and reads skipped when the
   backup has keys but none was restored or already stored (API keys left off, or every key dropped).
   **Done** reloads Buddy in place (the UI says "reloads", never "restart": the process keeps running) by
   replacing the provider scope, so restored settings/history load before any screen can save its pre-restore
   copy; navigation back stays blocked until then. Global missing-key banners are not suppressed. If the
   originating page disappeared after commit, its captured reload callback still resets the app.

### Optional credentials and reload coherence

An absent optional slot is not a request to re-enter a key: backup/search enumeration,
the previous value captured while entering a first key, and OpenAI's static voice list
must not issue a missing-key notification. Actual requests needing a missing or
undecryptable credential still do. Linux file-store instances sharing a path serialize
their writes and invalidate cached documents and plaintext when another instance writes,
so an old UI scope cannot report a successfully restored key absent or keep its old value.
Only queue/revision metadata is shared; decrypted keys and hardware identity stay per instance.


### Progress

Import reports checking while opening, authenticating and staging the selected chunks,
then restoring settings, providers, chat histories, Draw histories and calls, then finishing.
Checking uses staged plaintext bytes and occupies 0–80%, reflecting the measured dominance
of decrypt/verify/inflate over database restoration. Restoration uses processed packet work,
including each scope's installed files (80–97%); finishing reserves the last 3% for cleanup
and keys. Fractions are monotonic and finish at
100% only after staging is removed. Selected history scope identities supply counters even
when several packets restore the same history. The shared working page shows status, percentage and Cancel;
its byte line appears only for measured content work matching the selected scope size, as described above.


## Limits and failures

| Check | When it fails |
|---|---|
| KDF block ≤ 4 KiB, known KDF and format | Refused before deriving a key |
| Compressed frame cleartext ≤ 1 MiB + 64 KiB (box adds a 16-byte tag); inflated piece ≤ 1 MiB | Refused before allocating an oversized box or retaining oversized inflation |
| Chunk content ≤ 256 MiB; sizes match the index | Refused while staging; nothing beyond the index's sizes is written |
| File length = header + body length from the header | A truncated or extended file is refused |
| Index or frame modified | Authentication fails: "the backup is damaged" |
| Newer export version | "Made by a newer version of Buddy" |
| Cancelled | Staging and the partial export are deleted |

"This is not a backup" and "this backup is broken" stay different messages, because they send the user to
different places.

## Secrets

When the user asks for keys, every secret travels, because a half-restored set fails far from the backup that
caused it; only the proxy's password waits for App settings, which carry the proxy it belongs to:

| Family | Key reference | Enumerated from |
|---|---|---|
| Provider API keys | `<providerId>.key` | Providers table |
| MCP server secrets (bearer token, header value, or a URL whose query carries the secret) | `mcp.<serverId>.key` | `mcp_servers` rows whose auth kind is not None |
| Search engine keys | `search.<engineId>.<index>` | Engine order and key count |
| WAQI air-quality token | `weather.waqiToken` | The secure key store, where Weather keeps it since 2026-11-30 (owner, DOC-AB17 B); a token an earlier build left in App settings, until launch moves it |
| Proxy password | `network.proxy.password` | Settings › Network, when a password is saved and the backup carries App settings, the proxy's own fields: a keys-only backup has no proxy to restore it with (owner, 2026-11-27, DATA-62.7 A) |

- **MCP servers travel in Providers and keys** (`mcpServers`, one record per server, MCP_PLAN §8): id, title, URL
  without its query or fragment, auth kind, header name (header kind only), gallery id, and each tool's
  on/off, approval policy (`approval`: Always ask / Ask when risky / Always allow, with the legacy `autoAllow`
  beside it, true unless Always ask, for older builds; a backup from before the three policies, with only
  `autoAllow`, restores `true` as Ask when risky; owner, 2026-11-15) and pinned definition hash. A URL-kind
  server's whole URL (with its `?token=` or `?apiKey=`) is its secret and exists only at `mcp.<id>.key`; any
  query a row holds is stripped from the
  plaintext. `readOnly` never travels: it comes only from the code's reviewed list for the gallery id. Import
  applies the endpoint rule (HTTPS; HTTP only to loopback, and to a local network address for a server signed in with
  no key (owner, 2026-11-29, LAN-HTTP C); no user info) and refuses an id that can't name its
  slot. A server restored without its secret shows in Settings as needing a token. OAuth sign-ins
  (`mcp.<id>.oauth`, Phase 2) never travel.
- **Without keys, an address that may hold a secret is left out like a key** (owner, 2026-11-16, DATA-50 A). Some
  hosted servers put the secret in the address's path or host name (ModelScope's Hosted servers,
  `https://mcp.api-inference.modelscope.net/<id>/mcp`; Zapier's `…/s/<base64 token>/mcp`), where stripping the
  query doesn't reach it. A backup made without keys writes no `url` for a custom server whose address has a
  path segment or host label that looks like a token (`mcpServerAddressMayHoldSecret`, the rule Share without
  key uses, request 29, widened for REG-276 line 12 and described in MCP_PLAN §6.1: a UUID, a hex id, base64 or
  base64url with or without `=` padding, a JWT, a long run of one class; %-escapes decoded first; undecodable
  UTF-8 escapes count as personal, while `xn--` punycode host labels count as words, not tokens); a gallery
  server's address, the gallery's, always travels, and so does every ordinary one
  (`/mcp`). A backup with keys keeps the address as before; nothing else in the row changes. On restore a row
  without `url` is valid only for a custom server (a gallery entry's without one rejects the file as damaged). A
  new server arrives with no address: Settings shows it as Needs its address, its page offers Enter address (the
  custom server's setup page, filled in, which keeps its id and the tool choices for the tools it still lists
  unchanged), and until then nothing connects to it and no chat or agent is offered it. It is not a destination on
  the review step, since it sends nothing anywhere. A server already on this device keeps its own address (and the
  status learned at it), in Merge and Replace. Why: the address is the key for such a server, and a backup made
  without keys must not carry a working one. Cost: after restoring such a backup the user enters the address too,
  and on rare occasions an ordinary address that looks like a token is left out.
- **A server's tool choices and sign-in restore only with a new server.** A server already on this device
  keeps this device's on/off for each tool, approval policy and accepted hashes, and its
  sign-in (auth kind and header name, so its token stays usable), in Merge and Replace, approved or not: a backup
  can't turn a tool on, let a tool run without asking (owner, 2026-11-14, MCP-C5 B), or, unseen on the
  review step, delete its token with a keyless copy or send it in another header or as the address (REG-256,
  UNC-312). A new server, which the review step shows, brings the backup's. The one exception is a key this restore
  writes (API keys restored, the backup holding the server's key): the key comes with the sign-in it was made for,
  to the same reviewed address, so a server this device uses without a key can take the backup's (a URL-kind key
  only when it is the row's address, below). A server row that isn't well formed (a field of the wrong type, or a
  header name Settings would refuse) rejects the file as damaged (UNC-313). There is no server on/off switch
  to restore: since schema 9 a conversation turns each server on or off (owner, 2026-11-16, request 29), and
  backups write no `enabled`. An older backup's `enabled: false` on a server new to this device switches that
  server off wherever a conversation or an agent would turn it on (Chat's and the Workshop's remembered servers,
  each agent's `mcp:<id>`), as the v9 upgrade does (MCP_PLAN §6.1); on a server already here it changes nothing.
- **A server's saved status never travels.** What Buddy last learned from a server (`checked_at`, `last_error`,
  `listed_hashes`, schema v7) is this device's. A server already here keeps it when the restore leaves its
  address and sign-in unchanged; one whose address or sign-in the restore changes, and every new server, starts
  as Not checked yet until a chat or Refresh tools asks it.
- **A URL-kind secret must be the reviewed address.** For the URL kind the secret is the endpoint, so its key is
  restored only when its scheme, host, port and path equal the accepted row's URL (it may only add a query, and no
  user info); otherwise it is dropped, for an existing server and a new one alike. Without this a file could show
  one host on the review step and send every request to another. `RemoteMcpServer.fromConfig` refuses the same
  mismatch, whatever wrote the key.
- **Collection asks a declared list** (`kSecretSettingKeys`); **redaction from plain settings keeps the wider
  naming rule**. A preference that only looks like a credential (`chat.tokenLimit`) must not be diverted into the
  keys section, and an unregistered credential must not reach plain settings. `debugAuditSecretKeys` reports any
  key in between, and any MCP row whose URL holds a query or user info (`mcpServers.<id>.url`); a test keeps that
  report empty.
- **Restore routes by the reference's shape:** provider, MCP and supported search keys go to the keychain only for
  a declared, accepted destination (an MCP key only to a server that still uses a secret); the WAQI token goes
  to the keychain too, its destination WAQI's own address, which nothing changes (DOC-AB17 B); any other
  declared `kSecretSettingKeys` go back to settings. Undeclared credentials, keys for rejected/new-unapproved providers or
  MCP servers, malformed `mcp.` references and keys from declined search overrides are dropped. The same
  destination policy also guards the internal metadata importer, so it cannot bypass the file UI.
- **Optional slots are probed before reads.** Backup collection (MCP slots included), search-key enumeration and
  both import preview refreshes check `has` before reading a slot. Keyless providers and stale search-key counts
  must not trigger the file store's missing-key/re-entry notification. Present but unreadable credentials retain
  their normal error behavior.
- **Delete all data** deletes every slot the store lists plus every slot the rows name (providers, search key
  counts, `mcp_servers`) and the proxy's password and WAQI token, set or not, then empties every table,
  `mcp_servers` included.

## Passphrase

Every new backup requires at least 10 characters, uppercase and lowercase Latin letters, a digit and a symbol,
and must not use a common password. The screen and both export entry points enforce these rules, whether or
not keys are selected (owner [DATA-17 A](review/decisions/2026-10-30-owner-decisions.md)). Existing BDY3
files still import with their original passphrase; import does not revalidate it against the new policy.

## What this does not solve

A file with keys is a credential store: anyone with the file and the passphrase has the keys, and a weak
passphrase reduces it to that one string. Buddy cannot revoke what it exported; if a backup leaks, rotate the keys
at each provider. Deleting local data does not delete backups or older OS backups.

## Known limits

The preview holds the complete authenticated header. During structured restore, a **single record whose own
JSON exceeds the chunk limit** must be reassembled and decoded whole; a 1 GB chat made of ordinary turns is
instead processed chunk by chunk. Streaming within an individually oversized JSON record is the future fix.

## Open decisions

None for these policies: DATA-16 A (separate/default-keep consent), DATA-17 A (strong rules for all exports),
and DATA-20.2 A (supported native AES with compatible Dart fallback) were approved on 2026-10-30 and implemented.
Android/iOS/macOS native-plugin execution and representative device performance remain integration checks,
not new format or policy decisions. A Linux OpenSSL-reference timing comparison is reproducible with
`dart run tool/benchmark_backup_crypto.dart`; it excludes KDF, compression, disk and Flutter channel overhead
and does not predict device or whole-backup throughput.

## Verification

Tests cover: a round trip of every scope kind; a scope split at record boundaries with each chunk under the
limit (using a small test limit); a file larger than the limit spanning chunks; a shared file stored once and
restored when only one of its users is imported; importing one scope reads only its chunks (an unrelated chunk
may be corrupt); a modified index, a truncated file and an appended file refused; an oversized frame length
refused without reading it; a wrong passphrase; a BDY2 file refused as unsupported; cancellation cleaning up; and
the secrets, registry and passphrase rules above.
Additional decision coverage: keyless strong-rule gating in en/zh and both writers; original weak-passphrase
BDY3 import; default-keep/individual consent in Merge and Replace; unchanged-destination key restore; stale
approval rejection; truthful header/index and history identities; ordinary-settings endpoint/credential
filtering; cancellation during consent; native/Dart complete-file interoperability through the Flutter channel
contract backed by real OpenSSL AES-GCM; unsupported-native fallback and native/authentication failures.
Chunkwise acceptance also covers a 3+ chunk chat in Add/Skip/Update/Fork modes, ordered calls and metadata under
section-scoped Replace, and a decode observer proving at most one packet is decoded at a time. Local chat
fingerprints and comparisons use a keyset-paged, one-turn-at-a-time iterator; audio cleanup reads paths only.
Independent review regressions cover a 36-history export with bounded live planned payload and full round trip,
both source-change checks, aliased dependency records in Merge/Replace, retained-provider model replacement
under unchanged/declined/approved routes and multi-packet providers, and split Weather places/pins in both
record orders on fresh and locally pinned destinations.
