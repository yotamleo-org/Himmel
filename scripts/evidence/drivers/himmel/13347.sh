#!/usr/bin/env bash
# verify: fix
# mutate: scripts/lib/go-gate.sh::why=$(go_nogo_pair "$root" "$scope" "$pr" "$at" "$sha" "$ng_anchor" "$ng_nwo") || rc=$?
# evidence: the merge gate library refuses a signed GO (https://docs.github.com/en/pull-requests) at a head while a signed judge NO-GO stands at an earlier head, names the verdict, allows the same GO once a later signed judge GO covers that head, and allows a GO with no NO-GO
# not-shown: the launched hook itself (the test suite runs it), a live GitHub pull request (https://cli.github.com/manual/gh_pr_merge), and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lib="$PWD/scripts/lib/go-gate.sh"
[ -f "$lib" ] || fail "no go-gate.sh at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13347.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export USER_SLUG=u GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null HOME="$w/home"
export HIMMEL_REPO="$w/harness"
mkdir -p "$HOME/.config/himmel" "$HIMMEL_REPO/scripts/lib" "$w/root/.locks/go"
{ for _ in {1..64}; do printf a; done; echo; } >"$HOME/.config/himmel/go-hmac.key"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_CONFIG
g() { git -C "$HIMMEL_REPO" -c user.name=fixture -c user.email=fixture -c commit.gpgsign=false "$@"; }
{ g init -q && g remote add origin https://github.com/o/r.git; } || fail "no throwaway repository"
{ g commit -q --allow-empty -m x && x=$(g rev-parse HEAD) && g commit -q --allow-empty -m y && y=$(g rev-parse HEAD); } || fail "no commits"
verdicts="$w/root/u/harness/verdicts"
in_lib() { bash -c '. "$1"; shift; "$@"' _ "$lib" "$@"; }

printf 'pr=7\nhead=%s\nmac=%s\n' "$y" "$(in_lib go_mac 7 "$y" o/r)" >"$w/root/.locks/go/7.$y"

# shellcheck disable=SC2016
record() {
    local qid=$1 word=$2 at=$3 head=$4 f="$verdicts/$1/judge-$1.md"
    mkdir -p "${f%/*}"
    printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: 7\nmodel: claude-opus-5-5\neffort: high\n' "$qid" "$at" "$word" "$head" >"$f"
    { mac=$(in_lib go_verdict_mac u/harness "$qid" "judge-$qid" <"$f") && printf 'mac: %s\n' "$mac" >>"$f"; } || fail "the verdict was not signed"
}

gate() {
    rc=0
    said=$(cd "$w" && in_lib go_gate 7 "$y" "$w/root" o/r 2>/dev/null) || rc=$?
    echo "   exit $rc ${said//"$w"\/root\/u\/harness\//}"
}

echo "1. a signed GO at the newer head and no verdict"
gate
[ "$rc" -eq 0 ] && [ -z "$said" ] || fail "a plain GO was refused"

echo "2. a signed NO-GO at the earlier head"
record K NO-GO 2026-01-01T00:00:00Z "$x"
gate
case "$rc:$said" in "2:"*"verdict K holds a NO-GO for the earlier head"*) ;; *) fail "the earlier NO-GO did not stop the merge" ;; esac

echo "3. a signed judge GO at the newer head covers it"
record K2 GO 2026-01-02T00:00:00Z "$y"
gate
[ "$rc" -eq 0 ] && [ -z "$said" ] || fail "a covered NO-GO still refused"

echo "EVIDENCE-CLAIM holds"
