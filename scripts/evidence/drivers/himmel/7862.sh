#!/usr/bin/env bash
# evidence: unlanded-work.sh classifies a rebased branch whose commit squash-merged onto main as LANDED-ELSEWHERE by patch-id even after later edits on main, while keeping unlanded work as UNLANDED-LIVE
# verify: fix
# mutate: scripts/unlanded-work.sh::git --literal-pathspecs log --no-merges -p "${mb}..${BASE}" -- "${files[@]}" 2>/dev/null | git patch-id --verbatim 2>/dev/null > "$main_pids" || true
# not-shown: live GitHub GraphQL queries (https://cli.github.com/manual/gh_api); runs with --no-forge against a scratch git repository
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut="$PWD/scripts/unlanded-work.sh"
[ -f "$sut" ] || fail "unlanded-work.sh missing"

w=$(mktemp -d "${TMPDIR:?}/ev-7862.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

r="$w/repo"
mkdir -p "$r" || fail "no repo dir"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c commit.gpgsign=false -c user.name=fixture -c user.email=fixture -C "$r" "$@"; }

g init -q -b main || fail "git init"
printf 'base\n' > "$r/README.md"
{ g add README.md && g commit -qm init; } || fail "init commit"

g checkout -q -b feat/demo-7649-rename || fail "branch rename"
printf 'rename content\n' > "$r/rename.md"
{ g add rename.md && g commit -qm 'feat: rename bundle'; } || fail "commit rename"

g checkout -q main
printf 'move\n' > "$r/other.md"
{ g add other.md && g commit -qm 'chore: move'; } || fail "commit move"

g checkout -q -b feat/demo-7649-rename-r2
printf 'rename content\n' > "$r/rename.md"
printf 'extra\n' > "$r/extra.md"
{ g add rename.md extra.md && g commit -qm 'feat: rename rebased'; } || fail "commit r2"

g checkout -q main
{ g merge -q --squash feat/demo-7649-rename-r2 >/dev/null && g commit -qm 'chore: squash merge (#3972)'; } || fail "squash"
g branch -q -D feat/demo-7649-rename-r2
printf 'rename content\nlater edit\n' > "$r/rename.md"
{ g add rename.md && g commit -qm 'chore: later edit'; } || fail "later edit"

g checkout -q -b feat/demo-7651-live
printf 'never landed\n' > "$r/live.md"
{ g add live.md && g commit -qm 'feat: live'; } || fail "commit live"
g checkout -q main

out=$(cd "$r" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR bash "$sut" --no-forge --base main --tsv 2>&1) || fail "unlanded-work failed"
printf '%s\n' "$out"
row_landed=$(printf '%s\n' "$out" | awk -F'\t' '$2=="feat/demo-7649-rename"')
row_live=$(printf '%s\n' "$out" | awk -F'\t' '$2=="feat/demo-7651-live"')
case "$row_landed" in LANDED-ELSEWHERE*patch-id*) ;; *) fail "squash-merged branch not classified LANDED-ELSEWHERE by patch-id: $row_landed" ;; esac
case "$row_live" in UNLANDED-LIVE*) ;; *) fail "unlanded control branch not classified UNLANDED-LIVE: $row_live" ;; esac
echo "EVIDENCE-CLAIM holds"
