#!/usr/bin/env bash
# test-installer-pins.sh — what our installers pull must be an exact version checked against a pinned sha256 (no pipe-to-shell, releases/latest, mutable aliases, npm@latest).
# The FIXTURE_* rows are verbatim upstream artifacts fetched 2026-10-22; the pin file must agree byte for byte.
set -uo pipefail

repo_root=$(git rev-parse --show-toplevel)
ms="$repo_root/scripts/machine-setup"
pins="$ms/installer-pins.sh"
ubuntu="$ms/ubuntu.sh"
update="$repo_root/scripts/himmel-update.sh"

pass=0; fail=0
ok()  { pass=$((pass + 1)); echo "  PASS: $1"; }
bad() { fail=$((fail + 1)); echo "  FAIL: $1"; }
check() { if "${@:2}"; then ok "$1"; else bad "$1"; fi; }

work=$(mktemp -d "${TMPDIR:-/tmp}/installer-pins.XXXXXX") || exit 1; trap 'rm -rf "$work"' EXIT

FIXTURE_BUN_SHASUMS='94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb  bun-linux-x64.zip'
FIXTURE_UV_SHA256='f5721ccf97321af0b405ca7d615a830a332848e3dfb293bcd93e95c829ab37a9  uv-x86_64-unknown-linux-gnu.tar.gz'
FIXTURE_RTK_CHECKSUMS='76d354e8ba3761d07d426122ea3561613419e8554dd72c426e791fcff1cc3864  rtk_1.3.0-1_amd64.deb'
FIXTURE_NODE_TARBALL='9d71dc178e15eb59247e7acfc863b1ad501d0c8feffbec81ff775d43cfb0e8f1  node-v26.14.0-linux-x64.tar.xz'
FIXTURE_NODE_BIN='60d8c15fd5297c82b93afb606a1031a05abff9d2b7d00dc7db1a280198a774bb  node-v26.14.0-linux-x64/bin/node'
FIXTURE_CLAUDE_MANIFEST_LINUX_X64='e102f5752019657477a0f39f9c8eed2bab7bf99e6adbbe4be10f939a8990e282'
FIXTURE_NVM_INSTALL='045932fe05f0d4247c946f2ec0ec4026dbfd8ce88a5f67ea28d8ea833227f48b  install.sh'
FIXTURE_NVM_TAG_COMMIT='4e8758a801eea9479b32a904f31093e410ddaba4'
FIXTURE_CERTIFI_WHEEL='7422df25243767b9877031a2248cb14d09ddac9beee846f4cef3d5c9191d488f'
FIXTURE_CERTIFI_SDIST='af1cb240a8133f105aa52684a3a3258339d7f2fd0bd4e2812698ff5cf5588c4e'
FIXTURE_TLA2TOOLS='936a262061c914694dfd669a543be24573c45d5aa0ff20a8b96b23d01e050e88  tla2tools.jar'

echo "installers: no unpinned curl-pipe, no moving alias"
no_match() { grep -Eq -- "$1" "$2"; [ $? -eq 1 ]; }
printf 'curl -fsSL https://example.invalid/i.sh | sh\n' > "$work/positive-control"
check "matcher flags a curl | sh line (positive control)" test "$(grep -Ec 'curl[^#|]*\|[[:space:]]*(ba)?sh' "$work/positive-control")" = 1
check "matcher errors are not a pass (unreadable file)"   test "$(no_match x "$work/does-not-exist" && echo pass || echo fail)" = fail
check "ubuntu.sh has no curl | sh / curl | bash"      no_match 'curl[^#|]*\|[[:space:]]*(ba)?sh' "$ubuntu"
check "ubuntu.sh has no releases/latest lookup"       no_match 'releases/latest' "$ubuntu"
check "ubuntu.sh has no mutable rtk_amd64.deb alias"  no_match 'rtk_amd64\.deb' "$ubuntu"
check "ubuntu.sh sources installer-pins.sh"           grep -q 'installer-pins\.sh' "$ubuntu"
fetches=$(grep -c '^[[:space:]]*pin_fetch ' "$ubuntu" 2>/dev/null || true)
check "ubuntu.sh pin_fetch's nvm, uv, bun, claude, rtk (>=5, got ${fetches:-0})" test "${fetches:-0}" -ge 5
check "ubuntu.sh checks the node binary sha256"       grep -q 'NODE_BIN_SHA256' "$ubuntu"
check "ubuntu.sh verifies node before nvm can run it" test "$(grep -n 'NODE_BIN_SHA256' "$ubuntu" | head -1 | cut -d: -f1)" -lt "$(grep -n '^nvm install ' "$ubuntu" | head -1 | cut -d: -f1)"
check "himmel-update.sh has no npm@latest"            no_match 'npm install -g npm@latest' "$update"
check "himmel-update.sh does not run bun upgrade"     no_match 'bun_out="\$\(bun upgrade' "$update"
check "himmel-update.sh hints have no curl | sh"      no_match 'curl[^#|"]*\|[[:space:]]*(ba)?sh' "$update"

echo "pins: values equal the upstream-published rows"
if [ -f "$pins" ]; then
  # shellcheck disable=SC1090
  . "$pins"
  check "uv sha256"            test "${UV_SHA256:-}  uv-x86_64-unknown-linux-gnu.tar.gz" = "$FIXTURE_UV_SHA256"
  check "uv version 0.13.13"   test "${UV_VERSION:-}" = "0.13.13"
  check "bun sha256 (1.4.5)"   test "$(bun_sha256 1.4.5 2>/dev/null):  bun-linux-x64.zip" = "${FIXTURE_BUN_SHASUMS%%  *}:  bun-linux-x64.zip"
  check "rtk deb sha256"       test "${RTK_DEB_SHA256:-}  rtk_${RTK_VERSION:-}-1_amd64.deb" = "$FIXTURE_RTK_CHECKSUMS"
  check "node tarball sha256"  test "${NODE_TARBALL_SHA256:-}  node-v${NODE_VERSION:-}-linux-x64.tar.xz" = "$FIXTURE_NODE_TARBALL"
  check "node binary sha256"   test "${NODE_BIN_SHA256:-}  node-v${NODE_VERSION:-}-linux-x64/bin/node" = "$FIXTURE_NODE_BIN"
  check "claude linux-x64 sha256" test "${CLAUDE_LINUX_X64_SHA256:-}" = "$FIXTURE_CLAUDE_MANIFEST_LINUX_X64"
  check "nvm install.sh sha256" test "${NVM_INSTALL_SHA256:-}  install.sh" = "$FIXTURE_NVM_INSTALL"
  check "nvm tag commit"       test "${NVM_COMMIT:-}" = "$FIXTURE_NVM_TAG_COMMIT"
  check "nvm tag v0.41.0"      test "${NVM_TAG:-}" = "v0.41.0"
  check "tla2tools sha256 (1.7.4)" test "${TLA2TOOLS_SHA256:-}  tla2tools.jar" = "$FIXTURE_TLA2TOOLS"
  check "tla2tools version 1.7.4"  test "${TLA2TOOLS_VERSION:-}" = "1.7.4"
  check "run.ts TLC_SHA256 equals the tla2tools pin" grep -qF "const TLC_SHA256 = \"$TLA2TOOLS_SHA256\";" "$repo_root/marketplace/plugins/pstack/skills/statechart/scripts/run.ts"
  check "model-check-report.sh sha equals the tla2tools pin" grep -qx "sha=$TLA2TOOLS_SHA256" "$repo_root/scripts/handover/chief-kit/model-check-report.sh"
  check "statechart probe pins the tla2tools sha" grep -qF "STATECHART_TLC_SHA256 = '$TLA2TOOLS_SHA256'" "$repo_root/scripts/himmelctl/lib/probes.js"
  check "pinned node major == .nvmrc major" test "${NODE_VERSION%%.*}" = "$(tr -d '[:space:]v' < "$repo_root/.nvmrc" | cut -d. -f1)"
  check "bun sha table covers .bun-version" test -n "$(bun_sha256 "$(tr -d '[:space:]' < "$repo_root/.bun-version")" 2>/dev/null)"
  # shellcheck disable=SC2016 # the inner shell expands $1
  check "bun_sha256 refuses an unknown version" bash -c '. "$1"; ! bun_sha256 0.0.1 >/dev/null 2>&1' _ "$pins"
else
  bad "installer-pins.sh missing ($pins)"
fi

echo "pin_fetch: verifies the sha256 and removes a tampered download"
if [ -f "$pins" ]; then
  stubs="$work/stubs"; mkdir -p "$stubs"
  cat > "$stubs/curl" <<'EOF'
#!/usr/bin/env bash
out=""
while [ $# -gt 0 ]; do
  case "$1" in
    -o) out="$2"; shift 2 ;;
    --proto|--proto-redir) shift 2 ;;
    *) shift ;;
  esac
done
cp "$PIN_TEST_SRC" "$out"
EOF
  chmod +x "$stubs/curl"
  printf 'genuine bytes\n' > "$work/genuine"
  printf 'tampered bytes\n' > "$work/tampered"
  want=$( (sha256sum "$work/genuine" 2>/dev/null || shasum -a 256 "$work/genuine") | cut -d' ' -f1)
  run_fetch() { ( PATH="$stubs:$PATH" PIN_TEST_SRC="$1" bash -c '. "$1"; pin_fetch https://example.invalid/x "$2" "$3"' _ "$pins" "$want" "$work/dest" ) >/dev/null 2>&1; }
  rm -f "$work/dest"
  check "genuine bytes accepted"          run_fetch "$work/genuine"
  check "genuine bytes left at dest"      test -s "$work/dest"
  rm -f "$work/dest"
  if run_fetch "$work/tampered"; then bad "tampered bytes rejected (pin_fetch returned 0)"; else ok "tampered bytes rejected (non-zero)"; fi
  check "tampered bytes removed from dest" test ! -e "$work/dest"
  mkdir -p "$work/flaky"
  cat > "$work/flaky/curl" <<'EOF'
#!/usr/bin/env bash
[ -e "$PIN_TEST_ONCE" ] || { : > "$PIN_TEST_ONCE"; exit 92; }
exec "$PIN_TEST_CURL" "$@"
EOF
  chmod +x "$work/flaky/curl"
  rm -f "$work/dest" "$work/once"
  if ( export PIN_TEST_ONCE="$work/once" PIN_TEST_CURL="$stubs/curl"; stubs="$work/flaky:$stubs"; run_fetch "$work/genuine" ) && [ -s "$work/dest" ] && [ -e "$work/once" ]; then
    ok "a download that fails once is fetched again"
  else
    bad "a download that fails once was not fetched again"
  fi
fi

echo "certifi: pinned past the emSign-compromised release"
f=requirements-scrapling.txt
p="$repo_root/marketplace/plugins/obsidian-triage/tools/$f"
check "$f pins certifi==2026.11.20"      grep -q '^certifi==2026\.11\.20 ' "$p"
check "$f no longer pins certifi 2026.7.22" no_match '^certifi==2026\.7\.22' "$p"
check "$f carries the wheel hash"        grep -q "sha256:$FIXTURE_CERTIFI_WHEEL" "$p"
check "$f carries the sdist hash"        grep -q "sha256:$FIXTURE_CERTIFI_SDIST" "$p"
p="$repo_root/marketplace/plugins/obsidian-triage/tools/requirements-whisper.txt"
check "requirements-whisper.txt carries no certifi (httpx2 uses truststore)" no_match '^certifi==' "$p"

echo ""
echo "Results: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
