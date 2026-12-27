#!/usr/bin/env bash
# evidence: A freshly installed hook without --index allows and denies like the checked-in guard. A damaged release cannot replace it.
# verify: feature
# mutate: scripts/himmel/install-runtime.sh::runtime-release.py
# not-shown: release downloads and live project activation (https://github.com/yotamleo-org/Himmel)
set -uo pipefail

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
root=$(pwd -P)
. "$root/scripts/lib/prim.sh" || exit 2
work=$(tmpdir) || exit 2
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -P) || exit 2
export GOTOOLCHAIN=local
triple=$(go -C core env GOOS)-$(go -C core env GOARCH) || exit 2
name=himmel-v1-$triple
stage=$work/$name
mkdir -p "$stage/scripts/hooks/lib" "$stage/scripts/lib" "$stage/scripts/harnesses" "$stage/scripts/guardrails" "$stage/registry" || exit 2
go -C core test -c -o "$stage/himmel" ./cmd/himmel || exit 2
export HOME="$work/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset HIMMEL_RUNTIME_HOME HIMMEL_RUNTIME_TRIPLE HIMMEL_CONFIG_DIR
base=$HOME/.himmel
proj=$work/project
guard=scripts/hooks/block-unbounded-tmp-walk.sh
for f in "$guard" scripts/hooks/lib/hook-jq.sh scripts/lib/guard-empty-expansion.sh scripts/harnesses/claude.json scripts/guardrails/guards.json; do
    cp "$f" "$stage/$f" || exit 2
done
cat > "$stage/registry/guards.index.json" <<'JSON'
{"format":1,"groups":[{"id":"claude:PreToolUse:0","event":"PreToolUse","matcher":"Bash","harnesses":["claude"],"members":[{"guard":"block-unbounded-tmp-walk","script":"scripts/hooks/block-unbounded-tmp-walk.sh"}]}]}
JSON
git init -q "$proj" || exit 2
mkdir -p "$proj/.git/himmel" "$base/projects/demo" "$base/bin" || exit 2
printf 'demo\n' > "$proj/.git/himmel/project-id"
printf '{"schema":1,"id":"demo","scope":"project-local","activated":true,"paths":["%s"]}\n' "$proj" > "$base/projects/demo/policy.json"
cp "$stage/registry/guards.index.json" "$base/projects/demo/index.json" || exit 2
cp scripts/himmel/launcher.sh "$base/bin/himmel-hook" || exit 2
touch "$base/installed"
sha() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | awk '{print $1}'; }
seal() {
    (cd "$stage" && for f in himmel "$guard" scripts/hooks/lib/hook-jq.sh scripts/lib/guard-empty-expansion.sh scripts/harnesses/claude.json scripts/guardrails/guards.json registry/guards.index.json; do
        printf '%s %s\n' "$f" "$(sha "$f")"
    done) | jq -Rn '{files: [inputs | split(" ") | {key:.[0],value:.[1]}] | from_entries}' > "$stage/manifest.json" || exit 2
    printf 'locked=1\nversion=v1\nsha256.%s=%s\nmanifest.%s=%s\n' "$triple" "$(sha "$stage/himmel")" "$triple" "$(sha "$stage/manifest.json")" > "$work/pointer"
}
install_release() {
    tar -C "$work" -czf "$work/release.tar.gz" "$name" || exit 2
    bash "$root/scripts/himmel/install-runtime.sh" --pointer "$work/pointer" --archive "$work/release.tar.gz" --home "$1"
}
call() {
    jq -nc --arg cwd "$proj" --arg cmd "$1" --arg sid "$2" '{session_id:$sid,cwd:$cwd,tool_name:"Bash",tool_input:{command:$cmd}}' > "$work/input"
    (cd "$proj" && CLAUDE_PROJECT_DIR="$proj" bash "$base/bin/himmel-hook" PreToolUse hook --harness claude --event PreToolUse < "$work/input") > "$work/out" 2>"$work/err"
    rc=$?
    cat "$work/err"
}
seal
install_release "$base/runtime" || fail "fresh install"
active=$(readlink "$base/runtime/active") || fail "no active release"
call "pwd" one
[ "$rc" = 0 ] || fail "allow"
bash "$guard" < "$work/input" || fail "today refused pwd"
echo 'ok - installed hook allows pwd'
call 'find ~/himmel_tmp' two
bash "$guard" < "$work/input" 2>"$work/today"
today=$?
[ "$today" = 2 ] || fail "today allowed a walk"
[ "$rc" = 42 ] || fail "installed hook allowed a walk"
grep -qF 'block-unbounded-tmp-walk: refused' "$work/today" || fail "unexpected refusal"
jq -e --rawfile reason "$work/today" '.hookSpecificOutput | .permissionDecision == "deny" and (.permissionDecisionReason | contains($reason | rtrimstr("\n")))' "$work/out" >/dev/null || fail "same refusal reason"
echo 'ok - installed hook denies with the same reason'
for path in manifest.json scripts registry; do
    mv "$stage/$path" "$work/held" || exit 2
    if install_release "$work/empty" || [ -L "$work/empty/active" ]; then fail "published without $path"; fi
    if install_release "$base/runtime" || [ "$(readlink "$base/runtime/active")" != "$active" ]; then fail "replaced active without $path"; fi
    mv "$work/held" "$stage/$path" || exit 2
done
printf '\n' >> "$stage/$guard"
if install_release "$base/runtime"; then fail "accepted different script bytes"; fi
call pwd three
[ "$rc" = 0 ] || fail "old runtime unusable"
echo 'ok - incomplete or damaged release leaves the old hook usable'
seal
install_release "$base/runtime" || fail "same binary, new checks"
[ "$(readlink "$base/runtime/previous")" = "$active" ] || fail "lost previous release"
cmp "$stage/$guard" "$(dirname "$(readlink "$base/runtime/active")")/$guard" || fail "same binary overwrote its old checks"
printf '\n' >> "$(dirname "$(readlink "$base/runtime/active")")/$guard"
call pwd four
[ "$rc" = 42 ] || fail "changed check ran"
grep -qF "$guard" "$work/err" || fail "changed installed check"
echo 'ok - a changed installed check denies'
echo 'EVIDENCE-CLAIM holds'
