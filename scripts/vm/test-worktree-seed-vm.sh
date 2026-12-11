#!/usr/bin/env bash
# shellcheck disable=SC2015
# billed-opt-in: --billed|HIMMEL_BILLED_OK
# selector: tree-scan
#
# Usage: bash scripts/vm/test-worktree-seed-vm.sh [--billed <vm>]
#   --billed  required with a VM (or HIMMEL_BILLED_OK=1): the guest probe is a real claude -p call
#   <vm>  a himmel-ar-N / himmel-ci-N clone (never the golden image)
#   no argument: the dry shape check against stub vmsdk and guest-exec, no VM and no model call
#
# Env (test seams): HIMMEL_WT_SEED_VMSDK, HIMMEL_WT_SEED_GUEST_EXEC, HIMMEL_WT_SEED_PREFLIGHT,
#   HIMMEL_VM_LOCK_DIR, HIMMEL_WT_SEED_SNAPSHOT (default suite-ready-v4).
#
# Exit: 0 passed; 1 a check failed; 2 bad inputs; 3 lock or VM lifecycle failed; 4 the guest
# cannot run a live session (claude missing or not signed in).
set -uo pipefail

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd -- "$HERE/../.." && pwd)"
SELF="$HERE/$(basename -- "${BASH_SOURCE[0]}")"
# shellcheck disable=SC2088  # the tilde is meant literally: the GUEST shell expands it
REMOTE_DIR='~/himmel-worktree-seed-vm'
# shellcheck disable=SC2088  # as above
REMOTE_TGZ='~/himmel-worktree-seed-tree.tgz'

dry_shape() {
  local fails=0 work rc log
  pass() { echo "ok - $1"; }
  fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails + 1)); }
  work=$(mktemp -d -t wt-seed-dry.XXXXXX) || return 1
  # shellcheck disable=SC2064
  trap "rm -rf '$work'" EXIT
  HIMMEL_BILLED_OK='' bash "$SELF" himmel-ci-1 >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && pass "a VM run without the billed opt-in is refused" || fail "billed refusal" "rc=$rc"
  HIMMEL_BILLED_OK='' HIMMEL_WT_SEED_GUEST=1 bash "$SELF" "$work" >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && pass "guest mode without the billed opt-in is refused" || fail "guest billed refusal" "rc=$rc"
  bash "$SELF" --billed himmel-golden >/dev/null 2>&1; rc=$?
  [ "$rc" = 2 ] && pass "a VM name outside himmel-ar-N / himmel-ci-N is refused" || fail "vm name refusal" "rc=$rc"
  log="$work/calls"
  # shellcheck disable=SC2016  # stub bodies, written literally
  printf '#!/usr/bin/env bash\necho "vmsdk $2" >> "%s"\n' "$log" > "$work/vmsdk"
  # shellcheck disable=SC2016  # stub bodies, written literally
  printf '#!/usr/bin/env bash\necho "gx ${!#}" >> "%s"\n' "$log" > "$work/gx"
  printf '#!/usr/bin/env bash\necho PROCEED\n' > "$work/pf"
  chmod +x "$work/vmsdk" "$work/gx" "$work/pf"
  HIMMEL_WT_SEED_VMSDK="$work/vmsdk" HIMMEL_WT_SEED_GUEST_EXEC="$work/gx" HIMMEL_WT_SEED_PREFLIGHT="$work/pf" \
    HIMMEL_VM_LOCK_DIR="$work/locks" bash "$SELF" --billed himmel-ci-1 > "$work/out" 2>&1; rc=$?
  [ "$rc" = 0 ] && pass "the stubbed lifecycle exits 0" || fail "stubbed lifecycle" "rc=$rc $(tail -5 "$work/out")"
  [ "$(grep '^vmsdk' "$log" | cut -d' ' -f2 | paste -sd' ' -)" = "restore up push restore down" ] \
    && pass "restore, up, push, then restore and power off" || fail "vm lifecycle order" "$(cat "$log")"
  [ "$(grep -c 'HIMMEL_WT_SEED_GUEST=1' "$log")" = 1 ] && pass "the guest part runs once" || fail "guest part" "$(cat "$log")"
  : > "$log"
  printf '#!/usr/bin/env bash\necho SKIPPED-BANK\n' > "$work/pf"
  HIMMEL_WT_SEED_VMSDK="$work/vmsdk" HIMMEL_WT_SEED_GUEST_EXEC="$work/gx" HIMMEL_WT_SEED_PREFLIGHT="$work/pf" \
    HIMMEL_VM_LOCK_DIR="$work/locks" bash "$SELF" --billed himmel-ci-1 > "$work/out" 2>&1; rc=$?
  [ "$rc" = 3 ] && [ ! -s "$log" ] && pass "a preflight that exits 0 without PROCEED stops the run before any VM step" || fail "preflight verdict" "rc=$rc $(cat "$log")"
  echo "fails=$fails"
  [ "$fails" = 0 ]
}

if [ "${HIMMEL_WT_SEED_GUEST:-}" = 1 ]; then
  [ "${HIMMEL_BILLED_OK:-}" = 1 ] || { echo "test-worktree-seed-vm: refusing: the guest probe is a real billed model call" >&2; exit 2; }
  clone="${1:?guest mode needs the staged clone dir}"
  fails=0
  pass() { echo "ok - $1"; }
  fail() { echo "FAIL - $1${2:+: $2}"; fails=$((fails + 1)); }
  command -v jq >/dev/null 2>&1 || { echo "FAIL: jq missing on the guest" >&2; exit 1; }
  user_file="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"
  if [ -s "$user_file" ] && jq -e '(.enabledPlugins // {}) | length > 0' "$user_file" >/dev/null 2>&1; then
    echo "FAIL: this guest already has a user-scope plugin enablement" >&2
    exit 1
  fi
  conf_f="$HOME/.himmel/himmel.conf"
  if [ -s "$conf_f" ]; then echo "FAIL: this guest already has a himmel.conf" >&2; exit 1; fi
  if jq -e '(.env // {}) | has("HANDOVER_DIR") or has("LUNA_VAULT_PATH") or has("HIMMEL_REPO")' "$user_file" >/dev/null 2>&1; then
    echo "FAIL: the guest's user settings already carry a station key" >&2; exit 1
  fi
  unset HANDOVER_DIR LUNA_VAULT_PATH HIMMEL_REPO
  conf_hd="$HOME/s3-conf-handovers"; conf_vault="$HOME/s3-conf-vault"; stale_hd="$HOME/s3-stale-handovers"
  mkdir -p "$HOME/.himmel" "$conf_hd" "$conf_vault" "$stale_hd" \
    && printf 'LUNA_VAULT_PATH=%s\nHANDOVER_DIR=%s\n' "$conf_vault" "$conf_hd" > "$conf_f" \
    || { echo "FAIL: cannot write the sandbox himmel.conf" >&2; exit 1; }
  echo "himmel.conf: $(tr '\n' ' ' < "$conf_f")"
  probe_wt() {
    local label="$1" wt="$2" local_f="$2/.claude/settings.local.json"
    local marker="$HOME/worktree-seed-marker-$label" probe_out="$HOME/worktree-seed-probe-$label.jsonl" plugins
    rm -f "$marker"
    jq --arg cmd "echo \"fixture-hook \${HANDOVER_DIR:-unset}\" > $marker" \
      '.hooks.SessionStart += [{hooks: [{type: "command", command: $cmd}]}]' "$local_f" > "$local_f.tmp" && mv "$local_f.tmp" "$local_f" \
      || { echo "FAIL: cannot add the fixture hook ($label)" >&2; exit 1; }
    command -v claude >/dev/null 2>&1 || { echo "BLOCKED: claude is not on the guest PATH" >&2; exit 4; }
    # launch-profile-ok: the probe asserts which plugins the worktree itself loads, so no worker profile
    ( cd "$wt" && claude -p --output-format stream-json --verbose --permission-mode default "Reply with the single word ok." ) > "$probe_out" 2> "$HOME/worktree-seed-probe-$label.err" || true
    if ! jq -e 'select(.type == "system" and .subtype == "init")' "$probe_out" >/dev/null 2>&1; then
      echo "BLOCKED: the live session produced no init message ($label): $(head -c 400 "$HOME/worktree-seed-probe-$label.err")" >&2
      exit 4
    fi
    plugins=$(jq -c 'select(.type == "system" and .subtype == "init") | [.plugins[]? | (.name // .)]' "$probe_out" | head -1)
    echo "init plugins ($label): $plugins"
    printf '%s' "$plugins" | jq -e 'any(.[]; test("himmel-ops"))' >/dev/null 2>&1 \
      && pass "$label: the init message lists himmel-ops" || fail "$label: the init message lists himmel-ops (apply the spec's A26 fallback)" "$plugins"
    grep -q '^fixture-hook ' "$marker" 2>/dev/null && pass "$label: the fixture hook's marker appears: $(cat "$marker")" || fail "$label: the fixture hook's marker appears"
    [ "$(cat "$marker" 2>/dev/null)" = "fixture-hook $conf_hd" ] \
      && pass "$label: the marker carries the himmel.conf HANDOVER_DIR" || fail "$label: the marker carries the himmel.conf HANDOVER_DIR" "$(cat "$marker" 2>/dev/null)"
    [ "$(cat "$marker" 2>/dev/null)" != "fixture-hook $stale_hd" ] \
      && pass "$label: RED control: the stale process-env HANDOVER_DIR did not win" || fail "$label: RED control: the stale process-env HANDOVER_DIR won"
  }
  sbx=$(mktemp -d "$HOME/worktree-seed-sbx.XXXXXX") || { echo "FAIL: cannot create the sandbox folder" >&2; exit 1; }
  git -C "$sbx" init -q -b main && git -C "$sbx" config user.name t && git -C "$sbx" config user.email t@example.invalid \
    && git -C "$sbx" commit -q --allow-empty -m init || { echo "FAIL: cannot create the sandbox repo" >&2; exit 1; }
  ( cd "$sbx" && HANDOVER_DIR="$stale_hd" bash "$clone/scripts/adopt.sh" --profile core --scope project --target "$sbx" --commit-install ) > "$HOME/worktree-seed-adopt.log" 2>&1 \
    || { tail -30 "$HOME/worktree-seed-adopt.log" >&2; echo "FAIL: adopt.sh --scope project failed" >&2; exit 1; }
  ( cd "$sbx" && bash scripts/worktree.sh feat/seeded --no-install ) > "$HOME/worktree-seed-wt.log" 2>&1 \
    || { tail -30 "$HOME/worktree-seed-wt.log" >&2; echo "FAIL: the sandbox's worktree.sh failed" >&2; exit 1; }
  wt="$sbx/.claude/worktrees/feat+seeded"
  local_f="$wt/.claude/settings.local.json"
  jq -e '.statusLine.command | test("claude-hud")' "$local_f" >/dev/null 2>&1 \
    && pass "the worktree's local file carries the statusLine command" || fail "the worktree's local file carries the statusLine command"
  jq -e '[.hooks.PreToolUse[]?.hooks[].command | select(test("guardrail-skip-in-himmel"))] | length == 3' "$local_f" >/dev/null 2>&1 \
    && pass "the worktree's local file carries the trio" || fail "the worktree's local file carries the trio"
  [ "$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$sbx/.claude/settings.local.json" 2>/dev/null)" = "$conf_hd" ] \
    && pass "seeded: the sandbox's local file carries the himmel.conf HANDOVER_DIR" || fail "seeded: the sandbox's local file carries the himmel.conf HANDOVER_DIR"
  probe_wt seeded "$wt"

  sbx2=$(mktemp -d "$HOME/worktree-seed-sbx2.XXXXXX") || { echo "FAIL: cannot create the second sandbox folder" >&2; exit 1; }
  git -C "$sbx2" init -q -b main && git -C "$sbx2" config user.name t && git -C "$sbx2" config user.email t@example.invalid \
    && git -C "$sbx2" commit -q --allow-empty -m init && mkdir -p "$sbx2/.claude" \
    && printf '{"permissions":{"allow":["Bash(ls:*)"]}}\n' > "$sbx2/.claude/settings.local.json" \
    || { echo "FAIL: cannot create the grants-only sandbox" >&2; exit 1; }
  ( cd "$sbx2" && bash "$clone/scripts/adopt.sh" --profile core --scope project --target "$sbx2" --commit-install ) > "$HOME/worktree-seed-adopt2.log" 2>&1 \
    || { tail -30 "$HOME/worktree-seed-adopt2.log" >&2; echo "FAIL: the re-adopt into the grants-only sandbox failed" >&2; exit 1; }
  ( cd "$sbx2" && bash scripts/worktree.sh feat/regrant --no-install ) > "$HOME/worktree-seed-wt2.log" 2>&1 \
    || { tail -30 "$HOME/worktree-seed-wt2.log" >&2; echo "FAIL: the grants-only sandbox's worktree.sh failed" >&2; exit 1; }
  wt2="$sbx2/.claude/worktrees/feat+regrant"
  jq -e '.permissions.allow | index("Bash(ls:*)") != null' "$wt2/.claude/settings.local.json" >/dev/null 2>&1 \
    && pass "grants-only: the permission grant survived the re-adopt and the seed" || fail "grants-only: the permission grant survived the re-adopt and the seed"
  [ "$(jq -r '.env.HANDOVER_DIR // "ABSENT"' "$sbx2/.claude/settings.local.json" 2>/dev/null)" = "$conf_hd" ] \
    && pass "grants-only: the re-adopted local file carries the himmel.conf HANDOVER_DIR" || fail "grants-only: the re-adopted local file carries the himmel.conf HANDOVER_DIR"
  probe_wt grants-only "$wt2"
  [ "$fails" -eq 0 ] && { echo "RESULT: all ok"; exit 0; }
  echo "RESULT: $fails failure(s)"; exit 1
fi

[ "$#" -gt 0 ] || { dry_shape; exit $?; }

if [ "${1:-}" = --billed ]; then shift; HIMMEL_BILLED_OK=1; fi
if [ "${HIMMEL_BILLED_OK:-}" != 1 ]; then
  echo "test-worktree-seed-vm: refusing: this makes a real billed model call; pass --billed or set HIMMEL_BILLED_OK=1" >&2
  exit 2
fi
VM="${1:-}"
case "$VM" in
  himmel-ar-[0-9]|himmel-ar-[0-9][0-9]|himmel-ci-[0-9]|himmel-ci-[0-9][0-9]) ;;
  *) echo "usage: test-worktree-seed-vm.sh [--billed <vm>]  (vm: himmel-ar-N or himmel-ci-N, never the golden image)" >&2; exit 2 ;;
esac

SNAPSHOT="${HIMMEL_WT_SEED_SNAPSHOT:-suite-ready-v4}"
STAGE_PATHS=(scripts .claude docs/setup marketplace .nvmrc templates/luna-second-brain)

vmsdk() {
  if [ -n "${HIMMEL_WT_SEED_VMSDK:-}" ]; then "$HIMMEL_WT_SEED_VMSDK" "$VM" "$@"
  elif command -v uv >/dev/null 2>&1; then uv run "$REPO/scripts/lib/vmsdk.py" "$VM" "$@"
  else python3 "$REPO/scripts/lib/vmsdk.py" "$VM" "$@"; fi
}
gx() {
  if [ -n "${HIMMEL_WT_SEED_GUEST_EXEC:-}" ]; then "$HIMMEL_WT_SEED_GUEST_EXEC" "$VM" "$@"
  else bash "$REPO/scripts/vm/guest-exec.sh" "$VM" "$@"; fi
}
# shellcheck disable=SC2329  # passed to vm_guest_assert_clean as its runner
gx_run() { gx -- "$1"; }

# shellcheck source=vm-lock.sh
. "$HERE/vm-lock.sh" || { echo "test-worktree-seed-vm: cannot load vm-lock.sh" >&2; exit 3; }
# shellcheck source=../lib/vm-guest-excludes.sh
. "$REPO/scripts/lib/vm-guest-excludes.sh" || { echo "test-worktree-seed-vm: cannot load vm-guest-excludes.sh; nothing was copied" >&2; exit 3; }

TARBALL="" LOCKED=0 BOOTED=0
# shellcheck disable=SC2329  # EXIT trap
cleanup() {
  local rc=$?
  trap - EXIT
  [ -z "$TARBALL" ] || rm -f "$TARBALL"
  if [ "$BOOTED" = 1 ]; then
    vmsdk restore "$SNAPSHOT" >/dev/null 2>&1 || { echo "test-worktree-seed-vm: restore $SNAPSHOT after the run failed; $VM may be dirty" >&2; rc=3; }
    vmsdk down >/dev/null 2>&1 || { echo "test-worktree-seed-vm: could not power $VM off" >&2; rc=3; }
  fi
  [ "$LOCKED" != 1 ] || vm_lock_release "$VM"
  exit "$rc"
}
trap cleanup EXIT

vm_lock_acquire_waiting "$VM" || { echo "test-worktree-seed-vm: vm-lock for $VM is held; refusing" >&2; exit 3; }
LOCKED=1
verdict=$(bash "${HIMMEL_WT_SEED_PREFLIGHT:-$REPO/scripts/lib/usage-preflight.sh}") || { echo "test-worktree-seed-vm: usage preflight failed" >&2; exit 3; }
printf '%s\n' "$verdict"
grep -qx PROCEED <<<"$verdict" || { echo "test-worktree-seed-vm: usage preflight did not say PROCEED" >&2; exit 3; }

echo "==> worktree-seed stage: $VM @ $SNAPSHOT (worktree: $REPO)"
BOOTED=1
vmsdk restore "$SNAPSHOT" >/dev/null || { echo "test-worktree-seed-vm: restore $SNAPSHOT failed" >&2; exit 3; }
vmsdk up >/dev/null || { echo "test-worktree-seed-vm: up failed" >&2; exit 3; }

TARBALL="$(mktemp -t worktree-seed-tree.XXXXXX)" || exit 3
tar_excl=(); while IFS= read -r _x; do tar_excl+=("$_x"); done < <(vm_guest_tar_excludes)
{ git -C "$REPO" ls-files -z --cached -- "${STAGE_PATHS[@]}" \
    | while IFS= read -r -d '' _f; do [ -L "$REPO/$_f" ] || printf '%s\0' "$_f"; done; } \
  | tar -C "$REPO" "${tar_excl[@]}" -czf "$TARBALL" --null -T - \
  || { echo "test-worktree-seed-vm: could not build the stage tarball" >&2; exit 3; }
vmsdk push "$TARBALL" "$REMOTE_TGZ" >/dev/null || { echo "test-worktree-seed-vm: push failed" >&2; exit 3; }
gx -- "rm -rf $REMOTE_DIR && mkdir -p $REMOTE_DIR && tar -xzf $REMOTE_TGZ -C $REMOTE_DIR && rm -f $REMOTE_TGZ" >/dev/null \
  || { echo "test-worktree-seed-vm: could not unpack the tree on $VM" >&2; exit 3; }
vm_guest_assert_clean gx_run "$REMOTE_DIR" full || exit 3

gx --timeout 1800 -- "HIMMEL_WT_SEED_GUEST=1 HIMMEL_BILLED_OK=1 bash $REMOTE_DIR/scripts/vm/test-worktree-seed-vm.sh $REMOTE_DIR"
rc=$?
if [ "$rc" -eq 0 ]; then echo "==> worktree-seed stage PASSED"; else echo "==> worktree-seed stage FAILED (rc=$rc)" >&2; fi
exit "$rc"
