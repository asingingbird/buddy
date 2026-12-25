import base64
import json
from pathlib import Path
import tempfile
import unittest

from provider_recording import Recording, Redactor, SseDecoder


class RecordingTests(unittest.TestCase):
    def test_headers_keys_and_signed_urls_never_reach_output(self):
        record = Recording({"provider": "gemini", "feature": "llm"})
        record.learn_secrets({"Authorization": "Bearer sk-local-secret",
                              "X-Custom": "custom-header-secret"},
                             "https://host.test?key=url-secret&signature=signed-secret")
        record.add("http_request", {
            "headers": {"Authorization": "Bearer sk-local-secret"},
            "api_key": "body-secret", "token": "body-token",
            "model": "body-secret", "name": "custom-header-secret",
            "content": "my private diary", "nested": {
                "url": "https://private.test/file?X-Amz-Signature=signed-secret",
                "text": "url-secret sk-local-secret body-token"},
            "usage": {"input_tokens": 12, "output_tokens": 3},
        }, exchange=0)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "fixture.json"
            record.save(path)
            output = path.read_text()
            for secret in ["sk-local-secret", "custom-header-secret", "url-secret",
                           "signed-secret", "body-secret", "body-token", "my private diary",
                           "Authorization", "X-Amz", "private.test"]:
                self.assertNotIn(secret, output)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
        usage = record.snapshot()["entries"][0]["data"]["usage"]
        self.assertEqual(usage, {"input_tokens": 12, "output_tokens": 3})

    def test_attachment_bytes_replaced_with_equal_length_zeros(self):
        audio = base64.b64encode(b"private-audio").decode()
        safe = Redactor().value({"inlineData": {"mimeType": "audio/pcm;rate=24000", "data": audio},
                                "content": "private prompt"})
        self.assertNotIn(audio, json.dumps(safe))
        self.assertEqual(base64.b64decode(safe["inlineData"]["data"]), bytes(13))
        self.assertEqual(safe["inlineData"]["mimeType"], "audio/pcm;rate=24000")

    def test_order_gaps_and_correlated_identifiers_survive(self):
        ticks = iter([0, 1000000, 8000000, 10000000])
        record = Recording({}, clock=lambda: next(ticks))
        record.add("sse", {"type": "response.created", "response": {"id": "private-id"}}, exchange=0)
        record.add("sse", {"type": "response.output_text.delta", "response_id": "private-id",
                           "delta": "private reply"}, exchange=0)
        record.add("sse", {"type": "response.completed", "response": {"id": "private-id"}}, exchange=0)
        entries = record.snapshot()["entries"]
        self.assertEqual([e["gap_us"] for e in entries], [1000, 7000, 2000])
        self.assertEqual(entries[0]["data"]["response"]["id"], entries[1]["data"]["response_id"])
        self.assertEqual(entries[0]["data"]["response"]["id"], entries[2]["data"]["response"]["id"])
        self.assertNotIn("private", json.dumps(entries))

    def test_split_tool_json_preserves_keys_and_delta_count_not_secrets(self):
        for vendor in ["openai", "claude"]:
            record = Recording({})
            parts = ['{"location":"Pa', 'ris","url":"https://signed.test/?key=secret"}']
            for part in parts:
                data = ({"choices": [{"delta": {"tool_calls": [{"index": 0, "function": {"arguments": part}}]}}]}
                        if vendor == "openai" else {"index": 0, "delta": {"partial_json": part}})
                record.add("sse", data, exchange=0, event=None)
            record.add("sse", "[DONE]", exchange=0, event=None)
            entries = record.snapshot()["entries"]
            self.assertEqual(len(entries), 3)
            self.assertEqual(entries[-1]["data"], "[DONE]")
            chunks = [e["data"]["choices"][0]["delta"]["tool_calls"][0]["function"]["arguments"]
                      if vendor == "openai" else e["data"]["delta"]["partial_json"] for e in entries[:2]]
            self.assertEqual(json.loads("".join(chunks)), {"location": "<text>", "url": "<url>"})
            self.assertNotIn("secret", json.dumps(entries))
            self.assertNotIn("Paris", json.dumps(entries))

    def test_responses_arguments_and_file_data_survive_redacted_replay(self):
        record = Recording({})
        arguments = '{"label":"private-label"}'
        item = {"type": "function_call", "id": "private-item", "call_id": "private-call",
                "name": "echo_label", "arguments": arguments}
        record.add("http_request", {"model": "gpt-6.1-sol", "input": [dict(item), {
            "role": "user", "content": [{"type": "input_file", "filename": "private.txt",
                "file_data": "data:text/plain;base64," + base64.b64encode(b"private-file").decode()}]}]}, exchange=1)
        for chunk in [arguments[:12], arguments[12:]]:
            record.add("sse", {"type": "response.function_call_arguments.delta",
                "item_id": "private-item", "delta": chunk}, exchange=0)
        record.add("sse", {"type": "response.function_call_arguments.done",
            "item_id": "private-item", "arguments": arguments}, exchange=0)
        record.add("sse", {"type": "response.output_item.done", "item": item}, exchange=0)
        entries = record.snapshot()["entries"]
        safe_args = {"label": "<text>"}
        self.assertEqual(json.loads("".join(e["data"]["delta"] for e in entries[1:3])), safe_args)
        self.assertEqual(json.loads(entries[3]["data"]["arguments"]), safe_args)
        self.assertEqual(json.loads(entries[4]["data"]["item"]["arguments"]), safe_args)
        self.assertEqual(json.loads(entries[0]["data"]["input"][0]["arguments"]), safe_args)
        self.assertEqual(entries[4]["data"]["item"]["id"], entries[1]["data"]["item_id"])
        file_data = entries[0]["data"]["input"][1]["content"][0]["file_data"]
        self.assertEqual(file_data, "data:text/plain;base64," + base64.b64encode(bytes(12)).decode())
        self.assertNotIn("private-", json.dumps(entries))

    def test_responses_empty_initial_arguments_stay_empty(self):
        record = Recording({})
        record.add("sse", {"type": "response.output_item.added", "item": {
            "type": "function_call", "id": "call-item", "call_id": "call-id",
            "name": "echo_label", "arguments": ""}}, exchange=0)
        self.assertEqual(record.snapshot()["entries"][0]["data"]["item"]["arguments"], "")

    def test_incomplete_argument_never_leaks(self):
        record = Recording({})
        record.add("sse", {"index": 0, "delta": {"partial_json": '{"secret":"unfinished'}}, exchange=0)
        self.assertNotIn("unfinished", json.dumps(record.snapshot()))

    def test_sse_decoder_preserves_utf8_crlf_and_order(self):
        decoder = SseDecoder()
        wire = 'event: content_block_delta\r\ndata: {"text":"你好"}\r\n\r\ndata: [DONE]\r\n\r\n'.encode()
        result = []
        for byte in wire:
            result.extend(decoder.feed(bytes([byte])))
        decoder.feed(b"", final=True)
        self.assertEqual(result, [("content_block_delta", {"text": "你好"}), (None, "[DONE]")])

    def test_truncated_sse_is_rejected(self):
        decoder = SseDecoder()
        decoder.feed(b'data: {"text":"partial"}')
        with self.assertRaises(ValueError):
            decoder.feed(b"", final=True)

    def test_recorded_metadata_uses_actual_tools_and_redacts_event_names(self):
        record = Recording({"scenario": {"model": "template", "tools": ["old"]}})
        record.learn_secrets({"Authorization": "Bearer secret", "Content-Type": "application/json"}, "https://example.test")
        record.add("http_request", {"model": "actual-model", "tools": [{"function": {"name": "web_fetch"}}], "media_type": "application/json"}, exchange=0)
        record.add("sse", "[DONE]", exchange=0, event="secret")
        safe = record.snapshot()
        self.assertEqual(safe["scenario"]["tools"], ["web_fetch"])
        self.assertEqual(safe["scenario"]["model"], "actual-model")
        self.assertEqual(safe["entries"][0]["data"]["media_type"], "application/json")
        self.assertNotIn("secret", json.dumps(safe))

    def test_codec_and_tool_schema_strings_are_not_user_text(self):
        safe = Redactor().value({
            "input_audio": {"format": "wav"},
            "tools": [{"name": "get_weather", "parameters": {
                "type": "object", "properties": {"location": {"type": "string"}},
                "required": ["location"]}}],
            "content_block": {"type": "tool_use", "input": {"location": "private city"}},
        })
        self.assertEqual(safe["input_audio"]["format"], "wav")
        self.assertEqual(safe["tools"][0]["parameters"]["required"], ["location"])
        self.assertEqual(safe["tools"][0]["parameters"]["properties"]["location"]["type"], "string")
        self.assertNotIn("private city", json.dumps(safe))


if __name__ == "__main__":
    unittest.main()
