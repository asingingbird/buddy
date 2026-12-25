#!/usr/bin/env bash
# Builds the user-guide site (website/) to build/website, or serves it with
# live reload while you edit.
#
#   tool/release/docs.sh build     strict build; fails on any broken link
#   tool/release/docs.sh serve     preview at http://127.0.0.1:8000/buddy/
#
# MkDocs is installed into a private virtualenv (build/docs-venv) from
# website/requirements.txt, so nothing touches your system Python.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
readonly HERE ROOT
readonly VENV="$ROOT/build/docs-venv"
readonly REQS="$ROOT/website/requirements.txt"
readonly CONFIG="$ROOT/website/mkdocs.yml"

mode="${1:-build}"

# Reinstall only when requirements.txt changed, so repeat runs are instant.
if [[ ! -x "$VENV/bin/mkdocs" || "$REQS" -nt "$VENV/.installed" ]]; then
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install --quiet --disable-pip-version-check -r "$REQS"
  touch "$VENV/.installed"
fi

case "$mode" in
  build)
    "$VENV/bin/mkdocs" build --strict -f "$CONFIG"
    echo "Built → $ROOT/build/website"
    ;;
  serve)
    exec "$VENV/bin/mkdocs" serve -f "$CONFIG"
    ;;
  *)
    echo "usage: docs.sh [build|serve]" >&2
    exit 2
    ;;
esac
