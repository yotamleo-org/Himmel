#!/usr/bin/env bash
# evidence: the merge check counts the lines of the review record by the rule the other reader already uses.
# verify: fix
# mutate: scripts/lib/review-merge-gate.sh::counted = require(e.RG_AMEND).filterLines(lines)
# not-shown: the other reader itself, which this change leaves as it was (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
src="$PWD/scripts"
work=$(mktemp -d "${TMPDIR:?}/ev-13988.XXXXXX") || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$work"' EXIT
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export HOME="$work/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
r="$work/repo"
mkdir -p "$HOME/.config/himmel" "$r" || fail "no fixture folders"
printf '%064d\n' 1 > "$HOME/.config/himmel/go-hmac.key" || fail "no signing file"
g() { git -c user.name=t -c user.email=t@t -C "$r" "$@"; }
{ g init -q && g commit -q --allow-empty -m seed; } || fail "cannot seed the fixture"
head=$(g rev-parse HEAD) || fail "no head"

note() { printf '{"kind":"amend","target_head":"%s","finding_id":"%s","set":{"verdict":"disproved"}}' "$head" "$1"; }
signed=$(note codex-9 | node -e 'const a=require(process.argv[1]);process.stdout.write(JSON.stringify(a.sign(JSON.parse(require("fs").readFileSync(0,"utf8")))))' "$src/cr/ledger-amend-auth.js") || fail "cannot sign the first note"
{
    printf '{"kind":"avail","head":"%s","model":"codex","status":"ok"}\n' "$head"
    printf '{"kind":"finding","head":"%s","model":"codex","finding_id":"codex-1","severity":"imp","verdict":""}\n' "$head"
    printf '%s\n' "$signed"
    note codex-1
    echo
} > "$r/.git/cr-critic-scores.jsonl" || fail "no record"

. "$src/lib/review-merge-gate.sh" || fail "cannot load the merge gate"
out=$(cd "$r" && _crg_critic_states "$head" codex)
echo "-- the merge check reads the record"
printf '%s\n' "${out:-(nothing)}" | tr '\t' ' ' | sed 's/^/   /'
if [ "$out" != "$(printf 'codex\tfindings-open\tcodex-1')" ]; then
    [[ $out != "$(printf 'codex\tpass')"* ]] || fail "the merge check counts by another rule"
    fail "the merge check gave no usable answer"
fi
echo "EVIDENCE-CLAIM holds"
