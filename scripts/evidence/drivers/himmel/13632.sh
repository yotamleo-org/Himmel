#!/usr/bin/env bash
# verify: fix
# mutate: scripts/lib/go-gate.sh::why=$(go_judge_reading "$root" "$scope" "$pr" "$at" "$sha" "$ng_anchor") || rc=$?
# evidence: the merge gate library refuses a signed GO (https://docs.github.com/en/pull-requests) while a judge sent out for that head has no verdict, names the judge, and allows the same GO once that judge has signed a GO
# not-shown: the launched hook and the merge script themselves (the test suites run them), a live GitHub pull request (https://cli.github.com/manual/gh_pr_merge), and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lib="$PWD/scripts/lib/go-gate.sh"
[ -f "$lib" ] || fail "no go-gate.sh at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13632.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export USER_SLUG=u GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null HOME="$w/home"
export HIMMEL_REPO="$w/harness"
mkdir -p "$HOME/.config/himmel" "$HIMMEL_REPO/scripts/lib" "$w/root/.locks/go" "$w/root/u/harness/judge-pending"
{ for _ in {1..64}; do printf a; done; echo; } >"$HOME/.config/himmel/go-hmac.key"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_CONFIG
g() { git -C "$HIMMEL_REPO" -c user.name=fixture -c user.email=fixture -c commit.gpgsign=false "$@"; }
{ g init -q && g remote add origin https://github.com/o/r.git; } || fail "no throwaway repository"
{ g commit -q --allow-empty -m y && y=$(g rev-parse HEAD); } || fail "no commit"
in_lib() { bash -c '. "$1"; shift; "$@"' _ "$lib" "$@"; }

printf 'pr=7\nhead=%s\nmac=%s\n' "$y" "$(in_lib go_mac 7 "$y" o/r)" >"$w/root/.locks/go/7.$y"

gate() {
    rc=0
    said=$(cd "$w" && in_lib go_gate 7 "$y" "$w/root" o/r 2>/dev/null) || rc=$?
    echo "   exit $rc $said"
}

echo "1. a signed GO at the head and no judge sent out"
gate
[ "$rc" -eq 0 ] && [ -z "$said" ] || fail "a plain GO was refused"

echo "2. a judge sent out for this head, no verdict yet"
printf 'qid: J\npr: 7\nhead: %s\ndispatched-at: 2026-01-01T00:00:00Z\ndispatched-epoch: 1767225600\nspec: /s/J.json\n' "$y" >"$w/root/u/harness/judge-pending/7.$y.J"
gate
case "$rc:$said" in "2:"*"judge J has no verdict yet"*) ;; *) fail "the running judge did not stop the merge" ;; esac

echo "3. that judge's signed GO"
f="$w/root/u/harness/verdicts/J/judge-J.md"
mkdir -p "${f%/*}"
# shellcheck disable=SC2016
printf '# VERDICT J - judge\n\nwritten-at: 2026-01-02T00:00:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 7\nmodel: claude-opus-5-5\neffort: high\n' "$y" >"$f"
{ mac=$(in_lib go_verdict_mac u/harness J judge-J <"$f") && printf 'mac: %s\n' "$mac" >>"$f"; } || fail "the verdict was not signed"
gate
[ "$rc" -eq 0 ] && [ -z "$said" ] || fail "an answered judge still refused"

echo "EVIDENCE-CLAIM holds"
