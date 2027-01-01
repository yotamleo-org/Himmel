#!/usr/bin/env bash
# evidence: A panel run on a docs branch counts a review round, so after three rounds a fourth is refused and the panel is not run.
# verify: fix
# mutate: scripts/cr/docs-audit-panel.sh::review_round="$(bash "$round_script" start
set -uo pipefail
# not-shown: a real critic, real GitHub answers to the default-branch, compare and check-runs calls (https://docs.github.com/en/rest/commits/commits#compare-two-commits), the fourth rounds that do run (a delta round on a finding at the reviewed head, the CI-red unlock, a signed grant), a given-back or carried round, what a later increment holds, a judge GO past the cap, and the way out after exit 10.

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$PWD/scripts"
[ -f "$src/cr/docs-audit-panel.sh" ] || fail "no docs panel script at this ref"

d="$(mktemp -d "${TMPDIR:?}/ev-12065.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: private fixture dir
trap 'rm -rf "$d"' EXIT
fx="$d/fx"
mkdir -p "$fx/scripts/cr" "$fx/scripts/lib" "$fx/scripts/guardrails" "$d/bin" "$d/home"
find "$src/cr" -maxdepth 1 -type f ! -name 'test-*' ! -name critic-panel.sh -exec cp {} "$fx/scripts/cr/" \;
find "$src/lib" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$fx/scripts/lib/" \;
mkdir -p "$fx/scripts/handover" && find "$src/handover" -maxdepth 1 -type f ! -name 'test-*' -exec cp {} "$fx/scripts/handover/" \;
cp "$src/guardrails/lib.sh" "$fx/scripts/guardrails/lib.sh"
cp "$src/chokepoints.json" "$fx/scripts/chokepoints.json"
git -C "$fx" -c init.defaultBranch=main init -q --separate-git-dir="$d/fx.git" || { echo "setup: fixture repo"; exit 2; }

cat > "$fx/scripts/cr/critic-panel.sh" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
b="" h="" prev=""
for a in "$@"; do
    case "$prev" in --branch) b="$a" ;; --head) h="$a" ;; esac
    prev="$a"
done
echo run >> "$PANEL_CALLS"
CR_LEDGER="$(git rev-parse --git-common-dir)/cr-critic-scores.jsonl" bash "$(dirname "$0")/ledger-append.sh" avail --branch "$b" --head "$h" --model codex --status ok >/dev/null 2>&1
echo "panel-availability: codex ok" >&2
EOF
cat > "$d/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "${2:-}" in
    'repos/{owner}/{repo}') echo main ;;
    'repos/{owner}/{repo}/compare/'*) echo ahead ;;
    *) exit 1 ;;
esac
EOF
chmod +x "$d/bin/gh"

export HOME="$d/home" PATH="$d/bin:$PATH" PANEL_CALLS="$d/calls" GIT_CONFIG_NOSYSTEM=1 HIMMEL_POLICY_FOLLOWS_HOME=1
export HIMMEL_SECRETS_KEYRING=off
unset HIMMEL_REPO CR_LEDGER CR_PROFILE CR_REQUIRE_CROSS_MODEL GH_TOKEN GITHUB_TOKEN
: > "$PANEL_CALLS"

w="$d/work"
{ git init -q -b main "$w" && cd "$w"; } || { echo "setup: work repo"; exit 2; }
git config user.email fixture
git config user.name fixture
git config commit.gpgsign false
commit() { echo "$1" > "$1.md" && git add "$1.md" && git commit -q -m "$1"; }
commit base
git init -q --bare "$d/origin.git"
git remote add origin "$d/origin.git"
git push -q origin main || { echo "setup: push"; exit 2; }
git checkout -q -b docs/demo

for n in one two three four; do
    commit "$n" || { echo "setup: commit $n"; exit 2; }
    bash "$fx/scripts/cr/docs-audit-panel.sh" --head "$(git rev-parse HEAD)" --branch docs/demo >"$d/out" 2>"$d/err"
    rc=$?
    round="$(cat .git/cr-review-rounds/docs/demo.round 2>/dev/null || echo 0)"
    runs="$(wc -l < "$PANEL_CALLS" | tr -d ' ')"
    echo "run $n: exit $rc, counted rounds $round, panel runs $runs"
    case "$n" in
        one) [ "$rc|$round" = "0|1" ] || fail "one panel run did not count one round" ;;
        four)
            grep 'refused another round' "$d/err"
            grep -q 'new product work after three rounds' "$d/err" || fail "the fourth run was not refused by the round cap"
            [ "$rc|$round|$runs" = "8|3|3" ] || fail "the fourth round was not refused" ;;
    esac
done
echo "EVIDENCE-CLAIM holds"
