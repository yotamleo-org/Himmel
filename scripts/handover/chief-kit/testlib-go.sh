# shellcheck shell=bash
# shellcheck disable=SC2015,SC2034  # A && B || C is intentional in check()/contains(); the vars are read by the sourcing suites
# git-env-ok: test fixture; its git calls run on suite-owned temp repos and `git -C` on the checkout
# scripts/handover/chief-kit/testlib-go.sh - shared fixture for test-go.sh, test-go-gates.sh and test-go-deliver.sh: temp tree, gh stubs, ready-pass fixture, check/contains/verdict/vsign, $SHA.
# Sourced, never run; the suite sets KP and set -uo pipefail first. bash 3.2-safe.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/go.sh"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT CHIEF_SESSION_NAME HIMMEL_CHIEF_INBOX CHIEF_NAME 2>/dev/null || true

# shellcheck source=scripts/lib/himmel-tmp.sh
# shellcheck disable=SC1091
. "$HERE/../../lib/himmel-tmp.sh"
GO_TMP="$(himmel_tmp_mkdir go-test)" || { echo "FAIL: himmel_tmp_mkdir failed" >&2; exit 1; }
trap 'rm -rf "$GO_TMP"' EXIT
GO_TMP="$(cd "$GO_TMP" && pwd)"
ROOT14="$GO_TMP/root14"; ROOT15="$GO_TMP/root15"; ROOT16="$GO_TMP/root16"; ROOT18="$GO_TMP/root18"
NOWHERE32="$GO_TMP/nowhere32"; DECOY32="$GO_TMP/decoy32"; ROOT32="$GO_TMP/root32"; D33="$GO_TMP/d33"
export HOME="$GO_TMP/home"; mkdir -p "$HOME"
export HIMMELCTL_CACHE_DIR="$GO_TMP/launch-cache"

mkdir -p "$GO_TMP/bin"
cat > "$GO_TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    "repo view")
        json=""
        while [ $# -gt 0 ]; do
            case "$1" in --json) json="$2" ;; esac
            shift
        done
        case "$json" in
            nameWithOwner)
                [ "${STUB_GH_RL:-0}" = "1" ] && { echo "GraphQL: API rate limit already exceeded for user ID 1." >&2; exit 1; }
                [ "${STUB_GH_REPO_VIEW_FAIL:-0}" = "1" ] && exit 1
                printf '%s' "${STUB_NWO:-o/r}" ;;
            *) exit 90 ;;
        esac ;;
    "pr view")
        case "$*" in
            *"--json headRefOid,state,title"*)
                printf '{"headRefOid":"%s","state":"%s","title":"%s"}\n' "${READY_STUB_HEAD:-}" "${STUB_PR_STATE:-OPEN}" "${STUB_PR_TITLE:-fix(x): [$STUB_PR_KEY] t (#1)}" ;;
            *) exit 91 ;;
        esac ;;
    *) exit 91 ;;
esac
STUB
# shellcheck disable=SC2016  # the $1 is literal text of the fake jira CLI
printf '#!/usr/bin/env bash\ncase "$1" in links) exit 0 ;; *) exit 1 ;; esac\n' > "$GO_TMP/bin/jira-nolinks"
chmod +x "$GO_TMP/bin/gh" "$GO_TMP/bin/jira-nolinks"
export CHAIN_PLAN_JIRA_CMD="$GO_TMP/bin/jira-nolinks" STUB_PR_KEY="$KP-1"
export PATH="$GO_TMP/bin:$PATH"
export STUB_NWO="o/r"

# shellcheck source=scripts/handover/chief-kit/testlib-ready-pass.sh
# shellcheck disable=SC1091
. "$HERE/testlib-ready-pass.sh"
ready_pass_bin "$GO_TMP/ready-bin"
export PATH="$GO_TMP/ready-bin:$PATH"
READY_REPO="$GO_TMP/ready-repo"
git init -q "$READY_REPO"
export HIMMEL_REPO="$READY_REPO"
cd "$READY_REPO" || { echo "FAIL: cd $READY_REPO" >&2; exit 1; }

fails=0
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }
check()    { [ "$2" = "$3" ] && echo "ok - $1" || { echo "FAIL - $1: [$2]!=[$3]"; fails=$((fails+1)); }; }
contains() { grepq "$2" -F -e "$3" && echo "ok - $1" || { echo "FAIL - $1: output does not contain [$3]"; fails=$((fails+1)); }; }

verdict() {
  local vf="$1/$VSCOPE/verdicts/$2/${4:-$KP-1-judge-$2}.md" vmac extra="${VEXTRA:-}" dh=""
  case "$extra" in 'delta: no-op'$'\n'*) dh=$extra; extra="" ;; esac
  mkdir -p "$1/$VSCOPE/verdicts/$2"
  printf '# VERDICT %s - judge\n\n%s## Reason (scope asked)\n\nq\n\n## Verdict\n\n%s\n\npr: %s\nmodel: %s\neffort: %s\n%s%s\nreason\n\n## Evidence checked\n\ne\n%s' \
    "$2" "${VWRITTEN:+written-at: $VWRITTEN$'\n\n'}" "$3" "${VPR:-83}" "${VMODEL:-claude-opus-5-5}" "${VEFFORT:-high}" "${VPROVIDER:+provider: $VPROVIDER$'\n'}" "$dh" "$extra" > "$vf"
  [ "${VSIGN:-1}" = 1 ] || return 0
  vsign "$2" "$vf"
}
go_test_key() {
  mkdir -p "$HOME/.config/himmel"
  [ -s "$HOME/.config/himmel/go-hmac.key" ] || printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
}
vsign() {
  local vmac
  go_test_key
  case "$2" in "$GO_TMP"/*) ;; *) echo "FAIL: outside temp root: $2" >&2; return 1 ;; esac
  vmac="$(cat "$2" | bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4"' _ "$HERE/../../lib/go-gate.sh" "$VSCOPE" "$1" "$(basename "$2" .md)")" || { echo "FAIL: cannot sign $2" >&2; return 1; }
  printf 'mac: %s\n' "$vmac" >> "$2"
}

export USER_SLUG=u
VBUCKET="$(basename "$(dirname "$(git -C "$HERE" rev-parse --path-format=absolute --git-common-dir)")" | tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
VSCOPE="u/$VBUCKET"

SHA=$(ready_pass_repo "$READY_REPO") || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
export READY_STUB_HEAD="$SHA"
ready_pass_ledger "$READY_REPO" "$SHA"
ROOT="$GO_TMP/root"; mkdir -p "$ROOT"
GO="$ROOT/.locks/go/77.$SHA"

mkdir -p "$GO_TMP/i6-date"
cat > "$GO_TMP/i6-date/date" <<'STUB'
#!/usr/bin/env bash
if [ "$*" = '-u +%F' ]; then printf '%s\n' "$I6_DATE"; else exec "$I6_REAL_DATE" "$@"; fi
STUB
chmod +x "$GO_TMP/i6-date/date"
I6_REAL_DATE=$(command -v date)
_as_claude() { (exec -a claude bash -c '"$@"; exit $?' _ "$@"); }
ROOT23="$GO_TMP/root23"; mkdir -p "$ROOT23"
A23_BIN="$GO_TMP/a23-bin"; mkdir -p "$A23_BIN"
A23_ORIGIN=$(git -C "$HERE" remote get-url origin | sed -E 's#^(https?://[^/]+/|git@[^:]+:|ssh://git@[^/]+/)##; s#\.git$##')
export A23_ORIGIN A23_ADOPTED="$GO_TMP/a23-adopted.json" A23_ADAPTERS="$GO_TMP/a23-adapters.json" A23_ADAPTERS_OTHER="$GO_TMP/a23-adapters-other.json" A23_HEAD="$SHA"
cat > "$A23_BIN/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    "repo view")
        case "$*" in
            *defaultBranchRef*) printf 'main' ;;
            *) printf '%s' "${STUB_NWO:-o/r}" ;;
        esac ;;
    "api repos/"*)
        case "$2" in
            "repos/$A23_ORIGIN/contents/scripts/guardrails/himmel-adopted.json?ref=main") cat "$A23_ADOPTED" 2>/dev/null || exit 1 ;;
            "repos/$A23_ORIGIN/contents/scripts/guardrails/himmel-adapters.json?ref=main") cat "$A23_ADAPTERS" 2>/dev/null || exit 1 ;;
            "repos/$A23_ORIGIN/contents/scripts/guardrails/himmel-adapters.json"*) cat "$A23_ADAPTERS_OTHER" 2>/dev/null || exit 1 ;;
            *) exit 1 ;;
        esac ;;
    "pr view")
        printf '{"state":"OPEN","headRefOid":"%s","mergeable":"MERGEABLE","baseRefName":"%s","mergeStateStatus":"CLEAN","statusCheckRollup":[{"name":"ci","status":"COMPLETED","conclusion":"SUCCESS"}]}\n' "$A23_HEAD" "${A23_BASE:-main}" ;;
    "api graphql")
        printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}\n' ;;
    *) exit 91 ;;
esac
STUB
chmod +x "$A23_BIN/gh"
a23() { PATH="$A23_BIN:$PATH" HANDOVER_DIR="$ROOT23" bash "$SCRIPT" "$@"; }
averdict() {
  local vf="$ROOT23/$1/verdicts/$2/judge.md" vmac
  mkdir -p "$ROOT23/$1/verdicts/$2"
  # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
  printf '# VERDICT %s - judge\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 88\n%smodel: claude-opus-5-5\neffort: high\n\nreason\n' "$2" "$SHA" "${3:+$3
}" > "$vf"
  vmac="$(bash -c '. "$1"; go_verdict_mac "$2" "$3" judge' _ "$HERE/../../lib/go-gate.sh" "$1" "$2" < "$vf")" || { echo "FAIL - cannot sign $vf"; fails=$((fails+1)); return 1; }
  printf 'mac: %s\n' "$vmac" >> "$vf"
}
printf '[{"nwo":"acme/widget","merge_allowed":true},{"nwo":"acme/off","merge_allowed":false}]\n' > "$A23_ADOPTED"
