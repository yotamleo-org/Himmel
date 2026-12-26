#!/usr/bin/env bash
# evidence: a resumed prose-ablation folder judges again a score another judge model gave, and still reuses a score from the same model
# verify: fix
# mutate: scripts/eval/prose-ablation/measure/judge.py::stored = json.load(open(res_path))
# not-shown: a real judge model, which a stand-in replaces here (https://github.com/yotamleo-org/Himmel)
set -uo pipefail
umask 077

src=$PWD
judge="$src/scripts/eval/prose-ablation/measure/judge.py"
[ -f "$judge" ] || { echo "EVIDENCE-CLAIM fails: no judge.py at this commit"; exit 1; }
work=$(mktemp -d "${TMPDIR:?}/ev-13951.XXXXXX") || exit 2 # prim-ok: a made-up runs folder and stand-in model in the recorder sandbox
trap 'rm -rf "$work"' EXIT
export HOME="$work/home"
mkdir -p "$HOME" "$work/bin" || exit 2
printf '%s\n' '#!/bin/sh' 'cat >/dev/null' "echo '{\"result\":\"SCORE: 4\"}'" >"$work/bin/claude" || exit 2
chmod 755 "$work/bin/claude" || exit 2

resumed() {
    local d="$work/$1"
    mkdir -p "$d/runs/t1/A/1/grade" "$d/out/blind" || return 1
    echo '+x' >"$d/runs/t1/A/1/grade/diff.patch" || return 1
    echo '+x' >"$d/out/blind/d00000001.diff" || return 1
    echo '{"d00000001": "t1/A/1"}' >"$d/out/blind-key.json" || return 1
    printf '{"id":"d00000001","pass":1,"score":0,"model":"%s"}\n' "$1" >"$d/out/blind/d00000001.pass1.json" || return 1
    (cd "$d" && HIMMEL_BILLED_OK=1 PATH="$work/bin:$PATH" python3 -I "$judge" runs out --model model-now --passes 1) >"$d/log" 2>&1 || { tail -n 3 "$d/log"; return 1; }
    tr -d ' \n' <"$d/out/judge-scores.json"
}

other=$(resumed model-before) || { echo "EVIDENCE-CLAIM fails: the judge did not finish on a folder scored by another model"; exit 1; }
same=$(resumed model-now) || { echo "EVIDENCE-CLAIM fails: the judge did not finish on a folder scored by the same model"; exit 1; }
echo "stored by another model: $other"
echo "stored by the same model: $same"
[ "$other" = '{"d00000001":[4]}' ] || { echo "EVIDENCE-CLAIM fails: a score from another model was reused"; exit 1; }
[ "$same" = '{"d00000001":[0]}' ] || { echo "EVIDENCE-CLAIM fails: a score from the same model was not reused"; exit 1; }
echo "EVIDENCE-CLAIM holds"
