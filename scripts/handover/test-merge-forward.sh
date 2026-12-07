#!/usr/bin/env bash
# Promise: merge-forward.sh merges origin/main into the branch, resolves only a plugin version line, and never rebases, pushes or reads a marker.
# Runs in throwaway repos with a bare origin, an empty HOME, no JIRA_* variable and no gh on PATH (spec I9, I13).
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MF="$HERE/merge-forward.sh"
LIB="$HERE/../lib/version-bump-only.sh"
W="$(mktemp -d -t merge-forward-test.XXXXXX)" || { echo "test-merge-forward: mktemp -d failed" >&2; exit 1; }  # prim-ok: standalone test, no scripts/lib
trap 'rm -rf "$W"' EXIT
REAL_GIT="$(command -v git)"
export REAL_GIT

PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); echo "PASS $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1: expected '$3', got '$2'"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1: no '$3' in: $2" ;; esac; }
hasnt() { case "$2" in *"$3"*) fail "$1: found '$3' in: $2" ;; *) pass "$1" ;; esac; }

[ -f "$MF" ] || { fail "merge-forward.sh exists"; echo "RESULT pass=$PASS fail=$FAIL"; exit 1; }
pass "merge-forward.sh exists"

mkdir -p "$W/home" "$W/bin" "$W/wrap"
for t in bash sh env git python3 node awk sed cat cmp cut mktemp rm mkdir tr sort grep dirname basename head wc date uname readlink ls cp mv touch tee id expr sleep find xargs uniq; do
    p="$(command -v "$t" 2>/dev/null)" && [ -x "$p" ] && ln -sf "$p" "$W/bin/$t"
done
cat > "$W/wrap/git" <<'SH'
#!/bin/sh
printf '%s\n' "$*" >> "$GITLOG"
exec "$REAL_GIT" "$@"
SH
chmod +x "$W/wrap/git"
export GITLOG="$W/git.log"
rotate_log() { cat "$GITLOG" >> "$W/all.log"; : > "$GITLOG"; }
: > "$W/all.log"
: > "$GITLOG"
if PATH="$W/bin" command -v gh >/dev/null 2>&1; then fail "the test PATH has no gh"; else pass "the test PATH has no gh"; fi

run_mf() {
    local repo="$1"; shift
    local extra=()
    while [ "$#" -gt 0 ] && [ "$1" != -- ]; do extra+=("$1"); shift; done
    [ "${1:-}" = -- ] && shift
    (cd "$repo" && env -i HOME="$W/home" PATH="$W/wrap:$W/bin" GITLOG="$GITLOG" REAL_GIT="$REAL_GIT" \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 ${extra[@]+"${extra[@]}"} bash "$MF" "$@" 2>"$W/stderr")
}

g() { "$REAL_GIT" -C "$1" "${@:2}"; }

P=marketplace/plugins/p/.claude-plugin/plugin.json
manifest() {
    printf '{\n  "name": "p",\n  "description": "%s",\n  "a": 1,\n  "b": 2,\n  "c": 3,\n  "version": "%s",\n  "d": 4,\n  "e": 5,\n  "f": 6,\n  "extra": "%s"\n}\n' "$2" "$1" "$3"
}
manifest_adjacent() {
    printf '{\n  "name": "p",\n  "description": "%s",\n  "version": "%s",\n  "d": 4\n}\n' "$2" "$1"
}

newrepo() {
    R="$W/$1"; O="$W/$1.git"
    "$REAL_GIT" init -q --bare -b main "$O"
    "$REAL_GIT" init -q -b main "$R"
    g "$R" config user.email t@example.com; g "$R" config user.name t; g "$R" config commit.gpgsign false
    g "$R" remote add origin "$O"
    mkdir -p "$R/$(dirname "$P")"
    if [ "${2:-}" = adjacent ]; then manifest_adjacent 1.0.0 d > "$R/$P"; else manifest 1.0.0 d x0 > "$R/$P"; fi
    printf 'a\nb\nc\nd\ne\n' > "$R/real.txt"
    g "$R" add -A; g "$R" commit -q -m "init (#1)"
    g "$R" push -q origin main
    g "$R" checkout -q -b feat
}
on_branch() { printf '%s' "$2" > "$R/$1"; g "$R" add -A; g "$R" commit -q -m "${3:-branch change}"; }
on_main() { g "$R" checkout -q main; printf '%s' "$2" > "$R/$1"; g "$R" add -A; g "$R" commit -q -m "${3:-main change (#12)}"; g "$R" push -q origin main; g "$R" checkout -q feat; }
vline() { g "$R" show "$1" | sed -n -E 's/^[[:space:]]*"version"[[:space:]]*:[[:space:]]*"([^"]*)".*$/\1/p'; }
unmerged() { g "$R" diff --name-only --diff-filter=U | tr '\n' ' '; }
# shellcheck disable=SC1090
passes_resolution() { (cd "$R" && . "$LIB" \
        && version_only_resolution HEAD HEAD^2 HEAD^1 "$P"); }

newrepo r1
on_branch "$P" "$(manifest 1.0.1 d x0)"
on_main "$P" "$(manifest 1.0.2 d x0)"
out="$(run_mf "$R" --)"; rc=$?
eq "both patch bumps: exit 0" "$rc" 0
eq "both patch bumps: main's plus one" "$(vline "HEAD:$P")" "1.0.3"
eq "both patch bumps: the printed line" "$out" "- $P vs #12: version line, 1.0.3 (mechanical)"
eq "both patch bumps: a merge commit with two parents" "$(g "$R" rev-list --parents -n 1 HEAD | wc -w | tr -d ' ')" 3
eq "both patch bumps: tree clean" "$(g "$R" status --porcelain)" ""
if passes_resolution; then pass "both patch bumps: the result passes version_only_resolution"; else fail "both patch bumps: the result passes version_only_resolution"; fi
BLOB1="$(g "$R" rev-parse "HEAD:$P")"

newrepo r2
on_branch "$P" "$(manifest 1.1.0 d x0)"
on_main "$P" "$(manifest 1.0.1 d x0)"
out="$(run_mf "$R" --)"; rc=$?
eq "branch minor bump: exit 0" "$rc" 0
eq "branch minor bump: its own version kept" "$(vline "HEAD:$P")" "1.1.0"
eq "branch minor bump: the printed line" "$out" "- $P vs #12: version line, 1.1.0 (mechanical)"
if passes_resolution; then pass "branch minor bump: the result passes version_only_resolution"; else fail "branch minor bump: the result passes version_only_resolution"; fi

newrepo r3
on_branch "$P" "$(manifest 1.0.1 d x0)"
printf 'a\nB\nc\nd\ne\n' > "$R/real.txt"; g "$R" add -A; g "$R" commit -q -m "branch real"
on_main "$P" "$(manifest 1.0.2 d x0)"
on_main real.txt "$(printf 'a\nM\nc\nd\ne\n')" "main real (#13)"
pre_sha="$(g "$R" rev-parse HEAD)"
out="$(run_mf "$R" --)"; rc=$?
eq "version and real conflict: exit 1" "$rc" 1
eq "version and real conflict: only the real file is unmerged" "$(unmerged)" "real.txt "
eq "version and real conflict: the version file is staged with the bump" "$(vline ":$P")" "1.0.3"
has "version and real conflict: the mechanical line" "$out" "- $P vs #12: version line, 1.0.3 (mechanical)"
has "version and real conflict: LEFT names the file and its PR" "$out" "LEFT real.txt vs #13"
eq "version and real conflict: no commit was made" "$(g "$R" rev-parse HEAD)" "$pre_sha"
if [ -f "$R/.git/MERGE_HEAD" ]; then pass "version and real conflict: the merge is left in progress"; else fail "version and real conflict: the merge is left in progress"; fi
newrepo r3b
on_branch real.txt "$(printf 'a\nB\nc\nd\ne\n')"
on_main real.txt "$(printf 'a\nM\nc\nd\ne\n')" "main real (#13)"
g "$R" merge origin/main >/dev/null 2>&1
g "$R" checkout --ours real.txt; g "$R" add real.txt
eq "a merge in progress with a clean status: the fixture is clean" "$(g "$R" status --porcelain)" ""
run_mf "$R" -- >/dev/null; rc=$?
eq "a merge already in progress: exit 2" "$rc" 2
if [ -f "$R/.git/MERGE_HEAD" ]; then pass "a merge already in progress: left as it was"; else fail "a merge already in progress: left as it was"; fi

newrepo r4
on_branch "$P" "$(manifest 1.0.1 d xb)"
on_main "$P" "$(manifest 1.0.1 d xm)"
out="$(run_mf "$R" --)"; rc=$?
eq "second conflicting hunk: exit 1" "$rc" 1
eq "second conflicting hunk: the manifest is left unmerged" "$(unmerged)" "$P "
has "second conflicting hunk: LEFT names the manifest" "$out" "LEFT $P vs #12"
hasnt "second conflicting hunk: no mechanical line" "$out" "(mechanical)"

newrepo r5 adjacent
on_branch "$P" "$(manifest_adjacent 1.0.1 d)"
on_main "$P" "$(manifest_adjacent 1.0.0 newdesc)"
out="$(run_mf "$R" --)"; rc=$?
eq "description and version in one hunk: exit 1" "$rc" 1
eq "description and version in one hunk: left unmerged" "$(unmerged)" "$P "
has "description and version in one hunk: LEFT line" "$out" "LEFT $P vs #12"
hasnt "description and version in one hunk: not mechanical" "$out" "(mechanical)"

newrepo r6
on_branch "$P" "$(manifest 1.0.1 d x0)"
on_main "$P" "$(manifest 1.0.2 d x0)"
out6="$(run_mf "$R" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=merge.conflictstyle GIT_CONFIG_VALUE_0=zdiff3 --)"; rc=$?
eq "zdiff3: exit 0" "$rc" 0
eq "zdiff3: the printed line equals the default-style run" "$out6" "- $P vs #12: version line, 1.0.3 (mechanical)"
eq "zdiff3: the same blob as the default-style run" "$(g "$R" rev-parse "HEAD:$P")" "$BLOB1"

newrepo r7
on_branch "$P" "$(manifest 1.0.1 'x <<<<<<< y' x0)"
on_main "$P" "$(manifest 1.0.2 'x <<<<<<< y' x0)"
out="$(run_mf "$R" --)"; rc=$?
eq "seven '<' in the description: exit 0" "$rc" 0
eq "seven '<' in the description: main's plus one" "$(vline "HEAD:$P")" "1.0.3"
has "seven '<' in the description: the description is intact" "$(g "$R" show "HEAD:$P")" '"x <<<<<<< y"'

newrepo r8
on_branch "$P" "$(manifest 1.0.1 d x0)"
on_main "$P" "$(manifest 1.0.2 d x0)"
rotate_log
run_mf "$R" -- --no-fetch >/dev/null; rc=$?
eq "--no-fetch: exit 0" "$rc" 0
eq "--no-fetch: no fetch call" "$(grep -c '^fetch\|[ ]fetch ' "$GITLOG")" 0
newrepo r8b
on_branch "$P" "$(manifest 1.0.1 d x0)"
on_main "$P" "$(manifest 1.0.2 d x0)"
rotate_log
run_mf "$R" -- >/dev/null
has "without the flag a fetch runs" "$(cat "$GITLOG")" "fetch"

newrepo r9
on_branch "$P" "$(manifest 1.0.1 d x0)"
on_main "$P" "$(manifest 1.0.1 d x0)"
printf 'dirty\n' >> "$R/real.txt"
before="$(g "$R" status --porcelain)"; head="$(g "$R" rev-parse HEAD)"
rotate_log
run_mf "$R" -- >/dev/null; rc=$?
eq "uncommitted change: exit 2" "$rc" 2
eq "uncommitted change: status unchanged" "$(g "$R" status --porcelain)" "$before"
eq "uncommitted change: HEAD unchanged" "$(g "$R" rev-parse HEAD)" "$head"
eq "uncommitted change: no merge was tried" "$(grep -c 'merge' "$GITLOG")" 0
run_mf "$R" -- --bogus >/dev/null; rc=$?
eq "unknown flag: exit 2" "$rc" 2

newrepo r10
on_branch real.txt "$(printf 'a\nb\nc\nd\nE\n')"
out="$(run_mf "$R" --)"; rc=$?
eq "nothing to merge: exit 0" "$rc" 0
eq "nothing to merge: prints nothing" "$out" ""

rotate_log
eq "no rebase in any git call the script made" "$(grep -c rebase "$W/all.log")" 0
eq "no push in any git call the script made" "$(grep -c push "$W/all.log")" 0

echo "RESULT pass=$PASS fail=$FAIL"
[ "$FAIL" -eq 0 ]
