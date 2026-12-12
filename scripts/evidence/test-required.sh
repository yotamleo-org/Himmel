#!/usr/bin/env bash
# Promise: required.sh exempts only docs, test and chore paths, honours a valid opt-out, and accepts a comment as evidence only when a trusted author ends it with the head marker and the manifest digest line; the pilot driver fails at a base without required.sh and holds at a head with it.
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

decide $'Evidence: none (scope: scripts/x/**) \xe2\x80\x94 macOS-only keychain path\n' scripts/x/y.sh
want 0 'evidence: not required (opt-out: macOS-only keychain path)' "(k) a valid scoped opt-out is not required"
decide $'## Proof\nEvidence: none (scope: scripts/x/y.sh) - a browser-only change here\n' scripts/x/y.sh
want 0 'evidence: not required (opt-out: a browser-only change here)' "(k) an ASCII hyphen separator is accepted"

UNIT=$'Evidence: none (scope: scripts/x/**) - unit tests are full proof of this change\n'
decide "$UNIT" scripts/x/y.sh
want_has 2 "names no sandbox limit" "(s) a unit-tests-only opt-out for a behaviour path exits 2"
decide $'Evidence: none (scope: scripts/x/**) - the suites are green and cover it\n' scripts/x/y.sh
want_has 2 "names no sandbox limit" "(s) a suites-green opt-out exits 2"
decide $'Evidence: none - unit tests are enough here\n' scripts/x/y.sh
want_has 2 "names no sandbox limit" "(s) an unscoped unit-tests-only opt-out exits 2"
decide "$UNIT" docs/x.md scripts/x/test-y.sh
want 0 'evidence: not required (opt-out: unit tests are full proof of this change)' "(s) a docs and test only PR is not held by the reason"
decide $'Evidence: none (scope: scripts/x/**) - needs live paid API credentials; unit suites cover the rest\n' scripts/x/y.sh
want 0 'evidence: not required (opt-out: needs live paid API credentials; unit suites cover the rest)' "(s) a named sandbox limit rescues a reason that also cites suites"
decide $'Evidence: none (scope: scripts/x/**) - CI already verifies this change\n' scripts/x/y.sh
want_has 2 "names no sandbox limit" "(s) a reason that names no sandbox limit exits 2, whatever it says instead"
decide $'Evidence: none (scope: scripts/**/run.sh) - nested bwrap namespaces\n' scripts/run.sh scripts/a/b/run.sh
want 0 'evidence: not required (opt-out: nested bwrap namespaces)' "(t) a **/ segment also matches zero directories"
decide $'Evidence: none (scope: scripts/env-**/setup.sh) - nested bwrap namespaces\n' scripts/env-setup.sh
want 0 'evidence: required (opt-out scope scripts/env-**/setup.sh does not cover scripts/env-setup.sh)' "(t) a **/ inside a segment does not match zero directories"
decide $'Evidence: none (scope: scripts/x/**) - needs a tool installed under $HOME\n' scripts/x/y.sh
want 0 "evidence: not required (opt-out: needs a tool installed under \$HOME)" "(s) a reason naming the operator home as a limit is accepted"
decide $'Evidence: none (scope: scripts/x/**) - needs a tool under ${HOME}/bin\n' scripts/x/y.sh
want 0 "evidence: not required (opt-out: needs a tool under \${HOME}/bin)" "(s) the braced form of the home variable is accepted"
decide $'Evidence: none (scope: scripts/x/**) - unit tests cover $HOME_OVERRIDE expansion\n' scripts/x/y.sh
want_has 2 "names no sandbox limit" "(s) a longer variable that starts with HOME is not the home limit"
decide $'Evidence: none (scope: **) - nested bwrap namespaces\n' docs/x.md
want 0 'evidence: not required (opt-out: nested bwrap namespaces)' "(t) scope rules apply only when a runtime path changed"

decide $'Evidence: none (scope: scripts/x/**, scripts/y/z.sh) - nested bwrap namespaces\n' scripts/x/a/b.sh scripts/y/z.sh
want 0 'evidence: not required (opt-out: nested bwrap namespaces)' "(t) every runtime path inside the scope is not required"
decide $'Evidence: none (scope: scripts/x/) - nested bwrap namespaces\n' scripts/x/a/b.sh docs/x.md scripts/x/test-y.sh
want 0 'evidence: not required (opt-out: nested bwrap namespaces)' "(t) a directory scope covers its subtree and docs/test paths need no scope"
decide $'Evidence: none (scope: scripts/x/*.sh) - nested bwrap namespaces\n' scripts/x/a/b.sh
want 0 'evidence: required (opt-out scope scripts/x/*.sh does not cover scripts/x/a/b.sh)' "(t) a single star stops at a slash"
decide $'Evidence: none (scope: scripts/verify/**) - nested bwrap namespaces\n' scripts/verify/t1.sh scripts/evidence/record.sh scripts/evidence/opened-trace.py
want 0 'evidence: required (opt-out scope scripts/verify/** does not cover scripts/evidence/record.sh, scripts/evidence/opened-trace.py)' "(t) a later slice outside the scope needs evidence"
decide $'Evidence: none (scope: scripts/x/**) - nested bwrap namespaces\n' scripts/x/a.sh scripts/b/1.sh scripts/b/2.sh scripts/b/3.sh scripts/b/4.sh
want 0 'evidence: required (opt-out scope scripts/x/** does not cover scripts/b/1.sh, scripts/b/2.sh, scripts/b/3.sh, +1 more)' "(t) the refusal names three paths and counts the rest"
decide $'Evidence: none (scope: scripts/x/**) - nested bwrap namespaces\n' scripts/x/a.sh scripts/y/ab.sh
want_has 0 'does not cover scripts/y/ab.sh' "(t) an outside path beside an inside one is caught"
decide $'Evidence: none - nested bwrap namespaces for the evidence recorder\n' scripts/x/y.sh
want 0 'evidence: required (opt-out names no scope; write: Evidence: none (scope: <path glob>[, ...]) - <reason>)' "(u) a legacy unscoped opt-out no longer exempts a behaviour path"
decide $'Evidence: none - nested bwrap namespaces for the evidence recorder\n' docs/x.md
want 0 'evidence: not required (opt-out: nested bwrap namespaces for the evidence recorder)' "(u) a legacy unscoped opt-out still passes a docs-only PR"
for BAD in '**' '*' '**/*' '/etc/**' '../x/**' 'a b' '' '?*, */**' '*, */**'; do
    decide "Evidence: none (scope: $BAD) - nested bwrap namespaces
" scripts/x/y.sh
    want_has 2 "scope needs comma-separated relative path globs" "(v) scope '$BAD' is refused"
done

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
            rec() {
                runq bash "$FX/scripts/evidence/record.sh" --mode pr --ticket TEST-1 --side "$1" --ref "$2" --driver-ref "$HEAD40" --pr 1 \
                    --slug "$SLUG" --out "$SUITE/o.$1" --no-sandbox --no-media --pin-ref HEAD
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
if git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 && pass "check-no-tmp-literal passes against origin/main" || bad "check-no-tmp-literal failed"
else
    skip "check-no-tmp-literal (no origin/main ref)"
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 0 ]
