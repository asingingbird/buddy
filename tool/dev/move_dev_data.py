#!/usr/bin/env python3
"""One-off: carry a pre-release developer install over to the current build.

The app uses io.github.asingingbird.buddy and restarts the database schema at
version 1. The app carries no code for moving an older pre-release install;
this script does it once, by hand, on a developer or test machine. It is NOT
shipped and never runs in the app.

What it does, in order (each step is checked and nothing is deleted):
  1. Refuses to run while Buddy is running.
  2. Backs up the old data folder's small files (database, copies, key file).
  3. Copies the old data folder to the new one (models included), the
     database (buddy.sqlite there) under the name the app opens, buddy.ba.
     The old folder is left in place; delete it yourself once the new
     install works.
  4. In the NEW database:
     - checks the tables, columns and indexes match the app's schema 1
       (schema_v1.sql beside this script);
     - removes the obsolete nullable Call pronunciation score;
     - rewrites the two search triggers to schema 1's definition;
     - stores Call grammar state in the map form;
     - sets the schema version to 1;
     - runs an integrity check.
  The new build then upgrades the copy from schema 1 to its own schema when
  it opens it, as it upgrades any older database.

Usage:
  python3 tool/dev/move_dev_data.py \
      --old <old-data-folder> \
      [--new ~/.local/share/io.github.asingingbird.buddy] [--dry-run]
"""

import argparse
import json
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import time

# The app's schema 1 as its last schema-1 build (de2a8a88) made it, one
# `type name: sql` line per object. Pre-release databases are schema 1 plus the
# obsolete score, so the move compares them with this, never with the current
# build's schema: keep it as it is when the app's schema changes.
SCHEMA_V1 = os.path.join(os.path.dirname(os.path.abspath(__file__)), "schema_v1.sql")


def die(msg):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def columns(sql):
    """The set of comma-separated definitions inside the outer parentheses."""
    if "(" not in sql:
        return frozenset([sql])
    body = sql[sql.index("(") + 1 : sql.rindex(")")]
    parts, depth, cur = [], 0, ""
    for ch in body:
        if ch == "(":
            depth += 1
        elif ch == ")":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append(cur.strip())
            cur = ""
        else:
            cur += ch
    parts.append(cur.strip())
    return frozenset(parts)


def normalize(sql):
    return re.sub(r"\s+", " ", sql).replace('"', "").strip()


def load_fresh(path):
    fresh = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.rstrip("\n")
            if not line:
                continue
            key, sql = line.split(": ", 1)
            fresh[key] = sql
    return fresh


def schema(db):
    return {
        f"{kind} {name}": normalize(sql)
        for kind, name, sql in db.execute(
            "SELECT type, name, sql FROM sqlite_master WHERE sql IS NOT NULL"
        )
    }


def schema_problems(owner, fresh, allow_obsolete_score=False):
    problems = []
    for key in sorted(set(owner) | set(fresh)):
        if key.startswith("trigger "):
            continue  # rewritten during conversion
        if key not in owner:
            problems.append(f"missing in old database: {key}")
        elif key not in fresh:
            problems.append(f"not in schema 1: {key}")
        else:
            old_columns = columns(owner[key])
            current_columns = columns(normalize(fresh[key]))
            if (allow_obsolete_score and key == "table call_turns"
                    and old_columns - current_columns == {"pron_score INTEGER NULL"}):
                old_columns = old_columns - {"pron_score INTEGER NULL"}
            if old_columns != current_columns:
                problems.append(f"differs from schema 1: {key}")
    return problems


def buddy_running():
    if sys.platform == 'win32':
        result = subprocess.run(
            ['tasklist', '/FI', 'IMAGENAME eq buddy.exe', '/FO', 'CSV', '/NH'],
            capture_output=True, text=True, check=True)
        return '"buddy.exe"' in result.stdout.lower()
    # The process name, not its command line: an editor or indexer working in
    # a folder called buddy is not Buddy.
    result = subprocess.run(['pgrep', '-x', '-i', 'buddy'], capture_output=True)
    if result.returncode not in (0, 1):
        die('cannot check running Buddy processes; quit Buddy and retry')
    return result.returncode == 0


def private_directory(path, exist_ok=False):
    os.makedirs(path, mode=0o700, exist_ok=exist_ok)
    if sys.platform == 'win32':
        user = subprocess.run(['whoami'], capture_output=True, text=True, check=True).stdout.strip()
        subprocess.run(['icacls', path, '/inheritance:r', '/grant:r', f'{user}:(OI)(CI)F'],
                       capture_output=True, check=True)
    else:
        os.chmod(path, 0o700)


def main():
    home = os.path.expanduser("~")
    ap = argparse.ArgumentParser()
    ap.add_argument("--old", required=True, help="Path to the old data folder")
    ap.add_argument("--new", default=f"{home}/.local/share/io.github.asingingbird.buddy")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    if buddy_running():
        die("Buddy is running; quit it first")
    old_db = os.path.join(args.old, "buddy.sqlite")
    if not os.path.isfile(old_db):
        die(f"no database at {old_db}")
    if any(os.path.exists(os.path.join(args.new, name)) for name in ("buddy.ba", "buddy.sqlite")):
        die(f"{args.new} already has a database; refusing to overwrite it")
    if os.path.exists(args.new) and (not os.path.isdir(args.new) or os.listdir(args.new)):
        die(f'{args.new} is not empty; refusing to merge or overwrite it')

    fresh = load_fresh(SCHEMA_V1)

    # Check the old database before copying anything.
    src = sqlite3.connect(f"file:{old_db}?mode=ro", uri=True)
    owner = schema(src)
    src.close()
    problems = schema_problems(owner, fresh, allow_obsolete_score=True)
    if problems:
        die("schema does not match schema 1:\n  " + "\n  ".join(problems))
    drop_obsolete_score = "pron_score INTEGER NULL" in columns(owner["table call_turns"])
    # ALTER TABLE DROP COLUMN came with SQLite 3.35.0. With an older one the
    # folder would be copied and the drop would then fail, leaving a half-made
    # new folder that stops a second try: refuse before copying anything.
    if drop_obsolete_score and sqlite3.sqlite_version_info < (3, 35, 0):
        die("removing the obsolete score needs SQLite 3.35 or later "
            f"(ALTER TABLE DROP COLUMN); this Python has {sqlite3.sqlite_version}")
    print("schema: matches schema 1 after supported conversion")

    if args.dry_run:
        print("dry run: nothing copied or changed")
        return

    stamp = time.strftime("%Y%m%d-%H%M%S")
    backup = f"{home}/buddy-data-backup-{stamp}-move"
    private_directory(backup)
    for name in os.listdir(args.old):
        path = os.path.join(args.old, name)
        if os.path.isfile(path) and (name.startswith("buddy.sqlite") or name == "secure_store.enc"):
            shutil.copy2(path, backup)
    print(f'backup: {backup} (contains private history and keys; delete after verification)')

    # Private before the first file lands: the database and the key store are
    # unreadable to other users for the whole copy, not only once it ends.
    private_directory(args.new, exist_ok=True)
    shutil.copytree(args.old, args.new, symlinks=True, dirs_exist_ok=True)
    # copytree ends by giving the folder the old folder's mode.
    os.chmod(args.new, 0o700)
    print(f"copied: {args.old} -> {args.new}")
    # Lock files belong to a running instance; the app recreates them.
    for name in ("secure_store.enc.lock", "secure_store.enc.instances"):
        path = os.path.join(args.new, name)
        if os.path.exists(path):
            os.remove(path)
    # Copies taken before old-schema upgrades describe schemas this build no
    # longer knows; they stay in the backup and the old folder.
    for name in os.listdir(args.new):
        if re.fullmatch(r"buddy\.sqlite\.v\d+\.bak", name):
            os.remove(os.path.join(args.new, name))
    # The app opens buddy.ba (2026-11-21); its journal goes with it.
    for suffix in ("-journal", "-wal", "-shm", ""):
        path = os.path.join(args.new, f"buddy.sqlite{suffix}")
        if os.path.exists(path):
            os.rename(path, os.path.join(args.new, f"buddy.ba{suffix}"))

    db = sqlite3.connect(os.path.join(args.new, "buddy.ba"))
    try:
        db.execute("BEGIN")
        if drop_obsolete_score:
            db.execute('ALTER TABLE call_turns DROP COLUMN pron_score')
        for key, sql in fresh.items():
            if key.startswith("trigger "):
                name = key.split(" ", 1)[1]
                db.execute(f'DROP TRIGGER IF EXISTS "{name}"')
                db.execute(sql)
        converted = 0
        rows = db.execute(
            "SELECT id, grammar_alternatives, correction, grammar_score "
            "FROM call_turns WHERE grammar_alternatives IS NOT NULL"
        ).fetchall()
        for turn_id, raw, correction, score in rows:
            try:
                value = json.loads(raw)
            except ValueError:
                continue
            if isinstance(value, dict):
                continue
            state = {
                "attempts": 0,
                "failed": False,
                "reviewed": bool(
                    correction is not None
                    or score is not None
                    or (isinstance(value, list) and value)
                ),
                "error": None,
                "alternatives": value if isinstance(value, list) else [],
            }
            db.execute(
                "UPDATE call_turns SET grammar_alternatives = ? WHERE id = ?",
                (json.dumps(state, ensure_ascii=False, separators=(",", ":")), turn_id),
            )
            converted += 1
        problems = schema_problems(schema(db), fresh)
        if problems:
            raise ValueError("converted schema does not match:\n  " + "\n  ".join(problems))
        db.execute("PRAGMA user_version = 1")
        db.execute("COMMIT")
    except Exception:
        db.execute("ROLLBACK")
        raise
    check = db.execute("PRAGMA integrity_check").fetchone()[0]
    version = db.execute("PRAGMA user_version").fetchone()[0]
    db.close()
    if check != "ok":
        die(f"integrity check failed: {check}")
    print(f"database: triggers rewritten, {converted} Call grammar rows converted, "
          f"schema version {version}, integrity ok")
    print(f"done. The old folder {args.old} is untouched; delete it once the app works. "
          "The new build upgrades the copy to its own schema when it first opens it.")


if __name__ == "__main__":
    main()
