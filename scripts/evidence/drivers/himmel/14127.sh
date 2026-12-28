#!/usr/bin/env bash
# evidence: the merge check reads a signed carry record against the base commit GitHub names for the pull request: with the merged main commit in that base it answers 0, with another base or without one it answers 1 and names the base
# verify: fix
# mutate: scripts/lib/go-gate.sh::is not in the base GitHub names for this pull request::+1
# not-shown: the merge command, ready-check.sh, a judge at work, a real pull request or remote (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_REPO
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
src="$PWD"
export GIT_AUTHOR_DATE="2026-01-01T00:00:00Z" GIT_COMMITTER_DATE="2026-01-01T00:00:00Z"
[ -f "$src/scripts/lib/go-gate.sh" ] || fail "go-gate.sh missing from the checkout"

w="$(mktemp -d "${TMPDIR:?}/ev-14127.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, under its own TMPDIR
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" || fail "no scratch home"
export HOME="$w/home" USER_SLUG=tuser
r="$w/repo"
git init -q -b main "$r" || fail "git init"
g() { git -C "$r" "$@"; }
ci() { if ! g add -A || ! g commit -qm "$1"; then fail "commit: $1"; fi; }
g config user.name t || fail "git identity"
g config user.email t@fixture || fail "git identity"
mkdir -p "$r/scripts/ci" || fail "fixture tree"
printf '^scripts/ci/\n' > "$r/scripts/ci/ci-trust-paths.txt"
printf 'one\n' > "$r/a.txt"
ci base
P="$(g rev-parse HEAD)" || fail "base commit"
g checkout -qb work || fail "branch"
printf 'read\n' > "$r/b.txt"
ci "the read change"
J="$(g rev-parse HEAD)" || fail "read head"
g checkout -q main || fail "main"
printf 'm\n' > "$r/m.txt"
ci "main moves"
M="$(g rev-parse HEAD)" || fail "main commit"
g update-ref refs/remotes/origin/main "$M" || fail "origin/main"
g checkout -q work || fail "branch"
g merge -q --no-ff --no-edit "$M" || fail "clean merge"
N="$(g rev-parse HEAD)" || fail "new head"
: > "$r/.git/cr-critic-scores.jsonl"

# shellcheck source=/dev/null
gate() { bash -c '. "$1/scripts/lib/go-gate.sh" || exit 2; shift; "$@"' _ "$src" "$@"; }
gate go_key_ensure >/dev/null 2>&1 || fail "no signing key fixture"
scope="$(gate go_verdict_scope "$r")" || fail "no verdict scope"
v="$w/root/$scope/verdicts/J"
mkdir -p "$v" || fail "verdict folder"
record() {
    # shellcheck disable=SC2016  # the backticks are the verdict line's literal text
    printf '# VERDICT J - %s\n\n## Verdict\n\n**GO** for head `%s`.\n\npr: 7\nmodel: claude-opus-5-5\neffort: high\n%s' "$1" "$2" "$3" > "$v/$1.md"
    mac="$(gate go_verdict_mac "$scope" J "$1" < "$v/$1.md")" || fail "signature of $1"
    printf 'mac: %s\n' "$mac" >> "$v/$1.md"
}
record judge "$J" ""
record "delta-noop-$N" "$N" "delta: no-op
delta-judged: $J
delta-class: none
delta-main: $M
"

ask() {
    out="$(gate go_carry_gate "$w/root" "$scope" J 7 "$N" "$r" "$r" "" "$2" 2>&1)"
    rc=$?
    echo "$1: exit $rc${out:+, $out}"
}
not_in_base() {
    ask "$1" "$2"
    [ "$rc" -eq 1 ] || fail "$1: exit $rc, not 1"
    case "$out" in *"the base GitHub names for this pull request"*) ;; *) fail "$1: the answer does not name the base" ;; esac
}

ask "a base that holds the merged main commit" "$M"
[ "$rc" -eq 0 ] || fail "the record was not accepted: exit $rc"
not_in_base "a base without that commit" "$P"
not_in_base "no base" ""
echo "EVIDENCE-CLAIM holds"
exit 0
