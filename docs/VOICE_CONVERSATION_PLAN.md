# Voice Conversation Plan — Immersive + Practice modes

> Historical July 2026 proposal, superseded in part (2026-10-30).
> Current Call runs composed STT → LLM → TTS: English only with Kokoro, the
> on-device voice, and Auto-detect plus nine languages with a cloud read-aloud
> model. The tutor is never interrupted by voice; tapping the circle stops it.
> Local Qwen chat and `useLocalModel` were removed. There is no /practice
> button or drill. On-device GOP and spoken_fluency were removed;
> pronunciation feedback comes only from the selected cloud model. Grammar uses
> `call_correction_service.dart`. This proposal is not a current feature list.
> Since sherpa-onnx 2.0 (2026-11), on-device read-aloud reads only American
> English (Kokoro, phonemized by `english_g2p.dart`); MeloTTS was dropped, so
> Chinese and the other §1 languages need a cloud voice, and §10a no longer
> applies.
>
> Grounded in verified research (docs/SHERPA_MODEL_CATALOG.md) and the existing
> P2a voice stack (lib/services/speech/). Facts marked from empirical checks
> (archive inspection, debug harness) are noted.

## 1. Scope (locked)
- **Languages:** English, Spanish, French, Hindi, Italian, Japanese, Brazilian
  Portuguese, and Chinese (Mandarin). No Piper, Mimic3, MMS, or Whisper.
- **STT:** the English live Zipformer where applicable; SenseVoice for its five
  supported languages; Qwen3-ASR or configured cloud dictation for the other
  languages. Recognition is pinned per session.
  Chosen over Whisper: far better Mandarin accuracy (~8% vs ~22% CER), ~0.02
  RTF (near-instant, keeps turn latency low), one ~160MB model covers both.
- **TTS:** `kokoro-multi-lang-v1_0` for English, Spanish, French, Hindi,
  Italian, Japanese, and Brazilian Portuguese; MeloTTS for Chinese.
- **Half-duplex, turn-based, NO barge-in.** "Immersive/phone-call" here means
  HANDS-FREE turn-based (VAD auto-detects your turns; mic gated while the model
  speaks). Expected ~2–4s per turn with fp32 Kokoro.

## 2. Two modes, one engine
Both modes are the SAME turn loop; they differ only in the LLM prompt + a few
UX knobs — NOT in the engine.

| | Immersive | Practice |
|---|---|---|
| LLM prompt | natural conversation partner | language tutor (converse + gently correct) |
| Correction | off | on |
| Pronunciation score | no | yes (V1 now, V2 later) |
| Language | pinned per session | pinned per session |
| Feel | phone-call chat | learning session |

```dart
enum VoiceMode { immersive, practice }
```
Immersive is the simpler consumer (no tutoring/scoring) → ship it first.

## 3. The turn loop (shared)
```
[user picks: mode, language, voice]
loop:
  VAD listens (hands-free) OR user taps to talk
    → record until VAD endpoint (silence) / tap-stop
    → capable STT backend, pinned to the session language → transcript
    → LLM (active chat model), streamed, with the mode's system prompt
    → Kokoro TTS (chosen voice), pipelined (segment → prefetch → play)
    → show transcript + reply text (read while listening)
    → mic re-arms for the next turn
```
Mic is gated while the model speaks (no barge-in). Stop button ends the session.

## 4. Latency + quality pipeline (the "better quality + acceptable latency" target)
Kokoro fp32 is high quality but slow per chunk on CPU. Perceived latency is won
by the pipeline, not by degrading quality:

- **Persistent synth isolate** — load the Kokoro model ONCE in a long-lived
  isolate and stream sentence requests to it over a port. (Today each chunk
  spins `Isolate.run` and reloads the ~330MB model — huge waste. Load-once is
  the single biggest latency fix and benefits read-aloud too.)
- **Markdown-structural segmentation** — parse the reply's markdown into natural
  speech units (headings, list items, paragraph sentences), skip code/tables,
  instead of blind 240-char cuts. More natural pauses + clean skips.
- **Bounded prefetch queue (2–3 ahead)** — synthesize the next sentences while
  the current one plays; playback (seconds of audio) hides synth time, so after
  the first sentence audio is gapless. Bounded so we don't synth a whole long
  reply up front (memory + wasted work on stop).
- **numThreads = 4** on desktop/modern phones (from 2); real speedup, no quality
  cost. TTS stays **CPU** (CoreML segfaulted on VITS earlier; unsafe).

Expected feel: read-aloud smooth after ~1st sentence; conversation turns ~2–4s
after you stop speaking (acceptable for turn-based; not phone-call-snappy).

## 5. Models required
- **SenseVoice int8** (~160MB) — fast STT for en/zh/yue/ja/ko.
- **Qwen3-ASR** — broader-language batch STT fallback when installed.
- **kokoro-multi-lang-v1_0** (~333MB) — multilingual TTS with curated voices.
- **MeloTTS zh_en** — Chinese TTS.

## 6. Per-language model selection (settings)
The selected voice is persisted per language because Kokoro speaker ids occupy
different ranges:
```
voice.tts.speaker.en = 3
voice.tts.speaker.es = 28
voice.tts.speaker.zh = 0
```

## 7. Pronunciation scoring (practice mode only)
- **V1 (later, on-device, cheap):** prompt a target phrase → SenseVoice (or a
  Zipformer) with hotword biasing toward the expected text → score from
  edit-distance match + token confidence → 0–100 "intelligibility". Karaoke
  word highlight via timestamps. Measures intelligibility, NOT phonemes.
  Caveat: the sherpa Dart wrapper may not expose token confidence
  (`ys_log_probs`) yet → may need a wrapper patch or fall back to edit-distance.
- **V2 (much later):** phoneme-level GOP via a wav2vec2 CTC ONNX model + forced
  alignment (which phoneme was wrong). Bigger lift, steps outside sherpa.
- Not in the first conversation milestone.

## 8. Build order (NO code until this doc is approved)
1. **Persistent synth isolate + markdown segmentation + prefetch queue** —
   latency/quality; also upgrades existing read-aloud. Self-contained.
2. **Silero VAD** wiring (bundled in sherpa; the one missing primitive both
   modes need for hands-free turns) + tap-to-talk fallback.
3. **VoiceConversationController** — the shared turn loop (VAD→STT→LLM→TTS→loop),
   parameterized by VoiceMode.
4. **Immersive screen** (en/zh toggle, voice pick, hands-free + tap) — first
   working mode (partner prompt, no scoring).
5. **Practice preset** on the same controller/screen (tutor prompt + correction).
6. **Multilingual Kokoro v1.0 + MeloTTS** routing wired and synth-tested.
7. **Pronunciation scoring V1** (practice).

## 9. Deferred (out of scope — later paid upgrade)
- Voice cloning (PocketTTS/ZipVoice) — a separate personalization feature, not
  for a pronunciation reference.

## 10. Resolved decisions
- **Immersive language:** the selected language is pinned for the session. Read
  aloud independently auto-detects each passage and routes Chinese to MeloTTS.
- **Conversation context: support both, user-selectable. DEFAULT = (a) continue
  the current chat session.** Voice turns append to the active chat session's
  history (visible later in chat); the user can opt into (b) a fresh ephemeral
  voice session instead. Default is (a) for both modes. (Practice sessions may
  still be tagged so corrections/scores are distinguishable in history.)
- **Turn-taking: support both, settings option.** Hands-free VAD (auto-detect
  when the user stops) AND tap-to-talk, switchable in settings; default =
  hands-free VAD with tap always available.

### 10a. Consequence: language changes can reload the TTS frontend
Kokoro uses one model for seven languages, but its eSpeak language is a
load-time parameter. The persistent synth isolate reloads when that parameter
changes; Chinese switches to the separate MeloTTS model.

## 11. Practice tool design (build step #5 + #7) — decided

Scope: multilingual speaking practice as a dedicated Practice mode. Two
feedback dimensions: grammar/usage correction (LLM) and pronunciation scoring
where a local scorer exists.

### 11.1 LLM (grammar correction + conversation)
- **Split responsibilities (decided):**
  - **Conversation = a SMALL FAST LOCAL model** (answer + keep the topic going;
    does NOT need to be smart, needs to be FAST for the real-time voice loop).
    **Target (historical research target): Qwen3-4B Q4 GGUF (~2.5GB) on
    phones, Qwen3-8B Q4 on desktop** — "bigger model at 4-bit beats a smaller
    higher-precision one" within a memory budget [verified]. Supersedes the
    earlier Qwen2.5-1.5B/3B target.
  - **Runtime: prefer the `llamadart` package (MIT) over a DIY binding.**
    (UPDATED 2026-07-08 — see research §1 "Flutter integration paths".) A
    verified-publisher, MIT, actively-maintained package now covers all 6
    platforms incl. Windows/Linux/Web, needs NO local C++ toolchain (native
    archives resolved by its build hook), and exposes streaming chat +
    `ChatSession` + `hf://…GGUF` loading — exactly our need. This supersedes the
    earlier "build our OWN thin llama.cpp FFI binding" plan; DIY (or paying
    Telosnex fllama) is now plan-B only if `llamadart` fails the hands-on eval.
    Do NOT use pub.dev `fllama` (squatter). Cloud stays the v1 path + fallback.
  - **⚠️ Open (research §5 Q1): whether 4-bit Qwen3-4B is subjectively good
    enough for bilingual practice needs HANDS-ON eval — the "rivals 72B" claim
    was refuted. Spike + listen before committing v1 conversation to local.**
  - **Grammar correction = NON-real-time, REVIEW-time.** Not spoken, not shown
    mid-conversation. Computed as a separate pass, shown when the user goes back
    to REVIEW the conversation history (per-turn corrections + explanation).
    Quality over speed → cloud model or a batch local pass, after the turn.
- Conversation prompt is a Role.system message on the LLM call path (NOT
  ChatController.send). v1 uses the app's configured cloud model behind this.

### 11.1a Chinese TTS quality
Chinese uses **vits-melo-tts-zh_en** because Kokoro v1.0's Mandarin voices are
graded D upstream. Expressive Chinese TTS remains a future runtime/cloud option.

### 11.2 Pronunciation scoring
- **V1 (intelligibility, on-device, no native change):** target phrase →
  SenseVoice STT → edit-distance/word-match score (0–100) + per-word right/wrong
  highlight via the token TIMESTAMPS sherpa already exposes. Labeled
  "intelligibility" (could a native speaker understand you?), NOT phoneme
  accuracy. Limits (surfaced honestly): accent-tolerant; Mandarin TONE errors
  often uncaught (STT guesses the right character from context).
- **Karaoke cursor (audio-synced) — BLOCKED on missing infra (2026-07-08).**
  Two possible targets, both currently unbuildable:
  (a) highlight the ASSISTANT's reply while Kokoro reads it — sherpa TTS
  (`sherpa_onnx_tts.dart`) has `providesWordBoundaries => false`, i.e. raw
  samples, NO timing events. No signal to sync against.
  (b) highlight the USER's own attempt on replay — the `SttFinal.tokens`
  timestamps ARE plumbed for this, but the drill neither records nor replays the
  user's audio, so there's no playback clock either.
  What ships today is the STATIC per-word green/red highlight (post-scoring),
  which needs no timing. A true time-synced cursor requires either TTS word
  boundaries (a sherpa TTS change) or drill audio record+replay — deliberately
  not built speculatively.
- **V1.5 (decided — needs a sherpa-onnx C++ fork):** patch the SenseVoice decode
  to keep the softmax prob at the winning token and expose a
  `confidences: List<double>` through the C-API + Dart wrapper. Combine with the
  intelligibility score → flag "understood but pronunciation ambiguous" words.
  Heaviest piece (fork + patch csrc + rebuild onnx libs for macOS/iOS/Android).
- **V2 (out of scope):** true phoneme GOP + tone scoring (wav2vec2 phoneme model
  + forced alignment, or a cloud tier like Azure). sherpa has NO forced alignment
  (issue #3536) and NO phoneme models today.

### 11.3 Architecture
- CallController (VoiceMode.practice on the shared turn loop): tutor prompt,
  JSON parse, corrections surfaced inline. Sub-modes: free conversation (converse
  + gently correct) and read-aloud drills (show phrase → score pronunciation).
- Reuse: VAD, SenseVoice (language-pinned), Kokoro, dark immersive UI, read-while-
  streaming + tap-interrupt.

### 11.4 Build order (decided sequencing)
1. Practice scaffold: VoiceMode.practice turn loop + tutor system prompt + JSON
   output, on the EXISTING cloud LLM (unblocks the feature; no new runtime).
2. Practice UI: conversation view with inline corrections (reply + "you could
   say…" + zh/en explanation).
3. Pronunciation drill + intelligibility scoring V1 (STT-match + timestamps +
   per-word highlight).
4. V1.5 confidence patch (sherpa-onnx C++ fork → per-token confidence).
5. Local Qwen3 integration — **spike PASSED (desktop) + THIN INTEGRATION DONE
   (2026-07-08).** `llamadart` (MIT, all-platform, no C++ toolchain) +
   `unsloth/Qwen3-4B-Instruct-2507-GGUF` Q4_K_M ran the bilingual practice
   prompt on macOS/Metal with good EN+ZH quality, **~1s warm load, 104–348ms
   TTFT, ~18–29 tok/s**. **Integrated (practice-only, isolated):**
   `PracticeLocalLlm` wraps llamadart behind the same `LlmStreamEvent` shape;
   `CallController.start(useLocalModel:)` branches local vs cloud (preloads
   local, falls back to cloud on load failure); persisted
   `practiceUseLocalModelProvider` toggle + a header cloud/on-device button.
   Deliberately NOT wired into the dio/credentials `APIClient` provider system.
   Cloud stays the default. **Still pending (user):** on-device PHONE run
   (desktop tok/s won't hold on a phone) → gate whether local becomes the phone
   default. Supersedes both the "verify MLX package" AND "build our own binding"
   steps. See `spike/local_llm/` + research §1.
6. Remove "Call" from chat/draw; wire Practice as the entry. **DONE:** the
   immersive Voice-conversation ("Call") button was removed from the chat AND
   draw top bars; a "Speaking practice" button (→ `/practice`) is the entry in
   both. The `/voice` route + ImmersiveVoiceScreen remained then (deep-link
   valid) — only the top-bar entry points were removed, not the feature.
   *(Since removed: `/voice` and ImmersiveVoiceScreen went with the
   unreachable screens on 2026-10-29, as the drill did (APP-12, `9a71d00e`);
   Call is the feature now.)*
7. (Before shipping zh) Chinese TTS listening test — see §11.1a.


## Known build warning: Swift Package Manager (macOS)

*(Historical, July 2026: no longer seen. `flutter_tts` was removed on
2026-10-29 (`9a71d00e`), and `sherpa_onnx_macos` 2.0.3 ships a
`Package.swift`, so the macOS build uses Swift Package Manager for its
plugins (`FlutterGeneratedPluginSwiftPackage`); `macos/Podfile.lock` lists
only FlutterMacOS.)*

`flutter build macos` printed:
> The following plugins do not support Swift Package Manager for macos:
> flutter_tts, sherpa_onnx_macos

This is a **harmless warning, not an error** — the build succeeds (Flutter falls
back to CocoaPods for those two plugins). Root cause is upstream: `flutter_tts`
and `sherpa_onnx_macos` haven't adopted SPM yet. Flutter re-migrates the macOS
Xcode project to SPM on `pub get`, so editing `project.pbxproj` or toggling
`flutter config --no-enable-swift-package-manager` does NOT durably remove it.
No action on our side; it resolves when the plugins add SPM support (or we pin/
replace them). Do NOT hand-edit the pbxproj to strip SPM — it regenerates and
can break the `gal` deployment-target resolution mid-migration.
