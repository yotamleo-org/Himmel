#!/usr/bin/env bash
# evidence: the Go core runs a check that matches its pinned version, refuses one that changed, finds the same helper files for every shell script as today's runner, and its registry loader and schema refuse a guard of an unknown tier. A session cannot write into the program's folder or switch the program off; reading the folder, the state command and a test's own home go through.
# verify: fix
# mutate: scripts/hooks/block-himmel-config-writes.sh::phase_home_made_up "$made" ||
# billed-exempt: local Go tests with the standard library only
# not-shown: the dispatcher, telemetry and other platforms, which run in Core CI. Requires Go from core/go.mod, Node and Git. (https://github.com/yotamleo-org/Himmel)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
[ -d core/internal/integrity ] || fail "no core/internal/integrity at this ref"
for tool in go node git jq; do
    command -v "$tool" >/dev/null 2>&1 || { echo "setup: $tool is required" >&2; exit 2; }
done
sandbox=$(mktemp -d "${TMPDIR:-.}/core-ev.XXXXXX") || fail "no sandbox"  # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$sandbox"' EXIT

cp -R core scripts "$sandbox/" || fail "cannot copy core and scripts"
git -C "$sandbox" init -q || fail "git init"
git -C "$sandbox" add core scripts || fail "git add"

gotests() {
    local pkg=$1 out rc name
    shift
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

gotests ./internal/integrity TestCleanMemberPasses TestTamperedGuardDenies TestTamperedSourcedLibDenies TestClosureParityWithNode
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

echo "== a session cannot place, change or switch the program"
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

echo "EVIDENCE-CLAIM holds"
