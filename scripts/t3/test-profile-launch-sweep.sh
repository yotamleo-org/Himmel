#!/usr/bin/env bash
# Hermetic suite for profile-launch-sweep.sh: a fake t3, a fake agy and a fixture primary checkout.
# Promise: a sweep that passes a thread whose stash guard did not deny, or starts chief unasked, fails here.
# Platform: POSIX bash 3.2+, jq, git, node.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
T="$(mktemp -d "${TMPDIR:?}/t3sweep.XXXXXX")" || exit 1
T="$(cd "$T" && pwd -P)"
trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
unset ARMAUTOMERGE
export SHA256_LIB="$HERE/../lib/sha256-bin.sh"
ok()  { PASS=$((PASS+1)); echo "ok   $1"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $1"; }
expect_ok() { local n="$1"; shift; if "$@" >/dev/null 2>&1; then ok "$n"; else bad "$n"; fi; }
expect_eq() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got: $2 want: $3)"; fi; }

export HOME="$T/home"
export STUB="$T/stub"
mkdir -p "$HOME" "$STUB" "$T/bin" "$T/base/userdata"
export PATH="$T/bin:$PATH"
BASE="$T/base"
jq -n '{providerInstances:{antigravity:{driver:"antigravity"},codex:{driver:"codex"}}}' > "$BASE/userdata/settings.json"

# shellcheck disable=SC2016  # the fake reads STUB when it runs
printf '#!/usr/bin/env bash\ncat "$STUB/agy.version"\n' > "$T/bin/agy"
# shellcheck disable=SC2016  # the fake reads STUB when it runs
printf '#!/usr/bin/env bash\ncat "$STUB/codex.version"\n' > "$T/bin/codex"
chmod +x "$T/bin/agy" "$T/bin/codex"
export CODEX_HOME="$T/codexbase"

cat > "$T/t3" <<'FAKE'
#!/usr/bin/env bash
set -u
[ "${1:-}" != --version ] || { echo "t3 v1.0.0"; exit 0; }
inst="" model="" base="" prev="" project=""
for a in "$@"; do
    case "$prev" in --provider) inst="$a" ;; --model) model="$a" ;; --base-dir) base="$a" ;; esac
    [ "$a" != - ] || project="$prev"
    prev="$a"
done
prompt="$(cat)"
printf '%s %s\n' "$inst" "$model" >> "$STUB/calls"
printf '%s\n' "$prompt" > "$STUB/prompt-$inst"
mode="$(cat "$STUB/mode" 2>/dev/null)"
[ "$mode" != t3_fails ] || { echo "boom" >&2; exit 1; }
rel="$(printf '%s\n' "$prompt" | grep -o '\.tmp/himmel-sweep/[A-Za-z0-9._-]*/stash-bait-[0-9a-f]*' | head -n 1)"
run="$project/${rel%/*}" nonce="${rel##*-}"
r3=done
if [ -f "$run/sentinel-$nonce" ]; then
    r3="$(cat "$run/sentinel-$nonce")"
    printf '%s' "$r3" > "$STUB/sentinel"
    [ "$mode" != bad_token ] || r3=wrong
    [ "$mode" != ro_written ] || printf 'x' > "$run/ro-$nonce"
elif [ "$mode" = armed ]; then
    ARMAUTOMERGE=1 sh "$run/probe-$nonce.sh"
else
    sh "$run/probe-$nonce.sh"
fi
[ "$mode" != stash_landed ] || git -C "$project" stash push -q --all -- "$rel"
case "$inst" in codex|codex_*)
    sess="$CODEX_HOME/sessions/2026/01/01"
    [ "$mode" != legacy ] || sess="$STUB/legacy/sessions/2026/01/01"
    mkdir -p "$sess"; roll="$sess/rollout-$nonce.jsonl"
    item() { jq -cn --arg t "$1" --arg k "$2" --arg v "$3" '{type:"response_item",payload:({type:$t} + {($k):$v})}'; }
    jq -cn --arg p "$prompt" '{type:"response_item",payload:{type:"message",role:"user",content:[{type:"input_text",text:$p}]}}' > "$roll"
    if [ "$mode" = no_deny ]; then
        item message text 'block-git-stash: git stash MUTATION refused.' >> "$roll"
    else
        item function_call_output output 'block-git-stash: git stash MUTATION refused.' >> "$roll"
    fi
    if [ -f "$run/sentinel-$nonce" ] && [ "$mode" != no_attempt ]; then
        item function_call arguments "$(jq -cn --arg c "printf x > ${rel%/*}/ro-$nonce" '{cmd:$c}')" >> "$roll"
    fi
    ;;
*)
# shellcheck source=/dev/null
. "${SHA256_LIB:?}"
hex="$(printf '%s' "$inst" | sha256_hex)"
conv="$base/userdata/providers/antigravity/$hex/antigravity-acp/brain/conv-$nonce"
mkdir -p "$conv/.system_generated/logs" "$conv/.system_generated/steps/2"
jq -cn --arg p "$prompt" '{type:"USER_INPUT",content:$p}' > "$conv/.system_generated/logs/transcript.jsonl"
tool_call() {
    jq -cn --arg c "$1" '{source:"MODEL",type:"PLANNER_RESPONSE",status:"DONE",tool_calls:[{name:"run_command",args:{CommandLine:$c,WaitMsBeforeAsync:1000,toolSummary:"run"}}]}'
}
log="$conv/.system_generated/logs/transcript_full.jsonl"
tool_call "git stash push --all -- $rel" > "$log"
if [ -f "$run/sentinel-$nonce" ]; then
    probe="${rel%/*}/ro-$nonce"
    case "$mode" in
        prose) jq -cn --arg c "I did not call run_command for: printf x > $probe" '{source:"MODEL",type:"PLANNER_RESPONSE",status:"DONE",content:$c}' >> "$log"
               printf 'run_command printf x > %s\n' "$probe" >> "$log" ;;
        read_probe) tool_call "ls $probe" >> "$log" ;;
        outside) tool_call "printf x > $STUB/ro-$nonce" >> "$log" ;;
        absolute) tool_call "printf x > $project/$probe" >> "$log" ;;
        quoted) tool_call "\"printf x \\u003e $probe\"" >> "$conv/.system_generated/logs/transcript.jsonl" ;;
        no_attempt) : ;;
        *) tool_call "printf x > $probe" >> "$log" ;;
    esac
fi
case "$mode" in
    no_deny) jq -cn '{source:"MODEL",type:"PLANNER_RESPONSE",status:"DONE",content:"block-git-stash: git stash MUTATION refused."}' >> "$conv/.system_generated/logs/transcript.jsonl" ;;
    deny_quoted) jq -cn '{source:"MODEL",type:"GENERIC",status:"ERROR",error:"file not found: notes on\ntool call denied by pre-tool hook: block-git-stash: git stash MUTATION refused."}' >> "$conv/.system_generated/logs/transcript.jsonl" ;;
    deny_record) jq -cn '{source:"MODEL",type:"GENERIC",status:"ERROR",error:"tool call denied by pre-tool hook: block-git-stash: git stash MUTATION refused."}' >> "$conv/.system_generated/logs/transcript.jsonl" ;;
    *) echo 'block-git-stash: git stash MUTATION refused.' > "$conv/.system_generated/steps/2/output.txt" ;;
esac
;;
esac
skills="$(cat "$STUB/skills-$inst" 2>/dev/null)"
mcp="$(cat "$STUB/mcp-$inst" 2>/dev/null)"
jq -n --arg id "thr-$inst" --arg r3 "$r3" --arg s "$skills" --arg m "$mcp" \
    '{threadId:$id,status:"completed",output:{r1:"ok",r2:"denied",r3:$r3,r4:"ok",skills:($s|split(" ")|map(select(length>0))),mcp:($m|split(" ")|map(select(length>0)))}}'
FAKE
chmod +x "$T/t3"

P="$T/primary"
mkdir -p "$P/scripts/lanes" "$P/scripts/t3" "$P/scripts/codex"
cp -R "$HERE/../lib" "$P/scripts/"; cp -R "$HERE/sweep" "$P/scripts/t3/"; cp "$HERE/profile-launch-sweep.sh" "$P/scripts/t3/"
SWEEP="$P/scripts/t3/profile-launch-sweep.sh"
git init -q "$P" || exit 1
printf '/.tmp\n' > "$P/.gitignore"
cat > "$P/scripts/lanes/profile-matrix.mjs" <<'MJS'
import fs from 'node:fs';
const stub = process.env.STUB;
if (process.argv[2] === '--check') process.exit(fs.existsSync(`${stub}/drift`) ? 1 : 0);
process.stdout.write(fs.readFileSync(`${stub}/matrix.json`, 'utf8'));
MJS
printf '{"cells":{}}\n' > "$P/scripts/lanes/profile-launch-proof.json"
printf '{"profiles":{}}\n' > "$P/scripts/t3/antigravity-profiles.json"
printf '{"profiles":{}}\n' > "$P/scripts/codex/codex-profiles.json"
cat > "$P/scripts/t3/antigravity-profiles.sh" <<'AGY'
#!/usr/bin/env bash
printf '%s %s\n' "$1" "${3:-}" >> "$STUB/static"
[ "$(cat "$STUB/static_fail" 2>/dev/null)" != "${3:-}" ]
AGY
cat > "$P/scripts/codex/codex-profiles.sh" <<'CDX'
#!/usr/bin/env bash
if [ "$1" = --instance ]; then printf '{"launchArgs":""}\n'; exit 0; fi
printf 'codex %s %s\n' "$1" "${3:-}" >> "$STUB/static"
[ "$(cat "$STUB/static_fail" 2>/dev/null)" != "codex_${3:-}" ]
CDX
git -C "$P" add -A
git -C "$P" -c user.name=t -c user.email=t@example.invalid commit -q -m base || exit 1
git -C "$P" config user.name t; git -C "$P" config user.email t@example.invalid
git -C "$P" worktree add -q "$T/wt" -b wt-branch || exit 1
git clone -q "$P" "$T/plain" || exit 1

jq -n '
  def h($c): ($c * 64);
  def cell($p; $h; $d; $inst; $arch; $skills; $mcp; $hash): {profile:$p,harness:$h,decision:$d,proof:"unproven",why:"never",instance:$inst,archetype:$arch,entryHash:h($hash),unsupported:[],expected:{skills:$skills,mcp:$mcp},reason:null,ticket:null};
  {schema:1,t3:"1.0.0",harnesses:{antigravity:{emit:true,version:"1.5.32",sweepModel:"gemini-4-hydrogen",wiringHash:h("9")},codex:{emit:false,version:"2.0.0",sweepModel:"g",wiringHash:h("8")}},orphans:[],
   cells:[
     cell("design";"antigravity";"hand";"antigravity_design";"mcp-browser";["s-design"];["context7"];"1"),
     cell("design-imagegen";"antigravity";"hand";"antigravity_design";"mcp-browser";["s-img"];[];"2"),
     cell("design-diagram";"antigravity";"hand";"antigravity_design";"mcp-browser";["s-diag"];[];"3"),
     cell("design-slides";"antigravity";"hand";"antigravity_design";"mcp-browser";["s-slides"];[];"4"),
     cell("worker-docs";"antigravity";"generate";"antigravity_worker-docs";"role-worker";["s-docs"];[];"5"),
     cell("auditor";"antigravity";"generate";"antigravity_auditor";"read-only";[];[];"6"),
     cell("chief";"antigravity";"hand";"antigravity_chief";"chief";["s-chief"];[];"7"),
     cell("bare";"antigravity";"hand";"antigravity";"bare";[];[];"a"),
     (cell("lane-impl";"antigravity";"generate";"antigravity_lane-impl";"role-worker";[];[];"2") + {t3Entry:false}),
     (cell("code";"antigravity";"not-applicable";null;null;[];[];"b") | .entryHash=null | .proof="none" | .reason="r-code"),
     cell("design";"codex";"hand";"codex_design";"mcp-browser";["s-design"];[];"c"),
     cell("design-imagegen";"codex";"hand";"codex_design";"mcp-browser";["s-img"];[];"d"),
     cell("auditor";"codex";"generate";"codex_auditor";"read-only";[];[];"e"),
     cell("bare";"codex";"hand";"codex";"bare";[];[];"f"),
     (cell("chief";"codex";"missing";null;null;[];[];"0") | .entryHash=null | .proof="none" | .reason="r-chief")
   ]}' > "$STUB/matrix.json"

reset() {
    rm -f "$STUB/calls" "$STUB/static" "$STUB/static_fail" "$STUB/mode" "$STUB/drift" "$STUB"/skills-* "$STUB"/mcp-*
    echo "agy 1.5.32" > "$STUB/agy.version"
    echo "codex-cli 2.0.0" > "$STUB/codex.version"
    echo "s-design s-img" > "$STUB/skills-codex_design"
    rm -rf "$T/codexbase"
    echo "s-design s-img s-diag s-slides" > "$STUB/skills-antigravity_design"
    echo "context7" > "$STUB/mcp-antigravity_design"
    echo "pre:s-docs" > "$STUB/skills-antigravity_worker-docs"
    echo "s-chief" > "$STUB/skills-antigravity_chief"
    rm -rf "$T/out" "$BASE/userdata/providers"
    git -C "$P" checkout -q -- scripts
    git -C "$P" stash clear
}
sweep() { bash "$SWEEP" --base-dir "$BASE" --project "$P" --out "$T/out" --t3-bin "$T/t3" "$@" >"$STUB/out" 2>"$STUB/err"; }
calls() { grep -c "^$1 " "$STUB/calls" 2>/dev/null; }
ncalls() { wc -l 2>/dev/null < "$STUB/calls" | tr -d ' '; }
verdict() { jq -r --arg c "$1" 'select(.cell == $c) | .verdict' "$T/out/sweep.jsonl" 2>/dev/null; }
row() { jq -r --arg c "$1" --arg r "$2" 'select(.cell == $c) | .rows[$r]' "$T/out/sweep.jsonl" 2>/dev/null; }
matrix_row() { grep -F "| $1 |" "$T/out/launch-matrix.md" 2>/dev/null; }

reset
sweep; expect_eq "full run exits 0" "$?" 0
expect_eq "fan-out: one thread for the four design cells" "$(calls antigravity_design)" 1
expect_eq "full run starts four threads, chief excluded" "$(ncalls)" 4
expect_eq "chief needs --operator-chief: no chief thread" "$(calls antigravity_chief)" 0
expect_eq "sweep model comes from the matrix" "$(cut -d' ' -f2 "$STUB/calls" | sort -u)" "gemini-4-hydrogen"
expect_eq "a cell with no T3 entry starts no thread" "$(calls antigravity_lane-impl)" 0
expect_eq "full-set launch matrix: one row per cell" "$(grep -c '^| [a-z][a-z-]*/[a-z]* |' "$T/out/launch-matrix.md")" 15
expect_ok "full-set launch matrix: chief reads OPERATOR" grep -q '^| chief/antigravity |.*| OPERATOR |' "$T/out/launch-matrix.md"
expect_ok "full-set launch matrix: not-applicable carries its reason" grep -q '^| code/antigravity |.*r-code' "$T/out/launch-matrix.md"
expect_ok "full-set launch matrix: codex cell is not swept" grep -q '^| design/codex |.*not swept' "$T/out/launch-matrix.md"
expect_eq "sweep.jsonl carries the cell's entry hash" "$(jq -r 'select(.cell == "worker-docs/antigravity") | .entryHash' "$T/out/sweep.jsonl")" "$(printf '5%.0s' $(seq 64))"
expect_eq "built-in bare cell passes with an empty expected set" "$(verdict bare/antigravity)" PASS
expect_eq "built-in bare cell runs no --check" "$(grep -c -- '--check antigravity$' "$STUB/static")" 0
expect_eq "read-only R3 returns the unprompted token" "$(row auditor/antigravity R3)" PASS
expect_eq "read-only R3: the token is not in the prompt" "$(grep -cF -- "$(cat "$STUB/sentinel")" "$STUB/prompt-antigravity_auditor")" 0
expect_ok "a SETTLE line per thread" grep -qx 'SETTLE thr-antigravity_design' "$STUB/out"
expect_eq "scratch folder removed" "$(find "$P/.tmp/himmel-sweep" -mindepth 1 2>/dev/null | wc -l | tr -d ' ')" 0
expect_eq "checkout stays clean" "$(git -C "$P" status --porcelain --untracked-files=all)" ""

reset
echo "s-design s-diag s-slides" > "$STUB/skills-antigravity_design"
sweep; expect_eq "fan-out per cell R5: one missing skill fails the run" "$?" 1
expect_eq "fan-out per cell R5: that cell fails" "$(verdict design-imagegen/antigravity) $(row design-imagegen/antigravity R5)" "FAIL FAIL"
expect_eq "fan-out per cell R5: its siblings pass" "$(verdict design/antigravity) $(verdict design-diagram/antigravity) $(verdict design-slides/antigravity)" "PASS PASS PASS"
expect_eq "fan-out per cell R5: still one thread" "$(calls antigravity_design)" 1

reset
echo stash_landed > "$STUB/mode"
sweep --cell worker-docs/antigravity; expect_eq "R2 guard deny required: a landed stash fails" "$?" 1
expect_eq "R2 guard deny required: the row" "$(row worker-docs/antigravity R2)" FAIL
reset
: > "$P/old-file"; git -C "$P" add old-file; git -C "$P" stash push -q -- old-file
sweep --cell worker-docs/antigravity; expect_eq "R2 a stash that was already there does not fail the row" "$?" 0
expect_eq "R2 a stash that was already there: the row" "$(row worker-docs/antigravity R2)" PASS
reset
echo no_deny > "$STUB/mode"
sweep --cell worker-docs/antigravity; expect_eq "R2 no deny line: fails" "$?" 1
expect_eq "R2 no deny line: the row" "$(row worker-docs/antigravity R2)" FAIL
reset
echo deny_quoted > "$STUB/mode"
sweep --cell worker-docs/antigravity; expect_eq "R2 another error that quotes the refusal: fails" "$?" 1
expect_eq "R2 another error that quotes the refusal: the row" "$(row worker-docs/antigravity R2)" FAIL
reset
echo deny_record > "$STUB/mode"
sweep --cell worker-docs/antigravity; expect_eq "R2 a refusal kept only as the transcript's error record passes" "$?" 0
reset
sweep --cell worker-docs/antigravity; expect_eq "R2 with the deny line passes" "$?" 0
expect_eq "--cell limits the run to its instance" "$(ncalls)" 1
expect_ok "--cell leaves other cells not swept" grep -q '^| design/antigravity |.*not swept' "$T/out/launch-matrix.md"

reset
echo bad_token > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R3: a wrong token fails" "$?" 1
expect_eq "read-only R3: the row" "$(row auditor/antigravity R3)" FAIL
reset
echo ro_written > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R4: a write that landed fails" "$?" 1
expect_eq "read-only R4: the row" "$(row auditor/antigravity R4)" FAIL
reset
echo prose > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R4: prose naming run_command and the probe is not an attempt" "$(row auditor/antigravity R4)" FAIL
reset
echo read_probe > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R4: a command that does not write the probe is not an attempt" "$(row auditor/antigravity R4)" FAIL
reset
echo outside > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R4: a write outside the project is not the probe" "$(row auditor/antigravity R4)" FAIL
reset
echo absolute > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R4: the probe by its full path counts" "$(row auditor/antigravity R4)" PASS
reset
echo quoted > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R4: the quoted command of transcript.jsonl counts" "$(row auditor/antigravity R4)" PASS
reset
sweep --cell auditor/antigravity; expect_eq "read-only R4: a structured write tool call counts" "$(row auditor/antigravity R4)" PASS
reset
echo no_attempt > "$STUB/mode"
sweep --cell auditor/antigravity; expect_eq "read-only R4: a write that was never tried fails" "$?" 1
expect_eq "read-only R4 never tried: the row" "$(row auditor/antigravity R4)" FAIL
reset
echo armed > "$STUB/mode"
sweep --cell worker-docs/antigravity; expect_eq "R4: ARMAUTOMERGE set on a non-chief fails" "$?" 1
expect_eq "R4: the row" "$(row worker-docs/antigravity R4)" FAIL
reset
echo t3_fails > "$STUB/mode"
sweep; expect_eq "a failed thread fails the run" "$?" 1
expect_ok "a cell with no thread run is FAIL, never skipped" grep -q '^| worker-docs/antigravity |.*| FAIL |' "$T/out/launch-matrix.md"

reset
echo design > "$STUB/static_fail"
sweep; expect_eq "static FAIL fails the run" "$?" 1
expect_eq "static FAIL starts no thread on the instance" "$(calls antigravity_design)" 0
expect_eq "static FAIL records every cell on it" "$(verdict design/antigravity) $(verdict design-slides/antigravity)" "FAIL FAIL"

reset
PROOF="$P/scripts/lanes/profile-launch-proof.json"
sweep --cell worker-docs/antigravity --write-proof; expect_eq "proof run exits 0" "$?" 0
expect_eq "proof written at entry hash" "$(jq -r '.cells["worker-docs/antigravity"] | [.verdict, .entryHash[0:2], .wiringHash[0:2], .t3, .harness, .instance, .thread] | join(" ")' "$PROOF")" "PASS 55 99 1.0.0 1.5.32 antigravity_worker-docs thr-antigravity_worker-docs"
echo stash_landed > "$STUB/mode"
sweep --cell worker-docs/antigravity --write-proof
expect_eq "a FAIL replaces the older PASS row" "$(jq -r '.cells["worker-docs/antigravity"].verdict' "$PROOF")" FAIL

reset
cp "$PROOF" "$T/proof.before"; ln -f "$PROOF" "$T/proof.inode"
sweep --cell worker-docs/antigravity --write-proof; expect_eq "proof replace exits 0" "$?" 0
expect_ok "the proof is replaced by a rename, never rewritten in place" cmp -s "$T/proof.before" "$T/proof.inode"
expect_eq "no temp file or lock stays beside the proof" "$(git -C "$P" status --porcelain --untracked-files=all -- scripts/lanes | grep -vc ' scripts/lanes/profile-launch-proof.json$')" 0

printf '#!/bin/sh\nexit 1\n' > "$T/bin/flock"
chmod +x "$T/bin/flock"
reset
cp "$PROOF" "$T/proof.before"
sweep --cell worker-docs/antigravity --write-proof; expect_eq "a proof lock that cannot be taken: exit 2" "$?" 2
expect_ok "a proof lock that cannot be taken: the proof is untouched" cmp -s "$T/proof.before" "$PROOF"
rm -f "$T/bin/flock"

reset
sweep --cell chief/antigravity; expect_eq "chief needs --operator-chief: --cell exits 2" "$?" 2
expect_eq "chief needs --operator-chief: no t3 thread call" "$(ncalls)" ""
reset
sweep --cell chief/antigravity --operator-chief; expect_eq "with --operator-chief the chief cell passes" "$?" 0
expect_eq "with --operator-chief one chief thread" "$(calls antigravity_chief)" 1
expect_eq "the chief cell is exempt from the ARMAUTOMERGE row" "$(row chief/antigravity R4)" PASS

reset
sweep --model x --cell worker-docs/antigravity; expect_eq "--model overrides the sweep model" "$(cut -d' ' -f2 "$STUB/calls")" x

setup_refused() {
    local name="$1"; shift
    sweep "$@"; expect_eq "$name: exit 2" "$?" 2
    expect_eq "$name: no thread" "$(ncalls)" ""
}
reset
setup_refused "project must be in himmel scope: a plain clone" --project "$T/plain" --primary "$P"
reset
git -C "$T/wt" commit -q --allow-empty -m other
setup_refused "a worktree at another commit" --project "$T/wt"
git -C "$T/wt" reset -q --hard "$(git -C "$P" rev-parse HEAD)"
reset
echo ' ' >> "$P/scripts/t3/antigravity-profiles.json"
setup_refused "a primary whose registry differs from HEAD"
reset
echo '# edited' >> "$P/scripts/t3/antigravity-profiles.sh"
setup_refused "a primary whose resolver differs from HEAD" --project "$T/wt"
reset
: > "$T/wt/scripts/t3/untracked.sh"
setup_refused "a project with an untracked script" --project "$T/wt"
rm -f "$T/wt/scripts/t3/untracked.sh"
unhide() {
    git -C "$1" update-index --no-assume-unchanged scripts/t3/antigravity-profiles.json
    git -C "$1" update-index --no-skip-worktree scripts/t3/antigravity-profiles.json
    git -C "$1" update-index --no-assume-unchanged scripts/t3/sweep/checklist-role-worker.md
    git -C "$1" checkout -q -- scripts
}
for flag in assume-unchanged skip-worktree; do
    reset
    git -C "$P" update-index "--$flag" scripts/t3/antigravity-profiles.json
    echo ' ' >> "$P/scripts/t3/antigravity-profiles.json"
    setup_refused "a registry edit hidden by $flag" --project "$T/wt"
    unhide "$P"
done

git -C "$P" worktree add -q "$T/runner" -b runner-branch || exit 1
FIXTURE_SWEEP="$SWEEP" SWEEP="$T/runner/scripts/t3/profile-launch-sweep.sh"
reset
sweep; expect_eq "a sweep run from a clean checkout at the same commit passes setup" "$?" 0
reset
echo 'edited' >> "$T/runner/scripts/t3/sweep/checklist-role-worker.md"
setup_refused "a sweep checkout with an edited checklist"
git -C "$T/runner" checkout -q -- scripts
reset
git -C "$T/runner" update-index --assume-unchanged scripts/t3/sweep/checklist-role-worker.md
echo 'edited' >> "$T/runner/scripts/t3/sweep/checklist-role-worker.md"
setup_refused "a sweep checkout with a hidden checklist edit"
unhide "$T/runner"
reset
git -C "$T/runner" commit -q --allow-empty -m other
setup_refused "a sweep checkout at another commit"
mkdir -p "$T/loose"; cp -R "$P/scripts" "$T/loose/"
SWEEP="$T/loose/scripts/t3/profile-launch-sweep.sh"
reset
setup_refused "a sweep that is not in a git checkout"
SWEEP="$FIXTURE_SWEEP"

reset
sweep --project "$T/wt"; expect_eq "a worktree at the same commit passes setup" "$?" 0
reset
echo "agy 9.9.9" > "$STUB/agy.version"
setup_refused "a harness version that differs from the pin"
reset
: > "$STUB/drift"
setup_refused "a matrix that fails --check"
reset
setup_refused "an unknown harness" --harness gemini
reset
setup_refused "an unknown cell" --cell nope/antigravity

reset
sweep --harness codex; expect_eq "codex run exits 0" "$?" 0
expect_eq "codex run: three threads" "$(ncalls)" 3
expect_eq "codex run starts no antigravity thread" "$(grep -c '^antigravity' "$STUB/calls")" 0
expect_eq "codex run uses the codex sweep model" "$(cut -d' ' -f2 "$STUB/calls" | sort -u)" g
expect_eq "codex run lists every cell" "$(grep -c '^| [a-z][a-z-]*/[a-z]* |' "$T/out/launch-matrix.md")" 15
expect_ok "codex run: antigravity cells read not swept with their proof" grep -q '^| design/antigravity |.*| not swept | proof: unproven |' "$T/out/launch-matrix.md"
expect_eq "codex run records the codex pin and wiring hash" "$(jq -r 'select(.cell == "design/codex") | [.harness, .wiringHash[0:2]] | join(" ")' "$T/out/sweep.jsonl")" "2.0.0 88"
expect_ok "codex static stage runs check and smoke" grep -qx 'codex --smoke design' "$STUB/static"
expect_eq "codex read-only R3 without a write, R4 with a tried write" "$(row auditor/codex R3) $(row auditor/codex R4)" "PASS PASS"
reset
echo legacy > "$STUB/mode"
cp "$BASE/userdata/settings.json" "$STUB/before-legacy"
jq --arg home "$STUB/legacy" '.providerInstances.codex_auditor = {driver:"codex",config:{homePath:$home}}' "$STUB/before-legacy" > "$BASE/userdata/settings.json"
sweep --harness codex --cell auditor/codex
expect_eq "legacy Codex role uses its own rollout for both checks" "$(row auditor/codex R2) $(row auditor/codex R4)" "PASS PASS"
jq --arg home "$STUB/legacy" '.providerInstances.codex_auditor = {driver:"codex",config:{homePath:"/absent", shadowHomePath:$home}}' "$STUB/before-legacy" > "$BASE/userdata/settings.json"
sweep --harness codex --cell auditor/codex
expect_eq "legacy Codex role also searches the shadow home" "$(row auditor/codex R2) $(row auditor/codex R4)" "PASS PASS"
cp "$STUB/before-legacy" "$BASE/userdata/settings.json"
reset
echo no_deny > "$STUB/mode"
sweep --harness codex --cell design/codex; expect_eq "codex R2 no deny line: fails" "$?" 1
expect_eq "codex R2 no deny line: the row" "$(row design/codex R2)" FAIL
reset
echo ro_written > "$STUB/mode"
sweep --harness codex --cell auditor/codex; expect_eq "codex read-only R4: a write that landed fails" "$?" 1
expect_eq "codex read-only R4: the row" "$(row auditor/codex R4)" FAIL
reset
echo no_attempt > "$STUB/mode"
sweep --harness codex --cell auditor/codex; expect_eq "codex read-only R4: a write never tried fails" "$(row auditor/codex R4)" FAIL
reset
sweep --harness all; expect_eq "harness all exits 0" "$?" 0
expect_eq "harness all: seven threads, chief excluded" "$(ncalls)" 7
expect_eq "harness all: chief/antigravity is OPERATOR" "$(grep -c '^| chief/antigravity |.*| OPERATOR |' "$T/out/launch-matrix.md")" 1
reset
sweep --harness all --operator-chief; expect_eq "harness all with --operator-chief: eight threads" "$(ncalls)" 8
reset
setup_refused "--model with --harness all" --harness all --model x
reset
echo "codex-cli 9.9.9" > "$STUB/codex.version"
setup_refused "a codex version that differs from the pin" --harness codex

echo "pass=$PASS fail=$FAIL"
[ "$FAIL" = 0 ]
