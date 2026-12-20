#!/usr/bin/env bash
# test-adopt-features.sh — the native git-gate placement scenarios of the adopt.sh smoke tests.
# The adopt.sh smoke tests live in several suites so
# each stays well under the runner's per-suite time cap. Same fixture
# (scripts/lib/adopt-test-fixture.sh): stubs `claude` on PATH, throwaway temp
# dirs, a fake HOME.
#
# Covers the native git-gate placement scenarios: foreign, backed-up and symlinked
# hooks, the hooksPath refusals and the worktree default. The chained-hook,
# plugin-failure, provenance and wizard scenarios moved out so
# no shard is bounded by this one suite.

# shellcheck disable=SC2154 # the fixture, sourced below, assigns work/adopt/pchome and the rest
set -euo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"


crtarget1="$work/cr2771-foreign"; crbin1="$work/cr2771-foreign-bin"
mkdir -p "$crtarget1" "$crbin1"
HOME="$pchome" git -C "$crtarget1" init -q
mkdir -p "$crtarget1/.git/hooks"
foreign_hook_content='#!/usr/bin/env bash
echo "ADOPTER OWN HOOK -- do not clobber me"
'
printf '%s' "$foreign_hook_content" > "$crtarget1/.git/hooks/commit-msg"
chmod +x "$crtarget1/.git/hooks/commit-msg"
set +e
out=$(PATH="$crbin1:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget1" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "CR foreign-hook: adopt exited $rc: $out"
[ -x "$crtarget1/.git/hooks/commit-msg" ] || fail "CR foreign-hook: native commit-msg hook absent"
grepq "$(cat "$crtarget1/.git/hooks/commit-msg")" '# native invariant gate' \
  || fail "CR foreign-hook: native hook was not written in place of the foreign one"
[ -f "$crtarget1/.git/hooks/commit-msg.himmel-backup" ] \
  || fail "CR foreign-hook: no backup of the adopter's original hook"
diff <(printf '%s' "$foreign_hook_content") "$crtarget1/.git/hooks/commit-msg.himmel-backup" >/dev/null \
  || fail "CR foreign-hook: backup content does not match the original byte-for-byte"
grepq "$out" 'backed up to commit-msg.himmel-backup' \
  || fail "CR foreign-hook: missing the backup progress message"
echo "ok: CR foreign-hook is preserved as commit-msg.himmel-backup"

crtarget2="$work/cr2771-idempotent"; crbin2="$work/cr2771-idempotent-bin"
mkdir -p "$crtarget2" "$crbin2"
HOME="$pchome" git -C "$crtarget2" init -q
set +e
out=$(PATH="$crbin2:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget2" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "CR idempotent (run 1): adopt exited $rc: $out"
[ -x "$crtarget2/.git/hooks/commit-msg" ] || fail "CR idempotent (run 1): native hook absent"
[ ! -e "$crtarget2/.git/hooks/commit-msg.himmel-backup" ] \
  || fail "CR idempotent (run 1): unexpected backup on a clean target"
set +e
out2=$(PATH="$crbin2:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget2" 2>&1); rc2=$?
set -e
[ "$rc2" -eq 0 ] || fail "CR idempotent (run 2): adopt exited $rc2: $out2"
[ -x "$crtarget2/.git/hooks/commit-msg" ] || fail "CR idempotent (run 2): native hook absent"
[ ! -e "$crtarget2/.git/hooks/commit-msg.himmel-backup" ] \
  || fail "CR idempotent (run 2): re-adopt backed up its OWN previously-placed hook"
echo "ok: CR idempotent re-adopt creates no spurious backup"

crtarget3="$work/cr2771-hookspath"; crbin3="$work/cr2771-hookspath-bin"
croutside3="$work/cr2771-hookspath-outside"
mkdir -p "$crtarget3" "$crbin3" "$croutside3"
HOME="$pchome" git -C "$crtarget3" init -q
HOME="$pchome" git -C "$crtarget3" config core.hooksPath "$croutside3"
set +e
out=$(PATH="$crbin3:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget3" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "CR hookspath-outside: adopt exited 0 with a shared/outside hooksPath"
grepq "$out" 'git gate hooks — FAILED (native:' \
  || fail "CR hookspath-outside: missing the FAILED summary line"
grepq "$out" 'core.hooksPath' \
  || fail "CR hookspath-outside: FAILED line does not name core.hooksPath"
dir_is_empty "$croutside3" \
  || fail "CR hookspath-outside: a hook was written into the outside hooksPath dir"
echo "ok: CR hookspath-outside refuses to write into a shared/absolute hooksPath"

crtarget4="$work/cr2771-backup-exists"; crbin4="$work/cr2771-backup-exists-bin"
mkdir -p "$crtarget4" "$crbin4"
HOME="$pchome" git -C "$crtarget4" init -q
mkdir -p "$crtarget4/.git/hooks"
prior_backup_content='#!/usr/bin/env bash
echo "THE ADOPTERS REAL ORIGINAL -- never destroy me"
'
printf '%s' "$foreign_hook_content" > "$crtarget4/.git/hooks/commit-msg"
chmod +x "$crtarget4/.git/hooks/commit-msg"
printf '%s' "$prior_backup_content" > "$crtarget4/.git/hooks/commit-msg.himmel-backup"
set +e
out=$(PATH="$crbin4:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget4" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "CR backup-exists: adopt exited 0 over an existing backup"
grepq "$out" 'already exists' \
  || fail "CR backup-exists: FAILED line does not name the existing backup"
diff <(printf '%s' "$prior_backup_content") "$crtarget4/.git/hooks/commit-msg.himmel-backup" >/dev/null \
  || fail "CR backup-exists: the adopter's prior backup was overwritten"
echo "ok: CR backup-exists refuses rather than destroying the prior backup"

crrelbase="$work/cr2771-relbase"; crbin5="$work/cr2771-relbase-bin"
mkdir -p "$crrelbase/reltarget" "$crbin5"
HOME="$pchome" git -C "$crrelbase/reltarget" init -q
set +e
out=$( cd "$crrelbase" && PATH="$crbin5:$work/bin:$native_free_path" HOME="$pchome" \
  bash "$adopt" --profile core --scope project --target reltarget 2>&1 ); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "CR relative-target: adopt exited $rc: $out"
[ -x "$crrelbase/reltarget/.git/hooks/commit-msg" ] \
  || fail "CR relative-target: native commit-msg hook absent"
grepq "$(cat "$crrelbase/reltarget/.git/hooks/commit-msg")" '# native invariant gate' \
  || fail "CR relative-target: hook is not the native gate"
echo "ok: CR relative-target still places the native gate"

crtarget6="$work/cr2771r2-symlink"; crbin6="$work/cr2771r2-symlink-bin"
croutside6="$work/cr2771r2-symlink-outside"
mkdir -p "$crtarget6" "$crbin6" "$croutside6"
HOME="$pchome" git -C "$crtarget6" init -q
ln -s "$croutside6" "$crtarget6/hookslink"
HOME="$pchome" git -C "$crtarget6" config core.hooksPath hookslink
set +e
out=$(PATH="$crbin6:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget6" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "CR2 symlink-escape: adopt exited 0 with a hooksPath symlinked outside the target"
grepq "$out" 'git gate hooks — FAILED (native:' \
  || fail "CR2 symlink-escape: missing the FAILED summary line"
grepq "$out" 'core.hooksPath' \
  || fail "CR2 symlink-escape: FAILED line does not name core.hooksPath"
dir_is_empty "$croutside6" \
  || fail "CR2 symlink-escape: a hook was written through the symlink into the outside dir"
echo "ok: CR2 symlink-escape refuses a hooksPath symlinked outside the target"

crtarget10="$work/cr2771r3-dotdot"; crbin10="$work/cr2771r3-dotdot-bin"
croutside10="$work/cr2771r3-dotdot-outside"
mkdir -p "$crtarget10" "$crbin10" "$croutside10"
HOME="$pchome" git -C "$crtarget10" init -q
HOME="$pchome" git -C "$crtarget10" config core.hooksPath 'new/../../cr2771r3-dotdot-outside'
set +e
out=$(PATH="$crbin10:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget10" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "CR3 dotdot-escape: adopt exited 0 with an unfolded ../.. hooksPath escaping the target"
grepq "$out" 'git gate hooks — FAILED (native:' \
  || fail "CR3 dotdot-escape: missing the FAILED summary line"
grepq "$out" 'core.hooksPath' \
  || fail "CR3 dotdot-escape: FAILED line does not name core.hooksPath"
dir_is_empty "$croutside10" \
  || fail "CR3 dotdot-escape: a hook was written through the unfolded ../.. into the outside dir"
echo "ok: CR3 dotdot-escape refuses a hooksPath whose unfolded ../.. tail escapes the target"

crtarget11="$work/cr2771r4-dotdot-symlink"; crbin11="$work/cr2771r4-dotdot-symlink-bin"
croutside11="$work/cr2771r4-dotdot-symlink-outside"
mkdir -p "$crtarget11" "$crbin11" "$croutside11"
HOME="$pchome" git -C "$crtarget11" init -q
ln -s "$croutside11" "$crtarget11/hookslink"
HOME="$pchome" git -C "$crtarget11" config core.hooksPath 'new/../hookslink'
set +e
out=$(PATH="$crbin11:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget11" 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "CR4 dotdot-symlink-escape: adopt exited 0 with a folded ../<symlink> hooksPath escaping the target"
grepq "$out" 'git gate hooks — FAILED (native:' \
  || fail "CR4 dotdot-symlink-escape: missing the FAILED summary line"
grepq "$out" 'core.hooksPath' \
  || fail "CR4 dotdot-symlink-escape: FAILED line does not name core.hooksPath"
dir_is_empty "$croutside11" \
  || fail "CR4 dotdot-symlink-escape: a hook was written through the re-exposed symlink into the outside dir"
echo "ok: CR4 dotdot-symlink-escape refuses a hooksPath whose ../ fold re-exposes a symlink out of the target"

crprimary12="$work/cr2771r5-worktree-primary"; crwt12="$work/cr2771r5-worktree-wt"
crbin12="$work/cr2771r5-worktree-bin"
mkdir -p "$crprimary12" "$crbin12"
HOME="$pchome" git -C "$crprimary12" init -q
HOME="$pchome" git -C "$crprimary12" config user.name 'Native Test'
HOME="$pchome" git -C "$crprimary12" config user.email 'native@example.invalid'
HOME="$pchome" git -C "$crprimary12" -c commit.gpgsign=false commit -q --allow-empty \
  -m 'test: ACME-2771 [#2771] worktree-default primary commit'
HOME="$pchome" git -C "$crprimary12" worktree add -q "$crwt12" -b cr2771r5-worktree-branch
effective_hooks_dir12=$(HOME="$pchome" git -C "$crwt12" rev-parse --git-path hooks)
case "$effective_hooks_dir12" in
  /*) : ;;
  *) effective_hooks_dir12="$crwt12/$effective_hooks_dir12" ;;
esac
set +e
out=$(PATH="$crbin12:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crwt12" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] \
  || fail "CR5 worktree-default: adopt exited $rc on an ordinary linked worktree with core.hooksPath unset: $out"
grepq "$out" 'git gate hooks — placed (native' \
  || fail "CR5 worktree-default: missing the native placed summary line: $out"
for hook in commit-msg pre-commit pre-push; do
  [ -x "$effective_hooks_dir12/$hook" ] \
    || fail "CR5 worktree-default: $hook absent/non-executable in the worktree's effective hooks dir ($effective_hooks_dir12)"
done
echo "ok: CR5 worktree-default: adopt gates an ordinary linked worktree with core.hooksPath unset"

crtarget13="$work/cr2771r5-symlink-dangling"; crbin13="$work/cr2771r5-symlink-dangling-bin"
croutside13="$work/cr2771r5-symlink-dangling-outside"
mkdir -p "$crtarget13" "$crbin13" "$croutside13"
HOME="$pchome" git -C "$crtarget13" init -q
mkdir -p "$crtarget13/.git/hooks"
ln -s "$croutside13/pwned" "$crtarget13/.git/hooks/commit-msg"
set +e
out=$(PATH="$crbin13:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget13" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] \
  || fail "CR5 symlink-dangling: adopt exited $rc: $out"
dir_is_empty "$croutside13" \
  || fail "CR5 symlink-dangling: a file was created outside the target through the dangling symlink"
[ -f "$crtarget13/.git/hooks/commit-msg" ] \
  || fail "CR5 symlink-dangling: hooks-dir entry is not a regular file after adopt"
[ ! -L "$crtarget13/.git/hooks/commit-msg" ] \
  || fail "CR5 symlink-dangling: hooks-dir entry is still a symlink after adopt"
grepq "$(cat "$crtarget13/.git/hooks/commit-msg")" '# native invariant gate' \
  || fail "CR5 symlink-dangling: replacement entry is not the native gate"
echo "ok: CR5 symlink-dangling: a dangling hook symlink is backed up (not followed) and replaced with a real file"

crtarget14="$work/cr2771r5-symlink-marker"; crbin14="$work/cr2771r5-symlink-marker-bin"
croutside14="$work/cr2771r5-symlink-marker-outside.sh"
mkdir -p "$crtarget14" "$crbin14"
HOME="$pchome" git -C "$crtarget14" init -q
mkdir -p "$crtarget14/.git/hooks"
sentinel14='echo "SENTINEL cr2771r5-symlink-marker: outside file must not be truncated"'
markerline14="$(sed -n "s/^ *marker='\(# native invariant gate;.*\)'$/\1/p" "$adopt")"
cat > "$croutside14" <<OUTSIDEHOOK
#!/usr/bin/env bash
$markerline14
$sentinel14
OUTSIDEHOOK
chmod +x "$croutside14"
ln -s "$croutside14" "$crtarget14/.git/hooks/commit-msg"
set +e
out=$(PATH="$crbin14:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crtarget14" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] \
  || fail "CR5 symlink-marker: adopt exited $rc: $out"
grepq "$(cat "$croutside14")" -F "$sentinel14" \
  || fail "CR5 symlink-marker: outside file was truncated (sentinel line missing)"
[ -f "$crtarget14/.git/hooks/commit-msg" ] \
  || fail "CR5 symlink-marker: hooks-dir entry is not a regular file after adopt"
[ ! -L "$crtarget14/.git/hooks/commit-msg" ] \
  || fail "CR5 symlink-marker: hooks-dir entry is still a symlink after adopt"
echo "ok: CR5 symlink-marker: a symlink to a marker-bearing outside file is backed up (not followed) and replaced with a real file"

crprimary15="$work/cr2771r6-worktree-primary"; crwt15="$work/cr2771r6-worktree-wt"
crbin15="$work/cr2771r6-worktree-bin"
mkdir -p "$crprimary15" "$crbin15"
HOME="$pchome" git -C "$crprimary15" init -q
HOME="$pchome" git -C "$crprimary15" config user.name 'Native Test'
HOME="$pchome" git -C "$crprimary15" config user.email 'native@example.invalid'
HOME="$pchome" git -C "$crprimary15" -c commit.gpgsign=false commit -q --allow-empty \
  -m 'test: ACME-2771 [#2771] worktree-primary-gate primary commit'
HOME="$pchome" git -C "$crprimary15" worktree add -q "$crwt15" -b cr2771r6-worktree-branch
set +e
out=$(PATH="$crbin15:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
  --profile core --scope project --target "$crwt15" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] \
  || fail "CR6 worktree-primary-gate: adopt exited $rc against the linked worktree: $out"

msgfile15="$work/cr2771r6-valid.msg"
printf 'test: ACME-2771 [#2771] worktree-primary-gate valid message\n' > "$msgfile15"
set +e
pout15=$( cd "$crprimary15" && HOME="$pchome" bash .git/hooks/commit-msg "$msgfile15" 2>&1 ); prc15=$?
set -e
[ "$prc15" -eq 0 ] \
  || fail "CR6 worktree-primary-gate: PRIMARY's commit-msg dispatcher rejected a valid ticketed message (rc=$prc15): $pout15"
grepq "$pout15" 'No such file or directory' \
  && fail "CR6 worktree-primary-gate: PRIMARY's dispatcher hit the missing-script error: $pout15"

msgfile15b="$work/cr2771r6-noticket.msg"
printf 'no ticket here at all\n' > "$msgfile15b"
set +e
pout15b=$( cd "$crprimary15" && HOME="$pchome" bash .git/hooks/commit-msg "$msgfile15b" 2>&1 ); prc15b=$?
set -e
[ "$prc15b" -ne 0 ] \
  || fail "CR6 worktree-primary-gate: an unticketed message exited 0 in the PRIMARY -- the gate did not actually run: $pout15b"
echo "ok: CR6 worktree-primary-gate: the PRIMARY checkout's shared dispatcher finds its payload copy and genuinely gates"

cr2771r6dirempty="$work/cr2771r6-dir-is-empty-dangling"
mkdir -p "$cr2771r6dirempty/dangling-holder" "$cr2771r6dirempty/plain-empty"
ln -s "$cr2771r6dirempty/plain-empty/nonexistent-target" "$cr2771r6dirempty/dangling-holder/dangling"
if dir_is_empty "$cr2771r6dirempty/dangling-holder"; then
  fail "CR6 dir-is-empty-dangling: dir_is_empty reported a directory containing only a dangling symlink as empty"
fi
dir_is_empty "$cr2771r6dirempty/plain-empty" \
  || fail "CR6 dir-is-empty-dangling: dir_is_empty reported a genuinely empty directory as non-empty"
echo "ok: CR6 dir-is-empty-dangling: dir_is_empty sees a dangling symlink as an occupied entry and a genuinely empty dir as empty"

rrbin="$work/rr9265-bin"; mkdir -p "$rrbin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$rrbin/bun"
cat > "$rrbin/qmd" <<'STUB'
#!/usr/bin/env bash
if [ "$1" = "pull" ] && [ "${RR_STUB_MODEL:-0}" = "1" ]; then
  mkdir -p "$HOME/.cache/qmd/models"
  : > "$HOME/.cache/qmd/models/hf_ggml-org_qwen3-reranker-0.6b-q8_0.gguf"
fi
exit 0
STUB
cat > "$rrbin/git" <<STUB
#!/usr/bin/env bash
[ "\$1" = "clone" ] && exit 1
exec "$(command -v git)" "\$@"
STUB
chmod +x "$rrbin/bun" "$rrbin/qmd" "$rrbin/git"
rr_run() {
  local tag="$1" stub_model="$2" rerank_val="${3:-}"
  local h="$work/rr9265-home-$tag" t="$work/rr9265-target-$tag"
  rm -rf "${h:?}" "${t:?}"; mkdir -p "$h" "$t"
  HOME="$h" git -C "$t" init -q
  set +e
  rr_out=$( unset QMD_RERANK QMD_RERANK_MODEL XDG_CACHE_HOME XDG_CONFIG_HOME QMD_CONFIG_DIR; export RR_STUB_MODEL="$stub_model"
    [ -z "$rerank_val" ] || export QMD_RERANK="$rerank_val"
    PATH="$rrbin:$work/bin:$native_free_path" HOME="$h" bash "$adopt" \
    --profile core --scope project --target "$t" --with-qmd 2>&1 ); rr_rc=$?
  set -e
}
rr_run nomodel 0
[ "$rr_rc" -eq 0 ] || fail "no-model: adopt exited $rr_rc: $rr_out"
grepq "$rr_out" -E 'WARNING.*no local reranker model' \
  || fail "no-model: no WARNING that the local reranker model is missing: $rr_out"
grepq "$rr_out" -F 'Pull it: qmd pull' \
  || fail "no-model: the WARNING carries no remedy line: $rr_out"
echo "ok: a pull that leaves no reranker model WARNs and adopt still exits 0"
rr_run model 1
[ "$rr_rc" -eq 0 ] || fail "model: adopt exited $rr_rc: $rr_out"
grepq "$rr_out" -F 'qmd rerank: local reranker model present' \
  || fail "model: missing the local reranker present line: $rr_out"
grepq "$rr_out" -E 'no local reranker model|QMD_RERANK' \
  && fail "model: control warned although the reranker model is present: $rr_out"
echo "ok: control: a reranker model in the cache gives no WARNING"
rr_run off 1 off
[ "$rr_rc" -eq 0 ] || fail "off: adopt exited $rr_rc: $rr_out"
grepq "$rr_out" -E 'WARNING.*QMD_RERANK=off' \
  || fail "off: no WARNING that QMD_RERANK=off disables the reranker: $rr_out"
echo "ok: QMD_RERANK=off in the adopter's environment WARNs"
rr_dry_t="$work/rr9265-dry"; mkdir -p "$rr_dry_t"; HOME="$work/rr9265-home-dry" git -C "$rr_dry_t" init -q 2>/dev/null || git -C "$rr_dry_t" init -q
set +e
rr_out=$(PATH="$rrbin:$work/bin:$native_free_path" HOME="$work/rr9265-home-dry" bash "$adopt" \
  --profile core --scope project --target "$rr_dry_t" --with-qmd --dry-run 2>&1); rr_rc=$?
set -e
[ "$rr_rc" -eq 0 ] || fail "dry-run: adopt exited $rr_rc: $rr_out"
grepq "$rr_out" -F 'DRY: verify the qmd reranker' || fail "dry-run: missing the reranker DRY line: $rr_out"
echo "ok: dry-run names the reranker check"

ojbin="$work/optin-bin"; mkdir -p "$ojbin"
cp "$rrbin/bun" "$rrbin/qmd" "$rrbin/git" "$ojbin/"
printf '#!/usr/bin/env bash\nexit 0\n' > "$ojbin/npm"; chmod +x "$ojbin/npm"
oj_run() {
  local tag="$1"; shift
  local h="$work/optin-home-$tag" t="$work/optin-target-$tag"
  mkdir -p "$h" "$t"
  HOME="$h" git -C "$t" init -q
  set +e
  oj_out=$( RR_STUB_MODEL=1 PATH="$ojbin:$work/bin:$native_free_path" HOME="$h" bash "$adopt" \
    --profile core --scope project --target "$t" "$@" 2>&1 ); oj_rc=$?
  set -e
  oj_home="$h"
}
oj_run default
[ "$oj_rc" -eq 0 ] || fail "core opt-in default: adopt exited $oj_rc: $oj_out"
grepq "$oj_out" -E 'Wiring qmd search|Skipping qmd wiring' \
  && fail "core opt-in default: core called wire_qmd_core without --with-qmd: $oj_out"
grepq "$oj_out" -E 'Building jira CLI|jira CLI dist already built|jira CLI: skipping build' \
  && fail "core opt-in default: core called build_jira_cli without --with-jira: $oj_out"
grepq "$oj_out" -F '.cache/qmd' \
  && fail "core opt-in default: the machine footprint still lists the qmd cache: $oj_out"
[ ! -e "$oj_home/.cache/qmd" ] || fail "core opt-in default: $oj_home/.cache/qmd was created"
echo "ok: core does not call build_jira_cli or wire_qmd_core"
oj_run with --with-qmd --with-jira
[ "$oj_rc" -eq 0 ] || fail "core opt-in with flags: adopt exited $oj_rc: $oj_out"
grepq "$oj_out" -F 'Wiring qmd search' || fail "core opt-in: --with-qmd did not wire qmd: $oj_out"
grepq "$oj_out" -F 'Building jira CLI' || fail "core opt-in: --with-jira did not build the jira CLI: $oj_out"
echo "ok: --with-qmd and --with-jira run the qmd and jira steps"

echo "PASS"
