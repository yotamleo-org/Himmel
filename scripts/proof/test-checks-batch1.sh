#!/usr/bin/env bash
# test-checks-batch1.sh — the check scripts committed under scripts/proof/checks: the file
# contract of each, one fixture run of each per outcome, and one pass through run.sh.
# Exit: 0 = all pass, 1 = a case failed.
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REAL="$(cd "$HERE/../.." && pwd)"
SRC="$HERE/checks"
FAILED=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1 (want '$2', got '$3')"; FAILED=$((FAILED + 1)); fi
}

# shellcheck source=../lib/git-clean.sh
. "$REAL/scripts/lib/git-clean.sh"
git_env_scrub
# shellcheck source=../lib/timeout-bin.sh
. "$REAL/scripts/lib/timeout-bin.sh"
[ -n "$_TIMEOUT_BIN" ] || { echo "SKIP no GNU timeout: the runner runs no check without one"; exit 0; }
command -v jq >/dev/null 2>&1 || { echo "SKIP no jq"; exit 0; }

W="$(mktemp -d -t proof-checks.XXXXXX)" || exit 1
W="$(cd "$W" && pwd -P)" || exit 1
trap 'rm -rf "$W"' EXIT
unset HANDOVER_DIR USER_SLUG HIMMEL_BUCKET_DIR HIMMEL_PROOF_STATE_DIR

shopt -s nullglob
FILES=("$SRC"/*/*.sh)
[ "${#FILES[@]}" -gt 0 ] || { echo "FAIL scripts/proof/checks holds a check"; exit 1; }

for f in "${FILES[@]}"; do
    name="$(basename "$(dirname "$f")")/$(basename "$f")"
    check "$name is named for a project and a number" 1 "$(printf '%s\n' "$name" | grep -c -E '^[a-z][a-z0-9]*/[0-9]+\.sh$')"
    check "$name opens with the env bash line" '#!/usr/bin/env bash' "$(sed -n 1p "$f")"
    check "$name has one expires day" 1 "$(grep -c -E '^# expires: [0-9]{4}-[0-9]{2}-[0-9]{2}$' "$f")"
    check "$name needs the station" 1 "$(grep -c -E '^# needs: station$' "$f")"
    check "$name parses" 0 "$(bash -n "$f" >/dev/null 2>&1; echo $?)"
    check "$name names no ticket key" 0 "$(grep -c -E '[A-Z][A-Z0-9]+-[0-9]+' "$f")"
    check "$name has no tmp literal" 0 "$(grep -c -F -- "$(printf '/%s' tmp)" "$f")"
    check "$name starts no Claude session" 0 "$(grep -c -E '(^|[^a-z])claude( |$)' "$f")"
done

one() { if [ -f "$SRC/himmel/$1.sh" ]; then printf '%s' "$SRC/himmel/$1.sh"; fi; }
key_of() { printf '%s-%s' "$(basename "$(dirname "$1")" | tr '[:lower:]' '[:upper:]')" "$(basename "$1" .sh)"; }
JQDIR="$(dirname "$(command -v jq)")"
PATHX="$JQDIR:/usr/bin:/bin"

run_check() {
    local f="$1" cwd="$2" home="$3" bucket="$4" path="$5" tmp
    tmp="$(mktemp -d "$W/run.XXXXXX")" || return 99
    (cd "$cwd" && env -i PATH="$path" HOME="$home" LANG=C TMPDIR="$tmp" PROOF_BUCKET="$bucket" \
        "$_TIMEOUT_BIN" -k 5 60 bash "$f" < /dev/null > "$W/out" 2>&1)
}
rc_of() { run_check "$@"; echo "$?"; }
out_has() { grep -c -F -- "$1" "$W/out"; }

F="$(one 11738)"
if [ -n "$F" ]; then
    FH="$W/h38"; FB="$W/b38"
    PATHB="$FH/.bun/bin:$PATHX"
    mkdir -p "$FH/.bun/bin" "$FB/specs"
    printf '#!/usr/bin/env bash\ncat "%s"\n' "$FH/rs.json" > "$FH/.bun/bin/bun"
    chmod +x "$FH/.bun/bin/bun"
    mkdir -p "$FB/specs/designs" "$FB/release/v0"
    printf 'signed design\n' > "$FB/specs/designs/DEMO-101-x.md"
    if command -v sha256sum >/dev/null 2>&1; then SHA38="$(sha256sum "$FB/specs/designs/DEMO-101-x.md" | cut -d ' ' -f 1)"; else SHA38="$(shasum -a 256 "$FB/specs/designs/DEMO-101-x.md" | cut -d ' ' -f 1)"; fi
    put_record() {
        printf '{"id":"O-1","kind":"spec","keys":["DEMO-101"],"spec_path":"%s","spec_sha256":"%s"}\n' "$FB/specs/designs/DEMO-101-x.md" "$1" > "$FB/release/v0/operator.jsonl"
    }
    put_status() {
        printf '{"keys":{"DEMO-101":{"key":"DEMO-101","next":"%s","why":"%s"},"DEMO-102":{"key":"DEMO-102","next":"closure","why":"spec round 6: closure; plan round 6: closure"}}}\n' "$1" "$2" > "$FH/rs.json"
    }
    put_record "$SHA38"
    put_status signed "signed by O-1: the spec on disk is the signed bytes; ledger: spec round 6: closure"
    check "round-status: a signed key reading signed, and an unsigned key at closure, pass" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHB")"
    check "round-status: the evidence counts the keys" 1 "$(out_has '2 keys, 1 at next=closure; 1 keys read signed')"
    put_status closure "spec round 6: closure; plan round 6: closure"
    check "round-status: a key whose signature record matches the disk but reads closure fails" 1 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHB")"
    check "round-status: the evidence names that key" 1 "$(out_has 'reads next=closure: DEMO-101')"
    put_record "0000"
    check "round-status: a record whose bytes no longer match the disk is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHB")"
    rm "$FB/release/v0/operator.jsonl"
    put_status signed "signed by O-1: the spec on disk is the signed bytes; ledger: spec round 6: closure"
    check "round-status: a signed key with no signature record on disk is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHB")"
    put_record "$SHA38"
    mkdir -p "$FH/nohash"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$FH/nohash/sha256sum"
    cp "$FH/nohash/sha256sum" "$FH/nohash/shasum"
    chmod +x "$FH/nohash/sha256sum" "$FH/nohash/shasum"
    check "round-status: a hash tool that fails is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$FH/nohash:$PATHB")"
    printf '{"keys":{}}\n' > "$FH/rs.json"
    check "round-status: no key at all is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHB")"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$FH/.bun/bin/bun"
    check "round-status: a failed call is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHB")"
    rm -rf "$FB/specs"
    check "round-status: no specs folder is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHB")"
fi

F="$(one 11922)"
if [ -n "$F" ]; then
    FH="$W/h22"; FB="$W/b22"
    ROOTD="$FH/himmel_tmp/claude-$(id -u)"
    mkdir -p "$FB"
    check "judge scratch: no root is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    mkdir -p "$ROOTD/j100"
    touch -t 202611010000 "$ROOTD/j100"
    check "judge scratch: only a dir older than the fix is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    mkdir -p "$ROOTD/other-dir"
    check "judge scratch: a dir not named for a pull request is not counted" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    mkdir -p "$ROOTD/j101a"
    check "judge scratch: a new judge dir passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    check "judge scratch: the evidence names the dir" 1 "$(out_has 'first dirs: j101a')"
fi

F="$(one 11774)"
if [ -n "$F" ]; then
    FH="$W/h74"; FB="$W/b74"
    mkdir -p "$FH" "$FB"
    WANT="$(grep -o -E '[0-9a-f]{40}' "$F" | head -n 1)"
    put_ledger() {
        {
            printf '{"op":"add","id":"o987","ts":"2026-11-28T15:44:13Z","epoch":1795880653,"chief":"t","kind":"proof","text":"one row","key":"TEST-1"}\n'
            [ -z "$1" ] || printf '{"op":"close","ref":"o987","ts":"2026-11-28T19:53:22Z","epoch":1795895602,"chief":"","key":"%s"}\n' "$1"
        } > "$FB/owed.jsonl"
    }
    put_ledger 8b4a6d2e
    check "owed view: a row closed on a made-up id is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_ledger ""
    check "owed view: an open row is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_ledger "$WANT"
    check "owed view: the row reading the sha passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_ledger "$(printf '%s' "$WANT" | cut -c1-9)"
    check "owed view: a nine-character start of the sha passes" 0 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    put_ledger "$(printf '%s' "$WANT" | cut -c1-6)"
    check "owed view: a start of six characters is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
    printf '{"op":"add","id":"o5","ts":"2026-11-28T15:44:13Z","epoch":1795880653,"chief":"t","kind":"proof","text":"other","key":"TEST-2"}\n' > "$FB/owed.jsonl"
    check "owed view: no row o987 is not yet" 2 "$(rc_of "$F" "$REAL" "$FH" "$FB" "$PATHX")"
fi

P="$W/primary"
KIT="$P/scripts/handover/chief-kit"
mkdir -p "$P/scripts/lib" "$KIT" "$P/scripts/proof/checks" "$W/jira"
cp "$REAL"/scripts/lib/*.sh "$REAL"/scripts/lib/*.tsv "$P/scripts/lib/"
cp "$HERE/run.sh" "$P/scripts/proof/run.sh"
cp -R "$SRC"/. "$P/scripts/proof/checks/"
cp "$REAL/scripts/handover/chief-kit/owe.sh" "$KIT/owe.sh"
cat > "$W/jira-stub" <<'SH'
#!/usr/bin/env bash
case "$1" in
    comments) cat "$JIRA_DIR/$2" 2>/dev/null; exit 0 ;;
    comment) printf '%s\n' "$3" >> "$JIRA_DIR/$2" ;;
    *) echo "unexpected $*" >> "$JIRA_DIR/unexpected" ;;
esac
SH
chmod +x "$W/jira-stub"
git init -q "$P"
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@t commit -q -m fixture
git -C "$P" update-ref refs/remotes/origin/main HEAD

K22="$(key_of "$(one 11922)")"
K00="$(key_of "$(one 11774)")"
EH="$W/home-e2e"
EB="$W/state/tester/primary"
mkdir -p "$EH/himmel_tmp/claude-$(id -u)/j200" "$EB"
bash "$KIT/owe.sh" add --bucket "$EB" --chief tester --kind proof --key "$K22" --text "$K22 live proof" > /dev/null
open_n() {
    bash "$KIT/owe.sh" list --bucket "$EB" --json | jq --arg k "$1" '[.[] | select(.key == $k)] | length'
}
(cd "$W" && HOME="$EH" HIMMEL_BUCKET_DIR="$EB" OWE_JIRA_CLI="$W/jira-stub" JIRA_DIR="$W/jira" OWE_NOW_EPOCH=1796126400 \
    bash "$P/scripts/proof/run.sh" > "$W/run-out" 2>&1)
check "run.sh exits 0 over the committed checks" 0 "$?"
check "run.sh closes the judge scratch row" 0 "$(open_n "$K22")"
check "run.sh reports one PASS line for it" 1 "$(grep -c -F "$K22 PASS" "$W/run-out")"
check "run.sh leaves the output of the check" 1 "$(find "$EH/.himmel/state/proof/runs" -name "$K22-*-PASS.log" | wc -l | tr -d ' ')"
check "run.sh runs no check for a key with no open row" 0 "$(grep -c -F "$K00" "$W/run-out")"

[ "$FAILED" -eq 0 ] || { echo "$FAILED case(s) failed"; exit 1; }
echo "all cases passed"
