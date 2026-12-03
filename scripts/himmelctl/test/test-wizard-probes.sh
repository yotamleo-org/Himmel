#!/usr/bin/env bash
# test-wizard-probes.sh: hermetic tests for scripts/himmelctl/lib/probes.js
# the probe-type engine, run against
# the REAL scripts/install/manifest.json descriptors (so a manifest authoring
# drift breaks THIS suite, not silently). Mirrors sibling test-wizard-*.sh
# conventions: scripts/lib/hermetic-path.sh's link_hermetic_tool/scrub_path
# for curated stub PATHs, node launched by absolute path, winpath for
# node.exe's MSYS-path blindness.
#
# Covers, present AND absent (plus degraded where the probe type supports a
# tri-state result):
#   file-exists    targetPath-relative (guardrail-scope), the repoRoot-
#                  relative exception (jira-cli-dist-build: proves it
#                  ignores a targetPath that DOES carry the file), and the
#                  {vaultPath} placeholder (luna-vault-scaffold);
#                  guardrail-scope's opt-in syntaxCheck: a present file that
#                  fails `bash -n` degrades instead of reading green.
#   git-hooks      pre-commit-hooks absent (none installed) / degraded
#                  (partial install) / present (pre-commit + commit-msg +
#                  pre-push), including linked-worktree commondir resolution.
#   settings-key   dot-path single key (wiring-statusline), simple
#                  non-dotted key (claude-plugins-pluginSet), and the .env
#                  ALL-keys-required union resolving against repoRoot for
#                  BOTH scopes (jira-env-keys); wiring-
#                  statusline's opt-in verifyScript: a present command
#                  pointed at a missing script degrades; claude-plugins-
#                  pluginSet's opt-in verifyPluginSet: a present map that
#                  doesn't match docs/setup/settings-template.json's recorded
#                  set, or names a plugin absent from ~/.claude/plugins/
#                  installed_plugins.json, degrades.
#   settings-hooks present (all 3 himmel PreToolUse markers) / degraded
#                  (1 of 3) / absent (none) (wiring-pretooluse).
#   cmd:has_qmd    qmd-binary, via a stubbed `qmd` on PATH.
#   qmd-index      present (all 4 collections) / degraded (2 of 4) / absent
#                  (no qmd on PATH).
#   mcp-registered graphify-mcp present / server missing / file missing
#                  (ENOENT, clean) / malformed JSON / unexpected shape
#                  (the latter two carry configError:true), resolving
#                  .claude.json from ctx.env.HOME; graphify-mcp
#                  scope-awareness: project scope resolves <targetPath>/
#                  .mcp.json, user scope resolves ~/.claude.json, no
#                  cross-scope bleed;
#                  the bin/initMarker deepening against a synthetic fixture
#                  descriptor (no live manifest item still carries both
#                  fields): registered-but-broken (unresolved binary /
#                  uninitialized project) reads degraded, not present;
#  the bin check resolves via
#                  ctx.env.PATH, proven DIVERGING from process.env.PATH (the
#                  outer shell's PATH is scrubbed of the stub, ctx.env's
#                  carries an extra dir process.env.PATH lacks); every fixture
#                  above pins a REGISTERED `command` that resolves
#                  codex-adv-1's registered-command check is now
#                  unconditional: see the dedicated block further down for
#                  the wrong/missing/nonexistent-command coverage itself,
#                  including the POSIX executability distinction).
#   which (helpers.js key-PRESENCE beats
#                  truthiness: a deliberately scrubbed PATH:'' must not fall
#                  through to a present Path, and Path alone (PATH key
#                  genuinely absent) still resolves.
#   handover-dir   handover-wiring: HANDOVER_DIR set (ctx.env pass-through,
#                  not process.env mutation) / unset with a non-repo cwd.
#   dep            single-cmd (rtk), the scheduler-backend, and graphify, each
#                  present/absent via stub PATH.
#   cmd:has_hermes hermes-lanes, sourcing (via a resolver path
#                  passed through the spawned env, not string-interpolated
#                  into the command: a stub resolve-
#                  hermes-py.sh, present/absent; resolver missing (rc 3,
#                  probe wiring broken) and a spawn error (bash unresolvable)
#                  both reading degraded (mirroring cmd:is_himmel_
#                  dev's round-2 fix); plus an UNEXPECTED
#                  rc (127: resolver sourced but the function was never
#                  defined) also reading degraded, not the same absent as
#                  resolve_hermes_py's own clean "not installed" (rc 1).
#   cmd:is_himmel_dev doc-guard-map, sourcing (same env-passed-
#                  path shape as cmd:has_hermes: a stub
#                  guardrails/lib.sh, present (rc 0) / absent (rc 1, the
#                  ordinary non-contributor case) / degraded (rc 2, repo root
#                  unresolvable); plus rc 3 (resolver
#                  itself fails to source: probe wiring broken, must NOT
#                  read the same 'absent' as a clean marker-not-present), a
#                  spawn error (bash itself unresolvable via ctx.env.PATH),
#                  and an UNEXPECTED rc (127: resolver
#                  sourced but the function was never defined) also reading
#                  degraded, never the same absent as is_himmel_dev_repo's
#                  own clean "not a dev checkout" (rc 1).
#   telegram-access telegram-bridge: no
#                  token (absent); token + access.json missing/unparseable/
#                  no usable allow rule (degraded, would gate out every DM/
#                  group); token + a real allowFrom or a groups-only
#                  access.json (present).
#   cmd:codex_provisioned codex-cli, pure JS, no spawn: CODEX_BIN
#                  override semantics (unusable override = absent, no PATH
#                  fallback) / plain PATH resolution / binary-resolves-but-
#                  never-provisioned (no plugin cache dir) reads degraded, not
#                  present, the same false-green class killed for
#                  the (since-removed) tokensave-mcp descriptor,
#                  applied here proactively; plus
#                  codex-adv-2) a cache dir with OTHER marketplaces cached
#                  but no himmel/ subdir also reads degraded. ANY cache dir
#                  is not himmel-specific evidence, only a cache entry for
#                  the himmel marketplace itself is.
#   cmd:cadence_armed pipeline-cadence (full matrix: armed /
#                  not-armed / resolver-missing / spawn-error / unexpected-rc,
#                  the round-6 discipline applied from the start) plus
#                  graphmap-cadence envVar-wiring sanity.
#   cmd:guardrail_block_status (a fixture item; no manifest item carries it)
#                  project-mode (absent) / rotted node path, unparseable
#                  output, nonzero exit (all degraded); plus
#                  codex-adv-1) a 1-of-3-hooks partial install (mode=global,
#                  node-resolves=yes for the ONE wired hook) reads degraded,
#                  NEVER present: status output cannot attest all 3
#                  guardrail hooks, only that at least one is wired, so
#                  'present' is bounded to unreachable via this data source.
#  'present' requires
#                  the v2 attestation layer (contentIntegrityComplete /
#                  auditAnchorComplete / attestationComplete + per-hook
#                  wrapperIntegrity/scriptIntegrity and *MatchesAuditAnchor),
#                  recomputed from the payload's own parts for self-consistency;
#                  a content-tampered wrapper or divergent audit anchor reads
#                  degraded naming the dimension, and a payload
#                  with NO v2 fields (stale checkout or stripped/tampered
#                  output) OR a PARTIAL v2 set FAILS CLOSED: degraded, never
#                  the v1 'present' (a fail-OPEN back-compat would re-open
#                  the downgrade path the attestation exists to close).
#   cmd:hermes_checkout hermes-checkout
#                  pure fs, no git spawn: resolves update_hermes()'s OWN
#                  root/src, reads .git/config directly for the origin
#                  remote: present (genuine NousResearch/hermes-agent
#                  checkout, exact ssh AND https origin forms) / absent (no
#                  .git at all) / degraded (checkout present but wrong/
#                  missing/unreadable origin); distinct from cmd:has_hermes
#                  (a usable venv python), kept unchanged on hermes-lanes for
#                  runtime health. an EXACT owner/repo
#                  path match, not a substring: a spoofed origin that merely
#                  CONTAINS "NousResearch/hermes-agent" (e.g. evil/
#                  NousResearch-hermes-agent-mirror) reads degraded, never a
#                  false present; (codex-2) .git as a gitlink FILE (worktree/
#                  submodule "gitdir: <path>") is honored too, following the
#                  pointer one level: a broken pointer reads degraded
#                  (a checkout genuinely exists, just unverifiable), never a
#                  crash or a silent absent. a NORMAL
#                  linked worktree (gitdir -> .git/worktrees/<name>, which
#                  carries no remotes of its own) resolves via that dir's
#                  `commondir` file, followed ONE level to the common config
#                  with the origin, reads present, not falsely degraded.
#   purity         a full sweep over every manifest.json item leaves the
#                  fixture repo + vault trees byte-identical (sha256
#                  snapshot before/after).
#   telegram-access (formal-schema extension): a
#                  semantically-usable access.json (non-empty allowFrom) that
#                  ALSO carries a wrong-typed field elsewhere (dmPolicy as a
#                  number, a per-group requireMention as a string) now reads
#                  degraded. The schema check runs BEFORE the pre-existing
#                  usable-allow-rule check, so a previously-passing shape
#                  can't mask a formal violation.
#   cmd:telegram_getme: no token (absent) / stub `bun`
#                  ok (present, detail carries the returned username, never
#                  the token) / stub `bun` rejects (degraded) / bun absent
#                  from PATH (degraded); a dedicated assertion greps the full
#                  JSON result for a distinctive fake token value and expects
#                  zero matches, across every one of these cases. Plus
#  retask stage1-build-6d2e): a child that dumps
#                  the raw token straight to stderr, and a child whose stderr
#                  echoes a request URL with the token embedded in its path
#                  (getMe()'s own URL shape): both still read degraded, and
#                  neither leaks the token into the result; the redacted
#                  detail keeps a `[REDACTED]` marker in its place, proving
#                  the diagnostic text was scrubbed, not silently dropped.
#                  Plus: a
#                  runtime-observed network/API failure (the real script's
#                  own `runtime:`-tagged stderr) reads as a connectivity
#                  problem, never "probe wiring broken", while an
#                  import-stage (`wiring:`-tagged) failure still does,
#                  proving the two are told apart, not that everything
#                  became "runtime".
#   cmd:whisper_ready
#                  binary+model both present (present) / binary present,
#                  model missing (degraded) / binary missing (absent);
#                  default binary name whisper-cli (no .exe); ALSO a plain DIRECTORY at the
#                  binary path (absent, never present), a 0-byte binary
#                  (absent) and a 0-byte model (degraded): a truncated
#                  download must never read ready.
#   cmd:python_interpreter: absent (nothing on PATH,
#                  via bash's own rc=127 "command not found"), present (a
#                  stub interpreter that runs the given script and echoes the
#                  marker), degraded (a stub that mimics the REAL Windows
#                  Store python.exe app-execution alias: resolves on PATH,
#                  exits non-zero without running the script).
#   distinct-tokens: both unconfigured / only one
#                  configured / two distinct values (all present, nothing to
#                  collide with) vs. two IDENTICAL non-empty values
#                  (degraded, the one and only failure shape).
#   luna-sources (corrected under retask
#                  stage1-build-6d2e): all configured sources ok (present);
#                  one auth-expired among others ok (degraded, names the
#                  source + reason); one source unrecognized by
#                  fetch-health.py (argparse exit code 2, matched against its
#                  own literal 'unknown probe source' stderr wording, NOT
#                  the bare rc alone) among others ok reads DEGRADED, never
#                  present (loud-degradation: a source not being
#                  monitored at all must not hide behind a green verdict); a
#                  DIFFERENT rc=2 usage error not carrying that wording folds
#                  into the unhealthy list instead, proving the two aren't
#                  conflated; every source unrecognized (nothing evaluated)
#                  reads DEGRADED too (retask stage1-build-6d2e
#                  nothing being monitored at all can't be a lesser signal
#                  than one bad entry among healthy ones), distinguishable
#                  from genuinely-nothing-configured (empty list / every
#                  source merely unconfigured), which stays absent/warn.
#                  Subprocess faked via a stub
#                  `python` script keyed on the `--probe <source>` argument,
#                  never a JS mock. ALSO
#                  stage1-build-6d2e): a source whose reason names a simply
#                  ABSENT credential/artifact (matches fetch-health.py's own
#                  "...missing" wording) reads absent (unconfigured, warn
#                  tier), distinguishable in detail from a configured-but-
#                  broken source (degraded/fail tier) and from the
#                  "unrecognized" bucket above; a MIX of both in one sweep
#                  reads degraded (fail wins) and names both groups.
#   bridge-persistence (C, status item S6)
#                  bridge.enabled:false reads absent/cleanAbsence:true; Linux
#                  (unit+linger via a stubbed systemctl/loginctl on PATH,
#                  HIMMELCTL_SYSTEMD_USER_UNIT_DIR sandboxed): unit+linger ok
#                  reads present, linger OFF reads degraded naming linger
#                  specifically, unit absent reads degraded naming the unit;
#                  a unit file present but systemctl is-enabled reports it
#                  disabled reads degraded, never present (existence is not
#                  enablement; a unit file
#                  present but is-enabled exiting with an UNRECOGNIZED code
#                  (the null/undetermined tri-state, distinct from a confirmed
#                  not-enabled) also reads degraded but must NOT claim "not
#                  enabled". It must name the undetermined condition instead;
#                  Windows (a stubbed powershell/Get-ScheduledTask on PATH, never a
#                  file-on-disk inference, the S1 false-green class; schtasks'
#                  LOCALIZED text output replaced with the culture-invariant
# .State enum): task
#                  registered AND State=Ready/Running reads present, a task
#                  that EXISTS but is State=Disabled (the query still
#                  succeeds) reads degraded naming the Disabled state, never
#                  present (the same existence-is-not-enablement CRITICAL
#                  fix), NOT registered at all reads degraded (with an
#                  explicit anti-false-green case: a plausible runner file on
#                  disk must not flip this), a failed scheduler query reads
#                  degraded/unknown, never present; an unsupported platform
#                  (freebsd) reads a loud degraded naming the gap (darwin has
#                  its own LaunchAgent check); a malformed config.json degrades cleanly,
#                  never crashes. Part B (bridge.envPath /
#                  bridge.whisper.{cli,model}, previously read by nothing):
#                  a configured envPath resolves the token from THAT path
#                  when set (no TELEGRAM_ENV override); TELEGRAM_ENV wins
#                  over a different configured value; no config file at all
#                  behaves identically to before this ticket (regression
#                  guard, both for the envPath and the whisper cli/model
#                  resolution); a malformed config degrades cleanly, never
#                  crashes cmd:whisper_ready either.

set -euo pipefail

# git rev-parse is the primary resolution (unchanged on a normal checkout);
# the path-based fallback (3 levels up from this file) is what the sibling
# suites (test-restart-bridge.sh, test-bridge-persistence.sh) already use, and
# is what makes this suite runnable under WSL against this worktree: its
# .git is a FILE pointing at a Windows-absolute `gitdir: C:/Users/...` path
# WSL cannot follow, so `git rev-parse --show-toplevel` fails there (retask
# stage1-build-6d2e). Deliberately NOT an exported GIT_DIR/GIT_WORK_TREE: that
# leaks into every probe fixture spawned below (proven: it broke the
# git-hooks case, which resolved hooks against the Windows .git instead of a
# fixture repo), where a plain path never can.
repo_root=$(git rev-parse --show-toplevel 2>/dev/null) || repo_root=$(cd "$(dirname "$0")/../../.." && pwd)
. "$repo_root/scripts/himmelctl/test/_hermetic-home.sh"  # shared winpath() -- dies loud on empty input/output instead of silently falling through to the operator's real home
probes_lib="$repo_root/scripts/himmelctl/lib/probes.js"
helpers_lib="$repo_root/scripts/himmelctl/lib/helpers.js"
manifest_path="$repo_root/scripts/install/manifest.json"
[ -f "$probes_lib" ] || { echo "FAIL: $probes_lib not found" >&2; exit 1; }
[ -f "$helpers_lib" ] || { echo "FAIL: $helpers_lib not found" >&2; exit 1; }
[ -f "$manifest_path" ] || { echo "FAIL: $manifest_path not found" >&2; exit 1; }
command -v node >/dev/null 2>&1 || { echo "FAIL: node required" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }
. "$repo_root/scripts/lib/sha256-bin.sh"
[ -n "$_SHA256_CMD" ] || { echo "FAIL: sha256sum or shasum required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

node_bin=$(command -v node)

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

work=$(mktemp -d)
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

export HOME="$work/home" USERPROFILE="$work/home"
mkdir -p "$HOME"
unset CLAUDE_CONFIG_DIR

# build_path <stub_dir> <present_tools...> -- <absent_tools...> (copied from
# the sibling suites: link the named present tools off the CURRENT PATH into
# <stub_dir>, then echo a PATH with the stub prepended and the named absent
# tools scrubbed).
build_path() {
  local _stub="$1"; shift
  local _present=() _absent=() _stage=0 _t
  for _t in "$@"; do
    if [ "$_t" = "--" ]; then _stage=1; continue; fi
    if [ "$_stage" -eq 0 ]; then _present+=("$_t"); else _absent+=("$_t"); fi
  done
  for _t in "${_present[@]}"; do
    link_hermetic_tool "$_t" "$_stub"
  done
  local _scrubbed="$PATH"
  if [ "${#_absent[@]}" -gt 0 ]; then
    _scrubbed=$(scrub_path "$PATH" "${_absent[@]}")
  fi
  printf '%s:%s' "$_stub" "$_scrubbed"
}

# snapshot_dir <dir>: sorted "relpath sha256" pairs, for a before/after
# byte-identity check that doesn't depend on tar's metadata quirks. Portable
# across bash 3.2 + BSD sort (no -z/-print0/xargs -0 on macOS's base sort).
snapshot_dir() {
  ( cd "$1" && find . -type f | LC_ALL=C sort | while IFS= read -r f; do $_SHA256_CMD -- "$f"; done )
}

probes_lib_w="$(winpath "$probes_lib")"
helpers_lib_w="$(winpath "$helpers_lib")"
manifest_w="$(winpath "$manifest_path")"
repo_root_w="$(winpath "$repo_root")"

# a path under $work that is never created: pins HIMMELCTL_BASH
# to a genuinely unresolvable bash. A bare `env: { PATH: '' }` used to be
# enough to un-resolve bash for a spawn-error case, but resolveProbeBash()
# (probes.js) now falls through to resolveBash() (scripts/hooks/
# run-hook-with-bash.js), which also probes /bin/bash and /usr/bin/bash
# REGARDLESS of PATH, so an empty PATH alone is now vacuous and no longer
# proves a spawn error.
no_such_bash_w="$(winpath "$work/no-such-bash/bash")"

# ── which (helpers.js): key-PRESENCE, not truthiness. An earlier fix
# `e.PATH || e.Path || ''` treated a DELIBERATELY scrubbed
# `PATH: ''` as falsy and fell through to `e.Path`, so a hermetic caller
# that explicitly empties PATH (to prove "nothing on it resolves") silently
# resolved from an inherited Windows `Path` instead, defeating the scrub.
# Proven directly against helpers.js (not through a probe), with a
# real-looking `Path` value present alongside the empty `PATH`, the exact
# shape that used to slip through.
whichEnvTest="$work/which-env-test-bin"; mkdir -p "$whichEnvTest"
: > "$whichEnvTest/probe-tool"
outWhichScrubbed=$("$node_bin" -e "
const { which } = require('$helpers_lib_w');
// PATH explicitly empty (the scrub); Path carries a REAL, resolvable dir:
// the pre-fix code would fall through to it and find 'probe-tool'.
const env = { PATH: '', Path: '$(winpath "$whichEnvTest")' };
console.log(JSON.stringify(which('probe-tool', env)));
")
echo "$outWhichScrubbed" | jq -e '. == null' >/dev/null \
  || fail "which(): an explicitly-empty PATH must NOT fall through to a present Path (got: $outWhichScrubbed)"
echo "ok: which() honors key-presence — a deliberately scrubbed PATH:'' is NOT treated as absent-so-fall-through-to-Path"

# ── which() positive control: Path alone (PATH key genuinely ABSENT) still
# resolves, proves the fix didn't just make which() always fail. ─────────
outWhichPathFallback=$("$node_bin" -e "
const { which } = require('$helpers_lib_w');
const env = { Path: '$(winpath "$whichEnvTest")' };
console.log(JSON.stringify(which('probe-tool', env)));
")
echo "$outWhichPathFallback" | jq -e '. != null' >/dev/null \
  || fail "which(): PATH key genuinely absent should still fall back to Path (got: $outWhichPathFallback)"
echo "ok: which() — PATH key genuinely absent still falls back to Path (the fallback itself still works)"

# ── file-exists: targetPath-relative (guardrail-scope) ──────────────────────
feA_present="$work/feA-present"; mkdir -p "$feA_present/scripts/guardrails"
: > "$feA_present/scripts/guardrails/lib.sh"
feA_absent="$work/feA-absent"; mkdir -p "$feA_absent"

outA1=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'guardrail-scope');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$feA_present")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outA1" | jq -e '.actual == "present"' >/dev/null || fail "file-exists targetPath-relative present (empty lib.sh syntax-checks clean): (got: $outA1)"
# RED: a lib.sh that fails to source must not read green.
feA_broken="$work/feA-broken"; mkdir -p "$feA_broken/scripts/guardrails"
printf 'if [ true ]; then\n' > "$feA_broken/scripts/guardrails/lib.sh"
outA3=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'guardrail-scope');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$feA_broken")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outA3" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "file-exists syntaxCheck: a lib.sh that fails to source must NOT read green (got: $outA3)"
outA2=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'guardrail-scope');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$feA_absent")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outA2" | jq -e '.actual == "absent"' >/dev/null || fail "file-exists targetPath-relative absent: (got: $outA2)"
echo "ok: file-exists targetPath-relative + syntaxCheck (guardrail-scope) present/absent, syntax-broken degrades"

# ── file-exists: repoRoot-relative exception (jira-cli-dist-build) ─────────
# The target ALSO carries the file, at the identical relative path, proves
# the probe resolves against repoRoot, not targetPath, for this item.
feB_repo_absent="$work/feB-repo-absent"; mkdir -p "$feB_repo_absent"
feB_repo_present="$work/feB-repo-present"; mkdir -p "$feB_repo_present/scripts/jira/dist"
: > "$feB_repo_present/scripts/jira/dist/index.js"
feB_target_with_file="$work/feB-target"; mkdir -p "$feB_target_with_file/scripts/jira/dist"
: > "$feB_target_with_file/scripts/jira/dist/index.js"

outB1=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'jira-cli-dist-build');
const ctx = { repoRoot: '$(winpath "$feB_repo_absent")', targetPath: '$(winpath "$feB_target_with_file")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outB1" | jq -e '.actual == "absent"' >/dev/null \
  || fail "file-exists repoRoot-relative exception: expected absent (repoRoot lacks the file even though targetPath has it) (got: $outB1)"
outB2=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'jira-cli-dist-build');
const ctx = { repoRoot: '$(winpath "$feB_repo_present")', targetPath: '$(winpath "$work/feB-nonexistent-target")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outB2" | jq -e '.actual == "present"' >/dev/null \
  || fail "file-exists repoRoot-relative exception: expected present (repoRoot has the file; targetPath doesn't exist at all) (got: $outB2)"
echo "ok: file-exists repoRoot-relative exception (jira-cli-dist-build) ignores targetPath"

# ── git-hooks: all configured pre-commit hook types ────────────────────────
hooks_repo="$work/hooks-repo"; mkdir -p "$hooks_repo/.git/hooks"
hooks_common="$work/hooks-common"; mkdir -p "$hooks_common/hooks" "$hooks_common/worktrees/dev"
printf '../..\n' > "$hooks_common/worktrees/dev/commondir"
hooks_linked="$work/hooks-linked"; mkdir -p "$hooks_linked"
printf 'gitdir: %s\n' "$(winpath "$hooks_common/worktrees/dev")" > "$hooks_linked/.git"

probe_hooks() {
  local _target="$1"
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'pre-commit-hooks');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$_target")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

outHooksAbsent=$(probe_hooks "$hooks_repo")
echo "$outHooksAbsent" | jq -e '.actual == "absent"' >/dev/null \
  || fail "git-hooks none installed should read absent: (got: $outHooksAbsent)"
echo "$outHooksAbsent" | jq -e '.detail | contains("pre-commit") and contains("commit-msg") and contains("pre-push")' >/dev/null \
  || fail "git-hooks absent detail should name all missing hook types: (got: $outHooksAbsent)"

printf '#!/usr/bin/env bash\nexit 0\n' > "$hooks_repo/.git/hooks/pre-commit"
chmod +x "$hooks_repo/.git/hooks/pre-commit"
outHooksPartial=$(probe_hooks "$hooks_repo")
echo "$outHooksPartial" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "git-hooks partial install should read degraded: (got: $outHooksPartial)"
echo "$outHooksPartial" | jq -e '.detail | contains("commit-msg") and contains("pre-push")' >/dev/null \
  || fail "git-hooks partial detail should name the two missing hook types: (got: $outHooksPartial)"

for _hook in pre-commit commit-msg pre-push; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$hooks_common/hooks/$_hook"
  chmod +x "$hooks_common/hooks/$_hook"
done
outHooksPresent=$(probe_hooks "$hooks_linked")
echo "$outHooksPresent" | jq -e '.actual == "present"' >/dev/null \
  || fail "git-hooks linked-worktree commondir with all hooks should read present: (got: $outHooksPresent)"
echo "$outHooksPresent" | jq -e '.detail | contains("pre-commit, commit-msg, pre-push")' >/dev/null \
  || fail "git-hooks present detail should attest all configured hook types: (got: $outHooksPresent)"
echo "ok: git-hooks verifies absent/partial/all-three states and linked-worktree commondir resolution"

# ── git-hooks: installed is not enforcing ────────────────────
# pre-commit framework stubs skip ("config file not found") on every commit and
# push when the target has no .pre-commit-config.yaml, so they gate nothing.
# The probe must not attest that as installed.
hooks_stub_repo="$work/hooks-stub-repo"; mkdir -p "$hooks_stub_repo/.git/hooks"
write_stub() {
  printf '#!/usr/bin/env bash\n# File generated by pre-commit: https://pre-commit.com\nexec pre-commit hook-impl\n' > "$1"
  chmod +x "$1"
}
for _hook in pre-commit commit-msg pre-push; do write_stub "$hooks_stub_repo/.git/hooks/$_hook"; done
outStubNoCfg=$(probe_hooks "$hooks_stub_repo")
echo "$outStubNoCfg" | jq -e '.actual == "absent"' >/dev/null \
  || fail "HIMMEL-3306 inert stubs (all three, no config) must not read present: (got: $outStubNoCfg)"
echo "$outStubNoCfg" | jq -e '.detail | contains(".pre-commit-config.yaml")' >/dev/null \
  || fail "HIMMEL-3306 inert-stub detail must name the missing .pre-commit-config.yaml: (got: $outStubNoCfg)"

# Only some of the stubs are inert (the others are native dispatchers) => degraded.
hooks_mixed_repo="$work/hooks-mixed-repo"; mkdir -p "$hooks_mixed_repo/.git/hooks"
write_stub "$hooks_mixed_repo/.git/hooks/pre-commit"
for _hook in commit-msg pre-push; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$hooks_mixed_repo/.git/hooks/$_hook"
  chmod +x "$hooks_mixed_repo/.git/hooks/$_hook"
done
outStubMixed=$(probe_hooks "$hooks_mixed_repo")
echo "$outStubMixed" | jq -e '.actual == "degraded" and (.detail | contains("pre-commit") and contains(".pre-commit-config.yaml"))' >/dev/null \
  || fail "HIMMEL-3306 one inert stub among native hooks should read degraded and name the config: (got: $outStubMixed)"

# The same stubs WITH the adopter's own config are the framework working: present.
: > "$hooks_stub_repo/.pre-commit-config.yaml"
outStubCfg=$(probe_hooks "$hooks_stub_repo")
echo "$outStubCfg" | jq -e '.actual == "present"' >/dev/null \
  || fail "HIMMEL-3306 pre-commit stubs with a .pre-commit-config.yaml must read present: (got: $outStubCfg)"
echo "ok: git-hooks reads pre-commit stubs with no .pre-commit-config.yaml as inert (absent/degraded), present once the config exists"

# ── git-hooks: core.hooksPath override ───────────────────────
# A legitimate LOCAL `git config core.hooksPath <dir>` (the in-repo layout
# check-hookspath validates) must resolve at
# that dir, NOT fall through to .git/hooks (left intentionally empty here) and
# read a false absent.
hooks_hp_repo="$work/hooks-hp-repo"; mkdir -p "$hooks_hp_repo/custom-hooks"
( cd "$hooks_hp_repo" && git init -q && git config core.hooksPath custom-hooks )
for _hook in pre-commit commit-msg pre-push; do
  printf '#!/usr/bin/env bash\nexit 0\n' > "$hooks_hp_repo/custom-hooks/$_hook"
  chmod +x "$hooks_hp_repo/custom-hooks/$_hook"
done
outHooksHP=$(probe_hooks "$hooks_hp_repo")
echo "$outHooksHP" | jq -e '.actual == "present"' >/dev/null \
  || fail "git-hooks core.hooksPath override should read present (got: $outHooksHP)"
echo "$outHooksHP" | jq -e '.detail | contains("custom-hooks")' >/dev/null \
  || fail "git-hooks core.hooksPath detail should name the configured dir (got: $outHooksHP)"
echo "ok: git-hooks honors a local core.hooksPath override instead of defaulting to .git/hooks"

# ── file-exists: {vaultPath} placeholder (luna-vault-scaffold) ─────────────
feC_present="$work/feC-vault-present"; mkdir -p "$feC_present"
: > "$feC_present/.vault-template.json"
feC_absent="$work/feC-vault-absent"; mkdir -p "$feC_absent"

outC1=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'luna-vault-scaffold');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$feC_present")', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outC1" | jq -e '.actual == "present"' >/dev/null || fail "file-exists {vaultPath} present: (got: $outC1)"
outC2=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'luna-vault-scaffold');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$feC_absent")', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outC2" | jq -e '.actual == "absent"' >/dev/null || fail "file-exists {vaultPath} absent: (got: $outC2)"
echo "ok: file-exists {vaultPath} placeholder (luna-vault-scaffold) present/absent"

# ── settings-key: dot-path single key + verifyScript (wiring-statusline) ──
# a non-empty statusLine.command used to read green even when
# the script it names is missing/moved/unbuilt. The control fixture below
# uses the CANONICAL `node "<script>"` shape wire-statusline.sh itself
# writes, pointed at a script that genuinely exists, the "stays green on a
# clean starter install" control the ticket requires.
sk1_script="$work/sk1-hud-index.js"; printf '// fixture stub\n' > "$sk1_script"
sk1_present="$work/sk1-present"; mkdir -p "$sk1_present/.claude"
printf '{"statusLine":{"command":"node \\"%s\\""}}' "$(winpath "$sk1_script")" > "$sk1_present/.claude/settings.json"
sk1_absent="$work/sk1-absent"; mkdir -p "$sk1_absent/.claude"
printf '{"statusLine":{}}' > "$sk1_absent/.claude/settings.json"
sk1_missing="$work/sk1-missing"; mkdir -p "$sk1_missing/.claude"
printf '{"statusLine":{"command":"node \\"%s/no-such-hud-index.js\\""}}' "$(winpath "$work")" > "$sk1_missing/.claude/settings.json"

outSK1p=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1_present")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK1p" | jq -e '.actual == "present"' >/dev/null || fail "settings-key dot-path + verifyScript, existing script: (got: $outSK1p)"
outSK1a=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1_absent")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK1a" | jq -e '.actual == "absent"' >/dev/null || fail "settings-key dot-path absent: (got: $outSK1a)"
# RED: statusLine.command pointing at a MISSING script must not read green.
outSK1missing=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1_missing")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK1missing" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyScript: statusLine.command pointing at a missing script must NOT read green (got: $outSK1missing)"
# wire-statusline.sh now writes the GUARDED form
# `[ -f "<js>" ] && exec node "<js>" || true`. The probe must still resolve it:
# green on an existing script, degraded on a missing one, not report a shape
# mismatch.
for sk1g_case in present missing; do
  sk1g="$work/sk1g-$sk1g_case"; mkdir -p "$sk1g/.claude"
  if [ "$sk1g_case" = present ]; then sk1g_js="$(winpath "$sk1_script")"; else sk1g_js="$(winpath "$work")/no-such-hud-index.js"; fi
  jq -n --arg js "$sk1g_js" '{statusLine:{command:("[ -f \"" + $js + "\" ] && exec node \"" + $js + "\" || true")}}' > "$sk1g/.claude/settings.json"
  outSK1g=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1g")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
  if [ "$sk1g_case" = present ]; then want_sk1g=present; else want_sk1g=degraded; fi
  echo "$outSK1g" | jq -e --arg w "$want_sk1g" '.actual == $w' >/dev/null \
    || fail "settings-key verifyScript: guarded statusLine form, $sk1g_case script, want $want_sk1g (got: $outSK1g)"
  case "$outSK1g" in *"does not match the expected"*) fail "settings-key verifyScript: guarded form read as a shape mismatch (got: $outSK1g)" ;; esac
done
echo "ok: settings-key dot-path + verifyScript (wiring-statusline) — present/absent, missing script degrades"

sl_root="$work/sl"; mkdir -p "$sl_root"
sl_fixture() {
  local d="$sl_root/$1"
  mkdir -p "$d/target/.claude" "$d/home/.claude" "$d/cfg"
  [ "$2" = "-" ] || printf '%s' "$2" > "$d/target/.claude/settings.json"
  [ "$3" = "-" ] || printf '%s' "$3" > "$d/target/.claude/settings.local.json"
  [ "$4" = "-" ] || printf '%s' "$4" > "$d/home/.claude/settings.json"
  [ "$5" = "-" ] || printf '%s' "$5" > "$d/cfg/settings.json"
}
sl_probe() {
  local d="$sl_root/$1" cfg=""
  [ "$3" = "1" ] && cfg="$(winpath "$d/cfg")"
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = process.argv[1] ? { id: 'synthetic', probe: JSON.parse(process.argv[1]) } : manifest.items.find((i) => i.id === 'himmel-ops-plugin');
const env = { HOME: '$(winpath "$d/home")', PATH: process.env.PATH };
if ('$cfg') env.CLAUDE_CONFIG_DIR = '$cfg';
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$d/target")', scope: '$2', env };
if ('${4:-0}' === '1') ctx.scopeFileOnly = true;
console.log(JSON.stringify(runProbe(item, ctx)));
" "${5:-}"
}
sl_on='{"enabledPlugins":{"himmel-ops@himmel":true}}'
sl_off='{"enabledPlugins":{"himmel-ops@himmel":false}}'
sl_expect() {
  echo "$2" | jq -e --arg a "$3" '.actual == $a' >/dev/null || fail "settings-key layering: $1: want $3 (got: $2)"
  if [ -n "${4:-}" ]; then
    echo "$2" | jq -e --arg s "$4" '.detail | contains($s)' >/dev/null || fail "settings-key layering: $1: detail should name $4 (got: $2)"
  fi
}

sl_fixture cfg-user - - "$sl_off" "$sl_on"
sl_expect "user scope, CLAUDE_CONFIG_DIR set" "$(sl_probe cfg-user user 1)" present "/cfg/settings.json"
sl_expect "user scope, CLAUDE_CONFIG_DIR unset (control)" "$(sl_probe cfg-user user 0)" absent "/home/.claude/settings.json"
sl_fixture home-user - - "$sl_on" -
sl_expect "user scope, HOME/.claude (control)" "$(sl_probe home-user user 0)" present "/home/.claude/settings.json"

sl_fixture proj-user-only - - "$sl_on" -
sl_expect "project scope, key only in HOME/.claude" "$(sl_probe proj-user-only project 0)" present "/home/.claude/settings.json"
sl_fixture proj-cfg-only - - "$sl_off" "$sl_on"
sl_expect "project scope, key only in CLAUDE_CONFIG_DIR" "$(sl_probe proj-cfg-only project 1)" present "/cfg/settings.json"
sl_expect "project scope, CLAUDE_CONFIG_DIR unset ignores cfg dir" "$(sl_probe proj-cfg-only project 0)" absent
sl_fixture proj-none - - - -
sl_expect "project scope, key nowhere" "$(sl_probe proj-none project 0)" absent

sl_fixture prec-local-off - "$sl_off" "$sl_on" -
sl_expect "local false beats user true" "$(sl_probe prec-local-off project 0)" absent "settings.local.json"
sl_fixture prec-project-off "$sl_off" - "$sl_on" -
sl_expect "project false beats user true" "$(sl_probe prec-project-off project 0)" absent
sl_fixture prec-local-on "$sl_off" "$sl_on" - -
sl_expect "local true beats project false" "$(sl_probe prec-local-on project 0)" present "settings.local.json"
sl_fixture prec-project-on "$sl_on" - "$sl_off" -
sl_expect "project true beats user false" "$(sl_probe prec-project-on project 0)" present

sl_two='{"type":"settings-key","file":".claude/settings.json","keys":["alpha","beta"]}'
sl_fixture perkey '{"alpha":1}' - '{"beta":2}' -
sl_expect "two keys, each in a different file" "$(sl_probe perkey project 0 0 "$sl_two")" present
sl_fixture perkey-miss '{"alpha":1}' - - -
sl_expect "two keys, one nowhere" "$(sl_probe perkey-miss project 0 0 "$sl_two")" absent "beta"

sl_one='{"type":"settings-key","file":".claude/settings.json","key":"alpha"}'
sl_fixture empty-local - '{"alpha":""}' '{"alpha":"x"}' -
sl_expect "local empty string beats the user value" "$(sl_probe empty-local project 0 0 "$sl_one")" absent
sl_fixture empty-obj '{"alpha":{}}' - '{"alpha":{"a":1}}' -
sl_expect "project empty object falls through to the user value" "$(sl_probe empty-obj project 0 0 "$sl_one")" present "/home/.claude/settings.json"

sl_fixture malformed '{not json' - "$sl_on" -
sl_expect "malformed project file" "$(sl_probe malformed project 0)" absent "cannot parse"

sl_expect "scopeFileOnly project ignores the user file" "$(sl_probe proj-user-only project 0 1)" absent
sl_expect "scopeFileOnly user keeps HOME/.claude, not CLAUDE_CONFIG_DIR" "$(sl_probe cfg-user user 1 1)" absent "/home/.claude/settings.json"
echo "ok: settings-key effective settings — CLAUDE_CONFIG_DIR user probe, local>project>user per key, scopeFileOnly"

# ── settings-key: verifyHudConfig (wiring-statusline) ──
# statusLine.command wired to the hud renderer used to read
# green (via verifyScript alone) even when the hud's OWN config (the
# separate file wire-statusline.sh drops at
# ${CLAUDE_CONFIG_DIR:-~/.claude}/claude-hud.json) is missing or lacks
# display.customLineCommand. Per that must degrade, never read
# n/a/green. The guarded form below is the shape wire-statusline.sh writes,
# pointed at the real vendored dist/index.js (present, so verifyScript alone
# would pass) so only verifyHudConfig is exercised.
sk1h_js="$repo_root/marketplace/plugins/claude-hud/dist/index.js"
[ -f "$sk1h_js" ] || fail "fixture precondition: vendored claude-hud dist/index.js missing at $sk1h_js"
sk1h_js_w="$(winpath "$sk1h_js")"
sk1h_settings_dir="$work/sk1h-settings"; mkdir -p "$sk1h_settings_dir/.claude"
jq -n --arg js "$sk1h_js_w" '{statusLine:{command:("[ -f \"" + $js + "\" ] && exec node \"" + $js + "\" || true")}}' \
  > "$sk1h_settings_dir/.claude/settings.json"

# RED: hud renderer wired, config absent entirely -> degraded (never green/n-a).
sk1h_cfgdir_absent="$work/sk1h-cfg-absent"; mkdir -p "$sk1h_cfgdir_absent"
outSK1hAbsent=$(CLAUDE_CONFIG_DIR="$(winpath "$sk1h_cfgdir_absent")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1h_settings_dir")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK1hAbsent" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: hud wired + config file absent must NOT read green/n-a (got: $outSK1hAbsent)"
detailSK1hAbsent=$(echo "$outSK1hAbsent" | jq -e -r '.detail // ""')
grep -q "hud config missing" <<< "$detailSK1hAbsent" \
  || fail "settings-key verifyHudConfig: absent-config detail should name the missing hud config (got: $outSK1hAbsent)"

# RED: hud renderer wired, config present but missing display.customLineCommand -> degraded.
sk1h_cfgdir_nokey="$work/sk1h-cfg-nokey"; mkdir -p "$sk1h_cfgdir_nokey"
printf '{"display":{"showPromptCache":true}}' > "$sk1h_cfgdir_nokey/claude-hud.json"
outSK1hNoKey=$(CLAUDE_CONFIG_DIR="$(winpath "$sk1h_cfgdir_nokey")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1h_settings_dir")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK1hNoKey" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: hud config present without display.customLineCommand must NOT read green (got: $outSK1hNoKey)"

# GREEN control: hud renderer wired + config present with display.customLineCommand -> present.
sk1h_cfgdir_ok="$work/sk1h-cfg-ok"; mkdir -p "$sk1h_cfgdir_ok"
printf '{"display":{"customLineCommand":"echo hi","showPromptCache":true}}' > "$sk1h_cfgdir_ok/claude-hud.json"
outSK1hOk=$(CLAUDE_CONFIG_DIR="$(winpath "$sk1h_cfgdir_ok")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1h_settings_dir")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK1hOk" | jq -e '.actual == "present"' >/dev/null \
  || fail "settings-key verifyHudConfig: hud config present with display.customLineCommand should read present (got: $outSK1hOk)"
echo "ok: settings-key verifyHudConfig (wiring-statusline) — hud-wired + config missing/no customLineCommand degrades, present with customLineCommand reads present"

# RED: a malformed new-path config must not be silently
# skipped in favor of a valid legacy-path one -- the active override is
# broken and the probe must say so, never fall through to a healthy fallback.
sk1h_cfgdir_malformed="$work/sk1h-cfg-malformed"; mkdir -p "$sk1h_cfgdir_malformed/plugins/claude-hud"
printf '{not valid json' > "$sk1h_cfgdir_malformed/claude-hud.json"
printf '{"display":{"customLineCommand":"echo legacy"}}' > "$sk1h_cfgdir_malformed/plugins/claude-hud/config.json"
outSK1hMalformed=$(CLAUDE_CONFIG_DIR="$(winpath "$sk1h_cfgdir_malformed")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1h_settings_dir")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK1hMalformed" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: malformed new-path hud config must degrade, not fall through to a valid legacy config (got: $outSK1hMalformed)"
echo "ok: settings-key verifyHudConfig — malformed new-path config degrades even when a valid legacy-path config exists"

# The renderer merges the legacy plugins/claude-hud/config.json
# (base) under claude-hud.json (override); the probe must read the same merged view.
sk1h_probe() {
  CLAUDE_CONFIG_DIR="$(winpath "$1")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-statusline');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sk1h_settings_dir")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

# A: new-path file has other keys only, legacy file carries customLineCommand -> present.
sk1h_cfgdir_a="$work/sk1h-cfg-a"; mkdir -p "$sk1h_cfgdir_a/plugins/claude-hud"
printf '{"display":{"showPromptCache":true}}' > "$sk1h_cfgdir_a/claude-hud.json"
printf '{"display":{"customLineCommand":"echo legacy"}}' > "$sk1h_cfgdir_a/plugins/claude-hud/config.json"
outSK1hA=$(sk1h_probe "$sk1h_cfgdir_a")
echo "$outSK1hA" | jq -e '.actual == "present"' >/dev/null \
  || fail "settings-key verifyHudConfig: customLineCommand only in the legacy file must read present, the renderer merges both (got: $outSK1hA)"

# B: both files carry customLineCommand; merged view = override value wins, nested keys from both survive.
sk1h_cfgdir_b="$work/sk1h-cfg-b"; mkdir -p "$sk1h_cfgdir_b/plugins/claude-hud"
printf '{"display":{"customLineCommand":"","showPromptCache":true}}' > "$sk1h_cfgdir_b/plugins/claude-hud/config.json"
printf '{"display":{"customLineCommand":"echo override"}}' > "$sk1h_cfgdir_b/claude-hud.json"
outSK1hB=$(sk1h_probe "$sk1h_cfgdir_b")
echo "$outSK1hB" | jq -e '.actual == "present"' >/dev/null \
  || fail "settings-key verifyHudConfig: override customLineCommand must win over an empty legacy value (got: $outSK1hB)"
# Reverse: a blank override value replaces a healthy legacy one, exactly as the renderer does -> degraded.
sk1h_cfgdir_b2="$work/sk1h-cfg-b2"; mkdir -p "$sk1h_cfgdir_b2/plugins/claude-hud"
printf '{"display":{"customLineCommand":"echo legacy"}}' > "$sk1h_cfgdir_b2/plugins/claude-hud/config.json"
printf '{"display":{"customLineCommand":""}}' > "$sk1h_cfgdir_b2/claude-hud.json"
outSK1hB2=$(sk1h_probe "$sk1h_cfgdir_b2")
echo "$outSK1hB2" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: a blank override value replaces the legacy one (got: $outSK1hB2)"

# C: unparsable new-path file + healthy legacy file stays degraded (regression guard, true before the merge too).
sk1h_cfgdir_c="$work/sk1h-cfg-c"; mkdir -p "$sk1h_cfgdir_c/plugins/claude-hud"
printf '{not valid json' > "$sk1h_cfgdir_c/claude-hud.json"
printf '{"display":{"customLineCommand":"echo legacy"}}' > "$sk1h_cfgdir_c/plugins/claude-hud/config.json"
outSK1hC=$(sk1h_probe "$sk1h_cfgdir_c")
echo "$outSK1hC" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: unparsable new-path file must stay degraded (got: $outSK1hC)"
# C2: the legacy file unparsable under a healthy new-path file is just as broken.
sk1h_cfgdir_c2="$work/sk1h-cfg-c2"; mkdir -p "$sk1h_cfgdir_c2/plugins/claude-hud"
printf '{"display":{"customLineCommand":"echo new"}}' > "$sk1h_cfgdir_c2/claude-hud.json"
printf '{not valid json' > "$sk1h_cfgdir_c2/plugins/claude-hud/config.json"
outSK1hC2=$(sk1h_probe "$sk1h_cfgdir_c2")
echo "$outSK1hC2" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: unparsable legacy file must degrade too (got: $outSK1hC2)"
echo "ok: settings-key verifyHudConfig — legacy base merged under the new-path override, broken file never masked"

# A safe-key-only config beyond the renderer's nesting bound still degrades.
sk1h_cfgdir_deep="$work/sk1h-cfg-deep"; mkdir -p "$sk1h_cfgdir_deep"
sk1h_nested='true'
for _sk1h_level in 1 2 3 4 5 6 7 8; do
  sk1h_nested=$(printf '{"nested":%s}' "$sk1h_nested")
done
printf '{"extra":%s,"display":{"customLineCommand":"echo deep"}}' "$sk1h_nested" > "$sk1h_cfgdir_deep/claude-hud.json"
outSK1hDeep=$(sk1h_probe "$sk1h_cfgdir_deep")
echo "$outSK1hDeep" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: config nested nine levels deep must degrade (got: $outSK1hDeep)"
echo "ok: settings-key verifyHudConfig — nesting beyond the renderer bound degrades"

# A non-object legacy config must not be masked by a valid override.
sk1h_cfgdir_array="$work/sk1h-cfg-array"; mkdir -p "$sk1h_cfgdir_array/plugins/claude-hud"
printf '[]' > "$sk1h_cfgdir_array/plugins/claude-hud/config.json"
printf '{"display":{"customLineCommand":"echo override"}}' > "$sk1h_cfgdir_array/claude-hud.json"
outSK1hArray=$(sk1h_probe "$sk1h_cfgdir_array")
echo "$outSK1hArray" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyHudConfig: array legacy config under a valid override must degrade (got: $outSK1hArray)"
echo "ok: settings-key verifyHudConfig — non-object legacy config degrades despite valid override"

# Unsafe own keys invalidate the whole file, including unknown sections and arrays.
for sk1h_unsafe_key in __proto__ prototype constructor; do
  for sk1h_unsafe_shape in top display array; do
    for sk1h_unsafe_file in claude-hud.json plugins/claude-hud/config.json; do
      sk1h_cfgdir_unsafe="$work/sk1h-unsafe-$sk1h_unsafe_key-$sk1h_unsafe_shape-${sk1h_unsafe_file%%/*}"
      mkdir -p "$sk1h_cfgdir_unsafe/plugins/claude-hud"
      printf '{"display":{"customLineCommand":"echo safe"}}' > "$sk1h_cfgdir_unsafe/claude-hud.json"
      printf '{"display":{"customLineCommand":"echo safe"}}' > "$sk1h_cfgdir_unsafe/plugins/claude-hud/config.json"
      case "$sk1h_unsafe_shape" in
        top) printf '{"%s":{},"display":{"customLineCommand":"echo unsafe"}}' "$sk1h_unsafe_key" ;;
        display) printf '{"display":{"%s":{},"customLineCommand":"echo unsafe"}}' "$sk1h_unsafe_key" ;;
        array) printf '{"extra":[{"%s":{}}],"display":{"customLineCommand":"echo unsafe"}}' "$sk1h_unsafe_key" ;;
      esac > "$sk1h_cfgdir_unsafe/$sk1h_unsafe_file"
      outSK1hUnsafe=$(sk1h_probe "$sk1h_cfgdir_unsafe")
      echo "$outSK1hUnsafe" | jq -e '.actual == "degraded"' >/dev/null \
        || fail "settings-key verifyHudConfig: $sk1h_unsafe_key in $sk1h_unsafe_shape of $sk1h_unsafe_file must degrade (got: $outSK1hUnsafe)"
    done
  done
done
echo "ok: settings-key verifyHudConfig — 18 unsafe-key cases degrade in either config file"

# ── settings-key: simple non-dotted key + verifyPluginSet (claude-plugins-pluginSet) ──
# a non-empty enabledPlugins map used to read green regardless
# of whether it matched the recorded pluginSet or was actually installed.
# repoRoot is a SYNTHETIC sandbox carrying its own docs/setup/settings-
# template.json (mirrors the repoRoot-relative jira-cli-dist-build fixture
# above), never the real checkout's template. HOME is threaded through
# ctx.env (same seam mcp-registered's .claude.json resolution uses), never
# the real ~/.claude/plugins/installed_plugins.json.
sk2_repo="$work/sk2-repo"; mkdir -p "$sk2_repo/docs/setup"
printf '{"enabledPlugins":{"foo@bar":true,"off@bar":false}}' > "$sk2_repo/docs/setup/settings-template.json"
sk2_home="$work/sk2-home"; mkdir -p "$sk2_home/.claude/plugins"
sk2_foo_installpath="$work/sk2-cache/foo"; mkdir -p "$sk2_foo_installpath"
sk2_foo_installpath_w="$(winpath "$sk2_foo_installpath")"
printf '{"version":2,"plugins":{"foo@bar":[{"scope":"user","installPath":"%s"}]}}' "$sk2_foo_installpath_w" > "$sk2_home/.claude/plugins/installed_plugins.json"
sk2_home_w="$(winpath "$sk2_home")"

# a ledger entry with a non-empty
# array used to be enough, regardless of whether its installPath still
# exists on disk, or whether the entry belongs to a DIFFERENT project.
sk2_home_stale="$work/sk2-home-stale"; mkdir -p "$sk2_home_stale/.claude/plugins"
printf '{"version":2,"plugins":{"foo@bar":[{"scope":"user","installPath":"%s"}]}}' "$(winpath "$work/sk2-cache/gone")" > "$sk2_home_stale/.claude/plugins/installed_plugins.json"
sk2_home_stale_w="$(winpath "$sk2_home_stale")"
sk2_home_otherproject="$work/sk2-home-otherproject"; mkdir -p "$sk2_home_otherproject/.claude/plugins"
printf '{"version":2,"plugins":{"foo@bar":[{"scope":"project","projectPath":"%s","installPath":"%s"}]}}' "$(winpath "$work/sk2-some-other-project")" "$sk2_foo_installpath_w" > "$sk2_home_otherproject/.claude/plugins/installed_plugins.json"
sk2_home_otherproject_w="$(winpath "$sk2_home_otherproject")"

sk2_present="$work/sk2-present"; mkdir -p "$sk2_present/.claude"
printf '{"enabledPlugins":{"foo@bar":true}}' > "$sk2_present/.claude/settings.json"
sk2_absent="$work/sk2-absent"; mkdir -p "$sk2_absent/.claude"
printf '{"enabledPlugins":{}}' > "$sk2_absent/.claude/settings.json"
sk2_mismatch="$work/sk2-mismatch"; mkdir -p "$sk2_mismatch/.claude"
printf '{"enabledPlugins":{"foo@bar":true,"extra@nope":true}}' > "$sk2_mismatch/.claude/settings.json"
sk2_uninstalled="$work/sk2-uninstalled"; mkdir -p "$sk2_uninstalled/.claude"
printf '{"enabledPlugins":{"foo@bar":true}}' > "$sk2_uninstalled/.claude/settings.json"
sk2_home_empty="$work/sk2-home-empty"; mkdir -p "$sk2_home_empty/.claude/plugins"
printf '{"version":2,"plugins":{}}' > "$sk2_home_empty/.claude/plugins/installed_plugins.json"
sk2_home_empty_w="$(winpath "$sk2_home_empty")"

outSK2p=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_w' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$(winpath "$sk2_present")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK2p" | jq -e '.actual == "present"' >/dev/null || fail "settings-key simple key + verifyPluginSet, matching+installed: (got: $outSK2p)"
outSK2a=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_w' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$(winpath "$sk2_absent")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK2a" | jq -e '.actual == "absent"' >/dev/null || fail "settings-key simple key absent (empty object): (got: $outSK2a)"
sk2_home_layer="$work/sk2-home-layer"; mkdir -p "$sk2_home_layer/.claude/plugins"
printf '{"version":2,"plugins":{"foo@bar":[{"scope":"user","installPath":"%s"}],"other@x":[{"scope":"user","installPath":"%s"}]}}' "$sk2_foo_installpath_w" "$sk2_foo_installpath_w" > "$sk2_home_layer/.claude/plugins/installed_plugins.json"
printf '{"enabledPlugins":{"foo@bar":true}}' > "$sk2_home_layer/.claude/settings.json"
sk2_home_layer_w="$(winpath "$sk2_home_layer")"
sk2_other="$work/sk2-other"; mkdir -p "$sk2_other/.claude"
printf '{"enabledPlugins":{"other@x":true}}' > "$sk2_other/.claude/settings.json"
sk2_off="$work/sk2-off"; mkdir -p "$sk2_off/.claude"
printf '{"enabledPlugins":{"foo@bar":false}}' > "$sk2_off/.claude/settings.json"
sk2_layer_probe() {
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_layer_w' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$(winpath "$1")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}
outSK2layer=$(sk2_layer_probe "$sk2_other")
echo "$outSK2layer" | jq -e '.actual == "present"' >/dev/null \
  || fail "settings-key verifyPluginSet: a project map naming one unrelated plugin must inherit the user layer's plugins (got: $outSK2layer)"
outSK2layeroff=$(sk2_layer_probe "$sk2_off")
echo "$outSK2layeroff" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyPluginSet: a project false must beat the user layer's true (got: $outSK2layeroff)"
echo "ok: settings-key verifyPluginSet — enabledPlugins merge per plugin id across layers; a higher false wins"
# RED: enabledPlugins that does not match the recorded pluginSet must not read green.
outSK2mismatch=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_w' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$(winpath "$sk2_mismatch")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK2mismatch" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyPluginSet: a set that does not match the recorded pluginSet must NOT read green (got: $outSK2mismatch)"
# RED: enabledPlugins naming a plugin that is not installed must not read green.
outSK2uninstalled=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_empty_w' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$(winpath "$sk2_uninstalled")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK2uninstalled" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyPluginSet: a matching set that is not actually installed must NOT read green (got: $outSK2uninstalled)"
# RED: a ledger entry naming an installPath that no longer exists on disk must not read green.
outSK2stale=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_stale_w' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$(winpath "$sk2_present")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK2stale" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyPluginSet: a ledger entry whose installPath no longer exists must NOT read green (got: $outSK2stale)"
# RED: a ledger entry recorded for a DIFFERENT project must not satisfy this project's probe.
outSK2otherproject=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_otherproject_w' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$(winpath "$sk2_present")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK2otherproject" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "settings-key verifyPluginSet: a project-scope ledger entry for a DIFFERENT project must NOT satisfy this one (got: $outSK2otherproject)"
# a marketplace registered under a different source than the
# template's (the station's obsidian-skills case) reads degraded with the
# remedy, not green and not absent; a matching source stays present.
sk2_drift_repo="$work/sk2-drift-repo"; mkdir -p "$sk2_drift_repo/docs/setup"
printf '{"enabledPlugins":{"foo@bar":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"url","url":"https://github.com/kepano/obsidian-skills.git"}}}}' > "$sk2_drift_repo/docs/setup/settings-template.json"
sk2_drift="$work/sk2-drift"; mkdir -p "$sk2_drift/.claude"
printf '{"enabledPlugins":{"foo@bar":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"github","repo":"someone-else/obsidian-skills"}}}}' > "$sk2_drift/.claude/settings.json"
# a github shorthand equals the https github.com url for the SAME repo
# (no drift); a directory source for it is still drift.
sk2_equal="$work/sk2-equal"; mkdir -p "$sk2_equal/.claude"
printf '{"enabledPlugins":{"foo@bar":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"github","repo":"kepano/obsidian-skills"}}}}' > "$sk2_equal/.claude/settings.json"
sk2_dir="$work/sk2-dir"; mkdir -p "$sk2_dir/.claude"
printf '{"enabledPlugins":{"foo@bar":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"directory","path":"/opt/kepano/obsidian-skills"}}}}' > "$sk2_dir/.claude/settings.json"
# the same string under a different source type is still drift.
sk2_typeonly="$work/sk2-typeonly"; mkdir -p "$sk2_typeonly/.claude"
printf '{"enabledPlugins":{"foo@bar":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"directory","path":"https://github.com/kepano/obsidian-skills.git"}}}}' > "$sk2_typeonly/.claude/settings.json"
sk2_nodrift="$work/sk2-nodrift"; mkdir -p "$sk2_nodrift/.claude"
printf '{"enabledPlugins":{"foo@bar":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"url","url":"https://github.com/kepano/obsidian-skills.git"}}}}' > "$sk2_nodrift/.claude/settings.json"
for sk2_case in drift nodrift equal dir typeonly; do
  sk2_case_target="$work/sk2-$sk2_case"
  outSK2d=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_w' });
const ctx = { repoRoot: '$(winpath "$sk2_drift_repo")', targetPath: '$(winpath "$sk2_case_target")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
  if [ "$sk2_case" = drift ] || [ "$sk2_case" = dir ] || [ "$sk2_case" = typeonly ]; then
    echo "$outSK2d" | jq -e '.actual == "degraded" and (.detail | contains("obsidian-skills") and contains("source drift") and contains("claude plugin marketplace remove obsidian-skills"))' >/dev/null \
      || fail "settings-key verifyPluginSet: a marketplace source mismatch must read degraded with the remedy (got: $outSK2d)"
  else
    echo "$outSK2d" | jq -e '.actual == "present"' >/dev/null \
      || fail "settings-key verifyPluginSet: a matching marketplace source must stay present (got: $outSK2d)"
  fi
done
# A missing install must not hide the drift remedy (CR: drift is checked before
# the not-installed return).
outSK2dn=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_otherproject_w' });
const ctx = { repoRoot: '$(winpath "$sk2_drift_repo")', targetPath: '$(winpath "$sk2_drift")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK2dn" | jq -e '.actual == "degraded" and (.detail | contains("not installed") and contains("source drift") and contains("claude plugin marketplace remove obsidian-skills"))' >/dev/null \
  || fail "settings-key verifyPluginSet: a not-installed plugin plus a marketplace drift must report both (got: $outSK2dn)"
sk2_home_layers="$work/sk2-home-layers"; mkdir -p "$sk2_home_layers/.claude/plugins"
printf '{"version":2,"plugins":{"foo@bar":[{"scope":"user","installPath":"%s"}],"other@x":[{"scope":"user","installPath":"%s"}]}}' "$sk2_foo_installpath_w" "$sk2_foo_installpath_w" > "$sk2_home_layers/.claude/plugins/installed_plugins.json"
printf '{"enabledPlugins":{"foo@bar":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"github","repo":"someone-else/obsidian-skills"}}}}' > "$sk2_home_layers/.claude/settings.json"
sk2_home_layers_w="$(winpath "$sk2_home_layers")"
sk2_layer_proj="$work/sk2-layer-proj"; mkdir -p "$sk2_layer_proj/.claude"
printf '{"enabledPlugins":{"other@x":true}}' > "$sk2_layer_proj/.claude/settings.json"
sk2_layer_projfix="$work/sk2-layer-projfix"; mkdir -p "$sk2_layer_projfix/.claude"
printf '{"enabledPlugins":{"other@x":true},"extraKnownMarketplaces":{"obsidian-skills":{"source":{"source":"url","url":"https://github.com/kepano/obsidian-skills.git"}}}}' > "$sk2_layer_projfix/.claude/settings.json"
for sk2_lcase in proj projfix; do
  outSK2l=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$sk2_home_layers_w' });
const ctx = { repoRoot: '$(winpath "$sk2_drift_repo")', targetPath: '$(winpath "$work/sk2-layer-$sk2_lcase")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
  if [ "$sk2_lcase" = proj ]; then
    echo "$outSK2l" | jq -e '.actual == "degraded" and (.detail | contains("obsidian-skills") and contains("source drift"))' >/dev/null \
      || fail "settings-key verifyPluginSet: a wrong marketplace source in the user settings must read degraded when the project settings enable another plugin (got: $outSK2l)"
  else
    echo "$outSK2l" | jq -e '.actual == "present"' >/dev/null \
      || fail "settings-key verifyPluginSet: a project marketplace entry with the right source must win over the user's wrong one (got: $outSK2l)"
  fi
done
echo "ok: settings-key simple non-dotted key + verifyPluginSet (claude-plugins-pluginSet) — present/absent, mismatch + not-installed degrade, stale installPath + wrong-project scope degrade"

# ── settings-key: verifyPluginSet path normalization, directory-only
#    installPath, and the recorded set as a FLOOR ───────────
# Same template ($sk2_repo: foo@bar true, off@bar false → recordedSet
# [foo@bar]) and node/manifest plumbing as the block above. Ledger JSON is
# written via node/JSON.stringify rather than printf so the backslash
# fixture (b) round-trips through real JSON escaping instead of hand-quoted
# bash.
sk4_target="$work/sk4-target"; mkdir -p "$sk4_target/.claude"
printf '{"enabledPlugins":{"foo@bar":true}}' > "$sk4_target/.claude/settings.json"
sk4_target_w="$(winpath "$sk4_target")"
sk4_cache_foo="$work/sk4-cache/foo"; mkdir -p "$sk4_cache_foo"
sk4_cache_foo_w="$(winpath "$sk4_cache_foo")"
sk4_cache_baz="$work/sk4-cache/baz"; mkdir -p "$sk4_cache_baz"
sk4_cache_baz_w="$(winpath "$sk4_cache_baz")"
sk4_cache_regularfile="$work/sk4-cache/regularfile"; printf 'not a directory' > "$sk4_cache_regularfile"
sk4_cache_regularfile_w="$(winpath "$sk4_cache_regularfile")"

write_sk4_ledger() {
  # $1 home dir, $2 projectPath for foo@bar's entry, $3 installPath for
  # foo@bar's entry, $4 optional extra plugin id, $5 optional extra
  # plugin's installPath ('' = omit the extra entry entirely).
  mkdir -p "$1/.claude/plugins"
  "$node_bin" -e "
const fs = require('fs');
const plugins = { 'foo@bar': [{ scope: 'project', projectPath: process.argv[1], installPath: process.argv[2] }] };
if (process.argv[3]) {
  plugins[process.argv[3]] = [{ scope: 'project', projectPath: process.argv[1], installPath: process.argv[4] }];
}
fs.writeFileSync(process.argv[5], JSON.stringify({ version: 2, plugins }));
" "$2" "$3" "${4:-}" "${5:-}" "$1/.claude/plugins/installed_plugins.json"
}

run_sk4() {
  # $1 HOME dir, $2 targetPath, $3 enabledPlugins JSON for sk4_target's
  # settings.json (defaults to the file written above if empty).
  if [ -n "${3:-}" ]; then printf '%s' "$3" > "$sk4_target/.claude/settings.json"; fi
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'claude-plugins-pluginSet');
const env = Object.assign({}, process.env, { HOME: '$(winpath "$1")' });
const ctx = { repoRoot: '$(winpath "$sk2_repo")', targetPath: '$2', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
  printf '{"enabledPlugins":{"foo@bar":true}}' > "$sk4_target/.claude/settings.json"
}

# (a) RED: projectPath carries a trailing separator the targetPath lacks.
# A raw string compare degrades a valid project-scope install.
sk4_home_a="$work/sk4-home-a"
write_sk4_ledger "$sk4_home_a" "${sk4_target_w}/" "$sk4_cache_foo_w"
outSK4a=$(run_sk4 "$sk4_home_a" "$sk4_target_w")
echo "$outSK4a" | jq -e '.actual == "present"' >/dev/null \
  || fail "verifyPluginSet: projectPath with a trailing separator the targetPath lacks must still match (got: $outSK4a)"

# (b) RED: the identical path, spelled with backslashes in the ledger vs
# forward slashes in targetPath, a separator difference, not a real
# project-path mismatch.
sk4_target_backslash=$("$node_bin" -e "console.log(process.argv[1].split('/').join('\\\\'))" "$sk4_target_w")
sk4_home_b="$work/sk4-home-b"
write_sk4_ledger "$sk4_home_b" "$sk4_target_backslash" "$sk4_cache_foo_w"
outSK4b=$(run_sk4 "$sk4_home_b" "$sk4_target_w")
echo "$outSK4b" | jq -e '.actual == "present"' >/dev/null \
  || fail "verifyPluginSet: projectPath spelled with backslashes must still match a forward-slash targetPath (got: $outSK4b)"

# (c) control: a genuinely different project path must still degrade,
# unchanged before and after the fix.
sk4_home_c="$work/sk4-home-c"
write_sk4_ledger "$sk4_home_c" "$(winpath "$work/sk4-some-other-project")" "$sk4_cache_foo_w"
outSK4c=$(run_sk4 "$sk4_home_c" "$sk4_target_w")
echo "$outSK4c" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "verifyPluginSet control: a genuinely different project path must NOT satisfy this one (got: $outSK4c)"

# (d) RED: installPath resolves to a regular FILE, not a directory.
# fs.existsSync() alone cannot tell the two apart.
sk4_home_d="$work/sk4-home-d"
write_sk4_ledger "$sk4_home_d" "$sk4_target_w" "$sk4_cache_regularfile_w"
outSK4d=$(run_sk4 "$sk4_home_d" "$sk4_target_w")
echo "$outSK4d" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "verifyPluginSet: a regular-file installPath must NOT read as installed (got: $outSK4d)"

# (e) RED: an EXTRA enabled plugin beyond the recorded set, which IS
# installed, must stay present (the template is a floor, not an exact
# match (chief ruling)) and must be named in the detail.
sk4_home_e="$work/sk4-home-e"
write_sk4_ledger "$sk4_home_e" "$sk4_target_w" "$sk4_cache_foo_w" "baz@qux" "$sk4_cache_baz_w"
outSK4e=$(run_sk4 "$sk4_home_e" "$sk4_target_w" '{"enabledPlugins":{"foo@bar":true,"baz@qux":true}}')
echo "$outSK4e" | jq -e '.actual == "present"' >/dev/null \
  || fail "verifyPluginSet: an installed EXTRA plugin beyond the recorded floor must stay present (got: $outSK4e)"
echo "$outSK4e" | jq -e '.detail | contains("baz@qux")' >/dev/null \
  || fail "verifyPluginSet: an EXTRA plugin must be named in the detail (got: $outSK4e)"

# (f) RED: an EXTRA enabled plugin that is NOT installed must still
# degrade: the floor relaxation never skips the installed-ledger check.
sk4_home_f="$work/sk4-home-f"
write_sk4_ledger "$sk4_home_f" "$sk4_target_w" "$sk4_cache_foo_w"
outSK4f=$(run_sk4 "$sk4_home_f" "$sk4_target_w" '{"enabledPlugins":{"foo@bar":true,"baz@qux":true}}')
echo "$outSK4f" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "verifyPluginSet: an EXTRA plugin that is not installed must still degrade (got: $outSK4f)"

# (g)+(h) RED: both regressions below assume
# sk4_target_w is a genuine POSIX path (no drive letter) so that an embedded
# backslash is unambiguously a literal filename BYTE, not a separator. On a
# real Windows-native run winpath()/cygpath already hands back a
# drive-letter-shaped path (e.g. 'C:/Users/...'), where ANY backslash is a
# valid separator and swapping it changes nothing about the resolved
# directory -- "present" would then be the correct answer, not "degraded"
# (panel Important codex-1). Skip both in that case instead of asserting a
# result that would legitimately be wrong there.
case "$sk4_target_w" in
  [A-Za-z]:*)
    echo "skip: verifyPluginSet mixed-separator/trailing-backslash collision guards (g)+(h) — sk4_target_w ($sk4_target_w) is already drive-letter-shaped; these regressions target a POSIX literal-backslash-byte scenario that cannot occur on a native Windows path"
    ;;
  *)
    # (g) RED: a projectPath that mixes a literal
    # backslash with a real forward slash is a POSIX path with a backslash
    # BYTE in a filename, not a Windows path. Treating any-backslash as
    # evidence of Windows shape would swap that byte for '/' and collapse a
    # genuinely different directory onto the real target, letting another
    # project's ledger entry satisfy this scope check.
    sk4_target_collision=$("$node_bin" -e "const p=process.argv[1]; const i=p.lastIndexOf('/'); console.log(p.slice(0,i)+'\\\\'+p.slice(i+1));" "$sk4_target_w")
    sk4_home_g="$work/sk4-home-g"
    write_sk4_ledger "$sk4_home_g" "$sk4_target_collision" "$sk4_cache_foo_w"
    outSK4g=$(run_sk4 "$sk4_home_g" "$sk4_target_w")
    echo "$outSK4g" | jq -e '.actual == "degraded"' >/dev/null \
      || fail "verifyPluginSet: a mixed-separator projectPath (has both '/' and a literal '\\') must NOT collapse onto the real target (got: $outSK4g)"

    # (h) RED: a projectPath with a
    # literal trailing backslash BYTE (the path also contains forward
    # slashes, so it is not Windows-shaped) must not collapse onto the same
    # directory without that trailing byte. The old unconditional
    # trailing-separator trim stripped it regardless of path shape.
    sk4_target_trailing_bs=$("$node_bin" -e "console.log(process.argv[1] + '\\\\')" "$sk4_target_w")
    sk4_home_h="$work/sk4-home-h"
    write_sk4_ledger "$sk4_home_h" "$sk4_target_trailing_bs" "$sk4_cache_foo_w"
    outSK4h=$(run_sk4 "$sk4_home_h" "$sk4_target_w")
    echo "$outSK4h" | jq -e '.actual == "degraded"' >/dev/null \
      || fail "verifyPluginSet: a projectPath with a literal trailing backslash byte must NOT collapse onto the same target without it (got: $outSK4h)"
    ;;
esac

# (i) RED: an empty projectPath must never match. node's
# path.resolve('') is the process cwd, so a malformed ledger entry with
# projectPath "" would satisfy the scope check whenever the probe runs
# from inside the target directory. Run node with cwd = the target so the
# collision is live.
sk4_home_i="$work/sk4-home-i"
write_sk4_ledger "$sk4_home_i" "" "$sk4_cache_foo_w"
outSK4i=$(cd "$sk4_target" && run_sk4 "$sk4_home_i" "$sk4_target_w")
echo "$outSK4i" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "verifyPluginSet: an empty projectPath must NOT match a targetPath equal to the cwd (got: $outSK4i)"

# (j) a whitespace-only projectPath is just as malformed and must never match.
sk4_home_j="$work/sk4-home-j"
write_sk4_ledger "$sk4_home_j" "   " "$sk4_cache_foo_w"
outSK4j=$(cd "$sk4_target" && run_sk4 "$sk4_home_j" "$sk4_target_w")
echo "$outSK4j" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "verifyPluginSet: a whitespace-only projectPath must NOT match (got: $outSK4j)"

echo "ok: settings-key verifyPluginSet (claude-plugins-pluginSet) — trailing-separator + backslash projectPath normalization, directory-only installPath, extra-plugins-are-a-floor, mixed-separator + trailing-backslash collision guards, empty/whitespace projectPath never matches"

# ── settings-key: .env ALL-keys-required union (jira-env-keys) ────────────
# Resolves against repoRoot for BOTH scopes (CLAUDE.md / adopt.sh
# fill_env_core convention), proven by using scope 'user' here too.
sk3_repo_present="$work/sk3-repo-present"; mkdir -p "$sk3_repo_present"
cat > "$sk3_repo_present/.env" <<'ENV'
JIRA_BASE_URL=https://example.atlassian.net
JIRA_EMAIL=me@example.com
JIRA_API_TOKEN=tok123
JIRA_PROJECT_KEY=HIMMEL
ENV
sk3_repo_missing="$work/sk3-repo-missing"; mkdir -p "$sk3_repo_missing"
cat > "$sk3_repo_missing/.env" <<'ENV'
JIRA_BASE_URL=https://example.atlassian.net
JIRA_EMAIL=me@example.com
JIRA_PROJECT_KEY=HIMMEL
ENV
# an empty HOME for every jira-env-keys row: the probe also reads
# $HOME/.himmel/himmel.conf, and these rows must never see the operator's own.
sk3_home="$work/sk3-home"; mkdir -p "$sk3_home"

outSK3p=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'jira-env-keys');
const ctx = { repoRoot: '$(winpath "$sk3_repo_present")', targetPath: '$repo_root_w', scope: 'project', env: { ...process.env, HOME: '$(winpath "$sk3_home")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK3p" | jq -e '.actual == "present"' >/dev/null || fail "settings-key .env all-keys present: (got: $outSK3p)"
outSK3a=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'jira-env-keys');
const ctx = { repoRoot: '$(winpath "$sk3_repo_missing")', targetPath: '$repo_root_w', scope: 'user', env: { ...process.env, HOME: '$(winpath "$sk3_home")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSK3a" | jq -e '.actual == "absent"' >/dev/null || fail "settings-key .env missing-one-key absent: (got: $outSK3a)"
echo "$outSK3a" | jq -e '.detail | contains("JIRA_API_TOKEN")' >/dev/null \
  || fail "settings-key .env absent detail should name the missing key JIRA_API_TOKEN (got: $outSK3a)"
echo "ok: settings-key .env ALL-keys-required (jira-env-keys), resolves against repoRoot for both scopes"

# The Jira CLI reads JIRA_EMAIL and JIRA_PROJECT_KEY from
# $HOME/.himmel/himmel.conf (then himmel.conf.local first), so an .env without
# them is a working setup. The conf fixture is the real himmel.conf shape.
sk3_conf_repo="$work/sk3-conf-repo"; mkdir -p "$sk3_conf_repo"
cat > "$sk3_conf_repo/.env" <<'ENV'
JIRA_BASE_URL=https://example.atlassian.net
JIRA_API_TOKEN=tok123
ENV
sk3_conf_home="$work/sk3-conf-home"; mkdir -p "$sk3_conf_home/.himmel"
cat > "$sk3_conf_home/.himmel/himmel.conf" <<'CONF'
TRACKER=jira
TICKET_ID_REQUIRED=1
HIMMEL_WHERE_ARE_WE=1
USER_SLUG=someone
JIRA_EMAIL=me@example.com
JIRA_PROJECT_KEY=HIMMEL
JIRA_CLOUD_ID=00000000-0000-0000-0000-000000000000
JIRA_PROJECTS=HIMMEL,LUNA
CONF
sk3_confhalf_home="$work/sk3-confhalf-home"; mkdir -p "$sk3_confhalf_home/.himmel"
printf 'JIRA_EMAIL=me@example.com\n' > "$sk3_confhalf_home/.himmel/himmel.conf"
sk3_conf_probe() {  # sk3_conf_probe <repo dir> <home dir> -> prints the probe JSON
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'jira-env-keys');
const ctx = { repoRoot: '$(winpath "$1")', targetPath: '$repo_root_w', scope: 'project', env: { ...process.env, HOME: '$(winpath "$2")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}
out=$(sk3_conf_probe "$sk3_conf_repo" "$sk3_conf_home")
echo "$out" | jq -e '.actual == "present"' >/dev/null \
  || fail "JIRA_EMAIL/JIRA_PROJECT_KEY in ~/.himmel/himmel.conf must satisfy jira-env-keys (got: $out)"
out=$(sk3_conf_probe "$sk3_conf_repo" "$sk3_confhalf_home")
echo "$out" | jq -e '.actual == "absent" and (.detail | contains("JIRA_PROJECT_KEY")) and (.detail | contains("JIRA_EMAIL") | not)' >/dev/null \
  || fail "a himmel.conf holding only JIRA_EMAIL must still name JIRA_PROJECT_KEY as missing (got: $out)"
echo "ok: HIMMEL-7712 jira-env-keys reads JIRA_EMAIL and JIRA_PROJECT_KEY from ~/.himmel/himmel.conf"

# JIRA_BASE_URL is a CONFIG_KEYS member in client.ts too, so the URL held only
# in himmel.conf is a working setup; the URL nowhere is still missing.
sk3_url_repo="$work/sk3-url-repo"; mkdir -p "$sk3_url_repo"
printf 'JIRA_API_TOKEN=tok123\n' > "$sk3_url_repo/.env"
sk3_url_home="$work/sk3-url-home"; mkdir -p "$sk3_url_home/.himmel"
cat > "$sk3_url_home/.himmel/himmel.conf" <<'CONF'
JIRA_BASE_URL=https://example.atlassian.net
JIRA_EMAIL=me@example.com
JIRA_PROJECT_KEY=HIMMEL
CONF
out=$(sk3_conf_probe "$sk3_url_repo" "$sk3_url_home")
echo "$out" | jq -e '.actual == "present"' >/dev/null \
  || fail "JIRA_BASE_URL only in ~/.himmel/himmel.conf must satisfy jira-env-keys (got: $out)"
out=$(sk3_conf_probe "$sk3_url_repo" "$sk3_conf_home")
echo "$out" | jq -e '.actual == "absent" and (.detail | contains("JIRA_BASE_URL"))' >/dev/null \
  || fail "JIRA_BASE_URL in neither .env nor himmel.conf must still read missing (got: $out)"
echo "ok: HIMMEL-8690 jira-env-keys reads JIRA_BASE_URL from ~/.himmel/himmel.conf; absent everywhere stays missing"

# `cleanAbsence` marks a jira-env-keys that was NEVER set up (no
# .env at all, or an .env defining none of the four keys) so status-report can
# read it as opt-in. A half-filled .env, a key defined but empty, and an .env
# that exists but cannot be read are real faults and must NOT carry the flag.
sk3_none="$work/sk3-none"; mkdir -p "$sk3_none"                 # no .env at all
sk3_unrelated="$work/sk3-unrelated"; mkdir -p "$sk3_unrelated"  # .env, none of the keys
printf 'FOO=bar\n# JIRA_EMAIL=commented\n' > "$sk3_unrelated/.env"
sk3_emptykey="$work/sk3-emptykey"; mkdir -p "$sk3_emptykey"     # a key defined but empty
printf 'JIRA_EMAIL=\n' > "$sk3_emptykey/.env"
sk3_unreadable="$work/sk3-unreadable"; mkdir -p "$sk3_unreadable/.env"  # .env is a directory (EISDIR)
sk3_clean_flag() {  # sk3_clean_flag <repo dir> -> prints the probe JSON
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'jira-env-keys');
const ctx = { repoRoot: '$(winpath "$1")', targetPath: '$repo_root_w', scope: 'project', env: { ...process.env, HOME: '$(winpath "$sk3_home")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}
for d in sk3_none sk3_unrelated; do
  out=$(sk3_clean_flag "$work/${d//_/-}")
  echo "$out" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
    || fail "jira-env-keys never set up ($d) must be absent + cleanAbsence (got: $out)"
done
for d in sk3-repo-missing sk3-emptykey sk3-unreadable; do
  out=$(sk3_clean_flag "$work/$d")
  echo "$out" | jq -e '.actual == "absent" and (has("cleanAbsence") | not)' >/dev/null \
    || fail "jira-env-keys $d is a real fault and must NOT carry cleanAbsence (got: $out)"
done
echo "ok: HIMMEL-3307 jira-env-keys cleanAbsence — never-set-up only; partial/empty/unreadable .env stay a plain absent"

# ── settings-hooks: present (3/3) / degraded (1/3) / absent (0) ────────────
sh_present="$work/sh-present"; mkdir -p "$sh_present/.claude"
cat > "$sh_present/.claude/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[
  {"matcher":"Bash","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/auto-approve-safe-bash.sh\""}]},
  {"matcher":"Edit","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/block-edit-on-main.sh\""}]},
  {"matcher":"Read","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/block-read-secrets.sh\""}]}
]}}
JSON
sh_degraded="$work/sh-degraded"; mkdir -p "$sh_degraded/.claude"
cat > "$sh_degraded/.claude/settings.json" <<'JSON'
{"hooks":{"PreToolUse":[
  {"matcher":"Bash","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/auto-approve-safe-bash.sh\""}]}
]}}
JSON
sh_absent="$work/sh-absent"; mkdir -p "$sh_absent/.claude"
printf '{"hooks":{"PreToolUse":[]}}' > "$sh_absent/.claude/settings.json"

outSHp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-pretooluse');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sh_present")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSHp" | jq -e '.actual == "present"' >/dev/null || fail "settings-hooks present (3/3): (got: $outSHp)"
echo "$outSHp" | jq -e '.detail | contains("permissions.allow: 0 entries") and contains("intentional") and contains("auto-approve-safe-bash")' >/dev/null \
  || fail "settings-hooks present detail must state the empty permissions.allow is intentional (got: $outSHp)"
echo "$outSHp" | jq -e '.detail | (contains("ships none") | not) and contains("install writes none") and contains("reference content")' >/dev/null \
  || fail "settings-hooks present detail must say what the install writes, not that the template ships none (got: $outSHp)"
outSHd=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-pretooluse');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sh_degraded")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSHd" | jq -e '.actual == "degraded"' >/dev/null || fail "settings-hooks degraded (1/3): (got: $outSHd)"
echo "$outSHd" | jq -e '.detail | contains("block-edit-on-main")' >/dev/null \
  || fail "settings-hooks degraded detail should name a missing marker (got: $outSHd)"
outSHa=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-pretooluse');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$sh_absent")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSHa" | jq -e '.actual == "absent"' >/dev/null || fail "settings-hooks absent (0/3): (got: $outSHa)"
echo "ok: settings-hooks (wiring-pretooluse) present/degraded/absent"

# User scope, no user-layer markers, the project layer (the checkout's
# .claude/settings.json) wires the whole trio -> present (not red), and the detail says
# wiring the user layer too runs each guard twice (doctor C81).
sh_uhome="$work/sh-uhome"; mkdir -p "$sh_uhome/.claude"
printf '{}' > "$sh_uhome/.claude/settings.json"
sh_user_probe() { # <repoRoot dir> <user HOME dir>
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'wiring-pretooluse');
const ctx = { repoRoot: '$(winpath "$1")', targetPath: '$(winpath "$2")', scope: 'user', env: { ...process.env, HOME: '$(winpath "$2")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}
outSHu=$(sh_user_probe "$sh_present" "$sh_uhome")
echo "$outSHu" | jq -e '.actual == "present"' >/dev/null \
  || fail "user scope, empty user layer, project layer wires the trio must read present (got: $outSHu)"
echo "$outSHu" | jq -e '.detail | contains("project") and contains("C81")' >/dev/null \
  || fail "the present detail must name the project layer and the C81 double-wiring cost (got: $outSHu)"
outSHb=$(sh_user_probe "$sh_absent" "$sh_uhome")
echo "$outSHb" | jq -e '.actual == "absent"' >/dev/null \
  || fail "user scope, empty user layer, no project trio must stay absent (got: $outSHb)"
outSHc=$(sh_user_probe "$sh_present" "$sh_degraded")
echo "$outSHc" | jq -e '.actual == "present" and (.detail | contains("project") and contains("C81"))' >/dev/null \
  || fail "a partial user layer reads present when the project wires the trio (got: $outSHc)"
outSHg=$(sh_user_probe "$sh_absent" "$sh_degraded")
echo "$outSHg" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "a partial user layer stays degraded when the project does NOT wire the trio (got: $outSHg)"
sh_corrupt="$work/sh-corrupt"; mkdir -p "$sh_corrupt/.claude"
printf '{not json' > "$sh_corrupt/.claude/settings.json"
outSHd=$(sh_user_probe "$sh_present" "$sh_corrupt")
echo "$outSHd" | jq -e '.actual == "absent"' >/dev/null \
  || fail "an unparseable user layer is a fault, never hidden by the project layer (got: $outSHd)"
sh_nofile="$work/sh-nofile"; mkdir -p "$sh_nofile"
outSHe=$(sh_user_probe "$sh_present" "$sh_nofile")
echo "$outSHe" | jq -e '.actual == "present" and (.detail | contains("C81"))' >/dev/null \
  || fail "a missing user settings file with the project layer wiring the trio must read present (got: $outSHe)"
outSHf=$(sh_user_probe "$sh_absent" "$sh_nofile")
echo "$outSHf" | jq -e '.actual == "absent"' >/dev/null \
  || fail "a missing user settings file with no project trio must stay absent (got: $outSHf)"
echo "ok: HIMMEL-8163 settings-hooks user scope — the project layer owning the trio reads present with the C81 note"

# ── cmd:has_qmd (qmd-binary) ────────────────────────────────────────────────
hq_present_stub="$work/hq-present-bin"; mkdir -p "$hq_present_stub"
pathHQpresent=$(build_path "$hq_present_stub" bash git jq -- bun)
cat > "$hq_present_stub/qmd" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$hq_present_stub/qmd"

outHQp=$(PATH="$pathHQpresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'qmd-binary');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHQp" | jq -e '.actual == "present"' >/dev/null || fail "cmd:has_qmd present: (got: $outHQp)"

hq_absent_stub="$work/hq-absent-bin"; mkdir -p "$hq_absent_stub"
pathHQabsent=$(build_path "$hq_absent_stub" bash git jq -- bun qmd)
outHQa=$(PATH="$pathHQabsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'qmd-binary');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHQa" | jq -e '.actual == "absent"' >/dev/null || fail "cmd:has_qmd absent: (got: $outHQa)"
echo "ok: cmd:has_qmd (qmd-binary) present/absent"

# ── qmd-index: present (4/4) / degraded (2/4) / absent (no qmd) ───────────
qi_present_stub="$work/qi-present-bin"; mkdir -p "$qi_present_stub"
pathQIpresent=$(build_path "$qi_present_stub" bash git jq -- bun)
cat > "$qi_present_stub/qmd" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "collection" ] && [ "$2" = "list" ]; then
  printf 'himmel\nluna\nskills\n'
  exit 0
fi
exit 0
STUB
chmod +x "$qi_present_stub/qmd"
outQIp=$(PATH="$pathQIpresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'qmd-index');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outQIp" | jq -e '.actual == "present"' >/dev/null || fail "qmd-index present (4/4): (got: $outQIp)"

qi_degraded_stub="$work/qi-degraded-bin"; mkdir -p "$qi_degraded_stub"
pathQIdegraded=$(build_path "$qi_degraded_stub" bash git jq -- bun)
cat > "$qi_degraded_stub/qmd" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "collection" ] && [ "$2" = "list" ]; then
  printf 'himmel\n'
  exit 0
fi
exit 0
STUB
chmod +x "$qi_degraded_stub/qmd"
outQId=$(PATH="$pathQIdegraded" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'qmd-index');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outQId" | jq -e '.actual == "degraded"' >/dev/null || fail "qmd-index degraded (2/4): (got: $outQId)"
echo "$outQId" | jq -e '.detail | contains("luna")' >/dev/null \
  || fail "qmd-index degraded detail should name a missing collection (got: $outQId)"

qi_absent_stub="$work/qi-absent-bin"; mkdir -p "$qi_absent_stub"
pathQIabsent=$(build_path "$qi_absent_stub" bash git jq -- bun qmd)
outQIa=$(PATH="$pathQIabsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'qmd-index');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outQIa" | jq -e '.actual == "absent"' >/dev/null || fail "qmd-index absent (no qmd on PATH): (got: $outQIa)"
echo "ok: qmd-index present/degraded/absent"

# ── mcp-registered: present / server missing / file missing / malformed ────
# the registered entry's OWN `command` is now ALWAYS
# validated (codex-adv-1): the fixture's registered command must actually
# resolve for the 'present' case, so it points at a real stub FILE by
# absolute path (fs.existsSync, not PATH-dependent).
mcp_present_home="$work/mcp-present-home"; mkdir -p "$mcp_present_home"
: > "$mcp_present_home/fixture-mcp-stub"
chmod +x "$mcp_present_home/fixture-mcp-stub"
printf '{"mcpServers":{"fixture":{"command":"%s"}}}' "$(winpath "$mcp_present_home/fixture-mcp-stub")" > "$mcp_present_home/.claude.json"
mcp_server_missing_home="$work/mcp-server-missing-home"; mkdir -p "$mcp_server_missing_home"
printf '{"mcpServers":{"graphify":{"command":"graphify-mcp"}}}' > "$mcp_server_missing_home/.claude.json"
mcp_file_missing_home="$work/mcp-file-missing-home"; mkdir -p "$mcp_file_missing_home"
mcp_null_root_home="$work/mcp-null-root-home"; mkdir -p "$mcp_null_root_home"
printf 'null' > "$mcp_null_root_home/.claude.json"
# a present-but-UNPARSEABLE config is a
# genuinely different case from a MISSING one: both used to read identically
# (actual:absent, generic "cannot read/parse" detail); configError now
# distinguishes them (see probes.js's probeMcpRegistered).
mcp_malformed_json_home="$work/mcp-malformed-json-home"; mkdir -p "$mcp_malformed_json_home"
printf '{not valid json' > "$mcp_malformed_json_home/.claude.json"

outMCP=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
// A SYNTHETIC descriptor (registration only, no bin/initMarker). This block
// pins the registration matrix (present/server-missing/
// file-missing/malformed/configError) in isolation from the
// bin/initMarker deepening, which gets its own dedicated block below against
// a fixture-mcp descriptor that DOES carry bin/initMarker.
const item = { id: 'fixture-mcp', probe: { type: 'mcp-registered', server: 'fixture' } };
const probeHome = (home) => runProbe(item, {
  repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: home }),
});
console.log(JSON.stringify([
  probeHome('$(winpath "$mcp_present_home")'),
  probeHome('$(winpath "$mcp_server_missing_home")'),
  probeHome('$(winpath "$mcp_file_missing_home")'),
  probeHome('$(winpath "$mcp_null_root_home")'),
  probeHome('$(winpath "$mcp_malformed_json_home")'),
]));
")
echo "$outMCP" | jq -e '.[0].actual == "present" and .[1].actual == "absent" and .[2].actual == "absent" and .[3].actual == "absent" and .[4].actual == "absent"' >/dev/null \
  || fail "mcp-registered present/server-missing/file-missing/null-root/malformed: (got: $outMCP)"
echo "$outMCP" | jq -e '.[2].detail | contains("does not exist")' >/dev/null \
  || fail "mcp-registered file-missing (ENOENT) detail should report 'does not exist' (got: $outMCP)"
echo "$outMCP" | jq -e '.[3].detail | contains("unexpected JSON shape")' >/dev/null \
  || fail "mcp-registered null-root detail should report unexpected JSON shape (got: $outMCP)"
echo "$outMCP" | jq -e '.[4].detail | contains("cannot read/parse")' >/dev/null \
  || fail "mcp-registered malformed-JSON detail should report cannot read/parse (got: $outMCP)"
# configError distinguishes a genuinely BROKEN
# config (malformed JSON, unexpected shape) from a clean absence (present-
# but-server-missing, OR the file simply doesn't exist yet: ENOENT is the
# ORDINARY case for project-scope .mcp.json, never an error by itself).
echo "$outMCP" | jq -e '(.[0].configError // false) == false and (.[1].configError // false) == false and (.[2].configError // false) == false' >/dev/null \
  || fail "mcp-registered present/server-missing/file-missing (ENOENT) should carry NO configError (got: $outMCP)"
echo "$outMCP" | jq -e '.[3].configError == true and .[4].configError == true' >/dev/null \
  || fail "mcp-registered null-root/malformed-JSON should carry configError:true (got: $outMCP)"
echo "ok: mcp-registered (fixture-mcp) present/server-missing/file-missing/null-root/malformed via ctx.env.HOME, configError distinguishes broken config from clean absence"

# ── mcp-registered: scope-aware file resolution ─
# project scope reads <targetPath>/.mcp.json, NOT ~/.claude.json, proven in
# both directions: a project-scope registration in .mcp.json reads present
# even with a DIFFERENT server registered in ~/.claude.json (never bleeds
# across scopes), and a user-scope-only registration is correctly invisible
# to a project-scope probe.
mcp_project_target="$work/mcp-project-target"; mkdir -p "$mcp_project_target"
: > "$mcp_project_target/graphify-mcp-stub"
chmod +x "$mcp_project_target/graphify-mcp-stub"
printf '{"mcpServers":{"graphify":{"command":"%s"}}}' "$(winpath "$mcp_project_target/graphify-mcp-stub")" > "$mcp_project_target/.mcp.json"
mcp_scope_home="$work/mcp-scope-home"; mkdir -p "$mcp_scope_home"
printf '{"mcpServers":{"fixture":{"command":"fixture-mcp"}}}' > "$mcp_scope_home/.claude.json"

outScope=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
// Synthetic descriptor again (see the outMCP comment above), isolates the
// scope-resolution behavior from the bin deepening on the REAL
// graphify-mcp item.
const graphifyItem = { id: 'graphify-mcp', probe: { type: 'mcp-registered', server: 'graphify' } };
const env = Object.assign({}, process.env, { HOME: '$(winpath "$mcp_scope_home")' });
const projectHit = runProbe(graphifyItem, { repoRoot: '$repo_root_w', targetPath: '$(winpath "$mcp_project_target")', scope: 'project', env });
const userMiss = runProbe(graphifyItem, { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env });
console.log(JSON.stringify({ projectHit, userMiss }));
")
echo "$outScope" | jq -e '.projectHit.actual == "present"' >/dev/null \
  || fail "mcp-registered project-scope should read <targetPath>/.mcp.json, not ~/.claude.json (got: $outScope)"
echo "$outScope" | jq -e '.userMiss.actual == "absent"' >/dev/null \
  || fail "mcp-registered user-scope probe for graphify should NOT see the project-scope .mcp.json registration (got: $outScope)"
echo "ok: mcp-registered is scope-aware — project scope resolves .mcp.json, user scope resolves ~/.claude.json, never cross-bleeding"

# ── mcp-registered: the on-demand registry counts at user scope ─
# graphify registers into ~/.config/himmel/mcp-on-demand.json (override
# HIMMEL_MCP_ONDEMAND_FILE), never ~/.claude.json, so a user-scope probe must
# read it too; a project-scope graphify probe reads it as well, since a project adopt registers it there.
mcp_od_home="$work/mcp-od-home"; mkdir -p "$mcp_od_home/.config/himmel"
: > "$mcp_od_home/graphify-mcp-stub"
chmod +x "$mcp_od_home/graphify-mcp-stub"
printf '{"mcpServers":{}}' > "$mcp_od_home/.claude.json"
printf '{"mcpServers":{"graphify":{"command":"%s"}}}' "$(winpath "$mcp_od_home/graphify-mcp-stub")" > "$mcp_od_home/.config/himmel/mcp-on-demand.json"
outOD=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const graphifyItem = { id: 'graphify-mcp', probe: { type: 'mcp-registered', server: 'graphify' } };
const env = Object.assign({}, process.env, { HOME: '$(winpath "$mcp_od_home")' });
delete env.HIMMEL_MCP_ONDEMAND_FILE;
const userHit = runProbe(graphifyItem, { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env });
const projectHit = runProbe(graphifyItem, { repoRoot: '$repo_root_w', targetPath: '$(winpath "$mcp_od_home")', scope: 'project', env });
console.log(JSON.stringify({ userHit, projectHit }));
")
echo "$outOD" | jq -e '.userHit.actual == "present"' >/dev/null \
  || fail "mcp-registered user-scope probe should read a server registered only in the on-demand registry (got: $outOD)"
echo "$outOD" | jq -e '.projectHit.actual == "present"' >/dev/null \
  || fail "mcp-registered project-scope graphify probe should read the on-demand registry (got: $outOD)"
echo "ok: mcp-registered graphify reads the on-demand registry at user scope and at project scope"

# ── mcp-registered: deepening (bin + initMarker) ───────────────
# Registration alone used to read 'present' even when the wrapped binary is
# gone or the consuming project was never initialized. A registered-but-
# broken server looked identical to a working one. Proven against a
# SYNTHETIC descriptor carrying bin/initMarker (no live manifest item still
# carries both fields: removed the one that did, tokensave-mcp
# so this block builds its own fixture rather than depend on one), keeping
# the registered command itself pinned to an absolute-path stub that always
# resolves (the unconditional registered-command check: see below
# is not what this block is isolating; it only wants bin/initMarker to be
# the thing that varies across the three sub-cases).
fixture_mcp_item='{ "id": "fixture-mcp", "probe": { "type": "mcp-registered", "server": "fixture", "bin": "fixture-bin", "initMarker": ".fixture-marker" } }'
mcp_deep_home="$work/mcp-deep-home"; mkdir -p "$mcp_deep_home"
: > "$mcp_deep_home/fixture-mcp-stub"
chmod +x "$mcp_deep_home/fixture-mcp-stub"
printf '{"mcpServers":{"fixture":{"command":"%s"}}}' "$(winpath "$mcp_deep_home/fixture-mcp-stub")" > "$mcp_deep_home/.claude.json"
mcp_deep_target_init="$work/mcp-deep-target-init"; mkdir -p "$mcp_deep_target_init/.fixture-marker"
mcp_deep_target_noinit="$work/mcp-deep-target-noinit"; mkdir -p "$mcp_deep_target_noinit"

deep_bin_present="$work/deep-bin-present"; mkdir -p "$deep_bin_present"
pathDeepPresent=$(build_path "$deep_bin_present" bash git jq -- fixture-bin)
cat > "$deep_bin_present/fixture-bin" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$deep_bin_present/fixture-bin"

deep_bin_absent="$work/deep-bin-absent"; mkdir -p "$deep_bin_absent"
pathDeepAbsent=$(build_path "$deep_bin_absent" bash git jq -- fixture-bin)

outDeepP=$(PATH="$pathDeepPresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = $fixture_mcp_item;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$mcp_deep_target_init")', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcp_deep_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDeepP" | jq -e '.actual == "present"' >/dev/null \
  || fail "mcp-registered deepened (fixture-mcp) fully satisfied (bin resolvable + .fixture-marker present) should read present: (got: $outDeepP)"

outDeepBinMissing=$(PATH="$pathDeepAbsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = $fixture_mcp_item;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$mcp_deep_target_init")', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcp_deep_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDeepBinMissing" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "mcp-registered deepened (fixture-mcp) missing binary should read degraded, not present: (got: $outDeepBinMissing)"
echo "$outDeepBinMissing" | jq -e '.detail | contains("not resolvable on PATH")' >/dev/null \
  || fail "mcp-registered deepened missing-bin detail should name the unresolved binary (got: $outDeepBinMissing)"

outDeepNoInit=$(PATH="$pathDeepPresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = $fixture_mcp_item;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$mcp_deep_target_noinit")', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcp_deep_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDeepNoInit" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "mcp-registered deepened (fixture-mcp) missing initMarker (no .fixture-marker/ in target) should read degraded: (got: $outDeepNoInit)"
echo "$outDeepNoInit" | jq -e '.detail | contains("project not initialized")' >/dev/null \
  || fail "mcp-registered deepened missing-initMarker detail should name it (got: $outDeepNoInit)"
echo "ok: mcp-registered deepening — registered-but-broken (unresolved bin / uninitialized project) reads degraded, never silently present"

# ── mcp-registered: bin check honors ctx.env, not just process.env ─────────
# which(item.probe.bin) used to read
# process.env.PATH directly, ignoring ctx.env entirely. A hermetic caller
# that already threads a fully-controlled ctx.env (this probe reads
# ctx.env.HOME for its own file resolution) got a WRONG answer if ctx.env's
# PATH differed from the real process env. Proven by DIVERGING the two: the
# OUTER shell's PATH is scrubbed of any real `fixture-bin` (so node's own
# process.env.PATH, inherited unmodified, cannot resolve it), while ctx.env
# is built with an EXTRA stub dir prepended that process.env.PATH lacks:
# only a fix that actually reads ctx.env.PATH (not process.env.PATH) resolves
# it as present.
deep_bin_ctxonly="$work/deep-bin-ctxonly"; mkdir -p "$deep_bin_ctxonly"
cat > "$deep_bin_ctxonly/fixture-bin" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$deep_bin_ctxonly/fixture-bin"
scrub_stub="$work/scrub-stub-bin"; mkdir -p "$scrub_stub"
pathScrubbedOfFixtureBin=$(build_path "$scrub_stub" bash git jq -- fixture-bin)
outDeepCtxEnvPath=$(PATH="$pathScrubbedOfFixtureBin" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = $fixture_mcp_item;
// ctx.env.PATH carries an EXTRA stub dir process.env.PATH does not.
const ctxOnlyPath = '$(winpath "$deep_bin_ctxonly")' + require('path').delimiter + process.env.PATH;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$mcp_deep_target_init")', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcp_deep_home")', PATH: ctxOnlyPath }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDeepCtxEnvPath" | jq -e '.actual == "present"' >/dev/null \
  || fail "mcp-registered bin check should resolve via ctx.env.PATH (not just process.env.PATH, which lacks the stub here): (got: $outDeepCtxEnvPath)"
echo "ok: mcp-registered bin check honors ctx.env.PATH for a hermetic caller with a fully-controlled env, diverging from process.env.PATH"

# ── mcp-registered: the REGISTERED command itself must resolve ─────────────
# a descriptor-named `bin`
# is a GUESS at what the MCP server wraps: it can name the WRONG binary
# entirely (found live: graphify's real registered command is the MCP
# entrypoint graphify-mcp[.exe], not the bare `graphify` CLI the old
# descriptor checked). The registered entry's OWN `command` is now ALWAYS
# validated, unconditionally, with no descriptor opt-in, using a SYNTHETIC
# descriptor (server only, no bin/initMarker) to isolate this from the
# bin/initMarker deepening tested above.
mcpCmdItem() {
  cat <<'JS'
const item = { id: 'cmd-check', probe: { type: 'mcp-registered', server: 'srv' } };
JS
}

# absolute path, resolves (fs.existsSync) -> present.
mcpcmd_abs_home="$work/mcpcmd-abs-home"; mkdir -p "$mcpcmd_abs_home"
: > "$mcpcmd_abs_home/entrypoint-stub"
chmod +x "$mcpcmd_abs_home/entrypoint-stub"
printf '{"mcpServers":{"srv":{"command":"%s"}}}' "$(winpath "$mcpcmd_abs_home/entrypoint-stub")" > "$mcpcmd_abs_home/.claude.json"
outCmdAbs=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
$(mcpCmdItem)
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcpcmd_abs_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCmdAbs" | jq -e '.actual == "present"' >/dev/null \
  || fail "mcp-registered: an absolute registered command that exists should read present: (got: $outCmdAbs)"

# absolute path, does NOT exist -> degraded, naming the configured command.
mcpcmd_abs_missing_home="$work/mcpcmd-abs-missing-home"; mkdir -p "$mcpcmd_abs_missing_home"
missingAbsCmd="$(winpath "$mcpcmd_abs_missing_home")/does-not-exist-entrypoint"
printf '{"mcpServers":{"srv":{"command":"%s"}}}' "$missingAbsCmd" > "$mcpcmd_abs_missing_home/.claude.json"
outCmdAbsMissing=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
$(mcpCmdItem)
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcpcmd_abs_missing_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCmdAbsMissing" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "mcp-registered: an absolute registered command that does NOT exist should read degraded (got: $outCmdAbsMissing)"
echo "$outCmdAbsMissing" | jq -e '.detail | contains("does not resolve")' >/dev/null \
  || fail "mcp-registered: nonexistent-command detail should say it does not resolve (got: $outCmdAbsMissing)"

# bare name, resolves via PATH (which()) -> present. Reuses the deep-bin
# stub dir from the bin/initMarker block above (already has 'fixture-bin').
mcpcmd_bare_home="$work/mcpcmd-bare-home"; mkdir -p "$mcpcmd_bare_home"
printf '{"mcpServers":{"srv":{"command":"fixture-bin"}}}' > "$mcpcmd_bare_home/.claude.json"
outCmdBare=$(PATH="$pathDeepPresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
$(mcpCmdItem)
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcpcmd_bare_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCmdBare" | jq -e '.actual == "present"' >/dev/null \
  || fail "mcp-registered: a bare registered command resolvable via PATH should read present: (got: $outCmdBare)"

# bare name, NOT on PATH -> degraded.
outCmdBareMissing=$(PATH="$pathDeepAbsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
$(mcpCmdItem)
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcpcmd_bare_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCmdBareMissing" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "mcp-registered: a bare registered command NOT on PATH should read degraded: (got: $outCmdBareMissing)"

# null/missing command -> degraded, naming the gap (not a crash).
mcpcmd_null_home="$work/mcpcmd-null-home"; mkdir -p "$mcpcmd_null_home"
printf '{"mcpServers":{"srv":{"command":null}}}' > "$mcpcmd_null_home/.claude.json"
outCmdNull=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
$(mcpCmdItem)
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcpcmd_null_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCmdNull" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "mcp-registered: a null registered command should read degraded, not crash: (got: $outCmdNull)"
echo "$outCmdNull" | jq -e '.detail | contains("no usable command")' >/dev/null \
  || fail "mcp-registered: null-command detail should say no usable command (got: $outCmdNull)"

mcpcmd_no_command_home="$work/mcpcmd-no-command-home"; mkdir -p "$mcpcmd_no_command_home"
printf '{"mcpServers":{"srv":{}}}' > "$mcpcmd_no_command_home/.claude.json"
outCmdNone=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
$(mcpCmdItem)
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$mcpcmd_no_command_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCmdNone" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "mcp-registered: a registered entry with NO command field should read degraded: (got: $outCmdNone)"
echo "ok: mcp-registered — the registered entry's OWN command is validated (absolute-path resolution / bare-name PATH lookup), unconditionally; a wrong, missing, or nonexistent command reads degraded, never silently present"

# ── graphify-mcp: bin field DROPPED, relying on the registered-command
# check alone (least-redundant design: see manifest.json's comment on this
# item). Proven live: the REAL server registered under a bare "graphify-mcp"
# name (the actual entrypoint) reads present without any bin field at all.
gmcp_home="$work/gmcp-home"; mkdir -p "$gmcp_home"
printf '{"mcpServers":{"graphify":{"command":"graphify-mcp-entry"}}}' > "$gmcp_home/.claude.json"
gmcp_bin_dir="$work/gmcp-bin"; mkdir -p "$gmcp_bin_dir"
pathGmcp=$(build_path "$gmcp_bin_dir" bash git jq -- graphify-mcp-entry)
cat > "$gmcp_bin_dir/graphify-mcp-entry" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$gmcp_bin_dir/graphify-mcp-entry"
outGmcp=$(PATH="$pathGmcp" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'graphify-mcp');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gmcp_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGmcp" | jq -e '.actual == "present"' >/dev/null \
  || fail "graphify-mcp (no bin field): registered command resolvable via PATH should read present on the registered-command check alone: (got: $outGmcp)"
echo "ok: graphify-mcp's dropped bin field is redundant — the registered-command check alone correctly validates its REAL entrypoint"

# ── handover-dir (handover-wiring) ──────────────────────────────────────────
# these two cases run the REAL scripts/lib/handover-path.sh
# against the real checkout, and that resolver is slow on Windows: measured
# 4.8-13.0s wall for 1.2s of user time, i.e. MSYS syscall-bound rather than
# blocked on anything. Under this suite's OWN load (it spawns hundreds of bash
# processes) it has been seen to exceed even the 60s family budget, which made
# these long-standing cases latently flaky: they assert WIRING, not latency, so
# a slow host must not turn them red. Pin a generous-but-bounded budget via
# HIMMELCTL_PROBE_TIMEOUT_SECS: a genuine hang still fails them. The
# underlying resolver latency is, not a budget problem.
hd_present_dir="$work/hd-present-handoverdir"; mkdir -p "$hd_present_dir"
outHDp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const env = Object.assign({}, process.env, { HANDOVER_DIR: '$(winpath "$hd_present_dir")', HIMMELCTL_PROBE_TIMEOUT_SECS: '180' });
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDp" | jq -e '.actual == "present"' >/dev/null || fail "handover-dir present (HANDOVER_DIR set via ctx.env): (got: $outHDp)"

hd_absent_cwd="$work/hd-absent-not-a-repo"; mkdir -p "$hd_absent_cwd"
# load_dotenv reads himmel.conf from HIMMEL_CONFIG_DIR or $HOME/.himmel, which can serve the
# station's own HANDOVER_DIR into a case that means "unset": point it at an empty throwaway dir.
hd_conf_empty="$work/hd-conf-empty"; mkdir -p "$hd_conf_empty"
outHDa=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const env = Object.assign({}, process.env, { HIMMELCTL_PROBE_TIMEOUT_SECS: '180', HIMMEL_CONFIG_DIR: '$(winpath "$hd_conf_empty")' });
delete env.HANDOVER_DIR;
const ctx = { repoRoot: '$(winpath "$hd_absent_cwd")', targetPath: '$(winpath "$hd_absent_cwd")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDa" | jq -e '.actual == "absent"' >/dev/null \
  || fail "handover-dir absent (HANDOVER_DIR unset, cwd not a git repo, no inline handovers/): (got: $outHDa)"
echo "ok: handover-dir (handover-wiring) present/absent, exercising ctx.env pass-through"

# `cleanAbsence` marks ONLY "no HANDOVER_DIR, inside a git repo,
# and the lazily-created repo-local handovers/ does not exist yet", the
# resolver's own 'inline default ... does not exist' refusal, run for real here
# so a rewording of that message fails this test rather than quietly turning
# the flag off. A HANDOVER_DIR pointing nowhere and a non-git cwd are real
# faults and must not carry it.
hd_clean_repo="$work/hd-clean-inline-repo"; mkdir -p "$hd_clean_repo"; git -C "$hd_clean_repo" init -q -b main
hd_probe() {  # hd_probe <cwd> [HANDOVER_DIR value; omit to leave it unset]
  HD_SET="${2-__unset__}" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const env = Object.assign({}, process.env, { HIMMELCTL_PROBE_TIMEOUT_SECS: '180', HIMMEL_CONFIG_DIR: '$(winpath "$hd_conf_empty")' });
delete env.HANDOVER_DIR;
if (process.env.HD_SET !== '__unset__') env.HANDOVER_DIR = process.env.HD_SET;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$1")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}
outHDc=$(hd_probe "$hd_clean_repo")
echo "$outHDc" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
  || fail "handover-dir with HANDOVER_DIR unset in a git repo lacking handovers/ must be absent + cleanAbsence (got: $outHDc)"
outHDe=$(hd_probe "$hd_clean_repo" "")
echo "$outHDe" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
  || fail "an EMPTY HANDOVER_DIR is the same as unset (got: $outHDe)"
outHDm=$(hd_probe "$hd_clean_repo" "$work/hd-does-not-exist")
echo "$outHDm" | jq -e '.actual == "absent" and (has("cleanAbsence") | not)' >/dev/null \
  || fail "HANDOVER_DIR pointing at a missing dir is a real fault, no cleanAbsence (got: $outHDm)"
outHDn=$(hd_probe "$hd_absent_cwd")
echo "$outHDn" | jq -e '.actual == "absent" and (has("cleanAbsence") | not)' >/dev/null \
  || fail "HANDOVER_DIR unset outside any git repo is a real fault, no cleanAbsence (got: $outHDn)"
mkdir -p "$hd_clean_repo/handovers"
outHDx=$(hd_probe "$hd_clean_repo")
echo "$outHDx" | jq -e '.actual == "present"' >/dev/null \
  || fail "once <repo>/handovers exists the probe must read present (got: $outHDx)"
echo "ok: HIMMEL-3307 handover-dir cleanAbsence — only 'unset + git repo + inline dir not created yet'; missing HANDOVER_DIR / non-git stay a plain absent"

# the probe must answer the way the handover tooling does from ANY
# checkout. HANDOVER_DIR lives in the PRIMARY's gitignored .env, which the
# resolver itself never reads, so a process launched without it in its env
# (the config UI) reported the inline <checkout>/handovers stub: a false green
# from the primary, a FAIL from a worktree. Fixture: a primary with .env
# HANDOVER_DIR=<real root> and a stub handovers/, plus a linked worktree.
hd4403_primary="$work/hd4403-primary"; mkdir -p "$hd4403_primary/handovers" "$work/hd4403-real-root"
git -C "$hd4403_primary" init -q -b main
git -C "$hd4403_primary" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$hd4403_primary" worktree add -q "$work/hd4403-wt" -b hd4403-wt
ln -s "$work/hd4403-real-root" "$work/hd4403-link"  # macOS: $TMPDIR is /var/folders/..., a symlink into /private/var
printf 'HANDOVER_DIR=%s\n' "$work/hd4403-link" > "$hd4403_primary/.env"
hd4403_real="$work/hd4403-link"  # the probe reports the .env value as written, unresolved
for hd4403_cwd in "$hd4403_primary" "$work/hd4403-wt"; do
  outHD4403=$(hd_probe "$hd4403_cwd")
  echo "$outHD4403" | jq -e --arg d "$hd4403_real" '.actual == "present" and .detail == $d' >/dev/null \
    || fail "HANDOVER_DIR unset in the process env must resolve via the primary .env from $hd4403_cwd (got: $outHD4403)"
done
# no .env value: a worktree falls back to the PRIMARY's inline dir, not <worktree>/handovers
rm -f "$hd4403_primary/.env"
hd4403_inline=$(cd "$hd4403_primary/handovers" && pwd -P)
for hd4403_cwd in "$hd4403_primary" "$work/hd4403-wt"; do
  outHD4403=$(hd_probe "$hd4403_cwd")
  echo "$outHD4403" | jq -e --arg d "$hd4403_inline" '.actual == "present" and .detail == $d' >/dev/null \
    || fail "inline fallback must resolve the primary's handovers/ from $hd4403_cwd (got: $outHD4403)"
done
echo "ok: HIMMEL-4403 handover-dir resolves the same root from the primary and from a linked worktree"

# ── dep: single-cmd (rtk) ────────────────────────────────────────────────────
dep_present_stub="$work/dep-present-bin"; mkdir -p "$dep_present_stub"
pathDeppresent=$(build_path "$dep_present_stub" bash git jq -- rtk)
cat > "$dep_present_stub/rtk" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$dep_present_stub/rtk"
outDepP=$(PATH="$pathDeppresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'rtk');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDepP" | jq -e '.actual == "present"' >/dev/null || fail "dep single-cmd (rtk) present: (got: $outDepP)"

dep_absent_stub="$work/dep-absent-bin"; mkdir -p "$dep_absent_stub"
pathDepabsent=$(build_path "$dep_absent_stub" bash git jq -- rtk)
outDepA=$(PATH="$pathDepabsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'rtk');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDepA" | jq -e '.actual == "absent"' >/dev/null || fail "dep single-cmd (rtk) absent: (got: $outDepA)"
echo "ok: dep single-cmd (rtk) present/absent"

# ── dep: scheduler-backend ────────────────────
sched_name="at"

dep_sched_present="$work/dep-sched-present-bin"; mkdir -p "$dep_sched_present"
pathSchedPresent=$(build_path "$dep_sched_present" bash git jq -- "$sched_name")
cat > "$dep_sched_present/$sched_name" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$dep_sched_present/$sched_name"
outSchedP=$(PATH="$pathSchedPresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'scheduler-backend');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSchedP" | jq -e '.actual == "present"' >/dev/null \
  || fail "dep platform-branch (scheduler-backend, $sched_name) present: (got: $outSchedP)"

dep_sched_absent="$work/dep-sched-absent-bin"; mkdir -p "$dep_sched_absent"
pathSchedAbsent=$(build_path "$dep_sched_absent" bash git jq -- "$sched_name")
outSchedA=$(PATH="$pathSchedAbsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'scheduler-backend');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outSchedA" | jq -e '.actual == "absent"' >/dev/null \
  || fail "dep platform-branch (scheduler-backend, $sched_name) absent: (got: $outSchedA)"
echo "ok: dep platform-branch (scheduler-backend) picks '$sched_name' on this platform, present/absent"

# ── dep (graphify) ─────────────────────────────────────────────
# Used to be file-exists on scripts/graphify/check-graph-freshness.sh, a
# git-TRACKED script, always 'present' on any himmel checkout regardless of
# whether graphify is actually installed. Now a plain PATH lookup, like
# rtk/every other real dep item.
gp_present_stub="$work/gp-present-bin"; mkdir -p "$gp_present_stub"
pathGPpresent=$(build_path "$gp_present_stub" bash git jq -- graphify)
cat > "$gp_present_stub/graphify" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
chmod +x "$gp_present_stub/graphify"
outGPp=$(PATH="$pathGPpresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'graphify');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGPp" | jq -e '.actual == "present"' >/dev/null || fail "dep (graphify) present: (got: $outGPp)"

gp_absent_stub="$work/gp-absent-bin"; mkdir -p "$gp_absent_stub"
pathGPabsent=$(build_path "$gp_absent_stub" bash git jq -- graphify)
outGPa=$(PATH="$pathGPabsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'graphify');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGPa" | jq -e '.actual == "absent"' >/dev/null || fail "dep (graphify) absent: (got: $outGPa)"
echo "ok: dep (graphify) present/absent — no longer a tautological file-exists on a tracked script"

# ── cmd:has_hermes (hermes-lanes) ──────────────────────────────
# Used to be file-exists on scripts/lanes/lanes.json (also git-TRACKED,
# always present). Now runs `. resolver || exit 3; resolve_hermes_py`,
# mirroring cmd:is_himmel_dev's shape exactly (this branch
# INTRODUCED cmd:has_hermes with the same absent-vs-degraded conflation
# cmd:is_himmel_dev already got fixed, ships consistent instead
# of repeating the bug): rc 0 present, rc 3 degraded (resolver itself failed
# to source: probe wiring broken), resolve_hermes_py's own nonzero ->
# absent (sourced fine, hermes genuinely not installed, the ordinary case).
hh_repo_present="$work/hh-repo-present"; mkdir -p "$hh_repo_present/scripts/lib"
cat > "$hh_repo_present/scripts/lib/resolve-hermes-py.sh" <<'SH'
resolve_hermes_py() { printf '%s\n' "/fake/venv/python"; return 0; }
SH
outHHp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-lanes');
const ctx = { repoRoot: '$(winpath "$hh_repo_present")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHHp" | jq -e '.actual == "present"' >/dev/null || fail "cmd:has_hermes present: (got: $outHHp)"

hh_repo_absent="$work/hh-repo-absent"; mkdir -p "$hh_repo_absent/scripts/lib"
cat > "$hh_repo_absent/scripts/lib/resolve-hermes-py.sh" <<'SH'
resolve_hermes_py() { return 1; }
SH
outHHa=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-lanes');
const ctx = { repoRoot: '$(winpath "$hh_repo_absent")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHHa" | jq -e '.actual == "absent"' >/dev/null || fail "cmd:has_hermes absent: (got: $outHHa)"
echo "ok: cmd:has_hermes (hermes-lanes) present/absent — no longer a tautological file-exists on a tracked registry file"

# ── cmd:has_hermes: resolver missing -> degraded, NOT absent (──────
# No scripts/lib/resolve-hermes-py.sh at all: `.`
# fails to source it, hitting the `|| exit 3` guard. Must not read the same
# 'absent' as hermes genuinely-not-installed.
hh_no_resolver="$work/hh-no-resolver"; mkdir -p "$hh_no_resolver/scripts/lib"
outHHnr=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-lanes');
const ctx = { repoRoot: '$(winpath "$hh_no_resolver")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHHnr" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:has_hermes degraded (resolver missing — probe wiring broken, not a clean absence): (got: $outHHnr)"
echo "$outHHnr" | jq -e '.detail | contains("cannot source resolver")' >/dev/null \
  || fail "cmd:has_hermes missing-resolver detail should name the sourcing failure (got: $outHHnr)"
echo "ok: cmd:has_hermes — a missing/unreadable resolver reads degraded, distinguished from hermes genuinely not installed"

# ── cmd:has_hermes: spawn error -> degraded, NOT absent (───────────
# PATH:'' alone no longer un-resolves
# bash (resolveProbeBash()'s Git-for-Windows/posix fallback candidates below
# aren't PATH-gated: see the no_such_bash_w comment above). HIMMELCTL_BASH
# pinned to a path that is never created is what actually forces the spawn
# error and exercises the r.error branch.
outHHse=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-lanes');
const ctx = { repoRoot: '$(winpath "$hh_repo_present")', targetPath: '$repo_root_w', scope: 'user', env: { PATH: '', HIMMELCTL_BASH: '$no_such_bash_w' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHHse" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:has_hermes degraded (spawn error, bash unresolvable): (got: $outHHse)"
echo "$outHHse" | jq -e '.detail | contains("spawn error")' >/dev/null \
  || fail "cmd:has_hermes spawn-error detail should name it (got: $outHHse)"
echo "ok: cmd:has_hermes — a spawn error (bash unresolvable via a pinned-nonexistent HIMMELCTL_BASH) reads degraded, not absent"

# ── cmd:has_hermes: unexpected rc (127, resolver sourced fine but never ───
# defined resolve_hermes_py) -> degraded, NOT absent
# A stale/mismatched resolver is a WIRING problem, never
# a clean "hermes not installed" (resolve_hermes_py's own rc 1). The old
# fallback-to-absent conflated ANY nonzero rc, including this one.
hh_no_fn="$work/hh-no-fn"; mkdir -p "$hh_no_fn/scripts/lib"
cat > "$hh_no_fn/scripts/lib/resolve-hermes-py.sh" <<'SH'
# sources cleanly but deliberately does NOT define resolve_hermes_py
SH
outHHnf=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-lanes');
const ctx = { repoRoot: '$(winpath "$hh_no_fn")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHHnf" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:has_hermes degraded (unexpected rc — resolver sourced but resolve_hermes_py undefined, rc 127): (got: $outHHnf)"
echo "$outHHnf" | jq -e '.detail | contains("unexpected rc")' >/dev/null \
  || fail "cmd:has_hermes unexpected-rc detail should name it (got: $outHHnf)"
echo "ok: cmd:has_hermes — an unexpected rc (127, resolver sourced but the function was never defined) reads degraded, never a clean absent"

# ── cmd:is_himmel_dev (doc-guard-map) ──────────────────────────
# Used to be file-exists on scripts/lib/doc-guard-map.sh (repoRoot-forced,
# also git-TRACKED, always present). Now runs `. resolver || exit 3;
# is_himmel_dev_repo`: rc 0 present, rc 1 absent (sourced fine, not a dev
# checkout, the ordinary case), rc 2 degraded (repo root unresolvable),
# rc 3 degraded (resolver itself failed to source
# this used to be indistinguishable from rc 1's clean absence, so a
# genuinely broken probe wiring read as "gate off by choice").
idh_present="$work/idh-present"; mkdir -p "$idh_present/scripts/guardrails"
cat > "$idh_present/scripts/guardrails/lib.sh" <<'SH'
is_himmel_dev_repo() { return 0; }
SH
outIDHp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_present")', targetPath: '$(winpath "$idh_present")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outIDHp" | jq -e '.actual == "present"' >/dev/null || fail "cmd:is_himmel_dev present (marker present): (got: $outIDHp)"

idh_absent="$work/idh-absent"; mkdir -p "$idh_absent/scripts/guardrails"
cat > "$idh_absent/scripts/guardrails/lib.sh" <<'SH'
is_himmel_dev_repo() { return 1; }
SH
outIDHa=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_absent")', targetPath: '$(winpath "$idh_absent")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outIDHa" | jq -e '.actual == "absent"' >/dev/null || fail "cmd:is_himmel_dev absent (marker absent, the common case): (got: $outIDHa)"

idh_error="$work/idh-error"; mkdir -p "$idh_error/scripts/guardrails"
cat > "$idh_error/scripts/guardrails/lib.sh" <<'SH'
is_himmel_dev_repo() { return 2; }
SH
outIDHe=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_error")', targetPath: '$(winpath "$idh_error")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outIDHe" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:is_himmel_dev degraded (rc=2, cannot resolve repo root): (got: $outIDHe)"
echo "ok: cmd:is_himmel_dev (doc-guard-map) present/absent/degraded — no longer a tautological file-exists on a tracked script"

# ── cmd:is_himmel_dev: resolver missing -> degraded, NOT absent (────
# No scripts/guardrails/lib.sh at all: `.`
# fails to source it, hitting the `|| exit 3` guard. Must not read the same
# 'absent' as a genuinely-not-a-dev-checkout marker, or status-report.js's
# opt-in downgrade would swallow a broken probe into a friendly "gate off".
idh_no_resolver="$work/idh-no-resolver"; mkdir -p "$idh_no_resolver/scripts/guardrails"
outIDHnr=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_no_resolver")', targetPath: '$(winpath "$idh_no_resolver")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outIDHnr" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:is_himmel_dev degraded (resolver missing — probe wiring broken, not a clean absence): (got: $outIDHnr)"
echo "$outIDHnr" | jq -e '.detail | contains("cannot source resolver")' >/dev/null \
  || fail "cmd:is_himmel_dev missing-resolver detail should name the sourcing failure (got: $outIDHnr)"
echo "ok: cmd:is_himmel_dev — a missing/unreadable resolver reads degraded, distinguished from a genuinely absent marker"

# ── cmd:is_himmel_dev: spawn error -> degraded, NOT absent (─────────
# PATH:'' alone no longer
# un-resolves bash (resolveProbeBash()'s Git-for-Windows/posix fallback
# candidates below aren't PATH-gated: see the no_such_bash_w comment above).
# HIMMELCTL_BASH pinned to a path that is never created is what actually
# forces the spawn error and exercises the r.error branch.
outIDHse=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_present")', targetPath: '$(winpath "$idh_present")', scope: 'project', env: { PATH: '', HIMMELCTL_BASH: '$no_such_bash_w' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outIDHse" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:is_himmel_dev degraded (spawn error, bash unresolvable): (got: $outIDHse)"
echo "$outIDHse" | jq -e '.detail | contains("spawn error")' >/dev/null \
  || fail "cmd:is_himmel_dev spawn-error detail should name it (got: $outIDHse)"

# ── cmd:is_himmel_dev: unexpected rc (127, resolver sourced fine but ──────
# never defined is_himmel_dev_repo) -> degraded, NOT absent
# A stale/mismatched resolver is a WIRING
# problem, never a clean "not a dev checkout" (is_himmel_dev_repo's own
# rc 1). The old fallback-to-absent conflated ANY nonzero rc, including
# this one, which status-report.js's opt-in handler would then have
# silently downgraded to a friendly "gate off" n/a.
idh_no_fn="$work/idh-no-fn"; mkdir -p "$idh_no_fn/scripts/guardrails"
cat > "$idh_no_fn/scripts/guardrails/lib.sh" <<'SH'
# sources cleanly but deliberately does NOT define is_himmel_dev_repo
SH
outIDHnf=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_no_fn")', targetPath: '$(winpath "$idh_no_fn")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outIDHnf" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:is_himmel_dev degraded (unexpected rc — resolver sourced but is_himmel_dev_repo undefined, rc 127): (got: $outIDHnf)"
echo "$outIDHnf" | jq -e '.detail | contains("unexpected rc")' >/dev/null \
  || fail "cmd:is_himmel_dev unexpected-rc detail should name it (got: $outIDHnf)"
echo "ok: cmd:is_himmel_dev — an unexpected rc (127, resolver sourced but the function was never defined) reads degraded, never a clean absent"
echo "ok: cmd:is_himmel_dev — a spawn error (bash unresolvable) reads degraded, not absent"

# ── telegram-access (telegram-bridge): an earlier fix ──
# Used to be a plain settings-key check on TELEGRAM_BOT_TOKEN, green for a
# bridge that would reject every DM/group (gate.ts's isAllowed()/
# isAllowedGroup() fail CLOSED on a missing/empty allowFrom with no groups).
# Now checks both the token AND access.json's usable-allow-rule shape: token
# absent -> absent; token present but access.json missing / unparseable /
# no usable allow rule -> degraded; both -> present.
telegramHome() {
  local name="$1"; mkdir -p "$work/$name/.claude/channels/telegram"; printf '%s' "$work/$name"
}

# HIMMEL_LUNA_CONFIG_PATH points every telegram-access/cmd:telegram_getme
# invocation in this section at a deliberately nonexistent path
# (resolveBridgeEnvFilePath now consults ~/.himmel/config.json for
# bridge.envPath, Part B), never the real file. A
# nonexistent path makes loadConfigIfPresent() skip load() entirely, so this
# whole section's pre-existing, unaffected HOME-based fixture resolution is
# unchanged.
tg_no_config="$work/tg-no-config.json"
tg_no_config_w="$(winpath "$tg_no_config")"

# no token at all -> absent, regardless of access.json.
tb_no_token=$(telegramHome "tb-no-token")
cat > "$tb_no_token/.claude/channels/telegram/access.json" <<'JSON'
{"allowFrom":["12345"]}
JSON
outTBnoToken=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_no_token")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBnoToken" | jq -e '.actual == "absent"' >/dev/null \
  || fail "telegram-access: no TELEGRAM_BOT_TOKEN should read absent regardless of access.json: (got: $outTBnoToken)"
echo "ok: telegram-access — no token reads absent"

# token present, access.json MISSING entirely -> degraded.
tb_token_only=$(telegramHome "tb-token-only")
cat > "$tb_token_only/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
outTBtokenOnly=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_token_only")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBtokenOnly" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "telegram-access: token present but access.json missing should read degraded (would gate out everything): (got: $outTBtokenOnly)"
echo "$outTBtokenOnly" | jq -e '.detail | test("gated out"; "i")' >/dev/null \
  || fail "telegram-access: missing-access.json detail should warn everything gets gated out (got: $outTBtokenOnly)"
echo "ok: telegram-access — token present, access.json missing reads degraded"

# token present, access.json MALFORMED (unparseable) -> degraded.
tb_malformed=$(telegramHome "tb-malformed")
cat > "$tb_malformed/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
printf '{not valid json' > "$tb_malformed/.claude/channels/telegram/access.json"
outTBmalformed=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_malformed")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBmalformed" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "telegram-access: token present but access.json unparseable should read degraded: (got: $outTBmalformed)"
echo "ok: telegram-access — token present, access.json malformed reads degraded"

# token present, access.json parses but carries NO usable allow rule (empty
# allowFrom, no groups) -> degraded.
tb_empty_rules=$(telegramHome "tb-empty-rules")
cat > "$tb_empty_rules/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
cat > "$tb_empty_rules/.claude/channels/telegram/access.json" <<'JSON'
{"dmPolicy":"allowlist","allowFrom":[],"groups":{}}
JSON
outTBemptyRules=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_empty_rules")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBemptyRules" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "telegram-access: empty allowFrom and no groups should read degraded (nothing would ever be allowed): (got: $outTBemptyRules)"
echo "$outTBemptyRules" | jq -e '.detail | test("no usable allow rule"; "i")' >/dev/null \
  || fail "telegram-access: empty-rules detail should name the missing allow rule (got: $outTBemptyRules)"
echo "ok: telegram-access — token present, access.json with no usable allow rule reads degraded"

# token present, access.json carries a real allowFrom -> present.
tb_valid=$(telegramHome "tb-valid")
cat > "$tb_valid/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
cat > "$tb_valid/.claude/channels/telegram/access.json" <<'JSON'
{"dmPolicy":"allowlist","allowFrom":["12345"]}
JSON
outTBvalid=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_valid")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBvalid" | jq -e '.actual == "present"' >/dev/null \
  || fail "telegram-access: token + a real allowFrom should read present: (got: $outTBvalid)"
echo "ok: telegram-access — token + valid access.json (non-empty allowFrom) reads present"

# token present, access.json has NO allowFrom but a real groups entry ->
# present too (gate.ts admits a present group key with no per-group
# allowFrom: see the module comment in probes.js).
tb_group_only=$(telegramHome "tb-group-only")
cat > "$tb_group_only/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
cat > "$tb_group_only/.claude/channels/telegram/access.json" <<'JSON'
{"groups":{"-100123":{}}}
JSON
outTBgroupOnly=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_group_only")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBgroupOnly" | jq -e '.actual == "present"' >/dev/null \
  || fail "telegram-access: token + a groups-only access.json (no top-level allowFrom) should read present: (got: $outTBgroupOnly)"
echo "ok: telegram-access — token + a groups-only access.json reads present, no longer a tautological file-exists on a tracked script"

# ── telegram-access: formal JSON-schema extension ─────
# A semantically-usable access.json (non-empty allowFrom) that ALSO carries a
# wrong-typed field elsewhere must now read degraded, proves the schema
# check runs BEFORE (not instead of) the pre-existing usable-allow-rule check.
tb_schema_bad_dmpolicy=$(telegramHome "tb-schema-bad-dmpolicy")
cat > "$tb_schema_bad_dmpolicy/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
cat > "$tb_schema_bad_dmpolicy/.claude/channels/telegram/access.json" <<'JSON'
{"dmPolicy":42,"allowFrom":["12345"]}
JSON
outTBschemaDm=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_schema_bad_dmpolicy")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBschemaDm" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "telegram-access schema: dmPolicy as a number (non-empty allowFrom notwithstanding) should read degraded: (got: $outTBschemaDm)"
echo "$outTBschemaDm" | jq -e '.detail | test("schema"; "i")' >/dev/null \
  || fail "telegram-access schema: detail should name the formal-schema failure (got: $outTBschemaDm)"
echo "ok: telegram-access — formal schema catches a wrong-typed dmPolicy even with an otherwise-usable allowFrom"

tb_schema_bad_group=$(telegramHome "tb-schema-bad-group")
cat > "$tb_schema_bad_group/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
cat > "$tb_schema_bad_group/.claude/channels/telegram/access.json" <<'JSON'
{"allowFrom":["12345"],"groups":{"-100123":{"requireMention":"yes"}}}
JSON
outTBschemaGroup=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_schema_bad_group")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBschemaGroup" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "telegram-access schema: a per-group requireMention as a string should read degraded: (got: $outTBschemaGroup)"
echo "$outTBschemaGroup" | jq -e '.detail | contains("requireMention")' >/dev/null \
  || fail "telegram-access schema: detail should name the offending field (got: $outTBschemaGroup)"
echo "ok: telegram-access — formal schema recurses into per-group fields (requireMention type-checked)"

# Regression: a previously-valid, schema-clean fixture (groups-only, no
# top-level allowFrom) must still read present now that the schema check
# runs first.
tb_schema_ok=$(telegramHome "tb-schema-ok")
cat > "$tb_schema_ok/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=123:abc
ENV
cat > "$tb_schema_ok/.claude/channels/telegram/access.json" <<'JSON'
{"dmPolicy":"allowlist","groups":{"-100123":{"requireMention":true,"allowFrom":["1"]}}}
JSON
outTBschemaOk=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$tb_schema_ok")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outTBschemaOk" | jq -e '.actual == "present"' >/dev/null \
  || fail "telegram-access schema: a schema-clean groups-only access.json should still read present: (got: $outTBschemaOk)"
echo "ok: telegram-access — a schema-clean access.json is unaffected by the new formal check"

pj_home="$work/pj-home"; mkdir -p "$pj_home/.claude/channels/telegram" "$work/pj-target"
printf 'TELEGRAM_BOT_TOKEN=MAINFIXTURE111\n' > "$pj_home/.claude/channels/telegram/.env"
printf '{"allowFrom":["123"]}\n' > "$pj_home/.claude/channels/telegram/access.json"
pj_cfg="$work/pj-config.json"
cat > "$pj_cfg" <<JSON
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":true,"envPath":"$(winpath "$pj_home")/.claude/channels/telegram/.env","whisper":{"cli":null,"model":"m.bin"}}}
JSON
outPJaccess=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$pj_cfg")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$(winpath "$work/pj-target")', targetPath: '$(winpath "$work/pj-target")', scope: 'project',
  env: Object.assign({}, process.env, { TELEGRAM_ACCESS_PATH: '', TELEGRAM_ENV: '', HOME: '$(winpath "$pj_home")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPJaccess" | jq -e '.actual == "present"' >/dev/null \
  || fail "telegram-access: project scope with bridge.envPath should read access.json from the home default where the bridge reads it, not under the target: (got: $outPJaccess)"
echo "ok: telegram-access — project scope reads access.json from the home default"

pj_acc_dir="$work/pj-acc-elsewhere"; mkdir -p "$pj_acc_dir" "$work/pj-home2/.claude/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN=MAINFIXTURE111\n' > "$work/pj-home2/.claude/channels/telegram/.env"
printf '{"allowFrom":["123"]}\n' > "$pj_acc_dir/access.json"
outPJacc=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/pj-nonexistent.json")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$(winpath "$work/pj-target")', targetPath: '$(winpath "$work/pj-target")', scope: 'project',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$work/pj-home2")', TELEGRAM_ENV: '$(winpath "$work/pj-home2/.claude/channels/telegram/.env")', TELEGRAM_ACCESS_PATH: '$(winpath "$pj_acc_dir/access.json")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPJacc" | jq -e '.actual == "present"' >/dev/null \
  || fail "telegram-access: TELEGRAM_ACCESS_PATH should be honored like the bridge does: (got: $outPJacc)"
echo "ok: telegram-access — TELEGRAM_ACCESS_PATH overrides the default access.json location"

# ── cmd:telegram_getme ─────────────────────────────────
# no token at all -> absent, bun never even invoked.
gm_no_token=$(telegramHome "gm-no-token")
outGMnoToken=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_no_token")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMnoToken" | jq -e '.actual == "absent"' >/dev/null \
  || fail "cmd:telegram_getme: no token should read absent: (got: $outGMnoToken)"
echo "ok: cmd:telegram_getme — no token reads absent"

# stub `bun`: HIMMEL_PROBE_TOKEN == GOODTOKEN999 -> "ok:testbot"; else "fail".
# Fakes the SUBPROCESS boundary (this file's own convention), never the JS
# import boundary: the real telegram-api.ts is never touched by this suite.
gm_bun_stub="$work/gm-bun-stub"; mkdir -p "$gm_bun_stub"
cat > "$gm_bun_stub/bun" <<'STUB'
#!/usr/bin/env bash
if [ "$HIMMEL_PROBE_TOKEN" = "GOODTOKEN999" ]; then
  echo "ok:testbot"
else
  echo "fail"
fi
STUB
chmod +x "$gm_bun_stub/bun"
pathGMpresent=$(build_path "$gm_bun_stub" bash git jq --)

gm_valid=$(telegramHome "gm-valid")
printf 'TELEGRAM_BOT_TOKEN=GOODTOKEN999\n' > "$gm_valid/.claude/channels/telegram/.env"
outGMvalid=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMpresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_valid")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMvalid" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:telegram_getme: stub bun 'ok' should read present: (got: $outGMvalid)"
echo "$outGMvalid" | jq -e '.detail | contains("testbot")' >/dev/null \
  || fail "cmd:telegram_getme: present detail should name the returned username: (got: $outGMvalid)"
if grep -qF "GOODTOKEN999" <<<"$outGMvalid"; then
  fail "cmd:telegram_getme: the raw token must NEVER appear in probe output (got: $outGMvalid)"
fi
echo "ok: cmd:telegram_getme — a valid token (stub bun) reads present, token never leaks into the result"

gm_rejected=$(telegramHome "gm-rejected")
printf 'TELEGRAM_BOT_TOKEN=BADTOKEN000\n' > "$gm_rejected/.claude/channels/telegram/.env"
outGMrejected=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMpresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_rejected")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMrejected" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:telegram_getme: stub bun 'fail' (unauthorized) should read degraded: (got: $outGMrejected)"
if grep -qF "BADTOKEN000" <<<"$outGMrejected"; then
  fail "cmd:telegram_getme: the raw REJECTED token must NEVER appear in probe output (got: $outGMrejected)"
fi
echo "ok: cmd:telegram_getme — an unauthorized/rejected token reads degraded, never leaks into the result"

# probes.js hands the checkout's
# apiModule path to the child `bun` process via HIMMEL_PROBE_TELEGRAM_API for
# a dynamic import() -- a native Windows path there is runtime-dependent as
# an ESM specifier and can be rejected as an unsupported URL scheme. Every
# other test in this block stubs `bun` itself (this file's own established
# convention, never the JS import boundary), so the real import() call is
# never exercised anywhere in this suite -- that is exactly why the bug
# shipped. This pins the SHAPE of what's handed to the child instead: the
# stub asserts on its own received env (HIMMEL_PROBE_TELEGRAM_API must start
# with `file://`, never a bare native path) without needing a real bun.
gm_urlshape_stub="$work/gm-urlshape-stub"; mkdir -p "$gm_urlshape_stub"
cat > "$gm_urlshape_stub/bun" <<'STUB'
#!/usr/bin/env bash
case "$HIMMEL_PROBE_TELEGRAM_API" in
  file://*) echo "ok:urlshape" ;;
  *) echo "fail" ;;
esac
STUB
chmod +x "$gm_urlshape_stub/bun"
pathGMurlshape=$(build_path "$gm_urlshape_stub" bash git jq --)

gm_urlshape=$(telegramHome "gm-urlshape")
printf 'TELEGRAM_BOT_TOKEN=URLSHAPETOKEN222\n' > "$gm_urlshape/.claude/channels/telegram/.env"
outGMurlshape=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMurlshape" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_urlshape")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMurlshape" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:telegram_getme: HIMMEL_PROBE_TELEGRAM_API handed to the child must be a file:// URL, not a native path (got: $outGMurlshape)"
echo "ok: cmd:telegram_getme — HIMMEL_PROBE_TELEGRAM_API handed to the child is a file:// URL (pathToFileURL), not a native Windows path"

# bun absent from PATH entirely -> degraded (probe wiring / prerequisite gap,
# never conflated with 'no token configured').
gm_no_bun_stub="$work/gm-no-bun-bin"; mkdir -p "$gm_no_bun_stub"
pathGMabsent=$(build_path "$gm_no_bun_stub" bash git jq -- bun)
gm_no_bun=$(telegramHome "gm-no-bun")
printf 'TELEGRAM_BOT_TOKEN=SOMETOKEN111\n' > "$gm_no_bun/.claude/channels/telegram/.env"
outGMnoBun=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMabsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_no_bun")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMnoBun" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:telegram_getme: bun absent from PATH should read degraded: (got: $outGMnoBun)"
if grep -qF "SOMETOKEN111" <<<"$outGMnoBun"; then
  fail "cmd:telegram_getme: the raw token must NEVER appear even on a bun-missing wiring failure (got: $outGMnoBun)"
fi
echo "ok: cmd:telegram_getme — bun missing from PATH reads degraded, token still never leaks"

# every case above only ever
# exercised a stub `bun` that prints "ok:"/"fail" to STDOUT. None of them
# covered a child that writes something raw to STDERR containing the token,
# which is exactly the shape that leaked in production (getMe()'s own
# request URL embeds the token in its path: https://api.telegram.org/
# bot<TOKEN>/getMe, and any fetch failure/stack trace naming that URL used to
# be folded into the probe's detail verbatim). These two cases prove the
# redaction independently of what the tests above already cover.
gm_stderr_token_stub="$work/gm-stderr-token-stub"; mkdir -p "$gm_stderr_token_stub"
cat > "$gm_stderr_token_stub/bun" <<'STUB'
#!/usr/bin/env bash
echo "child crashed, raw token dump: $HIMMEL_PROBE_TOKEN" >&2
exit 1
STUB
chmod +x "$gm_stderr_token_stub/bun"
pathGMstderrToken=$(build_path "$gm_stderr_token_stub" bash git jq --)

gm_stderr_token=$(telegramHome "gm-stderr-token")
printf 'TELEGRAM_BOT_TOKEN=LEAKPROBE99887766\n' > "$gm_stderr_token/.claude/channels/telegram/.env"
outGMstderrToken=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMstderrToken" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_stderr_token")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMstderrToken" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:telegram_getme: a child dumping the raw token to stderr should still read degraded: (got: $outGMstderrToken)"
if grep -qF "LEAKPROBE99887766" <<<"$outGMstderrToken"; then
  fail "cmd:telegram_getme: a child that writes the raw token to stderr must NOT leak it into the probe result (got: $outGMstderrToken)"
fi
echo "ok: cmd:telegram_getme — a child dumping the raw token to stderr never leaks it into the probe result"

gm_stderr_url_stub="$work/gm-stderr-url-stub"; mkdir -p "$gm_stderr_url_stub"
cat > "$gm_stderr_url_stub/bun" <<'STUB'
#!/usr/bin/env bash
echo "TypeError: fetch failed: https://api.telegram.org/bot$HIMMEL_PROBE_TOKEN/getMe: getaddrinfo ENOTFOUND api.telegram.org" >&2
exit 1
STUB
chmod +x "$gm_stderr_url_stub/bun"
pathGMstderrUrl=$(build_path "$gm_stderr_url_stub" bash git jq --)

gm_stderr_url=$(telegramHome "gm-stderr-url")
printf 'TELEGRAM_BOT_TOKEN=LEAKPROBE99887766\n' > "$gm_stderr_url/.claude/channels/telegram/.env"
outGMstderrUrl=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMstderrUrl" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_stderr_url")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMstderrUrl" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:telegram_getme: a child echoing a token-bearing URL to stderr should still read degraded: (got: $outGMstderrUrl)"
if grep -qF "LEAKPROBE99887766" <<<"$outGMstderrUrl"; then
  fail "cmd:telegram_getme: a child that echoes a token-bearing request URL to stderr must NOT leak the token into the probe result (got: $outGMstderrUrl)"
fi
echo "$outGMstderrUrl" | jq -e '.detail | contains("[REDACTED]")' >/dev/null \
  || fail "cmd:telegram_getme: the redacted detail should still carry a [REDACTED] marker in place of the token, proving the diagnostic text was scrubbed rather than dropped (got: $outGMstderrUrl)"
echo "ok: cmd:telegram_getme — a child echoing a token-bearing request URL to stderr never leaks the token; diagnostic text otherwise preserved"

# every failure case
# above reads as "probe wiring broken" -- correct for a script that never
# even got to import telegram-api.ts, but WRONG for a genuine network/API
# failure the getMe() call itself observed (DNS, connectivity, Telegram
# unreachable). The real inline script tags that case's stderr with
# "runtime:" before this suite's own redaction step ever sees it; this stub
# reproduces exactly that shape (never touching the real JS import boundary,
# same convention as every other case in this block) to prove probes.js
# routes it to a connectivity-flavoured detail instead of "wiring broken",
# while still never leaking the token.
gm_runtime_network_stub="$work/gm-runtime-network-stub"; mkdir -p "$gm_runtime_network_stub"
cat > "$gm_runtime_network_stub/bun" <<'STUB'
#!/usr/bin/env bash
echo "runtime:TypeError: fetch failed: getaddrinfo ENOTFOUND api.telegram.org (token was $HIMMEL_PROBE_TOKEN)" >&2
exit 1
STUB
chmod +x "$gm_runtime_network_stub/bun"
pathGMruntimeNetwork=$(build_path "$gm_runtime_network_stub" bash git jq --)

gm_runtime_network=$(telegramHome "gm-runtime-network")
printf 'TELEGRAM_BOT_TOKEN=NETFAILTOKEN555\n' > "$gm_runtime_network/.claude/channels/telegram/.env"
outGMruntimeNetwork=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMruntimeNetwork" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_runtime_network")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMruntimeNetwork" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:telegram_getme: a runtime-observed network failure should read degraded: (got: $outGMruntimeNetwork)"
echo "$outGMruntimeNetwork" | jq -e '.detail | (contains("wiring broken") | not)' >/dev/null \
  || fail "cmd:telegram_getme: a runtime-observed network failure must NOT be reported as probe wiring broken: (got: $outGMruntimeNetwork)"
echo "$outGMruntimeNetwork" | jq -e '.detail | (contains("connectivity") or contains("ENOTFOUND"))' >/dev/null \
  || fail "cmd:telegram_getme: a runtime-observed network failure detail should carry a connectivity-flavoured hint: (got: $outGMruntimeNetwork)"
if grep -qF "NETFAILTOKEN555" <<<"$outGMruntimeNetwork"; then
  fail "cmd:telegram_getme: a runtime-observed network failure must NOT leak the token (got: $outGMruntimeNetwork)"
fi
echo "ok: cmd:telegram_getme — a runtime-observed network failure reads degraded with a connectivity detail, not 'probe wiring broken', and never leaks the token"

# The wiring side of the same distinction: an import-stage failure (tagged
# "wiring:" by the real script) must still read as a probe wiring problem,
# proving the fix routes on the tag rather than defaulting everything to
# "runtime" now that both are possible.
gm_wiring_stub="$work/gm-wiring-stub"; mkdir -p "$gm_wiring_stub"
cat > "$gm_wiring_stub/bun" <<'STUB'
#!/usr/bin/env bash
echo "wiring:Error: Cannot find module 'telegram-api.ts'" >&2
exit 1
STUB
chmod +x "$gm_wiring_stub/bun"
pathGMwiring=$(build_path "$gm_wiring_stub" bash git jq --)

gm_wiring=$(telegramHome "gm-wiring")
printf 'TELEGRAM_BOT_TOKEN=WIRINGTOKEN333\n' > "$gm_wiring/.claude/channels/telegram/.env"
outGMwiring=$(HIMMEL_LUNA_CONFIG_PATH="$tg_no_config_w" PATH="$pathGMwiring" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-getme', probe: { type: 'cmd:telegram_getme', envFile: '.claude/channels/telegram/.env', tokenKey: 'TELEGRAM_BOT_TOKEN', apiModule: 'scripts/telegram/telegram-api.ts' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$gm_wiring")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGMwiring" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:telegram_getme: an import-stage (wiring) failure should read degraded: (got: $outGMwiring)"
echo "$outGMwiring" | jq -e '.detail | contains("wiring")' >/dev/null \
  || fail "cmd:telegram_getme: an import-stage failure should still be reported as probe wiring broken: (got: $outGMwiring)"
if grep -qF "WIRINGTOKEN333" <<<"$outGMwiring"; then
  fail "cmd:telegram_getme: an import-stage failure must NOT leak the token (got: $outGMwiring)"
fi
echo "ok: cmd:telegram_getme — an import-stage (wiring) failure still reads as probe wiring broken, never leaks the token"

# ── cmd:whisper_ready ──────────────────────────────────
# HIMMEL_LUNA_CONFIG_PATH points every invocation below at a deliberately
# nonexistent path (probeWhisperReady now consults ~/.himmel/config.json for
# bridge.whisper.{cli,model}, Part B), never the
# real file. A nonexistent path makes loadConfigIfPresent() skip load()
# entirely, matching this whole block's pre-existing, unaffected behavior.
wr_no_config="$work/wr-no-config.json"
# An empty PATH dir for every fixture that exercises the WHISPER_DIR fallback:
# the default binary is looked up on PATH first, so a host whisper-cli must not
# leak into the unpinned cases.
wr_emptypath="$work/wr-emptypath"; mkdir -p "$wr_emptypath"

wr_absent="$work/wr-absent-dir"; mkdir -p "$wr_absent"
outWRabsent=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$wr_absent")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRabsent" | jq -e '.actual == "absent"' >/dev/null \
  || fail "cmd:whisper_ready: empty WHISPER_DIR should read absent: (got: $outWRabsent)"
echo "$outWRabsent" | jq -e '.detail | contains("whisper-cli") and (contains("whisper-cli.exe") | not)' >/dev/null \
  || fail "cmd:whisper_ready: absent detail on a simulated POSIX platform should name the POSIX default binary name 'whisper-cli' (not .exe): (got: $outWRabsent)"
echo "ok: cmd:whisper_ready — no binary reads absent, POSIX default binary name has no .exe"
echo "$outWRabsent" | jq -e '.detail | contains("not on PATH either") and contains("pacman -S whisper-cpp") and contains("brew install whisper-cpp")' >/dev/null \
  || fail "cmd:whisper_ready: absent detail should say it is not on PATH and carry an install hint (got: $outWRabsent)"
echo "ok: cmd:whisper_ready — absent detail carries the whisper-cpp install hint"

# a PINNED binary (WHISPER_CLI) that is missing never claims "not on PATH either":
# the PATH lookup was bypassed, so the claim would be untrue.
outWRpinned=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$wr_absent")', WHISPER_CLI: '$(winpath "$wr_absent")/pinned-whisper-cli', WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRpinned" | jq -e '.actual == "absent" and (.detail | contains("pinned-whisper-cli") and (contains("not on PATH") | not))' >/dev/null \
  || fail "cmd:whisper_ready: a missing pinned WHISPER_CLI must read absent without the 'not on PATH either' claim (got: $outWRpinned)"
echo "ok: cmd:whisper_ready — a missing pinned binary reads absent without the PATH claim"

# whisper-cli on PATH (no WHISPER_CLI, an EMPTY WHISPER_DIR) is the default
# binary, found before the WHISPER_DIR fallback.
wr_pathbin="$work/wr-pathbin"; mkdir -p "$wr_pathbin"
printf 'stub-binary' > "$wr_pathbin/whisper-cli"; chmod +x "$wr_pathbin/whisper-cli"
wr_pathdir="$work/wr-pathdir"; mkdir -p "$wr_pathdir"
printf 'stub-model' > "$wr_pathdir/ggml-small.bin"
printf 'stub-binary' > "$wr_pathdir/whisper-cli"; chmod +x "$wr_pathdir/whisper-cli"
outWRpath=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_pathbin")', WHISPER_DIR: '$(winpath "$wr_pathdir")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRpath" | jq -e '.actual == "present" and (.detail | contains("wr-pathbin/whisper-cli"))' >/dev/null \
  || fail "cmd:whisper_ready: a whisper-cli on PATH should be the resolved binary and read present: (got: $outWRpath)"
echo "ok: cmd:whisper_ready — a whisper-cli on PATH resolves before the WHISPER_DIR fallback"

# a NON-executable whisper-cli earlier on PATH is skipped for the executable one
# behind it (Bun.which in transcribe.ts does the same).
wr_pathnox="$work/wr-pathnox"; mkdir -p "$wr_pathnox"
printf 'stub-binary' > "$wr_pathnox/whisper-cli"; chmod -x "$wr_pathnox/whisper-cli"
outWRnox=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_pathnox"):$(winpath "$wr_pathbin")', WHISPER_DIR: '$(winpath "$wr_pathdir")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRnox" | jq -e '.actual == "present" and (.detail | contains("wr-pathbin/whisper-cli"))' >/dev/null \
  || fail "cmd:whisper_ready: a non-executable whisper-cli earlier on PATH must be skipped for the executable one behind it: (got: $outWRnox)"
echo "ok: cmd:whisper_ready — a non-executable whisper-cli on PATH is skipped for a later executable one"

wr_degraded="$work/wr-degraded-dir"; mkdir -p "$wr_degraded"
printf 'stub-binary' > "$wr_degraded/whisper-cli"; chmod +x "$wr_degraded/whisper-cli"
outWRdegraded=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$wr_degraded")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRdegraded" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:whisper_ready: binary present, model missing should read degraded: (got: $outWRdegraded)"
echo "$outWRdegraded" | jq -e '.detail | contains("whisper-cli") and contains("ggml-small.bin")' >/dev/null \
  || fail "cmd:whisper_ready: degraded detail should name both the default binary and the missing model (got: $outWRdegraded)"
echo "ok: cmd:whisper_ready — binary present, model missing reads degraded"

wr_present="$work/wr-present-dir"; mkdir -p "$wr_present"
printf 'stub-binary' > "$wr_present/whisper-cli"; chmod +x "$wr_present/whisper-cli"
printf 'stub-model' > "$wr_present/ggml-small.bin"
outWRpresent=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$wr_present")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRpresent" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:whisper_ready: binary + model both present should read present: (got: $outWRpresent)"
echo "ok: cmd:whisper_ready — binary + model both present reads present"

# a DIRECTORY sitting at the binary path (a
# stray same-named folder, or a broken/partial install) must never read
# present or degraded from bare fs.existsSync(). It must read absent, same
# as a genuinely missing binary. Ambient WHISPER_CLI/WHISPER_MODEL/
# WHISPER_DIR are explicitly nulled per the task brief's own warning (a real
# operator env value on this machine previously produced a false pass).
wr_dir_binary="$work/wr-dir-binary-dir"; mkdir -p "$wr_dir_binary/whisper-cli"
outWRdirBinary=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$wr_dir_binary")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRdirBinary" | jq -e '.actual == "absent"' >/dev/null \
  || fail "cmd:whisper_ready: a DIRECTORY at the binary path must read absent, never present/degraded: (got: $outWRdirBinary)"
echo "$outWRdirBinary" | jq -e '.detail | test("directory"; "i")' >/dev/null \
  || fail "cmd:whisper_ready: a directory-at-binary-path detail should name the actual problem (got: $outWRdirBinary)"
echo "ok: cmd:whisper_ready — a plain directory at the binary path reads absent, never ready"

# a 0-byte binary (a truncated/interrupted
# download) must read absent, never present.
wr_empty_binary="$work/wr-empty-binary-dir"; mkdir -p "$wr_empty_binary"
: > "$wr_empty_binary/whisper-cli"; chmod +x "$wr_empty_binary/whisper-cli"
outWRemptyBinary=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$wr_empty_binary")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRemptyBinary" | jq -e '.actual == "absent"' >/dev/null \
  || fail "cmd:whisper_ready: a 0-byte binary must read absent, never present: (got: $outWRemptyBinary)"
echo "$outWRemptyBinary" | jq -e '.detail | test("0-byte"; "i")' >/dev/null \
  || fail "cmd:whisper_ready: a 0-byte binary detail should name it a 0-byte file (got: $outWRemptyBinary)"
echo "ok: cmd:whisper_ready — a 0-byte binary (truncated download) reads absent, never ready"

# binary usable, but a 0-byte MODEL (a
# truncated model download: the design's own checklist item warns about
# exactly this) must read degraded, never present.
wr_empty_model="$work/wr-empty-model-dir"; mkdir -p "$wr_empty_model"
printf 'not-empty' > "$wr_empty_model/whisper-cli"; chmod +x "$wr_empty_model/whisper-cli"
: > "$wr_empty_model/ggml-small.bin"
outWRemptyModel=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$wr_empty_model")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRemptyModel" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:whisper_ready: a 0-byte model (binary usable) must read degraded, never present: (got: $outWRemptyModel)"
echo "$outWRemptyModel" | jq -e '.detail | test("0-byte"; "i")' >/dev/null \
  || fail "cmd:whisper_ready: a 0-byte model detail should name it a 0-byte file (got: $outWRemptyModel)"
echo "ok: cmd:whisper_ready — a 0-byte model (truncated download) reads degraded, never ready"

# loadConfigIfPresent used to read
# HIMMEL_LUNA_CONFIG_PATH from the real process.env directly, ignoring
# ctx.env, the same shape as the HOME bug expandHomeForCtx already fixed a
# few files up ("would have resolved against the real operator's
# ~/.claude/channels/telegram/.env in production for any caller not using
# ctx.env.HOME"). Proven the SAME way the pre-existing "cmd:codex_provisioned
# honors ctx.env.HOME" case above proves its own fix: a MINIMAL ctx.env (no
# process.env spread at all) carrying its OWN HIMMEL_LUNA_CONFIG_PATH, set
# alongside a DIFFERENT value on the real subprocess env var. The two
# configs are engineered to disagree on the RESULT, not just wording: the
# ambient config's model file doesn't exist in the whisper dir (would read
# degraded), the ctx config's does (present), so only a genuine ctx.env
# read, not an accidental string match, can make this pass.
wr_ctxenv_dir="$work/wr-ctxenv-dir"; mkdir -p "$wr_ctxenv_dir"
printf 'stub-binary' > "$wr_ctxenv_dir/whisper-cli"; chmod +x "$wr_ctxenv_dir/whisper-cli"
printf 'stub-model' > "$wr_ctxenv_dir/ctx-model.bin"
wr_ctxenv_cfg="$work/wr-ctxenv-config.json"
cat > "$wr_ctxenv_cfg" <<'JSON'
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":true,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ctx-model.bin"}}}
JSON
wr_ambient_cfg="$work/wr-ambient-config.json"
cat > "$wr_ambient_cfg" <<'JSON'
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":true,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ambient-model.bin"}}}
JSON
outWRctxEnvConfig=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$wr_ambient_cfg")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: { WHISPER_DIR: '$(winpath "$wr_ctxenv_dir")', HIMMEL_LUNA_CONFIG_PATH: '$(winpath "$wr_ctxenv_cfg")' },
  platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outWRctxEnvConfig" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:whisper_ready: a ctx.env.HIMMEL_LUNA_CONFIG_PATH override must be honored over the ambient process.env one (got: $outWRctxEnvConfig)"
echo "$outWRctxEnvConfig" | jq -e '.detail | test("ambient-model"; "i") | not' >/dev/null \
  || fail "cmd:whisper_ready: must not have consulted the ambient process.env config at all (got: $outWRctxEnvConfig)"
echo "ok: cmd:whisper_ready — a ctx.env HIMMEL_LUNA_CONFIG_PATH override is honored, not the ambient process.env one"

# ── cmd:python_interpreter ─────────────────────────────
pi_absent_stub="$work/pi-absent-bin"; mkdir -p "$pi_absent_stub"
pathPIabsent=$(build_path "$pi_absent_stub" bash git jq -- python python3)
outPIabsent=$(PATH="$pathPIabsent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'python-interpreter', probe: { type: 'cmd:python_interpreter', cmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPIabsent" | jq -e '.actual == "absent"' >/dev/null \
  || fail "cmd:python_interpreter: nothing on PATH should read absent: (got: $outPIabsent)"
echo "ok: cmd:python_interpreter — absent when nothing resolves on PATH"

# present: a stub interpreter that actually RUNS the given script (not just
# resolves) and echoes the marker back. Also proves PYTHONHOME is threaded
# to the child (named in the detail), not just read from the real process env.
pi_present_stub="$work/pi-present-bin"; mkdir -p "$pi_present_stub"
cat > "$pi_present_stub/python" <<'STUB'
#!/usr/bin/env bash
echo HIMMEL_PY_OK
exit 0
STUB
chmod +x "$pi_present_stub/python"
pathPIpresent=$(build_path "$pi_present_stub" bash git jq --)
outPIpresent=$(PATH="$pathPIpresent" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'python-interpreter', probe: { type: 'cmd:python_interpreter', cmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PYTHONHOME: '$(winpath "$pi_present_stub")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPIpresent" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:python_interpreter: a working stub interpreter should read present: (got: $outPIpresent)"
echo "$outPIpresent" | jq -e '.detail | contains("PYTHONHOME")' >/dev/null \
  || fail "cmd:python_interpreter: present detail should name the PYTHONHOME actually threaded to the child (got: $outPIpresent)"
echo "ok: cmd:python_interpreter — a working interpreter that runs the script reads present, PYTHONHOME threaded through"

# degraded: mimics the REAL Windows Store python.exe app-execution alias,
# resolves on PATH but exits non-zero without ever running the given script.
pi_stub_stub="$work/pi-stub-bin"; mkdir -p "$pi_stub_stub"
cat > "$pi_stub_stub/python" <<'STUB'
#!/usr/bin/env bash
echo "Python was not found; run without arguments to install from the Microsoft Store." >&2
exit 9009
STUB
chmod +x "$pi_stub_stub/python"
pathPIstub=$(build_path "$pi_stub_stub" bash git jq --)
outPIstub=$(PATH="$pathPIstub" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'python-interpreter', probe: { type: 'cmd:python_interpreter', cmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPIstub" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:python_interpreter: a Windows-Store-alias-shaped stub should read degraded, not absent: (got: $outPIstub)"
echo "ok: cmd:python_interpreter — a resolved-but-stub interpreter (Windows Store alias shape) reads degraded, never absent"

# ── distinct-tokens ────────────────────────────────────
dt_both_absent="$work/dt-both-absent"; mkdir -p "$dt_both_absent/.claude/channels/telegram"
outDTbothAbsent=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-distinct-tokens', probe: { type: 'distinct-tokens', envFileA: '.claude/channels/telegram/.env', tokenKeyA: 'TELEGRAM_BOT_TOKEN', envFileB: '.env', tokenKeyB: 'TELEGRAM_BOT_TOKEN' } };
const ctx = { repoRoot: '$(winpath "$dt_both_absent")', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$dt_both_absent")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDTbothAbsent" | jq -e '.actual == "present"' >/dev/null \
  || fail "distinct-tokens: both unconfigured should read present (nothing to collide): (got: $outDTbothAbsent)"
echo "ok: distinct-tokens — both tokens unconfigured reads present"

dt_only_a="$work/dt-only-a"; mkdir -p "$dt_only_a/.claude/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN=AAA111\n' > "$dt_only_a/.claude/channels/telegram/.env"
outDTonlyA=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-distinct-tokens', probe: { type: 'distinct-tokens', envFileA: '.claude/channels/telegram/.env', tokenKeyA: 'TELEGRAM_BOT_TOKEN', envFileB: '.env', tokenKeyB: 'TELEGRAM_BOT_TOKEN' } };
const ctx = { repoRoot: '$(winpath "$dt_only_a")', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$dt_only_a")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDTonlyA" | jq -e '.actual == "present"' >/dev/null \
  || fail "distinct-tokens: only the bridge token configured should read present: (got: $outDTonlyA)"
echo "ok: distinct-tokens — only one side configured reads present"

dt_distinct="$work/dt-distinct"; mkdir -p "$dt_distinct/.claude/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN=AAA111\n' > "$dt_distinct/.claude/channels/telegram/.env"
printf 'TELEGRAM_BOT_TOKEN=BBB222\n' > "$dt_distinct/.env"
outDTdistinct=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-distinct-tokens', probe: { type: 'distinct-tokens', envFileA: '.claude/channels/telegram/.env', tokenKeyA: 'TELEGRAM_BOT_TOKEN', envFileB: '.env', tokenKeyB: 'TELEGRAM_BOT_TOKEN' } };
const ctx = { repoRoot: '$(winpath "$dt_distinct")', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$dt_distinct")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDTdistinct" | jq -e '.actual == "present"' >/dev/null \
  || fail "distinct-tokens: two DIFFERENT tokens should read present: (got: $outDTdistinct)"
echo "ok: distinct-tokens — two distinct tokens reads present"

dt_collision="$work/dt-collision"; mkdir -p "$dt_collision/.claude/channels/telegram"
printf 'TELEGRAM_BOT_TOKEN=SAMETOKEN999\n' > "$dt_collision/.claude/channels/telegram/.env"
printf 'TELEGRAM_BOT_TOKEN=SAMETOKEN999\n' > "$dt_collision/.env"
outDTcollision=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-distinct-tokens', probe: { type: 'distinct-tokens', envFileA: '.claude/channels/telegram/.env', tokenKeyA: 'TELEGRAM_BOT_TOKEN', envFileB: '.env', tokenKeyB: 'TELEGRAM_BOT_TOKEN' } };
const ctx = { repoRoot: '$(winpath "$dt_collision")', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { TELEGRAM_ACCESS_PATH: '', TELEGRAM_ENV: '', HOME: '$(winpath "$dt_collision")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDTcollision" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "distinct-tokens: two IDENTICAL tokens should read degraded: (got: $outDTcollision)"
echo "$outDTcollision" | jq -e '.detail | test("IDENTICAL")' >/dev/null \
  || fail "distinct-tokens: degraded detail should call out the collision (got: $outDTcollision)"
echo "ok: distinct-tokens — two identical non-empty tokens (bridge vs jira-nudge relay) reads degraded"

printf 'TELEGRAM_BOT_TOKEN=RELAYFIXTURE222\n' > "$work/pj-target/.env"
outPJdt=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'telegram-distinct-tokens', probe: { type: 'distinct-tokens', envFileA: '.claude/channels/telegram/.env', tokenKeyA: 'TELEGRAM_BOT_TOKEN', envFileB: '.env', tokenKeyB: 'TELEGRAM_BOT_TOKEN' } };
const ctx = { repoRoot: '$(winpath "$work/pj-target")', targetPath: '$(winpath "$work/pj-target")', scope: 'project',
  env: Object.assign({}, process.env, { TELEGRAM_ACCESS_PATH: '', TELEGRAM_ENV: '', HOME: '$(winpath "$pj_home")', HIMMEL_LUNA_CONFIG_PATH: '$(winpath "$pj_cfg")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPJdt" | jq -e '.actual == "present" and (has("cleanAbsence") | not) and (.detail | test("nothing to collide") | not)' >/dev/null \
  || fail "distinct-tokens: project scope should read the main token via the bridge env path, not report clean absence: (got: $outPJdt)"
echo "ok: distinct-tokens — project scope resolves the main token via the bridge env path"

# ── luna-sources ───────────────────────────────────────
# Stub `python`: dispatches on the LAST argv (the --probe SOURCE value),
# mimicking fetch-health.py's own --probe <source> contract exactly (JSON on
# stdout + rc 0/1; argparse's fixed rc 2 for a genuinely unrecognized source,
# with the EXACT stderr wording run_single_probe's own ValueError produces:
# "unknown probe source: '<name>' (valid sources: ...)", since the probe
# disambiguates rc=2 by matching that literal text, not the bare code; a
# SEPARATE rc=2 case (bad-flag-source) deliberately does NOT carry that text,
# proving an unrelated usage error is never misclassified as "unrecognized
# source"). Fakes the SUBPROCESS boundary, never a JS mock of the aggregator.
luna_stub="$work/luna-py-bin"; mkdir -p "$luna_stub"
cat > "$luna_stub/python" <<'STUB'
#!/usr/bin/env bash
source_name="${@: -1}"
case "$source_name" in
  reddit|x-fxtwitter)
    printf '{"status":"ok","reason":"reachable"}\n'
    exit 0
    ;;
  firecrawl)
    printf '{"status":"auth-or-cookie-expired","reason":"Firecrawl API key rejected"}\n'
    exit 1
    ;;
  cookie-missing-source)
    printf '{"status":"auth-or-cookie-expired","reason":"reddit cookie file missing"}\n'
    exit 1
    ;;
  cooldown-source)
    printf '{"status":"cooldown","reason":"instagram cooldown (http-429) until 2026-10-05T00:00:00Z; probe skipped"}\n'
    exit 0
    ;;
  ghost-source)
    echo "fetch-health.py: error: unknown probe source: 'ghost-source' (valid sources: bitbucket, firecrawl, github, reddit, ...)" >&2
    exit 2
    ;;
  bad-flag-source)
    echo "fetch-health.py: error: unrecognized arguments: --some-future-flag" >&2
    exit 2
    ;;
  *)
    exit 1
    ;;
esac
STUB
chmod +x "$luna_stub/python"
pathLuna=$(build_path "$luna_stub" bash git jq --)

outLunaAllOk=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['reddit', 'x-fxtwitter'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaAllOk" | jq -e '.actual == "present"' >/dev/null \
  || fail "luna-sources: all configured sources ok should read present: (got: $outLunaAllOk)"
echo "ok: luna-sources — all configured sources healthy reads present"

outLunaOneAuth=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['reddit', 'firecrawl'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaOneAuth" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "luna-sources: one CONFIGURED-but-broken source (rejected key, not a missing one) among others ok should read degraded: (got: $outLunaOneAuth)"
echo "$outLunaOneAuth" | jq -e '.detail | contains("firecrawl") and contains("auth-or-cookie-expired")' >/dev/null \
  || fail "luna-sources: degraded detail should name the failing source + status (got: $outLunaOneAuth)"
echo "$outLunaOneAuth" | jq -e '.detail | test("not configured"; "i") | not' >/dev/null \
  || fail "luna-sources: a REJECTED (not missing) credential must be bucketed as unhealthy, never as unconfigured (got: $outLunaOneAuth)"
echo "ok: luna-sources — one CONFIGURED-but-broken source among others ok reads degraded, naming it, never bucketed as unconfigured"

# a source the
# adopter simply never CONFIGURED (fetch-health.py's reason names an absent
# credential/artifact, e.g. "reddit cookie file missing") must warn
# (actual:absent, remapped to severity:degraded by status-report.js's S2
# block), NOT fail like a genuinely broken configured source. Distinguishable
# in detail from the configured-but-broken case above ("not configured yet"
# vs. "unhealthy").
outLunaOneUnconfigured=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['reddit', 'cookie-missing-source'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaOneUnconfigured" | jq -e '.actual == "absent"' >/dev/null \
  || fail "luna-sources: one UNCONFIGURED source (credential/artifact simply missing) among others ok must read absent (warn), not degraded (fail): (got: $outLunaOneUnconfigured)"
echo "$outLunaOneUnconfigured" | jq -e '.detail | contains("cookie-missing-source") and test("not configured"; "i")' >/dev/null \
  || fail "luna-sources: unconfigured detail should name the source and say it is not configured yet (got: $outLunaOneUnconfigured)"
echo "$outLunaOneUnconfigured" | jq -e '.detail | test("unhealthy"; "i") | not' >/dev/null \
  || fail "luna-sources: an unconfigured source must not be worded like a broken/unhealthy one (got: $outLunaOneUnconfigured)"
echo "ok: luna-sources — one unconfigured source among others ok reads absent (warn), distinguishable from a configured-but-broken source"

# a source on COOLDOWN (the Instagram throttle after a 429 or a
# challenge) is deliberately waiting, not broken. It must warn (absent), never
# fail (degraded), and say so in its own words.
outLunaCooldown=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['reddit', 'cooldown-source'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaCooldown" | jq -e '.actual == "absent"' >/dev/null \
  || fail "luna-sources: a source on cooldown must read absent (warn), not degraded (fail): (got: $outLunaCooldown)"
echo "$outLunaCooldown" | jq -e '.detail | contains("cooldown-source") and test("cooldown"; "i") and (test("unhealthy"; "i") | not)' >/dev/null \
  || fail "luna-sources: cooldown detail should name the source and say cooldown, never unhealthy (got: $outLunaCooldown)"
echo "ok: luna-sources — a source on cooldown reads absent (warn), never degraded"

# Nothing configured at all: every named source is unconfigured (no problems,
# no healthy sources either): still warn (absent), same tier as the mixed
# case above, never a fail.
outLunaAllUnconfigured=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['cookie-missing-source'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaAllUnconfigured" | jq -e '.actual == "absent"' >/dev/null \
  || fail "luna-sources: every configured source unconfigured (nothing configured at all) should read absent (warn): (got: $outLunaAllUnconfigured)"
echo "ok: luna-sources — nothing configured at all (every source unconfigured) reads absent (warn), never a fail"

# Mixed: a configured-but-broken source AND an unconfigured one in the SAME
# sweep: the broken one must still force the fail tier (degraded), and both
# groups must remain distinguishable in the one combined detail.
outLunaMixed=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['firecrawl', 'cookie-missing-source'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaMixed" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "luna-sources: a configured-but-broken source alongside an unconfigured one must still read degraded (fail wins): (got: $outLunaMixed)"
echo "$outLunaMixed" | jq -e '.detail | contains("firecrawl") and test("unhealthy"; "i") and contains("cookie-missing-source") and test("not configured"; "i")' >/dev/null \
  || fail "luna-sources: the mixed detail must name BOTH the broken source (unhealthy) and the unconfigured one (not configured), distinguishably (got: $outLunaMixed)"
echo "ok: luna-sources — a configured-but-broken source alongside an unconfigured one reads degraded (fail wins), naming both groups distinguishably"

# a profile naming a
# source fetch-health.py has never heard of (typo, renamed, dropped upstream)
# used to fold into a footnote and still read 'present': a fail-open-
# silently shape (violating the loud-degradation rule): a source that isn't
# being monitored at all must never hide behind an otherwise-green verdict.
# Pins the fix: one healthy + one unrecognized must NOT report present.
outLunaOneUnrecognized=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['reddit', 'ghost-source'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaOneUnrecognized" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "luna-sources: one unrecognized source among others ok must NOT read present (fail-open-silently): (got: $outLunaOneUnrecognized)"
echo "$outLunaOneUnrecognized" | jq -e '.detail | contains("ghost-source") and test("not recognized"; "i") and test("not being monitored"; "i")' >/dev/null \
  || fail "luna-sources: degraded detail should name the unrecognized source and say plainly it is not being monitored (got: $outLunaOneUnrecognized)"
echo "ok: luna-sources — one unrecognized-by-fetch-health.py source among others ok reads degraded, never present"

# The ambiguity check: a DIFFERENT rc=2 usage error (not the documented
# 'unknown probe source' wording) must fold into `problems` (a wiring
# problem), never be silently treated as the same "unrecognized source" case.
outLunaAmbiguousRc2=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['reddit', 'bad-flag-source'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaAmbiguousRc2" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "luna-sources: a rc=2 usage error NOT worded 'unknown probe source' must still read degraded: (got: $outLunaAmbiguousRc2)"
echo "$outLunaAmbiguousRc2" | jq -e '.detail | contains("unexpected usage error") and (test("not recognized"; "i") | not)' >/dev/null \
  || fail "luna-sources: an ambiguous rc=2 must be labeled a wiring problem, NOT misclassified as 'unrecognized source' (got: $outLunaAmbiguousRc2)"
echo "ok: luna-sources — an rc=2 NOT matching the documented 'unknown probe source' wording is never misclassified as an unrecognized source"

# every named source
# unrecognized means NOTHING is being monitored at all: a profile
# configuration error, not a lesser signal than the "one bad entry among
# healthy ones" case above. Must read degraded (fail), never absent (warn).
# It must not collapse into the same benign verdict as "genuinely nothing
# configured" (empty sources list / every source merely unconfigured, both
# tested elsewhere in this file).
outLunaAllSkip=$(PATH="$pathLuna" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: ['ghost-source'], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaAllSkip" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "luna-sources: every configured source unrecognized (nothing evaluated) should read degraded (fail — nothing is monitored at all): (got: $outLunaAllSkip)"
echo "$outLunaAllSkip" | jq -e '.detail | contains("ghost-source") and test("not recognized"; "i")' >/dev/null \
  || fail "luna-sources: all-unrecognized detail should name the source and say it is not recognized (got: $outLunaAllSkip)"
echo "ok: luna-sources — every configured source unrecognized (nothing evaluated) reads degraded (fail), never warn"

outLunaEmpty=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'luna-sources', probe: { type: 'luna-sources', script: 'scripts/luna/fetch-health.py', sources: [], pythonCmd: 'python' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outLunaEmpty" | jq -e '.actual == "absent"' >/dev/null \
  || fail "luna-sources: an empty sources list should read absent: (got: $outLunaEmpty)"
echo "ok: luna-sources — an empty configured-sources list reads absent"

# ── cmd:codex_provisioned ─────────────────────────
# the fixture must plant a himmel-marketplace
# cache ENTRY (matching install-himmel-codex.sh's own MARKET="himmel"
# constant), not just an empty plugins/cache dir. See the probe's own
# comment for why a bare cache dir is not himmel-specific evidence.
codex_home_present="$work/codex-home-present"; mkdir -p "$codex_home_present/plugins/cache/himmel/himmel-ops/0.1.0"
codex_bin_stub="$work/codex-bin-stub"
: > "$codex_bin_stub"
chmod +x "$codex_bin_stub"

outCodexP=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CODEX_BIN: '$(winpath "$codex_bin_stub")', CODEX_HOME: '$(winpath "$codex_home_present")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexP" | jq -e '.actual == "present"' >/dev/null || fail "cmd:codex_provisioned present (bin resolves + himmel-marketplace plugin cache exists): (got: $outCodexP)"

# a NON-empty cache dir with entries for OTHER
# marketplaces only (no himmel/ subdir at all) must NOT read present: codex
# itself is clearly in real use, but the himmel companion specifically was
# never provisioned.
codex_home_other_market="$work/codex-home-other-market"; mkdir -p "$codex_home_other_market/plugins/cache/openai-bundled/some-plugin/1.0.0"
outCodexOM=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CODEX_BIN: '$(winpath "$codex_bin_stub")', CODEX_HOME: '$(winpath "$codex_home_other_market")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexOM" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:codex_provisioned degraded (cache has OTHER marketplaces only, no himmel/ subdir): (got: $outCodexOM)"
echo "$outCodexOM" | jq -e '.detail | contains("himmel companion is not provisioned")' >/dev/null \
  || fail "cmd:codex_provisioned other-marketplace-only detail should name the himmel-specific gap (got: $outCodexOM)"

codex_home_no_cache="$work/codex-home-no-cache"; mkdir -p "$codex_home_no_cache"
outCodexD=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CODEX_BIN: '$(winpath "$codex_bin_stub")', CODEX_HOME: '$(winpath "$codex_home_no_cache")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexD" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:codex_provisioned degraded (bin resolves, no plugin cache — never provisioned): (got: $outCodexD)"
echo "$outCodexD" | jq -e '.detail | contains("never provisioned")' >/dev/null || fail "cmd:codex_provisioned degraded detail should say never provisioned (got: $outCodexD)"

codex_scrub_stub="$work/codex-scrub-bin"; mkdir -p "$codex_scrub_stub"
pathCodexScrubbed=$(build_path "$codex_scrub_stub" bash git jq -- codex)
outCodexA=$(PATH="$pathCodexScrubbed" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const env = Object.assign({}, process.env);
delete env.CODEX_BIN;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexA" | jq -e '.actual == "absent"' >/dev/null || fail "cmd:codex_provisioned absent (codex not on PATH, no CODEX_BIN): (got: $outCodexA)"

outCodexAoverride=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CODEX_BIN: '$(winpath "$work")/nonexistent-codex' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexAoverride" | jq -e '.actual == "absent"' >/dev/null || fail "cmd:codex_provisioned absent (CODEX_BIN set but unusable, no PATH fallback): (got: $outCodexAoverride)"
echo "$outCodexAoverride" | jq -e '.detail | contains("CODEX_BIN set but")' >/dev/null || fail "cmd:codex_provisioned CODEX_BIN-unusable detail should name it (got: $outCodexAoverride)"
echo "ok: cmd:codex_provisioned (codex-cli) present/degraded/absent, including CODEX_BIN override semantics"

# ── cmd:codex_provisioned: ctx.env HOME/CODEX_HOME divergence ─
# the codexHome resolution used to read the REAL
# os.homedir() whenever CODEX_HOME was unset, ignoring ctx.env.HOME entirely
# the same hermeticity class as which's round-5 fix. Proven
# with a MINIMAL ctx.env (no process.env spread at all) carrying only
# CODEX_BIN + a HOME that diverges from the real process env. Only a fix
# that actually reads ctx.env.HOME can find the plugin cache planted there.
codex_ctxenv_home="$work/codex-ctxenv-home"; mkdir -p "$codex_ctxenv_home/.codex/plugins/cache/himmel/himmel-ops/0.1.0"
codex_ctxenv_bin="$work/codex-ctxenv-bin"; : > "$codex_ctxenv_bin"; chmod +x "$codex_ctxenv_bin"
outCodexCtxEnv=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: { CODEX_BIN: '$(winpath "$codex_ctxenv_bin")', HOME: '$(winpath "$codex_ctxenv_home")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexCtxEnv" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:codex_provisioned should resolve the plugin cache via ctx.env.HOME (not process.env/os.homedir()): (got: $outCodexCtxEnv)"
echo "ok: cmd:codex_provisioned honors ctx.env.HOME for a hermetic caller with a fully-controlled env, diverging from process.env"

# An explicit ctx.env.CODEX_HOME wins over the HOME-derived default: the
# fixture HOME here deliberately carries NO .codex/plugins/cache, so a fix
# that fell back to the HOME-derived path instead of the explicit CODEX_HOME
# would misread this as degraded.
codex_ctxenv_home2="$work/codex-ctxenv-home2"; mkdir -p "$codex_ctxenv_home2"
codex_ctxenv_codexhome="$work/codex-ctxenv-codexhome"; mkdir -p "$codex_ctxenv_codexhome/plugins/cache/himmel/himmel-ops/0.1.0"
outCodexCtxEnv2=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: { CODEX_BIN: '$(winpath "$codex_ctxenv_bin")', HOME: '$(winpath "$codex_ctxenv_home2")', CODEX_HOME: '$(winpath "$codex_ctxenv_codexhome")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexCtxEnv2" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:codex_provisioned: explicit ctx.env.CODEX_HOME should win over the HOME-derived default (got: $outCodexCtxEnv2)"
echo "ok: cmd:codex_provisioned honors an explicit ctx.env.CODEX_HOME over the HOME-derived default"

# CodeRabbit fix (coderabbit-1): CODEX_HOME PRESENT
# but set to an EMPTY STRING: path.join('', 'plugins', 'cache') produces a
# RELATIVE path, which existsSync would resolve against the wrong thing
# (the current process's cwd) if not guarded. Must read degraded, naming
# the bad value, never silently probe cwd.
outCodexEmptyHome=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'codex-cli');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: { CODEX_BIN: '$(winpath "$codex_ctxenv_bin")', HOME: '$(winpath "$codex_ctxenv_home2")', CODEX_HOME: '' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outCodexEmptyHome" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:codex_provisioned degraded (CODEX_HOME present but empty-string -> relative path, must not probe cwd): (got: $outCodexEmptyHome)"
echo "$outCodexEmptyHome" | jq -e '.detail | contains("non-absolute")' >/dev/null \
  || fail "cmd:codex_provisioned empty-CODEX_HOME detail should name the non-absolute path (got: $outCodexEmptyHome)"
echo "ok: cmd:codex_provisioned degraded when CODEX_HOME is present but empty (relative-path guard)"

# ── cmd:cadence_armed (pipeline-cadence) ──────────────────────
pc_armed_dir="$work/pc-armed-dir"; mkdir -p "$pc_armed_dir"
cat > "$pc_armed_dir/pipeline-harvest.sh" <<'SH'
# himmel-cadence-runner-format: 7
SH
outPCp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'pipeline-cadence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PIPELINE_BAT_DIR: '$(winpath "$pc_armed_dir")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPCp" | jq -e '.actual == "present"' >/dev/null || fail "cmd:cadence_armed present (pipeline-cadence armed): (got: $outPCp)"

pc_unarmed_dir="$work/pc-unarmed-dir"; mkdir -p "$pc_unarmed_dir"
outPCa=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'pipeline-cadence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PIPELINE_BAT_DIR: '$(winpath "$pc_unarmed_dir")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPCa" | jq -e '.actual == "absent"' >/dev/null || fail "cmd:cadence_armed absent (pipeline-cadence not armed): (got: $outPCa)"
echo "$outPCa" | jq -e '.detail | contains("not armed")' >/dev/null || fail "cmd:cadence_armed absent detail should say not armed (got: $outPCa)"

pc_no_resolver="$work/pc-no-resolver"; mkdir -p "$pc_no_resolver/scripts/lib"
outPCnr=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'pipeline-cadence');
const ctx = { repoRoot: '$(winpath "$pc_no_resolver")', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PIPELINE_BAT_DIR: '$(winpath "$pc_unarmed_dir")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPCnr" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:cadence_armed degraded (resolver missing — probe wiring broken): (got: $outPCnr)"
echo "$outPCnr" | jq -e '.detail | contains("cannot source resolver")' >/dev/null || fail "cmd:cadence_armed missing-resolver detail should name the sourcing failure (got: $outPCnr)"

# ── cmd:cadence_armed: spawn error -> degraded, NOT absent.
# PATH:'' alone no longer un-resolves bash (resolveProbeBash()'s
# Git-for-Windows/posix fallback candidates below aren't PATH-gated: see
# the no_such_bash_w comment above). HIMMELCTL_BASH pinned to a path that is
# never created is what actually forces the spawn error and exercises the
# r.error branch.
outPCse=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'pipeline-cadence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: { PATH: '', PIPELINE_BAT_DIR: '$(winpath "$pc_unarmed_dir")', HIMMELCTL_BASH: '$no_such_bash_w' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPCse" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:cadence_armed degraded (spawn error, bash unresolvable): (got: $outPCse)"
echo "$outPCse" | jq -e '.detail | contains("spawn error")' >/dev/null || fail "cmd:cadence_armed spawn-error detail should name it (got: $outPCse)"

pc_bad_fn="$work/pc-bad-fn"; mkdir -p "$pc_bad_fn/scripts/lib"
cat > "$pc_bad_fn/scripts/lib/cadence-format.sh" <<'SH'
cadence_runner_stamp() { return 5; }
SH
outPCnf=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'pipeline-cadence');
const ctx = { repoRoot: '$(winpath "$pc_bad_fn")', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PIPELINE_BAT_DIR: '$(winpath "$pc_unarmed_dir")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPCnf" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:cadence_armed degraded (unexpected rc=5 from cadence_runner_stamp): (got: $outPCnf)"
echo "$outPCnf" | jq -e '.detail | contains("unexpected rc")' >/dev/null || fail "cmd:cadence_armed unexpected-rc detail should name it (got: $outPCnf)"
echo "ok: cmd:cadence_armed (pipeline-cadence) present/absent/degraded (resolver missing / spawn error / unexpected rc)"

# CodeRabbit fix (coderabbit-3): cadence_runner_stamp
# conflates "genuinely unarmed" and "dir exists but unreadable" into the
# SAME rc 1, the absent-vs-degraded conflation this whole ticket exists to
# kill. Pre-checked in the probe script via a distinct exit code (4). On
# Windows/NTFS, chmod 000 does not reliably deny the OWNING user read
# access the way it does on POSIX, detected here (not assumed) via a real
# bash `[ -r ... ]` probe against the fixture BEFORE asserting anything, so
# this skips cleanly (with a note) instead of false-failing on a platform
# where the fixture itself can't be constructed; POSIX CI exercises it.
pc_unreadable_dir="$work/pc-unreadable-dir"; mkdir -p "$pc_unreadable_dir"
chmod 000 "$pc_unreadable_dir" 2>/dev/null || true
if bash -c "[ -r \"$(winpath "$pc_unreadable_dir")\" ]" 2>/dev/null; then
  chmod 755 "$pc_unreadable_dir" 2>/dev/null || true
  echo "ok: cmd:cadence_armed unreadable-dir case SKIPPED — chmod 000 is not enforced for the owning user on this platform (Windows/NTFS); POSIX CI exercises it"
else
  outPCur=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'pipeline-cadence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PIPELINE_BAT_DIR: '$(winpath "$pc_unreadable_dir")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
  chmod 755 "$pc_unreadable_dir" 2>/dev/null || true
  echo "$outPCur" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "cmd:cadence_armed degraded (dir exists but is not readable — distinct from genuinely unarmed): (got: $outPCur)"
  echo "$outPCur" | jq -e '.detail | contains("not readable")' >/dev/null \
    || fail "cmd:cadence_armed unreadable-dir detail should name it (got: $outPCur)"
  echo "ok: cmd:cadence_armed — an existing-but-unreadable dir reads degraded, distinguished from genuinely unarmed (absent)"
fi

# ── cmd:cadence_armed: envVar/defaultSubdir wiring sanity for graphmap-cadence ──
# the full present/absent/degraded matrix is pinned once above for the shared
# probe TYPE; this confirms the item's OWN envVar override actually routes to
# ITS OWN dir, not a shared/copy-pasted one.
gc_armed_dir="$work/gc-armed-dir"; mkdir -p "$gc_armed_dir"
cat > "$gc_armed_dir/graphmap-luna.sh" <<'SH'
# himmel-cadence-runner-format: 7
SH
outGCp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'graphmap-cadence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { GRAPHMAP_BAT_DIR: '$(winpath "$gc_armed_dir")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGCp" | jq -e '.actual == "present"' >/dev/null || fail "cmd:cadence_armed (graphmap-cadence) present via GRAPHMAP_BAT_DIR: (got: $outGCp)"
echo "ok: cmd:cadence_armed envVar wiring — graphmap-cadence routes to its OWN dir"

# ── cmd:guardrail_block_status (fixture item) ──
# guardrail-block.mjs grew a `status --json` verb enumerating
# all 3 expected GUARDRAILS hooks with per-hook presence + node/wrapper/
# script resolution, and the probe now consumes it instead of the plain
# `guardrail-mode=<mode> node-resolves=<yes|no>` text line (which only ever
# proved "at least one owned hook exists and ITS node path resolves":
# detectMode()'s `.some()`, nodeResolves()'s first-match return). This
# fixture is DELIBERATELY a 1-of-3 partial install (only auto-approve-safe-
# bash.sh wired, and even that one hook's wrapper/script paths are FAKE
# /x/... paths that don't resolve), exactly what used to false-green as
# 'present', and what the round-3 fix could only bound to
# 'degraded' for lack of per-hook data. It must still read degraded: the
# genuine 'present' path is proven separately below (full-install fixture).
gb_node_stub="$work/gb-node-stub"; : > "$gb_node_stub"; chmod +x "$gb_node_stub"
# A REAL, RUNNABLE stub file for the baked bash path too
# then codex-adv-3): every fixture below that hardcoded the literal string
# "/bin/bash" was a POSIX-only path that never resolves on native Windows
# (fs.existsSync('/bin/bash') is false here), harmless before bashResolves
# existed, but now feeds directly into `complete`. `chmod +x` on both stubs
# the new node/bash usability check requires X_OK
# a POSIX CI run would otherwise fail the full-install fixture below on a
# plain non-executable stub file (Windows' X_OK is a no-op, so this was
# masked here, but not on POSIX).
gb_bash_stub="$work/gb-bash-stub"; : > "$gb_bash_stub"; chmod +x "$gb_bash_stub"
gb_settings_present="$work/gb-settings-present/.claude"; mkdir -p "$gb_settings_present"
# this fixture used to hardcode the literal
# string "/bin/bash" for GUARDRAIL_BASH, which RESOLVES on POSIX (ubuntu
# CI has a real /bin/bash) but never resolves on native Windows. The
# assertion below names the EXACT combination of broken parts
# ("bash/wrapper/script"), so a platform where bash happens to resolve
# would drop the "bash/" prefix and string-mismatch, red on the public
# mirror's ubuntu shell-unit job while staying green here. Fixed by baking
# a DELIBERATELY dead bash path instead (this fixture already wants
# everything about the one wired hook to be broken, so a genuinely
# nonexistent bash path is thematically consistent, not just a workaround):
# now bashResolves is false on EVERY platform, and the asserted detail
# string is identical everywhere.
gb_dead_bash_present="$(winpath "$work")/nonexistent-bash-for-partial-install"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const deadBashPath = '$gb_dead_bash_present';
const command = 'GUARDRAIL_BASH=' + JSON.stringify(deadBashPath) + ' ' + JSON.stringify(nodePath) + ' \"/x/scripts/hooks/guardrail-skip-in-himmel.js\" \"/x/scripts/hooks/auto-approve-safe-bash.sh\"';
const settings = { hooks: { PreToolUse: [ { matcher: 'Bash', hooks: [ { type: 'command', command } ] } ] } };
fs.writeFileSync('$(winpath "$gb_settings_present")/settings.json', JSON.stringify(settings, null, 2));
"
outGBp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_present")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBp" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a 1-of-3-hooks partial install (mode=global, node-resolves=yes for the one wired hook, but its bash/wrapper/script paths are fake) must read degraded, NEVER present: (got: $outGBp)"
echo "$outGBp" | jq -e '.detail | contains("block-edit-on-main.sh: missing")' >/dev/null \
  || fail "cmd:guardrail_block_status partial-install detail should name the missing hooks (got: $outGBp)"
echo "$outGBp" | jq -e '.detail | contains("auto-approve-safe-bash.sh: bash/wrapper/script path does not resolve")' >/dev/null \
  || fail "cmd:guardrail_block_status partial-install detail should name the wired hook's own broken paths, including its (now deliberately dead, platform-invariant) bash path (got: $outGBp)"
echo "ok: cmd:guardrail_block_status — a partial (1-of-3) install reads degraded, never a false present, with per-hook detail"

# ── full (3-of-3) install, every hook's matcher CORRECT and every path
# (bash/node/wrapper/script) genuinely resolving → present ─────────────────
# whole point: `complete` in status --json can only be true
# when EVERY GUARDRAILS hook is present, its ACTUAL matcher exactly matches
# what it needs for full tool coverage, and bash/node/wrapper/script paths
# ALL resolve, so a genuinely fully-armed machine now reads present instead
# of being permanently bounded to degraded. this fixture bakes
# wrapper/script paths under $repo_root_w, so its ctx.env below PINS
# HIMMEL_REPO to that same $repo_root_w, hermetic against whatever
# HIMMEL_REPO the ambient shell running this suite happens to carry (a real
# operator machine auto-sets it in ~/.claude/settings.json, typically
# pointing at the PRIMARY checkout, not necessarily this worktree); without
# the pin, guardrail-block.mjs's trust-anchor check would compare this
# fixture's baked paths against a DIFFERENT checkout and read a false
# anchor mismatch.
gb_settings_full="$work/gb-settings-full/.claude"; mkdir -p "$gb_settings_full"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const bashPath = '$(winpath "$gb_bash_stub")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const matchers = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
const wrapper = repoRoot + '/scripts/hooks/guardrail-skip-in-himmel.js';
const groups = basenames.map((basename) => ({
  matcher: matchers[basename],
  hooks: [ { type: 'command', command: 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(repoRoot + '/scripts/hooks/' + basename) } ],
}));
fs.writeFileSync('$(winpath "$gb_settings_full")/settings.json', JSON.stringify({ hooks: { PreToolUse: groups } }, null, 2));
"
outGBf=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_full")/settings.json', HIMMEL_REPO: '$repo_root_w' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBf" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:guardrail_block_status: a genuine 3-of-3 install (every hook wired under its correct matcher, bash/node/wrapper/script all resolving, trust anchor matching) must read present: (got: $outGBf)"
echo "$outGBf" | jq -e '.detail | contains("3 guardrail hooks present, correctly matched, and resolving")' >/dev/null \
  || fail "cmd:guardrail_block_status present detail should confirm all 3 hooks (got: $outGBf)"
echo "ok: cmd:guardrail_block_status — a genuine full (3-of-3) install now reads present via status --json"

# ── same-basename, WRONG-checkout wiring → degraded, never
# present, even though every other check (basename ownership, matcher,
# bash/node/wrapper/script resolution) is genuinely fine. This is the
# ticket's motivating scenario: a stale/moved checkout (or an unrelated
# same-named stub elsewhere) that ownsGuardrail()'s basename-only identity
# check alone cannot distinguish from the real thing. auto-approve-safe-
# bash.sh's wrapper+script here live under a SEPARATE, real, non-empty
# checkout ($gb_wrong_checkout), not $repo_root_w, the pinned trust
# anchor, so the probe must flag it, not the wrapper/script *Resolves
# checks (which stay true: the files genuinely exist and are readable). ───
gb_wrong_checkout="$work/gb-wrong-checkout"; mkdir -p "$gb_wrong_checkout/scripts/hooks"
: > "$gb_wrong_checkout/scripts/hooks/guardrail-skip-in-himmel.js"
printf '// real content, not a truncated stub\n' > "$gb_wrong_checkout/scripts/hooks/guardrail-skip-in-himmel.js"
printf '# real content, not a truncated stub\n' > "$gb_wrong_checkout/scripts/hooks/auto-approve-safe-bash.sh"
gb_settings_wrong_checkout="$work/gb-settings-wrong-checkout/.claude"; mkdir -p "$gb_settings_wrong_checkout"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const bashPath = '$(winpath "$gb_bash_stub")';
const wrongRepo = '$(winpath "$gb_wrong_checkout")';
const command = 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrongRepo + '/scripts/hooks/guardrail-skip-in-himmel.js') + ' ' + JSON.stringify(wrongRepo + '/scripts/hooks/auto-approve-safe-bash.sh');
const settings = { hooks: { PreToolUse: [ { matcher: 'Bash', hooks: [ { type: 'command', command } ] } ] } };
fs.writeFileSync('$(winpath "$gb_settings_wrong_checkout")/settings.json', JSON.stringify(settings, null, 2));
"
outGBwc=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_wrong_checkout")/settings.json', HIMMEL_REPO: '$repo_root_w' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBwc" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a same-basename wrapper/script wired from a WRONG checkout (not the pinned trust anchor) must read degraded, never present: (got: $outGBwc)"
echo "$outGBwc" | jq -e '.detail | contains("does not match trust anchor")' >/dev/null \
  || fail "cmd:guardrail_block_status wrong-checkout detail should name the trust-anchor mismatch (got: $outGBwc)"
echo "ok: cmd:guardrail_block_status — same-basename wiring from a wrong checkout reads degraded with the trust-anchor mismatch named, never present"

# ── correct-checkout, correct path, but a TRUNCATED (empty)
# script file → degraded, never present. Uses its OWN fake anchor checkout
# ($gb_truncated_anchor, HIMMEL_REPO pinned to it) rather than truncating a
# file under the real $repo_root_w scripts/hooks/ (which would break this
# very test run's own guardrail wiring). The wrapper/script paths baked
# into settings.json live UNDER that anchor, so wrapperMatchesAnchor/
# scriptMatchesAnchor stay true (this is NOT the wrong-checkout case above);
# only the script's CONTENT is a no-op, exactly the empty-guardrail-skip-
# in-himmel.js scenario from the ticket's motivating report. ───────────────
gb_truncated_anchor="$work/gb-truncated-anchor"; mkdir -p "$gb_truncated_anchor/scripts/hooks"
printf '// real content, not a truncated stub\n' > "$gb_truncated_anchor/scripts/hooks/guardrail-skip-in-himmel.js"
: > "$gb_truncated_anchor/scripts/hooks/auto-approve-safe-bash.sh"
gb_settings_empty_script="$work/gb-settings-empty-script/.claude"; mkdir -p "$gb_settings_empty_script"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const bashPath = '$(winpath "$gb_bash_stub")';
const anchorRepo = '$(winpath "$gb_truncated_anchor")';
const wrapper = anchorRepo + '/scripts/hooks/guardrail-skip-in-himmel.js';
const command = 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(anchorRepo + '/scripts/hooks/auto-approve-safe-bash.sh');
const settings = { hooks: { PreToolUse: [ { matcher: 'Bash', hooks: [ { type: 'command', command } ] } ] } };
fs.writeFileSync('$(winpath "$gb_settings_empty_script")/settings.json', JSON.stringify(settings, null, 2));
"
outGBes=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_empty_script")/settings.json', HIMMEL_REPO: '$(winpath "$gb_truncated_anchor")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBes" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: an anchor-matching but EMPTY script file must read degraded, never present (truncation floor): (got: $outGBes)"
echo "$outGBes" | jq -e '.detail | contains("does not match trust anchor") | not' >/dev/null \
  || fail "cmd:guardrail_block_status empty-script detail should be a content problem, NOT an anchor mismatch — the path IS the anchor's own copy (got: $outGBes)"
echo "$outGBes" | jq -e '.detail | contains("script")' >/dev/null \
  || fail "cmd:guardrail_block_status empty-script detail should name script as the broken part (got: $outGBes)"
echo "ok: cmd:guardrail_block_status — an anchor-matching but empty (truncated) script file reads degraded, never present (content-sanity floor)"

# ── codex-adv-1: all 3 hooks wired, every path resolving, but under the
# WRONG matcher (all 3 crammed into a single 'Bash' group) → degraded, never
# present. Without this check, block-edit-on-main.sh would never fire on
# Edit/Write/MultiEdit/NotebookEdit and block-read-secrets.sh would never
# fire on PowerShell/Read/Grep, while status --json still claimed complete. ─
gb_settings_bad_matcher="$work/gb-settings-bad-matcher/.claude"; mkdir -p "$gb_settings_bad_matcher"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const bashPath = '$(winpath "$gb_bash_stub")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const wrapper = repoRoot + '/scripts/hooks/guardrail-skip-in-himmel.js';
const hooks = basenames.map((basename) => ({ type: 'command', command: 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(repoRoot + '/scripts/hooks/' + basename) }));
fs.writeFileSync('$(winpath "$gb_settings_bad_matcher")/settings.json', JSON.stringify({ hooks: { PreToolUse: [ { matcher: 'Bash', hooks } ] } }, null, 2));
"
outGBm=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_bad_matcher")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBm" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: all 3 hooks wired, every path resolving, but under the WRONG matcher must read degraded, never present (codex-adv-1): (got: $outGBm)"
echo "$outGBm" | jq -e '.detail | contains("matcher mismatch")' >/dev/null \
  || fail "cmd:guardrail_block_status wrong-matcher detail should name the matcher mismatch (got: $outGBm)"
echo "$outGBm" | jq -e '.detail | contains("block-edit-on-main.sh")' >/dev/null \
  || fail "cmd:guardrail_block_status wrong-matcher detail should name block-edit-on-main.sh specifically (got: $outGBm)"
echo "ok: cmd:guardrail_block_status — all-paths-resolving under the WRONG matcher reads degraded, never present (codex-adv-1)"

# ── codex-adv-2: all 3 hooks wired under their CORRECT matcher, node/
# wrapper/script all resolving, but the baked GUARDRAIL_BASH executable is
# missing → degraded, never present. The wrapper fails closed on a missing
# bash at runtime; a status --json that ignored bash would claim complete
# while the guardrail is machine-wide broken. ──────────────────────────────
gb_settings_dead_bash="$work/gb-settings-dead-bash/.claude"; mkdir -p "$gb_settings_dead_bash"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const matchers = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
const wrapper = repoRoot + '/scripts/hooks/guardrail-skip-in-himmel.js';
const deadBash = repoRoot + '/scripts/hooks/NONEXISTENT-bash.exe';
const groups = basenames.map((basename) => ({
  matcher: matchers[basename],
  hooks: [ { type: 'command', command: 'GUARDRAIL_BASH=' + JSON.stringify(deadBash) + ' ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(repoRoot + '/scripts/hooks/' + basename) } ],
}));
fs.writeFileSync('$(winpath "$gb_settings_dead_bash")/settings.json', JSON.stringify({ hooks: { PreToolUse: groups } }, null, 2));
"
outGBb=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_dead_bash")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBb" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: all 3 hooks correctly wired but the baked bash executable is missing must read degraded, never present (codex-adv-2): (got: $outGBb)"
echo "$outGBb" | jq -e '.detail | contains("bash")' >/dev/null \
  || fail "cmd:guardrail_block_status dead-bash detail should name bash as unresolved (got: $outGBb)"
echo "$outGBb" | jq -e '.detail | contains("path does not resolve")' >/dev/null \
  || fail "cmd:guardrail_block_status dead-bash detail should say the path does not resolve (got: $outGBb)"
echo "ok: cmd:guardrail_block_status — a genuinely wired install with a dead baked bash path reads degraded, never present (codex-adv-2)"

# ── fs.existsSync alone accepts a DIRECTORY as
# "resolves": all 3 hooks wired, matcher correct, but the baked node path
# is a DIRECTORY (not a file) → degraded, never present, even though
# fs.existsSync() on that path would return true. ──────────────────────────
gb_node_dir="$work/gb-node-is-a-directory"; mkdir -p "$gb_node_dir"
gb_settings_node_dir="$work/gb-settings-node-dir/.claude"; mkdir -p "$gb_settings_node_dir"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_dir")';
const bashPath = '$(winpath "$gb_bash_stub")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const matchers = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
const wrapper = repoRoot + '/scripts/hooks/guardrail-skip-in-himmel.js';
const groups = basenames.map((basename) => ({
  matcher: matchers[basename],
  hooks: [ { type: 'command', command: 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(repoRoot + '/scripts/hooks/' + basename) } ],
}));
fs.writeFileSync('$(winpath "$gb_settings_node_dir")/settings.json', JSON.stringify({ hooks: { PreToolUse: groups } }, null, 2));
"
outGBnd=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_node_dir")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBnd" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a DIRECTORY at the baked node path must read degraded, never present, even though fs.existsSync() would call it present (codex-adv-3): (got: $outGBnd)"
echo "$outGBnd" | jq -e '.detail | contains("node")' >/dev/null \
  || fail "cmd:guardrail_block_status directory-at-node-path detail should name node as unresolved (got: $outGBnd)"
echo "ok: cmd:guardrail_block_status — a DIRECTORY at the baked node path reads degraded, never present (codex-adv-3)"

# ──: duplicate owned entries per basename were
# invisible past the first match: 6 configured entries (one valid + one
# dead-node duplicate per guardrail) used to report only the 3 valid ones
# and read complete:true, even though the dead duplicate is still
# independently wired and can fail closed at runtime. ──────────────────────
gb_dup_dead_node="$work/gb-dup-dead-node"
gb_settings_dup="$work/gb-settings-dup/.claude"; mkdir -p "$gb_settings_dup"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const deadNodePath = '$(winpath "$gb_dup_dead_node")';
const bashPath = '$(winpath "$gb_bash_stub")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const matchers = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
const wrapper = repoRoot + '/scripts/hooks/guardrail-skip-in-himmel.js';
const cmdFor = (node, basename) => 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(node) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(repoRoot + '/scripts/hooks/' + basename);
// ONE valid group per guardrail (the genuine install) PLUS one extra group
// per guardrail wired to a dead node path: 6 owned entries total, exactly
// the reproduced shape.
const validGroups = basenames.map((basename) => ({ matcher: matchers[basename], hooks: [ { type: 'command', command: cmdFor(nodePath, basename) } ] }));
const dupGroups = basenames.map((basename) => ({ matcher: matchers[basename], hooks: [ { type: 'command', command: cmdFor(deadNodePath, basename) } ] }));
fs.writeFileSync('$(winpath "$gb_settings_dup")/settings.json', JSON.stringify({ hooks: { PreToolUse: [ ...validGroups, ...dupGroups ] } }, null, 2));
"
outGBdup=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_dup")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBdup" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a valid entry PLUS a dead-node duplicate per guardrail (6 entries total) must read degraded, never present (codex-adv-4): (got: $outGBdup)"
echo "$outGBdup" | jq -e '.detail | contains("duplicate entries wired")' >/dev/null \
  || fail "cmd:guardrail_block_status duplicate-entry detail should name the duplication (got: $outGBdup)"
echo "ok: cmd:guardrail_block_status — a valid entry plus a dead-node duplicate per guardrail reads degraded, never present (codex-adv-4)"

# ──: ownership by whole-string substring search let a
# DECOY command through: the real (4th quoted) script arg for all 3 groups
# is a stub file, and each guardrail's actual basename appears ONLY in a
# trailing shell comment. The pre-fix isOwnedHook()/parseOwnedCommand() pair
# would have reported this as "owned, script resolves" per guardrail. Fixed
# semantic: NOT owned by any guardrail at all (present:false/entryCount:0,
# reads identically to "never wired"), so this must read degraded (mode
# still reads global off the decoy: detectMode()'s loose match is
# unchanged/out of scope, but no guardrail has a genuine owned entry). ────
gb_decoy_script="$work/gb-decoy-script.sh"; : > "$gb_decoy_script"
gb_settings_decoy="$work/gb-settings-decoy/.claude"; mkdir -p "$gb_settings_decoy"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const bashPath = '$(winpath "$gb_bash_stub")';
const decoyScript = '$(winpath "$gb_decoy_script")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const matchers = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
const wrapper = repoRoot + '/scripts/hooks/guardrail-skip-in-himmel.js';
// Real script arg is the SAME decoy for all 3; the guardrail's own basename
// sits ONLY in a trailing comment: no quoted-argument parse ever sees it.
const groups = basenames.map((basename) => ({
  matcher: matchers[basename],
  hooks: [ { type: 'command', command: 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(decoyScript) + ' # ' + basename } ],
}));
fs.writeFileSync('$(winpath "$gb_settings_decoy")/settings.json', JSON.stringify({ hooks: { PreToolUse: groups } }, null, 2));
"
outGBdecoy=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_decoy")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBdecoy" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a decoy script arg with the real basename only in a trailing comment must read degraded, never present (codex-adv-5): (got: $outGBdecoy)"
echo "$outGBdecoy" | jq -e '.detail | contains("auto-approve-safe-bash.sh: missing")' >/dev/null \
  || fail "cmd:guardrail_block_status decoy detail should report the guardrail as missing (not owned by a comment mention) (got: $outGBdecoy)"
echo "$outGBdecoy" | jq -e '.detail | contains("block-edit-on-main.sh: missing")' >/dev/null \
  || fail "cmd:guardrail_block_status decoy detail should report block-edit-on-main.sh as missing too (got: $outGBdecoy)"
echo "$outGBdecoy" | jq -e '.detail | contains("block-read-secrets.sh: missing")' >/dev/null \
  || fail "cmd:guardrail_block_status decoy detail should report block-read-secrets.sh as missing too (got: $outGBdecoy)"
echo "ok: cmd:guardrail_block_status — a decoy script with the real guardrail basename only in a trailing comment reads degraded (not owned by any guardrail), never present (codex-adv-5)"

# ──: a canonical (fully valid) entry for all 3
# guardrails PLUS a SAME-IDENTITY duplicate with a TRAILING EXTRA ARGUMENT
# on auto-approve-safe-bash.sh: guardrail-skip-in-himmel.js reads only
# process.argv[2] (the script path) and ignores anything after it, so this
# duplicate is RUNTIME-RELEVANT (Claude still executes it identically to
# the canonical one), not a decoy. the earlier anchored regex alone would make
# it invisible entirely (entryCount would stay 1, complete:true) even
# though it's wired with a DEAD node path, reopening the earlier own blind
# spot via a different command shape. Must read degraded, never present. ──
gb_noncanon_dead_node="$work/gb-noncanon-dead-node"
gb_settings_noncanon="$work/gb-settings-noncanon/.claude"; mkdir -p "$gb_settings_noncanon"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const deadNodePath = '$(winpath "$gb_noncanon_dead_node")';
const bashPath = '$(winpath "$gb_bash_stub")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const matchers = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
const wrapper = repoRoot + '/scripts/hooks/guardrail-skip-in-himmel.js';
const cmdFor = (node, basename, trailing) => 'GUARDRAIL_BASH=' + JSON.stringify(bashPath) + ' ' + JSON.stringify(node) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(repoRoot + '/scripts/hooks/' + basename) + (trailing ? ' \"extra-trailing-arg\"' : '');
// ONE canonical, fully-valid entry per guardrail, PLUS a non-canonical
// (trailing-arg) duplicate on auto-approve-safe-bash.sh alone, wired to a
// dead node path.
const canonicalGroups = basenames.map((basename) => ({ matcher: matchers[basename], hooks: [ { type: 'command', command: cmdFor(nodePath, basename, false) } ] }));
const noncanonGroup = { matcher: 'Bash', hooks: [ { type: 'command', command: cmdFor(deadNodePath, 'auto-approve-safe-bash.sh', true) } ] };
fs.writeFileSync('$(winpath "$gb_settings_noncanon")/settings.json', JSON.stringify({ hooks: { PreToolUse: [ ...canonicalGroups, noncanonGroup ] } }, null, 2));
"
outGBnc=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_noncanon")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBnc" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a canonical entry PLUS a same-identity trailing-arg duplicate must read degraded, never present (codex-adv-7): (got: $outGBnc)"
echo "$outGBnc" | jq -e '.detail | contains("non-canonical entr")' >/dev/null \
  || fail "cmd:guardrail_block_status non-canonical-duplicate detail should name the anomaly (got: $outGBnc)"
echo "$outGBnc" | jq -e '.detail | contains("auto-approve-safe-bash.sh")' >/dev/null \
  || fail "cmd:guardrail_block_status non-canonical-duplicate detail should name auto-approve-safe-bash.sh specifically (got: $outGBnc)"
echo "ok: cmd:guardrail_block_status — a canonical entry plus a same-identity trailing-arg duplicate reads degraded, never present (codex-adv-7)"

# ── full install but the WRAPPER itself has rotted (a moved/deleted himmel
# checkout, exactly the drift class report_guardrail_block exists to
# catch) → degraded, never present, even though all 3 hooks are wired. ────
gb_settings_dead_wrapper="$work/gb-settings-dead-wrapper/.claude"; mkdir -p "$gb_settings_dead_wrapper"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$gb_node_stub")';
const repoRoot = '$repo_root_w';
const basenames = ['auto-approve-safe-bash.sh', 'block-edit-on-main.sh', 'block-read-secrets.sh'];
const matchers = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
// Basename stays 'guardrail-skip-in-himmel.js' (isOwnedHook matches on that
// substring) but lives under a directory that doesn't exist: the file
// itself does not resolve.
const wrapper = repoRoot + '/scripts/hooks/NONEXISTENT-DIR/guardrail-skip-in-himmel.js';
const groups = basenames.map((basename) => ({
  matcher: matchers[basename],
  hooks: [ { type: 'command', command: 'GUARDRAIL_BASH=\"/bin/bash\" ' + JSON.stringify(nodePath) + ' ' + JSON.stringify(wrapper) + ' ' + JSON.stringify(repoRoot + '/scripts/hooks/' + basename) } ],
}));
fs.writeFileSync('$(winpath "$gb_settings_dead_wrapper")/settings.json', JSON.stringify({ hooks: { PreToolUse: groups } }, null, 2));
"
outGBw=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_dead_wrapper")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBw" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: all 3 hooks wired but the shared wrapper path is dead must read degraded, not present: (got: $outGBw)"
echo "$outGBw" | jq -e '.detail | contains("wrapper")' >/dev/null \
  || fail "cmd:guardrail_block_status dead-wrapper detail should name the wrapper as unresolved (got: $outGBw)"
echo "$outGBw" | jq -e '.detail | contains("path does not resolve")' >/dev/null \
  || fail "cmd:guardrail_block_status dead-wrapper detail should say the path does not resolve (got: $outGBw)"
echo "ok: cmd:guardrail_block_status — a rotted wrapper path on an otherwise-3-of-3 install reads degraded, never present"

gb_settings_absent="$work/gb-settings-absent"; mkdir -p "$gb_settings_absent"
outGBa=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_absent")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBa" | jq -e '.actual == "absent"' >/dev/null || fail "cmd:guardrail_block_status absent (no settings file -> project/default mode): (got: $outGBa)"

gb_settings_degraded="$work/gb-settings-degraded/.claude"; mkdir -p "$gb_settings_degraded"
"$node_bin" -e "
const fs = require('fs');
const nodePath = '$(winpath "$work")/nonexistent-node-path';
const command = 'GUARDRAIL_BASH=\"/bin/bash\" ' + JSON.stringify(nodePath) + ' \"/x/scripts/hooks/guardrail-skip-in-himmel.js\" \"/x/scripts/hooks/auto-approve-safe-bash.sh\"';
const settings = { hooks: { PreToolUse: [ { matcher: 'Bash', hooks: [ { type: 'command', command } ] } ] } };
fs.writeFileSync('$(winpath "$gb_settings_degraded")/settings.json', JSON.stringify(settings, null, 2));
"
outGBd=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { CLAUDE_USER_SETTINGS: '$(winpath "$gb_settings_degraded")/settings.json' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBd" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:guardrail_block_status degraded (global mode, node path rotted): (got: $outGBd)"
echo "$outGBd" | jq -e '.detail | contains("path does not resolve")' >/dev/null || fail "cmd:guardrail_block_status degraded detail should say a path no longer resolves (got: $outGBd)"

gb_bad_script_dir="$work/gb-bad-script"; mkdir -p "$gb_bad_script_dir/scripts/hooks"
cat > "$gb_bad_script_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write('not-the-expected-format\n');
JS
outGBu=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_bad_script_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBu" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:guardrail_block_status degraded (unparseable output): (got: $outGBu)"
echo "$outGBu" | jq -e '.detail | contains("unparseable")' >/dev/null || fail "cmd:guardrail_block_status unparseable-output detail should name it (got: $outGBu)"

# mode is valid JSON and present, but the 'hooks' array is
# MISSING entirely (a wiring/shape break in guardrail-block.mjs's own
# output, distinct from the plain-unparseable case above), must NOT be
# treated as a confirmed install; same "missing field is not proof" stance
# as the earlier node-resolves check, now against the richer verb.
gb_missing_field_dir="$work/gb-missing-field"; mkdir -p "$gb_missing_field_dir/scripts/hooks"
cat > "$gb_missing_field_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({ mode: 'global' }) + '\n');
JS
outGBmf=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_missing_field_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBmf" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status degraded (mode=global but 'hooks' array missing — must NOT fall through to present): (got: $outGBmf)"
echo "$outGBmf" | jq -e '.detail | contains("missing expected")' >/dev/null \
  || fail "cmd:guardrail_block_status missing-hooks-field detail should name it (got: $outGBmf)"
echo "ok: cmd:guardrail_block_status degraded when mode=global but the 'hooks' array is missing from status --json output"

# mode=global, complete=TRUE, but 'hooks' is a
# genuinely present, well-typed EMPTY array. Array.isArray([]) is true, so
# without an explicit non-empty check this would sail straight past the
# shape guard and into the `complete === true` branch, trusted as 'present'
# despite attesting ZERO guardrails: a malformed/truncated producer output
# read as a clean, complete install. Raised as a suggestion,
# re-raised as Important.
gb_empty_hooks_dir="$work/gb-empty-hooks"; mkdir -p "$gb_empty_hooks_dir/scripts/hooks"
cat > "$gb_empty_hooks_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({ mode: 'global', complete: true, hooks: [] }) + '\n');
JS
outGBeh=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_empty_hooks_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBeh" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status degraded (mode=global, complete=true, but hooks=[] — must NOT be trusted as present): (got: $outGBeh)"
echo "$outGBeh" | jq -e '.detail | contains("missing expected")' >/dev/null \
  || fail "cmd:guardrail_block_status empty-hooks-array detail should name the shape problem (got: $outGBeh)"
echo "ok: cmd:guardrail_block_status degraded when mode=global, complete=true, but the 'hooks' array is empty (codex-1-r6)"

# ── (third raise, each stricter): an earlier fix closed the
# EMPTY hooks[] case, but a TRUNCATED payload (complete:true with FEWER
# hook objects than the real contract enumerates, that one object itself
# fully healthy) still sailed through on parsed.complete alone, since
# nothing recomputed completeness FROM the entries. The probe now requires
# parsed.complete AND an independent per-entry recomputation to AGREE. ────

# Case 1 (the accepted floor, DOCUMENTED not fixed: a residual gap distinct
# from trust-anchor scope, which this fixture's payload now
# also satisfies via wrapperMatchesAnchor/scriptMatchesAnchor: true): a
# non-empty, INTERNALLY CONSISTENT array with only 1 (of the real 3) hook
# objects, that one fully healthy (including anchor-matching): complete:true
# and the recomputation over the given entries agree (both say "healthy"),
# so this reads present. This is the accepted limit: detecting "too few
# entries" needs the EXPECTED count, which only the producer owns; asserting
# a count here would duplicate producer vocabulary the same way an earlier fix
# already rejected. (the payload now also carries the FULL v2
# attestation set, so the round-2 fail-closed-on-v2-absence gate does NOT
# trip it, isolating the COUNT question this case exists to document.)
gb_truncated_dir="$work/gb-truncated"; mkdir -p "$gb_truncated_dir/scripts/hooks"
cat > "$gb_truncated_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({
  mode: 'global',
  anchor: { repo: '/fake/repo', source: 'HIMMEL_REPO' },
  auditAnchor: { repo: '/fake/repo', source: 'self-checkout' },
  anchorMatchesAudit: true,
  complete: true,
  contentIntegrityComplete: true,
  auditAnchorComplete: true,
  attestationComplete: true,
  hooks: [
    {
      basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
      present: true, entryCount: 1,
      bashPath: '/fake/bash', bashResolves: true,
      nodePath: '/fake/node', nodeResolves: true,
      wrapperPath: '/fake/wrapper.js', wrapperResolves: true,
      anchorWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAnchor: true,
      auditWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAuditAnchor: true,
      wrapperIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'abc', reference: 'git:HEAD:scripts/hooks/guardrail-skip-in-himmel.js', referenceSha256: 'abc' },
      wrapperLibIntegrity: [{ relativePath: 'scripts/hooks/lib/harness-tool-translate.js', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x1', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-translate.js', referenceSha256: 'x1' }, { relativePath: 'scripts/hooks/lib/harness-tool-map.json', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x2', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-map.json', referenceSha256: 'x2' }],
      scriptPath: '/fake/script.sh', scriptResolves: true,
      anchorScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAnchor: true,
      auditScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAuditAnchor: true,
      scriptIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'def', reference: 'git:HEAD:scripts/hooks/auto-approve-safe-bash.sh', referenceSha256: 'def' },
      duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
    },
  ],
}) + '\n');
JS
outGBtr=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_truncated_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBtr" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:guardrail_block_status: an internally-consistent TRUNCATED payload (1 of 3 real hooks, that one fully healthy) reads present under the documented floor (got: $outGBtr)"
echo "ok: cmd:guardrail_block_status — an internally-consistent truncated payload (fewer entries than the real contract, all healthy) reads present under the documented accepted floor (codex-1-r7, case 1)"

# Case 2 (the NON-NEGOTIABLE case): complete:true, but the ONE hook entry's
# OWN fields say it is NOT healthy (wrapperResolves:false): the payload
# contradicts itself. Must read degraded, never present.
gb_contradiction_dir="$work/gb-contradiction"; mkdir -p "$gb_contradiction_dir/scripts/hooks"
cat > "$gb_contradiction_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({
  mode: 'global',
  complete: true,
  hooks: [
    {
      basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
      present: true, entryCount: 1,
      bashPath: '/fake/bash', bashResolves: true,
      nodePath: '/fake/node', nodeResolves: true,
      wrapperPath: '/fake/wrapper.js', wrapperResolves: false,
      scriptPath: '/fake/script.sh', scriptResolves: true,
      duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
    },
  ],
}) + '\n');
JS
outGBcon=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_contradiction_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBcon" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: complete=true with an entry whose OWN fields say it is unhealthy (wrapperResolves:false) is self-contradictory and must read degraded, never present (got: $outGBcon)"
echo "$outGBcon" | jq -e '.detail | contains("self-contradictory")' >/dev/null \
  || fail "cmd:guardrail_block_status self-contradictory-payload detail should name it as such (got: $outGBcon)"
echo "ok: cmd:guardrail_block_status — complete=true contradicted by its own hooks[] entry reads degraded, never present (codex-1-r7, case 2, non-negotiable)"

# ── (attestation v2 binding; fail-closed,
# codex-adv finding 1): the probe requires the v2 attestation layer:
# top-level contentIntegrityComplete / auditAnchorComplete /
# attestationComplete plus per-hook wrapperIntegrity / scriptIntegrity and
# wrapperMatchesAuditAnchor / scriptMatchesAuditAnchor, for 'present'. The
# probe spawns the checkout's OWN guardrail-block.mjs, so producer and
# consumer ship in lockstep: a payload with NO v2 fields (stale checkout or
# stripped/tampered output) OR a PARTIAL v2 set reads DEGRADED, never the v1
# 'present' verdict. The earlier fail-OPEN back-compat re-opened the downgrade
# path the attestation exists to close. Five cases, each a STUB
# guardrail-block.mjs emitting a hand-crafted status --json payload (same
# harness as the codex-1-r7 self-consistency fixtures above) so the probe's v2
# binding is exercised directly, isolated from the producer's git-blob
# mechanics. The motivating gap: a content-tampered wrapper or a divergent
# audit anchor yields attestationComplete:false while the legacy v1 `complete`
# flag still reads true, so WITHOUT this binding the attestation exists in
# the payload but never reaches the health surface (doctor still reports the
# guardrails 'present').

# Case 1: a fully healthy v2 payload (complete + content-integrity +
# audit-anchor all green, flags internally consistent) → present.
gb_v2_healthy_dir="$work/gb-v2-healthy"; mkdir -p "$gb_v2_healthy_dir/scripts/hooks"
cat > "$gb_v2_healthy_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({
  mode: 'global',
  anchor: { repo: '/fake/repo', source: 'HIMMEL_REPO' },
  auditAnchor: { repo: '/fake/repo', source: 'self-checkout' },
  anchorMatchesAudit: true,
  complete: true,
  contentIntegrityComplete: true,
  auditAnchorComplete: true,
  attestationComplete: true,
  hooks: [
    {
      basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
      present: true, entryCount: 1,
      bashPath: '/fake/bash', bashResolves: true,
      nodePath: '/fake/node', nodeResolves: true,
      wrapperPath: '/fake/wrapper.js', wrapperResolves: true,
      anchorWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAnchor: true,
      auditWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAuditAnchor: true,
      wrapperIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'abc', reference: 'git:HEAD:scripts/hooks/guardrail-skip-in-himmel.js', referenceSha256: 'abc' },
      wrapperLibIntegrity: [{ relativePath: 'scripts/hooks/lib/harness-tool-translate.js', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x1', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-translate.js', referenceSha256: 'x1' }, { relativePath: 'scripts/hooks/lib/harness-tool-map.json', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x2', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-map.json', referenceSha256: 'x2' }],
      scriptPath: '/fake/script.sh', scriptResolves: true,
      anchorScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAnchor: true,
      auditScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAuditAnchor: true,
      scriptIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'def', reference: 'git:HEAD:scripts/hooks/auto-approve-safe-bash.sh', referenceSha256: 'def' },
      duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
    },
  ],
}) + '\n');
JS
outGBv2h=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_v2_healthy_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBv2h" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:guardrail_block_status: a fully healthy v2 payload (complete + content-integrity + audit-anchor all green) must read present: (got: $outGBv2h)"
echo "$outGBv2h" | jq -e '.detail | contains("attestation v2 complete")' >/dev/null \
  || fail "cmd:guardrail_block_status healthy-v2 detail should name attestation v2 complete (got: $outGBv2h)"
echo "ok: cmd:guardrail_block_status — a fully healthy v2 attestation payload reads present"

# Case 2: a content-tampered wrapper, v1 complete stays true, but
# wrapperIntegrity.verdict is 'degraded', so contentIntegrityComplete:false and
# attestationComplete:false. The probe must NOT rubber-stamp 'present' on the v1
# flag alone; it reads degraded and names the content-integrity dimension.
gb_v2_content_dir="$work/gb-v2-content-tampered"; mkdir -p "$gb_v2_content_dir/scripts/hooks"
cat > "$gb_v2_content_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({
  mode: 'global',
  anchor: { repo: '/fake/repo', source: 'HIMMEL_REPO' },
  auditAnchor: { repo: '/fake/repo', source: 'self-checkout' },
  anchorMatchesAudit: true,
  complete: true,
  contentIntegrityComplete: false,
  auditAnchorComplete: true,
  attestationComplete: false,
  hooks: [
    {
      basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
      present: true, entryCount: 1,
      bashPath: '/fake/bash', bashResolves: true,
      nodePath: '/fake/node', nodeResolves: true,
      wrapperPath: '/fake/wrapper.js', wrapperResolves: true,
      anchorWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAnchor: true,
      auditWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAuditAnchor: true,
      wrapperIntegrity: { verdict: 'degraded', reason: 'content-mismatch', sha256: 'tampered', reference: 'git:HEAD:scripts/hooks/guardrail-skip-in-himmel.js', referenceSha256: 'abc' },
      wrapperLibIntegrity: [{ relativePath: 'scripts/hooks/lib/harness-tool-translate.js', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x1', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-translate.js', referenceSha256: 'x1' }, { relativePath: 'scripts/hooks/lib/harness-tool-map.json', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x2', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-map.json', referenceSha256: 'x2' }],
      scriptPath: '/fake/script.sh', scriptResolves: true,
      anchorScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAnchor: true,
      auditScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAuditAnchor: true,
      scriptIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'def', reference: 'git:HEAD:scripts/hooks/auto-approve-safe-bash.sh', referenceSha256: 'def' },
      duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
    },
  ],
}) + '\n');
JS
outGBv2c=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_v2_content_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBv2c" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a content-tampered wrapper (wrapperIntegrity degraded, attestationComplete:false) must read degraded, NEVER present, even though v1 complete stays true: (got: $outGBv2c)"
echo "$outGBv2c" | jq -e '.detail | contains("content integrity")' >/dev/null \
  || fail "cmd:guardrail_block_status content-tampered detail should name the content-integrity dimension (got: $outGBv2c)"
echo "ok: cmd:guardrail_block_status — a content-tampered wrapper reads degraded naming content integrity, never a v1-flag-only present"

# Case 3: a divergent audit anchor, content integrity is healthy, but the
# configured wrapper points at a DIFFERENT checkout than the audit anchor
# (wrapperMatchesAuditAnchor:false), so auditAnchorComplete:false and
# attestationComplete:false. Reads degraded, naming the audit-anchor dimension.
gb_v2_anchor_dir="$work/gb-v2-anchor-divergent"; mkdir -p "$gb_v2_anchor_dir/scripts/hooks"
cat > "$gb_v2_anchor_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({
  mode: 'global',
  anchor: { repo: '/fake/repo', source: 'HIMMEL_REPO' },
  auditAnchor: { repo: '/fake/repo', source: 'self-checkout' },
  anchorMatchesAudit: true,
  complete: true,
  contentIntegrityComplete: true,
  auditAnchorComplete: false,
  attestationComplete: false,
  hooks: [
    {
      basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
      present: true, entryCount: 1,
      bashPath: '/fake/bash', bashResolves: true,
      nodePath: '/fake/node', nodeResolves: true,
      wrapperPath: '/fake/wrapper.js', wrapperResolves: true,
      anchorWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAnchor: true,
      auditWrapperPath: '/different/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAuditAnchor: false,
      wrapperIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'abc', reference: 'git:HEAD:scripts/hooks/guardrail-skip-in-himmel.js', referenceSha256: 'abc' },
      wrapperLibIntegrity: [{ relativePath: 'scripts/hooks/lib/harness-tool-translate.js', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x1', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-translate.js', referenceSha256: 'x1' }, { relativePath: 'scripts/hooks/lib/harness-tool-map.json', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x2', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-map.json', referenceSha256: 'x2' }],
      scriptPath: '/fake/script.sh', scriptResolves: true,
      anchorScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAnchor: true,
      auditScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAuditAnchor: true,
      scriptIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'def', reference: 'git:HEAD:scripts/hooks/auto-approve-safe-bash.sh', referenceSha256: 'def' },
      duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
    },
  ],
}) + '\n');
JS
outGBv2a=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_v2_anchor_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBv2a" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a divergent audit anchor (wrapperMatchesAuditAnchor:false, attestationComplete:false) must read degraded, NEVER present, even with healthy content integrity: (got: $outGBv2a)"
echo "$outGBv2a" | jq -e '.detail | contains("audit anchor")' >/dev/null \
  || fail "cmd:guardrail_block_status audit-anchor-divergent detail should name the audit-anchor dimension (got: $outGBv2a)"
echo "ok: cmd:guardrail_block_status — a divergent audit anchor reads degraded naming the audit anchor, never present"

# Case 4 (fail-closed on absence, finding 1): a payload that
# emits NO attestation v2 fields at all (a stale checkout aimed at an older
# guardrail-block.mjs, OR deliberately stripped/tampered output), complete:true,
# internally consistent, but no attestationComplete / contentIntegrityComplete /
# auditAnchorComplete and no per-hook wrapperIntegrity / scriptIntegrity. an earlier fix
# kept the v1 'present' verdict here (back-compat); an earlier fix fails CLOSED: this
# re-opens the downgrade path the attestation exists to close, so it reads
# degraded naming the situation, never a silent v1 'present'.
gb_v1_no_v2_dir="$work/gb-v1-no-v2"; mkdir -p "$gb_v1_no_v2_dir/scripts/hooks"
cat > "$gb_v1_no_v2_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({
  mode: 'global',
  complete: true,
  hooks: [
    {
      basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
      present: true, entryCount: 1,
      bashPath: '/fake/bash', bashResolves: true,
      nodePath: '/fake/node', nodeResolves: true,
      wrapperPath: '/fake/wrapper.js', wrapperResolves: true,
      anchorWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAnchor: true,
      scriptPath: '/fake/script.sh', scriptResolves: true,
      anchorScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAnchor: true,
      duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
    },
  ],
}) + '\n');
JS
outGBv1=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_v1_no_v2_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBv1" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a payload with NO v2 fields must read degraded (fail-closed on absence — stale checkout or stripped output re-opens the downgrade path), NEVER present: (got: $outGBv1)"
echo "$outGBv1" | jq -e '.detail | contains("producer emitted no attestation-v2 fields")' >/dev/null \
  || fail "cmd:guardrail_block_status v1-no-v2 detail should name the fail-closed situation (got: $outGBv1)"
echo "ok: cmd:guardrail_block_status — a payload without v2 fields reads degraded (fail-closed), never a silent v1 present"

# Case 5 (fail-closed on a PARTIAL v2 set, finding 1, panel sug
# codex-1): a payload whose per-hook integrity fields ARE present but whose
# summary booleans (attestationComplete / contentIntegrityComplete /
# auditAnchorComplete) and anchorMatchesAudit are MISSING: some v2 fields
# present, the set not whole. This is self-contradictory/incomplete and must
# NOT silently fall back to a v1 classification: degraded, never 'present'.
gb_v2_partial_dir="$work/gb-v2-partial"; mkdir -p "$gb_v2_partial_dir/scripts/hooks"
cat > "$gb_v2_partial_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stdout.write(JSON.stringify({
  mode: 'global',
  complete: true,
  hooks: [
    {
      basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
      present: true, entryCount: 1,
      bashPath: '/fake/bash', bashResolves: true,
      nodePath: '/fake/node', nodeResolves: true,
      wrapperPath: '/fake/wrapper.js', wrapperResolves: true,
      anchorWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAnchor: true,
      auditWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAuditAnchor: true,
      wrapperIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'abc', reference: 'git:HEAD:scripts/hooks/guardrail-skip-in-himmel.js', referenceSha256: 'abc' },
      wrapperLibIntegrity: [{ relativePath: 'scripts/hooks/lib/harness-tool-translate.js', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x1', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-translate.js', referenceSha256: 'x1' }, { relativePath: 'scripts/hooks/lib/harness-tool-map.json', verdict: 'healthy', reason: 'matches-git-object', sha256: 'x2', reference: 'git:HEAD:scripts/hooks/lib/harness-tool-map.json', referenceSha256: 'x2' }],
      scriptPath: '/fake/script.sh', scriptResolves: true,
      anchorScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAnchor: true,
      auditScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAuditAnchor: true,
      scriptIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'def', reference: 'git:HEAD:scripts/hooks/auto-approve-safe-bash.sh', referenceSha256: 'def' },
      duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
    },
  ],
}) + '\n');
JS
outGBv2p=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_v2_partial_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBv2p" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:guardrail_block_status: a PARTIAL v2 payload (per-hook integrity present, summary booleans missing) must read degraded, NEVER silently v1-classified as present: (got: $outGBv2p)"
echo "$outGBv2p" | jq -e '.detail | contains("incomplete")' >/dev/null \
  || fail "cmd:guardrail_block_status partial-v2 detail should name the payload as incomplete (got: $outGBv2p)"
echo "ok: cmd:guardrail_block_status — a partial v2 payload (some fields present, set not whole) reads degraded, never a silent v1 present"

wl_failed=0
wl_fail() { echo "FAIL: $1" >&2; wl_failed=1; }
gb_lib_stub() {
  mkdir -p "$1/scripts/hooks"
  printf "const VARIANT = '%s';\n" "$2" > "$1/scripts/hooks/guardrail-block.mjs"
  cat >> "$1/scripts/hooks/guardrail-block.mjs" <<'JS'
const lib = (rel, verdict) => ({
  relativePath: `scripts/hooks/${rel}`, verdict,
  reason: verdict === 'healthy' ? 'matches-git-object' : 'content-mismatch',
  sha256: 'x1', reference: `git:HEAD:scripts/hooks/${rel}`, referenceSha256: verdict === 'healthy' ? 'x1' : 'x0',
});
const hook = {
  basename: 'auto-approve-safe-bash.sh', matcher: 'Bash', expectedMatcher: 'Bash', matcherMatches: true,
  present: true, entryCount: 1,
  bashPath: '/fake/bash', bashResolves: true,
  nodePath: '/fake/node', nodeResolves: true,
  wrapperPath: '/fake/wrapper.js', wrapperResolves: true,
  anchorWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAnchor: true,
  auditWrapperPath: '/fake/repo/scripts/hooks/guardrail-skip-in-himmel.js', wrapperMatchesAuditAnchor: true,
  wrapperIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'abc', reference: 'git:HEAD:scripts/hooks/guardrail-skip-in-himmel.js', referenceSha256: 'abc' },
  wrapperLibIntegrity: [lib('lib/harness-tool-translate.js', 'healthy'), lib('lib/harness-tool-map.json', VARIANT === 'degraded-lib' ? 'degraded' : 'healthy')],
  scriptPath: '/fake/script.sh', scriptResolves: true,
  anchorScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAnchor: true,
  auditScriptPath: '/fake/repo/scripts/hooks/auto-approve-safe-bash.sh', scriptMatchesAuditAnchor: true,
  scriptIntegrity: { verdict: 'healthy', reason: 'matches-git-object', sha256: 'def', reference: 'git:HEAD:scripts/hooks/auto-approve-safe-bash.sh', referenceSha256: 'def' },
  duplicates: [], nonCanonicalCount: 0, nonCanonical: [],
};
if (VARIANT === 'stripped') delete hook.wrapperLibIntegrity;
const healthy = VARIANT !== 'degraded-lib';
process.stdout.write(JSON.stringify({
  mode: 'global',
  anchor: { repo: '/fake/repo', source: 'HIMMEL_REPO' },
  auditAnchor: { repo: '/fake/repo', source: 'self-checkout' },
  anchorMatchesAudit: true,
  complete: true,
  contentIntegrityComplete: healthy,
  auditAnchorComplete: true,
  attestationComplete: healthy,
  hooks: [hook],
}) + '\n');
JS
}
gb_lib_probe() {
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const extra = process.argv[2] ? { CLAUDE_USER_SETTINGS: process.argv[2], HIMMEL_REPO: process.argv[3] } : {};
const ctx = { repoRoot: process.argv[1], targetPath: '$repo_root_w', scope: 'user', env: Object.assign({}, process.env, extra) };
console.log(JSON.stringify(runProbe(item, ctx)));
" "$@"
}

gb_lib_stub "$work/gb-lib-w1" degraded-lib
outW1=$(gb_lib_probe "$(winpath "$work/gb-lib-w1")")
echo "$outW1" | jq -e '.actual == "degraded" and (.detail | contains("wrapper lib scripts/hooks/lib/harness-tool-map.json"))' >/dev/null \
  || wl_fail "W1: a degraded wrapperLibIntegrity element must read degraded and name the lib (got: $outW1)"
gb_lib_stub "$work/gb-lib-w2" stripped
outW2=$(gb_lib_probe "$(winpath "$work/gb-lib-w2")")
echo "$outW2" | jq -e '.actual == "degraded" and (.detail | contains("payload is incomplete"))' >/dev/null \
  || wl_fail "W2: a v2 payload without wrapperLibIntegrity must read degraded as incomplete (got: $outW2)"
gb_lib_stub "$work/gb-lib-w3" healthy
outW3=$(gb_lib_probe "$(winpath "$work/gb-lib-w3")")
echo "$outW3" | jq -e '.actual == "present"' >/dev/null \
  || wl_fail "W3: a fully healthy payload with wrapperLibIntegrity must read present (got: $outW3)"

w4="$work/gb-lib-w4"
for rel in scripts/hooks/guardrail-block.mjs scripts/hooks/run-hook-with-bash.js scripts/hooks/hook-integrity.js \
  scripts/lib/wire-pretooluse-hooks.sh scripts/lib/provenance.sh scripts/lib/canon-path.sh scripts/lib/claude-config-dir.sh scripts/lib/unwire-pretooluse-hooks.sh \
  scripts/hooks/guardrail-skip-in-himmel.js scripts/hooks/auto-approve-safe-bash.sh scripts/hooks/block-edit-on-main.sh \
  scripts/hooks/block-read-secrets.sh scripts/hooks/lib/harness-tool-translate.js scripts/hooks/lib/harness-tool-map.json; do
  mkdir -p "$w4/$(dirname "$rel")"
  cp "$repo_root/$rel" "$w4/$rel"
done
git -C "$w4" init -q
git -C "$w4" -c user.email=t@t -c user.name=t add -A
git -C "$w4" -c user.email=t@t -c user.name=t commit -q -m w4
w4_w="$(winpath "$w4")"
w4_settings="$work/gb-lib-w4-settings/.claude"; mkdir -p "$w4_settings"
"$node_bin" -e "
const fs = require('fs');
const root = process.argv[1];
const basenames = { 'auto-approve-safe-bash.sh': 'Bash', 'block-edit-on-main.sh': 'Edit|Write|MultiEdit|NotebookEdit', 'block-read-secrets.sh': 'Bash|PowerShell|Read|Grep' };
const groups = Object.entries(basenames).map(([basename, matcher]) => ({
  matcher,
  hooks: [ { type: 'command', command: 'GUARDRAIL_BASH=' + JSON.stringify(process.argv[3]) + ' ' + JSON.stringify(process.argv[2]) + ' ' + JSON.stringify(root + '/scripts/hooks/guardrail-skip-in-himmel.js') + ' ' + JSON.stringify(root + '/scripts/hooks/' + basename) } ],
}));
fs.writeFileSync(process.argv[4], JSON.stringify({ hooks: { PreToolUse: groups } }, null, 2));
" "$w4_w" "$(winpath "$gb_node_stub")" "$(winpath "$gb_bash_stub")" "$(winpath "$w4_settings")/settings.json"
outW4a=$(gb_lib_probe "$w4_w" "$(winpath "$w4_settings")/settings.json" "$w4_w")
echo "$outW4a" | jq -e '.actual == "present"' >/dev/null \
  || wl_fail "W4 (G1 half): the real producer over committed lib copies must read present (got: $outW4a)"
jq 'del(.tools.run_terminal_command)' "$w4/scripts/hooks/lib/harness-tool-map.json" > "$w4/map.new" \
  && mv "$w4/map.new" "$w4/scripts/hooks/lib/harness-tool-map.json"
outW4b=$(gb_lib_probe "$w4_w" "$(winpath "$w4_settings")/settings.json" "$w4_w")
echo "$outW4b" | jq -e '.actual == "degraded" and (.detail | contains("wrapper lib scripts/hooks/lib/harness-tool-map.json"))' >/dev/null \
  || wl_fail "W4 (G2 half): the real producer over an uncommitted table edit must read degraded naming the lib (got: $outW4b)"
[ "$wl_failed" -eq 0 ] || exit 1
echo "ok: cmd:guardrail_block_status — wrapperLibIntegrity is required, recomputed and named (W1-W4)"

gb_bad_exit_dir="$work/gb-bad-exit"; mkdir -p "$gb_bad_exit_dir/scripts/hooks"
cat > "$gb_bad_exit_dir/scripts/hooks/guardrail-block.mjs" <<'JS'
process.stderr.write('boom\n');
process.exit(2);
JS
outGBe=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = { id: 'guardrail-status-fixture', probe: { type: 'cmd:guardrail_block_status', script: 'scripts/hooks/guardrail-block.mjs' } };
const ctx = { repoRoot: '$(winpath "$gb_bad_exit_dir")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outGBe" | jq -e '.actual == "degraded"' >/dev/null || fail "cmd:guardrail_block_status degraded (script exits nonzero): (got: $outGBe)"
echo "$outGBe" | jq -e '.detail | contains("rc=2")' >/dev/null || fail "cmd:guardrail_block_status nonzero-exit detail should name the rc (got: $outGBe)"
echo "ok: cmd:guardrail_block_status (fixture item) absent/degraded (rotted node path / unparseable output / missing hooks field / nonzero exit) — 'present' is reserved for the genuine full-install case proven above"
# SKIP NOTE: a spawn-error path (process.execPath itself unresolvable) is not
# exercised: this probe spawns by ABSOLUTE execPath, never a bash/PATH
# lookup for node, so the r.error branch has no realistic trigger here (unlike
# the bash-spawned probes above, where 'bash' itself can go missing from
# PATH). The branch stays defensive (matches every other probe's shape) but
# is not artificially forced, per the CR-established "comment + skip note,
# not a fake test" standard.

# ── gemini-cli is not on the adoption trail ──────────────────────
"$node_bin" -e "
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
process.exit(manifest.items.some((i) => i.id === 'gemini-cli') ? 1 : 0);
" || fail "manifest still lists the gemini-cli dep"
echo "ok: gemini-cli absent from the manifest"

# ── cmd:hermes_checkout (hermes-checkout)
# hermes-checkout no longer reuses cmd:has_hermes (that proves a usable venv
# python, kept unchanged on hermes-lanes for runtime health). It now checks
# the CHECKOUT itself: pure fs, no git spawn, resolving update_hermes()'s
# OWN root/src and reading .git/config directly for the origin remote.
hc_home_present="$work/hc-home-present"; mkdir -p "$hc_home_present/hermes-agent/.git"
cat > "$hc_home_present/hermes-agent/.git/config" <<'CFG'
[core]
	repositoryformatversion = 0
[remote "origin"]
	url = https://github.com/NousResearch/hermes-agent.git
	fetch = +refs/heads/*:refs/remotes/origin/*
[branch "main"]
	remote = origin
	merge = refs/heads/main
CFG
outHCp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_present")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCp" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:hermes_checkout present (genuine NousResearch/hermes-agent checkout): (got: $outHCp)"
echo "$outHCp" | jq -e '.detail | contains("NousResearch/hermes-agent")' >/dev/null \
  || fail "cmd:hermes_checkout present detail should name the verified origin (got: $outHCp)"

# absent: no .git at all under either root/hermes-agent or root, never
# installed as a checkout, the ordinary case for most operators.
hc_home_absent="$work/hc-home-absent"; mkdir -p "$hc_home_absent"
outHCa=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_absent")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCa" | jq -e '.actual == "absent"' >/dev/null \
  || fail "cmd:hermes_checkout absent (no .git checkout at all): (got: $outHCa)"
echo "$outHCa" | jq -e '.detail | contains("not installed as a git checkout")' >/dev/null \
  || fail "cmd:hermes_checkout absent detail should say not installed as a git checkout (got: $outHCa)"

# degraded: .git present but the origin points at a DIFFERENT repo entirely.
# update_hermes() would silently skip this checkout too (its own remote
# grep), so this is genuinely NOT a working hermes install.
hc_home_wrong_origin="$work/hc-home-wrong-origin"; mkdir -p "$hc_home_wrong_origin/hermes-agent/.git"
cat > "$hc_home_wrong_origin/hermes-agent/.git/config" <<'CFG'
[remote "origin"]
	url = https://github.com/someone-else/not-hermes.git
CFG
outHCw=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_wrong_origin")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCw" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:hermes_checkout degraded (checkout present but wrong origin): (got: $outHCw)"
echo "$outHCw" | jq -e '.detail | contains("not a NousResearch/hermes-agent checkout")' >/dev/null \
  || fail "cmd:hermes_checkout wrong-origin detail should name it (got: $outHCw)"

# degraded: a SPOOFED origin whose owner/repo merely CONTAINS
# "NousResearch/hermes-agent" as a substring,
# codex-1): the previous bare substring match would have false-greened this.
hc_home_spoof="$work/hc-home-spoof"; mkdir -p "$hc_home_spoof/hermes-agent/.git"
cat > "$hc_home_spoof/hermes-agent/.git/config" <<'CFG'
[remote "origin"]
	url = git@github.com:evil/NousResearch-hermes-agent-mirror.git
CFG
outHCs=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_spoof")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCs" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:hermes_checkout degraded (spoofed origin owner/repo CONTAINS the real name as a substring but is not an exact match): (got: $outHCs)"
echo "$outHCs" | jq -e '.detail | contains("not a NousResearch/hermes-agent checkout")' >/dev/null \
  || fail "cmd:hermes_checkout spoof detail should name it (got: $outHCs)"
echo "ok: cmd:hermes_checkout — a substring-spoofed origin (evil/NousResearch-hermes-agent-mirror) reads degraded, never a false present"

# degraded: .git present but NO [remote "origin"] section at all.
hc_home_no_origin="$work/hc-home-no-origin"; mkdir -p "$hc_home_no_origin/hermes-agent/.git"
cat > "$hc_home_no_origin/hermes-agent/.git/config" <<'CFG'
[core]
	repositoryformatversion = 0
CFG
outHCn=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_no_origin")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCn" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:hermes_checkout degraded (checkout present but no origin remote configured): (got: $outHCn)"

# HERMES_HOME pointing straight AT the checkout (venv + .git at root, no
# hermes-agent/ subdir), the tolerance fallback update_hermes() itself has.
hc_home_at_root="$work/hc-home-at-root"; mkdir -p "$hc_home_at_root/.git"
cat > "$hc_home_at_root/.git/config" <<'CFG'
[remote "origin"]
	url = git@github.com:NousResearch/hermes-agent.git
CFG
outHCr=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_at_root")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCr" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:hermes_checkout present (HERMES_HOME pointing straight at the checkout, root/.git tolerance, SSH-form origin url): (got: $outHCr)"

# CodeRabbit fix (coderabbit-2): an ssh:// origin with
# an EXPLICIT PORT (a normal, real-world form) used to false-degrade: the
# combined regex couldn't parse past the port segment.
hc_home_ssh_port="$work/hc-home-ssh-port"; mkdir -p "$hc_home_ssh_port/hermes-agent/.git"
cat > "$hc_home_ssh_port/hermes-agent/.git/config" <<'CFG'
[remote "origin"]
	url = ssh://git@github.com:22/NousResearch/hermes-agent.git
CFG
outHCp2=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_ssh_port")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCp2" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:hermes_checkout present (ssh:// origin with an explicit port — ssh://git@github.com:22/NousResearch/hermes-agent.git): (got: $outHCp2)"
echo "ok: cmd:hermes_checkout — an ssh:// origin with an explicit port resolves present, not falsely degraded"

# .git as a gitlink FILE (worktree/submodule shape: "gitdir: <path>") must
# still count as a valid checkout indicator,
# codex-2). Follows the pointer ONE level to find the real config.
hc_home_gitdir_file="$work/hc-home-gitdir-file"; mkdir -p "$hc_home_gitdir_file/hermes-agent"
hc_real_gitdir="$work/hc-real-gitdir"; mkdir -p "$hc_real_gitdir"
cat > "$hc_real_gitdir/config" <<'CFG'
[remote "origin"]
	url = https://github.com/NousResearch/hermes-agent.git
CFG
printf 'gitdir: %s\n' "$(winpath "$hc_real_gitdir")" > "$hc_home_gitdir_file/hermes-agent/.git"
outHCg=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_gitdir_file")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCg" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:hermes_checkout present (.git is a gitlink FILE — worktree/submodule shape — following the gitdir: pointer): (got: $outHCg)"

# gitdir: pointer target missing -> degraded (a .git entry genuinely exists,
# just unverifiable), never absent, never a crash.
hc_home_gitdir_broken="$work/hc-home-gitdir-broken"; mkdir -p "$hc_home_gitdir_broken/hermes-agent"
printf 'gitdir: %s\n' "$(winpath "$work")/does-not-exist" > "$hc_home_gitdir_broken/hermes-agent/.git"
outHCgb=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_gitdir_broken")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCgb" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cmd:hermes_checkout degraded (gitdir: pointer target missing — genuinely a checkout, just unverifiable, not a crash): (got: $outHCgb)"
echo "$outHCgb" | jq -e '.detail | contains("gitdir:")' >/dev/null \
  || fail "cmd:hermes_checkout broken-gitdir detail should mention the gitdir pointer (got: $outHCgb)"
echo "ok: cmd:hermes_checkout — a .git gitlink FILE (worktree/submodule) is honored, following the pointer one level; a broken pointer reads degraded, never absent or a crash"

# Worktree-shaped fixture: a NORMAL
# linked worktree's gitdir (.git/worktrees/<name>/) carries no remotes of
# its own: they live in the COMMON dir, reached via that dir's own
# `commondir` file (relative paths resolve against the gitdir, per git's own
# contract). Without the fallback, this legitimate install shape read
# falsely degraded.
hc_home_worktree="$work/hc-home-worktree"
hc_wt_main_git="$hc_home_worktree/hermes-agent-main/.git"
mkdir -p "$hc_wt_main_git/worktrees/hermes-agent"
cat > "$hc_wt_main_git/config" <<'CFG'
[remote "origin"]
	url = https://github.com/NousResearch/hermes-agent.git
CFG
printf '../..\n' > "$hc_wt_main_git/worktrees/hermes-agent/commondir"
mkdir -p "$hc_home_worktree/hermes-agent"
printf 'gitdir: %s\n' "$(winpath "$hc_wt_main_git/worktrees/hermes-agent")" > "$hc_home_worktree/hermes-agent/.git"
outHCwt=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HERMES_HOME: '$(winpath "$hc_home_worktree")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCwt" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:hermes_checkout present (NORMAL worktree shape: gitdir -> worktrees/<name> -> commondir -> common config with the origin): (got: $outHCwt)"
echo "$outHCwt" | jq -e '.detail | contains("NousResearch/hermes-agent")' >/dev/null \
  || fail "cmd:hermes_checkout worktree-shape detail should name the verified origin (got: $outHCwt)"
echo "ok: cmd:hermes_checkout — a NORMAL linked-worktree checkout (gitdir -> worktrees/<name>, no local remotes) resolves via the commondir fallback, reads present"

echo "ok: cmd:hermes_checkout (hermes-checkout) present/absent/degraded (wrong origin / no origin / spoofed origin), including the root/.git tolerance fallback and SSH-form origin urls"

# no HERMES_HOME override and no LOCALAPPDATA (the Linux/macOS
# station shape) must resolve the default root to $HOME/.hermes, NOT
# $HOME/AppData/Local/hermes (a Windows %LOCALAPPDATA% layout rendered under a
# POSIX $HOME, the ticket's own repro). HOME is faked ONLY inside ctx.env
# passed to runProbe (never at the bash level), matching the mcp-registered
# cases above.
hc_home_linux_default="$work/hc-home-linux-default"; mkdir -p "$hc_home_linux_default/.hermes/hermes-agent/.git"
cat > "$hc_home_linux_default/.hermes/hermes-agent/.git/config" <<'CFG'
[remote "origin"]
	url = https://github.com/NousResearch/hermes-agent.git
CFG
outHClx=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const env = Object.assign({}, process.env, { HOME: '$(winpath "$hc_home_linux_default")' });
delete env.HERMES_HOME;
delete env.LOCALAPPDATA;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHClx" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:hermes_checkout present (Linux/macOS default root \$HOME/.hermes, no HERMES_HOME/LOCALAPPDATA): (got: $outHClx)"
echo "$outHClx" | jq -e '.detail | contains("NousResearch/hermes-agent")' >/dev/null \
  || fail "cmd:hermes_checkout Linux-default detail should name the verified origin (got: $outHClx)"

# Windows shape must stay unchanged: LOCALAPPDATA set (no HERMES_HOME) still
# resolves to $LOCALAPPDATA/hermes/hermes-agent.
hc_home_winpath_lad="$work/hc-home-winpath-lad"; mkdir -p "$hc_home_winpath_lad/hermes/hermes-agent/.git"
cat > "$hc_home_winpath_lad/hermes/hermes-agent/.git/config" <<'CFG'
[remote "origin"]
	url = https://github.com/NousResearch/hermes-agent.git
CFG
outHCwlad=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-checkout');
const env = Object.assign({}, process.env, { LOCALAPPDATA: '$(winpath "$hc_home_winpath_lad")' });
delete env.HERMES_HOME;
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHCwlad" | jq -e '.actual == "present"' >/dev/null \
  || fail "cmd:hermes_checkout present (Windows LOCALAPPDATA/hermes/hermes-agent, no HERMES_HOME): (got: $outHCwlad)"
echo "$outHCwlad" | jq -e '.detail | contains("NousResearch/hermes-agent")' >/dev/null \
  || fail "cmd:hermes_checkout LOCALAPPDATA-default detail should name the verified origin (got: $outHCwlad)"
echo "ok: cmd:hermes_checkout — default root resolution: no HERMES_HOME/LOCALAPPDATA reads \$HOME/.hermes (Linux/macOS), LOCALAPPDATA set still reads \$LOCALAPPDATA/hermes (Windows unchanged)"

depsCheck=$(jq -r '.items[] | select(.id=="hermes-lanes") | .deps | join(",")' "$manifest_path")
[ "$depsCheck" = "hermes-checkout" ] || fail "manifest: hermes-lanes.deps should be exactly [\"hermes-checkout\"] (got: $depsCheck)"
echo "ok: hermes-lanes correctly deps on hermes-checkout (distinct probes: checkout provenance vs runtime venv health)"

# ── cadence-coherence (cadence-armed), status item S1 ──
# this probe used
# to trust a generated RUNNER FILE's mere existence as proof a scheduler task
# is registered, but a runner file survives after its Task Scheduler entry
# is deleted, or after an `arm` that failed partway, so S1 (the ONE status
# item whose whole job is catching "not actually armed") could itself read a
# false green. It now shells out to pipeline-cadence.sh's own `status` (the
# single source of truth for scheduler state, the same posture
# engine-allowlist already applies to cadence-approve-engines.sh below) and
# parses ITS answer, rather than re-deriving a schtasks/cron query here.
#
# Scheduler responses are faked via stub `schtasks`/`crontab` executables
# wired through pipeline-cadence.sh's own PIPELINE_SCHTASKS/PIPELINE_CRONTAB
# test seams (the same seams scripts/luna/test-pipeline-cadence.sh's own
# suite uses): real stub processes on this suite's own hermetic-executable
# convention, never a JS mock. pipeline-cadence.sh dispatches `status` to
# cmd_status (schtasks) on Windows and cron_status (crontab -l) everywhere
# else (see its own trailing `case "$SUBCMD"` dispatch). WITHOUT the
# `crontab` stub, cron_status's `cron_read` shells out to the REAL system
# crontab, so this probe's actual/cleanAbsence verdict silently depends on
# whatever cadence entries happen to be armed on the machine running the
# suite (this read GREEN on a CI runner with an empty crontab
# and RED, in the opposite direction, on a station with the real pipeline
# cadence actually armed). Both fakes are driven off the SAME cc_sched_state
# marker directory below, so one `touch`/`rm` against a task marker flips
# both the Windows and POSIX code paths identically: the suite's outcome no
# longer depends on which platform branch pipeline-cadence.sh took, or on
# this machine's real scheduler/crontab state. The Windows wscript
# smoke-probe cadence_registered_status runs underneath is neutralized the
# same way that suite does it (CADENCE_WSCRIPT_BIN / CADENCE_WSH_POWERSHELL
# fakes), so an ARMED read is deterministic instead of depending on this
# machine's real WSH policy.
# HIMMEL_LUNA_CONFIG_PATH points each case at its OWN fixture config.json (or
# a deliberately nonexistent path, exercising luna-config.js's defaultConfig()
# fallback), never the real ~/.himmel/config.json.
cc_bat="$work/cc-batdir"; mkdir -p "$cc_bat"
cc_cfg_missing="$work/cc-config-missing.json"   # deliberately never created

cc_wscript="$work/cc-wscript-fake.sh"
printf '#!/bin/sh\nexit 0\n' > "$cc_wscript"
chmod +x "$cc_wscript"
cc_wsh_powershell="$work/cc-wsh-powershell-fake.sh"
printf '#!/bin/sh\necho ABSENT\n' > "$cc_wsh_powershell"
chmod +x "$cc_wsh_powershell"

# `touch $cc_sched_state/tasks/<name>` marks <name> registered: /query /tn
# answers TaskName/Next-Run-Time (rc 0) when the marker exists, the real
# schtasks NOT_FOUND stderr signature (rc 1) otherwise, matching query_one's
# own NOT_FOUND_RE. `touch $cc_sched_state/fail-query` makes every /query an
# untrusted access-denied, exercising the "scheduler unqueryable" path.
cc_sched_state="$work/cc-schtasks-state"; mkdir -p "$cc_sched_state/tasks"
cc_schtasks="$work/cc-schtasks-fake.sh"
cat > "$cc_schtasks" <<FAKE
#!/usr/bin/env bash
STATE="$cc_sched_state"
FAKE
cat >> "$cc_schtasks" <<'FAKE'
tn=""; mode=""
args=("$@")
i=0
while [ $i -lt ${#args[@]} ]; do
    case "${args[$i]}" in
        /query) mode="/query" ;;
        /tn) i=$((i+1)); tn="${args[$i]}" ;;
    esac
    i=$((i+1))
done
if [ -e "$STATE/fail-query" ]; then
    echo "ERROR: Access is denied." >&2
    exit 1
fi
if [ "$mode" = "/query" ] && [ -n "$tn" ]; then
    if [ -f "$STATE/tasks/$tn" ]; then
        printf 'TaskName:      \\%s\nNext Run Time: 6/15/2026 3:00:00 AM\n' "$tn"
        exit 0
    fi
    echo "ERROR: The system cannot find the file specified." >&2
    exit 1
fi
exit 1
FAKE
chmod +x "$cc_schtasks"

# the POSIX twin of cc_schtasks, wired through pipeline-cadence.sh's
# own PIPELINE_CRONTAB test seam (cron_read's `"${PIPELINE_CRONTAB:-crontab}" -l`).
# cron_status is what `status` actually dispatches to on Linux/macOS (see the
# trailing `case "$SUBCMD"` in pipeline-cadence.sh), so without this fake the
# probe reads the REAL user crontab. `-l` lists one synthetic line per marker
# file under $cc_sched_state/tasks/ carrying the `# HIMMEL-Pipeline-<Name>`
# suffix cron_status greps for (the exact marker convention the real armed
# crontab entries also use), so the SAME `touch`/`rm` against a task marker
# that drives cc_schtasks above drives this fake identically. `fail-query`
# fails `-l` itself (a real crontab error, not the trusted "no crontab yet"
# rc=1/empty-stderr signature cron_read special-cases), exercising the same
# "scheduler unqueryable" path the schtasks fake's own fail-query does.
cc_crontab="$work/cc-crontab-fake.sh"
cat > "$cc_crontab" <<FAKE
#!/usr/bin/env bash
STATE="$cc_sched_state"
FAKE
cat >> "$cc_crontab" <<'FAKE'
if [ -e "$STATE/fail-query" ]; then
    echo "crontab: temp file error - errno 13" >&2
    exit 1
fi
if [ "$1" = "-l" ]; then
    if [ -d "$STATE/tasks" ]; then
        for f in "$STATE"/tasks/*; do
            [ -e "$f" ] || continue
            printf '0 0 * * * /bin/true # %s\n' "$(basename "$f")"
            if [ "$(cat "$f")" = dup ]; then printf '0 0 * * * /bin/true # %s\n' "$(basename "$f")"; fi
        done
    fi
    exit 0
fi
exit 1
FAKE
chmod +x "$cc_crontab"

run_cc() {
  local cfgPath="$1"
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cfgPath")" \
  PIPELINE_BAT_DIR="$(winpath "$cc_bat")" \
  PIPELINE_SCHTASKS="$cc_schtasks" \
  PIPELINE_CRONTAB="$cc_crontab" \
  CADENCE_WSCRIPT_BIN="$cc_wscript" \
  CADENCE_WSH_POWERSHELL="$cc_wsh_powershell" \
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'cadence-armed');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

cat > "$work/cc-enabled.json" <<'JSON'
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":true,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON

# no config at all -> defaultConfig() (enabled:false), nothing registered -> absent, cleanAbsence:true.
outCCabs=$(run_cc "$cc_cfg_missing")
echo "$outCCabs" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
  || fail "cadence-coherence: no config + nothing registered should read absent with cleanAbsence:true (got: $outCCabs)"
echo "ok: cadence-coherence — no config document (defaults: disabled) + nothing registered reads absent, cleanAbsence:true"

# enabled:false but the scheduler still has a task registered -> degraded (unmanaged leftover), NOT cleanAbsence.
touch "$cc_sched_state/tasks/HIMMEL-Pipeline-Harvest"
outCCleft=$(run_cc "$cc_cfg_missing")
echo "$outCCleft" | jq -e '.actual == "degraded" and (.cleanAbsence // false) == false' >/dev/null \
  || fail "cadence-coherence: enabled:false + a leftover registered schedule should read degraded, no cleanAbsence (got: $outCCleft)"
echo "$outCCleft" | jq -e '.detail | contains("unmanaged leftovers")' >/dev/null \
  || fail "cadence-coherence: leftover detail should say unmanaged leftovers (got: $outCCleft)"
echo "ok: cadence-coherence — enabled:false with a scheduler task surviving reads degraded (unmanaged leftover), never cleanAbsence"
rm -f "$cc_sched_state/tasks/HIMMEL-Pipeline-Harvest"

# ── the CR round-10 finding itself: RED then GREEN ──────────────────────────
# A generated runner file for the harvest worker exists on disk, but the (fake)
# scheduler has NOTHING registered for it. Before this fix, this exact shape
# read present (the false green); it must now read a genuine fail.
: > "$cc_bat/pipeline-harvest.bat"
outCCbug=$(run_cc "$work/cc-enabled.json")
echo "$outCCbug" | jq -e '.actual == "absent" and (.cleanAbsence // false) == false' >/dev/null \
  || fail "cadence-coherence: enabled:true + a runner file present but NO scheduler task registered must read absent, never present (got: $outCCbug)"
echo "ok: cadence-coherence — RED: a runner file's mere presence, with nothing actually registered in the scheduler, does not read green (the CR round-10 finding)"

# Same runner file, unchanged: only the scheduler now genuinely has all 4
# tasks registered. That, and only that, is what flips this to present.
: > "$cc_bat/pipeline-fetch-health.bat"
: > "$cc_bat/pipeline-synthesize.bat"
: > "$cc_bat/pipeline-health.bat"
touch "$cc_sched_state/tasks/HIMMEL-Pipeline-FetchHealth" "$cc_sched_state/tasks/HIMMEL-Pipeline-Harvest" \
  "$cc_sched_state/tasks/HIMMEL-Pipeline-Synthesize" "$cc_sched_state/tasks/HIMMEL-Pipeline-Health"
outCCok=$(run_cc "$work/cc-enabled.json")
echo "$outCCok" | jq -e '.actual == "present"' >/dev/null \
  || fail "cadence-coherence: enabled:true + all 4 schedules actually registered in the scheduler should read present (got: $outCCok)"
echo "ok: cadence-coherence — GREEN: once the scheduler genuinely has all 4 tasks registered, the same runner files now read present"

# partial drift: only 1/4 actually registered -> degraded, naming the fraction.
rm -f "$cc_sched_state/tasks/HIMMEL-Pipeline-FetchHealth" "$cc_sched_state/tasks/HIMMEL-Pipeline-Synthesize" "$cc_sched_state/tasks/HIMMEL-Pipeline-Health"
outCCpartial=$(run_cc "$work/cc-enabled.json")
echo "$outCCpartial" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cadence-coherence: enabled:true + 1/4 registered should read degraded (got: $outCCpartial)"
echo "$outCCpartial" | jq -e '.detail | contains("3/4")' >/dev/null \
  || fail "cadence-coherence: partial-drift detail should name the fraction (got: $outCCpartial)"
echo "ok: cadence-coherence — enabled:true with a partial schedule/task match reads degraded, naming the drift"
rm -f "$cc_sched_state/tasks/HIMMEL-Pipeline-Harvest"
rm -f "$cc_bat"/*.bat

# enabled:true, nothing registered at all (and no decoy runner files) -> absent, genuine fail (no cleanAbsence).
outCCfail=$(run_cc "$work/cc-enabled.json")
echo "$outCCfail" | jq -e '.actual == "absent" and (.cleanAbsence // false) == false' >/dev/null \
  || fail "cadence-coherence: enabled:true + nothing registered should read absent, no cleanAbsence (got: $outCCfail)"
echo "ok: cadence-coherence — enabled:true with nothing registered reads absent, a genuine fail (never cleanAbsence)"

# scheduler unqueryable (every /query answers an untrusted access-denied) ->
# loud degraded naming the limitation, never a silent pass or an
# assumed-healthy default.
touch "$cc_sched_state/fail-query"
outCCunq=$(run_cc "$work/cc-enabled.json")
echo "$outCCunq" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "cadence-coherence: an unqueryable scheduler should read degraded, never present/absent (got: $outCCunq)"
echo "$outCCunq" | jq -e '.detail | contains("scheduler")' >/dev/null \
  || fail "cadence-coherence: unqueryable-scheduler detail should name the limitation (got: $outCCunq)"
echo "ok: cadence-coherence — a scheduler that refuses every query reads a loud degraded naming the limitation, never assumed-healthy"
rm -f "$cc_sched_state/fail-query"

# ── the doctor judges a job by its REAL runs, not its flag ──
# Fixture crontab + run logs through the same seams as above (PIPELINE_CRONTAB /
# PIPELINE_BAT_DIR); the logs live in $cc_bat, never the real ~/.claude.
cc_tasks="HIMMEL-Pipeline-FetchHealth HIMMEL-Pipeline-Harvest HIMMEL-Pipeline-Synthesize HIMMEL-Pipeline-Health"
cc_logs="pipeline-fetch-health pipeline-harvest pipeline-synthesize pipeline-health"
cc_arm_all() { for t in $cc_tasks; do : > "$cc_sched_state/tasks/$t"; done; }
cc_disarm_all() { for t in $cc_tasks; do rm -f "$cc_sched_state/tasks/$t"; done; }
cc_fresh_logs() { for l in $cc_logs; do echo '[exit rc=0]' > "$cc_bat/$l.log"; done; }
cc_age_log() { "$node_bin" -e "const t=(Date.now()-$2*1000)/1000;require('fs').utimesSync('$(winpath "$cc_bat")/$1.log',t,t)"; }
cc_clean() { cc_disarm_all; rm -f "$cc_bat"/*.log "$cc_bat"/*.bat; }

# (a) flag false + all armed + fresh exit-0 logs: config is stale, set the flag; never disarm.
cc_arm_all; cc_fresh_logs
outCCa=$(run_cc "$cc_cfg_missing")
echo "$outCCa" | jq -e '.actual == "degraded" and (.cleanAbsence // false) == false' >/dev/null \
  || fail "cadence real-runs (a): flag false + armed + fresh exit-0 logs should read degraded (got: $outCCa)"
echo "$outCCa" | jq -e '.detail | test("config.*stale"; "i") and contains("luna.cadence.enabled") and (test("disarm"; "i") | not)' >/dev/null \
  || fail "cadence real-runs (a): detail must say config-stale with the set-flag remedy and never suggest disarm (got: $outCCa)"
echo "ok: cadence real-runs (a) — flag false with healthy armed jobs reads config-stale (set the flag), never disarm"
cc_clean

# (b) flag true + armed + last run older than twice the interval: stale.
cc_arm_all; cc_fresh_logs; cc_age_log pipeline-harvest 432000
outCCb=$(run_cc "$work/cc-enabled.json")
echo "$outCCb" | jq -e '.actual == "degraded" and (.detail | test("stale"; "i") and contains("harvest"))' >/dev/null \
  || fail "cadence real-runs (b): a daily job whose log is 5 days old should read degraded/stale naming harvest (got: $outCCb)"
echo "ok: cadence real-runs (b) — armed but last run older than twice the interval reads stale"
cc_clean

# (c) flag true + armed + last log line is a non-zero exit: failing.
cc_arm_all; cc_fresh_logs; echo '[exit rc=1]' > "$cc_bat/pipeline-fetch-health.log"
outCCc=$(run_cc "$work/cc-enabled.json")
echo "$outCCc" | jq -e '.actual == "degraded" and (.detail | test("failing"; "i") and contains("rc=1"))' >/dev/null \
  || fail "cadence real-runs (c): a last line of [exit rc=1] should read degraded/failing (got: $outCCc)"
echo "ok: cadence real-runs (c) — armed but the last run exited non-zero reads failing"
cc_clean

# (d) two scheduler entries for one task: duplicate.
cc_arm_all; cc_fresh_logs; echo dup > "$cc_sched_state/tasks/HIMMEL-Pipeline-Harvest"
outCCd=$(run_cc "$work/cc-enabled.json")
echo "$outCCd" | jq -e '.actual == "degraded" and (.detail | test("duplicate"; "i") and contains("harvest"))' >/dev/null \
  || fail "cadence real-runs (d): two crontab entries for one task should read degraded/duplicate (got: $outCCd)"
echo "ok: cadence real-runs (d) — two scheduler entries for one task reads duplicate"
cc_clean

# control: flag true + armed + fresh exit-0 logs stays present.
cc_arm_all; cc_fresh_logs
outCCg=$(run_cc "$work/cc-enabled.json")
echo "$outCCg" | jq -e '.actual == "present"' >/dev/null \
  || fail "cadence real-runs control: flag true + armed + fresh exit-0 logs should read present (got: $outCCg)"
echo "ok: cadence real-runs — healthy armed jobs with the flag set still read present"
cc_clean

# ── phi-coherence, status item S3 ──────────────────────
phi_vault="$work/phi-vault"; mkdir -p "$phi_vault"
phi_home="$work/phi-home"; mkdir -p "$phi_home/.config/claude-glm"
phi_cfg="$work/phi-config.json"
cat > "$phi_cfg" <<JSON
{"version":1,"luna":{"vaultPath":"$(winpath "$phi_vault")","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON

run_phi() {
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$phi_cfg")" HOME="$(winpath "$phi_home")" USERPROFILE="$(winpath "$phi_home")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'phi-coherence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

outPHIneither=$(run_phi)
echo "$outPHIneither" | jq -e '.actual == "present"' >/dev/null \
  || fail "phi-coherence: neither a .salus marker nor a phi-roots entry should read present (pass when both absent): (got: $outPHIneither)"
echo "ok: phi-coherence — neither marker nor phi-roots entry reads present (coherent: neither claims PHI)"

: > "$phi_vault/.salus"
outPHImarkerOnly=$(run_phi)
echo "$outPHImarkerOnly" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "phi-coherence: a .salus marker with no phi-roots entry should read degraded (partial): (got: $outPHImarkerOnly)"
echo "ok: phi-coherence — a .salus marker with no phi-roots entry reads degraded (egress enforcement may not see it)"

printf '%s\n' "$(winpath "$phi_vault")" > "$phi_home/.config/claude-glm/phi-roots"
outPHIboth=$(run_phi)
echo "$outPHIboth" | jq -e '.actual == "present"' >/dev/null \
  || fail "phi-coherence: a .salus marker AND a matching phi-roots entry should read present (coherent): (got: $outPHIboth)"
echo "ok: phi-coherence — a .salus marker AND a matching phi-roots entry reads present (coherent)"

rm -f "$phi_vault/.salus"
outPHIrootsOnly=$(run_phi)
echo "$outPHIrootsOnly" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "phi-coherence: a phi-roots entry with no .salus marker should read degraded (stale entry?): (got: $outPHIrootsOnly)"
echo "ok: phi-coherence — a phi-roots entry with no local .salus marker reads degraded (stale entry?)"
rm -f "$phi_home/.config/claude-glm/phi-roots"

# ── phi-coherence: case-sensitive comparison (5,
# retask stage1-build-6d2e): POSIX filesystems are case-sensitive, so two
# paths differing only in case must NOT compare equal.
phi_case_vault="$work/PHI-Case-Vault"; mkdir -p "$phi_case_vault"
: > "$phi_case_vault/.salus"
phi_case_cfg="$work/phi-case-config.json"
cat > "$phi_case_cfg" <<JSON
{"version":1,"luna":{"vaultPath":"$(winpath "$phi_case_vault")","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON
# phi-roots lists the SAME path with different case in its last segment
# (phi-vault -> PHI-VAULT-style casing): a case-sensitive (POSIX) compare
# must treat this as a DIFFERENT path (no listing, degraded).
printf '%s\n' "$(winpath "$phi_case_vault" | tr '[:lower:]' '[:upper:]')" > "$phi_home/.config/claude-glm/phi-roots"

run_phi_platform() {
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$phi_case_cfg")" HOME="$(winpath "$phi_home")" USERPROFILE="$(winpath "$phi_home")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'phi-coherence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env, platform: '$1' };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

outPHIposix=$(run_phi_platform linux)
echo "$outPHIposix" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "phi-coherence: ctx.platform=linux (POSIX) must treat differently-cased paths as DIFFERENT — expected degraded (got: $outPHIposix)"
echo "ok: phi-coherence — ctx.platform=linux (POSIX) treats case-differing paths as DIFFERENT (degraded, no false coherence)"

rm -f "$phi_home/.config/claude-glm/phi-roots"

# ── phi-coherence: ~-prefixed vaultPath (CodeRabbit App finding,
# retask stage1-build-6d2e): luna-config.js's schema accepts any string for
# vaultPath, and bridge.envPath's own default is itself `~`-prefixed, so this
# is a realistic document shape. path.resolve('~/...') resolves against CWD,
# not $HOME, so an unexpanded vaultPath used to misread fs.existsSync's
# marker check as false AND normalizeForPhiMatch's comparison as a
# CWD-relative path: both landing on false coincided with an empty
# phi-roots file also reading false, so the probe read a WRONG 'present'
# instead of the correct 'degraded' (marker present, not listed). $HOME is
# driven through this fixture's own temp dir, never the real home.
phi_tilde_home="$work/phi-tilde-home"; mkdir -p "$phi_tilde_home/Documents/luna" "$phi_tilde_home/.config/claude-glm"
: > "$phi_tilde_home/Documents/luna/.salus"
phi_tilde_cfg="$work/phi-tilde-config.json"
cat > "$phi_tilde_cfg" <<JSON
{"version":1,"luna":{"vaultPath":"~/Documents/luna","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON

run_phi_tilde() {
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$phi_tilde_cfg")" HOME="$(winpath "$phi_tilde_home")" USERPROFILE="$(winpath "$phi_tilde_home")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'phi-coherence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

outPHItildeVault=$(run_phi_tilde)
echo "$outPHItildeVault" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "phi-coherence: a ~-prefixed vaultPath must expand against \$HOME before the marker check — expected degraded (marker present via the real path, not listed) (got: $outPHItildeVault)"
echo "$outPHItildeVault" | jq -e '.detail | contains("~") | not' >/dev/null \
  || fail "phi-coherence: ~-prefixed vaultPath detail still carries a literal '~' — expansion did not happen (got: $outPHItildeVault)"
echo "ok: phi-coherence — a ~-prefixed vaultPath expands against \$HOME and reads the correct (degraded) verdict, not a false 'present'"

# ── phi-coherence: ~-prefixed phi-roots entry (same finding, either side of
# the coherence check can carry a `~`). vaultPath here is already a fully-
# expanded absolute path; the phi-roots entry is the one that's `~`-prefixed,
# and it must resolve to the SAME home-relative path as the vault for the
# probe to see them as coherent.
phi_tilde2_vault="$phi_tilde_home/Documents/luna2"; mkdir -p "$phi_tilde2_vault"
: > "$phi_tilde2_vault/.salus"
phi_tilde2_cfg="$work/phi-tilde2-config.json"
cat > "$phi_tilde2_cfg" <<JSON
{"version":1,"luna":{"vaultPath":"$(winpath "$phi_tilde2_vault")","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON
# shellcheck disable=SC2088  # deliberate literal '~': the fixture proves the
# probe's OWN expandHome() call expands it, not the shell
printf '%s\n' '~/Documents/luna2' > "$phi_tilde_home/.config/claude-glm/phi-roots"

run_phi_tilde2() {
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$phi_tilde2_cfg")" HOME="$(winpath "$phi_tilde_home")" USERPROFILE="$(winpath "$phi_tilde_home")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'phi-coherence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

outPHItildeRoots=$(run_phi_tilde2)
echo "$outPHItildeRoots" | jq -e '.actual == "present"' >/dev/null \
  || fail "phi-coherence: a ~-prefixed phi-roots entry must expand against \$HOME to match a fully-expanded vaultPath — expected present (coherent) (got: $outPHItildeRoots)"
echo "ok: phi-coherence — a ~-prefixed phi-roots entry expands against \$HOME and matches the expanded vault path (present)"
rm -f "$phi_tilde_home/.config/claude-glm/phi-roots"

# ── phi-coherence: ~\ -prefixed vaultPath (backslash form, CodeRabbit App
# finding, retask stage1-build-6d2e): the ~/ fix above left `~\`
# (the separator a Windows-authored config value actually writes, e.g.
# `~\Documents\luna`) still falling through expandHome()'s bare `return p`,
# same false 'present' this suite already proved for the ~/ form. Quoted
# heredoc (<<'JSON') below. An UNQUOTED heredoc's backslash-collapsing rule
# (POSIX: `\\` -> a single `\`) would corrupt the double-backslash JSON
# escaping this fixture needs. $HOME is driven through this fixture's own
# temp dir, never the real home.
phi_tildebs_home="$work/phi-tildebs-home"; mkdir -p "$phi_tildebs_home/Documents/luna" "$phi_tildebs_home/.config/claude-glm"
: > "$phi_tildebs_home/Documents/luna/.salus"
phi_tildebs_cfg="$work/phi-tildebs-config.json"
cat > "$phi_tildebs_cfg" <<'JSON'
{"version":1,"luna":{"vaultPath":"~\\Documents\\luna","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON

run_phi_tildebs() {
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$phi_tildebs_cfg")" HOME="$(winpath "$phi_tildebs_home")" USERPROFILE="$(winpath "$phi_tildebs_home")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'phi-coherence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

outPHItildebsVault=$(run_phi_tildebs)
echo "$outPHItildebsVault" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "phi-coherence: a ~\\-prefixed vaultPath must expand against \$HOME before the marker check — expected degraded (marker present via the real path, not listed) (got: $outPHItildebsVault)"
echo "$outPHItildebsVault" | jq -e '.detail | contains("~") | not' >/dev/null \
  || fail "phi-coherence: ~\\-prefixed vaultPath detail still carries a literal '~' — expansion did not happen (got: $outPHItildebsVault)"
echo "ok: phi-coherence — a ~\\-prefixed vaultPath expands against \$HOME and reads the correct (degraded) verdict, not a false 'present'"

# ── phi-coherence: ~\ -prefixed phi-roots entry (same finding, backslash
# form): vaultPath here is already a fully-expanded absolute path; the
# phi-roots entry is the one that's `~\`-prefixed, and it must resolve to the
# SAME home-relative path as the vault for the probe to see them as coherent.
phi_tildebs2_vault="$phi_tildebs_home/Documents/luna2"; mkdir -p "$phi_tildebs2_vault"
: > "$phi_tildebs2_vault/.salus"
phi_tildebs2_cfg="$work/phi-tildebs2-config.json"
cat > "$phi_tildebs2_cfg" <<JSON
{"version":1,"luna":{"vaultPath":"$(winpath "$phi_tildebs2_vault")","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON
# shellcheck disable=SC2088  # deliberate literal '~': the fixture proves the
# probe's OWN expandHome() call expands it, not the shell
printf '%s\n' '~\Documents\luna2' > "$phi_tildebs_home/.config/claude-glm/phi-roots"

run_phi_tildebs2() {
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$phi_tildebs2_cfg")" HOME="$(winpath "$phi_tildebs_home")" USERPROFILE="$(winpath "$phi_tildebs_home")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'phi-coherence');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

outPHItildebsRoots=$(run_phi_tildebs2)
echo "$outPHItildebsRoots" | jq -e '.actual == "present"' >/dev/null \
  || fail "phi-coherence: a ~\\-prefixed phi-roots entry must expand against \$HOME to match a fully-expanded vaultPath — expected present (coherent) (got: $outPHItildebsRoots)"
echo "ok: phi-coherence — a ~\\-prefixed phi-roots entry expands against \$HOME and matches the expanded vault path (present)"
rm -f "$phi_tildebs_home/.config/claude-glm/phi-roots"

# ── engine-allowlist, status item S4 ───────────────────
# Exercised against the REAL repo + the REAL cadence-approve-engines.sh
# script (never a copied literal), only PIPELINE_BAT_DIR is faked, proving
# the real manifest's `workers[].requiredSuffixes` genuinely stay covered by the
# real hook's live ENGINE_LIST (a drift here is a real bug, not a fixture
# artifact). The MISSING-suffix (fail) case below uses a deliberately
# fabricated item descriptor (never the real one) naming a suffix the real
# hook could never grant, so the failure path is exercised without needing a
# custom stub script.
ea_bat="$work/ea-batdir"; mkdir -p "$ea_bat"

outEAnone=$(PIPELINE_BAT_DIR="$(winpath "$ea_bat")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'engine-allowlist');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outEAnone" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
  || fail "engine-allowlist: no known worker armed should read absent, cleanAbsence:true (got: $outEAnone)"
echo "ok: engine-allowlist — no luna cadence worker with a known engine requirement armed reads absent, cleanAbsence:true"

: > "$ea_bat/pipeline-health.sh"
outEAok=$(PIPELINE_BAT_DIR="$(winpath "$ea_bat")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'engine-allowlist');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outEAok" | jq -e '.actual == "present"' >/dev/null \
  || fail "engine-allowlist: health armed, its real required suffix present in the live allow-list, should read present (got: $outEAok)"
echo "ok: engine-allowlist — an armed worker whose required engine(s) ARE present in the real cadence-approve-engines.sh allow-list reads present"

outEAmissing=$(PIPELINE_BAT_DIR="$(winpath "$ea_bat")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = {
  id: 'engine-allowlist-fixture', probe: {
    type: 'engine-allowlist', script: 'scripts/hooks/cadence-approve-engines.sh',
    envVar: 'PIPELINE_BAT_DIR', defaultSubdir: '.claude/pipeline-cadence',
    workers: [{ schedule: 'health', requiredSuffixes: ['no/such/engine-script-exists.py'] }],
  },
};
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(require('$probes_lib_w').runProbe(item, ctx)));
")
echo "$outEAmissing" | jq -e '.actual == "absent" and (.cleanAbsence // false) == false' >/dev/null \
  || fail "engine-allowlist: an armed worker missing its required suffix from the live allow-list should read absent, a genuine fail (got: $outEAmissing)"
echo "$outEAmissing" | jq -e '.detail | contains("health") and contains("no/such/engine-script-exists.py")' >/dev/null \
  || fail "engine-allowlist: missing-suffix detail should name the worker + the missing suffix (got: $outEAmissing)"
echo "ok: engine-allowlist — an armed worker missing a required engine from the live allow-list reads absent (the silent-04:00-stall class), never cleanAbsence"
rm -f "$ea_bat"/*.bat "$ea_bat"/*.sh

# ── bridge-health, status item S5 ──────────────────────
# S5's binding rulings (probes.js's own header comment): (1) counts poller.ts
# CONSUMER processes only; (2) linux/darwin only: EVERY other platform reads
# a LOUD degraded naming the limitation, never a silent pass.
bh_dir="$work/bh-dir"; mkdir -p "$bh_dir/.claude/channels/telegram"

# no token at all -> absent, cleanAbsence:true, short-circuited before any
# getMe/poller-count check runs at all. HIMMEL_LUNA_CONFIG_PATH points at a
# deliberately nonexistent path (defaultConfig() -> bridge.enabled:false)
# now that the token-absent branch itself consults ~/.himmel/config.json,
# never the real file.
outBHabs=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/bh-config-missing.json")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'bridge-health');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$bh_dir")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBHabs" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
  || fail "bridge-health: no token configured should read absent, cleanAbsence:true (got: $outBHabs)"
echo "ok: bridge-health — no token configured (bridge never set up) reads absent, cleanAbsence:true, short-circuited"

# a missing token alone used to mark
# cleanAbsence regardless of bridge.enabled: an adopter who explicitly set
# bridge.enabled:true in ~/.himmel/config.json got the same silent n/a
# downgrade as someone who never opted in. Pin both directions against
# lunaConfig.js's own HIMMEL_LUNA_CONFIG_PATH seam (never the real file), in
# a fresh dir carrying no telegram .env/access.json at all.
bh_cfg_dir="$work/bh-cfg-dir"; mkdir -p "$bh_cfg_dir/.claude/channels/telegram"

bh_cfg_enabled="$work/bh-config-enabled.json"
cat > "$bh_cfg_enabled" <<'JSON'
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":true,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON

bh_cfg_disabled="$work/bh-config-disabled.json"
cat > "$bh_cfg_disabled" <<'JSON'
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON

run_bh_cfg() {
  local cfgPath="$1"
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cfgPath")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'bridge-health');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$bh_cfg_dir")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

# bridge.enabled:true + no token configured -> loud absent, NEVER
# cleanAbsence: the adopter explicitly asked for this subsystem and it
# cannot work without a token; status-report.js's opt-in downgrade must
# never fire here.
outBHenabledNoToken=$(run_bh_cfg "$bh_cfg_enabled")
echo "$outBHenabledNoToken" | jq -e '.actual == "absent" and (.cleanAbsence // false) == false' >/dev/null \
  || fail "bridge-health: bridge.enabled=true + no token should read absent, never cleanAbsence (got: $outBHenabledNoToken)"
echo "ok: bridge-health — bridge.enabled=true with no token configured reads a loud absent, never cleanAbsence"

# bridge.enabled:false (explicit) + no token -> absent, cleanAbsence:true,
# unchanged from the ordinary never-opted-in case.
outBHdisabledNoToken=$(run_bh_cfg "$bh_cfg_disabled")
echo "$outBHdisabledNoToken" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
  || fail "bridge-health: bridge.enabled=false + no token should read absent, cleanAbsence:true (got: $outBHdisabledNoToken)"
echo "ok: bridge-health — bridge.enabled=false (explicit) with no token configured reads absent, cleanAbsence:true"

cat > "$bh_dir/.claude/channels/telegram/.env" <<'ENV'
TELEGRAM_BOT_TOKEN=fake-bridge-health-token-marker
ENV
cat > "$bh_dir/.claude/channels/telegram/access.json" <<'JSON'
{"allowFrom": ["111"]}
JSON
mkdir -p "$work/home/.claude/channels/telegram"
cp "$bh_dir/.claude/channels/telegram/access.json" "$work/home/.claude/channels/telegram/access.json"

bh_stub="$work/bh-stub"; mkdir -p "$bh_stub"
cat > "$bh_stub/bun" <<'STUB'
#!/usr/bin/env bash
echo "ok:testbot"
STUB
chmod +x "$bh_stub/bun"

run_bh_other() {
  # No luna config file: a config.json under the runner's decoy HOME would send the probe to a config-sourced env path.
  PATH="$bh_stub:$PATH" HIMMEL_LUNA_CONFIG_PATH="$bh_dir/no-luna-config.json" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'bridge-health');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$(winpath "$bh_dir")', scope: 'project', platform: '$1', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

# linux/darwin have a real implementation (see the poller-count blocks
# below): a platform with neither reads the generic "not implemented"
# degraded, never a silent present just because the token/access checks pass.
outBHposix=$(run_bh_other freebsd)
echo "$outBHposix" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "bridge-health: a platform with no poller-count implementation at all must read a LOUD degraded, never a silent present just because the token/access checks pass (got: $outBHposix)"
echo "$outBHposix" | jq -e '.detail | test("not implemented"; "i")' >/dev/null \
  || fail "bridge-health: the not-implemented-platform degraded detail should name the limitation explicitly (got: $outBHposix)"
echo "$outBHposix" | jq -e '.detail | contains("fake-bridge-health-token-marker") | not' >/dev/null \
  || fail "bridge-health: the raw token must never appear in the result (got: $outBHposix)"
echo "ok: bridge-health — a platform with no poller-count implementation at all reads a LOUD degraded naming the limitation, never a silent pass, token never leaked"

# ── bridge-health poller-count, Linux/macOS ──────────────────
# Unlike Windows' binary present/absent, the Linux/macOS contract is a
# genuine 3-way split: 1 = present, 0 = absent, >1 = degraded (duplicate
# pollers, class). Prefers `systemctl --user show
# telegram-bridge.service -p MainPID -p ActiveState -p LoadState` when
# systemd knows the unit, walking MainPID's children via a fixture
# `/proc`-shaped tree (ctx.procRoot, a test-only seam: a real hermetic test
# cannot fabricate genuine PIDs); LoadState=not-found (systemd genuinely
# doesn't know this unit) falls back to pgrep -f.
# Same stub-log SKIP-gate convention as the bridge-persistence Linux block
# above (bp_stub_log_has). A real Linux/macOS host runs every assertion for
# real; a host where an extensionless bash-shebang stub can't spawn SKIPs
# rather than faking a pass.
bh_posix_stub="$work/bh-posix-stub"
build_hermetic_bin "$bh_posix_stub" cat
# bridge-health is a composite probe (accessResult + getMeResult +
# pollerResult, see probeBridgeHealth). runProbe below exercises the WHOLE
# item, not poller-count in isolation, so the getMe sub-check's real `bun`
# child process is on the critical path too. build_hermetic_bin only links
# the REAL binary (by design); a real bun genuinely calling
# Telegram's API would make this fixture's verdict depend on live network
# reachability and a real bot token, neither of which this suite controls.
# Fake it the same way the `$bh_stub/bun` above already does
# (unconditional `ok:testbot`) so only the poller-count sub-result under
# test varies across cases (a)-(e).
cat > "$bh_posix_stub/bun" <<'STUB'
#!/usr/bin/env bash
echo "ok:testbot"
STUB
chmod +x "$bh_posix_stub/bun"
# an `lsof` stub is on PATH here too (procRoot exists in every
# Linux control below), purely so control (a) can assert it is NEVER invoked
# -- proving the new darwin cwd fallback is genuinely gated on
# fs.existsSync(procRoot) and not accidentally reached on Linux.
cat > "$bh_posix_stub/lsof" <<'STUB'
#!/usr/bin/env bash
: "${BH_STUB_LOG:?}"
echo "lsof $*" >> "$BH_STUB_LOG"
exit 1
STUB
chmod +x "$bh_posix_stub/lsof"
bh_posix_log="$work/bh-posix-stub.log"
bh_posix_state="$work/bh-posix-stub-state"; mkdir -p "$bh_posix_state"
bh_proc_root="$work/bh-proc-root"

cat > "$bh_posix_stub/systemctl" <<'STUB'
#!/usr/bin/env bash
: "${BH_STUB_LOG:?}"
echo "systemctl $*" >> "$BH_STUB_LOG"
case "$*" in
  "--user show telegram-bridge.service -p MainPID -p ActiveState -p LoadState")
    if [ -f "${BH_STUB_STATE:?}/no-unit" ]; then
      echo "LoadState=not-found"
      exit 0
    fi
    echo "MainPID=$(cat "${BH_STUB_STATE:?}/mainpid" 2>/dev/null || echo 0)"
    echo "ActiveState=$(cat "${BH_STUB_STATE:?}/activestate" 2>/dev/null || echo inactive)"
    echo "LoadState=loaded"
    exit 0
    ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$bh_posix_stub/systemctl"

cat > "$bh_posix_stub/pgrep" <<'STUB'
#!/usr/bin/env bash
: "${BH_STUB_LOG:?}"
echo "pgrep $*" >> "$BH_STUB_LOG"
n="${BH_PGREP_N:-0}"
if [ "$n" -le 0 ]; then exit 1; fi
i=1
while [ "$i" -le "$n" ]; do echo "$((9200 + i))"; i=$((i + 1)); done
exit 0
STUB
chmod +x "$bh_posix_stub/pgrep"

bh_posix_log_has() { [ -f "$bh_posix_log" ] && grep -qF "$1" "$bh_posix_log"; }

# Independent (bash-native, not a reuse of the JS implementation under test)
# ERE-metacharacter escaper -- used only to compute the EXPECTED escaped
# literal for case (i) below, so that test isn't just re-asserting the same
# regex against itself.
escape_ere() {
  local s="$1" out="" c i
  for (( i=0; i<${#s}; i++ )); do
    c="${s:i:1}"
    case "$c" in
      '.'|'['|']'|'('|')'|'*'|'+'|'?'|'{'|'}'|'|'|'^'|'$'|\\) out+="\\$c" ;;
      *) out+="$c" ;;
    esac
  done
  printf '%s' "$out"
}

run_bh_posix() {
  local repoRootOverride="${1:-$repo_root_w}"
  local platformOverride="${2:-linux}"
  local pathVal
  pathVal="$bh_posix_stub:$(scrub_path "$PATH" systemctl pgrep lsof)"
  PATH="$pathVal" BH_STUB_LOG="$(winpath "$bh_posix_log")" BH_STUB_STATE="$(winpath "$bh_posix_state")" \
    BH_PGREP_N="${BH_PGREP_N:-0}" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'bridge-health');
const ctx = { repoRoot: '$(winpath "$repoRootOverride")', targetPath: '$(winpath "$bh_dir")', scope: 'project', platform: '$platformOverride', procRoot: '$(winpath "$bh_proc_root")', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

other_checkout_posix="/home/testuser/github/himmel/.claude/worktrees/feat-some-other-checkout"

# ── case (a): unit active, one matching child -> present, count 1 ─────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002"
printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun poller.ts > "$bh_proc_root/9002/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9002/cwd"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxA=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxA" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): unit active + exactly 1 matching child should read present (got: $outBHlinuxA)"
  echo "$outBHlinuxA" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): present detail should name the count 1 (got: $outBHlinuxA)"
  echo "ok: bridge-health (Linux) — unit active, one matching child reads present, count 1"
else
  echo "SKIP: bridge-health (Linux) case (a): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (b): unit active, no matching child -> absent, count 0 ───────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001"
printf '\n' > "$bh_proc_root/9001/task/9001/children"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxB=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxB" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (Linux): unit active + no matching child should read absent (got: $outBHlinuxB)"
  echo "$outBHlinuxB" | jq -e '.detail | contains("0 poller")' >/dev/null \
    || fail "bridge-health (Linux): absent detail should name the count 0 (got: $outBHlinuxB)"
  echo "ok: bridge-health (Linux) — unit active, no matching child reads absent, count 0"
else
  echo "SKIP: bridge-health (Linux) case (b): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (c): two matching children -> degraded, count 2 ────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002" "$bh_proc_root/9003"
printf '9002 9003\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun poller.ts > "$bh_proc_root/9002/cmdline"
printf '%s\0' bun poller.ts > "$bh_proc_root/9003/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9002/cwd"
ln -sf "$repo_root" "$bh_proc_root/9003/cwd"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxC=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxC" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-health (Linux): 2 matching children should read degraded, never present/absent (got: $outBHlinuxC)"
  echo "$outBHlinuxC" | jq -e '.detail | contains("2 poller")' >/dev/null \
    || fail "bridge-health (Linux): degraded detail should name the count 2 (got: $outBHlinuxC)"
  echo "ok: bridge-health (Linux) — two matching children reads degraded, count 2 (duplicate pollers)"
else
  echo "SKIP: bridge-health (Linux) case (c): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (d): a child running a poller from a DIFFERENT checkout -> not
# counted (control) ─────────────────────────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002"
printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun "${other_checkout_posix}/scripts/telegram/poller.ts" > "$bh_proc_root/9002/cmdline"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxD=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxD" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (Linux): a child poller pathed to a DIFFERENT checkout must not be counted as this one's (got: $outBHlinuxD)"
  echo "$outBHlinuxD" | jq -e '.detail | contains("0 poller")' >/dev/null \
    || fail "bridge-health (Linux): a foreign-checkout child should read as 0 for THIS checkout (got: $outBHlinuxD)"
  echo "ok: bridge-health (Linux) — a child poller pathed to a DIFFERENT checkout is excluded, never counted as this checkout's"
else
  echo "SKIP: bridge-health (Linux) case (d): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (d2): a child pid whose cmdline cannot be read -> degraded, never
# silently dropped from the count (process identity must be UNVERIFIED, not
# assumed healthy) ──────────────────────────────────────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002"
printf '9002 9003\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun poller.ts > "$bh_proc_root/9002/cmdline"
# 9003 has no cmdline file at all -- simulates the process exiting between
# the children-list read and the cmdline read, or a permission failure.
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxD2=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxD2" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-health (Linux): a child pid with an unreadable cmdline must read degraded, never be silently dropped from the count (got: $outBHlinuxD2)"
  echo "$outBHlinuxD2" | jq -e '.detail | contains("could not read cmdline")' >/dev/null \
    || fail "bridge-health (Linux): degraded detail should name the unreadable-cmdline cause (got: $outBHlinuxD2)"
  echo "ok: bridge-health (Linux) — a child pid with an unreadable cmdline reads degraded, not silently dropped"
else
  echo "SKIP: bridge-health (Linux) case (d2): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (e): no systemd unit at all -> pgrep -f fallback over the resolved
# poller path, same 0/1/>1 mapping. Since the pgrep -f fallback now verifies
# each matched pid's cmdline (CR gap 3b) rather than trusting the raw match
# count, a cmdline fixture matching THIS checkout is required at each
# synthetic pid the pgrep stub returns (9200+i for i in 1..BH_PGREP_N) ──────
rm -rf "$bh_proc_root"; rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxE0=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxE0" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (Linux): no systemd unit + 0 pgrep matches should read absent (got: $outBHlinuxE0)"
  echo "ok: bridge-health (Linux) — no systemd unit, pgrep -f fallback with 0 matches reads absent"
else
  echo "SKIP: bridge-health (Linux) case (e/0): no evidence in the stub log that pgrep actually spawned on this host"
fi

rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxE1=$(BH_PGREP_N=1 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxE1" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): no systemd unit + 1 pgrep match should read present (got: $outBHlinuxE1)"
  echo "ok: bridge-health (Linux) — no systemd unit, pgrep -f fallback with 1 match reads present"
else
  echo "SKIP: bridge-health (Linux) case (e/1): no evidence in the stub log that pgrep actually spawned on this host"
fi

rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201" "$bh_proc_root/9202"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
printf '%s\0' bun poller.ts > "$bh_proc_root/9202/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9201/cwd"
ln -sf "$repo_root" "$bh_proc_root/9202/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxE2=$(BH_PGREP_N=2 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxE2" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-health (Linux): no systemd unit + 2 pgrep matches should read degraded (got: $outBHlinuxE2)"
  echo "$outBHlinuxE2" | jq -e '.detail | contains("2 poller")' >/dev/null \
    || fail "bridge-health (Linux): pgrep-fallback degraded detail should name the count 2, not just a generic not-implemented degraded (got: $outBHlinuxE2)"
  echo "ok: bridge-health (Linux) — no systemd unit, pgrep -f fallback with 2 matches reads degraded, count 2"
else
  echo "SKIP: bridge-health (Linux) case (e/2): no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── case (f): MainPID itself IS the poller.ts process (no wrapper) -> present,
# count 1 (CR gap 1, previously only MainPID's CHILDREN were
# tested, never MainPID's own cmdline) ──────────────────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001"
printf '\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun poller.ts > "$bh_proc_root/9001/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9001/cwd"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxF=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxF" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): a poller.ts running directly AS MainPID (no wrapper child) must be counted (got: $outBHlinuxF)"
  echo "$outBHlinuxF" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): MainPID-is-the-poller detail should name the count 1 (got: $outBHlinuxF)"
  echo "ok: bridge-health (Linux) — MainPID itself running poller.ts (no wrapper) reads present, count 1"
else
  echo "SKIP: bridge-health (Linux) case (f): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (g): poller.ts nested under a wrapper GRANDCHILD (MainPID -> wrapper
# -> poller.ts), two levels deep -> present, count 1 (CR gap 1: previously
# only one level of children was walked) ────────────────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002/task/9002" "$bh_proc_root/9003"
printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
printf '9003\n' > "$bh_proc_root/9002/task/9002/children"
printf '%s\0' bash wrapper.sh > "$bh_proc_root/9002/cmdline"
printf '%s\0' bun poller.ts > "$bh_proc_root/9003/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9003/cwd"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxG=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxG" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): a poller.ts nested under a wrapper GRANDCHILD of MainPID must be counted, not just direct children (got: $outBHlinuxG)"
  echo "$outBHlinuxG" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): grandchild-nested poller detail should name the count 1 (got: $outBHlinuxG)"
  echo "ok: bridge-health (Linux) — poller.ts nested under a wrapper grandchild of MainPID reads present, count 1"
else
  echo "SKIP: bridge-health (Linux) case (g): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (l): poller.ts nested exactly at hop-4 from MainPID (the configured
# depth bound) via a chain of wrapper processes -> present, count 1 (CR gap
# 1: proves the recursive walk genuinely goes deeper than 2 levels, not just
# one extra hop) ─────────────────────────────────────────────────────────────
rm -rf "$bh_proc_root"
mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002/task/9002" "$bh_proc_root/9003/task/9003" "$bh_proc_root/9004/task/9004" "$bh_proc_root/9005"
printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
printf '9003\n' > "$bh_proc_root/9002/task/9002/children"
printf '9004\n' > "$bh_proc_root/9003/task/9003/children"
printf '9005\n' > "$bh_proc_root/9004/task/9004/children"
printf '%s\0' bash wrapper.sh > "$bh_proc_root/9002/cmdline"
printf '%s\0' bash wrapper.sh > "$bh_proc_root/9003/cmdline"
printf '%s\0' bash wrapper.sh > "$bh_proc_root/9004/cmdline"
printf '%s\0' bun poller.ts > "$bh_proc_root/9005/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9005/cwd"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxL=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxL" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): a poller.ts nested 4 hops below MainPID (the depth bound) must still be counted (got: $outBHlinuxL)"
  echo "$outBHlinuxL" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): depth-4-nested poller detail should name the count 1 (got: $outBHlinuxL)"
  echo "ok: bridge-health (Linux) — poller.ts nested 4 hops below MainPID (depth bound) reads present, count 1"
else
  echo "SKIP: bridge-health (Linux) case (l): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case (h): unit active with exactly 1 IN-TREE matching child, PLUS a
# manually-launched duplicate poller running OUTSIDE the systemd unit's tree
# (the class this check exists for) -> degraded, count 2 (CR gap
# 2: system-wide pgrep sweep unioned with the tree-scoped count, mirroring
# the Windows CIM branch's system-wide scope) ───────────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002" "$bh_proc_root/9201"
printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun poller.ts > "$bh_proc_root/9002/cmdline"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9002/cwd"
ln -sf "$repo_root" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxH=$(BH_PGREP_N=1 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxH" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-health (Linux): a duplicate poller running OUTSIDE the systemd unit's process tree must be found by the system-wide sweep and unioned in, not missed (got: $outBHlinuxH)"
  echo "$outBHlinuxH" | jq -e '.detail | contains("2 poller")' >/dev/null \
    || fail "bridge-health (Linux): tree+sweep degraded detail should name the count 2 (got: $outBHlinuxH)"
  echo "ok: bridge-health (Linux) — an out-of-tree duplicate poller found via the system-wide pgrep sweep is unioned with the tree-scoped count, reading degraded, count 2"
  # the sweep must match on a broad basename-only pattern, NOT the resolved
  # absolute poller path -- the realistic out-of-tree duplicate (fixture
  # cmdline above is a bare `bun poller.ts`, no path) has no path substring
  # for an absolute-path pgrep -f to match against.
  bh_posix_log_has 'pgrep -f poller\.ts' \
    || fail "bridge-health (Linux): the system-wide sweep must pgrep -f on a broad 'poller.ts' pattern, not the resolved absolute path, so a bare (pathless) duplicate invocation is still a candidate (log: $(cat "$bh_posix_log" 2>/dev/null))"
  echo "ok: bridge-health (Linux) — the system-wide sweep matches on a broad basename-only pattern, catching a pathless duplicate invocation"
else
  echo "SKIP: bridge-health (Linux) case (h): no evidence in the stub log that systemctl actually spawned on this host"
fi

erepath_dir="$work/erepath+dot.paren(1)"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
BH_PGREP_N=0 run_bh_posix "$erepath_dir" >/dev/null
if bh_posix_log_has "pgrep -f"; then
  bh_posix_log_has 'pgrep -f poller\.ts' \
    || fail "bridge-health (Linux): the no-unit pgrep -f fallback must match on the escaped basename 'poller\.ts' (log: $(cat "$bh_posix_log" 2>/dev/null))"
  bh_posix_log_has "pgrep -f $(escape_ere "$erepath_dir")" \
    && fail "bridge-health (Linux): the no-unit pgrep -f fallback must not match on the resolved poller path (log: $(cat "$bh_posix_log" 2>/dev/null))"
  echo "ok: bridge-health (Linux) — the no-unit pgrep -f fallback matches on the escaped basename, not the resolved path"
else
  echo "SKIP: bridge-health (Linux) case (i): no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── case (j): pgrep -f fallback verifies EACH matched pid's cmdline through
# the existing checkout-anchor helper instead of trusting pgrep's raw match
# count (CR gap 3b) -- 2 raw pgrep matches, but only 1 actually belongs to
# this checkout, must read present/1, not degraded/2 ────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201" "$bh_proc_root/9202"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
printf '%s\0' bun "${other_checkout_posix}/scripts/telegram/poller.ts" > "$bh_proc_root/9202/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxJ=$(BH_PGREP_N=2 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxJ" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): pgrep -f fallback must verify each matched pid's cmdline rather than trusting the raw match count -- 2 raw matches but only 1 belongs to this checkout must read present (got: $outBHlinuxJ)"
  echo "$outBHlinuxJ" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): cmdline-verified fallback detail should name the count 1, not the raw pgrep count 2 (got: $outBHlinuxJ)"
  echo "ok: bridge-health (Linux) — pgrep -f fallback verifies matched pids' cmdlines, excluding a foreign-checkout match from the count"
else
  echo "SKIP: bridge-health (Linux) case (j): no evidence in the stub log that pgrep actually spawned on this host"
fi

# ── case (k): a NON-ENOENT failure (EACCES) reading a thread's children file
# reads degraded, never silently folded into "thread exited" (GH #639) ──────
if [ "$(id -u)" -eq 0 ]; then
  echo "SKIP: bridge-health (Linux) case (k): running as root, chmod 000 does not deny root reads"
else
  rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9001/task/9004" "$bh_proc_root/9002"
  printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
  printf '9003\n' > "$bh_proc_root/9001/task/9004/children"
  chmod 000 "$bh_proc_root/9001/task/9004/children"
  printf '%s\0' bun poller.ts > "$bh_proc_root/9002/cmdline"
  rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
  outBHlinuxK=$(BH_PGREP_N=0 run_bh_posix)
  chmod 644 "$bh_proc_root/9001/task/9004/children"
  if bh_posix_log_has "show telegram-bridge.service"; then
    echo "$outBHlinuxK" | jq -e '.actual == "degraded"' >/dev/null \
      || fail "bridge-health (Linux): an EACCES reading a thread's children file must read degraded, never be silently folded into 'thread exited' (GH #639) (got: $outBHlinuxK)"
    echo "ok: bridge-health (Linux) — an EACCES reading a thread's children file reads degraded (GH #639), not silently treated as an exited thread"
  else
    echo "SKIP: bridge-health (Linux) case (k): no evidence in the stub log that systemctl actually spawned on this host"
  fi
fi

# ── case (m): a NON-ENOENT failure (EACCES) LISTING a descendant's task/
# directory itself (not reading a children file inside it, that's case (k))
# reads degraded, never silently folded into "no children" (GH #639, one
# level up from case (k) in the same function) ──────────────────────────────
if [ "$(id -u)" -eq 0 ]; then
  echo "SKIP: bridge-health (Linux) case (m): running as root, chmod 000 does not deny root reads"
else
  rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002/task/9002"
  printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
  chmod 000 "$bh_proc_root/9002/task"
  rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
  outBHlinuxM=$(BH_PGREP_N=0 run_bh_posix)
  chmod 755 "$bh_proc_root/9002/task"
  if bh_posix_log_has "show telegram-bridge.service"; then
    echo "$outBHlinuxM" | jq -e '.actual == "degraded"' >/dev/null \
      || fail "bridge-health (Linux): an EACCES listing a descendant's task/ directory must read degraded, never be silently folded into 'no children' (GH #639) (got: $outBHlinuxM)"
    echo "ok: bridge-health (Linux) — an EACCES listing a descendant's task/ directory reads degraded (GH #639), not silently treated as no children"
  else
    echo "SKIP: bridge-health (Linux) case (m): no evidence in the stub log that systemctl actually spawned on this host"
  fi
fi

# ── case (n): systemd unit active + in-tree count verified, but pgrep is NOT
# on PATH for the system-wide sweep -> degraded, never silently falling back
# to the tree-only count as if the sweep had found nothing (CR gap,
# an earlier fix finding) ───────────────────────────────────────────────
bh_posix_stub_nopgrep="$work/bh-posix-stub-nopgrep"
rm -rf "$bh_posix_stub_nopgrep"
build_hermetic_bin "$bh_posix_stub_nopgrep" cat
cp "$bh_posix_stub/systemctl" "$bh_posix_stub_nopgrep/systemctl"
cp "$bh_posix_stub/bun" "$bh_posix_stub_nopgrep/bun"
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002"
printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun poller.ts > "$bh_proc_root/9002/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9002/cwd"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxN=$(PATH="$bh_posix_stub_nopgrep:$(scrub_path "$PATH" systemctl pgrep)" BH_STUB_LOG="$(winpath "$bh_posix_log")" BH_STUB_STATE="$(winpath "$bh_posix_state")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'bridge-health');
const ctx = { repoRoot: '$(winpath "$repo_root_w")', targetPath: '$(winpath "$bh_dir")', scope: 'project', platform: 'linux', procRoot: '$(winpath "$bh_proc_root")', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxN" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-health (Linux): pgrep missing from PATH during the system-wide sweep must read degraded, never silently fall back to the tree-only count (got: $outBHlinuxN)"
  echo "ok: bridge-health (Linux) — pgrep missing from PATH during the system-wide sweep reads degraded, not silently tree-only"
else
  echo "SKIP: bridge-health (Linux) case (n): no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── control (a) system-wide sweep with two bare-token matches,
# one whose /proc/<pid>/cwd resolves inside this checkout and one whose cwd
# resolves to a DIFFERENT checkout -> only the in-checkout one counts,
# present, and the detail names the excluded foreign-cwd pid ──────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201" "$bh_proc_root/9202"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
printf '%s\0' bun poller.ts > "$bh_proc_root/9202/cmdline"
ln -sf "$repo_root" "$bh_proc_root/9201/cwd"
ln -sf "$other_checkout_posix" "$bh_proc_root/9202/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxO=$(BH_PGREP_N=2 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxO" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): a bare-token sweep match whose cwd is a DIFFERENT checkout must not be counted as this checkout's (got: $outBHlinuxO)"
  echo "$outBHlinuxO" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): cwd-verified sweep count should name 1, not 2 (got: $outBHlinuxO)"
  echo "$outBHlinuxO" | jq -e '.detail | contains("9202")' >/dev/null \
    || fail "bridge-health (Linux): detail should name the excluded foreign-cwd pid 9202 (got: $outBHlinuxO)"
  echo "ok: bridge-health (Linux) — sweep bare-token match with a foreign cwd is excluded via cwd check, count 1, detail names 9202"
  # procRoot exists here (the fake /proc-shaped bh_proc_root
  # tree above), so the bare-token cwd check must read it via readlinkSync
  # directly and never fall through to the darwin lsof path.
  # grep for a LOG LINE starting with "lsof " (the stub's own `echo "lsof $*"`),
  # not a bare substring match -- this worktree's own path contains the
  # literal text "lsof" (…darwin-cwd-lsof-fallback), which shows up inside the
  # pgrep -f pattern logged just above and would otherwise false-positive.
  grep -q '^lsof ' "$bh_posix_log" 2>/dev/null \
    && fail "bridge-health (Linux): the bare-token cwd check must not invoke lsof when procRoot exists (log: $(cat "$bh_posix_log" 2>/dev/null))"
  echo "ok: bridge-health (Linux) — the bare-token cwd check never invokes lsof when procRoot exists"
else
  echo "SKIP: bridge-health (Linux) control (a) HIMMEL-2936: no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── control (b) system-wide sweep, one bare-token match whose
# /proc/<pid>/cwd is unreadable (process exited / no cwd symlink) -> not
# counted, fail-safe, detail names the pid ─────────────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxP=$(BH_PGREP_N=1 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxP" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (Linux): a bare-token sweep match with an unreadable cwd must not be counted (fail-safe) (got: $outBHlinuxP)"
  echo "$outBHlinuxP" | jq -e '.detail | contains("0 poller")' >/dev/null \
    || fail "bridge-health (Linux): fail-safe exclusion should read count 0 (got: $outBHlinuxP)"
  echo "$outBHlinuxP" | jq -e '.detail | contains("9201")' >/dev/null \
    || fail "bridge-health (Linux): detail should name the excluded pid 9201 with the unreadable-cwd reason (got: $outBHlinuxP)"
  echo "ok: bridge-health (Linux) — sweep bare-token match with an unreadable cwd is excluded fail-safe, count 0, detail names 9201"
else
  echo "SKIP: bridge-health (Linux) control (b) HIMMEL-2936: no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── control (c) a tree-scoped child with an ABSOLUTE path token
# matching the anchor is still counted exactly as before, with no cwd
# fixture at all -- proves the anchored-path branch never reads cwd ────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9001/task/9001" "$bh_proc_root/9002"
printf '9002\n' > "$bh_proc_root/9001/task/9001/children"
printf '%s\0' bun "${repo_root_w}/scripts/telegram/poller.ts" > "$bh_proc_root/9002/cmdline"
rm -f "$bh_posix_log" "$bh_posix_state/no-unit"; echo 9001 > "$bh_posix_state/mainpid"; echo active > "$bh_posix_state/activestate"
outBHlinuxQ=$(BH_PGREP_N=0 run_bh_posix)
if bh_posix_log_has "show telegram-bridge.service"; then
  echo "$outBHlinuxQ" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): an absolute-path child matching the anchor must still be counted with no cwd read (got: $outBHlinuxQ)"
  echo "$outBHlinuxQ" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): absolute-path match detail should name the count 1 (got: $outBHlinuxQ)"
  echo "ok: bridge-health (Linux) — an absolute-path child matching the anchor is counted without any cwd read (control)"
else
  echo "SKIP: bridge-health (Linux) control (c) HIMMEL-2936: no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── control (d) a bare-token candidate whose
# cwd resolves to a NESTED worktree checkout under this checkout's own root
# (<checkoutRoot>/.claude/worktrees/<other>/...) must NOT be counted as this
# checkout's own -- a plain prefix match would otherwise re-admit exactly the
# cross-checkout false duplicate this fix exists to close, one level deeper ──
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
ln -sf "${repo_root}/.claude/worktrees/feat-some-other-checkout" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxR=$(BH_PGREP_N=1 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxR" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (Linux): a bare-token sweep match whose cwd is a NESTED worktree checkout must not be counted as this checkout's (got: $outBHlinuxR)"
  echo "$outBHlinuxR" | jq -e '.detail | contains("0 poller")' >/dev/null \
    || fail "bridge-health (Linux): nested-worktree exclusion should read count 0 (got: $outBHlinuxR)"
  echo "$outBHlinuxR" | jq -e '.detail | contains("9201")' >/dev/null \
    || fail "bridge-health (Linux): detail should name the excluded nested-worktree pid 9201 (got: $outBHlinuxR)"
  echo "ok: bridge-health (Linux) — sweep bare-token match whose cwd is a nested worktree checkout is excluded, count 0, detail names 9201"
else
  echo "SKIP: bridge-health (Linux) control (d) HIMMEL-2936: no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── control (e) a bare-token candidate whose
# cwd matches this checkout's root ONLY case-insensitively must NOT be counted
# -- POSIX paths are case-sensitive, so lowercasing the comparison (as the
# pathed-token branch's anchor helper does, for Windows' benefit) would fold
# a same-named-different-case DIFFERENT directory into this checkout ────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
ln -sf "${repo_root^^}" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxS=$(BH_PGREP_N=1 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxS" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (Linux): a bare-token sweep match whose cwd differs from this checkout's root only by case must not be counted (got: $outBHlinuxS)"
  echo "$outBHlinuxS" | jq -e '.detail | contains("0 poller")' >/dev/null \
    || fail "bridge-health (Linux): case-mismatch exclusion should read count 0 (got: $outBHlinuxS)"
  echo "$outBHlinuxS" | jq -e '.detail | contains("9201")' >/dev/null \
    || fail "bridge-health (Linux): detail should name the excluded case-mismatched pid 9201 (got: $outBHlinuxS)"
  echo "ok: bridge-health (Linux) — sweep bare-token match whose cwd differs only by case is excluded, count 0, detail names 9201"
else
  echo "SKIP: bridge-health (Linux) control (e) HIMMEL-2936: no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── control (f) the checkout is reached through a SYMLINK --
# ctx.repoRoot is the symlink path, a bare-token candidate's cwd readlink is
# the REAL (physical) path the symlink points at (exactly what the kernel
# hands back, since cwd readlinks are always already-canonical) -- must still
# be counted as this checkout's own poller ──────────────────────────────────
sym_real_root="$work/sym-real-root"; rm -rf "$sym_real_root"; mkdir -p "$sym_real_root"
sym_link_root="$work/sym-link-root"; rm -f "$sym_link_root"; ln -sf "$sym_real_root" "$sym_link_root"
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
ln -sf "$sym_real_root" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxT=$(BH_PGREP_N=1 run_bh_posix "$sym_link_root")
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxT" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): a bare-token sweep match must be counted when the checkout root is a symlink and the cwd readlink is the real path it resolves to (got: $outBHlinuxT)"
  echo "$outBHlinuxT" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): symlinked-checkout-root match should read count 1 (got: $outBHlinuxT)"
  echo "ok: bridge-health (Linux) — bare-token sweep match is counted when the checkout root is a symlink and cwd is its real target"
else
  echo "SKIP: bridge-health (Linux) control (f) HIMMEL-2947: no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── control (g) the mirror of (f) -- ctx.repoRoot is the REAL
# (physical) path, a bare-token candidate's cwd readlink is the SYMLINK path
# pointing at it -- must also be counted ────────────────────────────────────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
ln -sf "$sym_link_root" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxU=$(BH_PGREP_N=1 run_bh_posix "$sym_real_root")
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxU" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (Linux): a bare-token sweep match must be counted when the cwd readlink is a symlink resolving to the checkout's real root (got: $outBHlinuxU)"
  echo "$outBHlinuxU" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (Linux): symlinked-cwd match should read count 1 (got: $outBHlinuxU)"
  echo "ok: bridge-health (Linux) — bare-token sweep match is counted when cwd is a symlink resolving to the checkout's real root"
else
  echo "SKIP: bridge-health (Linux) control (g) HIMMEL-2947: no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── control (h) a bare-token candidate whose cwd readlink target
# does not exist on disk (racily-removed directory) must not throw -- falls
# back to the uncanonicalized comparison and stays excluded, fail-safe ──────
rm -rf "$bh_proc_root"; mkdir -p "$bh_proc_root/9201"
printf '%s\0' bun poller.ts > "$bh_proc_root/9201/cmdline"
ln -sf "$work/himmel-2947-does-not-exist" "$bh_proc_root/9201/cwd"
rm -f "$bh_posix_log"; : > "$bh_posix_state/no-unit"
outBHlinuxV=$(BH_PGREP_N=1 run_bh_posix)
if bh_posix_log_has "pgrep -f"; then
  echo "$outBHlinuxV" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (Linux): a bare-token sweep match whose cwd target does not exist must not be counted and must not throw (got: $outBHlinuxV)"
  echo "$outBHlinuxV" | jq -e '.detail | contains("0 poller")' >/dev/null \
    || fail "bridge-health (Linux): nonexistent-cwd-target exclusion should read count 0 (got: $outBHlinuxV)"
  echo "$outBHlinuxV" | jq -e '.detail | contains("9201")' >/dev/null \
    || fail "bridge-health (Linux): detail should name the excluded pid 9201 (got: $outBHlinuxV)"
  echo "ok: bridge-health (Linux) — sweep bare-token match whose cwd target does not exist is excluded fail-safe without throwing, count 0, detail names 9201"
else
  echo "SKIP: bridge-health (Linux) control (h) HIMMEL-2947: no evidence in the stub log that pgrep actually spawned on this host"
fi
rm -f "$bh_posix_state/no-unit"

# ── bridge-health poller-count, darwin, no /proc ────────────
# On darwin there is no systemd and no /proc at all, so probeBridgePollerCountPosix
# falls straight to the pgrep -f fallback (no systemctl stub on this PATH ->
# which('systemctl') finds nothing). posixDirectChildPids/posixCmdline already
# fall back to pgrep/ps when fs.existsSync(procRoot) is false; a bare-token
# sweep match's cwd verification (posixCandidateIsThisCheckout)
# does not -- it unconditionally readlinkSync's procRoot/<pid>/cwd,
# which always ENOENTs when procRoot doesn't exist, silently excluding every
# genuine darwin poller. The fix adds an `lsof -a -p <pid> -d cwd -Fn` fallback,
# mirroring the pgrep/ps shape.
bh_darwin_stub="$work/bh-darwin-stub"
build_hermetic_bin "$bh_darwin_stub" cat
cat > "$bh_darwin_stub/bun" <<'STUB'
#!/usr/bin/env bash
echo "ok:testbot"
STUB
chmod +x "$bh_darwin_stub/bun"

cat > "$bh_darwin_stub/pgrep" <<'STUB'
#!/usr/bin/env bash
: "${BH_STUB_LOG:?}"
echo "pgrep $*" >> "$BH_STUB_LOG"
n="${BH_PGREP_N:-0}"
if [ "$n" -le 0 ]; then exit 1; fi
# Like a real pgrep -f, match the pattern against the cmdline the ps stub
# reports: supervisor.ts spawns `bun poller.ts` with no path in its argv.
if [ "$1" = -f ] && ! [[ "bun poller.ts" =~ $2 ]]; then exit 1; fi
i=1
while [ "$i" -le "$n" ]; do echo "$((9200 + i))"; i=$((i + 1)); done
exit 0
STUB
chmod +x "$bh_darwin_stub/pgrep"

cat > "$bh_darwin_stub/ps" <<'STUB'
#!/usr/bin/env bash
: "${BH_STUB_LOG:?}"
echo "ps $*" >> "$BH_STUB_LOG"
echo "bun poller.ts"
exit 0
STUB
chmod +x "$bh_darwin_stub/ps"

cat > "$bh_darwin_stub/lsof" <<'STUB'
#!/usr/bin/env bash
: "${BH_STUB_LOG:?}"
echo "lsof $*" >> "$BH_STUB_LOG"
case "${BH_LSOF_MODE:-ok}" in
  ok) echo "n${BH_LSOF_CWD:?}"; exit 0 ;;
  fail) exit 1 ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$bh_darwin_stub/lsof"

# case (iii): a PATH with no lsof at all -- mirrors bh_posix_stub_nopgrep.
bh_darwin_stub_nolsof="$work/bh-darwin-stub-nolsof"
build_hermetic_bin "$bh_darwin_stub_nolsof" cat
cp "$bh_darwin_stub/bun" "$bh_darwin_stub_nolsof/bun"
cp "$bh_darwin_stub/pgrep" "$bh_darwin_stub_nolsof/pgrep"
cp "$bh_darwin_stub/ps" "$bh_darwin_stub_nolsof/ps"

bh_darwin_log="$work/bh-darwin-stub.log"
bh_darwin_log_has() { [ -f "$bh_darwin_log" ] && grep -qF "$1" "$bh_darwin_log"; }
# Deliberately never created -- darwin genuinely has no /proc.
bh_darwin_proc_root="$work/bh-darwin-proc-root-nonexistent"

run_bh_darwin() {
  local stubDir="${1:-$bh_darwin_stub}"
  local pathVal
  pathVal="$stubDir:$(scrub_path "$PATH" systemctl pgrep ps lsof)"
  PATH="$pathVal" BH_STUB_LOG="$(winpath "$bh_darwin_log")" \
    BH_PGREP_N="${BH_PGREP_N:-0}" BH_LSOF_MODE="${BH_LSOF_MODE:-ok}" BH_LSOF_CWD="${BH_LSOF_CWD:-$repo_root}" \
    "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'bridge-health');
const ctx = { repoRoot: '$(winpath "$repo_root_w")', targetPath: '$(winpath "$bh_dir")', scope: 'project', platform: 'darwin', procRoot: '$(winpath "$bh_darwin_proc_root")', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

# ── case (i) bare-token candidate's cwd (read via lsof, since
# procRoot doesn't exist) resolves inside this checkout -> counted. RED on
# unmodified HEAD: posixCandidateIsThisCheckout unconditionally readlinkSync's
# procRoot/<pid>/cwd with no fallback, which always ENOENTs here ────────────
rm -f "$bh_darwin_log"
outBHdarwinI=$(BH_PGREP_N=1 BH_LSOF_MODE=ok BH_LSOF_CWD="$repo_root" run_bh_darwin)
if bh_darwin_log_has "pgrep -f"; then
  echo "$outBHdarwinI" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-health (darwin): a bare-token candidate whose lsof-reported cwd is inside this checkout must be counted (got: $outBHdarwinI)"
  echo "$outBHdarwinI" | jq -e '.detail | contains("1 poller")' >/dev/null \
    || fail "bridge-health (darwin): in-checkout cwd match should read count 1 (got: $outBHdarwinI)"
  bh_darwin_log_has "lsof -a -p 9201 -d cwd -Fn" \
    || fail "bridge-health (darwin): the cwd fallback should invoke lsof -a -p <pid> -d cwd -Fn (log: $(cat "$bh_darwin_log" 2>/dev/null))"
  echo "ok: bridge-health (darwin) — no /proc: bare-token sweep match with an in-checkout cwd via the lsof fallback is counted, count 1"
else
  echo "SKIP: bridge-health (darwin) case (i) HIMMEL-2945: no evidence in the stub log that pgrep actually spawned on this host"
fi

# ── case (ii) bare-token candidate's lsof-reported cwd resolves
# to a DIFFERENT checkout -> excluded, detail names the pid ────────────────
rm -f "$bh_darwin_log"
outBHdarwinII=$(BH_PGREP_N=1 BH_LSOF_MODE=ok BH_LSOF_CWD="$other_checkout_posix" run_bh_darwin)
if bh_darwin_log_has "pgrep -f"; then
  echo "$outBHdarwinII" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (darwin): a bare-token candidate whose lsof-reported cwd is a DIFFERENT checkout must not be counted (got: $outBHdarwinII)"
  echo "$outBHdarwinII" | jq -e '.detail | contains("0 poller")' >/dev/null \
    || fail "bridge-health (darwin): foreign-cwd exclusion should read count 0 (got: $outBHdarwinII)"
  echo "$outBHdarwinII" | jq -e '.detail | contains("9201")' >/dev/null \
    || fail "bridge-health (darwin): detail should name the excluded pid 9201 (got: $outBHdarwinII)"
  echo "ok: bridge-health (darwin) — no /proc: bare-token sweep match with a foreign cwd via the lsof fallback is excluded, count 0, detail names 9201"
else
  echo "SKIP: bridge-health (darwin) case (ii) HIMMEL-2945: no evidence in the stub log that pgrep actually spawned on this host"
fi

# ── case (iii) lsof itself is absent from PATH -> excluded
# fail-safe, detail names lsof, never throws ────────────────────────────────
rm -f "$bh_darwin_log"
outBHdarwinIII=$(BH_PGREP_N=1 run_bh_darwin "$bh_darwin_stub_nolsof")
if bh_darwin_log_has "pgrep -f"; then
  echo "$outBHdarwinIII" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (darwin): with lsof absent from PATH, a bare-token candidate must be excluded fail-safe, never counted or thrown (got: $outBHdarwinIII)"
  echo "$outBHdarwinIII" | jq -e '.detail | contains("lsof")' >/dev/null \
    || fail "bridge-health (darwin): the excluded detail should name lsof as the reason the cwd could not be verified (got: $outBHdarwinIII)"
  echo "ok: bridge-health (darwin) — no /proc, no lsof on PATH: bare-token candidate excluded fail-safe naming lsof, never throws"
else
  echo "SKIP: bridge-health (darwin) case (iii) HIMMEL-2945: no evidence in the stub log that pgrep actually spawned on this host"
fi

# ── case (iv) lsof is on PATH but exits nonzero (e.g. pid gone)
# -> excluded fail-safe, never throws ───────────────────────────────────────
rm -f "$bh_darwin_log"
outBHdarwinIV=$(BH_PGREP_N=1 BH_LSOF_MODE=fail run_bh_darwin)
if bh_darwin_log_has "pgrep -f"; then
  echo "$outBHdarwinIV" | jq -e '.actual == "absent"' >/dev/null \
    || fail "bridge-health (darwin): a failed lsof cwd query must exclude the candidate fail-safe, never throw or count it (got: $outBHdarwinIV)"
  echo "$outBHdarwinIV" | jq -e '.detail | contains("9201")' >/dev/null \
    || fail "bridge-health (darwin): failed-lsof exclusion detail should still name the excluded pid 9201 (got: $outBHdarwinIV)"
  echo "ok: bridge-health (darwin) — no /proc, lsof exits nonzero: bare-token candidate excluded fail-safe without throwing"
else
  echo "SKIP: bridge-health (darwin) case (iv) HIMMEL-2945: no evidence in the stub log that pgrep actually spawned on this host"
fi

# ── bridge-persistence, status item S6 ───────────
# Contract (spec §3.5): logon task (win) / systemd unit + linger (linux)
# present when bridge.enabled; warn when enabled but persistence is absent.
# bridge.enabled:false is a clean opt-out (cleanAbsence:true), never red.
# Windows registration is verified by QUERYING THE SCHEDULER (stub schtasks
# on PATH), never inferred from a file on disk, the exact S1 false-green
# class this item exists to close. macOS checks its LaunchAgent; any other
# platform reads a LOUD degraded naming the gap, never a silent pass.
bp_cfg_enabled="$work/bp-config-enabled.json"
cat > "$bp_cfg_enabled" <<'JSON'
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":true,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON
bp_cfg_disabled="$work/bp-config-disabled.json"
cat > "$bp_cfg_disabled" <<'JSON'
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":false,"envPath":"~/x/.env","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON
bp_cfg_malformed="$work/bp-config-malformed.json"
printf '{not valid json' > "$bp_cfg_malformed"

run_bp() {
  # run_bp <configPath> <jsScript>
  local cfgPath="$1"; shift
  HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cfgPath")" "$node_bin" -e "$1"
}

bp_item_js='const { runProbe } = require("'"$probes_lib_w"'");
const manifest = JSON.parse(require("fs").readFileSync("'"$manifest_w"'", "utf8"));
const item = manifest.items.find((i) => i.id === "bridge-persistence");'

# ── case 1: bridge.enabled:false -> clean absence, opt-in, never red ───────
outBP1=$(run_bp "$bp_cfg_disabled" "
$bp_item_js
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBP1" | jq -e '.actual == "absent" and .cleanAbsence == true' >/dev/null \
  || fail "bridge-persistence: bridge.enabled=false should read absent, cleanAbsence:true (got: $outBP1)"
echo "$outBP1" | jq -e '.detail | test("bridge.enabled"; "i")' >/dev/null \
  || fail "bridge-persistence: cleanAbsence detail should name bridge.enabled (got: $outBP1)"
echo "ok: bridge-persistence — bridge.enabled=false reads absent, cleanAbsence:true, never red"

# ── Linux branch: unit + linger, via stubbed systemctl/loginctl on PATH ────
# bridge-persistence.js calls spawnSync('systemctl'|'loginctl', ...) DIRECTLY
# (never through bash -c, its own module header: "every real command is run
# via spawnSync on the actual binary... never a spawned bash"). Sibling suite
# scripts/himmelctl/test/test-bridge-persistence.sh (Task 9) already
# documents this repo's Windows Git Bash dev host's exact limitation: Node
# refuses to spawnSync() a .bat/.cmd without shell:true (CVE-2024-27980), and
# an extensionless shebang script isn't CreateProcess-able at all, so the
# stub satisfies which()'s PATH-presence check (haveSystemctl()/
# haveLoginctl() read true) but the actual spawn ENOENTs, same shape as
# "genuinely absent". Same technique adopted here: the stub LOGS every
# invocation it actually receives; each spawn-dependent assertion below
# checks that log first and SKIPs (never fakes a pass) when the log shows the
# spawn never ran. On a real Linux/macOS host every assertion runs for real,
# no SKIP. The unit-ABSENT case (case 4 below) needs no such gate: fileExists
# is a pure fs.existsSync with no spawn dependency for its verdict, so it
# asserts unconditionally on every host.
bp_stub="$work/bp-stub"; mkdir -p "$bp_stub"
bp_stub_log="$work/bp-stub.log"
bp_stub_state="$work/bp-stub-state"; mkdir -p "$bp_stub_state"
bp_linux_unit_dir="$work/bp-linux-unit-dir"; mkdir -p "$bp_linux_unit_dir"

# On a real Linux host (retask stage1-build-6d2e, WSL) systemctl/loginctl
# live in /usr/bin ALONGSIDE bash itself (confirmed on this repo's WSL host).
# scrub_path drops a PATH dir WHOLESALE when it carries a scrubbed tool
# (a documented hazard): scrubbing systemctl/loginctl
# would therefore also drop bash, and the stub scripts' own
# `#!/usr/bin/env bash` shebang would then fail to resolve `bash` in the
# child's own PATH. link_hermetic_tool (hermetic-path.sh's documented
# convention: "link bash + whatever tools ... into a stub dir BEFORE calling
# scrub_path") keeps bash resolvable in $bp_stub regardless of what gets
# scrubbed. A no-op on Windows, where systemctl/loginctl are never on PATH at
# all: scrub_path drops nothing there and this stub is never actually
# spawned successfully anyway (see the file-header SKIP note above).
link_hermetic_tool bash "$bp_stub"

cat > "$bp_stub/systemctl" <<'STUB'
#!/usr/bin/env bash
: "${BP_STUB_LOG:?}"
echo "systemctl $*" >> "$BP_STUB_LOG"
case "$*" in
  "--user is-enabled telegram-bridge.service")
    if [ -f "${BP_STUB_STATE:?}/enabled" ]; then echo enabled; exit 0
    elif [ -f "${BP_STUB_STATE:?}/enabled-unknown" ]; then echo unknown; exit 3
    else echo disabled; exit 1; fi
    ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$bp_stub/systemctl"

cat > "$bp_stub/loginctl" <<'STUB'
#!/usr/bin/env bash
: "${BP_STUB_LOG:?}"
echo "loginctl $*" >> "$BP_STUB_LOG"
case "$*" in
  *"--property=Linger")
    if [ -f "${BP_STUB_STATE:?}/linger-yes" ]; then echo "Linger=yes"; exit 0
    elif [ -f "${BP_STUB_STATE:?}/linger-no" ]; then echo "Linger=no"; exit 0
    else exit 3; fi
    ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$bp_stub/loginctl"

bp_stub_log_has() { [ -f "$bp_stub_log" ] && grep -qF "$1" "$bp_stub_log"; }

run_bp_linux() {
  local unitDir="$1" cfgPath="$2"
  local pathVal
  pathVal="$bp_stub:$(scrub_path "$PATH" systemctl loginctl)"
  HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$(winpath "$unitDir")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cfgPath")" \
    PATH="$pathVal" BP_STUB_LOG="$(winpath "$bp_stub_log")" BP_STUB_STATE="$(winpath "$bp_stub_state")" "$node_bin" -e "
$bp_item_js
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', platform: 'linux', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

# ── case 2: Linux, unit installed + linger on -> present ───────────────────
: > "$bp_linux_unit_dir/telegram-bridge.service"
rm -f "$bp_stub_log"; : > "$bp_stub_state/enabled"; rm -f "$bp_stub_state/linger-no"; : > "$bp_stub_state/linger-yes"
outBP2=$(run_bp_linux "$bp_linux_unit_dir" "$bp_cfg_enabled")
if bp_stub_log_has "is-enabled" && bp_stub_log_has "property=Linger"; then
  echo "$outBP2" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-persistence: Linux unit installed+enabled, linger on should read present (got: $outBP2)"
  echo "ok: bridge-persistence — Linux: unit installed+enabled, linger on reads present"
else
  echo "SKIP: bridge-persistence — Linux unit+linger present case: no evidence in the stub log that systemctl/loginctl actually spawned on this host (see file header, CVE-2024-27980 / no-shebang-exec-on-Windows)"
fi

# ── case 3: Linux, unit installed + linger OFF -> warn, naming linger ──────
rm -f "$bp_stub_log"; : > "$bp_stub_state/enabled"; rm -f "$bp_stub_state/linger-yes"; : > "$bp_stub_state/linger-no"
outBP3=$(run_bp_linux "$bp_linux_unit_dir" "$bp_cfg_enabled")
if bp_stub_log_has "is-enabled" && bp_stub_log_has "property=Linger"; then
  echo "$outBP3" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-persistence: Linux unit installed, linger OFF should read degraded (warn) (got: $outBP3)"
  echo "$outBP3" | jq -e '.detail | test("linger"; "i")' >/dev/null \
    || fail "bridge-persistence: linger-off detail should name linger specifically, not a generic absence (got: $outBP3)"
  echo "ok: bridge-persistence — Linux: unit installed, linger OFF reads degraded, naming linger specifically"
else
  echo "SKIP: bridge-persistence — Linux linger-OFF case: no evidence in the stub log that systemctl/loginctl actually spawned on this host (see file header, CVE-2024-27980 / no-shebang-exec-on-Windows)"
fi

# ── case 4: Linux, unit ABSENT -> warn, naming the unit. No SKIP gate here:
# fileExists is a pure fs.existsSync with no spawn dependency for the verdict
# (probeBridgePersistence short-circuits on !fileExists before ever calling
# lingerEnabled), so this is deterministic and testable on every host. ─────
bp_linux_no_unit_dir="$work/bp-linux-no-unit-dir"; mkdir -p "$bp_linux_no_unit_dir"
rm -f "$bp_stub_log"; rm -f "$bp_stub_state/enabled"; : > "$bp_stub_state/linger-yes"
outBP4=$(run_bp_linux "$bp_linux_no_unit_dir" "$bp_cfg_enabled")
echo "$outBP4" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "bridge-persistence: Linux unit ABSENT should read degraded (warn) (got: $outBP4)"
echo "$outBP4" | jq -e '.detail | test("telegram-bridge.service"; "i")' >/dev/null \
  || fail "bridge-persistence: unit-absent detail should name the unit (got: $outBP4)"
echo "ok: bridge-persistence — Linux: unit not installed reads degraded, naming the unit (deterministic, no spawn dependency)"

# ── case 4b: the unit FILE exists, but
# `systemctl --user is-enabled` reports it disabled/masked (rc!=0), the
# SAME existence-is-not-enablement distinction as the Windows fix above.
# bridge-persistence.js's systemdUnitInstalled() already derives `enabled`
# from is-enabled's own exit code (never from file presence alone), so this
# closes a TEST gap, not a code gap, confirming that behavior end-to-end
# through this probe rather than just asserting it in prose. Same SKIP gate
# as cases 2/3: genuinely exercised only where the spawn can actually run
# (never on this repo's Windows dev host: see the file-header note above).
: > "$bp_linux_unit_dir/telegram-bridge.service"
rm -f "$bp_stub_log"; rm -f "$bp_stub_state/enabled"; : > "$bp_stub_state/linger-yes"
outBP4b=$(run_bp_linux "$bp_linux_unit_dir" "$bp_cfg_enabled")
if bp_stub_log_has "is-enabled"; then
  echo "$outBP4b" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-persistence: Linux unit file present but is-enabled reports disabled must read degraded, never present (got: $outBP4b)"
  echo "$outBP4b" | jq -e '.detail | test("not enabled"; "i")' >/dev/null \
    || fail "bridge-persistence: disabled-unit detail should distinguish 'installed but not enabled' from 'not installed' (got: $outBP4b)"
  echo "ok: bridge-persistence — Linux: unit file present but systemctl is-enabled reports disabled reads degraded, never present"
else
  echo "SKIP: bridge-persistence — Linux unit-disabled case: no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case 4c: unit file
# exists but `systemctl --user is-enabled` exits with an UNRECOGNIZED code
# (neither 0 nor 1). systemdUnitInstalled()'s `enabled` is a genuine
# tri-state (true/false/null) and this is the null/UNDETERMINED case, not a
# confirmed "not enabled". The pre-fix `enabled !== true` check folded this
# into the same "installed but not enabled" wording as case 4b's confirmed-
# disabled unit: telling an operator to `systemctl enable` a unit whose
# enablement was never actually established. The detail here must NOT claim
# "not enabled" and MUST name the undetermined condition, while the verdict
# stays degraded either way. Same SKIP gate as 4b (spawn-dependent).
: > "$bp_linux_unit_dir/telegram-bridge.service"
rm -f "$bp_stub_log"; rm -f "$bp_stub_state/enabled"; : > "$bp_stub_state/enabled-unknown"; : > "$bp_stub_state/linger-yes"
outBP4c=$(run_bp_linux "$bp_linux_unit_dir" "$bp_cfg_enabled")
rm -f "$bp_stub_state/enabled-unknown"
if bp_stub_log_has "is-enabled"; then
  echo "$outBP4c" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-persistence: Linux unit file present, is-enabled UNDETERMINED must still read degraded (got: $outBP4c)"
  echo "$outBP4c" | jq -e '.detail | test("not enabled"; "i") | not' >/dev/null \
    || fail "bridge-persistence: undetermined-enablement detail must NOT claim 'not enabled' — that was never established (got: $outBP4c)"
  echo "$outBP4c" | jq -e '.detail | test("could not be determined"; "i")' >/dev/null \
    || fail "bridge-persistence: undetermined-enablement detail should name the undetermined condition (got: $outBP4c)"
  echo "ok: bridge-persistence — Linux: unit file present but is-enabled UNDETERMINED reads degraded without claiming 'not enabled'"
else
  echo "SKIP: bridge-persistence — Linux unit-enablement-undetermined case: no evidence in the stub log that systemctl actually spawned on this host"
fi

# ── case 4d (same sweep, retask stage1-build-6d2e): unit installed+enabled,
# but `loginctl show-user --property=Linger` fails (neither yes nor no). The
# stub's existing else-branch (exit 3) already models this; lingerEnabled()
# treats any non-zero rc as null/UNDETERMINED, same tri-state shape as
# unitInfo.enabled above, and the pre-fix `linger !== true` check folded it
# into the same "linger is NOT enabled" wording as a confirmed-off linger.
# Detail here must NOT claim linger is confirmed off and MUST name the
# undetermined condition; verdict stays degraded either way.
: > "$bp_linux_unit_dir/telegram-bridge.service"
rm -f "$bp_stub_log"; : > "$bp_stub_state/enabled"; rm -f "$bp_stub_state/linger-yes" "$bp_stub_state/linger-no"
outBP4d=$(run_bp_linux "$bp_linux_unit_dir" "$bp_cfg_enabled")
if bp_stub_log_has "is-enabled" && bp_stub_log_has "property=Linger"; then
  echo "$outBP4d" | jq -e '.actual == "degraded"' >/dev/null \
    || fail "bridge-persistence: Linux unit installed+enabled, linger query UNDETERMINED must still read degraded (got: $outBP4d)"
  echo "$outBP4d" | jq -e '.detail | test("linger is NOT enabled"; "i") | not' >/dev/null \
    || fail "bridge-persistence: undetermined-linger detail must NOT claim linger is confirmed NOT enabled — that was never established (got: $outBP4d)"
  echo "$outBP4d" | jq -e '.detail | test("could not be determined"; "i")' >/dev/null \
    || fail "bridge-persistence: undetermined-linger detail should name the undetermined condition (got: $outBP4d)"
  echo "ok: bridge-persistence — Linux: unit installed+enabled, linger query UNDETERMINED reads degraded without claiming linger is confirmed off"
else
  echo "SKIP: bridge-persistence — Linux linger-undetermined case: no evidence in the stub log that systemctl/loginctl actually spawned on this host"
fi

# ── case 4e (final round): the SPAWN side
# of the class cases 4c/4d already proved for the config-path READ side:
# bridgePersistence.systemdUnitInstalled()/lingerEnabled() take no
# parameters and resolve+spawn systemctl/loginctl purely off the ambient
# process.env (which()'s PATH lookup, spawnSync's inherited env). A single
# node -e invocation drives it: the REAL subprocess PATH has systemctl AND
# loginctl scrubbed entirely (so a bug that ignores ctx.env would find
# nothing and read degraded/undetermined), while a MINIMAL ctx.env (no
# process.env spread) carries its OWN PATH pointing at a stub dir where
# systemctl/loginctl report the unit installed+enabled and linger on. Only a
# genuine ctx.env-scoped resolve+spawn can make this read present, same
# SKIP gate as every other Linux bridge-persistence spawn case (this stub
# never actually spawns on this repo's Windows dev host).
bp_ctxenv_stub="$work/bp-ctxenv-stub"; mkdir -p "$bp_ctxenv_stub"
link_hermetic_tool bash "$bp_ctxenv_stub"
cat > "$bp_ctxenv_stub/systemctl" <<'STUB'
#!/usr/bin/env bash
: "${BP_STUB_LOG:?}"
echo "systemctl $*" >> "$BP_STUB_LOG"
case "$*" in
  "--user is-enabled telegram-bridge.service") echo enabled; exit 0 ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$bp_ctxenv_stub/systemctl"
cat > "$bp_ctxenv_stub/loginctl" <<'STUB'
#!/usr/bin/env bash
: "${BP_STUB_LOG:?}"
echo "loginctl $*" >> "$BP_STUB_LOG"
case "$*" in
  *"--property=Linger") echo "Linger=yes"; exit 0 ;;
  *) exit 0 ;;
esac
STUB
chmod +x "$bp_ctxenv_stub/loginctl"
bp_ctxenv_unit_dir="$work/bp-ctxenv-unit-dir"; mkdir -p "$bp_ctxenv_unit_dir"
: > "$bp_ctxenv_unit_dir/telegram-bridge.service"
bp_ctxenv_log="$work/bp-ctxenv-stub.log"; rm -f "$bp_ctxenv_log"
outBPctxEnvSpawn=$(HIMMELCTL_SYSTEMD_USER_UNIT_DIR="$(winpath "$bp_ctxenv_unit_dir")" \
  PATH="$(scrub_path "$PATH" systemctl loginctl)" "$node_bin" -e "
$bp_item_js
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', platform: 'linux',
  env: {
    PATH: '$(winpath "$bp_ctxenv_stub")',
    USER: 'ctxenv-user',
    HOME: '$(winpath "$work")',
    HIMMEL_LUNA_CONFIG_PATH: '$(winpath "$bp_cfg_enabled")',
    BP_STUB_LOG: '$(winpath "$bp_ctxenv_log")',
  } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
if [ -s "$bp_ctxenv_log" ]; then
  echo "$outBPctxEnvSpawn" | jq -e '.actual == "present"' >/dev/null \
    || fail "bridge-persistence: ctx.env PATH must drive the systemctl/loginctl resolve+spawn, not the ambient process.env (got: $outBPctxEnvSpawn)"
  echo "ok: bridge-persistence — Linux: ctx.env (not ambient process.env) drives the systemctl/loginctl resolve+spawn (retask stage1-build-6d2e)"
else
  echo "SKIP: bridge-persistence — ctx.env spawn-routing case: no evidence in the stub log that systemctl/loginctl actually spawned on this host"
fi

# ── case 8: unsupported platform (freebsd) -> loud degraded, never a silent pass ──
# (darwin has its own LaunchAgent check, covered by scripts/himmelctl/test/bridge-persistence.test.js)
outBP8=$(run_bp "$bp_cfg_enabled" "
$bp_item_js
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', platform: 'freebsd', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBP8" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "bridge-persistence: an unsupported platform (freebsd) should read a LOUD degraded, never a silent pass (got: $outBP8)"
echo "$outBP8" | jq -e '.detail | test("not implemented on .freebsd.") and test("UNVERIFIED")' >/dev/null \
  || fail "bridge-persistence: the unsupported-platform detail should say persistence is not implemented there and unverified (got: $outBP8)"
echo "ok: bridge-persistence — an unsupported platform (freebsd) reads a LOUD degraded naming the gap, never a silent pass"

# ── case: malformed config must not crash the probe (Part B #12, shared) ───
outBPmalformed=$(run_bp "$bp_cfg_malformed" "
$bp_item_js
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBPmalformed" | jq -e '.actual == "degraded" and (.detail | test("luna config"; "i"))' >/dev/null \
  || fail "bridge-persistence: a malformed config.json must not crash the probe — degrades naming the config read failure (got: $outBPmalformed)"
echo "ok: bridge-persistence — a malformed config.json degrades cleanly, never crashes the probe"

# ── Part B (the inert-config wiring closes): bridge.envPath / bridge.whisper.{cli,model} ──
# These config fields used to be read by
# NOTHING (probeTelegramAccess/probeTelegramGetMe only ever consulted the
# manifest's hardcoded envFile; probeWhisperReady only ever consulted
# WHISPER_*/hardcoded defaults). Precedence pinned here: explicit process-env
# override (TELEGRAM_ENV / WHISPER_CLI/WHISPER_MODEL) wins, else the
# adopter's configured value, else the hardcoded default.
pb_home="$work/pb-home"; mkdir -p "$pb_home/.claude/channels/telegram"
pb_configured_env_dir="$work/pb-configured-env"; mkdir -p "$pb_configured_env_dir"
cat > "$pb_configured_env_dir/bridge.env" <<'ENV'
TELEGRAM_BOT_TOKEN=configured-path-token-marker
ENV
cat > "$pb_home/.claude/channels/telegram/access.json" <<'JSON'
{"allowFrom": ["1"]}
JSON
# NOTE: the manifest default envFile ('.claude/channels/telegram/.env' under
# $pb_home) is deliberately left EMPTY/absent: only the CONFIGURED path
# carries a token, so a pass here proves resolution actually followed the
# configured value, not a coincidental fallback.
pb_cfg_envpath="$work/pb-config-envpath.json"
cat > "$pb_cfg_envpath" <<JSON
{"version":1,"luna":{"vaultPath":"/x","cadence":{"enabled":false,"schedules":{"fetchHealth":{"time":"01:30"},"harvest":{"time":"02:00"},"synthesize":{"time":"03:00"},"health":{"time":"04:00","day":"SUN"}},"models":{"harvest":"sonnet","synthesize":"sonnet","health":"haiku"}},"phi":{"declared":false}},"bridge":{"enabled":true,"envPath":"$(winpath "$pb_configured_env_dir/bridge.env")","whisper":{"cli":null,"model":"ggml-small.bin"}}}
JSON

# ── case 9: configured bridge.envPath, no TELEGRAM_ENV override -> resolves there ──
outPB9=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$pb_cfg_envpath")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$pb_home")', TELEGRAM_ENV: undefined }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPB9" | jq -e '.actual == "present"' >/dev/null \
  || fail "Part B case 9: bridge.envPath configured (no TELEGRAM_ENV) should resolve the token from the configured path (got: $outPB9)"
echo "ok: Part B case 9 — bridge.envPath configured, no TELEGRAM_ENV override, resolves from the configured path"

# ── case 10: TELEGRAM_ENV override present AND a different configured value -> env wins ──
pb_override_env_dir="$work/pb-override-env"; mkdir -p "$pb_override_env_dir"
cat > "$pb_override_env_dir/override.env" <<'ENV'
TELEGRAM_BOT_TOKEN=env-override-token-marker
ENV
outPB10=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$pb_cfg_envpath")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$pb_home")', TELEGRAM_ENV: '$(winpath "$pb_override_env_dir/override.env")' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPB10" | jq -e '.actual == "present"' >/dev/null \
  || fail "Part B case 10: TELEGRAM_ENV override should win over a different configured envPath (got: $outPB10)"
echo "$outPB10" | jq -e '.detail | contains("configured-path-token-marker")' >/dev/null \
  && fail "Part B case 10: the configured-path env file must NOT have been read once TELEGRAM_ENV overrides it (got: $outPB10)"
echo "ok: Part B case 10 — TELEGRAM_ENV process-env override wins over a different configured bridge.envPath"

# ── case 10b: TELEGRAM_ENV set
# to a ~/-prefixed path must expand against HOME before resolving: the
# configured-envPath branch already expanded `~`, the override branch used
# to return the raw value verbatim, so the HIGHEST-priority input was the
# one most likely to fail for an adopter who set it the natural way. ──────
pb_tilde_env_dir="$pb_home/tilde-env-dir"; mkdir -p "$pb_tilde_env_dir"
cat > "$pb_tilde_env_dir/tilde.env" <<'ENV'
TELEGRAM_BOT_TOKEN=tilde-slash-override-token-marker
ENV
outPB10b=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$pb_cfg_envpath")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'telegram-bridge');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { HOME: '$(winpath "$pb_home")', TELEGRAM_ENV: '~/tilde-env-dir/tilde.env' }) };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPB10b" | jq -e '.actual == "present"' >/dev/null \
  || fail "Part B case 10b: TELEGRAM_ENV=~/... must expand against HOME before resolving (got: $outPB10b)"
echo "ok: Part B case 10b — TELEGRAM_ENV with a ~/-prefixed path expands against HOME and resolves"

# ── case: no config at all -> whisper_ready behaves identically to today (regression guard) ──
pb_no_config="$work/pb-no-config.json"
pb_whisper_dir="$work/pb-whisper-dir"; mkdir -p "$pb_whisper_dir"
printf 'stub-binary' > "$pb_whisper_dir/whisper-cli"; chmod +x "$pb_whisper_dir/whisper-cli"
printf 'stub-model' > "$pb_whisper_dir/ggml-small.bin"
outPBnoConfig=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$pb_no_config")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$pb_whisper_dir")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPBnoConfig" | jq -e '.actual == "present"' >/dev/null \
  || fail "Part B regression: whisper_ready with NO config file at all should behave exactly as before this ticket (got: $outPBnoConfig)"
echo "ok: Part B regression — cmd:whisper_ready with no config file at all resolves exactly as before this ticket"

# ── case: malformed config -> whisper_ready degrades, never crashes ────────
outPBwhisperMalformed=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$bp_cfg_malformed")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'whisper-transcription', probe: { type: 'cmd:whisper_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: Object.assign({}, process.env, { PATH: '$(winpath "$wr_emptypath")', WHISPER_DIR: '$(winpath "$pb_whisper_dir")', WHISPER_CLI: undefined, WHISPER_MODEL: undefined }), platform: 'linux' };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outPBwhisperMalformed" | jq -e '.actual == "degraded" and (.detail | test("luna config"; "i"))' >/dev/null \
  || fail "Part B: cmd:whisper_ready with a malformed config.json must degrade cleanly, never crash (got: $outPBwhisperMalformed)"
echo "ok: Part B — cmd:whisper_ready with a malformed config.json degrades cleanly, never crashes"

# ── regression: bash-backed probes must resolve via HIMMELCTL_BASH,
# never the bare `bash` name: a sabotage-stub `bash` FIRST on PATH stands in
# for Windows System32's WSL launcher (the exact binary that broke
# doc-guard-map / handover-wiring / hermes-lanes on a fully healthy host
# before this fix: see probes.js's resolveProbeBash/spawnBashProbe header
# comment). Each positive case proves the probe still reads its healthy
# verdict when HIMMELCTL_BASH points at a real bash despite the sabotage stub
# shadowing PATH (this fails against the pre-fix bare-`bash` spawn); each
# negative control pins HIMMELCTL_BASH AT the sabotage stub instead, proving
# the positive assertion isn't vacuous. ─────────────────────────────────────
real_bash_w="$(winpath "$(command -v bash)")"

# when this stub is PINNED directly as HIMMELCTL_BASH (the
# negative controls, and the toolchain-row non-vacuous case below) it is
# spawned DIRECTLY, so it must be a plain shebang script that always fails,
# exactly the "resolves fine but can't source" bash a sabotage stub needs.
sabotage_bash_dir="$work/sabotage-bash-bin"; mkdir -p "$sabotage_bash_dir"
sabotage_bash="$sabotage_bash_dir/bash"
cat > "$sabotage_bash" <<'STUB'
#!/usr/bin/env bash
exit 127
STUB
chmod +x "$sabotage_bash"
sabotage_path="$sabotage_bash_dir:$PATH"

# handover-wiring (handover-dir), reusing hd_present_dir from the happy-path
# case above (same repoRoot/targetPath shape).
outHWreg=$(PATH="$sabotage_path" HIMMELCTL_BASH="$real_bash_w" HANDOVER_DIR="$(winpath "$hd_present_dir")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHWreg" | jq -e '.actual == "present"' >/dev/null \
  || fail "HIMMEL-2289 regression: handover-wiring should read present via HIMMELCTL_BASH despite a sabotage 'bash' shadowing PATH (got: $outHWreg)"
echo "ok: HIMMEL-2289 regression — handover-wiring reads present via HIMMELCTL_BASH even with a WSL-launcher-shaped sabotage bash first on PATH"

outHWnc=$(HIMMELCTL_BASH="$(winpath "$sabotage_bash")" HANDOVER_DIR="$(winpath "$hd_present_dir")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHWnc" | jq -e '.actual != "present"' >/dev/null \
  || fail "HIMMEL-2289 negative control: handover-wiring must NOT read present when HIMMELCTL_BASH is pinned at the sabotage stub (got: $outHWnc)"
echo "ok: HIMMEL-2289 negative control — handover-wiring does NOT read present when HIMMELCTL_BASH points at the sabotage stub (proves the positive case is not vacuous)"

# hermes-lanes (cmd:has_hermes), reusing hh_repo_present from the happy-path
# case above.
outHLreg=$(PATH="$sabotage_path" HIMMELCTL_BASH="$real_bash_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-lanes');
const ctx = { repoRoot: '$(winpath "$hh_repo_present")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHLreg" | jq -e '.actual == "present"' >/dev/null \
  || fail "HIMMEL-2289 regression: hermes-lanes should read present via HIMMELCTL_BASH despite a sabotage 'bash' shadowing PATH (got: $outHLreg)"
echo "ok: HIMMEL-2289 regression — hermes-lanes (cmd:has_hermes) reads present via HIMMELCTL_BASH even with a WSL-launcher-shaped sabotage bash first on PATH"

outHLnc=$(HIMMELCTL_BASH="$(winpath "$sabotage_bash")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'hermes-lanes');
const ctx = { repoRoot: '$(winpath "$hh_repo_present")', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHLnc" | jq -e '.actual != "present"' >/dev/null \
  || fail "HIMMEL-2289 negative control: hermes-lanes must NOT read present when HIMMELCTL_BASH is pinned at the sabotage stub (got: $outHLnc)"
echo "ok: HIMMEL-2289 negative control — hermes-lanes does NOT read present when HIMMELCTL_BASH points at the sabotage stub"

# doc-guard-map (cmd:is_himmel_dev), reusing idh_present from the happy-path
# case above.
outDGreg=$(PATH="$sabotage_path" HIMMELCTL_BASH="$real_bash_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_present")', targetPath: '$(winpath "$idh_present")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDGreg" | jq -e '.actual == "present"' >/dev/null \
  || fail "HIMMEL-2289 regression: doc-guard-map should read present via HIMMELCTL_BASH despite a sabotage 'bash' shadowing PATH (got: $outDGreg)"
echo "ok: HIMMEL-2289 regression — doc-guard-map (cmd:is_himmel_dev) reads present via HIMMELCTL_BASH even with a WSL-launcher-shaped sabotage bash first on PATH"

outDGnc=$(HIMMELCTL_BASH="$(winpath "$sabotage_bash")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'doc-guard-map');
const ctx = { repoRoot: '$(winpath "$idh_present")', targetPath: '$(winpath "$idh_present")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDGnc" | jq -e '.actual != "present"' >/dev/null \
  || fail "HIMMEL-2289 negative control: doc-guard-map must NOT read present when HIMMELCTL_BASH is pinned at the sabotage stub (got: $outDGnc)"
echo "ok: HIMMEL-2289 negative control — doc-guard-map does NOT read present when HIMMELCTL_BASH points at the sabotage stub"

# ── toolchain bash row (probeBashDep, dep item cmd:'bash') ────
# The manifest carries no dep/bash item: probeDep() only routes to
# probeBashDep() when item.probe.cmd === 'bash' (probes.js), so the item is
# constructed inline, mirroring this file's established inline-item idiom
# (engine-allowlist-fixture above).
outBDhealthy=$(HIMMELCTL_BASH="$real_bash_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'bash', probe: { type: 'dep', cmd: 'bash' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBDhealthy" | jq -e '.actual == "present"' >/dev/null \
  || fail "toolchain bash (probeBashDep) present (HIMMELCTL_BASH = real bash, repo root carries scripts/guardrails/lib.sh): (got: $outBDhealthy)"
echo "$outBDhealthy" | jq -e --arg b "$real_bash_w" '.detail == $b' >/dev/null \
  || fail "toolchain bash present detail should be the resolved bash path (got: $outBDhealthy, expected: $real_bash_w)"
echo "ok: toolchain bash (probeBashDep) reads present with the resolved bash path as detail when it can source scripts/guardrails/lib.sh"

# Non-vacuous: the resolved bash EXISTS (which() would have called this
# 'ok bash ready') but can't source the proof file, the exact false-green
# the operator hit (a present-but-broken WSL bash.exe), reproduced here with
# a stub that always exits nonzero regardless of what it's asked to run.
outBDstub=$(HIMMELCTL_BASH="$(winpath "$sabotage_bash")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'bash', probe: { type: 'dep', cmd: 'bash' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBDstub" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "toolchain bash (probeBashDep) degraded (HIMMELCTL_BASH resolves but cannot source scripts/guardrails/lib.sh — the exact false-\"ok bash ready\" class this probe exists to catch): (got: $outBDstub)"
echo "$outBDstub" | jq -e '.detail | contains("cannot source")' >/dev/null \
  || fail "toolchain bash non-vacuous detail should name the sourcing failure (got: $outBDstub)"
echo "ok: toolchain bash (probeBashDep) reads degraded, naming 'cannot source', when the resolved bash exists but can't source scripts/guardrails/lib.sh — proves presence alone is not enablement"

# Unresolvable: HIMMELCTL_BASH pinned to a nonexistent path, PATH scrubbed
# too. resolveProbeBash() trusts a set HIMMELCTL_BASH unconditionally (it
# never existsSync-checks it), so this does NOT hit probeBashDep's own
# '!bash -> no usable bash found' branch. It is spawnSync's own ENOENT on
# the bogus path that produces r.error, read here via probeBashDep's
# spawn-error branch (confirmed against probes.js, not assumed).
outBDunresolv=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'bash', probe: { type: 'dep', cmd: 'bash' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user', env: { PATH: '', HIMMELCTL_BASH: '$no_such_bash_w' } };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBDunresolv" | jq -e '.actual == "absent"' >/dev/null \
  || fail "toolchain bash (probeBashDep) absent (HIMMELCTL_BASH pinned nonexistent, PATH scrubbed): (got: $outBDunresolv)"
echo "$outBDunresolv" | jq -e '.detail | contains("spawn error")' >/dev/null \
  || fail "toolchain bash unresolvable detail should name the spawn error (got: $outBDunresolv)"
echo "ok: toolchain bash (probeBashDep) reads absent naming 'spawn error' when HIMMELCTL_BASH is pinned nonexistent"

# Proof file absent: a checkout that predates scripts/guardrails/lib.sh (or a
# stripped fixture) must not read the interpreter itself as broken.
bd_no_proof="$work/bd-no-proof"; mkdir -p "$bd_no_proof"
outBDnoproof=$(HIMMELCTL_BASH="$real_bash_w" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'bash', probe: { type: 'dep', cmd: 'bash' } };
const ctx = { repoRoot: '$(winpath "$bd_no_proof")', targetPath: '$(winpath "$bd_no_proof")', scope: 'user', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outBDnoproof" | jq -e '.actual == "present"' >/dev/null \
  || fail "toolchain bash (probeBashDep) present (repoRoot carries no scripts/guardrails/lib.sh — presence-only skip): (got: $outBDnoproof)"
echo "$outBDnoproof" | jq -e '.detail | contains("presence only")' >/dev/null \
  || fail "toolchain bash presence-only detail should name the skip (got: $outBDnoproof)"
echo "ok: toolchain bash (probeBashDep) reads present with a 'presence only' detail when the checkout carries no scripts/guardrails/lib.sh to prove against — a missing repo file is not a statement about the interpreter"

# ── the probe spawn budget is a FAMILY default, not a per-probe
# constant. measured that a probe launching a process on Windows
# legitimately occupies 8-18s and raised ONE probe (cadence-coherence) from the
# 10s default to 60s, leaving its 14 siblings at 10s. The operator's next
# wizard run then hit the SAME false DEGRADED one probe over: handover state
# DEGRADED, timed out after 10s on a healthy host (measured here at 3.5-8.1s
# even IDLE, i.e. a 20% margin, which ~4 concurrent sessions erase). The budget
# now lives on spawnProbeSync/spawnBashProbe as PROBE_TIMEOUT_MS, so a probe
# cannot be left behind on the old one. ────────────────────────────────────
#
# The budget is exercised through HIMMELCTL_PROBE_TIMEOUT_SECS rather than by
# sleeping past the real 60s default: a suite that waits a minute to prove one
# number is its own defect (CR [codex-1] on this ticket). The override is the
# same env-seam class as HIMMELCTL_BASH and the sibling of install-engine's
# INSTALL_TIMEOUT_SECS, so this drives the SHIPPED code path, not a test-only
# branch. The 60s default itself is pinned structurally further down, where
# asserting it costs nothing. Real bash, real resolver-sourcing path: none of
# shebang-exec caveats from the 2289 cases apply here.
#
# Case 1: a resolver slower than the budget reads degraded, and the message
# reports the budget ACTUALLY applied (2s here, not a hardcoded figure). That
# second assertion is the drift half of this ticket: before it, every probe
# said "10s" no matter what budget it ran under.
hd_slow_repo="$work/hd-slow-resolver"; mkdir -p "$hd_slow_repo/scripts/lib"
hd_slow_root="$work/hd-slow-root"; mkdir -p "$hd_slow_root"
cat > "$hd_slow_repo/scripts/lib/handover-path.sh" <<SLOWHD
sleep 4
handover_root() { printf '%s\n' '$(winpath "$hd_slow_root")'; }
SLOWHD
outHDover=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const env = Object.assign({}, process.env, { HIMMELCTL_PROBE_TIMEOUT_SECS: '2' });
const ctx = { repoRoot: '$(winpath "$hd_slow_repo")', targetPath: '$(winpath "$hd_slow_repo")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDover" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "a resolver slower than the configured budget must read degraded (got: $outHDover)"
echo "$outHDover" | jq -e '.detail | contains("timed out after 2s")' >/dev/null \
  || fail "the timeout message must report the budget ACTUALLY applied (2s via HIMMELCTL_PROBE_TIMEOUT_SECS), never a hardcoded figure — that drift is what put the wrong number in the operator's bug report (got: $outHDover)"
echo "ok: HIMMEL-2298 — the spawn budget is honoured end-to-end and the timeout message reports the budget actually applied, not a hardcoded one"

# Case 2: the SAME 4s resolver under the shipped default reads present, with
# no timeout reported. Deliberately NOT called the regression proof
# [codex-2], agreed): 4s clears the old 10s default too on an idle box, so this
# case does not by itself demonstrate the reported failure. It pins the
# complement of case 1 (a probe inside its budget must come back clean, and
# must not acquire a timeout row from the budget plumbing).
#
# The old-vs-new proof is case 1 plus the 60s pin below: case 1 shows a
# resolver slower than its budget producing exactly the operator's false
# DEGRADED, and the pin shows the shipped budget is now 60s rather than the 10s
# that probe legitimately exceeded. The direct measurement against shipped main
# (degraded "timed out after 10s" at 10016ms, vs present at 12080ms on this
# branch, same fixture) is recorded in the PR body: a 12s sleep in the suite
# to re-derive it every run was the round-1 finding.
outHDunder=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const ctx = { repoRoot: '$(winpath "$hd_slow_repo")', targetPath: '$(winpath "$hd_slow_repo")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDunder" | jq -e '.actual == "present"' >/dev/null \
  || fail "a resolver well inside the shipped family budget must read present, never a timed-out degraded (got: $outHDunder)"
echo "$outHDunder" | jq -e '.detail | contains("timed out") | not' >/dev/null \
  || fail "a resolver well inside the budget must not report a timeout at all (got: $outHDunder)"
echo "ok: HIMMEL-2298 — a resolver inside the shipped family budget reads present with no timeout row (the complement of the over-budget case above)"

# a sub-millisecond override must NOT disable the guard.
# `secs > 0` accepted 0.0004, which rounds to 0 ms, and Node reads timeout:0
# as NO TIMEOUT, so the probe would run unbounded while looking configured.
# The 4s resolver must therefore still be bounded by the DEFAULT budget (it
# completes, reading present) rather than silently losing its hang guard.
outHDsubms=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const env = Object.assign({}, process.env, { HIMMELCTL_PROBE_TIMEOUT_SECS: '0.0004' });
const ctx = { repoRoot: '$(winpath "$hd_slow_repo")', targetPath: '$(winpath "$hd_slow_repo")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDsubms" | jq -e '.actual == "present"' >/dev/null \
  || fail "HIMMEL-2298 CR[codex-1]: a sub-millisecond HIMMELCTL_PROBE_TIMEOUT_SECS must fall back to the default budget, not round to 0ms (which Node reads as NO timeout, disabling the hang guard) (got: $outHDsubms)"
echo "ok: HIMMEL-2298 CR[codex-1] — a sub-millisecond budget override falls back to the default instead of rounding to 0ms and disabling the hang guard"

# the other end of the same class. A huge-but-finite
# override overflows `secs * 1000` to Infinity, which passed the round-2
# `ms >= 1` check and reached spawnSync as an out-of-range timeout. Both ends
# now take the one safe-integer predicate, so the probe still runs (and, here,
# completes) instead of throwing.
outHDhuge=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const env = Object.assign({}, process.env, { HIMMELCTL_PROBE_TIMEOUT_SECS: '1e308' });
const ctx = { repoRoot: '$(winpath "$hd_slow_repo")', targetPath: '$(winpath "$hd_slow_repo")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDhuge" | jq -e '.actual == "present"' >/dev/null \
  || fail "HIMMEL-2298 CR round 3 [codex-1]: a huge-but-finite HIMMELCTL_PROBE_TIMEOUT_SECS must fall back to the default budget, not overflow to Infinity and reach spawnSync as an out-of-range timeout (got: $outHDhuge)"
echo "ok: HIMMEL-2298 CR[codex-1 r3] — a huge-but-finite budget override falls back to the default instead of overflowing to Infinity"

# a fractional budget must be reported accurately. This
# ticket exists because a timeout message disagreed with its budget; reporting
# 1.5s as "2s" is the same defect in miniature.
outHDfrac=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const env = Object.assign({}, process.env, { HIMMELCTL_PROBE_TIMEOUT_SECS: '1.5' });
const ctx = { repoRoot: '$(winpath "$hd_slow_repo")', targetPath: '$(winpath "$hd_slow_repo")', scope: 'project', env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDfrac" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "HIMMEL-2298 CR[codex-2]: a 1.5s budget against a 4s resolver must read degraded (got: $outHDfrac)"
echo "$outHDfrac" | jq -e '.detail | contains("timed out after 1.5s")' >/dev/null \
  || fail "HIMMEL-2298 CR[codex-2]: a fractional budget must be reported exactly (1.5s), never rounded to a figure that disagrees with the budget actually applied (got: $outHDfrac)"
echo "ok: HIMMEL-2298 CR[codex-2] — a fractional budget is reported exactly, never rounded into disagreement with itself"

# Negative control: the SAME harness, but handover_root itself fails. Proves
# case 2 is not passing vacuously: if the probe read present regardless of
# what the resolver did, this would read present too.
hd_slow_fail_repo="$work/hd-slow-resolver-fail"; mkdir -p "$hd_slow_fail_repo/scripts/lib"
cat > "$hd_slow_fail_repo/scripts/lib/handover-path.sh" <<'SLOWHDFAIL'
handover_root() { return 1; }
SLOWHDFAIL
outHDslowNc=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const ctx = { repoRoot: '$(winpath "$hd_slow_fail_repo")', targetPath: '$(winpath "$hd_slow_fail_repo")', scope: 'project', env: process.env };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outHDslowNc" | jq -e '.actual != "present"' >/dev/null \
  || fail "HIMMEL-2298 negative control: handover-dir must NOT read present when handover_root itself fails (got: $outHDslowNc)"
echo "ok: HIMMEL-2298 negative control — handover-dir does NOT read present when the resolver's handover_root fails (proves the regression case is not vacuous)"

# ── family invariants (structural: these are what stop a THIRD
# report of this same sibling-branch defect). Both are textual assertions over
# probes.js, so a probe added later cannot quietly opt out of the budget.
probes_src="$repo_root/scripts/himmelctl/lib/probes.js"

# (1) EVERY process-spawning probe routes through the shared helper. Exactly
# one spawnSync call may exist in the file, and it must be the one inside
# spawnProbeSync. That is what makes PROBE_TIMEOUT_MS a family default rather
# than a value 15 call sites each have to remember. A new probe calling
# spawnSync directly would get NO budget at all (the shape configuredHooksPath
# carried until this ticket: a wedged git blocked `status` indefinitely).
spawnsync_count=$(grep -c 'spawnSync(' "$probes_src")
[ "$spawnsync_count" -eq 1 ] \
  || fail "probes.js must contain exactly ONE spawnSync( call (the one inside spawnProbeSync, which applies PROBE_TIMEOUT_MS + SIGKILL to the whole family); found $spawnsync_count — a new spawn site is bypassing the shared budget"
awk '/^function spawnProbeSync/,/^}/' "$probes_src" | grep -q 'spawnSync(' \
  || fail "the single spawnSync( call is no longer inside spawnProbeSync — the family budget is not being applied"
echo "ok: HIMMEL-2298 family invariant — every process-spawning probe routes through spawnProbeSync, so PROBE_TIMEOUT_MS applies to all of them"

# (1b) The shipped DEFAULT is 60s. The functional cases above drive the budget
# through HIMMELCTL_PROBE_TIMEOUT_SECS so they cost seconds instead of a
# minute, which means nothing there pins the number an operator actually gets:
# this does, for free. 10s was the value that manufactured false DEGRADED rows
# on healthy Windows hosts twice; dropping back
# under ~20s reopens that.
grep -q 'const PROBE_TIMEOUT_MS = 60000;' "$probes_src" \
  || fail "the shipped family budget must remain 60s (const PROBE_TIMEOUT_MS = 60000) — the functional cases drive an override for speed and cannot pin the default an operator gets"
echo "ok: HIMMEL-2298 family invariant — the shipped default budget is pinned at 60s"

# (2) No probe hardcodes a stale budget in its own timeout message. The 15
# "timed out after 10s" strings that survived 2289's one-probe raise are
# exactly how a reader (and the operator's bug report) learns the wrong number;
# details now interpolate the budget the result was actually run under.
! grep -q 'timed out after 10s' "$probes_src" \
  || fail "probes.js still hardcodes 'timed out after 10s' — a timeout message must report the budget actually applied (probeTimeoutSecs(r)), or it drifts the moment the budget changes"
echo "ok: HIMMEL-2298 family invariant — no probe hardcodes a timeout figure; every message reports the budget actually applied"

# ── purity: full sweep over every manifest item, fixture tree byte-identical ─
purity_root="$work/purity-repo"
mkdir -p "$purity_root/scripts/jira/dist" "$purity_root/scripts/bitbucket/dist" \
  "$purity_root/scripts/guardrails" "$purity_root/scripts/lanes" "$purity_root/scripts/telegram" \
  "$purity_root/scripts/graphify" "$purity_root/scripts/lib" "$purity_root/handovers" "$purity_root/.claude"
: > "$purity_root/scripts/jira/dist/index.js"
: > "$purity_root/scripts/bitbucket/dist/index.js"
: > "$purity_root/scripts/guardrails/lib.sh"
: > "$purity_root/scripts/lanes/lanes.json"
: > "$purity_root/scripts/telegram/telegram-api.ts"
: > "$purity_root/scripts/graphify/check-graph-freshness.sh"
: > "$purity_root/scripts/lib/doc-guard-map.sh"
: > "$purity_root/.pre-commit-config.yaml"
cat > "$purity_root/.env" <<'ENV'
JIRA_BASE_URL=https://example.atlassian.net
JIRA_EMAIL=me@example.com
JIRA_API_TOKEN=tok123
JIRA_PROJECT_KEY=HIMMEL
ENV
cat > "$purity_root/.claude/settings.json" <<'JSON'
{"statusLine":{"command":"bash foo.sh"},"enabledPlugins":{"foo@bar":true},
 "hooks":{"PreToolUse":[
   {"matcher":"Bash","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/auto-approve-safe-bash.sh\""}]},
   {"matcher":"Edit","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/block-edit-on-main.sh\""}]},
   {"matcher":"Read","hooks":[{"type":"command","command":"bash \"/x/scripts/hooks/block-read-secrets.sh\""}]}
 ]}}
JSON
purity_vault="$work/purity-vault"; mkdir -p "$purity_vault"
: > "$purity_vault/.vault-template.json"

purity_before=$(snapshot_dir "$purity_root")
purity_vault_before=$(snapshot_dir "$purity_vault")

# cadence-coherence/phi-coherence read the adopter's
# shared config document via luna-config.js's OWN HIMMEL_LUNA_CONFIG_PATH
# seam (not ctx.env: see that module's header), pointed at a path under
# $work that is never created, so load() takes its safe defaultConfig()
# fallback rather than the sweep silently reading the REAL
# ~/.himmel/config.json.
sweepOut=$(HIMMEL_LUNA_CONFIG_PATH="$(winpath "$work/purity-luna-config.json")" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const repoRoot = '$(winpath "$purity_root")';
const targetPath = '$(winpath "$purity_root")';
const vaultPath = '$(winpath "$purity_vault")';
const results = [];
for (const item of manifest.items) {
  const scope = item.scopes.includes('project') ? 'project' : 'user';
  const tp = item.id === 'luna-vault-scaffold' ? vaultPath : targetPath;
  const ctx = { repoRoot, targetPath: tp, scope, env: process.env };
  results.push(Object.assign({ id: item.id }, runProbe(item, ctx)));
}
console.log(JSON.stringify(results));
")

purity_after=$(snapshot_dir "$purity_root")
purity_vault_after=$(snapshot_dir "$purity_vault")

[ "$purity_before" = "$purity_after" ] || fail "purity: fixture repo/target tree was mutated by the probe sweep"
[ "$purity_vault_before" = "$purity_vault_after" ] || fail "purity: fixture vault tree was mutated by the probe sweep"

sweepCount=$(echo "$sweepOut" | jq 'length')
manifestCount=$(jq '.items | length' "$manifest_path")
[ "$sweepCount" -eq "$manifestCount" ] || fail "purity: expected $manifestCount probe results (one per manifest item), got $sweepCount"
echo "ok: purity — full probe sweep over all $manifestCount manifest items left every fixture tree byte-identical"

# ── a whole-run deadline on top of the per-probe budget ──────────────────────
# ctx.deadline is an absolute epoch-ms. A probe reached after it must not spawn
# anything and must read degraded (a probe that never ran is not a clean row);
# a probe running when it passes has its spawn budget clamped to what remains.
dl_repo="$work/dl-resolver"; mkdir -p "$dl_repo/scripts/lib"
dl_root="$work/dl-root"; mkdir -p "$dl_root"
dl_marker="$work/dl-spawned"
cat > "$dl_repo/scripts/lib/handover-path.sh" <<DLHD
touch '$(winpath "$dl_marker")'
sleep 6
handover_root() { printf '%s\n' '$(winpath "$dl_root")'; }
DLHD
outDLexp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const ctx = { repoRoot: '$(winpath "$dl_repo")', targetPath: '$(winpath "$dl_repo")', scope: 'project', env: process.env, deadline: Date.now() - 1 };
console.log(JSON.stringify(runProbe(item, ctx)));
")
echo "$outDLexp" | jq -e '.actual == "degraded" and (.detail | contains("whole-run deadline"))' >/dev/null \
  || fail "a probe reached after the whole-run deadline must read degraded and name the deadline (got: $outDLexp)"
[ ! -e "$dl_marker" ] || fail "a probe reached after the whole-run deadline must not spawn anything"
echo "ok: HIMMEL-2309 — an expired whole-run deadline skips the probe (degraded, nothing spawned)"

dl_t0=$(date +%s)
outDLclamp=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'handover-wiring');
const ctx = { repoRoot: '$(winpath "$dl_repo")', targetPath: '$(winpath "$dl_repo")', scope: 'project', env: process.env, deadline: Date.now() + 1500 };
console.log(JSON.stringify(runProbe(item, ctx)));
")
dl_elapsed=$(( $(date +%s) - dl_t0 ))
echo "$outDLclamp" | jq -e '.actual == "degraded"' >/dev/null \
  || fail "a probe still running at the whole-run deadline must read degraded (got: $outDLclamp)"
[ -e "$dl_marker" ] || fail "the clamped probe must actually have spawned the resolver (an early degraded would pass the assertions above vacuously)"
[ "$dl_elapsed" -lt 5 ] || fail "the spawn budget must be clamped to the time left before the deadline, not the full per-probe budget (took ${dl_elapsed}s against a resolver that sleeps 6s)"
echo "ok: HIMMEL-2309 — a probe running when the deadline passes is clamped to the remaining budget"

# ── cadence-runs (cadence-runs-<registry row>): every registry row is judged by its real runs ──
# Each row's item runs the row's own `status` and reads the shared ARMED / run log / last line shape:
# one scheduler entry, a run log written within twice the interval, a last run that exited 0. The
# stub below stands in for the script and replays a status output copied from the real subcommand
# (fixtures/cadence-status/<row>.txt); only dates and exit stamps are rewritten per variant.
cr_fix="$repo_root/scripts/himmelctl/test/fixtures/cadence-status"
cr_reg="$repo_root/scripts/himmelctl/lib/cadence-registry.json"
cr_root="$work/cr-root"; cr_cur="$work/cr-current.txt"
cr_fresh=$("$node_bin" -e "const d=new Date(Date.now()-300000);const p=(n)=>String(n).padStart(2,'0');console.log(d.getFullYear()+'-'+p(d.getMonth()+1)+'-'+p(d.getDate())+' '+p(d.getHours())+':'+p(d.getMinutes()))")

cr_variant() { # <fixture> <healthy|stale|failing|duplicate|unarmed>
  case "$2" in
    healthy)   sed -E "s/\(last write: [0-9-]+ [0-9:]+\)/(last write: $cr_fresh)/; s/\[exit rc=3\]/[exit rc=0]/" "$1" ;;
    stale)     sed -E "s/\(last write: [0-9-]+ [0-9:]+\)/(last write: 2020-01-01 00:00)/; s/\[exit rc=3\]/[exit rc=0]/" "$1" ;;
    failing)   sed -E "s/\(last write: [0-9-]+ [0-9:]+\)/(last write: $cr_fresh)/; s/\[exit rc=[0-9]+\]/[exit rc=1]/" "$1" ;;
    duplicate) cr_variant "$1" healthy | awk '/^ARMED/ && !d { sub(/\)/, ") [DUPLICATE: 2 cron entries]"); d = 1 } { print }' ;;
    unarmed)   cr_variant "$1" healthy | sed -E 's/^ARMED /not armed /' ;;
  esac
}

run_cr() { # <row id>
  CR_STATUS_FILE="$cr_cur" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const manifest = JSON.parse(require('fs').readFileSync('$manifest_w', 'utf8'));
const item = manifest.items.find((i) => i.id === 'cadence-runs-$1');
if (!item) { console.log(JSON.stringify({ actual: 'degraded', detail: 'no manifest item cadence-runs-$1' })); process.exit(0); }
const ctx = { repoRoot: '$(winpath "$cr_root")', targetPath: '$(winpath "$cr_root")', scope: 'user', env: { ...process.env, HIMMEL_LUNA_CONFIG_PATH: '$(winpath "$cr_luna_cfg")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}

cr_luna_cfg="$work/cr-luna-config.json"   # absent = the defaults; never the real ~/.himmel/config.json
cr_ids=$(jq -r '.cadences[].id' "$cr_reg")
for cr_id in $cr_ids; do
  cr_script=$(jq -r --arg id "$cr_id" '.cadences[] | select(.id == $id) | .script' "$cr_reg")
  jq -e --arg id "cadence-runs-$cr_id" --arg s "$cr_script" '.items[] | select(.id == $id) | .probe | .type == "cadence-runs" and .script == $s' "$manifest_path" >/dev/null \
    || fail "cadence-runs: registry row $cr_id needs a manifest item cadence-runs-$cr_id of probe type cadence-runs on $cr_script"
  mkdir -p "$cr_root/$(dirname "$cr_script")"
  # shellcheck disable=SC2016  # the stub's own $CR_STATUS_FILE must stay literal
  printf '#!/usr/bin/env bash\n[ "$1" = status ] || exit 2\ncat "$CR_STATUS_FILE"\n' > "$cr_root/$cr_script"
  [ -f "$cr_fix/$cr_id.txt" ] || fail "cadence-runs-$cr_id: missing fixture $cr_fix/$cr_id.txt"
  for cr_v in healthy stale failing duplicate unarmed; do
    cr_variant "$cr_fix/$cr_id.txt" "$cr_v" > "$cr_cur"
    outCR=$(run_cr "$cr_id")
    case "$cr_v" in
      healthy)   cr_want='.actual == "present"' ;;
      stale)     cr_want='.actual == "degraded" and (.detail | contains("stale"))' ;;
      failing)   cr_want='.actual == "degraded" and (.detail | contains("failing"))' ;;
      duplicate) cr_want='.actual == "degraded" and (.detail | contains("duplicate"))' ;;
      unarmed)   cr_want='.actual == "absent" and .cleanAbsence == true' ;;
    esac
    echo "$outCR" | jq -e "$cr_want" >/dev/null \
      || fail "cadence-runs-$cr_id: $cr_v variant should satisfy [$cr_want] (got: $outCR)"
  done
  echo "ok: cadence-runs-$cr_id — healthy present, stale/failing/duplicate degraded, unarmed absent"
done

# upstream-watch's own success code for "delta found, handled" is rc=10: the captured output (rc=10) must read present.
cr_variant "$cr_fix/upstream-watch.txt" healthy > "$cr_cur"
grep -q '\[exit rc=10\]' "$cr_cur" || fail "cadence-runs-upstream-watch: the fixture must carry the real rc=10 stamp"
run_cr upstream-watch | jq -e '.actual == "present"' >/dev/null || fail "cadence-runs-upstream-watch: rc=10 is success and must read present"
echo "ok: cadence-runs-upstream-watch — rc=10 (delta found, handled) reads present"

cr_variant "$cr_fix/qmd.txt" healthy | sed -E 's/\[exit rc=0\]/[exit rc=75]/' > "$cr_cur"
grep -q '\[exit rc=75\]' "$cr_cur" || fail "cadence-runs-qmd: the busy fixture must carry the rc=75 stamp"
outCRb=$(run_cr qmd)
echo "$outCRb" | jq -e '.actual == "present"' >/dev/null \
  || fail "cadence-runs-qmd: the classified busy exit rc=75 must read present (got: $outCRb)"
cr_variant "$cr_fix/qmd.txt" healthy | sed -E 's/\[exit rc=0\]/[exit rc=3]/' > "$cr_cur"
outCRf=$(run_cr qmd)
echo "$outCRf" | jq -e '.actual == "degraded" and (.detail | contains("rc=3"))' >/dev/null \
  || fail "cadence-runs-qmd: a failed update rc=3 must still read degraded (got: $outCRf)"
echo "ok: cadence-runs-qmd — busy rc=75 reads present, failure rc=3 reads degraded"

# the captured graphmap output carries a real failing publish run (rc=3): only that task is named, the healthy ones are not.
sed -E "s/\(last write: [0-9-]+ [0-9:]+\)/(last write: $cr_fresh)/" "$cr_fix/graphmap.txt" > "$cr_cur"
outCRg=$(run_cr graphmap)
echo "$outCRg" | jq -e '.actual == "degraded" and (.detail | contains("HIMMEL-GraphPublish-Himmel")) and ((.detail | contains("HIMMEL-GraphMapAst-Himmel")) | not)' >/dev/null \
  || fail "cadence-runs-graphmap: the real rc=3 publish run must be named and the healthy tasks must not (got: $outCRg)"
echo "ok: cadence-runs-graphmap — the real failing publish run is named alone"

# A weekly refresh run that stopped at its chunk cap ([exit rc=4]) keeps its finished chunks and the next
# run resumes, so on the two refresh tasks rc=4 reads clean; on the AST tasks (no chunk cap) the same line still fails.
cr_gm_rc4() { # <task that ends in the odd rc> [rc, default 4]: all four map tasks armed with a fresh run, the rest ending rc=0
  local _t _rc
  printf 'graphmap-cadence status:\n'
  for _t in HIMMEL-GraphMap-Luna HIMMEL-GraphMap-Himmel HIMMEL-GraphMapAst-Luna HIMMEL-GraphMapAst-Himmel; do
    _rc=0; [ "$_t" = "$1" ] && _rc=${2:-4}
    printf 'ARMED      %s (cron: 05 00 * * *) -> graphify update\n  run log    ~/.claude/graphmap-cadence/%s.log (last write: %s)\n             last line: [exit rc=%s]\n' "$_t" "$_t" "$cr_fresh" "$_rc"
  done
}
for cr_t in HIMMEL-GraphMap-Luna HIMMEL-GraphMap-Himmel; do
  cr_gm_rc4 "$cr_t" > "$cr_cur"
  outCR4=$(run_cr graphmap)
  echo "$outCR4" | jq -e '.actual == "present"' >/dev/null \
    || fail "cadence-runs-graphmap: $cr_t ending [exit rc=4] (chunk cap, resumable) must read present (got: $outCR4)"
  # the rc=4 row alone would still pass if the task were dropped from the manifest (the other tasks stay clean): rc=5 must fail AND name it
  cr_gm_rc4 "$cr_t" 5 > "$cr_cur"
  outCR4=$(run_cr graphmap)
  echo "$outCR4" | jq -e --arg t "$cr_t" '.actual == "degraded" and (.detail | contains($t + " (last run: [exit rc=5])"))' >/dev/null \
    || fail "cadence-runs-graphmap: $cr_t ending [exit rc=5] must read degraded and name the task, proving the task is judged (got: $outCR4)"
done
for cr_t in HIMMEL-GraphMapAst-Luna HIMMEL-GraphMapAst-Himmel; do
  cr_gm_rc4 "$cr_t" > "$cr_cur"
  outCR4=$(run_cr graphmap)
  echo "$outCR4" | jq -e --arg t "$cr_t" '.actual == "degraded" and (.detail | contains($t + " (last run: [exit rc=4])"))' >/dev/null \
    || fail "cadence-runs-graphmap: $cr_t ending [exit rc=4] must still read degraded and name the task (got: $outCR4)"
done
echo "ok: cadence-runs-graphmap — rc=4 is clean on the two refresh tasks, still failing on the AST tasks"

# A station with the Luna graph tasks off (the default; only the himmel rows armed, every Luna row
# `not armed`) reads present and never names a Luna task, so the probe needs no Luna row dropped to stay quiet;
# an armed Luna task is still judged (the rc=5 loop above), so opting Luna in stays visible.
cr_variant "$cr_fix/graphmap.txt" healthy | sed -E 's/^ARMED( +)HIMMEL-GraphMapAst-Luna/not armed\1HIMMEL-GraphMapAst-Luna/' > "$cr_cur"
grep -q '^not armed  *HIMMEL-GraphMapAst-Luna' "$cr_cur" || fail "cadence-runs-graphmap: the Luna-off fixture must carry no armed Luna task"
! grep -q '^ARMED .*Luna' "$cr_cur" || fail "cadence-runs-graphmap: the Luna-off fixture still arms a Luna task"
outCRl=$(run_cr graphmap)
echo "$outCRl" | jq -e '.actual == "present" and ((.detail | contains("Luna")) | not)' >/dev/null \
  || fail "cadence-runs-graphmap: a station with every Luna graph task off must read present and name no Luna task (got: $outCRl)"
echo "ok: cadence-runs-graphmap — a Luna-off station reads present and names no Luna task"

# a status that cannot be read is degraded, never a quiet green.
printf '#!/usr/bin/env bash\necho "crontab: denied" >&2\nexit 1\n' > "$cr_root/scripts/luna/qmd-cadence.sh"
outCRe=$(run_cr qmd)
echo "$outCRe" | jq -e '.actual == "degraded" and (.detail | contains("rc=1"))' >/dev/null \
  || fail "cadence-runs-qmd: a failing status must read degraded naming the rc (got: $outCRe)"
echo "ok: cadence-runs-qmd — an unreadable status reads degraded"

# an rc=0 status that names none of the row's tasks (empty, or an output shape the parser does not know) is degraded, not "nothing armed".
# shellcheck disable=SC2016  # the stub's own $CR_STATUS_FILE must stay literal
printf '#!/usr/bin/env bash\n[ "$1" = status ] || exit 2\ncat "$CR_STATUS_FILE"\n' > "$cr_root/scripts/luna/qmd-cadence.sh"
for cr_junk in '' 'something unexpected'; do
  printf '%s' "$cr_junk" > "$cr_cur"
  outCRj=$(run_cr qmd)
  echo "$outCRj" | jq -e '.actual == "degraded" and (.detail | contains("none of the expected tasks"))' >/dev/null \
    || fail "cadence-runs-qmd: an rc=0 status naming no task ('$cr_junk') must read degraded (got: $outCRj)"
done
echo "ok: cadence-runs-qmd — an rc=0 status that names no task reads degraded"

# an armed task with no run log yet is present but never claims a recent clean run it cannot see.
grep -v -E '^ +(run log|last line)' "$cr_fix/doctor.txt" > "$cr_cur"
outCRu=$(run_cr doctor)
echo "$outCRu" | jq -e '.actual == "present" and (.detail | contains("no run log yet"))' >/dev/null \
  || fail "cadence-runs-doctor: an armed task with no run log must read present without claiming a clean run (got: $outCRu)"
echo "ok: cadence-runs-doctor — an armed task with no run log is not called clean"

# a pipeline schedule the operator made weekly (a `day` in luna.cadence.schedules) is judged on a 7-day interval, not the daily default.
cr_3d=$("$node_bin" -e "const d=new Date(Date.now()-72*3600000);const p=(n)=>String(n).padStart(2,'0');console.log(d.getFullYear()+'-'+p(d.getMonth()+1)+'-'+p(d.getDate())+' '+p(d.getHours())+':'+p(d.getMinutes()))")
cr_variant "$cr_fix/pipeline.txt" healthy | sed -E "s/(pipeline-harvest\.log \(last write: )[0-9-]+ [0-9:]+\)/\1$cr_3d)/" > "$cr_cur"
outCRd=$(run_cr pipeline)
echo "$outCRd" | jq -e '.actual == "degraded" and (.detail | contains("HIMMEL-Pipeline-Harvest"))' >/dev/null \
  || fail "cadence-runs-pipeline: a 3-day-old daily run must read stale (got: $outCRd)"
printf '{"luna":{"cadence":{"enabled":true,"schedules":{"harvest":{"time":"02:00","day":"MON"}}}}}' > "$cr_luna_cfg"
outCRw=$(run_cr pipeline)
rm -f "$cr_luna_cfg"
echo "$outCRw" | jq -e '.actual == "present"' >/dev/null \
  || fail "cadence-runs-pipeline: a schedule configured weekly must be judged on 7 days, so a 3-day-old run is healthy (got: $outCRw)"
echo "ok: cadence-runs-pipeline — the interval follows the operator's own schedule"

# qmd armed daily (its default) and graphmap publish armed every 6h (its default) run less often than the manifest's fallback: the interval is read from the armed cron, so a 10h-old run is healthy for both.
cr_10h=$("$node_bin" -e "const d=new Date(Date.now()-10*3600000);const p=(n)=>String(n).padStart(2,'0');console.log(d.getFullYear()+'-'+p(d.getMonth()+1)+'-'+p(d.getDate())+' '+p(d.getHours())+':'+p(d.getMinutes()))")
cr_variant "$cr_fix/qmd.txt" healthy | sed -E "s/\(cron: [^)]*\)/(cron: 00 05 * * *)/; s/(qmd-reindex\.log \(last write: )[0-9-]+ [0-9:]+\)/\1$cr_10h)/" > "$cr_cur"
outCRq=$(run_cr qmd)
echo "$outCRq" | jq -e '.actual == "present"' >/dev/null \
  || fail "cadence-runs-qmd: a daily-armed reindex last run 10h ago is healthy (got: $outCRq)"
cr_variant "$cr_fix/graphmap.txt" healthy | sed -E "s|(HIMMEL-GraphPublish-Himmel \(cron: [0-9]+ )[^ ]+|\1*/6|; s/(graphmap-publish-himmel\.log \(last write: )[0-9-]+ [0-9:]+\)/\1$cr_10h)/" > "$cr_cur"
outCRp=$(run_cr graphmap)
echo "$outCRp" | jq -e '.actual == "present"' >/dev/null \
  || fail "cadence-runs-graphmap: a publish armed every 6h last run 10h ago is not stale (got: $outCRp)"
echo "ok: cadence-runs — the interval follows the armed cron, not the manifest default"

# ── env-present: presence of a secret's name in ctx.env, never its value ────
envp_item='{"name":"XAI_API_KEY","probe":{"type":"env-present"}}'
envp_secret="sk-envpresent-test-DO-NOT-LEAK-7c1e"
outEnvAbsent=$("$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
console.log(JSON.stringify(runProbe($envp_item, { repoRoot: '$repo_root_w', env: {} })));
")
echo "$outEnvAbsent" | jq -e '.actual == "absent"' >/dev/null \
  || fail "env-present: an unset secret name must read absent (got: $outEnvAbsent)"
outEnvPresent=$(XAI_API_KEY="$envp_secret" "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
console.log(JSON.stringify(runProbe($envp_item, { repoRoot: '$repo_root_w', env: { XAI_API_KEY: process.env.XAI_API_KEY } })));
")
echo "$outEnvPresent" | jq -e '.actual == "present"' >/dev/null \
  || fail "env-present: a set secret name must read present (got: $outEnvPresent)"
case "$outEnvPresent$outEnvAbsent" in
  *"$envp_secret"*) fail "env-present: the secret VALUE leaked into probe output" ;;
esac
echo "ok: env-present — absent and present follow ctx.env, the value never reaches output"

sc_probe() {
  "$node_bin" -e "
const { runProbe } = require('$probes_lib_w');
const item = { id: 'statechart', probe: { type: 'cmd:statechart_ready' } };
const ctx = { repoRoot: '$repo_root_w', targetPath: '$repo_root_w', scope: 'user',
  env: { HOME: '$(winpath "$work")/nohome', XDG_DATA_HOME: '$(winpath "$1")' } };
console.log(JSON.stringify(runProbe(item, ctx)));
"
}
sc_root="$work/sc"; mkdir -p "$sc_root/empty"
outSCabsent=$(sc_probe "$sc_root/empty")
echo "$outSCabsent" | jq -e '.actual == "absent" and (.detail | contains("setup-statechart.sh --install"))' >/dev/null \
  || fail "cmd:statechart_ready: a host never set up must read absent with the install hint (got: $outSCabsent)"
echo "ok: cmd:statechart_ready — never set up reads absent with the install hint"

sc_xdg_rel="$sc_root/relative"; mkdir -p "$sc_xdg_rel/himmel/statechart"
printf "JAVA='java'\nTLA2TOOLS='tla2tools.jar'\n" > "$sc_xdg_rel/himmel/statechart/env"
outSCrel=$(sc_probe "$sc_xdg_rel")
echo "$outSCrel" | jq -e '.actual == "degraded" and (.detail | contains("absolute"))' >/dev/null \
  || fail "cmd:statechart_ready: relative JAVA/TLA2TOOLS must read degraded (got: $outSCrel)"
echo "ok: cmd:statechart_ready — relative prerequisite paths read degraded"

sc_xdg_bad="$sc_root/badjar"; mkdir -p "$sc_xdg_bad/himmel/statechart"
sc_java="$sc_root/fake-java"; printf '#!/bin/sh\nexit 0\n' > "$sc_java"; chmod +x "$sc_java"
sc_jar="$sc_root/tla2tools.jar"; printf 'not the pinned jar\n' > "$sc_jar"
printf "JAVA='%s'\nTLA2TOOLS='%s'\n" "$(winpath "$sc_java")" "$(winpath "$sc_jar")" > "$sc_xdg_bad/himmel/statechart/env"
outSCbad=$(sc_probe "$sc_xdg_bad")
echo "$outSCbad" | jq -e '.actual == "degraded" and (.detail | contains("not the pinned tla2tools 1.7.4"))' >/dev/null \
  || fail "cmd:statechart_ready: a jar that is not the pinned bytes must read degraded (got: $outSCbad)"
echo "ok: cmd:statechart_ready — a non-pinned jar reads degraded, never present"

sc_xdg_nojava="$sc_root/nojava"; mkdir -p "$sc_xdg_nojava/himmel/statechart"
printf "JAVA='%s'\nTLA2TOOLS='%s'\n" "$(winpath "$sc_root/no-such-java")" "$(winpath "$sc_jar")" > "$sc_xdg_nojava/himmel/statechart/env"
outSCnojava=$(sc_probe "$sc_xdg_nojava")
echo "$outSCnojava" | jq -e '.actual == "degraded" and (.detail | contains("JAVA") and contains("unusable"))' >/dev/null \
  || fail "cmd:statechart_ready: a missing JAVA path must read degraded (got: $outSCnojava)"
echo "ok: cmd:statechart_ready — a missing JAVA path reads degraded"

sc_empty_jar="$sc_root/empty.jar"; : > "$sc_empty_jar"
sc_xdg_empty="$sc_root/emptyjar"; mkdir -p "$sc_xdg_empty/himmel/statechart"
printf "JAVA='%s'\nTLA2TOOLS='%s'\n" "$(winpath "$sc_java")" "$(winpath "$sc_empty_jar")" > "$sc_xdg_empty/himmel/statechart/env"
outSCempty=$(sc_probe "$sc_xdg_empty")
echo "$outSCempty" | jq -e '.actual == "degraded" and (.detail | contains("0-byte"))' >/dev/null \
  || fail "cmd:statechart_ready: a 0-byte jar (truncated download) must read degraded (got: $outSCempty)"
echo "ok: cmd:statechart_ready — a 0-byte jar reads degraded"

echo "PASS"
