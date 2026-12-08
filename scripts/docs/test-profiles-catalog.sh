#!/usr/bin/env bash
# selector: tree-scan
# Suite for docs/profiles-catalog.md and its generator gen-profiles-catalog.sh: a change to any of the five sources goes RED until regenerated.
# Usage: bash scripts/docs/test-profiles-catalog.sh; exit 0 = every case passed, 1 = at least one failed.
# shellcheck disable=SC2015,SC2016  # ok() cannot fail; A && ok || bad is the intended guard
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
bad() { fail=$((fail + 1)); printf 'FAIL %s\n' "$1"; [ -n "${2:-}" ] && printf '       %s\n' "$2"; }

mkfix() {
    local d="$TMP/$1"
    mkdir -p "$d/docs/setup" "$d/scripts/lanes" "$d/scripts/lib" "$d/scripts/t3" "$d/.claude" "$d/marketplace/plugins/himmel-ops" || return 1
    cp -R "$ROOT/docs/setup/profiles" "$d/docs/setup/" || return 1
    cp "$ROOT"/scripts/lanes/*.mjs "$ROOT"/scripts/lanes/*.json "$d/scripts/lanes/" || return 1
    cp "$ROOT"/scripts/lib/*.mjs "$d/scripts/lib/" || return 1
    cp "$ROOT/scripts/t3/antigravity-profiles.json" "$d/scripts/t3/" || return 1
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
[ "$(check_rc "$d")" != 0 ] && ok "--check fails when the page is missing" || bad "--check passed with the page missing"

PAGE="$ROOT/docs/profiles-catalog.md"
for needle in '## Near-duplicates (no pruning)' '`worker-*`' '`judge` and `judge-ro`' 'judge-ro adds Write' '`design`, `chief`' '`creative` exists only in `scripts/t3/antigravity-profiles.json`'; do
    grep -qF -- "$needle" "$PAGE" && ok "near-duplicates: $needle" || bad "near-duplicates: missing $needle"
done
for k in install launch agent route antigravity; do
    grep -qE "^\| [^|]+ \| $k \|" "$PAGE" && ok "page lists kind $k" || bad "page lists no $k row"
done
grep -qF '<maintainer grant: no direct launch line' "$PAGE" && ok "maintainer-hooks carries the non-relaunch marker" || bad "no non-relaunch marker"
grep -F '| maintainer-hooks | launch |' "$PAGE" | grep 'claude --settings' >/dev/null && bad "maintainer-hooks has a relaunch command" || ok "maintainer-hooks has no relaunch command"

bash "$GEN" --check >/dev/null 2>&1 && ok "live repo: --check GREEN" || bad "live repo: docs/profiles-catalog.md is stale; run scripts/docs/gen-profiles-catalog.sh"

printf '%s passed, %s failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
