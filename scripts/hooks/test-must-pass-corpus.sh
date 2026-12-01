#!/usr/bin/env bash
# The must-pass command corpus: every row of fixtures/must-pass-commands.tsv is
# fed to the REAL wired PreToolUse Bash hooks through scripts/guardrails/hook-probe.mjs,
# in a scratch PRIMARY checkout, a linked WORKTREE of it, or a SCRATCH directory.
#
# A row whose denier is `-` must come back PROBE ALLOW. A row with a denier
# (every `pending` row, which is a wrong refusal this suite records, and every
# control) must come back PROBE DENY with that guard as the ONLY one that denied.
# Row W0 checks fixtures/bash-chain-base-order.txt against the wiring: each name
# is in exactly one Bash handler of .claude/settings.json.
#
# The probe never runs a probed command: it only appears as a string in the payload.
# Hooks run with a scratch HOME and HIMMEL_REPO = the scratch PRIMARY.
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_CONFIG GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS
for git_local_var in $(git rev-parse --local-env-vars); do unset "$git_local_var"; done
unset GIT_TEMPLATE_DIR
unset EDIT_ON_MAIN_OK EDIT_LIVE_SETTINGS_OK

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
PROBE="$REPO_ROOT/scripts/guardrails/hook-probe.mjs"
SETTINGS="$REPO_ROOT/.claude/settings.json"
TSV="$REPO_ROOT/scripts/hooks/fixtures/must-pass-commands.tsv"
ORDER="$REPO_ROOT/scripts/hooks/fixtures/bash-chain-base-order.txt"

if [ ! -f "$SETTINGS" ]; then
    echo "SKIP: $SETTINGS is absent (public mirror); the corpus judges the wired hooks"
    exit 0
fi
for f in "$PROBE" "$TSV" "$ORDER"; do
    if [ ! -f "$f" ]; then
        echo "FAIL: $f not found"
        exit 1
    fi
done

# shellcheck disable=SC1091
. "$REPO_ROOT/scripts/lib/fixture-tempdir.sh"

failures=0
rows=0
ok() { printf '  ok    %s\n' "$1"; }
bad() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

TMP="$(fixture_mktemp_dir)" || exit 1
trap 'rm -rf "$TMP"' EXIT
case "$TMP" in
    *[!A-Za-z0-9_./-]*)
        echo "FAIL: the temp root '$TMP' holds a character outside A-Za-z0-9_./-; the rows substitute it unquoted"
        exit 1 ;;
esac

PRIMARY="$TMP/primary"
WORKTREE="$PRIMARY/.claude/worktrees/wt"
SCRATCH="$TMP/scratch"
SHOME="$TMP/home"
mkdir -p "$PRIMARY" "$SCRATCH" "$SHOME"

stub() {
    mkdir -p "$(dirname "$PRIMARY/$1")"
    printf '#!/usr/bin/env bash\n# stub for the must-pass corpus\n%s\n' "${2:-}" > "$PRIMARY/$1"
}
stub scripts/handover/chief-kit/tick.sh
stub scripts/handover/chief-kit/go.sh
stub scripts/handover/chief-kit/test-tick.sh
stub scripts/handover/a.sh '--settings x'
stub scripts/lanes/a.sh '--settings x'
stub scripts/lib/a.sh '--settings x'
stub scripts/hooks/guard-identical-denied-retry.sh
stub scripts/hooks/read-clamp.sh
stub scripts/hooks/block-git-stash.sh 'jq'
stub scripts/hooks/block-read-secrets.sh 'jq'
stub scripts/hooks/guard-bus-store.sh 'bus_root=x'
stub scripts/hooks/guard-relay-writes.sh 'INBOX=x'
stub scripts/hooks/test-read-clamp.sh
stub scripts/jira/dist/index.js
printf '# hooks\nsettings.json is wired by the wirer\n' > "$PRIMARY/scripts/hooks/CLAUDE.md"
printf "const MUST_RUN_CHAIN_MEMBERS = new Set();\n" > "$PRIMARY/scripts/hooks/run-hook-with-bash.js"
mkdir -p "$PRIMARY/.claude"
printf '{"hooks":{"PreToolUse":[]}}\n' > "$PRIMARY/.claude/settings.json"

mkdir -p "$SCRATCH/memory" "$SCRATCH/specs/designs" "$SCRATCH/specs/plans" "$SCRATCH/audit" \
    "$SCRATCH/docs" "$SCRATCH/d" "$SCRATCH/repo/scripts/hooks"
printf 'index\n' > "$SCRATCH/memory/MEMORY.md"
printf 'a\n' > "$SCRATCH/memory/a.md"
printf 'b\n' > "$SCRATCH/memory/b.md"
printf 'a x\n' > "$SCRATCH/audit/data.py"
printf 'a note on settings.json\n' > "$SCRATCH/docs/permissions.md"
printf '#!/usr/bin/env bash\n' > "$SCRATCH/d/launch-N1a.sh"
printf '#!/usr/bin/env bash\n' > "$SCRATCH/repo/scripts/hooks/guard-pr-check-literal.sh"

export HOME="$SHOME"
export HIMMEL_REPO="$PRIMARY"
export GIT_AUTHOR_NAME=fixture GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME=fixture GIT_COMMITTER_EMAIL=fixture@example.invalid
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null XDG_CONFIG_HOME="$SHOME/.config"
if ! { git -C "$PRIMARY" init -q --template= \
        && git -C "$PRIMARY" symbolic-ref HEAD refs/heads/main \
        && git -C "$PRIMARY" config --local core.hooksPath /dev/null \
        && mkdir -p "$PRIMARY/.git/info" \
        && printf '.claude/worktrees/\n' >> "$PRIMARY/.git/info/exclude" \
        && git -C "$PRIMARY" add -A \
        && git -C "$PRIMARY" commit -q -m fixture \
        && git -C "$PRIMARY" worktree add -q "$WORKTREE" -b wt; } >/dev/null 2>&1; then
    echo "FAIL: could not build the scratch PRIMARY and WORKTREE"
    exit 1
fi
WORKTREE="$(cd "$WORKTREE" && pwd -P)"

cat > "$TMP/payload.mjs" <<'EOF'
// payload.mjs <command> <cwd> <PRIMARY> <WORKTREE> <SCRATCH> <out> — a tsv command to a PreToolUse payload.
import { writeFileSync } from 'node:fs';
const [raw, cwd, primary, worktree, scratch, out] = process.argv.slice(2);
const esc = { n: '\n', t: '\t', '\\': '\\' };
const command = raw
  .replace(/\\([nt\\])/g, (_, c) => esc[c])
  .replaceAll('{PRIMARY}', primary)
  .replaceAll('{WORKTREE}', worktree)
  .replaceAll('{SCRATCH}', scratch);
writeFileSync(out, JSON.stringify({ tool_name: 'Bash', tool_input: { command }, cwd }));
EOF
cat > "$TMP/judge.mjs" <<'EOF'
// judge.mjs <probe-json-file> — prints `<VERDICT> <deny hooks, comma-joined>`, or `ERROR <hooks>` when a hook errored (an errored guard decided nothing, so no verdict stands).
import { readFileSync } from 'node:fs';
const j = JSON.parse(readFileSync(process.argv[2], 'utf8'));
const errored = j.hooks.filter((h) => h.decision === 'error').map((h) => h.hook);
const denied = j.hooks.filter((h) => h.decision === 'deny').map((h) => h.hook);
process.stdout.write(errored.length ? `ERROR ${errored.join(',')}\n` : `${j.verdict} ${denied.join(',')}\n`);
EOF
cat > "$TMP/wiring.mjs" <<'EOF'
// wiring.mjs <settings> <order-file> <repo> — W0: each name is in exactly one Bash handler member list.
import { readFileSync } from 'node:fs';
import { basename } from 'node:path';
import { pathToFileURL } from 'node:url';
const [settingsPath, orderPath, repo] = process.argv.slice(2);
const { enumerateHooks, chainMembers, matcherMatches } = await import(pathToFileURL(`${repo}/scripts/hooks/bench-hook-stack.mjs`).href);
const names = readFileSync(orderPath, 'utf8').split('\n').filter(Boolean);
const handlers = enumerateHooks(JSON.parse(readFileSync(settingsPath, 'utf8')))
  .filter((h) => h.event === 'PreToolUse' && matcherMatches(h.matcher, 'Bash'));
const problems = [];
for (const name of names) {
  const seen = handlers.reduce((n, h) => n + (chainMembers(h.command, '') || []).filter((m) => basename(m) === name).length, 0);
  if (seen !== 1) problems.push(`${name} appears ${seen} times`);
}
if (names.length === 0) problems.push('the order file names no guard');
process.stdout.write(problems.length ? `FAIL ${problems.join('; ')}\n` : `ok ${names.length} names\n`);
EOF
cat > "$TMP/isolation.mjs" <<'EOF'
// isolation.mjs <settings> <repo> — how many wired Bash handlers carry an `if` field.
import { readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';
const [settingsPath, repo] = process.argv.slice(2);
const { enumerateHooks, matcherMatches } = await import(pathToFileURL(`${repo}/scripts/hooks/bench-hook-stack.mjs`).href);
const filtered = enumerateHooks(JSON.parse(readFileSync(settingsPath, 'utf8')))
  .filter((h) => h.event === 'PreToolUse' && matcherMatches(h.matcher, 'Bash') && h.if);
process.stdout.write(`${filtered.length}\n`);
EOF

echo "== W0: each name in bash-chain-base-order.txt is in exactly one Bash handler =="
out=$(node "$TMP/wiring.mjs" "$SETTINGS" "$ORDER" "$REPO_ROOT" 2>&1)
rows=$((rows+1))
case "$out" in
    ok*) ok "W0 $out" ;;
    *) bad "W0 $out" ;;
esac

echo "== rows =="
header=1
while IFS=$'\t' read -r id cwdname state command source owner denier note || [ -n "$id" ]; do
    if [ "$header" -eq 1 ]; then
        header=0
        if [ "$id|$cwdname|$state|$command|$source|$owner|$denier|$note" != 'id|cwd|state|command|source|owner|denier|note' ]; then
            bad "tsv header is not id cwd state command source owner denier note"
        fi
        continue
    fi
    [ -n "$id" ] || continue
    rows=$((rows+1))
    case "$cwdname" in
        PRIMARY) dir="$PRIMARY" ;;
        WORKTREE) dir="$WORKTREE" ;;
        SCRATCH) dir="$SCRATCH" ;;
        *) bad "$id: unknown cwd '$cwdname'"; continue ;;
    esac
    case "$state" in
        pass) ;;
        pending) if [ "$denier" = "-" ]; then bad "$id: a pending row needs a denier"; continue; fi ;;
        *) bad "$id: unknown state '$state'"; continue ;;
    esac
    payload="$TMP/payload-$id.json"
    if ! node "$TMP/payload.mjs" "$command" "$dir" "$PRIMARY" "$WORKTREE" "$SCRATCH" "$payload"; then
        bad "$id: could not build the payload"
        continue
    fi
    result="$TMP/probe-$id.json"
    CLAUDE_PROJECT_DIR="$REPO_ROOT" node "$PROBE" --payload "$payload" --json \
        --settings "$SETTINGS" --spawn-cwd "$dir" > "$result" 2> "$TMP/probe-$id.err"
    prc=$?
    if [ "$prc" -ne 0 ] && [ "$prc" -ne 1 ]; then
        bad "$id: the probe exited $prc: $(head -c 300 "$TMP/probe-$id.err")"
        continue
    fi
    verdict=$(node "$TMP/judge.mjs" "$result")
    seen_verdict="${verdict%% *}"
    seen_deniers="${verdict#* }"
    if [ "$seen_verdict" = "ERROR" ]; then
        bad "$id ($state, $cwdname) a guard errored instead of deciding: $seen_deniers"
    elif [ "$denier" = "-" ]; then
        if [ "$seen_verdict" = "ALLOW" ]; then
            ok "$id ($state, $cwdname) allowed"
        else
            bad "$id ($state, $cwdname) must be allowed; denied by: $seen_deniers"
        fi
    else
        if [ "$seen_verdict" = "DENY" ] && [ "$seen_deniers" = "$denier" ]; then
            ok "$id ($state, $cwdname) denied by $seen_deniers"
        else
            bad "$id ($state, $cwdname) must be denied by $denier alone; saw $seen_verdict by: ${seen_deniers:-none}"
        fi
    fi
done < "$TSV"

echo "== rule isolation =="
if ! n=$(node "$TMP/isolation.mjs" "$SETTINGS" "$REPO_ROOT" 2>&1); then
    bad "isolation: the helper failed: $n"
elif [ "$n" = "0" ]; then
    echo "isolation: no filtered handlers"
else
    echo "isolation: $n filtered handlers; this suite does not judge them yet"
fi

if [ "$rows" -lt 2 ]; then
    bad "no corpus rows were read from $TSV"
fi
if [ "$failures" -eq 0 ]; then
    echo "OK: all $rows rows passed"
    exit 0
else
    echo "FAIL: $failures of $rows rows failed"
    exit 1
fi
