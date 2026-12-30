#!/usr/bin/env bash
# Promise: required.sh exempts only docs, test, chore and e2e policy paths, its e2e verb derives every required journey from the registries and refuses any unread input, honours a valid opt-out, and accepts a comment as evidence only when a trusted author ends it with the head marker and the manifest digest line; the pilot driver fails at a base without required.sh and holds at a head with it.
# Layer: shell CLI over data-only fixture files, plus a fixture git repo that runs the real record.sh on the committed pilot driver without a sandbox.
# Nearest test: test-prove.sh covers re-recording a driver at a merge commit; nothing else exercises the evidence-required decision or the trusted-comment match.
# shellcheck disable=SC2015
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (requires GNU find/stat/date)" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }

REQ="$ROOT/scripts/evidence/required.sh"
PILOT=scripts/evidence/drivers/himmel/12408.sh
[ -f "$REQ" ] || { echo "FAIL - scripts/evidence/required.sh does not exist" >&2; exit 1; }
[ -f "$ROOT/$PILOT" ] || { echo "FAIL - $PILOT does not exist" >&2; exit 1; }

. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
SUITE="$(himmel_tmp_mkdir test-required)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'chmod -R u+rwX "$SUITE" 2>/dev/null; rm -rf "$SUITE"' EXIT
SUITE="$(cd "$SUITE" && pwd -P)"
export TMPDIR="$SUITE" HOME="$SUITE/home" EVIDENCE_RUN_DIR="$SUITE/run" EVIDENCE_STATE_DIR="$SUITE/state"
mkdir -p "$HOME/himmel_tmp" "$EVIDENCE_RUN_DIR" "$EVIDENCE_STATE_DIR" && mkdir -m 0700 "$HOME/himmel_tmp/evidence"
: > "$HOME/himmel_tmp/evidence/.sentinel"
touch -t 202001020304 "$HOME/himmel_tmp/evidence/.sentinel" "$HOME/himmel_tmp/evidence"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
: > "$SUITE/denylist"
printf 'canary-operator-name\ncanary-host\n' > "$SUITE/identity"
export HIMMEL_LEAK_DENYLIST="$SUITE/denylist" EVIDENCE_IDENTITY_EXTRA="$SUITE/identity"
case "$HOME$EVIDENCE_RUN_DIR$EVIDENCE_STATE_DIR" in *"$SUITE"*"$SUITE"*"$SUITE"*) pass "scratch roots sit under the disk scratch" ;; *) bad "scratch roots" ;; esac

new_real_runs() {
    local now=""
    [ -d "$tmp_home_dir" ] && now="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
    printf '%s\n' "$now" | grep -vxF -f <(printf '%s\n' "$baseline_runs" "") || true
}
sentinel_want="$(date -d '2020-01-02 03:04:00' +%s)" # gnu-ok: Linux-only suite
mtime() { stat -c %Y "$1"; } # gnu-ok: Linux-only suite

W="$SUITE/w"
mkdir -p "$W"
OUT="" RC=0
runq() { OUT="$("$@" 2>&1)"; RC=$?; }
decide() {
    local proof="$1" p
    shift
    printf '%s' "$proof" > "$W/proof"
    : > "$W/changed"
    for p in "$@"; do printf '%s\n' "$p" >> "$W/changed"; done
    runq bash "$REQ" decide --proof "$W/proof" --changed "$W/changed"
    printf '%s\t%s\n' "$RC" "$OUT" >> "$W/decide-capture"
}
want() { [ "$RC" -eq "$1" ] && [ "$OUT" = "$2" ] && pass "$3" || bad "$3 (rc=$RC out=$OUT)"; }
want_has() { [ "$RC" -eq "$1" ] && case "$OUT" in *"$2"*) true ;; *) false ;; esac && pass "$3" || bad "$3 (rc=$RC out=$OUT)"; }

EXEMPT='evidence: not required (exempt: docs/test/chore only)'
REQD='evidence: required'
NOPROOF=''

decide "$NOPROOF" docs/x.md README.md CONTRIBUTING.md CHANGELOG.md
want 0 "$EXEMPT" "(a) docs and root markdown only is exempt"
decide "$NOPROOF" scripts/x/test-y.sh a/b.test.ts scripts/x/fixtures/z
want 0 "$EXEMPT" "(b) test paths only are exempt"
decide "$NOPROOF" .github/dependabot.yml bun.lock
want 0 "$EXEMPT" "(c) chore paths only are exempt"

decide "$NOPROOF" scripts/x/y.sh
want 0 "$REQD" "(d) a behaviour path requires evidence"
H="$(printf 'a%.0s' $(seq 1 40))"
H2="$(printf 'b%.0s' $(seq 1 40))"
DIGEST="$(printf '0%.0s' $(seq 1 64))"
MARK="<!-- himmel:evidence-$H -->"
MAN="[manifest.json](m) sha256 \`$DIGEST\`"
URL=https://example.invalid/c/1
cj() { printf '[{"author_association":"%s","html_url":"%s","body":"%s"}]\n' "$1" "$URL" "$2" > "$W/comments.json"; }
match() { runq bash "$REQ" match --comments "$W/comments.json" --head "${1:-$H}"; }
FAILM="evidence: FAIL no trusted before/after evidence for head ${H:0:12}"
printf '[]\n' > "$W/comments.json"
match
want 1 "$FAILM" "(d) match with no comments fails"

decide "$NOPROOF" docs/x.md scripts/x/y.sh
want 0 "$REQD" "(e) one behaviour path among docs still requires evidence"

cj MEMBER "Evidence\\n$MAN\\n$MARK"
match
want 0 "evidence: ok $URL" "(f) a MEMBER comment ending in the marker with the manifest line is ok"
cj OWNER "Evidence\\n$MAN\\n$MARK\\n\\n"
match
want 0 "evidence: ok $URL" "(f) trailing blank lines after the marker are ignored"
cj COLLABORATOR "Evidence\\n$MAN\\n$MARK"
match
want 0 "evidence: ok $URL" "(f) a COLLABORATOR comment is ok"
printf '[{"author_association":"NONE","html_url":"https://example.invalid/c/0","body":"Evidence\\n%s\\n%s"},{"author_association":"MEMBER","html_url":"%s","body":"Evidence\\n%s\\n%s"}]\n' "$MAN" "$MARK" "$URL" "$MAN" "$MARK" > "$W/comments.json"
match
want 0 "evidence: ok $URL" "(f) an untrusted comment ahead of a trusted one does not block it"

cj NONE "Evidence\\n$MAN\\n$MARK"
match
want 1 "$FAILM" "(g) the same comment from author_association NONE fails"
cj CONTRIBUTOR "Evidence\\n$MAN\\n$MARK"
match
want 1 "$FAILM" "(g) a CONTRIBUTOR comment fails"

cj MEMBER "Evidence\\n$MARK"
match
want 1 "$FAILM" "(h) the marker without the manifest sha line fails"
cj MEMBER "Evidence\\n$MAN\\n<!-- himmel:evidence-$H2 -->"
match
want 1 "$FAILM" "(i) a marker for another head fails"
cj MEMBER "Evidence\\n$MARK\\n$MAN"
match
want 1 "$FAILM" "(j) the marker is not the last non-empty line, so it fails"
cj MEMBER "Evidence\\n$MAN\\n$MARK\\ntrailing text"
match
want 1 "$FAILM" "(j) text after the marker fails"

D=$'\xe2\x80\x94'
oo() { printf 'Evidence: none (class: %s; paths: %s) %s %s\n' "$1" "$2" "$D" "${3:-macOS-only keychain path}"; }
decide "$(oo macos scripts/x/y.sh)" scripts/x/y.sh
want 0 'evidence: not required (opt-out: macOS-only keychain path)' "(k) a scoped opt-out is not required"
decide $'## Proof\nEvidence: none (class: browser-tui; paths: scripts/x/) - a browser-only change here\n' scripts/x/y.sh
want 0 'evidence: not required (opt-out: a browser-only change here)' "(k) an ASCII hyphen separator and a directory scope are accepted"
for c in comment-only vm macos nested-bwrap live-api browser-tui host-tool; do
    decide "$(oo "$c" scripts/x/y.sh)" scripts/x/y.sh
    want 0 'evidence: not required (opt-out: macOS-only keychain path)' "(k) class $c covers its scoped path"
done
decide "$(oo test-only scripts/x/testlib-y.sh)" scripts/x/testlib-y.sh
want 0 'evidence: not required (opt-out: macOS-only keychain path)' "(k) class test-only covers a test helper"
decide "$(oo docs-only AGENTS.md)" AGENTS.md
want 0 'evidence: not required (opt-out: macOS-only keychain path)' "(k) class docs-only covers scoped Markdown"
decide $'Evidence: none \xe2\x80\x94 test-only change, suite output in the PR\n' scripts/x/test-y.sh docs/x.md
want 0 "$EXEMPT" "(k) an unscoped opt-out on a test-only PR still passes, credited to the path exemption"
decide "$(oo macos 'app/(settings)/page.tsx')" 'app/(settings)/page.tsx'
want 0 'evidence: not required (opt-out: macOS-only keychain path)' "(k) a scoped path may hold parentheses"

decide $'Evidence: none \xe2\x80\x94 unit tests are full proof\n' scripts/x/y.sh
want_has 0 "$REQD" "(s) a unit-tests-only opt-out is refused"
want_has 0 "opt-out refused: no class and paths scope" "(s) and the refusal says why"
decide "$(oo unit-tests scripts/x/y.sh 'unit tests are full proof')" scripts/x/y.sh
want_has 0 "opt-out refused: unknown class unit-tests" "(s) unit-tests is not a class"
for c in docs-only test-only; do
    decide "$(oo "$c" scripts/x/y.sh)" scripts/x/y.sh
    want_has 0 "$REQD" "(s) class $c cannot cover a behaviour script"
done
decide "$(oo macos ' ')" scripts/x/y.sh
want_has 0 "opt-out refused: the paths list is empty" "(s) an empty scope is refused"

decide $'Evidence: none \xe2\x80\x94 slice 1 is a macOS keychain path\n' scripts/later/z.sh
want_has 0 "$REQD" "(t) a stale unscoped slice-1 opt-out does not exempt a later slice"
decide "$(oo macos scripts/x/y.sh)" scripts/later/z.sh
want_has 0 "opt-out refused: no scope covers scripts/later/z.sh" "(t) a scoped slice-1 opt-out does not exempt other paths"
decide "$(oo macos scripts/x/y.sh)" scripts/x/y.sh scripts/later/z.sh
want_has 0 "$REQD" "(t) one uncovered path requires evidence"
decide "$(oo macos scripts/x)" scripts/x/y.sh
want_has 0 "$REQD" "(t) a directory scope needs its trailing slash"
decide "$(oo macos scripts/x/y.sh)"$'\n'"$(oo vm scripts/later/ 'needs a test VM here')" scripts/x/y.sh scripts/later/z.sh
want 0 'evidence: not required (opt-out: macOS-only keychain path; needs a test VM here)' "(t) the scopes of two lines add up and both reasons show"
decide $'Evidence: none \xe2\x80\x94 unit tests are full proof\n'"$(oo macos scripts/x/y.sh)" scripts/later/z.sh
want_has 0 "no class and paths scope" "(t) the unscoped line is named"
want_has 0 "no scope covers scripts/later/z.sh" "(t) and so is the uncovered path"
decide "$(oo macos scripts/x/y.sh)"$'\nEvidence: none\n' scripts/x/y.sh
want_has 2 "" "(t) a later line with no reason exits 2"

decide $'Evidence: none\n' scripts/x/y.sh
want_has 2 "" "(l) Evidence: none with no reason exits 2"
decide $'Evidence: none \xe2\x80\x94 short\n' scripts/x/y.sh
want_has 2 "" "(l) Evidence: none with a short reason exits 2"

decide $'Evidence: before-after\n' docs/x.md
want 0 "$REQD" "(m) Evidence: before-after requires evidence for a docs-only change"

decide $'Evidence: before-after\nEvidence: none \xe2\x80\x94 macOS-only keychain path\n' scripts/x/y.sh
want_has 2 "conflicting Evidence lines" "(n) both Evidence lines exit 2"

decide "$NOPROOF"
want_has 2 "" "(o) an empty --changed exits 2"
printf '\n  \n' > "$W/changed"
runq bash "$REQ" decide --proof "$W/proof" --changed "$W/changed"
want_has 2 "" "(o) a blank-only --changed exits 2"

printf 'not json' > "$W/comments.json"
match
want_has 2 "" "(p) invalid comments JSON exits 2"
printf '{"a":1}\n' > "$W/comments.json"
match
want_has 2 "" "(p) comments JSON that is not an array exits 2"
runq bash "$REQ" match --comments "$W/missing.json" --head "$H"
want_has 2 "" "(p) a missing comments file exits 2"

runq bash "$REQ" runtime scripts/README.md CLAUDE.md docs/a.md .github/x.yml scripts/evidence/drivers/himmel/1.sh scripts/x/run.sh scripts/x/test-run.sh notes.txt marketplace/plugins/p/skills/s/SKILL.md
want 0 "$(printf 'CLAUDE.md\nscripts/x/run.sh\nmarketplace/plugins/p/skills/s/SKILL.md')" "(R-v12) runtime prints steering files and code, never docs, .github, drivers or tests"
runq bash "$REQ" runtime
want 0 "" "(R-v12) runtime with no path prints nothing"
BIGPATHS="$(for i in $(seq 1 3000); do printf 'scripts/x/%0100d.sh\n' "$i"; done)"
# shellcheck disable=SC2086
BIGOUT="$(bash "$REQ" runtime $BIGPATHS | { sleep 1; wc -l; })"
[ "$(printf '%s' "$BIGOUT" | tr -d ' ')" = 3000 ] && pass "(R-v12) runtime drains a large path list through a slow pipe" || bad "(R-v12) runtime truncated a large path list: $BIGOUT"

runq bash "$REQ" frobnicate
want_has 2 "usage" "an unknown verb exits 2"
runq bash "$REQ" match --comments "$W/comments.json" --head not-a-sha
want_has 2 "" "a malformed --head exits 2"

q_ok=1
for p in AGENTS.md CLAUDE.md sub/GEMINI.md docs/AGENTS.md .agents/x.md .claude/rules/x.md .codex/x.md \
    marketplace/plugins/p/skills/s/SKILL.md marketplace/plugins/p/README.md scripts/hooks/initiative-runbook.md \
    scripts/eval/lane-quality/tasks/t/prompt.md; do
    decide "$NOPROOF" "$p"
    [ "$RC" -eq 0 ] && [ "$OUT" = "$REQD" ] || { q_ok=0; bad "(q) $p alone is required (rc=$RC out=$OUT)"; }
done
[ "$q_ok" -eq 1 ] && pass "(q) steering markdown and instruction files are each required"
decide "$NOPROOF" docs/CLAUDE-notes.md
want 0 "$EXEMPT" "(q) docs/CLAUDE-notes.md is exempt"

[ "$(sha256sum < "$W/decide-capture" | cut -d' ' -f1)" = 7fce8fe09cbbe40becc3c752e0218eeee64dbf8740131490615c56e3e340b19b ] \
    && pass "(I5) decide-bytes: every earlier decide case answers as it did at the base" || bad "(I5) decide-bytes drifted"

decide "$NOPROOF" scripts/evidence/drivers/himmel/11679.sh
want 0 "$EXEMPT" "driver-exempt: a change to an evidence driver alone is exempt"
decide "$NOPROOF" scripts/evidence/drivers/himmel/11679.sh scripts/x/y.sh
want 0 "$REQD" "driver-exempt: a driver with ordinary code is required"

for p in scripts/verify/e2e-proofs.tsv scripts/verify/e2e-active; do
    decide "$NOPROOF" "$p"
    want 0 "$EXEMPT" "policy-exempt: $p alone is exempt"
    decide "$NOPROOF" "$p" scripts/x/y.sh
    want 0 "$REQD" "policy-exempt: $p with ordinary code is required"
    decide "$(oo browser-tui scripts/x/y.sh)" "$p" scripts/x/y.sh
    want 0 'evidence: not required (opt-out: macOS-only keychain path)' "policy-exempt: $p with a scoped opt-out"
    decide $'Evidence: before-after\n' "$p"
    want 0 "$REQD" "policy-exempt: $p under before-after stays required"
    runq bash "$REQ" runtime "$p" scripts/x/y.sh
    want 0 scripts/x/y.sh "policy-exempt: runtime drops $p"
done

TAB=$'\t'
F="$W/e2e"
mkdir -p "$F"
SPEC=scripts/config-ui/tests/e2e/fleet.e2e.ts
brow() { printf '%s\tbrowser\t%s::%s\t%s\n' "$1" "$SPEC" "$2" "$3"; }
vrow() { printf '%s\tvm\t{"harness":"%s","argv":["%s"],"asserts":["boots"]}\t%s\n' "$1" "$2" "$2" "$3"; }
UI=scripts/config-ui/x.ts
VMP=scripts/vm/x.sh
HARNESS=scripts/verify/h.sh
TITLE='fix(ui): x'
reset() {
    { printf '# comment\n'; brow board 'board drags' '^scripts/config-ui/'; vrow boot "$HARNESS" '^scripts/vm/'; } > "$F/main"
    cp "$F/main" "$F/head"
    printf 'browser\n' > "$F/active"
    printf 'E2E: browser board\n' > "$F/proof"
    printf '%s\n' "$UI" > "$F/changed"
    TITLE='fix(ui): x'
}
changed() { printf '%s\n' "$@" > "$F/changed"; }
proof() { printf '%s\n' "$@" > "$F/proof"; }
ev() {
    runq bash "${EVREQ:-$REQ}" e2e --proof "$F/proof" --changed "$F/changed" --title "$TITLE" \
        --main-registry "$F/main" --head-registry "$F/head" --active "$F/active" "$@"
}
last_line() { printf '%s\n' "$OUT" | tail -n 1; }
want_last() { [ "$RC" -eq "$1" ] && [ "$(last_line)" = "$2" ] && pass "$3" || bad "$3 (rc=$RC out=$OUT)"; }
has_line() { printf '%s\n' "$OUT" | grep -qxF -- "$1"; } # pipefail-ok: short output
line() { has_line "$1" && pass "$2" || bad "$2 (no line '$1' in: $OUT)"; }
noline() { has_line "$1" && bad "$2 (line '$1' present)" || pass "$2"; }
OK='e2e: required'
NONE='e2e: not required (no active-kind path)'

reset; ev
want_last 0 "$OK" "e2e-control: a named covering row passes"
line "path browser $UI" "e2e-control: the path row"
line "require browser board $SPEC::board drags" "e2e-control: the require row"
reset; proof 'no journey line'; ev
want_last 0 "$OK" "e2e-browser-unnamed: a config UI path with no E2E: line passes"
line "require browser board $SPEC::board drags" "e2e-browser-unnamed: and still requires its journey"
proof 'E2E: browser nosuch'; ev
want_last 1 "e2e: FAIL unknown browser journey nosuch" "e2e-browser-unnamed: an unknown id is refused"

reset
changed scripts/machine-setup/macos.sh launchd/a.plist "$HARNESS" "$UI" "$VMP" scripts/x/y.sh .github/w.yml scripts/config-ui/README.md
ev
for row in "darwin scripts/machine-setup/macos.sh" "darwin launchd/a.plist" "ordinary $HARNESS" "browser $UI" "vm $VMP" \
    "ordinary scripts/x/y.sh" "ordinary .github/w.yml" "browser scripts/config-ui/README.md"; do
    line "path $row" "e2e-kinds: $row"
done
reset; vrow boot "$VMP" '^scripts/vm/' > "$F/main"; changed "$VMP"; proof x; ev
line "path ordinary $VMP" "e2e-kinds: a main vm harness path is ordinary, ahead of vm"
reset; changed scripts/config-ui/README.md scripts/config-ui/tests/e2e/a.e2e.ts; proof x; ev
want_last 0 "$NONE" "e2e-kinds: non-runtime config UI paths owe no journey"

fleet() { brow fleet 'fleet opens' '^scripts/config-ui/fleet'; }
reset; fleet >> "$F/main"; fleet >> "$F/head"; changed scripts/config-ui/fleet.ts; ev
want_last 0 "$OK" "e2e-required: only one of two named"
line "require browser fleet $SPEC::fleet opens" "e2e-required: the unnamed one is still required"
proof 'E2E: browser board, fleet'; ev
want_last 0 "$OK" "e2e-required: both named"
proof 'E2E: browser board' 'E2E: browser fleet'; ev
want_last 0 "$OK" "e2e-required: two E2E: lines add up"
reset; brow board 'board drags' '^scripts/config-ui/board' > "$F/main"; ev
want_last 1 "e2e: FAIL no registered browser journey covers $UI" "e2e-required: an uncovered path, the registry changed with paths.tsv fixed"
reset; brow board 'board drags' '^scripts/config-ui/none' > "$F/head"; proof x; ev
line "require browser board $SPEC::board drags" "e2e-required: a head edit cannot narrow a main row"

BOTH='^scripts/config-ui/|^scripts/vm/'
grep -qE -- "$BOTH" <<<"$UI" && grep -qE -- "$BOTH" <<<"$VMP" \
    && pass "e2e-crosskind: the ERE matches both kinds" || bad "e2e-crosskind: ERE"
reset; brow board 'board drags' "$BOTH" > "$F/main"; : > "$F/head"; printf 'browser\nvm\n' > "$F/active"; changed "$UI" "$VMP"; ev
want_last 1 "e2e: FAIL no registered vm journey covers $VMP" "e2e-crosskind: a browser row never serves a VM path"
line "require browser board $SPEC::board drags" "e2e-crosskind: it is still required for the UI path"
changed "$VMP"; proof x; ev
want_last 1 "e2e: FAIL no registered vm journey covers $VMP" "e2e-crosskind: VM path alone is a gap"
noline "require browser board $SPEC::board drags" "e2e-crosskind: and the browser row is absent"
reset; vrow boot "$HARNESS" "$BOTH" > "$F/main"; : > "$F/head"; printf 'browser\nvm\n' > "$F/active"; proof x; ev
want_last 1 "e2e: FAIL no registered browser journey covers $UI" "e2e-crosskind: a VM row never serves a UI path"
changed "$VMP"; proof 'E2E: vm boot'; ev
want_last 0 "$OK" "e2e-crosskind: the VM row serves its own kind"
proof x; ev
want_last 1 "e2e: FAIL required journey boot not named" "e2e-vm-missing: a vm journey nobody named fails"

rows_bad() {
    local label="$1" want_rc="$2" want="$3"
    ev
    if [ "$want_rc" = 2 ]; then
        [ "$RC" -eq 2 ] && case "$OUT" in *"unread $want"*) true ;; *) false ;; esac && ! grep -q '^e2e: ' <<<"$OUT" \
            && pass "$label" || bad "$label (rc=$RC out=$OUT)"
    else
        want_last 1 "$want" "$label"
    fi
}
for case_row in "Bad_Id${TAB}browser${TAB}$SPEC::t${TAB}^scripts/config-ui/" \
    "a${TAB}browser${TAB}scripts/x.ts::t${TAB}^scripts/config-ui/" \
    "a${TAB}browser${TAB}$SPEC${TAB}^scripts/config-ui/" \
    "a${TAB}browser${TAB}$SPEC::t${TAB}^scripts/" \
    "a${TAB}browser${TAB}$SPEC::t${TAB}^scripts/config-ui/(" \
    "a${TAB}site${TAB}$SPEC::t${TAB}^scripts/config-ui/" \
    "a${TAB}vm${TAB}{\"harness\":\"h.sh\",\"argv\":[\"other.sh\"],\"asserts\":[\"a\"]}${TAB}^scripts/vm/" \
    "a${TAB}vm${TAB}{\"harness\":\"h.sh\",\"argv\":[\"h.sh\"],\"asserts\":[]}${TAB}^scripts/vm/" \
    "a${TAB}vm${TAB}not-json${TAB}^scripts/vm/" \
    "a${TAB}browser${TAB}$SPEC::t"; do
    reset; printf '%s\n' "$case_row" >> "$F/head"
    rows_bad "e2e-rows: malformed head row exits 2: $case_row" 2 head-registry
    reset; printf '%s\n' "$case_row" >> "$F/main"
    rows_bad "e2e-rows: malformed main row exits 2: $case_row" 2 main-registry
done
reset; vrow extra "$HARNESS.x" '^scripts/vm/' >> "$F/head"; ev
want_last 0 "$OK" "e2e-rows: a head-only vm row is ignored"
proof 'E2E: browser board' 'E2E: vm extra'; ev
want_last 1 "e2e: FAIL unknown vm journey extra" "e2e-rows: naming a head-only vm row fails"
reset; brow board 'other' '^scripts/config-ui/' >> "$F/main"; rows_bad "e2e-rows: repeated id" 1 "e2e: FAIL duplicate board"
reset; brow two 'board drags' '^scripts/config-ui/' >> "$F/main"; rows_bad "e2e-rows: repeated target" 1 "e2e: FAIL duplicate $SPEC::board drags"

reset; ev
want_last 0 "$OK" "e2e-unread: control"
for input in proof changed main-registry head-registry active; do
    reset
    case "$input" in main-registry) f="main" ;; head-registry) f="head" ;; *) f="$input" ;; esac
    rm -f "$F/$f"
    rows_bad "e2e-unread: $input" 2 "$input"
done
mkdir -p "$F/tree/scripts/evidence" "$F/tree/scripts/verify"
cp "$REQ" "$F/tree/scripts/evidence/required.sh"
cp "$ROOT/scripts/verify/paths.tsv" "$F/tree/scripts/verify/paths.tsv"
EVREQ="$F/tree/scripts/evidence/required.sh"
reset; ev
want_last 0 "$OK" "e2e-unread: paths.tsv control"
rm -f "$F/tree/scripts/verify/paths.tsv"
rows_bad "e2e-unread: paths.tsv" 2 paths.tsv
EVREQ=""
reset; printf 'site\n' > "$F/active"; rows_bad "e2e-unread: an unknown active line" 2 active
reset; : > "$F/changed"; rows_bad "e2e-unread: an empty change list" 2 changed

reset; : > "$F/active"; changed "$UI" "$VMP"; proof x; ev
want_last 0 "$NONE" "e2e-inactive: nothing is owed"
line "path browser $UI" "e2e-inactive: paths still print"
line "path vm $VMP" "e2e-inactive: vm path prints"

new_row() { brow fresh 'fresh journey' "${1:-^scripts/config-ui/}" >> "$F/head"; }
for t in 'feat: x' 'feat(ui): x' 'feat!: x' 'feat(ui)!: x'; do
    reset; TITLE="$t"; ev
    want_last 1 "e2e: FAIL a feat must register a new journey" "e2e-feat: '$t' with no added row"
done
reset; TITLE='feat: x'; brow fresh 'board drags' '^scripts/config-ui/' >> "$F/head"; proof 'E2E: browser board, fresh'; ev
want_last 1 "e2e: FAIL duplicate $SPEC::board drags" "e2e-feat: an added row aliasing a main target"
reset; TITLE='feat: x'; new_row '^scripts/config-ui/other'; ev
want_last 1 "e2e: FAIL a feat must register a new journey" "e2e-feat: an added row covering another path"
reset; TITLE='feat: x'; new_row; ev
want_last 0 "$OK" "e2e-feat: an added row need not be named"
line "require browser fresh $SPEC::fresh journey" "e2e-feat: the added row is required"
proof 'E2E: browser board, fresh'; ev
want_last 0 "$OK" "e2e-feat: an added, distinct, named covering row passes"
reset; ev
want_last 0 "$OK" "e2e-feat: fix control"

reset; : > "$F/proof"; ev --keyless
want_last 0 "$OK" "e2e-keyless: naming is waived and rows are still required"
line "require browser board $SPEC::board drags" "e2e-keyless: the require row"
reset; ev --keyless
want_has 2 "unread proof" "e2e-keyless: a non-empty proof exits 2"
reset; : > "$F/proof"; printf 'vm\n' > "$F/active"; changed "$VMP"; ev --keyless
want_last 1 "e2e: FAIL a vm change needs a ticket" "e2e-keyless: an active VM path"

for bad_line in 'E2E:' 'E2E: none' 'E2E: browser' 'E2E: site board' 'E2E: browser nope' 'E2E: vm board' 'E2E: browser board,' 'E2E:browser board'; do
    reset; changed scripts/x/y.sh; proof "$bad_line"; ev
    [ "$RC" -eq 1 ] && case "$(last_line)" in 'e2e: FAIL '*) true ;; *) false ;; esac && pass "e2e-grammar: '$bad_line' fails" || bad "e2e-grammar: '$bad_line' (rc=$RC out=$OUT)"
done
reset; changed scripts/x/y.sh; ev
want_last 0 "$NONE" "e2e-grammar: a known id on an ordinary path passes"

proof 'E2E: browser board, fleet' 'text' 'E2E: vm boot'
runq bash "$REQ" e2e --declared "$F/proof"
want 0 $'board\nfleet\nboot' "declared: ids from every E2E: line"
runq bash "$REQ" e2e --declared "$F/missing"
want_has 2 "unread proof" "declared: a missing file exits 2"
runq bash "$REQ" e2e --proof "$F/proof" --changed "$F/changed"
want_has 2 "usage" "e2e: a missing flag exits 2"

FX7="$F/openrouter"
mkdir -p "$FX7/scripts/evidence" "$FX7/scripts/verify" "$FX7/scripts/lib"
cp "$REQ" "$FX7/scripts/evidence/required.sh"
cp "$ROOT/scripts/verify/paths.tsv" "$FX7/scripts/verify/paths.tsv"
for w in scripts/lib/himmel-secrets scripts/verify/openrouter-slim-runner.sh; do
    printf '#!/usr/bin/env bash\necho "%s $*" >> "%s"\nexit 1\n' "$w" "$FX7/log" > "$FX7/$w"
    chmod +x "$FX7/$w"
done
(
    export HIMMEL_SLIM_SECRETS_BIN="$FX7/scripts/lib/himmel-secrets"
    bash "$ROOT/scripts/verify/openrouter-slim-runner.sh" --host-proxy --port-file "$FX7/port" --billed >/dev/null 2>&1
)
bash "$FX7/scripts/verify/openrouter-slim-runner.sh" >/dev/null 2>&1
[ "$(grep -c . "$FX7/log")" = 2 ] && pass "e2e-openrouter: both tripwires fire when called" || bad "e2e-openrouter: tripwire controls ($(cat "$FX7/log" 2>/dev/null))"
: > "$FX7/log"
EVREQ="$FX7/scripts/evidence/required.sh"
reset; ev
want_last 0 "$OK" "e2e-openrouter: the verb runs in the tripwire tree"
EVREQ=""
[ ! -s "$FX7/log" ] && pass "e2e-openrouter: e2e calls neither the runner nor the key lookup" || bad "e2e-openrouter: $(cat "$FX7/log")"

if [ "$(uname -s)" = Linux ]; then
    OUT=$(CASES=e2e-openrouter bash "$ROOT/scripts/handover/chief-kit/test-ready-check-25e.sh" 2>&1) && pass "e2e-openrouter: a 25e fixture run leaves the tripwires quiet" || bad "e2e-openrouter: 25e fixture run ($OUT)"
fi

[ "$(cat "$ROOT/scripts/verify/e2e-active" 2>/dev/null)" = browser ] && pass "e2e-active: the committed file activates browser and nothing else" || bad "e2e-active: the committed file is not exactly browser"

if [ "$(node "$ROOT/scripts/evidence/secret-scan.mjs" --driver "$ROOT/$PILOT" 2>&1; echo "rc=$?")" = "rc=0" ]; then
    pass "(r1) the pilot driver passes the production static check with no output"
else
    bad "(r1) the pilot driver static check"
fi
T1="$SUITE/t1"
T2="$SUITE/t2"
mkdir -p "$T1" "$T2/scripts/evidence"
cp "$REQ" "$T2/scripts/evidence/required.sh"
OUT="$(cd "$T1" && bash "$ROOT/$PILOT" 2>&1)"; RC=$?
last="$(printf '%s\n' "$OUT" | awk 'NF { l = $0 } END { print l }')"
[ "$RC" -eq 1 ] && [ "$last" = "EVIDENCE-CLAIM fails: scripts/evidence/required.sh is absent at this commit" ] && pass "(r1) the driver fails in a tree without required.sh" || bad "(r1) absent tree (rc=$RC last=$last)"
OUT="$(cd "$T2" && bash "$ROOT/$PILOT" 2>&1)"; RC=$?
last="$(printf '%s\n' "$OUT" | awk 'NF { l = $0 } END { print l }')"
[ "$RC" -eq 0 ] && [ "$last" = "EVIDENCE-CLAIM holds" ] && pass "(r1) the driver holds in a tree with required.sh" || bad "(r1) present tree (rc=$RC out=$OUT)"

script_help="$({ /usr/bin/script --help || /bin/script --help; } 2>&1)"
case "$script_help" in
    *log-timing*)
        if command -v gitleaks >/dev/null 2>&1; then
            SLUG=fixture-org/fixture-repo
            FX="$SUITE/fx"
            fg() { git -C "$FX" -c user.name=t -c user.email=t@t.invalid "$@"; }
            TFILES="scripts/evidence/record.sh scripts/evidence/render.mjs scripts/evidence/secret-scan.mjs scripts/evidence/gate.sh scripts/evidence/compose.mjs
scripts/evidence/publish.sh scripts/evidence/prove.sh scripts/handover/chief-kit/redact.mjs scripts/handover/chief-kit/bucket-gitleaks.sh
scripts/guardrails/leak-classes.sh scripts/lib/session-lane.sh scripts/lib/himmel-tmp.sh .gitleaks.toml"
            mkdir -p "$FX"
            git -C "$FX" init -q -b main
            for p in $TFILES; do
                [ -f "$ROOT/$p" ] || continue
                mkdir -p "$FX/$(dirname "$p")"; cp "$ROOT/$p" "$FX/$p"
            done
            fg add -A && fg commit -q -m base
            BASE40="$(fg rev-parse HEAD)"
            mkdir -p "$FX/scripts/evidence/drivers/test"
            cp "$REQ" "$FX/scripts/evidence/required.sh"
            cp "$ROOT/$PILOT" "$FX/scripts/evidence/drivers/test/1.sh"
            fg add -A && fg commit -q -m head
            HEAD40="$(fg rev-parse HEAD)"
            mkdir -p "$SUITE/gh"
            rec() {
                runq bash "$FX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side "$1" --ref "$2" --driver-ref "$HEAD40" --pr 1 \
                    --slug "$SLUG" --out "$SUITE/o.$1" --no-sandbox --no-media --pin-ref HEAD --test-gh "$SUITE/gh"
            }
            sidefield() { node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); const v = s[process.argv[2]]; process.stdout.write(String(v));' "$SUITE/o.$1/side.json" "$2"; }
            rec before "$BASE40"
            if [ "$RC" -eq 0 ] && [ -f "$SUITE/o.before/side.json" ]; then
                [ "$(sidefield before exit)" = 1 ] && [ "$(sidefield before claim)" = "fails: scripts/evidence/required.sh is absent at this commit" ] \
                    && [ "$(sidefield before test)" = true ] && pass "(r2) the Before side records exit 1 and the absence claim" || bad "(r2) before side fields"
                node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(/^[0-9a-f]{64}$/.test(s.text_hashes["final.txt"]) && Object.keys(s.text_hashes.frames).length > 0 ? 0 : 1);' "$SUITE/o.before/side.json" \
                    && pass "(r2) the Before side records text hashes" || bad "(r2) before text_hashes"
            else
                bad "(r2) record.sh before (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
            fi
            rec after "$HEAD40"
            if [ "$RC" -eq 0 ] && [ -f "$SUITE/o.after/side.json" ]; then
                [ "$(sidefield after exit)" = 0 ] && [ "$(sidefield after claim)" = holds ] \
                    && pass "(r2) the After side records exit 0 and the holds claim" || bad "(r2) after side fields"
                node -e 'const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); process.exit(/^[0-9a-f]{64}$/.test(s.text_hashes["final.txt"]) && Object.keys(s.text_hashes.frames).length > 0 ? 0 : 1);' "$SUITE/o.after/side.json" \
                    && pass "(r2) the After side records text hashes" || bad "(r2) after text_hashes"
            else
                bad "(r2) record.sh after (rc=$RC; $(printf '%s' "$OUT" | head -3 | tr '\n' '|'))"
            fi
        else
            skip "scanner-tool-missing (row r2)"
        fi
        ;;
    *) skip "capture-tool-missing (row r2)" ;;
esac

[ "$(mtime "$HOME/himmel_tmp/evidence/.sentinel")" = "$sentinel_want" ] && [ "$(mtime "$HOME/himmel_tmp/evidence")" = "$sentinel_want" ] && pass "fixture sentinel mtime is intact" || bad "fixture sentinel mtime changed"
[ ! -e "$HOME/.himmel/state/evidence" ] && pass "no home state dir was created" || bad "home state dir created"
left="$(find "$EVIDENCE_RUN_DIR" "$HOME/himmel_tmp" -maxdepth 2 -name 'himmel-evidence.*' 2>/dev/null)"
[ -z "$left" ] && pass "no himmel-evidence.* dir survives in the fixture roots" || bad "fixture run dirs survive"
new_runs="$(new_real_runs)"
[ -z "$new_runs" ] && pass "this suite left no new himmel-evidence.* dir under the real temp root" || bad "new himmel-evidence.* dirs survive"
DW="$W/docs"
mkdir -p "$DW"
printf 'browser\n' > "$DW/active"
printf 'scripts/config-ui/public/report.js\n' > "$DW/changed"
for doc in marketplace/plugins/himmel-ops/skills/ticket-standard/SKILL.md docs/handover/worker-sections/live-proof.md; do
    for want in 'E2E: browser <id>[, <id>…]' 'E2E: vm <id>[, <id>…]' 'A POC is valid only at ticket time' \
        'Every registered browser journey whose coverage matches a changed path is required' 'add a new row in the same PR' "On a \`feat\` title, register at least one new journey" \
        'at the exact head' 'browser-tui; paths: scripts/config-ui/' 'Every remaining runtime path goes to Check 26' \
        'Only a generated dependency-only PR may lack a ticket key'; do
        grep -qF -- "$want" "$ROOT/$doc" && pass "worker-docs: $doc says $want" || bad "worker-docs: $doc lacks $want"
    done
    awk '/^```text$/ { on = 1; b = ""; next } /^```$/ { if (on && b ~ /(^|\n)E2E: /) printf "%s%c", b, 0; on = 0; next } on { b = b $0 "\n" }' "$ROOT/$doc" > "$DW/blocks"
    n=0
    while IFS= read -r -d '' block; do
        n=$((n + 1))
        printf '%s' "$block" > "$DW/proof"
        runq bash "$REQ" e2e --proof "$DW/proof" --changed "$DW/changed" --title 'fix(config-ui): a change' \
            --main-registry "$ROOT/scripts/verify/e2e-proofs.tsv" --head-registry "$ROOT/scripts/verify/e2e-proofs.tsv" --active "$DW/active"
        [ "$RC" -eq 0 ] && [ "$(last_line)" = "$OK" ] && pass "worker-docs: $doc example $n passes the verb" || bad "worker-docs: $doc example $n (rc=$RC out=$OUT)"
    done < "$DW/blocks"
    [ "$n" -gt 0 ] && pass "worker-docs: $doc has an E2E example" || bad "worker-docs: $doc has no E2E example"
done
if git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 && pass "check-no-tmp-literal passes against origin/main" || bad "check-no-tmp-literal failed"
else
    skip "check-no-tmp-literal (no origin/main ref)"
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 0 ]
