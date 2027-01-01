#!/usr/bin/env bash
# Tests for scripts/handover/thread-doc.sh and its chief-kit forwarder: what it writes, what it refuses, and two writers at once.
#
# Usage: bash scripts/handover/chief-kit/test-thread-doc.sh
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/../thread-doc.sh"
TMP="$(mktemp -d "${TMPDIR:-$HOME}/thread-doc-test.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT
PASS=0
FAIL=0
ok() { echo "  PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "  FAIL: $1"; FAIL=$((FAIL+1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want '$2', got '$3')"; fi; }

export HOME="$TMP/home"
RECORDS="$HOME/.himmel/state/thread-docs"
mkdir -p "$HOME"
A="$TMP/my state.md" B="$TMP/other.md"
echo a > "$A"
echo b > "$B"
set_doc() { bash "$SCRIPT" set --thread "$1" --doc "$2" >/dev/null 2>"$TMP/err"; }

CHILD="thread:delegated-task:command%3Amcp%3Aab-1%3Adelegate-task%3Ae16c-t19"
set_doc "$CHILD" "$A"; eq "a delegated thread's id and a path with a space" 0 "$?"
eq "the record holds one line, the path" "$A" "$(cat "$RECORDS/$CHILD")"
eq "one line" 1 "$(wc -l < "$RECORDS/$CHILD" | tr -d ' ')"
set_doc "$CHILD" "$B"; eq "a second set" 0 "$?"
eq "the second set replaces the first" "$B" "$(cat "$RECORDS/$CHILD")"
long="$(printf '%0200d' 0)"
set_doc "$long" "$A"; eq "an id with 200 characters" 0 "$?"

refused() {
    local before after rc
    before="$(ls -A "$RECORDS"; cat "$RECORDS"/*)"
    bash "$SCRIPT" "${@:2}" >/dev/null 2>&1; rc=$?
    after="$(ls -A "$RECORDS"; cat "$RECORDS"/*)"
    if [ "$rc" -eq 2 ] && [ "$before" = "$after" ]; then ok "refused, nothing changed: $1"; else bad "$1 (rc=$rc)"; fi
}
set_doc thread:Demo-T5 "$A"; eq "an id with capitals" 0 "$?"
refused "an id that differs from it only in upper and lower case" set --thread thread:demo-t5 --doc "$B"
set_doc thread:Demo-T5 "$B"; eq "the same id again" 0 "$?"
refused "an id with 201 characters" set --thread "${long}0" --doc "$A"
refused "an id with a slash" set --thread a/b --doc "$A"
refused "an id that starts with a dot" set --thread ..x --doc "$A"
refused "an id with a space" set --thread 'a b' --doc "$A"
refused "an empty id" set --thread '' --doc "$A"
refused "no id" set --doc "$A"
refused "two ids" set --thread x --thread y --doc "$A"
refused "a relative path" set --thread x --doc other.md
refused "a line break in the path" set --thread x --doc "$A"$'\n'"$B"
refused "a file that is not there" set --thread x --doc "$TMP/none.md"
refused "a folder" set --thread x --doc "$TMP"
refused "no path" set --thread x
refused "a flag without its value" set --thread x --doc
refused "an unknown flag" set --thread x --doc "$A" --force yes
refused "another verb" clear --thread x --doc "$A"

torn=0
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 32 33 34 35 36 37 38 39 40 41 42 43 44 45 46 47 48 49 50; do
    set_doc both "$A" & first=$!
    bash "$SCRIPT" set --thread both --doc "$B" >/dev/null 2>&1 & second=$!
    wait "$first" || torn=$((torn+1))
    wait "$second" || torn=$((torn+1))
    case "$(cat "$RECORDS/both")" in "$A"|"$B") ;; *) torn=$((torn+1)) ;; esac
done
eq "two writers at once, 50 times: one whole line each time" 0 "$torn"
eq "no file is left over" 4 "$(find "$RECORDS" -type f | wc -l | tr -d ' ')"

OLD_SCRIPT="$HERE/thread-doc.sh"
bash "$OLD_SCRIPT" set --thread thread:via-old --doc "$A" >/dev/null 2>"$TMP/err"
eq "old chief-kit path sets a record" 0 "$?"
eq "old chief-kit path writes the path" "$A" "$(cat "$RECORDS/thread:via-old")"
bash "$OLD_SCRIPT" clear --thread thread:via-old --doc "$A" >/dev/null 2>&1
eq "old chief-kit path preserves refusal exit code" 2 "$?"

mkdir -p "$TMP/fw/chief-kit"
cp "$OLD_SCRIPT" "$TMP/fw/chief-kit/thread-doc.sh"
cat > "$TMP/fw/thread-doc.sh" <<'STUB'
#!/usr/bin/env bash
printf 'moved got:'; printf ' [%s]' "$@"; echo
exit 42
STUB
chmod +x "$TMP/fw/thread-doc.sh"
fw_out="$(bash "$TMP/fw/chief-kit/thread-doc.sh" set --thread fw-1 --doc "$A" 2>&1)"; fw_rc=$?
eq "old chief-kit path forwards exit code from ../thread-doc.sh" 42 "$fw_rc"
eq "old chief-kit path forwards exact arguments to ../thread-doc.sh" "moved got: [set] [--thread] [fw-1] [--doc] [$A]" "$fw_out"

echo
echo "test summary: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
