#!/usr/bin/env bash
# Hermetic control-flow test for scripts/machine-setup/macos.sh (ALPHA installer).
# Asserts statusline, auto-arm hook, cron verify, idempotency, and a brew-gated uv/bun install that fails loud without brew.
set -uo pipefail

grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

REPO_ROOT="$(git rev-parse --show-toplevel)"
M="$REPO_ROOT/scripts/machine-setup/macos.sh"
[ -f "$M" ] || { echo "FAIL: $M not found"; exit 1; }
failures=0; pass() { printf '  PASS  %s\n' "$1"; }; fail() { printf '  FAIL  %s\n' "$1"; failures=$((failures+1)); }

t="$(mktemp -d)"; bin="$t/bin"; mkdir -p "$bin"
printf '#!/bin/sh\nexit 0\n' > "$bin/crontab"; chmod +x "$bin/crontab"
for x in jq git bash sh sed grep tr head sort uname cat mkdir dirname chmod mv rm mktemp stat cp readlink; do
    p="$(command -v "$x" 2>/dev/null)" && ln -sf "$p" "$bin/$x"
done

run() { env -i HOME="$t/home" PATH="$bin" HIMMEL_USER_SCOPE_INSTALL=1 HIMMEL_PATH="$REPO_ROOT" \
            CLAUDE_DIR="$t/home/.claude" MACOS_ASSUME_YES=1 bash "$M" 2>&1; }

out="$(run)"; rc=$?
if [ "$rc" -eq 0 ]; then pass "macos.sh rc0"; else fail "macos.sh rc=$rc: $out"; fi
if [ -f "$t/home/.claude/settings.json" ]; then pass "settings.json created"; else fail "no settings.json"; fi
if grep -q 'statusLine' "$t/home/.claude/settings.json"; then pass "statusline wired"; else fail "no statusLine"; fi
if grep -q 'auto-arm-on-cap' "$t/home/.claude/settings.json"; then pass "auto-arm hook registered"; else fail "no auto-arm hook"; fi
if grepq "$out" -i 'alpha'; then pass "alpha notice printed"; else fail "no alpha notice"; fi

if grepq "$out" -i 'Homebrew not found'; then pass "brew-absent: Homebrew-missing message printed"; else fail "brew-absent: no Homebrew-missing message"; fi
if grepq "$out" -F 'WARNING: install dev toolchain failed'; then pass "brew-absent: install dev toolchain recorded as a non-fatal failure"; else fail "brew-absent: install dev toolchain not flagged"; fi
if grepq "$out" -F 'WARNING: install uv failed'; then pass "brew-absent: install uv recorded as a non-fatal failure"; else fail "brew-absent: install uv not flagged"; fi
if grepq "$out" -F 'WARNING: install bun failed'; then pass "brew-absent: install bun recorded as a non-fatal failure"; else fail "brew-absent: install bun not flagged"; fi

run >/dev/null 2>&1
n="$(jq '[.hooks.PreToolUse[]?.hooks[]?.command | select(test("auto-arm-on-cap"))] | length' "$t/home/.claude/settings.json")"
if [ "$n" -eq 1 ]; then pass "auto-arm hook registered once (idempotent)"; else fail "auto-arm hook count=$n"; fi
t4="$(mktemp -d "$t/notty.XXXXXX")" || exit 1
out4="$(env -i HOME="$t4/home" PATH="$bin" HIMMEL_USER_SCOPE_INSTALL=1 HIMMEL_PATH="$REPO_ROOT" CLAUDE_DIR="$t4/home/.claude" bash "$M" 2>&1 < /dev/null)"; rc4=$?
if [ "$rc4" -eq 0 ]; then pass "no tty: macos.sh rc0"; else fail "no tty: rc=$rc4"; fi
if grep -q 'auto-arm-on-cap' "$t4/home/.claude/settings.json"; then fail "no tty: auto-arm hook registered without consent"; else pass "no tty: auto-arm hook not registered unasked"; fi
if grepq "$out4" -F 'skipped: no terminal on stdin to confirm' && grepq "$out4" -F 'MACOS_ASSUME_YES=1 bash'; then pass "no tty: step 5 skips cleanly and names how to opt in"; else fail "no tty: step 5 did not skip: $out4"; fi
if grepq "$out4" -F 'Step 5:'; then fail "no tty: step 5 flagged as failed"; else pass "no tty: step 5 not a failure"; fi
if grepq "$out4" -F 'skipped: no terminal on stdin, and the wizard' && grepq "$out4" -F "bootstrap.sh' --default-scope user"; then pass "no tty: step 9 skips cleanly with the bootstrap follow-up command"; else fail "no tty: step 9 did not skip: $out4"; fi
if grepq "$out4" -F 'Step 9:'; then fail "no tty: step 9 flagged as failed"; else pass "no tty: step 9 not a failure"; fi
t6="$(mktemp -d "$t/new.XXXXXX")" || exit 1
out6="$(env -i HOME="$t6/home" PATH="$bin" HIMMEL_USER_SCOPE_INSTALL=0 HIMMEL_PATH="$REPO_ROOT" CLAUDE_DIR="$t6/home/.claude" MACOS_ASSUME_YES=1 bash "$M" 2>&1 < /dev/null)"; rc6=$?
if [ "$rc6" -eq 0 ]; then pass "new computer: macos.sh rc0"; else fail "new computer: rc=$rc6: $out6"; fi
if grep -qE 'statusLine|auto-arm-on-cap' "$t6/home/.claude/settings.json" 2>/dev/null; then fail "new computer: user settings were wired"; else pass "new computer: no statusline and no hook in the user settings"; fi
if grepq "$out6" -F "bootstrap.sh'" && grepq "$out6" -F 'cd <your-project>' && ! grepq "$out6" -F -- '--default-scope user'; then pass "new computer: the wizard hand-off names no scope"; else fail "new computer: hand-off: $out6"; fi

s="$t/setup-scope"; mkdir -p "$s/scripts/lib"
printf 'exit 1\n' > "$s/scripts/lib/user-scope-install.sh"
block="$(sed -n '/^_user_scope=0$/,/install --scope project"$/p' "$REPO_ROOT/scripts/setup.sh"; printf '\nfi')"
out7="$(REPO_ROOT="$s" HOME="$s/home" bash -c "$block" 2>&1)"; rc7=$?
if [ "$rc7" -eq 0 ] && grepq "$out7" -F '[9/9] Skipped' && grepq "$out7" -F 'Skipped: a new install is per project' && [ ! -e "$s/home" ]; then pass "setup.sh: a new computer skips steps 8 and 9"; else fail "setup.sh new computer rc=$rc7: $out7"; fi
rm -rf "$t" "$t4"

shq_roundtrip() { bash -c "$(sed -n '/^shq() /p' "$M"); eval \"printf '%s' \$(shq \"\$1\")\"" _ "$1"; }
odd_path="$(printf '/work/caf\303\251 %s "q" it%ss' "\$x" "'")"
if [ "$(shq_roundtrip "$odd_path")" = "$odd_path" ]; then pass "macos.sh shq: a path with a non-ASCII byte, dollar, quotes and a space survives pasting"; else fail "macos.sh shq roundtrip: $(shq_roundtrip "$odd_path")"; fi

setup_rc() { SHELL="$1" bash -c "$(sed -n '/^setup_shell_rc() {/,/^}/p' "$REPO_ROOT/scripts/setup.sh"); setup_shell_rc"; }
if [ "$(setup_rc /bin/zsh)" = '~'/.zshrc ]; then pass "setup.sh names ~/.zshrc for zsh"; else fail "setup.sh zsh rc: $(setup_rc /bin/zsh)"; fi
if [ "$(setup_rc /bin/bash)" = '~'/.bashrc ]; then pass "setup.sh names ~/.bashrc for bash"; else fail "setup.sh bash rc: $(setup_rc /bin/bash)"; fi
if [ "$(setup_rc /usr/bin/fish)" = '~'/.config/fish/config.fish ]; then pass "setup.sh names fish's config.fish for fish"; else fail "setup.sh fish rc: $(setup_rc /usr/bin/fish)"; fi
if [ "$(setup_rc /bin/dash)" = '~'/.profile ]; then pass "setup.sh falls back to ~/.profile for other shells"; else fail "setup.sh other-shell rc: $(setup_rc /bin/dash)"; fi
if [ "$(setup_rc '')" = '~'/.profile ]; then pass "setup.sh falls back to ~/.profile when SHELL is unset"; else fail "setup.sh unset-SHELL rc: $(setup_rc '')"; fi
if grep -q 'add to ~/.bashrc' "$REPO_ROOT/scripts/setup.sh"; then fail "setup.sh still hardcodes ~/.bashrc in the PATH hint"; else pass "setup.sh PATH hint is shell-aware"; fi

t2="$(mktemp -d "${TMPDIR:-/tmp}/test-macos-brew.XXXXXX")"; bin2="$t2/bin"; brewlog="$t2/brew.log"; mkdir -p "$bin2"
printf '#!/bin/sh\nexit 0\n' > "$bin2/crontab"; chmod +x "$bin2/crontab"
for x in jq git bash sh sed grep tr head sort uname cat mkdir dirname chmod mv rm mktemp stat cp readlink; do
    p="$(command -v "$x" 2>/dev/null)" && ln -sf "$p" "$bin2/$x"
done
cat > "$bin2/brew" <<EOF
#!/bin/sh
echo "\$*" >> "$brewlog"
case "\$1" in
  --version) echo "Homebrew 4.0.0" ;;
esac
exit 0
EOF
chmod +x "$bin2/brew"
uv_pin="$(sed -n 's/^UV_VERSION="\(.*\)"/\1/p' "$REPO_ROOT/scripts/machine-setup/installer-pins.sh")"
bun_pin="$(tr -d '[:space:]' < "$REPO_ROOT/.bun-version")"
printf '#!/bin/sh\n[ "$*" = "--version" ] || exit 64\necho "uv %s (Homebrew 2026-10-20)"\n' "$uv_pin" > "$bin2/uv"; chmod +x "$bin2/uv"
printf '#!/bin/sh\n[ "$*" = "--version" ] || exit 64\necho "%s"\n' "$bun_pin" > "$bin2/bun"; chmod +x "$bin2/bun"

run2() { env -i HOME="$t2/home" PATH="$bin2:$PATH" HIMMEL_USER_SCOPE_INSTALL=1 HIMMEL_PATH="$REPO_ROOT" \
             CLAUDE_DIR="$t2/home/.claude" MACOS_ASSUME_YES=1 bash "$M" 2>&1; }

out2="$(run2)"; rc2=$?
if [ "$rc2" -eq 0 ]; then pass "brew-present: macos.sh rc0"; else fail "brew-present: macos.sh rc=$rc2: $out2"; fi
if grepq "$out2" -i 'Homebrew not found'; then fail "brew-present: Homebrew-missing message printed even though brew is present"; else pass "brew-present: no Homebrew-missing message"; fi
if [ -f "$brewlog" ] && grep -qF 'install uv' "$brewlog"; then pass "brew-present: brew install uv invoked"; else fail "brew-present: brew install uv not invoked"; fi
if [ -f "$brewlog" ] && grep -qF 'tap oven-sh/bun' "$brewlog"; then pass "brew-present: brew tap oven-sh/bun invoked"; else fail "brew-present: brew tap oven-sh/bun not invoked"; fi
if [ -f "$brewlog" ] && grep -qF 'install oven-sh/bun/bun' "$brewlog"; then pass "brew-present: brew install oven-sh/bun/bun invoked"; else fail "brew-present: brew install oven-sh/bun/bun not invoked"; fi
if [ -f "$brewlog" ] && grep -qxF 'install ffmpeg ripgrep fd' "$brewlog"; then pass "brew-present: ffmpeg, ripgrep and fd installed after the toolchain"; else fail "brew-present: ffmpeg, ripgrep and fd not installed"; fi
if [ -f "$brewlog" ] && grep -qxF 'install git node jq python bash coreutils shfmt shellcheck gitleaks gh' "$brewlog"; then pass "brew-present: brew install of the dev toolchain invoked"; else fail "brew-present: dev toolchain not installed: $(cat "$brewlog" 2>/dev/null)"; fi
if grepq "$out2" -F "uv $uv_pin"; then pass "brew-present: uv --version assertion ran"; else fail "brew-present: uv --version assertion did not run"; fi
if grepq "$out2" -F "$bun_pin"; then pass "brew-present: bun --version assertion ran"; else fail "brew-present: bun --version assertion did not run"; fi
if grepq "$out2" -F 'WARNING: install uv failed' || grepq "$out2" -F 'WARNING: install bun failed'; then fail "brew-present: pinned-version brew tools flagged as too old"; else pass "brew-present: uv/bun at the pinned versions pass the minimum-version check"; fi

printf '#!/bin/sh\n[ "$*" = "--version" ] || exit 64\necho "uv 0.9.99 (Homebrew 2026-01-01)"\n' > "$bin2/uv"
printf '#!/bin/sh\n[ "$*" = "--version" ] || exit 64\necho "1.4.2"\n' > "$bin2/bun"
out3="$(run2)"; rc3=$?
if [ "$rc3" -eq 0 ]; then pass "stale brew tools: macos.sh still rc0 (non-fatal)"; else fail "stale brew tools: macos.sh rc=$rc3"; fi
if grepq "$out3" -F "uv 0.9.99 is older than the pinned $uv_pin" && grepq "$out3" -F 'WARNING: install uv failed'; then pass "stale brew uv: below the pinned version is flagged"; else fail "stale brew uv not flagged: $out3"; fi
if grepq "$out3" -F "bun 1.4.2 is older than the pinned $bun_pin" && grepq "$out3" -F 'WARNING: install bun failed'; then pass "stale brew bun: below the pinned version is flagged"; else fail "stale brew bun not flagged: $out3"; fi

run_to() { env -i HOME="$t2/home" PATH="$bin2:$PATH" HIMMEL_PATH="$REPO_ROOT" \
              CLAUDE_DIR="$t2/home/.claude2" bash "$M" --toolchain-only 2>&1; }
run_to >/dev/null; rc4=$?
if [ "$rc4" -eq 1 ]; then pass "--toolchain-only: a stale uv/bun exits 1"; else fail "--toolchain-only: stale tools rc=$rc4"; fi
printf '#!/bin/sh\n[ "$*" = "--version" ] || exit 64\necho "uv %s (Homebrew 2026-10-20)"\n' "$uv_pin" > "$bin2/uv"
printf '#!/bin/sh\n[ "$*" = "--version" ] || exit 64\necho "%s"\n' "$bun_pin" > "$bin2/bun"
out5="$(run_to)"; rc5=$?
if [ "$rc5" -eq 0 ]; then pass "--toolchain-only: pinned tools exit 0"; else fail "--toolchain-only: rc=$rc5: $out5"; fi
if [ ! -e "$t2/home/.claude2" ]; then pass "--toolchain-only: touched no settings (no statusline, hook or wizard)"; else fail "--toolchain-only wrote settings"; fi
rm -rf "$t2"

echo; if [ "$failures" -eq 0 ]; then echo "ALL PASS"; else echo "$failures FAILED"; exit 1; fi
