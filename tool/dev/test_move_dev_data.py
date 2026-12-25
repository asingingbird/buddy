import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

from fake_pgrep import fake_pgrep


spec = importlib.util.spec_from_file_location('move_dev_data', Path(__file__).with_name('move_dev_data.py'))
move = importlib.util.module_from_spec(spec)
spec.loader.exec_module(move)

# The app's schema 1 (dumped from de2a8a88, the last build at schema 1): what
# the move makes a pre-release database into.
SCHEMA_V1 = dict(line.split(': ', 1)
                 for line in Path(__file__).with_name('schema_v1.sql').read_text(encoding='utf-8').splitlines()
                 if line)


def pre_release_database(path):
    """A database as builds before the rename left it (schema 23): schema 1's
    tables plus the obsolete nullable Call pronunciation score."""
    db = sqlite3.connect(path)
    rank = {'table': 0, 'index': 1, 'trigger': 2}
    for key, sql in sorted(SCHEMA_V1.items(),
                           key=lambda item: (rank[item[0].split(' ')[0]], 'VIRTUAL' not in item[1])):
        name = key.split(' ', 1)[1]
        # SQLite makes the FTS shadow tables and sqlite_sequence itself.
        if name.startswith('sqlite_') or db.execute(
                'SELECT 1 FROM sqlite_master WHERE name = ?', (name,)).fetchone():
            continue
        db.execute(sql)
    db.execute('ALTER TABLE call_turns ADD COLUMN pron_score INTEGER NULL')
    db.execute('PRAGMA user_version = 23')
    db.commit()
    return db


def run_move(root, *args):
    argv = ['move_dev_data.py', *map(str, args)]
    with patch.object(move, 'buddy_running', return_value=False), \
            patch.object(move.os.path, 'expanduser', return_value=str(root)), \
            patch.object(move.sys, 'argv', argv):
        move.main()


class MoveDevDataTest(unittest.TestCase):
    def test_running_installed_and_bundle_builds_are_detected(self):
        for name, executable in [('buddy', '/usr/lib/buddy/buddy'),
                                 ('buddy', '/build/linux/x64/release/bundle/buddy'),
                                 ('Buddy', '/Applications/Buddy.app/Contents/MacOS/Buddy')]:
            processes = fake_pgrep([('bash', '/bin/bash'), (name, executable)])
            with patch.object(move.sys, 'platform', 'linux'), patch.object(move.subprocess, 'run', processes):
                self.assertTrue(move.buddy_running(), executable)

    def test_a_folder_named_buddy_on_a_command_line_is_not_buddy(self):
        processes = fake_pgrep([
            ('node', '/home/u/.local/share/codegraph/node codegraph.js serve --path /home/u/projects/buddy'),
            ('code', '/usr/share/code/code /home/u/src/buddy'),
        ])
        with patch.object(move.sys, 'platform', 'linux'), patch.object(move.subprocess, 'run', processes):
            self.assertFalse(move.buddy_running())

    def test_windows_uses_tasklist_and_detects_buddy(self):
        def process(args, **kwargs):
            self.assertEqual(args[0], 'tasklist')
            return subprocess.CompletedProcess(args, 0, '"buddy.exe","42","Console"')
        with patch.object(move.sys, 'platform', 'win32'), patch.object(move.subprocess, 'run', process):
            self.assertTrue(move.buddy_running())

    @unittest.skipIf(os.name == 'nt', 'POSIX permission test')
    def test_sensitive_copy_directory_is_private_with_a_permissive_umask(self):
        with tempfile.TemporaryDirectory() as root:
            previous = os.umask(0)
            try:
                target = Path(root) / 'backup'
                move.private_directory(str(target))
                self.assertEqual(target.stat().st_mode & 0o777, 0o700)
                self.assertEqual(list(target.iterdir()), [])
            finally:
                os.umask(previous)

    @unittest.skipIf(os.name == 'nt', 'POSIX permission test')
    def test_new_data_folder_is_private_before_anything_is_copied_into_it(self):
        for existing in (False, True):
            with self.subTest(existing=existing), tempfile.TemporaryDirectory() as root:
                old = Path(root) / 'old'
                new = Path(root) / 'new'
                old.mkdir()
                pre_release_database(old / 'buddy.sqlite').close()
                (old / 'secure_store.enc').write_bytes(b'private-key')
                previous = os.umask(0o002)
                try:
                    if existing:
                        new.mkdir()  # An existing empty target, as the app may leave it.
                    # The new folder's mode as each file lands in it.
                    modes = set()
                    real_copytree = move.shutil.copytree

                    def copy(src, dst, **kwargs):
                        modes.add(new.stat().st_mode & 0o777)
                        return move.shutil.copy2(src, dst, **kwargs)

                    def copytree(src, dst, **kwargs):
                        return real_copytree(src, dst, copy_function=copy, **kwargs)

                    argv = ['move_dev_data.py', '--old', str(old), '--new', str(new)]
                    with patch.object(move, 'buddy_running', return_value=False), \
                            patch.object(move.os.path, 'expanduser', return_value=root), \
                            patch.object(move.shutil, 'copytree', copytree), \
                            patch.object(move.sys, 'argv', argv):
                        move.main()
                finally:
                    os.umask(previous)
                self.assertEqual(modes, {0o700})
                self.assertEqual(new.stat().st_mode & 0o777, 0o700)
                self.assertEqual((new / 'secure_store.enc').read_bytes(), b'private-key')

    def test_a_pre_release_database_moves_into_schema_1_and_only_the_copy_changes(self):
        with tempfile.TemporaryDirectory() as root:
            old = Path(root) / 'old'
            new = Path(root) / '.local/share/io.github.asingingbird.buddy'
            old.mkdir()
            new.mkdir(parents=True)  # An existing empty canonical target is supported.
            db_path = old / 'buddy.sqlite'
            db = pre_release_database(db_path)
            db.execute("INSERT INTO call_sessions (id, title, created_at, updated_at) "
                       "VALUES ('call', 'My call', 1, 1)")
            db.execute('INSERT INTO call_turns (id, session_id, role, text, pron_score, grammar_score, '
                       'audio_path, correction, explanation, pron_critique, grammar_alternatives, seq, '
                       'created_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
                       ('turn', 'call', 'user', 'Hello', 82, 97, 'turn.wav', 'Hi', 'Feedback',
                        '{"words":[]}', '[{"text":"Hello there"}]', 0, 1))
            db.execute("INSERT INTO providers (id, name, kind, base_url, key_ref) "
                       "VALUES ('p', 'Provider', 'openai', 'https://example.invalid', 'k')")
            # The app's own upgrade from schema 1 folds these into the skill.
            db.execute("INSERT INTO skills (id, name, knowledge, tools, created_at, updated_at) "
                       "VALUES ('s', 'Skill', 'Notes', '[\"web_search\"]', 1, 1)")
            db.execute("INSERT INTO sessions (id, created_at, updated_at) VALUES ('chat', 1, 1)")
            db.execute("INSERT INTO messages (id, session_id, role, parts, created_at) "
                       "VALUES ('m', 'chat', 'user', '[{\"t\":\"text\",\"text\":\"Bonjour\"}]', 1)")
            db.commit()
            db.close()
            original = db_path.read_bytes()
            (old / 'secure_store.enc').write_bytes(b'private-key')
            audio = old / 'call_audio'
            audio.mkdir()
            (audio / 'turn.wav').write_bytes(b'recording')
            # Default target is the canonical app directory.
            run_move(root, '--old', old, '--dry-run')
            self.assertEqual(list(new.iterdir()), [])
            self.assertEqual(db_path.read_bytes(), original)
            run_move(root, '--old', old)
            self.assertEqual(db_path.read_bytes(), original)
            backups = list(Path(root).glob('buddy-data-backup-*-move'))
            self.assertEqual(len(backups), 1)
            self.assertEqual((backups[0] / 'buddy.sqlite').read_bytes(), original)
            self.assertEqual((backups[0] / 'secure_store.enc').read_bytes(), b'private-key')
            self.assertEqual((new / 'call_audio' / 'turn.wav').read_bytes(), b'recording')
            self.assertFalse((new / 'buddy.sqlite').exists())
            with sqlite3.connect(new / 'buddy.ba') as db:
                self.assertEqual(move.schema_problems(move.schema(db), SCHEMA_V1), [])
                self.assertEqual(db.execute('PRAGMA user_version').fetchone()[0], 1)
                self.assertEqual(db.execute('SELECT id, name FROM providers').fetchall(), [('p', 'Provider')])
                self.assertEqual(db.execute('SELECT knowledge, tools FROM skills').fetchall(),
                                 [('Notes', '["web_search"]')])
                self.assertEqual(db.execute("SELECT id FROM message_fts WHERE body LIKE '%Bonjour%'").fetchall(),
                                 [('m',)])
                row = db.execute('SELECT id, text, grammar_score, audio_path, correction, '
                                 'explanation, pron_critique, grammar_alternatives FROM call_turns').fetchone()
                self.assertEqual(row[:7], ('turn', 'Hello', 97, 'turn.wav', 'Hi', 'Feedback', '{"words":[]}'))
                grammar = json.loads(row[7])
                self.assertTrue(grammar['reviewed'])
                self.assertEqual(grammar['alternatives'], [{'text': 'Hello there'}])
            db.close()

    def test_other_schema_differences_and_occupied_targets_stop_before_anything_is_copied(self):
        def refused(root, old, new):
            stderr = io.StringIO()
            with self.assertRaises(SystemExit) as stop, contextlib.redirect_stderr(stderr):
                run_move(root, '--old', old, '--new', new)
            self.assertEqual(stop.exception.code, 1)
            self.assertEqual(list(Path(root).glob('buddy-data-backup-*')), [])
            return stderr.getvalue()

        with tempfile.TemporaryDirectory() as root:
            old = Path(root) / 'old'
            new = Path(root) / 'new'
            old.mkdir()
            self.assertIn(f'no database at {old / "buddy.sqlite"}', refused(root, old, new))
            db = pre_release_database(old / 'buddy.sqlite')
            db.close()
            new.mkdir()
            (new / 'notes.txt').write_text('mine')
            self.assertIn('is not empty; refusing', refused(root, old, new))
            for name in ['buddy.ba', 'buddy.sqlite']:
                (new / name).write_bytes(b'theirs')
                self.assertIn('already has a database; refusing', refused(root, old, new))
                self.assertEqual((new / name).read_bytes(), b'theirs')
                (new / name).unlink()
            (new / 'notes.txt').unlink()
            # A column schema 1 never had (here the current build's Report flag).
            with sqlite3.connect(old / 'buddy.sqlite') as db:
                db.execute('ALTER TABLE messages ADD COLUMN hidden INTEGER NOT NULL DEFAULT 0')
            db.close()
            self.assertIn('differs from schema 1: table messages', refused(root, old, new))
            self.assertEqual(list(new.iterdir()), [])

    def test_obsolete_score_exception_does_not_accept_other_schema_changes(self):
        fresh = {'table call_turns': 'CREATE TABLE call_turns (id TEXT NOT NULL, text TEXT NOT NULL)'}
        for extra in ['pron_score INTEGER NOT NULL', 'pron_score INTEGER NULL, extra TEXT NULL']:
            owner = {'table call_turns': f'CREATE TABLE call_turns (id TEXT NOT NULL, text TEXT NOT NULL, {extra})'}
            self.assertTrue(move.schema_problems(owner, fresh, allow_obsolete_score=True))

    def test_an_sqlite_without_drop_column_stops_before_anything_is_copied(self):
        # Removing the obsolete score needs ALTER TABLE DROP COLUMN (SQLite
        # 3.35); the dry run and the move both stop on an older one.
        with tempfile.TemporaryDirectory() as root:
            old = Path(root) / 'old'
            new = Path(root) / 'new'
            old.mkdir()
            db = pre_release_database(old / 'buddy.sqlite')
            db.close()
            for extra in [('--dry-run',), ()]:
                stderr = io.StringIO()
                with patch.object(move.sqlite3, 'sqlite_version_info', (3, 34, 1)), \
                        patch.object(move.sqlite3, 'sqlite_version', '3.34.1'), \
                        self.assertRaises(SystemExit) as stop, \
                        contextlib.redirect_stderr(stderr):
                    run_move(root, '--old', old, '--new', new, *extra)
                self.assertEqual(stop.exception.code, 1)
                self.assertIn('needs SQLite 3.35 or later', stderr.getvalue())
                self.assertIn('this Python has 3.34.1', stderr.getvalue())
                self.assertFalse(new.exists())
                self.assertEqual(list(Path(root).glob('buddy-data-backup-*')), [])


if __name__ == '__main__':
    unittest.main()
