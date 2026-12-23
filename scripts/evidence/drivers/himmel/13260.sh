#!/usr/bin/env bash
# verify: feature
# mutate: scripts/lib/go-gate.sh::reason=$(_go_gate_nogo "$@") || rc=$?
# tools: git, openssl
# evidence: the merge gate library allows a signed GO, refuses it after a signed judge NO-GO at the same head and names the verdict, allows a NO-GO that a newer signed GO (https://docs.github.com/en/pull-requests) names, and refuses a verdict record that cannot be read
# not-shown: the launched hook itself (the test suite runs it), merge-on-green.sh, a live GitHub pull request (https://cli.github.com/manual/gh_pr_merge), and macOS
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lib="$PWD/scripts/lib/go-gate.sh"
[ -f "$lib" ] || fail "no go-gate.sh at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13260.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT

export HOME="$w/home" USER_SLUG=u GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export HIMMEL_REPO="$w/harness"
mkdir -p "$HOME/.config/himmel" "$HIMMEL_REPO/scripts/lib" "$w/root/.locks/go"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef >"$HOME/.config/himmel/go-hmac.key"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY
git -C "$HIMMEL_REPO" init -q || fail "no throwaway repository"
git -C "$HIMMEL_REPO" remote add origin https://github.com/o/r.git || fail "no origin"
sha=1111111111111111111111111111111111111111
verdicts="$w/root/u/harness/verdicts"
in_lib() { bash -c '. "$1"; shift; "$@"' _ "$lib" "$@"; }

printf 'pr=7\nhead=%s\nmac=%s\n' "$sha" "$(in_lib go_mac 7 "$sha" o/r)" >"$w/root/.locks/go/7.$sha"

# shellcheck disable=SC2016
record() {
    local qid=$1 word=$2 at=$3 extra=$4 f="$verdicts/$1/judge-$1.md"
    mkdir -p "${f%/*}"
    printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: 7\n%s\n' "$qid" "$at" "$word" "$sha" "$extra" >"$f"
    printf 'mac: %s\n' "$(in_lib go_verdict_mac u/harness "$qid" "judge-$qid" <"$f")" >>"$f"
}

gate() {
    rc=0
    said=$(in_lib go_gate 7 "$sha" "$w/root" o/r) || rc=$?
    echo "   exit $rc ${said}"
}

echo "1. a signed GO and no verdict"
gate
[ "$rc" -eq 0 ] && [ -z "$said" ] || fail "a plain GO was refused"

echo "2. a signed NO-GO written after the GO"
record K NO-GO 2026-01-01T00:00:00Z 'nogo-cause: ci'
gate
case "$rc:$said" in "2:"*"verdict K holds a NO-GO"*) ;; *) fail "the later NO-GO did not stop the merge" ;; esac

echo "3. a newer signed GO that names that NO-GO"
record K2 GO 2026-01-02T00:00:00Z "supersedes: K/judge-K:$(in_lib _go_sha256 <"$verdicts/K/judge-K.md")"
gate
[ "$rc" -eq 0 ] && [ -z "$said" ] || fail "a superseded NO-GO still refused"

echo "4. a record that cannot be read"
mkdir "$verdicts/K/judge-bad.md"
gate
[ "$rc" -eq 2 ] || fail "an unreadable record was skipped"

echo "EVIDENCE-CLAIM holds"
