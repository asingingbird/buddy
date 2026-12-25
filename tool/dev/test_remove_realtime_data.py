import contextlib
import hashlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from fake_pgrep import fake_pgrep


spec = importlib.util.spec_from_file_location(
    'remove_realtime_data', Path(__file__).with_name('remove_realtime_data.py'))
purge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(purge)

# The current schema of the tables the script edits.
SCHEMA = [
    'CREATE TABLE "providers" ("id" TEXT NOT NULL, "name" TEXT NOT NULL, "kind" TEXT NOT NULL, '
    '"base_url" TEXT NOT NULL, "extra_headers" TEXT NOT NULL DEFAULT \'{}\', "key_ref" TEXT NOT NULL, '
    '"enabled" INTEGER NOT NULL DEFAULT 1 CHECK ("enabled" IN (0, 1)), '
    '"key_preview" TEXT NOT NULL DEFAULT \'\', PRIMARY KEY ("id"))',
    'CREATE TABLE "models" ("id" TEXT NOT NULL, "provider_id" TEXT NOT NULL REFERENCES providers (id), '
    '"api_name" TEXT NOT NULL, "display_name" TEXT NOT NULL, "capabilities" TEXT NOT NULL DEFAULT \'{}\', '
    '"tag_ids" TEXT NOT NULL DEFAULT \'[]\', "favorite" INTEGER NOT NULL DEFAULT 0 CHECK ("favorite" IN (0, 1)), '
    '"last_used_at" INTEGER NOT NULL DEFAULT 0, "kind" TEXT NOT NULL DEFAULT \'chat\', PRIMARY KEY ("id"))',
    'CREATE TABLE "app_meta" ("key" TEXT NOT NULL, "value" TEXT NOT NULL, PRIMARY KEY ("key"))',
    'CREATE TABLE "call_sessions" ("id" TEXT NOT NULL, PRIMARY KEY ("id"))',
    'CREATE TABLE "tags" ("id" TEXT NOT NULL, "label" TEXT NOT NULL, "color_value" INTEGER NOT NULL, '
    '"sort_order" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("id"))',
]


def make_database(folder, name='buddy.ba'):
    db = sqlite3.connect(folder / name)
    for sql in SCHEMA:
        db.execute(sql)
    providers = [
        ('local', 'On-device', {}, ''),
        ('llm', 'Gateway', {}, 'llm.key'),
        ('speech', 'ElevenLabs', {'x-voice-vendor': 'elevenlabs'}, 'speech.key'),
        ('rt', 'GATEWAY-REALTIME', {'x-realtime-vendor': 'openai', 'x-realtime-compatible': 'true'}, 'rt.key'),
        ('agent', '11Labs', {'X-Realtime-Vendor': 'elevenlabs'}, 'agent.key'),
    ]
    for provider_id, name, headers, key_ref in providers:
        db.execute('INSERT INTO providers (id, name, kind, base_url, extra_headers, key_ref) '
                   'VALUES (?, ?, ?, ?, ?, ?)',
                   (provider_id, name, 'openAiCompatible', '', json.dumps(headers), key_ref))
    # Older builds seeded an STS voice tag for realtime models; a kept model
    # may carry it too. tts1 also has the TTS tag, which stays.
    models = [
        ('chat1', 'llm', 'GPT', 'chat', []),
        ('tts1', 'speech', 'Voice', 'tts', ['vseed_tts', 'vseed_sts']),
        ('rt1', 'rt', 'GPT Realtime', 'realtime', ['vseed_sts']),
        ('rt2', 'rt', 'Grok Voice', 'realtime', []),
        ('stray', 'llm', 'Stray realtime', 'realtime', []),
        ('rt3', 'rt', '', 'realtime', []),  # saved without a display name
    ]
    for model_id, provider_id, name, kind, tags in models:
        db.execute('INSERT INTO models (id, provider_id, api_name, display_name, kind, tag_ids) '
                   'VALUES (?, ?, ?, ?, ?, ?)',
                   (model_id, provider_id, f'{model_id}-api', name, kind, json.dumps(tags)))
    db.executemany('INSERT INTO tags (id, label, color_value) VALUES (?, ?, ?)',
                   [('seed_local', 'Local', 1), ('vseed_tts', 'TTS', 2), ('vseed_sts', 'STS', 3)])
    settings = {
        'realtime.profileId': 'dedicated:rt:rt1',
        'call.voiceInterruption': 'automatic',
        'call.usage.ps1': '{"input":17,"output":105}',
        'call.language': 'en',
        'model.rt1.speakers': '[]',
        'model.rt2.speaker.selected': 'marin',
        'model.tts1.speakers': '[]',
        'chat.utilityModelRef': 'rt/rt1',
        'draw.modelRef': 'llm/chat1',
    }
    db.executemany('INSERT INTO app_meta (key, value) VALUES (?, ?)', settings.items())
    db.execute("INSERT INTO call_sessions (id) VALUES ('call1')")
    db.commit()
    db.close()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class RemoveRealtimeDataTest(unittest.TestCase):
    def run_script(self, root, *args):
        out = io.StringIO()
        argv = ['remove_realtime_data.py', '--data', str(root / 'data'), *args]
        with patch.object(purge, 'buddy_running', return_value=False), \
                patch.object(purge.os.path, 'expanduser', return_value=str(root)), \
                patch.object(purge.sys, 'argv', argv), contextlib.redirect_stdout(out):
            purge.main()
        return out.getvalue()

    def test_dry_run_lists_everything_and_changes_nothing(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'data').mkdir()
            make_database(root / 'data')
            before = digest(root / 'data' / 'buddy.ba')

            output = self.run_script(root, '--dry-run')

            self.assertEqual(digest(root / 'data' / 'buddy.ba'), before)
            self.assertEqual([p.name for p in root.iterdir()], ['data'])
            for expected in ['providers: 2', 'GATEWAY-REALTIME (rt), 3 models, key reference rt.key',
                             '11Labs (agent), 0 models', 'models: 4', 'Stray realtime (stray',
                             '  - rt3-api (rt3, provider rt)', 'tags: 1', '  - STS (vseed_sts), on 2 models',
                             'settings: 5', 'realtime.profileId', 'call.usage.ps1',
                             'model.rt2.speaker.selected',
                             'note: setting chat.utilityModelRef names a removed provider',
                             'dry run: nothing changed']:
                self.assertIn(expected, output)
            self.assertNotIn('model.tts1.speakers', output)

    def test_reads_only_buddy_ba(self):
        # Buddy was never released as buddy.sqlite (owner, 2026-11-21).
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'data').mkdir()
            make_database(root / 'data', 'buddy.sqlite')
            before = digest(root / 'data' / 'buddy.sqlite')
            err = io.StringIO()
            with contextlib.redirect_stderr(err), self.assertRaises(SystemExit):
                self.run_script(root)
            self.assertIn(f"no database at {root / 'data' / 'buddy.ba'}", err.getvalue())
            self.assertEqual(digest(root / 'data' / 'buddy.sqlite'), before)
            self.assertEqual([p.name for p in root.iterdir()], ['data'])

    def test_backs_up_the_database_its_journal_and_copies_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'data').mkdir()
            make_database(root / 'data')
            for name in ['buddy.ba.v3.bak', 'buddy.ba.v3.bak.created', 'buddy.bak', 'buddy.badge']:
                (root / 'data' / name).write_bytes(b'x')

            self.run_script(root)

            backups = [p for p in root.iterdir() if p.name.startswith('buddy-data-backup-')]
            self.assertEqual(sorted(p.name for p in backups[0].iterdir()),
                             ['buddy.ba', 'buddy.ba.v3.bak', 'buddy.ba.v3.bak.created'])

    def test_removes_only_realtime_rows_after_a_backup(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'data').mkdir()
            make_database(root / 'data')
            before = digest(root / 'data' / 'buddy.ba')

            output = self.run_script(root)

            db = sqlite3.connect(root / 'data' / 'buddy.ba')
            self.assertEqual([r[0] for r in db.execute('SELECT id FROM providers ORDER BY id')],
                             ['llm', 'local', 'speech'])
            self.assertEqual([r for r in db.execute('SELECT id, tag_ids FROM models ORDER BY id')],
                             [('chat1', '[]'), ('tts1', '["vseed_tts"]')])
            self.assertEqual([r[0] for r in db.execute('SELECT id FROM tags ORDER BY id')],
                             ['seed_local', 'vseed_tts'])
            self.assertEqual([r[0] for r in db.execute('SELECT key FROM app_meta ORDER BY key')],
                             ['call.language', 'chat.utilityModelRef', 'draw.modelRef',
                              'model.tts1.speakers'])
            self.assertEqual(db.execute('SELECT count(*) FROM call_sessions').fetchone()[0], 1)
            db.close()
            backups = [p for p in root.iterdir() if p.name.startswith('buddy-data-backup-')]
            self.assertEqual(len(backups), 1)
            self.assertTrue(backups[0].name.endswith('-realtime'))
            self.assertEqual(digest(backups[0] / 'buddy.ba'), before)
            if os.name != 'nt':
                self.assertEqual(backups[0].stat().st_mode & 0o777, 0o700)
            self.assertIn('removed 2 providers, 4 models and 5 settings, and the STS tag, integrity ok',
                          output)
            self.assertIn('unused in the key store: agent.key, rt.key', output)

            # A second run finds nothing and makes no second backup.
            self.assertIn('nothing to remove', self.run_script(root))
            self.assertEqual(len([p for p in root.iterdir() if p.name.startswith('buddy-data-backup-')]), 1)

    def test_running_check_finds_buddy_by_process_name_not_a_folder_argument(self):
        indexer = ('node', '/home/u/.local/share/codegraph/node codegraph.js serve --path /home/u/projects/buddy')
        for processes, running in [([indexer], False),
                                   ([indexer, ('Buddy', '/Applications/Buddy.app/Contents/MacOS/Buddy')], True)]:
            with patch.object(purge.sys, 'platform', 'linux'), \
                    patch.object(purge.subprocess, 'run', fake_pgrep(processes)):
                self.assertEqual(purge.buddy_running(), running)

    def test_windows_uses_tasklist_and_detects_buddy(self):
        def process(args, **kwargs):
            self.assertEqual(args[0], 'tasklist')
            return subprocess.CompletedProcess(args, 0, '"buddy.exe","42","Console"')
        with patch.object(purge.sys, 'platform', 'win32'), patch.object(purge.subprocess, 'run', process):
            self.assertTrue(purge.buddy_running())


if __name__ == '__main__':
    unittest.main()
