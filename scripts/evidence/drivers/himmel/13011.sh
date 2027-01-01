#!/usr/bin/env bash
# evidence: the project table's own entry before a shell command asks a placed program that matches the pin, and runs today's chain, refusals included, without one and after the off command. Still held: every wired check is read without an unresolved source statement, with phase-entry.sh counted as a launcher that judges no call. Still held: before an ordinary shell command the changed plugin checks start no more of the fifteen counted tools than the number named here, and they give the same answer to every call tried here: allowed or refused. Still held: the generated pin file is an ordinary shell value file: its first line names the shell, each value is exported, and the wrapper and the switch command take that form. Still held: the hook table is generated from today's: only the listed entries get a new command, which carries today's command word for word, and that entry runs today's command once on each fault of the himmel runtime tried here, except when that runtime has removed the kept call: then today's command does not run. Before a command it refuses when the wrapper cannot answer. The Go core runs a check that matches its pinned version, refuses one that changed, finds the same helper files for every shell script under core and scripts as today's runner, judges a session's record as that runner does, and its registry loader and schema refuse a guard of an unknown tier. The write guard, called directly because no hook list starts it, refuses a write, a redirect and a copy into the program's folder, and the program's off command. Reading the folder, the state command and a test's own home go through. A later call of a program already proven in the session starts at most six of the counted programs in the wrapper, on Linux, and a pin file changed after it still runs today's command.
# verify: fix
# mutate: scripts/himmel/phase-entry.sh::! noted || return 0
# billed-exempt: local Go tests with the standard library only; the commands given to the plugin checks are hook input text and none of them is run
# not-shown: the real runtime in a live session, because no program is placed until the switch-on command runs and the shell entry is tried here with a stand-in program (https://docs.anthropic.com/en/docs/claude-code/hooks); the dispatcher, telemetry and other platforms, which run in Core CI; the Go program's own reading of the pin file, whose tests need outside Go modules and run in Core CI; and macOS. Requires Go from core/go.mod, Node and Git. Also not shown for the plugin checks: the time saved on a busy computer and a live session with the installed plugins.
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -d core/internal/integrity ] || fail "no core/internal/integrity at this ref"
for tool in go node git jq; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
w="$(mktemp -d "${TMPDIR:?}/ev-13011.XXXXXX")" || { echo "setup: no scratch directory"; exit 2; } # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w" 2>/dev/null' EXIT
bad=""

run() {
    local suite=$1 prefix=$2 row rc
    shift 2
    [ -f "$suite" ] || { echo "EVIDENCE-CLAIM fails: suite-absent"; exit 1; }
    TMPDIR="$w" bash "$suite" 2>&1 | tee "$w/out" | while IFS= read -r row; do printf '   | %s\n' "$row"; done
    rc=${PIPESTATUS[0]}
    for row in "$@"; do
        if grep -qxF "$prefix$row" "$w/out"; then echo "   ok: $row"; else bad="$bad row"; echo "   MISSING: $row"; fi
    done
    echo "== $suite exit $rc"
    [ "$rc" = 0 ] || { bad="$bad $suite-rc$rc"; echo "   failed checks: $(grep -c '^FAIL ' "$w/out")"; }
}

echo "== the table's own shell entry asks a placed program, and today's chain holds without one"
entry=$(jq -r '.hooks.PreToolUse[].hooks[].command | select(contains("PreToolUse shell-chain "))' .claude/settings.json)
[ -n "$entry" ] || fail "the table's shell entry does not ask a program"
copy="$w/switch" made="$w/switch-home"
mkdir -p "$copy/.claude" "$made" || fail "no scratch directory"
cp -R scripts "$copy/" || fail "cannot copy scripts"
cp .claude/settings.json "$copy/.claude/" || fail "cannot copy the table"
cat >"$w/stand-in" <<'STAND'
#!/bin/sh
echo asked >>"$HOME/asked"
while [ $# -gt 1 ]; do [ "$1" != --report ] || report=$2; shift; done
cd "$CLAUDE_PROJECT_DIR" && cd scripts/himmel/phase || exit 1
sed 's/^/ran /' shell-chain.checks >"$report"
echo allow >>"$report"
STAND
chmod +x "$w/stand-in"
sum=$({ sha256sum "$w/stand-in" 2>/dev/null || shasum -a 256 "$w/stand-in"; } | cut -d ' ' -f 1)
sed "s/^export PHASE_PIN_PROGRAM=.*/export PHASE_PIN_PROGRAM=$sum/" scripts/hooks/lib/phase-pin.sh >"$w/pin.stand-in" || fail "cannot pin the stand-in"
mv "$w/pin.stand-in" "$copy/scripts/hooks/lib/phase-pin.sh" || fail "cannot place the stand-in's pin"
git -C "$copy" init -q || fail "git init of the copy"
git -C "$copy" add -A || fail "git add of the copy"
git -C "$copy" -c user.name=ev -c user.email=evidence@invalid commit -qm copy --no-verify || fail "cannot commit the copy"
refused="git push --force origin main"
session() { (cd "$copy" && env HOME="$made" CLAUDE_PROJECT_DIR="$copy" "$@"); }
printf '%s' '{"session_id":"ev","hook_event_name":"SessionStart","source":"startup"}' |
    session bash scripts/hooks/record-hook-integrity.sh >/dev/null 2>&1
shell_entry() {
    local want=$1 asked=$2 command=$3 label=$4 rc got
    rm -f "$made/asked"
    jq -nc --arg c "$command" --arg d "$copy" '{session_id:"ev",hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,tool_use_id:"t1",tool_input:{command:$c}}' |
        session sh -c "$entry" >/dev/null 2>&1
    rc=$?
    got=0
    [ ! -f "$made/asked" ] || got=$(($(wc -l <"$made/asked")))
    echo "   $label, $command: exit $rc, asked $got"
    [ "$rc $got" = "$want $asked" ] || fail "$label, $command: exit $rc and asked $got, not $want and $asked"
}
shell_entry 0 0 "ls" "no program placed"
shell_entry 2 0 "$refused" "no program placed"
session bash scripts/himmel/phase-program.sh on "$w/stand-in" "$sum" >/dev/null || fail "the switch command refused the pinned program"
shell_entry 0 1 "ls" "program placed"
dot=.
grep -qx 'entry=shell-chain' "$made/${dot}himmel/log/answered.log" || fail "the program's answer was not taken"
session bash scripts/himmel/phase-program.sh off || fail "the off command failed"
shell_entry 0 0 "ls" "switched off"
shell_entry 2 0 "$refused" "switched off"

echo "== the written pin file is a shell value file, and the wrapper takes that form alone"
node scripts/himmel/go-phase.mjs --with-chain --list /dev/null --hooks-out "$w/hooks.json" --index-dir "$w/index" \
    --pin-out "$w/pin.sh" --program-sha256 "$(printf '0%.0s' {1..64})" >"$w/out" 2>&1 || { cat "$w/out"; fail "the generator failed"; }
[ -f "$w/pin.sh" ] || fail "the generator wrote no pin file"
[ "$(head -n 1 "$w/pin.sh")" = "# shellcheck shell=bash" ] || fail "the first line of the pin file does not name the shell"
values=$(sed 1d "$w/pin.sh" | wc -l)
[ "$values" -gt 0 ] && [ "$(sed 1d "$w/pin.sh" | grep -c '^export PHASE_PIN_')" -eq "$values" ] || fail "a value of the pin file is not exported"
handed=$(env -i PATH="$PATH" BASH_ENV="$w/pin.sh" bash -c env | grep -c '^PHASE_PIN_')
[ "$handed" -eq "$values" ] || fail "a shell that reads the pin file hands on $handed of its $values values"
eval "$(sed -n -e '/^this_system() {/,/^}/p' -e '/^pin_program() {/,/^}/p' scripts/himmel/phase-entry.sh)"
takes() { name=shell-chain pin_program "$1" >/dev/null 2>&1; }
takes "$w/pin.sh" || fail "the wrapper does not take the written pin file"
sed 1d "$w/pin.sh" >"$w/pin.unnamed"
! takes "$w/pin.unnamed" || fail "the wrapper takes a pin file without the line that names the shell"
sed 's/^export //' "$w/pin.sh" >"$w/pin.plain"
! takes "$w/pin.plain" || fail "the wrapper takes a pin file whose values are not exported"
echo "   ok: $values values, each exported"

echo "== the generated table, and nothing outside the list"
run scripts/himmel/test-go-phase.sh "ok   " \
    "without the wrappers the table is today's byte for byte" \
    "the listed entries are wrapped" \
    "the wirer reads the wrapped table as today's" \
    "each listed index holds today's entry, and nothing else changed" \
    "a change outside the list is named"

echo "== the chain before a shell command"
chain=(
    "the new command carries today's chain word for word, with its time limit"
    "the index holds every check of the chain, in today's order"
    "wrapper file missing: refused, with the file and the restoring command in one line"
    "wrapper killed by a signal: refused"
)
chain+=(
    "a wrapper that ends 0 without the checks-ran ending (''): refused and said"
    "an ordinary call with the checks-ran ending: allowed"
    "a bash of the project does not answer (proj/bin)"
    "a bash of the project does not answer (linked)"
    "no bash on the path: the standard folders' bash answers"
)
if [ "$(id -u)" = 0 ]; then
    echo "   left out: wrapper not readable: refused (root reads any file)"
else
    chain+=("wrapper not readable: refused")
fi
run scripts/himmel/test-go-chain.sh "ok   " "${chain[@]}"

echo "== a fault runs today's command, a clean answer does not"
lean=("a pin file changed after the note: today's command ran once")
if [ "$(uname -s)" = Linux ] && [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
    lean+=(
        "a later call of the proven program: no git, jq, sha, awk or sleep"
        "a later call of the proven program: at most 6 counted programs"
    )
fi
run scripts/himmel/test-phase-entry.sh "ok - " \
    "${lean[@]}" \
    "no program file: today's command ran once" \
    "fault killed: today's command ran once" \
    "fault hang: today's command ran once" \
    "fault half: today's command ran once" \
    "clean allow, no output: today's command did not run" \
    "fault one_check_short: today's command ran once" \
    "PreToolUse clean refusal: exit 2" \
    "time over: the log says so"

echo "== the program's on and off command"
run scripts/himmel/test-phase-program.sh ""

[ -z "$bad" ] || fail "$bad"

echo "== the Go core"
sandbox="$w/core-ev"
mkdir "$sandbox" || fail "no sandbox"
cp -R core scripts "$sandbox/" || fail "cannot copy core and scripts"
git -C "$sandbox" init -q || fail "git init"
git -C "$sandbox" add core scripts || fail "git add"

gotests() {
    local pkg=$1 out rc name
    shift
    (cd "$sandbox/core" && GOTOOLCHAIN=local GOPROXY=off go test -gcflags=runtime=-dwarf=false -run '^$' "$pkg") >"$w/build" 2>&1 ||
        { cat "$w/build"; echo "setup: $pkg does not build"; exit 2; }
    out=$(cd "$sandbox/core" && GOTOOLCHAIN=local GOPROXY=off go test -gcflags=runtime=-dwarf=false -count=1 -v \
        -run "^($(IFS='|'; echo "$*"))\$" "$pkg" 2>&1)
    rc=$?
    [ "$rc" -eq 0 ] || { printf '%s\n' "$out"; fail "go test $pkg ended with $rc"; }
    for name in "$@"; do
        case "$out" in *"--- PASS: $name "*) ;; *) printf '%s\n' "$out"; fail "no pass line for $name" ;; esac
    done
    case "$out" in *"--- SKIP"*) fail "a test was skipped" ;; esac
    echo "passed: $# tests, ${pkg##*/}"
}

gotests ./internal/integrity TestCleanMemberPasses TestTamperedGuardDenies TestTamperedSourcedLibDenies TestClosureParityWithNode TestSessionRecordVerdictAsTheRunner
copy=$sandbox sandbox=$PWD
gotests ./internal/integrity TestWiredChecksAreRead
sandbox=$copy
gotests ./internal/config TestDecodeRegistryRefusesUnknownTierAndMode
(cd "$sandbox/core/internal/dispatch" && node -e '
const item = require("./schema/registry.json").properties.guards.items;
const valid = (g) => item.required.every((k) => k in g) &&
  Object.entries(item.properties).every(([k, p]) => !(k in g) || !p.enum || p.enum.includes(g[k]));
const guard = { id: "a", tier: "hard", defaultMode: "enforce", allowedModes: ["enforce"] };
if (JSON.stringify([...(item.properties.tier?.enum ?? [])].sort()) !== JSON.stringify(["hard", "workflow"])) throw new Error("the guard tiers are not hard and workflow");
if (!valid(guard)) throw new Error("a complete guard is refused");
if (valid({ ...guard, tier: "other" })) throw new Error("a guard of an unknown tier is accepted");
') || fail "the registry schema does not hold the guard tiers"

echo "== the write guard, called directly, refuses calls that place, change or switch the program"
sandbox=$(cd "$sandbox" && pwd -P) || fail "no sandbox path"
made="$sandbox/home"
dot=.
phase="$made/${dot}himmel/phase"
mkdir -p "$phase" "$sandbox/own" || fail "no made-up home"
guard() {
    local want=$1 label=$2 payload=$3 rc
    printf '%s' "$payload" | HOME="$made" bash scripts/hooks/block-himmel-config-writes.sh >/dev/null 2>&1
    rc=$?
    echo "   $label: exit $rc"
    [ "$rc" = "$want" ] || fail "$label: exit $rc, not $want"
}
shell_call() { jq -nc --arg c "$1" '{tool_name:"Bash",tool_input:{command:$c}}'; }
prog=scripts/himmel/phase-program.sh
guard 2 "Write into the folder" "$(jq -nc --arg p "$phase/himmel" '{tool_name:"Write",tool_input:{file_path:$p}}')"
guard 2 "redirect into the folder" "$(shell_call "echo x > $phase/live")"
guard 2 "copy into the folder" "$(shell_call "cp built $phase/himmel")"
guard 2 "off on the real home" "$(shell_call "bash $prog off")"
guard 0 "read the record" "$(shell_call "cat $phase/placed")"
guard 0 "state" "$(shell_call "bash $prog state")"
guard 0 "on in a test's own home" "$(shell_call "HOME=$sandbox/own bash $prog on built 0000")"

echo "== the plugin checks before a shell command"
tree=$PWD
mkdir -p "$w/shim" "$w/user/.claude/plugins" "$w/proj/.claude" "$w/wired/.claude" || { echo "setup: no scratch directory"; exit 2; }
for tool in jq tr grep sed cat cut head tail dirname basename git awk uname date wc; do
    real=$(command -v "$tool") || continue
    printf '#!/bin/sh\necho %s >>"%s/log"\nexec %s "$@"\n' "$tool" "$w" "$real" >"$w/shim/$tool" || exit 2
    chmod +x "$w/shim/$tool" || exit 2
done

printf '{"plugins":{"himmel-ops@himmel":[{"scope":"user"}]}}\n' >"$w/user/.claude/plugins/installed_plugins.json"
printf '{"enabledPlugins":{"himmel-ops@himmel":true}}\n' >"$w/user/.claude/settings.json"
printf '{}\n' >"$w/proj/.claude/settings.json"
printf '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash block-infra-destroy.sh"}]}]}}\n' >"$w/wired/.claude/settings.json"
: >"$w/wired/block-infra-destroy.sh"
for dir in "$w/proj" "$w/wired"; do
    git init -q "$dir" || { echo "setup: git init"; exit 2; }
done

translate="$PWD/marketplace/plugins/himmel-guard/hooks/translate-tool-call.sh"
destroy="$PWD/marketplace/plugins/himmel-guard/hooks/fences/hooks/block-infra-destroy.sh"

answer() {
    local project=$1 command=$2 payload
    shift 2
    payload=$(jq -cn --arg c "$command" --arg d "$w/$project" '{session_id:"ev",hook_event_name:"PreToolUse",tool_name:"Bash",cwd:$d,tool_input:{command:$c}}')
    : >"$w/log"
    (cd "$w/$project" && printf '%s' "$payload" |
        HOME="$w/user" CLAUDE_PROJECT_DIR="$w/$project" PATH="$w/shim:$PATH" env -u CLAUDE_CONFIG_DIR bash "$@" >/dev/null 2>&1)
    rc=$?
    starts=$(wc -l <"$w/log")
}

bad=""
counted() {
    local name=$1 limit=$2
    shift 2
    answer proj "ls -la" "$@"
    echo "$name: $starts programs started (limit $limit), exit $rc"
    [ "$rc" = 0 ] || bad="$bad $name-exit-$rc"
    [ "$starts" -le "$limit" ] || bad="$bad $name-$starts-over-$limit"
}
tried() {
    local name=$1 want=$2 project=$3 command=$4
    shift 4
    answer "$project" "$command" "$@"
    echo "$name, $command: exit $rc"
    [ "$rc" = "$want" ] || bad="$bad $name-exit-$rc-not-$want"
}

echo "== programs started before an ordinary command"
counted graphify 6 "$tree/scripts/hooks/block-graphify-egress.sh"
counted merged-commit 2 "$tree/scripts/hooks/block-merged-pr-commit.sh"
counted codex-exec 3 "$tree/scripts/hooks/block-rogue-codex-exec.sh"
counted plugin-wrapper 17 "$translate" --himmel-skip "$destroy"

echo "== the answers"
tried graphify 2 proj "graphify extract ." "$tree/scripts/hooks/block-graphify-egress.sh"
tried codex-exec 2 proj "codex exec --dangerously-bypass-approvals-and-sandbox hello" "$tree/scripts/hooks/block-rogue-codex-exec.sh"
tried codex-exec 2 proj "Codex exec --dangerously-bypass-approvals-and-sandbox hello" "$tree/scripts/hooks/block-rogue-codex-exec.sh"
tried codex-exec 0 proj "command -v codex exec" "$tree/scripts/hooks/block-rogue-codex-exec.sh"
tried merged-commit 0 proj "git commit -m x" "$tree/scripts/hooks/block-merged-pr-commit.sh"
tried plugin-wrapper 2 proj "terraform destroy -auto-approve" "$translate" --himmel-skip "$destroy"
tried plugin-wrapper 0 proj "terraform plan" "$translate" --himmel-skip "$destroy"
tried project-has-the-check 0 wired "terraform destroy -auto-approve" "$translate" --himmel-skip "$destroy"
rm "$w/wired/block-infra-destroy.sh" || { echo "setup: cannot remove the sample check"; exit 2; }
tried project-names-a-missing-check 2 wired "terraform destroy -auto-approve" "$translate" --himmel-skip "$destroy"
live="$tree/scripts/hooks/block-edit-live-settings.sh"
tried finished-heredoc 0 proj $'cat > notes.txt <<\'EOF\'\na line on .claude/settings.json\nEOF' "$live"
tried unfinished-heredoc 2 proj $'cat > notes.txt <<\'EOF\'\na line on .claude/settings.json' "$live"

[ -z "$bad" ] || fail "${bad# }"
echo "EVIDENCE-CLAIM holds"
