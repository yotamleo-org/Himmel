#!/usr/bin/env bash
# check-plugin-drift.sh — proactive upstream-drift report for every
# externally-sourced plugin himmel ships. One command answers "are all our
# forks + pinned plugins current with upstream?".
#
# Two plugin classes are checked, each against its TRUE upstream via `gh api`:
#   1. Pinned remotes — any plugin in marketplace.json whose source is a git
#      remote with a ref or sha: {github, repo, ref} or {url, url, ref|sha}
#      (the explicit HTTPS url form plannotator-effective-html uses). Two sub-cases:
#        a. Plain pin (no override): drift = the pinned `ref`/`sha` (a 40-hex SHA)
#           != the marketplace repo's default-branch HEAD.
#        b. Fork-with-upstream override (scripts/plugin-upstreams.json): the
#           marketplace `repo` is OUR fork, so a HEAD compare would only catch
#           fork-vs-pin drift, never the real signal. The override names the TRUE
#           upstream and `track:release` compares its latest VERSION TAG (highest
#           semver, not the GitHub Releases API which omits tag-only/prereleases)
#           against our recorded `synced_base`. Drift = upstream tagged a newer
#           version than the one our fork is merged to.
#           This sub-case also makes tag-name refs (e.g. v1.9.2-himmel.1) work —
#           we never compare a tag name to a SHA.
#      Sidecar entries with standalone:true also track reviewed
#      adoption targets for dormant external installs absent from our marketplace:
#      ref vs HEAD for track:head, synced_base vs tags for track:release. These
#      are target pins, not a claim that a station's installed cache was updated.
#   2. Vendored forks — any marketplace/plugins/<p>/UPSTREAM_PIN that carries the
#      generic fields `upstream_repo` / `upstream_path` / `upstream_sha256`. Drift
#      = the recorded sha256 != the sha256 of that upstream file fetched now.
#      (telegram-himmel.)
#   3. Carried upstreams — the rest of the fleet that the two
#      classes above don't reach. A data-driven registry
#      (scripts/upstreams.json, DRIFT_REGISTRY-overridable) enumerates each with a
#      detection `kind`:
#        a. commit_head — compare a local commit to the tracked repo's default
#           HEAD. mode `pin` takes the commit from `pinned_commit` (full or short
#           SHA; short is resolved via gh) — for a vendored copy pinned by SHA,
#           not tracked as a git checkout of upstream (claude-hud). mode
#           `checkout` takes it from a local git checkout at `checkout_path`
#           (env-expanded cross-platform) — for editable/installed checkouts.
#           Drift = the tracked repo advanced past our commit.
#        b. tag_release — compare a local version to the tracked repo's latest
#           STABLE version tag (highest semver via sort -V, prereleases excluded —
#           same discipline as the fork override in 1b). mode `base`
#           takes the version from `synced_base` (carried forks); mode
#           `probe` runs `version_command` and extracts the version via
#           `version_regex` — for installed binaries/CLIs (rtk).
#           Optional `latest_source:
#           release` reads the maintainer's latest-non-prerelease via the Releases
#           API instead of the highest semver tag — for upstreams whose tags are
#           NON-MONOTONIC (a stale higher-semver tag would otherwise be a phantom
#           "latest"; a months-old higher number beside the current line).
#           `tag_prefix` (with latest_source: release) strips a tag stream's prefix
#           from the release tag before comparing — bun tags `bun-v1.4.4`, so the
#           entry keeps a bare synced_base and a bare BEHIND version.
#      Installed marketplaces (openai-codex,
#      claude-video, claude-plugins-official, …) are NOT listed in the registry:
#      they are discovered dynamically from ~/.claude/plugins/known_marketplaces.json
#      (DRIFT_KNOWN_MARKETPLACES-overridable) so the guard auto-covers any future
#      marketplace install, each checked as commit_head/checkout vs its source repo.
#      `tier` (A=proactive / B=reactive, from the audit) is printed in
#      the verdict so a reader can tell expected churn (Tier B usually reads BEHIND
#      by design) from a genuinely stale pin. An absent checkout / uninstalled
#      tool / unreachable upstream is UNCHECKED, never drift.
#
# Fork-delta audit is split by storage shape. A registry entry carrying a
# `fork` block is mechanically rebased + classified by
# scripts/upstreams/resync-fork.sh on the nightly /fork-resync cadence — qmd
# carries one again (launcher signal forwarding until
# tobi/qmd#1030 lands). An
# ADDITIVE result is expected for a well-behaved fork; a NON-ADDITIVE result is
# a regression worth investigating unless the entry's own note says the delta
# modifies upstream files (qmd's does), and the unattended cadence stops after
# reporting, never pushes.
# Vendored single-file forks (telegram-himmel) still
# require a manual file-level delta judgment when their UPSTREAM_PIN changes.
#
# Exit codes (a cadence keys its alert on these; --only <name>: 64 without a name, 3 unknown name or no usable gh):
#   0  every plugin verified CURRENT, OR gh is absent/unauthenticated (fail-open
#      for CI / fresh clones — nothing was claimed, the run was skipped).
#   2  DRIFT — a plugin is behind/changed upstream, a model id is new, or a model guide page changed.
#   3  INCOMPLETE — gh is present but one or more checks could not complete
#      (network blip, rate-limit, python3 missing, a guide page not fetched). We never report "all current"
#      when a check silently failed — that would be a dangerous false-negative.
#
# Lean-invoke: run `bash scripts/check-plugin-drift.sh` on demand, or arm it on a
# cadence. The full drift sweep above is NOT a pre-commit hook (a network
# round-trip per commit is too costly) — but `--manifest-only` IS
# pre-commit-wired: a purely local, no-network check that every
# marketplace/plugins/<p>/.claude-plugin/plugin.json carries a non-empty
# "version" field. The marketplace's local "directory" source has
# autoUpdate:true, so a manifest with no version falls back to the checkout's
# HEAD sha — and main moves dozens of commits a day, so nearly every session
# start prints a spurious "Plugin updated" notice for that plugin.
set -uo pipefail

case "${1:-}" in
  ""|--bump-required|--manifest-only|--only|--harness-plugins|--model-wording) ;;
  *) echo "check-plugin-drift: unknown option $1; use none, or one of --only <name>, --bump-required, --manifest-only, --harness-plugins, --model-wording" >&2; exit 64 ;;
esac

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MJSON="${DRIFT_MJSON:-$ROOT/marketplace/.claude-plugin/marketplace.json}"
UPSTREAMS="${DRIFT_UPSTREAMS:-$ROOT/scripts/plugin-upstreams.json}"
PLUGINS_DIR="${DRIFT_PLUGINS_DIR:-$ROOT/marketplace/plugins}"
if [ "${1:-}" = "--bump-required" ] && [ "${2:-}" = "--staged" ] && [ -z "${3:-}" ] \
    && ! git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 \
    && [ -n "$(git -c core.quotePath=false diff --cached --no-renames --name-only)" ] \
    && _staged_plugins=$(git -c core.quotePath=false diff --cached --no-renames --name-only -- marketplace/plugins marketplace/.claude-plugin/marketplace.json scripts/check-plugin-drift.sh) \
    && [ -z "$_staged_plugins" ]; then
  echo "check-plugin-drift --bump-required: no plugin files changed"
  exit 0
fi
# shellcheck source=lib/vm-mode.sh
. "$ROOT/scripts/lib/vm-mode.sh"
if [ -f "$ROOT/scripts/lib/gh-read.sh" ]; then
  # shellcheck source=lib/gh-read.sh
  . "$ROOT/scripts/lib/gh-read.sh"
  export GH_READ_QUIET=1 DRIFT_GH_READ="$ROOT/scripts/lib/gh-read.sh"
  gh_read_init
else
  gh_read() { gh "$@"; }
fi
vm_mode_load
VM_PROOF_RELEASE="$(vm_proof_route)"
case $? in
  0) VM_PROOF_RELEASE="vm-proof via $VM_PROOF_RELEASE" ;;
  1) VM_PROOF_RELEASE="vm-proof: vm.mode=none, no VM can prove it; needs an operator ack plus a rollback point, never auto-released" ;;
  *) VM_PROOF_RELEASE="vm-proof: vm.mode config error (${VM_MODE_NOTE:-scripts/lib/vm-mode.sh did not load}), held until fixed; fix ~/.himmel/config.json (docs/setup/vm-mode.md)" ;;
esac

check_manifest_versions() {
  if ! command -v python3 >/dev/null 2>&1; then
    echo "check-plugin-drift --manifest-only: python3 not available — cannot verify plugin manifest versions." >&2
    return 1
  fi
  python3 -I - "$PLUGINS_DIR" <<'PY'
import glob, json, os, sys

plugins_dir = sys.argv[1]
manifests = sorted(glob.glob(os.path.join(plugins_dir, "*", ".claude-plugin", "plugin.json")))
if not manifests:
    print(f'ERR check-plugin-drift --manifest-only: no plugin manifests found under {plugins_dir}', file=sys.stderr)
    sys.exit(1)

bad = []
for path in manifests:
    try:
        with open(path) as f:
            manifest = json.load(f)
    except (OSError, ValueError) as e:
        bad.append(f"{path} (unreadable/unparsable: {e})")
        continue
    if not isinstance(manifest, dict):
        bad.append(f"{path} (not a JSON object)")
        continue
    version = manifest.get("version")
    if not isinstance(version, str) or not version.strip():
        bad.append(path)

if bad:
    print('ERR check-plugin-drift --manifest-only: plugin manifest(s) missing a "version" field:', file=sys.stderr)
    for b in bad:
        print(f"  {b}", file=sys.stderr)
    print('    autoUpdate:true + no version falls back to the checkout HEAD sha, triggering a', file=sys.stderr)
    print('    spurious "Plugin updated" notice on nearly every session start.', file=sys.stderr)
    sys.exit(1)

print("check-plugin-drift --manifest-only: every marketplace plugin manifest carries a version field")
PY
}

if [ "${1:-}" = "--manifest-only" ]; then
  check_manifest_versions
  exit $?
fi

ONLY=""
if [ "${1:-}" = "--only" ]; then
  ONLY="${2:-}"
  if [ -z "$ONLY" ]; then
    echo "check-plugin-drift --only: needs the name of a scripts/upstreams.json entry" >&2
    exit 64
  fi
fi

check_harness_plugins() {
  if ! command -v python3 >/dev/null 2>&1; then
    echo "  ? python3 not available — harness plugin pins UNCHECKED."
    return 3
  fi
  python3 -I - "${DRIFT_HARNESS_DIR:-$ROOT/scripts/harnesses}" "${DRIFT_HARNESS_INSTALLED:-${HOME:-/nonexistent}/.himmel/harness-plugin-versions.json}" <<'PY'
import glob, json, os, re, sys

desc_dir, installed_path = sys.argv[1], sys.argv[2]
drift = incomplete = False
installed = {}
if os.path.isfile(installed_path):
    try:
        with open(installed_path) as fh:
            installed = json.load(fh)
        if not isinstance(installed, dict):
            raise ValueError('not an object')
    except (OSError, ValueError):
        print(f'  ? {installed_path}: installed-versions record unreadable — UNCHECKED')
        installed, incomplete = {}, True
else:
    print(f'  (no installed-versions record at {installed_path}; every native pin reads UNCHECKED)')

def norm(v):
    v = str(v).strip()
    return v[1:] if v[:1] in ('v', 'V') and v[1:2].isdigit() else v

def same(pin, got):
    pin, got = norm(pin), norm(got)
    if pin == got:
        return True
    hexish = re.compile(r'[0-9a-f]{7,}')
    shorter, longer = sorted((pin, got), key=len)
    return bool(hexish.fullmatch(pin) and hexish.fullmatch(got) and longer.startswith(shorter))

files = sorted(f for f in glob.glob(os.path.join(glob.escape(desc_dir), '*.json')) if os.path.basename(f) != 'harness.schema.json')
if not files:
    print(f'  (no harness descriptors under {desc_dir}; nothing to compare)')
for path in files:
    name = os.path.basename(path)[:-5]
    try:
        with open(path) as fh:
            doc = json.load(fh)
        plugins = doc['plugins']
        if not isinstance(plugins, dict):
            raise ValueError('plugins is not an object')
    except (OSError, ValueError, KeyError, TypeError):
        print(f'  ? {name}: descriptor unreadable or has no plugins map — UNCHECKED')
        incomplete = True
        continue
    got_all = installed.get(name, {})
    if not isinstance(got_all, dict):
        print(f'  ? {name}: installed-versions entry is not an object — UNCHECKED')
        got_all, incomplete = {}, True
    for item, value in plugins.items():
        if isinstance(value, dict) and value.get('mode') == 'per-skill':
            pin = value.get('native')
        elif isinstance(value, str) and value.startswith('native @ '):
            pin = value[len('native @ '):]
        else:
            continue
        if not isinstance(pin, str) or not pin.strip():
            print(f'  ? {name}/{item}: native pin is empty — UNCHECKED')
            incomplete = True
            continue
        got = got_all.get(item)
        if not isinstance(got, str) or not got.strip():
            print(f'  - {name}/{item}: UNCHECKED (pin {pin}; no installed version recorded)')
        elif same(pin, got):
            print(f'  - {name}/{item}: CURRENT   (native @ {pin})')
        else:
            print(f'  - {name}/{item}: DRIFT     (descriptor pins native @ {pin}, installed {got})')
            drift = True
sys.exit(2 if drift else 3 if incomplete else 0)
PY
}

if [ "${1:-}" = "--harness-plugins" ]; then
  check_harness_plugins
  exit $?
fi

check_model_wording() {
  if ! command -v python3 >/dev/null 2>&1; then
    echo "  ? python3 not available — model wording UNCHECKED."
    return 3
  fi
  python3 -I - "${DRIFT_REGISTRY:-$ROOT/scripts/upstreams.json}" "${DRIFT_WORDING_ROOT:-$ROOT}" <<'PY'
import concurrent.futures, hashlib, json, os, re, subprocess, sys, tempfile

reg_path, root = sys.argv[1], sys.argv[2]
ID = re.compile(r'claude-(?:(haiku|sonnet|opus|fable)(?:-\d+)+|(?:\d+-)+(haiku|sonnet|opus|fable)(?:-\d+)?)(?:-latest)?'
                r'|(gpt)-\d+[a-z]*(?:\.\d+)?(?:-[a-z0-9]+)*|(gemini)-[a-z0-9.-]+')

try:
    conf = None
    if os.path.getsize(reg_path):
        with open(reg_path, encoding='utf-8') as fh:
            conf = json.load(fh).get('model_wording')
    if conf is None:
        print('  model-wording: not configured in this registry')
        sys.exit(0)
    known, registries, pages = set(conf['known_ids']), conf['registries'], conf['pages']
    if not isinstance(pages, list) or not all(
        isinstance(page, dict) and isinstance(page.get('url'), str) and page['url'].startswith('https://')
        and isinstance(page.get('families'), list) and all(isinstance(f, str) for f in page['families'])
        for page in pages
    ):
        raise ValueError('invalid guide entry')
    with open(os.path.join(root, 'scripts/models/wording-sites.json'), encoding='utf-8') as fh:
        sites = [(s['id'], s['file'], s['families']) for s in json.load(fh)['sites']]
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    print('  model-wording: ? registry or wording inventory unreadable — UNCHECKED')
    sys.exit(3)

def model_values(registry):
    for lane in registry.get('lanes', []):
        if 'profileDefaultModel' in lane:
            yield lane['profileDefaultModel']
        for model in lane.get('models', []):
            yield model['id']
    for critic in registry.get('panel', []) + registry.get('standby', []) + [registry.get('claude_floor', {})]:
        if 'model' in critic:
            yield critic['model']
    yield from registry.get('family_defaults', {}).values()

def model_id(text):
    name = re.sub(r'\[1m\]$', '', text.strip().rsplit('/', 1)[-1])
    if name.startswith('claude-'):
        name = name.replace('.', '-')
    found = ID.fullmatch(name)
    if not found:
        return None
    return name, next(family for family in found.groups() if family)

def listing(families):
    rows = [(i, f) for i, f, fams in sites if set(fams) & set(families)]
    return len(rows), ''.join(f'\n      - {i} {f}' for i, f in rows)

drift = incomplete = False
new = {}
for rel in registries:
    try:
        with open(os.path.join(root, rel), encoding='utf-8') as fh:
            if rel.endswith('.tsv'):
                words = [l.split('\t')[0] for l in fh if l.strip() and not l.startswith('#')]
            else:
                words = list(model_values(json.load(fh)))
                if not all(isinstance(word, str) for word in words):
                    raise ValueError('invalid model id')
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        print(f'  {rel}: ? model list unreadable — UNCHECKED')
        incomplete = True
        continue
    for word in words:
        found = model_id(word)
        if found and found[0] not in known:
            new.setdefault(found, set()).add(rel)
for (name, family), where in sorted(new.items()):
    count, rows = listing([family])
    print(f'  {name}: DRIFT    (new model id in {", ".join(sorted(where))}; family {family}; {count} wording sites to re-check, '
          f'then add the id to model_wording.known_ids in scripts/upstreams.json){rows}')
    drift = True

def fetch(url):
    with tempfile.TemporaryDirectory() as tmp:
        body_path = os.path.join(tmp, 'page')
        try:
            res = subprocess.run(['curl', '-q', '-fsS', '--proto', '=https', '--max-time', '30', '-o', body_path,
                                  '-w', '%{content_type} %{http_code}', url], capture_output=True, text=True, timeout=45)
        except (OSError, subprocess.SubprocessError):
            return False, None
        status = res.stdout.rsplit(' ', 1)[-1]
        if status in ('301', '308', '404', '410'):
            return True, b''
        if res.returncode or status.startswith('3'):
            return False, None
        media_type = res.stdout.rsplit(' ', 1)[0].split(';', 1)[0].strip().lower()
        if media_type not in ('text/markdown', 'text/plain'):
            return True, b''
        try:
            with open(body_path, 'rb') as fh:
                return False, fh.read()
        except OSError:
            return False, None

with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
    fetched = list(pool.map(lambda page: fetch(page.get('url', '')), pages))

unchanged = 0
for page, (gone, body) in zip(pages, fetched):
    name, url = page.get('name', '?'), page.get('url', '')
    if gone:
        count, rows = listing(page.get('families', []))
        print(f'  {name}: DRIFT    (page gone or moved: {url}; find its new address, re-check {count} wording sites, '
              f'then set this page\'s url and sha256 in scripts/upstreams.json){rows}')
        drift = True
        continue
    if body is None or not page.get('sha256'):
        print(f'  {name}: ? page not fetched ({url}) — UNCHECKED')
        incomplete = True
        continue
    got = hashlib.sha256(body).hexdigest()
    if got == page['sha256']:
        unchanged += 1
        continue
    count, rows = listing(page.get('families', []))
    print(f'  {name}: DRIFT    (page changed: {url}; {count} wording sites to re-check, then set this page\'s '
          f'sha256 to {got} in scripts/upstreams.json){rows}')
    drift = True

if not drift and not incomplete:
    print(f'  model-wording: CURRENT  (no new model id; {unchanged} pages unchanged)')
sys.exit(2 if drift else 3 if incomplete else 0)
PY
}

if [ "${1:-}" = "--model-wording" ]; then
  check_model_wording
  exit $?
fi

manifest_version() {
  git show "$1" 2>/dev/null | python3 -I -c 'import json,sys
try:
    print(json.load(sys.stdin).get("version",""))
except Exception:
    print("")' 2>/dev/null
  [ "${PIPESTATUS[1]}" -eq 0 ]
}

manifest_rest() {
  git show "$1" 2>/dev/null | python3 -I -c 'import json,sys
try:
    d=json.load(sys.stdin)
    d.pop("version",None)
    print(json.dumps(d,sort_keys=True))
except Exception:
    print("!")' 2>/dev/null
  [ "${PIPESTATUS[1]}" -eq 0 ]
}

manifest_unread() {
  echo "ERR check-plugin-drift --bump-required: python3 failed while it read $1" >&2
}

version_above() {
  python3 -I -c 'import sys
def key(v):
    return [int(p) if p.isdigit() else p for p in v.replace("-", ".").split(".")]
sys.exit(0 if key(sys.argv[2]) > key(sys.argv[1]) else 1)' "$1" "$2" 2>/dev/null
}

equal_raised() {
  local mb="$1" tip="$2" manifest="$3" old="$4" new="$5" shas sha v cuts
  git cat-file -e "$mb:$manifest" 2>/dev/null || return 1
  [ -n "$old" ] && [ "$new" = "$6" ] && version_above "$old" "$new" || return 1
  shas="$(git rev-list --first-parent "$mb..$tip" -- "$manifest")" || return 1
  while IFS= read -r sha; do
    [ -n "$sha" ] || continue
    v="$(manifest_version "$sha:$manifest")" || return 3
    [ "$v" = "$old" ] || [ "$v" = "$new" ] || return 1
  done <<<"$shas"
  cuts="$(git rev-list --first-parent "$mb..$tip" -- VERSION)" || return 1
  [ -z "$cuts" ] || return 2
}

check_bump_required() {
  local base_ref="${1:-}" old_ref="HEAD"
  if ! git rev-parse --show-toplevel >/dev/null 2>&1; then
    echo "ERR check-plugin-drift --bump-required: not inside a git repository" >&2
    return 1
  fi
  local rel="marketplace/plugins"
  local changed release
  local diff_rc rel_rc
  local vref=""
  if [ -n "$base_ref" ]; then
    if ! git rev-parse --verify --quiet "$base_ref" >/dev/null 2>&1; then
      echo "ERR check-plugin-drift --bump-required: cannot resolve base ref '$base_ref'" >&2
      return 1
    fi
    if ! old_ref="$(git merge-base "$base_ref" HEAD 2>/dev/null)" || [ -z "$old_ref" ]; then
      echo "ERR check-plugin-drift --bump-required: no merge-base between '$base_ref' and HEAD" >&2
      return 1
    fi
    changed="$(git -c core.quotePath=false diff --no-renames --name-only --diff-filter=ACMRD "${base_ref}...HEAD" -- "$rel")"; diff_rc=$?
    release="$(git diff --no-renames --name-only "${base_ref}...HEAD" -- VERSION)"; rel_rc=$?
  else
    if git rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
      local dref
      for dref in refs/remotes/origin/main refs/heads/main refs/remotes/origin/master refs/heads/master; do
        if git rev-parse -q --verify "$dref" >/dev/null 2>&1 && git merge-base --is-ancestor MERGE_HEAD "$dref" 2>/dev/null; then
          old_ref="MERGE_HEAD"
          break
        fi
      done
    fi
    changed="$(git -c core.quotePath=false diff --cached --no-renames --name-only --diff-filter=ACMRD "$old_ref" -- "$rel")"; diff_rc=$?
    release="$(git diff --cached --no-renames --name-only "$old_ref" -- VERSION)"; rel_rc=$?
    vref="$old_ref"
    if [ "$old_ref" = "HEAD" ]; then
      local dref mbase
      for dref in refs/remotes/origin/main refs/heads/main refs/remotes/origin/master refs/heads/master; do
        if git rev-parse -q --verify "$dref" >/dev/null 2>&1 && mbase="$(git merge-base "$dref" HEAD 2>/dev/null)" && [ -n "$mbase" ]; then
          vref="$mbase"
          break
        fi
      done
    fi
  fi
  [ -n "$vref" ] || vref="$old_ref"
  if [ "$diff_rc" -ne 0 ] || [ "$rel_rc" -ne 0 ]; then
    echo "ERR check-plugin-drift --bump-required: git diff failed (rc=$diff_rc/$rel_rc) — cannot determine changed plugin files" >&2
    return 1
  fi
  case $'\n'"$changed" in
    *$'\n"'*)
      echo "ERR check-plugin-drift --bump-required: a changed path under $rel/ is quoted by git and cannot be attributed to a plugin — rename it" >&2
      return 1
      ;;
  esac
  if [ -z "$changed" ]; then
    echo "check-plugin-drift --bump-required: no plugin files changed"
    return 0
  fi
  if ! python3 -I -c 'import json' >/dev/null 2>&1; then
    echo "ERR check-plugin-drift --bump-required: python3 does not start — cannot read the plugin manifests" >&2
    return 1
  fi

  local names
  names="$(printf '%s\n' "$changed" | sed -n "s#^${rel}/\\([^/]*\\)/.*#\\1#p" | sort -u)"

  local bad=0 name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    local manifest="$rel/$name/.claude-plugin/plugin.json"
    local remaining mjson listed new_spec
    if [ -n "$base_ref" ]; then
      remaining="$(git ls-tree -r --name-only HEAD -- "$rel/$name")"
      mjson="$(git show "HEAD:marketplace/.claude-plugin/marketplace.json" 2>/dev/null)"
      new_spec="HEAD:$manifest"
    else
      remaining="$(git ls-files -- "$rel/$name")"
      mjson="$(git show ":marketplace/.claude-plugin/marketplace.json" 2>/dev/null)"
      new_spec=":$manifest"
    fi
    listed="$(printf '%s' "$mjson" | python3 -I -c 'import json,sys
n=sys.argv[1]
try:
    ps=json.load(sys.stdin)["plugins"]
    print("1" if any(p.get("name")==n or str(p.get("source","")).rstrip("/").endswith("/"+n) for p in ps) else "0")
except Exception:
    print("1")' "$name" 2>/dev/null)" || { manifest_unread "marketplace.json"; return 1; }
    if [ -z "$remaining" ] && [ "$listed" = "0" ]; then
      echo "check-plugin-drift --bump-required: $name removed — no version needed"
      continue
    fi
    local old_ver new_ver tip_ver
    if [ -z "$release" ]; then
      local cmp_ref="$old_ref" cchanged="$changed"
      if [ -z "$base_ref" ] && [ "$vref" != "$old_ref" ]; then
        cmp_ref="$vref"
        cchanged="$(git -c core.quotePath=false diff --cached --no-renames --name-only --diff-filter=ACMRD "$vref" -- "$rel/$name")" || cchanged="$changed"
      fi
      if ! git cat-file -e "$cmp_ref:$manifest" 2>/dev/null \
         && { [ -z "$base_ref" ] || ! git cat-file -e "$base_ref:$manifest" 2>/dev/null; }; then
        continue
      fi
      local substantive=0 f
      while IFS= read -r f; do
        case "$f" in
          "$rel/$name/"*) [ "$f" = "$manifest" ] || substantive=1 ;;
        esac
      done <<<"$cchanged"
      if [ "$substantive" -eq 0 ] && grep -qxF -e "$manifest" <<<"$cchanged"; then
        local old_rest new_rest
        old_rest="$(manifest_rest "$cmp_ref:$manifest")" || { manifest_unread "$manifest"; return 1; }
        new_rest="$(manifest_rest "$new_spec")" || { manifest_unread "$manifest"; return 1; }
        [ "$old_rest" = "$new_rest" ] || substantive=1
      fi
      old_ver="$(manifest_version "$cmp_ref:$manifest")" || { manifest_unread "$manifest"; return 1; }
      new_ver="$(manifest_version "$new_spec")" || { manifest_unread "$manifest"; return 1; }
      if [ "$substantive" -eq 0 ]; then
        if [ "$old_ver" != "$new_ver" ]; then
          echo "ERR check-plugin-drift --bump-required: $name's plugin.json version went ${old_ver:-<none>} -> ${new_ver:-<none>} but no other file of $name changed — a bump needs a change to the plugin; leave the version as it is" >&2
          bad=1
        fi
        continue
      fi
      local tip_ref="$vref"
      if [ -n "$base_ref" ] && git cat-file -e "$base_ref:$manifest" 2>/dev/null; then
        tip_ref="$base_ref"
      fi
      if ! git cat-file -e "$tip_ref:$manifest" 2>/dev/null; then
        continue
      fi
      tip_ver="$(manifest_version "$tip_ref:$manifest")" || { manifest_unread "$manifest"; return 1; }
      if [ -z "$new_ver" ] || ! version_above "$tip_ver" "$new_ver"; then
        local equal_rc=1 cut_why=""
        if [ -n "$base_ref" ]; then
          equal_raised "$old_ref" "$base_ref" "$manifest" "$old_ver" "$new_ver" "$tip_ver"; equal_rc=$?
        fi
        [ "$equal_rc" -ne 3 ] || { manifest_unread "$manifest"; return 1; }
        if [ "$equal_rc" -eq 0 ]; then
          echo "check-plugin-drift --bump-required: $name $new_ver equals the base tip, raised from $old_ver at the merge-base: accepted"
          continue
        fi
        [ "$equal_rc" -ne 2 ] || cut_why=" — a release cut since the merge-base may have set it"
        echo "ERR check-plugin-drift --bump-required: $name changed but its plugin.json version ${new_ver:-<none>} is not above ${tip_ver:-<none>} on the base — bump the version in marketplace/plugins/$name/.claude-plugin/plugin.json (patch at least) so himmel-update refreshes it$cut_why" >&2
        bad=1
      fi
      continue
    fi
    local tip_ref="$old_ref"
    if [ -n "$base_ref" ] && git cat-file -e "$base_ref:$manifest" 2>/dev/null; then
      tip_ref="$base_ref"
    fi
    if ! git cat-file -e "$tip_ref:$manifest" 2>/dev/null; then
      continue
    fi
    tip_ver="$(manifest_version "$tip_ref:$manifest")" || { manifest_unread "$manifest"; return 1; }
    new_ver="$(manifest_version "$new_spec")" || { manifest_unread "$manifest"; return 1; }
    if [ -z "$new_ver" ] || ! python3 -I -c 'import sys
def key(v):
    return [int(p) if p.isdigit() else p for p in v.replace("-", ".").split(".")]
sys.exit(0 if key(sys.argv[2]) > key(sys.argv[1]) else 1)' "$tip_ver" "$new_ver" 2>/dev/null; then
      echo "ERR check-plugin-drift --bump-required: release cut: $name's plugin.json version ${new_ver:-<none>} is not above ${tip_ver:-<none>} on the base, so two contents would ship under one version — raise it" >&2
      bad=1
    fi
  done <<< "$names"

  if [ "$bad" -ne 0 ]; then
    return 1
  fi
  if [ -n "$release" ]; then
    echo "check-plugin-drift --bump-required: release cut: every changed plugin version is above the base"
  else
    echo "check-plugin-drift --bump-required: every changed plugin carries a version bump above the base"
  fi
  return 0
}

if [ "${1:-}" = "--bump-required" ]; then
  _base="${2:-}"; [ "$_base" = "--staged" ] && _base="${3:-}"
  check_bump_required "$_base"
  exit $?
fi

highest_version() {
  python3 -I -c '
import re, sys

def numprefix(s):
    m = re.match(r"\d+", s)
    return int(m.group()) if m else 0

def key(v):
    v = v.strip().lstrip("vV")
    parts = (v.split(".") + ["0", "0", "0"])[:3]
    return tuple(numprefix(p) for p in parts)

lines = [l.strip() for l in sys.stdin if l.strip()]
if lines:
    print(max(lines, key=key))
'
}

pin_hold_reason() {
  python3 -I -c 'import datetime as d,json,os,sys
p,e,k,c,l,vm,now=sys.argv[1:8]
hs=json.load(open(p)).get("holds",[]) if p and os.path.exists(p) else []
n=lambda v:str(v).lstrip("vV")
t=lambda s:d.datetime.strptime(s,"%Y-%m-%dT%H:%MZ")
h=next((h for h in hs if h.get("eco")==e and h.get("key")==k and n(h.get("current",""))==n(c) and n(h.get("latest_reviewed",""))==n(l)),None)
if h is not None and "eligible" in h and t(h["eligible"])<=(t(now) if now else d.datetime.now(d.timezone.utc).replace(tzinfo=None)):h=None
r=h and h.get("release")
print("" if h is None else (h.get("reason") or "-")+("" if not r else "; release: "+(vm if r=="vm-proof" else "%s (unrecognised condition, stays HELD)"%r)),end="")' \
    "${DRIFT_PIN_HOLDS-$ROOT/scripts/upstreams/pin-holds.json}" "$@" "$VM_PROOF_RELEASE" "${DRIFT_NOW-}" 2>/dev/null
}

if ! command -v gh >/dev/null 2>&1 || ! gh auth status >/dev/null 2>&1; then
  echo "drift-check: gh CLI not available/authenticated — skipping (fail-open)."
  [ -z "$ONLY" ] || exit 3
  exit 0
fi

drift=0
incomplete=0

[ -n "$ONLY" ] || echo "== pinned remotes (SHA-pin vs HEAD; fork → true-upstream release) =="
if [ -n "$ONLY" ]; then
  :
elif ! command -v python3 >/dev/null 2>&1; then
  echo "  ? python3 not available — cannot parse marketplace.json; pinned-remote class UNCHECKED."
  incomplete=1
else
  IFS= read -r -d '' _pins_py <<'PY' || true
import json, os, sys
m = json.load(open(sys.argv[1]))
ups = {}
if os.path.exists(sys.argv[2]):
    ups = json.load(open(sys.argv[2]))   # malformed -> raises -> class UNCHECKED
def repo_of(s):
    # github source carries owner/repo directly; the explicit-https url source
    # (plannotator-effective-html) encodes it in the url. repo is only used
    # for the plain-pin HEAD compare + message text — fork overrides ignore it.
    if s.get("source") == "github":
        return s.get("repo", "")
    u = s.get("url", "")
    if "github.com/" in u:
        r = u.split("github.com/", 1)[1].rstrip("/")
        return r[:-4] if r.endswith(".git") else r
    return ""
for p in m.get("plugins", []):
    s = p.get("source")
    # git-subdir: claude-plugins-official's own shape for a plugin
    # living in a repo subdirectory; it carries the same url + ref|sha.
    if isinstance(s, dict) and s.get("source") in ("github", "url", "git-subdir") and (s.get("ref") or s.get("sha")):
        o = ups.get(p["name"]) or {}
        ref = s.get("ref") or s.get("sha")
        print("|".join([p["name"], repo_of(s), ref,
                        o.get("upstream_repo", ""), o.get("track", ""), o.get("synced_base", ""),
                        o.get("tag_prefix", "")]))
# Dormant installs live in other marketplaces, not ours. Track
# their reviewed adoption targets without changing any install or live setting.
market_names = {p["name"] for p in m.get("plugins", [])}
for name, o in ups.items():
    if not isinstance(o, dict) or o.get("standalone") is not True:
        continue
    if name in market_names:
        raise ValueError(f"standalone upstream duplicates marketplace entry: {name}")
    repo, ref, track = o.get("upstream_repo", ""), o.get("ref", ""), o.get("track", "")
    if not repo or not ref or track not in ("release", "head"):
        raise ValueError(f"invalid standalone upstream: {name}")
    release = track == "release"
    print("|".join([name, repo, ref, repo if release else "",
                    "release" if release else "", o.get("synced_base", "") if release else "",
                    o.get("tag_prefix", "")]))
PY
  pins_out="$(python3 -I -c "$_pins_py" "$MJSON" "$UPSTREAMS" 2>/dev/null | tr -d '\r')"; pins_rc=$?
  if [ "$pins_rc" -ne 0 ]; then
    echo "  ? marketplace.json / plugin-upstreams.json parse failed (python3 error) — pinned-remote class UNCHECKED."
    incomplete=1
  else
    while IFS='|' read -r name repo ref up_repo up_track up_base up_prefix; do
      [ -n "$name" ] || continue
      if [ -n "$up_repo" ]; then
        if [ "$up_track" != "release" ]; then
          echo "  $name: ? upstream override has unknown track='$up_track' — UNCHECKED"
          incomplete=1
          continue
        fi
        if [ -z "$up_base" ]; then
          echo "  $name: ? upstream override missing synced_base — UNCHECKED (fix scripts/plugin-upstreams.json)"
          incomplete=1
          continue
        fi
        tags_raw="$(gh_read api "repos/$up_repo/tags?per_page=100" --jq '.[].name' 2>/dev/null)"; api_rc=$?
        if [ "$api_rc" -ne 0 ] || [ -z "$tags_raw" ]; then
          echo "  $name: ? true upstream unreachable ($up_repo tags) — UNCHECKED"
          incomplete=1
          continue
        fi
        if [ -n "$up_prefix" ]; then
          latest="$(printf '%s\n' "$tags_raw" | awk -v p="$up_prefix" 'index($0, p) == 1 { print substr($0, length(p) + 1) }' | grep -E '^[0-9]+\.[0-9]+(\.[0-9]+)?$' | highest_version)"
          [ -z "$latest" ] || latest="$up_prefix$latest"
        else
          latest="$(printf '%s\n' "$tags_raw" | grep -E '^v?[0-9]+\.[0-9]+(\.[0-9]+)?$' | highest_version)"
        fi
        if [ -z "$latest" ]; then
          echo "  $name: ? no stable version tags found on $up_repo — UNCHECKED"
          incomplete=1
          continue
        fi
        if [ "$latest" = "$up_base" ]; then
          echo "  $name: CURRENT  (fork tracks $up_repo @ $up_base; pin $ref)"
        else
          hold_reason="$(pin_hold_reason plugin "$name" "$up_base" "$latest")"
          if [ -n "$hold_reason" ]; then
            echo "  $name: HELD     ($up_repo latest tag $latest reviewed and held back: $hold_reason)"
          else
            echo "  $name: BEHIND   ($up_repo latest tag $latest; fork synced to $up_base — re-sync fork, bump synced_base + fork tag, then bump marketplace ref)"
            drift=1
          fi
        fi
        continue
      fi
      if ! grep -qE '^[0-9a-f]{40}$' <<< "$ref"; then
        echo "  $name: ? non-SHA ref '$ref' with no upstream override — UNCHECKED (declare it in scripts/plugin-upstreams.json)"
        incomplete=1
        continue
      fi
      head="$(gh_read api "repos/$repo/commits/HEAD" --jq '.sha' 2>/dev/null)"; api_rc=$?
      if [ "$api_rc" -ne 0 ] || ! grep -qE '^[0-9a-f]{40}$' <<< "$head"; then
        echo "  $name: ? upstream unreachable ($repo) — UNCHECKED"
        incomplete=1
        continue
      fi
      if [ "$ref" = "$head" ]; then
        echo "  $name: CURRENT  ($repo @ ${ref:0:7})"
      else
        hold_reason="$(pin_hold_reason plugin "$name" "$ref" "$head")"
        if [ -n "$hold_reason" ]; then
          echo "  $name: HELD     ($repo @ ${head:0:7} reviewed and held back: $hold_reason)"
        else
          delta="$(gh_read api "repos/$repo/compare/$ref...$head" --jq '.ahead_by' 2>/dev/null)"
          echo "  $name: BEHIND   ($repo upstream is ${delta:-?} commit(s) ahead — pin ${ref:0:7} -> ${head:0:7})"
          drift=1
        fi
      fi
    done <<< "$pins_out"
  fi
fi

[ -n "$ONLY" ] || printf '\n%s\n' "== vendored forks (UPSTREAM_PIN sha vs upstream file now) =="
for pin in "$ROOT"/marketplace/plugins/*/UPSTREAM_PIN; do
  [ -z "$ONLY" ] || break
  [ -f "$pin" ] || continue
  plug="$(basename "$(dirname "$pin")")"
  urepo="$(sed -n 's/^upstream_repo=//p' "$pin" | head -1)"
  upath="$(sed -n 's/^upstream_path=//p' "$pin" | head -1)"
  usha="$(sed -n 's/^upstream_sha256=//p' "$pin" | head -1)"
  if [ -z "$urepo" ] || [ -z "$upath" ] || [ -z "$usha" ]; then
    echo "  $plug: ? UPSTREAM_PIN lacks upstream_repo/upstream_path/upstream_sha256 -- UNCHECKED"
    incomplete=1
    continue
  fi
  content="$(gh_read api "repos/$urepo/contents/$upath" --jq '.content' 2>/dev/null)"; api_rc=$?
  if [ "$api_rc" -ne 0 ] || [ -z "$content" ]; then
    echo "  $plug: ? upstream file unreachable or not a plain file ($urepo:$upath) — UNCHECKED"
    incomplete=1
    continue
  fi
  tmp="$(mktemp)"
  printf '%s' "$content" | base64 -d >"$tmp" 2>/dev/null
  dec_rc=${PIPESTATUS[1]:-1}
  if [ "$dec_rc" -ne 0 ] || [ ! -s "$tmp" ]; then
    rm -f "$tmp"
    echo "  $plug: ? upstream content could not be base64-decoded ($urepo:$upath) — UNCHECKED"
    incomplete=1
    continue
  fi
  if command -v sha256sum >/dev/null 2>&1; then
    hash_out="$(sha256sum "$tmp" 2>/dev/null)"; hash_rc=$?
  elif command -v shasum >/dev/null 2>&1; then
    hash_out="$(shasum -a 256 "$tmp" 2>/dev/null)"; hash_rc=$?
  else
    hash_out=""; hash_rc=127
  fi
  rm -f "$tmp"
  got="$(printf '%s\n' "$hash_out" | awk '{print $1}')"
  if [ "$hash_rc" -ne 0 ] || [ -z "$got" ]; then
    echo "  $plug: ? could not compute sha256 (sha256sum/shasum unavailable or failed) ($urepo:$upath) -- UNCHECKED"
    incomplete=1
    continue
  fi
  if [ "$got" = "$usha" ]; then
    echo "  $plug: CURRENT  (upstream $upath unchanged)"
  else
    echo "  $plug: DRIFT    (upstream $urepo:$upath changed — pinned ${usha:0:12}.. vs now ${got:0:12}..)"
    echo "           re-sync the fork + update UPSTREAM_PIN (see the plugin's README)."
    drift=1
  fi
done

echo ""
echo "== carried upstreams =="
REGISTRY="${DRIFT_REGISTRY:-$ROOT/scripts/upstreams.json}"
KNOWN_MKTS="${DRIFT_KNOWN_MARKETPLACES:-$HOME/.claude/plugins/known_marketplaces.json}"
if ! command -v python3 >/dev/null 2>&1; then
  echo "  ? python3 not available — cannot parse the upstream registry / known marketplaces; carried-upstreams class UNCHECKED."
  incomplete=1
else
  IFS= read -r -d '' _reg_py <<'PY' || true
import json, os, re, sys
reg_path, mkt_path, only = sys.argv[1], sys.argv[2], sys.argv[3]

def expand(p):
    # Expands $VAR, ${VAR} and ${VAR:-default}.
    # The default itself may reference another var ($HOME/x); a bare
    # $VAR inside it isn't matched by the outer regex in one pass, so the
    # substitution runs twice — the second pass expands any $VAR the first
    # pass's default text introduced.
    if not p:
        return p
    pattern = r'\$\{([A-Za-z_][A-Za-z0-9_]*)(?::-([^}]*))?\}|\$([A-Za-z_][A-Za-z0-9_]*)'
    def rep(m):
        if m.group(1) is not None:
            val = os.environ.get(m.group(1))
            return val if val else (m.group(2) if m.group(2) is not None else '')
        return os.environ.get(m.group(3), '')
    p = re.sub(pattern, rep, p)
    p = re.sub(pattern, rep, p)
    return os.path.expanduser(p)

def line(name, kind, repo, mode, v1, v2, tier, extra='', prefix=''):
    if only and name != only:
        return
    # \x1f (ASCII unit separator), not '|': version_regex (v2, probe mode) can
    # legitimately contain '|' for regex alternation, which would misalign a
    # pipe-delimited record. `extra` (8th field) carries the tag_release
    # `latest_source` ('release' -> read the maintainer's latest-non-prerelease
    # via the Releases API instead of the highest semver tag, for upstreams
    # whose tags are non-monotonic); empty for every other record.
    print('\x1f'.join([name, kind, repo, mode, v1 or '', v2 or '', tier or '', extra or '', prefix or '']))

if os.path.exists(reg_path) and os.path.getsize(reg_path) > 0:
    d = json.load(open(reg_path))   # malformed -> raises -> class UNCHECKED
    for e in d.get('entries', []):
        kind = e.get('kind', '')
        mode = e.get('mode', '')
        repo = e.get('tracked_repo', '')
        tier = e.get('tier', '')
        if kind == 'commit_head' and mode == 'pin':
            paths = e.get('paths') or []
            line(e['name'], 'commit_head', repo, 'pin', e.get('pinned_commit', ''), json.dumps(paths) if paths else '', tier, str(len(paths)))
        elif kind == 'commit_head' and mode == 'checkout':
            line(e['name'], 'commit_head', repo, 'checkout', expand(e.get('checkout_path', '')), '', tier)
        elif kind == 'tag_release' and mode == 'base':
            line(e['name'], 'tag_release', repo, 'base', e.get('synced_base', ''), '', tier, e.get('latest_source', ''), e.get('tag_prefix', ''))
        elif kind == 'tag_release' and mode == 'probe':
            line(e['name'], 'tag_release', repo, 'probe', e.get('version_command', ''), e.get('version_regex', ''), tier, e.get('latest_source', ''))
        else:
            # Unrecognized kind/mode: pass it through verbatim so the bash
            # dispatch reports the REAL kind/mode (e.g. a known kind with a bad
            # mode reads as "commit_head mode '<mode>' unknown", not a generic
            # "unknown kind"). Empty kind -> 'unknown' for a stable message.
            line(e.get('name', '?'), kind or 'unknown', repo, mode, '', '', tier)

if not only and os.path.exists(mkt_path) and os.path.getsize(mkt_path) > 0:
    km = json.load(open(mkt_path))   # malformed -> raises -> class UNCHECKED
    for mname, info in km.items():
        src = info.get('source', {}) or {}
        if src.get('source') == 'github' and src.get('repo'):
            tier = 'mkt-auto' if info.get('autoUpdate') else 'mkt-manual'
            loc = info.get('installLocation', '')
            if not loc:
                # Older/foreign known_marketplaces.json shape without
                # installLocation: an empty path would otherwise flow into the
                # checkout-missing branch below and print as "checkout not
                # present on this machine ()" — reads like a real absent
                # checkout instead of a shape gap. Flag it explicitly instead.
                line('mkt:' + mname, 'commit_head', src['repo'], 'no-install-location', '', '', tier)
            else:
                line('mkt:' + mname, 'commit_head', src['repo'], 'checkout',
                     expand(loc), '', tier)
PY
  reg_out="$(python3 -I -c "$_reg_py" "$REGISTRY" "$KNOWN_MKTS" "$ONLY" 2>/dev/null | tr -d '\r')"; reg_rc=$?
  if [ "$reg_rc" -ne 0 ]; then
    echo "  ? upstreams.json / known_marketplaces.json parse failed (python3 error) — carried-upstreams class UNCHECKED."
    incomplete=1
  else
    while IFS=$'\x1f' read -r name kind repo mode v1 v2 tier latest_src tag_pfx; do
      [ -n "$name" ] || continue
      tier_note=""
      if [ -n "$tier" ]; then tier_note="  [$tier]"; fi
      case "$kind" in
        commit_head)
          if [ "$mode" = "pin" ]; then
            local_ref="$v1"
            if [ -z "$local_ref" ]; then
              echo "  $name: ? entry missing pinned_commit — UNCHECKED (fix scripts/upstreams.json)"
              incomplete=1; continue
            fi
          elif [ "$mode" = "checkout" ]; then
            path="$v1"
            if [ -z "$path" ] || [ ! -d "$path" ]; then
              echo "  $name: ? checkout not present on this machine ($path) — UNCHECKED"
              incomplete=1; continue
            fi
            if ! git -C "$path" rev-parse --git-dir >/dev/null 2>&1; then
              if [ -f "$path/.gcs-sha" ]; then
                local_ref="$(tr -d '[:space:]' < "$path/.gcs-sha")"
              else
                echo "  $name: ? checkout is not a git repo ($path) — UNCHECKED"
                incomplete=1; continue
              fi
            else
              local_ref="$(git -C "$path" rev-parse HEAD 2>/dev/null)"
            fi
            if [ -z "$local_ref" ]; then
              echo "  $name: ? could not read HEAD of checkout ($path) — UNCHECKED"
              incomplete=1; continue
            fi
          elif [ "$mode" = "no-install-location" ]; then
            echo "  $name: ? marketplace entry lacks installLocation (older/foreign metadata shape) — UNCHECKED${tier_note}"
            incomplete=1; continue
          else
            echo "  $name: ? commit_head mode '$mode' unknown — UNCHECKED (fix scripts/upstreams.json)"
            incomplete=1; continue
          fi
          if grep -qE '^[0-9a-f]{40}$' <<< "$local_ref"; then
            local_sha="$local_ref"
          else
            local_sha="$(gh_read api "repos/$repo/commits/$local_ref" --jq '.sha' 2>/dev/null)"; api_rc=$?
            if [ "$api_rc" -ne 0 ] || ! grep -qE '^[0-9a-f]{40}$' <<< "$local_sha"; then
              echo "  $name: ? cannot resolve local ref '$local_ref' on $repo — UNCHECKED"
              incomplete=1; continue
            fi
          fi
          if [ "$mode" = "pin" ] && [ -n "$v2" ]; then
            tree_q="if .truncated then error(\"truncated\") else .tree[] | select(.path | IN(${v2}[])) | \"\(.path) \(.sha)\" end"
            ours="$(gh_read api "repos/$repo/git/trees/$local_sha?recursive=1" --jq "$tree_q" 2>/dev/null)"; ours_rc=$?
            theirs="$(gh_read api "repos/$repo/git/trees/HEAD?recursive=1" --jq "$tree_q" 2>/dev/null)"; api_rc=$?
            if [ "$ours_rc" -ne 0 ] || [ "$api_rc" -ne 0 ]; then
              echo "  $name: ? the file list of $repo cannot be read — UNCHECKED"
              incomplete=1; continue
            fi
            if [ "$(grep -cE ' [0-9a-f]{40}$' <<< "$ours")" -ne "$latest_src" ]; then
              echo "  $name: ? a listed path does not exist in $repo at ${local_sha:0:7} — UNCHECKED (fix scripts/upstreams.json)"
              incomplete=1; continue
            fi
            changed="$(grep -vxFf <(printf '%s\n' "$theirs") <<< "$ours" | sed 's/ [0-9a-f]*$//' | paste -sd' ' -)"
            state="$(git hash-object --stdin <<< "$theirs")"
            if [ -z "$changed" ]; then
              echo "  $name: CURRENT  ($repo @ ${local_sha:0:7}, $latest_src carried path(s) unchanged)${tier_note}"
              continue
            fi
            hold_reason="$(pin_hold_reason upstream "$name" "$local_sha" "$state")"
            if [ -n "$hold_reason" ]; then
              echo "  $name: HELD     ($repo, state $state reviewed and held back: $hold_reason)${tier_note}"
            else
              echo "  $name: BEHIND   ($repo changed what we carry since ${local_sha:0:7}: $changed; state $state)${tier_note}"
              drift=1
            fi
            continue
          fi
          head="$(gh_read api "repos/$repo/commits/HEAD" --jq '.sha' 2>/dev/null)"; api_rc=$?
          if [ "$api_rc" -ne 0 ] || ! grep -qE '^[0-9a-f]{40}$' <<< "$head"; then
            echo "  $name: ? upstream unreachable ($repo) — UNCHECKED"
            incomplete=1; continue
          fi
          if [ "$local_sha" = "$head" ]; then
            echo "  $name: CURRENT  ($repo @ ${local_sha:0:7})${tier_note}"
          else
            hold_reason="$(pin_hold_reason upstream "$name" "$local_sha" "$head")"
            if [ -n "$hold_reason" ]; then
              echo "  $name: HELD     ($repo @ ${head:0:7} reviewed and held back: $hold_reason)${tier_note}"
            else
              delta="$(gh_read api "repos/$repo/compare/$local_sha...$head" --jq '.ahead_by' 2>/dev/null)"
              echo "  $name: BEHIND   ($repo upstream is ${delta:-?} commit(s) ahead — ${local_sha:0:7} -> ${head:0:7})${tier_note}"
              drift=1
            fi
          fi
          ;;
        tag_release)
          if [ "$mode" = "base" ]; then
            local_ver="$v1"
            if [ -z "$local_ver" ]; then
              echo "  $name: ? entry missing synced_base — UNCHECKED (fix scripts/upstreams.json)"
              incomplete=1; continue
            fi
          elif [ "$mode" = "probe" ]; then
            cmd_str="$v1"; rx="$v2"
            if [ -z "$cmd_str" ] || [ -z "$rx" ]; then
              echo "  $name: ? probe entry missing version_command/version_regex — UNCHECKED (fix scripts/upstreams.json)"
              incomplete=1; continue
            fi
            read -r -a cmd_arr <<< "$cmd_str"
            if ! command -v "${cmd_arr[0]}" >/dev/null 2>&1; then
              echo "  $name: ? tool '${cmd_arr[0]}' not installed — UNCHECKED${tier_note}"
              incomplete=1; continue
            fi
            if command -v timeout >/dev/null 2>&1; then
              probe_out="$(timeout 10 "${cmd_arr[@]}" 2>&1)"; probe_rc=$?
              if [ "$probe_rc" -eq 124 ] || [ "$probe_rc" -eq 137 ]; then
                echo "  $name: ? probe timed out (10s) — UNCHECKED${tier_note}"
                incomplete=1; continue
              fi
            else
              echo "  $name: note — 'timeout' unavailable, using bash-native watchdog fallback (10s budget)${tier_note}"
              probe_tmp="$(mktemp)"
              if command -v setsid >/dev/null 2>&1; then
                setsid "${cmd_arr[@]}" >"$probe_tmp" 2>&1 &
                probe_pid=$!
                probe_grouped=1
              else
                "${cmd_arr[@]}" >"$probe_tmp" 2>&1 &
                probe_pid=$!
                probe_grouped=0
              fi
              (
                sleep 10
                if [ "$probe_grouped" -eq 1 ]; then
                  kill -9 -- -"$probe_pid" 2>/dev/null
                else
                  kill -9 "$probe_pid" 2>/dev/null
                  if command -v ps >/dev/null 2>&1; then
                    ps -ef 2>/dev/null | awk -v ppid="$probe_pid" '$3==ppid{print $2}' \
                      | while IFS= read -r cpid; do kill -9 "$cpid" 2>/dev/null; done
                  fi
                fi
              ) &
              watchdog_pid=$!
              wait "$probe_pid" 2>/dev/null
              probe_status=$?
              kill "$watchdog_pid" 2>/dev/null
              wait "$watchdog_pid" 2>/dev/null
              if [ "$probe_status" -ge 128 ]; then
                rm -f "$probe_tmp"
                echo "  $name: ? probe timed out (10s watchdog) — UNCHECKED${tier_note}"
                incomplete=1; continue
              fi
              probe_out="$(cat "$probe_tmp" 2>/dev/null)"
              rm -f "$probe_tmp"
            fi
            local_ver="$(printf '%s' "$probe_out" | grep -oE "$rx" | head -1)"
            if [ -z "$local_ver" ]; then
              echo "  $name: ? could not parse version from '${cmd_arr[0]}' output — UNCHECKED${tier_note}"
              incomplete=1; continue
            fi
          else
            echo "  $name: ? tag_release mode '$mode' unknown — UNCHECKED (fix scripts/upstreams.json)"
            incomplete=1; continue
          fi
          if [ "$latest_src" = "release" ]; then
            latest="$(gh_read api "repos/$repo/releases/latest" --jq '.tag_name' 2>/dev/null)"; api_rc=$?
            [ -z "$tag_pfx" ] || latest="${latest#"$tag_pfx"}"
            if [ "$api_rc" -ne 0 ] || ! grep -qE '^v?[0-9]+\.[0-9]+(\.[0-9]+)?$' <<< "$latest"; then
              echo "  $name: ? no parseable latest release on $repo (latest_source=release) — UNCHECKED"
              incomplete=1; continue
            fi
          elif [ -n "$latest_src" ]; then
            echo "  $name: ? unknown latest_source '$latest_src' — UNCHECKED (use 'release' or omit; fix scripts/upstreams.json)"
            incomplete=1; continue
          else
            tags_raw="$(gh_read api "repos/$repo/tags?per_page=100" --jq '.[].name' 2>/dev/null)"; api_rc=$?
            if [ "$api_rc" -ne 0 ] || [ -z "$tags_raw" ]; then
              echo "  $name: ? true upstream unreachable ($repo tags) — UNCHECKED"
              incomplete=1; continue
            fi
            latest="$(printf '%s\n' "$tags_raw" | grep -E '^v?[0-9]+\.[0-9]+(\.[0-9]+)?$' | highest_version)"
            if [ -z "$latest" ]; then
              echo "  $name: ? no stable version tags found on $repo — UNCHECKED"
              incomplete=1; continue
            fi
          fi
          norm_local="${local_ver#v}"
          norm_latest="${latest#v}"
          if [ "$norm_local" = "$norm_latest" ]; then
            echo "  $name: CURRENT  (installed $norm_local = $repo latest tag)${tier_note}"
          else
            hi="$(printf '%s\n%s\n' "$norm_local" "$norm_latest" | highest_version)"
            if [ "$hi" = "$norm_local" ]; then
              echo "  $name: CURRENT  (installed $norm_local >= $repo latest stable $norm_latest)${tier_note}"
            else
              hold_reason="$(pin_hold_reason upstream "$name" "$norm_local" "$norm_latest")"
              if [ -n "$hold_reason" ]; then
                echo "  $name: HELD     (latest $latest reviewed and held back: $hold_reason)${tier_note}"
              else
                echo "  $name: BEHIND   ($repo latest tag $latest; installed $local_ver — upgrade)${tier_note}"
                drift=1
              fi
            fi
          fi
          ;;
        *)
          echo "  $name: ? unknown kind '$kind' (mode '$mode') — UNCHECKED (fix scripts/upstreams.json)"
          incomplete=1
          ;;
      esac
    done <<< "$reg_out"
    if [ -n "$ONLY" ] && [ -z "$reg_out" ]; then
      echo "  $ONLY: ? not in the upstream registry — UNCHECKED"
      incomplete=1
    fi
  fi
fi

if [ -n "$ONLY" ]; then
  [ "$drift" -eq 0 ] || exit 2
  [ "$incomplete" -eq 0 ] || exit 3
  exit 0
fi

echo ""
echo "== fork branches (upstream default-branch comparison) =="
if ! command -v python3 >/dev/null 2>&1; then
  echo "  ? python3 not available — fork-behind class UNCHECKED."
  incomplete=1
else
  python3 -I - "$REGISTRY" "$UPSTREAMS" "${DRIFT_ADAPTERS:-$ROOT/scripts/guardrails/himmel-adapters.json}" "$MJSON" "${DRIFT_NOW-}" <<'PY'
import datetime, json, os, re, shlex, subprocess, sys
from urllib.parse import quote

status = 0
metadata = {}
excluded = {}
gone = set()
registered = set()
facts = {}
open_prs = None
hold_meta = {}
expiry = {}
today = (datetime.datetime.strptime(sys.argv[5], '%Y-%m-%dT%H:%MZ') if sys.argv[5]
         else datetime.datetime.now(datetime.timezone.utc)).date()

def gh(*args):
    prefix = ['bash', os.environ['DRIFT_GH_READ']] if os.environ.get('DRIFT_GH_READ') else ['gh']
    result = subprocess.run([*prefix, *args], check=True, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, timeout=60)
    return json.loads(result.stdout)

def repo_name(value):
    value = value.rstrip('/')
    if value.startswith('https://github.com/'):
        value = value[len('https://github.com/'):]
    if value.endswith('.git'):
        value = value[:-4]
    if not re.fullmatch(r'[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+', value):
        raise ValueError('invalid fork repository')
    return value

def info(repo):
    if repo not in metadata:
        metadata[repo] = gh('api', 'repos/' + repo)
    return metadata[repo]

def vanished(repo):
    # True only when GitHub says 404; any other failure is left to the caller's own check.
    global status
    if repo in gone:
        return True
    try:
        info(repo)
    except subprocess.CalledProcessError as error:
        if 'HTTP 404' in (error.stderr or ''):
            gone.add(repo)
            print(f'  {repo}: GONE     (GitHub has no such repository; drop its rows from scripts/upstreams.json and himmel-adapters.json)')
            status |= 1
            return True
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return False

def unchecked(name, reason):
    global status
    print(f'  {name}: ? {reason} — fork-behind UNCHECKED')
    status |= 2

try:
    configs = []
    owners = ['yotamleo']
    adapters_path = sys.argv[3]
    if os.path.exists(adapters_path):
        with open(adapters_path) as f:
            for row in json.load(f):
                owner = repo_name(row['nwo']).split('/')[0]
                if owner not in owners:
                    owners.append(owner)
                registered.add(repo_name(row['nwo']))
                if row.get('upstream'):
                    configs.append({'fork_repo': row['nwo'], 'branch': row.get('himmel_branch'),
                                    'role': row.get('role')})
    else:
        unchecked('fork inventory', f'adapter registry {adapters_path} not found')
    for path in sys.argv[1:3]:
        if not os.path.exists(path) or os.path.getsize(path) == 0:
            continue
        with open(path) as f:
            doc = json.load(f)
        for row in doc.get('forks', []):
            if row.get('owner') == 'personal':
                row = dict(row, fork_repo=owners[0] + '/' + row['fork_repo'])
            if row.get('exclude') is True:
                excluded[repo_name(row['fork_repo'])] = ' '.join(str(row.get('reason') or '').split())
            else:
                configs.append(row)
        entries = doc.get('entries', []) if path == sys.argv[1] else doc.values()
        for entry in entries:
            if isinstance(entry, dict) and entry.get('fork'):
                configs.append(entry['fork'])
    targets = {}
    for config in configs:
        repo = repo_name(config['fork_repo'])
        registered.add(repo)
        fact = facts.setdefault(repo, {})
        if config.get('role'):
            fact.setdefault('role', config['role'])
        if config.get('upstream-pr'):
            fact.setdefault('upstream-prs', set()).add(config['upstream-pr'])
        if repo in excluded:
            continue
        if not config.get('branch') and vanished(repo):
            continue
        branch = config.get('branch') or info(repo)['default_branch']
        if not isinstance(branch, str) or re.search(r'[\s|()]', branch):
            raise ValueError('invalid fork branch')
        reason = config.get('hold-reason', '')
        if not isinstance(reason, str):
            raise ValueError('invalid fork hold-reason')
        key = (repo, branch)
        until = config.get('hold-until')
        if until is not None:
            try:
                if not isinstance(until, str):
                    raise ValueError
                until = datetime.date.fromisoformat(until)
            except ValueError:
                unchecked(key[0] + '@' + key[1], 'unreadable hold-until ' + repr(config.get('hold-until')))
                reason = ''
            else:
                if until < today:
                    expiry[key] = until
                    reason = ''
        if reason.strip():
            hold_meta[key] = {field: config[field] for field in ('hold-owner', 'hold-since') if config.get(field)}
        # A duplicate registry declaration must not erase an explicit hold.
        targets[key] = reason.strip() or targets.get(key, '')
except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.SubprocessError):
    unchecked('fork registry', 'could not load fork branches / holds')
    sys.exit(status)

discovered = set()
for fork_owner in owners:
    try:
        forks = gh('repo', 'list', fork_owner, '--fork', '--visibility', 'public', '--limit', '1000', '--json', 'nameWithOwner')
        if not isinstance(forks, list):
            raise ValueError('invalid fork inventory')
        for fork in forks:
            repo = repo_name(fork['nameWithOwner'])
            discovered.add(repo)
            if repo in excluded:
                continue
            try:
                targets.setdefault((repo, info(repo)['default_branch']), '')
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
                unchecked(repo, 'fork metadata unavailable')
        if len(forks) >= 1000:
            unchecked('fork inventory', f'{fork_owner} discovery limit reached; inventory may be incomplete')
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        # Still check explicitly pinned branches if discovery is unavailable.
        unchecked('fork inventory', f'could not list {fork_owner} forks')

pins = {}
try:
    with open(sys.argv[4]) as f:
        for plugin in json.load(f).get('plugins', []):
            src = plugin.get('source')
            if not isinstance(src, dict):
                continue
            sha = src.get('sha') or src.get('ref') or ''
            url = src.get('url') or ''
            if re.fullmatch(r'[0-9a-f]{40}', sha) and 'github.com/' in url:
                pins.setdefault(repo_name(url.split('github.com/', 1)[1]), []).append((plugin['name'], sha))
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    unchecked('marketplace pins', 'could not read pins for the fork pin-alignment check')

def pr_repos():
    # Every open pull request of ours, one search for all forks.
    global open_prs
    if open_prs is None:
        found, seen = {}, 0
        for page in range(1, 11):
            data = gh('api', f'search/issues?q=is%3Apr+is%3Aopen+author%3A{owners[0]}&per_page=100&page={page}')
            items = data['items']
            for item in items:
                parent = item['repository_url'].split('/repos/', 1)[1].lower()
                found.setdefault(parent, []).append(int(item['number']))
            seen += len(items)
            if data.get('incomplete_results') or not items or seen >= data['total_count']:
                break
        if data.get('incomplete_results') or seen < data['total_count']:
            raise ValueError('incomplete pull request search')
        open_prs = found
    return open_prs

def used_by_pr(repo, parent):
    for number in pr_repos().get(parent.lower(), []):
        head = gh('api', f'repos/{parent}/pulls/{number}')['head']['repo']
        if head and head['full_name'].lower() == repo.lower():
            return True
    return False

def verdict(repo, held_now):
    # (finding, whether it ends the fork's branch checks)
    fact = facts.get(repo, {})
    closed = []
    for ref in sorted(fact.get('upstream-prs', ())):
        match = re.fullmatch(r'([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)#([0-9]+)', ref)
        if not match:
            raise ValueError('invalid upstream-pr')
        pull = gh('api', f'repos/{match.group(1)}/pulls/{match.group(2)}')
        if pull['state'] == 'open':
            return None, False
        closed.append((ref, bool(pull.get('merged_at'))))
    unmerged = [ref for ref, merged in closed if not merged]
    if unmerged:
        return f'RETIRE   (upstream pull request {unmerged[0]} is closed unmerged; upstream has not taken our change, so keep every pin until it is dropped on purpose or offered again)', False
    if closed:
        return f'RETIRE   (upstream pull request {closed[0][0]} is merged; point every pin at upstream, drop the rows, then the operator archives the fork)', True
    if not held_now and fact.get('role') in ('dormant', 'upstream-contribution'):
        parents = {repo_name(info(repo)[kind]['full_name']) for kind in ('parent', 'source') if info(repo).get(kind)}
        if not any(used_by_pr(repo, parent) for parent in sorted(parents)):
            at = repo_name(info(repo)['parent']['full_name'])
            return f'ARCHIVE IT (role {fact["role"]}, no open pull request of ours at {at}; archiving stays with the operator)', True
    return None, False

for repo in sorted(discovered & set(excluded)):
    print(f'  {repo}: EXCLUDED ({excluded[repo]})')
for repo in sorted(discovered - registered - set(excluded)):
    try:
        if info(repo).get('archived') is True:
            continue
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        unchecked(repo, 'fork metadata unavailable')
        continue
    print(f'  {repo}: UNREGISTERED (public fork with no row; add one to scripts/upstreams.json forks or himmel-adapters.json)')
    status |= 1

held_repos = {repo for (repo, _), reason in targets.items() if reason}
judged, held, reported = {}, [], set()

def expired(repo, branch):
    global status
    if (repo, branch) not in expiry:
        return False
    print(f'  {repo}@{branch}: HOLD EXPIRED (hold-until {expiry[(repo, branch)]} is before today {today}; re-review or renew the hold)')
    status |= 1
    reported.add((repo, branch))
    return True

for (repo, branch), reason in sorted(targets.items()):
    name = f'{repo}@{branch}'
    if vanished(repo):
        continue
    try:
        if info(repo).get('archived') is True:
            print(f'  {name}: ARCHIVED (read-only fork, not synced; unarchive to resume checks)')
            continue
        if repo not in judged:
            # One finding per fork, whatever its number of branches.
            try:
                finding, ends = verdict(repo, repo in held_repos)
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
                unchecked(name, 'pull request check unavailable')
                expired(repo, branch)
                continue
            judged[repo] = ends
            if finding:
                print(f'  {name}: {finding}')
                status |= 1
        if judged[repo]:
            continue
        if expired(repo, branch):
            pass
        elif reason:
            fact = hold_meta.get((repo, branch), {})
            owner, since = str(fact.get('hold-owner', '')).strip(), str(fact.get('hold-since', ''))
            try:
                if not re.fullmatch(r'[0-9]{4}-[0-9]{2}-[0-9]{2}', since):
                    raise ValueError
                datetime.date.fromisoformat(since)
            except ValueError:
                since = ''
            missing = [word for word, value in (('hold-owner', owner), ('hold-since', since)) if not value]
            if missing:
                print(f'  {name}: HOLD INCOMPLETE (no {" and no ".join(missing)})')
                status |= 1
            stamp = ''.join(f'; {label} {value}' for label, value in (('owner', owner), ('since', since)) if value)
            held.append((since, name, f'{" ".join(reason.split())}{stamp}'))
            continue
        parent = repo_name(info(repo)['parent']['full_name'])
        base = info(parent)['default_branch']
        owner = repo.split('/')[0]
        comparison = gh('api', f'repos/{parent}/compare/{quote(base, safe="")}...{owner}:{quote(branch, safe="")}')
        behind, ahead = comparison['behind_by'], comparison['ahead_by']
        if any(type(n) is not int or n < 0 for n in (behind, ahead)):
            raise ValueError('invalid comparison counts')
        detail = f'fork-behind upstream={parent}@{base} behind={behind} ahead={ahead}'
        if behind:
            # gh repo sync cannot map differently named source/target branches.
            action = 'fork-rebase' if ahead or branch != base else f'gh repo sync {shlex.quote(repo)} --branch {shlex.quote(branch)}'
            print(f'  {name}: BEHIND   ({detail} action={action})')
            status |= 1
        else:
            print(f'  {name}: CURRENT  ({detail})')
        for plugin, pin in pins.get(repo, []):
            try:
                pin_cmp = gh('api', f'repos/{repo}/compare/{pin}...{quote(branch, safe="")}')
                lag, diverged = pin_cmp['ahead_by'], pin_cmp['behind_by']
                if any(type(n) is not int or n < 0 for n in (lag, diverged)):
                    raise ValueError('invalid comparison counts')
                if diverged:
                    continue
            except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
                unchecked(f'{name} pin {plugin}', 'pin-vs-fork-branch comparison unavailable')
                continue
            if lag:
                print(f'  {name}: PIN-BEHIND (marketplace pin {pin[:7]} for {plugin} lags the fork branch by {lag} commits; bump the pin or hold it with hold-reason)')
                status |= 1
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        unchecked(name, 'upstream default-branch comparison unavailable')
        if (repo, branch) not in reported:
            expired(repo, branch)
# Oldest hold first; an undated one leads.
for _, name, text in sorted(held):
    print(f'  {name}: HELD ({text})')
sys.exit(status)
PY
  fork_rc=$?
  [ $((fork_rc & 1)) -ne 0 ] && drift=1
  if [ $((fork_rc & 2)) -ne 0 ] || [ "$fork_rc" -gt 3 ]; then incomplete=1; fi
fi

echo ""
echo "== pinned tools and packages (npm/bun deps, pre-commit revs, actions, oxlint) =="
if ! command -v python3 >/dev/null 2>&1; then
  echo "  ? python3 not available — pin scan UNCHECKED."
  incomplete=1
else
  python3 "$ROOT/scripts/upstreams/pin-scan.py" "${DRIFT_PIN_ROOT:-$ROOT}" "${DRIFT_PIN_HOLDS-$ROOT/scripts/upstreams/pin-holds.json}" "$VM_PROOF_RELEASE"
  pin_rc=$?
  [ $((pin_rc & 1)) -ne 0 ] && drift=1
  if [ $((pin_rc & 2)) -ne 0 ] || [ "$pin_rc" -gt 3 ]; then incomplete=1; fi
fi

echo ""
echo "== harness plugins (descriptor native pins vs installed versions) =="
check_harness_plugins
case $? in
  0) ;;
  2) drift=1 ;;
  *) incomplete=1 ;;
esac

echo ""
echo "== model wording (registry ids and prompting guides) =="
wording=$(check_model_wording)
case $? in
  0) ;;
  2) drift=1; if [[ "$wording" == *UNCHECKED* ]]; then incomplete=1; fi ;;
  *) incomplete=1 ;;
esac
printf '%s\n' "$wording"

echo ""
if [ "$drift" -ne 0 ]; then
  echo "DRIFT DETECTED — see the BEHIND and DRIFT rows above."
  if [ "$incomplete" -ne 0 ]; then
    echo "NOTE: some checks were also INCOMPLETE (see '? … UNCHECKED' above) — exit 2 takes precedence over exit 3."
  fi
  exit 2
fi
if [ "$incomplete" -ne 0 ]; then
  echo "INCOMPLETE — one or more checks could not complete (see '? … UNCHECKED' above)."
  echo "Not asserting 'current' — re-run when connectivity / tooling is restored."
  exit 3
fi
echo "All himmel-shipped external plugins are current with upstream."
exit 0
