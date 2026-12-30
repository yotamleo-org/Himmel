#!/usr/bin/env bash
# evidence: review-round.sh promote starts git the same number of times for a ledger naming 3000 commits as for one naming 3, and says whether 186537 rows are done within 5 seconds
# verify: fix
# mutate: scripts/cr/review-round.sh::  return HEX_NAME.test(h) ? commitOf(h) : "";
# not-shown: the real review ledger of the operator's station (https://github.com/yotamleo-org/Himmel); a made-up ledger of the same row count stands in for it
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
src="$(pwd)"
[ -f scripts/cr/review-round.sh ] || fail "no review-round.sh at this ref"
w="$(mktemp -d "${TMPDIR:?}/ev-13744.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$w"' EXIT
export GIT_AUTHOR_NAME=p GIT_AUTHOR_EMAIL=p GIT_COMMITTER_NAME=p GIT_COMMITTER_EMAIL=p
export GIT_AUTHOR_DATE='@1000000000 +0000' GIT_COMMITTER_DATE='@1000000000 +0000'
repo="$w/repo"
mkdir -p "$repo" "$w/shim" || fail "fixture folders"
git -C "$repo" -c init.defaultBranch=proof init -q || fail "no scratch repository"
git -C "$repo" config commit.gpgsign false || fail "no scratch config"
git -C "$repo" commit -q --allow-empty -m base || fail "no base commit"
tree="$(git -C "$repo" rev-parse 'HEAD^{tree}')"
base="$(git -C "$repo" rev-parse HEAD)"
git -C "$repo" commit -q --allow-empty -m head || fail "no head commit"
head="$(git -C "$repo" rev-parse HEAD)"
: > "$w/commits"
for ((i = 0; i < 3000; i++)); do
    git -C "$repo" commit-tree "$tree" -p "$base" -m "c$i" >> "$w/commits" || fail "no fixture commit"
done
printf '#!/usr/bin/env bash\necho x >> "%s"\nexec "%s" "$@"\n' "$w/starts" "$(command -v git)" > "$w/shim/git"
chmod +x "$w/shim/git"

ledger() {
    COMMITS="$w/commits" N="$1" HEAD_SHA="$head" node -e '
const fs = require("fs");
const commits = fs.readFileSync(process.env.COMMITS, "utf8").split("\n").filter(Boolean).slice(0, Number(process.env.N));
const out = [JSON.stringify({kind: "avail", branch: "proof", head: process.env.HEAD_SHA.slice(0, 12), model: "stub", status: "ok"})];
for (let i = 0; i < 3; i++) out.push(JSON.stringify({kind: "finding", branch: "proof", head: commits[i], finding_id: "open-" + i, severity: "imp", file: "f", verdict: "agreed", fingerprint: "p" + i}));
while (out.length < 186537) out.push(JSON.stringify({kind: "avail", branch: "o", head: commits[out.length % commits.length].slice(0, 8)}));
process.stdout.write(out.join("\n") + "\n");
' > "$repo/.git/cr-critic-scores.jsonl" || fail "no made-up ledger"
    [ "$(($(wc -l < "$repo/.git/cr-critic-scores.jsonl")))" -eq 186537 ] || fail "the made-up ledger was not written whole"
}
promote() {
    ledger "$1"
    : > "$w/starts"
    t0=$(date +%s)
    out="$(cd "$repo" && PATH="$w/shim:$PATH" bash "$src/scripts/cr/review-round.sh" promote --branch proof --head "$head" 2>&1)"
    rc=$?
    took="within 5 s"
    [ $(($(date +%s) - t0)) -le 5 ] || took="in more than 5 s"
    starts=$(($(wc -l < "$w/starts")))
    echo "$1 commits, 186537 rows: exit $rc, $starts git starts, done $took"
    printf '%s\n' "$out" | tail -n 1
    [ "$rc" -eq 3 ] || fail "promote did not refuse the three open findings"
    case "$out" in *"3 still-open"*) ;; *) fail "the three open findings are not reported" ;; esac
}
promote 3
few=$starts
[ "$few" -gt 0 ] || fail "the counting git never ran"
promote 3000
[ "$starts" -eq "$few" ] || fail "git starts grew with the commits: $few for 3, $starts for 3000"
echo "EVIDENCE-CLAIM holds"
