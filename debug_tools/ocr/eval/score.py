"""Scores OCR dumps against the evaluation set's truth (design §7).

    python3 score.py EVAL_DIR DUMP_DIR          accuracy and time per image
    python3 score.py --same DUMP_A DUMP_B        which images read differently

DUMP_DIR holds `<image>.lines.json` files from `bin/bench.dart --dump`. Each
truth line is scored by its best-matching recognized line as 1 - CER (clamped
at 0), so a line merged with its neighbour scores low; an image's score is the
mean over its truth lines, and groups are the names' first word.
"""
import json
import os
import re
import sys
import unicodedata


def norm(s):
    return re.sub(r'\s+', '', unicodedata.normalize('NFKC', s)).lower()


def edit_distance(a, b):
    prev = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        cur = [i]
        for j, cb in enumerate(b, 1):
            cur.append(min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (ca != cb)))
        prev = cur
    return prev[-1]


def accuracy(truth_lines, found):
    found = [norm(x) for x in found]
    total = 0.0
    for t in truth_lines:
        t = norm(t)
        total += max([max(0.0, 1 - edit_distance(t, f) / len(t)) for f in found] or [0.0])
    return total / len(truth_lines)


def load(dump, name):
    path = os.path.join(dump, f'{name}.lines.json')
    return json.load(open(path, encoding='utf-8')) if os.path.exists(path) else None


if sys.argv[1] == '--same':
    a, b = sys.argv[2], sys.argv[3]
    names = sorted(f[:-len('.lines.json')] for f in os.listdir(a) if f.endswith('.lines.json'))
    differ = [n for n in names if (load(a, n) or {}).get('lines') != (load(b, n) or {}).get('lines')]
    for n in differ:
        print('differs:', n)
    print(f'{len(names) - len(differ)} identical, {len(differ)} different')
    sys.exit(0)

eval_dir, dump = sys.argv[1], sys.argv[2]
truth = json.load(open(os.path.join(eval_dir, 'truth.json'), encoding='utf-8'))
groups = {}
for name, lines in truth.items():
    result = load(dump, name)
    if result is None:
        print(f'{name:32} missing')
        continue
    score = accuracy(lines, result['lines']) * 100
    groups.setdefault(name.split('_')[0], []).append(score)
    print(f'{name:32} {score:6.1f}%  {result["ms"]:6d} ms  {len(result["lines"]):3d} lines')
print()
for group, scores in groups.items():
    print(f'{group:12} {sum(scores) / len(scores):6.1f}%  ({len(scores)} images)')
