#!/usr/bin/env bash
# check25-tools.sh -- install what Check 25 verify mode needs on a Linux CI runner image, as root.
# Shared by guest-provision.sh, gcp-image.sh and gcp-runner-startup.sh. Flags: --dry-run prints every command and runs none; --verify exits 1 unless every tool and the runner's linger are present.
set -uo pipefail

NODE_VERSION=26.13.1
NODE_SHA256=5c063e46bab0fbc1c17cc445d7ff129cbdcd0471be6ed83b6ab864f8143bc864
BUN_VERSION=1.4.5
BUN_SHA256=94559b3b528995a49452f9f2404cec74f2efd7d06e0a000a8cd214b02c3666eb
GITLEAKS_VERSION=8.30.1
GITLEAKS_SHA256=551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb
PLAYWRIGHT_VERSION=1.65.2
BROWSERS=/opt/playwright
W=/var/cache/check25
TOOLS="gitleaks node npm bun chromium bwrap ffmpeg ffprobe shellcheck systemd-run loginctl"

mode=install
case "${1:-}" in
    "") ;;
    --dry-run) mode=dry ;;
    --verify) mode=verify ;;
    *) echo "check25-tools: usage: check25-tools.sh [--dry-run|--verify]" >&2; exit 2 ;;
esac

if [ "$mode" = verify ]; then
    missing=""
    for t in $TOOLS; do command -v "$t" > /dev/null 2>&1 || missing="$missing $t"; done
    [ "$(node --version 2> /dev/null)" = "v${NODE_VERSION}" ] || missing="$missing node-v${NODE_VERSION}"
    linger="$(loginctl show-user runner --property=Linger --value 2> /dev/null || true)"
    [ "$linger" = yes ] || missing="$missing linger"
    [ -z "$missing" ] || { echo "check25-tools: missing:$missing" >&2; exit 1; }
    echo "check25-tools: all present"
    exit 0
fi

run() {
    if [ "$mode" = dry ]; then printf 'DRY-RUN %s\n' "$*"; else printf '+ %s\n' "$*"; "$@" || exit 1; fi
}
sh_run() {
    if [ "$mode" = dry ]; then printf 'DRY-RUN %s\n' "$1"; else printf '+ %s\n' "$1"; bash -euo pipefail -c "$1" || exit 1; fi
}

[ "$mode" = dry ] || [ "$(id -u)" = 0 ] || { echo "check25-tools: run as root" >&2; exit 3; }

run apt-get install -y --no-install-recommends bubblewrap ffmpeg shellcheck systemd curl ca-certificates xz-utils unzip
run install -d -m 700 "$W"
sh_run "id runner >/dev/null 2>&1 || useradd --create-home --shell /bin/bash runner"
sh_run "curl -fsSLo ${W}/node.txz https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz && echo '${NODE_SHA256}  ${W}/node.txz' | sha256sum -c - && tar -xJf ${W}/node.txz -C /usr/local --strip-components=1 && rm -f ${W}/node.txz && node --version | grep -qx v${NODE_VERSION}"
sh_run "curl -fsSLo ${W}/bun.zip https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/bun-linux-x64.zip && echo '${BUN_SHA256}  ${W}/bun.zip' | sha256sum -c - && unzip -q -o -d ${W}/bun-x ${W}/bun.zip && install -m 755 ${W}/bun-x/bun-linux-x64/bun /usr/local/bin/bun && rm -rf ${W}/bun.zip ${W}/bun-x"
sh_run "curl -fsSLo ${W}/gitleaks.tgz https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz && echo '${GITLEAKS_SHA256}  ${W}/gitleaks.tgz' | sha256sum -c - && tar -xzf ${W}/gitleaks.tgz -C /usr/local/bin gitleaks && rm -f ${W}/gitleaks.tgz"
sh_run "PLAYWRIGHT_BROWSERS_PATH=${BROWSERS} npx --yes playwright@${PLAYWRIGHT_VERSION} install --with-deps chromium-headless-shell"
sh_run "ln -sf \"\$(ls -d ${BROWSERS}/chromium_headless_shell-*/chrome-headless-shell-linux*/chrome-headless-shell | tail -n 1)\" /usr/local/bin/chromium && chmod -R a+rX ${BROWSERS}"
run loginctl enable-linger runner
sh_run "printf 'kernel.apparmor_restrict_unprivileged_userns = 0\\n' > /etc/sysctl.d/60-himmel-ci-userns.conf"
run sysctl -w kernel.apparmor_restrict_unprivileged_userns=0
