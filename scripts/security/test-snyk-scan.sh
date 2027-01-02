#!/usr/bin/env bash
# test-snyk-scan.sh: snyk-scan.sh preflight, Open Source + Code run, summary, exit codes and quota guard; hermetic, snyk is a stub.
# Exit: 0 = all pass, 1 = a case failed.
# shellcheck disable=SC2015  # `A && pass || fail`: pass always succeeds
set -uo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
SCAN="$DIR/snyk-scan.sh"
FIX="$DIR/fixtures"
PASSED=0; FAILED=0
pass() { echo "PASS $1"; PASSED=$((PASSED + 1)); }
fail() { echo "FAIL $1"; FAILED=$((FAILED + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$2', got '$3')"; fi; }
has() { if grep -qF -- "$2" "$3" 2>/dev/null; then pass "$1"; else fail "$1 (no '$2' in $3)"; fi; }
hasnt() {
    if [ ! -r "$3" ]; then fail "$1 ($3 is unreadable)"; return; fi
    if grep -qF -- "$2" "$3" 2>/dev/null; then fail "$1 ('$2' present in $3)"; else pass "$1"; fi
}

W="$(mktemp -d "${TMPDIR:-/tmp}/snyk-scan-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
export HOME="$W/home"; mkdir -p "$HOME"
export SNYK_TOKEN="canary-token-must-never-print"

R="$W/repo"
mkdir -p "$R/a" "$R/b" "$R/fixtures/x"
printf '{}\n' > "$R/a/package.json"; printf '{}\n' > "$R/a/package-lock.json"
printf 'flask\n' > "$R/b/requirements.txt"
printf '{}\n' > "$R/fixtures/x/package.json"
git init -q "$R"; git -C "$R" add -A
git -C "$R" -c user.name=t -c user.email=t@t commit -q -m fixture

BIN="$W/bin"; mkdir -p "$BIN"
cat > "$BIN/snyk" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >> "$STUB_DIR/calls.log"
[ "$1" = whoami ] || echo "$(ps -o nice= -p $$ | tr -d ' ') ${HIMMEL_TURN_HELD%%:*}" >> "$STUB_DIR/nice.log"
case "$1" in
    whoami)
        [ "${STUB_AUTH:-1}" = 1 ] || { echo "Authentication failed" >&2; exit 2; }
        echo "stub-user"; exit 0 ;;
    test)
        # a fork checkout carries its own canned result (snyk-stub.json + snyk-stub.rc)
        if [ -f "$PWD/snyk-stub.json" ]; then cat "$PWD/snyk-stub.json"; exit "$(cat "$PWD/snyk-stub.rc")"; fi
        cat "$STUB_OS"; exit "${STUB_OS_RC:-0}" ;;
    code)
        { find . -name .git -prune -o -type f -print; git remote get-url origin; } > "$STUB_DIR/code-saw.log" 2>&1
        if [ "$STUB_CODE" = off ]; then
            printf '{\n  "ok": false,\n  "error": "Snyk Code is not supported for your current organization: `stub-org`.",\n  "path": "%s"\n}\n' "$PWD"
            exit 2
        fi
        cat "$STUB_CODE"; exit "${STUB_CODE_RC:-0}" ;;
esac
exit 2
SH
chmod +x "$BIN/snyk"
cat > "$BIN/uv" <<'SH'
#!/usr/bin/env bash
printf '%s|%s\n' "$PWD" "$*" >> "$STUB_DIR/uv.log"
cat "$STUB_FIX/uv-export.txt"
SH
cat > "$BIN/curl" <<'SH'
#!/usr/bin/env bash
url="${*: -1}"
printf '%s\n' "$url" >> "$STUB_DIR/curl.log"
prev=""
for a in "$@"; do
    [ "$prev" = -d ] && jq -c . "${a#@}" > "$STUB_DIR/osv-body.json"
    prev="$a"
done
[ "${STUB_OSV_FAIL:-0}" = 1 ] && { echo "curl: (22) The requested URL returned error: 500" >&2; exit 22; }
case "$url" in
    */v1/querybatch) if [ -n "${STUB_OSV_BODY:-}" ]; then printf '%s\n' "$STUB_OSV_BODY"; else cat "$STUB_FIX/osv-querybatch.json"; fi ;;
    */v1/vulns/*) f="$STUB_FIX/osv-vuln-${url##*/}.json"; if [ -n "${STUB_VULN_BODY:-}" ]; then printf '%s\n' "$STUB_VULN_BODY"; else [ -f "$f" ] && cat "$f" || exit 22; fi ;;
    *) exit 22 ;;
esac
SH
chmod +x "$BIN/uv" "$BIN/curl"
export STUB_FIX="$FIX" SNYK_SCAN_OSV_URL="http://osv.stub"
export STUB_DIR="$W" HIMMEL_TURNS_DIR="$W/turns"
export PATH="$BIN:$PATH"
export SNYK_SCAN_STATE_DIR="$W/state"

run() {
    local n="$1"; shift
    OUTDIR="$W/out-$n"; rm -rf "$OUTDIR" "$SNYK_SCAN_STATE_DIR"
    OUT="$W/$n.log"; : > "$W/calls.log"
    bash "$SCAN" --repo "$R" --out-dir "$OUTDIR" --date 2026-10-23 "$@" > "$OUT" 2>&1
    RC=$?
}

export STUB_OS="$FIX/snyk-os-high.json" STUB_OS_RC=1 STUB_CODE=off
run high
check "High Open Source finding exits 1" 1 "$RC"
[ -s "$OUTDIR/2026-10-23.json" ] && pass "JSON written to out-dir/<date>.json" || fail "JSON written to out-dir/<date>.json"
[ -s "$OUTDIR/2026-10-23.summary.md" ] && pass "summary written to out-dir/<date>.summary.md" || fail "summary written"
has "summary names the High vulnerability id" "SNYK-JS-LODASH-6139239" "$OUTDIR/2026-10-23.summary.md"
has "summary counts the High finding" "high: 1" "$OUTDIR/2026-10-23.summary.md"
check "combined JSON keeps the raw Open Source result" "SNYK-JS-LODASH-6139239" "$(jq -r '.open_source[0].vulnerabilities[0].id' "$OUTDIR/2026-10-23.json")"
has "Open Source run uses --all-projects --json" "test --all-projects --json --severity-threshold=medium" "$W/calls.log"
has "scan runs from inside the repo" "$R|test" "$W/calls.log"
has "excluded dirs keep fixtures out of the quota" "--exclude=" "$W/calls.log"

export STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE=off
run clean
check "clean fixture exits 0" 0 "$RC"
check "every scan, Open Source and Code, runs in the scan place at the lowest priority" "19 scan" "$(sort -u "$W/nice.log")"

# shellcheck disable=SC2016 # expanded by the child
bash "$DIR/../lib/turns.sh" scan -- bash -c ': > "$1.up"; while [ ! -e "$1.stop" ]; do sleep 0.1; done' _ "$W/hold" &
for _ in $(seq 100); do [ ! -e "$W/hold.up" ] || break; sleep 0.1; done
( run turn; exit "$RC" ) & turn_pid=$!
for _ in $(seq 100); do ! grep -q "another scan runs on this computer; waiting" "$W/turn.log" 2>/dev/null || break; sleep 0.1; done
has "a Snyk scan says that it waits for another scan" "another scan runs on this computer; waiting" "$W/turn.log"
check "and does not start meanwhile" 0 "$(grep -c '|test' "$W/calls.log")"
: > "$W/hold.stop"
wait "$turn_pid"
check "then it runs" 0 "$?"
has "both scans ran after the wait" "|code test" "$W/calls.log"
run clean
has "clean summary says no High or Critical" "high: 0" "$OUTDIR/2026-10-23.summary.md"

has "Code not enabled reads SKIPPED not-enabled" "SKIPPED not-enabled" "$OUTDIR/2026-10-23.summary.md"
check "Code not-enabled is recorded in the JSON" "not-enabled" "$(jq -r '.code_status' "$OUTDIR/2026-10-23.json")"

export STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE="$FIX/snyk-code-high.json" STUB_CODE_RC=1
run codehigh
check "High Code finding exits 1" 1 "$RC"
has "summary names the Code rule" "javascript/DOMXSS" "$OUTDIR/2026-10-23.summary.md"
has "Code run uses code test --json" "code test --json" "$W/calls.log"

git -C "$R" remote add origin https://github.com/example/project.git
printf 'left over\n' > "$R/left-over.js"
run codeonly --code-only
check "a code-only run with a High Code finding exits 1" 1 "$RC"
check "a code-only run spends no Open Source test" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"
check "a code-only report says that the packages were not read" null "$(jq -c '.open_source' "$OUTDIR/2026-10-23.json")"
hasnt "the code scan does not run in the work folder" "$R|code test" "$W/calls.log"
has "the code scan sees the committed files" "./a/package.json" "$W/code-saw.log"
hasnt "the code scan does not see an uncommitted file" "left-over.js" "$W/code-saw.log"
has "the copy carries the project's address" "https://github.com/example/project.git" "$W/code-saw.log"
SNYK_SCAN_CODE_CAP=0 run codeonlyquota --code-only
check "a code-only run without a test left exits 2" 2 "$RC"
STUB_CODE=off run codeonlyoff --code-only
check "a code-only run with Code switched off exits 2" 2 "$RC"
rm -f "$R/left-over.js"
git -C "$R" remote remove origin

export STUB_CODE="$FIX/snyk-code-clean.json" STUB_CODE_RC=0
run codeclean
check "clean Code + clean Open Source exits 0" 0 "$RC"

cat "$OUT" "$OUTDIR"/2026-10-23.* > "$W/all-out.txt"
hasnt "SNYK_TOKEN value is never printed or written" "$SNYK_TOKEN" "$W/all-out.txt"

export STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE=off
STUB_AUTH=0 run noauth
check "unauthenticated snyk exits 2" 2 "$RC"
has "unauthenticated message names snyk auth" "snyk auth" "$OUT"
check "no scan ran without auth" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"

STUB_AUTH=0 run checkauth --check
check "--check on unauthenticated snyk exits 0" 0 "$RC"
has "--check on unauthenticated snyk prints WARN" "WARN snyk" "$OUT"

OUTDIR="$W/out-nosnyk"; rm -rf "$SNYK_SCAN_STATE_DIR"
SNYK_BIN="$W/does-not-exist" bash "$SCAN" --repo "$R" --out-dir "$OUTDIR" --date 2026-10-23 > "$W/nosnyk.log" 2>&1
check "missing snyk exits 2" 2 "$?"
has "missing snyk is named" "snyk not found" "$W/nosnyk.log"
SNYK_BIN="$W/does-not-exist" bash "$SCAN" --repo "$R" --out-dir "$OUTDIR" --check > "$W/nosnyk-check.log" 2>&1
check "--check on missing snyk exits 0" 0 "$?"
has "--check on missing snyk prints WARN" "WARN snyk" "$W/nosnyk-check.log"

: > "$W/empty.json"
STUB_OS="$W/empty.json" STUB_OS_RC=0 run emptyos
check "empty snyk test output exits 2, not a clean scan" 2 "$RC"
printf 'null\n' > "$W/null.json"
STUB_OS="$W/null.json" STUB_OS_RC=0 run nullos
check "a null snyk test result exits 2, not one clean project" 2 "$RC"
printf '"ok"\n' > "$W/scalar.json"
STUB_OS="$W/scalar.json" STUB_OS_RC=0 run scalaros
check "a scalar snyk test result exits 2" 2 "$RC"
printf '[1]\n' > "$W/arr-scalar.json"
STUB_OS="$W/arr-scalar.json" STUB_OS_RC=0 run arrscalar
check "an array holding a scalar exits 2" 2 "$RC"
printf '[null]\n' > "$W/arr-null.json"
STUB_OS="$W/arr-null.json" STUB_OS_RC=0 run arrnull
check "an array holding null exits 2" 2 "$RC"
jq -c '[., 1]' "$FIX/snyk-os-clean.json" > "$W/arr-mixed.json"
STUB_OS="$W/arr-mixed.json" STUB_OS_RC=0 run arrmixed
check "a project array with a non-object element exits 2" 2 "$RC"
printf '{"ok":false,"error":"Could not detect supported target files","path":"/example/proj"}\n' > "$W/proj-error.json"
STUB_OS="$W/proj-error.json" STUB_OS_RC=0 run projerror
check "an error entry without a vulnerabilities array exits 2, not a clean project" 2 "$RC"
jq -c '[., {"ok":false,"error":"Could not detect supported target files","path":"/x"}]' "$FIX/snyk-os-clean.json" > "$W/arr-error.json"
STUB_OS="$W/arr-error.json" STUB_OS_RC=0 run arrerror
check "an error entry without a vulnerabilities array beside a clean project exits 2" 2 "$RC"
printf '{"ok":false,"error":"Could not detect supported target files","path":"/example/proj","vulnerabilities":[]}\n' > "$W/proj-errvulns.json"
STUB_OS="$W/proj-errvulns.json" STUB_OS_RC=0 run projerrvulns
check "an error entry that also has a vulnerabilities array exits 2" 2 "$RC"
jq -c '[., {"ok":false,"error":"Could not detect supported target files","path":"/x","vulnerabilities":[]}]' "$FIX/snyk-os-clean.json" > "$W/arr-errvulns.json"
STUB_OS="$W/arr-errvulns.json" STUB_OS_RC=0 run arrerrvulns
check "an error entry with a vulnerabilities array beside a clean project exits 2" 2 "$RC"
printf '{"ok":true,"path":"/example/proj"}\n' > "$W/proj-novulns.json"
STUB_OS="$W/proj-novulns.json" STUB_OS_RC=0 run projnovulns
check "a project without a vulnerabilities array exits 2" 2 "$RC"
printf '[{"ok":true,"path":"/x","vulnerabilities":[1]}]\n' > "$W/proj-badvuln.json"
STUB_OS="$W/proj-badvuln.json" STUB_OS_RC=0 run projbadvuln
check "a jq error reading the Open Source findings exits 2" 2 "$RC"
printf '{"runs":[{"results":[1]}]}\n' > "$W/code-badrow.json"
STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE="$W/code-badrow.json" STUB_CODE_RC=0 run codebadrow
check "a jq error reading the Code findings exits 2" 2 "$RC"

OUTDIR="$W/out-quota"; rm -rf "$OUTDIR" "$SNYK_SCAN_STATE_DIR"; mkdir -p "$SNYK_SCAN_STATE_DIR"
: > "$W/calls.log"
printf '2026-10-01\topen_source\t199\n' > "$SNYK_SCAN_STATE_DIR/usage-2026-10.tsv"
bash "$SCAN" --repo "$R" --out-dir "$OUTDIR" --date 2026-10-23 > "$W/quota.log" 2>&1
check "quota guard refuses a run that would pass the cap" 2 "$?"
has "refusal names the quota" "quota" "$W/quota.log"
check "snyk test never ran past the cap" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"
[ ! -e "$OUTDIR/2026-10-23.json" ] && pass "no JSON written when the quota refuses" || fail "no JSON written when the quota refuses"

: > "$W/calls.log"
SNYK_SCAN_OS_CAP=250 bash "$SCAN" --repo "$R" --out-dir "$OUTDIR" --date 2026-10-23 > "$W/quota-raised.log" 2>&1
check "a raised cap lets the run through" 0 "$?"

: > "$W/calls.log"; rm -rf "$SNYK_SCAN_STATE_DIR"; mkdir -p "$SNYK_SCAN_STATE_DIR"
printf '2026-10-01\topen_source\t198\n' > "$SNYK_SCAN_STATE_DIR/usage-2026-10.tsv"
bash "$SCAN" --repo "$R" --out-dir "$W/out-boundary" --date 2026-10-23 > "$W/boundary.log" 2>&1
check "the estimate excludes fixtures dirs (198 + 2 = cap, allowed)" 0 "$?"

rm -rf "$SNYK_SCAN_STATE_DIR"; mkdir -p "$SNYK_SCAN_STATE_DIR"
printf '2026-09-30\topen_source\t199\n' > "$SNYK_SCAN_STATE_DIR/usage-2026-09.tsv"
bash "$SCAN" --repo "$R" --out-dir "$W/out-month" --date 2026-10-23 > "$W/month.log" 2>&1
check "last month's usage does not count" 0 "$?"

printf 'boom\n' > "$W/bad-code.json"
export STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE="$W/bad-code.json" STUB_CODE_RC=2
run codeerr
check "a failed Code scan (not a skip) exits 2" 2 "$RC"
check "the failed Code scan is recorded as error" "error" "$(jq -r '.code_status' "$OUTDIR/2026-10-23.json")"
export STUB_CODE=off STUB_CODE_RC=0

printf 'x\n' > "$W/not-a-dir"
: > "$W/calls.log"
SNYK_SCAN_STATE_DIR="$W/not-a-dir/state" bash "$SCAN" --repo "$R" --out-dir "$W/out-nostate" --date 2026-10-23 > "$W/nostate.log" 2>&1
check "an unwritable usage ledger refuses the run" 2 "$?"
has "refusal names the ledger" "usage" "$W/nostate.log"
check "no scan ran with an unwritable ledger" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"

mkdir -p "$W/ro-state"
printf '2026-10-01\topen_source\t1\n' > "$W/ro-state/usage-2026-10.tsv"; chmod 444 "$W/ro-state/usage-2026-10.tsv"
: > "$W/calls.log"
SNYK_SCAN_STATE_DIR="$W/ro-state" bash "$SCAN" --repo "$R" --out-dir "$W/out-ro" --date 2026-10-23 > "$W/rostate.log" 2>&1
check "a read-only usage ledger refuses the run" 2 "$?"
has "read-only refusal names the ledger" "usage" "$W/rostate.log"
check "no scan ran with a read-only ledger" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"

rm -rf "$SNYK_SCAN_STATE_DIR"
bash "$SCAN" --repo "$R" --out-dir "$W/out-usage" --date 2026-10-23 > "$W/usage.log" 2>&1
check "usage ledger counts one Open Source test per project" 1 "$(awk -F'\t' '$2=="open_source"{s+=$3} END{print s+0}' "$SNYK_SCAN_STATE_DIR/usage-2026-10.tsv")"

mkfork() {
    local d="$W/forks/$1"; mkdir -p "$d"; git init -q -b main "$d"
    cp "$2" "$d/snyk-stub.json"; echo "$3" > "$d/snyk-stub.rc"; printf '{}\n' > "$d/package.json"
    [ -z "${4:-}" ] || : > "$d/uv.lock"
    git -C "$d" add -A; git -C "$d" -c user.name=t -c user.email=t@t commit -q -m fork
}
mkfork vulnfork "$FIX/snyk-os-high.json" 1 uv
mkfork cleanfork "$FIX/snyk-os-clean.json" 0
mkfork uvfork "$FIX/snyk-os-clean.json" 0 uv
mkfork fixedfork "$FIX/snyk-os-high.json" 1
git -C "$W/forks/fixedfork" tag pinned
cp "$FIX/snyk-os-clean.json" "$W/forks/fixedfork/snyk-stub.json"; echo 0 > "$W/forks/fixedfork/snyk-stub.rc"
git -C "$W/forks/fixedfork" -c user.name=t -c user.email=t@t commit -q -am "upstream fixed it"
U="file://$W/forks"
export SNYK_SCAN_FORKS="vulnfork|$U/vulnfork|main|up
cleanfork|$U/cleanfork|main|-
fixedfork|$U/fixedfork|pinned|up"
export STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE=off
: > "$W/uv.log"; : > "$W/curl.log"
run forks --forks
FJ="$OUTDIR/2026-10-23.forks.json"; FS="$OUTDIR/2026-10-23.forks.summary.md"
check "a High finding in any fork exits 1" 1 "$RC"
[ -s "$FJ" ] && [ -s "$FS" ] && pass "forks JSON and summary written" || fail "forks JSON and summary written"
for f in vulnfork cleanfork fixedfork; do has "summary has a section for $f" "## $f" "$FS"; done
check "vulnfork lists the planted Open Source High" 1 "$(jq '[.[] | select(.name=="vulnfork") | .findings[] | select(.id=="SNYK-JS-LODASH-6139239")] | length' "$FJ")"
check "uv.lock findings come from osv.dev (High + the alias-merged Moderate)" "GHSA-9hjg-9r4m-mvj7 GHSA-x84v-xcm2-53pg" \
    "$(jq -r '[.[] | select(.name=="vulnfork") | .findings[] | select(.target=="uv.lock") | .id] | sort | join(" ")' "$FJ")"
check "the osv.dev High keeps its severity" high "$(jq -r '.[] | select(.name=="vulnfork") | .findings[] | select(.id=="GHSA-x84v-xcm2-53pg") | .severity' "$FJ")"
hasnt "a PYSEC alias of a listed GHSA is not a second row" PYSEC-2026-1872 "$FS"
has "uv.lock is exported with uv, frozen" "export --frozen" "$W/uv.log"
has "osv.dev is queried in one batch" "/v1/querybatch" "$W/curl.log"
has "the batch asks for the PyPI ecosystem" '"ecosystem":"PyPI"' "$W/osv-body.json"
has "the batch carries the exported version" '"version":"2.19.0"' "$W/osv-body.json"
check "0-row control: the clean fork has no findings" 0 "$(jq '.[] | select(.name=="cleanfork") | .findings | length' "$FJ")"
check "0-row control: the clean fork scanned ok" ok "$(jq -r '.[] | select(.name=="cleanfork") | .status' "$FJ")"
check "a fork carrying its own delta is not compared with upstream" none "$(jq -r '.[] | select(.name=="cleanfork") | .upstream' "$FJ")"
check "a finding still on upstream HEAD is not fixed upstream" no "$(jq -r '.[] | select(.name=="vulnfork") | .findings[] | select(.id=="SNYK-JS-LODASH-6139239") | .fixed_upstream' "$FJ")"
check "a finding gone from upstream HEAD is fixed upstream" yes "$(jq -r '.[] | select(.name=="fixedfork") | .findings[] | select(.id=="SNYK-JS-LODASH-6139239") | .fixed_upstream' "$FJ")"
check "the pinned ref, not HEAD, is what is scanned" "pinned" "$(jq -r '.[] | select(.name=="fixedfork") | .ref' "$FJ")"
check "usage ledger counts one Open Source test per scanned project, upstream scans included" "$(grep -c '^[^|]*|test' "$W/calls.log")" \
    "$(awk -F'\t' '$2=="open_source"{s+=$3} END{print s+0}' "$SNYK_SCAN_STATE_DIR/usage-2026-10.tsv")"
cat "$OUT" "$FJ" "$FS" > "$W/forks-out.txt"
hasnt "SNYK_TOKEN value never reaches the forks output" "$SNYK_TOKEN" "$W/forks-out.txt"

export SNYK_SCAN_FORKS="cleanfork|$U/cleanfork|main|-"
run forksclean --forks
check "a fork set with no High or Critical exits 0" 0 "$RC"
has "clean forks summary reports high: 0" "high: 0" "$OUTDIR/2026-10-23.forks.summary.md"

export SNYK_SCAN_FORKS="badref|$U/cleanfork|nosuchref|-
cleanfork|$U/cleanfork|main|-"
run forksbadref --forks
check "a ref that cannot be fetched exits 2" 2 "$RC"
check "the bad fork is recorded as error" error "$(jq -r '.[] | select(.name=="badref") | .status' "$OUTDIR/2026-10-23.forks.json")"
check "the other forks are still scanned" ok "$(jq -r '.[] | select(.name=="cleanfork") | .status' "$OUTDIR/2026-10-23.forks.json")"

export SNYK_SCAN_FORKS="uvfork|$U/uvfork|main|-"
SNYK_SCAN_UV="$W/no-uv" run forksnouv --forks
check "a uv.lock with no uv exits 2, not a clean fork" 2 "$RC"
has "the missing uv is named" "uv not found" "$OUTDIR/2026-10-23.forks.summary.md"
STUB_OSV_FAIL=1 run forksosvfail --forks
check "an osv.dev failure exits 2, not a clean fork" 2 "$RC"
STUB_OSV_BODY='{"results":[]}' run forksosvshort --forks
check "an osv.dev reply with fewer results than queries exits 2, not a clean fork" 2 "$RC"
has "the short osv.dev reply is named" "osv.dev" "$OUTDIR/2026-10-23.forks.summary.md"
STUB_OSV_BODY='{"results":[{"vulns":[{"id":"GHSA-x84v-xcm2-53pg"}],"next_page_token":"abc"},{}]}' run forksosvpaged --forks
check "an osv.dev reply with a next page exits 2, not a partial answer" 2 "$RC"
STUB_OSV_BODY='{"results":[null,{}]}' run forksosvnull --forks
check "an osv.dev reply with a null result exits 2, not a clean fork" 2 "$RC"
STUB_OSV_BODY='{"results":[{"vulns":false},{}]}' run forksosvbadvulns --forks
check "an osv.dev result whose vulns is not an array exits 2, not a clean fork" 2 "$RC"
STUB_VULN_BODY='{"id":"GHSA-other"}' run forksosvbadadv --forks
check "an osv.dev advisory with no matching id exits 2, not a default-medium finding" 2 "$RC"
mkfork buildfork "$FIX/snyk-os-clean.json" 0
git -C "$W/forks/buildfork" tag pinned
: > "$W/forks/buildfork/build.gradle"
git -C "$W/forks/buildfork" add -A; git -C "$W/forks/buildfork" -c user.name=t -c user.email=t@t commit -q -m "upstream adds a build"
export SNYK_SCAN_FORKS="buildfork|$U/buildfork|pinned|up"
: > "$W/calls.log"
run forksbuild --forks
check "an upstream HEAD with a build file is skipped, not scanned" skipped "$(jq -r '.[] | select(.name=="buildfork") | .upstream' "$OUTDIR/2026-10-23.forks.json")"
check "a skipped upstream does not fail a clean pinned fork" 0 "$RC"
has "the skip names the build file" "build.gradle" "$OUTDIR/2026-10-23.forks.summary.md"
check "only the pinned ref was scanned" 1 "$(grep -c '^[^|]*|test' "$W/calls.log")"
mkfork bigfork "$FIX/snyk-os-clean.json" 0
git -C "$W/forks/bigfork" tag pinned
: > "$W/forks/bigfork/Package.swift"
for i in $(seq 1 1500); do : > "$W/forks/bigfork/z$(printf '%0200d' "$i")"; done
git -C "$W/forks/bigfork" add -A; git -C "$W/forks/bigfork" -c user.name=t -c user.email=t@t commit -q -m "upstream adds a build and many files"
export SNYK_SCAN_FORKS="bigfork|$U/bigfork|pinned|up"
: > "$W/calls.log"
run forksbig --forks
check "the long-list scan exits successfully" 0 "$RC"
check "a build file before a long file list still skips the upstream scan" skipped "$(jq -r '.[] | select(.name=="bigfork") | .upstream' "$OUTDIR/2026-10-23.forks.json")"
check "the long-list upstream was not scanned" 1 "$(grep -c '^[^|]*|test' "$W/calls.log")"
mkfork utffork "$FIX/snyk-os-clean.json" 0
git -C "$W/forks/utffork" tag pinned
mkdir "$W/forks/utffork/café"; : > "$W/forks/utffork/café/pom.xml"
git -C "$W/forks/utffork" add -A; git -C "$W/forks/utffork" -c user.name=t -c user.email=t@t commit -q -m "upstream adds a non-ASCII build dir"
export SNYK_SCAN_FORKS="utffork|$U/utffork|pinned|up"
: > "$W/calls.log"
run forksutf --forks
check "the non-ASCII scan exits successfully" 0 "$RC"
check "a build file under a non-ASCII dir still skips the upstream scan" skipped "$(jq -r '.[] | select(.name=="utffork") | .upstream' "$OUTDIR/2026-10-23.forks.json")"
check "the non-ASCII upstream was not scanned" 1 "$(grep -c '^[^|]*|test' "$W/calls.log")"
mkfork nlfork "$FIX/snyk-os-clean.json" 0
git -C "$W/forks/nlfork" tag pinned
: > "$W/forks/nlfork/$(printf 'notes\npom.xml')"
git -C "$W/forks/nlfork" add -A; git -C "$W/forks/nlfork" -c user.name=t -c user.email=t@t commit -q -m "upstream adds a newline filename"
nlname="$(printf 'notes\npom.xml')"
nlhead="$(git -C "$W/forks/nlfork" ls-tree -r --name-only -z HEAD | tr '\0' '|')"
case "$nlhead" in *"$nlname|"*) nlin=1 ;; *) nlin=0 ;; esac
check "the newline filename is committed at HEAD" 1 "$nlin"
export SNYK_SCAN_FORKS="nlfork|$U/nlfork|pinned|up"
: > "$W/calls.log"
run forksnl --forks
check "the newline-name scan exits successfully" 0 "$RC"
check "a newline in one filename does not fake a build file" scanned "$(jq -r '.[] | select(.name=="nlfork") | .upstream' "$OUTDIR/2026-10-23.forks.json")"
mkfork pinbuild "$FIX/snyk-os-high.json" 1
: > "$W/forks/pinbuild/build.gradle"
git -C "$W/forks/pinbuild" add -A; git -C "$W/forks/pinbuild" -c user.name=t -c user.email=t@t commit -q -m "pinned tree holds a build"
git -C "$W/forks/pinbuild" tag pinned
export SNYK_SCAN_FORKS="pinbuild|$U/pinbuild|pinned|-"
: > "$W/calls.log"
run forkspin --forks
check "a pinned tree with a build file exits successfully" 0 "$RC"
check "snyk never runs on a pinned tree with a build file" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"
check "the pinned skip keeps the fork status ok" ok "$(jq -r '.[] | select(.name=="pinbuild") | .status' "$OUTDIR/2026-10-23.forks.json")"
has "the pinned skip names the build file" "build.gradle" "$OUTDIR/2026-10-23.forks.summary.md"
mkfork mixfork "$FIX/snyk-os-clean.json" 0
git -C "$W/forks/mixfork" tag pinned
: > "$W/forks/mixfork/mix.exs"
git -C "$W/forks/mixfork" add -A; git -C "$W/forks/mixfork" -c user.name=t -c user.email=t@t commit -q -m "upstream adds mix.exs"
export SNYK_SCAN_FORKS="mixfork|$U/mixfork|pinned|up"
: > "$W/calls.log"
run forksmix --forks
check "an upstream HEAD with a mix.exs is skipped" skipped "$(jq -r '.[] | select(.name=="mixfork") | .upstream' "$OUTDIR/2026-10-23.forks.json")"
export SNYK_SCAN_FORKS="vulnfork|$U/vulnfork|main|up"
: > "$W/calls.log"
run forksnoup --forks --no-upstream
check "--no-upstream still gates on the pinned ref" 1 "$RC"
check "--no-upstream does not scan upstream HEAD" off "$(jq -r '.[] | select(.name=="vulnfork") | .upstream' "$OUTDIR/2026-10-23.forks.json")"
check "--no-upstream leaves the fixed-upstream column unknown" unknown "$(jq -r '[.[] | select(.name=="vulnfork") | .findings[].fixed_upstream] | unique | join(",")' "$OUTDIR/2026-10-23.forks.json")"
check "--no-upstream runs one snyk test for the fork" 1 "$(grep -c '^[^|]*|test' "$W/calls.log")"
export SNYK_SCAN_FORKS="cleanfork|$U/cleanfork|main|up
uvfork|$U/uvfork|main|-"
rm -rf "$SNYK_SCAN_STATE_DIR" "$W/out-forksfull"; mkdir -p "$SNYK_SCAN_STATE_DIR"; : > "$W/calls.log"
ln -s /dev/full "$SNYK_SCAN_STATE_DIR/usage-2026-10.tsv"
bash "$SCAN" --forks --repo "$R" --out-dir "$W/out-forksfull" --date 2026-10-23 > "$W/forksfull.log" 2>&1
check "a ledger write that fails mid-run exits 2" 2 "$?"
check "no fork is scanned after the ledger write failed" 1 "$(grep -c '^[^|]*|test' "$W/calls.log")"
rm -f "$SNYK_SCAN_STATE_DIR/usage-2026-10.tsv"
export SNYK_SCAN_FORKS="uvfork|$U/uvfork|main|-"
SNYK_SCAN_OS_CAP=0 run forksquota --forks
check "the quota cap refuses a forks run" 2 "$RC"
has "quota refusal names the cap" "monthly quota" "$OUT"
check "no fork was scanned past the cap" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"
export SNYK_SCAN_FORKS="cleanfork|$U/cleanfork|main|-
uvfork|$U/uvfork|main|-"
rm -f "$SNYK_SCAN_STATE_DIR/usage-2026-10.tsv" "$OUTDIR/2026-10-23.forks.json" "$OUTDIR/2026-10-23.forks.summary.md"
SNYK_SCAN_OS_CAP=1 run forksquotalate --forks
check "a quota refusal on a later fork exits 2" 2 "$RC"
has "the report is still written when the quota stops a later fork" "monthly quota" "$OUTDIR/2026-10-23.forks.summary.md"
has "the fork scanned before the quota stop is in the report" "cleanfork" "$OUTDIR/2026-10-23.forks.summary.md"

unset SNYK_SCAN_FORKS
run forksnopins --forks
check "a checkout without the pin files exits 2" 2 "$RC"
has "the missing pin is named" "qmd" "$OUT"

export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0="url.file://$W/no-such-host/.insteadOf" GIT_CONFIG_VALUE_0="https://github.com/"
GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 run forksbuiltin --forks --no-upstream --repo "$(cd "$DIR/../.." && pwd)"
unset GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
check "the built-in fork table builds from this checkout's pins" "qmd claude-hud" \
    "$(jq -r '[.[].name] | join(" ")' "$OUTDIR/2026-10-23.forks.json" 2>/dev/null)"

CAD="$DIR/snyk-scan-cadence.sh"
export CADENCE_ALERT_FILE="$W/alerts.log" CADENCE_ALERT_DEDUPE_DIR="$W/alert-sent"
export CADENCE_ALERT_SEND_CMD="$W/send.sh"
# shellcheck disable=SC2016  # the stub scripts keep their own $ literal
printf '#!/usr/bin/env bash\necho "$1" >> "%s/sent.log"\n' "$W" > "$W/send.sh"; chmod +x "$W/send.sh"
# shellcheck disable=SC2016  # the stub scan keeps its own $ literal
printf '#!/usr/bin/env bash\necho "stub-scan $*"\nexit "$(cat "%s/scan.rc")"\n' "$W" > "$W/scan.sh"; chmod +x "$W/scan.sh"
export SNYKCAD_SCAN="$W/scan.sh"
export SNYK_SCAN_STATE_DIR="$W/cad-state"

echo 1 > "$W/scan.rc"
bash "$CAD" run --repo "$R" > "$W/cad-run1.log" 2>&1
check "cadence run with a High finding exits 1" 1 "$?"
has "High finding raises the shared alert" "snyk-scan high-findings" "$W/alerts.log"
has "the alert reaches the sender" "snyk-scan" "$W/sent.log"
has "the scan was handed the repo" "stub-scan --repo $R" "$W/cad-run1.log"

echo 0 > "$W/scan.rc"
bash "$CAD" run --repo "$R" > "$W/cad-run2.log" 2>&1
check "cadence run on a clean scan exits 0" 0 "$?"
[ ! -e "$W/alert-sent/snyk-scan.high-findings" ] && pass "a clean run clears the alert sentinel" || fail "a clean run clears the alert sentinel"

echo 2 > "$W/scan.rc"
bash "$CAD" run --repo "$R" > "$W/cad-run3.log" 2>&1
check "cadence run with a failed scan exits 1" 1 "$?"
has "failed scan raises scan-rc-2" "snyk-scan scan-rc-2" "$W/alerts.log"

cat > "$W/audit.sh" <<'SH'
#!/usr/bin/env bash
echo "stub-audit $*"
exit "$(cat "$STUB_DIR/audit.rc")"
SH
printf 'import os, sys\nprint("stub-medium", *sys.argv[1:])\nsys.exit(int(open(os.environ["STUB_DIR"] + "/medium.rc").read()))\n' > "$W/medium.py"
mkdir -p "$W/reports"; echo '{}' > "$W/reports/2026-10-22.json"; echo '{}' > "$W/reports/2026-10-23.json"; echo 0 > "$W/medium.rc"
export SNYKCAD_AUDIT="$W/audit.sh" SNYKCAD_MEDIUM="$W/medium.py" SNYK_SCAN_OUT_DIR="$W/reports"
today="$(date +%w)"; other=$(((today + 1) % 7))
echo 1 > "$W/scan.rc"; echo 0 > "$W/audit.rc"
: > "$W/alerts.log"
bash "$CAD" run --repo "$R" --nightly "$other" --ticket ACME-7 > "$W/night1.log" 2>&1
check "a nightly run exits 0 when the audit has read the findings" 0 "$?"
has "a nightly run scans the code only" "stub-scan --repo $R --code-only" "$W/night1.log"
has "a nightly run hands the report to the audit" "stub-audit run --repo $R" "$W/night1.log"
has "a nightly run has the newest report read by the second model" "stub-medium night $R $W/reports/2026-10-23.json $SNYK_SCAN_STATE_DIR ACME-7" "$W/night1.log"
check "the second model reads before the audit rings" "stub-medium stub-audit " "$(grep -oE '^stub-(medium|audit)' "$W/night1.log" | tr '\n' ' ')"
bash "$CAD" run --repo "$R" --nightly "$other" > "$W/night0.log" 2>&1
check "a nightly run without a ticket is refused" 64 "$?"
hasnt "a nightly run leaves the alarm about findings to the audit" "high-findings" "$W/alerts.log"
bash "$CAD" run --repo "$R" --nightly "$today" --ticket ACME-7 > "$W/night2.log" 2>&1
hasnt "on the named weekday the packages are read too" "--code-only" "$W/night2.log"
echo 2 > "$W/audit.rc"
bash "$CAD" run --repo "$R" --nightly "$other" --ticket ACME-7 > "$W/night3.log" 2>&1
check "a nightly run with a failed audit exits 1" 1 "$?"
has "a failed audit raises its own alert" "snyk-scan audit-failed" "$W/alerts.log"
echo 2 > "$W/scan.rc"
bash "$CAD" run --repo "$R" --nightly "$other" --ticket ACME-7 > "$W/night4.log" 2>&1
check "a nightly run with a failed scan exits 1" 1 "$?"
has "a night without a finished scan goes to the chief" "snyk-night scan-rc-" "$W/alerts.log"
check "and it is no good run on record" failed "$(jq -r .status "$HOME/.himmel/state/jobs/snyk-scan.json")"
hasnt "a failed scan is not handed to the audit" "stub-audit" "$W/night4.log"
bash "$CAD" run --repo "$R" --nightly > "$W/night5.log" 2>&1
check "a nightly run without its weekday is refused" 64 "$?"

# shellcheck disable=SC2016  # the stub crontab keeps its own $ literal
# read-sink-ok: printf writes the stub script text; the $TAB reads run inside the stub, on a file under the suite's own temp dir
printf '#!/usr/bin/env bash\nTAB="%s/crontab.txt"\ncase "$1" in -l) [ -f "$TAB" ] && cat "$TAB" || { echo "no crontab for t" >&2; exit 1; } ;; -) cat > "$TAB" ;; esac\n' "$W" > "$W/crontab"; chmod +x "$W/crontab"
export SNYKCAD_CRONTAB="$W/crontab" SNYKCAD_RUNNER_DIR="$W/runner"
bash "$CAD" arm --dry-run > "$W/arm-dry.log" 2>&1
check "arm --dry-run exits 0" 0 "$?"
[ ! -e "$W/crontab.txt" ] && pass "arm --dry-run installs nothing" || fail "arm --dry-run installs nothing"
export HANDOVER_DIR="$W/ho"
bash "$CAD" arm > "$W/arm.log" 2>&1
check "arm exits 0" 0 "$?"
has "arm installs one weekly entry (Monday 06:30)" "30 06 * * 1 " "$W/crontab.txt"
has "arm tags the entry" "# HIMMEL-SnykScan" "$W/crontab.txt"
PRIMARY="$(dirname "$(git -C "$DIR" rev-parse --path-format=absolute --git-common-dir)")"
has "the runner starts in the primary checkout" "$(printf 'cd %q || exit 2' "$PRIMARY")" "$W/runner/snyk-scan-cadence.sh"
has "the runner carries the arm-time handover dir" "$(printf 'HANDOVER_DIR=%q' "$W/ho")" "$W/runner/snyk-scan-cadence.sh"
has "the runner exports the handover dir" "export HANDOVER_DIR" "$W/runner/snyk-scan-cadence.sh"
bash "$CAD" arm > "$W/arm2.log" 2>&1
check "a second arm refuses without --force" 3 "$?"
bash "$CAD" status > "$W/status.log" 2>&1
has "status reports ARMED" "ARMED" "$W/status.log"
cp "$W/crontab.txt" "$W/crontab.live"
printf '  # %s\n' "$(grep -F '# HIMMEL-SnykScan' "$W/crontab.live" | head -1)" > "$W/crontab.txt"
bash "$CAD" status > "$W/status-paused.log" 2>&1
has "commented-out row reports not armed" "not armed" "$W/status-paused.log"
cp "$W/crontab.live" "$W/crontab.txt"
bash "$CAD" arm --day 9 > "$W/arm-bad.log" 2>&1
check "arm rejects a bad --day" 1 "$?"
bash "$CAD" arm --nightly --ticket ACME-7 --hand-on "$W/no-hand-on" --force > "$W/arm-hand.log" 2>&1
check "arm refuses a program that is not there" 1 "$?"
printf '#!/bin/sh\n' > "$W/hand-on"; chmod +x "$W/hand-on"
bash "$CAD" arm --nightly --ticket ACME-7 --hand-on "$W/hand-on" --day 2 --time 03:10 --force > "$W/arm-night.log" 2>&1
check "arm --nightly exits 0" 0 "$?"
has "arm --nightly installs an entry for every night" "10 03 * * * " "$W/crontab.txt"
check "arm --nightly replaces the weekly entry" 1 "$(grep -c 'HIMMEL-SnykScan' "$W/crontab.txt")"
has "the nightly runner names the weekday of the packages" "--nightly 2 --ticket ACME-7 --hand-on $W/hand-on >>" "$W/runner/snyk-scan-cadence.sh"
bash "$CAD" disarm > "$W/disarm.log" 2>&1
check "disarm exits 0" 0 "$?"
hasnt "disarm removes exactly the entry" "HIMMEL-SnykScan" "$W/crontab.txt"

SBX="$W/snyk-sbx"; mkdir -p "$SBX/scripts/security" "$SBX/scripts/luna" "$W/cron-home"
cp -R "$DIR/../lib" "$SBX/scripts/lib"
cp "$DIR/../cadence-cron.sh" "$SBX/scripts/cadence-cron.sh"
cp "$DIR/../luna/cadence-alert.sh" "$SBX/scripts/luna/"
cp "$DIR/snyk-scan.sh" "$DIR/snyk-scan-cadence.sh" "$DIR/snyk-triage.py" "$DIR/snyk-code-triage.tsv" "$SBX/scripts/security/"
git init -q "$SBX"
SBXCAD="$SBX/scripts/security/snyk-scan-cadence.sh"
CRONHO="$W/cron-ho"; mkdir -p "$CRONHO"
printf 'HANDOVER_DIR=%s\nUSER_SLUG=tester\n' "$CRONHO" > "$SBX/.env"
env -u HANDOVER_DIR bash "$SBXCAD" arm > "$W/arm-env.log" 2>&1
check "arm with no HANDOVER_DIR in the shell exits 0" 0 "$?"
has "the runner carries the root from the primary .env" "$(printf 'HANDOVER_DIR=%q' "$CRONHO")" "$W/runner/snyk-scan-cadence.sh"
has "the runner exports the root from the primary .env" "export HANDOVER_DIR" "$W/runner/snyk-scan-cadence.sh"
env -i HOME="$W/cron-home" STUB_DIR="$W" STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE=off bash "$W/runner/snyk-scan-cadence.sh" > "$W/cron-run.log" 2>&1
check "the armed runner under env -i exits 0" 0 "$?"
check "the armed runner under env -i writes the summary into the handover root" 1 "$(find "$CRONHO/tester/snyk-sbx/specs/security/snyk" -name '*.summary.md' 2>/dev/null | grep -c .)"
printf 'USER_SLUG=tester\n' > "$SBX/.env"
env -u HANDOVER_DIR bash "$SBXCAD" arm --force > "$W/arm-noroot.log" 2>&1
check "arm with no root anywhere exits 0" 0 "$?"
hasnt "arm with no root anywhere writes no HANDOVER_DIR line" "HANDOVER_DIR" "$W/runner/snyk-scan-cadence.sh"
bash "$CAD" disarm > "$W/disarm-env.log" 2>&1

TRI="$W/triage.tsv"; export SNYK_SCAN_TRIAGE="$TRI"
FID="11111111-aaaa-bbbb-cccc-000000000001"
jq --arg id "$FID" '.runs[0].results[0].fingerprints = {identity: $id}' "$FIX/snyk-code-high.json" > "$W/code-id.json"
export STUB_OS="$FIX/snyk-os-clean.json" STUB_OS_RC=0 STUB_CODE="$W/code-id.json" STUB_CODE_RC=1
: > "$TRI"
run untri
check "an untriaged Code High exits 1" 1 "$RC"
has "the summary has an untriaged section" "## Untriaged High and Critical findings" "$OUTDIR/2026-10-23.summary.md"
has "the summary counts the untriaged High" "- untriaged high: 1" "$OUTDIR/2026-10-23.summary.md"
has "the summary names the untriaged finding id" "$FID" "$OUTDIR/2026-10-23.summary.md"
printf '# comment\n%s\tfalse-positive\tjavascript/DOMXSS\tapp.js\tthe flagged line holds an env var name, not a secret\n' "$FID" > "$TRI"
run tri
check "the same Code High, triaged, exits 0" 0 "$RC"
has "the summary has a triaged section" "## Triaged Code findings" "$OUTDIR/2026-10-23.summary.md"
has "the triaged finding shows its verdict" "triaged: false-positive" "$OUTDIR/2026-10-23.summary.md"
has "the summary names the triaged rule" "javascript/DOMXSS" "$OUTDIR/2026-10-23.summary.md"
has "no untriaged High is counted" "- untriaged high: 0" "$OUTDIR/2026-10-23.summary.md"
hasnt "a triaged finding is not listed as untriaged" "## Untriaged High and Critical findings" "$OUTDIR/2026-10-23.summary.md"
check "the raw SARIF keeps the triaged finding" 1 "$(jq '.code.runs[0].results | length' "$OUTDIR/2026-10-23.json")"
printf '%s\tfalse-positive\tjavascript/DOMXSS\tother.js\tthe reason is about another file\n' "$FID" > "$TRI"
run movedfile
check "a triaged id that moved to another file is untriaged and exits 1" 1 "$RC"
has "the summary names the file the row holds" "its triage row names javascript/DOMXSS in other.js" "$OUTDIR/2026-10-23.summary.md"
printf '%s\tfalse-positive\tjavascript/reDOS\tapp.js\tthe reason is about another rule\n' "$FID" > "$TRI"
run movedrule
check "a triaged id that moved to another rule is untriaged and exits 1" 1 "$RC"
printf '%s\tfalse-positive\tan old row without a rule and a file\n' "$FID" > "$TRI"
run oldrow
check "a triage row without a rule and a file exits 2" 2 "$RC"
printf '%s\tfixed\tjavascript/DOMXSS\tapp.js\tthe flagged call was replaced by fixed text\n' "$FID" > "$TRI"
run fixedback
check "a fixed id that appears in a scan is untriaged and exits 1" 1 "$RC"
has "the returned fixed finding is listed as untriaged" "## Untriaged High and Critical findings" "$OUTDIR/2026-10-23.summary.md"
has "the returned fixed finding counts as untriaged" "- untriaged high: 1" "$OUTDIR/2026-10-23.summary.md"
printf '%s\thardened\tjavascript/DOMXSS\tapp.js\tthe call site escapes the value, Snyk does not see it\n' "$FID" > "$TRI"
run hardenedback
check "a hardened id that appears in a scan stays triaged and exits 0" 0 "$RC"
app() { printf 'one\n%s\n%s\n' "$1" "$2" > "$R/app.js"; git -C "$R" add app.js; git -C "$R" -c user.name=t -c user.email=t@t commit -q -m app; }
app 'if (known(x))' '  send(x)'
: > "$TRI"
run bindmark
MARK="$(python3 -I "$DIR/snyk-triage.py" "$OUTDIR/2026-10-23.json" "$TRI" | cut -f6)"
check "the program gives the finding a mark" 16 "${#MARK}"
printf '%s\tfalse-positive\tjavascript/DOMXSS\tapp.js\tonly known values pass\t%s\tapp.js: if (known(x))\n' "$FID" "$MARK" > "$TRI"
run bound
check "a bound row whose code is unchanged exits 0" 0 "$RC"
MOVED="$W/moved.json"
states() { python3 -I "$DIR/snyk-triage.py" "$1" "$TRI" | cut -f1,4 | tr '\t\n' ' ;'; }
renumber() { jq --arg id "$1" '.code.runs[0].results[0].fingerprints.identity = $id' "$OUTDIR/2026-10-23.json" > "$MOVED"; }
renumber new-1
check "a finding with a new id and the same lines is settled by its old row" "new-1 settled;" "$(states "$MOVED")"
jq '.code.runs[0].results += [.code.runs[0].results[0] | .fingerprints.identity = "new-2"]' "$MOVED" > "$W/twice.json"
check "one row settles only one finding with a new id" "new-1 settled;new-2 open;" "$(states "$W/twice.json")"
jq --arg id "$FID" '.code.runs[0].results += [.code.runs[0].results[0] | .fingerprints.identity = $id]' "$MOVED" > "$W/both.json"
check "a row whose own id is still in the scan settles no other finding" "new-1 open;$FID settled;" "$(states "$W/both.json")"
cp "$TRI" "$W/marked.tsv"
awk -F'\t' -v OFS='\t' '{ $6 = ""; print }' "$W/marked.tsv" > "$TRI"
check "a row without a mark never moves to a new id" "new-1 open;" "$(states "$MOVED")"
cp "$W/marked.tsv" "$TRI"
app 'if (known(x))' 'send(y)'
run movedline
renumber new-1
check "a finding with a new id and a changed line is open" "new-1 open;" "$(states "$MOVED")"
NOW="$(python3 -I "$DIR/snyk-triage.py" "$MOVED" "$TRI" | cut -f6)"
awk -F'\t' -v OFS='\t' -v now="$NOW" '{ $1 = "new-1"; print; $6 = now; print }' "$W/marked.tsv" > "$TRI"
check "an id with one row for its old code and one for its new code is settled" "new-1 settled;" "$(states "$MOVED")"
run tworows
hasnt "two rows of one id with different marks are a valid list" "repeats an earlier row" "$W/tworows.log"
cp "$W/marked.tsv" "$TRI"
app 'if (known(x))' 'send(x)'
run boundspaces
check "a bound row whose line only moved sideways exits 0" 0 "$RC"
app 'if (true)' 'send(x)'
run boundcheck
check "a bound row whose check is gone exits 1" 1 "$RC"
has "the summary says that the check is gone" "the check its triage row leans on is gone from app.js" "$OUTDIR/2026-10-23.summary.md"
app 'if (known(x))' 'send(y)'
run boundline
check "a bound row whose own line changed exits 1" 1 "$RC"
has "the summary says that the code changed" "the code its triage row was judged by has changed" "$OUTDIR/2026-10-23.summary.md"
git -C "$R" rm -q app.js; git -C "$R" -c user.name=t -c user.email=t@t commit -q -m gone
run boundgone
check "a bound row whose file cannot be read exits 1" 1 "$RC"
has "the summary says that the code cannot be read" "the code its triage row was judged by cannot be read at commit" "$OUTDIR/2026-10-23.summary.md"
jq '.head = "unknown"' "$OUTDIR/2026-10-23.json" > "$W/nohead.json"
printf '%s\tfalse-positive\tjavascript/DOMXSS\tapp.js\tonly known values pass\t\tapp.js: if (known(x))\n' "$FID" > "$TRI"
check "a check at a commit that cannot be read leaves the finding open and says so" "open the check its triage row leans on cannot be read: app.js at commit unknown" \
    "$(python3 -I "$DIR/snyk-triage.py" "$W/nohead.json" "$TRI" | cut -f4,5 | tr '\t' ' ')"
STUB_CODE="$FIX/snyk-code-high.json" run noid
check "a High without a finding id is untriaged and exits 1" 1 "$RC"
printf '%s\tfalse-positive\tjavascript/DOMXSS\tapp.js\t\n' "$FID" > "$TRI"
run noreason
check "a triage row without a reason exits 2" 2 "$RC"
has "the bad triage row is named" "$FID" "$OUT"
check "a bad triage list stops the run before any scan" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"
printf '%s\tmaybe\tjavascript/DOMXSS\tapp.js\tsome reason\n' "$FID" > "$TRI"
run badverdict
check "a triage row with an unknown verdict exits 2" 2 "$RC"
printf '%s\tfixed\tjavascript/DOMXSS\tapp.js\tthe flagged call was replaced\n%s\tfalse-positive\tjavascript/DOMXSS\tapp.js\tthe flagged line holds a name\n' "$FID" "$FID" > "$TRI"
run dupid
check "a triage id that repeats an earlier row exits 2" 2 "$RC"
has "the repeated triage row is named" "repeats" "$OUT"
check "a repeated triage id stops the run before any scan" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"
mkdir -p "$W/triage-dir"
SNYK_SCAN_TRIAGE="$W/triage-dir" run dirtriage
check "a triage list that is a directory exits 2" 2 "$RC"
check "a triage directory stops the run before any scan" 0 "$(grep -c '^[^|]*|test' "$W/calls.log")"

rm -rf "$W/alert-sent" "$W/alerts.log" "$W/sent.log"
export SNYK_SCAN_OUT_DIR="$W/cad-out"
: > "$TRI"
SNYKCAD_SCAN="$SCAN" bash "$CAD" run --repo "$R" > "$W/cad-tri1.log" 2>&1
check "cadence run with a seeded untriaged finding exits 1" 1 "$?"
SNYKCAD_SCAN="$SCAN" bash "$CAD" run --repo "$R" > "$W/cad-tri2.log" 2>&1
check "the sink sends one message for the untriaged finding" 1 "$(grep -c . "$W/sent.log" 2>/dev/null || echo 0)"
has "the alert names the high-findings reason" "snyk-scan high-findings" "$W/alerts.log"
check "the delivered alert leaves one dedupe sentinel" 1 "$(find "$W/alert-sent" -type f 2>/dev/null | grep -c .)"
printf '%s\tfalse-positive\tjavascript/DOMXSS\tapp.js\tthe flagged line holds an env var name, not a secret\n' "$FID" > "$TRI"
SNYKCAD_SCAN="$SCAN" bash "$CAD" run --repo "$R" > "$W/cad-tri3.log" 2>&1
check "cadence run with the finding triaged exits 0" 0 "$?"
check "the triaged run clears the alert sentinel" 0 "$(find "$W/alert-sent" -type f 2>/dev/null | grep -c .)"
unset SNYK_SCAN_OUT_DIR SNYK_SCAN_TRIAGE

SLOW_TAB="$W/slow-tab.txt"; export SLOW_TAB
cat > "$W/slowcron" <<'SH'
#!/usr/bin/env bash
if [ "${1:-}" = "-l" ]; then
    out="$(cat "$SLOW_TAB")"
    [ -z "${STUB_READ_DELAY:-}" ] || sleep "$STUB_READ_DELAY"
    printf '%s\n' "$out"
elif [ "${1:-}" = "-" ]; then
    cat > "$SLOW_TAB"
else
    echo "slowcron: unexpected argument: ${1:-}" >&2; exit 2
fi
SH
chmod +x "$W/slowcron"
"$W/slowcron" -bad < /dev/null > /dev/null 2>&1
check "the slow crontab stub rejects an install argument other than -" 2 "$?"
printf '0 1 * * * /other/job # HIMMEL-Other\n30 2 * * * /keep/me # HIMMEL-Keep\n' > "$SLOW_TAB"
STUB_READ_DELAY=1.5 SNYKCAD_CRONTAB="$W/slowcron" SNYKCAD_RUNNER_DIR="$W/runner-lock-a" bash "$CAD" arm > "$W/lock-a.log" 2>&1 & lock_p1=$!
STUB_READ_DELAY=0.2 DOCTORCAD_CRONTAB="$W/slowcron" DOCTORCAD_RUNNER_DIR="$W/runner-lock-b" bash "$DIR/../doctor-cadence.sh" arm > "$W/lock-b.log" 2>&1 & lock_p2=$!
wait "$lock_p1" "$lock_p2"
check "two cadences armed at once: the snyk entry is kept" 1 "$(grep -c '# HIMMEL-SnykScan' "$SLOW_TAB")"
check "two cadences armed at once: the other cadence entry is kept" 1 "$(grep -c '# HIMMEL-Doctor' "$SLOW_TAB")"
check "two cadences armed at once: every unrelated line is kept" 2 "$(grep -c '# HIMMEL-Other\|# HIMMEL-Keep' "$SLOW_TAB")"

echo "passed=$PASSED failed=$FAILED"
[ "$FAILED" -eq 0 ]
