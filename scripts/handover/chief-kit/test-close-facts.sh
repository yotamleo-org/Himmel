#!/usr/bin/env bash
# scripts/handover/chief-kit/test-close-facts.sh - suite: close-facts.sh, the
# local merged-or-not proof a worker close feeds to `worktree.sh prune --only
# --pr-cache`.
#
# Platform guard: Linux/macOS bash 3.2+ (git 2.38+ for `merge-tree --write-tree`).
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HASH='#'
CF="$HERE/close-facts.sh"
REAL_GIT="$(command -v git)"

W="$(mktemp -d "${TMPDIR:-/tmp}/close-facts-test.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$W"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null GIT_TERMINAL_PROMPT=0

pass=0; fails=0
ok()   { echo "  PASS: $1"; pass=$((pass+1)); }
bad()  { echo "  FAIL: $1"; [ $# -lt 2 ] || printf '    %s\n' "$2"; fails=$((fails+1)); }
check()    { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1" "[$2] != [$3]"; fi; }
contains() { if grep -q -F -e "$3" <<< "$2"; then ok "$1"; else bad "$1" "output does not contain [$3]: $2"; fi; }

if [ ! -f "$CF" ]; then
    bad "close-facts.sh exists" "$CF is missing"
    echo "test-close-facts: $pass passed, $fails failed"
    exit 1
fi
# shellcheck source=scripts/handover/chief-kit/close-facts.sh
. "$CF" || { bad "close-facts.sh sources"; exit 1; }

mkdir -p "$W/bin-gh"
GH_LOG="$W/gh.log"
cat > "$W/bin-gh/gh" <<STUB
#!/usr/bin/env bash
echo "gh \$*" >> "$GH_LOG"
exit 1
STUB
chmod +x "$W/bin-gh/gh"
export PATH="$W/bin-gh:$PATH"

mkdir -p "$W/bin-oldgit"
cat > "$W/bin-oldgit/git" <<STUB
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = merge-tree ] && exit 129; done
exec "$REAL_GIT" "\$@"
STUB
chmod +x "$W/bin-oldgit/git"

g() { local d="$1"; shift; "$REAL_GIT" -C "$d" "$@"; }
setline() { sed "${2}s/.*/$3/" "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }

mk_repo() {
    "$REAL_GIT" init -q -b main "$1"
    g "$1" config user.email t@test.com
    g "$1" config user.name t
    g "$1" config commit.gpgsign false
    g "$1" config core.hooksPath /dev/null
    g "$1" remote add origin https://github.com/owner/repo.git
    seq 1 30 | sed 's/^/l/' > "$1/a.txt"
    echo b > "$1/b.txt"
    g "$1" add -A
    g "$1" commit -q -m base
    BASE=$(g "$1" rev-parse HEAD)
    g "$1" update-ref refs/remotes/origin/main "$BASE"
}
mk_branch() {
    g "$1" checkout -q -b "$2" "$BASE"
    setline "$1/a.txt" 2 "$3"
    if [ -n "${4:-}" ]; then setline "$1/a.txt" 28 "$4"; fi
    echo c > "$1/c.txt"
    g "$1" add -A
    g "$1" commit -q -m "wip $2"
    g "$1" rev-parse HEAD
}
squash_onto_main() {
    g "$1" checkout -q main
    g "$1" merge --squash -q "$2" >/dev/null 2>&1
    g "$1" commit -q -m "$3"
    SQ=$(g "$1" rev-parse HEAD)
    g "$1" update-ref refs/remotes/origin/main "$SQ"
}
mk_doc() { printf '## Results (newest at the bottom)\n- 10:00 LIVE - go\n- 10:30 READY %s %s GREEN\n' "$2" "$3" > "$1"; }

ROW41=$'owner/repo\tfeat\tmerged\t'

echo "ROW: merged proof from local git"
R="$W/r1"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO"); squash_onto_main "$R" feat "feat: x (#41)"
mk_doc "$W/d1.md" 41 "$H"
rm -f "$GH_LOG"
out=$(merged_proof "$R" "$W/d1.md" feat "$H")
check "merged proof from local git: one merged row, tip as head" "$out" "${ROW41}${H}"
check "merged proof from local git: gh log is empty" "$([ -s "$GH_LOG" ] && cat "$GH_LOG" || echo EMPTY)" "EMPTY"
check "merged proof ignores a poisoned repository-redirecting environment" "$(GIT_OBJECT_DIRECTORY=/nonexistent GIT_PREFIX=/nonexistent merged_proof "$R" "$W/d1.md" feat "$H")" "${ROW41}${H}"
check "doc_ready_head names the head" "$(doc_ready_head "$W/d1.md" 41)" "$H"
check "doc_ready_head for another PR is empty" "$(doc_ready_head "$W/d1.md" 40)" ""
check "merged_commit_of finds the squash" "$(merged_commit_of "$R" 41)" "$SQ"
check "merged_commit_of and delivered.squash_commit name the same commit" "$(python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import delivered; print(delivered.squash_commit(sys.argv[2], "refs/remotes/origin/main", "41"))' "$(cd "$(dirname "$0")/../../lib" && pwd)" "$R")" "$SQ"
check "branch cache writer: header, scope, row, trailer" "$(write_branch_cache "$R" feat "${ROW41}${H}")" \
"# nwo=owner/repo
${HASH} scope=branch feat
${ROW41}${H}
${HASH} complete rows=1"

echo "ROW: doc_pr"
printf -- '- 10:00 LIVE - go\n- 10:20 READY 41 %s GREEN\n- 10:40 MERGED 42 abc\n' "$H" > "$W/d-pr.md"
check "doc_pr takes the newest READY or MERGED bullet" "$(doc_pr "$W/d-pr.md")" "42"
printf -- '- READY 41 %s GREEN\n' "$H" > "$W/d-pr-bare.md"
check "doc_pr reads a READY bullet with no timestamp" "$(doc_pr "$W/d-pr-bare.md")" "41"
printf -- '- 10:20 **READY 43 %s GREEN**\n' "$H" > "$W/d-pr-bold.md"
check "doc_pr reads a bold READY bullet" "$(doc_pr "$W/d-pr-bold.md")" "43"
check "merged_proof reads a READY bullet with no timestamp" "$(merged_proof "$R" "$W/d-pr-bare.md" feat "$H")" "${ROW41}${H}"
printf -- '- 10:00 LIVE - go\n' > "$W/d-nopr.md"
check "doc_pr is empty when the doc names none" "$(doc_pr "$W/d-nopr.md")" ""

echo "ROW: M1 missing"
R="$W/r2"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO"); squash_onto_main "$R" feat "feat: x"
mk_doc "$W/d2.md" 41 "$H"
check "M1 missing: no (#41) subject gives no row" "$(merged_proof "$R" "$W/d2.md" feat "$H")" ""

echo "ROW: M2 missing"
R="$W/r3"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO"); squash_onto_main "$R" feat "feat: x (#41)"
g "$R" checkout -q feat; echo more > "$R/d.txt"; g "$R" add -A; g "$R" commit -q -m "after the head"
TIP=$(g "$R" rev-parse HEAD)
mk_doc "$W/d3.md" 41 "$H"
check "M2 missing: tip one commit past the READY head gives no row" "$(merged_proof "$R" "$W/d3.md" feat "$TIP")" ""

echo "ROW: M3 missing"
R="$W/r4"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO")
g "$R" checkout -q -b big feat; echo o > "$R/other.txt"; g "$R" add -A; g "$R" commit -q -m "PR 40 also touches another file"
squash_onto_main "$R" big "other: y (#40)"
mk_doc "$W/d4.md" 40 "$H"
mt_out=$(g "$R" merge-tree --write-tree "$SQ" "$H" 2>/dev/null)
check "M3 missing: fixture holds M4 (H is wholly inside the squash of PR 40)" "$mt_out" "$(g "$R" rev-parse "$SQ^{tree}")"
check "M3 missing: doc names PR 40, a merged PR touching other files, gives no row" "$(merged_proof "$R" "$W/d4.md" feat "$H")" ""

echo "ROW: M4 missing (R17)"
R="$W/r5"; mk_repo "$R"; H=$(mk_branch "$R" feat "H-two")
g "$R" checkout -q -b h2 "$BASE"; setline "$R/a.txt" 2 "H2-two"; echo c > "$R/c.txt"; g "$R" add -A; g "$R" commit -q -m "rewritten head"
squash_onto_main "$R" h2 "feat: x (#41)"
mk_doc "$W/d5.md" 41 "$H"
check "M4 missing: squash of a rewritten head with H's file set, different content, gives no row" "$(merged_proof "$R" "$W/d5.md" feat "$H")" ""

echo "ROW: M4 tree changes on a clean merge"
R="$W/r6"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO" "TWENTY-EIGHT")
g "$R" checkout -q -b h2 "$BASE"; setline "$R/a.txt" 2 "TWO"; echo c > "$R/c.txt"; g "$R" add -A; g "$R" commit -q -m "rewritten head without the second hunk"
squash_onto_main "$R" h2 "feat: x (#41)"
mk_doc "$W/d6.md" 41 "$H"
mt_out=$(g "$R" merge-tree --write-tree "$SQ" "$H" 2>/dev/null); mt_rc=$?
check "M4 tree changes: fixture merge-tree is clean (rc 0)" "$mt_rc" "0"
if [ "$mt_out" != "$(g "$R" rev-parse "$SQ^{tree}")" ]; then ok "M4 tree changes: merged tree is not S^{tree}"; else bad "M4 tree changes: merged tree is not S^{tree}" "fixture is not a clean tree-changing merge"; fi
check "M4 tree changes on a clean merge: no row" "$(merged_proof "$R" "$W/d6.md" feat "$H")" ""
R="$W/r6c"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO" "TWENTY-EIGHT"); squash_onto_main "$R" feat "feat: x (#41)"
mk_doc "$W/d6c.md" 41 "$H"
check "M4 holds: S is the squash of H itself, one row" "$(merged_proof "$R" "$W/d6c.md" feat "$H")" "${ROW41}${H}"

echo "ROW: merge-tree unavailable"
R="$W/r7"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO"); squash_onto_main "$R" feat "feat: x (#41)"
mk_doc "$W/d7.md" 41 "$H"
check "merge-tree unavailable (rc 129): no row" "$(PATH="$W/bin-oldgit:$PATH" merged_proof "$R" "$W/d7.md" feat "$H")" ""
check "merge-tree unavailable: the same repo proves with a working git" "$(merged_proof "$R" "$W/d7.md" feat "$H")" "${ROW41}${H}"

echo "ROW: revert subject"
R="$W/r8"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO")
g "$R" checkout -q main; echo r > "$R/r.txt"; g "$R" add -A; g "$R" commit -q -m 'Revert "feat: x (#41)" (#42)'
RV=$(g "$R" rev-parse HEAD); g "$R" update-ref refs/remotes/origin/main "$RV"
check "revert subject: no commit for 41" "$(merged_commit_of "$R" 41)" ""
check "revert subject: the revert is the commit for 42" "$(merged_commit_of "$R" 42)" "$RV"
mk_doc "$W/d8.md" 41 "$H"
check "revert subject: no row" "$(merged_proof "$R" "$W/d8.md" feat "$H")" ""

echo "ROW: stale origin"
R="$W/r9"; mk_repo "$R"; H=$(mk_branch "$R" feat "TWO"); squash_onto_main "$R" feat "feat: x (#41)"
g "$R" update-ref refs/remotes/origin/main "$BASE"
mk_doc "$W/d9.md" 41 "$H"
check "stale origin: the squash exists but origin/main never fetched it: no row" "$(merged_proof "$R" "$W/d9.md" feat "$H")" ""

echo "ROW: no_work_proof"
R="$W/r10"; mk_repo "$R"; g "$R" branch nw "$BASE"; TIP=$(g "$R" rev-parse nw)
printf -- '- 10:00 LIVE - go\n' > "$W/d10.md"
check "no_work_proof: zero ahead, no origin ref, no PR in the doc: a 0-row branch file" "$(no_work_proof "$R" "$W/d10.md" nw "$TIP")" \
"# nwo=owner/repo
${HASH} scope=branch nw
${HASH} complete rows=0"
g "$R" update-ref refs/remotes/origin/nw "$TIP"
check "no_work_proof: origin ref present: nothing" "$(no_work_proof "$R" "$W/d10.md" nw "$TIP")" ""
g "$R" update-ref -d refs/remotes/origin/nw
g "$R" checkout -q nw; echo x > "$R/x.txt"; g "$R" add -A; g "$R" commit -q -m ahead
TIP1=$(g "$R" rev-parse HEAD)
check "no_work_proof: one commit ahead: nothing" "$(no_work_proof "$R" "$W/d10.md" nw "$TIP1")" ""
mk_doc "$W/d10b.md" 41 "$TIP"
check "no_work_proof: doc names a PR: nothing" "$(no_work_proof "$R" "$W/d10b.md" nw "$TIP")" ""
printf -- '- 10:40 MERGED 42 abc\n' > "$W/d10c.md"
check "no_work_proof: doc names a PR in a MERGED bullet: nothing" "$(no_work_proof "$R" "$W/d10c.md" nw "$TIP")" ""
printf -- '- 10:40 READY soon\n' > "$W/d10d.md"
check "no_work_proof: doc has a READY bullet with no number: nothing" "$(no_work_proof "$R" "$W/d10d.md" nw "$TIP")" ""

cat > "$W/gh-stub" <<'STUB'
#!/usr/bin/env bash
echo "gh $*" >> "$STUB_LOG"
case "$(cat "$STUB_DIR/mode-$3" 2>/dev/null)" in
    merged) printf '{"state":"MERGED","mergeCommit":{"oid":"%s"},"mergedAt":"2026-12-01T10:00:00Z","headRefOid":"%s"}\n' "$STUB_SHA" "$STUB_HEAD" ;;
    open) printf '{"state":"OPEN","mergeCommit":null,"mergedAt":null,"headRefOid":"%s"}\n' "$STUB_HEAD" ;;
    hang) sleep 60 ;;
    *) exit 1 ;;
esac
STUB
chmod +x "$W/gh-stub"
export STUB_DIR="$W" STUB_LOG="$W/stub-gh.log" CLOSE_FACTS_GH="$W/gh-stub"
SHA1=$(printf 'a%.0s' $(seq 1 40)); HEAD1=$(printf 'b%.0s' $(seq 1 40)); HEAD2=$(printf 'c%.0s' $(seq 1 40))
export STUB_SHA="$SHA1" STUB_HEAD="$HEAD1"

echo "ROW: 11532-pr-merged-commit-gh"
R="$W/r11"; mk_repo "$R"
echo merged > "$W/mode-101"; echo open > "$W/mode-102"; echo fail > "$W/mode-103"; echo hang > "$W/mode-104"
rm -f "$STUB_LOG"
check "pr_merged_commit: merged prints sha, merged-at and head oid" "$(pr_merged_commit "$R" 101)" "$SHA1 2026-12-01T10:00:00Z $HEAD1"
contains "pr_merged_commit asks gh for the merge time and head" "$(cat "$STUB_LOG")" "--json state,mergeCommit,mergedAt,headRefOid"
contains "pr_merged_commit names the repo from origin" "$(cat "$STUB_LOG")" "--repo owner/repo"
out=$(pr_merged_commit "$R" 102); rc=$?
check "pr_merged_commit: an open PR prints nothing, rc 0" "$out:$rc" ":0"
out=$(pr_merged_commit "$R" 103); rc=$?
check "pr_merged_commit: gh failing is rc 1 and prints nothing" "$out:$rc" ":1"
t0=$(date +%s)
out=$(CLOSE_FACTS_GH_TIMEOUT=1 pr_merged_commit "$R" 104); rc=$?
t1=$(date +%s)
check "pr_merged_commit: a hung gh is rc 1 and prints nothing" "$out:$rc" ":1"
if [ $((t1 - t0)) -lt 20 ]; then ok "pr_merged_commit: a hung gh is cut off by the bound"; else bad "pr_merged_commit: a hung gh is cut off by the bound" "took $((t1 - t0))s"; fi
t0=$(date +%s)
out=$(CLOSE_FACTS_NO_TIMEOUT=1 CLOSE_FACTS_GH_TIMEOUT=1 pr_merged_commit "$R" 104); rc=$?
t1=$(date +%s)
check "pr_merged_commit: with no timeout binary a hung gh is still rc 1" "$out:$rc" ":1"
if [ $((t1 - t0)) -lt 20 ]; then ok "pr_merged_commit: with no timeout binary a hung gh is still cut off"; else bad "pr_merged_commit: with no timeout binary a hung gh is still cut off" "took $((t1 - t0))s"; fi
t0=$(date +%s)
out=$(CLOSE_FACTS_NO_TIMEOUT=1 CLOSE_FACTS_GH_TIMEOUT=1s pr_merged_commit "$R" 104); rc=$?
t1=$(date +%s)
check "pr_merged_commit: a 1s bound cuts off a hung gh with no timeout binary" "$out:$rc" ":1"
if [ $((t1 - t0)) -lt 20 ]; then ok "pr_merged_commit: and the suffixed bound is not read as the 30 s default"; else bad "pr_merged_commit: and the suffixed bound is not read as the 30 s default" "took $((t1 - t0))s"; fi
for bad_bound in 1..2 0 0m 0.0s 08m abc; do
    out=$(CLOSE_FACTS_NO_TIMEOUT=1 CLOSE_FACTS_GH_TIMEOUT=$bad_bound pr_merged_commit "$R" 101); rc=$?
    check "pr_merged_commit: a bound of '$bad_bound' falls back to 30 s and a healthy gh still answers" "$out:$rc" "$SHA1 2026-12-01T10:00:00Z $HEAD1:0"
done
t0=$(date +%s)
out=$(CLOSE_FACTS_NO_TIMEOUT=1 CLOSE_FACTS_GH_TIMEOUT=0.5 pr_merged_commit "$R" 104); rc=$?
t1=$(date +%s)
check "pr_merged_commit: a fractional bound (0.5) is kept and cuts off a hung gh" "$out:$rc" ":1"
if [ $((t1 - t0)) -lt 20 ]; then ok "pr_merged_commit: and the fractional bound is not the 30 s default"; else bad "pr_merged_commit: and the fractional bound is not the 30 s default" "took $((t1 - t0))s"; fi
check "pr_merged_commit: with no timeout binary a healthy gh still answers" "$(CLOSE_FACTS_NO_TIMEOUT=1 pr_merged_commit "$R" 101)" "$SHA1 2026-12-01T10:00:00Z $HEAD1"
unset CLOSE_FACTS_GH
export CLOSE_WRAPPED_WORKER_GH="$W/gh-stub"
check "pr_merged_commit: CLOSE_WRAPPED_WORKER_GH is the fallback seam" "$(pr_merged_commit "$R" 101)" "$SHA1 2026-12-01T10:00:00Z $HEAD1"
unset CLOSE_WRAPPED_WORKER_GH
export CLOSE_FACTS_GH="$W/gh-stub"

echo "ROW: 11532-doc-merged-prs"
printf -- '- 10:00 LIVE - go\n- 10:20 READY 101 %s GREEN\n- 10:30 READY 102 %s GREEN\n- 10:40 READY 101 %s GREEN\n' "$HEAD1" "$HEAD2" "$HEAD2" > "$W/dm.md"
check "doc_merged_prs: two READY PRs, one merged: one line, the merged one once" "$(doc_merged_prs "$R" "$W/dm.md")" "101 $SHA1 2026-12-01T10:00:00Z"
cp "$W/dm.md" "$W/dm-RESUME.md"
check "doc_merged_prs: a RESUME doc reads the same" "$(doc_merged_prs "$R" "$W/dm-RESUME.md")" "101 $SHA1 2026-12-01T10:00:00Z"
printf -- '- 10:20 READY 103 %s GREEN\n' "$HEAD1" > "$W/dm-fail.md"
out=$(doc_merged_prs "$R" "$W/dm-fail.md"); rc=$?
check "doc_merged_prs: an unreadable gh is rc 1" "$out:$rc" ":1"
printf -- '- 10:20 READY 102 %s GREEN\n' "$HEAD1" > "$W/dm-open.md"
out=$(doc_merged_prs "$R" "$W/dm-open.md"); rc=$?
check "doc_merged_prs: only an open PR prints nothing, rc 0" "$out:$rc" ":0"
printf -- '- 10:00 LIVE - go\n- 10:40 MERGED 101 abc\n' > "$W/dm-nready.md"
check "doc_merged_prs: a MERGED bullet is not a READY bullet" "$(doc_merged_prs "$R" "$W/dm-nready.md")" ""

echo "ROW: 11532-doc-repo-moved"
AD="$W/adopter"; mk_repo "$AD"; g "$AD" worktree add -q "$AD/.claude/worktrees/wt1" -b wt1 >/dev/null 2>&1
check "setup: the live .claude worktree exists" "$([ -d "$AD/.claude/worktrees/wt1" ] && echo y)" "y"
printf -- '- 10:00 LIVE in %s/.claude/worktrees/wt1\n' "$AD" > "$W/dr1.md"
check "doc_repo: an adopter worktree resolves its own repo" "$(doc_repo "$W/dr1.md")" "$AD"
printf -- '---\nresume_cwd: %s/.claude/worktrees/wt1\n---\n# x\n' "$AD" > "$W/dr2.md"
check "doc_repo: resume_cwd in the front matter resolves" "$(doc_repo "$W/dr2.md")" "$AD"
g "$AD" worktree add -q "$AD/.t3/worktrees/t1" -b t1 >/dev/null 2>&1
check "setup: the live T3 worktree exists" "$([ -d "$AD/.t3/worktrees/t1" ] && echo y)" "y"
printf -- '- 10:00 LIVE in %s/.t3/worktrees/t1\n' "$AD" > "$W/dr3.md"
check "doc_repo: a live T3 worktree resolves" "$(doc_repo "$W/dr3.md")" "$AD"
mkdir -p "$W/handovers/u/bk" "$W/handovers/u/nobk"
printf -- '- 10:00 LIVE in %s/gone/.t3/worktrees/pruned\n' "$W" > "$W/handovers/u/bk/dr4.md"
printf '{"repos":{"bk":{"path":"%s"},"other":{"path":"%s","bucket_name":"nobk"}}}\n' "$AD" "$R" > "$W/registry.json"
check "doc_repo: a pruned T3 worktree resolves through the registry, key as the default bucket name" "$(HANDOVER_REGISTRY="$W/registry.json" doc_repo "$W/handovers/u/bk/dr4.md")" "$AD"
cp "$W/handovers/u/bk/dr4.md" "$W/handovers/u/nobk/dr5.md"
check "doc_repo: the registry's bucket_name wins when set" "$(HANDOVER_REGISTRY="$W/registry.json" doc_repo "$W/handovers/u/nobk/dr5.md")" "$R"
printf '{"repos":{"bk":{"path":"%s/missing"}}}\n' "$W" > "$W/registry-missing.json"
check "doc_repo: a registry path that is no directory is no repo" "$(HANDOVER_REGISTRY="$W/registry-missing.json" doc_repo "$W/handovers/u/bk/dr4.md")" ""
check "doc_repo: none of the above resolves to nothing" "$(HANDOVER_REGISTRY="$W/none.json" doc_repo "$W/handovers/u/bk/dr4.md")" ""
mkdir -p "$W/hroot/u/bk"
cp "$W/handovers/u/bk/dr4.md" "$W/hroot/u/bk/dr7.md"
check "doc_repo: a document under a configured HANDOVER_DIR resolves through the registry" "$(HANDOVER_DIR="$W/hroot" HANDOVER_REGISTRY="$W/registry.json" doc_repo "$W/hroot/u/bk/dr7.md")" "$AD"
check "doc_repo: a document outside HANDOVER_DIR and any handovers dir resolves to nothing" "$(HANDOVER_DIR="$W/hroot" HANDOVER_REGISTRY="$W/registry.json" doc_repo "$W/dr7-outside.md")" ""
printf -- '- 10:00 LIVE in %s/.claude/worktrees/pruned\n' "$AD" > "$W/dr6.md"
check "doc_repo: a pruned .claude worktree keeps the path above it" "$(doc_repo "$W/dr6.md")" "$AD"

echo "ROW: 11532-is-pr-subject"
is_pr_subject "feat: x (#41)" 41; check "is_pr_subject: ends (#41)" "$?" "0"
is_pr_subject "feat: x (#41) more" 41; check "is_pr_subject: not at the end" "$?" "1"
is_pr_subject "feat: x (#141)" 41; check "is_pr_subject: another PR number" "$?" "1"

echo "ROW: 12495-close-target-guard"
GM="$W/guard-mirror"; GL="$W/guard-owed.jsonl"
mkdir -p "$GM"
gticket() { printf -- '---\nkey: "%s"\nstatus: "%s"\n---\n\n## Comments\n%s\n' "$1" "$2" "$3" > "$GM/$1.md"; }
gticket ACME-50 "In Progress" "the target"
gticket ACME-51 "In Progress" "PR #9 merged, partial. deferred -> ACME-50"
gticket ACME-52 "Done" "PR #8 merged. deferred -> ACME-50"
gticket ACME-53 "In Progress" "deferred -> ACME-99"
gticket ACME-54 "In Progress" "deferred -> ACME-500 and ACME-5 untouched"
gticket ACME-60 "In Progress" "no deferrals point here"
gticket ACME-55 "In Progress" "Remaining: ask one: deferred → ACME-50; ask two: deferred → ACME-99; ask three: deferred → ACME-98"
gticket ACME-56 "In Progress" "Remaining: ask one: deferred → ACME-99; ask two: deferred → ACME-50; ask three: deferred → ACME-98"
{
    printf '%s\n' '{"op":"add","id":"o1","epoch":1,"chief":"Z","kind":"proof","text":"live proof","key":"ACME-50"}'
    printf '%s\n' '{"op":"add","id":"o2","epoch":1,"chief":"Z","kind":"step","text":"proof step","key":"ACME-50","actor":"proof","action":"next-step"}'
    printf '%s\n' '{"op":"add","id":"o3","epoch":1,"chief":"Z","kind":"proof","text":"settled proof","key":"ACME-50"}'
    printf '%s\n' '{"op":"close","ref":"o3","epoch":2,"chief":"Z","key":"ACME-50"}'
    printf '%s\n' '{"op":"add","id":"o4","epoch":1,"chief":"Z","kind":"step","text":"a chief step","key":"ACME-50","actor":"chief","action":"next-step"}'
    printf '%s\n' '{"op":"add","id":"o5","epoch":1,"chief":"Z","kind":"proof","text":"other ticket","key":"ACME-61"}'
} > "$GL"
out="$(close_target_guard ACME-50 "wont do" "$GL" "$GM")"; rc=$?
check "close_target_guard: a wont-do close of a deferral target is refused (1)" "$rc" "1"
contains "close_target_guard: names the open proof row" "$out" "LOST-DEFERRAL o1 -> ACME-50 (wont do)"
contains "close_target_guard: names the open proof step" "$out" "LOST-DEFERRAL o2 -> ACME-50 (wont do)"
contains "close_target_guard: names the open partial-merge ticket that defers to it" "$out" "LOST-DEFERRAL ACME-51 -> ACME-50 (wont do)"
contains "close_target_guard: names a ticket whose joined remainder hands this key first" "$out" "LOST-DEFERRAL ACME-55 -> ACME-50 (wont do)"
contains "close_target_guard: names a ticket whose joined remainder hands this key in the middle" "$out" "LOST-DEFERRAL ACME-56 -> ACME-50 (wont do)"
check "close_target_guard: nothing else is named (no closed row, no chief step, no Done source, no other key)" "$(printf '%s\n' "$out" | grep -c LOST-DEFERRAL)" "5"
out="$(close_target_guard ACME-50 Closed "$GL" "$GM")"; rc=$?
check "close_target_guard: a Closed close is refused too" "$rc" "1"
out="$(close_target_guard ACME-50 "wont fix" "$GL" "$GM")"; rc=$?
check "close_target_guard: a wont fix close is refused too" "$rc" "1"
out="$(close_target_guard ACME-50 Done "$GL" "$GM")"; rc=$?
check "close_target_guard (control): a Done close is allowed" "$rc" "0"
check "close_target_guard (control): a Done close prints nothing" "$out" ""
out="$(close_target_guard ACME-60 "wont do" "$GL" "$GM")"; rc=$?
check "close_target_guard (control): a wont-do close with nothing pointing at it is allowed" "$rc" "0"
check "close_target_guard (control): and prints nothing" "$out" ""
out="$(close_target_guard ACME-5 "wont do" "$GL" "$GM")"; rc=$?
check "close_target_guard (control): a longer key that starts with the target is not a deferral to it" "$rc" "0"
out="$(close_target_guard ACME-50 "wont do" "$GL" "$GM" --rehome-to ACME-70)"; rc=$?
check "close_target_guard (control): --rehome-to allows the close" "$rc" "0"
contains "close_target_guard: --rehome-to still surfaces the deferral and names where it went" "$out" "LOST-DEFERRAL ACME-51 -> ACME-50 (wont do) rehomed to ACME-70"
out="$(close_target_guard ACME-50 "wont do" "$GL" "$GM" --operator-waive "scope dropped by the operator")"; rc=$?
check "close_target_guard (control): --operator-waive allows the close" "$rc" "0"
contains "close_target_guard: --operator-waive still surfaces the deferral and the reason" "$out" "waived: scope dropped by the operator"
close_target_guard ACME-50 "wont do" "$GL" "$GM" --rehome-to ACME-50 >/dev/null 2>&1; rc=$?
check "close_target_guard: --rehome-to the ticket itself is refused (2)" "$rc" "2"
close_target_guard ACME-50 "wont do" "$GL" "$GM" --rehome-to acme-50 >/dev/null 2>&1; rc=$?
check "close_target_guard: --rehome-to the ticket itself in another case is refused (2)" "$rc" "2"
close_target_guard ACME-50 "wont do" "$GL" "$GM" --rehome-to ACME-70 --operator-waive "both" >/dev/null 2>&1; rc=$?
check "close_target_guard: --rehome-to and --operator-waive together are refused (2)" "$rc" "2"
close_target_guard ACME-50 "wont do" "$GL" "$GM" --rehome-to "not a key" >/dev/null 2>&1; rc=$?
check "close_target_guard: --rehome-to a non-key is refused (2)" "$rc" "2"
close_target_guard ACME-50 "wont do" "$GL" "$GM" --operator-waive "" >/dev/null 2>&1; rc=$?
check "close_target_guard: an empty --operator-waive reason is refused (2)" "$rc" "2"
close_target_guard ACME-50 "wont do" "$W/absent.jsonl" "$GM" >/dev/null 2>&1; rc=$?
check "close_target_guard: a missing ledger still finds the ticket deferrals (1)" "$rc" "1"
printf '%s\n' '{"op":"add","id":"o1"' 'not json' > "$W/corrupt-owed.jsonl"
out="$(close_target_guard ACME-60 "wont do" "$W/corrupt-owed.jsonl" "$GM")"; rc=$?
check "close_target_guard: an unreadable ledger refuses the close (1)" "$rc" "1"
contains "close_target_guard: and says the ledger is unreadable" "$out" "the owed ledger is unreadable"
out="$(close_target_guard ACME-60 "wont do" "$W/corrupt-owed.jsonl" "$GM" --operator-waive "ledger repaired by hand")"; rc=$?
check "close_target_guard (control): an unreadable ledger is waivable" "$rc" "0"
close_target_guard ACME-50 "wont do" "$GL" "$W/absent-mirror" >/dev/null 2>&1; rc=$?
check "close_target_guard: a missing mirror still finds the open proof rows (1)" "$rc" "1"
GMB="$W/guard-mirror-bad"
mkdir -p "$GMB"
printf -- '---\nkey: "ACME-91"\nstatus: "In Progress"\n---\n\nnothing here\n' > "$GMB/ACME-91.md"
chmod 000 "$GMB/ACME-91.md"
if [ -r "$GMB/ACME-91.md" ]; then
    ok "close_target_guard: an unreadable mirror file is not testable as this user (skipped)"
else
    out="$(close_target_guard ACME-60 "wont do" "$W/absent.jsonl" "$GMB")"; rc=$?
    check "close_target_guard: a mirror scan that failed refuses the close (1)" "$rc" "1"
    contains "close_target_guard: and says the mirror scan failed" "$out" "the mirror scan failed"
    out="$(close_target_guard ACME-60 "wont do" "$W/absent.jsonl" "$GMB" --operator-waive "mirror repaired by hand")"; rc=$?
    check "close_target_guard (control): a failed mirror scan is waivable" "$rc" "0"
fi
chmod 600 "$GMB/ACME-91.md"
GM2="$W/guard-mirror-joined"
mkdir -p "$GM2"
printf -- '---\nkey: "ACME-81"\nstatus: "In Progress"\n---\n\n## Comments\nRemaining: one: deferred → ACME-50; two: deferred → ACME-500; three: deferred -> ACME-9\n' > "$GM2/ACME-81.md"
printf -- '---\nkey: "ACME-82"\nstatus: "In Progress"\n---\n\n## Comments\nRemaining: one: deferred → ACME-50; two: deferred → ACME-5; three: deferred -> ACME-9\n' > "$GM2/ACME-82.md"
out="$(close_target_guard ACME-5 "wont do" "$W/absent.jsonl" "$GM2")"; rc=$?
check "close_target_guard: a joined line hands ACME-5 only where ACME-5 is the whole key (1)" "$rc" "1"
check "close_target_guard: ACME-50 and ACME-500 in a joined line are not a deferral to ACME-5" "$out" "LOST-DEFERRAL ACME-82 -> ACME-5 (wont do)"
out="$(close_target_guard ACME-500 "wont do" "$W/absent.jsonl" "$GM2")"; rc=$?
check "close_target_guard: a joined line hands ACME-500 in the middle (1)" "$rc" "1"
check "close_target_guard: and names only the ticket that hands it" "$out" "LOST-DEFERRAL ACME-81 -> ACME-500 (wont do)"

echo
echo "test-close-facts: $pass passed, $fails failed"
[ "$fails" -eq 0 ]
