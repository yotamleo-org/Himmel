# shellcheck shell=bash
# shellcheck disable=SC2034 # the suites that source this read what it assigns
# scripts/lib/adopt-test-fixture.sh — the fixture scripts/test-adopt.sh and the
# scripts/test-adopt-{features,hooks-chain,hooks-gates,provenance,wizard}.sh suites
# all source: helpers, the throwaway $work dir,
# the stubbed claude, the hermetic PATH
# and the state the adopt.sh scenarios share (base_home, pchome, the pre-commit
# stub in pcbin, native_free_path). Sourced by a suite that has already run
# `set -euo pipefail`; it runs no scenario of its own.

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this file's
# `set -o pipefail`: grep -q exits the instant it matches, the producer
# then takes SIGPIPE writing the remainder, and pipefail reports the
# PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input. A here-string is not a pipeline,
# so the status is grep's own verdict alone.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

dir_is_empty() {
  local d="$1" f
  for f in "$d"/* "$d"/.[!.]* "$d"/..?*; do
    { [ -e "$f" ] || [ -L "$f" ]; } || continue
    return 1
  done
  return 0
}

live_repo_root=$(git rev-parse --show-toplevel)
[ -f "$live_repo_root/scripts/adopt.sh" ] || { echo "FAIL: $live_repo_root/scripts/adopt.sh not found" >&2; exit 1; }
command -v jq >/dev/null 2>&1 || { echo "FAIL: jq required" >&2; exit 1; }

fail() { echo "FAIL: $1" >&2; exit 1; }

norm() { jq -rn --arg v "$1" '$v'; }

work=$(mktemp -d) || exit 1 # prim-ok: test fixture shared by the adopt suites, cleaned by the trap below
export HIMMEL_PROVENANCE_DIR="$work/prov"
cleanup() { rm -rf "$work"; }
trap cleanup EXIT

# shellcheck disable=SC1091
. "$live_repo_root/scripts/lib/git-clean.sh"
repo_root="$work/repo"; mkdir -p "$repo_root"
( cd "$live_repo_root" && git_clean ls-files -z --cached --others --exclude-standard \
    | while IFS= read -r -d '' _f; do
        if [ -e "$_f" ] || [ -L "$_f" ]; then printf '%s\0' "$_f"; fi
      done \
    | python3 -c 'import os, shutil, sys
dst = sys.argv[1]
for rel in sys.stdin.buffer.read().split(b"\0"):
    if not rel:
        continue
    rel = os.fsdecode(rel)
    out = os.path.join(dst, rel)
    os.makedirs(os.path.dirname(out), exist_ok=True)
    if os.path.islink(rel):
        os.symlink(os.readlink(rel), out)
    elif os.path.isdir(rel):
        os.makedirs(out, exist_ok=True)
    else:
        shutil.copy2(rel, out)' "$repo_root" ) \
  || fail "fixture: copying the repo into the private repo copy failed"
git_clean -C "$repo_root" init -q >/dev/null 2>&1 || fail "fixture: git init of the private repo copy failed"
git_clean -C "$repo_root" add -A >/dev/null 2>&1 || fail "fixture: git add of the private repo copy failed"
adopt="$repo_root/scripts/adopt.sh"
real_jira_dist="$repo_root/scripts/jira/dist"
real_jira_node_modules="$repo_root/scripts/jira/node_modules"
rm -rf "$real_jira_dist" "$real_jira_node_modules"

mkdir -p "$work/bin"
cat > "$work/bin/claude" <<STUB
#!/usr/bin/env bash
[ "\${1:-}" != --version ] || { echo "2.1.357 (Claude Code)"; exit 0; }
if [ "\$1" = "plugin" ]; then
  if [ "\$2" = "list" ]; then
    jq -r '.enabledPlugins | keys[]' "$repo_root/docs/setup/settings-template.json"
    cat "$work/plugins-installed" 2>/dev/null
  elif [ "\$2" = "install" ]; then
    printf '%s\\n' "\$3" >> "$work/plugins-installed"
  fi
fi
exit 0
STUB
chmod +x "$work/bin/claude"

# shellcheck source=lib/hermetic-path.sh
# shellcheck disable=SC1091
. "$repo_root/scripts/lib/hermetic-path.sh"

for _tool in bash git jq python3 grep sed cat cp mv rm ln mkdir chmod diff wc tr head tail basename dirname mktemp dd sort cut xargs; do
  link_hermetic_tool "$_tool"
done
for _tool in date stat uname id awk cmp find tar ls rmdir; do
  link_hermetic_tool "$_tool"
done
if command -v gitleaks >/dev/null 2>&1; then link_hermetic_tool gitleaks; fi
if command -v sha256sum >/dev/null 2>&1; then link_hermetic_tool sha256sum; else link_hermetic_tool shasum; fi

[ -f "$work/bin/bash" ] || fail "link_hermetic_tool self-test: bash stub was not created"

ut="$work/ut-link"; mkdir -p "$ut/bin" "$ut/stub"
printf '#!/bin/sh\nexit 1\n' > "$ut/stub/ln"; chmod +x "$ut/stub/ln"

PATH="$ut/stub:$PATH" link_hermetic_tool jq "$ut/bin"
[ -f "$ut/bin/jq" ] || fail "link_hermetic_tool self-test: wrapper-fallback did not create jq wrapper"
[ -x "$ut/bin/jq" ] || fail "link_hermetic_tool self-test: jq wrapper is not executable"
"$ut/bin/jq" --version >/dev/null 2>&1 || fail "link_hermetic_tool self-test: jq wrapper does not proxy correctly"

fallback_path="$ut/stub:$PATH"
if [ "$(uname -s)" = Darwin ]; then
  mkdir -p "$ut/src"; printf '#!/bin/sh\necho ok\n' > "$ut/src/bash"; chmod +x "$ut/src/bash"
  fallback_path="$ut/stub:$ut/src:$PATH"
fi
PATH="$fallback_path" link_hermetic_tool bash "$ut/bin"
[ -f "$ut/bin/bash" ] || fail "link_hermetic_tool self-test: bash copy-fallback did not create bash"
[ -x "$ut/bin/bash" ] || fail "link_hermetic_tool self-test: bash copy is not executable"
[ "$("$ut/bin/bash" -c 'echo ok')" = "ok" ] || fail "link_hermetic_tool self-test: bash copy-fallback produced a non-working bash"
echo "ok: link_hermetic_tool self-test passed under forced ln failure"

real_python3=$(command -v python3)
rm -f "$work/bin/python3"
cat > "$work/bin/python3" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "-m" ] && [ "\$2" = "pip" ]; then
  echo 'pip unavailable in offline test fixture' >&2
  exit 1
fi
exec "$real_python3" "\$@"
STUB
chmod +x "$work/bin/python3"

export CLAUDE_CONFIG_DIR="$work/claude-config"

saved_path="$PATH"
qmd_free_path=$(scrub_path "$PATH" qmd bun npm node uv pipx)
export PATH="$work/bin:$qmd_free_path"

qmd_boot_iso="$work/qmd-boot-iso"; mkdir -p "$qmd_boot_iso"
# shellcheck disable=SC2016 # the stub expands its own args at ITS run time
printf '#!/usr/bin/env bash\necho "$*" >> "%s/systemctl.calls"\nexit 0\n' "$qmd_boot_iso" > "$qmd_boot_iso/systemctl"
chmod +x "$qmd_boot_iso/systemctl"
export QMD_SYSTEMCTL="$qmd_boot_iso/systemctl" QMD_UNIT_DIR="$qmd_boot_iso/units" QMD_DAEMON_OFF_FLAG="$qmd_boot_iso/qmd-daemon.off"  # t13b-ok: points the off flag at the temp dir, starts nothing
PATH="$work/bin" command -v bash >/dev/null 2>&1 \
  || fail "hermetic stub dir must provide bash even if every scrubbed dir is removed"
for _tool in qmd bun npm node uv pipx; do
  if command -v "$_tool" >/dev/null 2>&1; then
    fail "hermetic PATH leaked $_tool: $(command -v "$_tool")"
  fi
done

base_home="$work/home-base"; mkdir -p "$base_home"
export HOME="$base_home" HIMMEL_POLICY_FOLLOWS_HOME=1
unset HIMMEL_LUNA_CONFIG_PATH
pcbin="$work/pcbin"; mkdir -p "$pcbin"
pchome="$work/pchome"; mkdir -p "$pchome"
cat > "$pcbin/pre-commit" <<STUB
#!/usr/bin/env bash
echo "\$*" >> "$work/pre-commit.argv"
exit 0
STUB
chmod +x "$pcbin/pre-commit"
native_free_path=$(scrub_path "$qmd_free_path" pre-commit uv pipx)
