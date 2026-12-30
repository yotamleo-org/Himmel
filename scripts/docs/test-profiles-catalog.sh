#!/usr/bin/env bash
# selector: tree-scan
# shellcheck disable=SC2015,SC2016
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
GEN="$HERE/gen-profiles-catalog.sh"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT

pass=0
fail=0
ok() { pass=$((pass + 1)); printf 'ok   %s\n' "$1"; }
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; if [ -n "${2:-}" ]; then printf '       %s\n' "$2"; fi; }

mkfix() {
    local d="$TMP/$1"
    mkdir -p "$d/docs/setup" "$d/scripts/lanes" "$d/scripts/lib" "$d/scripts/t3" "$d/scripts/codex" "$d/.claude" "$d/marketplace/plugins/himmel-ops" || return 1
    cp -R "$ROOT/docs/setup/profiles" "$d/docs/setup/" || return 1
    cp "$ROOT"/scripts/lanes/*.mjs "$ROOT"/scripts/lanes/*.json "$d/scripts/lanes/" || return 1
    cp "$ROOT"/scripts/lib/*.mjs "$d/scripts/lib/" || return 1
    cp "$ROOT/scripts/t3/antigravity-profiles.json" "$d/scripts/t3/" || return 1
    cp "$ROOT/scripts/codex/codex-profiles.json" "$d/scripts/codex/" || return 1
    cp -R "$ROOT/.claude/agents" "$d/.claude/" || return 1
    cp -R "$ROOT/marketplace/plugins/himmel-ops/agents" "$d/marketplace/plugins/himmel-ops/" || return 1
    bash "$GEN" --root "$d" >/dev/null 2>&1 || return 1
    printf '%s\n' "$d"
}

check_rc() { bash "$GEN" --check --root "$1" >/dev/null 2>&1; echo $?; }

red_green() {
    local id="$1" label="$2" mutate="$3" d
    d=$(mkfix "$id") || { bad "$label fixture" "could not build fixture"; return; }
    [ "$(check_rc "$d")" = 0 ] && ok "$label: fixture --check GREEN before the change" || bad "$label: fixture not GREEN before the change"
    "$mutate" "$d"
    [ "$(check_rc "$d")" != 0 ] && ok "$label: --check RED after the source change" || bad "$label: --check stayed GREEN after the source change"
    bash "$GEN" --root "$d" >/dev/null 2>&1
    [ "$(check_rc "$d")" = 0 ] && ok "$label: --check GREEN after regenerating" || bad "$label: --check not GREEN after regenerating"
}

mut_launch() {
    python3 - "$1/scripts/lanes/plugin-profiles.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["auditor"]["contextBudget"] = 1
d["profiles"]["zz-test-profile"] = dict(d["profiles"]["auditor"])
json.dump(d, open(sys.argv[1], "w"), indent=2)
E
}
mut_agent() {
    printf -- '---\nname: zz-test-agent\ndescription: fixture\ntools: Read\nmodel: haiku\neffort: low\n---\nbody\n' >"$1/.claude/agents/zz-test-agent.md"
}
mut_route() {
    python3 - "$1/scripts/lanes/routing-table.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
d["rows"].append({"id": "ZZ1", "kinds": ["zz-test-kind"], "family": "helper", "chain": "helper",
                  "proposed": {"class": "leaf", "effort": "low", "agent_type": None}})
json.dump(d, open(sys.argv[1], "w"), indent=2)
E
}
mut_install() {
    printf '{"pluginSet": "lean", "lanes": ["codex"], "profile": "zz-test"}\n' >"$1/docs/setup/profiles/zz-test.install-profile.json"
}
mut_codex() {
    python3 - "$1/scripts/codex/codex-profiles.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["design"]["purpose"] = "zz-test purpose"
json.dump(d, open(sys.argv[1], "w"), indent=2)
E
}
mut_agy() {
    python3 - "$1/scripts/t3/antigravity-profiles.json" <<'E'
import json, sys
d = json.load(open(sys.argv[1]))
d["profiles"]["zz-test"] = {"fromProfiles": ["design"], "mcpServers": {}}
json.dump(d, open(sys.argv[1], "w"), indent=2)
E
}

red_green launch "launch (plugin-profiles.json)" mut_launch
red_green agent "agent (.claude/agents)" mut_agent
red_green route "route (routing-table.json)" mut_route
red_green install "install (docs/setup/profiles)" mut_install
red_green agy "antigravity (antigravity-profiles.json)" mut_agy

d=$(mkfix missing) && rm -f "$d/docs/profiles-catalog.md"
bash "$GEN" --check --root "$d" >/dev/null 2>"$TMP/missing.err"; rc=$?
[ "$rc" = 1 ] && grep -qF 'is missing' "$TMP/missing.err" && ok "--check exits 1 with 'is missing' when the page is gone" || bad "--check with the page missing: rc=$rc" "$(cat "$TMP/missing.err")"
bash "$GEN" --root "$d" >/dev/null 2>&1
[ "$(check_rc "$d")" = 0 ] && ok "--check GREEN after regenerating the missing page" || bad "--check not GREEN after regenerating the missing page"

d=$(mkfix rel) && (cd "$TMP" && bash "$GEN" --check --root rel >/dev/null 2>&1); rc=$?
[ "$rc" = 0 ] && ok "--root accepts a relative directory" || bad "--root with a relative directory rc=$rc"

PAGE="$ROOT/docs/profiles-catalog.md"
for needle in '## Near-duplicates (no pruning)' '`worker-*`' '`judge` and `judge-ro`' 'differ in tools only by' '`design`, `creative`, `chief` appear in both' 'Antigravity-only (not in `scripts/lanes/plugin-profiles.json`): `worker`.'; do
    grep -qF -- "$needle" "$PAGE" && ok "near-duplicates: $needle" || bad "near-duplicates: missing $needle"
done
[ "$(grep -c '(profiles-matrix.md)' "$PAGE")" = 1 ] && ok "page links profiles-matrix.md exactly once" || bad "page does not hold exactly one link to profiles-matrix.md"
HEADER='| name | kind | model | effort | tools | MCP | permission mode | launch line |'
[ "$(grep -m1 '^| name |' "$PAGE")" = "$HEADER" ] && ok "page header row is exactly the eight columns" || bad "page header row is not the eight columns"
for k in install launch agent route antigravity; do
    grep -qE "^\| [^|]+ \| $k \|" "$PAGE" && ok "page lists kind $k" || bad "page lists no $k row"
done
cells() { python3 -I -c '
import sys
for ln in open(sys.argv[1], encoding="utf-8"):
    if ln.startswith("| " + sys.argv[3] + " | " + sys.argv[2] + " | "):
        print(" | ".join(ln.rstrip("\n")[2:-2].split(" | ")[:7]))
        break
' "$PAGE" "$1" "$2"; }
cell_eq() {
    local got
    got=$(cells "$1" "$2")
    [ "$got" = "$3" ] && ok "exact cells: $1 $2" || bad "exact cells: $1 $2" "got:  $got | want: $3"
}
cell_eq agent auditor 'auditor | agent | opus | medium | Read, Bash, WebFetch, WebSearch, mcp__qmd__query, mcp__qmd__get, mcp__qmd__multi_get, mcp__qmd__status, mcp__plugin_qmd_qmd__query, mcp__plugin_qmd_qmd__get, mcp__plugin_qmd_qmd__multi_get, mcp__plugin_qmd_qmd__status; deny: Write, Edit, NotebookEdit, Agent | plugin_qmd_qmd, qmd | default'
cell_eq launch auditor 'auditor | launch | - | - | enable: graphify@himmel; deny: Write, Edit, NotebookEdit | qmd | default'
cell_eq route audit 'audit | route | deep | medium | auditor | - | -'
cell_eq route research 'research | route | standard | medium | auditor | - | -'
cell_eq route critic-spec 'critic-spec | route | deep | high | - | - | -'
cell_eq route chief-coordination 'chief-coordination | route | deep | medium | - | - | -'
relay_row=$(grep -F '| chief-relay | launch |' "$PAGE")
grep -qF -- '--strict-mcp-config' <<<"$relay_row" && ok "chief-relay (empty mcpServers) prints --strict-mcp-config" || bad "chief-relay (empty mcpServers) prints no --strict-mcp-config"
grep -qF '<maintainer grant: no direct launch line' "$PAGE" && ok "maintainer-hooks carries the non-relaunch marker" || bad "no non-relaunch marker"
grep -F '| maintainer-hooks | launch |' "$PAGE" | grep 'claude --settings' >/dev/null && bad "maintainer-hooks has a relaunch command" || ok "maintainer-hooks has no relaunch command"

red_green t3-codex "codex registry" mut_codex
grep -qxF '## T3 provider instances and profile purposes' "$PAGE" && ok "T3 instance section" || bad "no T3 instance section"
grep -qxF '| T3 instance | harness | profile | UI-only | purpose |' "$PAGE" && ok "T3 instance header" || bad "no 5-column header"
purpose_in() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["profiles"][sys.argv[2]]["purpose"])' "$ROOT/$1" "$2"; }
t3_row() { grep -qxF "| \`$1\` | $2 | $3 | $4 | $5 |" "$PAGE" && ok "T3 row $1" || bad "T3 row $1 missing or wrong" "$(grep -F "| \`$1\` |" "$PAGE")"; }
L=scripts/lanes/plugin-profiles.json A=scripts/t3/antigravity-profiles.json C=scripts/codex/codex-profiles.json
t3_row claudeAgent Claude - no "Built-in Claude default (Artifact denied; prefer role-specific claudeAgent_<profile>)"
t3_row codex Codex - no "Built-in plain Codex default (code builds, Minerva specs/plans, critics & research)"
t3_row antigravity Antigravity - no "Built-in bare Antigravity login seed (use antigravity_worker for builds/Minerva/critics)"
t3_row claudeAgent_worker-docs Claude worker-docs no "$(purpose_in $L worker-docs)"
t3_row claudeAgent_design Claude design yes "$(purpose_in $L design)"
t3_row claudeAgent_creative Claude creative yes "$(purpose_in $L creative)"
t3_row antigravity_worker Antigravity worker no "$(purpose_in $A worker)"
t3_row antigravity_design Antigravity design yes "$(purpose_in $A design)"
t3_row codex_design Codex design yes "$(purpose_in $C design)"
t3_row codex_creative Codex creative yes "$(purpose_in $C creative)"
[ -s "$PAGE" ] && ! grep -qF '| `codex_design-a11y` |' "$PAGE" && ok "a profile with no entry has no T3 row" || bad "a profile with no entry has a T3 row, or there is no page"
grep -qF '`claudeAgent_worker-bus` (use `claudeAgent_worker-impl`)' "$PAGE" && ok "a replaced entry names its replacement" || bad "no replacement named for claudeAgent_worker-bus"

bash "$GEN" --check >/dev/null 2>&1 && ok "live repo: --check GREEN" || bad "live repo: docs/profiles-catalog.md is stale; run scripts/docs/gen-profiles-catalog.sh"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
