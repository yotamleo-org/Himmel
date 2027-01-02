#!/usr/bin/env bash
# test-gh-read.sh — scripts/lib/gh-read.sh routes READ-ONLY gh calls to the read-only
# token (himmel_github_token_vm2) and nothing else.
# PLATFORM GUARD: The chief kit is Linux-only.
# selector: tree-scan
# shellcheck disable=SC2015,SC2016  # `[ cond ] && pass || fail`: pass() cannot fail; single-quoted stub bodies expand at run time
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
HELPER="$REPO/scripts/lib/gh-read.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/gh-read-test.XXXXXX")" || exit 1
DISK=""
trap 'rm -rf "$W" ${DISK:+"$DISK"}' EXIT
# shellcheck source=scripts/lib/himmel-tmp.sh
# shellcheck disable=SC1091
DISK="$(. "$REPO/scripts/lib/himmel-tmp.sh" && himmel_tmp_mkdir gh-read-test)" || { echo "FAIL - no disk folder for the temp folder rows"; exit 1; }
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
redact() {
    local s="$1" tok
    while [[ "$s" =~ (github_pat_|gh[pousr]_)[A-Za-z0-9_]+ ]]; do
        tok="${BASH_REMATCH[0]}"
        s="${s//"$tok"/<${tok:0:3}…(${#tok})>}"
    done
    printf '%s' "$s"
}
check() {
    if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (want '$(redact "$2")' got '$(redact "$3")')"; fi
}
has() {
    case "$3" in *"$2"*) pass "$1" ;; *) fail "$1 (no '$(redact "$2")' in '$(redact "$3")')" ;; esac
}
lacks() {
    case "$3" in *"$2"*) fail "$1 (found '$(redact "$2")' in '$(redact "$3")')" ;; *) pass "$1" ;; esac
}

READTOK=ghp_READTOKEN0123456789
mkdir -p "$W/bin" "$W/home" "$W/root" "$W/emptyroot"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$W/root/.env"
READTOK2=ghp_READTOKEN2_0123456789
mkdir -p "$W/root2" "$W/quota"
printf 'himmel_github_token_vm2=%s\nhimmel_github_token_vm=%s\n' "$READTOK" "$READTOK2" > "$W/root2/.env"
: > "$W/emptyroot/.env"
cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
# logs "tok=<GH_TOKEN or main> argv=<args>"; GH_STUB_READFAIL makes the read token's calls fail.
# "api -i user" names the token's account (main 1, first 2, second 3; none = no answer) and is
# logged in $ASKLOG, apart from the reads
if [ "$*" = "api -i user" ]; then
    case "${GH_TOKEN:-main}" in
        ghp_READTOKEN0123456789) who=read id="${ACC_READ:-2}" ;;
        ghp_READTOKEN2_0123456789) who=read2 id="${ACC_READ2:-3}" ;;
        main) who=main id="${ACC_MAIN:-1}" ;;
        *) who=another id="${ACC_ANOTHER:-4}" ;;
    esac
    echo "$who" >> "$ASKLOG"
    [ "$id" != none ] || { echo "gh: HTTP 502" >&2; exit 1; }
    printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Limit: 5000\r\nX-Ratelimit-Remaining: 4000\r\n\r\n{"login":"u%s","id":%s,"node_id":"x"}\n' "$id" "$id"
    exit 0
fi
printf 'tok=%s argv=%s\n' "${GH_TOKEN:-main}" "$*" >> "$GHLOG"
[ -z "${GH_STUB_HANG:-}" ] || exec sleep "$GH_STUB_HANG"
if [ -z "${GH_TOKEN:-}" ] && [ -n "${GH_STUB_MAINFAIL:-}" ]; then
    case "$GH_STUB_MAINFAIL" in
        auth) echo "gh: HTTP 401: Bad credentials" >&2 ;;
        *) echo "GraphQL: API rate limit already exceeded for user ID 1." >&2 ;;
    esac
    exit 1
fi
if [ "${GH_TOKEN:-}" = "ghp_READTOKEN0123456789" ] && [ -n "${GH_STUB_READFAIL:-}" ]; then
    echo "partial-page"
    case "$GH_STUB_READFAIL" in
        scope) echo "gh: Resource not accessible by personal access token" >&2 ;;
        auth) echo "gh: HTTP 401: Bad credentials" >&2 ;;
        notfound) echo "gh: HTTP 404: Not Found" >&2 ;;
        resolve) echo "GraphQL: Could not resolve to a Repository with the name 'o/r'. (repository)" >&2 ;;
        *) echo "gh: HTTP 403: API rate limit exceeded for user" >&2 ;;
    esac
    exit 1
fi
if [ "${GH_TOKEN:-}" = "ghp_READTOKEN2_0123456789" ] && [ -n "${GH_STUB_READ2FAIL:-}" ]; then
    case "$GH_STUB_READ2FAIL" in
        notfound) echo "gh: HTTP 404: Not Found" >&2 ;;
        *) echo "gh: HTTP 403: API rate limit exceeded for user" >&2 ;;
    esac
    exit 1
fi
case "$*" in
    "api rate_limit"*) if [ "${GH_TOKEN:-}" = "ghp_READTOKEN0123456789" ]; then echo "${RATE_READ:-4990 5000 1790000000}"; else echo "${RATE_MAIN:-4200 5000 1790000000}"; fi ;;
    "repo view"*) echo "yotamleo-org/Himmel main" ;;
esac
exit 0
STUB
chmod +x "$W/bin/gh"
mkdir -p "$W/ghcfg" "$W/xdg/config" "$W/xdg/data" "$W/xdg/cache" "$W/himmelcfg" || exit 1
export ASKLOG="$W/ask.log" GHLOG="$W/gh.log" HOME="$W/home" PATH="$W/bin:$PATH" GH_CONFIG_DIR="$W/ghcfg" HIMMEL_SECRETS_KEYRING=off \
    XDG_CONFIG_HOME="$W/xdg/config" XDG_DATA_HOME="$W/xdg/data" XDG_CACHE_HOME="$W/xdg/cache" HIMMEL_CONFIG_DIR="$W/himmelcfg"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 himmel_github_token_vm CREDENTIALS_DIRECTORY \
    WALLET_LOCKED WALLET_BUS_LOG WALLET_TOK_vm2 WALLET_TOK_vm GH_READ_ENV_KEYRING BASH_ENV
redaction_probe="$( (check "redaction probe" "$READTOK" "not-the-token") 2>&1)"
has "A0 a failing assertion prints a token shortened" "<ghp…(" "$redaction_probe"
lacks "A0b a failing assertion never prints the token whole" "$READTOK" "$redaction_probe"

run_gh_read() {
    local root="$1"; shift
    : > "$GHLOG"
    GH_READ_ENV_ROOT="$root" bash "$HELPER" "$@" 2>"$W/err" >/dev/null
    return 0
}
last_tok() { sed -n '$p' "$GHLOG" | sed 's/^tok=\([^ ]*\) .*/\1/'; }

write_uses_main() {
    local helper="$1" bad=0 shape
    for shape in "pr merge 12 --squash" "pr comment 12 --body x" "pr review 12 --approve" \
                 "api -X POST repos/o/r/issues/1/comments -f body=x" "api graphql -f query=mutation{x}" \
                 "api --method=PUT repos/o/r/pulls/1/merge" "pr create --title t --body b" \
                 "api graphql --input q.json" "api graphql -F query=@q.graphql" "api graphql --field query=@q.graphql"; do
        : > "$GHLOG"
        # shellcheck disable=SC2086  # the shape is a word list on purpose
        GH_READ_ENV_ROOT="$W/root" bash "$helper" $shape >/dev/null 2>&1
        case "$(cat "$GHLOG")" in "tok=main "*) ;; *) bad=1 ;; esac
    done
    [ "$bad" -eq 0 ] && echo ok
}
check "A1 every write shape stays on the main token" ok "$(write_uses_main "$HELPER" 2>/dev/null)"
if [ -f "$HELPER" ]; then
    sed 's/^_ghr_is_read() {$/_ghr_is_read() { return 0/' "$HELPER" > "$W/broken-gh-read.sh"
    ln -sf "$REPO/scripts/lib/load-dotenv.sh" "$W/load-dotenv.sh"
    check "A2 control: a broken router is caught by A1" "" "$(write_uses_main "$W/broken-gh-read.sh" 2>/dev/null)"
else
    fail "A2 control needs the helper"
fi
callers="$(cd "$REPO" && git grep -l 'gh-read.sh' -- scripts | tr '\n' ' ')"
for w in scripts/lib/go-gate.sh scripts/handover/write-verdict.sh scripts/cr/write-verdicts.sh; do
    lacks "A3 write path $w does not source the read helper" "$w " "$callers"
done
join_continuations() {
    awk '{ buf = (buf == "" ? $0 : buf " " $0); if ($0 ~ /\\$/) next; print buf; buf = "" } END { if (buf != "") print buf }' "$1"
}
a3b_ok() {
    local f="$1" stm bad="" n v pat
    stm="$(join_continuations "$f")"
    n="$(printf '%s\n' "$stm" | grep -cE '"\$[A-Za-z_]+"[[:space:]]+(pr merge|workflow run)|GH_CMD="\$[A-Za-z_]+"[[:space:]]+cr_trigger_post_review')"
    [ "$n" -eq 3 ] || bad="$bad [$n write calls found, want 3]"
    v="$(printf '%s\n' "$stm" | grep -E '"\$[A-Za-z_]+"[[:space:]]+(pr merge|workflow run)|GH_CMD="\$[A-Za-z_]+"[[:space:]]+cr_trigger_post_review' | grep -vE '"\$GH"[[:space:]]+(pr merge|workflow run)|GH_CMD="\$GH"[[:space:]]+cr_trigger_post_review')" || true
    [ -z "$v" ] || bad="$bad [a write call not on \"\$GH\"]"
    [ "$(grep -cE '^GH=' "$f")" -eq 1 ] && [ "$(grep -cE '^GH="gh"$' "$f")" -eq 1 ] || bad="$bad [GH is not assigned exactly once, to the literal gh]"
    v="$(printf '%s\n' "$stm" | grep -E 'GH_READ_BIN' | grep -E '(pr merge|workflow run|cr_trigger_post_review)')" || true
    [ -z "$v" ] || bad="$bad [a line names the read variable beside a write verb]"
    for pat in '"\$GH" api "repos/\$nwo/branches/\$branch/protection"' '"\$GH" api "repos/\$nwo/rules/branches/\$branch"' \
               '"\$GH" api "repos/\$nwo/rulesets/\$id"' '"\$GH" pr view "\$pr_num" --repo "\$nwo" --json mergeStateStatus,reviewDecision'; do
        n="$(printf '%s\n' "$stm" | grep -cE "$pat.*gh-main-ok: permission-dependent answer")"
        [ "$n" -eq 1 ] || bad="$bad [the caller-dependent read $pat is not on \"\$GH\" with its marker ($n)]"
    done
    [ -n "$bad" ] && printf '%s\n' "$bad" || echo ok
}
MOG_REAL="$REPO/scripts/handover/merge-on-green.sh"
check "A3b merge-on-green.sh keeps its writes and its caller-dependent reads on the literal gh" ok "$(a3b_ok "$MOG_REAL")"
sed 's|"\$GH" pr merge|"$GH_READ_BIN" pr merge|' "$MOG_REAL" > "$W/mog-merge-on-read.sh"
cmp -s "$MOG_REAL" "$W/mog-merge-on-read.sh" && fail "A3b control: the pr merge copy equals the original (nothing moved)"
check "A3b control: pr merge moved to the read variable is caught" "caught" "$([ "$(a3b_ok "$W/mog-merge-on-read.sh")" = ok ] && echo missed || echo caught)"
sed 's|rs=\$("\$GH" api "repos/\$nwo/rulesets/\$id"|rs=$("$GH_READ_BIN" api "repos/$nwo/rulesets/$id"|' "$MOG_REAL" > "$W/mog-ruleset-on-read.sh"
cmp -s "$MOG_REAL" "$W/mog-ruleset-on-read.sh" && fail "A3b control: the ruleset copy equals the original (nothing moved)"
check "A3b control: the ruleset read moved to the read variable is caught" "caught" "$([ "$(a3b_ok "$W/mog-ruleset-on-read.sh")" = ok ] && echo missed || echo caught)"

for shape in "pr view 12 --json state" "pr list --limit 5" "pr checks 12" "repo view --json name" \
             "api repos/o/r/pulls/1/files --paginate" "api graphql -f query={viewer{login}}" "run list --workflow w"; do
    # shellcheck disable=SC2086
    run_gh_read "$W/root" $shape
    check "B1 '$shape' used the read token" "$READTOK" "$(last_tok)"
done
run_gh_read "$W/root" pr view 12
lacks "B2 the token is not in argv" "$READTOK" "$(sed 's/^tok=[^ ]* //' "$GHLOG")"
lacks "B2b the token is not in the stderr" "$READTOK" "$(cat "$W/err")"
for f in scripts/check-ci.sh scripts/handover/chief-kit/go.sh scripts/handover/chief-kit/ready-check.sh scripts/handover/chief-kit/tick.sh \
        scripts/handover/merge-fork-pr.sh \
        scripts/handover/merge-forward-check.sh scripts/handover/merge-on-green.sh scripts/handover/pr-merge.sh \
        scripts/handover/chief-kit/board.mjs scripts/handover/chief-kit/cancel-runs.sh \
        scripts/handover/chief-kit/chain-graph.py scripts/handover/chief-kit/chain-plan-core.sh scripts/handover/chief-kit/chief-wait.sh \
        scripts/handover/chief-kit/cr-disposition.sh scripts/handover/cut-tag.sh \
        scripts/handover/chief-kit/fleet.mjs scripts/handover/chief-kit/focus-refresh.sh scripts/handover/chief-kit/gen-briefs.py \
        scripts/handover/chief-kit/grant-round.sh scripts/handover/chief-kit/handoff-facts.sh scripts/handover/chief-kit/holds.py \
        scripts/handover/chief-kit/model-check-report.sh scripts/handover/orphan-pr-check.sh scripts/handover/chief-kit/pr-stall.sh \
        scripts/handover/chief-kit/series-next.sh scripts/handover/chief-kit/series-publish.sh \
        scripts/handover/station-sync.sh scripts/handover/chief-kit/status-drift.sh \
        scripts/handover/chief-kit/status-sweep.sh scripts/handover/chief-kit/stuck-scan.sh scripts/handover/chief-kit/tracker.py \
        scripts/handover/chief-kit/verdict-retention.sh scripts/handover/chief-kit/wrap-merged.sh; do
    if grep -q 'gh_read\|gh-read.sh\|GH_READ' "$REPO/$f"; then pass "B3 $f routes its reads through the helper"; else fail "B3 $f does not use the helper"; fi
done
: > "$GHLOG"
GH_READ_ENV_ROOT="$W/root" bash "$REPO/scripts/handover/chief-kit/ready-check.sh" --only 7 99 >/dev/null 2>&1
check "B4 ready-check's first read used the read token" "$READTOK" "$(sed -n '1p' "$GHLOG" | sed 's/^tok=\([^ ]*\) .*/\1/')"
: > "$GHLOG"
GH_READ_ENV_ROOT="$W/root" CHECK_CI_CACHE_DIR="$W/ci-cache" CR_APP=0 CHECK_CI_SLEEP_CMD=: GH_BUDGET_PREFLIGHT=0 bash "$REPO/scripts/check-ci.sh" 99 --max-wait 5 --settle 0 >"$W/ci.out" 2>&1
ci_rc=$?
check "B5a check-ci stopped at its first read (exit 2, cannot resolve the PR)" "2 yes" "$ci_rc $(grep -q 'cannot resolve the PR' "$W/ci.out" && echo yes)"
check "B5 check-ci's reads used the read token" "" "$(grep -v "^tok=$READTOK " "$GHLOG")"
check "B5b check-ci made at least one read (B5 is not vacuous)" "yes" "$([ "$(grep -c . "$GHLOG")" -gt 0 ] && echo yes || head -c 500 "$W/ci.out")"
check "B5c check-ci's two --watch calls exec gh directly" "2" "$(grep -c 'exec gh pr checks .*--watch' "$REPO/scripts/check-ci.sh")"
check "B6 go.sh reads via the helper" "6" "$(grep -c '"\$GH_READ" \(pr\|repo\) view' "$REPO/scripts/handover/chief-kit/go.sh")"
check "B6b go.sh keeps a caller's GH override for the fork readiness read" "1" "$(grep -c 'GH="\${GH:-\$GH_READ}" go_fork_ready' "$REPO/scripts/handover/chief-kit/go.sh")"

check "B7 check-ci mutes the fallback warning on its three 2>&1 captures" "3" "$(grep -c 'GH_READ_QUIET=1 \(gh_read api\|pr_view\)' "$REPO/scripts/check-ci.sh")"
GH_STUB_READFAIL=1 GH_READ_ENV_ROOT="$W/root" GH_READ_QUIET=1 bash "$HELPER" api repos/o/r/rules >"$W/out" 2>&1
lacks "B7b a muted refused read leaves no warning in a 2>&1 capture" "gh-read:" "$(cat "$W/out")"

run_gh_read "$W/emptyroot" pr view 12
check "C1 read token unset -> main token" "main" "$(last_tok)"
has "C1b one warning line on stderr" "gh-read:" "$(cat "$W/err")"
check "C1c exactly one warning line" "1" "$(grep -c 'gh-read:' "$W/err")"
printf 'himmel_github_token_vm2=bad token\n' > "$W/emptyroot/.env"
run_gh_read "$W/emptyroot" pr view 12
check "C2 invalid read token -> main token" "main" "$(last_tok)"
: > "$W/emptyroot/.env"
: > "$GHLOG"
GH_STUB_READFAIL=1 GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>"$W/err"
check "C3 exhausted read token -> retried once on the main token" "tok=$READTOK argv=pr view 12|tok=main argv=pr view 12" "$(tr '\n' '|' < "$GHLOG" | sed 's/|$//')"
check "C3b one warning line" "1" "$(grep -c 'gh-read:' "$W/err")"
lacks "C3c the warning never carries the token" "$READTOK" "$(cat "$W/err")"
: > "$GHLOG"
GH_STUB_READFAIL=1 GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api repos/o/r/pulls --paginate >"$W/out" 2>/dev/null
rc=$?
lacks "C3d a refused paginated attempt leaves no partial page behind" "partial-page" "$(cat "$W/out")"
check "C3d2 the paginated read exits 0 after the retry" "0" "$rc"
check "C3d3 the paginated read retried on the main token" "tok=$READTOK argv=api repos/o/r/pulls --paginate|tok=main argv=api repos/o/r/pulls --paginate" "$(tr '\n' '|' < "$GHLOG" | sed 's/|$//')"
: > "$GHLOG"
GH_STUB_READFAIL=1 GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api repos/o/r >"$W/out" 2>/dev/null
rc=$?
lacks "C3f a refused plain api call leaves no error body behind" "partial-page" "$(cat "$W/out")"
check "C3f2 the plain api read exits 0 after the retry" "0" "$rc"
check "C3f3 the plain api read retried on the main token" "tok=$READTOK argv=api repos/o/r|tok=main argv=api repos/o/r" "$(tr '\n' '|' < "$GHLOG" | sed 's/|$//')"
: > "$GHLOG"
GH_STUB_READFAIL=scope GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api graphql -f 'query={viewer{login}}' >/dev/null 2>"$W/err"
check "C3g a token-permission refusal retries on the main token" "tok=$READTOK argv=api graphql -f query={viewer{login}}|tok=main argv=api graphql -f query={viewer{login}}" "$(tr '\n' '|' < "$GHLOG" | sed 's/|$//')"
( GH_STUB_READFAIL=1 GH_READ_ENV_ROOT="$W/root" bash -c '. "$1"; gh_read_init; gh_read pr view 1' _ "$HELPER" ) >/dev/null 2>"$W/err"
check "C3e a refusal after a successful init still warns once" "1" "$(grep -c 'gh-read: read token refused' "$W/err")"
: > "$GHLOG"
( GH_READ_ENV_ROOT="$W/emptyroot" bash -c '. "$1"; gh_read pr view 1; gh_read pr view 2' _ "$HELPER" ) >/dev/null 2>"$W/err"
check "C4 sourced: warned once across two calls" "1" "$(grep -c 'gh-read:' "$W/err")"
check "C4b sourced: both calls ran on the main token" "2" "$(grep -c '^tok=main ' "$GHLOG")"
( GH_READ_ENV_ROOT="$W/root" bash -c '. "$1"; gh_read pr view 1; printf "%s" "${GH_TOKEN:-unset}"' _ "$HELPER" ) > "$W/out" 2>/dev/null
check "C5 sourcing never exports GH_TOKEN into the caller" "unset" "$(cat "$W/out")"

# shellcheck disable=SC1090
. "$HELPER"
out="$(RATE_MAIN='4200 5000 1790000000' RATE_READ='450 5000 1790000000' GH_READ_ENV_ROOT="$W/root" gh_read_rates 2>/dev/null)"
check "D1 two lines, one per token" "2" "$(printf '%s\n' "$out" | grep -c .)"
has "D2 main line shows remaining/limit" "main: 4200/5000" "$out"
has "D3 read line shows remaining/limit" "read: 450/5000" "$out"
has "D4 the 9 % read token is flagged LOW" "read: 450/5000 reset" "$out"
has "D4b LOW on the read line" "LOW" "$(printf '%s\n' "$out" | grep '^read:')"
lacks "D5 the healthy main line carries no LOW" "LOW" "$(printf '%s\n' "$out" | grep '^main:')"
out="$(RATE_MAIN='4200 5000 1790000000' RATE_READ='500 5000 1790000000' GH_READ_ENV_ROOT="$W/root" gh_read_rates 2>/dev/null)"
lacks "D6 exactly 10 % is not LOW" "LOW" "$out"
out="$(GH_READ_ENV_ROOT="$W/emptyroot" gh_read_rates 2>/dev/null)"
has "D7 no read token is reported, not hidden" "read: n/a" "$out"
check "D8 gh_read_rates never exports a token" "0" "$(env | grep -c 'ghp_READ')"

# shellcheck source=scripts/lib/timeout-bin.sh
. "$REPO/scripts/lib/timeout-bin.sh"
if [ -z "$_TIMEOUT_BIN" ]; then
    echo "SKIP E1-E3: no GNU timeout binary to bound the hung rows"
else
    : > "$GHLOG"
    t0=$SECONDS
    GH_STUB_HANG=20 GH_READ_TIMEOUT=2 GH_READ_ENV_ROOT="$W/root" "$_TIMEOUT_BIN" -k 2 12 bash "$HELPER" pr view 12 >/dev/null 2>&1
    rc=$?
    check "E1 a hung read returns under GH_READ_TIMEOUT (rc 124, at most 5 s)" "124 yes" "$rc $([ $((SECONDS - t0)) -le 5 ] && echo yes || echo "no:$((SECONDS - t0))s")"
    t0=$SECONDS
    out=$(GH_STUB_HANG=20 GH_READ_ENV_ROOT="$W/emptyroot" "$_TIMEOUT_BIN" 3 bash "$HELPER" pr view 12 2>/dev/null)
    check "E2 no read token: a hung read under an outer 3 s kill returns within 4 s" "yes" "$([ $((SECONDS - t0)) -le 4 ] && echo yes || echo "no:$((SECONDS - t0))s")"
    : > "$W/refused"
    GH_STUB_HANG=20 GH_READ_TIMEOUT=1 GH_READ_REFUSED_FILE="$W/refused" GH_READ_ENV_ROOT="$W/root" "$_TIMEOUT_BIN" -k 2 12 bash "$HELPER" pr view 12 >/dev/null 2>&1
    check "E3 a timed-out read writes one stall row" "read graphql stall" "$(cat "$W/refused")"
fi
: > "$W/refused"
GH_STUB_READFAIL=1 GH_STUB_MAINFAIL=rate GH_READ_REFUSED_FILE="$W/refused" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
check "E4 a read refused on both tokens writes one rate-limit row" "main graphql rate-limit" "$(cat "$W/refused")"
: > "$W/refused"
GH_STUB_MAINFAIL=rate GH_READ_REFUSED_FILE="$W/refused" GH_READ_ENV_ROOT="$W/emptyroot" bash "$HELPER" run view 5 >/dev/null 2>"$W/err"
check "E4b no read token: a rate-limited core read writes its row" "main core rate-limit" "$(cat "$W/refused")"
has "E4c the refusal still reaches the caller's stderr" "rate limit" "$(cat "$W/err")"
: > "$W/refused"
GH_STUB_MAINFAIL=auth GH_READ_REFUSED_FILE="$W/refused" GH_READ_ENV_ROOT="$W/emptyroot" bash "$HELPER" pr view 12 >/dev/null 2>&1
check "E4d control: a 401 writes no refused row" "" "$(cat "$W/refused")"
: > "$GHLOG"
GH_STUB_READFAIL=1 GH_READ_NO_MAIN_FALLBACK=1 GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
rc=$?
check "E5 no-fallback: a rate-limited read is not retried on main" "tok=$READTOK argv=pr view 12" "$(tr '\n' '|' < "$GHLOG" | sed 's/|$//')"
check "E5a no-fallback: the refused read keeps its non-zero exit" "1" "$rc"
for why in auth notfound scope; do
    : > "$GHLOG"
    GH_STUB_READFAIL=$why GH_READ_NO_MAIN_FALLBACK=1 GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
    check "E5b no-fallback: a '$why' refusal still falls back to main" "tok=$READTOK argv=pr view 12|tok=main argv=pr view 12" "$(tr '\n' '|' < "$GHLOG" | sed 's/|$//')"
done
: > "$GHLOG"; : > "$W/refused"
t0=$SECONDS
GH_READ_OFF=1 GH_READ_REFUSED_FILE="$W/refused" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
rc=$?
check "E6 GH_READ_OFF: non-zero, no gh call, one stall row" "nz||read graphql stall" "$([ "$rc" -ne 0 ] && echo nz)|$(cat "$GHLOG")|$(cat "$W/refused")"
: > "$GHLOG"
GH_READ_OFF=1 GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr comment 12 --body x >/dev/null 2>&1
check "E6b GH_READ_OFF does not stop a write" "tok=main argv=pr comment 12 --body x" "$(cat "$GHLOG")"

: > "$W/used"
GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
check "G1 a stubbed read appends one main or read row to GH_READ_USED_FILE" "read graphql" "$(cat "$W/used")"
: > "$W/used"
GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/emptyroot" bash "$HELPER" run view 5 >/dev/null 2>&1
check "G1b no read token: the read is counted on main in its REST bucket" "main core" "$(cat "$W/used")"
: > "$W/used"
GH_STUB_READFAIL=1 GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
check "G2 a read retried on main counts both attempts" "read graphql|main graphql rl pr view 12" "$(tr '\n' '|' < "$W/used" | sed 's/|$//')"
for g6 in "auth|auth" "notfound|http404" "resolve|notfound" "scope|auth"; do
    : > "$W/used"
    GH_STUB_READFAIL="${g6%%|*}" GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 5765 -R yotamleo-org/Himmel --json headRefOid --jq .headRefOid >/dev/null 2>&1
    check "G6 a read refused on the read token (${g6%%|*}) is retried on main with its reason and what it read" \
        "read graphql|main graphql ${g6#*|} pr view 5765 -R yotamleo-org/Himmel" "$(tr '\n' '|' < "$W/used" | sed 's/|$//')"
done
: > "$W/used"
GH_STUB_READFAIL=notfound GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api "repos/o/r/actions/runs?access_token=0123456789abcdef0123456789abcdef01234567&per_page=100" --jq '.x' >/dev/null 2>&1
check "G6b an api read names its path without its query string" \
    "main core http404 api repos/o/r/actions/runs" "$(sed -n 2p "$W/used")"
lacks "G6c no row carries a 40-hex token from the query" "0123456789abcdef0123456789abcdef01234567" "$(cat "$W/used")"
: > "$W/used"
GH_STUB_READFAIL=notfound GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api "search/issues?q=private terms" --jq '.x' >/dev/null 2>&1
check "G6h a query value with a space is dropped whole" "main core http404 api search/issues" "$(sed -n 2p "$W/used")"
: > "$W/used"
GH_STUB_READFAIL=notfound GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api "repos/o/r/contents/ghp_SECRETDUMMY0123456789" >/dev/null 2>&1
check "G6g a prefixed token in the path is masked" "main core http404 api repos/o/r/contents/<redacted>" "$(sed -n 2p "$W/used")"
: > "$W/used"
GH_STUB_READFAIL=notfound GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api "repos/o/r/contents/ghs""_$(printf 'a_b.c-%.0s' $(seq 1 20))eeee" >/dev/null 2>&1
check "G6i a long app token in the path is masked whole" "main core http404 api repos/o/r/contents/<redacted>" "$(sed -n 2p "$W/used")"
: > "$W/used"
GH_STUB_READFAIL=notfound GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api "repos/o/r/contents/$(printf 'a%.0s' $(seq 1 200))" >/dev/null 2>&1
check "G6d the summary is cut at 120 characters" "120" "$(sed -n 2p "$W/used" | cut -d' ' -f4- | tr -d '\n' | wc -c | tr -d ' ')"
: > "$W/used"
GH_STUB_READFAIL=notfound GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" api graphql -f query='query { viewer { login } }' >/dev/null 2>&1
check "G6e a graphql read names only api graphql, never its query" "main graphql http404 api graphql" "$(sed -n 2p "$W/used")"
check "G6f the read token's own row stays two columns" "read graphql" "$(sed -n 1p "$W/used")"
: > "$W/used"
GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr comment 12 --body x >/dev/null 2>&1
GH_READ_OFF=1 GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
check "G3 a write and a read that never ran append no row" "" "$(cat "$W/used")"
lacks "G3b no row carries the token" "$READTOK" "$(cat "$W/used")"
GH_READ_USED_FILE="$W/no-such-dir/used" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>"$W/err"
rc=$?
check "G4 an unwritable count file never fails the read and never prints" "0|" "$rc|$(cat "$W/err")"
rm -f "$W/gone"
GH_READ_USED_FILE="$W/gone" GH_READ_ENV_ROOT="$W/root" bash "$HELPER" pr view 12 >/dev/null 2>&1
check "G4b a removed count file is not recreated by a late read" "no" "$([ -e "$W/gone" ] && echo yes || echo no)"
if [ -n "$_TIMEOUT_BIN" ]; then
    : > "$W/used"
    GH_STUB_HANG=20 GH_READ_TIMEOUT=10 GH_READ_USED_FILE="$W/used" GH_READ_ENV_ROOT="$W/root" "$_TIMEOUT_BIN" -k 1 2 bash "$HELPER" pr view 12 >/dev/null 2>&1
    check "G5 a read killed by the caller's outer timeout still leaves its row" "read graphql" "$(cat "$W/used")"
fi

AMBTOK=ghp_AMBIENTDUMMY0123456789
KEYTOK=ghp_KEYRINGDUMMY0123456789
DOTTOK=ghp_DOTENVDUMMY0123456789
: > "$W/seen"
seen() { cat "$GHLOG" "$W/err" >> "$W/seen" 2>/dev/null; }
MACSEC="" KC_HOME="$HOME"
if [ "$(uname -s)" = Darwin ]; then
    mkdir -p "$W/macsec" "$W/kchome/Library/Keychains" || exit 1
    : >"$W/kchome/Library/Keychains/login.keychain-db"
    cat >"$W/macsec/security" <<'STUB'
#!/usr/bin/env bash
verb="${1:-}"; shift
case "$verb" in
    show-keychain-info) [ "$(busctl --user get-property org.freedesktop.secrets /org/freedesktop/secrets/aliases/default org.freedesktop.Secret.Collection Locked)" != "b true" ] || exit 36 ;;
    find-generic-password)
        while [ $# -gt 0 ]; do case "$1" in -s) svc="$2"; shift ;; -a) key="$2"; shift ;; esac; shift; done
        case "$svc" in himmel:project:*) exec secret-tool lookup service himmel key "$key" project "${svc#himmel:project:}" ;; esac
        exec secret-tool lookup service himmel key "$key" scope user ;;
    *) exit 1 ;;
esac
STUB
    chmod +x "$W/macsec/security"
    MACSEC="$W/macsec:" KC_HOME="$W/kchome"
    [ "$(PATH="$MACSEC$PATH" command -v security)" = "$W/macsec/security" ] || { echo "FAIL - the security stand-in does not resolve first"; exit 1; }
fi
stub_keyring() {
    TMP="$1"; mkdir -p "$TMP"
    # shellcheck source=scripts/lib/fixtures/keyring-stub.sh
    . "$REPO/scripts/lib/fixtures/keyring-stub.sh"
    export HOME="$KC_HOME" PATH="$MACSEC$PATH"
    kreset
    printf 'service=himmel key=himmel_github_token_vm2 scope=user\t%s\n' "$KEYTOK" > "$KSTUB_STORE"
}
# shellcheck disable=SC2030  # the exported token is meant to stay inside the row's subshell
( export himmel_github_token_vm2="$AMBTOK"; run_gh_read "$W/root" pr view 12 )
check "F1 an exported token never beats the fixture root's" "$READTOK" "$(last_tok)"; seen
( stub_keyring "$W/k1"; run_gh_read "$W/root" pr view 12 )
check "F2 a keyring token never beats the fixture root's" "$READTOK" "$(last_tok)"; seen
mkdir -p "$W/creds" && printf '%s' "$KEYTOK" > "$W/creds/himmel_github_token_vm2"
CREDENTIALS_DIRECTORY="$W/creds" run_gh_read "$W/root" pr view 12
check "F3 a credentials-dir token never beats the fixture root's" "$READTOK" "$(last_tok)"; seen

mkdir -p "$W/tree/scripts/lib"
for f in "$REPO"/scripts/lib/*; do ln -s "$f" "$W/tree/scripts/lib/${f##*/}"; done
printf 'himmel_github_token_vm2=%s\n' "$DOTTOK" > "$W/tree/.env"
run_default() { : > "$GHLOG"; ( unset GH_READ_ENV_ROOT; bash "$W/tree/scripts/lib/gh-read.sh" "$@" 2>"$W/err" >/dev/null ); return 0; }
run_default pr view 12
check "N1 no fixture root: the default root's .env serves the token" "$DOTTOK" "$(last_tok)"; seen
( stub_keyring "$W/k2"; run_default pr view 12 )
check "N2 no fixture root: the keyring still beats .env" "$KEYTOK" "$(last_tok)"; seen
# shellcheck disable=SC2031  # a second row-local export, not the F1 one
( stub_keyring "$W/k3"; export himmel_github_token_vm2="$AMBTOK"; run_default pr view 12 )
check "N3 no fixture root: the environment still beats the keyring" "$AMBTOK" "$(last_tok)"; seen

leaked() {
    local t
    grep -oE '(github_pat_|gh[pousr]_)[A-Za-z0-9_]+' "$1" | sort -u | while read -r t; do
        case " $READTOK $AMBTOK $KEYTOK $DOTTOK " in *" $t "*) ;; *) printf '%s ' "$t" ;; esac
    done
}
check "F4 every token the F and N rows handed gh or printed is a fixture" "" "$(leaked "$W/seen")"
printf 'tok=ghp_NOTAFIXTURE0123456789\n' > "$W/leak-probe"
check "F4b control: a non-fixture token is reported" "ghp_NOTAFIXTURE0123456789 " "$(leaked "$W/leak-probe")"

cat > "$W/f0.py" <<'F0PY'
import re, sys, os

ROOT = sys.argv[1]
MARK = 'gh-main-ok:'
VERBS = r'(?:pr\s+(?:view|list|checks|status|diff)|repo\s+view|run\s+(?:list|view)|issue\s+(?:view|list)|api)\b'
ARG = r'(?:-\S+|\d+[smhd]?|\$\{\w+:?[-+][^}]*\}|\$\{?\w+\}?|Q)'
WRAP = r'(?:timeout|bounded|env|command|nice|nohup|exec|time|in_reviewed|\$_TIMEOUT_BIN|\$\{_TIMEOUT_BIN[^}]*\})'
PREFIX = r'(?:(?:\w+=\S*|' + WRAP + r'(?:\s+' + ARG + r')*)\s+)*'
START = r'(?:^|\$\(|\|\||\||&&|;|!|\(|\{|\b(?:then|do|else|if|elif|while|until)\b)\s*'
GH_HIT = re.compile(START + PREFIX + r'gh\s+(' + VERBS + r')')


def wanted(path):
    base = os.path.basename(path)
    if not path.endswith(('.sh', '.py', '.mjs')):
        return False
    if '/fixtures/' in path or '/testdata/' in path or base.startswith('test-') or '-test-' in base:
        return False
    return True


def blank_heredocs(lines):
    out, end = [], None
    for ln in lines:
        if end is not None:
            if ln.strip() == end:
                end = None
            out.append('')
            continue
        out.append(ln)
        m = re.search(r'<<-?\s*([\'"]?)([A-Za-z_]\w*)\1', ln)
        if m and '<<<' not in ln:
            end = m.group(2)
    return out


def mask_text(text):
    out, cuts = [], {}
    st, i, n, line = ['c'], 0, len(text), 0
    while i < n:
        ch, top = text[i], st[-1]
        if ch == '\n':
            out.append('\n'); line += 1; i += 1
            continue
        if top == 'd':
            if ch == '\\':
                i += 2 if text[i + 1:i + 2] != '\n' else 1
                continue
            if ch == '"':
                st.pop(); i += 1; continue
            if text.startswith('$(', i):
                st.append('p'); out.append('$('); i += 2; continue
            i += 1
            continue
        if ch == '#' and (i == 0 or text[i - 1] in ' \t;&|(\n'):
            j = text.find('\n', i)
            j = n if j < 0 else j
            cuts[line] = i - (text.rfind('\n', 0, i) + 1)
            i = j
            continue
        if ch == '\\':
            out.append(text[i:i + 2]); line += text[i:i + 2].count('\n'); i += 2
            continue
        if ch == "'":
            j = text.find("'", i + 1)
            j = n - 1 if j < 0 else j
            out.append('Q' + '\n' * text[i:j].count('\n')); line += text[i:j].count('\n'); i = j + 1
            continue
        if ch == '`':
            j = text.find('`', i + 1)
            j = n - 1 if j < 0 else j
            out.append('Q' + '\n' * text[i:j].count('\n')); line += text[i:j].count('\n'); i = j + 1
            continue
        if ch == '"':
            m = re.match(r'"(\$\{?\w+\}?)"', text[i:])
            if m:
                out.append(m.group(1).replace('{', '').replace('}', '')); i += m.end(); continue
            st.append('d'); out.append('Q'); i += 1
            continue
        if text.startswith('$(', i):
            st.append('p'); out.append('$('); i += 2; continue
        if ch == ')' and top == 'p':
            st.pop(); out.append(')'); i += 1; continue
        out.append(ch); i += 1
    return ''.join(out), cuts


def normalise(text):
    text = re.sub(r'"\$\{\w+:-gh\}"', 'gh', text)
    text = re.sub(r'\$\{\w+:-gh\}', 'gh', text)
    return re.sub(r'(?<![\\`])`([^`\n]*)`', r'$(\1)', text)


def api_is_read(tokens):
    graphql = field = 0
    prev = ''
    for a in tokens:
        if prev in ('-X', '--method') and a != 'GET':
            return False
        if a in ('--input',) or a.startswith('--input=') or '=@' in a:
            return False
        if a == 'graphql':
            graphql = 1
        elif a in ('-f', '-F', '--field', '--raw-field') or re.match(r'^(-f|-F).', a) or a.startswith(('--field=', '--raw-field=')):
            field = 1
        elif a in ('-XGET', '--method=GET'):
            pass
        elif re.match(r'^-X.', a) or a.startswith('--method='):
            return False
        elif 'mutation' in a:
            return False
        prev = a
    return field == 0 or graphql == 1


def tokens_after(plain, pos):
    toks, cur, q, depth = [], '', None, 0
    i, s = pos, plain
    while i < len(s):
        c = s[i]
        if q:
            if c == q:
                q = None
            else:
                cur += c
        elif c in '\'"':
            q = c
        elif c == '$' and s[i + 1:i + 2] == '(':
            depth += 1; cur += '$('; i += 1
        elif c == ')':
            if depth == 0:
                break
            depth -= 1; cur += c
        elif c in ';|&<>' and depth == 0:
            break
        elif c in ' \t':
            if cur:
                toks.append(cur); cur = ''
        else:
            cur += c
        i += 1
    if cur:
        toks.append(cur)
    return toks


def verb_is_read(plain_line, verb_start):
    toks = tokens_after(plain_line, verb_start)
    if toks and toks[0] == 'api':
        return api_is_read(toks[1:])
    return True


def logical_lines(masked_lines, raw_lines):
    out, i = [], 0
    while i < len(masked_lines):
        j, m, r = i, masked_lines[i], raw_lines[i]
        while m.rstrip().endswith('\\') and j + 1 < len(masked_lines):
            j += 1
            m = m.rstrip()[:-1] + ' ' + masked_lines[j]
            r = r + '\n' + raw_lines[j]
        out.append((i, m, r))
        i = j + 1
    return out


def scan_shell(path, text):
    hits = []
    raw_lines = text.split('\n')
    text = '\n'.join(blank_heredocs(raw_lines))
    norm = normalise(text)
    masked, cuts = mask_text(norm)
    mlines, nlines = masked.split('\n'), norm.split('\n')
    plain = [(l[:cuts[k]] if k in cuts else l) for k, l in enumerate(nlines)]
    plain_vars, helper_vars = set(), set()
    for k, l in enumerate(plain):
        for m in re.finditer(r'(?:^|[\s;(])(\w+)=(["\']?)gh\2(?=\s|;|\)|$)', l):
            if not re.search(r'\|\|\s*$', l[:m.start(1)]):
                plain_vars.add(m.group(1))
        for m in re.finditer(r'(?:^|[\s;(])(\w+)=("?)[^\s;]*(?:gh-read\.sh|\$\{?GH_READ_\w+)', l):
            helper_vars.add(m.group(1))
    plain_vars -= helper_vars
    var_hit = None
    if plain_vars:
        names = '|'.join(re.escape(v) for v in sorted(plain_vars))
        var_hit = re.compile(START + PREFIX + r'\$\{?(?:' + names + r')\}?\s+(' + VERBS + r')')
    for k, m, r in logical_lines(mlines, raw_lines):
        if MARK in r:
            continue
        joined = ' '.join(plain[k:k + r.count('\n') + 1])
        apis = [x.start(1) for x in re.finditer(r'(?:\bgh|"?\$\{?\w+\}?"?)\s+(api)\b', joined)]
        ms = []
        for rx in (GH_HIT, var_hit):
            if rx is not None:
                ms += list(rx.finditer(m))
        ms.sort(key=lambda x: x.start())
        n_api = 0
        for mm in ms:
            if mm.group(1) == 'api':
                pos = apis[n_api] if n_api < len(apis) else None
                n_api += 1
                if pos is not None and not verb_is_read(joined, pos):
                    continue
            hits.append((path, k + 1, raw_lines[k].strip()))
            break
    return hits


def scan_script(path, text):
    hits = []
    cmt = '#' if path.endswith('.py') else '//'
    for k, ln in enumerate(text.split('\n')):
        if MARK in ln:
            continue
        code, q, i = '', None, 0
        while i < len(ln):
            c = ln[i]
            if q:
                code += c
                if c == '\\':
                    code += ln[i + 1:i + 2]; i += 1
                elif c == q:
                    q = None
            elif c in '\'"`':
                q = c; code += c
            elif ln.startswith(cmt, i) and not (cmt == '//' and ln[i - 1:i] == ':'):
                break
            else:
                code += c
            i += 1
        if re.search(r'''(?<![\w.-])(['"])gh\1(?![\w.-])''', code) and not re.search(r'existsSync|isfile|\.exists\(|is_file', code):
            hits.append((path, k + 1, ln.strip()))
    return hits


def main():
    hits = []
    for path in sys.stdin.read().split('\n'):
        path = path.strip()
        if not path or not wanted(path):
            continue
        with open(os.path.join(ROOT, path), encoding='utf-8', errors='replace') as fh:
            text = fh.read()
        hits += scan_shell(path, text) if path.endswith('.sh') else scan_script(path, text)
    for path, k, ln in hits:
        print('%s:%d: %s' % (path, k, ln[:160]))


main()
F0PY
f0_hits() {
    rm -rf "$W/f0t"; mkdir -p "$W/f0t/scripts/handover"
    printf '%s\n' "$2" > "$W/f0t/scripts/handover/ctl.$1"
    printf 'scripts/handover/ctl.%s\n' "$1" | python3 -I "$W/f0.py" "$W/f0t" 2>/dev/null | grep -c .
}
f0_row() { check "F0 $2" "$1" "$(f0_hits "$3" "$4")"; }
f0_row 1 'control: timeout -k 2 30 gh pr list is a hit' sh 'timeout -k 2 30 gh pr list --state open'  # gnu-ok: scanner input text, never run
f0_row 1 'control: bounded 30 gh api x is a hit' sh 'bounded 30 gh api x'
f0_row 1 'control: x=$(gh repo view) is a hit' sh 'x=$(gh repo view --json name)'
f0_row 1 'control: x=`gh pr list` is a hit' sh 'x=`gh pr list --state open`'
f0_row 1 'control: "${GH_CMD:-gh}" pr view is a hit' sh '"${GH_CMD:-gh}" pr view 1'
f0_row 1 'control: a variable set from ${X:-gh} then used on pr view is a hit' sh $'GH="${X_GH:-gh}"\n"$GH" pr view 1'
f0_row 1 'control: GH="gh" then an api rulesets read is a hit' sh $'GH="gh"\n"$GH" api repos/o/r/rulesets/1'
f0_row 1 'control: execFileSync(gh, [pr, list]) is a hit' mjs "execFileSync('gh', ['pr','list'])"
f0_row 1 "control: os.environ.get('X') or 'gh' is a hit" py "gh = os.environ.get('X') or 'gh'"
f0_row 0 'control: gh named in an echoed message is no hit' sh 'echo "(gh repo view failed)"'
f0_row 0 'control: gh named in backticks inside a quoted printf is no hit' sh $'printf -- \'query via `gh pr list`\\n\''
f0_row 0 'control: gh named in a comment is no hit' sh '# gh pr list'
f0_row 0 'control: "$GH_READ_BIN" pr view is no hit' sh '"$GH_READ_BIN" pr view 1'
f0_row 0 'control: gh pr merge is no hit' sh 'gh pr merge 1 --squash'
f0_row 0 'control: a POST api call is no hit' sh 'gh api -X POST repos/o/r/issues/1/comments -f body=x'
f0_row 0 'control: gh run cancel is no hit' sh 'gh run cancel 5'
f0_row 0 'control: the fallback form [ -f "$G" ] || G=gh then "$G" pr view is no hit' sh $'[ -f "$G" ] || G=gh\n"$G" pr view 1'
f0_row 0 'control: a variable the file also points at the helper is no hit' sh $'GH="${GH_CMD:-gh}"\nGH_READ_LIB=/x/scripts/lib/gh-read.sh\nGH="$GH_READ_LIB"\n"$GH" pr view 1'
f0_row 0 'control: a hit with gh-main-ok on its line is no hit' sh $'GH="gh"\n"$GH" api x  # gh-main-ok: permission-dependent answer'
f0_row 1 'control: in_reviewed gh pr view is a hit' sh 'in_reviewed gh pr view 1'
f0_row 1 'control: in_reviewed ${t:+"$t" -k 5 30} gh pr view is a hit' sh 'x=$(in_reviewed ${t:+"$t" -k 5 30} gh pr view 1 --json headRefOid)'
f0_row 0 'control: in_reviewed gh pr view with gh-main-ok on its line is no hit' sh 'in_reviewed gh pr view 1  # gh-main-ok: verdict-write read'
mkdir -p "$W/f0wv/scripts/handover/chief-kit"
sed 's/# gh-main-ok: [^#]*$//' "$REPO/scripts/handover/write-verdict.sh" > "$W/f0wv/scripts/handover/write-verdict.sh"
cmp -s "$REPO/scripts/handover/write-verdict.sh" "$W/f0wv/scripts/handover/write-verdict.sh" && fail "F0 control: the write-verdict.sh copy equals the original (no marker was stripped)"
f0_wv="$(printf 'scripts/handover/write-verdict.sh\n' | python3 -I "$W/f0.py" "$W/f0wv" 2>/dev/null)"
check "F0 control: write-verdict.sh without its gh-main-ok marker is a hit on the --bind head read" "yes" "$(case "$f0_wv" in (*'in_reviewed'*'gh pr view "$PR"'*) echo yes ;; esac)"
mkdir -p "$W/f0real/scripts/handover/chief-kit"
sed 's|CHIEF_WAIT_GH:-\$GH_READ_BIN|CHIEF_WAIT_GH:-gh|' "$REPO/scripts/handover/chief-kit/chief-wait.sh" > "$W/f0real/scripts/handover/chief-kit/chief-wait.sh"
cmp -s "$REPO/scripts/handover/chief-kit/chief-wait.sh" "$W/f0real/scripts/handover/chief-kit/chief-wait.sh" && fail "F0 control: the chief-wait.sh copy equals the original (nothing moved)"
f0_mut="$(printf 'scripts/handover/chief-kit/chief-wait.sh\n' | python3 -I "$W/f0.py" "$W/f0real" 2>/dev/null)"
check "F0 control: chief-wait.sh with its PR watch seam default back on gh is a hit" "yes" "$(case "$f0_mut" in (*'"$gh_cmd" api'*) echo yes ;; esac)"
f0_tracked="$(git -C "$REPO" ls-files scripts/handover)"
check "F0 reads the tracked files (chief-wait.sh is among them, so the empty result below is not vacuous)" "yes" "$(case "$f0_tracked" in (*chief-kit/chief-wait.sh*) echo yes ;; esac)"
check "F0 no read-shaped gh call under scripts/handover is unjustified" "" "$(printf '%s\n' "$f0_tracked" | python3 -I "$W/f0.py" "$REPO" 2>&1)"

export HIMMEL_QUOTA_DIR="$W/quota"
now=$(date +%s)
qrows() {
    : > "$W/quota/quota.tsv"
    local r name rem off
    for r in "$@"; do
        IFS=: read -r name rem off <<< "$r"
        printf '%s\tcore\t%s\t5000\t%s\t%s\tok\n' "$name" "$rem" "$((now + off))" "$now" >> "$W/quota/quota.tsv"
    done
}
hrun() {
    : > "$GHLOG"
    GH_READ_ENV_ROOT="$1" bash "$HELPER" "${@:2}" >"$W/out" 2>"$W/err"
    HRC=$?
}
glog() { tr '\n' '|' < "$GHLOG" | sed 's/|$//'; }
qrows main:100:600
GH_STUB_READFAIL=1 hrun "$W/root" run view 5
check "H1 a rate-limited read token with main under the floor makes no main call" "tok=$READTOK argv=run view 5" "$(glog)"
check "H1a the paused read exits 75" "75" "$HRC"
has "H1b the pause names the core bucket and the main token" "QUOTA-PAUSE github core token=main" "$(cat "$W/err")"
: > "$W/refused"
GH_STUB_READFAIL=1 GH_READ_REFUSED_FILE="$W/refused" hrun "$W/root" run view 5
check "H1c the pause writes one main core rate-limit row" "main core rate-limit" "$(cat "$W/refused")"
qrows main:4000:600
GH_STUB_READFAIL=1 hrun "$W/root" run view 5
check "H1d control: main above the floor still takes the fallback" "tok=$READTOK argv=run view 5|tok=main argv=run view 5" "$(glog)"
qrows main:100:600
GH_STUB_READFAIL=1 hrun "$W/root" pr view 12
check "H1e a GraphQL read is not gated by a core row" "tok=$READTOK argv=pr view 12|tok=main argv=pr view 12" "$(glog)"
rm -f "$W/quota/quota.tsv"
GH_STUB_READFAIL=1 hrun "$W/root" run view 5
check "H1f no quota table: the fallback runs as before" "tok=$READTOK argv=run view 5|tok=main argv=run view 5" "$(glog)"

qrows main:4000:600
GH_STUB_READFAIL=1 hrun "$W/root2" run view 5
check "H2 a refused first read token passes the read to the second, not to main" "tok=$READTOK argv=run view 5|tok=$READTOK2 argv=run view 5" "$(glog)"
check "H2a the second token's answer returns rc 0" "0" "$HRC"
GH_STUB_READFAIL=1 GH_STUB_READ2FAIL=1 hrun "$W/root2" run view 5
check "H2b both read tokens refused: main is the last resort" "tok=$READTOK argv=run view 5|tok=$READTOK2 argv=run view 5|tok=main argv=run view 5" "$(glog)"
GH_STUB_READFAIL=1 GH_STUB_READ2FAIL=1 GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" run view 5
check "H2c no-fallback: both read tokens are tried and main never" "tok=$READTOK argv=run view 5|tok=$READTOK2 argv=run view 5" "$(glog)"
check "H2d no-fallback: the refused read keeps its non-zero exit" "1" "$HRC"

qrows read:100:600 main:4000:600
hrun "$W/root2" run view 5
check "H3 a read token under the floor with its reset ahead is parked: the second serves" "tok=$READTOK2 argv=run view 5" "$(glog)"
qrows read:100:-10 main:4000:600
hrun "$W/root2" run view 5
check "H3a a parked row whose reset has passed is served again" "tok=$READTOK argv=run view 5" "$(glog)"
qrows read:100:600 main:4000:600
GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root" run view 5
check "H3c no-fallback with the only read token parked: no call, not even on main" "" "$(glog)"
check "H3d no-fallback with the only read token parked: exit 75" "75" "$HRC"
has "H3e no-fallback pause names the parked read token" "token=read" "$(cat "$W/err")"
qrows main:4000:600
GH_STUB_READFAIL=1 GH_STUB_READ2FAIL=notfound GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" run view 5
check "H3f no-fallback: a rate-limited first token and a 404 on the second never reach main" "tok=$READTOK argv=run view 5|tok=$READTOK2 argv=run view 5" "$(glog)"
check "H3g no-fallback: that refusal keeps its non-zero exit" "1" "$HRC"
qrows read:100:600 main:4000:600
GH_STUB_READ2FAIL=notfound GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" run view 5
check "H3h no-fallback: a parked first token and a 404 on the second never reach main" "tok=$READTOK2 argv=run view 5" "$(glog)"
qrows read:100:600 read2:100:600 main:4000:600
hrun "$W/root2" run view 5
check "H3b both read tokens parked with main healthy: the read goes to main" "tok=main argv=run view 5" "$(glog)"
qrows read:100:600 read2:100:600 main:100:600
hrun "$W/root2" run view 5
check "H4 every token under the floor: no call at all" "" "$(glog)"
check "H4a every token under the floor: exit 75" "75" "$HRC"
has "H4b every token under the floor: the line names the reset" "reset=" "$(cat "$W/err")"
qrows read:-:600 main:4000:600
hrun "$W/root2" run view 5
check "H6 a row the scan gate calls low (ok, with no number) is parked too" "tok=$READTOK2 argv=run view 5" "$(glog)"
qrows read:450:600 main:4000:600
GHQ_SCAN_FLOOR=400 GH_BUDGET_FLOOR=1000 hrun "$W/root2" run view 5
check "H6a GHQ_SCAN_FLOOR moves the parking floor and GH_BUDGET_FLOOR does not" "tok=$READTOK argv=run view 5" "$(glog)"
qrows main:100:600
hrun "$W/emptyroot" run view 5
check "H5 no read token configured: main is called even under the floor (nothing was refused, so nothing falls back)" "tok=main argv=run view 5" "$(glog)"
rm -f "$W/quota/quota.tsv"

forget() { rm -rf "$W/quota"; mkdir -p "$W/quota"; : > "$ASKLOG"; }
asks() { tr '\n' ' ' < "$ASKLOG" | sed 's/ $//'; }
grows() {
    : > "$W/quota/quota.tsv"
    local r name rem off
    for r in "$@"; do
        IFS=: read -r name rem off <<< "$r"
        printf '%s\tgraphql\t%s\t5000\t%s\t%s\tok\n' "$name" "$rem" "$((now + off))" "$now" >> "$W/quota/quota.tsv"
    done
}
READV="run view 5" LISTV="pr view 12"
OWN_LINE="gh-read: no read token of another account works or has anything left; reading on the main token's account"
UNKNOWN_LINE="gh-read: the account of a read token is unknown; counting it as the main token's"
for kind in core graphql; do
    if [ "$kind" = core ]; then rows=qrows shape="$READV"; else rows=grows shape="$LISTV"; fi
    # shellcheck disable=SC2086  # the shape is a word list on purpose
    {
    forget
    ACC_READ=1 hrun "$W/root2" $shape
    check "AC1 $kind: the token on another account is asked although it is second" "tok=$READTOK2 argv=$shape" "$(glog)"
    check "AC1a $kind: with no line on stderr" "" "$(cat "$W/err")"
    ACC_READ=1 hrun "$W/root2" $shape
    check "AC2 $kind: whose a token is gets asked once over two calls" "main read read2" "$(asks)"
    check "AC2a $kind: the second call chose the same token" "tok=$READTOK2 argv=$shape" "$(glog)"

    forget; $rows main:4500:600 read:2000:600 read2:3000:600
    hrun "$W/root2" $shape
    check "AC3 $kind: of two others the one with more left is asked" "tok=$READTOK2 argv=$shape" "$(glog)"
    $rows main:4500:600 read:3000:600 read2:2000:600
    hrun "$W/root2" $shape
    check "AC3a $kind: and the first when it has more left" "tok=$READTOK argv=$shape" "$(glog)"
    $rows main:4500:600 read:10:-5 read2:3000:600
    hrun "$W/root2" $shape
    check "AC3b $kind: a row whose reset has passed counts as full" "tok=$READTOK argv=$shape" "$(glog)"

    forget; $rows main:4500:600 read:3000:600 read2:4500:600
    ACC_READ2=1 hrun "$W/root2" $shape
    check "AC4 $kind: a token on the main token's account waits, however much it has left" "tok=$READTOK argv=$shape" "$(glog)"
    ACC_READ2=1 GH_STUB_READFAIL=1 hrun "$W/root2" $shape
    check "AC4a $kind: it is used when the other one is refused" "tok=$READTOK argv=$shape|tok=$READTOK2 argv=$shape" "$(glog)"
    check "AC4b $kind: and one line says so" "$OWN_LINE" "$(cat "$W/err")"
    ACC_READ2=1 GH_STUB_READFAIL=1 GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" $shape
    check "AC4c $kind: no-fallback: a rate-limited read does not move on to it" "tok=$READTOK argv=$shape" "$(glog)"
    $rows main:4500:600 read:0:600 read2:4500:600
    ACC_READ2=1 hrun "$W/root2" $shape
    check "AC4d $kind: it is used when the other one has nothing left" "tok=$READTOK2 argv=$shape" "$(glog)"
    check "AC4e $kind: and one line says so" "$OWN_LINE" "$(cat "$W/err")"

    forget
    ACC_READ=none ACC_READ2=1 hrun "$W/root2" $shape
    check "AC5 $kind: a token of unknown account counts as main's; the read still runs" "tok=$READTOK argv=$shape" "$(glog)"
    has "AC5a $kind: and that is said" "$UNKNOWN_LINE" "$(cat "$W/err")"
    ACC_READ=none ACC_READ2=1 hrun "$W/root2" $shape
    check "AC5b $kind: once, not on every call" "0" "$(grep -cF "$UNKNOWN_LINE" "$W/err")"
    forget
    ACC_READ=none hrun "$W/root2" $shape
    check "AC5c $kind: a token known to be of another account goes before the unknown one" "tok=$READTOK2 argv=$shape" "$(glog)"
    }
done

forget; grows main:4500:600 read:300:600 read2:100:600
hrun "$W/root2" pr view 12
check "AC6 a GraphQL read uses another account down to nothing before main" "tok=$READTOK argv=$LISTV" "$(glog)"

forget
hrun "$W/root" run view 5
mkdir -p "$W/root3"
printf 'himmel_github_token_vm2=ghp_CHANGED0123456789\n' > "$W/root3/.env"
hrun "$W/root3" run view 5
hrun "$W/root3" run view 5
check "AC7 a changed token is asked again, once" "main read another" "$(asks)"
: > "$ASKLOG"
printf 'x: y\n' > "$GH_CONFIG_DIR/hosts.yml"
hrun "$W/root3" run view 5
check "AC7a a changed sign-in of the main token is asked again" "main" "$(asks)"
rm -f "$GH_CONFIG_DIR/hosts.yml"

forget
: > "$GHLOG"
ACC_READ2=1 GH_TOKEN=$READTOK GH_READ_ENV_ROOT="$W/root2" bash "$HELPER" run view 5 >/dev/null 2>"$W/err"
check "AC8 a read token in GH_TOKEN is not taken for the main token" "tok=$READTOK argv=$READV" "$(glog)"

forget
hrun "$W/root2" run view 5
: > "$W/quota/quota.tsv"
( . "$REPO/scripts/lib/gh-quota.sh"; GH_READ_ENV_ROOT="$W/root2" ghq_refresh )
check "AC9 the account rows are there after a refresh, one per token" "main 1|read 2|read2 3" "$(cut -f1,3 "$W/quota/accounts.tsv" | sort | tr '\t\n' ' |' | sed 's/|$//')"
: > "$ASKLOG"
hrun "$W/root2" run view 5
check "AC9a and a read asks nothing more" "" "$(asks)"
leaks() { grep -rlE 'READTOKEN|CHANGED0|ghp_' "$@"; echo "rc=$?"; }
check "AC10 no file and no output holds a token or its beginning (grep ran and found none)" "rc=1" "$(leaks "$W/quota" "$W/err" "$W/out")"
printf '%s\n' "$READTOK" > "$W/leak"
check "AC10b control: a file with a token is found" "$W/leak rc=0" "$(leaks "$W/quota" "$W/leak" | tr '\n' ' ' | sed 's/ $//')"
rm -f "$W/leak"
lacks "AC10a no argument list holds one" "ghp_" "$(sed 's/^tok=[^ ]* //' "$GHLOG")"
chmod 500 "$W/quota"
if [ -w "$W/quota" ]; then
    echo "SKIP AC11: running as root"
else
    rm -f "$W/quota/x"
    : > "$ASKLOG"
    HIMMEL_QUOTA_DIR="$W/quota/no" hrun "$W/root2" run view 5
    check "AC11 where nothing can be remembered nothing is asked, and the read runs" "|tok=$READTOK argv=$READV" "$(asks)|$(glog)"
fi
chmod 700 "$W/quota"

forget; grows main:4000:600 read:0:600
: > "$W/refused"
GH_READ_NO_MAIN_FALLBACK=1 GH_READ_REFUSED_FILE="$W/refused" hrun "$W/root" pr view 12
check "AC12 a scan whose only read token has no GraphQL left calls nothing and exits 75" "|75" "$(glog)|$HRC"
has "AC12a the line names the bucket and the token" "QUOTA-PAUSE github graphql token=read remaining=0" "$(cat "$W/err")"
check "AC12b and reads as a rate limit to the scans" "yes" "$( . "$REPO/scripts/lib/gh-quota.sh"; ghq_is_rate_limited "$(cat "$W/err")" && echo yes)"
check "AC12c the refused row names the GraphQL bucket" "read graphql rate-limit" "$(cat "$W/refused")"
hrun "$W/root" pr view 12
check "AC12d a read that is no scan still goes to main" "tok=main argv=$LISTV" "$(glog)"
grows main:4000:600 read:0:600 read2:3000:600
GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" pr view 12
check "AC12e a scan uses the other token that has some left" "tok=$READTOK2 argv=$LISTV" "$(glog)"

mkdir -p "$W/root4"
printf 'himmel_github_token_vm2=%s\nhimmel_github_token_vm=%s\n' "$READTOK" ghp_CHANGED0123456789 > "$W/root4/.env"
for kind in core graphql; do
    if [ "$kind" = core ]; then rows=qrows shape="$READV"; else rows=grows shape="$LISTV"; fi
    # shellcheck disable=SC2086  # the shape is a word list on purpose
    {
    forget
    ACC_READ=1 ACC_READ2=1 GH_STUB_READFAIL=1 GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" $shape
    check "AC13 $kind: both read tokens on main's account: a scan stops at the first refusal for the limit" "tok=$READTOK argv=$shape|1" "$(glog)|$HRC"
    ACC_READ=1 ACC_READ2=1 GH_STUB_READFAIL=1 hrun "$W/root2" $shape
    check "AC13a $kind: any other read goes from there to main, not to the second one of that account" "tok=$READTOK argv=$shape|tok=main argv=$shape" "$(glog)"

    forget; $rows main:0:600 read:4500:600
    ACC_READ=1 GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root" $shape
    check "AC14 $kind: main has nothing left: a scan does not ask a read token of its account" "|75" "$(glog)|$HRC"
    has "AC14a $kind: the line names main" "QUOTA-PAUSE github $kind token=main" "$(cat "$W/err")"

    forget; $rows main:0:600 read:4500:600
    ACC_READ=none GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root" $shape
    check "AC14c $kind: main has nothing left: a scan does not ask a read token of unknown account" "|75" "$(glog)|$HRC"

    forget
    hrun "$W/root" $shape
    $rows main:4000:600 read:0:600
    GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root3" $shape
    check "AC15 $kind: a new token is not judged by what the old one had left" "tok=ghp_CHANGED0123456789 argv=$shape" "$(glog)"
    GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root3" $shape
    check "AC15a $kind: nor at the next read" "tok=ghp_CHANGED0123456789 argv=$shape" "$(glog)"
    check "AC15b $kind: the old numbers are gone, main's stay" "main" "$(cut -f1 "$W/quota/quota.tsv")"

    forget
    ACC_READ2=1 GH_STUB_READFAIL=1 hrun "$W/root2" $shape
    awk -F'\t' '$1 != "read"' "$W/quota/accounts.tsv" > "$W/acc" && cat "$W/acc" > "$W/quota/accounts.tsv"
    ACC_READ=1 hrun "$W/root4" $shape
    check "AC16 $kind: a second token that was replaced is not taken for one of main's account" "tok=ghp_CHANGED0123456789 argv=$shape" "$(glog)"
    }
done
forget; qrows main:100:600 read:4500:600
ACC_READ=1 hrun "$W/root" run view 5
check "AC14b with main under the REST floor no read asks a token of its account" "|75" "$(glog)|$HRC"

forget; qrows read:0:600
( . "$REPO/scripts/lib/gh-quota.sh"; ghq_account_put read aaaa 1; rm -f "$W/quota/.lock"; mkdir "$W/quota/.lock"; ghq_account_put read bbbb 2; rmdir "$W/quota/.lock" )
check "AC22 a new token whose old numbers cannot be dropped is not recorded yet" "aaaa" "$(cut -f2 "$W/quota/accounts.tsv")"

forget
: > "$GHLOG"
ACC_READ=1 GH_TOKEN=$READTOK2 GH_READ_ENV_ROOT="$W/root2" bash "$HELPER" run view 5 >/dev/null 2>"$W/err"
check "AC17 the second read token in GH_TOKEN is not taken for the main token" "tok=$READTOK2 argv=$READV" "$(glog)"

for kind in core graphql; do
    if [ "$kind" = core ]; then rows=qrows shape="$READV"; else rows=grows shape="$LISTV"; fi
    # shellcheck disable=SC2086  # the shape is a word list on purpose
    {
    forget
    ACC_MAIN=none GH_STUB_READFAIL=1 GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" $shape
    check "AC21 $kind: main's account unknown: a scan asks the second read token after a refusal, and not main" "tok=$READTOK argv=$shape|tok=$READTOK2 argv=$shape" "$(glog)"
    has "AC21a $kind: and the unknown account is said" "$UNKNOWN_LINE" "$(cat "$W/err")"
    $rows read:0:600 read2:3000:600
    ACC_MAIN=none GH_READ_NO_MAIN_FALLBACK=1 hrun "$W/root2" $shape
    check "AC21b $kind: also when the first one is set aside" "tok=$READTOK2 argv=$shape" "$(glog)"
    }
done

forget
printf 'x: y\n' > "$GH_CONFIG_DIR/hosts.yml"; touch -t 202601010101.01 "$GH_CONFIG_DIR/hosts.yml"
hrun "$W/root" run view 5
: > "$ASKLOG"
printf 'x: z\n' > "$GH_CONFIG_DIR/hosts.yml"; touch -t 202601010101.30 "$GH_CONFIG_DIR/hosts.yml"
hrun "$W/root" run view 5
check "AC18 a changed sign-in of the same size in the same minute is seen" "main" "$(asks)"
rm -f "$GH_CONFIG_DIR/hosts.yml"

forget
: > "$GHLOG"
GH_READ_ENV_ROOT="$W/root2" bash -c '. "$1"; IFS=,; gh_read run view 5' _ "$HELPER" >/dev/null 2>"$W/err"
check "AC19 a caller's own IFS does not change the order" "tok=$READTOK argv=$READV" "$(glog)"
check "AC20 after all this no file and no output holds a token" "rc=1" "$(leaks "$W/quota" "$W/err" "$W/out")"
forget
hrun "$W/root2" run view 5

mkdir -p "$W/g0root"
printf 'touch "%s/g0marker"\n' "$W" > "$W/g0evil.sh"
rm -f "$W/g0marker"
_GHR_LOAD_DOTENV="$W/g0evil.sh" run_gh_read "$W/g0root" pr view 12
check "G0 the environment never chooses the file gh-read.sh sources (_GHR_LOAD_DOTENV is ignored)" "" "$(ls "$W/g0marker" 2>/dev/null)"

SCAN_LOOP='for _n in $(compgen -e); do
    case "$_n" in WALLET_TOK_vm2|WALLET_TOK_vm) continue ;; esac
    case "${!_n}" in *"${WALLET_TOK_vm2:-@no-input@}"*|*"${WALLET_TOK_vm:-@no-input@}"*) printf "%s\n" "$_n" >> "$SCAN_SINK" ;; esac
done'
mkdir -p "$W/wallet" "$W/wallet-root"
git init -q "$W/wallet-root" || fail "PH0 the wallet root is a git checkout"
{ printf '%s\n' '#!/usr/bin/env bash' "$(printf 'SCAN_SINK=%q' "$W/wallet/wallet.leak")" "$SCAN_LOOP"; cat <<'STUB'
printf 'busctl %s\n' "$*" >> "$WALLET_LOG"
[ -z "${WALLET_BUS_LOG:-}" ] || printf '%s\n' "${DBUS_SESSION_BUS_ADDRESS-unset}" >> "$WALLET_BUS_LOG"
if [ "${WALLET_LOCKED:-}" = 1 ]; then echo "b true"; else echo "b false"; fi
STUB
} > "$W/wallet/busctl"
{ printf '%s\n' '#!/usr/bin/env bash' "$(printf 'SCAN_SINK=%q' "$W/wallet/wallet.leak")" "$SCAN_LOOP"; cat <<'STUB'
printf 'secret-tool %s\n' "$*" >> "$WALLET_LOG"
[ -z "${WALLET_BUS_LOG:-}" ] || printf '%s\n' "${DBUS_SESSION_BUS_ADDRESS-unset}" >> "$WALLET_BUS_LOG"
v=""
case "$*" in
    "lookup service himmel key himmel_github_token_vm2 scope user") v="${WALLET_TOK_vm2:-}" ;;
    "lookup service himmel key himmel_github_token_vm scope user") v="${WALLET_TOK_vm:-}" ;;
esac
[ -n "$v" ] || exit 1
printf '%s' "$v"
STUB
} > "$W/wallet/secret-tool"
{ printf '%s\n' '#!/usr/bin/env bash' "$(printf 'SCAN_SINK=%q' "$W/wallet/later.leak")" ': > "$SCAN_SINK"' "$SCAN_LOOP"; cat <<'STUB'
printf '%s|%s|%s\n' "${_GHR_TOK+set}" "${_GHR_TOK2+set}" "$(sort -u "$SCAN_SINK" | tr '\n' ' ' | sed 's/ $//')"
STUB
} > "$W/wallet/later-child"
mkdir -p "$W/wallet-dn"
for p in dirname timeout gtimeout git jq; do
    real="$(type -P "$p")" || continue
    { printf '%s\n' '#!/usr/bin/env bash' "$(printf 'SCAN_SINK=%q' "$W/wallet-dn/first.leak")" 'if [ ! -e "$SCAN_SINK" ]; then : > "$SCAN_SINK"' "$SCAN_LOOP" 'fi' "$(printf 'exec %q "$@"' "$real")"; } > "$W/wallet-dn/$p"
    chmod +x "$W/wallet-dn/$p"
done
mkdir -p "$W/wallet-few"
few=(awk cut dirname)
# shellcheck disable=SC2016
[ "$(bash -c 'echo "${BASH_VERSINFO[0]}"')" -lt 5 ] || few+=(date)
for p in "${few[@]}"; do
    printf '#!/bin/sh\necho %s >> "%s"\nexec "%s" "$@"\n' "$p" "$W/wallet-few/started" "$(type -P "$p")" > "$W/wallet-few/$p"
    chmod +x "$W/wallet-few/$p"
done
cat > "$W/wallet/gh" <<STUB
#!/usr/bin/env bash
compgen -e >> "$W/wallet/gh.env"
for n in \$(compgen -e); do
    case "\$n" in GH_TOKEN|WALLET_TOK_vm2|WALLET_TOK_vm) continue ;; esac
    case "\${!n}" in *"$READTOK"*|*"$READTOK2"*) printf '%s\n' "\$n" >> "$W/wallet/gh.leak" ;; esac
done
echo checked >> "$W/wallet/gh.checked"
exec "$W/bin/gh" "\$@"
STUB
chmod +x "$W/wallet/busctl" "$W/wallet/secret-tool" "$W/wallet/gh" "$W/wallet/later-child"
WGHLOG="$W/wallet-gh.log"
in_wallet() {
    : > "$W/wallet.log"; : > "$WGHLOG"; : > "$W/wallet/gh.env"; : > "$W/wallet/gh.leak"; : > "$W/wallet/wallet.leak"; : > "$W/wallet/gh.checked"; : > "$W/bus.log"
    GHLOG="$WGHLOG" WALLET_LOG="$W/wallet.log" DBUS_SESSION_BUS_ADDRESS="unix:path=$W/no-bus" \
        GH_READ_ENV_ROOT="$W/wallet-root" GH_READ_ENV_KEYRING=on HOME="$KC_HOME" PATH="$MACSEC$W/wallet:$PATH" "$@" >"$W/out" 2>"$W/err"
    WRC=$?
}
run_wallet() { in_wallet bash "$HELPER" "$@"; }
wstarts() { printf '%s %s %s' "$(grep -c . "$W/wallet.log")" "$(grep -c '^busctl ' "$W/wallet.log")" "$(grep -c '^secret-tool ' "$W/wallet.log")"; }
wglog() { tr '\n' '|' < "$WGHLOG" | sed 's/|$//'; }
MAIN_MISSING="gh-read: read token missing or unreadable; using the main token for reads"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 run_wallet run view 5
check "PH1 first token usable: 3 wallet starts (lines, busctl, secret-tool)" "3 1 2" "$(wstarts)"
check "PH1a the read used the first token" "tok=$READTOK argv=run view 5" "$(wglog)"
has "PH12 the gh child gets GH_TOKEN" "GH_TOKEN" "$(cat "$W/wallet/gh.env")"
lacks "PH12a the gh child's environment names no read-token variable" "himmel_github_token_" "$(cat "$W/wallet/gh.env")"
check "PH12b no file under the fixture root and no stderr holds a fixture token" "" \
    "$(grep -rlF -e "$READTOK" -e "$READTOK2" "$W/wallet-root" "$W/err")"
check "PH12c neither wallet.log nor an argv= field holds a fixture token" "" \
    "$(sed 's/^tok=[^ ]* //' "$WGHLOG" | cat "$W/wallet.log" - | grep -F -e "$READTOK" -e "$READTOK2")"
check "PH12d the gh child's environment holds no fixture token value but GH_TOKEN and the stub wallet's own inputs; the stub checked its one call" "0 1" \
    "$(grep -c . "$W/wallet/gh.leak") $(grep -c . "$W/wallet/gh.checked")"

WALLET_TOK_vm2="" WALLET_TOK_vm=$READTOK2 run_wallet run view 5
check "PH2 first missing: the read used the second token" "tok=$READTOK2 argv=run view 5" "$(wglog)"
check "PH2a first missing: stderr as on main (empty), rc 0" "|0" "$(cat "$W/err")|$WRC"

WALLET_TOK_vm2="ghp_bad token" WALLET_TOK_vm=$READTOK2 run_wallet run view 5
check "PH3 first malformed: the read used the second token" "tok=$READTOK2 argv=run view 5" "$(wglog)"
check "PH3a first malformed: stderr as on main (empty), rc 0" "|0" "$(cat "$W/err")|$WRC"

GH_STUB_READFAIL=auth WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK run_wallet run view 5
check "PH4 one token under both names, refused: one read-token attempt, then main" "tok=$READTOK argv=run view 5|tok=main argv=run view 5" "$(wglog)"
check "PH4a stderr as on main, rc 0" "gh-read: read token refused; using the main token for reads|0" "$(cat "$W/err")|$WRC"

qrows read:100:600 main:4000:600
WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 run_wallet run view 5
check "PH5 first token under the floor: the read used the second token" "tok=$READTOK2 argv=run view 5" "$(wglog)"
check "PH5a stderr as on main (empty), rc 0" "|0" "$(cat "$W/err")|$WRC"
rm -f "$W/quota/quota.tsv"

GH_STUB_READFAIL=auth WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 run_wallet run view 5
check "PH6 first refused: the read rode the second token" "tok=$READTOK argv=run view 5|tok=$READTOK2 argv=run view 5" "$(wglog)"
check "PH6a first refused: 6 wallet starts (lines, busctl, secret-tool)" "6 2 4" "$(wstarts)"
check "PH6b stderr as on main (empty), rc 0" "|0" "$(cat "$W/err")|$WRC"
check "PH6c with both tokens loaded, neither gh child's environment holds a fixture token value but GH_TOKEN and the stub wallet's own inputs; the stub checked both calls" "0 2" \
    "$(grep -c . "$W/wallet/gh.leak") $(grep -c . "$W/wallet/gh.checked")"

qrows read:100:600 read2:100:600 main:4000:600
GH_READ_NO_MAIN_FALLBACK=1 WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 run_wallet run view 5
check "PH7 both read tokens under the floor, no-fallback: no gh call, exit 75" "|75" "$(wglog)|$WRC"
has "PH7a the QUOTA-PAUSE line names the first read token, as on main" "QUOTA-PAUSE github core token=read remaining=100 floor=500" "$(cat "$W/err")"
check "PH7b one stderr line, as on main" "1" "$(grep -c . "$W/err")"
rm -f "$W/quota/quota.tsv"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 run_wallet pr comment 12 --body x
check "PH8 a write shape as a program: no wallet start, the main token" "0|tok=main argv=pr comment 12 --body x" "$(grep -c . "$W/wallet.log")|$(wglog)"

WALLET_TOK_vm2="" WALLET_TOK_vm="" run_wallet run view 5
check "PH9 both missing: the main token" "tok=main argv=run view 5" "$(wglog)"
check "PH9a both missing: the warning once, stderr as on main, rc 0" "$MAIN_MISSING|0" "$(cat "$W/err")|$WRC"

WALLET_TOK_vm2="ghp_bad token" WALLET_TOK_vm="ghp_bad token" run_wallet run view 5
check "PH10 both malformed: the main token" "tok=main argv=run view 5" "$(wglog)"
check "PH10a both malformed: the warning once, stderr as on main, rc 0" "gh-read: read token malformed; using the main token for reads|0" "$(cat "$W/err")|$WRC"

WALLET_LOCKED=1 WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 run_wallet run view 5
check "PH11 locked wallet: the main token" "tok=main argv=run view 5" "$(wglog)"
check "PH11a locked wallet: stderr as on main, rc 0" "$MAIN_MISSING|0" "$(cat "$W/err")|$WRC"
check "PH11b locked wallet: busctl lines only, 2 of them (one per load: the first name, then the second)" "0 2" \
    "$(grep -vc '^busctl ' "$W/wallet.log") $(grep -c '^busctl ' "$W/wallet.log")"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -c '. "$1"; gh_read_init; printf "%s %s" "${_GHR_TOK:+set}" "${_GHR_TOK2:+set}"' _ "$HELPER"
check "PH13 sourced gh_read_init: both tokens set, 5 wallet starts, as on main" "set set|5 1 4" "$(cat "$W/out")|$(wstarts)"
WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -c '. "$1"; gh_read run view 5' _ "$HELPER"
check "PH13b sourced gh_read: the first token, 5 wallet starts, as on main" "tok=$READTOK argv=run view 5|5 1 4" "$(wglog)|$(wstarts)"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -c '. "$1"
    declare -F _ghr_load_first >/dev/null && printf "defined " || printf "undefined "
    _ghr_load_first; _ghr_load
    printf "%s %s %s " "${_GHR_TOK2:+set}" "$_GHR_LOADED" "$(grep -c . "$WALLET_LOG")"
    _ghr_load
    grep -c . "$WALLET_LOG"' _ "$HELPER"
check "PH14 half then whole: defined, second token set, state 2, 6 starts, a second _ghr_load adds none" "defined set 2 6 6" "$(cat "$W/out")"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet env DBUS_SESSION_BUS_ADDRESS="unix:path=$W/live-bus" \
    WALLET_BUS_LOG="$W/bus.log" bash "$HELPER" run view 5
check "PH15 a fixture root with the keyring on: all 3 stub wallet starts saw the dead bus under the root, never the caller's bus" \
    "3 unix:path=$W/wallet-root/no-bus" "$(grep -c . "$W/bus.log") $(sort -u "$W/bus.log" | tr '\n' ' ' | sed 's/ $//')"

WALLET_TOK_vm2="" WALLET_TOK_vm=$READTOK2 in_wallet bash -c '. "$1"; _ghr_load_first; _ghr_load; printf "%s [%s]" "${_GHR_TOK:+set}" "$_GHR_WHY"' _ "$HELPER"
check "PH16 first missing, second usable: once the load finishes no stale reason is left" "set []" "$(cat "$W/out")"

WALLET_TOK_vm2="ghp_bad token" WALLET_TOK_vm="" run_wallet run view 5
check "PH17 first malformed, second missing: the main token" "tok=main argv=run view 5" "$(wglog)"
check "PH17a first malformed, second missing: the warning says malformed, once, rc 0" \
    "gh-read: read token malformed; using the main token for reads|0" "$(cat "$W/err")|$WRC"

mkdir -p "$W/copy/scripts/lib"
for f in gh-read.sh timeout-bin.sh load-dotenv.sh himmel-secrets gh-quota.sh gh-graphql-budget.sh; do
    cp -p "$REPO/scripts/lib/$f" "$W/copy/scripts/lib/" || fail "PH18 copy $f"
done
printf 'UNRELATED_FIXTURE_KEY=1\n' > "$W/copy/.env"
: > "$W/wallet.log"; : > "$WGHLOG"
WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 GHLOG="$WGHLOG" WALLET_LOG="$W/wallet.log" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$W/no-bus" GH_READ_ENV_KEYRING=on HIMMEL_SECRETS_KEYRING=off HOME="$KC_HOME" PATH="$MACSEC$W/wallet:$PATH" \
    env -u GH_READ_ENV_ROOT -u CREDENTIALS_DIRECTORY -u himmel_github_token_vm2 -u himmel_github_token_vm \
    bash "$W/copy/scripts/lib/gh-read.sh" run view 5 >"$W/out" 2>"$W/err"
check "PH18 no fixture root, GH_READ_ENV_KEYRING=on, the keyring off: 0 wallet starts, the main token" \
    "0|tok=main argv=run view 5" "$(grep -c . "$W/wallet.log")|$(wglog)"

leaks() { sort -u "$1" | tr '\n' ' ' | sed 's/ $//'; }
outl() { tr '\n' ';' < "$W/out"; }
LATER="$W/wallet/later-child"
LOGBOTH="tok=$READTOK argv=run view 5|tok=$READTOK2 argv=run view 5"

LEAK_PROBE=$READTOK WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -c '. "$1"; "$2"; gh_read run view 5; "$2"' _ "$HELPER" "$LATER"
check "X0 control: an exported LEAK_PROBE is named by the gh child's scan" "LEAK_PROBE" "$(leaks "$W/wallet/gh.leak")"
check "X0a control: and by the loader's busctl and secret-tool scan" "LEAK_PROBE" "$(leaks "$W/wallet/wallet.leak")"
check "X0b control: and by the later child, before and after the read" "||LEAK_PROBE;||LEAK_PROBE;" "$(outl)"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet env _GHR_TOK= _GHR_TOK2= bash "$HELPER" run view 5
check "X1 executed, both names exported empty on entry: the gh child's environment names no token copy" "" "$(leaks "$W/wallet/gh.leak")"
check "X1a the read still ran on the read token" "tok=$READTOK argv=run view 5" "$(wglog)"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet env _GHR_TOK= _GHR_TOK2= bash -c '. "$1"; "$2"; gh_read run view 5; "$2"' _ "$HELPER" "$LATER"
check "X2 sourced, both names exported empty on entry: a later child sees neither, before the first read and after it" "||;||;" "$(outl)"
check "X2a the read ran on the read token" "tok=$READTOK argv=run view 5" "$(wglog)"
check "X2b the gh child's environment names no token copy" "" "$(leaks "$W/wallet/gh.leak")"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -a -c '. "$1"; gh_read run view 5; "$2"' _ "$HELPER" "$LATER"
check "X3 set -a before the source: the gh child's environment names no token copy" "" "$(leaks "$W/wallet/gh.leak")"
check "X3a a later child sees none" "||;" "$(outl)"
check "X3b the read ran on the read token" "tok=$READTOK argv=run view 5" "$(wglog)"

GH_STUB_READFAIL=auth WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -a -c '. "$1"; gh_read run view 5; "$2"' _ "$HELPER" "$LATER"
check "X4 set -a, first token refused: neither gh child's environment names a token copy" "" "$(leaks "$W/wallet/gh.leak")"
check "X4a a later child sees none" "||;" "$(outl)"
check "X4b the read went to the first token, then the second" "$LOGBOTH" "$(wglog)"

GH_STUB_READFAIL=auth WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet env SHELLOPTS=allexport bash "$HELPER" run view 5
check "X5 allexport inherited, first token refused: neither gh child's environment names a token copy" "" "$(leaks "$W/wallet/gh.leak")"
check "X5a the second load's own children (busctl, secret-tool) see no token copy" "" "$(leaks "$W/wallet/wallet.leak")"
check "X5b the read went to the first token, then the second" "$LOGBOTH" "$(wglog)"

WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -a -c '. "$1"; gh_read_rates; "$2"' _ "$HELPER" "$LATER"
check "X6 set -a, gh_read_rates: no gh child's environment names a token copy" "" "$(leaks "$W/wallet/gh.leak")"
check "X6a a later child sees none" "||" "$(tail -n 1 "$W/out")"
has "X6b the rate_limit call rode the read token" "tok=$READTOK argv=api rate_limit" "$(cat "$WGHLOG")"
has "X6c the read line shows the read token's count" "read: 4990/5000" "$(cat "$W/out")"

rm -f "$W/wallet-dn/first.leak"
LEAK_PROBE=$READTOK WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet env _GHR_TOK=$READTOK _GHR_TOK2=$READTOK2 PATH="$W/wallet-dn:$MACSEC$W/wallet:$PATH" bash "$HELPER" run view 5
check "X7 both names exported with fixture tokens on entry: the first child gh-read starts names neither (only the LEAK_PROBE control)" "LEAK_PROBE" "$(leaks "$W/wallet-dn/first.leak")"
check "X7a and the read ran on the read token" "tok=$READTOK argv=run view 5" "$(wglog)"

: > "$W/wallet-few/started"
WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet env PATH="$W/wallet-few:$MACSEC$W/wallet:$PATH" bash "$HELPER" run view 5
check "X8 one question starts no awk, cut or dirname, and no date from bash 5 on" "" "$(sort "$W/wallet-few/started" | uniq -c)"
check "X8a and the read ran on the read token" "tok=$READTOK argv=run view 5" "$(wglog)"
WALLET_TOK_vm2=$READTOK WALLET_TOK_vm=$READTOK2 in_wallet bash -c '. "$1"; _ghr_load; _ghr_class read "$_GHR_TOK" | wc -w | tr -d " "' _ "$HELPER"
check "X9 check-ci.sh asks for a token's class and gets one word" "1" "$(cat "$W/out")"

mkdir -p "$W/tmpbin" "$W/home-tmp"
cat > "$W/tmpbin/gh" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = "run view 5" ]; then
    ls "$HIMMEL_TMP_ROOT" > "$TMPSEEN" 2>/dev/null
    echo "child ${TMPDIR-unset}" >> "$TMPSEEN"
fi
exec "$REALSTUB" "$@"
STUB
chmod +x "$W/tmpbin/gh"
for row in "root 2" "emptyroot 1"; do
    : > "$W/tmpseen"
    env -u TMPDIR HOME="$W/home-tmp" HIMMEL_TMP_ROOT="$DISK/root" REALSTUB="$W/bin/gh" TMPSEEN="$W/tmpseen" \
        GH_READ_ENV_ROOT="$W/${row% *}" PATH="$W/tmpbin:$PATH" bash "$HELPER" run view 5 >/dev/null 2>&1
    check "Y1 no TMPDIR (${row% *}): the buffers are in the disk temp folder while gh runs" "${row#* }" "$(grep -c '^gh-read\.' "$W/tmpseen")"
    check "Y2 no TMPDIR (${row% *}): gh itself gets no TMPDIR" "child unset" "$(grep '^child ' "$W/tmpseen")"
    check "Y3 no TMPDIR (${row% *}): no buffer stays behind" "" "$(ls "$DISK/root" 2>/dev/null)"
done
cat > "$W/tmpbin/mktemp" <<'STUB'
#!/usr/bin/env bash
case "$*" in "$HIMMEL_TMP_ROOT"/*)
    set -- "$*" "$HIMMEL_TMP_ROOT"/gh-read.*
    if [ "$ROOM" = 0 ] || [ -e "$2" ]; then echo "mktemp: No space left on device" >&2; exit 1; fi
    set -- "$1" ;;
esac
exec "$REALMKTEMP" "$@"
STUB
chmod +x "$W/tmpbin/mktemp"
for room in 0 1; do
    : > "$GHLOG"
    env -u TMPDIR HOME="$W/home-tmp" HIMMEL_TMP_ROOT="$DISK/root" REALSTUB="$W/bin/gh" TMPSEEN="$W/tmpseen" REALMKTEMP="$(command -v mktemp)" ROOM="$room" \
        GH_READ_ENV_ROOT="$W/root" PATH="$W/tmpbin:$PATH" bash "$HELPER" run view 5 >/dev/null 2>&1
    check "Y4 no TMPDIR and a disk folder with room for $room files: the read still rides the read token" "tok=$READTOK argv=run view 5" "$(cat "$GHLOG")"
    check "Y5 room for $room files: no buffer stays behind" "" "$(ls "$DISK/root" 2>/dev/null)"
done

printf '%s fail\n' "$fails"
[ "$fails" -eq 0 ]
