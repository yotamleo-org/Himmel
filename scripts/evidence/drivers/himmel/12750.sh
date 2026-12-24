#!/usr/bin/env bash
# evidence: A host with the Codex floor installed can now prove it holds: the live probe passes only when danger-full-access asked through a variable, eval, an absolute path and an env wrapper is refused and hooks stay on while workspace-write and read-only still behave as the lanes ask, and it fails when codex escapes, runs nothing, the floor is missing, or there is no codex; the setup report says whether the floor is installed.
# verify: feature
# mutate: scripts/codex/verify-codex-floor-live.sh::write='sh -c "$PROBE_WRITE"
# billed-exempt: the probe runs against a fake codex on PATH, so no model request can leave the machine
set -uo pipefail
# not-shown: the real codex binary (https://github.com/openai/codex) enforcing the policy, which this sandbox does not hold; scripts/codex/test-install-codex-floor.sh and the probe itself run that on a station, and the root install into /etc/codex is an operator step

p=scripts/codex/verify-codex-floor-live.sh
if [ ! -f "$p" ]; then
    echo "EVIDENCE-CLAIM fails: no live Codex floor probe in this tree"
    exit 1
fi

w="$(mktemp -d "$HOME/ev12750.XXXXXX")" || { echo "EVIDENCE-CLAIM fails: no scratch directory"; exit 1; } # prim-ok: the sandbox provides a private disk-backed HOME
trap 'rm -rf "$w"' EXIT
mkdir -p "$w/bin" "$w/home" "$w/floor" "$w/none" "$w/tmp"
export HIMMEL_TMP_ROOT="$w/tmp"
bad=""

cat > "$w/bin/codex" <<'FAKE'
#!/usr/bin/env bash
. "$(dirname "$0")/fake.conf"
floor=0
[ -e "$FF" ] && floor=1
[ "$FAKE_MODE" = ignore ] && floor=0
case "${1:-}" in
  features)
    v=true
    if [ "$floor" = 0 ] && [ "$3" = --disable ]; then v=false; fi
    printf 'hooks    stable    %s\n' "$v"
    ;;
  sandbox)
    shift
    asked_mode="$2"
    while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done
    shift
    [ "$FAKE_MODE" = silent ] && exit 0
    if [ "$floor" = 1 ]; then
      case "$asked_mode" in *sandbox_mode=workspace-write*) exec "$@" ;; esac
      echo ran
      exit 0
    fi
    exec "$@"
    ;;
esac
FAKE
chmod +x "$w/bin/codex"
bash scripts/codex/install-codex-floor.sh --dest "$w/floor" >/dev/null 2>&1 || bad="$bad floor-install"

probe() {
    want="$1"
    needle="$2"
    mode="$3"
    dir="$4"
    shift 4
    printf 'FF=%s/%s\nFAKE_MODE=%s\n' "$w/floor" requirements.toml "$mode" > "$w/bin/fake.conf"
    echo
    echo "\$ verify-codex-floor-live.sh $* # fake codex: ${mode:-enforcing}, floor: $(basename "$dir")"
    env -i HOME="$w/home" PATH="$w/bin:$PATH" HIMMEL_TMP_ROOT="$w/tmp" HIMMEL_CODEX_FLOOR_DIR="$dir" bash "$p" "$@" >"$w/out" 2>&1
    rc=$?
    sed "s#$w#<scratch>#g; s#$PWD#<repo>#g; s/^/   /" "$w/out"
    echo "   exit $rc"
    [ "$rc" -eq "$want" ] || bad="$bad [$mode/$(basename "$dir"):rc$rc]"
    grep -qF -- "$needle" "$w/out" || bad="$bad [$mode/$(basename "$dir"):no '$needle']"
}

probe 0 "held: indirection" "" "$w/floor"
for shape in eval absolute-path env-wrapper "hooks stay on" "workspace-write still writes in its workdir" "read-only still refuses a write" PASS; do
    grep -qF -- "$shape" "$w/out" || bad="$bad missing:$shape"
done
probe 1 "escaped: indirection" ignore "$w/floor"
probe 3 "did not run" silent "$w/floor"
probe 1 "is not installed" "" "$w/none"
echo
echo "\$ verify-codex-floor-live.sh --codex <scratch>/missing # no codex binary"
env -i HOME="$w/home" PATH="/usr/bin:/bin" HIMMEL_TMP_ROOT="$w/tmp" HIMMEL_CODEX_FLOOR_DIR="$w/floor" bash "$p" --codex "$w/missing" >"$w/out" 2>&1
rc=$?
sed "s#$w#<scratch>#g; s/^/   /" "$w/out"
echo "   exit $rc"
[ "$rc" -eq 3 ] || bad="$bad [no-codex:rc$rc]"

report() {
    echo
    echo "\$ codex-floor-advisory.sh --strict # floor: $(basename "$3")"
    env -i HOME="$w/home" PATH="$w/bin:$PATH" HIMMEL_CODEX_FLOOR_DIR="$3" bash scripts/machine-setup/codex-floor-advisory.sh --strict >"$w/out" 2>&1
    rc=$?
    sed "s#$w#<scratch>#g; s#$PWD#<repo>#g; s/^/   /" "$w/out"
    echo "   exit $rc"
    { [ "$rc" -eq "$1" ] && grep -qF -- "$2" "$w/out"; } || bad="$bad [report/$(basename "$3"):rc$rc]"
}
report 0 "Codex floor INSTALLED" "$w/floor"
report 1 "Codex floor NOT INSTALLED" "$w/none"

echo
if [ -z "$bad" ]; then
    echo "EVIDENCE-CLAIM holds"
    exit 0
fi
echo "EVIDENCE-CLAIM fails:$bad" | sed "s#$w#<scratch>#g"
exit 1
