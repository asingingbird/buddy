#!/usr/bin/env bash
# Isolated two-process check; does not launch Buddy or touch its user data.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
read -r -a gio_flags <<< "$(pkg-config --cflags --libs gio-2.0)"
c++ -std=c++17 -Wall -Wextra -Werror \
  "$root/linux/runner/tests/incoming_file_argument_test.cc" \
  "${gio_flags[@]}" -o "$tmp/incoming-file-argument-test"
dbus-run-session -- "$tmp/incoming-file-argument-test"
c++ -std=c++17 -Wall -Wextra -Werror \
  "$root/linux/runner/tests/incoming_file_inbox_test.cc" \
  -o "$tmp/incoming-file-inbox-test"
"$tmp/incoming-file-inbox-test"
