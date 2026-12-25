# Buddy — Cross-Platform AI Assistant: Architecture

> Historical June 2026 architecture draft, superseded in part (2026-10-30).
> This is a record of intent, not the current implementation contract. Current
> behavior is documented in the user guide and PRIVACY.md. In particular:
> - LLM tool loops allow 10 rounds. Overload errors get one pre-content retry
>   with cancellable backoff; context overflow offers explicit same-model summary
>   recovery in a new chat. No automatic trimming or generic network retry exists.
> - Speech uses sherpa-onnx and configured cloud adapters, not speech_to_text,
>   flutter_tts or Whisper plugins. There are no built-in agents.
> - Backups are always-encrypted BDY3 .bbk indexed frame streams, portable version 8,
>   using PBKDF2-HMAC-SHA256 (600,000 rounds), not Argon2id or plaintext
>   ExportEnvelope files. No separate raw-database Backup/Restore mode exists.
> - Credential protection follows PRIVACY.md §3, not the specific enclave or
>   EncryptedSharedPreferences guarantees below. The database schema is version 10
>   (§5.7); the CI migration/golden-test claims below are not implemented guarantees.
>   §6.1's "never in the Drift DB" holds: API keys and the WAQI weather token
>   live in the secure key store, the token since a launch moved it there from
>   the settings table, where earlier builds kept it (`waqi_token_store.dart`;
>   owner, 2026-11-30, DOC-AB17 B); a pre-upgrade copy keeps it until it expires.
> - An Incognito chat writes no session or message rows, but it is not
>   "never written to Drift" (§9.8, §5's `incognito` comment): its pictures
>   and files are saved in `attachments/` with attachment rows, their ids
>   noted under `attachments.incognito`, until the chat ends (§5.5).
> - There is no redacting logger, ring buffer or "export diagnostics" action
>   (§6.4, §11.1): release builds log nothing, debug builds write plain lines
>   to `logs/buddy.log` (`lib/core/log.dart`), and diagnostics export was
>   removed (APP-08).
> - Chat uses markdown_widget. ToolCall chips, a token meter, edit-and-resend,
>   file_picker, pdfx and video_player in this draft are not current features.
>   Japanese Han/kana runs use the system's Japanese fallback across emphasis,
>   comma-separated names and search highlights. Document detection requires
>   at least two kana and a 20% kana share outside local quotations, without
>   clearly Chinese (Simplified-only) phrases or Han-only prose making up a
>   fifth of the reply; tables, headings, lists, labels and dates don't count.
>   Mixed blocks keep local punctuation boundaries so a Japanese word does not
>   reclassify Chinese paragraphs.
> - Linux/Windows file opens wait in a native inbox until Dart drains it, then
>   import UIs run one at a time. iOS document-provider reads are coordinated
>   off the main thread with security access held through the stream copy.
> - Restart result messages wait for the new app/messenger to attach after
>   database readiness, not for a fixed number of frames. A newer restart
>   supersedes an older undelivered result.
> - Delete all data retires the download coordinator and model managers, joining
>   downloads, extraction, activation and bundled OCR installs before deleting
>   database/files. Provider disposal also retires managers.
> - §9.3 (Translate and on-device OCR) records the pipeline as shipped in July
>   and August 2026; docs/IMAGE_TRANSLATION_DESIGN.md is the current design.
>   Translate is a tool with no modes, under Tools by default; Auto is a
>   source only, the target falling back to English. OCR uses PP-OCRv6 small
>   with the Korean recognizer (IMG-1 A, IMG-3 A), the medium package retired;
>   `groupIntoParagraphs` is gone; the worker is prewarmed when pictures are
>   picked or the OCR tool opens; lines carry their angle and corners, and
>   tilted text is drawn along its axis. OCR shares sherpa's ONNX Runtime on
>   Android, Linux and Windows only: iOS links its own `onnxruntime-c` pod
>   and macOS bundles dart_onnx's ORT 1.27.0 (`7203b4cd`), each isolated from
>   sherpa's, so two runtimes run there and §9.3.1's "a second ORT copy
>   crashes the app" does not hold for them.
> - Dynamic color, a bundled CJK font, app-wide multi-pane layout and crash
>   capture are not implemented. Only Workshop splits at widths ≥900 px.
>   RTL has limited tests, not an app-wide test pass; literal enforcement is
>   a test, not a lint. Remaining sections preserve the original proposal.

---

## 1. Product Definition

### 1.1 Vision

Buddy is a personal, **bring-your-own-key** AI assistant that feels like one
polished app across every device a person owns. It unifies the three things
people actually reach an assistant for — **conversation, image creation, and
language** — behind a single elegant surface, and it stays useful with nothing
more than a user's own provider key. Where most clients lock you to one vendor,
Buddy treats *the model* as a swappable detail and *the experience* as the
product. The UX north star is Tencent **元宝 (Yuanbao)**: an omni-modal input bar,
hands-free voice, rich interactive answers, and a square of ready-made agents.

### 1.2 Core capabilities

Buddy delivers three primary experiences, each described in detail later:

- **Converse** — fluid streaming chat with any configured model, including
  visible reasoning, tool use, file/image input, and the freedom to swap the
  underlying model mid-conversation. *(→ §9.1)*
- **Create** — generate images from a prompt and refine them iteratively through
  natural follow-ups. *(→ §9.2)*
- **Translate** — move meaning across languages for typed text, the text inside
  images, and spoken audio. *(→ §9.3)*

### 1.3 What makes it different

These are the properties that shape the architecture; the rest of the document
exists to deliver them.

| Property | What it means for the user | Design home |
|----------|----------------------------|-------------|
| **Any provider, any model** | Plug in OpenAI, Anthropic, Google, or any OpenAI-compatible endpoint; organize models with your own colored **tags** so you can filter and pick them by group | §4, §5 |
| **Local-first & private** | Keys live in the OS secure enclave; provider calls go straight from the device; nothing about prompts or keys is sent to us | §2.5, §6 |
| **Portable setup** | Your providers, models, tags, agents, and settings export to one file (optionally encrypted) and import on another device | §6.3 |
| **Speaks and listens** | On-device, offline-capable speech in and out, with an optional high-fidelity cloud tier and a hands-free voice mode | §8 |
| **Knows the live web** | Pluggable web-search providers feed grounded, cited answers | §9.5 |
| **Has a cast of agents** | Ship-with and user-built agents (persona + tools + reference docs) launchable from an Agent Square | §9.7 |
| **Extensible by design** | Every major capability — providers, tools, draw/translate/speech/search backends, output cards — is a typed extension point | §7 |
| **Beautiful & consistent** | One design system, identical and CJK-correct on all five platforms | §10 |

### 1.4 Principles

- **One codebase, five platforms.** No per-platform forks of business logic.
- **The model is a detail, the experience is the product.** History, UI, and
  features are vendor-agnostic; only a thin adapter knows any vendor's wire format.
- **Trust the OS for secrets.** Lean on platform secure enclaves rather than
  rolling our own at-rest crypto (we add crypto only for portable export).
- **Make capabilities pluggable, keep the core small.** First-party features are
  built *through* the same extension points third-party additions would use.
- **On-device first, cloud when it's worth it.** Default to private/offline paths;
  reach for cloud only for quality the device can't match.
- **Debug tools live in the repo, not in throwaway scratch.** Every diagnostic
  tool we build (OCR box visualizers, model-capability probes, GPU/context
  checks, etc.) goes under `debug_tools/`, is tracked in git, and is documented
  in [`debug_tools/README.md`](../debug_tools/README.md) so it can be re-run
  later. Tools **import the app's real code** (e.g. `lib/services/ocr/`) rather
  than copying it — a debug tool that duplicates production logic will drift and
  lie about what the app does, so drift is not allowed.

### 1.5 Scope boundaries (v1)

- **No Buddy-operated cloud.** No hosted sync server, no account/login — identity
  is simply the device plus the user's keys. (A future sync option would ride on a
  *user-supplied* backend; see §9.9.)
- **Buddy is a client, not a model host.** No fine-tuning or self-hosted
  inference (though it can talk to a user's local/self-hosted endpoint).
- **Single-user, single-device sessions.** No real-time multi-user collaboration.
- **Plugins are trusted, in-app extension points** in v1 — not an untrusted
  third-party code-execution marketplace (see §7).
- **Five platforms in v1; HarmonyOS NEXT is a post-v1 target.** See §2.7. (Older
  HarmonyOS ≤ 4 runs the standard Android build already; only the AOSP-free
  HarmonyOS NEXT needs the separate toolchain we defer.)

### 1.6 The `aihub` reference repo (reference only — no code reuse)

`aihub` is consulted as a **design reference only**; **none of its code is reused**
in Buddy (it is Python + vanilla JS; Buddy is Dart/Flutter). It is three
disconnected surfaces (Python CLI, vanilla-JS Chrome extension, iPhone PWA) with
**zero shared code** and a model catalog **duplicated three times**. Provider
routing is done by string-matching model IDs
(`idLower.includes('claude-opus')`) through a *single* OpenAI-compatible gateway
with *one* key.

**Patterns worth re-implementing in Dart (ideas, not code):**
- The model **capability schema** (which flags a model config needs).
- The **multi-round tool-call loop** (up to N rounds with tool results fed back).
- **History compaction** as a concept (summarizing old turns instead of carrying
  unbounded history) — though Buddy triggers it *reactively* on a provider
  context-limit error, with no live per-token budget tracking (§4.6).
- The **image-gen request shape** (modalities + image config).
- The **attachment handling** (MIME classification, image auto-resize).
- Empirically-verified aspect-ratio / image-size lists for image models.

**Anti-patterns to explicitly avoid:**
- Single gateway + single key → Buddy uses a **provider-adapter layer** with
  **per-provider key storage** (the core of the "general" requirement).
- Duplicated hardcoded catalogs → **one typed schema**, one source of truth.
- ID-string provider detection → an explicit **`providerKind` discriminated
  union** dispatched to adapters.
- Per-surface ad-hoc state → a single reactive state layer (§10.2).

---

## 2. Framework Decision — **Flutter (committed)**

**Decision: Buddy is built on Flutter (Dart), single codebase for all five
platforms.** This was chosen over Tauri v2 + React/TS after a full tradeoff
analysis, given two project constraints that proved decisive:

1. **"Plugins" are trusted, app-level extension points — not an untrusted
   third-party code ecosystem.** This removes Tauri's single biggest structural
   advantage (a WASM/Extism sandbox to isolate untrusted code). With trusted
   in-app modules, an internal extension architecture (interfaces + registry)
   serves equally well in either framework — so the sandbox no longer justifies
   the WebView's costs.
2. **On-device / offline voice matters a lot.** Flutter has mature, uniform,
   all-platform native STT/TTS packages; Tauri would require hand-written
   per-platform Rust↔Swift/Kotlin audio bridges and awkward mic-through-WebView
   streaming. This was an explicit switch-trigger.

### 2.1 Why Flutter wins under these constraints

| Axis | Winner | Rationale |
|------|--------|-----------|
| On-device/offline voice | **Flutter** | `speech_to_text`, `flutter_tts`, `record` wrap native OS speech APIs across platforms; Tauri has no batteries-included equivalent |
| 5-platform maturity (esp. iOS) | **Flutter** | All five battle-tested; Tauri's iOS/mobile is its youngest, riskiest surface |
| UI consistency + CJK | **Flutter** | Own rendering engine (Impeller) → pixel-identical UI and reliable CJK across all platforms |
| Untrusted-plugin isolation | n/a | **Not required** — plugins are trusted/first-party |
| Secret storage at rest | Tie | `flutter_secure_storage` = full parity with OS enclaves |
| Encrypted config export | Tie | App-level crypto, framework-agnostic |
| Binary size | Tauri | Real but not decisive for this app class |
| JS code reuse from aihub | Tauri | **Irrelevant** — we are not reusing aihub code |

### 2.2 Costs we are knowingly accepting (Flutter)

- **Linux secure storage** depends on a running `libsecret`/DBus secret service
  (GNOME Keyring/KWallet). Headless or bare-WM Linux can fail to store keys —
  we handle this with a graceful fallback (§8.3). Flatpak builds must bundle the
  Freedesktop runtime so `libsecret` is present.
- **Desktop STT gap.** Native `speech_to_text` covers iOS/Android well but **not
  Windows/Linux**. We fill the desktop gap with offline **whisper.cpp** (via FFI)
  and/or cloud STT (§9.4).
- **Larger binaries** than Tauri (bundled engine). Acceptable.
- **One process per user data directory.** Startup takes a nonblocking exclusive
  lock on `instance.lock` in the private application-support directory before
  opening SQLite or API-key storage. The process retains the lock across provider
  reloads and data wipes; a wipe preserves the lock file and its open handle.
  Kernel ownership releases on process exit or crash; the file's presence alone
  does not mean another process is running. Native desktop activation/file
  forwarding is best effort, not the data-ownership boundary. Linux without a
  session bus falls back to this filesystem guard.

### 2.3 The one risk to retire early

Flutter's least-loved target is **Linux desktop** (GTK/Wayland edge cases +
secret-service dependency). **Week-1 spike:** build and run on a real Linux
desktop and verify (a) `flutter_secure_storage` read/write against the keyring,
(b) a streaming SSE call to `api.openai.com`, (c) mic capture + TTS playback. If
those pass, the Linux risk is largely retired.

### 2.4 Verified 2026 facts that constrain the design

- **flutter_secure_storage** (v10.2+) wraps: iOS/macOS **Keychain** (Secure
  Enclave option), Android **EncryptedSharedPreferences** (RSA-OAEP + AES-GCM),
  Windows **DPAPI**, Linux **libsecret**.
- **Native STT** — `speech_to_text` wraps `SFSpeechRecognizer` (iOS/macOS, with
  on-device mode) and Android `SpeechRecognizer`; **no Windows/Linux native
  support** (use whisper.cpp/cloud there).
- **Native TTS** — `flutter_tts` wraps `AVSpeechSynthesizer` (iOS/macOS),
  Android `TextToSpeech`, Windows SAPI/WinRT, and Linux `speech-dispatcher`/
  `espeak`. Native TTS is good on mobile/Windows/macOS; **Linux requires a host
  speech service and has weak voices**, so cloud TTS is the recommended Linux path
  (§8.2).
- **Offline desktop STT** — `whisper.cpp` via Dart FFI (`whisper_ggml` /
  `whisper_flutter_new`); model files 50 MB–1.5 GB.
- **Cloud voice** — OpenAI Whisper API (STT); ElevenLabs / OpenAI (TTS) — pure
  HTTP, fits BYO-key, powers the immersive voice mode.
- **Provider CORS does not apply** — Flutter uses a native HTTP client (`dio`/
  `http`), not a browser, so there is **no CORS / mixed-content constraint** when
  calling `api.openai.com`, `api.anthropic.com`, Gemini, or a `localhost` model.
  (Anthropic's `anthropic-dangerous-direct-browser-access` header is *not*
  needed.)
- **LLM orchestration** — Dart packages exist (`langchain_dart`, vendor SDKs),
  but Buddy implements **its own thin provider-adapter layer** (§6) for full
  control over streaming, reasoning deltas, and tool calls rather than depending
  on a heavy abstraction.

### 2.5 Secrets discipline (a code boundary, not a memory boundary)

> **All credential reads and provider HTTP go through one place — the
> `LlmService` adapter layer.** UI, agents, and feature controllers request
> completions through this service rather than touching keys or HTTP directly.
> This centralizes retries/timeouts/cancellation and keeps secrets in one
> auditable module.

**Be honest about what this is.** Buddy is a **single-process** Flutter app: there
is no memory isolation between modules. Any in-process Dart code — including a
"trusted" plugin — *can* read `flutter_secure_storage` or construct its own `dio`
client. So this rule is a **code-organization discipline, mechanically enforced
by tooling**, not a runtime security boundary:

- **Enforcement:** a custom lint / `import_lint` rule forbids importing
  `flutter_secure_storage`, `SecureKeyStore`, or raw HTTP clients **outside**
  `data/secure/` and `services/llm/` (+ the other service backends that legitimately
  need keys). A CI grep-gate fails the build on violations.
- **Trust model:** because v1 plugins are first-party/compiled-in (§7), they are
  **inside the trusted computing base (TCB)** — we rely on review + the lint
  boundary, not sandboxing, to keep them honest. The day plugins become
  untrusted/dynamic (§7.4), this discipline is *insufficient* and a real sandbox
  (isolate/WASM) becomes mandatory. That trade is called out where it matters.
- **What this does buy us:** one auditable choke point for secret handling, easy
  redaction, and a single implementation of streaming/resilience — real
  engineering value, just not a security guarantee against in-process code.

### 2.6 Committed core stack

| Concern | Choice |
|---------|--------|
| Framework / language | **Flutter + Dart** |
| State management | **Riverpod** (§10.2) |
| Local DB (sessions/messages/agents) | **Drift** (SQLite, typed, cross-platform) |
| Secret storage | **flutter_secure_storage** (OS enclaves) |
| HTTP / streaming | **dio** + SSE line parsing |
| Markdown / code / math | `flutter_markdown` (+ custom builders), `flutter_highlight`, `flutter_math_fork` (KaTeX) |
| Voice STT | `speech_to_text` (mobile native) + `whisper` FFI (desktop) + cloud |
| Voice TTS | `flutter_tts` native (mobile/Win/macOS; Linux caveat) + `CloudTts` (quality tier / Linux fallback) |
| On-device OCR (Translate image) | Downloadable PP-OCRv6 small with the Korean recognizer (ONNX; IMG-1 A, IMG-3 A) via a **`dart_onnx` fork** that binds to sherpa's ONNX Runtime on Android, Linux and Windows; iOS links its own `onnxruntime-c` and macOS bundles dart_onnx's ORT 1.27.0 (`7203b4cd`). See §9.3.1 |
| Attachments | `file_picker`, `image_picker`, image resize, `pdfx`/`video_player` for preview |
| Routing | `go_router` |
| Crypto (config export) | `cryptography` (AES-GCM + Argon2id KDF) |

### 2.7 HarmonyOS NEXT (post-v1 target)

HarmonyOS is a **planned sixth target, deferred to post-v1**. It is feasible
today and the design needs no changes to accommodate it, but it carries a
separate build pipeline we don't want to absorb into the initial launch.

**Two distinct cases:**
- **HarmonyOS ≤ 4** embeds the AOSP runtime → the **standard Android build runs
  as-is**. Nothing to do.
- **HarmonyOS NEXT (v5+, "纯血鸿蒙")** removed AOSP → an APK won't run; it needs a
  native `.hap` built with Huawei's Flutter fork.

**The HarmonyOS NEXT path (when we take it):**
- **SDK:** the OpenHarmony SIG fork [`openharmony-sig/flutter_flutter`](https://gitee.com/openharmony-sig/flutter_flutter)
  (Huawei/Hoperun/Tencent-maintained; tracks Flutter stable). No official Google
  support exists.
- **Toolchain:** DevEco Studio + BiSheng JDK 17 + OHPM + Hvigor; `flutter build hap`;
  FVM to select the `ohos` SDK branch — a **parallel CI/CD runner**.
- **Plugins:** OHOS ports wired via `pubspec.yaml` `dependency_overrides`. Our
  core plugins are already ported: `flutter_secure_storage_ohos` (routes to
  **HUKS/TEE** — strong hardware-backed key storage), sqflite/drift,
  `path_provider_ohos`, `file_picker_ohos`, speech via HarmonyOS `CoreSpeechKit`;
  pure-Dart `dio` works unchanged.
- **Known limitation:** HarmonyOS native **offline TTS currently favors `zh-CN`**;
  for other languages we fall back to the cloud TTS tier (§8.2).

**Why the architecture is already HarmonyOS-ready:** every committed plugin in
§2.6 has a maintained OHOS port, and the secret-storage and DB abstractions
(§6, §5) sit behind interfaces, so adding HarmonyOS is a build-pipeline and
override exercise, not a redesign.

---

## 3. Layered Architecture

Buddy is organized in four layers. Dependencies point **downward only**; nothing
in a lower layer imports an upper layer.

```
┌──────────────────────────────────────────────────────────────┐
│  UI layer            screens, widgets, output cards, voice UI  │  Flutter widgets
├──────────────────────────────────────────────────────────────┤
│  Application layer   controllers / Riverpod notifiers          │  orchestration,
│                      (ChatController, DrawController, …)        │  no provider HTTP
├──────────────────────────────────────────────────────────────┤
│  Domain / Services   LlmService, SpeechService, SearchService, │  the ONLY layer that
│                      ImageService, AgentRunner, PluginRegistry  │  touches keys + HTTP
├──────────────────────────────────────────────────────────────┤
│  Data layer          Drift DB, SecureKeyStore, ConfigRepo,     │  persistence +
│                      provider adapters, file/attachment store   │  secrets at rest
└──────────────────────────────────────────────────────────────┘
```

**Key discipline (from §2.5):** by convention — enforced via lint/CI, not a memory
boundary — only the domain-services layer (the provider adapters reached through
`LlmService`) reads decrypted API keys. The UI and application layers pass
*requests* and receive *streamed results*; they never import the key store or a
raw HTTP client.

---

## 4. Provider-Adapter Layer (`LlmService`)

This is the heart of the "general models" requirement. Instead of routing by
model-ID string matching, Buddy dispatches on an explicit **`providerKind`** to a
**`ProviderAdapter`** that knows one vendor's wire format. Adding a new vendor =
adding one adapter; everything above is untouched.

### 4.1 The adapter contract

```dart
/// One vendor's wire protocol. Stateless; receives credentials per call.
abstract interface class ProviderAdapter {
  ProviderKind get kind;

  /// Streaming chat completion. Emits normalized events; never throws raw
  /// vendor errors (maps them to LlmError). Honors [cancelToken].
  Stream<LlmStreamEvent> streamChat(LlmRequest request, ProviderCredentials creds,
      {required CancelToken cancelToken});

  /// One-shot (non-streaming) completion — used for titling, classification.
  Future<LlmResponse> complete(LlmRequest request, ProviderCredentials creds);

  /// Image generation / edit, where the vendor supports it.
  Stream<ImageGenEvent> generateImage(ImageRequest request, ProviderCredentials creds,
      {required CancelToken cancelToken});

  /// Validate a key + base URL (used by the "Test" button in settings).
  Future<ProviderProbeResult> probe(ProviderCredentials creds);
}

enum ProviderKind { openai, anthropic, googleGenAI, openAiCompatible }
```

The normalized **`LlmRequest`** carries the cross-vendor fields plus a typed
**escape hatch** for features that don't normalize cleanly:

```dart
class LlmRequest {
  final List<Message> messages;
  final String modelApiName;
  final List<ToolSpec> tools;
  final double? temperature;
  final int? maxOutputTokens;
  final ResponseFormat responseFormat;   // text | jsonObject | jsonSchema(schema)
  final ReasoningEffort? reasoning;       // minimal | low | medium | high | xhigh | max; null = Auto
  final bool reasoningEnabled;           // false = Off (not an effort level)
  final ProviderOptions options;          // per-providerKind escape hatch (below)
}

/// Vendor-specific knobs that intentionally do NOT normalize. Each adapter reads
/// only its own slice and ignores the rest — so adding a vendor feature never
/// touches the shared request shape.
class ProviderOptions {
  final AnthropicOptions? anthropic;   // e.g. promptCaching (cache_control breakpoints)
  final OpenAiOptions? openai;         // e.g. parallelToolCalls, serviceTier
  final GeminiOptions? gemini;         // e.g. safetySettings, thinkingBudget
  final Map<String,dynamic>? raw;      // last-resort passthrough merged into the body
}
```

This solves the features the §4.3 matrix can't express uniformly: **Anthropic
prompt caching**, **OpenAI JSON/structured output** (also surfaced via the
first-class `responseFormat`), and **Gemini `safetySettings`** (which otherwise
silently block content — Buddy ships sane defaults and exposes them per request).

#### Reasoning effort levels

Buddy has one ordered six-level vocabulary: `ReasoningEffort { minimal, low,
medium, high, xhigh, max }`. Every visible effort value uses
`reasoningEffortLabel`: **Min / Low / Med / High / XHigh / Max** in English,
**最小 / 低 / 中 / 高 / 超高 / 最大** in Chinese. Wire identifiers are for
requests and persistence, never status bars, pickers, chips, capability/probe
results or override warnings. **Off** is `reasoningEnabled=false`; **Auto** is
null (the model default). Neither is a seventh level.
Auto omits the effort field on every route; only `summary: auto` (OpenAI
Responses) or `includeThoughts` (Gemini) is still sent.

Pickers offer Auto followed only by supported levels, intersecting the
model-family profile with manual/probed capabilities and learned rejections
(`availableReasoningEffortsForModel`); unsupported levels are not listed. When
no restriction is known, Auto and all six levels are offered. A stored preference
is retained across agent presets, persistence and model switches; the displayed
and transmitted value is resolved to a supported tier. Unsupported Min becomes
Low when Low is available; a model whose lowest tier is higher uses that tier.
Unknown models also obey probed/learned exclusions before requests and retries.

| Provider/model family | Routing and supported controls |
| --- | --- |
| OpenAI GPT-5 / mini / nano | Min, Low, Med, High; XHigh/Max → High. |
| GPT-5.1, o1/o3/o4 | Low, Med, High; Min → Low; XHigh/Max → High. |
| GPT-5.2–5.5 | Low, Med, High, XHigh; Min → Low; Max → XHigh. |
| GPT-5.6 and GPT-6+ | Low, Med, High, XHigh, Max; Min → Low. Pro/Codex variants can have narrower profiles. |
| Compatible gateways | Same routed model profile (namespace stripped); unknown endpoints use their capabilities. Qwen/Kimi K2 omit `reasoning_effort` and retain their separate thinking toggle. |
| Claude adaptive | Picker: Low/Med/High/Max. Min → Low, saved XHigh → High (shown as High); existing `output_config.effort` routing is retained, not a claim that vendors lack `xhigh`. The adapter and picker share `usesClaudeAdaptiveThinking` (4.7+, 5+ recognized Claude families). |
| Claude legacy budgets | Picker: Low/Med/High/Max on every route, as for adaptive Claude; a saved XHigh resolves (and is shown) as High, since compatible gateways send `high` and XHigh would share Max's budget. Min and Low use 2,048 tokens; Med 8,192; High 16,384; Max 32,768, subject to the shared output ceiling. |
| Gemini level models | XHigh/Max → High. Pro, Gemini 4+, and 3.7+ Flash (not Flash-Lite): Min → Low. Other Flash models retain Min. 3.1 Flash Image/Flash-Lite Image support Min/High; Nano Banana has Min/Med/High (Low → Med). |
| Gemini 2.5 budgets | Min → Low (2,048 tokens); Med 8,192; High 24,576; XHigh/Max 32,768. |
| DeepSeek V4 / Kimi K3 | Low/High/Max; Min → Low; Med/XHigh → High. |

`ReasoningProfile` defines family routing for OpenAI Chat and Responses,
including compatible gateways; native Anthropic and Gemini adapters translate
their effort/budget controls. Capability-aware normalization and the learned
unsupported-value retry use the same model profile without overwriting the
saved preference. Existing XHigh/Max provider semantics remain distinct.

LLM adapters validate a saved Base URL at their transport boundary through
`requireLlmBaseUrl`, not when saving drafts. Malformed OpenAI, Anthropic and
Gemini addresses emit a `StreamError` with `LlmErrorKind.badRequest` and
`providerCode: invalid_base_url`, which the shared presenter maps to the same
localized provider-edit remedy. Endpoint security refusals retain
`EndpointSecurityException` and their distinct security explanation; ordinary
network failures are not relabelled as URL syntax failures.
Missing destinations share the same `invalid_base_url` remedy. Every
key-bearing HTTP client disables automatic redirects; provider redirect
failures expose only the destination origin and request a Base URL update.
Deepgram cloud STT uses the shared `NoRedirectHttpClient` to disable redirects
before applying upgrade headers. Its HTTP pool closes after the handshake; the
upgraded socket remains live. Draw catalogs reapply credential policy to saved
provider endpoints before using keys.

Assistant replay uses `TextPart.replayResponses`: completed native messages
retain phase/refusal data, and an uncovered visible tail is appended as plain
output text. The native messages must appear in the visible reply in order,
separated only by whitespace (such as the paragraph break `LlmService` adds
after a tool round, which is not model output). If they don't (for example
after Continue), the whole visible reply is replayed as plain output text
instead, so no text is lost.


Sources: [OpenAI latest-model guide](https://developers.openai.com/api/docs/guides/latest-model),
[GPT-5](https://developers.openai.com/api/docs/models/gpt-5),
[GPT-5.1](https://developers.openai.com/api/docs/models/gpt-5.1),
[GPT-5.2](https://developers.openai.com/api/docs/models/gpt-5.2),
[GPT-5.5](https://developers.openai.com/api/docs/models/gpt-5.5),
[GPT-5.6 Sol](https://developers.openai.com/api/docs/models/gpt-5.6-sol),
[Claude thinking](https://platform.claude.com/docs/en/build-with-claude/thinking),
[Gemini thinking](https://ai.google.dev/gemini-api/docs/generate-content/thinking).

### 4.2 Normalized stream events (vendor-agnostic)

Every adapter translates its vendor's SSE frames into this **single event union**,
so the UI renders chat the same way regardless of provider. This is what lets
reasoning/thinking, tool calls, and text all flow through one pipeline.

```dart
sealed class LlmStreamEvent {}

class TextDelta        extends LlmStreamEvent { final String text; }
class ReasoningDelta   extends LlmStreamEvent { final String text; }   // thinking
class ToolCallStart    extends LlmStreamEvent { final String id, name; }
class ToolCallArgsDelta extends LlmStreamEvent { final String id, jsonChunk; }
class ToolCallEnd      extends LlmStreamEvent { final String id; }
class ImagePart        extends LlmStreamEvent { final Uint8List bytes; final String mime; }
class UsageReport      extends LlmStreamEvent { final int promptTokens, completionTokens; }
class StreamError      extends LlmStreamEvent { final LlmError error; }
class StreamDone       extends LlmStreamEvent { final FinishReason reason; }
```

Each adapter maps its vendor's error codes into one **normalized error kind**, so
upper layers (and the compaction retry in §4.6) never branch on vendor-specific
strings:

```dart
class LlmError implements Exception { final LlmErrorKind kind; final String message; final int? httpStatus; }

enum LlmErrorKind {
  contextLengthExceeded,   // -> triggers compaction + single retry (§4.6)
  authInvalid, rateLimited, quotaExceeded,
  contentFiltered, badRequest, network, timeout, server, unknown,
}
```

### 4.3 Per-vendor mapping (how each adapter normalizes)

| Concern | OpenAI adapter | Anthropic adapter | Google GenAI adapter | OpenAI-compatible |
|---|---|---|---|---|
| Endpoint | `POST /v1/chat/completions` (v1 default; Responses API deferred) | `POST /v1/messages` | `:streamGenerateContent` | configurable base URL + `/chat/completions` |
| Auth header | `Authorization: Bearer` | `x-api-key` + `anthropic-version` | `?key=` or `x-goog-api-key` | `Authorization: Bearer` (configurable) |
| Stream framing | `data:` SSE lines, `[DONE]` sentinel | typed SSE events (`content_block_delta`, etc.) | JSON stream chunks | `data:` SSE lines |
| Reasoning/thinking | `reasoning`/o-series reasoning summary | `thinking` content blocks | `thinking`/thought parts | passthrough if present |
| Tool calls | `tool_calls` deltas | `tool_use` blocks | `functionCall` parts | `tool_calls` deltas |
| Images | image content parts / Images API | image content blocks | `inlineData` parts | passthrough |
| Multimodal input | `image_url` / file parts | `image`/`document` blocks | `inlineData` parts | passthrough |

The adapter is the **only** place a vendor quirk lives. No `if (modelId.contains(...))`
anywhere above this layer.

### 4.4 `LlmService` (the single entry point)

```dart
class LlmService {
  final Map<ProviderKind, ProviderAdapter> _adapters;
  final SecureKeyStore _keys;       // decrypts on demand, never caches in plain
  final ProviderRepo _providers;    // user-configured providers + models

  /// Resolves model -> provider -> adapter, injects credentials, runs the
  /// tool loop. History is sent as-is; compaction happens only on a
  /// context-limit error and retries once (§4.6).
  Stream<LlmStreamEvent> chat(ChatTurnRequest req, {CancelToken? cancel}) async* {
    final ctx = await _resolve(req);   // model + adapter + decrypted creds (here only)
    try {
      yield* _runWithToolLoop(ctx, _withStoredSummary(req), cancel);
    } on LlmError catch (e) when (e.kind == LlmErrorKind.contextLengthExceeded) {
      final compacted = await _compactor.compact(req.sessionId, req.messages, ctx.model);
      yield* _runWithToolLoop(ctx, compacted, cancel);   // retry ONCE
    }
  }
}
```

> **Compaction is reactive, not preventive.** Buddy does *not* maintain a running
> per-token context meter (the aihub approach) and does *not* pre-trim before
> sending. It sends the conversation, and **only if the provider returns a
> context-limit error** does it summarize older turns and retry once (§4.6). This
> is simpler, vendor-agnostic (no per-model tokenizer), and authoritative (the
> provider, not a guess, decides when we've overflowed).

The **tool loop** (`_runWithToolLoop`) re-issues the request up to `maxToolRounds`
when the model emits tool calls, executing each tool (web search, plugin tools,
agent tools) and feeding results back — emitting normalized events throughout.
This single loop powers chat, agents, and web search alike.

### 4.5 Credentials & model switching

- `ProviderCredentials { apiKey, baseUrl, extraHeaders }` is constructed **per
  call** from the secure store; never stored in a provider/model object and never
  logged.
- `ProviderCredentialsService.probeEdit` delegates Deepgram cloud-speech
  credential validation to `DeepgramSpeechAdapter.probeCredentials`,
  using documented `GET /v1/auth/token` with Token auth, not public `/v1/models`.
  Regional hosts and custom relays retain their destination, port and prefix.
  Structured `INSUFFICIENT_PERMISSIONS` at 401/403 returns authenticated-but-limited;
  `INVALID_AUTH`/other 401s return the existing invalid-key error. Cancellation
  shares the originating Test ticket. Browse still uses its catalog endpoint.
  Sources: [authentication test](https://developers.deepgram.com/guides/fundamentals/authenticating),
  [error distinctions](https://developers.deepgram.com/docs/errors).
- Search endpoint-security warnings deduplicate by engine within the existing
  five-second notification window; different engines keep separate notices.
- **Mid-session model switching** is trivial here: a message carries
  a `modelRef`; switching only changes which provider/adapter/creds the *next*
  turn resolves to. History stays provider-agnostic because it's stored as
  normalized messages, not vendor payloads. Each assistant message records the
  `modelRef` that produced it (shown as a small badge in the UI).

### 4.6 Explicit context-overflow recovery

The provider's normalized `contextLengthExceeded` error is surfaced on the failed
reply. **Continue in a new chat with a summary** is an explicit user action,
not an automatic retry or a silent history rewrite. `ChatController` asks the
same model to summarize bounded conversation excerpts (including attachments),
merging each excerpt into the previous summary. This avoids submitting the
already-overflowing transcript in one request. Summary errors are reported;
there is no fabricated fallback summary.
Text attachments are expanded before chunking, never reattached wholesale to
each summary request. Binary documents are preflighted against a conservative
model-context budget; an oversized document that cannot be safely divided gets
an explicit filename-specific error instead of being omitted.

Summary jobs share background execution ownership with replies. Completed
excerpts and partial output are checkpointed separately from source messages;
the action can resume the checkpoint after suspension or app restart. Progress
is device-local, excluded from settings backup/restore, and cleared when its
source chat or all app data is deleted. Incognito progress remains memory-only.
Offscreen completion clears the source's busy state; late cancelled cleanup
cannot overwrite a newer turn. Changing the source or model budget starts a
fresh recovery rather than skipping excerpts from an obsolete checkpoint.


On success, a new chat is seeded with the summary and opened. The original
session, prompts, replies and version history remain unchanged. Subsequent
prompts in the new chat use the summary as ordinary context. A user can instead
switch to a model with a larger context window. No live token meter, trimming,
utility-model substitution or automatic compaction is used.

### 4.7 Resilience: retries, backoff, and interrupted streams

`contextLengthExceeded` (§4.6) is one of several normalized errors; this section
defines the behavior for **all** of them. Resilience lives in `LlmService` so
every feature inherits it.

**Retry policy (by `LlmErrorKind`):**

| Kind | Auto-retry? | Policy |
|------|-------------|--------|
| `rateLimited` / provider overload | yes | HTTP 429/529 or provider throttling/overload codes: one retry per whole chat turn, shared across tool-loop requests |
| Other `server` (5xx), `timeout`, `network` | **no** | Surface the failure; no generic automatic retry |
| `contextLengthExceeded` | **no** | Offer explicit same-model summary in a new chat (§4.6); leave original untouched |
| `authInvalid`, `quotaExceeded`, `badRequest`, `contentFiltered` | **no** | Fail fast; surface an actionable message (e.g. "key invalid — check Settings") |

The retry is allowed **only before any generated text, reasoning, tool-call or
image content** has been emitted (providers cannot resume a mid-flight SSE).
`StreamRetrying(delay)` announces cancellable backoff: honor `Retry-After`, capped
at 30 seconds, or use 1 second when absent. Cancellation interrupts the wait.

**Interrupted streams.** If a stream dies after partial output:
- Already-emitted `TextDelta`/`ReasoningDelta` content **is persisted** as a normal
  assistant message, flagged `incomplete` (a "stopped — tap to continue" affordance
  in the UI). We do **not** silently discard partial answers.
- **Continue** appends a continuation instruction after the partial assistant
  reply in model context and writes the new text back to that same reply row;
  it does not resend/duplicate the original user prompt or regenerate the reply.
- Partial **tool calls** are handled per §4.8 (never persisted half-parsed).

**Offline behavior.** No connectivity → fail fast with an offline state (no
backoff thrash). Composing/queuing is allowed; sending is gated on connectivity.
On-device voice/STT/TTS and reading existing history remain fully functional
offline; only provider calls require the network.

### 4.8 Tool-call streaming contract

The §4.4 tool loop is the shared engine for chat, agents, and web search, so its
edge cases are specified precisely:

- **Buffer, don't stream-dispatch.** `ToolCallArgsDelta` chunks are accumulated
  per `id` into a buffer. A tool is invoked **only** after a clean `ToolCallEnd`
  *and* a successful JSON parse of the accumulated arguments against the tool's
  schema.
- **Malformed / interrupted tool call.** If the stream ends without `ToolCallEnd`,
  or the buffered JSON fails to parse/validate, the call is **discarded** (never
  executed with partial args). The turn is marked incomplete and offered for
  retry; we never feed unparseable JSON into a tool.
- **Round limit.** `maxToolRounds` (default **8**) caps tool↔model round-trips. On
  exceed, the loop stops and returns the model's last text with a
  `toolRoundsExhausted` notice rather than looping forever.
- **Tool execution failure.** A tool that throws returns a structured error
  *result* back to the model (so it can recover), not an app-level crash; the
  error is surfaced in the tool chip UI.
- **Parallel tool calls.** When a model emits multiple tool calls in one round,
  they execute concurrently; the loop waits for all before the next round.

---

## 5. Data Model

Persisted in **Drift (SQLite)** except secrets, which live in the OS enclave
(§8). All IDs are UUID v4 strings. Timestamps are UTC epoch ms.

### 5.1 Provider, Model, and Tags

This is the schema that makes the app **general**: any user with any key can
register a provider, attach models, and organize them with **custom tags that
group models for easy filtering and selection**.

```dart
class Provider {
  String id;
  String name;                 // "My OpenAI", "Work Claude", "Local Ollama"
  ProviderKind kind;           // openai | anthropic | googleGenAI | openAiCompatible
  String baseUrl;              // editable (proxies, Azure, self-host, Ollama)
  Map<String,String> extraHeaders;
  String keyRef;               // handle into SecureKeyStore — NOT the key itself
  bool enabled;
}

class Model {
  String id;
  String providerId;           // FK -> Provider
  String apiName;              // exact model id sent on the wire, e.g. "gpt-4o"
  String displayName;          // "GPT-4o (vision)"
  ModelCapabilities caps;      // see below
  List<String> tagIds;         // <-- user tags = group keys (many-to-many)
  bool favorite;
}

class ModelCapabilities {
  int contextWindow;           // informational only (shown in UI); NOT used to gate sends — compaction is error-driven (§4.6)
  int maxOutputTokens;
  bool tools;                  // function calling
  bool vision;                 // image input
  bool documents;              // file input
  bool reasoning;              // emits thinking/reasoning
  bool imageGen;               // can draw
  bool audioIn, audioOut;      // voice-capable
}

class Tag {                    // a user-defined group, e.g. "Reasoning", "Cheap"
  String id;
  String label;                // "Reasoning", "Cheap", "Vision", "中文优化"
  int colorValue;
  int sortOrder;
}
```

**What tags are for — grouping models to make selection easy.** As a user
accumulates models across several providers, a flat list becomes unwieldy. Tags
are user-defined labels that **group models so they're easy to filter and pick**:

- **Group:** tag `gpt-4o`, `claude-3.5-sonnet`, and `gemini-2.0-flash` all as
  `"Daily"` and they appear together — regardless of which provider key backs each.
  Tags are many-to-many (a model can be `"Vision"` *and* `"Cheap"`), user-created,
  colored, and reorderable.
- **Filter:** the model picker / session model-switcher shows tag chips
  (`"Reasoning"`, `"Cheap"`, `"Vision"`, `"中文优化"` …) as filters; tapping one
  narrows the list to that group. A search box filters by name in parallel.
- **Select:** within the filtered group the user picks the model; the picker also
  surfaces **favorites** and **recents** as built-in quick groups. A model with no
  tags falls into an implicit "Untagged" group, so nothing is ever hidden.

The grouping is purely an **organizational/UX layer** over models — it does not
affect routing (that's still model → provider → adapter, §4) — so tags can be
renamed or reorganized freely without touching history or behavior.

**Model discovery:** for `openai`/`openAiCompatible` providers Buddy can call the
`/models` endpoint to auto-suggest models; the user confirms capabilities (which
the endpoint doesn't always report) before they're saved. Manual add is always
available.

### 5.2 Sessions & Messages (provider-agnostic history)

```dart
class Session {
  String id;
  String title;                // auto-generated after first reply
  String? agentId;             // if started from an agent (§9.7)
  String? defaultModelRef;     // current model for new turns
  bool incognito;              // §9.8 — not persisted to DB if true
  bool pinned;
  int createdAt, updatedAt;
}

class Message {
  String id;
  String sessionId;
  Role role;                   // system | user | assistant | tool
  List<ContentPart> parts;     // text / image / file / toolCall / toolResult
  String? modelRef;            // which model produced an assistant msg (badge)
  ReasoningTrace? reasoning;   // collapsed thinking block, if any
  UsageReport? usage;
  int createdAt;
}

sealed class ContentPart {}
class TextPart       extends ContentPart { String text; }
class ImagePart      extends ContentPart { String fileId; }   // -> attachment store
class FilePart       extends ContentPart { String fileId; String mime; }
class ToolCallPart   extends ContentPart { String id, name; Map<String,dynamic> args; }
class ToolResultPart extends ContentPart { String callId; String result; }
```

History is stored as **normalized messages**, never raw vendor JSON — that is
what makes mid-session model switching (§4.5) and provider portability work.

### 5.3 Agents

```dart
class Agent {
  String id;
  String name;                 // "1v1 English Tutor", "Resume Polish"
  String? icon;
  String systemPrompt;
  String? preferredModelRef;   // optional pin to a model/tag
  List<String> enabledToolIds; // web_search, plugin tools, …
  List<String> attachedFileIds;// docs the agent always has in context (RAG-lite)
  Map<String,dynamic> params;  // temperature, etc.
  AgentSource source;          // builtIn | userDefined | imported
}
```

Embedded agents ship as seed data; user-defined agents are created in-app and are
included in config export (§8). Agents are surfaced in an **Agent Square** (§9.7).

### 5.4 Settings & feature configs

`AppSettings` (theme, locale, default model, voice prefs), `SearchProviderConfig`
(§9.5), and `PluginConfig` (§7) are stored as typed rows. Non-secret. Included in
export.

### 5.5 Attachments & storage lifecycle

Binary attachments (images, PDFs, video) are stored as files in the app's data
dir; the DB holds an `Attachment{ id, path, mime, bytes, width?, height?,
refCount, createdAt }` row. Large files are referenced by `fileId` from message
parts.

- **Orphan GC.** Deleting a message/session decrements attachment `refCount`;
  a row and its file go when the last reference does. An Incognito chat's
  pictures and files are saved in `attachments/` as any other, pinned on
  Send, and released when the chat ends (New chat, opening another chat, or
  the chat controller's disposal), when the last reference's decRef deletes
  the row and its file. Send notes their ids under the setting
  `attachments.incognito` (`AttachmentStore.noteIncognito`, never backed
  up) and the release drops the notes. A quit or a crash before that leaves
  them to the next launch's recount, which deletes the noted ones it
  reclaims at once instead of holding them (owner, 2026-11-24, REG-306, as
  CHAT-07 A decided); one a saved chat also uses stays.
- **Launch recount** (`AttachmentStore.recountReferences`, run after the
  database opens at each launch and in-place reload). It recounts every
  reference in the places `AttachmentReferences`
  (`lib/data/attachments/attachment_references.dart`) lists: the message,
  drawing, agent-revision, agent and skill columns, the JSON fields that name
  an attachment (`fileId`, `attachmentId`, `maskId`, `att`, `referenceIds`,
  `avatar: file:<id>`) and the tool histories kept in settings
  (`translate.imageHistory`, `ocr.history`, with their caps). Backups,
  Merge and the counting all read that one list; a debug build fails a
  settings write that names an attachment under a key it does not list.
  The recount deletes no picture at once (owner, 2026-11-24, after a launch
  that opened a new, empty `buddy.ba` beside the old `buddy.sqlite` lost
  every picture): a file no row lists, and the file of a row reclaimed for
  having no reference, move to `attachments/.unused/`, their modified time
  set to that moment, and a later recount deletes those held 30 days. A held
  file comes back when something uses it again: a row that lists it puts it
  back (so does `bytesOf`/`backingPath` at once), and a reference that names
  an id whose row is gone gets its row again from the file, its type from the
  extension or the first bytes, its size from the header. Nothing moves on a
  launch that created the database file (`AppDatabase.createdOnOpen`) or while
  the database has no attachment row beside files, but files already held
  are still deleted after their 30 days then (owner, 2026-11-24, DATA-55
  line 1). No held file is deleted while a `buddy.sqlite`
  (`legacyDatabaseFileName`) is in the data folder: until it is renamed by
  hand, its pictures look unused to `buddy.ba` (owner, 2026-11-24, DATA-55
  line 2). A staged
  `*.pending.*` file a save left is deleted at once, as nothing can name it.
  Drafts and leases of the current run (CHAT-34, REG-303) are never reclaimed.
  Delete all data removes the whole folder, the held files with it.
- **Call recordings** (`call_audio/`) get the same rules (owner, 2026-11-25,
  DATA-56 A). At each Call start, before the call goes live,
  `CallRepo.sweepOrphanedAudio` (`sweepTurnAudioExcept`,
  `call_turn_audio_io.dart`) moves a clip no `call_turns.audio_path` names
  into `call_audio/.unused/`, its modified time set to that moment, puts back
  every held clip a turn names, and deletes those held 30 days
  (`AttachmentStore.holdFor`). Nothing moves when the database was created on
  this open or no turn has a recording, and no held clip is deleted while a
  `buddy.sqlite` is in the data folder. Replay, a pronunciation check's
  read, a backup's export and Merge put back a held clip a turn names at once
  (`turnAudioFile`); deleting a call deletes its clips, held or not. Delete
  all data removes `call_audio/` whole.
- **Quota & cleanup UX** (June proposal, not built). A settings screen shows
  storage used by category (generated images, voice clips, uploads) with
  one-tap cleanup and an optional cap; image-gen + voice can grow fast, so this
  ships in v1, not later. No such screen exists: Delete all data, Delete on
  each history and the recount above are the only cleanup.

### 5.6 History search (FTS5)

A chat app needs full-text history search, and SQLite FTS5 must be wired **up
front** (retrofitting an FTS index over an existing corpus is a full-table
migration). We maintain a Drift **FTS5 virtual table** over message text
(`message_fts`), kept in sync by triggers on insert/update/delete. Search powers
the history sidebar's "find in conversations" and is local-only (no provider call).
Workshop session search uses the same message index with a Workshop-kind scope.
The index body is a message's text parts and the text of each of its versions
(a retried reply's other versions too; UNC-334, owner, 2026-11-16), without
those starting with NUL (the Workshop's attached chat, outside-content mark and
redo request; AGT-43.1, owner, 2026-11-15); schema v8 and then v10 rebuilt the
triggers (v10's update trigger also watches `versions`) and reindexed every
message.
Draw history searches all loaded prompts, including later edits, alongside titles.
Call searches titles and transcript text in SQLite with an EXISTS lookup through
the call-turn session index, without decoding every call. Translate text/image,
Scribe and Saved words use case-insensitive literal filters over their in-memory
lists. No additional persistent search index or provider request is needed.

### 5.7 Persistence: migrations, versioning, backup

- **Drift schema.** Fresh databases use schema version 10. Published upgrade
  steps and the `user_version` stamp commit in one transaction. The v1 skill
  cutover checks for legacy columns before reading or removing them, so a
  completed v2 file still stamped v1 opens without changing skills twice.
  Version 3 adds `messages.hidden` (a reply hidden by Report → Hide), added
  only when absent; Draw keeps the same flag in a drawing's `request` JSON,
  which needs no column. Version 4 adds `call_turns.model_ref` and
  `call_turns.hidden` for tutor-line model attribution and Report → Hide,
  each only when absent. Version 5 adds the `mcp_servers` table (the remote
  MCP servers the user adds); version 6 `sessions.skill_choice` (the skills
  chosen for a chat or Workshop conversation); version 7 `mcp_servers`'
  `checked_at`, `last_error` and `listed_hashes` (what Buddy last learned from
  a server; existing rows start unchecked). Version 8 rebuilt the message
  index without text parts starting with NUL, and version 10 rebuilt it with
  every version of a reply (§5.6); one rebuild serves both. Version 9 retired
  the server switch: a server switched off is turned off wherever a
  conversation or an agent would turn it on, then `mcp_servers.enabled` is
  dropped. Each step first checks what it changes. Pre-upgrade snapshots
  preserve committed data.
- **File name.** The database is `buddy.ba` ("Buddy archive"; owner,
  2026-11-21), opened by path (`databasePathIn`, `database_file.dart`), not
  drift's `buddy.sqlite`, and so are its pre-upgrade copies
  (`buddy.ba.v<N>.bak`). Buddy was never released with the old name, so it
  neither reads nor renames a `buddy.sqlite`: a developer's data folder from
  before is renamed by hand, and until then the launch recount deletes no
  picture it set aside (§5.5). Only a name: the file stays SQLite, and the
  private data folder is what keeps it from other users.
- **Pre-upgrade recovery retention.** `VACUUM INTO` snapshots remain plaintext
  and independent of later item deletion or Replace restore. Each
  `buddy.ba.v<N>.bak.created` records the copy's UTC creation time,
  independent of mutable mtime or live-database contents. The open that
  upgrades past schema `<N>` restamps that copy's record to its own time, once,
  so a copy kept through failed upgrades still gets seven days on a working
  schema. Every successful Drift open (after creation/upgrade) deletes copies
  whose record is strictly older than seven days, not on failed opens. All
  copies within the window survive; no count cap.
  Existing copies without a record get one durable seven-day window from the
  first successful open (their original age is unknown). Invalid records expire
  rather than granting indefinite retention. A record dated after the current
  time (a copy made while the clock ran ahead) is reset to that open's time, so
  the copy keeps seven days from then. A copy whose final rename failed
  (`.bak.tmp`) never became a recovery copy and is deleted with any record whose
  copy is gone. Filesystem cleanup failures retry on the next successful open.
  Delete all data removes copies and age sidecars immediately. No Drift schema
  change is needed.
- **JSON-blob forward-compat.** Columns serialized as JSON (`Message.parts`,
  `ModelCapabilities`, `Agent.params`) follow a rule: **unknown fields are
  preserved and never hard-fail on read** (decode-tolerant). This lets older app
  versions round-trip data written by newer ones without corruption.
- **Backup version.** Export version 8 is separate from the DB schema version.
  Import accepts only BDY3 at the current export version; older and unknown
  formats are unsupported, and newer versions require a newer Buddy app.
- **Export ≠ backup.** Config export (§6.3) is *selective and merge-oriented*
  (providers/models/tags/agents/settings), not a disaster-recovery snapshot. A
  separate **Backup/Restore** mode produces a full archive (Drift DB file +
  attachments, optionally encrypted) for device migration. The two are distinct
  features with distinct UX.
- **Saved Notifications.** Persist the finished notice text in the language active
  when it was raised, as a historical diagnostic record. Locale changes do not
  re-localize or migrate existing notices; old and new entries may be mixed-language.
  This accepted contract is distinct from Android's live foreground-service labels.

---

## 6. Secure Storage & Encrypted Config

### 6.1 Where secrets live

API keys (and other secrets like search-provider keys) are **never** in the Drift
DB or any export by default. They live in the OS secure enclave via
`flutter_secure_storage`:

| Platform | Backend |
|---|---|
| iOS / macOS | Keychain (Secure Enclave option enabled) |
| Android | EncryptedSharedPreferences (RSA-OAEP + AES-GCM) |
| Windows | DPAPI |
| Linux | **Keyless hardware-bound file** (see §6.2) — no libsecret/keyring |

`SecureKeyStore` exposes `write(keyRef, secret)`, `read(keyRef)`, `delete(keyRef)`.
A `Provider` row stores only the **`keyRef`** handle; the secret is fetched and
decrypted **only** inside the provider adapter at call time (§2.5), then dropped.

### 6.2 Linux: keyless, hardware-bound file store

On Linux the OS keyring is **out of the picture entirely**. The shared libsecret
/ GNOME-Keyring login collection is a recurring source of lock/contention
failures — a browser (Chromium thrashes the D-Bus Secret Service API) or a
screensaver can momentarily lock it, which used to block *saving* a provider key
(a `KeyringLockedException` on add) and *reading* one mid-session. That entire
failure class is designed out here.

**What's stored where.** A single file, `secure_store.enc`, in the app support
dir (`~/.local/share/<app-id>/secure_store.enc`), forced to `0600` (owner
read/write only), holding AES-256-GCM ciphertext per `keyRef`:

```json
{ "version": 1,
  "fpr": "<base64 SHA-256 of the hardware fingerprint>",
  "entries": { "p1.key": { "alg": "v10", "nonce": "…", "ct": "…", "mac": "…" } } }
```

**File key (FK) — recomputed, never written.** `FK = HKDF-SHA256` over a
**primary tier** of *stable* machine identity only: `/etc/machine-id` + the
user's uid + a compiled-in app salt. Each source is SHA-256'd and combined with
a position-dependent rotate-XOR fold (identity *and* order matter), so FK is
derivable only on this machine by this user, and is recomputed on the fly each
run. It is never persisted anywhere. At-rest protection = the `0600` file + FK
(obfuscation-grade, honestly — a local attacker who is already this user can
recompute FK; the file protects against other users and casual disk/backup
inspection, not against a compromised account).

**Hardware-change detection.** A broader **secondary tier** — CPU model, DMI
board/vendor/product, primary NIC MAC, root disk id — feeds only the `fpr`
digest, **not** FK. On load, if the stored `fpr` differs from the current one,
the app notifies the user *"hardware changed — re-enter your API keys"* and the
next successful write restamps `fpr`. Crucially, because FK depends on the
stable primary tier only, **a swapped NIC or added disk never locks the user out
of their own file** — the change is advisory, entries stay decryptable. (A
one-flag "hard-invalidate" variant that folds the secondary tier into FK is
possible but deliberately not the default, precisely to avoid that footgun.)

**Guarantees the keyring store can't give:** *Save never fails* (write only
touches the file + an in-memory cache, never a keyring, never throws
`KeyringLockedException`). *No mid-session lock can block a read* (reads hit the
process cache, then decrypt from the file — no Secret Service call is ever made).
Keys are **not** migrated from the old libsecret keyring: on the first run after
this change the local file is empty, so a requested-but-absent key fires a
one-time notification asking the user to re-enter it in Settings → Providers,
after which it persists in the local encrypted file.

macOS/iOS/Android/Windows are unchanged — they keep the OS enclave
(`flutter_secure_storage`) via the same `SecureKeyStore` interface, selected per
platform.

### 6.3 Config export / import

Export produces one portable encrypted BDY3 file (`buddy_YYYYMMDD-HHMMSS.bbk`,
stamped with the save's date and time by `stampedFileName`; owner, 2026-11-25,
XC-70.6 A).
See [Backup design](BACKUP_SECRETS_DESIGN.md) for the complete wire format.

- **Scopes:** settings (including agents, skills and starred words), providers
  (including models, tags, search configuration and optionally API keys), one
  chat history, one Draw session, or one call. A scope normally occupies one
  chunk; scopes over 256 MiB split at record boundaries. Shared files are stored
  once, and a file larger than the limit spans consecutive chunks.
- **Indexed streaming:** an encrypted, compressed header indexes body chunks by
  relative offset, stored length, plaintext size, hash and frame range. Preview
  reads only the header. Selected import seeks to needed scopes and shared-file
  owners; unrelated scopes are not read. Each internal piece is at most 1 MiB.
- **Encryption:** every new backup requires the strong passphrase rules. PBKDF2-HMAC-SHA256 derives
  a 256-bit key using a random 16-byte salt and 600,000 rounds. AES-GCM binds each
  frame to the KDF context, its number and length, and its chunk/piece identity.
  Supported Android/iOS/macOS devices use asynchronous native AES; one reusable
  worker handles compression and Dart fallback. Preview/staging share a scoped KDF cache.
- **Restore:** private reset staging, authenticated bounds and SHA-256 checks,
  transactional Merge or section-scoped Replace, attachment install-log crash
  recovery, keys restored after commit, then a durable app restart. Split histories
  restore one independently decodable JSON packet at a time. Provider/search route
  changes and new providers require separate, initially unchecked consent in both
  modes; restored keys stay bound to accepted routes. Older BDY2, BDY1 and plaintext
  backups are unsupported; there is no compatibility reader.

### 6.4 Threat model (concise)

- **At rest:** credentials follow the platform secure-store contract in PRIVACY.md;
  every portable backup is AEAD-encrypted, whether or not it contains keys.
- **In memory:** keys decrypted only in the adapter call path; not cached in
  domain objects; not logged (a redacting logger scrubs `Authorization`/`x-api-key`).
- **Out of scope:** a fully compromised OS / rooted device. Buddy relies on OS
  enclave guarantees.

---

## 7. Plugin / Extension Architecture

**Scope (per product decision):** "plugins" are **trusted, app-level extension
points** that make Buddy's own functionality extendable in a structured way — they
are **not** an untrusted third-party code-execution sandbox. There is therefore
no WASM/Extism layer. This keeps the design simple while still making every major
capability pluggable.

### 7.1 Extension points

Buddy exposes a fixed set of typed extension-point interfaces. A "plugin" is a
Dart module that implements one or more of them and registers with the
`PluginRegistry` at startup. Each is the same shape the core uses, so first-party
features *are themselves plugins* (dog-fooding the API).

| Extension point | Interface | Examples |
|---|---|---|
| LLM provider | `ProviderAdapter` (§4.1) | a new vendor, Azure OpenAI, Bedrock |
| Tool (callable by models/agents) | `ToolPlugin` | web search, calculator, code-run, HTTP fetch, RAG retrieve |
| Image backend | `ImageBackend` | a new draw provider / editing pipeline |
| Translation backend | `TranslationBackend` | LLM-based, or a dedicated MT API |
| Speech backend | `SttBackend` / `TtsBackend` | native, whisper, OpenAI, ElevenLabs |
| Search backend | `SearchBackend` | Tavily, Brave, Perplexity, SearXNG |
| Output card renderer | `OutputCardRenderer` | mind-map card, chart card, table card |
| Slash command / quick action | `CommandPlugin` | `/summarize`, `/translate`, `/draw` |

### 7.2 Plugin contract

```dart
abstract interface class BuddyPlugin {
  PluginManifest get manifest;                 // id, name, version, capabilities
  Future<void> activate(PluginContext ctx);    // register tools/backends/cards
  Future<void> deactivate();
}

class PluginContext {
  ToolRegistry tools;
  BackendRegistry backends;       // provider/image/translate/speech/search
  CardRegistry cards;
  CommandRegistry commands;
  KeyValueStore storage;          // namespaced, non-secret
  SecretRequest secrets;          // request a user-entered secret -> keyRef only
  Logger log;                     // redacting logger
}
```

A plugin **should not handle raw API keys directly.** If it needs a credential
(e.g. a search plugin needs a Tavily key) it declares it in the manifest; the app
prompts the user, stores it in `SecureKeyStore`, and the plugin makes requests
through a **brokered HTTP helper** that injects the secret. Note (per §2.5): in a
single-process app this is a **convention enforced by review + the lint boundary,
not a hard guarantee** — a first-party plugin is inside the TCB. If/when plugins
become untrusted (§7.4), credential brokering must move behind a real sandbox
boundary (isolate/WASM) to become enforceable.

### 7.3 `ToolPlugin` (the most common kind)

```dart
abstract interface class ToolPlugin {
  ToolSpec get spec;             // name, JSON-schema params (model-facing)
  Future<ToolResult> invoke(ToolInvocation call, ToolEnv env);
}
```

Registered tools are automatically offered to models that support tool calls and
to agents that enable them. The §4.4 tool loop dispatches `tool_calls` to the
matching `ToolPlugin.invoke`. This is how web search, RAG, code execution, etc.
all plug in uniformly.

### 7.4 Distribution & lifecycle

- **v1:** plugins are **compiled-in** (first-party + bundled community modules),
  toggled on/off in settings, configured per-plugin. This satisfies "extendable
  app functionality" without a dynamic-loading security surface.
- **Manifest-declared capabilities** gate what registries a plugin may touch, so
  even trusted plugins are scoped (least authority) and auditable.
- **Future (v2+, optional):** dynamic plugin packages (e.g. download a Dart-defined
  manifest + assets, or a constrained scripting tool) *if* an ecosystem need
  emerges. Because everything already goes through typed registries + the secret
  broker, adding a sandbox later (isolate-based or WASM) is an additive change,
  not a rearchitecture. Deferred deliberately.

---

## 8. Voice Subsystem (on-device first)

Voice is a `SpeechService` facade over swappable `SttBackend` / `TtsBackend`
plugins (§7). On-device is the **default**; cloud is an opt-in quality tier.

### 8.1 STT backends

| Backend | Platforms | Native API / lib | Offline | Use |
|---|---|---|---|---|
| `SherpaOnnxStt` | supported mobile and desktop platforms | sherpa-onnx: SenseVoice / Qwen3 (offline worker), Zipformer (streaming) | yes | on-device dictation / Live |
| `CloudStt` | supported mobile and desktop platforms | configured OpenAI / ElevenLabs batch adapters or Deepgram streaming adapter | no | user-selected cloud dictation / Live |

**Warm-up and capture:** `SpeechService` starts the shared 16 kHz mono PCM16
`AudioSource` after the previous capture owner's teardown, before settings/model
resolution. The session's single-subscription queue retains every early chunk
in order. Offline sherpa retains subsequent PCM while its worker loads, then
begins the session, applies the language pin and drains the queue before live
audio; the warm-up queue does not evict older speech. Zipformer consumes the
facade's queued PCM once its recognizer is created. Cloud STT captures while its
adapter connects; its single-subscription audio stream queues PCM until the
adapter subscribes. `preparing` is recognizer readiness, not a claim of silence
or a live recognizer. `listening` marks recognition ready; the composer changes
its warming spinner to the wave at that event.

Stop closes capture and allows buffered speech to finish, even if model
resolution has not returned yet. Cancel/navigation discards the session and
cannot start delayed capture or affect its successor. Pause excludes newly
captured audio without discarding the earlier warm-up buffer.

Refused microphone requests resolve to the shared `voiceMicPermissionDenied`
message, including composed Call and Translate's typed speech remedy path.
The explanation names system settings; no capture starts after refusal.
Local speech download UI treats persisted downloading/extracting rows with no
app-coordinator attempt as interrupted, preserving resumable bytes. Only live
coordinator state and the post-install catalog refresh (also after reopening) own
busy UI. OCR already overlays live coordinator state on checked disk readiness
and offers Resume/Discard for an orphaned downloading row.

**Platform boundary:** no currently shipped STT route uses `NativeStt`,
`SFSpeechRecognizer`, Android `SpeechRecognizer` or `WhisperStt`. All shipped
routes use shared PCM and support this buffer. Permission prompts and the OS
audio device's opening delay are unavoidable: Buddy cannot capture before the
platform grants access and supplies PCM. The `capturesOwnAudio` extension
contract is not a shipped alternative; a future native recognizer owning its
mic would need an audio-injection API to replay buffered PCM and must not be
advertised as preserving warm-up speech without one.

### 8.2 TTS backends

| Backend | Platforms | Native API / lib | Offline | Quality |
|---|---|---|---|---|
| `NativeTts` | iOS, Android, **Windows, macOS** (Linux caveat below) | `flutter_tts` → `AVSpeechSynthesizer` / Android `TextToSpeech` / Windows SAPI-WinRT / Linux `speech-dispatcher`/`espeak` | yes | good on mobile/Win/macOS; basic on Linux |
| `CloudTts` | all | ElevenLabs / OpenAI TTS (user key); pluggable for other cloud TTS | no | highest (natural voices, broad languages) |

**Desktop TTS policy:**
- **Windows & macOS:** native TTS is solid (SAPI/WinRT, `AVSpeechSynthesizer`) →
  `NativeTts` is the default, fully offline, no extra setup.
- **Linux:** native TTS depends on a host **`speech-dispatcher`/`espeak`** service
  that (a) **must be present on the system** (not bundled — same shape as the
  libsecret dependency, §6.2) and (b) offers robotic, English-leaning voices with
  weak CJK coverage. So on Linux: use `NativeTts` **if a working speech service is
  detected**, otherwise the app surfaces that native TTS is unavailable and
  **recommends `CloudTts`**. Flatpak builds declare the runtime that provides
  `speech-dispatcher` where possible.
- **`CloudTts` everywhere** is the opt-in path for natural voices, expressive
  immersive-mode speech, and good non-English/CJK output — recommended on Linux
  and for any user who wants quality beyond the OS voices.

This mirrors the desktop STT policy (§8.1): native where the OS does it well,
cloud as the quality tier and as the Linux fallback. Read-aloud and immersive
mode degrade gracefully — if no usable TTS backend is configured, the
read-aloud/voice affordances are disabled with an explainer rather than failing
mid-playback.

Before synthesis, `sanitizeForSpeech` drops what Chat draws as a formula
(`_LatexSyntax`'s pattern, after Markdown's `\$` and `\\` escapes; owner,
2026-11-18, SPEECH-41.1 A), removes triple emphasis first and repeats paired
stripping until nested emphasis is gone, then drops a * or _ that no pair took,
except inside a word, where a * stays and a _ reads as a space (owner,
2026-11-18, SPEECH-41.3 A).
Multiplication, now also a * before a signed number, an amount or a bracket and
a × between digits (owner, 2026-11-18, SPEECH-41.2 A), and underscore-separated
identifiers keep their spoken separation rules (owner SPEECH-38.3 A,
2026-11-18).

**Cloud clip playback:** `CloudTts` synthesizes one request per sentence through
`runBoundedPrefetch` (shared with the on-device sherpa voice). Segment 1 is
submitted the moment its text exists and plays as soon as its audio is back.
`CloudTts` alone sets `topUpWhileAwaiting`, so segments 2 and 3 are submitted
alongside segment 1, not after it: some voices (Gemini TTS through an
OpenAI-compatible proxy: 3-5 s per request, served in parallel) synthesize
about as slowly as they play, and a stop aborts every in-flight cloud request.
The on-device voice leaves it off because its worker cannot drop a queued
synthesis. Every `audio/wav` clip passes `sanitizeWavBytes` before the player
sees it: Gemini's WAV ends with a C2PA content-credentials chunk, and a proxy
asked for `wav` wraps that whole file as PCM in a second header, so its header
and the C2PA bytes played as ~160 ms of buzz. The sanitizer unwraps a nested
WAV (at most two wraps; deeper nesting is left alone), cuts a `data` chunk
whose size covers trailing metadata chunks (known ids only, such as `C2PA`,
`LIST`, `JUNK`; one linear pass over at most the last 1 MiB), clamps a size
that runs past the file, and leaves valid files untouched. A `pcm` response
that already starts with `RIFF…WAVE` is kept as a WAV clip rather than wrapped
again.

### 8.3 Capabilities exposed to the UI

- **Push-to-talk dictation** into the input bar (streaming partial transcripts).
- **Read-aloud** of assistant messages with word-boundary highlighting
  (`flutter_tts` progress handler).
- **Immersive voice mode** (元宝-style hands-free call): a full-screen,
  half-duplex loop of *listen → STT → LLM stream → TTS*. Best paired with
  `CloudStt` + `CloudTts` for low latency; falls back to native/whisper
  offline. VAD (voice-activity detection) gates turn-taking.
- **Voice translation** (§9.3): STT(source) → translate → TTS(target).

### 8.4 Permissions

`NSMicrophoneUsageDescription` + `NSSpeechRecognitionUsageDescription` (iOS),
`RECORD_AUDIO` (Android). Desktop mic capture via `record`. The service degrades
gracefully (disables voice UI with an explainer) if permission is denied.

---

## 9. Feature Designs

### 9.1 Chat

- Streaming via `LlmService.chat` (§4.4). UI consumes the normalized event stream:
  `TextDelta`→body, `ReasoningDelta`→collapsible thinking block,
  `ToolCall*`→tool chips, `ImagePart`→inline image card, `UsageReport`→token meter.
- **Model switcher** in the session header — a picker with **tag-chip filters,
  favorites/recents, and name search** (§5.1) so the right model is one or two
  taps away. Switching applies to the next turn; each assistant bubble shows a
  model badge.
- **Stop/cancel** via `CancelToken`. **Regenerate** re-runs the last user turn
  with the current model. **Edit-and-resend** forks history.
- **Background execution.** The injectable `streamBackgroundCoordinatorProvider`
  (`lib/services/llm/stream_background.dart`) receives
  `updateActiveStreams(source, count)` from Chat and from the Workshop
  (`StreamSource.chat`, `.workshop`) and tells the OS their total, so a
  Workshop reply keeps Buddy running as a Chat reply does (owner, 2026-11-10,
  AGT-33.2); each controller, not the native runner, owns its streams and
  partial-message saves, and both checkpoint on `backgrounded` and save and
  interrupt on `expired`.
  Android uses a low-priority "finishing reply" foreground notification, the
  `dataSync` service type and a partial CPU wake lock, all stopped at zero streams.
  Its notification and channel labels follow the selected app UI language
  (English or Chinese), including language changes while replies are active;
  the system locales (kept current by the app's `didChangeLocales` in
  `systemLocalesProvider`, so a system or per-app language change while Buddy
  runs counts) are used only when the app language follows the system.
  Notification permission denial can hide the drawer notification but does not
  block foreground-service execution; a grant answered after Android posted the
  deferred notification posts it again. Android's OS service timeout emits
  `expired` so the controller can save and interrupt, rather than restart work;
  a start Android refuses in the background (past that limit) emits `expired`
  too, not an error, and Buddy in front starts the service again.
  iOS uses `beginBackgroundTask`, ending it at zero streams: **this is a finite,
  OS-controlled allowance, not a guarantee that a long reply will finish**. No
  continuous background mode or audio entitlement is requested. Mobile `paused`
  emits `backgrounded` for an immediate partial checkpoint; iOS expiration emits
  `expired` for save/interrupt and promptly ends the native task. Async Dart work
  after expiration is not guaranteed to complete before suspension, so the pause
  checkpoint is essential. Returning to the foreground permits a new allowance;
  repeated count updates do not renew an exhausted background budget. Desktop
  window blur/minimize never cancels a stream or invokes the mobile channel.
- **Context recovery** (§4.6) offers an explicit same-model summary in a new chat
  after a context-limit error. No silent trimming; original history is unchanged.
- Markdown/code/math rendering via `flutter_markdown` + `flutter_highlight` +
  `flutter_math_fork`; untrusted model HTML is never rendered raw.
- **Streaming auto-follow ("freeze to read").** While a reply streams, the list
  auto-scrolls to keep the newest content in view. If the user scrolls **up**
  during streaming — to read at their own pace when output outruns them —
  auto-follow is **disarmed** and the view stays put (the model keeps streaming
  underneath; a scroll-to-bottom affordance appears). Auto-follow **re-arms** on
  the next explicit "show me the latest" action: firing a new prompt, or tapping
  the scroll-to-bottom button. Re-arming after a settle only happens if the list
  ended at the bottom — a user drag that ends scrolled-up must not silently
  re-enable following. This is a shared contract implemented once in
  `FollowingListView` (`lib/ui/widgets/following_list_view.dart`) and reused by
  Chat and Draw; the auto-follow must track **in-place growth of the streaming
  bubble**, not only the appending of new turns.

### 9.2 Draw — image generation & editing

- `ImageService` over `ImageBackend` plugins (§7). v1 backends: OpenAI Images and
  Gemini image models; both behind the same interface.
- **Generate:** prompt + aspect ratio + size + N candidates (parallel requests).
  Results saved to the attachment store and shown in a gallery card with a
  lightbox.
- **Edit / iterate:** select a result → refine with a new instruction (and
  optional mask) → keeps an **undo history** of versions. Editing rides on the
  same backend interface (image-in + prompt → image-out).
- Aspect-ratio / size option lists are per-backend and validated (only values the
  API accepts are offered).
- Image HTTP failures retain a separately identified `ImageProviderError`
  explanation, populated only from eligible non-empty, non-HTML response bodies.
  The shared mapper serves OpenAI, Gemini and compatible image backends, not Chat.
  Configured API keys and credential-bearing headers are redacted even when
  short; routing/debug headers (`x-portkey-provider`, `X-Debug` and a fixed list
  of Portkey routing headers for model, API version, resource, deployment,
  region, project and trace) are not credentials, and any other header whose
  name holds a credential word stays redacted. Transport/app diagnostics cannot
  populate Draw's Details panel.
  Gemini invalid-key ErrorInfo uses the shared Chat parser; only
  `model_not_found` proves model unavailability. ESCALATION is safety and
  PUP_LIMITED_DISABLED is a neutral provider-settings block. Malformed inline
  image output is identified separately while decoded siblings are retained.

### 9.3 Translate — text / image / voice

**Status: historical (as shipped in July and August 2026).** The current
Translate and OCR design is docs/IMAGE_TRANSLATION_DESIGN.md, and the header
lists what changed since. A dedicated nav tab (`lib/features/translate/`) with three
modes, all driven by one `TranslateController` (`translate_controller.dart`).
Source↔target languages are set in a top bar (pills + swap); target defaults to
"Auto" (detect source → translate zh↔en). The translation model is any chat
model (`translateModelRefProvider`, falls back to the chat model) — vision is
**not** required because image mode does its own OCR.

- **Text:** input → `LlmService.chat` (temperature 0, cancellable) → streamed
  result bubble.
- **Voice:** `SpeechService.listen()` (STT) → the transcript feeds the same
  text-translate path; auto-translates on the final result.
- **Image:** on-device OCR extracts text + boxes → the lines are translated as a
  numbered batch (text-only, any chat model) → each translation is painted back
  **in place** over its source region. See the OCR pipeline below.

#### 9.3.1 On-device OCR pipeline (`lib/services/ocr/`)

DIY **PP-OCRv6 medium** (PaddleOCR det + rec) run through ONNX Runtime — no
cloud, no vision-LLM guessing of coordinates.

- **Runtime binding:** ONNX inference via a **fork of `dart_onnx`**
  (vendored in `packages/dart_onnx` and tracked in this repo). Its loader is
  patched to **reuse the ONNX Runtime that `sherpa_onnx` already loads**
  (`DynamicLibrary.process()` + versioned-name fallback) — a *second* ORT copy
  crashes the app (duplicate-native-library class, same failure we hit with a
  duplicated sqlite). ORT env is created at **FATAL** log severity: at lower
  severities ORT kernels log during `Run` through a sink that is unsafe in the
  shared, multi-subsystem context and SIGSEGV inside `LoggingManager::Log`.
- **Models:** PP-OCRv6 medium det (~62MB) + rec (~77MB) + dict (~18.7k chars)
  appear as one downloadable **PP-OCRv6** item in Settings → Providers & models.
  `OcrModelManager` installs all three from Buddy's verified ModelScope mirrors;
  OCR becomes ready only when the complete package is present. The small layout
  model remains bundled and is extracted when OCR first runs.
- **Engine** (`ocr_engine.dart`): detect lines → recognize each line (crop +
  resize to h48 + CTC greedy decode) → group lines into **paragraphs** →
  concatenate paragraph text. Detection post-process (`ocr_postprocess.dart`,
  unit-tested): DB prob map → threshold → connected components → text-**line**
  grouping (blobs sharing a vertical band + small horizontal gap), then
  `groupIntoParagraphs` (vertically-close, left-aligned, horizontally-overlapping
  lines). A vertical "unclip" pad expands tight DB boxes so glyphs aren't clipped.
- **Threading** (`ocr_isolate.dart`): all OCR runs on a **persistent worker
  isolate** (models load once; only plain data crosses the ports) so the UI
  never freezes. The worker is **eagerly spawned** when the Image tab opens
  (`OcrService.prewarm()`), moving model-load latency off the first translate.
- **Overlay** (`translate_overlay.dart`): draws the image (`FilterQuality.high`)
  + a translucent plate per paragraph covering the **whole source region** (so
  the original never shows beside a shorter translation). Untranslated regions
  (`src == tgt`: names, code, numbers, icons that OCR to symbols) are skipped —
  this, not a confidence filter, is how non-text is excluded (a confidence gate
  risked dropping real faint/CJK text). Long translations follow a
  **widen → wrap(up+down) → shrink** fit computed in one greedy reading-order
  layout pass, collision-checked against all other boxes so plates never overlap.

Not handled (accepted): rotated/skewed text and stylized text over artwork
(e.g. movie posters) recognize poorly; screenshots/photos of UI/document text
are the target and work well.

### Scribe — result settlement

Scribe buffers Summarize JSON privately and parses it even after a length or
content-filter finish. Unparseable/empty summaries and empty visible output in
every mode restore the preceding result before persistence. The attempt warning
is transient when the previous result is retained; its cutoff finish reason is
not serialized as provenance of that result. A useful new structured summary or
visible Format/Rewrite Markdown may settle with its own cutoff marker.
Copy/Save consume `renderedOutput`; the shared SaveToFileButton preserves native
desktop save filters and mobile Markdown sharing while owning saved-check feedback.

### 9.4 Voice — see §8.

### 9.5 Web search

- `SearchService` over `SearchBackend` plugins; users configure **multiple
  providers** (Tavily / Brave / Perplexity / SearXNG / …), each with its own key
  in `SecureKeyStore`, and pick a default + fallbacks.
- Exposed to models as a `web_search` `ToolPlugin`; the §4.4 tool loop runs
  queries (parallelized), feeds results back, and the model cites sources rendered
  as a sources card.

### 9.6 Attachments

- `file_picker` / `image_picker` / camera; types: images, PDFs/docs, video.
- Images auto-resized before send; capability-gated by the target model's
  `vision`/`documents` flags (a model lacking vision won't offer image attach).
- Previews: `pdfx` (PDF), `video_player` (video), native image. Stored per §5.5.

### 9.7 Agents — embedded + user-defined

- **Agent Square** (元宝-style): browse embedded agents + user/imported agents in
  a card grid; tap to start a session pre-loaded with the agent's system prompt,
  preferred model/tag, enabled tools, and attached docs.
- **Builder:** create/edit an `Agent` (§5.3) — name, icon, prompt, model/tag,
  tools, attached files, params. User agents are included in config export.
- An agent session is a normal `Session` with `agentId` set; the `AgentRunner`
  seeds the system prompt + tool set, then uses the standard chat pipeline.

### 9.8 Incognito / temporary chat (元宝 parity)

A prominent toggle starts a session with `incognito = true`: kept in memory only,
**never written to Drift**, discarded on close. No title generation, no history
entry.

### 9.9 Cross-device sync (non-goal v1, designed-for)

Not built in v1. The data model (id-stable rows, export envelope §6.3) is
sync-friendly so a future `SyncBackend` plugin (user-supplied GitHub Gist / WebDAV
/ S3) can diff-merge exports without schema changes.

---

## 10. Project Structure & State Management

### 10.1 Directory layout

```
buddy/
├── lib/
│   ├── main.dart
│   ├── app/                 # MaterialApp, theme, go_router, DI bootstrap
│   ├── core/                # errors, result types, logging (redacting), utils
│   ├── data/
│   │   ├── db/              # Drift schema, DAOs, migrations
│   │   ├── secure/          # SecureKeyStore + Linux fallback vault
│   │   ├── repos/           # ProviderRepo, SessionRepo, AgentRepo, ConfigRepo
│   │   └── attachments/     # file store
│   ├── domain/              # entities (Provider, Model, Tag, Session, …), enums
│   ├── services/
│   │   ├── llm/             # LlmService, ProviderAdapter + openai/anthropic/google/compat
│   │   ├── image/           # ImageService + backends
│   │   ├── ocr/             # on-device PP-OCRv6 (engine, postprocess, worker isolate, downloadable package)
│   │   ├── speech/          # SpeechService + stt/tts backends (native/whisper/cloud)
│   │   ├── search/          # SearchService + backends
│   │   └── crypto/          # export envelope seal/open
│   ├── plugins/             # PluginRegistry, registries, first-party plugins
│   ├── features/            # one folder per feature (UI + controllers)
│   │   ├── chat/  draw/  call/  voice/  translate/  agents/  settings/  providers/
│   └── ui/                  # design system: tokens, components, cards
├── plugins_bundled/         # community plugins compiled in (v1)
├── docs/ARCHITECTURE.md     # this document
└── test/                    # unit + widget + golden tests
```

### 10.2 State management — Riverpod

- **Repositories & services** are providers (DI). Controllers are
  `AsyncNotifier`/`Notifier`.
- **Chat streaming:** `ChatController` subscribes to `LlmService.chat`, reducing
  the normalized event stream into an immutable `ChatState` the UI watches. Cancel
  = dispose the subscription + fire the `CancelToken`.
- **Why Riverpod:** compile-safe DI, testable (override providers in tests), no
  `BuildContext` coupling — fits a service-heavy app and the §3 layering.

### 10.3 UI system — beautiful, elegant, neat

- **Design tokens** (spacing/radius/typography/color) → Material 3 `ThemeData`,
  light/dark + dynamic color. One source of truth; no ad-hoc styling.
- **Component library** in `lib/ui/`: message bubble, omni-modal input bar
  (text+voice+attach+camera in one bar, 元宝-style), model-switcher sheet (grouped
  by tag), output cards (code, math, image gallery, sources, mind-map, table),
  immersive voice overlay, agent card.
- **CJK first-class:** bundled CJK-capable font + fallback chain; golden tests
  assert no clipping for CJK/long tokens.
- **Adaptive layout:** mobile = bottom-tab + drawer history; desktop/tablet =
  persistent sidebar + multi-pane. Same widgets, responsive breakpoints.
- **Blocked startup:** a process that cannot acquire the data-directory instance
  lock opens no database or key store and shows a localized blocked screen with
  **Quit** and **Try again**. Retry acquires ownership after the first process
  quits; native forwarding may instead focus the existing window.

### 10.4 App localization (i18n) & RTL

Distinct from the *translation feature* (§9.3): this is localizing **Buddy's own
UI**. For a Yuanbao-inspired, China-first product this is core, and i18n must be
structural from the first widget (retrofitting is one of the most expensive UI
refactors).

- **Pipeline:** `flutter_localizations` + ARB files (`gen-l10n`); all user-facing
  strings go through generated accessors — **no hardcoded literals** (enforced by
  lint). `AppSettings.locale` drives runtime locale switching.
- **Launch locales:** **zh-Hans + en** at minimum; structure supports adding more
  without code changes.
- **RTL:** the design system is direction-aware (use `Directionality`,
  start/end-relative `EdgeInsetsDirectional`, no hardcoded left/right). RTL matters
  even beyond UI locale because **translated content** (Arabic/Hebrew) renders in
  chat; golden tests cover an RTL pass.
- **Formatting:** dates/numbers via `intl`; locale-aware throughout.

---

## 11. Cross-Cutting Concerns

### 11.1 Observability & the privacy promise

The "nothing about prompts or keys is sent to us" promise (§1.3) is in tension
with wanting telemetry. We resolve it in favor of the promise:

- **Default: local-only.** A redacting logger (scrubs `Authorization`/`x-api-key`
  and message bodies) writes to a local ring buffer. Crashes are captured locally.
- **User-initiated bug reports.** A "export diagnostics" action bundles recent
  redacted logs + a crash trace for the user to attach to a report — *they* choose
  to share, nothing auto-uploads.
- **Optional opt-in crash reporting.** If we later add Sentry/Crashlytics, it is
  **off by default**, explicit opt-in, with PII scrubbing — and the privacy copy
  is updated to match. No silent analytics.

### 11.2 App-store compliance (BYO-key + AI content)

BYO-key apps that generate AI text/images face real review risk; design for it
now (a rejection blocks launch):

- **Moderation stance.** Documented: it's the user's own key and account with the
  provider; providers apply their own moderation; Buddy uses a safety default
  (e.g. Gemini `safetySettings`, §4.1) but is not a moderation backend.
- **Privacy declarations.** "No backend, no data collection" simplifies Apple
  Privacy Nutrition labels and Play Data Safety — declare it accurately (secure
  storage stays on-device, etc.).
- **Validate early.** Submit a thin build to TestFlight / Play internal track in
  Phase 1 to surface review issues before the full app is built.

### 11.3 Security hardening notes

- **Prompt injection via tool/search results.** Web-search and tool outputs are
  untrusted text that can carry "ignore previous instructions." Mitigation:
  results are wrapped in clearly delimited, role-tagged blocks (not merged into
  the system/user prompt), and the residual risk is documented. Full defense is
  research-grade and out of scope for v1.
- **Export-with-secrets.** Only AEAD-encrypted exports may contain secrets (§6.3);
  the UI warns loudly before producing any file that includes keys.

### 11.4 Cost & usage visibility

We already capture `UsageReport` per turn; v1 adds a lightweight **usage ledger**
that aggregates tokens by provider/model/day (and an optional cost estimate from
user-entered or bundled price tables). BYO-key users care about spend; this is
cheap given we have the data, and it does **not** reintroduce live token tracking
(it's post-hoc, not a pre-send budget meter).

### 11.5 Voice latency (immersive mode)

Immersive voice (§8.3) lives or dies on latency. Target **< ~800 ms to first
audio** per turn. Turn-taking is half-duplex: the microphone is closed while the
tutor thinks and speaks, so the tutor is never interrupted by voice (background
noise could trigger it). Tapping the circle stops the reply, cancelling
in-flight TTS *and* the LLM stream via `CancelToken`, then listens again.

---

## 12. Build Roadmap

### Phase 0 — De-risk (Week 1)

- Flutter app skeleton (router, theme, Riverpod, Drift, **ARB l10n + lint
  boundaries**) on all 5 targets.
- **CI from day one:** build matrix on Linux + macOS + Windows runners (macOS
  builds iOS/macOS); the test harness scaffolded (see §12 testing note below).
- **Linux spike (§2.3):** `flutter_secure_storage` read/write vs keyring;
  streaming SSE to `api.openai.com`; mic capture + native TTS playback.
- Decision gate: if the Linux spike fails irrecoverably, revisit framework
  *before* building features. (Expected to pass.)

### Phase 1 — MVP: chat that works with your own key

- `LlmService` + **OpenAI** and **Anthropic** adapters; normalized stream events;
  cancel/regenerate.
- Provider/Model/Tag CRUD; `SecureKeyStore`; tag-grouped model switcher.
- Chat UI: streaming, reasoning blocks, markdown/code/math, sessions in Drift,
  incognito toggle.
- **Exit criteria:** add an OpenAI *or* Anthropic key, chat with streaming +
  reasoning, switch models mid-session, history persists. Verified on iOS,
  Android, and one desktop.

### Phase 2 — General providers + media

- **Google GenAI** + **OpenAI-compatible** adapters (Ollama/Azure/self-host).
- Attachments (image/PDF/video) with capability gating.
- **Draw**: OpenAI + Gemini image backends (generate + edit + gallery).
- Config **export/import** with optional AES-GCM encryption.

### Phase 3 — Voice + translation + search

- `SpeechService`: native STT (mobile) + native TTS (all) + whisper desktop STT.
- Push-to-talk, read-aloud; **immersive voice mode** (cloud tier).
- **Translate**: text + voice; image OCR translate.
- **Web search**: multi-provider config + `web_search` tool in the tool loop.

### Phase 4 — Agents + plugin platform

- Agent builder + **Agent Square**; embedded agents seeded.
- `PluginRegistry` formalized; first-party features refactored to plugins;
  bundled community plugins toggleable.
- Polish pass: golden tests (incl. CJK), adaptive desktop multi-pane, theming.

### Phase 5 — Hardening & optional extras

- Redacting-logger audit; secret-handling review; large-history performance.
- Optional: cross-device `SyncBackend`; dynamic plugin loading evaluation (§7.4).

### Phase 6 — HarmonyOS NEXT (post-v1, §2.7)

- Stand up the parallel pipeline: `openharmony-sig/flutter_flutter` fork, DevEco
  Studio + OHPM + Hvigor CI runner, `flutter build hap`.
- Wire OHOS plugin overrides (`flutter_secure_storage_ohos`, sqflite/drift,
  `path_provider_ohos`, `file_picker_ohos`, `CoreSpeechKit` speech).
- Handle the `zh-CN`-leaning offline-TTS limitation by defaulting non-Chinese TTS
  to the cloud tier on HarmonyOS.
- Gate: only after iOS/Android/desktop are stable (avoid version-lock churn from
  the fork during active v1 development).

### Testing & CI strategy (spans all phases)

- **Test pyramid:** (1) **unit** — adapters tested against **recorded SSE
  fixtures** per vendor (the single highest-value tests: they lock the
  normalization + tool-call + error mapping contracts without network); services
  with fakes via Riverpod overrides. (2) **widget** tests for controllers/UI.
  (3) **golden** tests for the design system incl. CJK + an RTL pass. (4) a few
  **integration** smoke tests per platform.
- **CI matrix:** Linux + Windows + macOS runners (macOS builds iOS/macOS);
  analyze + test + the lint boundary gate (§2.5) + Drift migration tests (§5.7) on
  every PR.
- **Release/signing:** macOS notarization, Windows code signing, Android/iOS
  provisioning documented as a release checklist; reproducible build per platform.
- **Whisper model manager (P2):** a UI to download/resume/delete on-device STT
  models (§8.1) showing sizes; whisper.cpp is MIT and models are redistributable —
  noted for license clarity.

---

## 13. Open Questions (track before/while building)

1. **Default seed providers/models** — ship an empty catalog (pure BYO) or
   pre-seed common model definitions (no keys) for convenience?
2. **OCR for image translation** — on-device OCR plugin vs vision-model OCR as the
   default.
3. **Plugin distribution** — does the product need *dynamic* third-party plugins
   eventually? If yes, that reopens the sandbox question (§7.4) and would be the
   one place a future Rust/isolate boundary is reconsidered.

> These are intentionally deferred; none block Phase 0–1.
