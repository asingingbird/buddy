#!/usr/bin/env python3
"""A fake OpenAI-compatible model server for Buddy's device checks.

GET  /v1/models            -> one chat model, "fake-slow"
POST /v1/chat/completions  -> streams (SSE) a reply word by word, or, when the
                              request doesn't ask for a stream, returns the whole
                              reply as one JSON after min(4 x delay, 3) s; Buddy
                              always asks for a stream

The reply is long and slow (default 120 words, 0.5 s per word) so a test has
time to send Buddy to the background while it streams. Buddy's title request
(see is_title_request) gets a short title at once instead, so a new chat isn't
busy for a minute naming itself. Each request is logged to stdout with its
time, path and the last user message's first 80 characters.

Usage: python3 tool/dev/fake_llm_server.py [--host 127.0.0.1] [--port 8790]
                                          [--words 120] [--delay 0.5]

In Buddy, add an OpenAI-compatible provider with the base URL
http://localhost:8790/v1 and the API key left empty. The Mac app and the iOS
Simulator, running on the machine that runs this server, reach it directly. An
Android emulator reaches it after `adb -s <serial> reverse tcp:8790 tcp:8790`.
A real iPhone or iPad reaches it on the local network: start the server with
--host 0.0.0.0 and enter the computer's local-network address, such as
http://192.168.1.5:8790/v1, with the API key empty (Buddy uses plain HTTP to a
local-network address only for a provider without a key), and allow Buddy's
Local Network access when the phone asks. The server listens on 127.0.0.1
unless --host says otherwise.
"""
import argparse
import json
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ARGS = None
WORDS = ('This is a slow reply from the fake model so the test can leave the '
         'app while it is still arriving ').split()
TITLE = 'Fake slow reply'


def reply_words(n):
    return [f'{WORDS[i % len(WORDS)]}{"." if (i + 1) % 12 == 0 else ""}' for i in range(n)]


def is_title_request(msgs, last_user_text):
    """Whether this is Buddy's request to name a chat, Workshop session, drawing
    or call (lib/services/llm/session_title.dart): a system prompt asking for a
    short title and a last user turn whose last line is "Title:". A chat's and a
    Workshop session's request ends with a user turn of exactly "Title:"; a
    drawing's and a call's has no assistant turn, so the OpenAI adapter joins
    "Title:" to the user's text (`_mergeUsers`) after a blank line."""
    system = ' '.join(str(m.get('content') or '') for m in msgs if m.get('role') == 'system')
    lines = str(last_user_text).strip().splitlines()
    return bool(lines) and lines[-1].strip() == 'Title:' and 'Generate a short title' in system


class Handler(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, fmt, *args):
        pass

    def _json(self, status, body):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        print(f'{time.strftime("%H:%M:%S")} GET {self.path}', flush=True)
        if self.path.rstrip('/').endswith('/models'):
            self._json(200, {'object': 'list', 'data': [
                {'id': 'fake-slow', 'object': 'model', 'owned_by': 'fake'}]})
        else:
            self._json(404, {'error': {'message': 'not found'}})

    def do_POST(self):
        length = int(self.headers.get('Content-Length') or 0)
        body = json.loads(self.rfile.read(length) or b'{}')
        msgs = body.get('messages') or []
        last = next((m for m in reversed(msgs) if m.get('role') == 'user'), {})
        content = last.get('content')
        if isinstance(content, list):
            content = ' '.join(p.get('text', '') for p in content if isinstance(p, dict))
        title = is_title_request(msgs, content)
        print(f'{time.strftime("%H:%M:%S")} POST {self.path} stream={body.get("stream")} '
              f'{"title " if title else ""}user={str(content)[:80]!r}', flush=True)
        if not self.path.rstrip('/').endswith('/chat/completions'):
            self._json(404, {'error': {'message': 'not found'}})
            return
        words = TITLE.split() if title else reply_words(ARGS.words)
        delay = 0 if title else ARGS.delay
        if not body.get('stream'):
            time.sleep(min(delay * 4, 3))
            self._json(200, {'id': 'fake', 'object': 'chat.completion', 'model': 'fake-slow',
                             'choices': [{'index': 0, 'finish_reason': 'stop',
                                          'message': {'role': 'assistant', 'content': ' '.join(words)}}]})
            return
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.send_header('Cache-Control', 'no-cache')
        self.send_header('Connection', 'close')
        self.end_headers()
        try:
            for i, w in enumerate(words):
                chunk = {'id': 'fake', 'object': 'chat.completion.chunk', 'model': 'fake-slow',
                         'choices': [{'index': 0, 'delta': {'content': (' ' if i else '') + w},
                                      'finish_reason': None}]}
                self.wfile.write(f'data: {json.dumps(chunk)}\n\n'.encode())
                self.wfile.flush()
                time.sleep(delay)
            done = {'id': 'fake', 'object': 'chat.completion.chunk', 'model': 'fake-slow',
                    'choices': [{'index': 0, 'delta': {}, 'finish_reason': 'stop'}]}
            self.wfile.write(f'data: {json.dumps(done)}\n\ndata: [DONE]\n\n'.encode())
            self.wfile.flush()
            print(f'{time.strftime("%H:%M:%S")} stream finished ({len(words)} words)', flush=True)
        except (BrokenPipeError, ConnectionResetError):
            print(f'{time.strftime("%H:%M:%S")} client closed the stream', flush=True)
        self.close_connection = True


def parse_args(argv=None):
    p = argparse.ArgumentParser()
    p.add_argument('--host', default='127.0.0.1',
                   help='address to listen on; 0.0.0.0 lets other devices on '
                        'your network reach it (default 127.0.0.1)')
    p.add_argument('--port', type=int, default=8790)
    p.add_argument('--words', type=int, default=120)
    p.add_argument('--delay', type=float, default=0.5)
    return p.parse_args(argv)


def make_server(args):
    """The server on args.host and args.port, not yet serving."""
    return ThreadingHTTPServer((args.host, args.port), Handler)


if __name__ == '__main__':
    ARGS = parse_args()
    httpd = make_server(ARGS)
    host, port = httpd.server_address[:2]
    print(f'fake model server on {host}:{port}', flush=True)
    httpd.serve_forever()
