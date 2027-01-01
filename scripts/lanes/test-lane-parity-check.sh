#!/usr/bin/env bash
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
SUT="$HERE/lane-parity-check.sh"
W="$(mktemp -d "${TMPDIR:-/tmp}/lane-parity-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
fails=0

pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }

WIRING="
.claude/settings.json
marketplace/plugins/himmel-ops/hooks/hooks.json
.codex/hooks.json
.codex/hook-chains.conf
scripts/hooks/antigravity-hook-adapter.sh
.agents/hooks.json
docs/internals/lane-parity.md
"

fresh_root() {
    local r="$W/$1" f
    mkdir -p "$r"
    for f in $WIRING; do
        mkdir -p "$r/$(dirname "$f")"
        cp "$REPO/$f" "$r/$f"
    done
    printf '%s' "$r"
}

set_cell() {
    local doc="$1/docs/internals/lane-parity.md"
    awk -F'|' -v OFS='|' -v cap="$2" -v col="$3" -v txt="$4" '
        { c = $2; gsub(/[ `]/, "", c) }
        c == cap { $(col + 2) = " " txt " " }
        { print }
    ' "$doc" > "$doc.new" && mv "$doc.new" "$doc"
}

run() { bash "$SUT" --root "$1" 2>&1; }

out="$(bash "$SUT" 2>&1)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "(a) real tree passes"; else fail "(a) real tree rc=$rc: $out"; fi

r="$(fresh_root b)"
sed 's/ block-docker-privesc\.sh//' "$r/.codex/hook-chains.conf" > "$r/x" && mv "$r/x" "$r/.codex/hook-chains.conf"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -q 'block-docker-privesc' <<< "$out"; then
    pass "(b) lane missing a guard another has, no recorded reason: FAIL names the guard"
else
    fail "(b) rc=$rc out=$out"
fi

set_cell "$r" "guard:block-docker-privesc.sh" 2 "structural: fixture reason"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "(c) recorded structural reason passes"; else fail "(c) rc=$rc out=$out"; fi

r="$(fresh_root d)"
sed 's/ block-docker-privesc\.sh//' "$r/.codex/hook-chains.conf" > "$r/x" && mv "$r/x" "$r/.codex/hook-chains.conf"
set_cell "$r" "guard:block-docker-privesc.sh" 2 "gap" || fail "(d1) set_cell"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -q "cell 'gap' is not has" <<< "$out"; then pass "(d1) bare word cell fails"; else fail "(d1) rc=$rc out=$out"; fi
set_cell "$r" "guard:block-docker-privesc.sh" 2 "structural:" || fail "(d2) set_cell"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -q "'structural' with no recorded reason" <<< "$out"; then pass "(d2) empty reason fails"; else fail "(d2) rc=$rc out=$out"; fi

r="$(fresh_root e)"
sed 's/ block-docker-privesc\.sh/& zz-fixture-guard.sh/' "$r/.codex/hook-chains.conf" > "$r/x" && mv "$r/x" "$r/.codex/hook-chains.conf"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -q 'zz-fixture-guard' <<< "$out"; then
    pass "(e) wired guard with no row fails"
else
    fail "(e) rc=$rc out=$out"
fi

r="$(fresh_root f)"
set_cell "$r" "guard:block-docker-privesc.sh" 2 "structural: stale reason"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -q 'block-docker-privesc' <<< "$out"; then
    pass "(f) reason recorded for a wired guard fails"
else
    fail "(f) rc=$rc out=$out"
fi

r="$(fresh_root g)"
printf '    # block-fork-sync-pr.sh is not wired here, this is only a comment\n' >> "$r/scripts/hooks/antigravity-hook-adapter.sh"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "(g) a guard name in an adapter comment is not wiring"; else fail "(g) rc=$rc out=$out"; fi

r="$(fresh_root "h dir")"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 0 ]; then pass "(h) a root path with a space is read whole"; else fail "(h) rc=$rc out=$out"; fi

r="$(fresh_root i)"
printf '{"hooks":{"PreToolUse":[]}}\n' > "$r/.codex/hooks.json"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -q 'codex wiring does not carry' <<< "$out"; then
    pass "(i) an empty codex inventory reaches the table comparison"
else
    fail "(i) rc=$rc out=$out"
fi

r="$(fresh_root j)"
jq '(.[] | .PostToolUse[] | .matcher) = "run_command"' "$r/.agents/hooks.json" > "$r/x" && mv "$r/x" "$r/.agents/hooks.json"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'marker pair [antigravity]: peer-taint-gate.sh is wired but peer-taint-mark.sh is not on its PostToolUse wiring' <<< "$out"; then
    pass "(j) an antigravity PostToolUse matcher narrower than * fails on the marker pair"
else
    fail "(j) rc=$rc out=$out"
fi

r="$(fresh_root j2)"
jq '(.[] | .PostToolUse[] | .hooks) = [{"type":"command","command":"true","timeout":30}]' "$r/.agents/hooks.json" > "$r/x" && mv "$r/x" "$r/.agents/hooks.json"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'marker pair [antigravity]: peer-taint-gate.sh is wired but phi-read-mark.sh is not on its PostToolUse wiring' <<< "$out"; then
    pass "(j2) a * matcher whose command is not the adapter fails on the marker pair"
else
    fail "(j2) rc=$rc out=$out"
fi

r="$(fresh_root k)"
grep -v 'phi-read-mark\.sh' "$r/scripts/hooks/antigravity-hook-adapter.sh" > "$r/x" && mv "$r/x" "$r/scripts/hooks/antigravity-hook-adapter.sh"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'marker pair [antigravity]: peer-taint-gate.sh is wired but phi-read-mark.sh is not on its PostToolUse wiring' <<< "$out"; then
    pass "(k) an adapter that never runs the patient-data marker fails on the marker pair"
else
    fail "(k) rc=$rc out=$out"
fi

r="$(fresh_root l)"
jq '.hooks.PostToolUse |= map(select(([.hooks[].command] | join(" ") | contains("chain:output-peer")) | not))' "$r/.codex/hooks.json" > "$r/x" && mv "$r/x" "$r/.codex/hooks.json"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'marker pair [codex]: peer-taint-gate.sh is wired but peer-taint-mark.sh is not on its PostToolUse wiring' <<< "$out"; then
    pass "(l) a codex lane with the gate and no peer marker fails on the marker pair"
else
    fail "(l) rc=$rc out=$out"
fi

move_matcher() {
    jq --arg h "$3" --arg m "$4" '(.hooks.PreToolUse[] | select(any(.hooks[]?; .command | contains($h))) | .matcher) = $m' "$1/$2" > "$1/x" && mv "$1/x" "$1/$2"
}

r="$(fresh_root m)"
move_matcher "$r" .claude/settings.json block-destructive-commands.sh Edit
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'combination (claude, PreToolUse, Bash, block-destructive-commands.sh)' <<< "$out"; then
    pass "(m) delete guard moved off Bash fails naming the combination"
else
    fail "(m) rc=$rc out=$out"
fi

r="$(fresh_root n)"
move_matcher "$r" marketplace/plugins/himmel-ops/hooks/hooks.json block-docker-privesc.sh Read
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'combination (claude, PreToolUse, Bash, block-docker-privesc.sh)' <<< "$out"; then
    pass "(n) docker guard moved off Bash fails naming the combination"
else
    fail "(n) rc=$rc out=$out"
fi

r="$(fresh_root o)"
move_matcher "$r" .claude/settings.json block-read-secrets.sh Edit
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'combination (claude, PreToolUse, Bash, block-read-secrets.sh)' <<< "$out" \
    && grep -qF 'combination (claude, PreToolUse, Read, block-read-secrets.sh)' <<< "$out"; then
    pass "(o) secrets guard moved off Bash and Read fails naming both combinations"
else
    fail "(o) rc=$rc out=$out"
fi

r="$(fresh_root p)"
ad="$r/scripts/hooks/antigravity-hook-adapter.sh"
grep -v '^ *block-destructive-commands\.sh \\$' "$ad" | awk '{ print } /build_claude_payload Edit file/ { print "        : block-destructive-commands.sh" }' > "$r/x" && mv "$r/x" "$ad"
out="$(run "$r")"; rc=$?
if [ "$rc" -eq 1 ] && grep -qF 'combination (antigravity, PreToolUse, Bash, block-destructive-commands.sh)' <<< "$out"; then
    pass "(p) antigravity delete guard moved from run_command to edit_file fails naming the combination"
else
    fail "(p) rc=$rc out=$out"
fi

if [ "$fails" -eq 0 ]; then echo "test-lane-parity-check: all pass"; exit 0; fi
echo "test-lane-parity-check: $fails failed"
exit 1
