#!/usr/bin/env bash
# evidence: triaged clips filed in _evidence/ trigger the nightly synthesis, its follow-up steps wait for a busy index lock, and the luna search refresh can be armed once per tier
# verify: fix
# mutate: scripts/luna/synth-input-check.sh::day = substr($0, RSTART, RLENGTH)
# not-shown: the live vault, a real synthesis session, the station crontab and its re-arm, and the real qmd index with its timing (https://github.com/tobi/qmd)
set -u

for f in synth-input-check pipeline-cadence qmd-luna-tier1; do
    [ -f "scripts/luna/$f.sh" ] || { echo "EVIDENCE-CLAIM fails: scripts/luna/$f.sh is absent at this commit"; exit 1; }
done
w="$(mktemp -d "$PWD/.ev-13176.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the driver runs alone, and the macOS sandbox executes fixtures only from the work tree
trap 'rm -rf "$w"' EXIT
bad=""
expect() {
    echo "   $1: $3"
    [ "$2" = "$3" ] || { echo "     expected: $2"; bad="$bad $4"; }
}
export HOME="$w/home" HIMMEL_PROVENANCE_DIR="$w/provenance" CADENCE_ALERT_SEND_CMD=true
export HIMMEL_FLOW_RUNS_LEDGER="$w/flow-runs.jsonl"
mkdir -p "$HOME" "$w/bin" "$w/tools"
printf '#!/bin/sh\nexit 0\n' > "$w/bin/claude"
cp "$w/bin/claude" "$w/qmd"
cat > "$w/crontab" <<EOF
#!/bin/sh
case "\$1" in
    -l) [ -f "$w/tab" ] || { echo "no crontab for x" >&2; exit 1; }; cat "$w/tab" ;;
    -) cat > "$w/tab" ;;
esac
EOF
chmod +x "$w/bin/claude" "$w/qmd" "$w/crontab"
for t in bash node; do ln -s "$(command -v "$t")" "$w/bin/$t"; done
if gd="$(command -v gdate)"; then ln -s "$gd" "$w/bin/date"; fi
export PATH="$w/bin:$PATH" PIPELINE_CRONTAB="$w/crontab" QMD_LUNA_CRONTAB="$w/crontab"

clip() { printf -- '---\ntriaged_at: %s\nprocessed: true\n---\nbody\n' "$2" > "$1"; }
vault() {
    v="$w/$1"
    mkdir -p "$v/Clippings/_evidence/_rejected" "$v/Clippings/_synthesis"
    : > "$v/Clippings/_synthesis/.cadence-last-synth"
    touch -t 202608231200 "$v/Clippings/_synthesis/.cadence-last-synth"
}
gate() { bash scripts/luna/synth-input-check.sh "$v" 2>/dev/null; }

echo "1. the synthesis input check, last synthesis on 2026-08-23"
vault filed; clip "$v/Clippings/_evidence/a.md" 2026-08-24
expect "clip triaged 2026-08-24, only in _evidence/" NEW "$(gate)" evidence-new
vault refreshed; clip "$v/Clippings/_evidence/a.md" 2026-08-20
expect "clip triaged 2026-08-20, file rewritten today" NONE "$(gate)" refreshed-file-time
vault rejected; clip "$v/Clippings/_evidence/_rejected/a.md" 2026-08-24
expect "clip triaged 2026-08-24 in _evidence/_rejected/" NONE "$(gate)" rejected

echo "2. the nightly synthesis runner"
vault night
git -C "$v" init -q
for t in synthesize-stubs apply-clip-actions feed-clip; do echo "console.log('$t ran')" > "$w/tools/$t.mjs"; done
export PIPELINE_BAT_DIR="$w/runners" PIPELINE_TRIAGE_TOOLS_DIR="$w/tools"
bash scripts/luna/pipeline-cadence.sh arm --vault "$v" --harvest-model sonnet --synth-model sonnet --health-model haiku >/dev/null 2>&1
expect "cadence armed, exit code" 0 "$?" pipeline-arm
expect "armed at minute and hour" "05 03" "$(awk '/HIMMEL-Pipeline-Synthesize/ { print $1, $2 }' "$w/tab" 2>/dev/null)" synth-time
cat > "$w/sleep" <<EOF
#!/bin/sh
echo "\$1" >> "$w/slept"
[ ! -f "$w/release" ] || rm -f "$v/.git/index.lock"
EOF
chmod +x "$w/sleep"
export PIPELINE_CADENCE_SLEEP_CMD="$w/sleep"
night() {
    sh "$w/runners/pipeline-synthesize.sh" >/dev/null 2>&1
    sed -nE 's/^\[nightly-(promote|actions)\] .*(skipped|ran).*/\1 \2/p' "$w/runners/pipeline-synthesize.log" 2>/dev/null | paste -sd, -
}
: > "$v/.git/index.lock"; : > "$w/release"
expect "index lock busy, then released" "promote ran,actions ran" "$(night)" lock-retry
rm -f "$w/release"; : > "$w/slept"; : > "$v/.git/index.lock"
expect "index lock never released" "promote skipped,actions skipped" "$(night)" lock-bound
expect "seconds waited before the skip" 120 "$(awk '{ s += $1 } END { print s + 0 }' "$w/slept")" lock-wait
expect "the other process keeps its lock" yes "$([ -e "$v/.git/index.lock" ] && echo yes || echo no)" lock-kept

echo "3. the daytime luna search refresh"
tier() { bash scripts/luna/qmd-luna-tier1.sh "$1" --vault "$v" --state-dir "$w/state" --qmd-bin "$w/qmd" >/dev/null 2>&1; }
tiers() { sed -nE 's/.*# HIMMEL-LunaQmd-Tier([12])$/tier \1/p' "$w/tab" 2>/dev/null | sort | paste -sd, -; }
tier arm; tier arm
expect "entries after arming twice" "tier 1,tier 2" "$(tiers)" tier-arm
tier disarm
expect "entries after disarm" "" "$(tiers)" tier-disarm

if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad"
exit 1
