# Buddy Model Mirror Design

## Goal

Publish byte-identical copies of every local model used by Buddy to the
independent ModelScope domestic and international sites, then let Buddy choose
the fastest healthy mirror at download time without guessing the user's
location or VPN route.

## Repositories

- Domestic: `bcsoft/buddy-models` on `https://modelscope.cn`
- International: `bcsoft/buddy-models` on `https://www.modelscope.ai`

Both repositories contain the same versioned tree, manifest, licenses, and
notices. Accounts and tokens are site-specific. The two repositories share a
repo id, so the upload clears the ModelScope CLI's per-folder resume cache
before each site; otherwise a cache from one site makes the other skip every
file.

## Artifact Tree

```text
manifest.json
README.md
licenses/
models/
  speech/sensevoice/v1/
  speech/qwen3-asr-0.6b/v1/
  speech/qwen3-asr-1.7b/v1/
  speech/kokoro-en/v2/
  ocr/pp-ocrv6-small/v1/
  ocr/picodet-layout/v1/
  vad/silero/v1/
  runtime/onnxruntime/v1/
    windows-x86_64/onnxruntime.dll
    linux-x86_64/libonnxruntime.so.1.31.0
    macos-aarch64/libonnxruntime.1.31.0.dylib
  upscale/realesr-general-x4v3/v1/
  upscale/realesrgan-x4plus/v1/
```

`runtime/onnxruntime` is not Buddy's: it is the ONNX Runtime 1.31.0 library
that picos, the same owner's image viewer, loads at run time for OCR and AI
upscaling and downloads from this mirror, as Microsoft builds it for Windows
x64, Linux x64 and Apple Silicon (owner, 2026-12-08). Its catalog is
`external`: no Buddy catalog lists it, so it has no `catalogId` and Buddy's
runtime manifest leaves it out.

`upscale/realesr-general-x4v3` and `upscale/realesrgan-x4plus` are picos's
too: Real-ESRGAN's two 4x upscaling models, which upstream publishes only as
PyTorch weights, converted to ONNX by picos's `tool/upscale/convert.py`
(owner, 2026-12-09). They are `external` as well.

Buddy has no on-device chat models. The Qwen3.5 4B and 9B GGUFs were removed
from both sites, and Gemma 3 4B was never mirrored. Old downloaded files are not
automatically deleted at launch. Saved model references are restored as stored;
the retired on-device chat selection cleanup was removed. Unused downloadable
speech models can be deleted from Settings. MeloTTS (`speech/melotts-zh-en`)
was dropped when on-device read-aloud became English only, and the
pronunciation models (`pronunciation/en`, `pronunciation/zh`) when on-device
pronunciation scoring was removed, and PP-OCRv6 medium (`ocr/pp-ocrv6-medium`)
when the OCR download became PP-OCRv6 small with the Korean recognizer
(`ocr/pp-ocrv6-small`); their uploaded copies stay on both sites,
unreferenced by the app and by `tool/model_mirror/sources.json`. An installed
copy of any of them stays on the device until the user deletes it under Unused
models on disk in Settings, where the medium package reads as replaced by
PP-OCRv6 (owner, 2026-11-24).

## Preparation

The tracked `tool/model_mirror.dart` utility is the permanent maintenance entry
point for adding, updating, preparing, uploading, and verifying model mirrors.
Its source manifest, license metadata, and tests are also tracked so future
model updates use the same reproducible process.

`dart run tool/model_mirror.dart prepare` builds a gitignored staging tree. It downloads
catalog artifacts from current authoritative URLs, copies bundled layout and VAD
assets, verifies known sizes and checksums, computes SHA-256 for every staged
file, writes `manifest.json`, and packages the applicable licenses and notices.
It fails closed when any source is missing, truncated, or inconsistent.

A file published upstream only inside a release archive (a `.zip` or `.tgz`,
as Microsoft publishes ONNX Runtime) names the archive as its `url`, the file's
path inside it as `archiveMember`, and the archive's exact size and SHA-256 as
`archiveBytes` and `archiveSha256`. `prepare` downloads the archive into the
staging tree's `archives/` folder, resuming as it does any download, verifies
the whole archive, and only then extracts that one member to the file's path;
the member's own size and `knownSha256` are verified as for any file. The
archive is kept for the next run and is never published: no manifest path is
under `archives/`.

A file upstream publishes in no form that can be mirrored as it is, such as
an ONNX export of PyTorch weights, has the origin `converted`: the entry
names the script that makes it (`convertedBy`) instead of a `url`, and must
pin its `knownSha256`. `prepare --from <folder>` copies it from the folder
the script wrote and verifies its size and digest as for any file; without
`--from`, or when the script made other bytes, `prepare` stops.

`prepare --only <artifact id>` (repeatable) stages just those artifacts and
writes their manifest, which records the selection in its `only` field, so one
artifact can be added from a clean machine without fetching the whole 13 GB.

## Upload

`dart run tool/model_mirror.dart upload` requires site-scoped credentials:

```text
MODELSCOPE_CN_API_KEY
MODELSCOPE_AI_API_KEY
```

It supports `--cn-only`, `--ai-only`, `--only <artifact id>`, and `--dry-run`
and never prints tokens.
It checks nothing on the sites itself: once the CLI's uploads return, it writes
the upload receipt. Run `verify-remote` next, which compares each site's file
listing (sizes, and digests where the site publishes them) with the staged
manifest. It lists the `master` branch, which holds what was just uploaded;
the app downloads the commits its runtime manifest pins
(`generate-runtime --pin`), which `verify-remote` doesn't list.

Each site is named to the pinned CLI (`modelscope==1.35.4`) by
`MODELSCOPE_DOMAIN`, the endpoint's host: that CLI ignores
`MODELSCOPE_ENDPOINT` and, without a domain, uses the CN site whenever the repo
exists there.

A model added later can be uploaded on its own with the same `--only`:
`prepare --only <id>`, `upload --only <id>`, then `verify-remote --only <id>`.
`upload` and `verify-remote` act on that artifact's files alone, and refuse a
manifest that `prepare --only` wrote unless given the same `--only`, so a few
artifacts are never taken for the whole mirror. A targeted upload is added to
the end of the receipt's `targetedUploadAddenda` (its date, sites, a note and
its files) and leaves the rest of the receipt as it was; a full `upload`
replaces the receipt, addenda included. Before the tool did this,
`ocr/pp-ocrv6-small` was uploaded on 2026-11-21 with the CLI's own `upload` of
its folder and an addendum written by hand.

## Runtime Manifest

Each downloadable artifact has a stable ID, version, relative path, exact byte
size, SHA-256, and ordered mirror URLs for ModelScope CN and ModelScope AI.
Resolution is mirror-only: an absent catalog entry raises
`ModelNotMirroredException`, rather than using an upstream URL. Only artifacts
with a Buddy `catalogId` are in it; bundled and external artifacts are not.

## Mirror Selection

In Automatic mode Buddy probes candidate URLs concurrently with a small ranged
request, checks status, range support, total size and time to first byte, then
chooses the fastest healthy source. A user-pinned host is not probed.
A preference cache avoids repeated probes for 15 minutes. Redirects follow the HTTP client's defaults;
there is no separate redirect validation. A new probe runs when the cache
expires, or when the cached host does not serve the requested file; a network
change or VPN-route change does not trigger one. No geolocation, locale, or
timezone signal is used.

Downloads wire Range/If-Range resume. A 206 response, or a 200 response with a
matching Content-Range, can continue at the requested offset; an unknown `*`
total is accepted. When the server does not honor resume the download restarts.
SHA-256 is verified before rename, extraction, or installation.

A dropped connection moves on to the other mirror, resuming there. A download
that arrives damaged (the wrong size or the wrong SHA-256) fails without trying
the other mirror, and Try again starts on the same host while the preference
lasts; the user picks the other host in Settings › General › Model downloads
(owner, 2026-11-30, SPEECH-57.1 B). The damaged download's error says so
where it is kept: its toast stays "The download was damaged. Try again.",
and the copy in Notifications adds "or choose another mirror in Settings →
General → Model downloads", its "Settings → General" a link to the page
(owner, 2026-12-01, BD-SPEECH-57.1 C).

## Licensing

Each mirrored family retains its upstream license, attribution, and conversion
or quantization notices. Qwen, Qwen-ASR, pronunciation exports, PP-OCRv6, and
PicoDet include Apache-2.0 notices; SenseVoice includes the FunASR model
license; Kokoro includes Apache and dataset attribution; Silero retains its
MIT notice. ONNX Runtime carries Microsoft's MIT license and the
`ThirdPartyNotices.txt` from its release archives, and a NOTICE naming each
archive, its SHA-256 and the member taken from it. The Real-ESRGAN upscaling
models carry Real-ESRGAN's BSD-3-Clause license and a NOTICE naming the
weights each was converted from and how. Gemma is excluded.

## Verification

Preparation and upload are independently resumable and idempotent. Tests cover
manifest determinism, source probing, ignored-range behavior, corrupt mirrors,
checksum failure, resume rules and winner changes after cache expiry, archive
members (a zip or tarball member staged, a wrong archive digest or a missing
member refused), converted files (copied from `--from`, refused without it or
with another digest), the `--only` selection, and a targeted upload's addendum.
There is no launch or read-time cleanup of retired on-device chat selections.
