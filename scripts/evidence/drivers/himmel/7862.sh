#!/usr/bin/env bash
# feature: housekeeping
# evidence: unlanded-work.sh names a squash-merged branch as probably landed (STALE with patch-id and AGED 0, never offered for deletion) even after later edits on main, while unlanded work stays UNLANDED-LIVE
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
gd() {
  local ts="$1"; shift
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR \
    GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" \
    GIT_AUTHOR_DATE="@$ts +0000" GIT_COMMITTER_DATE="@$ts +0000" \
    git -c commit.gpgsign=false -c user.name=fixture -c user.email=fixture -C "$r" "$@"
}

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

KP=HIMMEL
kp=himmel
now=$(date +%s)
ts_old=$((now - 60 * 3600))
ts_branch=$((now - 50 * 3600))
ts_squash=$((now - 30 * 3600))
ts_edit=$((now - 10 * 3600))

printf 'earlier slice\n' > "$r/earlier.md"
{ g add earlier.md && gd "$ts_old" commit -qm "fix: [${KP}-7662] earlier slice"; } || fail "commit earlier"

g checkout -q -b "feat/${kp}-7662-squash-nokey" || fail "branch squash-nokey"
printf 'squash content\n' > "$r/squash.md"
{ g add squash.md && gd "$ts_branch" commit -qm 'feat: add squash file'; } || fail "commit squash-nokey"

g checkout -q main
{ g merge -q --squash "feat/${kp}-7662-squash-nokey" >/dev/null && gd "$ts_squash" commit -qm 'chore: land change without ticket'; } || fail "squash nokey"
printf 'squash content\nlater edit\n' > "$r/squash.md"
{ g add squash.md && gd "$ts_edit" commit -qm 'chore: later squash edit'; } || fail "later squash edit"

g checkout -q -b feat/demo-7651-live
printf 'never landed\n' > "$r/live.md"
{ g add live.md && g commit -qm 'feat: live'; } || fail "commit live"
g checkout -q main

out=$(cd "$r" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR bash "$sut" --no-forge --base main --tsv 2>&1) || fail "unlanded-work failed"
printf '%s\n' "$out"
row_landed=$(printf '%s\n' "$out" | awk -F'\t' '$2=="feat/demo-7649-rename"')
row_sq=$(printf '%s\n' "$out" | awk -F'\t' -v b="feat/${kp}-7662-squash-nokey" '$2==b')
row_live=$(printf '%s\n' "$out" | awk -F'\t' '$2=="feat/demo-7651-live"')
cls_landed=$(printf '%s' "$row_landed" | cut -f1)
ev_landed=$(printf '%s' "$row_landed" | cut -f6)
[ "$cls_landed" = "STALE" ] || fail "squash-merged branch not classified STALE: $row_landed"
case "$ev_landed" in *patch-id*) ;; *) fail "squash-merged branch evidence missing patch-id: $row_landed" ;; esac
cls_sq=$(printf '%s' "$row_sq" | cut -f1)
aged_sq=$(printf '%s' "$row_sq" | cut -f5)
ev_sq=$(printf '%s' "$row_sq" | cut -f6)
[ "$cls_sq" = "STALE" ] || fail "squash-without-key branch not classified STALE: $row_sq"
[ "$aged_sq" = "0" ] || fail "squash-without-key branch AGED expected 0: $row_sq"
case "$ev_sq" in *patch-id*) ;; *) fail "squash-without-key branch evidence missing patch-id: $row_sq" ;; esac
case "$row_live" in UNLANDED-LIVE*) ;; *) fail "unlanded control branch not classified UNLANDED-LIVE: $row_live" ;; esac
echo "EVIDENCE-CLAIM holds"
