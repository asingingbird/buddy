# Local TTS model comparison for Buddy

> Research and design note, 2026-07-22.
>
> Scope: offline/local text-to-speech for read-aloud and voice calls on
> desktop and mobile, with Mandarin quality as a first-class requirement.
>
> **Status (2026-11-30):** historical research, not a current plan or feature
> list. The owner decided on 2026-11-05 that on-device read-aloud is Kokoro
> v1.0, American English only: "This is the intended scope, not a gap to fill".
> Every other language, Chinese included, is read by a cloud read-aloud model;
> MeloTTS was dropped. Buddy has no system TTS fallback (recommendation 5 below
> was not taken), the settings page is **Voice & speech**, and the Mandarin
> listening test of §7 (Mandarin quality corpus) is not planned. The catalog in
> `lib/services/speech/models/speech_model_catalog.dart` takes precedence.

## 1. Decision summary

Qwen3-TTS has been removed from Buddy. Its local implementation was too large
and too slow for the intended desktop experience, and it was not viable for
phones. It remains in this document only as a measured historical baseline; it
is not a fallback and should not be restored without substantially different
runtime and device evidence.

There is currently no local model that simultaneously provides:

- high-quality Mandarin;
- arbitrary natural-language tone instructions;
- deterministic speaker and prosody;
- comfortably faster-than-realtime inference on phone CPUs; and
- a production-ready Flutter/mobile deployment path.

The recommended replacement strategy is therefore:

1. **Prototype MOSS-TTS-Nano ONNX as the primary modern local candidate.** It
   has the best overall feature fit: Chinese, streaming, CPU-first inference,
   voice cloning, an official Android ONNX example, and lower storage than the
   removed Qwen backend. Its Mandarin quality, phone latency, memory use, and
   long-run stability still require Buddy-specific validation.
2. **Benchmark Matcha Chinese-English as the compact deterministic baseline.**
   It is much smaller and already supported by sherpa-onnx, but it has one
   16-kHz speaker, no tone instructions, and unresolved training-data
   provenance for commercial distribution.
3. **Evaluate ZipVoice-Distill INT8 only as a compact quality/voice-cloning
   tier.** It should sound more natural than basic VITS-class models, but
   published evidence puts CPU inference around realtime rather than
   comfortably faster than realtime.
4. **Treat CosyVoice3 as an optional desktop-GPU experiment.** It is the
   closest replacement for natural-language tone control, but its multi-GB
   runtime and GPU-oriented deployment make it unsuitable for Buddy's phone
   backend.
5. **Keep installed system TTS as a zero-download fallback where available.**
   It will not provide a consistent Buddy voice across operating systems.

For the first replacement spike, MOSS-TTS-Nano and Matcha should be measured
side by side. MOSS is the strategic feature candidate; Matcha is the small,
low-integration control case.

## 2. Requirements

### 2.1 Read-aloud

- Use the speaker selected in **Settings -> Speech & Voice**.
- Pin one neutral, steady, news-reader-level style for that speaker.
- Never pass an LLM-generated tone instruction to read-aloud.
- Follow the user's speaking-speed setting predictably.
- Avoid speaker, tone, pace, and sampling surprises between chunks.
- Start quickly, synthesize ahead of playback, cancel promptly, and survive
  long sequences without hanging after a chunk.

### 2.2 Voice calls

- Preserve the LLM-generated tone instruction in the call request.
- Pass it only to a backend that explicitly supports tone instructions.
- A backend without tone support remains acceptable, but the missing
  capability must be represented explicitly rather than silently pretending
  to support it.
- For instruction-free models, Buddy may optionally map the requested tone to
  a small curated same-speaker reference bank, for example `neutral`, `warm`,
  `happy`, `concerned`, and `serious`. This is an experimental approximation,
  not equivalent to free-form tone instructions.
- Call latency requires both low time-to-first-audio and sustained generation
  faster than playback.

## 3. How to read the latency figures

Real-time factor (RTF) is synthesis time divided by generated audio duration:

- `RTF < 1.0`: generation is faster than playback.
- `RTF = 1.0`: 10 seconds of speech requires about 10 seconds of synthesis.
- `RTF = 3.7`: 10 seconds of speech requires about 37 seconds of synthesis.

RTF is not time-to-first-audio (TTFA). A model can emit an early first chunk
but still underrun later if its RTF is greater than 1. Conversely, a
non-streaming model can have a good RTF but still make the user wait for the
whole utterance.

Numbers below are not directly comparable unless the hardware, thread count,
quantization, prompt length, output length, and warm/cold state match. Vendor
claims are therefore labeled separately from Buddy measurements and published
device benchmarks.

## 4. Comparison

| Model | Latency evidence | Mandarin quality | Languages | Tone, speaker, and speed | Footprint and deployment | Buddy assessment |
|---|---|---|---|---|---|---|
| **Qwen3-TTS 0.6B (removed)** | Buddy desktop: 1.72-s load, 1.28-s first PCM, 6.80-s synthesis for 1.82 s of audio, **RTF 3.73**, and 2.04-GB RSS | High; previously Buddy's quality/control reference | 10: Chinese, English, Japanese, Korean, German, French, Russian, Portuguese, Spanish, Italian | Free-form tone instructions and preset speakers | Buddy assets were about 1.67 GB | Historical baseline only. Removed because it was too heavy and slow; do not use as fallback |
| **MOSS-TTS-Nano ONNX** | Project claims realtime streaming on four CPU cores; its ONNX path is claimed to be nearly 2x the original and smooth on one M4 CPU core. No exact RTF or production Android result is published | Promising but unproven. No Nano-specific Mandarin MOS/CER synthesis result has been published | Repository says 20 languages but currently enumerates 19, including Chinese, English, Japanese, Korean, Arabic, Persian, and major European languages | **No documented free-form tone instruction.** Supports reference/built-in voices. No verified exact model-speed control; use playback speed | About 673 MB of TTS ONNX assets plus about 90 MB for the codec; Apache-2.0. Official browser and minimal Android ONNX examples | **Primary strategic prototype.** Best combination of CPU-first streaming, Chinese, voice selection, and mobile evidence, but must pass quality/stability gates |
| **Matcha Chinese-English** | No trustworthy benchmark for this exact bilingual model. The related Chinese Baker model reaches RTF 0.391 on a Raspberry Pi 4 with four threads, but that number cannot be transferred directly | Conventional, steady fixed voice. The 16-kHz output limits richness | Chinese and English | **No tone instruction.** One speaker; native speed setting | About 72-MB acoustic model plus 51-MB Vocos. Supported by sherpa-onnx. Artifact licensing is permissive-looking, but training-data provenance needs review | **Best compact control case.** Low integration cost and likely deterministic, but one speaker and provenance concerns are serious weaknesses |
| **ZipVoice-Distill INT8** | Paper reports about RTF 1.22 on one Xeon core at four flow steps. One Pixel 10 Pro contributor report measured about RTF 1.0; that is anecdotal, not a controlled benchmark | Strong voice similarity and more natural cloning than conventional VITS-class voices; INT8 trades away some quality | Chinese and English | **No free-form tone instruction.** Style can be inherited from reference audio; speed control is available | 123M parameters; model plus Vocos download is roughly 160 MB; Apache-2.0; supported by sherpa-onnx | **Compact quality experiment, not the latency default.** Around-realtime generation and reference processing are poor fits for fluid phone calls |
| **MeloTTS Chinese ONNX** | Official sherpa benchmark on Raspberry Pi 4: RTF 2.518 with four threads | Reasonably intelligible fixed Mandarin but less expressive than current cloning/generative models | This checkpoint supports Chinese and English | **No tone instruction.** One speaker; speed control is available | 163-MB, 44.1-kHz VITS model; MIT; already matches Buddy's VITS path | Easy integration, but it does not solve weak-device latency |
| **CosyVoice3 0.5B** | Project claims first audio as low as 150 ms, but does not identify the hardware for that headline. Optimized deployment paths emphasize GPU, vLLM, and TensorRT | High. Official Chinese evaluation reports CER 1.21 and speaker similarity 78.0 for the base checkpoint | 9 languages plus 18+ Chinese dialects and accents | **Yes:** natural-language emotion, dialect, speed, and volume instructions; zero-shot speaker cloning | Runtime subset is roughly 4.4 GB; the full model repository is 9.75 GB; Apache-2.0 | Closest tone-capable Qwen replacement, but only as an optional desktop-GPU experiment—not a mobile backend |
| **Installed system TTS** | Normally has the lowest operational startup cost because there is no Buddy model load; exact latency depends on OS and voice | Often good Mandarin, but quality and pronunciation vary by installed voice | Depends on the operating system and installed voice packs | No free-form tone instruction; normally exposes speaker, rate, and pitch | No Buddy model download. Voice identifiers and offline availability vary across devices; Flutter coverage is platform-dependent | Useful fallback, not a deterministic cross-platform Buddy identity |

Quality descriptions are engineering assessments, not a shared cross-model
MOS ranking. The projects do not publish one comparable Mandarin listening
benchmark.

## 5. Candidate details

### 5.1 MOSS-TTS-Nano: best feature fit, highest uncertainty

Why it is first:

- 100M-parameter TTS model plus a roughly 20M-parameter audio tokenizer;
- CPU-first design and realtime streaming claim;
- Chinese and English plus broader multilingual support;
- reference voice cloning and built-in voices;
- automatic long-text chunking;
- standalone ONNX Runtime path without PyTorch;
- official browser reader and Android ONNX smoke example; and
- Apache-2.0 licensing.

Important weaknesses:

- no documented natural-language emotion/tone instruction;
- no exact official CPU RTF, TTFA, memory, or phone battery measurements;
- no published Nano-specific Mandarin synthesis-quality table;
- about 763 MB of model files is smaller than removed Qwen, but still large
  for an optional phone download;
- native output is 48-kHz stereo, increasing codec and audio-processing work;
- it is autoregressive, so repeated/dropped content and sampling stability need
  endurance tests; and
- the Android sample uses pre-tokenized prompts. Production custom text needs
  an Android-compatible SentencePiece path and a proper text-normalization
  solution.

For read-aloud, every selectable Buddy speaker should map to a short,
licensed, neutral news-style reference recording. Use fixed decoding settings
and a fixed seed if the runtime exposes one. Treat this as perceptual
determinism rather than assuming bit-identical audio across platforms.

For calls, the same speaker can use a neutral reference. A same-actor style
bank may approximate a few tone categories, but it must be validated for
speaker drift and must not be advertised as free-form instruction support.

### 5.2 Matcha Chinese-English: compact deterministic baseline

Matcha is valuable because it tests whether Buddy can meet the UX requirement
with a much simpler model:

- small model and vocoder;
- sherpa-onnx already supports the model family and Dart/mobile deployment;
- fixed input normally produces steadier output than an autoregressive audio
  language model; and
- native speed control is available.

Its limitations are substantial:

- only one speaker, so it does not satisfy a multi-speaker settings experience
  unless Buddy ships multiple licensed checkpoints;
- no emotion or tone instructions;
- 16-kHz output has a lower quality ceiling; and
- the bilingual model's training-data provenance is not sufficiently clear
  for distribution without a license audit.

The faster Matcha Baker checkpoint is not a shipping substitute: the Baker /
DataBaker training data is explicitly non-commercial.

### 5.3 ZipVoice-Distill INT8: quality per megabyte

ZipVoice is the best compact candidate when voice cloning and naturalness are
more important than first-turn latency. It supports Chinese and English,
distillation to four flow steps, CPU ONNX INT8, and sherpa-onnx deployment.

Costs and risks:

- published CPU performance is around realtime, not comfortably below it;
- sherpa usage is effectively offline/whole-utterance generation even when
  invoked asynchronously;
- every selected voice needs reference audio and its exact transcript;
- mismatched reference audio and transcript reduce quality;
- long prompt audio slows inference;
- reference encoding can be noticeable on phones and should be cached if the
  runtime API permits it; and
- there is no natural-language tone instruction.

It is a reasonable `High quality / slower` option after the read-aloud default
is solved, but not the first replacement backend.

### 5.4 CosyVoice3: true instructions, wrong device class

CosyVoice3 is the closest functional replacement for Qwen's call controls:

- explicit natural-language emotion, dialect, speed, and volume instructions;
- nine languages and many Chinese dialects/accents;
- strong published Chinese content and speaker-similarity results;
- streaming architecture; and
- Apache-2.0 licensing.

The practical runtime subset is several gigabytes, and the official
high-performance paths assume desktop/server GPU infrastructure. It should not
be introduced as Buddy's standard local runtime. If Buddy later adds an
optional local-GPU backend, CosyVoice3 is worth comparing against the
instruction-free CPU candidates.

## 6. Proposed Buddy backend policy

Each TTS backend should advertise capabilities rather than relying on model
names in call/read controllers:

```text
supportsStreaming
supportsCancellation
supportsToneInstruction
supportsReferenceVoice
supportsPresetSpeakers
supportsNativeSpeed
supportedLanguages
sampleRate
```

### Read-aloud policy

```text
speaker       = settings.speechVoice.selectedSpeaker
style         = fixed neutralNews profile for that speaker
tonePrompt    = never supplied
speed         = exact user setting
decoding      = fixed configuration and seed where supported
chunking      = deterministic sentence/paragraph segmentation
prefetch      = bounded synthesis ahead of playback
```

If a model does not provide reliable native duration control, apply the user's
speed through a pitch-preserving playback/time-stretch stage. Semantic prompts
such as "speak faster" are not an exact substitute for a numeric speed
setting.

### Call policy

```text
requestedTone = LLM-generated call tone instruction

if backend.supportsToneInstruction:
    pass requestedTone to the backend
else if backend has a validated discrete style-reference bank:
    map requestedTone to the nearest supported style
else:
    synthesize with the pinned neutral/default style
    record/report that tone control was unsupported
```

The absence of tone support is acceptable for lightweight backends, but the
capability distinction must be visible in settings/model metadata and test
coverage.

## 7. Benchmark and acceptance gate

Run the same harness on the development desktop and at least one representative
midrange Android phone.

### Performance

- cold model-load time;
- cold and warm TTFA, p50 and p95;
- RTF, p50 and p95;
- peak RSS and steady-state RSS;
- cancellation latency during active generation;
- gap/underrun rate while synthesizing ahead;
- 20-minute sustained thermal and battery behavior; and
- storage download and on-disk expansion.

Suggested UX targets, to be validated against the app:

- call warm TTFA at or below roughly 400-500 ms;
- read-aloud warm TTFA at or below roughly 700 ms;
- sustained RTF comfortably below 1.0, preferably at or below 0.7 to retain
  prefetch headroom; and
- prompt cancellation without waiting for the current utterance to finish.

### Stability

- at least 100-500 consecutive chunks without a hang;
- repeated start/stop/restart cycles;
- cancellation at model load, prefill, first audio, and mid-generation;
- rapid read-aloud navigation between messages;
- model disposal and reinitialization; and
- long text with deterministic bounded chunking.

### Mandarin quality corpus

Use 100 or more representative utterances covering:

- common conversational Chinese;
- news/reporting prose;
- dates, times, money, percentages, phone numbers, and units;
- polyphonic characters;
- names and place names;
- punctuation and quotation;
- Chinese-English code switching;
- very short call replies; and
- long read-aloud paragraphs.

Perform a blind listening comparison against saved samples from the removed
Qwen backend and the current Kokoro baseline. Score intelligibility,
naturalness, speaker stability, prosody stability, code switching, unexpected
pauses, repetitions, and omissions.

MOSS-TTS-Nano should not become the default merely because it starts producing
audio. It must pass the endurance test and the Mandarin listening test.

## 8. Secondary and rejected paths

- **MeloTTS:** easy VITS integration, but its published Raspberry Pi result is
  much too slow to justify it as the phone solution.
- **AISHELL3 VITS:** very small/fast quantized variants and many speakers, but
  8-kHz output imposes a telephone-grade quality ceiling. It may be an
  emergency low-power fallback, not premium read-aloud.
- **Matcha Baker:** attractive Pi latency, but non-commercial data rules it out
  for normal distribution.
- **Piper Chinese voices:** compact, but available Chinese voice cards have
  unclear or non-commercial dataset licensing.
- **Supertonic 3:** strong mobile deployment story, but Chinese is not among
  its supported languages.
- **GPT-SoVITS:** interesting desktop CPU/GPU cloning quality, but the official
  stack is Python/PyTorch with no production Android/iOS runtime.
- **VoxCPM, Fish Speech, Spark-TTS, F5-TTS, IndexTTS2, and similar large
  expressive models:** GPU footprint, non-commercial/custom licenses, or lack
  of mobile deployment prevents them from solving Buddy's local phone need.
- **A new ncnn, MNN, or ExecuTorch runtime:** changing runtimes does not create
  a better licensed Mandarin model. Keep ONNX Runtime/sherpa-onnx unless a
  selected model demonstrates a concrete, measured reason to add another
  native stack.

## 9. Sources

Primary project documentation and model cards:

- Qwen3-TTS 0.6B CustomVoice: <https://huggingface.co/Qwen/Qwen3-TTS-12Hz-0.6B-CustomVoice>
- MOSS-TTS-Nano repository: <https://github.com/OpenMOSS/MOSS-TTS-Nano>
- MOSS-TTS-Nano ONNX weights: <https://huggingface.co/OpenMOSS-Team/MOSS-TTS-Nano-100M-ONNX/tree/main>
- MOSS Audio Tokenizer Nano ONNX weights: <https://huggingface.co/OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX/tree/main>
- MOSS Android ONNX example: <https://github.com/OpenMOSS/MOSS-TTS-Nano/tree/main/examples/android_onnx_runtime>
- sherpa-onnx Matcha Chinese-English: <https://k2-fsa.github.io/sherpa/onnx/tts/all/Chinese-English/matcha-icefall-zh-en.html>
- sherpa-onnx TTS RTF table: <https://k2-fsa.github.io/sherpa/onnx/tts/pretrained_models/rtf.html>
- sherpa-onnx Matcha documentation: <https://k2-fsa.github.io/sherpa/onnx/tts/pretrained_models/matcha.html>
- ZipVoice repository: <https://github.com/k2-fsa/ZipVoice>
- ZipVoice paper: <https://arxiv.org/abs/2506.13053>
- sherpa-onnx ZipVoice deployment: <https://k2-fsa.github.io/sherpa/onnx/tts/zipvoice.html>
- ZipVoice Android contributor measurement: <https://github.com/k2-fsa/sherpa-onnx/issues/3439>
- MeloTTS repository: <https://github.com/myshell-ai/MeloTTS>
- sherpa-onnx VITS/Melo documentation: <https://k2-fsa.github.io/sherpa/onnx/tts/pretrained_models/vits.html>
- CosyVoice repository: <https://github.com/FunAudioLLM/CosyVoice>
- CosyVoice3 model card and files: <https://huggingface.co/FunAudioLLM/Fun-CosyVoice3-0.5B-2512>
- Android installed/offline voice API: <https://developer.android.com/reference/android/speech/tts/Voice>

