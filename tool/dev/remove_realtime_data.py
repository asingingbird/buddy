#!/usr/bin/env python3
"""One-off: remove realtime Call data from a pre-release developer database.

Buddy dropped realtime Call (speech-to-speech providers, Interrupt by voice)
before its first release. The app carries no code for the rows earlier builds
saved; this script removes them once, by hand, on a developer or test machine.
It is NOT shipped and never runs in the app.

It removes from buddy.ba:
  - providers whose extra headers carry x-realtime-vendor or
    x-realtime-compatible, with all their models;
  - models of kind 'realtime', under any provider;
  - the settings realtime.profileId, call.voiceInterruption and every
    call.usage.<call> (only realtime calls recorded usage), and the per-model
    settings model.<id>.* of each removed model;
  - the STS voice tag (vseed_sts) older builds seeded for realtime models,
    taken off every model that carries it. On such a database the app's
    once-only prune of retired voice tags ran while STS was still current,
    so the app never removes it.
Call history is kept: realtime calls were saved as ordinary calls.

What it does, in order:
  1. Refuses to run while Buddy is running.
  2. Lists what it removes: provider and model names, setting keys, the STS
     tag, and any other setting that still names a removed provider.
  3. Unless --dry-run: backs up the database files to
     ~/buddy-data-backup-<time>-realtime, removes the rows in one transaction
     and runs an integrity check.

The removed providers' API keys stay, unused, in Buddy's encrypted key store,
which this script does not open; it prints their key references.

Usage:
  python3 tool/dev/remove_realtime_data.py \
      [--data ~/.local/share/io.github.asingingbird.buddy] [--dry-run]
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

REALTIME_HEADERS = {"x-realtime-vendor", "x-realtime-compatible"}
REALTIME_SETTINGS = {"realtime.profileId", "call.voiceInterruption"}
USAGE_PREFIX = "call.usage."
LOCAL_PROVIDER = "local"
STS_TAG = "vseed_sts"


def die(msg):
    print(f"error: {msg}", file=sys.stderr)
    sys.exit(1)


def buddy_running():
    if sys.platform == "win32":
        result = subprocess.run(
            ["tasklist", "/FI", "IMAGENAME eq buddy.exe", "/FO", "CSV", "/NH"],
            capture_output=True, text=True, check=True)
        return '"buddy.exe"' in result.stdout.lower()
    # The process name, not its command line: an editor or indexer working in
    # a folder called buddy is not Buddy.
    result = subprocess.run(["pgrep", "-x", "-i", "buddy"], capture_output=True)
    if result.returncode not in (0, 1):
        die("cannot check running Buddy processes; quit Buddy and retry")
    return result.returncode == 0


def private_directory(path):
    os.makedirs(path, mode=0o700)
    if sys.platform == "win32":
        user = subprocess.run(["whoami"], capture_output=True, text=True, check=True).stdout.strip()
        subprocess.run(["icacls", path, "/inheritance:r", "/grant:r", f"{user}:(OI)(CI)F"],
                       capture_output=True, check=True)
    else:
        os.chmod(path, 0o700)


def check_schema(db):
    needed = {
        "providers": {"id", "name", "extra_headers", "key_ref"},
        "models": {"id", "provider_id", "api_name", "display_name", "kind", "tag_ids"},
        "app_meta": {"key", "value"},
        "tags": {"id", "label"},
    }
    for table, wanted in needed.items():
        have = {row[1] for row in db.execute(f'PRAGMA table_info("{table}")')}
        if not wanted <= have:
            die(f"{table} lacks {', '.join(sorted(wanted - have))}; not a current Buddy database")


def find_realtime(db):
    """Returns (providers, models, settings, mentions, tags, retagged) to
    remove or report: tags holds the STS tag row with how many models carry
    it, and retagged each kept model that carries it with its tags without it."""
    providers = []
    for provider_id, name, headers, key_ref in db.execute(
            "SELECT id, name, extra_headers, key_ref FROM providers ORDER BY id"):
        try:
            names = {key.lower() for key in json.loads(headers or "{}")}
        except (ValueError, AttributeError):
            die(f"provider {provider_id} has unreadable extra headers")
        if provider_id != LOCAL_PROVIDER and names & REALTIME_HEADERS:
            providers.append((provider_id, name, key_ref))
    provider_ids = {p[0] for p in providers}
    models, retagged = [], []
    carriers = 0
    for model_id, name, api_name, provider_id, kind, tag_ids in db.execute(
            "SELECT id, display_name, api_name, provider_id, kind, tag_ids FROM models ORDER BY id"):
        try:
            tag_list = json.loads(tag_ids or "[]")
        except ValueError:
            die(f"model {model_id} has unreadable tags")
        carries_sts = STS_TAG in tag_list
        carriers += carries_sts
        if kind == "realtime" or provider_id in provider_ids:
            models.append((model_id, name or api_name, provider_id))
        elif carries_sts:
            kept = [tag for tag in tag_list if tag != STS_TAG]
            retagged.append((model_id, json.dumps(kept, separators=(",", ":"))))
    tags = [(tag_id, label, carriers)
            for tag_id, label in db.execute("SELECT id, label FROM tags WHERE id = ?", (STS_TAG,))]
    model_prefixes = tuple(f"model.{m[0]}." for m in models)
    settings, mentions = [], []
    for key, value in db.execute("SELECT key, value FROM app_meta ORDER BY key"):
        if key in REALTIME_SETTINGS or key.startswith(USAGE_PREFIX) or key.startswith(model_prefixes):
            settings.append(key)
        elif any(re.search(rf"(?:^|[^A-Za-z0-9_.-]){re.escape(p)}/", value) for p in provider_ids):
            mentions.append(key)
    return providers, models, settings, mentions, tags, retagged


def report(providers, models, settings, mentions, tags, retagged):
    print(f"providers: {len(providers)}")
    for provider_id, name, key_ref in providers:
        count = sum(1 for m in models if m[2] == provider_id)
        print(f"  - {name} ({provider_id}), {count} models, key reference {key_ref or 'none'}")
    print(f"models: {len(models)}")
    for model_id, name, provider_id in models:
        print(f"  - {name} ({model_id}, provider {provider_id})")
    print(f"tags: {len(tags)}")
    for tag_id, label, carriers in tags:
        print(f"  - {label} ({tag_id}), on {carriers} models")
    for model_id, _ in retagged:
        print(f"  - the STS tag comes off kept model {model_id}")
    print(f"settings: {len(settings)}")
    for key in settings:
        print(f"  - {key}")
    for key in mentions:
        print(f"note: setting {key} names a removed provider; choose another model in Buddy")


def main():
    home = os.path.expanduser("~")
    ap = argparse.ArgumentParser()
    ap.add_argument("--data", default=f"{home}/.local/share/io.github.asingingbird.buddy",
                    help="the folder holding buddy.ba")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    if buddy_running():
        die("Buddy is running; quit it first")
    path = os.path.join(args.data, "buddy.ba")
    if not os.path.isfile(path):
        die(f"no database at {path}")

    src = sqlite3.connect(f"file:{path}?mode=ro", uri=True)
    try:
        check_schema(src)
        providers, models, settings, mentions, tags, retagged = find_realtime(src)
    finally:
        src.close()
    report(providers, models, settings, mentions, tags, retagged)
    if not (providers or models or settings or tags or retagged):
        print("nothing to remove")
        return
    if args.dry_run:
        print("dry run: nothing changed")
        return

    stamp = time.strftime("%Y%m%d-%H%M%S")
    backup = f"{home}/buddy-data-backup-{stamp}-realtime"
    private_directory(backup)
    for name in os.listdir(args.data):
        # The database, its journal and its pre-upgrade copies.
        if (name == "buddy.ba" or name.startswith(("buddy.ba.", "buddy.ba-"))) \
                and os.path.isfile(os.path.join(args.data, name)):
            shutil.copy2(os.path.join(args.data, name), backup)
    print(f"backup: {backup} (contains private history; delete after verification)")

    db = sqlite3.connect(path)
    try:
        db.execute("BEGIN")
        db.executemany("DELETE FROM models WHERE id = ?", [(m[0],) for m in models])
        db.executemany("DELETE FROM providers WHERE id = ?", [(p[0],) for p in providers])
        db.executemany("DELETE FROM app_meta WHERE key = ?", [(k,) for k in settings])
        db.executemany("UPDATE models SET tag_ids = ? WHERE id = ?",
                       [(tag_ids, model_id) for model_id, tag_ids in retagged])
        db.execute("DELETE FROM tags WHERE id = ?", (STS_TAG,))
        db.execute("COMMIT")
    except Exception:
        db.execute("ROLLBACK")
        raise
    check = db.execute("PRAGMA integrity_check").fetchone()[0]
    db.close()
    if check != "ok":
        die(f"integrity check failed: {check}")
    removed = f"{len(providers)} providers, {len(models)} models and {len(settings)} settings"
    if tags or retagged:
        removed += ", and the STS tag"
    print(f"database: removed {removed}, integrity ok")
    refs = [p[2] for p in providers if p[2]]
    if refs:
        print("unused in the key store: " + ", ".join(refs))
    print("done.")


if __name__ == "__main__":
    main()
