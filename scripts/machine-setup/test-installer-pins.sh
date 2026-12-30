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

FIXTURE_BUN_SHASUMS='a88270d43012c3dd0bf41f1977af753851c383b179c889ae1dba822c43533b8e  bun-linux-x64.zip'
FIXTURE_UV_SHA256='5ef099434875a9c9178db4c6d058b829f9b0619aaf9258ee38dec848acc216b9  uv-x86_64-unknown-linux-gnu.tar.gz'
FIXTURE_RTK_CHECKSUMS='3dcbde4faf990e725cbfc2407351eac682fa8d65f2580f426d7de1509b8e0a5e  rtk_1.4.0-1_amd64.deb'
FIXTURE_NODE_TARBALL='382e7f8a496c242fcfa2063d23d7904cb5b0629a6cb059e26548f047511e41ae  node-v26.15.1-linux-x64.tar.xz'
FIXTURE_NODE_BIN='6ed25b3b5f44fc7cc4802bd4e71535b0a55a0b693f4d60c7f134b0ee06042a33  node-v26.15.1-linux-x64/bin/node'
FIXTURE_CLAUDE_MANIFEST_LINUX_X64='b4867406bbf4053e627d466a46dde08b509962e4f0cd240deefc08ed440617d5'
FIXTURE_NVM_INSTALL='0c41bdc6d7fb9aa87d07a6e2dbac8584bc0ef76d59a2bfab625a83fe36917b80  install.sh'
FIXTURE_NVM_TAG_COMMIT='2c3c81460220c3164d991cfcd68f130dc85e25e2'
FIXTURE_GH_CHECKSUMS='09e70fd99387e52be0194131aafbac111d3404970ccc0a936f77654bba5f691e  gh_2.108.0_linux_amd64.tar.gz'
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
  check "go version is the go line of core/go.mod" test "${GO_VERSION:-}" = "$(awk '$1 == "go" { print $2 }' "$repo_root/core/go.mod")"
  check "go version is the go line of controlplane/go.mod" test "${GO_VERSION:-}" = "$(awk '$1 == "go" { print $2 }' "$repo_root/controlplane/go.mod")"
  check "go linux-x64 sha256" test "${GO_LINUX_X64_SHA256:-}  go${GO_VERSION:-}.linux-amd64.tar.gz" = "174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91  go1.27.5.linux-amd64.tar.gz"
  check "uv sha256"            test "${UV_SHA256:-}  uv-x86_64-unknown-linux-gnu.tar.gz" = "$FIXTURE_UV_SHA256"
  check "uv version 0.14.0"   test "${UV_VERSION:-}" = "0.14.0"
  check "bun sha256 (1.5.0)"   test "$(bun_sha256 1.5.0 2>/dev/null):  bun-linux-x64.zip" = "${FIXTURE_BUN_SHASUMS%%  *}:  bun-linux-x64.zip"
  while read -r asset digest; do
    check "Bun 1.5.0 $asset" test "$(bun_sha256 1.5.0 "$asset")" = "$digest"
  done <<'PINS'
bun-darwin-aarch64 f194c2c97c18cf3b1e55b5be86bcc6f31d8fb614e196da266986df44027e6e67
bun-darwin-x64 02fc11bf84ae4fc0ff8b63e744f4e25599a277109e144f65b0e2f491bc9e29d5
bun-linux-aarch64 24f0230bcb70747cf48920197a22ba4e057d67636381a3a764b6a77f7062f159
bun-linux-x64-baseline 95e57eecbe15d4570b0353bad0e9eee33656c8a4e533aee867781adbe2da701d
bun-linux-x64 a88270d43012c3dd0bf41f1977af753851c383b179c889ae1dba822c43533b8e
PINS
  if bun_sha256 1.5.0 bun-unknown 2>/dev/null; then bad "unknown target accepted"; else ok "unknown target refused"; fi
  check "Bun has no checksum download" no_match 'SHASUMS|curl ' "$repo_root/scripts/lib/bun-install.sh"
  check "rtk deb sha256"       test "${RTK_DEB_SHA256:-}  rtk_${RTK_VERSION:-}-1_amd64.deb" = "$FIXTURE_RTK_CHECKSUMS"
  check "gh linux-amd64 sha256 (2.108.0)" test "${GH_LINUX_AMD64_SHA256:-}  gh_${GH_VERSION:-}_linux_amd64.tar.gz" = "$FIXTURE_GH_CHECKSUMS"
  check "ubuntu.sh installs gh from its pin" grep -q 'GH_LINUX_AMD64_SHA256' "$ubuntu"
  check "node tarball sha256" test "${NODE_TARBALL_SHA256:-}  node-v${NODE_VERSION:-}-linux-x64.tar.xz" = "$FIXTURE_NODE_TARBALL"
  check "node binary sha256"   test "${NODE_BIN_SHA256:-}  node-v${NODE_VERSION:-}-linux-x64/bin/node" = "$FIXTURE_NODE_BIN"
  check "claude linux-x64 sha256" test "${CLAUDE_LINUX_X64_SHA256:-}" = "$FIXTURE_CLAUDE_MANIFEST_LINUX_X64"
  check "nvm install.sh sha256" test "${NVM_INSTALL_SHA256:-}  install.sh" = "$FIXTURE_NVM_INSTALL"
  check "nvm tag commit"       test "${NVM_COMMIT:-}" = "$FIXTURE_NVM_TAG_COMMIT"
  check "nvm tag v0.42.0"      test "${NVM_TAG:-}" = "v0.42.0"
  check "tla2tools sha256 (1.7.4)" test "${TLA2TOOLS_SHA256:-}  tla2tools.jar" = "$FIXTURE_TLA2TOOLS"
  check "tla2tools version 1.7.4"  test "${TLA2TOOLS_VERSION:-}" = "1.7.4"
  check "run.ts TLC_SHA256 equals the tla2tools pin" grep -qF "const TLC_SHA256 = \"$TLA2TOOLS_SHA256\";" "$repo_root/marketplace/plugins/pstack/skills/statechart/scripts/run.ts"
  check "model-check-report.sh sha equals the tla2tools pin" grep -qx "sha=$TLA2TOOLS_SHA256" "$repo_root/scripts/handover/chief-kit/model-check-report.sh"
  check "statechart probe pins the tla2tools sha" grep -qF "STATECHART_TLC_SHA256 = '$TLA2TOOLS_SHA256'" "$repo_root/scripts/himmelctl/lib/probes.js"
  check "pinned node major == .nvmrc major" test "${NODE_VERSION%%.*}" = "$(tr -d '[:space:]v' < "$repo_root/.nvmrc" | cut -d. -f1)"
  check "bun sha table covers .bun-version" test -n "$(bun_sha256 "$(tr -d '[:space:]' < "$repo_root/.bun-version")" 2>/dev/null)"
  bv=$(tr -d '[:space:]' < "$repo_root/.bun-version")
  bs=$(bun_sha256 "$bv" 2>/dev/null)
  for f in .github/ci-image/Dockerfile scripts/ci/gcp-runner-startup.sh scripts/vm/ci-runner/check25-tools.sh scripts/station-ops/gcp-worker.sh; do
    check "$f pins .bun-version" grep -Fqx -e "BUN_VERSION=$bv" -e "ARG BUN_VERSION=$bv" "$repo_root/$f"
    check "$f pins that version's sha256" grep -Fqx -e "BUN_SHA256=$bs" -e "ARG BUN_SHA256=$bs" "$repo_root/$f"
  done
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
if [ -n "${PIN_TEST_MARKER:-}" ]; then touch "$PIN_TEST_MARKER"; fi
[[ " $* " == *" --tlsv1.2 "* ]] || exit 1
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
  run_fetch() { ( PATH="${fetch_path:-$stubs}:$PATH" PIN_TEST_SRC="$1" bash -c '. "$1"; pin_fetch https://example.invalid/x "$2" "$3"' _ "$pins" "$want" "$work/dest" ) >/dev/null 2>&1; }
  rm -f "$work/dest"
  check "genuine bytes accepted"          run_fetch "$work/genuine"
  check "genuine bytes left at dest"      test -s "$work/dest"
  if PATH="$stubs:$PATH" PIN_TEST_MARKER="$work/fetched" PIN_TEST_SRC="$work/genuine" pin_fetch https://example.invalid/x "$want"$'\n'"$want" "$work/bad" 2>/dev/null; then
    bad "multiple digests accepted"
  fi
  check "invalid digest rejected before download" test ! -e "$work/fetched"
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
  if ( export PIN_TEST_ONCE="$work/once" PIN_TEST_CURL="$stubs/curl"; fetch_path="$work/flaky:$stubs"; run_fetch "$work/genuine" ) && [ -s "$work/dest" ] && [ -e "$work/once" ]; then
    ok "a download that fails once is fetched again"
  else
    bad "a download that fails once was not fetched again"
  fi
fi

echo "Bun bootstrap: exercise extraction, verification and reuse without a network"
bun_fixture() (
  cd "$work" || exit 1
  export HOME="$work/bun-home" BUN_INSTALL="relative bun" PATH="$stubs:$PATH"
  export PIN_TEST_SRC="$work/bun.zip" PIN_TEST_MARKER="$work/bun-fetched"
  mkdir -p scripts/{lib,machine-setup} bun-linux-aarch64 || exit 1
  cp "$repo_root/scripts/lib/prim.sh" scripts/lib/ || exit 1
  cp "$pins" scripts/machine-setup/installer-pins.sh || exit 1
  printf '1.5.0\n' > .bun-version
  cat > bun-linux-aarch64/bun <<'BUN'
#!/bin/sh
[ "$1" = --version ] && echo fixture
BUN
  python3 -I -m zipfile -c bun.zip bun-linux-aarch64 || exit 1
  digest=$( (sha256sum bun.zip 2>/dev/null || shasum -a 256 bun.zip) | cut -d' ' -f1) || exit 1
  cat >> scripts/machine-setup/installer-pins.sh <<'PIN'
bun_sha256() { [ "$1:$2" = 1.5.0:bun-linux-aarch64 ] && echo "$digest"; }
PIN
  cat > "$stubs/uname" <<'UNAME'
#!/bin/sh
case "$1" in -s) echo Linux ;; -m) echo aarch64 ;; esac
UNAME
  chmod +x "$stubs/uname" || exit 1
  # shellcheck disable=SC1091
  . "$repo_root/scripts/lib/bun-install.sh"
  PIN_TEST_SRC="$work/tampered" install_pinned_bun "$work" && exit 1
  [ -f "$PIN_TEST_MARKER" ] && [ ! -e "$BUN_INSTALL/bin/bun" ] && [ -z "$(ls -A "$BUN_INSTALL/bin")" ] || exit 1
  install_pinned_bun "$work" || exit 1
  [ "$(bun --version)" = fixture ] || exit 1
  rm "$PIN_TEST_MARKER" || exit 1
  install_pinned_bun "$work" && [ ! -e "$PIN_TEST_MARKER" ] || exit 1
  cd "$HOME" || exit 1
  [ "$(bun --version)" = fixture ] && [ "$("$HOME/.local/bin/bun" --version)" = fixture ]
)
check "Bun rejects tampering, installs once and remains callable after cd" bun_fixture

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
