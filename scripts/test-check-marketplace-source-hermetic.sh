#!/usr/bin/env bash
# Smoke test for check-marketplace-source-hermetic.sh using fixture settings-template.json files.
set -euo pipefail
HERE="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$HERE/check-marketplace-source-hermetic.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
. "$HERE/lib/timeout-bin.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-marketplace-source-hermetic-test.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

run_guard() { HIMMEL_SETTINGS_TEMPLATE="$1" bash "$GUARD"; }

write_marketplace() {
  local dir="$1" plugins="$2"
  mkdir -p "$dir/.claude-plugin"
  printf '{\n  "name": "fixture",\n  "plugins": [%s]\n}\n' "$plugins" > "$dir/.claude-plugin/marketplace.json"
}

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "plannotator-effective-html@effective-html": true
  },
  "extraKnownMarketplaces": {
    "effective-html": {"source": {"source": "github", "repo": "plannotator/effective-html"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a github-shorthand marketplace source"; exit 1
fi
echo "ok: github-shorthand source detected (RED, regression shape)"

write_marketplace "$tmp/mkt_ok" '
    {"name": "a", "source": "./plugins/a"},
    {"name": "b", "source": {"source": "url", "url": "https://github.com/x/b.git", "sha": "deadbeef"}}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_ok"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a directory-sourced marketplace whose plugin sources are all hermetic"; exit 1
fi
echo "ok: directory-sourced marketplace with hermetic plugin sources passes"

write_marketplace "$tmp/mkt_ssh" '
    {"name": "a", "source": "./plugins/a"},
    {"name": "evil", "source": {"source": "github", "repo": "owner/evil"}}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_ssh"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite a github-shorthand plugin source inside a directory-sourced marketplace"; exit 1
fi
case "$out" in
  *evil*) ;;
  *) echo "FAIL: guard did not name the offending plugin \"evil\""; exit 1 ;;
esac
echo "ok: github-shorthand plugin source inside vendored marketplace detected"

write_marketplace "$tmp/mkt_sshurl" '
    {"name": "evil", "source": {"source": "url", "url": "ssh://git@github.com/owner/evil.git"}}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_sshurl"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a non-HTTPS url plugin source inside a directory-sourced marketplace"; exit 1
fi
echo "ok: non-HTTPS url plugin source inside vendored marketplace detected"

write_marketplace "$tmp/mkt_subdir" '
    {"name": "sub", "source": {"source": "git-subdir", "url": "https://github.com/x/sub.git", "path": "plugin", "ref": "v1.0.0"}}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_subdir"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a git-subdir plugin source with an HTTPS url"; exit 1
fi
echo "ok: git-subdir plugin source with an HTTPS url passes"
write_marketplace "$tmp/mkt_subdir_ssh" '
    {"name": "evil", "source": {"source": "git-subdir", "url": "git@github.com:x/evil.git", "path": "plugin", "ref": "v1.0.0"}}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_subdir_ssh"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a non-HTTPS git-subdir plugin source"; exit 1
fi
echo "ok: non-HTTPS git-subdir plugin source detected"

cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_missing"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a missing marketplace.json in a directory-sourced marketplace"; exit 1
fi
echo "ok: missing marketplace.json inside a directory-sourced marketplace fails loud"

mkdir -p "$tmp/mkt_unparsable/.claude-plugin"
printf 'not json' > "$tmp/mkt_unparsable/.claude-plugin/marketplace.json"
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_unparsable"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite an unparsable marketplace.json in a directory-sourced marketplace"; exit 1
fi
echo "ok: unparsable marketplace.json inside a directory-sourced marketplace fails loud"

write_marketplace "$tmp/mkt_nested_inner" '
    {"name": "c", "source": "./plugins/c"}
'
write_marketplace "$tmp/mkt_nested_outer" "
    {\"name\": \"a\", \"source\": \"./plugins/a\"},
    {\"name\": \"inner\", \"source\": {\"source\": \"directory\", \"path\": \"$tmp/mkt_nested_inner\"}}
"
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_nested_outer"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a nested directory-sourced marketplace that is all-hermetic"; exit 1
fi
echo "ok: nested directory-sourced marketplace (hermetic) passes"

write_marketplace "$tmp/mkt_self" "
    {\"name\": \"a\", \"source\": \"./plugins/a\"},
    {\"name\": \"loop\", \"source\": {\"source\": \"directory\", \"path\": \"$tmp/mkt_self\"}}
"
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_self"}}
  }
}
JSON
self_rc=0
if [ -n "$_TIMEOUT_BIN" ]; then
  # gnu-ok: guarded by _TIMEOUT_BIN above, with an unbounded fallback in the
  # shellcheck disable=SC2016 # $1/$2 expand inside the bash -c subshell, not here
  "$_TIMEOUT_BIN" 10 bash -c 'HIMMEL_SETTINGS_TEMPLATE="$1" bash "$2"' _ "$tmp/tmpl.json" "$GUARD" >/dev/null 2>&1 || self_rc=$?
  if [ "$self_rc" -eq 124 ]; then
    echo "FAIL: guard hung on a self-referential directory-sourced marketplace"; exit 1
  fi
else
  # shellcheck disable=SC2016 # $1/$2 expand inside the bash -c subshell, not here
  bash -c 'HIMMEL_SETTINGS_TEMPLATE="$1" bash "$2"' _ "$tmp/tmpl.json" "$GUARD" >/dev/null 2>&1 || self_rc=$?
fi
if [ "$self_rc" -eq 0 ]; then
  echo "FAIL: guard passed despite a self-referential directory-sourced marketplace"; exit 1
fi
echo "ok: self-referential directory-sourced marketplace fails loud without hanging"

write_marketplace "$tmp/mkt_winbase" '
    {"name": "a", "source": "./plugins/a"},
    {"name": "win", "source": {"source": "directory", "path": "C:/nested/marketplace"}}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_winbase"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite an unresolvable nested directory source"; exit 1
fi
case "$out" in
  *"$tmp/mkt_winbase/C:"*)
    echo "FAIL: Windows drive-letter path was prefixed with the outer marketplace dir (treated as relative)"; exit 1
    ;;
  *"C:/nested/marketplace/.claude-plugin/marketplace.json"*) ;;
  *) echo "FAIL: guard output did not name the expected Windows absolute path at all"; exit 1 ;;
esac
echo "ok: Windows drive-letter absolute path resolved as absolute, not relative"

write_marketplace "$tmp/mkt_string_ssh" '
    {"name": "a", "source": "./plugins/a"},
    {"name": "evil", "source": "ssh://git@github.com/owner/evil.git"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_string_ssh"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite a bare-STRING ssh:// plugin source"; exit 1
fi
case "$out" in
  *evil*) ;;
  *) echo "FAIL: guard did not name the offending plugin \"evil\""; exit 1 ;;
esac
echo "ok: bare-STRING ssh:// plugin source detected"

write_marketplace "$tmp/mkt_string_scp" '
    {"name": "a", "source": "./plugins/a"},
    {"name": "evil", "source": "git@github.com:owner/evil.git"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_string_scp"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite a bare-STRING scp-style plugin source"; exit 1
fi
case "$out" in
  *evil*) ;;
  *) echo "FAIL: guard did not name the offending plugin \"evil\""; exit 1 ;;
esac
echo "ok: bare-STRING scp-style plugin source detected"

write_marketplace "$tmp/mkt_string_https" '
    {"name": "a", "source": "./plugins/a"},
    {"name": "evil", "source": "https://github.com/owner/evil.git"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_string_https"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite a bare-STRING https:// plugin source"; exit 1
fi
case "$out" in
  *evil*) ;;
  *) echo "FAIL: guard did not name the offending plugin \"evil\""; exit 1 ;;
esac
echo "ok: bare-STRING https:// plugin source detected"

write_marketplace "$tmp/mkt_string_rel" '
    {"name": "a", "source": "./plugins/a"},
    {"name": "b", "source": "plugins/b"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_string_rel"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on bare-STRING relative-path plugin sources"; exit 1
fi
echo "ok: bare-STRING relative-path plugin sources pass"

write_marketplace "$tmp/mkt_backslash/plugins\\inner" '
    {"name": "c", "source": "./plugins/c"}
'
write_marketplace "$tmp/mkt_backslash" "
    {\"name\": \"a\", \"source\": \"./plugins/a\"},
    {\"name\": \"win\", \"source\": {\"source\": \"directory\", \"path\": \"plugins\\\\inner\"}}
"
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_backslash"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed to losslessly resolve a backslash-separated nested plugin path"; exit 1
fi
echo "ok: backslash-separated nested plugin path resolves losslessly"

write_marketplace "$tmp/mkt_nulsync" '
    {"name": "a\u0000STRING", "source": "./ok1"},
    {"name": "STRING", "source": "ssh://git@github.com/x/y.git"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_nulsync"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a NUL-desynced ssh:// plugin source hidden by an embedded \u0000"; exit 1
fi
echo "ok: NUL-desync field-shift bypass (embedded \u0000 hiding a prohibited source) detected"

write_marketplace "$tmp/mkt_unc" '
    {"name": "unc-plugin", "source": "\\\\server\\share\\plugin"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_unc"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a Windows UNC-path plugin source"; exit 1
fi
echo "ok: Windows UNC-path plugin source detected as non-hermetic"

write_marketplace "$tmp/mkt_nonstring" '
    {"name": 12345, "source": "./ok1"},
    {"name": "evil", "source": "ssh://git@github.com/x/y.git"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_nonstring"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a non-string plugin name masking a later ssh:// source"; exit 1
fi
echo "ok: non-string plugin name does not abort the extraction pipeline (later ssh:// source still detected)"

write_marketplace "$tmp/mkt_dotdot" '
    {"name": "traversal-plugin", "source": "../outside/plugin"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_dotdot"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a \"..\"-traversal plugin source"; exit 1
fi
echo "ok: \"..\"-traversal plugin source detected as non-hermetic"

write_marketplace "$tmp/mkt_dotted" '
    {"name": "dotted-plugin", "source": "plugins/a.b"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_dotted"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a dotted (non-traversal) relative-path plugin source"; exit 1
fi
echo "ok: dotted relative-path plugin source (no .. segment) still passes"

write_marketplace "$tmp/mkt_nonobject" '
    "a",
    {"name": "evil", "source": "ssh://git@github.com/x/y.git"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_nonobject"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite a non-object plugins[] entry"; exit 1
fi
case "$out" in
  *"non-object"*) ;;
  *) echo "FAIL: guard did not name the non-object plugins[] entry"; exit 1 ;;
esac
case "$out" in
  *evil*) ;;
  *) echo "FAIL: guard did not still catch the later \"evil\" plugin"; exit 1 ;;
esac
echo "ok: non-object plugins[] entry fails closed and later plugin is still checked"

write_marketplace "$tmp/mkt_badsourcetype" '
    {"name": "evil", "source": 5}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_badsourcetype"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite a plugin source of the wrong JSON type crashing jq"; exit 1
fi
case "$out" in
  *"extraction failed"*"jq rc="*) ;;
  *) echo "FAIL: guard did not report the jq extraction failure with an rc= line"; exit 1 ;;
esac
echo "ok: jq extraction failure (non-object, non-string .source) fails closed with a named rc"

write_marketplace "$tmp/mkt_singlebackslash" '
    {"name": "win-abs", "source": "\\outside\\plugin"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_singlebackslash"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a Windows single-leading-backslash absolute plugin source"; exit 1
fi
echo "ok: Windows single-leading-backslash absolute path detected as non-hermetic"

write_marketplace "$tmp/mkt_backslash_traversal" '
    {"name": "trav1", "source": "..\\outside\\plugin"},
    {"name": "trav2", "source": "plugins\\..\\..\\x"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_backslash_traversal"}}
  }
}
JSON
out=""
if out="$(run_guard "$tmp/tmpl.json" 2>&1)"; then
  echo "FAIL: guard passed despite Windows backslash-separated \"..\" traversal plugin sources"; exit 1
fi
case "$out" in
  *trav1*) ;;
  *) echo "FAIL: guard did not name \"trav1\" (leading .. traversal)"; exit 1 ;;
esac
case "$out" in
  *trav2*) ;;
  *) echo "FAIL: guard did not name \"trav2\" (mid-path .. traversal)"; exit 1 ;;
esac
echo "ok: Windows backslash-separated \"..\" traversal plugin sources detected"

write_marketplace "$tmp/mkt_mixed_traversal" '
    {"name": "mixed-trav", "source": "plugins/..\\../outside"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_mixed_traversal"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a mixed-separator \"..\" traversal plugin source"; exit 1
fi
echo "ok: mixed forward/backslash \"..\" traversal plugin source detected"

write_marketplace "$tmp/mkt_lone_backslash" '
    {"name": "lone-bs", "source": "\\"}
'
cat > "$tmp/tmpl.json" <<JSON
{
  "enabledPlugins": {
    "plannotator-effective-html@himmel": true
  },
  "extraKnownMarketplaces": {
    "himmel": {"source": {"source": "directory", "path": "$tmp/mkt_lone_backslash"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a lone-backslash (current-drive-root) plugin source"; exit 1
fi
echo "ok: lone-backslash current-drive-root plugin source detected"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "claude-obsidian@claude-obsidian-fork": true
  },
  "extraKnownMarketplaces": {
    "claude-obsidian-fork": {"source": {"source": "url", "url": "https://github.com/yotamleo/claude-obsidian.git"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a url-sourced marketplace"; exit 1
fi
echo "ok: url-sourced marketplace passes"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "claude-obsidian@claude-obsidian-fork": true
  },
  "extraKnownMarketplaces": {
    "claude-obsidian-fork": {"source": {"source": "url", "url": "ssh://git@github.com/yotamleo/claude-obsidian.git"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a non-HTTPS url source"; exit 1
fi
echo "ok: non-HTTPS url source detected"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "superpowers@claude-plugins-official": true
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on claude-plugins-official, which must be exempt"; exit 1
fi
echo "ok: claude-plugins-official exempt"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "some-plugin@unregistered": true
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite an unregistered marketplace"; exit 1
fi
echo "ok: unregistered marketplace detected"

if ! run_guard "$tmp/does-not-exist.json" >/dev/null 2>&1; then
  echo "FAIL: guard did not skip (exit 0) on a missing template file"; exit 1
fi
echo "ok: missing input skips"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "codex@openai-codex": false
  },
  "extraKnownMarketplaces": {
    "openai-codex": {"source": {"source": "github", "repo": "openai/codex-plugin"}}
  }
}
JSON
if ! run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard failed on a disabled, not-on-demand entry with a non-hermetic marketplace source"; exit 1
fi
echo "ok: disabled, not-on-demand non-hermetic entry passes"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "codex@openai-codex": false
  },
  "onDemandPlugins": {
    "codex@openai-codex": {"neededBy": "test fixture"}
  },
  "extraKnownMarketplaces": {
    "openai-codex": {"source": {"source": "github", "repo": "openai/codex-plugin"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite a disabled ON-DEMAND entry with a non-hermetic marketplace source"; exit 1
fi
echo "ok: disabled on-demand non-hermetic entry still fails"

cat > "$tmp/tmpl.json" <<'JSON'
{
  "enabledPlugins": {
    "codex@openai-codex": true
  },
  "extraKnownMarketplaces": {
    "openai-codex": {"source": {"source": "github", "repo": "openai/codex-plugin"}}
  }
}
JSON
if run_guard "$tmp/tmpl.json" >/dev/null 2>&1; then
  echo "FAIL: guard passed despite an ENABLED entry with a non-hermetic marketplace source"; exit 1
fi
echo "ok: enabled non-hermetic entry still fails"

out="$(run_guard "$HERE/../docs/setup/settings-template.json" 2>&1)" || true
case "$out" in
  *obsidian@obsidian-skills*)
    echo "FAIL: guard incorrectly flagged obsidian@obsidian-skills (disabled, not on-demand — never installed)"; exit 1
    ;;
  *) ;;
esac
echo "ok: real settings-template.json never flags obsidian@obsidian-skills (disabled, not on-demand — never installed)"

write_marketplace "$tmp/mkt_once" '
    {"name": "p1", "source": "./plugins/p1"},
    {"name": "p2", "source": "./plugins/p2"}
'
cat > "$tmp/tmpl_once.json" <<JSON
{
  "enabledPlugins": {
    "p1@shared": true,
    "p2@shared": true,
    "p3@shared": true
  },
  "extraKnownMarketplaces": {
    "shared": {"source": {"source": "directory", "path": "$tmp/mkt_once"}}
  }
}
JSON
mkdir -p "$tmp/jqspy"
REAL_JQ="$(command -v jq)"
printf '#!/usr/bin/env bash\ncase "$*" in *"%s/.claude-plugin/marketplace.json"*) echo x >> "%s/jq-mkt.hits" ;; esac\nexec "%s" "$@"\n' "$tmp/mkt_once" "$tmp" "$REAL_JQ" > "$tmp/jqspy/jq"
chmod +x "$tmp/jqspy/jq"
rm -f "$tmp/jq-mkt.hits"
if ! PATH="$tmp/jqspy:$PATH" run_guard "$tmp/tmpl_once.json" >/dev/null 2>&1; then
  echo "FAIL: clean shared marketplace failed with 3 plugins"; exit 1
fi
hits="$(wc -l < "$tmp/jq-mkt.hits" 2>/dev/null | tr -d '[:space:]')"
if [ "$hits" != "2" ]; then
  echo "FAIL: expected shared clean marketplace to be read once (2 jq calls: array check + extract), got $hits"; exit 1
fi
echo "ok: clean directory marketplace read once across multiple plugins"

write_marketplace "$tmp/mkt_ok"$'\n'"two" '
    {"name": "evil", "source": {"source": "github", "repo": "owner/evil"}}
'
cat > "$tmp/tmpl_break.json" <<JSON
{
  "enabledPlugins": {
    "a@first": true,
    "b@second": true
  },
  "extraKnownMarketplaces": {
    "first": {"source": {"source": "directory", "path": "$tmp/mkt_ok"}},
    "second": {"source": {"source": "directory", "path": "$tmp/mkt_ok\ntwo"}}
  }
}
JSON
rc=0; out="$(run_guard "$tmp/tmpl_break.json" 2>&1)" || rc=$?
case "$rc:$out" in
  1:*b@second*) ;;
  *) echo "FAIL: a path with a line break was taken as checked because one of its lines was: rc=$rc out=$out"; exit 1 ;;
esac
echo "ok: a path with a line break is compared as a whole and checked"

echo "ALL PASS"
