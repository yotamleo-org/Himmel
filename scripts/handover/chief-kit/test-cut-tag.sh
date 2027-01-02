#!/usr/bin/env bash
# scripts/handover/chief-kit/test-cut-tag.sh - hermetic suite for cut-tag.sh
# Platform guard: Linux/macOS bash 3.2+.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPT="$HERE/../cut-tag.sh"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/cut-tag-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
export HIMMEL_QUOTA_DIR="$tmp/quota"
fails=0
check()    { if [ "$2" = "$3" ]; then echo "ok - $1"; else echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then echo "ok - $1"; else echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); fi; }
not_contains() { if grep -q -F -e "$3" <<< "$2"; then echo "FAIL - $1: output unexpectedly contains [$3]"; fails=$((fails+1)); else echo "ok - $1"; fi; }

SHA=0123456789abcdef0123456789abcdef01234567
CALLS="$tmp/calls.log"

READTOK=ghp_READTOKEN0123456789
TTLOG="$tmp/tt.log"
mkdir -p "$tmp/ttroot" "$tmp/emptyroot" "$tmp/tt" "$tmp/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$READTOK" > "$tmp/ttroot/.env"
: > "$tmp/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$tmp/tt/gh"
export GH_READ_ENV_ROOT="$tmp/emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$tmp/himmelcfg"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY

GH_STUB="$tmp/gh"
cat > "$GH_STUB" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$CALLS_LOG"
RUNS_DEFAULT='{"total_count":1,"check_runs":[{"name":"ci","status":"completed","conclusion":"success"}]}'
STATUS_DEFAULT='{"state":"success","total_count":0}'
CI_RUNS_DEFAULT='{"workflow_runs":[{"name":"CI","status":"completed","conclusion":"success"}]}'
case "$1 $2" in
  "repo view")
    [ "${CT_NWO_MISMATCH:-0}" = "1" ] && { echo "octo-other/demo"; exit 0; }
    echo '{"owner":{"login":"octo"},"name":"demo"}' | jq -r '"\(.owner.login)/\(.name)"'
    exit 0 ;;
esac
case "$*" in
  *"commits/$SHA_ENV/check-runs"*)
    [ "${CT_RUNS_FAIL:-0}" = "1" ] && exit 1
    printf '%s' "${CT_RUNS_JSON:-$RUNS_DEFAULT}"
    exit 0 ;;
  *"commits/$SHA_ENV/status"*)
    [ "${CT_STATUS_FAIL:-0}" = "1" ] && exit 1
    printf '%s' "${CT_STATUS_JSON:-$STATUS_DEFAULT}"
    exit 0 ;;
  *"actions/runs?head_sha=$SHA_ENV"*)
    [ "${CT_CI_RUNS_FAIL:-0}" = "1" ] && exit 1
    printf '%s' "${CT_CI_RUNS_JSON:-$CI_RUNS_DEFAULT}"
    exit 0 ;;
  *"git/refs -f"*)
    [ "${CT_CREATE_FAIL:-0}" = "1" ] && exit 1
    exit 0 ;;
esac
echo "gh-stub: unhandled args: $*" >&2
exit 1
STUB
chmod +x "$GH_STUB"

GIT_STUB_DIR="$tmp/bin"; mkdir -p "$GIT_STUB_DIR"
cat > "$GIT_STUB_DIR/git" <<'STUB'
#!/usr/bin/env bash
echo "git $*" >> "$CALLS_LOG"
case "$1 $2" in
  "remote get-url")
    [ "${CT_ORIGIN_URL_FAIL:-0}" = "1" ] && exit 1
    printf '%s\n' "${CT_ORIGIN_URL:-https://github.com/octo/demo.git}"
    exit 0 ;;
esac
case "$1 $2 $3" in
  "fetch origin main")
    [ "${CT_FETCH_FAIL:-0}" = "1" ] && exit 1
    exit 0 ;;
  "fetch origin --tags")
    exit 0 ;;
esac
case "$1 $2" in
  "merge-base --is-ancestor")
    [ "${CT_ANCESTOR_BAD:-0}" = "1" ] && exit 1
    exit 0 ;;
esac
case "$1" in
  show)
    case "$2" in
      v*plugin.json) echo '{"version": "0.1.9"}'; exit 0 ;;
      *plugin.json) printf '{"version": "%s"}\n' "${CT_PLUGIN_NUMBER:-0.1.10}"; exit 0 ;;
    esac
    # `git show <sha>:VERSION`: default = the version being cut, so
    # every pre-existing case reads a matching VERSION; CT_SHA_VERSION overrides.
    [ "${CT_SHOW_FAIL:-0}" = "1" ] && exit 128
    printf '%s\n' "${CT_SHA_VERSION:-$CT_WANT_BASE}"
    exit 0 ;;
  ls-tree)
    case "$2" in v*) h=aaaa ;; *) h=bbbb ;; esac
    printf '040000 tree %s\tmarketplace/plugins/demo\n' "$h"
    exit 0 ;;
esac
case "$*" in
  *" tag --list "*)
    [ "${CT_TAGS_FAIL:-0}" = "1" ] && exit 1
    printf '%s' "${CT_LAST_TAGS:-}"
    exit 0 ;;
  "rev-parse --show-toplevel") pwd; exit 0 ;;
  "ls-remote --exit-code --tags origin "*)
    [ "${CT_TAG_EXISTS:-0}" = "1" ] && exit 0
    exit 2 ;;
  "ls-remote --tags origin "*)
    [ "${CT_SERIES_LS_FAIL:-0}" = "1" ] && exit 1
    printf '%s\n' "${CT_SERIES_TAGS:-}"
    exit 0 ;;
esac
echo "git-stub: unhandled args: $*" >&2
exit 1
STUB
chmod +x "$GIT_STUB_DIR/git"

run() {
    CT_WANT_BASE="$(printf '%s' "${1:-}" | sed -E 's/^v//; s/-pre\..*$//')" \
        CT_SHA_VERSION="${CT_SHA_VERSION:-}" CT_SHOW_FAIL="${CT_SHOW_FAIL:-0}" \
        CALLS_LOG="$CALLS" PATH="$GIT_STUB_DIR:$PATH" GH_BIN="${CT_GH_BIN-$GH_STUB}" SHA_ENV="$SHA" \
        CT_ANCESTOR_BAD="${CT_ANCESTOR_BAD:-0}" CT_TAG_EXISTS="${CT_TAG_EXISTS:-0}" \
        CT_SERIES_TAGS="${CT_SERIES_TAGS:-}" CT_FETCH_FAIL="${CT_FETCH_FAIL:-0}" \
        CT_RUNS_JSON="${CT_RUNS_JSON:-}" CT_STATUS_JSON="${CT_STATUS_JSON:-}" \
        CT_CI_RUNS_JSON="${CT_CI_RUNS_JSON:-}" CT_CI_RUNS_FAIL="${CT_CI_RUNS_FAIL:-0}" \
        CT_CREATE_FAIL="${CT_CREATE_FAIL:-0}" CT_TAGS_FAIL="${CT_TAGS_FAIL:-0}" \
        CT_LAST_TAGS="${CT_LAST_TAGS:-}" CT_PLUGIN_NUMBER="${CT_PLUGIN_NUMBER:-}" \
        CT_ORIGIN_URL="${CT_ORIGIN_URL:-}" CT_ORIGIN_URL_FAIL="${CT_ORIGIN_URL_FAIL:-0}" \
        CT_NWO_MISMATCH="${CT_NWO_MISMATCH:-0}" CT_SERIES_LS_FAIL="${CT_SERIES_LS_FAIL:-0}" \
        CT_RUNS_FAIL="${CT_RUNS_FAIL:-0}" CT_STATUS_FAIL="${CT_STATUS_FAIL:-0}" \
        bash "$SCRIPT" "$@"
}
reset_calls() { : > "$CALLS"; }
unset CT_ANCESTOR_BAD CT_TAG_EXISTS CT_SERIES_TAGS CT_FETCH_FAIL CT_RUNS_JSON CT_STATUS_JSON CT_CREATE_FAIL
unset CT_ORIGIN_URL CT_ORIGIN_URL_FAIL CT_NWO_MISMATCH CT_SERIES_LS_FAIL CT_RUNS_FAIL CT_STATUS_FAIL
unset CT_CI_RUNS_JSON CT_CI_RUNS_FAIL CT_SHA_VERSION CT_SHOW_FAIL CT_TAGS_FAIL CT_LAST_TAGS CT_PLUGIN_NUMBER

CLEAN_VERSION="v0.3.0-pre.9"
CT_SERIES_TAGS_DEFAULT="aaaa1111	refs/tags/v0.3.0-pre.6
bbbb2222	refs/tags/v0.3.0-pre.7
cccc3333	refs/tags/v0.3.0-pre.8"

for args in "" "v0.3.0-pre.9" "bad-version $SHA" "v0.3.0-pre.9 tooshort" "v0.3.0-pre.9 $SHA --nope" "v0.3.0-pre.9 $SHA --version-override" "v0a.3.0-pre.9 $SHA" "v0.3.0-pre.9a $SHA" "v0.3.0.1-pre.9 $SHA"; do
    reset_calls
    rc=0
    # shellcheck disable=SC2086
    run $args >/dev/null 2>&1 || rc=$?
    check "usage: [$args] -> exit 2" "$rc" "2"
    check "usage: [$args] -> nothing called" "$(cat "$CALLS")" ""
done

reset_calls
rc=0; out=$(CT_ANCESTOR_BAD=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "ancestor: rc 3" "$rc" "3"
contains "ancestor: names the reason" "$out" "not an ancestor"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_LAST_TAGS=$'v0.3.0-pre.8\nv0.3.0-pre.7' CT_PLUGIN_NUMBER=0.1.9 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "plugin with its old number: rc 8" "$rc" "8"
contains "plugin with its old number: the last line names it" "$(tail -n 1 <<< "$out")" "demo changed since v0.3.0-pre.8 and is still 0.1.9"
contains "plugin with its old number: names the command" "$(tail -n 1 <<< "$out")" "bash scripts/release/plugin-versions.sh raise v0.3.0-pre.8"
not_contains "plugin with its old number: no tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_LAST_TAGS=v0.3.0-pre.8 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "plugin with a new number: rc 0" "$rc" "0"
contains "plugin with a new number: the tag is made" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_TAGS_FAIL=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "tags unreadable: rc 1" "$rc" "1"
not_contains "tags unreadable: no tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_TAG_EXISTS=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "exists: rc 5" "$rc" "5"
contains "exists: names the reason" "$out" "already exists"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" run "v0.3.0-pre.11" "$SHA" 2>&1) || rc=$?
check "sequence: rc 6" "$rc" "6"
contains "sequence: names next expected" "$out" "next is v0.3.0-pre.9"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" run "v0.3.0-pre.11" "$SHA" --version-override "hotfix re-cut" 2>&1) || rc=$?
check "override: rc 0" "$rc" "0"
contains "override: reason echoed" "$out" "hotfix re-cut"
contains "override: ref created" "$(cat "$CALLS")" "git/refs -f ref=refs/tags/v0.3.0-pre.11"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_RUNS_JSON='{"total_count":0,"check_runs":[]}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "no-runs: rc 4" "$rc" "4"
contains "no-runs: names the reason" "$out" "no check-runs"
contains "no-runs: names how to dispatch a run" "$out" "gh workflow run ci.yml --ref main"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_RUNS_JSON='{"total_count":1,"check_runs":[{"name":"unit","status":"completed","conclusion":"failure"}]}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "red-run: rc 4" "$rc" "4"
contains "red-run: names the failing run" "$out" "unit=completed/failure"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_STATUS_JSON='{"state":"failure","total_count":2}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "combined-status: rc 4" "$rc" "4"
contains "combined-status: names it" "$out" "combined commit status"

for status_json in 'not json' '{"state":"success"}' '{"state":"success","total_count":"1"}' '{"state":"pending","total_count":1}' '{"state":"","total_count":1}' '{"state":"odd","total_count":0}' '{"state":"success","total_count":-1}' '{"state":"success","total_count":1.5}' '{"state":"failure","total_count":0}' '{"state":"pending","total_count":1}{"state":"success","total_count":1}'; do
    reset_calls
    rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_STATUS_JSON="$status_json" run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
    check "combined-status [$status_json]: rc 4" "$rc" "4"
    contains "combined-status [$status_json]: names it" "$out" "combined commit status"
    not_contains "combined-status [$status_json]: never writes the tag" "$(cat "$CALLS")" "git/refs -f"
done

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_STATUS_JSON='{"state":"pending","total_count":0}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "combined-status: pending with no status at all still cuts the tag" "$rc" "0"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" run "$CLEAN_VERSION" "$SHA" --dry-run 2>&1) || rc=$?
check "dry-run: rc 0" "$rc" "0"
contains "dry-run: prints the plan" "$out" "DRY RUN"
not_contains "dry-run: never calls the ref-create endpoint" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "success: rc 0" "$rc" "0"
contains "success: created message" "$out" "created refs/tags/$CLEAN_VERSION"
calls="$(cat "$CALLS")"
check "success: ref-create called exactly once" "$(grep -c 'git/refs -f' <<< "$calls")" "1"
create_line="$(grep -n 'git/refs -f' <<< "$calls" | head -1 | cut -d: -f1)"
fetch_line="$(grep -n 'git fetch origin --tags' <<< "$calls" | head -1 | cut -d: -f1)"
order_ok=no
[ -n "$create_line" ] && [ -n "$fetch_line" ] && [ "$create_line" -lt "$fetch_line" ] && order_ok=yes
check "success: fetches tags after write" "$order_ok" "yes"

reset_calls
rc=0; out=$(CT_NWO_MISMATCH=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "nwo-mismatch: rc 1" "$rc" "1"
contains "nwo-mismatch: names both repos" "$out" "octo-other/demo"
not_contains "nwo-mismatch: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_ORIGIN_URL_FAIL=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "origin-url-fail: rc 1" "$rc" "1"
not_contains "origin-url-fail: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_LS_FAIL=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "series-ls-fail: rc 1" "$rc" "1"
contains "series-ls-fail: names the reason" "$out" "ls-remote"
not_contains "series-ls-fail: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_RUNS_FAIL=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "runs-fail: rc 4" "$rc" "4"
not_contains "runs-fail: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_STATUS_FAIL=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "status-fail: rc 4" "$rc" "4"
not_contains "status-fail: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
PAGES_ONLY_RUNS='{"total_count":3,"check_runs":[{"name":"build","status":"completed","conclusion":"success"},{"name":"deploy","status":"completed","conclusion":"success"},{"name":"report-build-status","status":"completed","conclusion":"success"}]}'
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_RUNS_JSON="$PAGES_ONLY_RUNS" CT_CI_RUNS_JSON='{"workflow_runs":[]}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "pages-only: rc 4" "$rc" "4"
contains "pages-only: names the missing CI run" "$out" "CI workflow run"
not_contains "pages-only: never writes the tag" "$(cat "$CALLS")" "git/refs -f"
contains "pages-only: names how to dispatch a run" "$out" "gh workflow run ci.yml --ref main"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_CI_RUNS_JSON='{"workflow_runs":[{"name":"CI","status":"queued","conclusion":null}]}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "ci-queued: rc 4" "$rc" "4"
contains "ci-queued: names the status" "$out" "queued"
not_contains "ci-queued: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_CI_RUNS_JSON='{"workflow_runs":[{"name":"CI","status":"in_progress","conclusion":null}]}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "ci-in-progress: rc 4" "$rc" "4"
contains "ci-in-progress: names the status" "$out" "in_progress"
not_contains "ci-in-progress: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_CI_RUNS_JSON='{"workflow_runs":[{"name":"CI","status":"completed","conclusion":"cancelled"}]}' run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "ci-cancelled: rc 4" "$rc" "4"
contains "ci-cancelled: names the conclusion" "$out" "cancelled"
not_contains "ci-cancelled: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

for state in success failure; do
    reset_calls
    rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_CI_RUNS_JSON='{"workflow_runs":[{"name":"main-full","path":".github/workflows/main-full.yml","status":"completed","conclusion":"success","created_at":"2026-12-31T00:00:00Z","run_number":2},{"name":"CI","status":"completed","conclusion":"'$state'","created_at":"2026-12-30T00:00:00Z","run_number":900}]}' run "$CLEAN_VERSION" "$SHA" --dry-run 2>&1) || rc=$?
    want=0; [ "$state" = success ] || want=4
    check "a green count of merges beside a full run that is $state: rc $want" "$rc" "$want"
done

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_CI_RUNS_FAIL=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "ci-runs-fail: rc 4" "$rc" "4"
not_contains "ci-runs-fail: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(run "$CLEAN_VERSION" "$SHA" --version-override --dry-run 2>&1) || rc=$?
check "override-reason-option-shaped: rc 2" "$rc" "2"
check "override-reason-option-shaped: nothing called" "$(cat "$CALLS")" ""

reset_calls
rc=0; out=$(run "$CLEAN_VERSION" "$SHA" --version-override "" 2>&1) || rc=$?
check "override-reason-empty: rc 2" "$rc" "2"
check "override-reason-empty: nothing called" "$(cat "$CALLS")" ""

BARE_VERSION="v1.0.0"
reset_calls
rc=0; out=$(CT_SERIES_TAGS="" run "$BARE_VERSION" "$SHA" 2>&1) || rc=$?
check "bare-no-pre: rc 6" "$rc" "6"
contains "bare-no-pre: names the reason" "$out" "no v1.0.0-pre"
not_contains "bare-no-pre: never writes the tag" "$(cat "$CALLS")" "git/refs -f"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="" run "$BARE_VERSION" "$SHA" --version-override "no pre-release cut" 2>&1) || rc=$?
check "bare-override: rc 0" "$rc" "0"
contains "bare-override: reason echoed" "$out" "no pre-release cut"
contains "bare-override: ref created" "$(cat "$CALLS")" "git/refs -f ref=refs/tags/v1.0.0 "

reset_calls
BARE_SERIES_TAGS="aaaa1111	refs/tags/v1.0.0-pre.3"
rc=0; out=$(CT_SERIES_TAGS="$BARE_SERIES_TAGS" run "$BARE_VERSION" "$SHA" 2>&1) || rc=$?
check "bare-has-pre: rc 0" "$rc" "0"
contains "bare-has-pre: created message" "$out" "created refs/tags/$BARE_VERSION"

reset_calls
BARE_SERIES_TAGS_EMPTY="aaaa1111	refs/tags/v1.0.0-pre."
rc=0; out=$(CT_SERIES_TAGS="$BARE_SERIES_TAGS_EMPTY" run "$BARE_VERSION" "$SHA" 2>&1) || rc=$?
check "bare-empty-pre-suffix: rc 6" "$rc" "6"
contains "bare-empty-pre-suffix: names the reason" "$out" "no v1.0.0-pre"

reset_calls
rc=0; out=$(CT_TAG_EXISTS=1 run "$BARE_VERSION" "$SHA" 2>&1) || rc=$?
check "bare-exists: rc 5" "$rc" "5"
contains "bare-exists: names the reason" "$out" "already exists"

reset_calls
BARE_SERIES_TAGS_26="aaaa1111	refs/tags/v1.0.0-pre.1"
rc=0; out=$(CT_SERIES_TAGS="$BARE_SERIES_TAGS_26" CT_RUNS_JSON='{"total_count":1,"check_runs":[{"name":"unit","status":"completed","conclusion":"failure"}]}' run "$BARE_VERSION" "$SHA" 2>&1) || rc=$?
check "bare-red-run: rc 4" "$rc" "4"
contains "bare-red-run: names the failing run" "$out" "unit=completed/failure"

for args in "v1a.0.0 $SHA" "v1.0 $SHA" "v1.0.0.1 $SHA" "v1.0.0-rc1 $SHA" "v.1.2 $SHA" "v1..2 $SHA" "v1.2. $SHA"; do
    reset_calls
    rc=0
    # shellcheck disable=SC2086
    run $args >/dev/null 2>&1 || rc=$?
    check "bare-malformed: [$args] -> exit 2" "$rc" "2"
    check "bare-malformed: [$args] -> nothing called" "$(cat "$CALLS")" ""
done

reset_calls
rc=0; out=$(CT_SERIES_TAGS="" run "v01.0.0-pre.1" "$SHA" 2>&1) || rc=$?
check "pre-leading-zero: not refused as usage" "$( [ "$rc" != "2" ] && echo yes || echo no )" "yes"
reset_calls
rc=0; out=$(CT_SERIES_TAGS="" run "v01.0.0" "$SHA" --version-override "leading zero" 2>&1) || rc=$?
check "bare-leading-zero: mirrors pre path (not refused as usage)" "$( [ "$rc" != "2" ] && echo yes || echo no )" "yes"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_SHA_VERSION="0.2.0" run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "version-file stale: rc 7" "$rc" "7"
contains "version-file stale: names both" "$out" "VERSION at $SHA is 0.2.0 but $CLEAN_VERSION is 0.3.0"
not_contains "version-file stale: no ref created" "$(cat "$CALLS")" "git/refs -f"
reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_SHA_VERSION="0.2.0" run "$CLEAN_VERSION" "$SHA" --version-override "re-cut" 2>&1) || rc=$?
check "version-file stale: --version-override does NOT waive it" "$rc" "7"
reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_SHOW_FAIL=1 run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "version-file unreadable: rc 7 (fail closed)" "$rc" "7"
reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_SHA_VERSION="0.3.0" run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "version-file matching: rc 0" "$rc" "0"
reset_calls
rc=0; out=$(CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" CT_SHA_VERSION="0.3. 0" run "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "version-file with internal whitespace: rc 7" "$rc" "7"

reset_calls
rc=0; out=$(CT_SERIES_TAGS="" CT_RUNS_JSON='{"total_count":1,"check_runs":[{"name":"unit","status":"completed","conclusion":"failure"}]}' run "$BARE_VERSION" "$SHA" --version-override "no pre-release cut" 2>&1) || rc=$?
check "override-red-run: rc 4" "$rc" "4"
contains "override-red-run: names the failing run" "$out" "unit=completed/failure"
not_contains "override-red-run: never writes the tag" "$(cat "$CALLS")" "git/refs"

tt_run() {
    local r="$1"; shift
    : > "$TTLOG"
    PATH="$tmp/tt:$PATH" CT_GH_BIN="" GH_READ_ENV_ROOT="$r" GH_STUB_DELEGATE="$GH_STUB" GH_STUB_READ_TOKEN="$READTOK" GHLOG="$TTLOG" \
        CT_SERIES_TAGS="$CT_SERIES_TAGS_DEFAULT" run "$@"
}
logn() { grep -c -E -- "$1" "$TTLOG"; }
reset_calls
rc=0; out=$(GH_STUB_MAINFAIL=rate tt_run "$tmp/ttroot" "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "main spent: the tag is cut, rc 0" "$rc" "0"
contains "main spent: created message" "$out" "created refs/tags/$CLEAN_VERSION"
check "main spent: the repo read logs tok=read" "$(logn '^tok=read argv=repo view ')" "1"
check "main spent: the check-runs read logs tok=read" "$(logn "^tok=read argv=api repos/octo/demo/commits/$SHA/check-runs")" "1"
check "main spent: the combined status read logs tok=read" "$(logn "^tok=read argv=api repos/octo/demo/commits/$SHA/status")" "1"
check "main spent: the Actions runs read logs tok=read" "$(logn "^tok=read argv=api repos/octo/demo/actions/runs\?head_sha=$SHA")" "1"
check "main spent: the tag ref write logs tok=main" "$(logn '^tok=main argv=api repos/octo/demo/git/refs ')" "1"
check "main spent: the ref write is the only call on the main token" "$(logn '^tok=main ')" "1"
check "main spent: the read token is never in the stub log" "$(grep -c -F -- "$READTOK" "$TTLOG")" "0"
reset_calls
rc=0; out=$(tt_run "$tmp/emptyroot" "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "control, no read token: the tag is cut, rc 0" "$rc" "0"
check "control: all five calls log tok=main" "$(logn '^tok=main ')" "5"
check "control: no call logs tok=read" "$(logn '^tok=read ')" "0"

SCRIPT="$HERE/cut-tag.sh"
reset_calls
rc=0; out=$(GH_STUB_MAINFAIL=rate tt_run "$tmp/ttroot" "$CLEAN_VERSION" "$SHA" 2>&1) || rc=$?
check "old path forwards: the tag is cut, rc 0" "$rc" "0"
contains "old path forwards: created message" "$out" "created refs/tags/$CLEAN_VERSION"
check "old path forwards: the check-runs read logs tok=read" "$(logn "^tok=read argv=api repos/octo/demo/commits/$SHA/check-runs")" "1"
check "old path forwards: the tag ref write logs tok=main" "$(logn '^tok=main argv=api repos/octo/demo/git/refs ')" "1"
mkdir -p "$tmp/fw/chief-kit"
cp "$HERE/cut-tag.sh" "$tmp/fw/chief-kit/cut-tag.sh"
cat > "$tmp/fw/cut-tag.sh" <<'STUB'
printf 'moved program got:'; printf ' [%s]' "$@"; echo
STUB
out=$(bash "$tmp/fw/chief-kit/cut-tag.sh" "$CLEAN_VERSION" "$SHA" --version-override "two words" 2>&1)
check "old path forwards: the program one folder up gets the same words" "$out" "moved program got: [$CLEAN_VERSION] [$SHA] [--version-override] [two words]"

echo "----"
if [ "$fails" -eq 0 ]; then
    echo "ALL OK"
    exit 0
else
    echo "FAILURES: $fails"
    exit 1
fi
