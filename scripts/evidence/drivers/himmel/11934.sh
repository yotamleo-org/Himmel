#!/usr/bin/env bash
# evidence: The new-comment gate leaves a commented file in the clip scanner's vendor folder alone, still refuses one beside it, and a ticket key inside the folder is still refused.
# verify: fix
# mutate: scripts/lint/ticket-ref-allow.tsv::^marketplace/plugins/obsidian-triage/tools/vendor/
# not-shown: CI reading the base copy of the list on a later pull request (https://docs.github.com/en/actions)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
lint="$PWD/scripts/lint"
. scripts/lib/prim.sh || fail "no scripts/lib/prim.sh"
. scripts/lib/git-clean.sh || fail "no scripts/lib/git-clean.sh"
git_env_scrub
w="$(tmpdir)" || fail "no scratch folder"
trap 'rm -rf "$w"' EXIT

git -C "$w" init -q || fail "cannot make a scratch repo"
mkdir -p "$w/scripts/lint" || fail "cannot make the baseline folder"
: > "$w/scripts/lint/comment-baseline.tsv"
git -C "$w" add -A || fail "cannot stage the base"
git -C "$w" -c user.name=t -c user.email=t@t -c core.hooksPath=/dev/null commit -qm base ||
    fail "cannot commit the base"

gate() {
    (cd "$w" && bash "$lint/$1" --staged >/dev/null 2>&1)
}
stage() {
    git -C "$w" reset -q || fail "cannot reset the scratch index"
    mkdir -p "$w/$(dirname "$1")" || fail "cannot make $1"
    printf '%s\n' 'x = 1' "$2" 'y = 2' > "$w/$1"
    git -C "$w" add -- "$1" || fail "cannot stage $1"
}

tools=marketplace/plugins/obsidian-triage/tools
stage "$tools/vendor/a.py" '# upstream comment'
gate check-new-comments.sh; inside=$?
stage "$tools/b.py" '# upstream comment'
gate check-new-comments.sh; beside=$?
key="$(printf '%s-%s' HIMMEL 1)"
stage "$tools/vendor/c.py" "# see $key for why"
gate check-history-comments.sh; keyed=$?
echo "comment gate: inside the folder exit $inside, beside it exit $beside"
echo "ticket-key gate inside the folder: exit $keyed"

[ "$inside" -eq 0 ] || fail "the file in the vendor folder is refused"
[ "$beside" -eq 1 ] || fail "the file beside the folder is not refused"
[ "$keyed" -eq 1 ] || fail "a ticket key inside the folder is accepted"
echo "EVIDENCE-CLAIM holds"
