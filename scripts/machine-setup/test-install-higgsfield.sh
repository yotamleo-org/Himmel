#!/usr/bin/env bash
# Promise: each platform installs from its own channel at a checked release tag, and an older copy that shadows the new one is reported.
set -uo pipefail

SUT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install-higgsfield.sh"
# shellcheck source=../lib/himmel-tmp.sh
. "$(dirname "$SUT")/../lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir install-higgsfield)" || exit 1
trap 'rm -rf "$T"' EXIT
FAIL=0
check() { if [ "$2" = "$3" ]; then echo "  PASS: $1"; else echo "  FAIL: $1 (want '$2', got '$3')"; FAIL=1; fi; }

mkdir -p "$T/stub" "$T/home/.local/bin" "$T/brew/bin" "$T/npm"
cat > "$T/stub/uname" <<'STUB'
#!/bin/sh
echo "$STUB_OS"
STUB
cat > "$T/upstream-install.sh" <<'STUB'
echo "install.sh $*" >> "$STUB_LOG"
printf '#!/bin/sh\necho higgsfield 9.9.9\n' > "$4/bin/higgsfield"
chmod +x "$4/bin/higgsfield"
STUB
cat > "$T/stub/curl" <<'STUB'
#!/bin/sh
echo "$*" >> "$STUB_LOG"
for a in "$@"; do case "$a" in https://*) url=$a ;; esac; out=$a; done
case "$url" in
  */releases/latest) printf '{"tag_name":"%s"}' "$STUB_TAG" > "$out" ;;
  *) cp "$STUB_INSTALLER" "$out" ;;
esac
STUB
cat > "$T/stub/brew" <<'STUB'
#!/bin/sh
echo "brew $*" >> "$STUB_LOG"
case "$1" in
  --prefix) echo "$STUB_BREW" ;;
  list) [ -x "$STUB_BREW/bin/higgsfield" ] ;;
  install|upgrade)
    printf '#!/bin/sh\necho higgsfield 9.9.9\n' > "$STUB_BREW/bin/higgsfield"
    chmod +x "$STUB_BREW/bin/higgsfield" ;;
esac
STUB
printf '#!/bin/sh\necho higgsfield 1.0.0\n' > "$T/npm/higgsfield"
chmod +x "$T/stub/"* "$T/npm/higgsfield"

run() {
  : > "$T/log"
  env HOME="$T/home" STUB_OS="$1" STUB_TAG="$2" STUB_LOG="$T/log" STUB_BREW="$T/brew" \
    STUB_INSTALLER="$T/upstream-install.sh" \
    PATH="$T/stub:$3:$T/home/.local/bin:$T/brew/bin:$PATH" bash "$SUT" >"$T/out" 2>&1
  rc=$?
}

run Linux 'v9.9.9; x' "$T/stub"
check "a malformed tag is refused" 2 "$rc"
check "nothing is run for a malformed tag" 0 "$(grep -c '^install.sh' "$T/log")"

run Linux v9.9.9 "$T/stub"
check "Linux installs" 0 "$rc"
check "the installer comes from the release tag" 1 "$(grep -c 'cli/v9.9.9/install.sh' "$T/log")"
check "it goes to the user folder and leaves hf alone" "install.sh --tag v9.9.9 --prefix $T/home/.local --no-hf" "$(grep '^install.sh' "$T/log")"

run Linux v9.9.9 "$T/npm"
check "an older copy first on PATH is reported" 4 "$rc"
rm "$T/home/.local/bin/higgsfield"

run Darwin v9.9.9 "$T/stub"
check "macOS installs" 0 "$rc"
check "macOS uses the tap" 1 "$(grep -c '^brew install higgsfield-ai/tap/higgsfield$' "$T/log")"
run Darwin v9.9.9 "$T/stub"
check "macOS upgrades an installed copy" "0 1" "$rc $(grep -c '^brew upgrade higgsfield-ai/tap/higgsfield$' "$T/log")"

exit "$FAIL"
