#!/bin/sh
# verify-sha256.sh <file> <hex>: exit 0 only when the file's SHA-256 is <hex>.
set -eu
file="${1:-}"; want="${2:-}"
[ -n "$want" ] && [ -f "$file" ] || { echo "verify-sha256: usage: $0 <file> <sha256>" >&2; exit 2; }
got="$(/usr/bin/shasum -a 256 "$file" | /usr/bin/awk '{print $1}')"
want="$(printf '%s' "$want" | /usr/bin/tr 'A-F' 'a-f')"
if [ "$got" != "$want" ]; then
  echo "verify-sha256: $file: expected $want, got $got" >&2
  exit 1
fi
