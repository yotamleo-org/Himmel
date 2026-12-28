#!/usr/bin/env bash
# evidence: --billed on one command line opens the billed gate of the profile context probe, the routing eval and the three prose-ablation runners, and without it or HIMMEL_BILLED_OK=1 each refuses, names both and starts no model.
# verify: fix
# mutate: scripts/eval/prose-ablation/measure/judge.py::billed = "--billed" in sys.argv
# not-shown: a real, billed claude -p call (https://code.claude.com/docs/en/headless), a sign-in or a provider; the probe, run_rep.sh and judge.py are followed to a stubbed model, the routing eval and run_one.py only to their next check
set -u
unset HIMMEL_BILLED_OK

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
abl="$repo/scripts/eval/prose-ablation/measure"
d="$(mktemp -d "${TMPDIR:?}/13465.XXXXXX")" || fail "no scratch" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$d"' EXIT

mkdir -p "$d/bin" "$d/home" "$d/copy/scripts/hooks" "$d/runs/t1/A/1/grade" || fail "no scratch dirs"
printf '#!/bin/sh\necho called >> "%s/calls"\necho '\''{"result":"SCORE: 3","is_error":false}'\''\n' "$d" > "$d/bin/claude" || fail "no model stand-in"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor a; do shift; [ "$a" = --reflink=auto ] || set -- "$@" "$a"; done\nexec /bin/cp "$@"\n' > "$d/bin/cp" || fail "no cp stand-in"
chmod +x "$d/bin/claude" "$d/bin/cp" || fail "stand-ins are not executable"
export PATH="$d/bin:$PATH" HOME="$d/home"
[ "$(command -v claude)" = "$d/bin/claude" ] || fail "the model stand-in is not the claude on PATH"
cp -R "$repo/scripts/lanes" "$repo/scripts/lib" "$repo/scripts/models" "$d/copy/scripts/" || fail "cannot copy the probe"
mkdir -p "$d/copy/scripts/guardrails" || fail "cannot create the router folder"
cp "$repo/scripts/guardrails/egress-matrix-eval.mjs" "$repo/scripts/guardrails/egress-matrix.json" "$d/copy/scripts/guardrails/" || fail "cannot copy the router policy"
export HIMMEL_ROUTE_LEDGER="$d/route-ledger.jsonl" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$d/home/lane-policy.json"
cp "$repo/scripts/hooks/run-hook-with-bash.js" "$repo/scripts/hooks/hook-integrity.js" "$d/copy/scripts/hooks/" || fail "cannot copy the probe's launcher"
printf 'echo PROCEED\n' > "$d/copy/scripts/lib/usage-preflight.sh"
printf '+x\n' > "$d/runs/t1/A/1/grade/diff.patch"
tree="$d/trees/arm/t1/A"
{ mkdir -p "$tree/.claude" && printf '{}\n' > "$tree/.claude/settings.json"; } || fail "no arm tree"
for p in lean-skills himmel-ops handover pstack qmd graphify himmel-guard; do mkdir -p "$tree/marketplace/plugins/$p" || fail "no arm plugin"; done

calls() { if [ -f "$d/calls" ]; then wc -l < "$d/calls" | tr -d ' '; else echo 0; fi; }

probe=(node "$d/copy/scripts/lanes/profile-context-probe.mjs" --profile no-such-profile)
routing=(bash "$repo/scripts/eval/routing/run.sh" --model haiku)
rep=(bash "$abl/run_rep.sh" t1 A 1 "$d/trees" "$d/reps")
one=(python3 -I -B "$abl/run_one.py" hooks B 1 "$d/trees" "$d/one" --arm-paths "$d/arm-paths.tsv" --himmel "$d/copy")
judge=(python3 -I -B "$abl/judge.py" "$d/runs" "$d/judged" --passes 1)

refuses() {
    local name="$1" out; shift
    out="$("$@" 2>&1)" && fail "$name ran without the opt-in"
    echo "$name: $out"
    case "$out" in *"--billed or set HIMMEL_BILLED_OK=1"*) ;; *) fail "$name does not name both ways in" ;; esac
    [ "$(calls)" = 0 ] || fail "$name started a model without the opt-in"
}
refuses probe "${probe[@]}"
refuses routing "${routing[@]}"
refuses run_rep "${rep[@]}"
refuses run_one "${one[@]}"
refuses judge "${judge[@]}"

passes() {
    local name="$1" next="$2" out; shift 2
    out="$("$@" --billed 2>&1)"
    echo "$name --billed: $(printf '%s\n' "$out" | tail -n 3)"
    case "$out" in *"$next"*) ;; *) fail "$name did not get past the gate with --billed" ;; esac
}
passes routing "--out <dir> is required" "${routing[@]}"
passes run_one "no registration" "${one[@]}"
passes run_rep "t1/A/1 rc=" "${rep[@]}"
[ "$(calls)" = 1 ] || fail "run_rep.sh did not reach the stubbed model once: $(calls)"
rm -f "$d/calls"
passes probe "unknown profile" "${probe[@]}"
[ "$(calls)" = 1 ] || fail "the probe did not reach the stubbed model once: $(calls)"
rm -f "$d/calls"
passes judge "judged 1 diffs" "${judge[@]}"
[ "$(calls)" = 1 ] || fail "judge.py did not reach the stubbed model once: $(calls)"
echo "EVIDENCE-CLAIM holds"
