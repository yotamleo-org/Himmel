#!/usr/bin/env bash
# evidence: The re-read report counts a call that stands in two session files once, for the file made first, gives a T3 thread a role and gives helpers rows of their own (https://github.com/yotamleo-org/Himmel).
# verify: fix
# mutate: scripts/usage/reread-report.sh::if (!key.startsWith("o:")) id = key;
# not-shown: real session records, and a copy made by a real T3 continuation: the files here are made up
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
. scripts/lib/prim.sh || fail "no prim.sh"
work="$(HIMMEL_TMP_ROOT="${TMPDIR:?}" tmpdir)" || fail "no scratch dir"
trap 'rm -rf "$work"' EXIT
dir="$work/projects/slug"
mkdir -p "$dir/0002/subagents" || fail "no fixture folder"

call() {
    printf '{"type":"assistant","sessionId":"%s","timestamp":"2026-11-04T10:%s:00.000Z","requestId":"req_%s","message":{"id":"%s","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":1000,"cache_creation_input_tokens":0}}}\n' "$1" "$2" "$3" "$3"
}

{ printf '{"type":"custom-title","customTitle":"E16 T7 worker: report","sessionId":"0002"}\n'; call 0002 00 h1; call 0002 10 h2; } > "$dir/0002.jsonl"
sleep 0.1
{ call 0001 00 h1; call 0001 10 h2; call 0001 20 k1; } > "$dir/0001.jsonl"
call 0002 30 s1 > "$dir/0002/subagents/agent-1.jsonl"

out="$(TZ=UTC bash "$repo/scripts/usage/reread-report.sh" --projects "$work/projects" --day 2026-11-04 --json)" || fail "the report did not run"
read_field() { printf '%s' "$out" | node -e 'const r = JSON.parse(require("fs").readFileSync(0, "utf8")); console.log(new Function("r", "return " + process.argv[1])(r))' "$1"; }

echo "1. two calls stand in the file made first and again in a copy, which adds one call of its own; one helper call"
turns="$(read_field 'r.totals.turns')"
left="$(read_field 'r.totals.copies_left_out')"
split="$(read_field 'r.rows.map((x) => x.session + "/" + x.role + "=" + x.turns).sort().join(" ")')"
echo "   calls counted $turns, copies left out $left"
echo "   calls by session and role: $split"
[ "$turns" = 4 ] && [ "$left" = 2 ] || fail "a copied call is counted again"
[ "$split" = "0001/unknown=1 0002/helper=1 0002/worker=2" ] || fail "a call or a role is in the wrong row"
echo "EVIDENCE-CLAIM holds"
