#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
set -uo pipefail
umask 022

usage() {
  cat <<'EOF'
install-codex-floor.sh - write or compare himmel's Codex sandbox/approval/hooks
floor. Never runs sudo.

  install-codex-floor.sh --dest <dir>            write <dir>/requirements.toml
  install-codex-floor.sh --verify [--dest <dir>] does that file match the floor?
  --dest <dir>                                   default /etc/codex, the only path Codex reads

--verify compares content only; it does not probe what Codex enforces.
An existing requirements.toml that differs is never overwritten.
EOF
}

DEST=/etc/codex
MODE=install
while [ $# -gt 0 ]; do
  case "$1" in
    --verify)  MODE=verify ;;
    --dest)    [ $# -ge 2 ] || { echo "ERR: --dest needs a directory" >&2; exit 2; }; DEST="$2"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERR: unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || exit 1
SRC="$SCRIPT_DIR/codex-requirements.toml"
TARGET="$DEST/requirements.toml"
[ -r "$SRC" ] || { echo "ERR: policy source not found at $SRC" >&2; exit 1; }

if [ "$MODE" = verify ]; then
  [ -e "$TARGET" ] || { echo "FAIL: $TARGET is not installed" >&2; exit 1; }
  cmp -s "$SRC" "$TARGET" || { echo "FAIL: $TARGET differs from $SRC" >&2; exit 1; }
  echo "OK: $TARGET matches the policy (content only)"
  exit 0
fi

same_or_refuse() {
  cmp -s "$SRC" "$TARGET" || { echo "ERR: $TARGET exists and differs from $SRC - merge the two by hand; not overwriting." >&2; exit 1; }
  echo "UNCHANGED: $TARGET"
  exit 0
}
if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then same_or_refuse; fi
fail_write() {
  echo "ERR: cannot write $TARGET - for /etc/codex use the sudo command in scripts/codex/README.md" >&2
  exit 1
}
mkdir -p "$DEST" || fail_write
TMP="$(mktemp "$DEST/.requirements.toml.XXXXXX")" || fail_write
trap 'rm -f "$TMP"' EXIT
install -m 0644 "$SRC" "$TMP" || fail_write
if ! python3 -c 'import os,sys; os.link(sys.argv[1], sys.argv[2])' "$TMP" "$TARGET" 2>/dev/null; then
  if [ -e "$TARGET" ] || [ -L "$TARGET" ]; then same_or_refuse; fi
  fail_write
fi
echo "CHANGED: installed $TARGET"
echo "Restart any running Codex (and its app-server daemon) so it reloads the policy."
