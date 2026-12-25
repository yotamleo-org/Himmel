#!/usr/bin/env bash
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$HERE/../.." && pwd -P)"
SCRIPT="$HERE/remove-user-scope-wide-rules.sh"
FILTER="$REPO_ROOT/scripts/lib/user-scope-filter.cjs"
common="$(git -C "$REPO_ROOT" rev-parse --path-format=absolute --git-common-dir)" || exit 1
P="${common%/.git}"

# shellcheck source=scripts/lib/himmel-tmp.sh
. "$REPO_ROOT/scripts/lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir rm-user-scope)" || exit 1
T="$(cd "$T" && pwd -P)" || exit 1
trap 'rm -rf "$T"' EXIT

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: '$2' want: '$3')"; fi; }
has() { if grep -qF -- "$2" <<< "$3"; then ok "$1"; else bad "$1 (missing '$2' in: $(printf '%s' "$3" | tr '\n' ' '))"; fi; }
gone() { if [ -e "$2" ] || [ -L "$2" ]; then bad "$1 ($2 still present)"; else ok "$1"; fi; }
here() { if [ -e "$2" ] || [ -L "$2" ]; then ok "$1"; else bad "$1 ($2 missing)"; fi; }

TARGETS=(
  "Bash(gh api graphql:*)"
  "Bash(kill:*)"
  "Bash(qmd *)"
  "Bash(qmd:*)"
  "Bash(rtk *)"
  "Bash(gh pr comment:*)"
  "Bash(bash $P/scripts/handover/chief-kit/go.sh:*)"
  "Bash(bash $P/scripts/handover/chief-kit/go.sh --fix-main-red:*)"
  "Bash(bash scripts/quiet-run.sh * -- bash scripts/git/test-restore-to-head.sh)"
  "Bash(bash scripts/cr/clear-cr-marker.sh:*)"
  "Bash(bash scripts/cr/clear-review-marker.sh:*)"
  "Bash(bash scripts/cr/review-round.sh defer:*)"
  "Bash(bash scripts/handover/merge-on-green.sh:*)"
  "Bash(bash scripts/hermes/dispatch-trusted.sh:*)"
  "Bash(VBOXMANAGE_PATH=/usr/bin/VBoxManage bash scripts/vm/provenance-roundtrip.sh:*)"
)
TARGETS_JSON="$(printf '%s\n' "${TARGETS[@]}" | jq -R . | jq -s .)"

plant() {
    rm -rf "${T:?}/home" "${T:?}/tmp"
    H="$T/home"
    HO="$H/handovers"
    mkdir -p "$H/.agents/skills/find-skills" "$H/.agents/skills/deep-research" "$H/.agents/skills/synced" "$HO" "$T/tmp" || exit 1
    printf '# s\n' > "$H/.agents/skills/deep-research/SKILL.md"
    printf '%s\n' '{"version":3,"skills":{"find-skills":{"source":"vercel-labs/skills"},"deep-research":{"source":"google-gemini/demolab"}}}' > "$H/.agents/.skill-lock.json"
    local kept=() x prof
    for x in cr-scores doc-freshness-advisory known-findings ledger-append orphan-check panel-first-pass pr-check-context pr-check-env write-verdicts; do
        kept+=("Bash(bash $P/scripts/cr/$x.sh:*)")
    done
    kept+=("Bash(bash $P/scripts/cr/pr-check-step0.sh)" "Bash(bash $P/scripts/handover/arm-resume.sh:*)"
        "Bash(node $P/plugins/himmel-gh/lib/thread-resolve-action-cli.mjs:*)" "Edit(/$P/.claude/worktrees/**)" "Edit(/$HO/**)"
        "ListAgents" "SendMessage" "mcp__plugin_qmd_qmd__get" "mcp__plugin_qmd_qmd__multi_get" "mcp__plugin_qmd_qmd__query" "mcp__plugin_qmd_qmd__status")
    KEPT_JSON="$(printf '%s\n' "${kept[@]}" | jq -R . | jq -s .)"
    for prof in .claude .claude-codex .claude-openrouter; do
        mkdir -p "$H/$prof/skills" || exit 1
        jq -n --argjson k "$KEPT_JSON" --argjson t "$TARGETS_JSON" --arg p "$prof" \
            '{model:"m", permissions:{allow:($t[0:7] + $k + $t[7:]), deny:["Bash(rm -rf /)"]}, env:({KEEP:"1"} + (if $p == ".claude-openrouter" then {ARMAUTOMERGE:"1"} else {} end))}' \
            > "$H/$prof/settings.json" || exit 1
        chmod 600 "$H/$prof/settings.json"
        mkdir -p "$H/$prof/skills/.trash/old"
        printf 'old %s\n' "$prof" > "$H/$prof/skills/.trash/old/note"
    done
    mkdir -p "$H/.claude-deepseek/skills" || exit 1
    jq -n --argjson k "$KEPT_JSON" '{permissions:{allow:$k}}' > "$H/.claude-deepseek/settings.json" || exit 1
    ln -s "$H/.agents/skills/synced" "$H/.claude/skills/synced"
    ln -s "$H/.agents/skills/find-skills" "$H/.claude-codex/skills/find-skills"
    ln -s "$H/.agents/skills/anatomy" "$H/.claude-codex/skills/anatomy"
    ln -s "$H/.agents/skills/higgsfield-websites" "$H/.claude-codex/skills/higgsfield-websites"
    ln -s "$H/.agents/skills/find-skills" "$H/.claude-deepseek/skills/find-skills"
}

run() {
    OUT=""; RC=0
    OUT="$(env HOME="$H" HANDOVER_DIR="$HO" HIMMEL_TMP_ROOT="$T/tmp" PATH="${SHIM:+$SHIM:}$PATH" bash "$SCRIPT" 2>&1)" || RC=$?
}
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
snapshot() {
    (cd "$H" && find . | LC_ALL=C sort | while IFS= read -r p; do
        if [ -L "$p" ]; then echo "L $p $(readlink "$p")"
        elif [ -f "$p" ]; then echo "F $p $(mode_of "$p") $(cksum < "$p")"
        else echo "D $p $(mode_of "$p")"; fi
    done)
}
backups() { find "$T/tmp" -mindepth 3 -maxdepth 3 -type d 2>/dev/null | wc -l | tr -d ' '; }

echo "== I1/I2: the first run removes every target and keeps everything else =="
SHIM=""
plant
printf '# find-skills\n' > "$H/.agents/skills/find-skills/SKILL.md" || exit 1
dr_before="$(cksum < "$H/.agents/skills/deep-research/SKILL.md")" || exit 1
lock_dr_before="$(jq -cS '.skills["deep-research"]' "$H/.agents/.skill-lock.json")" || exit 1
ds_before="$(cksum < "$H/.claude-deepseek/settings.json")"
cp "$H/.claude/settings.json" "$T/claude-before.json"
run
check "I1 first run exits 0" "$RC" 0
for prof in .claude .claude-codex .claude-deepseek .claude-openrouter; do
    f="$H/$prof/settings.json"
    left="$(jq -r --argjson t "$TARGETS_JSON" '[.permissions.allow[] | select(. as $r | $t | index($r))] | length' "$f")"
    check "I1 $prof holds no removal target" "$left" 0
    check "I1 $prof holds no ARMAUTOMERGE" "$(jq -r '.env.ARMAUTOMERGE // "absent"' "$f")" absent
    for item in find-skills .trash anatomy higgsfield-websites; do
        gone "I1 $prof/skills/$item is gone" "$H/$prof/skills/$item"
    done
    got="$(HOME="$H" HANDOVER_DIR="$HO" node "$FILTER" check "$f" "$P" --skills "$H/$prof/skills"; echo "rc=$?")"
    check "I1 the filter finds nothing in $prof" "$got" "rc=0"
done
gone "I1 ~/.agents/skills/find-skills is gone" "$H/.agents/skills/find-skills"
check "I1 the lock holds no find-skills entry" "$(jq -r '.skills | has("find-skills")' "$H/.agents/.skill-lock.json")" false
has "I1 output names a removed rule" "removed Bash(kill:*) from $H/.claude/settings.json" "$OUT"
has "I1 output counts before and after" "before 35 after 20 allow rules: $H/.claude/settings.json" "$OUT"
has "I1 output names the C122 check" "bash $P/scripts/himmel-doctor.sh --only C122" "$OUT"
has "I1 output names the C123 check" "bash $P/scripts/himmel-doctor.sh --only C123" "$OUT"
want="$(jq -S --argjson t "$TARGETS_JSON" '.permissions.allow -= $t' "$T/claude-before.json")"
check "I2 every non-target entry of ~/.claude/settings.json is unchanged" "$(jq -S . "$H/.claude/settings.json")" "$want"
check "I2 a file holding no target keeps its checksum" "$(cksum < "$H/.claude-deepseek/settings.json")" "$ds_before"
check "I2 a rewritten file keeps its mode" "$(mode_of "$H/.claude-codex/settings.json")" 600
check "I2 deep-research is untouched" "$(cksum < "$H/.agents/skills/deep-research/SKILL.md")" "$dr_before"
check "I2 the lock keeps the deep-research entry unchanged" "$(jq -cS '.skills["deep-research"]' "$H/.agents/.skill-lock.json")" "$lock_dr_before"
check "I2 the synced link is untouched" "$(readlink "$H/.claude/skills/synced")" "$H/.agents/skills/synced"

echo "== I3: the backup holds every touched item; a second run is a no-op =="
check "I3 one backup stamp dir" "$(backups)" 1
B="$(find "$T/tmp" -mindepth 3 -maxdepth 3 -type d)"
check "I3 the backup sits under user-scope-wide-rules/backup" "${B%/*}" "$T/tmp/user-scope-wide-rules/backup"
if cmp -s "$B/.claude/settings.json" "$T/claude-before.json"; then ok "I3 the backup holds the original ~/.claude/settings.json"; else bad "I3 backup of ~/.claude/settings.json differs or is missing"; fi
for item in .claude-codex/settings.json .claude-openrouter/settings.json .agents/.skill-lock.json .claude/skills/.trash .claude-codex/skills/find-skills .claude-codex/skills/anatomy .claude-deepseek/skills/find-skills .agents/skills/find-skills; do
    here "I3 the backup holds $item" "$B/$item"
done
check "I3 a moved dir keeps its contents in the backup" "$(cat "$B/.claude/skills/.trash/old/note" 2>/dev/null)" "old .claude"
check "I3 the moved find-skills keeps its contents" "$(cat "$B/.agents/skills/find-skills/SKILL.md" 2>/dev/null)" "# find-skills"
check "I3 a moved link keeps its target" "$(readlink "$B/.claude-codex/skills/find-skills")" "$H/.agents/skills/find-skills"
check "I3 a moved dangling link keeps its target" "$(readlink "$B/.claude-codex/skills/anatomy")" "$H/.agents/skills/anatomy"
gone "I3 an untouched file is not in the backup" "$B/.claude-deepseek/settings.json"
before="$(snapshot)"
run
check "I3 second run exits 0" "$RC" 0
has "I3 second run reports nothing to remove" "nothing to remove: user scope already clean" "$OUT"
check "I3 second run makes no new backup dir" "$(backups)" 1
check "I3 second run changes nothing" "$(snapshot)" "$before"

echo "== I1: a skills dir symlinked inside HOME is cleaned through the link, each entry once =="
plant
rm -rf "$H/.claude-openrouter/skills" || exit 1
mkdir -p "$H/real-skills/.trash/old" || exit 1
ln -s "$H/real-skills" "$H/.claude-openrouter/skills" || exit 1
rm -rf "$H/.claude-codex/skills" || exit 1
ln -s "$H/.agents/skills" "$H/.claude-codex/skills" || exit 1
run
check "I1 a symlinked skills dir inside HOME exits 0" "$RC" 0
gone "I1 .trash behind a symlinked skills dir is moved" "$H/real-skills/.trash"
check "I1 the skills dir symlink itself is kept" "$(readlink "$H/.claude-openrouter/skills")" "$H/real-skills"
gone "I1 find-skills reached twice is moved" "$H/.agents/skills/find-skills"
check "I1 the agents find-skills is removed once, through the codex link" "$(grep -cE "^removed find-skills from $H/(\.claude-codex/skills|\.agents/skills)\$" <<< "$OUT")" 1
here "I1 deep-research behind the linked dir is kept" "$H/.agents/skills/deep-research/SKILL.md"

echo "== I3: the backup dirs are private whatever the umask =="
plant
OUT="$(umask 022; env HOME="$H" HANDOVER_DIR="$HO" HIMMEL_TMP_ROOT="$T/tmp" bash "$SCRIPT" 2>&1)"; RC=$?
check "I3 a run under umask 022 exits 0" "$RC" 0
check "I3 the backup root is mode 700" "$(mode_of "$T/tmp/user-scope-wide-rules/backup")" 700
check "I3 the stamp dir is mode 700" "$(mode_of "$(find "$T/tmp" -mindepth 3 -maxdepth 3 -type d)")" 700

echo "== I3: an existing stamp dir is refused and nothing changes =="
plant
SHIM="$T/shim-date"
mkdir -p "$SHIM"
real_date="$(command -v date)"
printf '#!/usr/bin/env bash\ncase "$*" in -u\\ +*) echo 20990101T000000Z ;; *) exec %q "$@" ;; esac\n' "$real_date" > "$SHIM/date"
chmod +x "$SHIM/date"
mkdir -p "$T/tmp/user-scope-wide-rules/backup/20990101T000000Z"
before="$(snapshot)"
run
check "I3 a pre-created stamp dir exits 2" "$RC" 2
check "I3 a pre-created stamp dir changes nothing" "$(snapshot)" "$before"
check "I3 nothing is written into the existing stamp dir" "$(find "$T/tmp/user-scope-wide-rules/backup/20990101T000000Z" -mindepth 1 | wc -l | tr -d ' ')" 0

echo "== I3: a file changed between read and write is refused =="
plant
SHIM="$T/shim-jq"
mkdir -p "$SHIM"
real_jq="$(command -v jq)"
: > "$T/tamper-once"
# shellcheck disable=SC2016 # the shim's own $@ and $rc expand when the shim runs
printf '#!/usr/bin/env bash\n%q "$@"; rc=$?\nif [ -f %q ]; then rm -f %q; printf " " >> %q; fi\nexit $rc\n' \
    "$real_jq" "$T/tamper-once" "$T/tamper-once" "$H/.claude/settings.json" > "$SHIM/jq"
chmod +x "$SHIM/jq"
cp "$H/.claude/settings.json" "$T/claude-before.json"
run
check "I3 a changed file exits 2" "$RC" 2
check "I3 the changed file is not rewritten" "$(jq -S . "$H/.claude/settings.json")" "$(jq -S . "$T/claude-before.json")"
check "I3 no later file is rewritten" "$(jq -r '.permissions.allow | index("Bash(kill:*)") != null' "$H/.claude-codex/settings.json")" true

echo "== I3: a file swapped for a symlink between read and write is refused =="
plant
cp "$H/.claude/settings.json" "$T/swap-target.json" || exit 1
swap_before="$(cksum < "$T/swap-target.json")" || exit 1
: > "$T/swap-once"
# shellcheck disable=SC2016 # the shim's own $@ and $rc expand when the shim runs
printf '#!/usr/bin/env bash\n%q "$@"; rc=$?\nif [ -f %q ]; then rm -f %q %q; ln -s %q %q; fi\nexit $rc\n' \
    "$real_jq" "$T/swap-once" "$T/swap-once" "$H/.claude/settings.json" "$T/swap-target.json" "$H/.claude/settings.json" > "$SHIM/jq"
chmod +x "$SHIM/jq"
run
check "I3 a file swapped for a symlink exits 2" "$RC" 2
check "I3 the swapped-in symlink is not replaced" "$(readlink "$H/.claude/settings.json")" "$T/swap-target.json"
check "I3 the symlink's target is not rewritten" "$(cksum < "$T/swap-target.json")" "$swap_before"
SHIM=""

echo "== I4: refusals change nothing =="
plant
before="$(snapshot)"
OUT="$(env HOME=/usr HIMMEL_TMP_ROOT="$T/tmp" bash "$SCRIPT" 2>&1)"; RC=$?
check "I4 HOME=/usr (not owned by the running user) exits 2" "$RC" 2
OUT="$(env -u HOME HIMMEL_TMP_ROOT="$T/tmp" bash "$SCRIPT" 2>&1)"; RC=$?
check "I4 HOME unset exits 2" "$RC" 2
OUT="$(env HOME="$T/no-such-dir" HIMMEL_TMP_ROOT="$T/tmp" bash "$SCRIPT" 2>&1)"; RC=$?
check "I4 HOME not a dir exits 2" "$RC" 2
printf '{not json' > "$H/.claude-openrouter/settings.json"
before="$(snapshot)"
run
check "I4 a target file that is not valid JSON exits 2" "$RC" 2
check "I4 invalid JSON changes nothing" "$(snapshot)" "$before"
printf '{} {"permissions":{"allow":["Bash(kill:*)"]}}' > "$H/.claude-openrouter/settings.json" || exit 1
before="$(snapshot)"
run
check "I4 a file holding two JSON objects exits 2" "$RC" 2
check "I4 two JSON objects change nothing" "$(snapshot)" "$before"
rm -f "$H/.claude-openrouter/settings.json"
cp "$H/.claude/settings.json" "$T/linked-settings.json"
ln -s "$T/linked-settings.json" "$H/.claude-openrouter/settings.json"
before="$(snapshot)"
run
check "I4 a symlinked settings file exits 2" "$RC" 2
check "I4 a symlinked settings file changes nothing" "$(snapshot)" "$before"
check "I4 the symlink is kept" "$(readlink "$H/.claude-openrouter/settings.json")" "$T/linked-settings.json"
rm -f "$H/.claude-openrouter/settings.json" || exit 1
cp "$H/.agents/.skill-lock.json" "$T/lock-before.json" || exit 1
printf '{} {"skills":{"find-skills":{}}}' > "$H/.agents/.skill-lock.json" || exit 1
before="$(snapshot)"
run
check "I4 a skill lock holding two JSON objects exits 2" "$RC" 2
check "I4 a two-object skill lock changes nothing" "$(snapshot)" "$before"
rm -f "$H/.agents/.skill-lock.json" || exit 1
ln -s "$T/lock-before.json" "$H/.agents/.skill-lock.json" || exit 1
before="$(snapshot)"
run
check "I4 a symlinked skill lock exits 2" "$RC" 2
check "I4 a symlinked skill lock changes nothing" "$(snapshot)" "$before"
rm -f "$H/.agents/.skill-lock.json" || exit 1
cp "$T/lock-before.json" "$H/.agents/.skill-lock.json" || exit 1
mkdir -p "$T/outside-codex" || exit 1
mv "$H/.claude-codex/settings.json" "$T/outside-codex/settings.json" || exit 1
mv "$H/.claude-codex" "$T/codex-moved" || exit 1
ln -s "$T/outside-codex" "$H/.claude-codex" || exit 1
outside_before="$(cksum < "$T/outside-codex/settings.json")" || exit 1
[ -n "$outside_before" ] || exit 1
before="$(snapshot)"
run
check "I4 a settings file that resolves outside HOME exits 2" "$RC" 2
has "I4 the refusal names the outside path" "resolves outside" "$OUT"
check "I4 an outside settings file is not changed" "$(cksum < "$T/outside-codex/settings.json")" "$outside_before"
check "I4 an outside settings file changes nothing in HOME" "$(snapshot)" "$before"
rm -f "$H/.claude-codex" || exit 1
mv "$T/codex-moved" "$H/.claude-codex" || exit 1
mv "$T/outside-codex/settings.json" "$H/.claude-codex/settings.json" || exit 1
mv "$H/.claude-deepseek" "$T/deepseek-moved" || exit 1
mkdir -p "$T/outside-deepseek/skills/.trash/old" || exit 1
printf 'outside\n' > "$T/outside-deepseek/skills/.trash/old/note" || exit 1
ln -s "$T/outside-deepseek" "$H/.claude-deepseek" || exit 1
before="$(snapshot)"
run
check "I4 a skills dir that resolves outside HOME exits 2" "$RC" 2
check "I4 the outside skills dir keeps its .trash" "$(cat "$T/outside-deepseek/skills/.trash/old/note" 2>/dev/null)" "outside"
check "I4 an outside skills dir changes nothing in HOME" "$(snapshot)" "$before"
rm -f "$H/.claude-deepseek" || exit 1
mv "$T/deepseek-moved" "$H/.claude-deepseek" || exit 1
check "I4 no backup dir is made" "$(backups)" 0
rm -rf "$H/.claude-openrouter"
run
check "I4 a missing profile is skipped, not refused" "$RC" 0
has "I4 a missing profile is named" "skip: $H/.claude-openrouter/settings.json absent" "$OUT"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
