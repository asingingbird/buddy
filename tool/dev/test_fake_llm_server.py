import argparse
import importlib.util
import io
import json
from contextlib import redirect_stdout
from http.server import ThreadingHTTPServer
from pathlib import Path
import threading
import time
import unittest
from unittest import mock
import urllib.request


spec = importlib.util.spec_from_file_location(
    'fake_llm_server', Path(__file__).with_name('fake_llm_server.py'))
server = importlib.util.module_from_spec(spec)
spec.loader.exec_module(server)

# lib/services/llm/session_title.dart's system prompt, as Buddy sends it.
SYSTEM = ('Generate a short title — a few words, like a headline — for {}. Use the same '
          'language as the conversation. If it contains only greetings, pleasantries, or no '
          'specific subject, reply with exactly NONE. Otherwise respond ONLY with the title '
          'text, no quotes, no markdown.')


def title_messages(instruction, user, assistant):
    """The messages generateSessionTitle builds, as the OpenAI adapter sends them: with
    no assistant turn (Draw, Call) `_mergeUsers` joins `Title:` to the user's turn."""
    msgs = [{'role': 'system', 'content': SYSTEM.format(instruction)}]
    if assistant:
        msgs += [{'role': 'user', 'content': user},
                 {'role': 'assistant', 'content': assistant},
                 {'role': 'user', 'content': 'Title:'}]
    else:
        msgs.append({'role': 'user', 'content': f'{user}\n\nTitle:'})
    return msgs


class FakeServerTitleTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        server.ARGS = argparse.Namespace(words=4, delay=0.5)
        cls.httpd = ThreadingHTTPServer(('127.0.0.1', 0), server.Handler)
        threading.Thread(target=cls.httpd.serve_forever, daemon=True).start()
        cls.url = f'http://127.0.0.1:{cls.httpd.server_address[1]}/v1/chat/completions'

    @classmethod
    def tearDownClass(cls):
        cls.httpd.shutdown()
        cls.httpd.server_close()

    def stream(self, msgs):
        """Posts a streamed request as Buddy does; returns (seconds, text)."""
        req = urllib.request.Request(
            self.url, data=json.dumps({'model': 'fake-slow', 'stream': True,
                                       'messages': msgs}).encode(),
            headers={'Content-Type': 'application/json'})
        start = time.monotonic()
        text = ''
        with redirect_stdout(io.StringIO()), urllib.request.urlopen(req, timeout=30) as r:
            for line in r:
                line = line.decode().strip()
                if not line.startswith('data: ') or line == 'data: [DONE]':
                    continue
                for choice in json.loads(line[6:])['choices']:
                    text += choice['delta'].get('content') or ''
        return time.monotonic() - start, text

    def assertTitledAtOnce(self, msgs):
        seconds, text = self.stream(msgs)
        self.assertEqual(text, 'Fake slow reply')
        self.assertLess(seconds, 1)

    def test_chat_title_at_once(self):
        self.assertTitledAtOnce(title_messages(
            'the following conversation', 'Tell me about foxes', 'Foxes are small canids.'))

    def test_drawing_title_at_once(self):
        self.assertTitledAtOnce(title_messages('this image-generation session', 'a red fox', ''))

    def test_call_title_at_once(self):
        self.assertTitledAtOnce(title_messages('this spoken conversation', 'Learner: hello', ''))

    def test_title_parts_at_once(self):
        # A user turn sent as content parts (an attachment beside it) ends the same way.
        msgs = title_messages('this image-generation session', 'a red fox', '')
        msgs[-1]['content'] = [{'type': 'text', 'text': 'a red fox'},
                               {'type': 'text', 'text': '\n\n'},
                               {'type': 'text', 'text': 'Title:'}]
        self.assertTitledAtOnce(msgs)

    def test_reply_still_slow(self):
        # Without the title prompt, a user turn ending in "Title:" is a normal, slow reply.
        seconds, text = self.stream([{'role': 'user', 'content': 'Suggest one.\n\nTitle:'}])
        self.assertNotEqual(text, 'Fake slow reply')
        self.assertGreater(seconds, 1.5)


class FakeServerHostTest(unittest.TestCase):
    """--host picks the address the server listens on; 127.0.0.1 unless given."""

    def bound_to(self, argv):
        seen = []

        class Recorder:
            def __init__(self, address, handler):
                seen.append((address, handler))

        with mock.patch.object(server, 'ThreadingHTTPServer', Recorder):
            server.make_server(server.parse_args(argv))
        self.assertEqual(len(seen), 1)
        self.assertIs(seen[0][1], server.Handler)
        return seen[0][0]

    def test_loopback_by_default(self):
        self.assertEqual(self.bound_to([]), ('127.0.0.1', 8790))

    def test_host_for_a_phone_on_the_network(self):
        self.assertEqual(self.bound_to(['--host', '0.0.0.0', '--port', '8791']),
                         ('0.0.0.0', 8791))

    def test_serves_on_the_given_host(self):
        httpd = server.make_server(server.parse_args(['--host', '127.0.0.1', '--port', '0']))
        try:
            self.assertEqual(httpd.server_address[0], '127.0.0.1')
        finally:
            httpd.server_close()


if __name__ == '__main__':
    unittest.main()
