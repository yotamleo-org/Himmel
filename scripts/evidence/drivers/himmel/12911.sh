#!/usr/bin/env bash
# evidence: A provider-instances.sh dry run on a synthetic scratch root lists every folder it would make under that root, none under the system temp folder, and removes its own scratch folder when the run ends.
# verify: feat
# mutate: scripts/t3/provider-instances.sh::dry run scratch folder $WORK (removed on exit)
set -uo pipefail
# not-shown: A real T3 trial and the CLAUDE_CODE_TMPDIR setting of Claude instances, which stays in place (https://github.com/pingdotgg/t3code is not run).

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }
setup_error() { echo "fixture setup failed: $1" >&2; exit 2; }

base="$(mktemp -d "$HOME/ev12911.XXXXXX")" || setup_error tmpdir # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf -- "$base"' EXIT
base="$(cd "$base" && pwd -P)" || setup_error tmpdir
mkdir -p "$base/root" "$base/ram" || setup_error dirs
tree="$PWD"
r="$base/repo"
mkdir -p "$r/scripts/himmelctl" || setup_error "fixture checkout"
for d in lib lanes t3 codex guardrails antigravity himmelctl/lib; do
    cp -R "$tree/scripts/$d" "$r/scripts/$d" || setup_error "fixture checkout: scripts/$d"
done
cp "$tree/scripts/chokepoints.json" "$r/scripts/chokepoints.json" || setup_error "fixture checkout: chokepoints.json"
cat > "$base/stub.sh" <<'STUB'
#!/bin/sh
case "$1" in --purposes) echo "{}" ;; --list) ;; *) exit 2 ;; esac
STUB
cat > "$r/scripts/lanes/profile-settings.sh" <<'RES'
#!/bin/sh
echo "/stable/h1/$1.json"
RES
cp "$base/stub.sh" "$r/scripts/t3/antigravity-profiles.sh" || setup_error stubs
cp "$base/stub.sh" "$r/scripts/codex/codex-profiles.sh" || setup_error stubs
chmod +x "$r/scripts/lanes/profile-settings.sh" || setup_error stubs
git -C "$r" init -q || setup_error "fixture checkout: git init"
printf '{"providerInstances":{}}\n' > "$base/settings.json"

out="$(env -i PATH="$PATH" HOME="$HOME" TMPDIR="$base/ram" HIMMEL_TMP_ROOT="$base/root" T3_PI_PROFILES=alpha \
    bash "$r/scripts/t3/provider-instances.sh" --dry-run --settings-file "$base/settings.json" 2>&1)"; rc=$?
echo "dry run exit $rc"
[ "$rc" -eq 0 ] || setup_error "the dry run exited $rc: $(printf '%s\n' "$out" | head -n 3)"

listed="$(grep -E '^provider-instances: dry run (scratch folder|would make) ' <<<"$out" | sed -E 's/^provider-instances: dry run (scratch folder|would make) //; s/ \(removed on exit\)$//')"
printf "%s\n" "$listed" | sed -e "s#^$base/root/#under the scratch root: #" -e "s#t3pi\.[A-Za-z0-9]*#t3pi.<random>#" -e "s#session\.t3-#instance dir #"
[ -n "$listed" ] || fail "the dry run lists no folder it would make"
grep -q "/t3pi\." <<<"$listed" || fail "the dry run does not name its scratch folder"
grep -q "/session\.t3-" <<<"$listed" || fail "the dry run lists no instance folder"
grep -q "^$base/ram/" <<<"$listed" && fail "a listed folder is under the system temp folder"
bad="$(grep -vE "^$base/root/" <<<"$listed")"
[ -z "$bad" ] || fail "a listed folder is outside the scratch root: $bad"
left="$(ls -A "$base/root")"
[ -z "$left" ] || fail "the scratch folder is still there after the run: $left"
echo "EVIDENCE-CLAIM holds"
