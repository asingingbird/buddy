"""Development-only reverse proxy recording; never imported by the app.

Wire JSON is held in memory until export. No raw traffic or credentials are
written to disk. See RECORDING.md before pointing a developer profile at it.
"""
from __future__ import annotations

import argparse
import asyncio
import base64
import copy
import json
import os
from pathlib import Path
import re
import time
from urllib.parse import urlsplit


# Preserve protocol discriminants, not arbitrary strings with a familiar key.
TECHNICAL = {
    "type", "role", "object", "model", "name", "tool_name", "finish_reason",
    "finishReason", "stop_reason", "status", "encoding", "mimeType",
    "media_type", "format", "voice", "language", "service_tier", "required",
}
SECRET = re.compile(r"auth|api.?key|secret|cookie|signed.?url|^(access|refresh|session)?[_-]?token$", re.I)
IDENTIFIER = re.compile(r"(^id$|_id$|Id$|signature$)", re.I)
MEDIA = {"file_data", "image_url"}


class Redactor:
    def __init__(self, secrets=()):
        self.secrets = set(filter(None, secrets))
        self.identifiers = {}

    def value(self, value, key="", *, argument=False):
        if isinstance(value, dict):
            return {
                # Unknown map keys can themselves contain URLs/secrets.
                self.safe_key(k): self.value(v, k, argument=argument or k in {
                    "args", "arguments", "metadata",
                } or (k == "input" and value.get("type") in {"tool_use", "server_tool_use"})
                or (k == "parameters" and "name" not in value))
                for k, v in value.items()
                if not SECRET.search(k) and k.lower() != "headers"
            }
        if isinstance(value, list):
            return [self.value(v, key, argument=argument) for v in value]
        if not isinstance(value, str):
            return value
        if not value:
            return value
        if key in MEDIA and value.startswith("data:") and ";base64," in value:
            prefix, encoded = value.split(",", 1)
            try:
                size = len(base64.b64decode(encoded, validate=True))
            except ValueError:
                size = 0
            return prefix + "," + base64.b64encode(bytes(size)).decode()
        if key in MEDIA or key == "data":
            try:
                size = len(base64.b64decode(value, validate=True))
            except ValueError:
                size = 2
            return base64.b64encode(bytes(size)).decode()
        if "http://" in value or "https://" in value or "wss://" in value:
            return "<url>"
        if any(secret in value for secret in self.secrets):
            return "<redacted>"
        if IDENTIFIER.search(key) and not argument:
            return self.identifiers.setdefault(value, f"fixture_{len(self.identifiers)}")
        if key in TECHNICAL and not argument and re.fullmatch(r"[\w./:;= -]{1,100}", value):
            return value
        return "<text>"

    def safe_key(self, key):
        if any(s in key for s in self.secrets) or "://" in key:
            return "redacted_key"
        return key


class SseDecoder:
    """Incremental UTF-8/SSE boundaries, including CRLF split across reads."""
    def __init__(self):
        import codecs
        self.decoder = codecs.getincrementaldecoder("utf-8")()
        self.pending = ""

    def feed(self, chunk, final=False):
        self.pending += self.decoder.decode(chunk, final=final)
        result = []
        while match := re.search(r"\r?\n\r?\n", self.pending):
            block, self.pending = self.pending[:match.start()], self.pending[match.end():]
            event, data = None, []
            for line in block.splitlines():
                if line.startswith("event:"):
                    event = line[6:].lstrip(" ")
                elif line.startswith("data:"):
                    data.append(line[5:].lstrip(" "))
            if data:
                payload = "\n".join(data)
                result.append((event, payload if payload == "[DONE]" else json.loads(payload)))
        if final and self.pending.strip():
            raise ValueError("Incomplete SSE frame; do not replace a fixture")
        return result


class Recording:
    def __init__(self, template, clock=time.monotonic_ns):
        self.template = copy.deepcopy(template)
        self.entries = []
        self.clock = clock
        self.previous = clock()
        self.secrets = set()

    def learn_secrets(self, headers, url):
        # Header values are never exported, including unrecognised custom ones.
        public_headers = {"host", "content-type", "content-length", "accept",
                          "accept-encoding", "user-agent", "connection", "upgrade"}
        for key, value in headers.items():
            if key.lower() not in public_headers:
                self.secrets.add(value)
                self.secrets.update(value.split())
        from urllib.parse import parse_qs
        for values in parse_qs(urlsplit(url).query).values():
            self.secrets.update(values)

    def add(self, kind, data=None, **fields):
        now = self.clock()
        self.entries.append({"kind": kind, "gap_us": max(0, (now-self.previous)//1000),
                             **fields, **({"data": data} if data is not None else {})})
        self.previous = now
        def learn(value):
            if isinstance(value, dict):
                for key, child in value.items():
                    if SECRET.search(key) and isinstance(child, str):
                        self.secrets.add(child)
                        self.secrets.update(child.split())
                    learn(child)
            elif isinstance(value, list):
                for child in value:
                    learn(child)
        learn(data)

    def snapshot(self):
        redactor = Redactor(self.secrets)
        raw = copy.deepcopy(self.entries)
        # Redact full tool argument JSON, then redistribute across the original
        # number of deltas. Redaction changes byte lengths, never event order.
        groups = {}
        for entry in raw:
            if entry["kind"] != "sse" or not isinstance(entry.get("data"), dict):
                continue
            data = entry["data"]
            delta = data.get("delta", {})
            if isinstance(delta, dict) and "partial_json" in delta:
                groups.setdefault((entry["exchange"], "claude", data.get("index", 0)), []).append((delta, "partial_json"))
            if data.get("type") == "response.function_call_arguments.delta" and isinstance(delta, str):
                groups.setdefault((entry["exchange"], "responses", data.get("item_id")), []).append((data, "delta"))
            for choice in data.get("choices", []):
                for call in choice.get("delta", {}).get("tool_calls", []):
                    function = call.get("function", {})
                    if "arguments" in function:
                        groups.setdefault((entry["exchange"], "openai", call.get("index", 0)), []).append((function, "arguments"))
        replacements = []
        for fragments in groups.values():
            combined = "".join(obj[key] for obj, key in fragments)
            try:
                safe = json.dumps(redactor.value(json.loads(combined), argument=True), separators=(",", ":"))
            except (ValueError, TypeError):
                # Never export an incomplete potentially secret argument string.
                safe = "{}"
            lengths = [len(obj[key]) for obj, key in fragments]
            total = sum(lengths)
            offset = 0
            for i, (obj, key) in enumerate(fragments):
                end = len(safe) if i == len(fragments)-1 else offset + (len(safe)*lengths[i]//max(1, total))
                replacements.append((obj, key, safe[offset:end]))
                obj[key] = ""  # generic string redaction must not destroy JSON
                offset = end
        # Responses includes the complete arguments again in done/output items
        # and in stateless input replay. Preserve their JSON shape consistently.
        def complete_arguments(value):
            if isinstance(value, dict):
                if value.get("type") in {"function_call", "response.function_call_arguments.done"}:
                    arguments = value.get("arguments")
                    if isinstance(arguments, str) and arguments:
                        try:
                            safe = json.dumps(redactor.value(json.loads(arguments), argument=True), separators=(",", ":"))
                        except (ValueError, TypeError):
                            safe = "{}"
                        replacements.append((value, "arguments", safe))
                        value["arguments"] = ""
                for child in value.values():
                    complete_arguments(child)
            elif isinstance(value, list):
                for child in value:
                    complete_arguments(child)
        for entry in raw:
            complete_arguments(entry.get("data"))
        safe_entries = []
        # Keep recorder envelope keys/values out of provider-content redaction.
        for entry in raw:
            safe_entry = {k: v for k, v in entry.items() if k != "data"}
            if safe_entry.get("event") is not None:
                safe_entry["event"] = redactor.value(safe_entry["event"], "type")
            if "data" in entry:
                safe_entry["data"] = "[DONE]" if entry["data"] == "[DONE]" else redactor.value(entry["data"])
            safe_entries.append(safe_entry)
        # Locate the corresponding argument containers in the sanitized copy.
        def restore(src, dst):
            if isinstance(src, dict) and isinstance(dst, dict):
                for obj, key, value in replacements:
                    if src is obj:
                        dst[key] = value
                for key in src.keys() & dst.keys():
                    restore(src[key], dst[key])
            elif isinstance(src, list) and isinstance(dst, list):
                for a, b in zip(src, dst):
                    restore(a, b)
        for src, dst in zip(raw, safe_entries):
            restore(src.get("data"), dst.get("data"))
        scenario = dict(self.template.get("scenario", {}))
        for entry in safe_entries:
            if entry["kind"] != "http_request":
                continue
            body = entry["data"]
            if "model" in body:
                scenario["model"] = body["model"]
            names = []
            for tool in body.get("tools", []):
                if "function" in tool:
                    names.append(tool["function"]["name"])
                elif "name" in tool:
                    names.append(tool["name"])
                else:
                    names.extend(d["name"] for d in tool.get("functionDeclarations", []))
            if names:
                scenario["tools"] = names
            break
        return {**self.template, "provenance": "recorded-redacted", "scenario": scenario,
                "notes": "Developer capture; strings/media redacted, identifiers correlated. Argument fragments redistributed after redaction.",
                "timing": "observed-relative-microseconds", "entries": safe_entries}

    def save(self, path):
        encoded = json.dumps(self.snapshot(), indent=2, ensure_ascii=False) + "\n"
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w") as file:
            file.write(encoded)


async def serve(args):
    # Optional dependency belongs only to this developer tool.
    from aiohttp import ClientSession, ClientTimeout, web
    template = json.loads(Path(args.template).read_text())
    recording = Recording(template)
    upstream = args.upstream.rstrip("/")
    parsed = urlsplit(upstream)
    if parsed.scheme != "https" or not parsed.hostname or parsed.query or parsed.username:
        raise ValueError("Upstream must be an HTTPS origin without credentials or query")
    if Path(args.output).exists():
        raise ValueError("Output already exists; choose a new private output path")
    exchange = 0

    async with ClientSession(timeout=ClientTimeout(total=None), auto_decompress=True) as client:
        async def relay(request):
            nonlocal exchange
            url = upstream + request.raw_path
            recording.learn_secrets(request.headers, url)
            headers = {k: v for k, v in request.headers.items()
                       if k.lower() not in {"host", "content-length", "connection", "upgrade",
                                            "accept-encoding"}}
            body = await request.read()
            decoded = json.loads(body) if body else {}
            capture = template["feature"] == "llm" and (
                decoded.get("stream") is True or ":streamGenerateContent" in request.path)
            current = exchange
            if capture:
                exchange += 1
                recording.add("http_request", decoded, exchange=current)
            async with client.request(request.method, url, headers=headers, data=body) as response:
                out = web.StreamResponse(status=response.status, headers={
                    "Content-Type": response.headers.get("Content-Type", "application/json")})
                await out.prepare(request)
                decoder = SseDecoder()
                is_sse = "text/event-stream" in response.headers.get("Content-Type", "")
                if capture:
                    recording.add("http_response", exchange=current, status=response.status)
                async for chunk in response.content.iter_any():
                    if capture and is_sse:
                        for event, data in decoder.feed(chunk):
                            recording.add("sse", data, exchange=current, event=event)
                    await out.write(chunk)
                if capture and is_sse:
                    decoder.feed(b"", final=True)
                await out.write_eof()
                if capture:
                    recording.save(args.output)
                return out

        async def guarded(request):
            try:
                return await relay(request)
            except Exception:
                # Exceptions from HTTP libraries often contain the signed URL.
                return web.Response(status=502, text="Recording failed; fixture not saved for this exchange")

        app = web.Application(client_max_size=64*1024*1024)
        app.router.add_route("*", "/{path:.*}", guarded)
        runner = web.AppRunner(app, access_log=None)
        await runner.setup()
        await web.TCPSite(runner, "127.0.0.1", args.port).start()
        print(f"Developer recorder on 127.0.0.1:{args.port}; stop after one exchange")
        try:
            await asyncio.Event().wait()
        finally:
            await runner.cleanup()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--upstream", required=True)
    parser.add_argument("--template", required=True)
    parser.add_argument("--output", required=True)
    parser.add_argument("--port", type=int, default=8765)
    args = parser.parse_args()
    try:
        asyncio.run(serve(args))
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
