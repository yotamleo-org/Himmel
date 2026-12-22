#!/usr/bin/env bash
# evidence: gen-judge-brief.py briefs a judge on an unpushed head that is the local tip of the PR's branch on top of its live head, marked unpublished, and still refuses a local tip that does not descend from the live head.
# verify: fix
# mutate: scripts/handover/chief-kit/gen-judge-brief.py::return live is None or (live != head and git('merge-base', '--is-ancestor', live, head).returncode == 0)
set -uo pipefail
# not-shown: a real PR on GitHub (https://cli.github.com/manual/gh_pr_view) and a judge reading the brief; a gh stub answers the live head

cd "${EVIDENCE_REPO:-.}" || exit 2
tree="$(pwd -P)"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
. scripts/lib/prim.sh || exit 2
w=$(tmpdir) || exit 2
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/home" "$w/handovers" "$w/repo" "$w/jira" || exit 2
printf 'console.log("");\n' > "$w/jira/index.js"
cat > "$w/gh" <<'GH'
#!/usr/bin/env bash
[ "$1 $2 $6 $7" = "pr view --jq .headRefOid" ] && [ -f "$GH_STUB_DIR/pr-$3" ] && { cut -d' ' -f1 "$GH_STUB_DIR/pr-$3"; exit 0; }
[ "$1 $2" = "pr view" ] && [ -f "$GH_STUB_DIR/pr-$3" ] && { cat "$GH_STUB_DIR/pr-$3"; exit 0; }
exit 1
GH
chmod +x "$w/gh"

g() { git -C "$w/repo" -c user.email=e@e -c user.name=e -c commit.gpgsign=false "$@"; }
g init -q -b main && printf 'a\n' > "$w/repo/a.txt" && g add a.txt && g commit -qm live \
    && g update-ref refs/remotes/origin/main HEAD || exit 2
live="$(g rev-parse HEAD)"
g checkout -qb fix/x && printf 'b\n' >> "$w/repo/a.txt" && g commit -qam local || exit 2
tip="$(g rev-parse HEAD)"
side="$(g commit-tree -p "$live" -m side "$live^{tree}")" || exit 2
g branch -q fix/side "$side" || exit 2
printf '%s fix/x false\n' "$live" > "$w/pr-77"
printf '%s fix/side false\n' "$tip" > "$w/pr-78"

spec() {
    printf '{"qid": "%s", "ticket": "ACME-1", "pr": %s, "head": "%s", "question": "Does the change hold?", "reason": "Disputed review finding at the unpushed tip.", "prior": "ACME-0 (fixture). Source: none.", "tier": {"category": "unverified-finding", "reason": "a finding the chief could not verify"}}\n' "$1" "$2" "$3" > "$w/$1.json"
}
brief() {
    (cd "$w/repo" && env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_RELAY HOME="$w/home" \
        HANDOVER_DIR="$w/handovers" USER_SLUG=u HIMMEL_CEILINGS_LEDGER="$w/no-ledger.tsv" BRIEF_LINT_JIRA_CLI="$w/jira/index.js" \
        GEN_JUDGE_BRIEF_GH="$w/gh" GH_STUB_DIR="$w" GEN_JUDGE_BRIEF_INTERACTION=off UNGUARDED_LAUNCH_OK=1 \
        python3 "$tree/scripts/handover/chief-kit/gen-judge-brief.py" "$w/$1.json" --chief HIMMEL-nextleg-2026-12-22A-x-chief \
        --dispatch-json --no-persist) >"$w/$1.out" 2>"$w/$1.err"
}

spec j77a 77 "$tip"; brief j77a; rc_ok=$?
spec j78a 78 "$side"; brief j78a; rc_side=$?
printf 'unpushed local tip on top of the live head: rc=%s\n' "$rc_ok"
sed -n 's/^gen-judge-brief: \(unpublished\|head\)/\1/p' "$w/j77a.err" | sed "s/$tip/<tip>/g; s/$live/<live>/g"
printf 'local tip that does not descend from the live head: rc=%s\n' "$rc_side"
grep -o 'is not the live head of PR 78' "$w/j78a.err"
if [ "$rc_ok" = 0 ] && grep -q 'UNPUBLISHED head' "$w/j77a.out" && [ "$rc_side" = 1 ] && [ ! -s "$w/j78a.out" ] \
    && grep -q 'is not the live head of PR 78' "$w/j78a.err"; then
    echo 'EVIDENCE-CLAIM holds'
else
    sed -n '1,5s/^/local tip: /p' "$w/j77a.err"
    sed -n '1,5s/^/non-descendant: /p' "$w/j78a.err"
    echo 'EVIDENCE-CLAIM fails: the generator refused the unpushed local tip or briefed a non-descendant'
    exit 1
fi
