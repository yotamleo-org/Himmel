#!/usr/bin/env bash
set -euo pipefail

LUNA_REMOTE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --luna-remote) [[ $# -ge 2 ]] || { echo "ERROR: --luna-remote requires a value" >&2; exit 2; }; LUNA_REMOTE="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ -n "$LUNA_REMOTE" ]]; then
  echo "ERROR: --luna-remote is not supported by the delegated himmelctl flow yet." >&2
  echo "  Clone the vault manually first:  git clone $LUNA_REMOTE ~/Documents/luna" >&2
  echo "  then re-run this script WITHOUT --luna-remote." >&2
  exit 1
fi

REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
# shellcheck disable=SC2034
HIMMEL_PATH="$HOME/github/himmel"

# shellcheck source=installer-pins.sh
. "$REPO_ROOT/scripts/machine-setup/installer-pins.sh"

if [ "$(uname -m)" != "x86_64" ]; then
  echo "ERROR: this installer pins linux-x64 artifacts; $(uname -m) is not supported" >&2
  exit 1
fi

PIN_TMP="$(mktemp -d "${TMPDIR:-/tmp}/himmel-pins.XXXXXX")" || exit 1  # prim-ok: root-owned download dir, apt must read the .deb
chmod 0755 "$PIN_TMP"
trap 'rm -rf "$PIN_TMP"' EXIT

mkdir -p "$HOME/.local/bin"
export PATH="$HOME/.local/bin:$PATH"

TOTAL_STEPS=11
STEP=0

step() {
  STEP=$((STEP + 1))
  echo ""
  echo "══════════════════════════════════════════════"
  echo "[$STEP/$TOTAL_STEPS] $1"
  echo "══════════════════════════════════════════════"
}

step "Update package manager"
sudo apt update
sudo apt upgrade -y

step "Install core tools: git, Python, jq, curl, shellcheck, gitleaks, shfmt, coreutils; then ffmpeg, ripgrep, fd"
sudo apt install -y git python3 python3-pip jq curl xz-utils shellcheck gitleaks shfmt coreutils
sudo apt install -y ffmpeg ripgrep fd-find \
  || echo "  WARN: ffmpeg, ripgrep and fd-find are not all installed; setup goes on. Later: sudo apt-get install -y ffmpeg ripgrep fd-find" >&2

step "Install nvm + Node from .nvmrc"
export NVM_DIR="$HOME/.nvm"
nvm_head() { git -C "$NVM_DIR" rev-parse HEAD 2>/dev/null || true; }
if [ "$(nvm_head)" != "$NVM_COMMIT" ]; then
  pin_fetch "https://raw.githubusercontent.com/nvm-sh/nvm/${NVM_TAG}/install.sh" \
    "$NVM_INSTALL_SHA256" "$PIN_TMP/nvm-install.sh"
  NVM_INSTALL_VERSION="$NVM_COMMIT" bash "$PIN_TMP/nvm-install.sh"
  if [ "$(nvm_head)" != "$NVM_COMMIT" ]; then
    echo "ERROR: nvm at $NVM_DIR is not the pinned ${NVM_TAG} commit ${NVM_COMMIT}" >&2
    exit 1
  fi
fi
# shellcheck disable=SC1091
. "$NVM_DIR/nvm.sh"
NVMRC_VERSION="$(cat "$REPO_ROOT/.nvmrc")"
NODE_DIR="$NVM_DIR/versions/node/v${NODE_VERSION}"
if [ ! -x "$NODE_DIR/bin/node" ]; then
  pin_fetch "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
    "$NODE_TARBALL_SHA256" "$PIN_TMP/node.tar.xz"
  mkdir -p "$NODE_DIR"
  if ! tar -xf "$PIN_TMP/node.tar.xz" -C "$NODE_DIR" --strip-components=1; then
    rm -rf "$NODE_DIR"
    echo "ERROR: could not unpack the node tarball" >&2
    exit 1
  fi
fi
printf '%s  %s\n' "$NODE_BIN_SHA256" "$NODE_DIR/bin/node" | sha256sum -c - >/dev/null \
  || { echo "ERROR: node $NODE_VERSION binary does not match the pinned sha256" >&2; exit 1; }
nvm install "$NODE_VERSION"
nvm use "$NODE_VERSION"
nvm alias default "$NODE_VERSION"

ACTUAL_MAJOR="$(node --version | sed 's/^v\([0-9]*\).*/\1/')"
_nv="${NVMRC_VERSION#v}"
EXPECT_MAJOR="${_nv%%.*}"
if [ "$ACTUAL_MAJOR" != "$EXPECT_MAJOR" ]; then
  echo "ERROR: node major $ACTUAL_MAJOR != expected $EXPECT_MAJOR from .nvmrc"
  exit 1
fi
echo "Node $(node --version) active (.nvmrc=$NVMRC_VERSION, pinned $NODE_VERSION)"

step "Install uv + uvx"
# shellcheck disable=SC2153 # UV_* come from installer-pins.sh
pin_fetch "https://github.com/astral-sh/uv/releases/download/${UV_VERSION}/uv-x86_64-unknown-linux-gnu.tar.gz" \
  "$UV_SHA256" "$PIN_TMP/uv.tar.gz"
tar -xzf "$PIN_TMP/uv.tar.gz" -C "$PIN_TMP"
install -m 0755 "$PIN_TMP/uv-x86_64-unknown-linux-gnu/uv" "$PIN_TMP/uv-x86_64-unknown-linux-gnu/uvx" "$HOME/.local/bin/"
uv --version

step "Install bun (qmd fork updater + jira CLI hard dependency)"
BUN_VERSION="$(tr -d '[:space:]' < "$REPO_ROOT/.bun-version")"
BUN_SHA256="$(bun_sha256 "$BUN_VERSION")"
pin_fetch "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-x64.zip" \
  "$BUN_SHA256" "$PIN_TMP/bun.zip"
python3 -m zipfile -e "$PIN_TMP/bun.zip" "$PIN_TMP/bun-x"
mkdir -p "$HOME/.bun/bin"
install -m 0755 "$PIN_TMP/bun-x/bun-linux-x64/bun" "$HOME/.bun/bin/bun"
ln -sf bun "$HOME/.bun/bin/bunx"
export PATH="$HOME/.bun/bin:$PATH"
# shellcheck disable=SC2016 # the literal $HOME/$PATH belong in the rc file
bun_path_line='export PATH="$HOME/.bun/bin:$PATH"'
grep -qsF "$bun_path_line" "$HOME/.bashrc" || printf '\n# bun (himmel installer)\n%s\n' "$bun_path_line" >> "$HOME/.bashrc"
bun --version

step "Install gh (GitHub CLI, pinned release tarball)"
# shellcheck disable=SC2153 # GH_* come from installer-pins.sh
pin_fetch "https://github.com/cli/cli/releases/download/v${GH_VERSION}/gh_${GH_VERSION}_linux_amd64.tar.gz" \
  "$GH_LINUX_AMD64_SHA256" "$PIN_TMP/gh.tar.gz"
tar -xzf "$PIN_TMP/gh.tar.gz" -C "$PIN_TMP"
install -m 0755 "$PIN_TMP/gh_${GH_VERSION}_linux_amd64/bin/gh" "$HOME/.local/bin/gh"
gh --version

step "Install Claude Code CLI (native installer — no npm dependency)"
pin_fetch "https://downloads.claude.ai/claude-code-releases/${CLAUDE_VERSION}/linux-x64/claude" \
  "$CLAUDE_LINUX_X64_SHA256" "$PIN_TMP/claude"
chmod +x "$PIN_TMP/claude"
"$PIN_TMP/claude" install "$CLAUDE_VERSION"
claude --version

step "Install RTK"
pin_fetch "https://github.com/rtk-ai/rtk/releases/download/v${RTK_VERSION}/rtk_${RTK_VERSION}-1_amd64.deb" \
  "$RTK_DEB_SHA256" "$PIN_TMP/rtk.deb"
sudo apt install -y "$PIN_TMP/rtk.deb"
rm -rf "$PIN_TMP"
rtk --version

step "Clone himmel repo"
mkdir -p "$(dirname "$HIMMEL_PATH")"
if [ -d "$HIMMEL_PATH/.git" ]; then
  git -C "$HIMMEL_PATH" fetch --all --prune
  git -C "$HIMMEL_PATH" merge --ff-only '@{u}' 2>/dev/null \
    || echo "  note: himmel clone not fast-forward-updatable (diverged/dirty/detached HEAD) — reusing the existing checkout; update it manually if a newer himmel is needed" >&2
else
  git clone https://github.com/yotamleo-org/Himmel.git "$HIMMEL_PATH" # env-literal-ok: the machine bootstrap clones the one himmel repo; leak-allow: hostname that repo
fi
cd "$HIMMEL_PATH"

bash scripts/hooks/check-hookspath.sh

rtk_settings="$HOME/.claude/settings.json"
rtk_settings_bak=""
if [ -f "$rtk_settings" ]; then
  rtk_settings_bak=$(mktemp)
  cp "$rtk_settings" "$rtk_settings_bak"
fi
if ! { rtk init -g --auto-patch \
       && bash "$HIMMEL_PATH/scripts/lib/reconcile-rtk-hook.sh" "$rtk_settings" "$HIMMEL_PATH"; }; then
  if [ -n "$rtk_settings_bak" ]; then
    cp "$rtk_settings_bak" "$rtk_settings"
  else
    rm -f "$rtk_settings"
  fi
  rm -f "$rtk_settings_bak"
  echo "ERROR: rtk hook wiring failed — settings.json restored to its pre-init state" >&2
  exit 1
fi
rm -f "$rtk_settings_bak"
cd -

step "Report the Codex sandbox floor (read-only; the root install is yours to run)"
bash "$HIMMEL_PATH/scripts/machine-setup/codex-floor-advisory.sh" || echo "  WARNING: Codex floor report failed - continuing"

step "Delegate himmel/luna wiring to himmelctl bootstrap"
echo "NOTICE: himmel/luna wiring in this script is soft-deprecated -- delegating to himmelctl bootstrap. Hard-remove is deferred."
DETECT_RC=0
bash "$HIMMEL_PATH/scripts/lib/user-scope-install.sh" || DETECT_RC=$?
if [ "$DETECT_RC" -eq 1 ]; then
  echo "A new install is per project. Go to your own project and run:"
  echo "  cd <your-project>"
  echo "  HIMMELCTL_REPO_ROOT=\"$HIMMEL_PATH\" bash \"$HIMMEL_PATH/scripts/himmelctl/bootstrap.sh\""
  exit 0
fi
cd "$HIMMEL_PATH"
HIMMELCTL_REPO_ROOT="$HIMMEL_PATH" exec bash "$HIMMEL_PATH/scripts/himmelctl/bootstrap.sh" --default-scope user
