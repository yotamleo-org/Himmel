#!/usr/bin/env bash
# Promise: check26.sh judges a runtime PR by handing its driver to the anchor's verify.py, never decides from a worker file, spot-checks a signed pass receipt instead of trusting it, and logs a would-fail and an unreadable control as separate ledger verdicts.
# Layer: shell CLI over a fixture git repo and a stub anchor whose record.sh replays scripted side results; the real verify.py, required.sh, secret-scan.mjs, go-gate.sh and record.sh --print-header run.
# Nearest test: scripts/evidence/test-verify.sh covers the verifier itself, scripts/verify/test-paths.sh covers only the gate-mode and paths.tsv data.
# shellcheck disable=SC2015,SC2034,SC2012,SC2016,SC2030,SC2031
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (check26.sh refuses other platforms)" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECK="$ROOT/scripts/verify/check26.sh"
P=0 FAILN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }
check() { [ "$2" = "$3" ] && pass "$1" || bad "$1 (got: $2 | want: $3)"; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) bad "$1 (missing: $3 | in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) bad "$1 (found: $3 | in: $2)" ;; *) pass "$1" ;; esac; }

[ -f "$CHECK" ] || { echo "FAIL - scripts/verify/check26.sh does not exist" >&2; exit 1; }
. "$ROOT/scripts/lib/himmel-tmp.sh"
SUITE="$(himmel_tmp_mkdir test-check26)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
SUITE="$(cd "$SUITE" && pwd -P)"
trap 'chmod -R u+rwX "$SUITE" 2>/dev/null; rm -rf "$SUITE"' EXIT
export TMPDIR="$SUITE" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export HOME="$SUITE/home" JIRA_PROJECT_KEY=TEST
mkdir -p "$HOME/.config/himmel" "$SUITE/shim" "$SUITE/mirror"
openssl rand -hex 32 > "$HOME/.config/himmel/go-hmac.key"
printf '#!/bin/sh\nexit 0\n' > "$SUITE/shim/bwrap"
chmod +x "$SUITE/shim/bwrap"
export PATH="$SUITE/shim:$PATH"
MIRROR="$SUITE/mirror"
printf '## Proof\nEvidence: before-after\n' > "$MIRROR/TEST-9001.md"

REPO="$SUITE/repo"
git init -q "$REPO"
cd "$REPO" || exit 1
put() { mkdir -p "$(dirname "$1")"; printf '%s\n' "${2:-x}" > "$1"; }
put scripts/x/run.sh "echo run"
put scripts/x/old.sh "echo old"
put scripts/x/keep.sh "echo keep"
put data/a.json '{"a":1}'
put docs/a.md "doc"
git add -A && git commit -q -m "chore: base"
C0=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$C0"
GD="$REPO/.git"
LEDGER="$GD/verify/check26.jsonl"

A="$SUITE/anchor"
mkdir -p "$A/scripts/evidence" "$A/scripts/verify" "$A/scripts/lib" "$A/marketplace/plugins/himmel-ops/scripts" "$SUITE/stub"
cp "$ROOT/scripts/evidence/required.sh" "$ROOT/scripts/evidence/verify.py" "$ROOT/scripts/evidence/secret-scan.mjs" "$A/scripts/evidence/"
cp "$ROOT/scripts/verify/paths.tsv" "$A/scripts/verify/paths.tsv"
cp "$ROOT/scripts/lib/go-gate.sh" "$A/scripts/lib/go-gate.sh"
for lib in forge git-clean handover-path load-dotenv user-slug; do cp "$ROOT/scripts/lib/$lib.sh" "$A/scripts/lib/$lib.sh"; done
export HANDOVER_DIR="$SUITE/handover" USER_SLUG=tester
mkdir -p "$HANDOVER_DIR"
cp "$ROOT"/marketplace/plugins/himmel-ops/scripts/ticket-policy*.mjs "$A/marketplace/plugins/himmel-ops/scripts/"
cat > "$A/scripts/evidence/record.sh" <<'STUB'
#!/usr/bin/env bash
[ "${1:-}" != --print-header ] || exec bash "$REAL_RECORD" --print-header "$2"
printf '%s\n' "$0" >> "$STUB_LOG"
side="" out="" ticket="" ref="" dref="" expect=""
while [ $# -gt 0 ]; do
    case "$1" in
        --side) side="$2"; shift 2 ;; --out) out="$2"; shift 2 ;; --ticket) ticket="$2"; shift 2 ;;
        --ref) ref="$2"; shift 2 ;; --driver-ref) dref="$2"; shift 2 ;; --expect) expect="$2"; shift 2 ;;
        *) shift ;;
    esac
done
name=$(basename "$(dirname "$out")")
rc=0 refuse="" transcript="" opened="" nap=0
case "$side" in before) transcript="EVIDENCE-CLAIM fails: setup" ;; mutant) transcript="EVIDENCE-CLAIM fails: mutant" ;; *) transcript="EVIDENCE-CLAIM holds" ;; esac
[ "$expect" != holds ] || [ "$side" != before ] || transcript="EVIDENCE-CLAIM holds"
deferred=""
[ ! -f "$STUB_DIR/$name" ] || . "$STUB_DIR/$name"
printf '%s\n' "$name" >> "$STUB_LOG.sides"
[ "$nap" -eq 0 ] || sleep "$nap"
[ -z "$refuse" ] || { printf 'EVIDENCE-REFUSED %s\n' "$refuse" >&2; exit 2; }
mkdir -p "$out"
printf '%s\n' "$transcript" > "$out/transcript.txt"
for f in $opened; do printf '%s\n' "$f"; done > "$out/opened.txt"
blob=$(git rev-parse "$dref:scripts/evidence/drivers/test/${ticket#*-}.sh")
sha=$(openssl dgst -sha256 < "$out/opened.txt" | sed 's/^.* //')
claim=holds; [ "$expect" = holds ] || claim="fails: setup"
ex=0; [ "$expect" = holds ] || ex=1
plat=""
if [ -n "$deferred" ]; then rm -f "$out/opened.txt"; plat=',"platform":"darwin","trace":"deferred-linux"'; fi
printf '{"mode":"verify","side":"%s","ref":"%s","test":false,"exit":%s,"claim":"%s","sandbox":"bwrap","driver_blob":"%s","opened_sha256":"%s","run":"%s"%s}\n' \
    "$side" "$ref" "$ex" "$claim" "$blob" "$sha" "${STUB_RUN:-0}" "$plat" > "$out/side.json"
exit "$rc"
STUB
export REAL_RECORD="$ROOT/scripts/evidence/record.sh" STUB_DIR="$SUITE/stub" STUB_LOG="$SUITE/stub.log"
mode_file() { if [ "${1:-}" = none ]; then rm -f "$A/scripts/verify/gate-mode"; else printf '%s' "$1" > "$A/scripts/verify/gate-mode"; fi; }
side() { printf '%s\n' "${@:2}" > "$STUB_DIR/$1"; }
reset_sides() { rm -f "${STUB_DIR:?}"/*; : > "$STUB_LOG"; : > "$STUB_LOG.sides"; rm -rf "$GD/verify" "$GD/evidence"; }

HEAD="" TITLE="fix(x): [TEST-9001] thing" KEYS="TEST-9001"
drv() {
    local n="$1" cls="$2" extra="${3:-}"
    mkdir -p scripts/evidence/drivers/test
    { echo '#!/usr/bin/env bash'; echo '# evidence: demo'; echo '# not-shown: nothing'; [ -z "$cls" ] || echo "# verify: $cls"; [ -z "$extra" ] || echo "# mutate: $extra"; echo ': driver'; } > "scripts/evidence/drivers/test/$n.sh"
}
PRB="$C0" TOUCHED=""
pr_begin() { git checkout -q --detach "$C0"; git clean -fdq; PRB="$C0"; }
pr_end() {
    if [ -z "$TOUCHED" ] && [ -d scripts/evidence/drivers ]; then
        git add scripts/evidence/drivers
        git diff --cached --quiet -- scripts/evidence/drivers || git commit -q -m "chore: drivers already on the base" -- scripts/evidence/drivers
        PRB=$(git rev-parse HEAD)
    fi
    git add -A; git commit -q -m "feat: pr"; HEAD=$(git rev-parse HEAD); git diff --name-status -M -z "$PRB" "$HEAD" > "$SUITE/names"
}
OUT="" RC=0
KEEP=""
run() {
    [ -n "$KEEP" ] || rm -rf "$GD/evidence"
    OUT="$(bash "$CHECK" --pr 7 --head "$HEAD" --base "${BASE:-$PRB}" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" "$@" 2>&1)"; RC=$?
}
last_row() { tail -n 1 "$LEDGER" 2>/dev/null; }
row_field() { last_row | jq -r ".$1"; }
fix_sides() {
    side before "opened='scripts/x/run.sh'"
    side after1 "opened='scripts/x/run.sh'"
    side after2 "opened='scripts/x/run.sh'"
}

mode_file ""
reset_sides
pr_begin; put docs/b.md "more"; pr_end
run
check "26a: docs-only passes as not required" "$OUT" "[PASS] 26. not required (no runtime file)"
check "26a: and exits 0" "$RC" "0"
check "26a: one ledger row, not-required" "$(row_field verdict)" "not-required"
check "26a: no side ran" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"

pr_begin; put .github/workflows/x.yml "on: push"; put scripts/x/test-run.sh "t"; put scripts/README.md "r"; drv 9001 fix; pr_end
run
has "26b: workflow, test, README and a driver are not runtime" "$OUT" "[PASS] 26. not required (no runtime file)"

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; pr_end
mode_file ""
run
check "26c: a runtime PR with no driver FAILs in enforce" "$OUT" "[FAIL] 26. no driver: add or update scripts/evidence/drivers/<project>/<number>.sh for a title key"
check "26c: and exits 1" "$RC" "1"
check "26c: the ledger row is fail" "$(row_field verdict)" "fail"
mode_file "observe
"
run
check "26d: the same PR in observe is a WARN" "$OUT" "[WARN] 26. no driver: add or update scripts/evidence/drivers/<project>/<number>.sh for a title key (observe: would fail)"
check "26d: observe exits 0" "$RC" "0"
check "26d: the ledger row is would-fail" "$(row_field verdict)" "would-fail"
check "26d: the ledger row names the mode" "$(row_field mode)" "observe"

for variant in "Observe
" "observe " "" "observe
observe
" "observe
extra
"; do
    mode_file "$variant"
    run
    case "$OUT" in "[FAIL] 26. no driver"*) pass "26x: gate-mode $(printf '%s' "$variant" | od -An -c | tr -s ' ' | head -c 40) enforces" ;; *) bad "26x: variant did not enforce: $OUT" ;; esac
done
mode_file none
run
case "$OUT" in "[FAIL] 26. no driver"*) pass "26x: a missing gate-mode enforces" ;; *) bad "26x: missing gate-mode: $OUT" ;; esac
mode_file "observe"
run
case "$OUT" in "[WARN] 26. no driver"*) pass "26x: observe without a trailing newline observes" ;; *) bad "26x: bare observe: $OUT" ;; esac
printf 'observe\0' > "$A/scripts/verify/gate-mode"
run
case "$OUT" in "[FAIL] 26. no driver"*) pass "26x: observe plus a NUL byte enforces" ;; *) bad "26x: NUL after observe: $OUT" ;; esac
printf 'observe\n\0' > "$A/scripts/verify/gate-mode"
run
case "$OUT" in "[FAIL] 26. no driver"*) pass "26x: observe, a newline and a NUL byte enforces" ;; *) bad "26x: newline and NUL after observe: $OUT" ;; esac
printf 'obs\0erve\n' > "$A/scripts/verify/gate-mode"
run
case "$OUT" in "[FAIL] 26. no driver"*) pass "26x: a NUL inside observe enforces" ;; *) bad "26x: NUL inside observe: $OUT" ;; esac
print_mode_with() { PATH="$1:$PATH" bash "$CHECK" --print-mode --anchor "$A" 2>/dev/null; }
mkdir -p "$SUITE/badwc" "$SUITE/badcmp" "$SUITE/nocmp"
printf '#!/bin/sh\nexit 1\n' > "$SUITE/badwc/wc"; chmod +x "$SUITE/badwc/wc"
printf '#!/bin/sh\nexit 2\n' > "$SUITE/badcmp/cmp"; chmod +x "$SUITE/badcmp/cmp"
ln -s /usr/bin/* "$SUITE/nocmp/" 2>/dev/null  # swallow-ok: a duplicate name in the farm is harmless
rm -f "$SUITE/nocmp/cmp"
printf 'observe\0' > "$A/scripts/verify/gate-mode"
check "26ck: a failing wc never turns observe plus a NUL byte into observe" "$(print_mode_with "$SUITE/badwc")" "enforce"
check "26ck: a failing cmp never turns observe plus a NUL byte into observe" "$(print_mode_with "$SUITE/badcmp")" "enforce"
printf 'observe\n' > "$A/scripts/verify/gate-mode"
check "26ck: a failing cmp enforces even on a valid observe file" "$(print_mode_with "$SUITE/badcmp")" "enforce"
check "26ck: a missing cmp enforces even on a valid observe file" "$(PATH="$SUITE/nocmp" bash "$CHECK" --print-mode --anchor "$A" 2>/dev/null)" "enforce"
check "26ck: with the standard tools observe plus a newline observes" "$(print_mode_with "$SUITE")" "observe"
OUT="$(bash "$CHECK" --anchor "$A" --cross-repo --print-mode 2>&1)"; RC=$?
has "26cl: --cross-repo --print-mode is a usage error" "$OUT" "unread usage (--cross-repo needs 0 or 1)"
check "26cl: and exits non-zero even with an observe gate-mode" "$RC" "2"
check "26cl: and prints no mode" "$(grep -c -x -e observe -e enforce <<<"$OUT")" "0"
printf 'observe' > "$A/scripts/verify/gate-mode"

mode_file ""
reset_sides
TOUCHED=1
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 ""; pr_end
run
has "26e: a touched driver with no verify line FAILs naming it" "$OUT" "touched driver has no # verify:"
check "26e: and ran no side" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
pr_begin; put scripts/x/run.sh "echo changed"; mkdir -p scripts/evidence/drivers/test; printf '#!/usr/bin/env bash\necho hi\n# verify: fix\n' > scripts/evidence/drivers/test/9001.sh; pr_end
run
has "26e: a verify line after the header is a driver-header refusal" "$OUT" "driver-header"
TOUCHED=""
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 ""; pr_end
fix_sides
run
has "26e2: an untouched driver with no headers is grandfathered as a fix" "$OUT" "[PASS] 26. verified: fix TEST-9001"
TOUCHED=1
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
: > "$STUB_LOG"
run
has "26e3: a touched fix driver with no mutate line FAILs" "$OUT" "touched fix driver has no # mutate:"
check "26e3: and ran no side" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
TOUCHED=""

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
fix_sides
run
has "26f: a fix PR with a good re-run passes" "$OUT" "[PASS] 26. verified: fix TEST-9001 (before fails, after holds x2)"
check "26f: exits 0" "$RC" "0"
check "26f: the ledger row is pass with the class" "$(row_field verdict)/$(row_field class)" "pass/fix"
check "26f: three sides ran" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "3"
check "26aa: the anchor's record.sh ran, not the head's" "$(sort -u "$STUB_LOG")" "$A/scripts/evidence/record.sh"
check "26f: one signed receipt exists" "$(ls "$GD/evidence/receipts"/*.json | wc -l | tr -d ' ')/$(jq -r '.mac | length > 10' "$GD/evidence/receipts"/*.json)" "1/true"

side before "opened='scripts/x/keep.sh'"
run
has "26g: a fix whose Before never opened the changed file FAILs" "$OUT" "base never reached the changed code"
fix_sides
side after2 "transcript='EVIDENCE-CLAIM holds extra'" "opened='scripts/x/run.sh'"
run
has "26i: differing After transcripts FAIL" "$OUT" "nondeterministic: the two After transcripts differ"
fix_sides
side after1 "transcript='EVIDENCE-CLAIM holds at $HEAD'" "opened='scripts/x/run.sh'"
side after2 "transcript='EVIDENCE-CLAIM holds at $HEAD'" "opened='scripts/x/run.sh'"
run
has "26j: a transcript naming the head FAILs" "$OUT" "observable names a commit"
fix_sides
side after1 "opened='scripts/x/keep.sh'"
side after2 "opened='scripts/x/keep.sh'"
run
has "26f2: an After run that opened no changed file FAILs" "$OUT" "the After run opened none of the changed runtime files"

reset_sides
pr_begin; put scripts/x/new.sh "echo new"; drv 9001 feature; pr_end
TITLE="feat(x): [TEST-9001] thing"
side before "opened=''"
side after1 "opened='scripts/x/new.sh'"
side after2 "opened='scripts/x/new.sh'"
run
has "26h: a feature PR passes" "$OUT" "[PASS] 26. verified: feature TEST-9001"
side after1 "opened='scripts/x/keep.sh'"
side after2 "opened='scripts/x/keep.sh'"
run
has "26k: an added .sh the After run never opened FAILs" "$OUT" "added file scripts/x/new.sh was never opened"
TITLE="fix(x): [TEST-9001] thing"
run
has "26ab: a feature driver on a fix( title FAILs" "$OUT" "class feature does not fit title type fix"
TITLE="chore(x): [TEST-9001] thing"
run
has "26ao: a feature driver on a chore( title FAILs" "$OUT" "class feature does not fit title type chore"
TITLE="feat!: [TEST-9001] thing"
side after1 "opened='scripts/x/new.sh'"
side after2 "opened='scripts/x/new.sh'"
run
has "26aw: a feat! title takes a feature driver" "$OUT" "[PASS] 26. verified: feature"
TITLE='Revert "feat: x"'
run
has "26aw: a Revert title is type revert and rejects feature" "$OUT" "class feature does not fit title type revert"
TITLE="fix(x): [TEST-9001] thing"

reset_sides
pr_begin; put data/a.json '{"a":2}'; put data/b.json '{}'; drv 9001 data; pr_end
side after1 "opened='data/a.json data/b.json'"
side after2 "opened='data/a.json data/b.json'"
run
has "26bk: a data PR whose After opens the changed data passes" "$OUT" "[PASS] 26. verified: data TEST-9001 (after holds x2)"
check "26bk: data runs After twice only" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "2"
run
side after1 "opened='scripts/x/keep.sh'"
side after2 "opened='scripts/x/keep.sh'"
run
has "26bk: a data PR whose After never opens the data FAILs" "$OUT" "was never opened by the After run"
pr_begin; put data/a.json '{"a":3}'; put scripts/x/run.sh "echo c"; drv 9001 data; pr_end
run
has "26bk: data with a .sh runtime file FAILs" "$OUT" "data needs data files only"

reset_sides
pr_begin; put scripts/x/run.sh "echo moved"; drv 9001 refactor "scripts/x/run.sh:1"; pr_end
TITLE="refactor(x): [TEST-9001] thing"
side before "transcript='EVIDENCE-CLAIM holds'" "opened='scripts/x/run.sh'"
side after1 "opened='scripts/x/run.sh'"
side after2 "opened='scripts/x/run.sh'"
side mutant "opened='scripts/x/run.sh'"
run
has "26l: a refactor with a failing mutant passes" "$OUT" "[PASS] 26. verified: refactor TEST-9001 (before holds, after holds x2, mutant fails)"
check "26l: four sides ran" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "4"
side mutant "rc=1" "opened='scripts/x/run.sh'"
run
has "26m: a mutant that holds FAILs with the shared refusal word" "$OUT" "TEST-9001: claim-mismatch"
side before "transcript='EVIDENCE-CLAIM holds'" "opened='scripts/x/run.sh'"
side after2 "transcript='EVIDENCE-CLAIM holds again'" "opened='scripts/x/run.sh'"
side mutant "opened='scripts/x/run.sh'"
run
has "26l2: refactor Before and After must be identical" "$OUT" "nondeterministic"
pr_begin; put scripts/x/run.sh "echo moved"; drv 9001 refactor "scripts/x/keep.sh:1"; pr_end
run
has "26n: a mutate target outside the changed files is mutate-invalid" "$OUT" "mutate-invalid (scripts/x/keep.sh is not a changed runtime file)"
TOUCHED=1
pr_begin; put scripts/x/run.sh "echo moved"; drv 9001 refactor ""; pr_end
run
has "26n2: a touched refactor with no mutate line FAILs" "$OUT" "touched refactor driver has no # mutate:"
TOUCHED=""
pr_begin; git rm -q scripts/x/old.sh; drv 9001 refactor; pr_end
side before "transcript='EVIDENCE-CLAIM holds'" "opened='scripts/x/old.sh'"
side after1 "opened=''"
side after2 "opened=''"
rm -f "$STUB_DIR/mutant"
: > "$STUB_LOG"
run
has "26aj: a deletions-only refactor needs no mutant" "$OUT" "[PASS] 26. verified: refactor TEST-9001 (before holds, after holds x2)"
check "26aj: three sides ran" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "3"
TITLE="fix(x): [TEST-9001] thing"

reset_sides
pr_begin; git rm -q scripts/x/old.sh; drv 9001 fix; pr_end
side before "opened='scripts/x/old.sh'"
side after1 "opened=''"
side after2 "opened=''"
run
has "26ai: a deletion-only fix whose Before opened the deleted file passes" "$OUT" "[PASS] 26. verified: fix"
side before "opened='scripts/x/keep.sh'"
run
has "26ai: and FAILs when Before never opened it" "$OUT" "base never reached the deleted code"

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
fix_sides
mode_file "observe
"
side after1 "rc=1" "opened='scripts/x/run.sh'"
run
has "26z: control would-fail: a failed After claim in observe is a WARN" "$OUT" "[WARN] 26. TEST-9001: claim-mismatch (observe: would fail)"
check "26z: control would-fail: ledger verdict" "$(row_field verdict)" "would-fail"
fix_sides
side before "refuse=timeout"
run
has "26z: control unreadable: a refused side in observe is a WARN naming the word" "$OUT" "[WARN] 26. unread timeout (observe: would fail)"
check "26z: control unreadable: ledger verdict is unread, never would-fail" "$(row_field verdict)" "unread"
check "26ar: the two controls are separate rows" "$(jq -r '.verdict' "$LEDGER" | tr '\n' ' ')" "would-fail unread "
check "26ar: neither control changed the exit code" "$RC" "0"
side before "refuse=no-claim"
run
has "26bf: no-claim is a driver fault, not an unread" "$OUT" "TEST-9001: no-claim"
side before "refuse=sandbox-exploded"
run
has "26ar: an unlisted word is unknown-<word>" "$OUT" "TEST-9001: unknown-sandbox-exploded"
mode_file ""
run
has "26z: the same refusal is a FAIL in enforce" "$OUT" "[FAIL] 26. TEST-9001: unknown-sandbox-exploded"
check "26z: enforce fail exits 1" "$RC" "1"
check "26z: enforce fail is logged as fail" "$(row_field verdict)" "fail"
side before "refuse=timeout"
run
has "26z: an unread side is a FAIL naming the word in enforce" "$OUT" "[FAIL] 26. unread timeout"
check "26z: enforce unread is still logged as unread" "$(row_field verdict)" "unread"
side before "refuse=no-sandbox-available"
run
has "26ag: record.sh's own sandbox refusal is unread no-sandbox-available" "$OUT" "unread no-sandbox-available"

reset_sides
fix_sides
mkdir -p "$SUITE/unamebin"
printf '#!/bin/sh\necho Darwin\n' > "$SUITE/unamebin/uname"; chmod +x "$SUITE/unamebin/uname"
OUT="$(PATH="$SUITE/unamebin:$PATH" bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" 2>&1)"; RC=$?
has "26ag: a non-Linux host is unread platform" "$OUT" "unread platform"
check "26ag: and ran no side" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
OUT="$(PATH="$SUITE/unamebin:$PATH" bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" --dep-pr 1 2>&1)"; RC=$?
has "26ag: a non-Linux host passes a path class that needs no run" "$OUT" "[PASS] 26. not required (dependency-only PR)"
check "26ag: and exits 0 in enforce" "$RC" "0"
run --scratch-unavailable
has "26ch: a caller with no scratch directory is unread scratch-unavailable, not a usage error" "$OUT" "[FAIL] 26. unread scratch-unavailable"
check "26ch: and exits 1 in enforce" "$RC" "1"
check "26ch: and ran no side" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
OUT="$(env -u TMPDIR bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" 2>&1)"; RC=$?
has "26ci: an unset TMPDIR is unread scratch-unavailable" "$OUT" "[FAIL] 26. unread scratch-unavailable"
check "26ci: and ran no side" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
for cr_args in "--cross-repo" "--cross-repo 2" "--cross-repo yes" "--cross-repo ''" "--cross-repo --scratch-unavailable"; do
    eval "run $cr_args"
    has "26cj: '$cr_args' is a usage error, never a same-repository run" "$OUT" "unread usage (--cross-repo needs 0 or 1)"
    check "26cj: '$cr_args' ran no side" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
done
run --cross-repo 0
has "26cj: an explicit 0 is a same-repository run" "$OUT" "[PASS] 26. verified"
reset_sides
fix_sides
run --cross-repo 1
has "26ak: a head in another repository is unread fork-pr" "$OUT" "unread fork-pr"
check "26ak: and ran no side" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
BASE="" run
BASE=""
OUT="$(bash "$CHECK" --pr 7 --head "$HEAD" --base "" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" 2>&1)"; RC=$?
has "26af: an unread merge base is unread merge-base" "$OUT" "unread merge-base"
run --dep-pr 1
has "26b2: a dependency-only PR passes by path class" "$OUT" "[PASS] 26. not required (dependency-only PR)"

mode_file ""
reset_sides
run --deadline-at "$(( $(date +%s) + 40 ))"
has "26ae: a deadline with under 20 s per side is unread budget" "$OUT" "unread budget"
check "26ae: and no side started" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
fix_sides
mode_file "observe
"
run --deadline-at "$(( $(date +%s) + 120 ))"
has "26ae: a deadline with room runs the sides" "$OUT" "[PASS] 26. verified: fix"

reset_sides
pr_begin; put scripts/verify/gate-mode "enforce"; pr_end
run
has "26al: a PR changing only gate-mode passes by path class" "$OUT" "[PASS] 26. gate mode change (trust review owns it)"

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; put marketplace/plugins/p/skills/s/SKILL.md "steer"; pr_end
run
has "26ay: a steering file is a runtime file and needs a driver" "$OUT" "no driver"

reset_sides
pr_begin; put pkg/lib/code.sh "echo c"; put pkg/package.json "{}"; put somewhere/thing.sh "echo t"; drv 9001 fix; pr_end
fix_sides
side before "opened='pkg/lib/code.sh somewhere/thing.sh'"
side after1 "opened='pkg/lib/code.sh somewhere/thing.sh'"
side after2 "opened='pkg/lib/code.sh somewhere/thing.sh'"
run
check "26bh: unmatched names the runtime files no class row matched" "$(row_field 'unmatched | sort | join(",")')" "pkg/lib/code.sh,pkg/package.json,somewhere/thing.sh"
check "26bh: pkg_dirs names the nearest package directory" "$(row_field 'pkg_dirs | join(",")')" "pkg"

reset_sides
pr_begin; put scripts/config-ui/public/app.js "ui"; drv 9001 fix; pr_end
fix_sides
run
has "26p: a UI path is unread in this slice, never a silent pass" "$OUT" "unread ui-not-judged"

reset_sides
pr_begin; put scripts/config-ui/tool-inventory.ts "export const a = 1"; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
fix_sides
side before "opened='scripts/config-ui/tool-inventory.ts scripts/x/run.sh'"
side after1 "opened='scripts/config-ui/tool-inventory.ts scripts/x/run.sh'"
side after2 "opened='scripts/config-ui/tool-inventory.ts scripts/x/run.sh'"
run
lacks "26p2: a backend module under config-ui with a driver is judged, not ui-not-judged" "$OUT" "ui-not-judged"
has "26p2: and the driver verdict is a pass" "$OUT" "[PASS] 26. verified: fix TEST-9001"

reset_sides
pr_begin; put scripts/config-ui/server.ts "export const a = 1"; drv 9001 fix; pr_end
fix_sides
run
has "26p3: a config-ui module not on the backend allowlist is still unread even with a driver" "$OUT" "unread ui-not-judged"

SYNC=templates/luna-second-brain/optional/plugins/github-sync
styles_begin() {
    local s
    reset_sides
    pr_begin
    for s in "$SYNC/styles.css" "$@"; do put "$s" "p {}"; done
    git add -A && git commit -q -m "chore: stylesheets on the base"
    PRB=$(git rev-parse HEAD)
    put scripts/x/run.sh "echo changed"; drv 9001 fix
    fix_sides
}
styles_begin; git rm -q "$SYNC/styles.css"; pr_end
run
lacks "26p11: the deleted GitHub Sync stylesheet asks for no picture" "$OUT" "ui-not-judged"
has "26p11: and the driver verdict is a pass" "$OUT" "[PASS] 26. verified: fix TEST-9001"

styles_begin; put "$SYNC/styles.css" "p { color: red }"; pr_end
run
has "26p12: the same stylesheet changed, not deleted, still asks for a picture" "$OUT" "unread ui-not-judged"

styles_begin; git mv "$SYNC/styles.css" "$SYNC/style.css"; pr_end
run
has "26p13: the same stylesheet moved to another name still asks for a picture" "$OUT" "unread ui-not-judged"

for f in "$SYNC/other.css" "$SYNC/styles.scss" "$SYNC-2/styles.css" "x/$SYNC/styles.css" site/src/trail/trail.css scripts/config-ui/public/app.js; do
    styles_begin "$f"; git rm -q "$f"; pr_end
    run
    has "26p14: another deleted page file still asks for a picture: $f" "$OUT" "unread ui-not-judged"
done

styles_begin "$SYNC/other.css"; git rm -q "$SYNC/styles.css" "$SYNC/other.css"; pr_end
run
has "26p15: another stylesheet deleted beside it still asks for a picture" "$OUT" "unread ui-not-judged"

EXCUSED="$( { git -C "$ROOT" ls-files; printf '%s\n' "$SYNC/styles.css"; } | python3 -I -B -c '
import argparse, importlib.util, sys
root = sys.argv[1]
spec = importlib.util.spec_from_file_location("verify", root + "/scripts/evidence/verify.py")
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
v = mod.Verifier(argparse.Namespace(anchor=root, replay=False, profile="ready"))
paths = sorted(set(sys.stdin.read().split("\n")) - {""})
pages = [p for p in paths if mod.asks_for_a_picture(v, p, [])]
print("many page files" if len(pages) > 20 else "too few page files: %d" % len(pages))
print("\n".join(p for p in pages if not mod.asks_for_a_picture(v, p, [p])))
' "$ROOT" 2>/dev/null)"
check "26p16: of all page files in this checkout, only that one asks for no picture when it is deleted" "$EXCUSED" "many page files
$SYNC/styles.css"

EVSCR="$(himmel_judge_scratch_root)" || { echo "FAIL - no judge scratch root" >&2; exit 1; }
[ -d "$EVSCR" ] || (umask 077 && mkdir -p "$EVSCR") || { echo "FAIL - cannot create $EVSCR" >&2; exit 1; }
EVD="$(mktemp -d "$EVSCR/test-check26.XXXXXX")" || { echo "FAIL - no evidence scratch" >&2; exit 1; }
trap 'chmod -R u+rwX "$SUITE" 2>/dev/null; rm -rf "$SUITE" "$EVD"' EXIT
KIT="$SUITE/k/repo"
mkdir -p "$KIT/scripts/handover/chief-kit" "$KIT/scripts/cr"
cp -R "$ROOT/scripts/lib/." "$KIT/scripts/lib/"
cp "$ROOT/scripts/chokepoints.json" "$KIT/scripts/chokepoints.json"
cp "$ROOT/scripts/cr/anchor-handoff.sh" "$KIT/scripts/cr/"
cp "$ROOT/scripts/handover/chief-kit/write-verdict.sh" "$ROOT/scripts/handover/chief-kit/residual-lines.sh" "$KIT/scripts/handover/chief-kit/"
git init -q "$KIT"
ui_verdict() {
    local head="$1" qid="$2" answer="$3" fields="$4"
    printf '%s\n\nevidence: screenshots read\n' "$fields" > "$EVD/ui-evidence.md"
    ( cd "$REPO" && env -u HIMMEL_CONSOLE_LEG HIMMEL_REPO="$REPO" HIMMEL_VERDICT_MODEL=claude-opus-5-5 HIMMEL_VERDICT_EFFORT=low \
        CLAUDE_CODE_SESSION_ID=sess-ui bash "$KIT/scripts/handover/chief-kit/write-verdict.sh" "$qid" "$answer" "$head" \
        --branch feat/ui --base main --evidence-file "$EVD/ui-evidence.md" ) > "$SUITE/ui-verdict.out" 2>&1 \
        || { bad "ui_verdict: the real write-verdict.sh refused ($(cat "$SUITE/ui-verdict.out"))"; return 1; }
}
UI_OK=$'playwright-e2e: pass\nui-visual-verified: yes'

reset_sides
pr_begin; put marketplace/plugins/himmel-ops/skills/foo/template.html "<p>x</p>"; drv 9001 fix; pr_end
fix_sides
side before "opened='marketplace/plugins/himmel-ops/skills/foo/template.html'"
side after1 "opened='marketplace/plugins/himmel-ops/skills/foo/template.html'"
side after2 "opened='marketplace/plugins/himmel-ops/skills/foo/template.html'"
run
lacks "26p4: a vendored plugin html file is non-ui, never ui-not-judged" "$OUT" "ui-not-judged"
has "26p4: and the driver verdict is a pass" "$OUT" "[PASS] 26. verified: fix TEST-9001"

rm -rf "${HANDOVER_DIR:?}"/*
reset_sides
pr_begin; put scripts/config-ui/public/app.js "ui"; drv 9001 fix; pr_end
fix_sides
ui_verdict "$HEAD" ui1 GO "playwright-e2e: pass"
run
has "26p5: a signed GO without ui-visual-verified stays ui-not-judged" "$OUT" "unread ui-not-judged"
ui_verdict "$HEAD" ui1 GO "ui-visual-verified: yes"
run
has "26p5: a signed GO without playwright-e2e stays ui-not-judged" "$OUT" "unread ui-not-judged"
ui_verdict "$HEAD" ui1 GO "$UI_OK"
for vf in "$HANDOVER_DIR"/*/*/verdicts/ui1/judge.md; do sed 's/screenshots read/forged/' "$vf" > "$vf.new" && mv "$vf.new" "$vf"; done
run
has "26p5: a tampered signed verdict stays ui-not-judged" "$OUT" "unread ui-not-judged"
rm -rf "${HANDOVER_DIR:?}"/*
printf '## Verdict\n\n**GO** for head `%s`\n\npr: 7\n%s\n' "$HEAD" "$UI_OK" > "$SUITE/unsigned.md"
scope=$(. "$A/scripts/lib/go-gate.sh"; go_verdict_scope "$REPO" "")
mkdir -p "$HANDOVER_DIR/$scope/verdicts/ui1"; cp "$SUITE/unsigned.md" "$HANDOVER_DIR/$scope/verdicts/ui1/judge.md"
run
has "26p5: an unsigned verdict stays ui-not-judged" "$OUT" "unread ui-not-judged"

rm -rf "${HANDOVER_DIR:?}"/*
ui_verdict "$HEAD" ui1 GO "$UI_OK"
for sd in before after1 after2; do side $sd "opened='scripts/config-ui/public/app.js'"; done
run
lacks "26p6: a signed GO for this head with both attestations clears ui-not-judged" "$OUT" "ui-not-judged"
has "26p6: and the driver verdict is a pass" "$OUT" "[PASS] 26. verified: fix TEST-9001"

ui_verdict "$HEAD" ui2 NO-GO $'class: other\nclass-reason: fixture\nplaywright-e2e: fail'
run
has "26p8: a signed same-head NO-GO in another qid vetoes the signed GO" "$OUT" "unread ui-not-judged"

rm -rf "${HANDOVER_DIR:?}"/*
ui_verdict "$HEAD" ui1 GO "$UI_OK"
mkdir -p scripts/lib
printf 'touch "%s/planted-ran"\n' "$SUITE" > scripts/lib/load-dotenv.sh
OUT="$( unset HANDOVER_DIR; bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" 2>&1 )"
rm -f scripts/lib/load-dotenv.sh
check "26p9: a load-dotenv.sh planted in the reviewed checkout never runs" "$(ls "$SUITE/planted-ran" 2>/dev/null | wc -l | tr -d ' ')" "0"
has "26p9: and the run reached the UI check, not an early exit" "$OUT" "unread ui-not-judged"

rm -rf "${HANDOVER_DIR:?}"/*
ui_verdict "$HEAD" ui1 GO "$UI_OK"
ui_verdict "$HEAD" ui3 NO-GO $'class: other\nclass-reason: fixture\nplaywright-e2e: fail'
chmod 000 "$HANDOVER_DIR"/*/*/verdicts/ui3/judge.md
if [ -r "$(echo "$HANDOVER_DIR"/*/*/verdicts/ui3/judge.md)" ]; then
    pass "26p10: skipped, the mode-000 verdict is still readable here (root), so the fixture cannot be made unreadable"
else
    run
    has "26p10: an unreadable verdict file makes the scan fail closed, never a partial clear" "$OUT" "unread ui-not-judged"
fi
chmod 600 "$HANDOVER_DIR"/*/*/verdicts/ui3/judge.md

rm -rf "${HANDOVER_DIR:?}"/*
ui_verdict "$C0" ui1 GO "$UI_OK"
run
has "26p7: a signed GO for another head does not clear ui-not-judged" "$OUT" "unread ui-not-judged"
rm -rf "${HANDOVER_DIR:?}"/*

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 macos-only; pr_end
run
has "26w: a waiver class is unread in this slice, never a pass" "$OUT" "unread waiver-not-judged macos-only"

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
side before "nap=3917"
side after1 "nap=3917"
side after2 "nap=3917"
mode_file "observe
"
bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" > "$SUITE/term.out" 2>&1 &
cpid=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [ "$(wc -l < "$STUB_LOG" | tr -d ' ')" -ge 3 ] && break; sleep 0.3; done
kill -TERM "$cpid" 2>/dev/null
wait "$cpid" 2>/dev/null
sleep 0.5
left=$(pgrep -x -f "sleep 3917" | wc -l | tr -d ' ')
check "26be: TERM leaves no side process alive" "$left" "0"
check "26be: and removes the scratch dir" "$(find "$SUITE" -maxdepth 1 -name 'check26.*' | wc -l | tr -d ' ')" "0"  # gnu-ok: BSD find has -maxdepth

reset_sides
git checkout -q --detach "$C0"; git clean -fdq
put scripts/x/run.sh "echo changed"; put scripts/x/new.sh "n"; git add -A; git commit -q -m "feat: one"
ORIG=$(git rev-parse HEAD)
git revert --no-edit "$ORIG" >/dev/null
git update-ref refs/remotes/origin/main "$ORIG"
REVERT_HEAD=$(git rev-parse HEAD)
git diff --name-status -M -z "$ORIG" "$REVERT_HEAD" > "$SUITE/names"
HEAD="$REVERT_HEAD"
BASE="$ORIG" run
BASE=""
has "26y: a single-commit revert of a main commit passes by path class" "$OUT" "[PASS] 26. not required (revert of a main commit)"
git update-ref refs/remotes/origin/main "$C0"

reset_sides
mode_file ""
git checkout -q --detach "$C0"; git clean -fdq
put scripts/x/ws.sh "  echo a"; git add -A; git commit -q -m "chore: ws base"
WSB=$(git rev-parse HEAD)
put scripts/x/ws.sh "  echo b"; git add -A; git commit -q -m "feat: ws"
WSO=$(git rev-parse HEAD)
git revert --no-edit --no-commit "$WSO" >/dev/null
put scripts/x/ws.sh "echo a"
git add -A; git commit -q -m "Revert ws" -m "This reverts commit $WSO."
WSR=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$WSO"
git diff --name-status -M -z "$WSO" "$WSR" > "$SUITE/names"
HEAD="$WSR"
BASE="$WSO" run
BASE=""
lacks "26bo: a revert that also changes whitespace is not exempt" "$OUT" "revert of a main commit"
has "26bo: and is judged on its merits" "$OUT" "[FAIL] 26. no driver"
git update-ref refs/remotes/origin/main "$C0"

git checkout -q --detach "$C0"; git clean -fdq
put scripts/x/nl.sh "a"; git add -A; git commit -q -m "chore: nl base"
put scripts/x/nl.sh "b"; git add -A; git commit -q -m "feat: nl"
NLO=$(git rev-parse HEAD)
git revert --no-edit --no-commit "$NLO" >/dev/null
printf 'a' > scripts/x/nl.sh
git add -A; git commit -q -m "Revert nl" -m "This reverts commit $NLO."
NLR=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$NLO"
git diff --name-status -M -z "$NLO" "$NLR" > "$SUITE/names"
HEAD="$NLR"
BASE="$NLO" run
BASE=""
lacks "26bo2: a revert that drops the final newline is not exempt" "$OUT" "revert of a main commit"
git update-ref refs/remotes/origin/main "$C0"

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; pr_end
printf 'T\0scripts/x/run.sh\0' > "$SUITE/names"
run
has "26bp: a type-change runtime row is judged, not dropped" "$OUT" "[FAIL] 26. no driver"

pr_begin; git rm -q data/a.json; drv 9001 data; pr_end
side after1 "opened='scripts/x/keep.sh'"
side after2 "opened='scripts/x/keep.sh'"
run
has "26bq: a deletions-only data PR FAILs" "$OUT" "deletions-only data PR"

OUT="$(timeout 10 bash "$CHECK" --pr 7 --anchor "$A" --git-dir "$GD" --head 2>&1)"; RC=$?  # gnu-ok: Linux-only suite
check "26br: a trailing option without a value ends instead of looping" "$([ "$RC" -ne 124 ] && echo ended)" "ended"
OUT="$(timeout 10 bash "$CHECK" --pr 7 --head nothex --names "$SUITE/names" --anchor "$A" --git-dir "$GD" 2>&1)"; RC=$?  # gnu-ok: Linux-only suite
has "26bs: a bad head with an explicit git dir reports usage" "$OUT" "usage (--head needs 40 hex)"
lacks "26bs: and hits no unbound variable" "$OUT" "unbound"

reset_sides
git checkout -q --detach "$C0"; git clean -fdq
put scripts/x/hs.sh "$(printf '[a]\nx=1\n[b]\nx=2')"; git add -A; git commit -q -m "chore: hs base"
put scripts/x/hs.sh "$(printf '[a]\nx=2\n[b]\nx=2')"; git add -A; git commit -q -m "feat: hs"
HSO=$(git rev-parse HEAD)
put scripts/x/hs.sh "$(printf '[a]\nx=2\n[b]\nx=1')"; git add -A; git commit -q -m "Revert hs" -m "This reverts commit $HSO."
HSR=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$HSO"
git diff --name-status -M -z "$HSO" "$HSR" > "$SUITE/names"
HEAD="$HSR"
BASE="$HSO" run
BASE=""
lacks "26bu: a revert applied to the wrong section is not exempt" "$OUT" "revert of a main commit"
has "26bu: and is judged on its merits" "$OUT" "[FAIL] 26. no driver"
git update-ref refs/remotes/origin/main "$C0"

reset_sides
git checkout -q --detach "$C0"; git clean -fdq
printf 'a\0b\n' > scripts/x/bin.sh; git add -A; git commit -q -m "chore: bin base"
printf 'a\0c\n' > scripts/x/bin.sh; git add -A; git commit -q -m "feat: bin"
BNO=$(git rev-parse HEAD)
git revert --no-edit "$BNO" >/dev/null
BNR=$(git rev-parse HEAD)
git update-ref refs/remotes/origin/main "$BNO"
git diff --name-status -M -z "$BNO" "$BNR" > "$SUITE/names"
HEAD="$BNR"
BASE="$BNO" run
BASE=""
has "26bx: a revert of a binary change is exempt" "$OUT" "[PASS] 26. not required (revert of a main commit)"
git update-ref refs/remotes/origin/main "$C0"

reset_sides
git checkout -q --detach "$C0"; git clean -fdq
put scripts/x/rn.sh "$(printf 'l1\nl2\nl3\nl4\nl5\nl6')"; drv 9001 fix; git add -A; git commit -q -m "chore: rn base"
RNB=$(git rev-parse HEAD)
git mv scripts/x/rn.sh scripts/x/rn2.sh
printf 'l7\n' >> scripts/x/rn2.sh
git add -A; git commit -q -m "fix: rename and edit"
HEAD=$(git rev-parse HEAD)
git diff --name-status -M -z "$RNB" "$HEAD" > "$SUITE/names"
side before "opened='scripts/x/rn2.sh'"
side after1 "opened='scripts/x/rn2.sh'"
side after2 "opened='scripts/x/rn2.sh'"
BASE="$RNB" run
has "26bv: a renamed and edited fix whose Before never opened the old path FAILs" "$OUT" "base never reached the changed code"
side before "opened='scripts/x/rn.sh'"
BASE="$RNB" run
BASE=""
has "26bv: and passes when Before opened the old path" "$OUT" "[PASS] 26. verified: fix"

if [ "$(id -u)" -ne 0 ]; then
    chmod 000 "$SUITE/names"
    OUT="$(bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --names "$SUITE/names" --anchor "$A" --git-dir "$GD" 2>&1)"; RC=$?
    chmod 644 "$SUITE/names"
    has "26bw: an unreadable names file is unread, not not-required" "$OUT" "usage (--names needs a file)"
fi

reset_sides
mode_file ""
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
fix_sides
PWN="$SUITE/pwned"; rm -f "$PWN"
OUT="$(bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" --git-dir "$GD" --deadline-at "a[\$(touch $PWN)]" 2>&1)"; RC=$?
has "26ca: a non-numeric --deadline-at is refused before any arithmetic" "$OUT" "usage (--deadline-at needs digits)"
check "26ca: and the injected command never ran" "$([ -e "$PWN" ] && echo ran || echo absent)" "absent"

reset_sides
fix_sides
mkdir -p "$GD/verify"
( flock 9; : > "$SUITE/locked"; while [ ! -e "$SUITE/release" ]; do sleep 0.1; done ) 9>>"$LEDGER" &
HOLD=$!
for _ in $(seq 1 50); do [ -e "$SUITE/locked" ] && break; sleep 0.1; done
bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" --git-dir "$GD" > "$SUITE/lock.out" 2>&1 &
HELPER=$!
for _ in $(seq 1 200); do [ "$(wc -l < "$STUB_LOG" | tr -d ' ')" -ge 3 ] && break; sleep 0.1; done
sleep 1
check "26cc: no ledger row is written while another check holds the ledger lock" "$(wc -l < "$LEDGER" | tr -d ' ')" "0"
: > "$SUITE/release"
wait "$HOLD"; wait "$HELPER"
rm -f "$SUITE/locked" "$SUITE/release"
check "26cc: the ledger row lands once the lock is free" "$(wc -l < "$LEDGER" | tr -d ' ')" "1"

reset_sides
TITLE="feat(x): [TEST-9001] thing"
pr_begin; put 'scripts/x/q"b.sh' "echo q"; put scripts/x/run.sh "echo changed"; drv 9001 feature; pr_end
fix_sides
run
has "26cd: a path with a double quote keeps its real name" "$OUT" 'added file scripts/x/q"b.sh was never opened by the After run'
pr_begin; put "scripts/x/n"$'\n'"l.sh" "echo n"; put scripts/x/run.sh "echo changed"; drv 9001 feature; pr_end
run
has "26cd: a path with a newline is unread, not misread" "$OUT" "unread names-newline-in-path"
TITLE="fix(x): [TEST-9001] thing"

reset_sides
mode_file ""
printf 'M' > "$SUITE/names"
run
has "26ce: a bare status with no NUL is truncated, not an empty diff" "$OUT" "unread names-truncated"
printf 'A\0scripts/x/new.sh\0M' > "$SUITE/names"
run
has "26ce: a valid record followed by a bare status is truncated" "$OUT" "unread names-truncated"
printf 'A\0scripts/x/new.sh' > "$SUITE/names"
run
has "26ce: a path with no closing NUL is truncated" "$OUT" "unread names-truncated"

reset_sides
mkdir -p "$SUITE/noflock"
ln -s /usr/bin/* "$SUITE/noflock/" 2>/dev/null  # swallow-ok: a duplicate name in the farm is harmless
rm -f "$SUITE/noflock/flock"
ln -sf "$(command -v node)" "$SUITE/noflock/node"
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
fix_sides
OUT="$(PATH="$SUITE/noflock" bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" 2>&1)"; RC=$?
has "26cf: no flock fails closed as unread" "$OUT" "[FAIL] 26. unread no-flock"
check "26cf: and exits 1 in enforce" "$RC" "1"
check "26cf: no side ran" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"
check "26cf: nothing was written without the lock" "$([ -e "$LEDGER" ] || [ -d "$GD/verify/$HEAD" ] && echo written || echo none)" "none"

reset_sides
mkdir -p "$SUITE/sortfail"
printf '#!/bin/sh\nexit 2\n' > "$SUITE/sortfail/sort"; chmod +x "$SUITE/sortfail/sort"
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
fix_sides
OUT="$(PATH="$SUITE/sortfail:$PATH" bash "$CHECK" --pr 7 --head "$HEAD" --base "$PRB" --title "$TITLE" --keys "$KEYS" --names "$SUITE/names" --anchor "$A" --proof-dir "$MIRROR" 2>&1)"; RC=$?
has "26cg: a failed sort on a runtime PR is unread, not not-required" "$OUT" "[FAIL] 26. unread required-runtime"
check "26cg: and never reads as not required" "$(grep -c 'not required' <<<"$OUT")" "0"
check "26cg: and exits 1 in enforce" "$RC" "1"
check "26cg: no side ran" "$(wc -l < "$STUB_LOG" | tr -d ' ')" "0"


KEEP=1
sides_ran() { sort "$STUB_LOG.sides" | tr '\n' ' '; }
fresh_pass() {
    reset_sides
    pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
    fix_sides
    run
    has "spot setup: the full run passes and signs a receipt" "$OUT" "[PASS] 26. verified: fix"
    : > "$STUB_LOG"; : > "$STUB_LOG.sides"
}
fresh_pass
run
has "26sp1: a pass receipt is spot-checked and still passes" "$OUT" "[PASS] 26. verified: fix"
check "26sp1: two sides re-ran, not three" "$(wc -l < "$STUB_LOG.sides" | tr -d ' ')" "2"
has "26sp1: Before is always one of them" "$(sides_ran)" "before"
case "$(sides_ran)" in *after1*|*after2*) pass "26sp1: the other is an After side" ;; *) bad "26sp1: the other side is not an After: $(sides_ran)" ;; esac

fresh_pass
side before "transcript='EVIDENCE-CLAIM fails: another setup'" "opened='scripts/x/run.sh'"
run
has "26sp2: a Before transcript that only differs is not compared" "$OUT" "[PASS] 26. verified: fix"
check "26sp2: so the receipt still stood and only two sides re-ran" "$(wc -l < "$STUB_LOG.sides" | tr -d ' ')" "2"

fresh_pass
side after1 "transcript='EVIDENCE-CLAIM holds changed'" "opened='scripts/x/run.sh'"
side after2 "transcript='EVIDENCE-CLAIM holds changed'" "opened='scripts/x/run.sh'"
run
has "26sp3: a differing After transcript is a receipt mismatch" "$OUT" "receipt-mismatch"
check "26sp3: and a full run decides: two spot sides plus three" "$(wc -l < "$STUB_LOG.sides" | tr -d ' ')" "5"
has "26sp3: and it still passes on its own merits" "$OUT" "[PASS] 26. verified: fix"

fresh_pass
side before "refuse=timeout"
run
has "26sp4: a spot side that cannot run falls to a full run, which decides" "$OUT" "[FAIL] 26. unread timeout"
check "26sp4: two spot sides plus three" "$(wc -l < "$STUB_LOG.sides" | tr -d ' ')" "5"

fresh_pass
side before "opened='scripts/x/keep.sh'"
run
has "26sp5: reach is re-checked on the spot sides" "$OUT" "base never reached the changed code"
check "26sp5: and a full run decided" "$(wc -l < "$STUB_LOG.sides" | tr -d ' ')" "5"

reset_sides
pr_begin; put data/a.json '{"a":2}'; drv 9001 data; pr_end
side after1 "opened='data/a.json'"
side after2 "opened='data/a.json'"
run
has "spot data setup: a data PR passes" "$OUT" "[PASS] 26. verified: data"
: > "$STUB_LOG.sides"
run
check "26sp6: a data PR spot-checks After1 alone" "$(sides_ran)" "after1 "

fresh_pass
mv "$HOME/.config/himmel/go-hmac.key" "$HOME/.config/himmel/go-hmac.key.off"
run
mv "$HOME/.config/himmel/go-hmac.key.off" "$HOME/.config/himmel/go-hmac.key"
check "26sp7: with no signing key the receipt cannot be trusted and all three sides run" "$(wc -l < "$STUB_LOG.sides" | tr -d ' ')" "3"
has "26sp7: and the verdict still comes from the full run" "$OUT" "[PASS] 26. verified: fix"

reset_sides
pr_begin; put scripts/x/run.sh "echo changed"; drv 9001 fix; pr_end
fix_sides
side before "deferred=1" "opened='scripts/x/run.sh'"
side after1 "deferred=1" "opened='scripts/x/run.sh'"
side after2 "deferred=1" "opened='scripts/x/run.sh'"
run
has "26sp8: a deferred-linux trace passes on the first run" "$OUT" "[PASS] 26. verified: fix"
: > "$STUB_LOG.sides"
run
check "26sp8: a deferred-linux receipt is never spot-checked, all three sides re-run" "$(wc -l < "$STUB_LOG.sides" | tr -d ' ')" "3"

KEEP=""
printf '%s passed, %s failed\n' "$P" "$FAILN"
[ "$FAILN" -eq 0 ] && [ "$P" -gt 0 ]
