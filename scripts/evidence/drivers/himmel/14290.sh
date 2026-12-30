#!/usr/bin/env bash
# feature: housekeeping
# evidence: unlanded-work.sh prints a delete command only when a branch's content is shown to be on main, keeping real squash landings drop-ready while withholding delete commands for same-ticket conflicts and mismatched duplicate blocks.
# verify: fix
# mutate: scripts/unlanded-work.sh::[ -n "$merged" ] && [ "$merged" = "$(git rev-parse "$BASE^{tree}" 2>/dev/null)" ]
# not-shown: live GitHub lookups (https://cli.github.com/manual/gh_api); runs with --no-forge against a scratch git repository
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
sut="$PWD/scripts/unlanded-work.sh"
[ -f "$sut" ] || fail "unlanded-work.sh missing"

w=$(mktemp -d "${TMPDIR:?}/ev-14290.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT

r="$w/repo"
mkdir -p "$r" || fail "no repo dir"
n=/dev/null
g() { env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR GIT_CONFIG_GLOBAL="$n" GIT_CONFIG_SYSTEM="$n" git -c commit.gpgsign=false -c user.name=fixture -c user.email=fixture -C "$r" "$@"; }

g init -q -b main || fail "git init"
printf 'base\n' > "$r/README.md"
printf 'a\nb\nc\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nd\ne\nf\n' > "$r/blocks.txt"
{ g add README.md blocks.txt && g commit -qm init; } || fail "init commit"

KP=HIMMEL
kp=himmel
b_tkt="fix/${kp}-9101-thing"
b_blk="feat/${kp}-9122-blocks"
b_sq="feat/${kp}-9124-squash"

g checkout -q -b "$b_tkt" || fail "branch ticket"
printf 'branch version\n' > "$r/conflict.md"
{ g add conflict.md && g commit -qm 'fix: branch version'; } || fail "commit ticket"

g checkout -q main
g checkout -q -b "$b_blk" || fail "branch blocks"
printf 'a\nb\nc\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nK\nd\ne\nf\n' > "$r/blocks.txt"
{ g add blocks.txt && g commit -qm 'feat: second block'; } || fail "commit blocks"

g checkout -q main
g checkout -q -b "$b_sq" || fail "branch squash"
printf 'first file\n' > "$r/sq1.md"
{ g add sq1.md && g commit -qm 'feat: first file'; } || fail "commit sq1"
printf 'second file\n' > "$r/sq2.md"
{ g add sq2.md && g commit -qm 'feat: second file'; } || fail "commit sq2"

g checkout -q main
printf 'main version, different content\n' > "$r/conflict.md"
{ g add conflict.md && g commit -qm "fix: [${KP}-9101] landed a different way"; } || fail "commit main ticket"
printf 'a\nb\nc\nK\nd\ne\nf\n1\n2\n3\n4\n5\n6\n7\n8\n9\n10\na\nb\nc\nd\ne\nf\n' > "$r/blocks.txt"
{ g add blocks.txt && g commit -qm 'chore: first block'; } || fail "commit main blocks"
{ g merge -q --squash "$b_sq" >/dev/null && g commit -qm 'chore: land both files'; } || fail "commit main squash"
printf 'base changed on main\n' > "$r/README.md"
{ g add README.md && g commit -qm 'chore: third file'; } || fail "commit main third"

tsv=$(cd "$r" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR bash "$sut" --no-forge --base main --tsv 2>&1) || fail "unlanded-work tsv failed"
txt=$(cd "$r" && env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR bash "$sut" --no-forge --base main 2>&1) || fail "unlanded-work text failed"

row_tkt=$(printf '%s\n' "$tsv" | awk -F'\t' -v b="$b_tkt" '$2==b')
row_blk=$(printf '%s\n' "$tsv" | awk -F'\t' -v b="$b_blk" '$2==b')
row_sq=$(printf '%s\n' "$tsv" | awk -F'\t' -v b="$b_sq" '$2==b')

cls_tkt=$(printf '%s' "$row_tkt" | cut -f1)
ev_tkt=$(printf '%s' "$row_tkt" | cut -f6)
cls_blk=$(printf '%s' "$row_blk" | cut -f1)
cls_sq=$(printf '%s' "$row_sq" | cut -f1)

drop_tkt=no; printf '%s\n' "$txt" | grep -qF "git branch -D $b_tkt" && drop_tkt=yes
drop_blk=no; printf '%s\n' "$txt" | grep -qF "git branch -D $b_blk" && drop_blk=yes
drop_sq=no; printf '%s\n' "$txt" | grep -qF "git branch -D $b_sq" && drop_sq=yes

echo "1. Same ticket on main with different file content: class $cls_tkt, drop command $drop_tkt."
echo "2. Equal blocks with branch edit in second block and main edit in first: class $cls_blk, drop command $drop_blk."
echo "3. Two-commit branch squashed onto main without ticket key: class $cls_sq, drop command $drop_sq."

[ "$cls_tkt" = "STALE" ] || fail "same-ticket conflict got class $cls_tkt instead of STALE"
case "$ev_tkt" in *"look first"*) ;; *) fail "same-ticket conflict evidence missing look first" ;; esac
[ "$drop_tkt" = "no" ] || fail "same-ticket conflict printed a delete command"

[ -n "$row_blk" ] || fail "equal-blocks branch missing from report"
[ "$cls_blk" != "LANDED-ELSEWHERE" ] || fail "equal-blocks branch got class LANDED-ELSEWHERE"
[ "$drop_blk" = "no" ] || fail "equal-blocks branch printed a delete command"

[ "$cls_sq" = "LANDED-ELSEWHERE" ] || fail "squashed branch got class $cls_sq instead of LANDED-ELSEWHERE"
[ "$drop_sq" = "yes" ] || fail "squashed branch missing delete command"

EVIDENCE_REPO="$PWD" bash scripts/evidence/drivers/himmel/14019.sh > "$w/own-run.log" 2>&1 \
    || { cat "$w/own-run.log"; fail "the joined proof that a session can end its own test run"; }
echo "4. A session ends its own hanging test run and no other."
echo "EVIDENCE-CLAIM holds"
