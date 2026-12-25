# Provider contract traffic (development only)

`provider_recording.py` is a loopback reverse proxy, not an app flag. It is not
imported by `lib/`, bundled as an asset, or used by release builds. It forwards
HTTPS traffic to the chosen upstream using the key Buddy already
keeps locally. **Do not put a key in a command, fixture, issue, or terminal log.**
Use a disposable developer profile and non-sensitive prompts. Do not expose the
proxy port to another machine: its incoming connection is unencrypted loopback.
The upstream connection verifies TLS normally; no root certificate is installed.

## Current fixtures and missing real recordings

The three original vendor fixtures below have provenance `documented-not-recorded`.
They are seeds, **not evidence that a live exchange worked**. Their `sources` link
the official examples/reference used; `notes` identify composed examples. Their
timing gaps are illustrative, not measured.

`gateway_openai_responses.json` is a separate `recorded-redacted` capture
through an OpenAI-compatible gateway of GPT-6.1 Sol using Buddy's native
Responses path, with a text attachment and a tool continuation. Its event gaps are observed. It passes
`test/openai_gateway_responses_fixture_test.dart`; it is not direct OpenAI traffic and
does not replace the still-missing vendor recording below.

| Fixture | Still needs a Buddy recording | Coverage |
| --- | --- | --- |
| `openai_llm.json` | OpenAI Chat Completions | Streaming tool round + text attachment |
| `anthropic_llm.json` | Anthropic Messages | Streaming input-JSON fragments + attachment |
| `gemini_llm.json` | Gemini 3 streamGenerateContent | LLM-01 signed parts; LLM-03 parallel results |

OpenAI-compatible gateways have no single provider traffic contract; to cover a
particular gateway, use the OpenAI template with that gateway's HTTPS origin and
retain its own named fixture. A recording must not be relabelled as another
provider. This suite targets the three LLM dialects, not speech-only STT/TTS
endpoints.

## Install once (outside the repository)

From the repository root:

```sh
python3 -m venv /tmp/buddy-recording-venv
/tmp/buddy-recording-venv/bin/pip install 'aiohttp>=3.10,<4'
mkdir -m 700 /tmp/buddy-provider-recordings
```

The redaction unit tests need only Python's standard library:

```sh
python3 -m unittest discover -s tool/dev -p test_provider_recording.py -v
```

## Record one LLM exchange

1. Make a duplicate developer provider in Buddy, with the same provider **kind**,
   model and local key as the real provider. Do not assign this duplicate to
   utility/title generation or any other feature. Keep its normal provider
   configuration open so you can restore the Base URL afterwards.
2. Start the recorder in a separate terminal, for example for Gemini:

   ```sh
   /tmp/buddy-recording-venv/bin/python tool/dev/provider_recording.py \
     --upstream https://generativelanguage.googleapis.com \
     --template test/fixtures/provider_traffic/gemini_llm.json \
     --output /tmp/buddy-provider-recordings/gemini_llm.json
   ```

   Use `https://api.openai.com` / `openai_llm.json` for OpenAI, or
   `https://api.anthropic.com` / `anthropic_llm.json` for Anthropic. The output
   must not already exist. Upstream is an HTTPS **origin**, without credentials,
   query parameters or a path. The app supplies its normal API paths.
3. Set only the duplicate provider's Base URL to `http://127.0.0.1:8765`.
   Run the developer app on that same desktop, select its chat model and start
   a fresh chat. HTTP model-list/title responses are forwarded but not recorded;
   only streaming replies are included.
4. Attach a tiny `notes.md` containing a harmless test sentence. Enable **Web search & web fetch**
   and ask it to compare `https://example.com` and `https://www.iana.org/domains/reserved`,
   using both fetches before answering, and mention the attachment. Gemini's
   recording **must contain two parallel function calls in the first tool round**,
   with a thought signature on the first part. If it makes sequential calls,
   discard that capture and repeat in a fresh chat; do not rearrange events.
   OpenAI/Anthropic need at least one tool round and a final streamed reply.
5. Wait for the complete reply. Each HTTP completion exports the session-so-far;
   the final file therefore contains the initial request and all tool
   continuations, not just the final answer. Stop the proxy with Ctrl-C.
6. Restore the duplicate provider's real Base URL (or remove that disposable
   provider). Never leave a normal profile pointing at the local recorder.

A provider rejected request, truncated SSE frame or cancelled tool exchange is
not a replacement for the successful contract fixture. The proxy reports a
generic 502 instead of logging a potentially secret exception URL. Inspect the
redacted `http_response.status` and confirm a final answer exists before replacing.

## Review and replace the seed

Before copying, inspect only the redacted file. `provenance` must be
`recorded-redacted`, and `timing` must be `observed-relative-microseconds`.
`scenario.tools` and an HTTP body's model are derived from the recorded request;
for Gemini, set `scenario.model` to the actual non-secret model ID if it differs
from the template. Do not change
`entries`, reorder frames or add completion markers to make a test pass.

Redaction removes auth/credential fields and all headers/URL values, replaces
text with `<text>`, maps opaque IDs/signatures consistently, and replaces media
with equal-byte-length zero-filled base64.
Tool-argument JSON is redacted as a complete object, retaining its keys/types,
then redistributed across the original number of deltas. Thus chunk byte lengths
and cryptographic validity are not asserted, but shapes, correlation, order and
arrival gaps survive. Raw traffic lives only in process memory, never a dump file.
Keys remain in Buddy and the proxy's memory only. Output files are mode 0600.

```sh
cp /tmp/buddy-provider-recordings/gemini_llm.json \
  test/fixtures/provider_traffic/gemini_llm.json
flutter test --no-pub test/provider_traffic_contract_test.dart --timeout 120s
flutter analyze
```

Use the matching filename for each provider. A failing replay is evidence to
investigate, **not permission to rewrite the capture into an assumed event order**.
The tests use the real LLM service (disk attachment resolution, argument assembly,
tool continuation and adapters). Only external tool execution and the network
peer are substituted.

The replay preserves actual gap durations; keep captures to one short session so
the 120-second test timeout remains meaningful. It tests protocol/lifecycle
behaviour, not model quality or real cryptographic signatures. Those still
need a live check. Record the provider/model and capture date in the review
tracker without private account IDs. Change the missing-recording table above
only after the real fixture has passed replay. Remove the private temporary
captures/venv when no longer needed; neither should be committed.
