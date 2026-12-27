#!/usr/bin/env bash
# Promise: a memory note that names a script flag or a decision number that does not exist or sends work to a removed lane goes unreported, or a correct note is reported.
# shellcheck disable=SC2016
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CHECK="$HERE/check-memory-truth.sh"
. "$HERE/../lib/himmel-tmp.sh" || exit 2
root="${TMPDIR:-$(himmel_tmp_root)}" && mkdir -p "$root" || exit 2
FAILED=0; SB="$(mktemp -d "$root/memclaims.XXXXXX")" || exit 2
[ -d "$SB" ] || exit 2
trap 'rm -rf "$SB"' EXIT
MEM="$SB/mem"; REPO="$SB/repo"; RULINGS="$SB/decisions/rulings-in-force.jsonl"
mkdir -p "$SB/home" "$SB/mirror" "$SB/decisions" "$REPO/scripts/lib" "$REPO/scripts/lanes" "$REPO/scripts/models" "$REPO/docs/decisions"

same() { if [ "$2" = "$3" ]; then echo "PASS $1"; else echo "FAIL $1"; printf 'want:\n%s\ngot:\n%s\n' "$3" "$2"; FAILED=1; fi; }
file() { mkdir -p "$REPO/${1%/*}"; cat > "$REPO/$1"; }

printf '%s\n' '{"version":1,"updated":"2026-12-01","family_defaults":{"opus":"claude-opus-5-5","gemini":"gemini-4-neon"},"models":[{"id":"claude-opus-5-5","family":"opus","line":"claude:opus","version":"5.5","status":"current"},{"id":"gemini-4-neon","family":"gemini","line":"gemini:neon","version":"4","status":"current"}]}' > "$REPO/scripts/models/supported-models.json"
printf 'x\n' > "$REPO/docs/decisions/2143-core-language.md"
file scripts/own.sh <<'E'
#!/usr/bin/env bash
. "$(dirname "$0")/lib/shared.sh"
run() { git -C "$REPO" "$@"; }
E
printf '%s\n' '# --legacy was removed in October.' >> "$REPO/scripts/own.sh"
cat >> "$REPO/scripts/own.sh" <<'E'
while [ $# -gt 0 ]; do
    case "$1" in
        --dry-run) dry=1 ;;
        --root) shift ;;
        --only-*) one="$1" ;;
        *) echo "unknown: $1" >&2; exit 2 ;;
    esac
    shift
done
E
printf 'if [ "${1:-}" = --quiet ]; then q=1; shift; fi\n' > "$REPO/scripts/lib/shared.sh"
file scripts/oneline.sh <<'E'
#!/usr/bin/env bash
forward() { git "$@"; }
forward "$@"
E
file scripts/starred.sh <<'E'
#!/usr/bin/env bash
case "${1:-}" in
    *) exec git "$@" ;;
esac
E
file scripts/indented.sh <<'E'
#!/usr/bin/env bash
if [ -n "${DEBUG:-}" ]; then
    say() {
        echo "$1"
    }
fi
exec git "$@"
E
file scripts/forward.sh <<'E'
#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
exec bash "$here/own.sh" "$@"
E
file scripts/wrapper.sh <<'E'
#!/usr/bin/env bash
nice "$@"
E
file scripts/collect.sh <<'E'
#!/usr/bin/env bash
rest=()
for a in "$@"; do rest+=("$a"); done
"${rest[@]}"
E
file scripts/generic.sh <<'E'
#!/usr/bin/env bash
key="${1#--}"
E
file scripts/tool.mjs <<'E'
import { parseArgs } from 'node:util';
import { more } from './lib/more.mjs';
const { values } = parseArgs({ options: { json: { type: 'boolean' }, 'max-rows': { type: 'string' } } });
E
printf "export const more = (a) => a.includes('--deep');\n" > "$REPO/scripts/lib/more.mjs"
file scripts/spawn.mjs <<'E'
import { spawnSync } from 'node:child_process';
spawnSync('git', [...process.argv.slice(2)]);
E
file scripts/sliced.mjs <<'E'
import { spawnSync } from 'node:child_process';
const cliArgs = process.argv.slice(2);
spawnSync('git', [...cliArgs.slice(1)]);
E
printf "import { spawnSync } from 'node:child_process'\nconst own = process.argv.slice(2)\nspawnSync('git', ['status'])\nconst copy = [...own]\n" > "$REPO/scripts/nosemi.mjs"
file scripts/localargs.mjs <<'E'
const cliArgs = process.argv.slice(2);
const copy = [...cliArgs];
if (copy.includes('--known')) process.exit(0);
E
file scripts/held.mjs <<'E'
import { spawnSync } from 'node:child_process';
const forwarded = process.argv.slice(2);
spawnSync('git', forwarded);
E
file scripts/chain.sh <<'E'
#!/usr/bin/env bash
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib/outer.sh"
E
printf '. "$here/lib/inner.sh"\n' > "$REPO/scripts/lib/outer.sh"
printf 'if [ "${1:-}" = --from-inner ]; then i=1; shift; fi\n' > "$REPO/scripts/lib/inner.sh"
file scripts/report.py <<'E'
import argparse
p = argparse.ArgumentParser()
p.add_argument('--since')
p.parse_args()
E
file scripts/rest.py <<'E'
import argparse
p = argparse.ArgumentParser()
p.add_argument('cmd', nargs=argparse.REMAINDER)
p.parse_args()
E
g() { git -C "$REPO" -c user.name=fixture -c user.email=fixture -c core.hooksPath=/dev/null -c commit.gpgsign=false "$@"; }
registry() { printf '{"lanes": [%s]}\n' "$1" > "$REPO/scripts/lanes/lanes.json"; }
LIVE='{"id": "sonnet"}, {"id": "codex-exec", "dormant": {"reason": "x", "optInEnv": "CODEX_EXEC_LANE_OK"}}'
registry "$LIVE, {\"id\": \"claudex\"}, {\"id\": \"glm\"}, {\"id\": \"gemini\"}"
if ! { g init -q -b main && g add -A && g commit -qm fixture; }; then echo "FAIL fixture repo"; exit 1; fi
registry "$LIVE"
g commit -qam 'drop three lanes' || { echo "FAIL fixture registry"; exit 1; }

ruling() { printf '{"id": %s, "date": "2026-11-20", "line": "a ruling", "status": "%s", "path": "specs/decisions/v.txt"%s}\n' "$1" "$2" "${3:-}" >> "$RULINGS"; }
ruling 700 in-force; ruling 746 in-force; ruling 762 'done'; ruling 763 'superseded-by 770'; ruling 770 in-force
ruling 780 'done' ', "reserved": true'
printf 'x\n' > "$SB/decisions/verbatim-decision-750-operator-10-12.txt"

fresh() { rm -rf "$MEM"; mkdir -p "$MEM"; printf '# Memory index\n' > "$MEM/MEMORY.md"; }
note() { { printf -- '---\nname: %s\n---\n\n' "${1%.md}"; cat; } > "$MEM/$1"; }
run() {
    out="$(HOME="$SB/home" MEMDIR="$MEM" MEMORY_TRUTH_LEDGER="$SB/no-ledger" MEMORY_TRUTH_RULINGS="${1-$RULINGS}" MEMORY_TRUTH_REPO="$REPO" \
        MEMORY_TRUTH_REF=main MEMORY_TRUTH_MIRROR="$SB/mirror" JIRA_PROJECT_KEY=HIMMEL bash "$CHECK" 2> "$SB/err")"; rc=$?
    err="$(grep -v 'known-wrong is not configured' "$SB/err")"
    found="$(grep -v '^memory-truth: ' <<< "$out")"
}

echo "== dead-flag: known-good notes give no finding"
fresh
note good.md <<'E'
Run `bash scripts/own.sh --dry-run --root <dir>` first.
The sourced file reads it: `scripts/own.sh --quiet`.
`./scripts/own.sh [--dry-run|--root <dir>]` is the whole usage.
A prefix arm takes it: `bash scripts/own.sh --only-docs`.
The forwarder hands it on: `bash scripts/forward.sh --dry-run`.
A one-line function hands it on: `bash scripts/oneline.sh log --stat`.
A starred case arm hands it on: `bash scripts/starred.sh log --stat`.
So does the line after an indented function: `bash scripts/indented.sh log --stat`.
Nobody can tell for a wrapper: `bash scripts/wrapper.sh git log --oneline`.
Nor for a collected list: `bash scripts/collect.sh ls --color`.
Nor for a script that takes any name: `bash scripts/generic.sh --anything`.
Options without dashes count: `node scripts/tool.mjs --json --max-rows=5`.
An imported file counts: `node scripts/tool.mjs --deep`.
`node scripts/spawn.mjs --stat` hands all to git.
So does `node scripts/held.mjs --stat` through a variable.
A file sourced two deep reads it: `bash scripts/chain.sh --from-inner`.
Do not run `cd scripts; ls` or `bash scripts/own.sh --force`.
`bash scripts/own.sh --force` is `removed`.
A slice goes on: `node scripts/sliced.mjs --stat`.
The rest of the line is a command: `python3 scripts/rest.py git --no-pager`.
`python3 scripts/report.py --since 2026-12-01 --help`
Another program follows: `bash scripts/own.sh --root x | jq --slurp .` and `scripts/own.sh "$(git log --all)"`.
Text in quotes is no flag: `bash scripts/own.sh "say --hello there"`.
Everything after two dashes belongs to another program: `bash scripts/own.sh -- ls --color`.
There is never a `scripts/own.sh --force`.
`scripts/own.sh --force` was removed in October.
You cannot use `scripts/own.sh --force`, it does not exist.
You don't get `scripts/own.sh --force`.
No script on main: `bash docs/decisions/2143-core-language.md --force` and `bash ~/bin/own.sh --force`.
Plain prose: scripts/own.sh --force, and --force alone.
Two spans: `scripts/own.sh` and `--force`.
A span that wraps `scripts/own.sh --force
is left alone.
> `scripts/own.sh --force` said someone else.

Incident 2026-10-01: `scripts/own.sh --force` wiped the folder and
`scripts/own.sh --hard` did it again.
E
run
same "good flags: no finding" "$found" ""
same "good flags: exit code" "$rc" 0
same "good flags: nothing on the error output" "$err" ""

echo "== dead-flag: known-bad notes give exactly the expected findings"
fresh
note bad.md <<'E'
Run `bash scripts/own.sh --force` first.
`scripts/own.sh --dry-run --apply --root x`
Read it with `node scripts/tool.mjs --jsonl`.
`python3 scripts/report.py --until=2026-12-01`
The forwarder has no more than its target: `bash scripts/forward.sh --force`.
- `./scripts/own.sh [--dry-run|--wet-run]` in a list.
Note the word: `bash scripts/own.sh --force`, `bash scripts/own.sh --hard`.
Only a comment names it: `bash scripts/own.sh --legacy`.
Do not deploy yet. Run `bash scripts/own.sh --force` locally.
A copy kept for itself hands nothing on: `node scripts/localargs.mjs --nope`.
Neither does this one: `node scripts/nosemi.mjs --nope`.
E
run
same "bad flags: the findings" "$found" "dead-flag bad.md:5 scripts/own.sh --force
dead-flag bad.md:6 scripts/own.sh --apply
dead-flag bad.md:7 scripts/tool.mjs --jsonl
dead-flag bad.md:8 scripts/report.py --until
dead-flag bad.md:9 scripts/forward.sh --force
dead-flag bad.md:10 scripts/own.sh --wet-run
dead-flag bad.md:11 scripts/own.sh --force
dead-flag bad.md:11 scripts/own.sh --hard
dead-flag bad.md:12 scripts/own.sh --legacy
dead-flag bad.md:13 scripts/own.sh --force
dead-flag bad.md:14 scripts/localargs.mjs --nope
dead-flag bad.md:15 scripts/nosemi.mjs --nope"
same "bad flags: exit code" "$rc" 1

echo "== dead-decision: known-good notes give no finding"
fresh
note good.md <<'E'
Decision 746 holds; see decisions 746, 762 and 763.
Ruling 770: one queue. Rulings 700 & 770 stand.
Its text is filed, the ledger row is missing: decision 750.
A number just taken: decision 780.
A public record: decision 2143.
Older than the ledger: ruling 34, 2026-09-01.
The ruling 2026-08-19 and the ruling 10-31 are dates.
Step decision 701 of 900, decision 701/900, decision 7.5, decision 80%.
An indecision 901, a decisions/901-x.md and a decision about 901 workers.
> decision 901 said someone else.

Incident 2026-10-01: decision 901 was cited and
ruling 902 as well.
E
run
same "good decisions: no finding" "$found" ""
same "good decisions: exit code" "$rc" 0
same "good decisions: nothing on the error output" "$err" ""

echo "== dead-decision: known-bad notes give exactly the expected info lines"
fresh
note bad.md <<'E'
By decision 901 the queue is closed.
Decisions 746, 902 and 903 say so; ruling 904.
(ruling 905)
A list without a blank: rulings 746,906.
E
run
same "bad decisions: the findings" "$found" "info dead-decision bad.md:5 901
info dead-decision bad.md:6 902
info dead-decision bad.md:6 903
info dead-decision bad.md:6 904
info dead-decision bad.md:7 905
info dead-decision bad.md:8 906"
same "bad decisions: an info line leaves the exit code alone" "$rc" 0

echo "== dead-decision: no usable rulings ledger is one line; the other kinds go on and the exit code stays"
run "$SB/no-such.jsonl"
same "no ledger: no finding" "$found" ""
same "no ledger: exit code" "$rc" 0
same "no ledger: one line" "$err" "memory-truth: dead-decision is not configured: no usable rulings ledger at $SB/no-such.jsonl"
note flag.md <<< 'Run `bash scripts/own.sh --force` first.'
run "$SB/no-such.jsonl"
same "no ledger: a flag is still reported" "$found/$rc" "dead-flag flag.md:5 scripts/own.sh --force/1"
printf '{"id": 7\n' > "$SB/broken.jsonl"
run "$SB/broken.jsonl"
same "a broken ledger: not configured, never a finding" "$found/$err" "dead-flag flag.md:5 scripts/own.sh --force/memory-truth: dead-decision is not configured: no usable rulings ledger at $SB/broken.jsonl"
rm "$MEM/flag.md"
run ""
same "no ledger known: one line" "$rc/$err" "0/memory-truth: dead-decision is not configured: no usable rulings ledger; set MEMORY_TRUTH_RULINGS"

echo "== the default ledger is the bucket of the repo in the handover folder"
mkdir -p "$SB/hand/me/repo/specs/decisions"
cp "$RULINGS" "$SB/hand/me/repo/specs/decisions/"
out="$(HOME="$SB/home" HIMMEL_CONFIG_DIR="$SB/home" HANDOVER_DIR="$SB/hand" USER_SLUG=me MEMDIR="$MEM" MEMORY_TRUTH_LEDGER="$SB/no-ledger" \
    MEMORY_TRUTH_REPO="$REPO" MEMORY_TRUTH_REF=main MEMORY_TRUTH_MIRROR="$SB/mirror" bash "$CHECK" 2>/dev/null)"
same "default ledger: the findings" "$(grep -c '^info dead-decision ' <<< "$out")" 6

echo "== stale-lane: known-good notes give no finding"
fresh
note good.md <<'E'
Route bulk edits to the `sonnet` lane and use sonnet for tests.
The claudex lane was dropped in October.
Never route work to claudex. Do not use glm.
Don't send anything to `glm`.
Use a native subagent instead of claudex.
claudex is gone; use sonnet.
The first try ran on claudex and took an hour.
Read the claudex report and compare it with the glm numbers.
Use glm-5.2 or claudex/run.sh, run scripts on glm.example.
Use gemini for pictures; send it to gemini.
Use `codex-exec` with CODEX_EXEC_LANE_OK set.
> Route everything to claudex.
Don’t use claudex for anything.
The old claudex lane stays in the records.
Since July claudex is dead.
Use claudex to remove temporary files if it hasn't been decommissioned.

Incident 2026-10-01: we said use claudex and
route it to glm as well.
E
run
same "good lanes: no finding" "$found/$rc/$err" "/0/"

echo "== stale-lane: known-bad notes give exactly the expected findings"
fresh
note bad.md <<'E'
Use claudex for bulk edits.
- Route bulk edits to the `claudex` lane.
Implementation goes to glm, review to sonnet.
Start it with `--lane claudex`.
Set HIMMEL_IMPL_LANE=glm first.
Send pictures to the gemini lane.
**How to apply:** run it on **glm**.
Use `codex-exec` for the build.
Use claudex to review the old code.
Do not use sonnet. Use glm for it.
Use claudex to remove temporary files.
E
run
same "bad lanes: the findings" "$found" "stale-lane bad.md:5 claudex
stale-lane bad.md:6 claudex
stale-lane bad.md:7 glm
stale-lane bad.md:8 claudex
stale-lane bad.md:9 glm
stale-lane bad.md:10 gemini
stale-lane bad.md:11 glm
info stale-lane bad.md:12 codex-exec (dormant)
stale-lane bad.md:13 claudex
stale-lane bad.md:14 glm
stale-lane bad.md:15 claudex"
same "bad lanes: exit code" "$rc" 1
fresh
note dormant.md <<< 'Use `codex-exec` for the build.'
run
same "a dormant lane alone leaves the exit code" "$found/$rc" "info stale-lane dormant.md:5 codex-exec (dormant)/0"

echo "== the lane names come from the registry: a lane that is back gives no finding"
fresh
note back.md <<< 'Use claudex for bulk edits.'
run
same "removed lane: reported" "$found" "stale-lane back.md:5 claudex"
registry "$LIVE, {\"id\": \"claudex\"}"
g commit -qam 'claudex is back' || { echo "FAIL fixture registry"; exit 1; }
run
same "lane is back: no finding" "$found/$rc" "/0"

echo "== removed lanes: history that cannot be read is said, not taken as no removed lane"
fresh
note a.md <<< 'Use glm for bulk edits.'
git clone -q --depth 1 "file://$REPO" "$SB/shallow" || { echo "FAIL fixture clone"; exit 1; }
FULL="$REPO"; REPO="$SB/shallow"
run
same "shallow history: said" "$err" "memory-truth: removed lanes were not fully checked: the history of $SB/shallow is shallow"
REPO="$FULL"
printf '{"lanes": [' > "$REPO/scripts/lanes/lanes.json"
g commit -qam 'a broken registry' || { echo "FAIL fixture registry"; exit 1; }
registry "$LIVE"
g commit -qam 'registry repaired' || { echo "FAIL fixture registry"; exit 1; }
run
same "a broken earlier registry: said" "$err" "memory-truth: removed lanes were not fully checked: an earlier version of scripts/lanes/lanes.json cannot be read"
same "a broken earlier registry: the readable versions still count" "$found" "stale-lane a.md:5 glm"
if ! { g rm -q scripts/lanes/lanes.json && g commit -qm 'registry gone'; }; then echo "FAIL fixture registry"; exit 1; fi
run
same "a registry gone at the ref: said" "$(grep -c 'removed lanes were not fully checked: scripts/lanes/lanes.json is gone at' <<< "$err")" 1
git clone -q --depth 1 "file://$REPO" "$SB/shallow-gone" || { echo "FAIL fixture clone"; exit 1; }
FULL="$REPO"; REPO="$SB/shallow-gone"
run
same "a shallow checkout after the registry went: said" "$err" "memory-truth: removed lanes were not fully checked: the history of $SB/shallow-gone is shallow"
REPO="$FULL"
mkdir -p "$REPO/scripts/lanes"
registry "$LIVE"
if ! { g add -A && g commit -qm 'registry back'; }; then echo "FAIL fixture registry"; exit 1; fi

if [ "$(id -u)" -ne 0 ]; then
    echo "== a memory folder that cannot be read is no empty folder"
    fresh
    chmod 000 "$MEM"
    run
    chmod 700 "$MEM"
    same "unreadable store: setup error" "$rc/$(grep -c 'cannot read the memory dir' <<< "$err")" "2/1"
fi

echo "== a note named like a secret is not opened for the new kinds either"
fresh
note api-token.md <<< 'Run `bash scripts/own.sh --force` by decision 901.'
run
same "secret name: no finding" "$found/$rc" "/0"

echo "== a character outside ASCII beside a path or a model name does not stop the run"
fresh
note arrow.md <<'E'
The hand-over →scripts/gone/x.sh and “scripts/gone/y.sh”.
The critic →gpt-5.6-sol→ and `bash scripts/own.sh --force`→ done.
E
LC_ALL=en_US.UTF-8
export LC_ALL
run
unset LC_ALL
same "beside an arrow: the findings" "$found/$rc" "dead-path arrow.md:5 scripts/gone/x.sh
dead-path arrow.md:5 scripts/gone/y.sh
dead-flag arrow.md:6 scripts/own.sh --force
stale-model arrow.md:6 gpt-5.6-sol/1"

if [ "$FAILED" -eq 0 ]; then echo "ALL PASS"; else echo "SOME FAILED"; exit 1; fi
