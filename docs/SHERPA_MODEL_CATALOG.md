# sherpa-onnx Model Catalog (for Buddy's on-device voice)

> Research reference for choosing which downloadable on-device models Buddy
> should offer. Sourced from the official k2-fsa/sherpa-onnx docs
> (k2-fsa.github.io/sherpa/onnx/), GitHub releases (`asr-models` / `tts-models`
> tags), and HuggingFace (csukuangfj), mid-2026. Items marked **UNVERIFIED**
> are best-effort and should be confirmed before shipping.
>
> **How to read this:** this is a historical research menu, not Buddy's installed
> catalog. Current downloadable STT includes SenseVoice and Qwen3-ASR; TTS is
> Kokoro, American English only (MeloTTS was dropped 2026-11). Zipformer,
> Whisper and Piper listed here are research alternatives, not a promise that
> Buddy offers them. The current catalog in
> `lib/services/speech/models/speech_model_catalog.dart` and the user guide take
> precedence over the recommendations below (clarified 2026-10-30).
>
> **Key term — language auto-detection:** whether the model figures out the
> spoken language on its own (STT) vs. you must pre-select it. Only a few STT
> families support it (SenseVoice, Whisper). This is the single most important
> axis for a multilingual assistant.

---

## Part 1 — Speech-to-Text (STT / ASR)

### At-a-glance STT comparison

| Model | Stream? | Auto-detect lang? | Languages | Size (int8) | Speed (RTF) | Best for |
|---|---|---|---|---|---|---|
| **SenseVoice** | No (batch) | **YES** (`auto`) | zh, en, ja, ko, yue | ~160 MB | <0.02 | Multilingual dictation, CJK+EN |
| **Zipformer (streaming)** | **Yes** | No | per-model (en / zh / zh-en / ko / …) | ~72–300 MB | ~0.08 | Live captions, voice-typing |
| **Zipformer (offline)** | No | No | en / zh-en / ja / ru / vi / th / yue / … | ~30–300 MB | fast | Per-locale batch dictation |
| **Moonshine v2** | No | No | en (+ ar/zh/es/ja/ko/uk/vi as separate models) | ~32–120 MB | very fast | Low-end devices, English |
| **Whisper** | No | **YES** (`auto`) | 99+ (or `.en`) | 150 MB–3 GB | tiny fast → large slow | Rare languages, Whisper parity |
| **FireRedAsr v2** | No (CTC ~pseudo) | inherent zh/en | zh, en + 20 Chinese dialects | ~200–500 MB | med | Chinese dialects/accents |
| **Paraformer** | Both | inherent | zh, en, yue | ~86–230 MB | fast | High-accuracy Chinese |
| **Dolphin** | No | implicit (CTC) | 40 Eastern langs + 22 zh dialects | med | med | South/SE Asian languages |
| **Parakeet TDT (NeMo)** | Both | No | en / 25 European | med | fast (TDT) | English & European |
| **Canary (NeMo)** | No | No (prompted) | en, es, de, fr | med | med | EN/EU + translation |
| **GigaAM (NeMo)** | Both | No | ru | med | fast | Best open Russian |
| **TeleSpeech / WeNet** | No | No | zh (telephony / Wu / yue) | med | med | Narrow-band / dialects |

Release URL for all ASR archives: `https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models`

---

### 1. SenseVoice (Alibaba/FunASR) — *multilingual, auto-detect*
- **Archives:** `sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17` (fp32, ~1.02 GB) · `...-int8-2024-07-17` (~160 MB) · `...-int8-2025-09-09` (updated int8).
- **Mode:** Offline / batch (push-to-talk; no live streaming).
- **Languages:** Chinese, English, Japanese, Korean, Cantonese.
- **Auto-detect:** **YES** — set `language="auto"` (or pin a specific language).
- **Quality:** best-in-class CJK; upstream reports <5% CER on internal Chinese sets (**UNVERIFIED** in sherpa docs).
- **Speed:** RTF < 0.02 — extremely fast on mobile CPU.
- **Strengths:** multilingual + auto-detect + code-switching, built-in inverse text normalization (punctuation/numbers), small int8.
- **Weaknesses:** offline only (no live partial captions); 5 languages only.
- **Use case:** the default dictation model for a multilingual assistant.
- **License:** FunASR Model License v1.1 (model weights); retain attribution and the SenseVoiceSmall model name.

### 2. Zipformer (k2-fsa native) — *fastest, streaming; monolingual*
Two forms: **streaming (online)** for live captions, **offline** for batch.
- **Streaming variants:** `sherpa-onnx-streaming-zipformer-en-20M-2023-02-17` (~128 MB) · `-en-2023-06-26` · `-bilingual-zh-en-2023-02-20` (~511 MB) · `-zh-xlarge-int8-2025-06-30` · `-korean-2024-06-16` · `-bn-vosk-2026-02-09` (Bengali).
- **Offline variants:** `-zipformer-en-2023-06-26` · `-zh-en-2023-11-22` · `-ja-reazonspeech-2024-08-01` · `-ru-2024-09-18` · `-vi-30M-int8-2026-02-09` (~30 MB) · `-thai-2024-06-20` · `-cantonese-2024-03-13`.
- **Auto-detect:** **NO** — monolingual or *natively* bilingual (zh-en outputs both but doesn't route arbitrary languages).
- **Quality:** SOTA; large/xlarge ~2.0% WER on LibriSpeech (large sets **UNVERIFIED** exact %).
- **Speed:** ~0.08 RTF on ARM — true real-time, tiny memory; runs on Raspberry Pi / low-end Android.
- **Size:** 14M-param (~72 MB int8) → large (300–600 MB).
- **Use case:** live on-device dictation / voice-typing / captions (the streaming path).
- **Note:** bilingual-zh-en streaming is the practical "live + CJK" pick.

### 3. Moonshine (Useful Sensors) — *tiny, English-first*
- **Archives:** v1 `sherpa-onnx-moonshine-tiny-en-int8` (~32 MB) / `-base-en-int8` (~105 MB); v2 (2026) adds `-ar/-zh/-es/-ja/-ko/-uk/-vi` (each a separate model).
- **Mode:** offline (fast on short chunks).
- **Auto-detect:** **NO** — load the specific-language model.
- **Quality:** best compute-to-accuracy ratio; ≈ Whisper Base at a fraction of compute (~10–12% long-form WER, **UNVERIFIED**).
- **Strengths:** runs in WASM / very low-end mobile without thermal issues.
- **Use case:** ultra-light English (or one specific language) on legacy devices.

### 4. Whisper (OpenAI) — *broad languages, auto-detect, heavy*
- **Archives:** `sherpa-onnx-whisper-tiny[.en]` (~150 MB) · `-base[.en]` · `-small` · `-medium` · `-large-v3` (~3 GB fp16).
- **Auto-detect:** **YES** (`language=""`/`auto`). Also used for isolated spoken-language-ID.
- **Speed:** `tiny.en` ~0.15 RTF on Pi 4; `large-v3` RTF > 1.0 on CPU (GPU/NPU only).
- **Weaknesses:** encoder-decoder hallucinates/loops on noise; heavier than Zipformer.
- **Use case:** rare languages outside SenseVoice/Zipformer, or Whisper parity. Prefer tiny/base/small on-device.

### 5. FireRedAsr v2 (FireRedTeam) — *Chinese dialects*
- **Archives:** `sherpa-onnx-fire-red-asr-large-zh_en-2025-02-16` (v1 AED) · `-asr2-ctc-zh_en-int8-2026-02-25` (v2 CTC, fast) · `-asr2-zh_en-int8-2026-02-26` (v2 AED).
- **Languages:** zh, en, + 20 Chinese dialects (Cantonese, Sichuan, Wu, Minnan, Henan, …).
- **Auto-detect:** no flag needed — code-switching/dialects handled natively.
- **Size:** ~200–500 MB. **Use case:** Chinese market, heavy regional accents.

### 6. Paraformer (Alibaba) — *high-accuracy Chinese*
- **Archives:** offline `sherpa-onnx-paraformer-zh-int8-2025-10-07` (Sichuan/Chongqing), `-zh-2024-03-09`, `-en-2024-03-09`; streaming `-streaming-paraformer-bilingual-zh-en`, `...trilingual-zh-cantonese-en`.
- **Both** streaming + offline; strong timestamps; often beats Whisper on Chinese. Size ~86–230 MB.

### 7. Dolphin (DataoceanAI) — *South/SE Asian breadth*
- **Archives:** `sherpa-onnx-dolphin-base-ctc-multi-lang-int8-2025-04-02`, `-small-...`. 40 Eastern languages + 22 Chinese dialects. Offline. Best open coverage for under-served Asian languages.

### 8. NeMo (NVIDIA)
- **Parakeet TDT:** `-parakeet-tdt-0.6b-v3-int8` (25 European langs) · `-v2-int8` (en) · `-parakeet_tdt_ctc_110m-en-...`; streaming `nemotron-speech-streaming-en-0.6b-560ms-int8-2026-04-25`. Robust EN/EU, fast TDT. Auto-detect: **NO**.
- **Canary:** `-canary-180m-flash-en-es-de-fr-int8` (en/es/de/fr; needs `src_lang`/`tgt_lang` prompt; can translate). Auto-detect: **NO**.
- **GigaAM:** `-ctc-giga-am-v2-russian-2025-04-19` / transducer — best open Russian.
- **Conformer-CTC / Citrinet:** baseline EN, superseded by Parakeet.

### 9. TeleSpeech & WeNet
- **TeleSpeech:** `sherpa-onnx-telespeech-ctc-int8-zh-2024-06-04` — narrow-band telephony Chinese.
- **WeNet:** `-wenetspeech-wu-u2pp-conformer-ctc-zh-int8-2026-02-03` (Wu) · `...yue-u2pp...2025-09-10` (Cantonese) — precise regional variants.

---

## Part 2 — Text-to-Speech (TTS)

RTF figures below are on a Raspberry Pi 4 (lower-bound mobile), from sherpa docs.
Release URL for all TTS archives: `https://github.com/k2-fsa/sherpa-onnx/releases/tag/tts-models`

### At-a-glance TTS comparison

| Model | Languages | Voices | Quality | SR | RTF (Pi4) | Size | Best for |
|---|---|---|---|---|---|---|---|
| **Kokoro v1.1** | zh, en | 103 | high-fidelity | 24k | ~3.2–7.6 | ~310 MB | Premium multilingual narration |
| **Kokoro en v0.19** | en | 11 | high-fidelity | 24k | — | ~330 MB | Premium English |
| **Piper (VITS)** | 40+ (per-model) | 1–904 | decent→natural | 16/22k | ~0.35–0.8 | ~60–75 MB | Edge/mobile, i18n, small |
| **MeloTTS zh_en** | zh+en | 1 | natural | 44.1k | ~2.5–6.7 | ~163 MB | zh/en code-switching |
| **Matcha** | en / zh | 1 | very natural | 22k | ~0.4–0.9 | ~72+51 MB | Quality between Piper & Kokoro |
| **VITS (ljs/vctk/aishell3)** | en / zh | 1–174 | decent→natural | 8–22k | ~2.2 | ~109–116 MB | Multi-voice datasets |
| **KittenTTS** | en | 8 | decent (edge) | — | fast | tiny | Android screen-reader/APK |
| **Supertonic 3** | 31 langs | multi | — | — | — | int8 | Massive multilingual |
| **MMS (Facebook)** | 1000+ | 1/lang | varies | — | — | small | Under-resourced languages |
| **PocketTTS** | multi | clone | — | — | — | var | Zero-shot cloning (no ref text) |
| **ZipVoice** | zh+en | clone | — | — | — | var | Cloning (needs ref text) |

### 1. Kokoro — *premium, multi-voice*
- **`kokoro-multi-lang-v1_1`** (+ `kokoro-int8-multi-lang-v1_1`): zh+en, **103 speakers**, 24 kHz, high-fidelity; ~310 MB (model), ~718 MB uncompressed; RTF ~3.2 (4 thr). Legacy `-v1_0` (53 speakers).
- **`kokoro-multi-lang-v1_0`**: Buddy exposes **9 A/B/C-grade American English voices**, 24 kHz; ~333 MB. Other languages, Chinese included, use a cloud voice.
- **Strengths:** best naturalness, expressive, bilingual CJK+EN, many voices.
- **Weaknesses:** large + heavier CPU than VITS on low-end ARM.
- **Extra data:** **YES** — `espeak-ng-data`, `lexicon-us-en.txt`, `lexicon-zh.txt`, `number-zh.fst`, `phone-zh.fst`, `date-zh.fst`. sherpa-onnx 2.0 ignores `espeak-ng-data`: its frontend reads only the lexicons and drops unknown words, so Buddy phonemizes English itself and sends phonemes (`english_g2p.dart`); the other non-Chinese languages need an external phonemizer.
- **License:** Apache-2.0.

### 2. Piper (VITS) — *tiny, fast, 40+ languages*
- **Archives:** `vits-piper-<locale>-<voice>-<quality>` — e.g. `vits-piper-en_US-libritts_r-medium` (904 speakers!), `-en_US-amy-low`, `-en_US-glados` (single), plus zh_CN/de/fr/es/… and low/medium/high tiers.
- **Quality:** low/medium can sound metallic; high is natural. 16/22.05 kHz.
- **Speed:** ~0.35–0.8 RTF — real-time on any phone. **Size:** ~60–75 MB.
- **Strengths:** fastest, smallest, massive language coverage. **Weakness:** single-model multilingual mixing rarely supported; medium tier a bit robotic.
- **Extra data:** **YES** — `espeak-ng-data`, which sherpa-onnx 2.0 no longer reads: Piper voices need an external phonemizer (`phonemeCodepoints`).

### 3. VITS (non-Piper)
- **`vits-melo-tts-zh_en`**: zh+en bilingual, single speaker, **44.1 kHz**, ~163 MB, RTF ~2.5–6.7. Great zh/en code-switch, but English limited to `lexicon.txt` vocab. Needs `lexicon.txt` + `.fst`.
- **Icefall/Coqui/OpenSLR:** `vits-ljs` (en, 1 voice, ~109 MB) · `vits-vctk` (en, 109 voices) · `vits-aishell3` (zh, 174 voices, 8 kHz) · `vits-zh-hf-theresa` (zh anime/game). Need `lexicon.txt` + `.fst`.

### 4. Matcha — *quality/speed sweet spot (2-stage)*
- **Archives:** `matcha-icefall-en_US-ljspeech`, `matcha-icefall-zh-baker`. Single speaker, 22 kHz, RTF ~0.4–0.9. ~72 MB acoustic + **~51 MB vocoder** (Vocos/HiFi-GAN — 2-stage pipeline).
- **License caveat:** zh-baker dataset is **non-commercial only**.
- **Extra data:** en → `espeak-ng-data` (needs an external phonemizer since sherpa-onnx 2.0); zh → `lexicon.txt`+`.fst`; both need an external vocoder onnx.

### 5. KittenTTS — *edge / screen-reader*
- **Archives:** `kitten-nano-en-v0_1-fp16`, `-nano-en-v0_2-fp16`, `-mini-en-v0_1-fp16`. English, 8 voices, tiny. Ships an Android TTS-engine APK for system-level screen reading.

### 6. Supertonic 3 — *31 languages, one model*
- **Archive:** `sherpa-onnx-supertonic-3-tts-int8-2026-05-11`. Multi-speaker, 31 languages (ar, fr, ja, ko, es, sv, vi, …). Unified multilingual backend.

### 7. MMS (Facebook) — *1000+ languages*
- **Archives:** `vits-mms-<lang>` (e.g. `vits-mms-eng`). 1000+ languages incl. under-resourced (Swahili, Hausa, …). One voice per language.

### 8. Voice cloning (zero-shot)
- **PocketTTS** (`sherpa-onnx-pocket-tts-int8-2026-01-26`): multi-language, clones from a 3–5 s reference **audio only** (no transcript). Best cloning UX.
- **ZipVoice** (`sherpa-onnx-zipvoice-distill-int8-zh-en-emilia`): zh+en, clones but needs **both** reference audio **and** its exact transcript; needs external vocoder.

---

## Part 3 — Recommended for Buddy (availability-first, on-device)

Buddy's principle: free, on-device, zero-cost baseline; pick by use case, not one
global model. Suggested catalog to offer users:

### STT (voice input)
1. **SenseVoice int8** (~160 MB) — **default dictation.** Multilingual + auto-detect + code-switching + punctuation. The single best fit for a multilingual assistant. *(Already in Buddy.)*
2. **Streaming Zipformer bilingual zh-en** (or `en-20M` for English-only, ~128 MB) — **live / one-to-one voice chat** (real-time partials). *(The July 2026 catalog shipped en-20M; it considered the bilingual-zh-en streaming model for CJK live. No catalog model uses Zipformer now.)*
3. **Whisper small/base** (auto-detect) — **opt-in "rare language" fallback** for languages SenseVoice lacks. Warn about battery + no streaming. *(The July 2026 catalog shipped tiny.en — it considered multilingual base instead of `.en` so auto-detect would work. Whisper is not in the catalog now.)*
4. *(Optional, market-specific)* **FireRedAsr v2** for Chinese dialects; **Dolphin** for South/SE Asian breadth.

### TTS (read-aloud)
1. **Piper medium** (~70 MB) — **default read-aloud.** Tiny, fast, real-time on any device; pick a good `en_US` voice (e.g. `libritts_r-medium` for multi-voice, or a clean single voice). *(The July 2026 catalog shipped `amy-low`; `-medium` sounds notably better for little extra size. Piper is not in the catalog now: Kokoro is the only on-device voice.)*
2. **Kokoro v1.0** (~333 MB) — improved English read-aloud. Buddy deliberately exposes only the A/B/C-grade American English voices; Chinese uses a cloud voice.
3. *(Optional)* **MeloTTS zh_en** for strong zh/en code-switch at moderate size; **Supertonic 3** for broad multilingual; **KittenTTS** for the smallest footprint.

### Gaps in the July 2026 5-model catalog (why they "didn't fit")

*(That catalog is gone: today's is SenseVoice, Qwen3-ASR 0.6B and 1.7B and Kokoro, in `speech_model_catalog.dart`.)*

- **STT auto-detect only partly wired:** it shipped `whisper-tiny.en` (English-only → no auto-detect). For real multilingual fallback, ship **multilingual Whisper base/small**, not `.en`.
- **No live CJK:** its streaming model was `en-20M` (English only). Add **streaming bilingual zh-en Zipformer** for live CJK dictation / voice chat.
- **TTS quality:** `amy-low` (low tier) is the most robotic Piper option; **medium** tier is a clear, cheap upgrade.
- **CJK read-aloud:** Kokoro's Mandarin voices are all upstream grade D, so Buddy reads Chinese with a cloud voice (MeloTTS was offered until 2026-11).
- **Not represented at all** (candidates to add): MeloTTS (zh/en), Matcha (quality), Supertonic (31 langs), MMS (1000+ langs), voice cloning (PocketTTS/ZipVoice), FireRedAsr/Dolphin/Paraformer (dialects & Chinese accuracy).

### Practical selection guidance
- **Everyday multilingual user:** SenseVoice (STT) + Piper medium or Kokoro v1.1 (TTS).
- **Chinese-heavy user:** SenseVoice or FireRedAsr (STT) + Kokoro v1.1 or MeloTTS (TTS).
- **Low-end device:** Moonshine tiny / Zipformer 20M (STT) + Piper low (TTS).
- **Max language coverage:** Whisper small + Dolphin (STT) + Supertonic 3 / MMS (TTS).
