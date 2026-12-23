#!/usr/bin/env bash
# evidence: an unanswered judge marker or an uncovered NO-GO at an earlier head holds the newer head, and a signed judge GO between the two clears it
# verify: fix
# mutate: scripts/lib/go-gate.sh::why=$(go_covering_go "$1" "$2" "$3" "$4" "$x" "$5" "$6" real)
# not-shown: a live judge on a live PR and the merge call itself (https://cli.github.com/manual/gh_pr_merge)
set -uo pipefail
umask 077

lib="$PWD/scripts/lib/go-gate.sh"
# shellcheck source=scripts/lib/go-gate.sh
. "$lib" || exit 2
work=$(mktemp -d "${TMPDIR:?}/ev-11956.XXXXXX") || exit 2 # prim-ok: throwaway repo, key and verdicts in the recorder sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work/home" USER_SLUG=u GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
mkdir -p "$HOME"
go_key_ensure || exit 2
repo="$work/fx"; root="$work/root"; now=1800000060
g() { git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false "$@"; }
git init -q "$repo" || exit 2
c() { g commit -q --allow-empty -m "$1" && g rev-parse HEAD; }
x=$(c x) && z=$(c z) && y=$(c y) || exit 2
scope=$(go_verdict_scope "$repo") || exit 2
dir="$root/$scope"

verdict() {
    local f="$dir/verdicts/$1/judge.md" mac
    mkdir -p "${f%/*}" || exit 2
    # shellcheck disable=SC2016  # literal verdict syntax
    printf '# VERDICT %s - judge\n\nwritten-at: 2027-01-15T08:01:00Z\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: 77\nmodel: claude-opus-5-5\neffort: high\n\nreason\n' "$1" "$2" "$3" > "$f"
    mac=$(go_verdict_mac "$scope" "$1" judge < "$f") || exit 2 # read-sink-ok: a scratch file this driver wrote
    printf 'mac: %s\n' "$mac" >> "$f"
}
want() {
    local what="$1" rc_want="$2" rc=0 out
    shift 2
    out=$("$@" 2>&1) || rc=$?
    printf '%s -> exit %s %s\n' "$what" "$rc" "$out"
    [ "$rc" = "$rc_want" ] || { echo "EVIDENCE-CLAIM fails: $what, wanted exit $rc_want, got $rc"; exit 1; }
}
holds() { go_judge_pending_holds "$root" "$scope" 77 "$repo" "$y" "$repo" "$now"; }
nogo() { go_earlier_nogo "$root" "$scope" 77 "$repo" "$y" "$repo"; }

mkdir -p "$dir/judge-pending"
printf 'qid: qx\npr: 77\nhead: %s\ndispatched-at: 2027-01-15T08:00:00Z\ndispatched-epoch: 1800000000\nspec: /s/qx.json\n' "$x" > "$dir/judge-pending/77.$x.qx"
want "L1 a judge still runs on the earlier head" 1 holds
verdict qg GO "$z"
want "L2 a judge GO between the two heads covers it" 0 holds
rm -rf "$dir"
verdict qn NO-GO "$x"
want "N1 a NO-GO at the earlier head, no later GO" 1 nogo
verdict qg GO "$z"
want "N2 a judge GO between the two heads covers it" 0 nogo
echo "EVIDENCE-CLAIM holds"
