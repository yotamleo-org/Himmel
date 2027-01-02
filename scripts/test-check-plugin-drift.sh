#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# Smoke test for scripts/check-plugin-drift.sh.
# Structural checks (no network needed) + one end-to-end run (uses network iff
# gh is available; the script itself fail-opens when it isn't).
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCRIPT="$ROOT/scripts/check-plugin-drift.sh"
MJSON="$ROOT/marketplace/.claude-plugin/marketplace.json"
fails=0
PIN_EMPTY="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-pinempty.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }; export DRIFT_PIN_ROOT="$PIN_EMPTY"
QUOTA_TMP="$(mktemp -d -t pdrift-quota.XXXXXX)" || exit 1; export HIMMEL_QUOTA_DIR="$QUOTA_TMP"; trap 'rm -rf "$QUOTA_TMP"' EXIT
ok() { echo "ok - $1"; }
bad() { echo "FAIL - $1" >&2; fails=$((fails + 1)); }

# shellcheck source=lib/host-caps.sh
. "$ROOT/scripts/lib/host-caps.sh"
if host_symlinks_real; then
  tool_link() { ln -s "$1" "$2" 2>/dev/null; }
else
  tool_link() { printf '#!/bin/sh\nexec "%s" "$@"\n' "$1" > "$2" && chmod +x "$2"; }
fi

if bash -n "$SCRIPT"; then ok "syntax (bash -n)"; else bad "syntax"; fi

pins="$(python3 - "$MJSON" <<'PY' | tr -d '\r'
import json, sys
m = json.load(open(sys.argv[1]))
for p in m.get("plugins", []):
    s = p.get("source")
    if isinstance(s, dict) and s.get("source") in ("github", "url") and (s.get("ref") or s.get("sha")):
        print(p["name"])
PY
)"
if grepq "$pins" -x "claude-obsidian"; then bad "claude-obsidian pin still present — retired by Decision 2033"; else ok "claude-obsidian pin absent — retired"; fi
if grepq "$pins" -x "obsidian"; then bad "obsidian pin still present — should have been dropped"; else ok "obsidian (kepano) pin absent — dropped as expected"; fi
if grepq "$pins" -x "plannotator-effective-html"; then ok "parser finds plannotator-effective-html SHA-only pin"; else bad "parser missing plannotator-effective-html (SHA-only pin)"; fi

for pin in "$ROOT"/marketplace/plugins/*/UPSTREAM_PIN; do
  [ -f "$pin" ] || continue
  plug="$(basename "$(dirname "$pin")")"
  for field in upstream_repo upstream_path upstream_sha256; do
    if grep -q "^${field}=" "$pin"; then ok "$plug UPSTREAM_PIN has $field"; else bad "$plug UPSTREAM_PIN missing $field"; fi
  done
done

UPS="$ROOT/scripts/plugin-upstreams.json"
if [ -f "$UPS" ]; then
  ok "plugin-upstreams.json present"
  if python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$UPS" >/dev/null 2>&1; then
    ok "plugin-upstreams.json is valid JSON"
  else
    bad "plugin-upstreams.json is not valid JSON"
  fi
  if python3 -c "import json,sys; sys.exit(1 if 'claude-obsidian' in json.load(open(sys.argv[1])) else 0)" "$UPS"; then ok "plugin-upstreams.json carries no claude-obsidian override"; else bad "plugin-upstreams.json still carries a claude-obsidian override"; fi
else
  bad "plugin-upstreams.json missing"
fi

TAG_RE='^v?[0-9]+\.[0-9]+(\.[0-9]+)?$'
eval "$(sed -n '/^highest_version() {/,/^}/p' "$SCRIPT")"
pick() { printf '%s\n' "$1" | grep -E "$TAG_RE" | highest_version; }
if [ "$(pick "$(printf 'v1.9.1\nv1.9.2\nv1.9.2-alpha\nv1.8.1\n')")" = "v1.9.2" ]; then ok "stable-tag select: prerelease of current version ignored"; else bad "prerelease leaked into latest"; fi
if [ "$(pick "$(printf 'v1.9.2\nv1.9.3\n')")" = "v1.9.3" ]; then ok "stable-tag select: newer stable wins"; else bad "newer stable not selected"; fi
if [ -z "$(pick "$(printf 'v1.9.2-alpha\nv1.9.3-rc1\n')")" ]; then ok "stable-tag select: all-prerelease -> empty (drives the UNCHECKED path)"; else bad "all-prerelease should select nothing, got '$(pick "$(printf 'v1.9.2-alpha\nv1.9.3-rc1\n')")'"; fi

REG="$ROOT/scripts/upstreams.json"
if python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$REG" >/dev/null 2>&1; then ok "upstreams.json is valid JSON"; else bad "upstreams.json is not valid JSON"; fi
reg_probe="$(python3 - "$REG" <<'PY' 2>/dev/null | tr -d '\r'
import json,sys
d=json.load(open(sys.argv[1]))
for e in d.get("entries",[]):
    if e.get("name") == "qmd":
        print("|".join([e.get("name",""), e.get("tracked_repo",""), e.get("kind",""), e.get("mode",""), e.get("latest_source","")]))
PY
)"
if grepq "$reg_probe" 'qmd|tobi/qmd|tag_release|base'; then ok "qmd entry -> true upstream tobi/qmd, tag_release/base"; else bad "qmd registry entry wrong/missing: $(printf '%s' "$reg_probe" | grep '^qmd')"; fi

audit_out="$(python3 - "$ROOT" "$REG" "$UPS" <<'PY' 2>&1
import json, pathlib, re, subprocess, sys
root = pathlib.Path(sys.argv[1])
reg = json.load(open(sys.argv[2], encoding='utf-8'))
ups = json.load(open(sys.argv[3], encoding='utf-8'))
entries = {e['name']: e for e in reg.get('entries', [])}

assert 'claude-obsidian' not in ups
for gone in ('claude-obsidian', 'luna-calendar', 'luna-dataview', 'luna-obsidian-banners',
             'luna-obsidian-local-rest-api', 'luna-qmd-as-md-obsidian'):
    assert gone not in entries, gone + ' is not bundled and must not be drift-checked'

rows = {f['fork_repo'].split('/')[-1] for f in reg.get('forks', [])}
for retired in ('claude-obsidian', 'claude-squad', 'effective-html', 'hermes-agent', 'home-assistant.io', 'obsidian-skills'):
    assert retired not in rows, retired + ' is a retired fork and must have no row in upstreams.json forks'

qmd = entries['qmd']
assert qmd['tracked_repo'] == 'tobi/qmd'
# re-carried the fork (launcher signal forwarding) until
# tobi/qmd#1030 lands; an earlier change drops this block again.
assert qmd['fork']['fork_repo'] == 'https://github.com/yotamleo-org/qmd.git'
assert qmd['fork']['upstream_repo'] == 'https://github.com/tobi/qmd.git'
assert qmd['fork']['pin_file'] == 'scripts/lib/qmd-bin.sh'
assert 'version_pin' not in qmd

# Every record of a copy names the commit of an entry that watches its path,
# or a name that the registry leaves out with a reason.
files = lambda *args: subprocess.run(['git', '-C', str(root), *args], capture_output=True, text=True, check=True).stdout.split()
copies = files('ls-files', '*VENDORED.md') + files('grep', '-l', 'Vendored, pinned to a commit', '--', '.claude', ':!*VENDORED.md')
assert len(copies) >= 11, copies
pinned = [e for e in entries.values() if e.get('kind') == 'commit_head' and e.get('mode') == 'pin']
sources = {(u.get('upstream_repo'), u.get('ref') if u.get('track') == 'head' else u.get('synced_base', '').lstrip('v')) for u in ups.values() if isinstance(u, dict)}
left_out = ' '.join(row['reason'] for row in reg['coverage_audit']['skips'])
for copy in copies:
    text = (root / copy).read_text(encoding='utf-8')
    watched = any(e['pinned_commit'] in text and e['tracked_repo'] in text and (not e.get('paths') or any(p in text for p in e['paths'])) for e in pinned)
    from_line = re.findall(r'^vendored_from=(\S+)@(\S+)', text, re.M)
    assert watched or (from_line and set(from_line) <= sources) or copy in left_out, copy + ' names no commit and path of the watch'
pstack = [p for e in pinned if e['tracked_repo'] == 'cursor/plugins' for p in e['paths']]
for name in json.loads((root / 'marketplace/plugins/pstack/vendor-hashes.json').read_text(encoding='utf-8'))['files']:
    assert any(('pstack/' + name + '/').startswith(p + '/') for p in pstack), 'pstack/' + name + ' is carried and not watched'
# Forks himmel does not ship are excluded from the drift inventory.
excluded = {f['fork_repo'] for f in reg.get('forks', []) if f.get('exclude') is True}
for fork in ('yotamleo-org/core', 'yotamleo-org/graphify'):
    assert fork in excluded, fork + ' needs an exclude row in upstreams.json forks'

assert not (root / 'templates/luna-second-brain/.obsidian/plugins').exists()
assert not (root / 'templates/luna-second-brain/.obsidian/community-plugins.json').exists()
assert (root / 'templates/luna-second-brain/.obsidian/app.json').is_file()

audit = reg['coverage_audit']
covered = {row['name'] for row in audit['covered_elsewhere']}
skips = {row['name'] for row in audit['skips']}
assert 'scripts/lib pinned binaries' in covered
assert 'codex companion and installed marketplaces' in covered
assert 'claude-statusline' in skips
assert 'luna optional plugin pointers' in skips
print('ok')
PY
)"
audit_rc=$?
if [ "$audit_rc" -eq 0 ]; then
  ok "zero-gap inventory covers qmd (carried fork), no bundled desktop plugins or claude-obsidian, scripts/lib pins, codex dynamic discovery, and explicit skips"
else
  bad "zero-gap inventory invalid: $audit_out"
fi

W_MAN="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-manifest.XXXXXX")" || { bad "--manifest-only fixture: mktemp -d failed"; exit 1; }
mkdir -p "$W_MAN/plugin-a/.claude-plugin" "$W_MAN/plugin-b/.claude-plugin"
printf '{"name": "plugin-a", "description": "no version here"}\n' > "$W_MAN/plugin-a/.claude-plugin/plugin.json"
printf '{"name": "plugin-b", "version": "1.0.0"}\n' > "$W_MAN/plugin-b/.claude-plugin/plugin.json"
red_out="$(DRIFT_PLUGINS_DIR="$W_MAN" bash "$SCRIPT" --manifest-only 2>&1)"; red_rc=$?
if [ "$red_rc" -ne 0 ]; then ok "--manifest-only: RED — missing version exits non-zero"; else bad "--manifest-only: missing version did not fail (rc=0)"; fi
if grepq "$red_out" "plugin-a/.claude-plugin/plugin.json"; then ok "--manifest-only: RED names the offending manifest"; else bad "--manifest-only: RED output did not name plugin-a's manifest: $red_out"; fi
printf '{"name": "plugin-a", "version": "0.1.0"}\n' > "$W_MAN/plugin-a/.claude-plugin/plugin.json"
green_out="$(DRIFT_PLUGINS_DIR="$W_MAN" bash "$SCRIPT" --manifest-only 2>&1)"; green_rc=$?
if [ "$green_rc" -eq 0 ]; then ok "--manifest-only: GREEN — every manifest carries a version"; else bad "--manifest-only: GREEN fixture failed (rc=$green_rc): $green_out"; fi
rm -rf -- "$W_MAN"
real_out="$(bash "$SCRIPT" --manifest-only 2>&1)"; real_rc=$?
if [ "$real_rc" -eq 0 ]; then ok "--manifest-only: real tree — every marketplace plugin manifest carries a version"; else bad "--manifest-only: real tree failed (rc=$real_rc): $real_out"; fi

W_EMPTY="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-empty.XXXXXX")" || { bad "--manifest-only empty-dir fixture: mktemp -d failed"; exit 1; }
empty_out="$(DRIFT_PLUGINS_DIR="$W_EMPTY/no-such-dir" bash "$SCRIPT" --manifest-only 2>&1)"; empty_rc=$?
if [ "$empty_rc" -ne 0 ]; then ok "--manifest-only: RED — empty plugins dir exits non-zero"; else bad "--manifest-only: empty plugins dir did not fail (rc=0)"; fi
rm -rf -- "$W_EMPTY"

W_TYPE="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-type.XXXXXX")" || { bad "--manifest-only version-type fixture: mktemp -d failed"; exit 1; }
mkdir -p "$W_TYPE/plugin-c/.claude-plugin"
printf '{"name": "plugin-c", "version": true}\n' > "$W_TYPE/plugin-c/.claude-plugin/plugin.json"
DRIFT_PLUGINS_DIR="$W_TYPE" bash "$SCRIPT" --manifest-only >/dev/null 2>&1; type_rc=$?
if [ "$type_rc" -ne 0 ]; then ok "--manifest-only: RED — non-string version (bool) exits non-zero"; else bad "--manifest-only: non-string version did not fail (rc=0)"; fi
rm -rf -- "$W_TYPE"

W_NULL="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-null.XXXXXX")" || { bad "--manifest-only null-manifest fixture: mktemp -d failed"; exit 1; }
mkdir -p "$W_NULL/plugin-d/.claude-plugin"
printf 'null\n' > "$W_NULL/plugin-d/.claude-plugin/plugin.json"
null_out="$(DRIFT_PLUGINS_DIR="$W_NULL" bash "$SCRIPT" --manifest-only 2>&1)"; null_rc=$?
if [ "$null_rc" -ne 0 ]; then ok "--manifest-only: RED — non-object manifest (null) exits non-zero"; else bad "--manifest-only: non-object manifest did not fail (rc=0)"; fi
if grepq "$null_out" "Traceback"; then bad "--manifest-only: non-object manifest crashed instead of failing cleanly: $null_out"; else ok "--manifest-only: non-object manifest fails cleanly, no traceback"; fi
rm -rf -- "$W_NULL"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
W_BUMP="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-bump.XXXXXX")" || { bad "--bump-required fixture: mktemp -d failed"; exit 1; }
(
  set -e
  cd "$W_BUMP"
  git init -q
  git config user.email test@example.com
  git config user.name test
  mkdir -p marketplace/plugins/plugin-a/.claude-plugin marketplace/plugins/plugin-a/skills
  printf '{"name": "plugin-a", "version": "0.1.0"}\n' > marketplace/plugins/plugin-a/.claude-plugin/plugin.json
  printf '# skill\n' > marketplace/plugins/plugin-a/skills/one.md
  mkdir -p marketplace/.claude-plugin
  printf '{"plugins": [{"name": "plugin-a", "source": "./plugins/plugin-a"}]}\n' > marketplace/.claude-plugin/marketplace.json
  printf '1.0.0\n' > VERSION
  git add -A
  git commit -q -m 'chore: seed plugin-a'
)
if git -C "$W_BUMP" ls-files --error-unmatch marketplace/plugins/plugin-a/.claude-plugin/plugin.json >/dev/null 2>&1; then ok "--bump-required fixture: seed tracks plugin-a manifest"; else bad "--bump-required fixture: seed did not track plugin-a manifest"; fi
(cd "$W_BUMP" && printf '# skill v2\n' > marketplace/plugins/plugin-a/skills/one.md && git add -A)
staged_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; staged_rc=$?
if [ "$staged_rc" -ne 0 ] && grepq "$staged_out" "plugin-a changed but its plugin.json version 0.1.0 is not above 0.1.0"; then ok "--bump-required (staged): a plugin edit with no version change is refused"; else bad "--bump-required (staged): unbumped edit passed (rc=$staged_rc): $staged_out"; fi
(cd "$W_BUMP" && printf '{"name": "plugin-a", "version": "0.1.1"}\n' > marketplace/plugins/plugin-a/.claude-plugin/plugin.json && git add -A)
staged_red_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; staged_red_rc=$?
if [ "$staged_red_rc" -eq 0 ] && grepq "$staged_red_out" "every changed plugin carries a version bump above the base"; then ok "(11344-a6) --bump-required (staged): an edit plus a version bump passes"; else bad "--bump-required (staged): bumped edit refused (rc=$staged_red_rc): $staged_red_out"; fi
(cd "$W_BUMP" && printf '1.1.0\n' > VERSION && git add -A)
staged_rel_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; staged_rel_rc=$?
if [ "$staged_rel_rc" -eq 0 ] && grepq "$staged_rel_out" "release cut: every changed plugin version is above the base"; then ok "--bump-required (staged): a release cut may raise a plugin version"; else bad "--bump-required (staged): release cut failed (rc=$staged_rel_rc): $staged_rel_out"; fi
(cd "$W_BUMP" && printf '{"name": "plugin-a", "version": "0.0.9"}\n' > marketplace/plugins/plugin-a/.claude-plugin/plugin.json && git add -A)
staged_low_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; staged_low_rc=$?
if [ "$staged_low_rc" -ne 0 ] && grepq "$staged_low_out" "is not above 0.1.0"; then ok "--bump-required (staged): a release cut that lowers a version fails"; else bad "--bump-required (staged): lowered release-cut version passed (rc=$staged_low_rc): $staged_low_out"; fi
(cd "$W_BUMP" && printf '{"name": "plugin-a", "version": "0.1.0"}\n' > marketplace/plugins/plugin-a/.claude-plugin/plugin.json && git add -A)
staged_same_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; staged_same_rc=$?
if [ "$staged_same_rc" -ne 0 ] && grepq "$staged_same_out" "plugin-a's plugin.json version 0.1.0 is not above 0.1.0"; then ok "--bump-required (staged): a release cut that edits a plugin without raising it fails"; else bad "--bump-required (staged): release cut with an unraised edited plugin passed (rc=$staged_same_rc): $staged_same_out"; fi
(cd "$W_BUMP" && printf '{"name": "plugin-a", "version": "0.1.1"}\n' > marketplace/plugins/plugin-a/.claude-plugin/plugin.json && git add -A && git commit -q -m 'chore(release): VERSION 1.1.0, plugin-a 0.1.1')
clean_trace="$(cd "$W_BUMP" && bash -x "$SCRIPT" --bump-required 2>&1)"
if grepq "$clean_trace" "vm-mode.sh"; then ok "--bump-required without --staged still runs the full check on a clean index"; else bad "--bump-required without --staged took the staged-index early exit on a clean index"; fi
clean_staged_trace="$(cd "$W_BUMP" && bash -x "$SCRIPT" --bump-required --staged 2>&1)"
if grepq "$clean_staged_trace" "vm-mode.sh"; then ok "--bump-required --staged still runs the full check on an empty index"; else bad "--bump-required --staged took the early exit on an empty index"; fi
(cd "$W_BUMP" && printf 'x\n' > unrelated.txt && git add unrelated.txt)
unrelated_trace="$(cd "$W_BUMP" && bash -x "$SCRIPT" --bump-required --staged 2>&1)"
(cd "$W_BUMP" && git reset -q && rm -f unrelated.txt)
if grepq "$unrelated_trace" "vm-mode.sh"; then bad "--bump-required --staged did not early-exit on an unrelated staged file"; else ok "--bump-required --staged exits early on an unrelated staged file"; fi

base_sha="$(cd "$W_BUMP" && git rev-parse HEAD)"
(cd "$W_BUMP" && printf '# skill v3\n' > marketplace/plugins/plugin-a/skills/one.md && git add -A && git commit -q -m 'fix: tweak plugin-a skill, no bump')
range_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required "$base_sha" 2>&1)"; range_rc=$?
if [ "$range_rc" -ne 0 ] && grepq "$range_out" "plugin-a changed but its plugin.json version 0.1.1 is not above 0.1.1"; then ok "--bump-required (range): a plugin edit with no version change is refused"; else bad "--bump-required (range): unbumped range change passed (rc=$range_rc): $range_out"; fi
(cd "$W_BUMP" && printf '{"name": "plugin-a", "version": "0.1.2"}\n' > marketplace/plugins/plugin-a/.claude-plugin/plugin.json && git add -A && git commit -q -m 'chore: bump plugin-a again')
range_red_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required "$base_sha" 2>&1)"; range_red_rc=$?
if [ "$range_red_rc" -eq 0 ] && grepq "$range_red_out" "every changed plugin carries a version bump above the base"; then ok "--bump-required (range): an edit plus a later bump passes"; else bad "--bump-required (range): bumped range refused (rc=$range_red_rc): $range_red_out"; fi
(cd "$W_BUMP" && mkdir -p marketplace/plugins/plugin-b/.claude-plugin && printf '{"name": "plugin-b", "version": "0.1.0"}\n' > marketplace/plugins/plugin-b/.claude-plugin/plugin.json && printf '{"plugins": [{"name": "plugin-a", "source": "./plugins/plugin-a"}, {"name": "plugin-b", "source": "./plugins/plugin-b"}]}\n' > marketplace/.claude-plugin/marketplace.json && git add -A)
new_plugin_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; new_plugin_rc=$?
if [ "$new_plugin_rc" -eq 0 ]; then ok "--bump-required (staged): a brand-new plugin passes"; else bad "--bump-required (staged): new plugin failed (rc=$new_plugin_rc): $new_plugin_out"; fi
(cd "$W_BUMP" && git commit -q -m 'feat: add plugin-b')
noop_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; noop_rc=$?
if [ "$noop_rc" -eq 0 ]; then ok "--bump-required (staged): no plugin changes -> pass"; else bad "--bump-required (staged): no-op case failed (rc=$noop_rc): $noop_out"; fi
(cd "$W_BUMP" && git rm -rq marketplace/plugins/plugin-b && printf '{"plugins": [{"name": "plugin-a", "source": "./plugins/plugin-a"}]}\n' > marketplace/.claude-plugin/marketplace.json && git add -A)
del_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; del_rc=$?
if [ "$del_rc" -eq 0 ]; then ok "--bump-required (staged): whole-plugin deletion passes"; else bad "--bump-required (staged): whole-plugin deletion failed (rc=$del_rc): $del_out"; fi
if grepq "$del_out" "plugin-b removed"; then ok "--bump-required (staged): whole-plugin deletion names the removed plugin"; else bad "--bump-required (staged): deletion output lacks 'plugin-b removed': $del_out"; fi
if grepq "$del_out" "Traceback"; then bad "--bump-required (staged): deletion leaked a traceback: $del_out"; else ok "--bump-required (staged): deletion leaks no traceback"; fi
(cd "$W_BUMP" && git restore --source=HEAD --staged --worktree -- marketplace && mkdir -p elsewhere/.claude-plugin && printf '{"name": "plugin-b", "version": "0.1.0"}\n' > elsewhere/.claude-plugin/plugin.json && printf '# edited\n' > elsewhere/extra.md && git rm -rq marketplace/plugins/plugin-b && ln -s ../../elsewhere marketplace/plugins/plugin-b && git add -A)
sym_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; sym_rc=$?
if [ "$sym_rc" -ne 0 ] && grepq "$sym_out" "is not above 0.1.0"; then ok "--bump-required (staged): plugin dir swapped for a symlink is not a removal"; else bad "--bump-required (staged): symlink swap passed: $sym_out"; fi
(cd "$W_BUMP" && git rm -q --cached marketplace/plugins/plugin-b elsewhere -r -f && rm -f marketplace/plugins/plugin-b && git restore --source=HEAD --staged --worktree -- marketplace && git mv marketplace/plugins/plugin-b moved-b && printf '{"plugins": [{"name": "plugin-a", "source": "./plugins/plugin-a"}, {"name": "plugin-b", "source": "../moved-b"}]}\n' > marketplace/.claude-plugin/marketplace.json && git add -A)
mv_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; mv_rc=$?
if [ "$mv_rc" -ne 0 ] && grepq "$mv_out" "is not above 0.1.0"; then ok "--bump-required (staged): plugin moved out with marketplace.json repointed is not a removal"; else bad "--bump-required (staged): move-out passed: $mv_out"; fi
(cd "$W_BUMP" && git rm -q -r -f --cached moved-b elsewhere && git restore --source=HEAD --staged --worktree -- marketplace && git rm -q marketplace/plugins/plugin-a/.claude-plugin/plugin.json)
del_part_out="$(cd "$W_BUMP" && bash "$SCRIPT" --bump-required 2>&1)"; del_part_rc=$?
if [ "$del_part_rc" -ne 0 ] && grepq "$del_part_out" "is not above 0.1.2"; then ok "--bump-required (staged): manifest-only deletion still fails"; else bad "--bump-required (staged): manifest-only deletion passed: $del_part_out"; fi
rm -rf -- "$W_BUMP"

bump_fixture() {
  (
    set -e
    mkdir -p "$1" && cd "$1"
    git init -q
    git config user.email test@example.com
    git config user.name test
    mkdir -p "marketplace/plugins/$2/.claude-plugin" marketplace/.claude-plugin
    printf '{"name": "%s", "version": "0.1.0"}\n' "$2" > "marketplace/plugins/$2/.claude-plugin/plugin.json"
    printf '# skill body line one\n# skill body line two\n# skill body line three\n' > "marketplace/plugins/$2/skill.md"
    printf '{"plugins": [{"name": "%s", "source": "./plugins/%s"}]}\n' "$2" "$2" > marketplace/.claude-plugin/marketplace.json
    git add -A
    git commit -q -m seed
  )
}
bump_run() {
  if ! git -C "$1" rev-parse -q --verify HEAD >/dev/null 2>&1 || git -C "$1" diff --cached --quiet; then
    bad "--bump-required fixture $1: seed or mutation did not stage a change"
  fi
  br_out="$(cd "$1" && bash "$SCRIPT" --bump-required 2>&1)"; br_rc=$?
}
W_REN="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-ren.XXXXXX")" || { bad "rename fixtures: mktemp -d failed"; exit 1; }
P="marketplace/plugins"

bump_fixture "$W_REN/a" foo
(cd "$W_REN/a" && git mv "$P/foo" "$P/bar" && printf '# skill body line one\n# skill body line two\n# skill body line 3\n' > "$P/bar/skill.md" && git add -A)
bump_run "$W_REN/a"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (staged):RED — rename foo to bar with an edit drops foo's version and fails"; else bad "--bump-required (staged): rename with edit passed: $br_out"; fi

bump_fixture "$W_REN/b" foo
(cd "$W_REN/b" && git mv "$P/foo" "$P/foo-tmp" && git mv "$P/foo-tmp" "$P/Foo" && printf '# skill body line one\n# skill body line two\n# skill body line 3\n' > "$P/Foo/skill.md" && git add -A)
bump_run "$W_REN/b"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (staged):RED — case-only rename with an edit drops the version and fails"; else bad "--bump-required (staged): case-only rename passed: $br_out"; fi

bump_fixture "$W_REN/c" foo
(cd "$W_REN/c" && mkdir "$P/foo-copy" && cp -R "$P/foo/." "$P/foo-copy/" && printf '# skill body line one\n# skill body line two\n# skill body line 3\n' > "$P/foo-copy/skill.md" && git rm -rq "$P/foo" && ln -s foo-copy "$P/foo" && git add -A)
bump_run "$W_REN/c"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (staged):RED — foo swapped for a symlink to an edited copy fails"; else bad "--bump-required (staged): symlink-to-copy swap passed: $br_out"; fi

bump_fixture "$W_REN/dc" "plügin"
(cd "$W_REN/dc" && printf '# edited\n' > "$P/plügin/skill.md" && git add -A)
bump_run "$W_REN/dc"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "plügin changed but its plugin.json version 0.1.0 is not above 0.1.0"; then ok "--bump-required (staged):RED — an unbumped edit to a non-ASCII-named plugin fails and names it"; else bad "--bump-required (staged): unbumped non-ASCII plugin edit passed: $br_out"; fi

bump_fixture "$W_REN/d" "plügin"
(cd "$W_REN/d" && printf '# edited\n' > "$P/plügin/skill.md" && printf '{"name": "plügin", "version": "0.1.1"}\n' > "$P/plügin/.claude-plugin/plugin.json" && git add -A)
bump_run "$W_REN/d"
if [ "$br_rc" -eq 0 ]; then ok "--bump-required (staged): control — a bumped edit to a non-ASCII-named plugin passes"; else bad "--bump-required (staged): bumped non-ASCII plugin edit failed: $br_out"; fi

bump_fixture "$W_REN/e" foo
(cd "$W_REN/e" && mkdir elsewhere && cp -R "$P/foo/." elsewhere/ && printf '# edited\n' > elsewhere/skill.md && git rm -rq "$P/foo" && ln -s ../../elsewhere "$P/foo" && printf '{"plugins": []}\n' > marketplace/.claude-plugin/marketplace.json && git add -A)
bump_run "$W_REN/e"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (staged):symlink swap with the marketplace entry removed is not a removal"; else bad "--bump-required (staged): symlink swap with entry removed passed: $br_out"; fi

bump_fixture "$W_REN/f" foo
(cd "$W_REN/f" && git rm -rq "$P/foo" marketplace/.claude-plugin/marketplace.json)
bump_run "$W_REN/f"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (staged):whole-plugin deletion with marketplace.json missing fails closed"; else bad "--bump-required (staged): deletion with no marketplace.json passed: $br_out"; fi

bump_fixture "$W_REN/g" foo
(cd "$W_REN/g" && git rm -rq "$P/foo" && printf '{"plugins": []}\n' > marketplace/.claude-plugin/marketplace.json && git add -A)
bump_run "$W_REN/g"
if [ "$br_rc" -eq 0 ]; then ok "--bump-required (staged): control — genuine whole-plugin deletion passes"; else bad "--bump-required (staged): genuine deletion failed: $br_out"; fi
bump_fixture "$W_REN/h" foo
(cd "$W_REN/h" && git mv "$P/foo" "$P/bar" && printf '{"name": "bar", "version": "0.1.0"}\n' > "$P/bar/.claude-plugin/plugin.json" && printf '{"plugins": [{"name": "bar", "source": "./plugins/bar"}]}\n' > marketplace/.claude-plugin/marketplace.json && git add -A)
bump_run "$W_REN/h"
if [ "$br_rc" -eq 0 ]; then ok "--bump-required (staged): control — rename with the entry repointed passes"; else bad "--bump-required (staged): proper rename failed: $br_out"; fi

NO_PY="$W_REN/no-python"
mkdir -p "$NO_PY"
printf '#!/bin/sh\nexit 1\n' > "$NO_PY/python3"
chmod +x "$NO_PY/python3"
bump_fixture "$W_REN/np" foo
(cd "$W_REN/np" && printf '{"name": "foo", "version": "0.1.0", "description": "new"}\n' > "$P/foo/.claude-plugin/plugin.json" && git add -A)
bump_run "$W_REN/np"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (staged): control — a manifest-only edit with no version change is refused"; else bad "--bump-required (staged): unbumped manifest-only edit passed: $br_out"; fi
PATH="$NO_PY:$PATH" bump_run "$W_REN/np"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "python3 does not start"; then ok "--bump-required (staged):RED — a manifest-only edit is refused when python3 does not start"; else bad "--bump-required (staged): manifest-only edit with a python3 that does not start (rc=$br_rc): $br_out"; fi
PYTHONHOME="$NO_PY" bump_run "$W_REN/np"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (staged):RED — a PYTHONHOME that stops python3 does not hide a manifest-only edit"; else bad "--bump-required (staged): manifest-only edit under a wrong PYTHONHOME (rc=$br_rc): $br_out"; fi
LATE_PY="$W_REN/late-python"
mkdir -p "$LATE_PY"
cat > "$LATE_PY/python3" <<'PYSTUB'
#!/bin/sh
case "$*" in
  *"$PY_FAILS_ON"*)
    echo x >> "$PY_COUNT"
    [ "$(wc -l < "$PY_COUNT")" -lt "${PY_FAILS_FROM:-1}" ] || exit 1
    ;;
esac
exec "$REAL_PY" "$@"
PYSTUB
chmod +x "$LATE_PY/python3"
REAL_PY="$(command -v python3)"
PY_COUNT="$W_REN/late-python.count"
export REAL_PY PY_COUNT
PY_FAILS_ON=d.pop PATH="$LATE_PY:$PATH" bump_run "$W_REN/np"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "python3 failed while it read"; then ok "--bump-required (staged):RED — a manifest-only edit is refused when python3 fails at the compare"; else bad "--bump-required (staged): manifest-only edit with a python3 that fails at the compare (rc=$br_rc): $br_out"; fi
bump_fixture "$W_REN/nv" foo
(cd "$W_REN/nv" && printf '{"name": "foo", "version": "0.1.1"}\n' > "$P/foo/.claude-plugin/plugin.json" && git add -A)
bump_run "$W_REN/nv"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "no other file of foo changed"; then ok "--bump-required (staged): control — a version edit with no other change is refused"; else bad "--bump-required (staged): a bare version edit passed: $br_out"; fi
PY_FAILS_ON='get("version"' PATH="$LATE_PY:$PATH" bump_run "$W_REN/nv"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "python3 failed while it read"; then ok "--bump-required (staged):RED — a bare version edit is refused when python3 fails at the version read"; else bad "--bump-required (staged): bare version edit with a python3 that fails at the version read (rc=$br_rc): $br_out"; fi
PY_FAILS_ON='["plugins"]' PATH="$LATE_PY:$PATH" bump_run "$W_REN/g"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "python3 failed while it read marketplace.json"; then ok "--bump-required (staged):RED — a plugin removal names a python3 that fails at marketplace.json"; else bad "--bump-required (staged): plugin removal with a python3 that fails at marketplace.json (rc=$br_rc): $br_out"; fi
bump_fixture "$W_REN/eq" foo
(
  set -e
  cd "$W_REN/eq"
  git checkout -q -b tip
  printf '{"name": "foo", "version": "0.1.1"}\n' > "$P/foo/.claude-plugin/plugin.json"
  printf '# tip\n' > "$P/foo/skill.md"
  git commit -qam tip
  git checkout -q -b change HEAD~1
  printf '{"name": "foo", "version": "0.1.1"}\n' > "$P/foo/.claude-plugin/plugin.json"
  printf '# change\n' > "$P/foo/skill.md"
  git commit -qam change
)
br_out="$(cd "$W_REN/eq" && bash "$SCRIPT" --bump-required tip 2>&1)"; br_rc=$?
if [ "$br_rc" -eq 0 ] && grepq "$br_out" "equals the base tip"; then ok "--bump-required (range): control — a version raised on both sides is accepted"; else bad "--bump-required (range): equal raise failed (rc=$br_rc): $br_out"; fi
rm -f "$PY_COUNT"
br_out="$(cd "$W_REN/eq" && PY_FAILS_ON='get("version"' PY_FAILS_FROM=4 PATH="$LATE_PY:$PATH" bash "$SCRIPT" --bump-required tip 2>&1)"; br_rc=$?
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "python3 failed while it read"; then ok "--bump-required (range):RED — a python3 that fails at an older manifest of the base is named"; else bad "--bump-required (range): python3 that fails at an older manifest of the base (rc=$br_rc): $br_out"; fi

bump_range_run() {
  local seed
  seed="$(git -C "$1" rev-parse -q --verify HEAD)" || { bad "--bump-required range fixture $1: no seed commit"; return; }
  if git -C "$1" diff --cached --quiet; then
    bad "--bump-required range fixture $1: mutation did not stage a change"
  fi
  git -C "$1" commit -q -m mutate
  br_out="$(cd "$1" && bash "$SCRIPT" --bump-required "$seed" 2>&1)"; br_rc=$?
}

bump_fixture "$W_REN/ra" foo
(cd "$W_REN/ra" && git mv "$P/foo" "$P/bar" && printf '# skill body line one\n# skill body line two\n# skill body line 3\n' > "$P/bar/skill.md" && git add -A)
bump_range_run "$W_REN/ra"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "is not above 0.1.0"; then ok "--bump-required (range):RED — rename foo to bar with an edit drops foo's version and fails"; else bad "--bump-required (range): rename with edit passed: $br_out"; fi

bump_fixture "$W_REN/rd" "plügin"
(cd "$W_REN/rd" && printf '# edited\n' > "$P/plügin/skill.md" && printf '{"name": "plügin", "version": "0.1.1"}\n' > "$P/plügin/.claude-plugin/plugin.json" && git add -A)
bump_range_run "$W_REN/rd"
if [ "$br_rc" -eq 0 ]; then ok "--bump-required (range): control — a bumped edit to a non-ASCII-named plugin passes"; else bad "--bump-required (range): bumped non-ASCII plugin edit failed: $br_out"; fi

bump_fixture "$W_REN/rdc" "plügin"
(cd "$W_REN/rdc" && printf '# edited\n' > "$P/plügin/skill.md" && git add -A)
bump_range_run "$W_REN/rdc"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "plügin changed but its plugin.json version 0.1.0 is not above 0.1.0"; then ok "--bump-required (range):RED — an unbumped edit to a non-ASCII-named plugin fails and names it"; else bad "--bump-required (range): unbumped non-ASCII plugin edit passed: $br_out"; fi

bump_fixture "$W_REN/rnp" foo
(cd "$W_REN/rnp" && printf '{"name": "foo", "version": "0.1.0", "description": "new"}\n' > "$P/foo/.claude-plugin/plugin.json" && git add -A)
PATH="$NO_PY:$PATH" bump_range_run "$W_REN/rnp"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "python3 does not start"; then ok "--bump-required (range):RED — a manifest-only edit is refused when python3 does not start"; else bad "--bump-required (range): manifest-only edit with a python3 that does not start (rc=$br_rc): $br_out"; fi

bump_quoted_edit() {
  (cd "$1" && printf '# edited\n' > "$P/foo/a\"b.md" && git add -A)
}
bump_fixture "$W_REN/q" foo
bump_quoted_edit "$W_REN/q"
bump_run "$W_REN/q"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "quoted by git"; then ok "--bump-required (staged):RED — a git-quoted changed path fails closed"; else bad "--bump-required (staged): quoted path passed: $br_out"; fi
bump_fixture "$W_REN/rq" foo
bump_quoted_edit "$W_REN/rq"
bump_range_run "$W_REN/rq"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "quoted by git"; then ok "--bump-required (range):RED — a git-quoted changed path fails closed"; else bad "--bump-required (range): quoted path passed: $br_out"; fi

bump_fixture "$W_REN/big" foo
bump_quoted_edit "$W_REN/big"
for i in $(seq 1 20000); do : > "$W_REN/big/$P/foo/$(printf 'z%0200d' "$i").md"; done
(cd "$W_REN/big" && git add -A)
big_bytes="$(git -C "$W_REN/big" -c core.quotePath=false diff --cached --name-only -- "$P" | wc -c)"
if [ "$big_bytes" -gt 4194304 ]; then ok "--bump-required: big changed-path fixture exceeds 4 MiB"; else bad "--bump-required: big changed-path fixture is not over 4 MiB ($big_bytes bytes)"; fi
bump_run "$W_REN/big"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "quoted by git"; then ok "--bump-required (staged):RED — a quoted path ahead of a changed list over 4 MiB still fails closed"; else bad "--bump-required (staged): quoted path in a big list passed: $br_out"; fi
rm -rf -- "$W_REN"

W_DOD="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-dod.XXXXXX")" || { bad "bump-per-PR fixtures: mktemp -d failed"; exit 1; }
P="marketplace/plugins"
bumped_line="check-plugin-drift --bump-required: every changed plugin carries a version bump above the base"
bump_edit() { printf '# edited\n' > "$1/$P/foo/skill.md"; }
bump_ver() { printf '{"name": "foo", "version": "%s"}\n' "$2" > "$1/$P/foo/.claude-plugin/plugin.json"; }

bump_fixture "$W_DOD/s1" foo
(bump_edit "$W_DOD/s1" && bump_ver "$W_DOD/s1" 0.1.1 && cd "$W_DOD/s1" && git add -A)
bump_run "$W_DOD/s1"
if [ "$br_rc" -eq 0 ] && grepq "$br_out" "$bumped_line"; then ok "--bump-required (staged): a plugin edit with a version bump passes"; else bad "--bump-required (staged): bumped plugin edit refused (rc=$br_rc): $br_out"; fi
bump_fixture "$W_DOD/r1" foo
(bump_edit "$W_DOD/r1" && bump_ver "$W_DOD/r1" 0.1.1 && cd "$W_DOD/r1" && git add -A)
bump_range_run "$W_DOD/r1"
if [ "$br_rc" -eq 0 ] && grepq "$br_out" "$bumped_line"; then ok "--bump-required (range): a plugin edit with a version bump passes"; else bad "--bump-required (range): bumped plugin edit refused (rc=$br_rc): $br_out"; fi

bump_fixture "$W_DOD/s2" foo
(bump_edit "$W_DOD/s2" && cd "$W_DOD/s2" && git add -A)
bump_run "$W_DOD/s2"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "foo changed but its plugin.json version 0.1.0 is not above 0.1.0"; then ok "--bump-required (staged): a plugin edit with no bump is refused and names the plugin"; else bad "--bump-required (staged): unbumped plugin edit passed or lacks the plugin name (rc=$br_rc): $br_out"; fi
bump_fixture "$W_DOD/r2" foo
(bump_edit "$W_DOD/r2" && cd "$W_DOD/r2" && git add -A)
bump_range_run "$W_DOD/r2"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "foo changed but its plugin.json version 0.1.0 is not above 0.1.0"; then ok "--bump-required (range): a plugin edit with no bump is refused and names the plugin"; else bad "--bump-required (range): unbumped plugin edit passed or lacks the plugin name (rc=$br_rc): $br_out"; fi

bump_fixture "$W_DOD/s3" foo
(bump_ver "$W_DOD/s3" 0.1.1 && cd "$W_DOD/s3" && git add -A)
bump_run "$W_DOD/s3"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "foo's plugin.json version went 0.1.0 -> 0.1.1 but no other file of foo changed"; then ok "--bump-required (staged): a bump with no plugin file change is refused"; else bad "--bump-required (staged): bump-only change passed or has the wrong message (rc=$br_rc): $br_out"; fi
bump_fixture "$W_DOD/r3" foo
(bump_ver "$W_DOD/r3" 0.1.1 && cd "$W_DOD/r3" && git add -A)
bump_range_run "$W_DOD/r3"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "foo's plugin.json version went 0.1.0 -> 0.1.1 but no other file of foo changed"; then ok "--bump-required (range): a bump with no plugin file change is refused"; else bad "--bump-required (range): bump-only change passed or has the wrong message (rc=$br_rc): $br_out"; fi

bump_fixture "$W_DOD/m1" foo
(cd "$W_DOD/m1" && printf '{"name": "foo", "version": "0.1.0", "description": "new"}\n' > "$P/foo/.claude-plugin/plugin.json" && git add -A)
bump_run "$W_DOD/m1"
if [ "$br_rc" -ne 0 ] && grepq "$br_out" "foo changed but its plugin.json version 0.1.0 is not above 0.1.0"; then ok "--bump-required (staged): a manifest description edit with no bump is refused"; else bad "--bump-required (staged): unbumped manifest edit passed (rc=$br_rc): $br_out"; fi
bump_fixture "$W_DOD/m2" foo
(cd "$W_DOD/m2" && printf '{"name": "foo", "version": "0.1.1", "description": "new"}\n' > "$P/foo/.claude-plugin/plugin.json" && git add -A)
bump_run "$W_DOD/m2"
if [ "$br_rc" -eq 0 ] && grepq "$br_out" "$bumped_line"; then ok "--bump-required (staged): a manifest description edit with a bump passes"; else bad "--bump-required (staged): bumped manifest edit refused (rc=$br_rc): $br_out"; fi

bump_fixture "$W_DOD/c1" foo
git -C "$W_DOD/c1" branch -m main || bad "c1 fixture: branch rename failed"
(cd "$W_DOD/c1" && git checkout -q -b feat && bump_edit "$W_DOD/c1" && bump_ver "$W_DOD/c1" 0.1.1 && git add -A && git commit -q -m 'fix: edit and bump' && printf '# edited again\n' > "$P/foo/skill.md" && git add -A) || bad "c1 fixture: history setup failed"
bump_run "$W_DOD/c1"
if [ "$br_rc" -eq 0 ] && grepq "$br_out" "$bumped_line"; then ok "--bump-required (staged): a second commit after the bump needs no second bump"; else bad "--bump-required (staged): second commit demanded another bump (rc=$br_rc): $br_out"; fi

bump_fixture "$W_DOD/b1" foo
git -C "$W_DOD/b1" branch -m main || bad "b1 fixture: branch rename failed"
(cd "$W_DOD/b1" && git checkout -q -b feat && bump_edit "$W_DOD/b1" && bump_ver "$W_DOD/b1" 0.1.1 && git add -A && git commit -q -m 'fix: pr edit and bump' \
  && git checkout -q main && printf '# sibling\n' > "$P/foo/sibling.md" && bump_ver "$W_DOD/b1" 0.1.1 && git add -A && git commit -q -m 'fix: sibling edit and bump' && git checkout -q feat) || bad "b1 fixture: history setup failed"
base_moved_out="$(cd "$W_DOD/b1" && bash "$SCRIPT" --bump-required main 2>&1)"; base_moved_rc=$?
if [ "$base_moved_rc" -eq 0 ] && grepq "$base_moved_out" "foo 0.1.1 equals the base tip, raised from 0.1.0 at the merge-base: accepted"; then ok "--bump-required (range): a bump the PR raised to the base's number is accepted"; else bad "--bump-required (range): equal raised version refused (rc=$base_moved_rc): $base_moved_out"; fi

bump_fixture "$W_DOD/c2" foo
git -C "$W_DOD/c2" branch -m main || bad "c2 fixture: branch rename failed"
(cd "$W_DOD/c2" && git checkout -q -b feat && bump_edit "$W_DOD/c2" && bump_ver "$W_DOD/c2" 0.1.1 && git add -A && git commit -q -m 'fix: edit and bump' && bump_ver "$W_DOD/c2" 0.1.2 && git add -A) || bad "c2 fixture: history setup failed"
bump_run "$W_DOD/c2"
if [ "$br_rc" -eq 0 ] && grepq "$br_out" "$bumped_line"; then ok "--bump-required (staged): a version-only follow-up commit on a branch with a plugin edit passes"; else bad "--bump-required (staged): version-only follow-up refused (rc=$br_rc): $br_out"; fi

bump_fixture "$W_DOD/p1" foo
git -C "$W_DOD/p1" branch -m main || bad "p1 fixture: branch rename failed"
(cd "$W_DOD/p1" && git checkout -q -b feat \
  && mkdir -p "$P/bar/.claude-plugin" && printf '{"name": "bar", "version": "0.1.0"}\n' > "$P/bar/.claude-plugin/plugin.json" && printf 'a\n' > "$P/bar/a.md" && git add -A && git commit -q -m 'feat: pr adds bar' \
  && git checkout -q main && mkdir -p "$P/bar/.claude-plugin" && printf '{"name": "bar", "version": "0.1.0"}\n' > "$P/bar/.claude-plugin/plugin.json" && printf 'b\n' > "$P/bar/b.md" && git add -A && git commit -q -m 'feat: sibling adds bar' && git checkout -q feat) || bad "p1 fixture: history setup failed"
twice_new_out="$(cd "$W_DOD/p1" && bash "$SCRIPT" --bump-required main 2>&1)"; twice_new_rc=$?
if [ "$twice_new_rc" -ne 0 ] && grepq "$twice_new_out" "bar changed but its plugin.json version 0.1.0 is not above 0.1.0 on the base"; then ok "--bump-required (range): a new plugin the base already ships under that version is refused"; else bad "--bump-required (range): duplicate new plugin passed (rc=$twice_new_rc): $twice_new_out"; fi

bump_fixture "$W_DOD/n1" foo
(cd "$W_DOD/n1" && printf 'x\n' > README.md && git add -A)
bump_run "$W_DOD/n1"
if [ "$br_rc" -eq 0 ] && grepq "$br_out" "no plugin files changed"; then ok "--bump-required (staged): a change outside marketplace/plugins needs no bump"; else bad "--bump-required (staged): non-plugin change refused (rc=$br_rc): $br_out"; fi
rm -rf -- "$W_DOD"

W_CURRENT="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-current.XXXXXX")" || exit 1
(
  set -e
  cd "$W_CURRENT"
  git init -q
  git config user.email test@example.com
  git config user.name test
  mkdir -p marketplace/plugins/himmel-ops/.claude-plugin
  cat > marketplace/plugins/himmel-ops/.claude-plugin/plugin.json <<'JSON'
{
  "name": "himmel-ops",
  "version": "0.4.60",
  "description": "Harness-meta operational skills for himmel. Load-on-trigger guardrail-recovery playbook (stuck-playbook) that surfaces escape-hatches when an auto-mode write is denied, a Bash command falls through to the classifier, a permission prompt hangs, or a pre-push gate fails — so operational/troubleshooting rules stay out of the always-on root CLAUDE.md. Plus the minerva pipeline skill (/minerva): brainstorm→critic→spec→critic→plan with adversarial critic loops between stages; and memory-compound (/memory-compound): lean-invoke compaction of the per-project auto-memory into qmd-searchable luna/himmel reference notes with a findability gate.",
  "author": {
    "name": "yotamleo"
  },
  "keywords": [
    "himmel",
    "guardrails",
    "operational",
    "stuck",
    "load-on-trigger",
    "minerva",
    "pipeline",
    "memory-compound",
    "auto-memory"
  ]
}
JSON
  printf '1.1.2\n' > VERSION
  mkdir -p scripts/lib
  cp "$SCRIPT" scripts/check-plugin-drift.sh
  cp "$ROOT/scripts/lib/vm-mode.sh" scripts/lib/vm-mode.sh
  git add -A
  git commit -q -m 'chore: seed real 0.4.60 manifest'
  git branch stored-base
  git checkout -q -b current-base
  printf '# merged sibling change\n' > marketplace/plugins/himmel-ops/sibling.md
  sed 's/0.4.60/0.4.61/' marketplace/plugins/himmel-ops/.claude-plugin/plugin.json > manifest.tmp
  mv manifest.tmp marketplace/plugins/himmel-ops/.claude-plugin/plugin.json
  mkdir -p marketplace/plugins/base-only/.claude-plugin
  printf '{"name":"base-only","version":"1.0.0"}\n' > marketplace/plugins/base-only/.claude-plugin/plugin.json
  git add -A
  git commit -q -m 'fix: replay the merged sibling PR'
  git checkout -q -b competing-pr stored-base
  printf '# competing PR change\n' > marketplace/plugins/himmel-ops/competing.md
  git add -A
  git commit -q -m 'fix: replay the competing PR'
  git remote add origin "$W_CURRENT"
)
current_job="$(python3 -I - "$ROOT/.github/workflows/ci.yml" <<'PY'
import re, sys
text = open(sys.argv[1]).read()
job = text.split('  plugin-version-bump:\n', 1)[1].split('\n  lint:', 1)[0]
match = re.search(r'^        run: (.*)$', job, re.M)
body = match.group(1)
if body == '|':
    body = '\n'.join(line[10:] for line in job[match.end():].splitlines()[1:] if line.startswith('          '))
print(body.replace('${{ github.event.pull_request.base.sha }}', 'stored-base'))
PY
)"
run_current_job() {
  (cd "$W_CURRENT" && RUNNER_TEMP="$W_CURRENT/.runner-temp" BASE_BRANCH="${1:-current-base}" bash -e -c "$current_job")
}
nochange_line='every changed plugin carries a version bump above the base'
release_line='release cut: every changed plugin version is above the base'
git -C "$W_CURRENT" checkout -q current-base
sibling_out="$(run_current_job stored-base 2>&1)"; sibling_rc=$?
git -C "$W_CURRENT" checkout -q competing-pr
if [ "$sibling_rc" -eq 0 ] && grepq "$sibling_out" "$nochange_line"; then ok "same-base replay: the first PR's himmel-ops edit with its bump passes CI"; else bad "same-base replay: first PR failed (rc=$sibling_rc): $sibling_out"; fi
if git -C "$W_CURRENT" merge-base --is-ancestor current-base competing-pr; then bad "same-base replay fixture: the competing PR already contains the moved base"; fi
current_out="$(run_current_job 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && grepq "$current_out" 'himmel-ops changed but its plugin.json version 0.4.60 is not above 0.4.61 on the base'; then ok "same-base replay: an unbumped second PR is refused against the moved base"; else bad "same-base replay: unbumped second PR passed (rc=$current_rc): $current_out"; fi
(
  cd "$W_CURRENT" || exit 1
  git checkout -q -b bumping-pr competing-pr
  sed 's/0.4.60/0.4.61/' marketplace/plugins/himmel-ops/.claude-plugin/plugin.json > manifest.tmp
  mv manifest.tmp marketplace/plugins/himmel-ops/.claude-plugin/plugin.json
  git add marketplace
  git commit -q -m 'fix: bump himmel-ops to the version the sibling shipped'
)
current_out="$(run_current_job 2>&1)"; current_rc=$?
accept_line='himmel-ops 0.4.61 equals the base tip, raised from 0.4.60 at the merge-base: accepted'
if [ "$current_rc" -eq 0 ] && grepq "$current_out" "$accept_line" && grepq "$current_out" "$nochange_line"; then ok "(11344-a1) same-base replay: a second PR that raised to the base's version is accepted"; else bad "(11344-a1) same-base replay: equal raised version refused (rc=$current_rc): $current_out"; fi
raise_branch() {
  (
    set -e
    cd "$W_CURRENT"
    git checkout -q -b "$1" "$2"
    sed "s/$3/$4/" marketplace/plugins/himmel-ops/.claude-plugin/plugin.json > manifest.tmp
    mv manifest.tmp marketplace/plugins/himmel-ops/.claude-plugin/plugin.json
    printf '# %s\n' "$1" > "marketplace/plugins/himmel-ops/$5"
    if [ -n "${6:-}" ]; then printf '%s\n' "$6" > VERSION; fi
    git add -A
    git commit -q -m "fix: $1"
  )
}
refused_equal='himmel-ops changed but its plugin.json version 0.4.61 is not above 0.4.61 on the base'
(
  set -e
  cd "$W_CURRENT"
  git checkout -q -b a3-merged-forward bumping-pr
  git merge -q --no-edit current-base
) || bad "(11344-a3) fixture: merge-forward failed"
current_out="$(run_current_job 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && grepq "$current_out" "$refused_equal"; then ok "(11344-a3) a PR that merged main forward and kept its number is refused"; else bad "(11344-a3) merged-forward equal version passed (rc=$current_rc): $current_out"; fi
raise_branch a4-base current-base 0.4.61 0.4.62 a4.md || bad "(11344-a4) fixture failed"
git -C "$W_CURRENT" checkout -q bumping-pr
current_out="$(run_current_job a4-base 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && grepq "$current_out" 'himmel-ops changed but its plugin.json version 0.4.61 is not above 0.4.62 on the base'; then ok "(11344-a4) a version below the moved base is refused"; else bad "(11344-a4) lower version passed (rc=$current_rc): $current_out"; fi
raise_branch cut-base stored-base 0.4.60 0.4.61 cut.md 1.1.3 || bad "(11344-a7) fixture failed"
git -C "$W_CURRENT" checkout -q bumping-pr
current_out="$(run_current_job cut-base 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && grepq "$current_out" "$refused_equal"; then ok "(11344-a7) an equal version after a release cut is refused"; else bad "(11344-a7) equal after a cut passed (rc=$current_rc): $current_out"; fi
if grepq "$current_out" 'a release cut since the merge-base may have set it'; then ok "(11344-a7b) the cut refusal says why"; else bad "(11344-a7b) the cut refusal does not name the cut: $current_out"; fi
raise_branch two-step-mid stored-base 0.4.60 0.4.61 step1.md || bad "(11344-a8) fixture failed"
raise_branch two-step-base two-step-mid 0.4.61 0.4.62 step2.md || bad "(11344-a8) fixture failed"
raise_branch a8-pr stored-base 0.4.60 0.4.62 a8.md || bad "(11344-a8) fixture failed"
current_out="$(run_current_job two-step-base 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && grepq "$current_out" 'himmel-ops changed but its plugin.json version 0.4.62 is not above 0.4.62 on the base'; then ok "(11344-a8) an equal version main reached through another number is refused"; else bad "(11344-a8) two-step equal passed (rc=$current_rc): $current_out"; fi
add_fresh() {
  (
    set -e
    cd "$W_CURRENT"
    git checkout -q -b "$1" stored-base
    mkdir -p marketplace/plugins/fresh/.claude-plugin marketplace/.claude-plugin
    printf '{"name":"fresh","version":"1.0.0"}\n' > marketplace/plugins/fresh/.claude-plugin/plugin.json
    printf '{"plugins":[{"name":"fresh","source":"./plugins/fresh"}]}\n' > marketplace/.claude-plugin/marketplace.json
    printf '# %s\n' "$1" > "marketplace/plugins/fresh/$2"
    git add -A
    git commit -q -m "feat: $1"
  )
}
add_fresh new-base base.md || bad "(11344-a9) fixture failed"
add_fresh a9-pr pr.md || bad "(11344-a9) fixture failed"
current_out="$(run_current_job new-base 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && grepq "$current_out" 'fresh changed but its plugin.json version 1.0.0 is not above 1.0.0'; then ok "(11344-a9) a plugin new at the merge-base and equal to the base is refused"; else bad "(11344-a9) duplicate new plugin passed (rc=$current_rc): $current_out"; fi
git -C "$W_CURRENT" checkout -q bumping-pr
(
  cd "$W_CURRENT" || exit 1
  sed 's/0.4.61/0.4.62/' marketplace/plugins/himmel-ops/.claude-plugin/plugin.json > manifest.tmp
  mv manifest.tmp marketplace/plugins/himmel-ops/.claude-plugin/plugin.json
  git add marketplace
  git commit -q -m 'fix: bump himmel-ops above the sibling'
)
current_out="$(run_current_job 2>&1)"; current_rc=$?
if [ "$current_rc" -eq 0 ] && grepq "$current_out" "$nochange_line"; then ok "same-base replay: a second PR bumped above the base passes"; else bad "same-base replay: bump above the base refused (rc=$current_rc): $current_out"; fi
(
  set -e
  cd "$W_CURRENT"
  git checkout -q -b release-a stored-base
  printf '1.1.3\n' > VERSION
  sed 's/0.4.60/0.4.61/' marketplace/plugins/himmel-ops/.claude-plugin/plugin.json > manifest.tmp
  mv manifest.tmp marketplace/plugins/himmel-ops/.claude-plugin/plugin.json
  printf '# release a\n' > marketplace/plugins/himmel-ops/release.md
  git add -A
  git commit -q -m 'chore(release): VERSION 1.1.3, himmel-ops 0.4.61'
  git checkout -q -b release-b stored-base
  printf '1.1.3\n' > VERSION
  sed 's/0.4.60/0.4.61/' marketplace/plugins/himmel-ops/.claude-plugin/plugin.json > manifest.tmp
  mv manifest.tmp marketplace/plugins/himmel-ops/.claude-plugin/plugin.json
  printf '# release b\n' > marketplace/plugins/himmel-ops/release.md
  git add -A
  git commit -q -m 'chore(release): VERSION 1.1.3, himmel-ops 0.4.61 again'
)
current_out="$(run_current_job stored-base 2>&1)"; current_rc=$?
if [ "$current_rc" -eq 0 ] && grepq "$current_out" "$release_line"; then ok "release cut: raising himmel-ops above the base passes"; else bad "release cut above the base failed (rc=$current_rc): $current_out"; fi
current_out="$(run_current_job release-a 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && grepq "$current_out" '0.4.61 is not above 0.4.61 on the base' && ! grepq "$current_out" "$release_line"; then ok "(11344-a5) release cut: a second cut to the version the base already ships fails, never two contents under one version"; else bad "release cut: duplicate version passed (rc=$current_rc): $current_out"; fi
(
  cd "$W_CURRENT" || exit 1
  sed 's/0.4.61/0.4.62/' marketplace/plugins/himmel-ops/.claude-plugin/plugin.json > manifest.tmp
  mv manifest.tmp marketplace/plugins/himmel-ops/.claude-plugin/plugin.json
  git add marketplace
  git commit -q -m 'chore(release): raise himmel-ops above the landed cut'
)
current_out="$(run_current_job release-a 2>&1)"; current_rc=$?
if [ "$current_rc" -eq 0 ] && grepq "$current_out" "$release_line"; then ok "release cut: raised above the landed cut passes"; else bad "release cut: raised version failed (rc=$current_rc): $current_out"; fi
git -C "$W_CURRENT" checkout -q competing-pr
current_out="$(run_current_job missing-base 2>&1)"; current_rc=$?
if [ "$current_rc" -ne 0 ] && ! grepq "$current_out" "$nochange_line"; then ok "current-base job fails closed on fetch failure, even with a cached base ref"; else bad "current-base job ignored fetch failure (rc=$current_rc): $current_out"; fi
# shellcheck disable=SC2016 # the sed pattern is the literal text ${base_ref}...HEAD
(
  cd "$W_CURRENT" &&
  git checkout -q -b stale-pr stored-base &&
  mkdir -p scripts/hooks &&
  printf '# unrelated hook change\n' > scripts/hooks/guard-pr-check-literal.sh &&
  sed 's/\${base_ref}\.\.\.HEAD/${base_ref}..HEAD/' "$SCRIPT" > scripts/check-plugin-drift.sh &&
  { ! cmp -s "$SCRIPT" scripts/check-plugin-drift.sh || { echo "stale-checker derivation changed nothing" >&2; false; }; } &&
  git add -A &&
  git commit -q -m 'fix(hooks): replay PR 2328, stale checker, no plugin touch'
) || bad "stale-pr fixture setup failed"
stale_out="$(run_current_job 2>&1)"; stale_rc=$?
if [ "$stale_rc" -eq 0 ] && grepq "$stale_out" 'no plugin files changed'; then ok "stale-base PR that never touched the plugin passes"; else bad "stale-base PR false red (rc=$stale_rc): $stale_out"; fi
rm -rf -- "$W_CURRENT"

out="$(bash "$SCRIPT" 2>&1)"; rc=$?
case "$rc" in
  0|2|3) ok "end-to-end run exits $rc (expected 0, 2, or 3)" ;;
  *)     bad "end-to-end run exited $rc; output: $out" ;;
esac
if ! grepq "$out" "fail-open"; then
  if grepq "$out" "pinned remotes"; then ok "output has pinned-remotes section"; else bad "no pinned-remotes section"; fi
  if grepq "$out" "vendored forks"; then ok "output has vendored-forks section"; else bad "no vendored-forks section"; fi
else
  ok "gh unavailable — fail-open path taken (sections skipped, expected)"
fi

if NOGH_BIN="$(mktemp -d "${TMPDIR:-/tmp}/nogh-bin.XXXXXX")"; then
  tool_link "$(command -v bash)" "$NOGH_BIN/bash"
  tool_link "$(command -v dirname)" "$NOGH_BIN/dirname"
  if PATH="$NOGH_BIN" command -v gh >/dev/null 2>&1; then
    bad "fail-open fixture precondition failed: gh still reachable under stub PATH"
  else
    fo_out="$(PATH="$NOGH_BIN" bash "$SCRIPT" 2>&1)"; fo_rc=$?
    if [ "$fo_rc" -eq 0 ] && grepq "$fo_out" "fail-open"; then
      ok "fail-open: gh absent -> exit 0 + skip message"
    else
      bad "fail-open broken: rc=$fo_rc out=$fo_out"
    fi
  fi
  rm -rf "$NOGH_BIN"
else
  bad "fail-open fixture: mktemp -d failed"
fi

W5B="$(mktemp -d)"; mkdir -p "$W5B/bin" "$W5B/scripts" "$W5B/marketplace/plugins/bad-pin"
cp "$SCRIPT" "$W5B/scripts/check-plugin-drift.sh"
mkdir -p "$W5B/scripts/upstreams"; cp "$ROOT/scripts/upstreams/pin-scan.py" "$W5B/scripts/upstreams/pin-scan.py"
cat >"$W5B/marketplace/plugins/bad-pin/UPSTREAM_PIN" <<'PIN'
upstream_repo=
PIN
cat >"$W5B/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
exit 0
GH
chmod +x "$W5B/bin/gh"
printf '{"plugins":[]}' >"$W5B/empty_mjson.json"
printf '{}' >"$W5B/empty_ups.json"
badpin_out="$(PATH="$W5B/bin:$PATH" DRIFT_MJSON="$W5B/empty_mjson.json" DRIFT_UPSTREAMS="$W5B/empty_ups.json" DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$W5B/scripts/check-plugin-drift.sh" 2>&1)"; badpin_rc=$?
rm -rf "$W5B"
if grepq "$(printf '%s' "$badpin_out" | grep 'bad-pin')" 'UNCHECKED'; then ok "malformed UPSTREAM_PIN -> named UNCHECKED"; else bad "malformed UPSTREAM_PIN not UNCHECKED; $(printf '%s' "$badpin_out" | grep bad-pin)"; fi
if [ "$badpin_rc" -eq 3 ]; then ok "malformed UPSTREAM_PIN run exits 3 (incomplete, not false all-current)"; else bad "malformed UPSTREAM_PIN rc=$badpin_rc; expected 3"; fi

W5C="$(mktemp -d)"; mkdir -p "$W5C/bin" "$W5C/nosha" "$W5C/scripts" "$W5C/marketplace/plugins/hash-pin"
cp "$SCRIPT" "$W5C/scripts/check-plugin-drift.sh"
mkdir -p "$W5C/scripts/upstreams"; cp "$ROOT/scripts/upstreams/pin-scan.py" "$W5C/scripts/upstreams/pin-scan.py"
for f in /usr/bin/*; do
  b="$(basename "$f")"
  case "$b" in
    sha256sum|shasum) continue ;;
  esac
  tool_link "$f" "$W5C/nosha/$b"
done
for tool in awk base64 basename bash dirname grep head mktemp python3 rm sed tr; do
  tool_path="$(command -v "$tool" 2>/dev/null || true)"
  if [ -n "$tool_path" ]; then tool_link "$tool_path" "$W5C/nosha/$tool"; fi
done
HELLO_SHA=5891b5b522d5df086d0ff0b110fbd9d21bb4fc7163af34d08286a2e846f6be03
cat >"$W5C/marketplace/plugins/hash-pin/UPSTREAM_PIN" <<PIN
upstream_repo=owner/hash-pin
upstream_path=file.txt
upstream_sha256=$HELLO_SHA
PIN
cat >"$W5C/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
case "$*" in
  *"repos/owner/hash-pin/contents/file.txt"*) printf '%s\n' 'aGVsbG8K'; exit 0 ;;
esac
exit 0
GH
REAL_SHA256SUM="$(command -v sha256sum 2>/dev/null || true)"; export REAL_SHA256SUM
cat >"$W5C/bin/shasum" <<'SHASUM'
#!/usr/bin/env bash
if [ "$1" = "-a" ] && [ "$2" = "256" ]; then
  [ -n "${REAL_SHA256SUM:-}" ] && exec "$REAL_SHA256SUM" "$3"
  exec python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest() + "  " + sys.argv[1])' "$3"
fi
exit 1
SHASUM
chmod +x "$W5C/bin/gh" "$W5C/bin/shasum"
printf '{"plugins":[]}' >"$W5C/empty_mjson.json"
printf '{}' >"$W5C/empty_ups.json"
printf '[]' >"$W5C/no_adapters.json"
if PATH="$W5C/bin:$W5C/nosha" command -v sha256sum >/dev/null 2>&1; then
  bad "sha256sum-mask setup failed - sha256sum still resolvable"
else
  ok "sha256sum-mask: sha256sum unresolvable"
fi
hash_out="$(PATH="$W5C/bin:$W5C/nosha" DRIFT_MJSON="$W5C/empty_mjson.json" DRIFT_UPSTREAMS="$W5C/empty_ups.json" DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_ADAPTERS="$W5C/no_adapters.json" bash "$W5C/scripts/check-plugin-drift.sh" 2>&1)"; hash_rc=$?
if grepq "$hash_out" '^  hash-pin: CURRENT'; then ok "sha256sum absent -> shasum fallback verifies vendored fork CURRENT"; else bad "sha256sum fallback did not verify CURRENT; $(printf '%s' "$hash_out" | grep hash-pin)"; fi
if grepq "$(printf '%s' "$hash_out" | grep 'hash-pin')" 'DRIFT'; then bad "sha256sum absent was reported as DRIFT"; else ok "sha256sum absent never reported as DRIFT"; fi
if [ "$hash_rc" -eq 0 ]; then ok "sha256sum fallback-only run exits 0"; else bad "sha256sum fallback run rc=$hash_rc; expected 0"; fi

cat >"$W5C/marketplace/plugins/hash-pin/UPSTREAM_PIN" <<'PIN'
upstream_repo=owner/hash-pin
upstream_path=file.txt
upstream_sha256=0000000000000000000000000000000000000000000000000000000000000000
PIN
drift_out="$(PATH="$W5C/bin:$W5C/nosha" DRIFT_MJSON="$W5C/empty_mjson.json" DRIFT_UPSTREAMS="$W5C/empty_ups.json" DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$W5C/scripts/check-plugin-drift.sh" 2>&1)"; drift_rc=$?
if grepq "$(printf '%s' "$drift_out" | grep '^  hash-pin: DRIFT')" "now ${HELLO_SHA:0:12}"; then ok "mismatched pin sha -> DRIFT via shasum fallback (computed hash in message)"; else bad "mismatched pin sha not reported as DRIFT with computed hash; $(printf '%s' "$drift_out" | grep hash-pin)"; fi
if [ "$drift_rc" -eq 2 ]; then ok "shasum-fallback DRIFT run exits 2"; else bad "shasum-fallback DRIFT run rc=$drift_rc; expected 2"; fi

mkdir -p "$W5C/nohash"
ln -s "$W5C/bin/gh" "$W5C/nohash/gh" 2>/dev/null || cp "$W5C/bin/gh" "$W5C/nohash/gh"
cat >"$W5C/marketplace/plugins/hash-pin/UPSTREAM_PIN" <<PIN
upstream_repo=owner/hash-pin
upstream_path=file.txt
upstream_sha256=$HELLO_SHA
PIN
if PATH="$W5C/nohash:$W5C/nosha" command -v shasum >/dev/null 2>&1; then
  bad "both-tools-mask setup failed - shasum still resolvable"
else
  ok "both-tools-mask: shasum unresolvable"
fi
notool_out="$(PATH="$W5C/nohash:$W5C/nosha" DRIFT_MJSON="$W5C/empty_mjson.json" DRIFT_UPSTREAMS="$W5C/empty_ups.json" DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$W5C/scripts/check-plugin-drift.sh" 2>&1)"; notool_rc=$?
rm -rf "$W5C"
if grepq "$(printf '%s' "$notool_out" | grep 'hash-pin' | grep 'could not compute sha256')" 'UNCHECKED'; then ok "both hash tools absent -> named UNCHECKED (could not compute sha256)"; else bad "both-tools-absent not UNCHECKED; $(printf '%s' "$notool_out" | grep hash-pin)"; fi
if grepq "$(printf '%s' "$notool_out" | grep 'hash-pin')" 'DRIFT'; then bad "both hash tools absent was reported as DRIFT"; else ok "both hash tools absent never reported as DRIFT"; fi
if [ "$notool_rc" -eq 3 ]; then ok "both-tools-absent run exits 3 (incomplete, not false all-current)"; else bad "both-tools-absent run rc=$notool_rc; expected 3"; fi
if ! grepq "$out" "fail-open"; then
  fix_m="$(mktemp)"; fix_u="$(mktemp)"
  cat >"$fix_m" <<'JSON'
{"plugins":[
 {"name":"fix-missing-base","source":{"source":"github","repo":"yotamleo/x","ref":"v1"}},
 {"name":"fix-bad-track","source":{"source":"github","repo":"yotamleo/y","ref":"v1"}}
]}
JSON
  cat >"$fix_u" <<'JSON'
{
 "fix-missing-base":{"upstream_repo":"example/fixture-upstream","track":"release"},
 "fix-bad-track":{"upstream_repo":"example/fixture-upstream","track":"bogus"}
}
JSON
  fx_out="$(DRIFT_MJSON="$fix_m" DRIFT_UPSTREAMS="$fix_u" DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" 2>&1)"; fx_rc=$?
  rm -f "$fix_m" "$fix_u"
  if grepq "$(printf '%s' "$fx_out" | grep "fix-missing-base")" "missing synced_base"; then ok "missing synced_base -> UNCHECKED (not a phantom BEHIND)"; else bad "missing synced_base not UNCHECKED; out: $(printf '%s' "$fx_out" | grep fix-missing-base)"; fi
  if grepq "$(printf '%s' "$fx_out" | grep "fix-bad-track")" "unknown track"; then ok "unknown track -> UNCHECKED"; else bad "bad track not UNCHECKED; out: $(printf '%s' "$fx_out" | grep fix-bad-track)"; fi
  if [ "$fx_rc" -eq 3 ] || [ "$fx_rc" -eq 2 ]; then ok "fixture run signals incomplete/drift (rc=$fx_rc, never a false all-clear)"; else bad "fixture run rc=$fx_rc; expected 3 (incomplete) — UNCHECKED must not read as exit 0"; fi
else
  ok "gh unavailable — override-branch fixture checks skipped (consistent with fail-open)"
fi

W7="$(mktemp -d)"; mkdir -p "$W7/bin"
cat > "$W7/bin/gh" <<'GH'
#!/usr/bin/env bash
a="$*"
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
repo=$(printf '%s\n' "$a" | sed -n 's|.*repos/\([^/ ]*/[^/ ]*\)/.*|\1|p')
case "$a" in
  *"/git/trees/"*)
    ref=$(printf '%s\n' "$a" | sed -n 's|.*/git/trees/\([^? ]*\)?recursive=1.*|\1|p')
    jq -r "${!#}" "$GHSTATE/tree-${repo#*/}-$ref.json"
    exit ;;
  *"/compare/"*) printf '%s\n' "${FAKE_AHEAD:-5}"; exit 0 ;;
  *"/tags"*)
    grep -E "^${repo}=" "$GHSTATE/tags" 2>/dev/null | head -1 | cut -d= -f2- | tr ',' '\n'
    exit 0 ;;
  *"commits/HEAD"*)
    grep -E "^${repo}=" "$GHSTATE/heads" 2>/dev/null | head -1 | cut -d= -f2
    exit 0 ;;
  *commits/*)
    ref=$(printf '%s\n' "$a" | sed -n 's|.*/commits/\([^ ]*\).*|\1|p')
    hit=$(grep -E "^${repo}:${ref}=" "$GHSTATE/resolves" 2>/dev/null | head -1 | cut -d= -f2)
    if [ -n "$hit" ]; then printf '%s\n' "$hit"; else
      grep -E "^${repo}=" "$GHSTATE/heads" 2>/dev/null | head -1 | cut -d= -f2
    fi
    exit 0 ;;
esac
exit 0
GH
chmod +x "$W7/bin/gh"
mk_repo() {
  d="$W7/ck_$1"; mkdir -p "$d"; git -C "$d" init -q
  printf 'x\n' >"$d/f"
  git -C "$d" -c user.email=t@t -c user.name=t add f
  git -C "$d" -c user.email=t@t -c user.name=t commit -qm "init $1"
  printf '%s' "$d"
}
CK1="$(mk_repo ok)"; CK1_HEAD="$(git -C "$CK1" rev-parse HEAD)"
CK2="$(mk_repo mkt)"; CK2_HEAD="$(git -C "$CK2" rev-parse HEAD)"
mkdir -p "$W7/state"
: >"$W7/state/resolves"
GCS_SHA=cccc111122223333444455556666777788889999
GCSDIR="$W7/gcs_owner"; mkdir -p "$GCSDIR"
printf ' %s \n' "$GCS_SHA" >"$GCSDIR/.gcs-sha"
cat >"$W7/state/heads" <<HEADS
owner/pin-full=aaaabbbbccccdddd000011112222333344445555
owner/pin-short=1111222233334444555566667777888899990000
owner/checkout-repo=${CK1_HEAD}
owner/mkt-fixt=${CK2_HEAD}
owner/gcs-repo=${GCS_SHA}
HEADS
cat >"$W7/state/resolves" <<RESOLVES
owner/pin-short:Short0a=9999888877776666555544443333222211110000
RESOLVES
cat >"$W7/state/tags" <<TAGS
owner/ver-current=v1.0.0,v1.2.3,v1.2.3-rc1
owner/ver-behind=v0.9.0,v2.0.0,v2.0.0-beta
owner/ver-ahead=v0.1.0,v0.2.0
owner/base-cur=v1.0.0,v1.2.3,v1.2.3-rc1
owner/base-behind=v1.0.0,v2.0.0
owner/base-held=v1.0.0,v2.0.0
owner/base-held-expired=v1.0.0,v3.0.0
TAGS
P_PIN=aaaabbbbccccdddd000011112222333344445555
tree7() {
  printf '{"truncated":%s,"tree":[{"path":"s/one","sha":"%040d"},{"path":"s/two","sha":"%040d"},{"path":"other","sha":"%040d"}]}\n' "$2" "$3" "$4" "$5" >"$W7/state/tree-$1.json"
}
tree7 "paths-$P_PIN" false 1 2 3
tree7 paths-HEAD false 1 7 8
tree7 "paths-cut-$P_PIN" false 1 2 3
tree7 paths-cut-HEAD true 1 2 3
P_STATE="$(printf 's/two %040d\n' 7 | git hash-object --stdin)"
MISSING="$W7/does_not_exist_dir"
cat >"$W7/upstreams.json" <<JSON
{"entries":[
 {"name":"pin-full","kind":"commit_head","mode":"pin","tracked_repo":"owner/pin-full","pinned_commit":"aaaabbbbccccdddd000011112222333344445555","tier":"A"},
 {"name":"pin-short","kind":"commit_head","mode":"pin","tracked_repo":"owner/pin-short","pinned_commit":"Short0a","tier":"A"},
 {"name":"paths-same","kind":"commit_head","mode":"pin","tracked_repo":"owner/paths","pinned_commit":"$P_PIN","paths":["s/one"],"tier":"B"},
 {"name":"paths-moved","kind":"commit_head","mode":"pin","tracked_repo":"owner/paths","pinned_commit":"$P_PIN","paths":["s/one", "s/two"],"tier":"B"},
 {"name":"paths-held","kind":"commit_head","mode":"pin","tracked_repo":"owner/paths","pinned_commit":"$P_PIN","paths":["s/two"],"tier":"B"},
 {"name":"paths-typo","kind":"commit_head","mode":"pin","tracked_repo":"owner/paths","pinned_commit":"$P_PIN","paths":["s/one", "s/none"],"tier":"B"},
 {"name":"paths-cut","kind":"commit_head","mode":"pin","tracked_repo":"owner/paths-cut","pinned_commit":"$P_PIN","paths":["s/one"],"tier":"B"},
 {"name":"paths-gone","kind":"commit_head","mode":"pin","tracked_repo":"owner/paths-gone","pinned_commit":"$P_PIN","paths":["s/one"],"tier":"B"},
 {"name":"checkout-ok","kind":"commit_head","mode":"checkout","tracked_repo":"owner/checkout-repo","checkout_path":"$CK1","tier":"B"},
 {"name":"checkout-missing","kind":"commit_head","mode":"checkout","tracked_repo":"owner/x","checkout_path":"$MISSING","tier":"B"},
 {"name":"checkout-expand","kind":"commit_head","mode":"checkout","tracked_repo":"owner/checkout-repo","checkout_path":"\${DRIFT_TEST_UNSET_VAR:-\$DRIFT_TEST_DEFAULT_DIR}","tier":"B"},
 {"name":"checkout-gcs","kind":"commit_head","mode":"checkout","tracked_repo":"owner/gcs-repo","checkout_path":"$GCSDIR","tier":"B"},
 {"name":"base-cur","kind":"tag_release","mode":"base","tracked_repo":"owner/base-cur","synced_base":"v1.2.3","tier":"A"},
 {"name":"base-behind","kind":"tag_release","mode":"base","tracked_repo":"owner/base-behind","synced_base":"v1.0.0","tier":"A"},
 {"name":"base-held","kind":"tag_release","mode":"base","tracked_repo":"owner/base-held","synced_base":"1.0.0","tier":"A"},
 {"name":"base-held-expired","kind":"tag_release","mode":"base","tracked_repo":"owner/base-held-expired","synced_base":"1.0.0","tier":"A"},
 {"name":"probe-cur","kind":"tag_release","mode":"probe","tracked_repo":"owner/ver-current","version_command":"printf 1.2.3","version_regex":"[0-9]+[.][0-9]+[.][0-9]+[0-9A-Za-z.-]*","tier":"A"},
 {"name":"probe-behind","kind":"tag_release","mode":"probe","tracked_repo":"owner/ver-behind","version_command":"printf 1.2.3","version_regex":"[0-9]+[.][0-9]+[.][0-9]+[0-9A-Za-z.-]*","tier":"A"},
 {"name":"probe-ahead","kind":"tag_release","mode":"probe","tracked_repo":"owner/ver-ahead","version_command":"printf 1.5.0","version_regex":"[0-9]+[.][0-9]+[.][0-9]+[0-9A-Za-z.-]*","tier":"A"},
 {"name":"probe-pipe-regex","kind":"tag_release","mode":"probe","tracked_repo":"owner/ver-current","version_command":"printf 1.2.3","version_regex":"[0-9]+[.][0-9]+[.][0-9]+|nomatchxyz","tier":"A"},
 {"name":"weird-kind","kind":"bogus","mode":"x","tracked_repo":"owner/x"},
 {"name":"weird-mode","kind":"commit_head","mode":"bogus","tracked_repo":"owner/x"}
]}
JSON
cat >"$W7/km.json" <<KJSON
{
 "fixt-mkt":{"source":{"source":"github","repo":"owner/mkt-fixt"},"installLocation":"$CK2","autoUpdate":true},
 "dir-src":{"source":{"source":"directory","path":"/whatever"},"installLocation":"/whatever"}
}
KJSON
empty_mjson="$W7/empty_mjson.json"
printf '{"plugins":[]}' >"$empty_mjson"
printf '{}' >"$W7/empty_ups.json"
cat >"$W7/holds.json" <<JSON
{"holds":[
 {"eco":"upstream","key":"paths-held","current":"$P_PIN","latest_reviewed":"$P_STATE","reason":"fixture paths hold"},
 {"eco":"upstream","key":"base-held","current":"1.0.0","latest_reviewed":"2.0.0","reason":"fixture upstream hold"},
 {"eco":"upstream","key":"base-held-expired","current":"1.0.0","latest_reviewed":"2.0.0","reason":"fixture upstream hold"}
]}
JSON
GHSTATE="$W7/state" PATH="$W7/bin:$PATH" DRIFT_PIN_HOLDS="$W7/holds.json" \
  DRIFT_REGISTRY="$W7/upstreams.json" DRIFT_KNOWN_MARKETPLACES="$W7/km.json" \
  DRIFT_MJSON="$empty_mjson" DRIFT_UPSTREAMS="$W7/empty_ups.json" \
  DRIFT_TEST_DEFAULT_DIR="$CK1" \
  bash "$SCRIPT" >"$W7/out.txt" 2>&1; rc7=$?
sec7="$(sed -n '/carried upstreams/,$p' "$W7/out.txt")"
if grepq "$sec7" '^  pin-full: CURRENT'; then ok "commit_head pin full-SHA -> CURRENT"; else bad "commit_head pin-full not CURRENT; $(printf '%s' "$sec7" | grep pin-full)"; fi
if grepq "$sec7" '^  pin-short: BEHIND'; then ok "commit_head pin short-SHA resolved -> BEHIND"; else bad "commit_head pin-short not BEHIND; $(printf '%s' "$sec7" | grep pin-short)"; fi
while IFS='|' read -r row want why; do
  if grepq "$sec7" "^  $row: $want"; then ok "commit_head with paths: $why"; else bad "$row, $why: $(grep "  $row:" <<< "$sec7")"; fi
done <<'ROWS'
paths-same|CURRENT |a change elsewhere in the upstream raises nothing
paths-moved|BEHIND .*: s/two; state [0-9a-f]\{40\})|a carried path with other content is named
paths-held|HELD .*fixture paths hold|a reviewed state is held
paths-typo|? a listed path does not exist|a path the pin lacks is UNCHECKED
paths-cut|? the file list .* cannot be read|a list cut short is UNCHECKED
paths-gone|? the file list .* cannot be read|an unreadable upstream is UNCHECKED
ROWS
if grepq "$sec7" '^  checkout-ok: CURRENT'; then ok "commit_head checkout present -> CURRENT"; else bad "checkout-ok not CURRENT; $(printf '%s' "$sec7" | grep checkout-ok)"; fi
if grepq "$(printf '%s' "$sec7" | grep 'checkout-missing')" 'UNCHECKED'; then ok "commit_head checkout absent -> UNCHECKED"; else bad "checkout-missing not UNCHECKED"; fi
if grepq "$sec7" '^  checkout-expand: CURRENT'; then ok "expand(): \${VAR:-default} with \$VAR inside the default resolves to a real checkout -> CURRENT"; else bad "checkout-expand not CURRENT; $(printf '%s' "$sec7" | grep checkout-expand)"; fi
if grepq "$sec7" '^  checkout-gcs: CURRENT'; then ok ".gcs-sha (non-git checkout) read as local commit -> CURRENT"; else bad "checkout-gcs not CURRENT; $(printf '%s' "$sec7" | grep checkout-gcs)"; fi
if grepq "$(printf '%s' "$sec7" | grep 'weird-mode')" "mode 'bogus' unknown"; then ok "commit_head unknown mode -> UNCHECKED"; else bad "weird-mode not flagged"; fi
if grepq "$sec7" '^  base-cur: CURRENT'; then ok "tag_release base synced -> CURRENT"; else bad "base-cur not CURRENT"; fi
if grepq "$sec7" '^  base-behind: BEHIND'; then ok "tag_release base stale -> BEHIND"; else bad "base-behind not BEHIND"; fi
if grepq "$sec7" '^  base-held: HELD '; then ok "tag_release base with a matching pin-holds row -> HELD, not BEHIND"; else bad "base-held not HELD; $(printf '%s' "$sec7" | grep base-held)"; fi
if grepq "$sec7" '^  base-held-expired: BEHIND'; then ok "tag_release hold expires once upstream moves past the reviewed release -> BEHIND"; else bad "base-held-expired not BEHIND; $(printf '%s' "$sec7" | grep base-held-expired)"; fi
cat >"$W7/holds-vm.json" <<'JSON'
{"holds":[
 {"eco":"upstream","key":"base-held","current":"1.0.0","latest_reviewed":"2.0.0","release":"vm-proof","reason":"fixture vm hold"}
]}
JSON
run7vm() {
  printf '%s\n' "$1" >"$W7/vmcfg.json"
  HIMMEL_VM_MODE_CONFIG="$W7/vmcfg.json" GHSTATE="$W7/state" PATH="$W7/bin:$PATH" DRIFT_PIN_HOLDS="$W7/holds-vm.json" \
    DRIFT_REGISTRY="$W7/upstreams.json" DRIFT_KNOWN_MARKETPLACES="$W7/km.json" \
    DRIFT_MJSON="$empty_mjson" DRIFT_UPSTREAMS="$W7/empty_ups.json" \
    DRIFT_TEST_DEFAULT_DIR="$CK1" \
    bash "$SCRIPT" 2>&1 | grep '^  base-held:'
}
l7="$(run7vm '{}')"
if grepq "$l7" -F 'HELD' && grepq "$l7" -F 'release: vm-proof via local-vm localhost:2222'; then ok "vm-proof hold, vm.mode unset -> local VM route"; else bad "vm-proof local route missing; $l7"; fi
l7="$(run7vm '{"vm":{"mode":"remote","remote":{"ssh":"ops@vm.example","port":2201}}}')"
if grepq "$l7" -F 'HELD' && grepq "$l7" -F 'release: vm-proof via remote-vm ops@vm.example:2201'; then ok "vm-proof hold, vm.mode=remote -> remote VM route"; else bad "vm-proof remote route missing; $l7"; fi
l7="$(run7vm '{"vm":{"mode":"none"}}')"
if grepq "$l7" -F 'HELD' && grepq "$l7" -F 'vm.mode=none' && grepq "$l7" -F 'operator ack' && grepq "$l7" -F 'never auto-released'; then ok "vm-proof hold, vm.mode=none -> stays HELD, operator ack + rollback point"; else bad "vm-proof none not HELD-with-ack; $l7"; fi
l7="$(run7vm '{"vm":{"mode":"Local"}}')"
if grepq "$l7" -F 'HELD' && grepq "$l7" -F 'vm.mode config error' && grepq "$l7" -F 'fix ~/.himmel/config.json' && ! grepq "$l7" -F 'operator ack'; then ok "vm-proof hold, vm.mode config error -> HELD, fix config, no ack route"; else bad "vm-proof error offers the ack route or no fix-config; $l7"; fi
if grepq "$sec7" '^  probe-cur: CURRENT'; then ok "tag_release probe synced -> CURRENT"; else bad "probe-cur not CURRENT"; fi
if grepq "$sec7" '^  probe-behind: BEHIND'; then ok "tag_release probe stale -> BEHIND"; else bad "probe-behind not BEHIND"; fi
if grepq "$(printf '%s' "$sec7" | grep 'probe-ahead')" 'CURRENT'; then ok "tag_release probe installed-ahead -> CURRENT (not a phantom BEHIND)"; else bad "probe-ahead not CURRENT; $(printf '%s' "$sec7" | grep probe-ahead)"; fi
if grepq "$(printf '%s' "$sec7" | grep '^  probe-pipe-regex: CURRENT')" '\[A\]$'; then
  ok "tag_release probe: version_regex containing '|' parses into correct fields (well-formed CURRENT line, tier intact)"
else
  bad "probe-pipe-regex line malformed (delimiter/field misalignment?); $(printf '%s' "$sec7" | grep probe-pipe-regex)"
fi
if grepq "$(printf '%s' "$sec7" | grep 'probe-pipe-regex')" 'nomatchxyz'; then
  bad "probe-pipe-regex line leaked regex remainder into tier/verdict — field misalignment"
else
  ok "probe-pipe-regex line does not leak regex remainder (fields correctly delimited)"
fi
if grepq "$sec7" '^  mkt:fixt-mkt: CURRENT'; then ok "marketplace github-sourced checkout -> CURRENT"; else bad "mkt:fixt-mkt not CURRENT; $(printf '%s' "$sec7" | grep 'mkt:')"; fi
if grepq "$sec7" 'mkt:dir-src'; then bad "directory-sourced marketplace should be skipped (not checked)"; else ok "directory-sourced marketplace correctly skipped"; fi
if grepq "$(printf '%s' "$sec7" | grep 'weird-kind')" "unknown kind 'bogus'"; then ok "unknown kind -> UNCHECKED"; else bad "weird-kind not flagged"; fi
if [ "$rc7" -eq 2 ]; then ok "carried-upstreams drift run exits 2 (drift, precedence over incomplete)"; else bad "carried-upstreams drift run rc=$rc7; expected 2"; fi
printf '{not valid json' >"$W7/bad.json"
bad_out="$(GHSTATE="$W7/state" PATH="$W7/bin:$PATH" DRIFT_REGISTRY="$W7/bad.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$empty_mjson" DRIFT_UPSTREAMS="$W7/empty_ups.json" bash "$SCRIPT" 2>&1)"; bad_rc=$?
if grepq "$bad_out" 'carried-upstreams class UNCHECKED'; then ok "malformed registry -> class UNCHECKED"; else bad "malformed registry not UNCHECKED; $bad_out"; fi
if [ "$bad_rc" -eq 3 ]; then ok "malformed registry run exits 3 (incomplete, not a false 0)"; else bad "malformed registry rc=$bad_rc; expected 3"; fi
empty_out="$(GHSTATE="$W7/state" PATH="$W7/bin:$PATH" DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$empty_mjson" DRIFT_UPSTREAMS="$W7/empty_ups.json" bash "$SCRIPT" 2>&1)"
if grepq "$empty_out" 'carried upstreams' && ! grepq "$(sed -n '/carried upstreams/,$p' <<< "$empty_out")" -E '^  [a-z].*: (CURRENT|BEHIND|UNCHECKED|unknown)'; then
  ok "empty registry -> carried-upstreams section header only (no spurious entries/UNCHECKED)"
else
  bad "empty registry emitted entries or parse error; $(printf '%s' "$empty_out" | sed -n '/carried upstreams/,$p')"
fi
rm -rf "$W7"

W8="$(mktemp -d)"; mkdir -p "$W8/notimeout" "$W8/bin"
for f in /usr/bin/*; do
  b="$(basename "$f")"
  case "$b" in
    timeout) continue ;;
  esac
  tool_link "$f" "$W8/notimeout/$b"
done
tool_link "$(command -v bash)" "$W8/notimeout/bash"
cat > "$W8/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
exit 0
GH
chmod +x "$W8/bin/gh"
cat > "$W8/bin/hangprobe" <<'HANG'
#!/usr/bin/env bash
sleep 60
HANG
chmod +x "$W8/bin/hangprobe"
cat > "$W8/upstreams.json" <<'JSON'
{"entries":[
 {"name":"hang-tool","kind":"tag_release","mode":"probe","tracked_repo":"owner/hang","version_command":"hangprobe","version_regex":"[0-9]+","tier":"A"}
]}
JSON
printf '{"plugins":[]}' >"$W8/empty_mjson.json"
printf '{}' >"$W8/empty_ups.json"
NOTIMEOUT_PATH="$W8/bin:$W8/notimeout:$HOME/.local/bin"
if PATH="$NOTIMEOUT_PATH" command -v timeout >/dev/null 2>&1; then
  bad "PATH-mask setup failed — 'timeout' still resolvable, fallback branch not actually exercised"
else
  ok "PATH-mask: 'timeout' unresolvable in the rebuilt PATH"
fi
w8_start=$(date +%s)
w8_out="$(PATH="$NOTIMEOUT_PATH" DRIFT_REGISTRY="$W8/upstreams.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W8/empty_mjson.json" DRIFT_UPSTREAMS="$W8/empty_ups.json" bash "$SCRIPT" 2>&1)"; w8_rc=$?
w8_elapsed=$(( $(date +%s) - w8_start ))
if [ "$w8_elapsed" -lt 20 ]; then ok "hanging probe watchdog: run completed in ${w8_elapsed}s (<20s)"; else bad "hanging probe watchdog: run took ${w8_elapsed}s (>=20s) — watchdog did not bound it"; fi
if grepq "$w8_out" "watchdog fallback"; then ok "hanging probe: fallback-watchdog note emitted"; else bad "hanging probe: no fallback-watchdog note; out: $w8_out"; fi
if grepq "$(printf '%s' "$w8_out" | grep 'hang-tool')" 'probe timed out'; then ok "hanging probe: entry reads 'probe timed out' UNCHECKED"; else bad "hanging probe: no timeout note; $(printf '%s' "$w8_out" | grep hang-tool)"; fi
if grepq "$w8_out" -E '^  hang-tool: (CURRENT|BEHIND)'; then bad "hanging probe: entry read CURRENT/BEHIND instead of UNCHECKED"; else ok "hanging probe: entry never read CURRENT/BEHIND"; fi
if [ "$w8_rc" -eq 3 ]; then ok "hanging probe run exits 3 (incomplete)"; else bad "hanging probe run rc=$w8_rc; expected 3"; fi
rm -rf "$W8"

W9="$(mktemp -d)"; mkdir -p "$W9/bin"
cat > "$W9/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
exit 0
GH
chmod +x "$W9/bin/gh"
cat > "$W9/km.json" <<'KJSON'
{"no-install-loc-marketplace":{"source":{"source":"github","repo":"owner/no-loc"}}}
KJSON
printf '{"plugins":[]}' >"$W9/empty_mjson.json"
printf '{}' >"$W9/empty_ups.json"
w9_out="$(PATH="$W9/bin:$PATH" DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES="$W9/km.json" DRIFT_MJSON="$W9/empty_mjson.json" DRIFT_UPSTREAMS="$W9/empty_ups.json" bash "$SCRIPT" 2>&1)"; w9_rc=$?
if grepq "$(printf '%s' "$w9_out" | grep 'mkt:no-install-loc-marketplace')" 'lacks installLocation'; then
  ok "marketplace entry without installLocation -> named per-entry UNCHECKED skip"
else
  bad "missing-installLocation marketplace entry not flagged; $(printf '%s' "$w9_out" | grep 'no-install-loc-marketplace')"
fi
if grepq "$(printf '%s' "$w9_out" | grep 'mkt:no-install-loc-marketplace')" 'checkout not present'; then
  bad "missing-installLocation entry fell through to the empty-path checkout-missing branch"
else
  ok "missing-installLocation entry did not fall through to checkout-missing"
fi
if [ "$w9_rc" -eq 3 ]; then ok "missing-installLocation-only run exits 3 (incomplete)"; else bad "missing-installLocation run rc=$w9_rc; expected 3"; fi
rm -rf "$W9"

W10="$(mktemp -d)"; mkdir -p "$W10/bin"
cat > "$W10/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
exit 0
GH
chmod +x "$W10/bin/gh"
cat > "$W10/bin/timedprobe" <<'HANG'
#!/usr/bin/env bash
echo "v1.2.3"
sleep 60
HANG
chmod +x "$W10/bin/timedprobe"
cat > "$W10/upstreams.json" <<'JSON'
{"entries":[
 {"name":"timedprobe-tool","kind":"tag_release","mode":"probe","tracked_repo":"owner/timed","version_command":"timedprobe","version_regex":"[0-9]+\\.[0-9]+\\.[0-9]+","tier":"A"}
]}
JSON
printf '{"plugins":[]}' >"$W10/empty_mjson.json"
printf '{}' >"$W10/empty_ups.json"
# shellcheck source=lib/timeout-bin.sh
. "$ROOT/scripts/lib/timeout-bin.sh"
if [ -n "$_TIMEOUT_BIN" ]; then
  tool_link "$_TIMEOUT_BIN" "$W10/bin/timeout"
  TIMEOUT_PATH="$W10/bin:$PATH"
  if PATH="$TIMEOUT_PATH" command -v timeout >/dev/null 2>&1; then
    ok "timeout-available setup: 'timeout' resolvable on PATH"
  else
    bad "timeout-available setup failed — 'timeout' not resolvable, timeout branch not actually exercised"
  fi
  w10_start=$(date +%s)
  w10_out="$(PATH="$TIMEOUT_PATH" DRIFT_REGISTRY="$W10/upstreams.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W10/empty_mjson.json" DRIFT_UPSTREAMS="$W10/empty_ups.json" bash "$SCRIPT" 2>&1)"; w10_rc=$?
  w10_elapsed=$(( $(date +%s) - w10_start ))
  if [ "$w10_elapsed" -lt 20 ]; then ok "timeout-path hanging probe: run completed in ${w10_elapsed}s (<20s)"; else bad "timeout-path hanging probe: run took ${w10_elapsed}s (>=20s) — 'timeout' did not bound it"; fi
  if grepq "$(printf '%s' "$w10_out" | grep 'timedprobe-tool')" 'probe timed out (10s)'; then ok "timeout-path hanging probe: entry reads 'probe timed out (10s)' UNCHECKED"; else bad "timeout-path hanging probe: no timeout note; $(printf '%s' "$w10_out" | grep timedprobe-tool)"; fi
  if grepq "$w10_out" -E '^  timedprobe-tool: (CURRENT|BEHIND)'; then bad "timeout-path hanging probe: entry read CURRENT/BEHIND instead of UNCHECKED (partial pre-hang output was parsed)"; else ok "timeout-path hanging probe: entry never read CURRENT/BEHIND"; fi
  if [ "$w10_rc" -eq 3 ]; then ok "timeout-path hanging probe run exits 3 (incomplete)"; else bad "timeout-path hanging probe run rc=$w10_rc; expected 3"; fi
else
  ok "timeout-available path: skipped — no GNU timeout/gtimeout resolvable on this host (consistent with the documented degrade in timeout-bin.sh)"
fi
rm -rf "$W10"

W11="$(mktemp -d)"; mkdir -p "$W11/bin"
cat > "$W11/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
case "$*" in
  *"/releases/latest"*) printf 'v0.9.16\n'; exit 0 ;;
  *"/tags"*) printf 'v1.0.0\nv0.9.16\nv0.9.13\n'; exit 0 ;;
esac
exit 0
GH
chmod +x "$W11/bin/gh"
cat > "$W11/reg-release.json" <<'JSON'
{"entries":[
 {"name":"nonmono-rel","kind":"tag_release","mode":"base","tracked_repo":"owner/nonmono","synced_base":"0.9.13","latest_source":"release","tier":"A"}
]}
JSON
cat > "$W11/reg-tag.json" <<'JSON'
{"entries":[
 {"name":"nonmono-tag","kind":"tag_release","mode":"base","tracked_repo":"owner/nonmono","synced_base":"0.9.13","tier":"A"}
]}
JSON
printf '{"plugins":[]}' >"$W11/empty_mjson.json"; printf '{}' >"$W11/empty_ups.json"
rel_out="$(PATH="$W11/bin:$PATH" DRIFT_REGISTRY="$W11/reg-release.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W11/empty_mjson.json" DRIFT_UPSTREAMS="$W11/empty_ups.json" bash "$SCRIPT" 2>&1)"
tag_out="$(PATH="$W11/bin:$PATH" DRIFT_REGISTRY="$W11/reg-tag.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W11/empty_mjson.json" DRIFT_UPSTREAMS="$W11/empty_ups.json" bash "$SCRIPT" 2>&1)"
if grepq "$(printf '%s' "$rel_out" | grep 'nonmono-rel')" 'v0.9.16'; then ok "latest_source=release compares against Releases API (v0.9.16)"; else bad "release-mode did not use releases/latest; $(printf '%s' "$rel_out" | grep nonmono-rel)"; fi
if grepq "$(printf '%s' "$rel_out" | grep 'nonmono-rel')" 'v1.0.0'; then bad "release-mode leaked the stale v1.0.0 tag"; else ok "latest_source=release ignores the stale v1.0.0 highest tag"; fi
if grepq "$(printf '%s' "$tag_out" | grep 'nonmono-tag')" 'v1.0.0'; then ok "default tag-mode control picks the highest tag v1.0.0 — confirms the opt-in changes the source"; else bad "tag-mode control did not pick v1.0.0; $(printf '%s' "$tag_out" | grep nonmono-tag)"; fi
cat > "$W11/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
case "$*" in
  *"/releases/latest"*) exit 1 ;;
esac
exit 0
GH
chmod +x "$W11/bin/gh"
unreach_out="$(PATH="$W11/bin:$PATH" DRIFT_REGISTRY="$W11/reg-release.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W11/empty_mjson.json" DRIFT_UPSTREAMS="$W11/empty_ups.json" bash "$SCRIPT" 2>&1)"; unreach_rc=$?
if grepq "$(printf '%s' "$unreach_out" | grep 'nonmono-rel')" 'UNCHECKED'; then ok "latest_source=release: no latest release -> UNCHECKED"; else bad "release-mode unreachable not UNCHECKED; $(printf '%s' "$unreach_out" | grep nonmono-rel)"; fi
if [ "$unreach_rc" -eq 3 ]; then ok "release-mode unreachable run exits 3 (incomplete)"; else bad "release-mode unreachable rc=$unreach_rc; expected 3"; fi
cat > "$W11/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
case "$*" in
  *"/tags"*) printf 'v1.0.0\nv0.9.16\n'; exit 0 ;;
esac
exit 0
GH
chmod +x "$W11/bin/gh"
cat > "$W11/reg-bad.json" <<'JSON'
{"entries":[
 {"name":"bad-src","kind":"tag_release","mode":"base","tracked_repo":"owner/nonmono","synced_base":"0.9.13","latest_source":"releases","tier":"A"}
]}
JSON
bad_out="$(PATH="$W11/bin:$PATH" DRIFT_REGISTRY="$W11/reg-bad.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W11/empty_mjson.json" DRIFT_UPSTREAMS="$W11/empty_ups.json" bash "$SCRIPT" 2>&1)"; bad_rc=$?
if grepq "$(printf '%s' "$bad_out" | grep 'bad-src')" "unknown latest_source"; then ok "unknown latest_source -> UNCHECKED (not silent tag-mode)"; else bad "unknown latest_source not UNCHECKED; $(printf '%s' "$bad_out" | grep bad-src)"; fi
if grepq "$bad_out" -E '^  bad-src: (CURRENT|BEHIND)'; then bad "unknown latest_source fell through to a tag-mode verdict"; else ok "unknown latest_source never produced a CURRENT/BEHIND verdict"; fi
rm -rf "$W11"

W12="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-w12.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }; mkdir -p "$W12/bin" "$W12/state" "$W12/root/pkgA" "$W12/root/.github/workflows" "$W12/root/scripts/hooks"
cat > "$W12/bin/curl" <<'CURL'
#!/usr/bin/env bash
for last; do :; done
pkg="${last#https://registry.npmjs.org/}"; pkg="${pkg%/latest}"
case "$last" in https://pypi.org/pypi/*) pkg="${last#https://pypi.org/pypi/}"; pkg="${pkg%/json}"
  ver=$(grep -E "^${pkg}=" "$PINSTATE/pypi" 2>/dev/null | head -1 | cut -d= -f2); [ -n "$ver" ] || exit 22
  printf '{"info":{"version":"%s"}}\n' "$ver"; exit 0 ;; esac
case "$last" in https://nodejs.org/dist/index.json) [ -n "${NODE_INDEX:-}" ] || exit 22; printf '%s\n' "$NODE_INDEX"; exit 0 ;; esac
ver=$(grep -E "^${pkg}=" "$PINSTATE/npm" 2>/dev/null | head -1 | cut -d= -f2)
[ -n "$ver" ] || ver="${PINSTATE_DEFAULT:-}"
[ -n "$ver" ] || exit 22
printf '{"name":"%s","version":"%s"}\n' "$pkg" "$ver"
CURL
cat > "$W12/bin/gh" <<'GH'
#!/usr/bin/env bash
a="$*"
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
repo=$(printf '%s\n' "$a" | sed -n 's|.*repos/\([^/ ]*/[^/ ]*\)/.*|\1|p')
case "$a" in
  *"/releases/latest"*)
    hit=$(grep -E "^${repo}=" "$PINSTATE/rel" 2>/dev/null | head -1 | cut -d= -f2)
    if [ -n "$hit" ]; then printf '%s\n' "$hit"; exit 0; fi
    [ -n "${PINSTATE_DEFAULT:-}" ] && { printf 'v%s\n' "$PINSTATE_DEFAULT"; exit 0; }
    exit 1 ;;
esac
exit 1
GH
chmod +x "$W12/bin/curl" "$W12/bin/gh"
cat > "$W12/state/npm" <<'NPM'
stale-pkg=1.4.0
fresh-pkg=2.0.0
NPM
cat > "$W12/state/rel" <<'REL'
owner/hookrepo=v1.3.0
owner/heldrepo=v2.0.0
owner/act=v3.4.1
owner/act2=v2.0.0
REL
cat > "$W12/root/pkgA/package.json" <<'JSON'
{"name":"a","devDependencies":{"stale-pkg":"^1.0.0","fresh-pkg":"^2.0.0","unreach-pkg":"^1.0.0"}}
JSON
cat > "$W12/root/pkgA/package-lock.json" <<'JSON'
{"lockfileVersion":3,"packages":{"":{},"node_modules/stale-pkg":{"version":"1.0.0"},"node_modules/fresh-pkg":{"version":"2.0.0"},"node_modules/unreach-pkg":{"version":"1.0.0"}}}
JSON
cat > "$W12/root/.pre-commit-config.yaml" <<'YML'
repos:
  - repo: https://github.com/owner/hookrepo
    rev: v1.0.0
    hooks:
      - id: x
  - repo: https://github.com/owner/heldrepo
    rev: v1.0.0
    hooks:
      - id: y
YML
cat > "$W12/root/.github/workflows/w.yml" <<'YML'
jobs:
  a:
    steps:
      - uses: owner/act@v3
      - uses: owner/act2@v1
      - run: python -m pip install --disable-pip-version-check pypi-stale==1.0.0 pypi-second==3.0.0 pypi-dev==1.2.3.dev1
      - run: python -m pip install pypi-fresh==2.0.0
YML
printf 'pypi-stale=1.2.0\npypi-fresh=2.0.0\npypi-second=3.0.0\n' > "$W12/state/pypi"
cat > "$W12/root/.github/workflows/g.yml" <<'YML'
jobs:
  a:
    steps:
      - name: Put pinned gitleaks on PATH (Linux — retired-org suite)
        run: |
          ver=8.30.1
          sha=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
          curl -sSfL "https://github.com/gitleaks/gitleaks/releases/download/v${ver}/gitleaks_${ver}_linux_x64.tar.gz" -o "$RUNNER_TEMP/gitleaks.tgz"
          echo "${sha}  $RUNNER_TEMP/gitleaks.tgz" | sha256sum -c -
      - name: Put pinned shfmt on PATH (Linux — bash-ast model rows)
        run: |
          ver=3.14.1
          sha=76e77641faa025814b77f153b29796b8e6fa2fca03e0c76a691608b86c7ea7bf
          curl -sSfL "https://github.com/mvdan/sh/releases/download/v${ver}/shfmt_v${ver}_linux_amd64" -o "$RUNNER_TEMP/shfmt-bin/shfmt"
YML
printf 'gitleaks/gitleaks=v8.30.1\n' >> "$W12/state/rel"
mkdir -p "$W12/root/vend"; printf 'vend-pkg=9.0.0\n' >> "$W12/state/npm"
printf '{"name":"v","devDependencies":{"vend-pkg":"^1.0.0"}}\n' > "$W12/root/vend/package.json"
printf '{"lockfileVersion":3,"packages":{"":{},"node_modules/vend-pkg":{"version":"1.0.0"}}}\n' > "$W12/root/vend/package-lock.json"
printf 'vendored from upstream\n' > "$W12/root/vend/VENDORED.md"
cat > "$W12/holds.json" <<'JSON'
{"holds":[{"eco":"gh","key":"owner/heldrepo","current":"v1.0.0","latest_reviewed":"v2.0.0","reason":"fixture hold"}]}
JSON
printf '{"plugins":[]}' > "$W12/empty_mjson.json"; printf '{}' > "$W12/empty_ups.json"
pin_run() {
  pin_out="$(PINSTATE="$W12/state" PATH="$W12/bin:$PATH" DRIFT_PIN_ROOT="$W12/root" DRIFT_PIN_HOLDS="$1" \
    DRIFT_REGISTRY=/dev/null DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W12/empty_mjson.json" DRIFT_UPSTREAMS="$W12/empty_ups.json" \
    bash "$SCRIPT" 2>&1)"; pin_rc=$?
  pin_sec="$(printf '%s\n' "$pin_out" | sed -n '/pinned tools and packages/,$p')"
}
pin_run "$W12/holds.json"
if grepq "$pin_sec" 'pinned tools and packages'; then ok "pin-scan section present"; else bad "pin-scan section missing; $pin_out"; fi
if grepq "$pin_sec" '^  npm:stale-pkg 1\.0\.0 (pkgA): BEHIND'; then ok "pin-scan: stale npm pin -> BEHIND (lockfile version, not the range)"; else bad "stale-pkg not BEHIND; $(printf '%s' "$pin_sec" | grep stale-pkg)"; fi
if grepq "$pin_sec" '^  npm:fresh-pkg 2\.0\.0 (pkgA): CURRENT'; then ok "pin-scan: current npm pin -> CURRENT"; else bad "fresh-pkg not CURRENT"; fi
if grepq "$pin_sec" '^  npm:unreach-pkg .*UNCHECKED'; then ok "pin-scan: unreachable registry -> UNCHECKED (never CURRENT)"; else bad "unreach-pkg not UNCHECKED"; fi
if grepq "$pin_sec" '^  gh:owner/hookrepo v1\.0\.0 (\.pre-commit-config\.yaml): BEHIND'; then ok "pin-scan: stale pre-commit rev -> BEHIND"; else bad "hookrepo not BEHIND"; fi
if grepq "$pin_sec" '^  gh:owner/heldrepo v1\.0\.0 .*: HELD'; then ok "pin-scan: recorded hold -> HELD, not drift"; else bad "heldrepo not HELD"; fi
if grepq "$pin_sec" 'owner/act'; then bad "pin-scan reported a workflow uses: pin; Dependabot owns those; $(printf '%s' "$pin_sec" | grep owner/act)"; else ok "pin-scan skips workflow uses: pins (Dependabot github-actions owns them)"; fi
if grepq "$pin_sec" '^  pypi:pypi-stale 1\.0\.0 (\.github/workflows/w\.yml): BEHIND'; then ok "pin-scan: stale workflow pip == pin -> BEHIND"; else bad "pypi-stale not BEHIND; $(printf '%s' "$pin_sec" | grep pypi-stale)"; fi
if grepq "$pin_sec" '^  pypi:pypi-fresh 2\.0\.0 .*: CURRENT'; then ok "pin-scan: current workflow pip == pin -> CURRENT"; else bad "pypi-fresh not CURRENT"; fi
if grepq "$pin_sec" '^  pypi:pypi-second 3\.0\.0 .*: CURRENT'; then ok "pin-scan: second == pin on one pip install line is also scanned"; else bad "pypi-second not discovered"; fi
if grepq "$pin_sec" 'pypi:pypi-dev'; then bad "a .dev version suffix was truncated and reported"; else ok "pin-scan: a pip pin with a version suffix is not misreported"; fi
if grepq "$pin_sec" '^  npm:vend-pkg 1\.0\.0 (vend): VENDORED'; then ok "pin-scan: pin inside a VENDORED.md tree -> VENDORED, not BEHIND npm-latest"; else bad "vend-pkg not VENDORED; $(printf '%s' "$pin_sec" | grep vend-pkg)"; fi
if grepq "$pin_sec" '^  gh:gitleaks/gitleaks v8\.30\.1 .*: CURRENT' && ! grepq "$pin_sec" 'gitleaks.* v3\.14\.1'; then ok "pin-scan: a shfmt ver= line in the same workflow does not read as gitleaks"; else bad "shfmt ver= misread as gitleaks; $(printf '%s' "$pin_sec" | grep gitleaks)"; fi
if [ "$pin_rc" -eq 2 ]; then ok "pin-scan drift run exits 2"; else bad "pin-scan drift run rc=$pin_rc; expected 2"; fi
printf '{"holds":[{"eco":"gh","key":"owner/heldrepo","current":"v1.0.0","latest_reviewed":"v2.0.0","release":"vm-proof","reason":"fixture vm hold"}]}\n' > "$W12/holds-vm.json"
printf '{"vm":{"mode":"none"}}\n' > "$W12/vm-none.json"
HIMMEL_VM_MODE_CONFIG="$W12/vm-none.json" pin_run "$W12/holds-vm.json"
l12="$(printf '%s\n' "$pin_sec" | grep 'owner/heldrepo')"
if grepq "$l12" -F ': HELD' && grepq "$l12" -F 'vm.mode=none' && grepq "$l12" -F 'never auto-released'; then ok "pin-scan: vm-proof hold under vm.mode=none stays HELD with the ack route"; else bad "pin-scan vm-proof none; $l12"; fi
printf '{"vm":\n' > "$W12/vm-err.json"
HIMMEL_VM_MODE_CONFIG="$W12/vm-err.json" pin_run "$W12/holds-vm.json"
l12="$(printf '%s\n' "$pin_sec" | grep 'owner/heldrepo')"
if grepq "$l12" -F ': HELD' && grepq "$l12" -F 'vm.mode config error' && ! grepq "$l12" -F 'operator ack'; then ok "pin-scan: vm-proof hold under a vm.mode config error stays HELD, fix config only"; else bad "pin-scan vm-proof error; $l12"; fi
printf '{"vm":{"mode":"remote","remote":{"ssh":"ops@vm.example"}}}\n' > "$W12/vm-remote.json"
HIMMEL_VM_MODE_CONFIG="$W12/vm-remote.json" pin_run "$W12/holds-vm.json"
l12="$(printf '%s\n' "$pin_sec" | grep 'owner/heldrepo')"
if grepq "$l12" -F ': HELD' && grepq "$l12" -F 'release: vm-proof via remote-vm ops@vm.example:22'; then ok "pin-scan: vm-proof hold under vm.mode=remote names the remote VM"; else bad "pin-scan vm-proof remote; $l12"; fi
printf 'owner/hookrepo=v1.3.0\nowner/heldrepo=v3.0.0\nowner/act=v3.4.1\nowner/act2=v2.0.0\n' > "$W12/state/rel"
pin_run "$W12/holds.json"
if grepq "$pin_sec" '^  gh:owner/heldrepo v1\.0\.0 .*: BEHIND'; then ok "pin-scan: hold expires once upstream moves past the reviewed release"; else bad "expired hold still HELD; $(printf '%s' "$pin_sec" | grep heldrepo)"; fi
cov_out="$(PINSTATE="$W12/state" PINSTATE_DEFAULT=0.0.0 PATH="$W12/bin:$PATH" python3 "$ROOT/scripts/upstreams/pin-scan.py" "$ROOT" "" 2>&1)"
cov_missing=""
while IFS= read -r pj; do
  has_pins="$(python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print("yes" if p.get("dependencies") or p.get("devDependencies") else "no")' "$ROOT/$pj")" || { bad "cannot read dependency pins: $pj"; continue; }
  [ "$has_pins" = no ] && continue
  d="$(dirname "$pj")"
  grepq "$cov_out" -F "$d" || cov_missing="$cov_missing $d"
done < <(git -C "$ROOT" ls-files '*package.json' | grep -v -e '^node_modules/' -e '/fixtures/')
if [ -z "$cov_missing" ]; then ok "pin-scan discovers every tracked package.json directory with dependency pins"; else bad "pin-scan missed:$cov_missing"; fi
if grepq "$cov_out" -E '^  npm:oxlint [0-9.]+ \([^)]*scripts/lint/landmines'; then ok "pin-scan finds oxlint in the package folder both hooks read it from"; else bad "oxlint not found in scripts/lint/landmines; $(printf '%s' "$cov_out" | grep oxlint)"; fi
if grepq "$cov_out" -E '^  gh:gitleaks/gitleaks v[0-9.]+ \([^)]*\.github/workflows/ci\.yml[^)]*\.pre-commit-config\.yaml'; then ok "pin-scan reads the ci.yml gitleaks literal into the same row as the hook rev"; else bad "ci.yml gitleaks pin not discovered with the hook rev; $(printf '%s' "$cov_out" | grep gitleaks)"; fi
lit_missing=""
for lit in 'scripts/machine-setup/installer-pins.sh NVM_TAG gh:nvm-sh/nvm' \
           'scripts/machine-setup/installer-pins.sh NODE_VERSION node:node' \
           'scripts/machine-setup/installer-pins.sh UV_VERSION gh:astral-sh/uv' \
           'scripts/machine-setup/installer-pins.sh RTK_VERSION gh:rtk-ai/rtk' \
           'scripts/ci/gcp-runner-startup.sh RUNNER_VERSION gh:actions/runner' \
           'scripts/vm/ci-runner/guest-provision.sh RUNNER_VERSION gh:actions/runner' \
           'scripts/ci/gcp-runner-startup.sh BUN_VERSION gh:oven-sh/bun' \
           'scripts/observability/install-grafana.sh PROM_VER gh:prometheus/prometheus' \
           'scripts/observability/install-grafana.sh GRAF_VER gh:grafana/grafana'; do
  read -r lf lv lk <<< "$lit"
  v="$(sed -n "s/^$lv=\"\{0,1\}\([^\"]*\)\"\{0,1\}\$/\1/p" "$ROOT/$lf" | head -1)"
  { [ -n "$v" ] && grepq "$cov_out" -E "^  $lk $v \([^)]*$lf"; } || lit_missing="$lit_missing $lf:$lv"
done
nvmrc="$(head -1 "$ROOT/.nvmrc")"
grepq "$cov_out" -E "^  node:node $nvmrc \([^)]*\.nvmrc" || lit_missing="$lit_missing .nvmrc"
if [ -z "$lit_missing" ]; then ok "pin-scan discovers every installer, runner and tool version literal"; else bad "pin-scan missed literals:$lit_missing"; fi
mkdir -p "$W12/lit/scripts/upstreams"
printf '24\n' > "$W12/lit/.nvmrc"
printf '#!/usr/bin/env bash\n  export BUN_VERSION="1.4.4"\n' > "$W12/lit/x.sh"
cat > "$W12/lit/scripts/upstreams/literal-pins.json" <<'JSON'
{"pins":[
  {"file":".nvmrc","var":null,"eco":"node","key":"node"},
  {"file":"x.sh","var":"BUN_VERSION","eco":"gh","key":"oven-sh/bun","tag_prefix":"bun-v"},
  {"file":"x.sh","var":"GONE_VERSION","eco":"gh","key":"owner/gone"}
]}
JSON
printf 'oven-sh/bun=bun-v1.5.0\n' >> "$W12/state/rel"
lit_rc=0
lit_out="$(PINSTATE="$W12/state" PATH="$W12/bin:$PATH" NODE_INDEX='[{"version":"v27.0.0","lts":false},{"version":"v26.13.0","lts":"Krypton"}]' \
  python3 "$ROOT/scripts/upstreams/pin-scan.py" "$W12/lit" "" 2>&1)" || lit_rc=$?
if [ $((lit_rc & 2)) -ne 0 ]; then ok "pin-scan: a missing literal sets the UNCHECKED exit bit"; else bad "missing literal left exit bit 2 unset (rc=$lit_rc)"; fi
if grepq "$lit_out" -F 'node:node 24 (.nvmrc): BEHIND   (latest v26.13.0'; then ok "pin-scan: node literal compares to the newest LTS"; else bad "node literal not compared to LTS; $lit_out"; fi
if grepq "$lit_out" -F 'gh:oven-sh/bun 1.4.4 (x.sh): BEHIND   (latest 1.5.0'; then ok "pin-scan: tag_prefix stripped before comparing"; else bad "bun tag prefix not stripped; $lit_out"; fi
if grepq "$lit_out" -F 'gh:owner/gone ? (x.sh): ? no resolvable current version'; then ok "pin-scan: missing literal reads UNCHECKED"; else bad "missing literal not UNCHECKED; $lit_out"; fi
rm -rf "$W12" "$PIN_EMPTY"

W13="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-stream.XXXXXX")" || { bad "tag_prefix/git-subdir fixture: mktemp -d failed"; exit 1; }; mkdir -p "$W13/bin" "$W13/state"
cat >"$W13/bin/gh" <<'GH'
#!/usr/bin/env bash
a="$*"
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
repo=$(printf '%s\n' "$a" | sed -n 's|.*repos/\([^/ ]*/[^/ ]*\)/.*|\1|p')
case "$a" in
  *"/compare/"*) printf '3\n'; exit 0 ;;
  *"/tags"*) grep -E "^${repo}=" "$GHSTATE/tags" 2>/dev/null | head -1 | cut -d= -f2- | tr ',' '\n'; exit 0 ;;
  *"commits/HEAD"*) grep -E "^${repo}=" "$GHSTATE/heads" 2>/dev/null | head -1 | cut -d= -f2; exit 0 ;;
esac
exit 0
GH
chmod +x "$W13/bin/gh"
SUB_SHA=aaaabbbbccccdddd000011112222333344445555
SUB_HEAD=ffffeeeeddddcccc999988887777666655554444
printf 'o/stream-cur=engine-v0.1.9,skill-v4.3.1,skill-v4.3.0,v9.9.9\no/stream-behind=engine-v0.1.9,skill-v4.4.0,skill-v4.3.1\no/stream-none=v1.0.0\n' >"$W13/state/tags"
printf 'o/sub-ok=%s\no/sub-behind=%s\n' "$SUB_SHA" "$SUB_HEAD" >"$W13/state/heads"
cat >"$W13/m.json" <<JSON
{"plugins":[
 {"name":"stream-cur","source":{"source":"url","url":"https://github.com/o/stream-cur.git","ref":"skill-v4.3.1"}},
 {"name":"stream-behind","source":{"source":"url","url":"https://github.com/o/stream-behind.git","ref":"skill-v4.3.1"}},
 {"name":"stream-none","source":{"source":"url","url":"https://github.com/o/stream-none.git","ref":"skill-v4.3.1"}},
 {"name":"sub-ok","source":{"source":"git-subdir","url":"https://github.com/o/sub-ok.git","path":"plugin","sha":"$SUB_SHA"}},
 {"name":"sub-behind","source":{"source":"git-subdir","url":"https://github.com/o/sub-behind.git","path":"plugin","sha":"$SUB_SHA"}}
]}
JSON
cat >"$W13/u.json" <<JSON
{
 "stream-cur":{"upstream_repo":"o/stream-cur","track":"release","synced_base":"skill-v4.3.1","tag_prefix":"skill-v"},
 "stream-behind":{"upstream_repo":"o/stream-behind","track":"release","synced_base":"skill-v4.3.1","tag_prefix":"skill-v"},
 "stream-none":{"upstream_repo":"o/stream-none","track":"release","synced_base":"skill-v4.3.1","tag_prefix":"skill-v"}
}
JSON
printf '{}' >"$W13/empty.json"
GHSTATE="$W13/state" PATH="$W13/bin:$PATH" DRIFT_MJSON="$W13/m.json" DRIFT_UPSTREAMS="$W13/u.json" \
  DRIFT_REGISTRY="$W13/empty.json" DRIFT_KNOWN_MARKETPLACES=/dev/null \
  bash "$SCRIPT" >"$W13/out.txt" 2>&1
out13="$(cat "$W13/out.txt")"
if grepq "$out13" '^  stream-cur: CURRENT'; then ok "tag_prefix: synced to the highest skill-v tag -> CURRENT (engine-v/bare v9.9.9 ignored)"; else bad "stream-cur not CURRENT; $(grep stream-cur "$W13/out.txt")"; fi
if grepq "$out13" '^  stream-behind: BEHIND'; then ok "tag_prefix: newer skill-v tag -> BEHIND"; else bad "stream-behind not BEHIND; $(grep stream-behind "$W13/out.txt")"; fi
if grepq "$out13" '^  stream-none: ? no stable version tags'; then ok "tag_prefix: no tag in the stream -> UNCHECKED, never a false CURRENT"; else bad "stream-none not UNCHECKED; $(grep stream-none "$W13/out.txt")"; fi
if grepq "$out13" '^  sub-ok: CURRENT'; then ok "git-subdir sha pin at HEAD -> CURRENT"; else bad "git-subdir sub-ok not CURRENT; $(grep sub-ok "$W13/out.txt")"; fi
if grepq "$out13" '^  sub-behind: BEHIND'; then ok "git-subdir sha pin behind HEAD -> BEHIND"; else bad "git-subdir source missing from the pinned-remote class; $(grep sub-behind "$W13/out.txt")"; fi
printf '{"plugins":[]}' >"$W13/m.json"
cat >"$W13/u.json" <<JSON
{
 "candidate-release-current":{"standalone":true,"upstream_repo":"o/stream-cur","track":"release","synced_base":"skill-v4.3.1","tag_prefix":"skill-v","ref":"$SUB_SHA"},
 "candidate-release-behind":{"standalone":true,"upstream_repo":"o/stream-behind","track":"release","synced_base":"skill-v4.3.1","tag_prefix":"skill-v","ref":"$SUB_SHA"},
 "candidate-head-current":{"standalone":true,"upstream_repo":"o/sub-ok","track":"head","ref":"$SUB_SHA"},
 "candidate-head-behind":{"standalone":true,"upstream_repo":"o/sub-behind","track":"head","ref":"$SUB_SHA"}
}
JSON
out14="$(GHSTATE="$W13/state" PATH="$W13/bin:$PATH" DRIFT_MJSON="$W13/m.json" DRIFT_UPSTREAMS="$W13/u.json" DRIFT_REGISTRY="$W13/empty.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" 2>&1)"; rc14=$?
for verdict in 'candidate-release-current: CURRENT' 'candidate-release-behind: BEHIND' 'candidate-head-current: CURRENT' 'candidate-head-behind: BEHIND'; do
  if grepq "$out14" -F "$verdict"; then ok "standalone target: $verdict"; else bad "standalone target missing verdict: $verdict; $out14"; fi
done
if [ "$rc14" -eq 2 ]; then ok "standalone drift exits 2"; else bad "standalone drift rc=$rc14; expected 2"; fi
printf '{"bad":{"standalone":true,"upstream_repo":"o/sub-ok","track":"typo","ref":"%s"}}' "$SUB_SHA" >"$W13/u.json"
out14="$(GHSTATE="$W13/state" PATH="$W13/bin:$PATH" DRIFT_MJSON="$W13/m.json" DRIFT_UPSTREAMS="$W13/u.json" DRIFT_REGISTRY="$W13/empty.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" 2>&1)"; rc14=$?
if [ "$rc14" -eq 3 ] && grepq "$out14" 'parse failed'; then ok "invalid standalone track is INCOMPLETE, never current"; else bad "invalid standalone target rc=$rc14; $out14"; fi
rm -rf "$W13"

W15="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-w15.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }; mkdir -p "$W15/bin"
cat > "$W15/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
case "$*" in
  *"/releases/latest"*) printf 'bun-v1.4.4\n'; exit 0 ;;
esac
exit 0
GH
chmod +x "$W15/bin/gh"
printf '{"plugins":[]}' >"$W15/m.json"; printf '{}' >"$W15/u.json"
for base in 1.4.2 1.4.4; do
  cat > "$W15/reg.json" <<JSON
{"entries":[{"name":"bun-pin","kind":"tag_release","mode":"base","tracked_repo":"oven-sh/bun","synced_base":"$base","latest_source":"release","tag_prefix":"bun-v","tier":"A"}]}
JSON
  out15="$(PATH="$W15/bin:$PATH" DRIFT_REGISTRY="$W15/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null DRIFT_MJSON="$W15/m.json" DRIFT_UPSTREAMS="$W15/u.json" bash "$SCRIPT" 2>&1)"
  line15="$(printf '%s' "$out15" | grep 'bun-pin')"
  if [ "$base" = 1.4.2 ]; then
    if grepq "$line15" 'BEHIND.*1\.4\.4'; then ok "release tag_prefix: bun-v1.4.4 vs 1.4.2 -> BEHIND naming the bare 1.4.4"; else bad "bun-pin not BEHIND; $line15"; fi
  else
    if grepq "$line15" 'CURRENT'; then ok "release tag_prefix: bun-v1.4.4 vs 1.4.4 -> CURRENT"; else bad "bun-pin not CURRENT; $line15"; fi
  fi
done
rm -rf "$W15"

W16="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-w16.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
(
  cd "$W16" &&
  git init -q -b main && git config user.email t@example.invalid && git config user.name t &&
  mkdir -p marketplace/plugins/p/.claude-plugin &&
  printf '{"name":"p","version":"1.0.0"}\n' > marketplace/plugins/p/.claude-plugin/plugin.json &&
  printf 'a\n' > marketplace/plugins/p/f && printf 'x\n' > other &&
  git add -A && git commit -q -m seed &&
  git branch feat-clean && git branch feat-edit && git branch feat-bump &&
  printf 'b\n' > marketplace/plugins/p/f && git commit -q -am 'base: unbumped plugin change'
) || bad "merge-forward fixture setup failed"
mf_run() {
  (
    cd "$W16" && git checkout -q "$1" && printf '%s\n' "$1" >> other && git add other && git commit -q -m "$1 work" &&
    case "${2:-}" in
      edit) printf 'branch edit\n' > marketplace/plugins/p/g && git add -A && git commit -q -m 'branch plugin edit' ;;
      bump) printf 'branch edit\n' > marketplace/plugins/p/g &&
            printf '{"name":"p","version":"1.0.1"}\n' > marketplace/plugins/p/.claude-plugin/plugin.json &&
            git add -A && git commit -q -m 'branch plugin edit + bump' ;;
    esac || exit 99
    if ! git merge -q --no-commit --no-ff main >/dev/null 2>&1; then echo "merge failed"; exit 99; fi
    bash "$SCRIPT" --bump-required 2>&1
  )
}
out16="$(mf_run feat-clean)"; rc16=$?
if [ "$rc16" -eq 0 ] && grepq "$out16" 'no plugin files changed'; then ok "merge-forward of a base-only plugin change passes (GH #2205)"; else bad "merge-forward false red (rc=$rc16): $out16"; fi
( cd "$W16" && git merge --abort >/dev/null 2>&1 )
out16="$(mf_run feat-edit edit)"; rc16=$?
if [ "$rc16" -eq 1 ] && grepq "$out16" 'p changed but its plugin.json version 1.0.0 is not above 1.0.0'; then ok "merge-forward still rejects a branch plugin edit that leaves the version alone (GH #2205)"; else bad "merge-forward let an unbumped branch edit through (rc=$rc16): $out16"; fi
( cd "$W16" && git merge --abort >/dev/null 2>&1 )
out16="$(mf_run feat-bump bump)"; rc16=$?
if [ "$rc16" -eq 0 ] && grepq "$out16" 'every changed plugin carries a version bump above the base'; then ok "merge-forward passes the branch's own edit plus bump (GH #2205)"; else bad "merge-forward rejected a bumped branch edit (rc=$rc16): $out16"; fi
( cd "$W16" && git merge --abort >/dev/null 2>&1 )
out16="$( cd "$W16" && git checkout -q main && git merge -q --no-commit --no-ff feat-bump >/dev/null 2>&1; bash "$SCRIPT" --bump-required 2>&1 )"; rc16=$?
if [ "$rc16" -eq 0 ] && grepq "$out16" 'every changed plugin carries a version bump above the base'; then ok "merge of a bumped feature branch into main passes (GH #2205)"; else bad "merge into main refused a bumped feature branch (rc=$rc16): $out16"; fi
( cd "$W16" && git merge --abort >/dev/null 2>&1 )
out16="$( cd "$W16" && git checkout -q -B feat-x "$(git rev-list --max-parents=0 main)" && git merge -q --no-commit --no-ff feat-bump >/dev/null 2>&1; bash "$SCRIPT" --bump-required 2>&1 )"; rc16=$?
if [ "$rc16" -eq 0 ] && grepq "$out16" 'every changed plugin carries a version bump above the base'; then ok "merge of a bumped feature branch into another feature branch passes (GH #2205)"; else bad "feature-into-feature merge refused a bumped branch (rc=$rc16): $out16"; fi
( cd "$W16" && git merge --abort >/dev/null 2>&1 )
rm -rf "$W16"

W17="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-w17.XXXXXX")" || exit 1
mkdir -p "$W17/bin" "$W17/scripts/lib" "$W17/scripts/upstreams"
cp "$SCRIPT" "$W17/scripts/check-plugin-drift.sh"
cp "$ROOT/scripts/lib/vm-mode.sh" "$W17/scripts/lib/vm-mode.sh"
cp "$ROOT/scripts/upstreams/pin-scan.py" "$W17/scripts/upstreams/pin-scan.py"
cat > "$W17/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1 $2" = 'auth status' ] && exit 0
case "$*" in
  'repo list yotamleo --fork '*)
    [ "${FORK_LIST_FAIL:-0}" = 1 ] && exit 1
    printf '[{"nameWithOwner":"yotamleo/fast"},{"nameWithOwner":"yotamleo/carried"},{"nameWithOwner":"yotamleo/held"},{"nameWithOwner":"yotamleo/current"},{"nameWithOwner":"yotamleo/renamed"}]\n' ;;
  "repo list ${FORK_OWNER:-none} --fork "*)
    printf '[{"nameWithOwner":"%s/%s"}]\n' "$FORK_OWNER" "${FORK_NAME:-disc}" ;;
  'api repos/yotamleo/current/compare/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa...main')
    printf '{"behind_by":0,"ahead_by":3}\n' ;;
  'api repos/yotamleo/current/compare/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb...main')
    printf '{"behind_by":0,"ahead_by":0}\n' ;;
  'api repos/yotamleo/current/compare/cccccccccccccccccccccccccccccccccccccccc...main')
    echo diverged-pin-compared >> "$(dirname "$0")/pin-calls"
    printf '{"behind_by":2,"ahead_by":5}\n' ;;
  'api repos/yotamleo/vanished'|'api repos/yotamleo/vanished-pin')
    echo 'gh: Not Found (HTTP 404)' >&2; exit 1 ;;
  'api repos/yotamleo/'*)
    printf '{"default_branch":"main","parent":{"full_name":"upstream/%s"}}\n' "${2##*/}" ;;
  "api repos/${FORK_OWNER:-none}/obsidian-skills")
    printf '{"default_branch":"main","parent":{"full_name":"kepano/obsidian-skills"}}\n' ;;
  "api repos/${FORK_OWNER:-none}/gone")
    printf '{"default_branch":"main","archived":true,"parent":{"full_name":"upstream/gone"}}\n' ;;
  "api repos/${FORK_OWNER:-none}/core")
    printf '{"default_branch":"dev","parent":{"full_name":"upstream/core"}}\n' ;;
  "api repos/${FORK_OWNER:-none}/"*)
    printf '{"default_branch":"main","parent":{"full_name":"upstream/%s"}}\n' "${2##*/}" ;;
  "api repos/kepano/obsidian-skills/compare/main...${FORK_OWNER:-none}:himmel-main")
    printf '{"behind_by":22,"ahead_by":4}\n' ;;
  'api repos/kepano/obsidian-skills')
    printf '{"default_branch":"main"}\n' ;;
  "api repos/upstream/disc/compare/trunk...${FORK_OWNER:-none}:main")
    printf '{"behind_by":2,"ahead_by":0}\n' ;;
  'api repos/upstream/core/compare/'*)
    printf '{"behind_by":170,"ahead_by":0}\n' ;;
  'api repos/upstream/'*/compare/*)
    case "$2" in
      repos/upstream/fast/compare/main...yotamleo:main)
        printf '{"behind_by":5,"ahead_by":0}\n' ;;
      */compare/trunk...yotamleo:main)
        case "$2" in
          repos/upstream/renamed/*) printf '{"behind_by":6,"ahead_by":0}\n' ;;
          repos/upstream/carried/*) printf '{"behind_by":3,"ahead_by":2}\n' ;;
          repos/upstream/held/*) printf '{"behind_by":9,"ahead_by":0}\n' ;;
          repos/upstream/current/*) printf '{"behind_by":0,"ahead_by":4}\n' ;;
          *) exit 1 ;;
        esac ;;
      */compare/main...yotamleo:himmel%2Fpin|*/compare/main...yotamleo:himmel%2Fregistry|*/compare/trunk...yotamleo:himmel%2Fpin)
        [ "${FORK_COMPARE_FAIL:-0}" = 1 ] && exit 1
        if [ "${FORK_BAD_COUNTS:-0}" = 1 ]; then
          printf '{"behind_by":"7","ahead_by":1}\n'
        else
          printf '{"behind_by":7,"ahead_by":1}\n'
        fi ;;
      *) exit 1 ;;
    esac ;;
  'api repos/upstream/'*/tags*) printf 'v1.0.0\n' ;;
  'api search/issues?'*)
    [ "${SEARCH_FAIL:-0}" = 1 ] && exit 1
    printf '{"total_count":1,"items":[{"number":7,"repository_url":"https://api.github.com/repos/%s"}]}\n' "${OPEN_PR_REPO:-kepano/obsidian-skills}" ;;
  "api repos/${OPEN_PR_REPO:-kepano/obsidian-skills}/pulls/7")
    printf '{"state":"open","head":{"repo":{"full_name":"%s"}}}\n' "${OPEN_PR_HEAD:-${FORK_OWNER:-none}/obsidian-skills}" ;;
  'api repos/upstream/current/pulls/33') printf '{"state":"closed","merged_at":null}\n' ;;
  'api repos/upstream/current/pulls/31') printf '{"state":"closed","merged_at":"2026-01-02T00:00:00Z"}\n' ;;
  'api repos/upstream/current/pulls/32') printf '{"state":"open","merged_at":null}\n' ;;
  'api repos/upstream/fast') printf '{"default_branch":"main"}\n' ;;
  'api repos/upstream/'*) printf '{"default_branch":"trunk"}\n' ;;
  *) exit 1 ;;
esac
GH
chmod +x "$W17/bin/gh"
printf '{"plugins":[]}' > "$W17/m.json"
cat > "$W17/u.json" <<'JSON'
{"candidate":{"fork":{"fork_repo":"yotamleo/offlist","branch":"himmel/pin"}}}
JSON
cat > "$W17/reg.json" <<'JSON'
{"entries":[{"name":"pin-base","kind":"tag_release","mode":"base","tracked_repo":"upstream/fast","synced_base":"1.0.0","fork":{"fork_repo":"https://github.com/yotamleo/fast.git","branch":"himmel/registry"}}],"forks":[
  {"fork_repo":"yotamleo/fast","branch":"himmel/pin"},
  {"fork_repo":"yotamleo/held","hold-reason":"reviewed compatibility hold"}
]}
JSON
printf '[]' > "$W17/no-adapters.json"
fork_run() {
  PATH="$W17/bin:$PATH" DRIFT_MJSON="$W17/m.json" DRIFT_UPSTREAMS="$W17/u.json" \
    DRIFT_REGISTRY="$W17/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null \
    DRIFT_ADAPTERS="${DRIFT_ADAPTERS:-$W17/no-adapters.json}" \
    bash "$W17/scripts/check-plugin-drift.sh" 2>&1
}
fork_out="$(fork_run)"; fork_rc=$?
if grepq "$fork_out" 'yotamleo/fast@main: BEHIND.*fork-behind.*behind=5 ahead=0.*gh repo sync yotamleo/fast'; then ok "fork-behind: five behind and zero ahead recommends gh repo sync"; else bad "fork-behind: missing five-behind fast-forward action; $fork_out"; fi
if grepq "$fork_out" 'yotamleo/carried@main: BEHIND.*behind=3 ahead=2.*action=fork-rebase'; then ok "fork-behind: carried commits owe a fork-rebase step in the drift fix"; else bad "fork-behind: missing carried-commit action"; fi
if grepq "$fork_out" 'yotamleo/renamed@main: BEHIND.*upstream=upstream/renamed@trunk behind=6 ahead=0 action=fork-rebase'; then ok "fork-behind: differing branch names require a fork-rebase step even without carried commits"; else bad "fork-behind: differing branch names offered an unsafe sync action"; fi
if grepq "$fork_out" 'yotamleo/fast@himmel/pin: BEHIND.*behind=7 ahead=1'; then ok "fork-behind: pinned branch checked separately from default"; else bad "fork-behind: pinned branch was skipped"; fi
if grepq "$fork_out" 'yotamleo/held@main: BEHIND'; then bad "fork-behind: hold-reason did not suppress drift row"; else ok "fork-behind: hold-reason suppresses drift row"; fi
if grepq "$fork_out" 'yotamleo/current@main: BEHIND'; then bad "fork-behind: ahead-only fork reported behind"; else ok "fork-behind: ahead-only fork is not behind"; fi
if [ "$fork_rc" -eq 2 ]; then ok "fork-behind: drift exits 2"; else bad "fork-behind: exit $fork_rc, expected 2"; fi
if grepq "$fork_out" 'yotamleo/held@main: HELD (reviewed compatibility hold)'; then ok "fork-behind: hold is reported explicitly"; else bad "fork-behind: held fork disappeared from report"; fi
if grepq "$fork_out" 'yotamleo/current@main: CURRENT.*behind=0 ahead=4'; then ok "fork-behind: ahead-only fork is checked and current"; else bad "fork-behind: ahead-only fork was not checked"; fi
fork_out="$(FORK_COMPARE_FAIL=1 fork_run)"; fork_rc=$?
if grepq "$fork_out" 'yotamleo/fast@himmel/pin: .*UNCHECKED'; then ok "fork-behind: failed pinned comparison is unchecked"; else bad "fork-behind: failed pinned comparison not unchecked"; fi
fork_out="$(FORK_LIST_FAIL=1 fork_run)"; fork_rc=$?
if [ "$fork_rc" -eq 2 ] && grepq "$fork_out" 'fork inventory: .*UNCHECKED' && grepq "$fork_out" 'fast@himmel/pin: BEHIND'; then ok "fork-behind: pinned drift wins over incomplete inventory"; else bad "fork-behind: pinned drift lost when inventory failed; $fork_out"; fi
if grepq "$fork_out" 'yotamleo/fast@himmel/registry: BEHIND.*behind=7 ahead=1'; then ok "fork-behind: upstream registry fork block adds its branch"; else bad "fork-behind: registry fork block ignored"; fi
if grepq "$fork_out" 'yotamleo/offlist@himmel/pin: BEHIND.*behind=7 ahead=1'; then ok "fork-behind: plugin fork block checked outside discovered inventory"; else bad "fork-behind: plugin fork block ignored"; fi
fork_out="$(FORK_BAD_COUNTS=1 fork_run)"; fork_rc=$?
if grepq "$fork_out" 'yotamleo/fast@himmel/pin: .*UNCHECKED' && ! grepq "$fork_out" 'yotamleo/fast@himmel/pin: BEHIND'; then ok "fork-behind: malformed counts never claim a comparison"; else bad "fork-behind: malformed counts were trusted"; fi
hold_run() {
  printf '{"entries":[],"forks":[{"fork_repo":"yotamleo/current","hold-reason":"reviewed hold"%s}]}' "$1" > "$W17/reg.json"
  fork_run
}
hold_out="$(hold_run ',"hold-until":"2020-01-01"')"; hold_rc=$?
if grepq "$hold_out" 'yotamleo/current@main: HOLD EXPIRED' && ! grepq "$hold_out" 'yotamleo/current@main: HELD' && [ "$hold_rc" -eq 2 ]; then ok "hold-until: an expired fork hold is flagged as drift, not held"; else bad "hold-until: expired hold passed silently (rc=$hold_rc); $hold_out"; fi
hold_out="$(hold_run ',"hold-until":"2999-01-01"')"
if grepq "$hold_out" 'yotamleo/current@main: HELD (reviewed hold)' && ! grepq "$hold_out" 'HOLD EXPIRED'; then ok "hold-until: a future fork hold still suppresses"; else bad "hold-until: future hold not honoured; $hold_out"; fi
hold_out="$(hold_run ',"hold-until":"soon"')"
if grepq "$hold_out" 'yotamleo/current@main: ? unreadable hold-until.*UNCHECKED' && ! grepq "$hold_out" 'yotamleo/current@main: HELD'; then ok "hold-until: a malformed date fails closed"; else bad "hold-until: malformed date read as a hold; $hold_out"; fi
hold_out="$(hold_run '')"
if grepq "$hold_out" 'yotamleo/current@main: HELD (reviewed hold)'; then ok "hold-until: a hold without a date is unchanged"; else bad "hold-until: dateless hold regressed; $hold_out"; fi
printf '{"plugins":[{"name":"cur","source":{"source":"url","url":"https://github.com/yotamleo/current.git","sha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}}]}' > "$W17/m.json"
printf '{"entries":[],"forks":[]}' > "$W17/reg.json"
hold_out="$(fork_run)"; hold_rc=$?
if grepq "$hold_out" 'yotamleo/current@main: PIN-BEHIND.*lags the fork branch by 3' && [ "$hold_rc" -eq 2 ]; then ok "fork pin: a pin lagging its fork branch is flagged"; else bad "fork pin: lagging pin not caught (rc=$hold_rc); $hold_out"; fi
hold_out="$(hold_run ',"hold-until":"2999-01-01"')"
if grepq "$hold_out" 'PIN-BEHIND'; then bad "fork pin: a valid hold did not suppress the pin check"; else ok "fork pin: a valid hold suppresses the pin check"; fi
printf '{"plugins":[{"name":"cur","source":{"source":"url","url":"https://github.com/yotamleo/current.git","sha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}}]}' > "$W17/m.json"
printf '{"entries":[],"forks":[]}' > "$W17/reg.json"
hold_out="$(fork_run)"
if grepq "$hold_out" 'PIN-BEHIND' || grepq "$hold_out" 'pin cur: .*UNCHECKED'; then bad "fork pin: an aligned pin was flagged or unchecked; $hold_out"; else ok "fork pin: an aligned pin is not flagged"; fi
printf '{"plugins":[{"name":"cur","source":{"source":"url","url":"https://github.com/yotamleo/current.git","sha":"cccccccccccccccccccccccccccccccccccccccc"}}]}' > "$W17/m.json"
hold_out="$(fork_run)"
if ! grep -q diverged-pin-compared "$W17/bin/pin-calls" 2>/dev/null; then bad "fork pin: the diverged pin comparison never ran"; elif grepq "$hold_out" 'PIN-BEHIND' || grepq "$hold_out" 'pin cur: .*UNCHECKED'; then bad "fork pin: a pin on another branch was flagged; $hold_out"; else ok "fork pin: a pin diverged from the branch is not flagged"; fi
printf '{"entries":[],"forks":[{"fork_repo":"yotamleo/current","hold-reason":"undated"},{"fork_repo":"yotamleo/current","hold-reason":"dated","hold-until":"2020-01-01"}]}' > "$W17/reg.json"
hold_out="$(fork_run)"
if grepq "$hold_out" 'yotamleo/current@main: HELD' || ! grepq "$hold_out" 'yotamleo/current@main: HOLD EXPIRED'; then bad "hold-until: an expired duplicate still read HELD or never expired; $hold_out"; else ok "hold-until: an expired duplicate declaration never reads HELD"; fi
printf '{"plugins":[]}' > "$W17/m.json"
python3 - "$ROOT/scripts/guardrails/himmel-adapters.json" "$W17/adapters.json" <<'PY'
import json, sys
rows = json.load(open(sys.argv[1]))
owner = rows[0]['nwo'].split('/')[0]
rows = [{'nwo': owner + '/obsidian-skills', 'upstream': 'kepano/obsidian-skills', 'himmel_branch': 'himmel-main', 'role': 'dormant'},
        {'nwo': owner + '/gone', 'upstream': 'upstream/gone', 'himmel_branch': 'main'},
        {'nwo': owner + '/firstparty', 'upstream': None, 'himmel_branch': 'main'}]
json.dump(rows, open(sys.argv[2], 'w'))
PY
FORK_OWNER="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[0]["nwo"].split("/")[0])' "$W17/adapters.json")"
export FORK_OWNER
fork_out="$(DRIFT_ADAPTERS="$W17/adapters.json" fork_run)"; fork_rc=$?
if [ "$fork_rc" -eq 2 ]; then ok "fork-behind: adapter fork drift exits 2"; else bad "fork-behind: adapter fork drift exit $fork_rc, expected 2"; fi
if grepq "$fork_out" "$FORK_OWNER/obsidian-skills@himmel-main: BEHIND.*behind=22 ahead=4"; then ok "fork-behind: adapter fork checked on its himmel branch"; else bad "fork-behind: adapter fork himmel branch not checked; $fork_out"; fi
if grepq "$fork_out" "$FORK_OWNER/disc@main: BEHIND"; then ok "fork-behind: forks of every adapter owner are discovered"; else bad "fork-behind: adapter owner forks not discovered"; fi
if grepq "$fork_out" "$FORK_OWNER/gone@main: ARCHIVED" && ! grepq "$fork_out" "$FORK_OWNER/gone@main: BEHIND"; then ok "fork-behind: archived fork reads ARCHIVED, not drift"; else bad "fork-behind: archived fork not reported ARCHIVED"; fi
if grepq "$fork_out" "$FORK_OWNER/firstparty"; then bad "fork-behind: first-party adapter repo checked as a fork"; else ok "fork-behind: first-party adapter repo skipped"; fi
unset FORK_OWNER
printf '{"entries":[]}' > "$W17/reg.json"
printf '{}' > "$W17/u.json"
fork_out="$(FORK_LIST_FAIL=1 fork_run)"; fork_rc=$?
if [ "$fork_rc" -eq 3 ] && grepq "$fork_out" 'fork inventory: .*UNCHECKED'; then ok "fork-behind: failed inventory alone is incomplete, not current"; else bad "fork-behind: failed inventory exit $fork_rc, expected 3"; fi
fork_out="$(FORK_LIST_FAIL=1 DRIFT_ADAPTERS="$W17/absent.json" fork_run)"; fork_rc=$?
if [ "$fork_rc" -eq 3 ] && grepq "$fork_out" 'adapter registry .*not found.*UNCHECKED'; then ok "fork-behind: a missing adapter registry is incomplete, not skipped"; else bad "fork-behind: missing adapter registry exit $fork_rc, expected 3 UNCHECKED; $fork_out"; fi
printf '{"entries":[],"model_wording":{"known_ids":[],"registries":["scripts/lanes/lanes.json"],"pages":[]}}' > "$W17/reg.json"
fork_out="$(FORK_LIST_FAIL=1 DRIFT_WORDING_ROOT="$ROOT" fork_run)"; fork_rc=$?
if [ "$fork_rc" -eq 2 ] && grepq "$fork_out" '^== model wording' && grepq "$fork_out" ': DRIFT .*new model id'; then ok "model wording: a full run reports a new id and exits 2"; else bad "model wording: full run exit $fork_rc, expected 2 with a finding; $fork_out"; fi
printf '{"entries":[],"model_wording":{"known_ids":[],"registries":["scripts/lanes/lanes.json","absent.json"],"pages":[]}}' > "$W17/reg.json"
fork_out="$(DRIFT_WORDING_ROOT="$ROOT" fork_run)"; fork_rc=$?
if [ "$fork_rc" -eq 2 ] && grepq "$fork_out" 'absent.json: .*UNCHECKED' && grepq "$fork_out" 'some checks were also INCOMPLETE'; then
  ok "model wording: drift and a missing list both reach the summary"
else
  bad "model wording: combined result exit $fork_rc, expected drift with an incomplete notice; $fork_out"
fi
FORK_OWNER="$(python3 - "$ROOT/.github/workflows/fork-drift.yml" "$ROOT/scripts/upstreams.json" "$ROOT/scripts/guardrails/himmel-adapters.json" "$W17" <<'PY'
import json, re, subprocess, sys
wf, reg, adapters, w = sys.argv[1:5]
expr = re.search(r"jq '([^']*)'\s*\\\s*\n\s*scripts/upstreams\.json", open(wf).read()).group(1)
ci = json.loads(subprocess.run(['jq', expr, reg], capture_output=True, text=True, check=True).stdout)
ci['entries'] = []
if (ci.pop('model_wording') or {}).get('pages'):
    open(w + '/ci-wording', 'w').close()
json.dump(ci, open(w + '/reg.json', 'w'))
rows = [r for r in json.load(open(adapters)) if r['nwo'].endswith('/core')]
json.dump(rows, open(w + '/ha-adapters.json', 'w'))
print(rows[0]['nwo'].split('/')[0])
PY
)"
export FORK_OWNER
if [ -f "$W17/ci-wording" ]; then ok "model wording: the nightly job hands its page list on"; else bad "model wording: the nightly job drops the block"; fi
fork_out="$(FORK_NAME=core DRIFT_ADAPTERS="$W17/ha-adapters.json" fork_run)"; fork_rc=$?
if grepq "$fork_out" "== fork branches" && ! grepq "$fork_out" -E 'fork (inventory|registry): .*UNCHECKED' && grepq "$fork_out" '/core: EXCLUDED (' && ! grepq "$fork_out" -E '/core@'; then ok "fork-behind: CI-rebuilt registry reads the Home Assistant fork as excluded, never compared"; else bad "fork-behind: a Home Assistant fork is compared or missing from the report (adapter row and discovery); $fork_out"; fi
unset FORK_OWNER

printf '{"plugins":[]}' > "$W17/m.json"
printf '{}' > "$W17/u.json"
one_fork() {
  printf '{"entries":[],"forks":[{"fork_repo":"yotamleo/current"%s}]}' "$1" > "$W17/reg.json"
  fork_run
}
cov="$(one_fork '')"
if grepq "$cov" 'yotamleo/fast: UNREGISTERED' && ! grepq "$cov" 'yotamleo/current: UNREGISTERED'; then ok "coverage: a public fork with no row is a finding"; else bad "coverage: unregistered fork not reported; $cov"; fi
cov="$(one_fork ',"upstream-pr":"upstream/current#31","hold-reason":"carries #31","hold-owner":"ann","hold-since":"2026-01-01"')"
if grepq "$cov" 'yotamleo/current@main: RETIRE .*upstream/current#31 is merged' && ! grepq "$cov" -E 'yotamleo/current@main: (HELD|CURRENT)'; then ok "coverage: a merged upstream pull request says retire, over its hold"; else bad "coverage: merged upstream PR not a finding; $cov"; fi
cov="$(one_fork ',"role":"upstream-contribution"')"
cov_open="$(OPEN_PR_REPO=upstream/current OPEN_PR_HEAD=yotamleo/current one_fork ',"upstream-pr":"upstream/current#32","role":"upstream-contribution"')"
if grepq "$cov_open" 'yotamleo/current@main: CURRENT' && ! grepq "$cov_open" -E 'yotamleo/current.*(RETIRE|ARCHIVE IT|HOLD)'; then ok "coverage: a used, current fork with an open pull request gives no finding"; else bad "coverage: a used fork was flagged; $cov_open"; fi
if grepq "$cov" 'yotamleo/current@main: ARCHIVE IT' && ! grepq "$cov" 'yotamleo/current@main: CURRENT'; then ok "coverage: an unused fork says archive it and leaves the behind list"; else bad "coverage: unused fork not reported; $cov"; fi
cov="$(OPEN_PR_REPO=upstream/current OPEN_PR_HEAD=yotamleo/sibling one_fork ',"role":"dormant"')"
if grepq "$cov" 'yotamleo/current@main: ARCHIVE IT'; then ok "coverage: a sibling fork's pull request is not a use"; else bad "coverage: sibling pull request counted as a use; $cov"; fi
cov="$(one_fork ',"upstream-pr":"upstream/current#32","role":"dormant"')"
if grepq "$cov" 'yotamleo/current@main: CURRENT' && ! grepq "$cov" 'ARCHIVE IT'; then ok "coverage: an open upstream pull request named by the row is a use"; else bad "coverage: open upstream-pr read as unused; $cov"; fi
cov="$(one_fork ',"upstream-pr":"upstream/current#33"')"
if grepq "$cov" 'RETIRE .*#33 is closed unmerged.*keep every pin'; then ok "coverage: a closed unmerged pull request keeps the pins"; else bad "coverage: closed pull request advice; $cov"; fi
cov="$(OPEN_PR_REPO=upstream/current OPEN_PR_HEAD=yotamleo/current one_fork ',"role":"dormant"')"
if grepq "$cov" 'yotamleo/current@main: CURRENT' && ! grepq "$cov" 'ARCHIVE IT'; then ok "coverage: a found open pull request is a use"; else bad "coverage: found pull request not counted; $cov"; fi
cov="$(one_fork ',"upstream-pr":"upstream/current#33"')"
if grepq "$cov" 'yotamleo/current@main: CURRENT'; then ok "coverage: a closed unmerged pull request keeps the branch compared"; else bad "coverage: branch check stopped; $cov"; fi
cov="$(SEARCH_FAIL=1 one_fork ',"role":"dormant"')"
if grepq "$cov" 'yotamleo/current@main: .*UNCHECKED' && ! grepq "$cov" 'ARCHIVE IT'; then ok "coverage: a failed pull request search never claims a fork unused"; else bad "coverage: failed search read as unused; $cov"; fi
cov="$(one_fork ',"hold-reason":"undated"')"
if grepq "$cov" 'yotamleo/current@main: HOLD INCOMPLETE (no hold-owner and no hold-since)'; then ok "coverage: a hold without owner and day is a finding"; else bad "coverage: undated hold passed; $cov"; fi
printf '{"entries":[],"forks":[{"fork_repo":"fast","owner":"personal"}]}' > "$W17/reg.json"
cov="$(fork_run)"
if grepq "$cov" 'yotamleo/carried: UNREGISTERED' && ! grepq "$cov" 'yotamleo/fast: UNREGISTERED'; then ok "coverage: a row for the personal account registers its fork"; else bad "coverage: personal-account row not read; $cov"; fi
printf '{"entries":[],"forks":[{"fork_repo":"yotamleo/current","hold-reason":"newer","hold-owner":"bob","hold-since":"2026-02-01"},{"fork_repo":"yotamleo/held","hold-reason":"older","hold-owner":"ann","hold-since":"2026-01-01"}]}' > "$W17/reg.json"
cov="$(fork_run)"
order="$(printf '%s\n' "$cov" | grep ': HELD (' | sed 's/^ *\([^@]*\)@.*/\1/' | tr '\n' ' ')"
if [ "$order" = "yotamleo/held yotamleo/current " ] && ! grepq "$cov" 'HOLD INCOMPLETE'; then ok "coverage: complete holds are listed oldest first"; else bad "coverage: held order '$order'; $cov"; fi

printf '{"entries":[],"forks":[{"fork_repo":"yotamleo/vanished"},{"fork_repo":"yotamleo/vanished-pin","branch":"himmel/pin"},{"fork_repo":"yotamleo/fast","branch":"himmel/pin"}]}' > "$W17/reg.json"
cov="$(fork_run)"; fork_rc=$?
if [ "$fork_rc" -eq 2 ] && [ "$(printf '%s\n' "$cov" | grep -cE 'yotamleo/vanished(-pin)?: GONE ')" -eq 2 ] && grepq "$cov" 'yotamleo/fast@himmel/pin: BEHIND' && grepq "$cov" 'yotamleo/current@main: CURRENT' && ! grepq "$cov" -E 'vanished.*UNCHECKED|fork registry: '; then ok "coverage: a fork that no longer exists is one line and the other forks are still checked"; else bad "coverage: a vanished fork stopped the check or went unreported (rc=$fork_rc); $cov"; fi

rm -rf "$W17"

W18="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-w18.XXXXXX")" || { bad "hold fixtures: mktemp -d failed"; exit 1; }; mkdir -p "$W18/bin" "$W18/state"
cat >"$W18/bin/gh" <<'GH'
#!/usr/bin/env bash
a="$*"
[ "$1" = auth ] && [ "$2" = status ] && exit 0
[ "$1 $2" = 'repo list' ] && { printf '[]\n'; exit 0; }
repo=$(printf '%s\n' "$a" | sed -n 's|.*repos/\([^/ ]*/[^/ ]*\)/.*|\1|p')
case "$a" in
  *"/compare/"*) printf '3\n'; exit 0 ;;
  *"/tags"*) grep -E "^${repo}=" "$GHSTATE/tags" 2>/dev/null | head -1 | cut -d= -f2- | tr ',' '\n'; exit 0 ;;
  *"commits/HEAD"*) grep -E "^${repo}=" "$GHSTATE/heads" 2>/dev/null | head -1 | cut -d= -f2; exit 0 ;;
esac
exit 0
GH
chmod +x "$W18/bin/gh"
H_OLD=aaaabbbbccccdddd000011112222333344445555
H_REV=1111222233334444555566667777888899990000
H_NEW=ffffeeeeddddcccc999988887777666655554444
H_OLD2=9999888877776666555544443333222211110000
printf 'o/pin-held=%s\no/pin-moved=%s\no/pin-free=%s\no/pin-shifted=%s\no/pin-eco=%s\no/ch-held=%s\no/ch-moved=%s\no/ch-free=%s\n' "$H_REV" "$H_NEW" "$H_REV" "$H_REV" "$H_REV" "$H_REV" "$H_NEW" "$H_REV" >"$W18/state/heads"
printf 'o/fork-held=v1.0.0,v2.0.0\no/fork-moved=v1.0.0,v3.0.0\no/fork-free=v1.0.0,v2.0.0\no/fork-waiting=v1.0.0,v2.0.0\no/fork-expired=v1.0.0,v2.0.0\no/fork-badtime=v1.0.0,v2.0.0\no/fork-farpast=v1.0.0,v2.0.0\no/fork-farfuture=v1.0.0,v2.0.0\n' >"$W18/state/tags"
cat >"$W18/m.json" <<JSON
{"plugins":[
 {"name":"pin-held","source":{"source":"url","url":"https://github.com/o/pin-held.git","sha":"$H_OLD"}},
 {"name":"pin-moved","source":{"source":"url","url":"https://github.com/o/pin-moved.git","sha":"$H_OLD"}},
 {"name":"pin-free","source":{"source":"url","url":"https://github.com/o/pin-free.git","sha":"$H_OLD"}},
 {"name":"pin-shifted","source":{"source":"url","url":"https://github.com/o/pin-shifted.git","sha":"$H_OLD2"}},
 {"name":"pin-eco","source":{"source":"url","url":"https://github.com/o/pin-eco.git","sha":"$H_OLD"}},
 {"name":"fork-held","source":{"source":"url","url":"https://github.com/me/fork-held.git","ref":"v1.0.0"}},
 {"name":"fork-moved","source":{"source":"url","url":"https://github.com/me/fork-moved.git","ref":"v1.0.0"}},
 {"name":"fork-free","source":{"source":"url","url":"https://github.com/me/fork-free.git","ref":"v1.0.0"}},
 {"name":"fork-waiting","source":{"source":"url","url":"https://github.com/me/fork-waiting.git","ref":"v1.0.0"}},
 {"name":"fork-expired","source":{"source":"url","url":"https://github.com/me/fork-expired.git","ref":"v1.0.0"}},
 {"name":"fork-badtime","source":{"source":"url","url":"https://github.com/me/fork-badtime.git","ref":"v1.0.0"}}
]}
JSON
cat >"$W18/u.json" <<'JSON'
{
 "fork-held":{"upstream_repo":"o/fork-held","track":"release","synced_base":"v1.0.0"},
 "fork-moved":{"upstream_repo":"o/fork-moved","track":"release","synced_base":"v1.0.0"},
 "fork-free":{"upstream_repo":"o/fork-free","track":"release","synced_base":"v1.0.0"},
 "fork-waiting":{"upstream_repo":"o/fork-waiting","track":"release","synced_base":"v1.0.0"},
 "fork-expired":{"upstream_repo":"o/fork-expired","track":"release","synced_base":"v1.0.0"},
 "fork-badtime":{"upstream_repo":"o/fork-badtime","track":"release","synced_base":"v1.0.0"}
}
JSON
cat >"$W18/reg.json" <<JSON
{"entries":[
 {"name":"ch-held","kind":"commit_head","mode":"pin","tracked_repo":"o/ch-held","pinned_commit":"$H_OLD","tier":"A"},
 {"name":"ch-moved","kind":"commit_head","mode":"pin","tracked_repo":"o/ch-moved","pinned_commit":"$H_OLD","tier":"A"},
 {"name":"ch-free","kind":"commit_head","mode":"pin","tracked_repo":"o/ch-free","pinned_commit":"$H_OLD","tier":"A"}
]}
JSON
cat >"$W18/holds.json" <<JSON
{"holds":[
 {"eco":"plugin","key":"pin-held","current":"$H_OLD","latest_reviewed":"$H_REV","reason":"fixture plain-pin hold"},
 {"eco":"plugin","key":"pin-moved","current":"$H_OLD","latest_reviewed":"$H_REV","reason":"fixture plain-pin hold"},
 {"eco":"plugin","key":"fork-held","current":"v1.0.0","latest_reviewed":"v2.0.0","reason":"fixture skill-fork hold"},
 {"eco":"plugin","key":"fork-moved","current":"v1.0.0","latest_reviewed":"v2.0.0","reason":"fixture skill-fork hold"},
 {"eco":"plugin","key":"pin-shifted","current":"$H_OLD","latest_reviewed":"$H_REV","reason":"fixture plain-pin hold, pin moved since"},
 {"eco":"upstream","key":"pin-eco","current":"$H_OLD","latest_reviewed":"$H_REV","reason":"fixture hold under the wrong eco"},
 {"eco":"plugin","key":"fork-waiting","current":"v1.0.0","latest_reviewed":"v2.0.0","eligible":"2026-12-01T00:00Z","reason":"fixture timed hold, not yet eligible"},
 {"eco":"plugin","key":"fork-expired","current":"v1.0.0","latest_reviewed":"v2.0.0","eligible":"2026-11-06T08:00Z","reason":"fixture timed hold, eligible time passed"},
 {"eco":"plugin","key":"fork-badtime","current":"v1.0.0","latest_reviewed":"v2.0.0","eligible":"","reason":"fixture hold whose eligible time is empty"},
 {"eco":"plugin","key":"fork-farpast","current":"v1.0.0","latest_reviewed":"v2.0.0","eligible":"2000-01-01T00:00Z","reason":"fixture timed hold, eligible long ago"},
 {"eco":"plugin","key":"fork-farfuture","current":"v1.0.0","latest_reviewed":"v2.0.0","eligible":"2999-01-01T00:00Z","reason":"fixture timed hold, eligible far ahead"},
 {"eco":"upstream","key":"ch-held","current":"$H_OLD","latest_reviewed":"$H_REV","reason":"fixture commit_head hold"},
 {"eco":"upstream","key":"ch-moved","current":"$H_OLD","latest_reviewed":"$H_REV","reason":"fixture commit_head hold"}
]}
JSON
out18="$(DRIFT_NOW=2026-11-06T12:00Z GHSTATE="$W18/state" PATH="$W18/bin:$PATH" DRIFT_PIN_HOLDS="$W18/holds.json" DRIFT_MJSON="$W18/m.json" DRIFT_UPSTREAMS="$W18/u.json" DRIFT_REGISTRY="$W18/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" 2>&1)"
for held in pin-held fork-held ch-held fork-waiting; do
  if grepq "$out18" "^  $held: HELD "; then ok "hold: $held with a matching pin-holds row (eligible time not reached) -> HELD, not BEHIND"; else bad "$held not HELD; $(grep "$held" <<< "$out18")"; fi
done
for behind in pin-moved pin-free pin-shifted pin-eco fork-moved fork-free fork-expired fork-badtime ch-moved ch-free; do
  if grepq "$out18" "^  $behind: BEHIND"; then ok "hold: $behind with no row or a non-matching row -> BEHIND"; else bad "$behind not BEHIND; $(grep "$behind" <<< "$out18")"; fi
done
printf '{"holds": [ not json' >"$W18/holds-bad.json"
out18b="$(DRIFT_NOW=2026-11-06T12:00Z GHSTATE="$W18/state" PATH="$W18/bin:$PATH" DRIFT_PIN_HOLDS="$W18/holds-bad.json" DRIFT_MJSON="$W18/m.json" DRIFT_UPSTREAMS="$W18/u.json" DRIFT_REGISTRY="$W18/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" 2>&1)"
for row in pin-held fork-held ch-held fork-waiting; do
  if grepq "$out18b" "^  $row: BEHIND" && ! grepq "$out18b" "^  $row: HELD"; then ok "hold: a corrupt holds file leaves $row BEHIND, never HELD"; else bad "$row not BEHIND under a corrupt holds file; $(grep "$row" <<< "$out18b")"; fi
done
cat >"$W18/m-clock.json" <<JSON
{"plugins":[
 {"name":"fork-farpast","source":{"source":"url","url":"https://github.com/me/fork-farpast.git","ref":"v1.0.0"}},
 {"name":"fork-farfuture","source":{"source":"url","url":"https://github.com/me/fork-farfuture.git","ref":"v1.0.0"}}
]}
JSON
cat >"$W18/u-clock.json" <<'JSON'
{
 "fork-farpast":{"upstream_repo":"o/fork-farpast","track":"release","synced_base":"v1.0.0"},
 "fork-farfuture":{"upstream_repo":"o/fork-farfuture","track":"release","synced_base":"v1.0.0"}
}
JSON
out18c="$(GHSTATE="$W18/state" PATH="$W18/bin:$PATH" DRIFT_PIN_HOLDS="$W18/holds.json" DRIFT_MJSON="$W18/m-clock.json" DRIFT_UPSTREAMS="$W18/u-clock.json" DRIFT_REGISTRY="$W18/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" 2>&1)"
if grepq "$out18c" "^  fork-farpast: BEHIND"; then ok "hold: with the real clock an eligible time long past -> BEHIND"; else bad "fork-farpast not BEHIND on the real clock; $(grep "fork-farpast" <<< "$out18c")"; fi
if grepq "$out18c" "^  fork-farfuture: HELD "; then ok "hold: with the real clock an eligible time far ahead -> HELD"; else bad "fork-farfuture not HELD on the real clock; $(grep "fork-farfuture" <<< "$out18c")"; fi
cat >"$W18/m.json" <<JSON
{"plugins":[
 {"name":"pin-held","source":{"source":"url","url":"https://github.com/o/pin-held.git","sha":"$H_OLD"}},
 {"name":"fork-held","source":{"source":"url","url":"https://github.com/me/fork-held.git","ref":"v1.0.0"}}
]}
JSON
cat >"$W18/reg.json" <<JSON
{"entries":[{"name":"ch-held","kind":"commit_head","mode":"pin","tracked_repo":"o/ch-held","pinned_commit":"$H_OLD","tier":"A"}]}
JSON
GHSTATE="$W18/state" PATH="$W18/bin:$PATH" DRIFT_PIN_HOLDS="$W18/holds.json" DRIFT_MJSON="$W18/m.json" DRIFT_UPSTREAMS="$W18/u.json" DRIFT_REGISTRY="$W18/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" >"$W18/held.txt" 2>&1; rc18=$?
if { [ "$rc18" -eq 0 ] || [ "$rc18" -eq 3 ]; } && ! grep -q 'DRIFT DETECTED' "$W18/held.txt"; then ok "hold: held rows alone raise no drift"; else bad "all-held run rc=$rc18 (expected 0 or 3, no drift); $(grep BEHIND "$W18/held.txt")"; fi
rm -rf "$W18"

W19="$(mktemp -d "${TMPDIR:-/tmp}/pdrift-w19.XXXXXX")" || { bad "read-token fixtures: mktemp -d failed"; exit 1; }; mkdir -p "$W19/bin" "$W19/root"
printf 'himmel_github_token_vm2=ghp_DRIFTREAD0123456789\n' >"$W19/root/.env"
cat >"$W19/bin/gh" <<'GH'
#!/usr/bin/env bash
a="$*"
[ "$1" = auth ] && [ "$2" = status ] && exit 0
if [ "$a" = "api -i user" ]; then printf '\n{"id":%s}\n' "$([ -n "${GH_TOKEN:-}" ] && echo 2 || echo 1)"; exit 0; fi
case "$1" in api) printf 'tok=%s argv=%s\n' "${GH_TOKEN:-main}" "$a" >>"$GH19LOG" ;; esac
case "$a" in
  *"commits/HEAD"*) printf 'ffffeeeeddddcccc999988887777666655554444\n'; exit 0 ;;
  *"/compare/"*) printf '3\n'; exit 0 ;;
esac
exit 0
GH
chmod +x "$W19/bin/gh"
cat >"$W19/m.json" <<'JSON'
{"plugins":[
 {"name":"pin-moved","source":{"source":"url","url":"https://github.com/o/pin-moved.git","sha":"aaaabbbbccccdddd000011112222333344445555"}}
]}
JSON
printf '{}' >"$W19/u.json"; printf '{"entries":[]}' >"$W19/reg.json"
: >"$W19/calls"
unset GH_TOKEN GITHUB_TOKEN
GH19LOG="$W19/calls" GH_READ_ENV_ROOT="$W19/root" PATH="$W19/bin:$PATH" DRIFT_MJSON="$W19/m.json" DRIFT_UPSTREAMS="$W19/u.json" DRIFT_REGISTRY="$W19/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" >"$W19/out.txt" 2>&1
api_n=$(grep -c '^tok=' "$W19/calls"); read_n=$(grep -c '^tok=ghp_DRIFTREAD0123456789 ' "$W19/calls")
if [ "$api_n" -gt 0 ] && [ "$api_n" -eq "$read_n" ]; then ok "read token: all $api_n sweep api calls carried the read token"; else bad "read token: $read_n of $api_n sweep api calls carried the read token; on main: $(grep -v '^tok=ghp_DRIFTREAD0123456789 ' "$W19/calls" | sort -u | head -5 | cut -c1-110 | tr '\n' '|')"; fi
rm -rf "$W19"

W20="$(mktemp -d -t pdrift-w20.XXXXXX)" || { bad "token-load fixtures: mktemp -d failed"; exit 1; }; mkdir -p "$W20/bin" "$W20/root"
printf 'himmel_github_token_vm2=ghp_DRIFTREAD0123456789\n' >"$W20/root/.env"
cat >"$W20/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
case "$*" in
  *"commits/HEAD"*) printf 'ffffeeeeddddcccc999988887777666655554444\n'; exit 0 ;;
  *"/compare/"*) printf '3\n'; exit 0 ;;
esac
exit 0
GH
printf '#!%s\nprintf "%%s\\n" uname >> "%s"\nexec %s "$@"\n' "$BASH" "$W20/starts" "$(command -v uname)" >"$W20/bin/uname"
chmod +x "$W20/bin/gh" "$W20/bin/uname"
pin_json() {
  local i sep=""; printf '{"plugins":['
  for i in $(seq 1 "$1"); do
    printf '%s{"name":"pin-%s","source":{"source":"url","url":"https://github.com/o/pin-%s.git","sha":"aaaabbbbccccdddd000011112222333344445555"}}' "$sep" "$i" "$i"; sep=","
  done
  printf ']}\n'
}
printf '{}' >"$W20/u.json"; printf '{"entries":[]}' >"$W20/reg.json"
drift20() {
  : >"$W20/starts"
  GH_READ_ENV_ROOT="$W20/root" PATH="$W20/bin:$PATH" DRIFT_MJSON="$1" DRIFT_UPSTREAMS="$W20/u.json" DRIFT_REGISTRY="$W20/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" >"$W20/out.txt" 2>&1
  grep -c '^uname$' "$W20/starts" || true
}
pin_json 1 >"$W20/m1.json"; pin_json 3 >"$W20/m3.json"
loads1="$(drift20 "$W20/m1.json")"
line1="$(grep '^  pin-' "$W20/out.txt")"
loads3="$(drift20 "$W20/m3.json")"
if [ "$loads1" -gt 0 ] && [ "$loads1" -eq "$loads3" ]; then ok "token loads: $loads1 for one pinned remote and $loads3 for three"; else bad "token loads grow with the reads or never fired: $loads1 for one pinned remote, $loads3 for three"; fi
if [ "$line1" = "  pin-1: BEHIND   (o/pin-1 upstream is 3 commit(s) ahead — pin aaaabbb -> ffffeee)" ]; then ok "token loads: the one-pin run reaches the same read path"; else bad "token loads: the one-pin report changed: $line1"; fi
W21="$(mktemp -d -t pdrift-w21.XXXXXX)" || { bad "--only fixtures: mktemp -d failed"; exit 1; }; mkdir -p "$W21/bin"
cat >"$W21/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "$1" = auth ] && [ "$2" = status ] && exit 0
printf '%s\n' "$*" >>"$GH21LOG"
case "$*" in *"/tags"*) printf 'v2.0.0\n' ;; esac
exit 0
GH
printf '#!/bin/sh\necho 1.0.0\n' >"$W21/bin/alpha"; printf '#!/bin/sh\necho 1.0.0\n' >"$W21/bin/beta"
chmod +x "$W21/bin/gh" "$W21/bin/alpha" "$W21/bin/beta"
printf '{"plugins":[{"name":"pin-x","source":{"source":"url","url":"https://github.com/o/pin-x.git","sha":"aaaabbbbccccdddd000011112222333344445555"}}]}\n' >"$W21/m.json"
printf '{}' >"$W21/u.json"
printf '{"entries":[{"name":"alpha","kind":"tag_release","mode":"probe","tracked_repo":"acme/alpha","version_command":"alpha","version_regex":"[0-9.]+"},{"name":"beta","kind":"tag_release","mode":"probe","tracked_repo":"acme/beta","version_command":"beta","version_regex":"[0-9.]+"}]}\n' >"$W21/reg.json"
drift21() {
  : >"$W21/calls"
  GH21LOG="$W21/calls" GH_READ_ENV_ROOT="$W21" PATH="$W21/bin:$PATH" DRIFT_MJSON="$W21/m.json" DRIFT_UPSTREAMS="$W21/u.json" DRIFT_REGISTRY="$W21/reg.json" DRIFT_KNOWN_MARKETPLACES=/dev/null bash "$SCRIPT" "$@" >"$W21/out.txt" 2>&1
}
drift21 --only beta; rc21=$?
if [ "$rc21" -eq 2 ] && grepq "$(cat "$W21/out.txt")" '^  beta: BEHIND' && ! grepq "$(cat "$W21/out.txt")" 'alpha\|pin-x'; then ok "--only: reports the named entry and nothing else"; else bad "--only: rc=$rc21 out: $(cat "$W21/out.txt")"; fi
if [ "$(cat "$W21/calls")" = "api repos/acme/beta/tags?per_page=100 --jq .[].name" ]; then ok "--only: one upstream read"; else bad "--only: upstream reads: $(tr '\n' '|' <"$W21/calls")"; fi
drift21 --only nosuch; rc21=$?
if [ "$rc21" -eq 3 ] && grepq "$(cat "$W21/out.txt")" 'nosuch: ? not in the upstream registry'; then ok "--only: an unknown name is INCOMPLETE, never current"; else bad "--only: unknown name rc=$rc21: $(cat "$W21/out.txt")"; fi
printf '{"mk":{"source":{"source":"github","repo":"acme/mk"},"installLocation":"%s"}}' "$W21" >"$W21/known.json"
GH21LOG="$W21/calls" GH_READ_ENV_ROOT="$W21" PATH="$W21/bin:$PATH" DRIFT_MJSON="$W21/m.json" DRIFT_UPSTREAMS="$W21/u.json" DRIFT_REGISTRY="$W21/reg.json" DRIFT_KNOWN_MARKETPLACES="$W21/known.json" bash "$SCRIPT" --only mkt:mk >"$W21/out.txt" 2>&1; rc21=$?
if [ "$rc21" -eq 3 ] && grepq "$(cat "$W21/out.txt")" 'mkt:mk: ? not in the upstream registry'; then ok "--only: a marketplace checkout is not a registry entry"; else bad "--only: marketplace name rc=$rc21: $(cat "$W21/out.txt")"; fi
drift21 --only; rc21=$?
if [ "$rc21" -eq 64 ]; then ok "--only: a missing name is a usage error"; else bad "--only: missing name rc=$rc21"; fi
printf '#!/bin/sh\nexit 1\n' >"$W21/bin/gh"
drift21 --only beta; rc21=$?
if [ "$rc21" -eq 3 ]; then ok "--only: without a signed-in gh it is INCOMPLETE, never current"; else bad "--only: signed-out gh rc=$rc21: $(cat "$W21/out.txt")"; fi
rm -rf "$W21"
pins20="$(grep '^  pin-' "$W20/out.txt")"
want20="  pin-1: BEHIND   (o/pin-1 upstream is 3 commit(s) ahead — pin aaaabbb -> ffffeee)
  pin-2: BEHIND   (o/pin-2 upstream is 3 commit(s) ahead — pin aaaabbb -> ffffeee)
  pin-3: BEHIND   (o/pin-3 upstream is 3 commit(s) ahead — pin aaaabbb -> ffffeee)"
if [ "$pins20" = "$want20" ] && grepq "$(cat "$W20/out.txt")" 'DRIFT DETECTED'; then ok "token loads: the report for the three pinned remotes is unchanged"; else bad "token loads: report changed: $pins20"; fi
rm -rf "$W20"

HP="$(. "$(dirname "$SCRIPT")/lib/himmel-tmp.sh" && himmel_tmp_mkdir pdrift-harness)" || { echo "himmel_tmp_mkdir failed" >&2; exit 1; }
mkdir -p "$HP/h"
printf '{"id":"cursor","plugins":{"superpowers":"native @ 7.0.2","pstack":{"mode":"per-skill","native":"0.15.48","himmel_copy":["statechart"]},"qmd":"himmel copy","graphify":"via .claude path","humanizer":"unavailable"}}\n' >"$HP/h/cursor.json"
printf '{"id":"codex","plugins":{"i-have-adhd":"native @ 1ecea199"}}\n' >"$HP/h/codex.json"
hp_run() { DRIFT_HARNESS_DIR="$HP/h" DRIFT_HARNESS_INSTALLED="$1" bash "$SCRIPT" --harness-plugins >"$HP/out.txt" 2>&1; }
printf '{"cursor":{"superpowers":"6.1.1","pstack":"0.15.48"},"codex":{"i-have-adhd":"1ecea1999aaa"}}\n' >"$HP/old.json"
hp_run "$HP/old.json"; hp_rc=$?
hp_out="$(cat "$HP/out.txt")"
if [ "$hp_rc" -eq 2 ] && grepq "$hp_out" 'cursor/superpowers: DRIFT'; then ok "harness plugins: cursor superpowers native @ 7.0.2 vs installed 6.1.1 -> DRIFT (exit 2)"; else bad "harness plugins: 6.1.1 not reported as drift (rc=$hp_rc): $hp_out"; fi
if grepq "$hp_out" 'cursor/superpowers: DRIFT.*7\.0\.2.*6\.1\.1'; then ok "harness plugins: the drift line names pin and installed version"; else bad "harness plugins: drift line missing versions: $hp_out"; fi
printf '{"cursor":{"superpowers":"7.0.2","pstack":"0.15.48"},"codex":{"i-have-adhd":"1ecea1999aaa"}}\n' >"$HP/new.json"
hp_run "$HP/new.json"; hp_rc=$?
hp_out="$(cat "$HP/out.txt")"
if [ "$hp_rc" -eq 0 ] && ! grepq "$hp_out" 'DRIFT'; then ok "harness plugins: installed 7.0.2 -> no drift (exit 0)"; else bad "harness plugins: 7.0.2 reported drift (rc=$hp_rc): $hp_out"; fi
if grepq "$hp_out" 'cursor/superpowers: CURRENT' && grepq "$hp_out" 'codex/i-have-adhd: CURRENT'; then ok "harness plugins: matching pins read CURRENT, a short SHA pin matches its long installed SHA"; else bad "harness plugins: CURRENT lines missing: $hp_out"; fi
printf '{"cursor":{"superpowers":"7.0.2","pstack":"0.15.40"},"codex":{"i-have-adhd":"1ecea1999aaa"}}\n' >"$HP/pstack.json"
hp_run "$HP/pstack.json"; hp_rc=$?
if [ "$hp_rc" -eq 2 ] && grepq "$(cat "$HP/out.txt")" 'cursor/pstack: DRIFT'; then ok "harness plugins: a per-skill pstack native pin is compared too"; else bad "harness plugins: per-skill pin drift missed (rc=$hp_rc)"; fi
printf '{"cursor":{"qmd":"0.0.1","graphify":"0.0.1","humanizer":"0.0.1"}}\n' >"$HP/copy.json"
hp_run "$HP/copy.json"; hp_rc=$?
if [ "$hp_rc" -eq 0 ] && ! grepq "$(cat "$HP/out.txt")" 'qmd: DRIFT\|graphify: DRIFT\|humanizer: DRIFT'; then ok "harness plugins: himmel copy, via .claude path and unavailable are never compared"; else bad "harness plugins: a non-native value was compared (rc=$hp_rc)"; fi
hp_run "$HP/absent.json"; hp_rc=$?
if [ "$hp_rc" -eq 0 ] && grepq "$(cat "$HP/out.txt")" 'UNCHECKED' && ! grepq "$(cat "$HP/out.txt")" 'DRIFT'; then ok "harness plugins: no installed-versions record -> UNCHECKED, never drift"; else bad "harness plugins: absent record not UNCHECKED (rc=$hp_rc)"; fi
printf '{"cursor":{"superpowers":"7.0.2"}}\n' >"$HP/part.json"
hp_run "$HP/part.json"; hp_rc=$?
if [ "$hp_rc" -eq 0 ] && grepq "$(cat "$HP/out.txt")" 'codex/i-have-adhd: UNCHECKED'; then ok "harness plugins: an item with no installed version is UNCHECKED, not drift"; else bad "harness plugins: partial record mishandled (rc=$hp_rc)"; fi
printf 'not json' >"$HP/h/grok.json"
hp_run "$HP/new.json"; hp_rc=$?
if [ "$hp_rc" -eq 3 ]; then ok "harness plugins: a malformed descriptor is INCOMPLETE (exit 3)"; else bad "harness plugins: malformed descriptor rc=$hp_rc"; fi
rm -f "$HP/h/grok.json"
printf '{"cursor":[]}\n' >"$HP/bad-entry.json"
hp_run "$HP/bad-entry.json"; hp_rc=$?
if [ "$hp_rc" -eq 3 ] && grepq "$(cat "$HP/out.txt")" 'cursor: installed-versions entry is not an object'; then ok "harness plugins: a malformed per-harness record is INCOMPLETE (exit 3)"; else bad "harness plugins: malformed record rc=$hp_rc"; fi
mkdir -p "$HP/br[1]"
cp "$HP/h/cursor.json" "$HP/br[1]/cursor.json"
DRIFT_HARNESS_DIR="$HP/br[1]" DRIFT_HARNESS_INSTALLED="$HP/old.json" bash "$SCRIPT" --harness-plugins >"$HP/out.txt" 2>&1; hp_rc=$?
if [ "$hp_rc" -eq 2 ] && grepq "$(cat "$HP/out.txt")" 'cursor/superpowers: DRIFT'; then ok "harness plugins: a descriptor directory with brackets in its name is read"; else bad "harness plugins: bracketed directory skipped (rc=$hp_rc)"; fi
DRIFT_HARNESS_INSTALLED="$HP/absent.json" bash "$SCRIPT" --harness-plugins >"$HP/out.txt" 2>&1; hp_rc=$?
if [ "$hp_rc" -eq 0 ] && grepq "$(cat "$HP/out.txt")" 'cursor/superpowers'; then ok "harness plugins: the shipped descriptors are read by default"; else bad "harness plugins: shipped descriptors not read (rc=$hp_rc)"; fi
printf '{"claude":{"ui-ux-pro-max":"2.13.0"},"codex":{"diagram-design":"d493a68c0000"}}\n' >"$HP/shipped.json"
DRIFT_HARNESS_INSTALLED="$HP/shipped.json" bash "$SCRIPT" --harness-plugins >"$HP/out.txt" 2>&1; hp_rc=$?
if [ "$hp_rc" -eq 2 ] && grepq "$(cat "$HP/out.txt")" 'claude/ui-ux-pro-max: DRIFT'; then ok "harness plugins: a shipped pin reports the audit's ui-ux-pro-max drift"; else bad "harness plugins: ui-ux-pro-max 2.13.0 not reported (rc=$hp_rc)"; fi
if grepq "$(cat "$HP/out.txt")" 'codex/diagram-design: CURRENT'; then ok "harness plugins: codex diagram-design is compared and CURRENT"; else bad "harness plugins: codex diagram-design not compared"; fi
rm -rf "$HP"

echo ""
if [ "$fails" -ne 0 ]; then echo "$fails check(s) failed."; exit 1; fi
echo "all checks passed."
