#!/usr/bin/env bash
# scripts/himmel/test-launcher.sh - the launcher passes the runtime's output and exit 42 through and fails a blocking event closed.
# Promise: a missing, tampered, crashing or cut-off runtime would let a blocking hook event through, or a deliberate deny would be lost.
# Platform guard: Linux/macOS bash 3.2+ (tar, sha256sum or shasum). Uses stub binaries; a stub curl proves the launcher never fetches.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../lib/prim.sh
. "$HERE/../lib/prim.sh"
# shellcheck source=fixtures/runtime.sh
. "$HERE/fixtures/runtime.sh"
tmp="$(tmpdir)" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home"; mkdir -p "$HOME"
unset HIMMEL_RUNTIME_ARCHIVE_DIR HIMMEL_RUNTIME_TRIPLE
fails=0; passes=0
pass()  { echo "ok - $1"; passes=$((passes+1)); }
flunk() { echo "FAIL - $1"; fails=$((fails+1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else flunk "$1: [$2]!=[$3]"; fi; }

sha_of() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | awk '{ print $1 }'; else shasum -a 256 "$1" | awk '{ print $1 }'; fi; }
case "$(uname -s)" in Linux) os=linux ;; Darwin) os=darwin ;; *) echo "SKIP: unsupported os"; exit 0 ;; esac
case "$(uname -m)" in x86_64|amd64) arch=amd64 ;; aarch64|arm64) arch=arm64 ;; *) echo "SKIP: unsupported arch"; exit 0 ;; esac
triple="$os-$arch"
LAUNCH="$HERE/launcher.sh"

install_stub() {
    local home=$1 stage="$tmp/stage.$RANDOM" digest manifest
    mkdir -p "$stage/himmel-v1.0.0-$triple"
    cat > "$stage/himmel-v1.0.0-$triple/himmel" <<'STUB'
#!/bin/sh
case "${STUB_MODE:-ok}" in
    ok) printf 'args=%s stdin=%s\n' "$*" "$(cat)"; exit 0 ;;
    deny) printf '{"decision":"deny","reason":"nope"}\n'; exit 42 ;;
    cut) printf '{"decision":"de'; exit 42 ;;
    empty) exit 42 ;;
    array) printf '[1]\n'; exit 42 ;;
    multi) printf '1\n{"decision":"allow"}\n'; exit 42 ;;
    crash) printf 'partial output'; exit 3 ;;
    usage) exit 2 ;;
    sig) kill -9 $$ ;;
esac
STUB
    chmod 755 "$stage/himmel-v1.0.0-$triple/himmel"
    manifest=$(stub_manifest "$stage/himmel-v1.0.0-$triple") || exit 1
    tar -C "$stage" -czf "$stage/rel.tar.gz" "himmel-v1.0.0-$triple"
    digest=$(sha_of "$stage/himmel-v1.0.0-$triple/himmel")
    printf 'locked=1\nversion=v1.0.0\nsha256.%s=%s\n' "$triple" "$digest" > "$stage/pointer"
    printf 'manifest.%s=%s\n' "$triple" "$manifest" >> "$stage/pointer"
    bash "$HERE/install-runtime.sh" --pointer "$stage/pointer" --archive "$stage/rel.tar.gz" --home "$home" >/dev/null 2>&1 || { echo "FAIL: stub install" >&2; exit 1; }
    echo "$manifest"
}

run() {
    local mode=$1; shift
    out=$(printf 'payload-bytes' | STUB_MODE=$mode HIMMEL_RUNTIME_HOME="$home" bash "$LAUNCH" "$@" 2>"$tmp/err"); rc=$?
    err=$(cat "$tmp/err")
}

mkdir -p "$tmp/bin"
printf '#!/bin/sh\necho "$@" >> "%s/curl.log"\nexit 7\n' "$tmp" > "$tmp/bin/curl"; chmod 755 "$tmp/bin/curl"
PATH="$tmp/bin:$PATH"

home="$tmp/h"; digest=$(install_stub "$home")

run ok PreToolUse hook pre
check "success: exit 0" "$rc" "0"
check "success: stdout and stdin pass through, args reach the runtime" "$out" "args=hook pre stdin=payload-bytes"

run deny PreToolUse hook pre
check "deny: exit 42 passes through" "$rc" "42"
check "deny: the complete decision passes through" "$out" '{"decision":"deny","reason":"nope"}'
run deny PostToolUse hook post
check "deny on a non-blocking event: exit 42 passes through" "$rc" "42"

run crash PreToolUse hook pre
check "crash on a blocking event: denied with 42" "$rc" "42"
check "crash: the deny is a JSON decision" "$(printf '%s' "$out" | jq -r .decision)" "deny"
check "crash: the runtime's partial output is not forwarded" "$(printf '%s' "$out" | grep -c partial)" "0"
run crash PostToolUse hook post
check "crash on a non-blocking event: allowed with 0" "$rc" "0"
run usage UserPromptSubmit hook x
check "usage status 2 on a blocking event: denied, never read as allow" "$rc" "42"
run sig Stop hook x
check "killed by a signal on a blocking event: denied" "$rc" "42"

run cut PreToolUse hook pre
check "cut-off decision on a blocking event: denied" "$rc" "42"
check "cut-off decision: only the launcher's complete JSON is printed" "$(printf '%s' "$out" | jq -r .decision)" "deny"
run empty PreToolUse hook pre
check "exit 42 with no decision: replaced by a complete deny" "$(printf '%s' "$out" | jq -r .decision)" "deny"
run array PreToolUse hook pre
check "exit 42 with a non-object decision: replaced by a complete deny" "$(printf '%s' "$out" | jq -r .decision)" "deny"
run multi PreToolUse hook pre
check "exit 42 with several JSON values: replaced by a complete deny" "$(printf '%s' "$out" | jq -r .decision)" "deny"
run cut PostToolUse hook post
check "cut-off decision on a non-blocking event: allowed" "$rc" "0"

run ok
check "no event: usage error" "$rc" "2"

cp "$home/store/$digest/manifest.json" "$tmp/original"
printf ' ' >> "$home/store/$digest/manifest.json"
run ok PreToolUse hook pre
check "a modified manifest: denied before a new session can pin it" "$rc" "42"
cp "$tmp/original" "$home/store/$digest/manifest.json"
printf 'tampered' >> "$home/store/$digest/himmel"
run ok PreToolUse hook pre
check "a file that no longer matches its digest: denied" "$rc" "42"
check "tampered: the reason says so" "$(printf '%s' "$out" | jq -r .reason | grep -c digest)" "1"
run ok SessionStart hook s
check "tampered, non-blocking event: allowed with a warning" "$rc" "0"
check "tampered, non-blocking event: warns on stderr" "$(printf '%s' "$err" | grep -c digest)" "1"

home2="$tmp/h2"; digest2=$(install_stub "$home2"); home="$home2"
rm -f "$home2/provenance/$digest2"
run ok PreToolUse hook pre
check "no provenance record: denied" "$rc" "42"
printf 'sha256=%s\ntriple=plan9-mips\n' "$digest2" > "$home2/provenance/$digest2"
run ok PreToolUse hook pre
check "provenance for another platform: denied" "$rc" "42"

home3="$tmp/h3"; install_stub "$home3" >/dev/null; home="$home3"
rm -f "$home3/active"
run ok PreToolUse hook pre
check "missing active link on a blocking event: denied" "$rc" "42"
run ok SessionStart hook s
check "missing active link on a non-blocking event: allowed" "$rc" "0"
ln -s "$tmp/elsewhere" "$home3/active"
run ok PreToolUse hook pre
check "active link that leaves the store: denied" "$rc" "42"

home="$tmp/legacy"
legacy=$(sha_of "$home2/store/$digest2/himmel")
mkdir -p "$home/store/$legacy" "$home/provenance"
cp "$home2/store/$digest2/himmel" "$home/store/$legacy/himmel"
ln -s "$home/store/$legacy/himmel" "$home/active"
printf 'sha256=%s\ntriple=%s\n' "$legacy" "$triple" > "$home/provenance/$legacy"
run ok PreToolUse hook pre
check "existing binary-only install still launches before the first upgrade" "$rc" "0"
printf 'changed' >> "$home/store/$legacy/himmel"
run ok PreToolUse hook pre
check "existing binary-only install still verifies its digest" "$rc" "42"

home="$tmp/never-made"
run ok PreToolUse hook pre
check "no runtime home at all: denied" "$rc" "42"
check "the launcher never ran curl" "$([ -e "$tmp/curl.log" ] && echo yes || echo no)" "no"

echo "passes=$passes fails=$fails"
[ "$fails" -eq 0 ]
