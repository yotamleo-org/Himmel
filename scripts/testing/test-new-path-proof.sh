#!/usr/bin/env bash
set -uo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
. "$root/scripts/lib/prim.sh" || exit 2
t=$(tmpdir) || exit 2
trap 'rm -rf "$t"' EXIT
t=$(cd "$t" && pwd -P)
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR HIMMEL_REPO CR_LEDGER CR_ANCHOR_HANDED_OFF CRITICS_JSON CRITICS_BASE_JSON
g() { git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
mkdir "$t/main" && (cd "$root" && git ls-files -z | grep -zv '^scripts/testing/test-new-path-proof\.sh$' | xargs -0 cp -P --parents -t "$t/main") || exit 2
cd "$t/main" && git init -q -b main || exit 2
rows="
cr-scores.sh none none
cr-tune.sh none none
coderabbit-count.mjs none none
standards-cadence.sh none none
known-findings.sh none trust
known-findings.json none trust
critics.json blast trust
perspectives/evidence-claim.md none trust
perspectives/outside-security.md none trust
install-cr-gate.sh none trust
set-impl-family.sh blast trust
blast-scope.cjs none trust
critic-pair.cjs blast trust
single-family.sh none trust
claude-floor.mjs none trust
perspectives/not-moved.md none none
"
places="handover" made=1 bad=0 n=0
mkdir -p scripts/handover/perspectives
[ -e scripts/handover/critics.json ] || cp scripts/cr/critics.json scripts/handover/critics.json || exit 2
while read -r f _; do
    [ -n "$f" ] || continue
    for p in $places; do [ -e "scripts/$p/$f" ] || [ "$made" != 1 ] || echo made-up > "scripts/$p/$f"; done
done <<< "$rows"
git add -f -A && g commit -qm main && git remote add origin "$t/origin" && git clone -q --bare . "$t/origin" && git fetch -q origin && git worktree add -q -b work "$t/wt" main || exit 2
base=$(git rev-parse main)
ledger="$t/main/.git/cr-critic-scores.jsonl"
say() { if [ "$2" = "$3" ]; then echo "PASS $1: $3"; else echo "FAIL $1: want [$2] got [$3]"; bad=1; fi; }
while read -r f blast trust; do
    [ -n "$f" ] || continue
    for p in $places; do
        path="scripts/$p/$f"
        if [ ! -e "$t/main/$path" ]; then
            if [ "$made" = 1 ]; then echo "FAIL $path is not there"; bad=1; fi
            continue
        fi
        n=$((n + 1))
        cd "$t/wt" && git checkout -q -B work main || exit 2
        printf '\n' >> "$path"
        g commit -qm change -- "$path" || exit 2
        head=$(git rev-parse HEAD)
        rm -f "$ledger"
        out=$(HIMMEL_REPO="$t/main" bash "$t/main/scripts/cr/pr-check-step0.sh" 2> "$t/err") || { echo "FAIL $path: step 0"; tail -n 5 "$t/err"; bad=1; }
        if [ "$f" = perspectives/not-moved.md ] && [ "$p" = handover ]; then w_files="" w_del=no w_rows=0; else w_files=$path w_del=yes w_rows=1; fi
        say "$path compared" "$w_files" "$(sed -n 's/^pr-check-context: cr_diff_files=//p' <<< "$out")"
        say "$path delegated" "$w_del" "$(sed -n 's/^pr-check-context: delegated=//p' <<< "$out")"
        rows_seen=0
        [ ! -f "$ledger" ] || rows_seen=$(grep -c '"kind":"delegation"' "$ledger")
        say "$path delegation rows" "$w_rows" "$rows_seen"
        want="single base=$base"
        [ "$blast" != blast ] || want="pair blast base=$base $path"
        say "$path pair" "$want" "$(bash "$t/main/scripts/lib/pair-scope.sh" --root "$t/wt" --branch work --head "$head" --default main)"
        want=none
        [ "$trust" != trust ] || want="hit $path"
        say "$path trust" "$want" "$(. "$t/main/scripts/lib/go-gate.sh" && trust_path_check "local:$t/main/.git" br-work "$head" main "$t/main")"
    done
done <<< "$rows"
echo "$n places, bad=$bad"
[ "$n" -gt 0 ] || exit 1
exit "$bad"
