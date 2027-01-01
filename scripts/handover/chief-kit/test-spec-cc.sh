#!/usr/bin/env bash
# Run: bash scripts/handover/chief-kit/test-spec-cc.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
SUT="$REPO/scripts/handover/spec-cc.sh"
OLD_SUT="$REPO/scripts/handover/chief-kit/spec-cc.sh"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2' got '$3')"; fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/spec-cc-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/sender.sh" <<'END'
#!/usr/bin/env bash
: > "$SENT_MARK"
END
chmod +x "$WORK/sender.sh"
printf '{"allowFrom":["4242"]}\n' > "$WORK/access.json"
export TELEGRAM_ACCESS_PATH="$WORK/access.json"
export MERGE_BLOCK_ALERT_CMD="$WORK/sender.sh"
export SENT_MARK="$WORK/sent"
export HIMMEL_TEST_FIXTURE=1
export BRIDGE_ROOT="$WORK/bridge"
LIST="$BRIDGE_ROOT/consoles/spec-day.tsv"
listed() { cut -f2,3 "$LIST"; }

SPEC="$WORK/spec.md"
printf 'intro\n# The lamp\tturns on\n\n# second heading\n' > "$SPEC"
SHA="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
PAGE="$WORK/page.html"
printf '<!doctype html><title>spec</title>\n' > "$PAGE"

before="$(date +%s)"
out="$(bash "$SUT" O-v1-0001 K-1 "$SPEC" "$SHA" "$PAGE" 2>&1)"; rc=$?
check "(a) a signature exits 0 and says nothing" "0:" "$rc:$out"
check "(a) it is listed with its first heading and its keys" "$(printf 'The lamp turns on\tK-1')" "$(listed)"
at="$(cut -f1 "$LIST")"
if [ "$at" -ge "$before" ] && [ "$at" -le "$(date +%s)" ]; then pass "(a) with the time it was signed"; else fail "(a) with the time it was signed (got '$at')"; fi
if [ -e "$SENT_MARK" ] || [ -d "$BRIDGE_ROOT/sessions" ]; then fail "(a) nothing is sent for one spec"; else pass "(a) nothing is sent for one spec"; fi

printf 'no heading here\n' > "$WORK/bare-spec.md"
bash "$SUT" O-v1-0002 "K-2,K-3" "$WORK/bare-spec.md" "$SHA" - >/dev/null 2>&1; rc=$?
check "(b) a spec without a heading is listed by its file name" "$(printf '0:bare-spec.md\tK-2,K-3')" "$rc:$(listed | tail -n 1)"
check "(b) and the first row stays" "2" "$(wc -l < "$LIST" | tr -d ' ')"

mkdir -p "$WORK/salus" && printf '# Quiet\n' > "$WORK/salus/q.md"
bash "$SUT" O-v1-0005 K-4 "$WORK/salus/q.md" "$SHA" - >/dev/null 2>&1
check "(f) a private path keeps its marker in the list" "$(printf 'Quiet [salus]\tK-4')" "$(listed | tail -n 1)"

BRIDGE_ROOT="" bash "$SUT" O-v1-0003 K-1 "$SPEC" "$SHA" - >/dev/null 2>&1; rc=$?
check "(c) a test fixture with no BRIDGE_ROOT is refused" "77" "$rc"

: > "$WORK/not-a-dir"
BRIDGE_ROOT="$WORK/not-a-dir" bash "$SUT" O-v1-0004 K-1 "$SPEC" "$SHA" - >/dev/null 2>&1; rc=$?
check "(d) a list that cannot be written exits 1" "1" "$rc"

bash "$SUT" O-v1-0006 K-1 "$SPEC" >/dev/null 2>&1; rc=$?
check "(e) too few arguments exit 2" "2" "$rc"

out="$(bash "$OLD_SUT" O-v1-0007 K-7 "$SPEC" "$SHA" - 2>&1)"; rc=$?
check "(g) old chief-kit path forwards spec listing" "$(printf '0:|The lamp turns on\tK-7')" "$rc:$out|$(listed | tail -n 1)"
mkdir -p "$WORK/fwd/chief-kit"
cp "$OLD_SUT" "$WORK/fwd/chief-kit/spec-cc.sh"
cat > "$WORK/fwd/spec-cc.sh" <<'EOS'
#!/usr/bin/env bash
printf 'SENTINEL:%s\n' "$*"
exit 42
EOS
chmod +x "$WORK/fwd/spec-cc.sh"
ln -s "$WORK/fwd/chief-kit" "$WORK/fwd-link"
fwd_out="$(bash "$WORK/fwd/chief-kit/spec-cc.sh" O-1 K-9 "a b" deadbeef - 2>&1)"; fwd_rc=$?
check "(h) old chief-kit path delegates to ../spec-cc.sh with exact args and exit code" "42|SENTINEL:O-1 K-9 a b deadbeef -" "$fwd_rc|$fwd_out"
sym_out="$(bash "$WORK/fwd-link/spec-cc.sh" O-2 K-10 "c d" cafebabe - 2>&1)"; sym_rc=$?
check "(i) old chief-kit path delegates safely through a symlinked directory" "42|SENTINEL:O-2 K-10 c d cafebabe -" "$sym_rc|$sym_out"

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; exit 0; fi
echo "$fails FAILED"; exit 1
