#!/bin/sh
# One time only, with the owner's yes: make Downlink's update signing key (Ed25519).
#   scripts/make-update-key.sh                                  login keychain, service downlink-update-signing-key
#   DOWNLINK_UPDATE_KEY_FILE=/path/outside/repo scripts/make-update-key.sh   a file instead (mode 600)
# Refuses if a key is already there. The private key never appears in a command line: it goes
# to `security -i` on stdin (printf is a shell builtin). Prints the public key to paste into
# Sources/DownlinkKit/AppUpdate/UpdateTrust.swift.
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
service="downlink-update-signing-key"
file="${DOWNLINK_UPDATE_KEY_FILE:-}"

if [ -n "$file" ]; then
  case "$file" in /*) ;; *) file="$(pwd)/$file" ;; esac
  case "$file" in "$root"/*) echo "make-update-key: keep the key file outside the repo" >&2; exit 1 ;; esac
  [ -e "$file" ] && { echo "make-update-key: $file already exists; not replacing a signing key" >&2; exit 1; }
elif security find-generic-password -s "$service" >/dev/null 2>&1; then
  echo "make-update-key: the keychain already has $service; not replacing a signing key" >&2
  exit 1
fi

swift build --package-path "$root" --product bundletool >&2
tool="$(swift build --package-path "$root" --show-bin-path)/bundletool"
keys="$("$tool" update-keygen)"
private="$(printf '%s\n' "$keys" | sed -n 1p)"
public="$(printf '%s\n' "$keys" | sed -n 2p)"
[ ${#private} -eq 64 ] && [ -n "$public" ] || { echo "make-update-key: bundletool gave no key" >&2; exit 1; }

if [ -n "$file" ]; then
  (umask 077 && printf '%s\n' "$private" > "$file")
  where="$file"
else
  printf 'add-generic-password -a downlink -s %s -l "Downlink update signing key" -w %s\n' "$service" "$private" | security -i
  where="your login keychain (service $service)"
fi
private=""
keys=""

echo "Stored the private key in $where."
echo
echo "Paste the public key into Sources/DownlinkKit/AppUpdate/UpdateTrust.swift:"
echo "    public static let publicKeys: [String] = [\"$public\"]"
echo
echo "Back the private key up in a password manager now. If it is lost, every installed copy"
echo "must be updated by hand once. To see it: security find-generic-password -s $service -w"
