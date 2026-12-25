#!/usr/bin/env bash
set -euo pipefail
ceiling=2.39
check_version() {
  local version="$1"
  if dpkg --compare-versions "$version" gt "$ceiling"; then
    printf 'error: glibc %s exceeds supported ceiling %s\n' "$version" "$ceiling" >&2
    exit 1
  fi
}
if [[ "${1:-}" == --depends ]]; then
  if [[ "${2:-}" =~ libc6\ \(\>\=\ ([0-9.]+)\) ]]; then
    check_version "${BASH_REMATCH[1]}"
  else
    printf 'error: missing libc6 minimum dependency\n' >&2
    exit 1
  fi
else
  bundle="${1:?usage: check_glibc.sh <bundle-dir> | --depends <dependencies>}"
  [[ -d "$bundle" ]] || { printf 'error: missing bundle directory\n' >&2; exit 1; }
  for tool in find objdump dpkg mktemp; do
    command -v "$tool" >/dev/null || { printf 'error: missing %s\n' "$tool" >&2; exit 1; }
  done
  manifest=$(mktemp)
  trap 'rm -f "$manifest"' EXIT
  # A process substitution would hide find's exit status from set -e.
  find "$bundle" -type f -print0 > "$manifest"
  scanned=0
  while IFS= read -r -d '' binary; do
    [[ -r "$binary" ]] || { printf 'error: unreadable file %s\n' "$binary" >&2; exit 1; }
    magic=''
    IFS= read -r -N 4 magic < "$binary" || continue
    [[ "$magic" == $'\x7fELF' ]] || continue
    symbols=$(objdump -T "$binary") || {
      printf 'error: objdump failed for %s\n' "$binary" >&2
      exit 1
    }
    scanned=$((scanned + 1))
    while [[ "$symbols" =~ GLIBC_([0-9]+\.[0-9]+) ]]; do
      check_version "${BASH_REMATCH[1]}"
      symbols=${symbols#*"${BASH_REMATCH[0]}"}
    done
  done < "$manifest"
  (( scanned > 0 )) || { printf 'error: no ELF files scanned\n' >&2; exit 1; }
fi
printf 'glibc requirements are within %s\n' "$ceiling"
