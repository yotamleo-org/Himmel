#!/usr/bin/env bash
# test-adopt-native-gates.sh — pre-commit wiring and native git-gate placement scenarios.
# Promise: adopt.sh places the native git gates, and they refuse what the himmel gates refuse.

# shellcheck disable=SC2154,SC2034 # the fixture, sourced below, assigns and reads the shared state
set -euo pipefail

# shellcheck source=lib/adopt-test-fixture.sh
# shellcheck disable=SC1091
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/adopt-test-fixture.sh"
unset HIMMEL_CONFIG_DIR

: > "$work/pre-commit.argv"
pctarget19b1="$work/pctarget19b1"; mkdir -p "$pctarget19b1"
( cd "$pctarget19b1" && HOME="$pchome" git init -q )
printf 'repos: []\n# adopter-owned\n' > "$pctarget19b1/.pre-commit-config.yaml"
set +e
out=$(PATH="$pcbin:$work/bin:$qmd_free_path" HOME="$pchome" bash "$adopt" \
      --profile core --scope project --target "$pctarget19b1" 2>&1); rc=$?
set -e
[ "$rc" -eq 0 ] || fail "default: adopt should exit 0 (got $rc): $out"
[ "$(cat "$pctarget19b1/.pre-commit-config.yaml")" = "$(printf 'repos: []\n# adopter-owned')" ] \
  || fail "own-config: the adopter's .pre-commit-config.yaml was modified"
grepq "$(cat "$work/pre-commit.argv")" \
  'install --allow-missing-config --hook-type pre-commit --hook-type commit-msg --hook-type pre-push' \
  || fail "default: pre-commit install was not invoked with all 3 hook types (argv: $(cat "$work/pre-commit.argv"))"
grepq "$out" 'git hooks installed (pre-commit, commit-msg, pre-push).' \
  || fail "default: missing the git-hooks-installed message (got: $out)"
echo "ok: default adopt wires pre-commit/commit-msg/pre-push hooks into \$TARGET"

native_failures=0
for native_case in missing framework pep668 unwritable behaviour; do
  set +e
  (
    set -e
    ntarget="$work/native-$native_case"
    nbin="$work/native-bin-$native_case"
    mkdir -p "$ntarget" "$nbin"
    HOME="$pchome" git -C "$ntarget" init -q
    HOME="$pchome" git -C "$ntarget" checkout -q -b feat/native-test
    npath="$nbin:$work/bin:$native_free_path"
    if [ "$native_case" = framework ]; then
      npath="$pcbin:$npath"
      : > "$work/pre-commit.argv"
    fi
    case "$native_case" in
      missing|framework|pep668) printf 'repos: []\n' > "$ntarget/.pre-commit-config.yaml" ;;
    esac
    if [ "$native_case" = pep668 ]; then
      cat > "$nbin/python3" <<STUB
#!/usr/bin/env bash
if [ "\$1" = "-m" ] && [ "\$2" = "pip" ]; then
  echo 'error: externally-managed-environment' >&2
  exit 1
fi
exec "$real_python3" "\$@"
STUB
      chmod +x "$nbin/python3"
    fi
    if [ "$native_case" = unwritable ]; then
      mkdir -p "$ntarget/.git/hooks"
      chmod a-w "$ntarget/.git/hooks"
      [ ! -w "$ntarget/.git/hooks" ] || fail "unwritable: fixture requires an unprivileged user"
    fi
    set +e
    nout=$(PATH="$npath" HOME="$pchome" bash "$adopt" \
      --profile core --scope project --target "$ntarget" 2>&1); nrc=$?
    set -e
    case "$native_case" in
      missing|pep668)
        [ "$nrc" -eq 0 ] || fail "$native_case: adopt exited $nrc"
        if [ "$native_case" = pep668 ]; then
          grepq "$nout" 'externally-managed-environment' \
            || fail "pep668: refusal was not reported by name"
        fi
        for hook in commit-msg pre-commit pre-push; do
          [ -x "$ntarget/.git/hooks/$hook" ] \
            || fail "$native_case: executable $hook hook absent"
        done
        grepq "$nout" 'git gate hooks — placed (native, no pre-commit framework: lint hooks absent)' \
          || fail "$native_case: native summary absent"
        ;;
      framework)
        [ "$nrc" -eq 0 ] || fail "framework: adopt exited $nrc"
        grepq "$(cat "$work/pre-commit.argv")" 'install --allow-missing-config --hook-type pre-commit --hook-type commit-msg --hook-type pre-push' \
          || fail "framework: install not called"
        ! grepq "$nout" 'placed (native' || fail "framework: native fallback taken"
        ;;
      unwritable)
        chmod u+w "$ntarget/.git/hooks"
        [ "$nrc" -ne 0 ] || fail "unwritable: adopt exited 0 with no gates"
        grepq "$nout" 'git gate hooks — FAILED (native:' \
          || fail "unwritable: failure summary absent"
        grepq "$nout" "cannot copy scripts/hooks/check-commit-msg.sh into $ntarget/.git/hooks/himmel-payload" \
          || fail "unwritable: failure reason absent"
        ;;
      behaviour)
        [ "$nrc" -eq 0 ] || fail "behaviour: adopt exited $nrc"
        HOME="$pchome" git -C "$ntarget" config user.name 'Native Test'
        HOME="$pchome" git -C "$ntarget" config user.email 'native@example.invalid'
        set +e
        nout=$(HOME="$pchome" git -C "$ntarget" -c commit.gpgsign=false commit --allow-empty -m 'no ticket here at all' 2>&1); nrc=$?
        set -e
        [ "$nrc" -ne 0 ] || fail "behaviour: unticketed commit landed"
        ! git -C "$ntarget" rev-parse --verify HEAD >/dev/null 2>&1 \
          || fail "behaviour: rejected commit created HEAD"
        if TRACKER=local HOME="$pchome" git -C "$ntarget" -c commit.gpgsign=false commit --allow-empty -m 'test: missing ticket' >/dev/null 2>&1; then
          fail "behaviour: conventional unticketed commit landed with a ticket system chosen"
        fi
        HOME="$pchome" git -C "$ntarget" -c commit.gpgsign=false commit --allow-empty -m 'test: ACME-2771 [#2771] native gates' >/dev/null 2>&1 \
          || fail "behaviour: ticketed commit refused"
        git -C "$ntarget" rev-parse --verify HEAD >/dev/null \
          || fail "behaviour: ticketed commit did not create HEAD"
        ;;
    esac
    echo "ok: $native_case"
  )
  native_rc=$?
  set -e
  if [ "$native_rc" -ne 0 ]; then native_failures=$((native_failures + 1)); fi
done
[ "$native_failures" -eq 0 ] || fail "controls: $native_failures failed, $((5 - native_failures)) passed"

gtarget="$work/gates-3306"; gremote="$work/gates-3306-remote.git"
mkdir -p "$gtarget"
HOME="$pchome" git init -q -b main "$gtarget"
HOME="$pchome" git init -q --bare "$gremote"
HOME="$pchome" git -C "$gtarget" remote add origin "$gremote"
HOME="$pchome" git -C "$gtarget" config user.name 'Gate Test'
HOME="$pchome" git -C "$gtarget" config user.email 'gate@example.invalid'
: > "$work/pre-commit.argv"
mkdir -p "$gtarget/.git/hooks"
for hook in commit-msg pre-commit pre-push; do
  printf '#!/usr/bin/env bash\n# File generated by pre-commit: https://pre-commit.com\necho "config file not found. Skipping" >&2\nexit 0\n' > "$gtarget/.git/hooks/$hook"
  chmod +x "$gtarget/.git/hooks/$hook"
done
out=$(PATH="$pcbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
      --profile core --scope project --target "$gtarget" 2>&1) \
  || fail "no-config: adopt failed: $out"
[ ! -s "$work/pre-commit.argv" ] \
  || fail "no-config: pre-commit install ran with no config to wire (argv: $(cat "$work/pre-commit.argv"))"
grepq "$out" 'git gate hooks — placed (native' || fail "no-config: native gates not placed: $out"
[ ! -e "$gtarget/.pre-commit-config.yaml" ] || fail "no-config: adopt wrote a .pre-commit-config.yaml"
for hook in commit-msg pre-commit pre-push; do
  grepq "$(cat "$gtarget/.git/hooks/$hook")" '# native invariant gate' \
    || fail "no-config: $hook is not the native dispatcher"
  [ -x "$gtarget/.git/hooks/$hook.himmel-backup" ] \
    || fail "no-config: the earlier framework stub $hook was not preserved as a backup"
done
set +e
out=$(HOME="$pchome" git -C "$gtarget" commit --allow-empty -m 'test: ACME-3306 [#3306] on main' 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "no-config: a commit on main succeeded (rc=$rc): $out"
grepq "$out" "Committing directly on 'main' is not allowed" \
  || fail "no-config: a commit on main was not refused by the isolation gate (rc=$rc): $out"
HOME="$pchome" git -C "$gtarget" checkout -q -b feat/gates-3306
set +e
out=$(HOME="$pchome" git -C "$gtarget" commit --allow-empty -m 'zzzz not conventional and no ticket' 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "no-config: a non-conventional commit succeeded (rc=$rc): $out"
grepq "$out" 'COMMIT REJECTED' \
  || fail "no-config: a non-conventional commit was not refused by the message gate (rc=$rc): $out"
! git -C "$gtarget" rev-parse --verify HEAD >/dev/null 2>&1 \
  || fail "no-config: the rejected commit created HEAD"
HOME="$pchome" git -C "$gtarget" commit -q --allow-empty -m 'test: ACME-3306 [#3306] gates gate' >/dev/null 2>&1 \
  || fail "no-config: a conventional ticketed commit was refused"
set +e
out=$(HOME="$pchome" git -C "$gtarget" push origin HEAD:refs/heads/main 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "no-config: a direct push to main succeeded (rc=$rc): $out"
grepq "$out" "Direct push to 'main' is not allowed" \
  || fail "no-config: a direct push to main was not refused by the push gate (rc=$rc): $out"
HOME="$pchome" git -C "$gtarget" push -q origin HEAD:refs/heads/feat/gates-3306 >/dev/null 2>&1 \
  || fail "no-config: a feature-branch push was refused"
mkdir -p "$gtarget/.himmel"
printf 'TRACKER=github\n' > "$gtarget/.himmel/project.conf"
set +e
out=$(HOME="$pchome" git -C "$gtarget" commit --allow-empty -m 'test: a softer jump' 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "no-config: a commit that names no issue succeeded: $out"
grepq "$out" 'Commit refused: it names no ticket.' \
  || fail "no-config: the placed check does not read the ticket choice of the project (rc=$rc): $out"
HOME="$pchome" git -C "$gtarget" commit -q --allow-empty -m 'test: a softer jump (#12)' >/dev/null 2>&1 \
  || fail "no-config: a commit that names the issue was refused"
printf 'TRACKER=github\nCONVENTIONAL_COMMITS=0\n' > "$gtarget/.himmel/project.conf"
out=$(HOME="$pchome" git -C "$gtarget" commit --allow-empty -m 'a softer jump (#12)' 2>&1) \
  || fail "no-config: with the commit form switched off a free message was refused: $out"
before=$(cat "$gtarget/.git/hooks/commit-msg.himmel-backup")
HOME="$pchome" PATH="$pcbin:$work/bin:$native_free_path" bash "$adopt" --profile core --scope project --target "$gtarget" >/dev/null 2>&1 \
  || fail "no-config: re-adopt failed"
[ "$(cat "$gtarget/.git/hooks/commit-msg.himmel-backup")" = "$before" ] \
  || fail "no-config: re-adopt rewrote the backup"
echo "ok: no-config adopt places the native gates: commit on main, non-conventional commit and push to main are all refused; controls land"

gdry="$work/gates-3306-dry"; mkdir -p "$gdry"
HOME="$pchome" git init -q -b main "$gdry"
out=$(PATH="$pcbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" --profile core --scope project --target "$gdry" --dry-run 2>&1) \
  || fail "dry-run: adopt failed: $out"
grepq "$out" 'DRY: place executable native commit-msg, pre-commit, pre-push hooks' \
  || fail "dry-run: no native placement plan: $out"
! grepq "$out" 'install --allow-missing-config' || fail "dry-run: planned a pre-commit install with no config: $out"
[ ! -e "$gdry/.git/hooks/commit-msg" ] || fail "dry-run: wrote a hook"
echo "ok: --dry-run with no config plans the native gates only"

gskip="$work/gates-3306-skip"; mkdir -p "$gskip"
HOME="$pchome" git init -q -b main "$gskip"
PATH="$pcbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" --profile core --scope project --target "$gskip" --skip-hooks >/dev/null 2>&1 \
  || fail "skip-hooks: adopt failed"
[ ! -e "$gskip/.git/hooks/commit-msg" ] \
  || fail "skip-hooks: --skip-hooks still placed a hook"
[ ! -s "$work/pre-commit.argv" ] \
  || fail "skip-hooks: --skip-hooks still ran pre-commit"
echo "ok: --skip-hooks still places nothing"

fptarget="$work/gates-6976"; fpremote="$work/gates-6976-remote.git"; fpseed="$work/gates-6976-seed"
mkdir -p "$fptarget" "$fpseed"
HOME="$pchome" git init -q -b main "$fptarget"
HOME="$pchome" git init -q --bare "$fpremote"
HOME="$pchome" git init -q -b main "$fpseed"
for fpr in "$fptarget" "$fpseed"; do
  HOME="$pchome" git -C "$fpr" config user.name 'Gate Test'
  HOME="$pchome" git -C "$fpr" config user.email 'gate@example.invalid'
done
HOME="$pchome" git -C "$fptarget" remote add origin "$fpremote"
HOME="$pchome" git -C "$fpseed" remote add origin "$fpremote"
HOME="$pchome" git -C "$fpseed" commit -q --allow-empty -m 'seed remote main'
HOME="$pchome" git -C "$fpseed" push -q origin main >/dev/null 2>&1 \
  || fail "could not seed the remote's main"
out=$(PATH="$pcbin:$work/bin:$native_free_path" HOME="$pchome" bash "$adopt" \
      --profile core --scope project --target "$fptarget" 2>&1) \
  || fail "adopt failed: $out"
[ -f "$fptarget/scripts/hooks/check-no-force-push.sh" ] \
  || fail "check-no-force-push.sh was not copied into the project"
HOME="$pchome" git -C "$fptarget" checkout -q -b feat/force-6976
HOME="$pchome" git -C "$fptarget" commit -q --allow-empty --no-verify -m 'unrelated history' >/dev/null 2>&1
set +e
out=$(HOME="$pchome" git -C "$fptarget" push --force origin HEAD:refs/heads/main 2>&1); rc=$?
set -e
[ "$rc" -ne 0 ] || fail "a force push to main succeeded (rc=$rc): $out"
grepq "$out" "Force-push to 'main' is not allowed" \
  || fail "the force push to main was not refused by the no-force-push gate (rc=$rc): $out"
[ "$(git -C "$fpremote" rev-parse main)" = "$(git -C "$fpseed" rev-parse main)" ] \
  || fail "the remote's main moved despite the refusal"
HOME="$pchome" git -C "$fptarget" push -q origin HEAD:refs/heads/feat/force-6976 >/dev/null 2>&1 \
  || fail "a fast-forward feature push was refused"
HOME="$pchome" PATH="$pcbin:$work/bin:$native_free_path" bash "$adopt" --profile core --scope project --target "$fptarget" >/dev/null 2>&1 \
  || fail "re-adopt failed"
# shellcheck disable=SC2016
[ "$(grep -c 'bash "\$fp_gate"' "$fptarget/.git/hooks/pre-push" | tr -d ' ')" = "1" ] \
  || fail "re-adopt did not leave exactly one force-push gate invocation in pre-push"
[ ! -e "$fptarget/.git/hooks/pre-push.himmel-backup" ] || [ "$(grep -c 'check-no-force-push.sh' "$fptarget/.git/hooks/pre-push.himmel-backup")" = "0" ] \
  || fail "re-adopt backed up its own pre-push over the adopter's"
echo "ok: the native pre-push gate refuses a force push to main with the no-force-push gate; fast-forward lands; re-adopt keeps one invocation"
