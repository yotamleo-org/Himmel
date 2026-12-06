#!/usr/bin/env bash
# test-trust-clean-checkout.sh: `himmelctl trust on|status|off` succeed in a
# clean himmel checkout.
#
# WHY: wire-trust-hooks.mjs fails closed on two preconditions: (1) no entry
# may MIX a shadow-ledger command with other hooks, (2) the settings file must
# round-trip byte-for-byte through its fixed 2-space serializer, or `--off`
# could not restore it. Both guards are correct; the bug was that the TRACKED
# .claude/settings.json tripped both, so a documented top-level verb returned
# rc=1 out of the box (found by the v1 Linux matrix). This suite
# pins the shipped file to both preconditions, then proves the round trip on a
# scratch copy: off; on->off round-trips the unwired baseline byte-for-byte.
set -uo pipefail

# shellcheck source=_hermetic-home.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/_hermetic-home.sh"

root="$(git rev-parse --show-toplevel)"
root_w="$(winpath "$root")"
node_bin="${NODE_BIN:-node}"
wizard="$root/scripts/himmelctl/bin.js"
settings="$root/.claude/settings.json"
settings_w="$(winpath "$settings")"
work=$(mktemp -d "${TMPDIR:-/tmp}/trust-clean-checkout.XXXXXX") || { echo "FAIL - mktemp -d failed"; exit 1; }
trap 'rm -rf "$work"' EXIT
fail=0

is_settings_tracked() {
  local dir="$1" path="$2" in_index in_head rc
  command -v git >/dev/null 2>&1 || { echo unknown; return; }
  git -C "$dir" rev-parse --is-inside-work-tree >/dev/null 2>&1 || { echo unknown; return; }

  if git -C "$dir" ls-files --error-unmatch "$path" >/dev/null 2>&1; then
    in_index=yes
  else
    rc=$?
    if [ "$rc" -eq 1 ]; then in_index=no; else in_index=unknown; fi
  fi

  if git -C "$dir" rev-parse --verify -q HEAD >/dev/null 2>&1; then
    if git -C "$dir" rev-parse --verify -q "HEAD:$path" >/dev/null 2>&1; then
      in_head=yes
    else
      rc=$?
      if [ "$rc" -eq 1 ]; then in_head=no; else in_head=unknown; fi
    fi
  else
    rc=$?
    if [ "$rc" -eq 1 ]; then in_head=unborn; else in_head=unknown; fi
  fi

  if [ "$in_index" = yes ] || [ "$in_head" = yes ]; then
    echo tracked
  elif [ "$in_index" = no ] && { [ "$in_head" = no ] || [ "$in_head" = unborn ]; }; then
    echo untracked
  else
    echo unknown
  fi
}

if [ ! -f "$settings" ]; then
  if [ "$(is_settings_tracked "$root" .claude/settings.json)" = untracked ]; then
    echo "[SKIP] test-trust-clean-checkout.sh — no tracked .claude/settings.json at $settings (PRIVATE_PATHS entry in scripts/lib/public-clone-paths.sh; the public mirror deliberately omits the operator's live hook wiring, so this suite has no shipped settings file to pin or round-trip)."
    exit 0
  fi
  echo "FAIL - .claude/settings.json is tracked (or its tracked-ness could not be confirmed) at $settings but missing from the working tree - this is a broken or dirty checkout, not the public-mirror omission (PRIVATE_PATHS only omits the file from the PUBLIC clone; a private checkout's git history always carries it). Restore it, e.g. 'git checkout -- .claude/settings.json', before re-running this suite." >&2
  exit 1
fi

cp "$settings" "$work/original.json"
trap 'cmp -s "$settings" "$work/original.json" || cp "$work/original.json" "$settings"; rm -rf "$work"' EXIT

mkdir -p "$work/ledger"
HIMMEL_TRUST_LEDGER_DIR="$(winpath "$work/ledger")"
export HIMMEL_TRUST_LEDGER_DIR

cache="$work/himmelctl-cache"
mkdir -p "$cache"

# shellcheck disable=SC2016
mixed=$("$node_bin" -e '
  const s = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"));
  const out = [];
  for (const [ev, list] of Object.entries(s.hooks || {})) {
    (list || []).forEach((e, i) => {
      const inner = (e && e.hooks) || [];
      const ledger = inner.filter(h => typeof h.command === "string" && h.command.includes("/scripts/trust/shadow-ledger.mjs"));
      if (ledger.length && inner.length > 1) out.push(`hooks.${ev}[${i}]`);
    });
  }
  process.stdout.write(out.join(" "));
' "$settings_w")
if [ -n "$mixed" ]; then
  echo "FAIL - tracked settings.json mixes a shadow-ledger command with other hooks in: $mixed"
  fail=1
fi

# shellcheck disable=SC2016
if ! "$node_bin" -e '
  const fs = require("fs");
  const raw = fs.readFileSync(process.argv[1], "utf8");
  const re = JSON.stringify(JSON.parse(raw), null, 2) + "\n";
  if (raw !== re) {
    const a = raw.split("\n"), b = re.split("\n");
    for (let i = 0; i < Math.max(a.length, b.length); i++) {
      if (a[i] !== b[i]) { console.error(`first divergence at line ${i + 1}: ${JSON.stringify(a[i])}`); break; }
    }
    process.exit(1);
  }
' "$settings_w"; then
  echo "FAIL - tracked settings.json does not round-trip byte-for-byte through the 2-space serializer"
  fail=1
fi

out=$(HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache/luna-config.json")" CLAUDE_PROJECT_DIR="$root_w" HIMMELCTL_REPO_ROOT="$root_w" "$node_bin" "$wizard" trust status 2>&1)
rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL - himmelctl trust status exited $rc in a clean checkout:"
  printf '%s\n' "$out" | sed 's/^/  /'
  fail=1
fi
cmp -s "$settings" "$work/original.json" \
  || { echo "FAIL - trust status modified the tracked settings.json (--check must write nothing); restored from snapshot"; cp "$work/original.json" "$settings"; fail=1; }

proj="$work/proj"
proj_w="$(winpath "$proj")"
mkdir -p "$proj/.claude" "$proj/scripts/trust"
cp "$settings" "$proj/.claude/settings.json"
cp "$root"/scripts/trust/*.mjs "$proj/scripts/trust/"

out=$(HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache/luna-config.json")" CLAUDE_PROJECT_DIR="$proj_w" HIMMELCTL_REPO_ROOT="$root_w" "$node_bin" "$wizard" trust off 2>&1)
rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL - himmelctl trust off exited $rc on a copy of the shipped settings:"
  printf '%s\n' "$out" | sed 's/^/  /'
  fail=1
fi
if cmp -s "$work/original.json" "$proj/.claude/settings.json"; then
  echo "FAIL - trust off made no change to the shipped settings.json (nothing was unwired)"
  fail=1
fi
cp "$proj/.claude/settings.json" "$work/unwired.json"

out=$(HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache/luna-config.json")" CLAUDE_PROJECT_DIR="$proj_w" HIMMELCTL_REPO_ROOT="$root_w" "$node_bin" "$wizard" trust on 2>&1)
rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL - himmelctl trust on exited $rc after trust off:"
  printf '%s\n' "$out" | sed 's/^/  /'
  fail=1
fi
if cmp -s "$work/unwired.json" "$proj/.claude/settings.json"; then
  echo "FAIL - trust on made no change to the unwired settings.json (nothing was wired)"
  fail=1
fi

out=$(HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache/luna-config.json")" CLAUDE_PROJECT_DIR="$proj_w" HIMMELCTL_REPO_ROOT="$root_w" "$node_bin" "$wizard" trust off 2>&1)
rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL - himmelctl trust off exited $rc after trust on:"
  printf '%s\n' "$out" | sed 's/^/  /'
  fail=1
fi
if ! cmp -s "$work/unwired.json" "$proj/.claude/settings.json"; then
  echo "FAIL - trust on -> off did not restore the unwired baseline byte-for-byte"
  fail=1
fi
if ! cmp -s "$settings" "$work/original.json"; then
  echo "FAIL - the tracked settings.json was modified by the suite (must never be written); restored from snapshot"
  cp "$work/original.json" "$settings"
  fail=1
fi

adopted="$work/adopted"
adopted_w="$(winpath "$adopted")"
mkdir -p "$adopted/.claude"
printf '{}\n' > "$adopted/.claude/settings.json"
cp "$adopted/.claude/settings.json" "$work/adopted-original.json"
for verb in on status off; do
  out=$(HIMMELCTL_CACHE_DIR="$(winpath "$cache")" HIMMEL_LUNA_CONFIG_PATH="$(winpath "$cache/luna-config.json")" CLAUDE_PROJECT_DIR="$adopted_w" HIMMELCTL_REPO_ROOT="$root_w" "$node_bin" "$wizard" trust "$verb" 2>&1)
  rc=$?
  expected_rc=0
  [ "$verb" = on ] && expected_rc=1
  if [ "$rc" -ne "$expected_rc" ]; then
    echo "FAIL - adopted project trust $verb exited $rc (expected $expected_rc)"
    fail=1
  fi
  if [ "$verb" != off ]; then
    for message in 'not part of the portable core yet' 'is a follow-up' 'himmel checkout'; do
      if ! grep -qF "$message" <<< "$out"; then
        echo "FAIL - adopted project trust $verb omits: $message"
        fail=1
      fi
    done
  fi
  if ! cmp -s "$work/adopted-original.json" "$adopted/.claude/settings.json"; then
    echo "FAIL - adopted project trust $verb modified settings"
    fail=1
  fi
done

[ "$fail" -eq 0 ] || exit 1
echo "ok - shipped .claude/settings.json satisfies both trust preconditions; trust status rc=0; off; on->off round-trips the unwired baseline byte-for-byte"
