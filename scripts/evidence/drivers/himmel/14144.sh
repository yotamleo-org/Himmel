#!/usr/bin/env bash
# evidence: an approval record of a protected change that names no route counts at high effort, and is refused at medium or with no effort.
# verify: fix
# mutate: scripts/lib/go-gate.sh::        high|xhigh) return 0 ;;
# not-shown: a live judge in a thread (https://platform.claude.com/docs/en/build-with-claude/effort; the script hands the check a made-up record)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
tmp="$(mktemp -d "${TMPDIR:?}/ev-14144.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
mkdir -p "$HOME" || fail "no made-up home"

. "$repo/scripts/lib/go-gate.sh" || fail "no approval check"
head="$(printf '%040d' 1)"

ask() {
    local effort_line="$1" protection="$2" text
    text="$(printf '# VERDICT J - judge\n\nwriter-session: native\n\n## Verdict\n\n**GO** for head %s.\n\nmodel: claude-opus-5-5\n%s\nreason\n' "$head" "$effort_line")"
    go_check_verdict_route "$text" "$repo" "$head" J "" "" full-floor "$protection" 2>&1
}
want() {
    local out rc
    out="$(ask "$2" protected)"; rc=$?
    echo "$1: rc=$rc $out"
    [ "$rc" -eq "$3" ] || fail "$1: want rc $3, got $rc"
}

want "high effort" "effort: high"$'\n' 0
want "medium effort" "effort: medium"$'\n' 2
want "no effort line" "" 2

echo "EVIDENCE-CLAIM holds"
