#!/usr/bin/env bash
# test-himmel-update-toolchain.sh — report_toolchain's node-vs-.nvmrc verdict
# himmel-update.sh --only toolchain compares the installed node
# against the pin at the PIN's own granularity (major / major.minor /
# major.minor.patch) and says match / behind / ahead — report-only, always rc 0.
#
# node/npm/bun are STUBS on a private PATH: --only toolchain runs in apply mode,
# which would otherwise probe the host's real npm and bun.
#
# Bash 3.2 compatible.

set -uo pipefail

SCRIPT="$(cd "$(dirname "$0")" && pwd)/himmel-update.sh"
[ -f "$SCRIPT" ] || { echo "FAIL: $SCRIPT not found" >&2; exit 1; }

TMP="$(mktemp -d "${TMPDIR:-/tmp}/test-himmel-update-toolchain.XXXXXX")" || exit 1
trap 'rm -rf "$TMP"' EXIT

export USERPROFILE=''
export HOME="$TMP/home"
export CLAUDE_CONFIG_DIR="$TMP/no-claude-config"
export HERMES_HOME="$TMP/no-hermes"
export HIMMELCTL_CACHE_DIR="$TMP/himmelctl-cache"
mkdir -p "$HOME" "$HIMMELCTL_CACHE_DIR" || exit 1
unset HIMMEL_UPDATE_CHANNEL

pass=0
fail=0
assert_pass() { pass=$((pass + 1)); echo "  PASS: $1"; }
assert_fail() { fail=$((fail + 1)); echo "  FAIL: $1"; }

CLONE="$TMP/clone"
mkdir -p "$CLONE/scripts/guardrails" "$CLONE/scripts/lib" || exit 1
src_scripts="$(dirname "$SCRIPT")"
if ! { cp "$SCRIPT" "$CLONE/scripts/himmel-update.sh" \
    && cp "$src_scripts/guardrails/lib.sh"        "$CLONE/scripts/guardrails/lib.sh" \
    && cp "$src_scripts/lib/cadence-format.sh"    "$CLONE/scripts/lib/cadence-format.sh" \
    && cp "$src_scripts/lib/resolve-hermes-py.sh" "$CLONE/scripts/lib/resolve-hermes-py.sh" \
    && cp "$src_scripts/lib/load-dotenv.sh"       "$CLONE/scripts/lib/load-dotenv.sh" \
    && cp "$src_scripts/lib/resolve-bun.sh"        "$CLONE/scripts/lib/resolve-bun.sh" \
    && cp "$src_scripts/lib/claude-version.sh"        "$CLONE/scripts/lib/claude-version.sh" \
    && cp "$src_scripts/lib/update-channel.sh"        "$CLONE/scripts/lib/update-channel.sh" \
    && cp "$src_scripts/lib/plugin-cache-drift.sh"        "$CLONE/scripts/lib/plugin-cache-drift.sh" \
    && git init --quiet "$CLONE"; }; then
    echo "FAIL: mock clone setup" >&2
    exit 1
fi

STUBS="$TMP/stubs"
mkdir -p "$STUBS" || exit 1
# shellcheck disable=SC2016 # the stub's $STUB_NODE_VERSION must expand when the stub runs
printf '#!/bin/sh\nprintf "%%s\\n" "$STUB_NODE_VERSION"\n' > "$STUBS/node"
printf '#!/bin/sh\nprintf "1.0.0\\n"\n' > "$STUBS/npm"
printf '#!/bin/sh\nprintf "1.0.0\\n"\n' > "$STUBS/bun"
chmod +x "$STUBS/node" "$STUBS/npm" "$STUBS/bun"

run_case() {
    local desc="$1" pin="$2" installed="$3" want="$4" forbid="${5:-}" out rc
    printf '%s\n' "$pin" > "$CLONE/.nvmrc"
    rc=0
    out="$(cd "$CLONE" && PATH="$STUBS:/usr/bin:/bin" STUB_NODE_VERSION="$installed" \
        bash scripts/himmel-update.sh --only toolchain 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ]; then
        assert_fail "$desc — exit $rc (report-only must exit 0): $out"
    elif ! grep -q -- "$want" <<< "$out"; then
        assert_fail "$desc — expected '$want', got: $out"
    elif [ -n "$forbid" ] && grep -q -- "$forbid" <<< "$out"; then
        assert_fail "$desc — must not say '$forbid', got: $out"
    else
        assert_pass "$desc"
    fi
}

echo "report_toolchain: node vs .nvmrc at the pin's granularity"
run_case "patch pin 20.11.0 vs 20.1.0 → behind"    "20.11.0" "v20.1.0"  "behind pin"
run_case "minor pin 20.11 vs 20.1.5 → behind"      "20.11"   "v20.1.5"  "behind pin"
run_case "major pin 20 vs 22.3.0 → ahead"          "20"      "v22.3.0"  "ahead of pin" "behind pin"
run_case "major pin 22 vs 20.9.0 → behind"         "22"      "v20.9.0"  "behind pin"
run_case "patch pin 20.11.0 vs 20.11.1 → ahead"    "20.11.0" "v20.11.1" "ahead of pin"
run_case "exact match 20.11.0 → match"             "20.11.0" "v20.11.0" "matches the .nvmrc pin" "behind pin"
run_case "major pin 20 vs 20.19.5 → match"         "20"      "v20.19.5" "matches the .nvmrc pin" "behind pin"
run_case "minor pin 20.11 vs 20.11.9 → match"      "20.11"   "v20.11.9" "matches the .nvmrc pin"
run_case "v-prefixed pin v20.11.0 vs 20.1.0"       "v20.11.0" "v20.1.0" "behind pin"
run_case "numeric compare, not lexical (20.9 vs 20.10)" "20.10" "v20.9.0" "behind pin"
run_case "lts/* pin → plain report, no crash"      "lts/*"   "v22.3.0"  "not a plain version" "behind pin"
run_case "lts/iron pin → plain report, no crash"   "lts/iron" "v20.1.0" "not a plain version"
run_case "nightly node vs numeric pin → plain report, pin not blamed" "20" "v22.0.0-nightly20240101" "one of them is not a plain version" "behind pin"

bun_case() {
    local desc="$1" have="$2" call="$3" want="$4" forbid="${5:-}" out rc=0
    printf '1.4.5\n' > "$CLONE/.bun-version"
    printf '#!/bin/sh\nprintf "%s\\n"\n' "$have" > "$STUBS/bun"
    out="$(cd "$CLONE" && PATH="$STUBS:/usr/bin:/bin" STUB_NODE_VERSION="v20.1.0" CALL="$call" \
        bash -c 'HIMMEL_UPDATE_LIB=1 . scripts/himmel-update.sh; VER_FILE="$PWD/ver.rows"; : > "$VER_FILE"; eval "$CALL"; printf "ROWS %s\n" "$PROBE_TOOL_ROWS"; cat "$VER_FILE"' 2>&1)" || rc=$?
    if [ "$rc" -ne 0 ]; then
        assert_fail "$desc — exit $rc: $out"
    elif ! grep -qF -- "$want" <<< "$out"; then
        assert_fail "$desc — expected '$want', got: $out"
    elif [ -n "$forbid" ] && grep -qF -- "$forbid" <<< "$out"; then
        assert_fail "$desc — must not say '$forbid', got: $out"
    else
        assert_pass "$desc"
    fi
}

echo "bun vs .bun-version, by direction"
bun_case "newer than the pin reads up-to-date and says so" 1.5.0 'report_toolchain check' "ROWS bun|up-to-date|1.5.0, newer than the .bun-version pin 1.4.5" "fix:"
bun_case "matching the pin has a row in check mode" 1.4.5 'report_toolchain check' "ROWS bun|up-to-date|1.4.5"
bun_case "a version that cannot be compared gets a skipped row and no install command" 1.5.0-canary.1 'report_toolchain check' "ROWS bun|skipped|version unreadable, pin 1.4.5" "fix:"
bun_case "without apt-get the missing-bun hint is not the Ubuntu script" 1.3.0 '_bun_has_apt() { return 1; }; uname() { echo Linux; }; QMD_FORK_BUN_MISSING=1 QMD_FORK_MISSING_TOOLS=bun report_qmd_bun_missing' "with your package manager" "ubuntu.sh"
bun_case "with apt-get the missing-bun hint is the pinned installer" 1.3.0 '_bun_has_apt() { return 0; }; uname() { echo Linux; }; QMD_FORK_BUN_MISSING=1 QMD_FORK_MISSING_TOOLS=bun report_qmd_bun_missing' "bash scripts/machine-setup/ubuntu.sh"
bun_case "the macOS missing-bun hint does not promise the pinned version" 1.3.0 '_bun_has_apt() { return 1; }; uname() { echo Darwin; }; QMD_FORK_BUN_MISSING=1 QMD_FORK_MISSING_TOOLS=bun report_qmd_bun_missing' "can be newer than the pin"
bun_case "the versions table compares bun with its pin" 1.5.0 '_ver_pm_rows' "bun|1.5.0|.bun-version 1.4.5|current|newer than the pin" "self-upgrades"

echo ""
echo "report_toolchain: a tool behind its pin is brought to the pin where its install is recognised"
plain="$HOME/.local/bin"
managed="$HOME/.volta/bin"
nvm="$HOME/.nvm"
FIX="$TMP/releases"
mkdir -p "$CLONE/scripts/machine-setup" "$CLONE/scripts/upstreams" "$HOME/.bun/bin" "$plain" "$managed" "$FIX" \
    "$nvm/versions/node/v26.14.0/bin" "$TMP/sys" || exit 1
sed -e 's/^NODE_VERSION=.*/NODE_VERSION="26.15.1"/' -e 's/^UV_VERSION=.*/UV_VERSION="0.14.0"/' -e 's/^RTK_VERSION=.*/RTK_VERSION="1.4.0"/' \
    "$src_scripts/machine-setup/installer-pins.sh" > "$CLONE/scripts/machine-setup/installer-pins.sh"
cp "$src_scripts/lib/timeout-bin.sh" "$src_scripts/lib/prim.sh" "$src_scripts/lib/vm-mode.sh" "$src_scripts/lib/vm-ssh-opts.sh" "$CLONE/scripts/lib/"
export HIMMEL_VM_MODE_CONFIG="$TMP/vm.json"
printf '{"vm":{"mode":"local"}}\n' > "$HIMMEL_VM_MODE_CONFIG"
printf '1.5.0\n' > "$CLONE/.bun-version"
printf '26\n' > "$CLONE/.nvmrc"
cat > "$TMP/sys/uname" <<'STUB'
#!/bin/sh
if [ "$1" = -m ]; then echo arm64; else echo Darwin; fi
STUB
printf '#!/bin/sh\nprintf "1.0.0\\n"\n' > "$TMP/sys/npm"
printf '#!/bin/sh\nexit 1\n' > "$TMP/sys/gh"
cat > "$TMP/sys/curl" <<'STUB'
#!/bin/sh
out=""; url=""
while [ $# -gt 0 ]; do
    case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac
    shift
done
[ -n "$out" ] && [ -f "$FIX/${url##*/}" ] || exit 22
cp "$FIX/${url##*/}" "$out"
STUB
chmod +x "$TMP/sys/"*

version_stub() { printf '#!/bin/sh\necho "%s"\n' "$2" > "$1" && chmod +x "$1"; }
sum_of() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }
release() {
    mkdir -p "$TMP/build/bun-darwin-aarch64" "$TMP/build/rtk"
    version_stub "$TMP/build/bun-darwin-aarch64/bun" 1.5.0
    version_stub "$TMP/build/rtk/rtk" "rtk 1.4.0"
    (cd "$TMP/build" && python3 -I -m zipfile -c "$FIX/bun-darwin-aarch64.zip" bun-darwin-aarch64/) || exit 1
    tar -czf "$FIX/rtk-aarch64-apple-darwin.tar.gz" -C "$TMP/build/rtk" rtk || exit 1
    printf '%s  bun-darwin-aarch64.zip\n' "$(sum_of "$FIX/bun-darwin-aarch64.zip")" > "$FIX/SHASUMS256.txt"
    printf '%s  rtk-aarch64-apple-darwin.tar.gz\n' "$(sum_of "$FIX/rtk-aarch64-apple-darwin.tar.gz")" > "$FIX/checksums.txt"
    mkdir -p "$TMP/build/uv-aarch64-apple-darwin"
    version_stub "$TMP/build/uv-aarch64-apple-darwin/uv" "uv 0.14.0"
    version_stub "$TMP/build/uv-aarch64-apple-darwin/uvx" "uvx 0.14.0"
    tar -czf "$FIX/uv-aarch64-apple-darwin.tar.gz" -C "$TMP/build" uv-aarch64-apple-darwin || exit 1
    printf '%s *uv-aarch64-apple-darwin.tar.gz\n' "$(sum_of "$FIX/uv-aarch64-apple-darwin.tar.gz")" > "$FIX/uv-aarch64-apple-darwin.tar.gz.sha256"
}
old_tools() {
    version_stub "$HOME/.bun/bin/bun" 1.4.5
    version_stub "$plain/rtk" "rtk 1.3.0"
    version_stub "$plain/uv" "uv 0.13.13"
    version_stub "$plain/uvx" "uvx 0.13.13"
    version_stub "$nvm/versions/node/v26.14.0/bin/node" v26.14.0
    echo v26.14.0 > "$nvm/default"
    rm -rf "$nvm/versions/node/v26.15.1"
    cat > "$nvm/nvm.sh" <<'STUB'
nvm() {
    d="${NVM_DIR:-$HOME/.nvm}"
    case "$1 $2" in
        "version default") cat "$d/default" ;;
        "install "*)
            mkdir -p "$d/versions/node/v$2/bin"
            printf '#!/bin/sh\necho v%s\n' "$2" > "$d/versions/node/v$2/bin/node"
            chmod +x "$d/versions/node/v$2/bin/node" ;;
        "alias default") echo "v$3" > "$d/default" ;;
    esac
}
STUB
}
pins_run() {
    (cd "$CLONE" && FIX="$FIX" PATH="${PATH_PRE:-}$TMP/sys:$plain:$HOME/.bun/bin:$nvm/versions/node/v26.14.0/bin:/usr/bin:/bin" \
        bash scripts/himmel-update.sh "$@" 2>&1)
}
ver() { "$1" --version 2>/dev/null; }
has() { if grep -qF -- "$2" <<< "$3"; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got: $3"; fi; }
hasnt() { if grep -qF -- "$2" <<< "$3"; then assert_fail "$1 — must not say '$2', got: $3"; else assert_pass "$1"; fi; }
is() { if [ "$2" = "$3" ]; then assert_pass "$1"; else assert_fail "$1 — expected '$2', got: '$3'"; fi; }

release
old_tools
git -C "$CLONE" add -A >/dev/null 2>&1
git -C "$CLONE" -c user.name=t -c user.email=t@example.invalid commit -q --no-verify -m fixture || exit 1
git clone -q --bare "$CLONE" "$TMP/origin.git" || exit 1
git -C "$CLONE" remote add origin "$TMP/origin.git"
git -C "$CLONE" fetch -q origin
git -C "$CLONE" branch -q -u "origin/$(git -C "$CLONE" symbolic-ref --short HEAD)"
out="$(pins_run --dry-run)"
has "dry run: says what would change" "bun 1.4.5 is behind its pin 1.5.0; an update would bring it to 1.5.0." "$out"
is "dry run: bun is left as it was" 1.4.5 "$(ver "$HOME/.bun/bin/bun")"
is "dry run: the nvm default is left as it was" v26.14.0 "$(cat "$nvm/default")"

out="$(pins_run --only toolchain)"
has "bun: one sentence" "bun was updated from 1.4.5 to 1.5.0." "$out"
is "bun: the new program is in place" 1.5.0 "$(ver "$HOME/.bun/bin/bun")"
has "uv: one sentence" "uv was updated from 0.13.13 to 0.14.0." "$out"
is "uv: uvx moved with it" "uvx 0.14.0" "$(ver "$plain/uvx")"
has "node: one sentence" "node was updated from 26.14.0 to 26.15.1." "$out"
is "node: the nvm default moved" v26.15.1 "$(cat "$nvm/default")"
is "node: the old version stays for running programs" v26.14.0 "$(ver "$nvm/versions/node/v26.14.0/bin/node")"
hasnt "no command is handed to the user" "Run: " "$out"
out="$(pins_run --only toolchain)"
hasnt "a second run changes nothing" "was updated" "$out"

out="$(pins_run --only tools)"
has "rtk: one sentence" "rtk was updated from 1.3.0 to 1.4.0." "$out"
is "rtk: the new program is in place" "rtk 1.4.0" "$(ver "$plain/rtk")"

old_tools
printf '0000000000000000000000000000000000000000000000000000000000000000  bun-darwin-aarch64.zip\n' > "$FIX/SHASUMS256.txt"
out="$(pins_run --only toolchain)"
has "a wrong checksum keeps the old bun and says so" "bun could not be updated to 1.5.0, so 1.4.5 stays" "$out"
is "a wrong checksum: the old program still runs" 1.4.5 "$(ver "$HOME/.bun/bin/bun")"
if grep -qE '^ +bun +failed' <<< "$out"; then assert_pass "a failed update is a failed row"; else assert_fail "expected a failed bun row, got: $out"; fi
is "no leftover download folder" "" "$(find "$HOME/.bun/bin" -name 'prim.*')"

release
old_tools
printf '{"vm":{"mode":"none"}}\n' > "$HIMMEL_VM_MODE_CONFIG"
out="$(pins_run --only toolchain)"
has "vm.mode=none holds the tools and says so" "bun 1.4.5 is behind its pin 1.5.0 and is left alone: held by the VM-first gate" "$out"
is "held: nothing moves" 1.4.5 "$(ver "$HOME/.bun/bin/bun")"
printf '{"vm":{"mode":"local"}}\n' > "$HIMMEL_VM_MODE_CONFIG"

old_tools
version_stub "$managed/node" v26.14.0
out="$(PATH_PRE="$managed:" pins_run --only toolchain)"
has "node of another manager is left alone and named" "node 26.14.0 is behind its pin 26.15.1 and is left alone: Himmel does not recognise how it was installed." "$out"
is "node of another manager: untouched" v26.14.0 "$(ver "$managed/node")"
old_tools
echo v22.0.0 > "$nvm/default"
out="$(pins_run --only toolchain)"
has "an nvm default the user chose is left alone" "your nvm default is v22.0.0" "$out"
is "that default is not moved" v22.0.0 "$(cat "$nvm/default")"

brew="$TMP/brew"
mkdir -p "$brew/Cellar/uv/0.13.13/bin" "$brew/opt" "$brew/bin"
cat > "$TMP/sys/brew" <<STUB
#!/bin/sh
case "\$1" in
    info) printf '{"formulae":[{"versions":{"stable":"%s"}}]}\n' "\${STUB_BREW_STABLE:-0.14.0}" ;;
    --prefix) echo "$brew" ;;
    upgrade)
        mkdir -p "$brew/opt/uv/bin"
        printf '#!/bin/sh\necho "uv 0.14.0"\n' > "$brew/opt/uv/bin/uv"
        chmod +x "$brew/opt/uv/bin/uv" ;;
esac
STUB
chmod +x "$TMP/sys/brew"
version_stub "$brew/Cellar/uv/0.13.13/bin/uv" "uv 0.13.13"
ln -sf ../Cellar/uv/0.13.13/bin/uv "$brew/bin/uv"
old_tools
out="$(PATH_PRE="$brew/bin:" STUB_BREW_STABLE=0.15.0 pins_run --only toolchain)"
has "Homebrew past the pin is left alone" "Homebrew offers 0.15.0, not the pinned 0.14.0" "$out"
out="$(PATH_PRE="$brew/bin:" pins_run --only toolchain)"
has "Homebrew at the pin upgrades" "uv was updated from 0.13.13 to 0.14.0." "$out"
rm -f "$TMP/sys/brew"

echo ""
printf '{"entries":[{"name":"rtk","kind":"tag_release","mode":"probe","upgrade":{"command":"x","unattended":true}}]}\n' > "$CLONE/scripts/upstreams.json"
printf '#!/usr/bin/env bash\nexit 0\n' > "$CLONE/scripts/check-plugin-drift.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$CLONE/scripts/upstreams/apply-tool-upgrade.sh"
old_tools
version_stub "$plain/rtk" "rtk 1.4.0"
out="$(pins_run --only tools)"
has "rtk: says why the latest release was not checked" "latest release not checked: gh is not signed in" "$out"
old_tools
printf '#!/usr/bin/env bash\necho "  rtk: BEHIND installed 1.3.0 (latest tag v1.4.0)"\n' > "$CLONE/scripts/check-plugin-drift.sh"
printf '#!/usr/bin/env bash\necho "made-up failure"\nexit 4\n' > "$CLONE/scripts/upstreams/apply-tool-upgrade.sh"
out="$(pins_run --only tools)"
is "rtk: after a failed newest-release step it still reaches its pin" "rtk 1.4.0" "$(ver "$plain/rtk")"
if grep -qE '^ +rtk +updated' <<< "$out"; then assert_pass "rtk: the row says updated"
else assert_fail "rtk: expected an updated row, got: $out"; fi
old_tools
rm -f "$plain/rtk"
version_stub "$managed/rtk" "rtk 1.3.0"
out="$(PATH_PRE="$managed:" pins_run --only tools)"
if grep -qE '^ +rtk +failed' <<< "$out"; then assert_pass "rtk: the failed row stays where the pin step changes nothing"
else assert_fail "rtk: expected the failed row to stay, got: $out"; fi
rm -f "$managed/rtk"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
