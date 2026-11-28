#!/usr/bin/env bash
# Smoke test for check-template-himmel-plugins.sh. Drives the guard with
# fixture marketplace.json + settings-template.json via its env-override seams.
set -euo pipefail
HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$HERE/check-template-himmel-plugins.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/market.json" <<'JSON'
{"name":"himmel","plugins":[
  {"name":"handover","source":"./plugins/handover"},
  {"name":"obsidian-triage","source":"./plugins/obsidian-triage"},
  {"name":"claude-obsidian","source":{"source":"github","repo":"x/y"}}
]}
JSON

run_guard() { HIMMEL_MARKETPLACE_JSON="$tmp/market.json" HIMMEL_SETTINGS_TEMPLATE="$1" bash "$GUARD"; }

printf '{"enabledPlugins":{"handover@himmel":true}}' > "$tmp/tmpl.json"
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite missing obsidian-triage@himmel"; exit 1
fi
echo "ok: drift detected"

printf '{"enabledPlugins":{"handover@himmel":true,"obsidian-triage@himmel":true},"extraKnownMarketplaces":{"himmel":{"source":{"source":"directory","path":"x"}}}}' > "$tmp/tmpl.json"
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a complete template"; exit 1
fi
echo "ok: complete template passes"

if ! run_guard "$tmp/does-not-exist.json" >/dev/null 2>&1; then
  echo "FAIL: guard did not skip (exit 0) on a missing template file"; exit 1
fi
echo "ok: missing input skips"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "handover@himmel": true,
    "obsidian-triage@himmel": true,
    "superpowers@claude-plugins-official": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "x"}},
    "obsidian-skills": {"source": {"source": "github", "repo": "kepano/obsidian-skills"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite claude-plugins-official missing from extraKnownMarketplaces"; exit 1
fi
echo "ok: unregistered marketplace detected"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "handover@himmel": true,
    "obsidian-triage@himmel": true,
    "superpowers@claude-plugins-official": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "x"}},
    "obsidian-skills": {"source": {"source": "github", "repo": "kepano/obsidian-skills"}},
    "claude-plugins-official": {"source": {"source": "github", "repo": "anthropics/claude-plugins-official"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed despite every enabledPlugins marketplace being registered"; exit 1
fi
echo "ok: fully-registered template passes"

# shellcheck source=../lib/host-caps.sh
. "$HERE/../lib/host-caps.sh"
if ! host_can_deny_read; then
  host_skip "unreadable-template case: chmod 000 does not make a file unreadable on this host"
else
  printf '{"enabledPlugins":{"handover@himmel":true,"obsidian-triage@himmel":true},"extraKnownMarketplaces":{"himmel":{"source":{"source":"directory","path":"x"}}}}' > "$tmp/unreadable.json"
  chmod 000 "$tmp/unreadable.json"
  if run_guard "$tmp/unreadable.json" >/dev/null 2>&1; then
    chmod 644 "$tmp/unreadable.json"
    echo "FAIL: guard passed (exit 0) on an unreadable template — must fail closed"; exit 1
  fi
  chmod 644 "$tmp/unreadable.json"
  echo "ok: unreadable template fails closed"
fi

printf '{
  "enabledPlugins": {"handover@himmel": true, "obsidian-triage@himmel": false},
  "onDemandPlugins": {"obsidian-triage@himmel": {"neededBy": "x"}},
  "extraKnownMarketplaces": {"himmel": {"source": {"source": "directory", "path": "x"}}}
}' > "$tmp/tmpl.json"
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a conforming on-demand tier entry"; exit 1
fi
echo "ok: on-demand tier entry conforms"

printf '{
  "enabledPlugins": {"handover@himmel": true, "obsidian-triage@himmel": false},
  "onDemandPlugins": {"obsidian-triage@himmel": {"neededBy": "x"}, "context7@claude-plugins-official": {"neededBy": "y"}},
  "extraKnownMarketplaces": {"himmel": {"source": {"source": "directory", "path": "x"}}, "claude-plugins-official": {"source": {"source": "github", "repo": "z"}}}
}' > "$tmp/tmpl.json"
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite an onDemandPlugins key missing from enabledPlugins"; exit 1
fi
echo "ok: onDemandPlugins key missing from enabledPlugins detected"

printf '{
  "enabledPlugins": {"handover@himmel": true, "obsidian-triage@himmel": true},
  "onDemandPlugins": {"obsidian-triage@himmel": {"neededBy": "x"}},
  "extraKnownMarketplaces": {"himmel": {"source": {"source": "directory", "path": "x"}}}
}' > "$tmp/tmpl.json"
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite an onDemandPlugins key set true in enabledPlugins"; exit 1
fi
echo "ok: onDemandPlugins key contradicting enabledPlugins=true detected"

printf '{
  "enabledPlugins": {"handover@himmel": true, "obsidian-triage@himmel": "false"},
  "onDemandPlugins": {"obsidian-triage@himmel": {"neededBy": "x"}},
  "extraKnownMarketplaces": {"himmel": {"source": {"source": "directory", "path": "x"}}}
}' > "$tmp/tmpl.json"
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite enabledPlugins using string false instead of boolean false"; exit 1
fi
echo "ok: string false rejected by exact-boolean guard"

printf '{
  "enabledPlugins": {"handover@himmel": true, "obsidian-triage@himmel": true, "codex@openai-codex": false},
  "onDemandPlugins": {"codex@openai-codex": {"neededBy": "x"}},
  "extraKnownMarketplaces": {"himmel": {"source": {"source": "directory", "path": "x"}}}
}' > "$tmp/tmpl.json"
if out=$(run_guard "$tmp/tmpl.json" 2>&1); then
  echo "FAIL: guard passed despite an onDemandPlugins marketplace unregistered"; exit 1
fi
case "$out" in
  *"enabledPlugins names a marketplace with no extraKnownMarketplaces entry"*"openai-codex"*) ;;
  *) echo "FAIL: guard failed but not with the marketplace-registration diagnostic: $out"; exit 1 ;;
esac
echo "ok: onDemandPlugins unregistered marketplace detected (exact diagnostic, unmasked)"

printf '{
  "enabledPlugins": {"handover@himmel": true, "obsidian-triage@himmel": true, "codex@openai-codex": false},
  "onDemandPlugins": {"codex@openai-codex": {"neededBy": "x"}},
  "extraKnownMarketplaces": {"himmel": {"source": {"source": "directory", "path": "x"}}, "openai-codex": {"source": {"source": "github", "repo": "openai/codex"}}}
}' > "$tmp/tmpl.json"
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed despite openai-codex being registered"; exit 1
fi
echo "ok: onDemandPlugins registered marketplace passes (control for case 11)"

echo "PASS: check-template-himmel-plugins smoke test"
