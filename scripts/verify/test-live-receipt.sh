#!/usr/bin/env bash
# Promise: a live receipt is valid only for its own key and target, with a matching MAC, and only while the change's own runtime files and its check are unchanged; a commit that changes neither keeps it valid.
# Layer: the committed live-receipt.sh and router run over scratch git repositories with a scratch HOME and a scratch signing key. No VM, cloud or network.
# Nearest test: scripts/verify/test-live-target.sh checks the router that names the kept runtime paths.
set -uo pipefail
export LC_ALL=C

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/../.." && pwd)"
# shellcheck source=../lib/prim.sh
. "$REPO/scripts/lib/prim.sh" || exit 1
ROOT="$(tmpdir)" || exit 1
trap 'rm -rf "$ROOT"' EXIT

LR="$REPO/scripts/verify/live-receipt.sh"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
export GIT_CONFIG_GLOBAL="$ROOT/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --file "$GIT_CONFIG_GLOBAL" user.name tester
git config --file "$GIT_CONFIG_GLOBAL" user.email tester@example.invalid
git config --file "$GIT_CONFIG_GLOBAL" commit.gpgsign false
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main

HOME_A="$ROOT/home-a"
HOME_B="$ROOT/home-b"
mkdir -p "$HOME_A/.config/himmel" "$HOME_B/.config/himmel" "$ROOT/home-nokey"
openssl rand -hex 32 >"$HOME_A/.config/himmel/go-hmac.key"
openssl rand -hex 32 >"$HOME_B/.config/himmel/go-hmac.key"
export HOME="$HOME_A"

P=0
F=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
fail() { F=$((F + 1)); printf 'FAIL - %s\n' "$1" >&2; }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got: [$2] want: [$3])"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing: [$3] in: [$2])" ;; esac; }

KEY=DEMO-9001
TARGET=full_vm
CHECK="scripts/evidence/drivers/live/himmel/9001-full_vm.sh"
POLICY="scripts/vm/microvm/destination-policy.txt"
OWN="scripts/vm/own.sh"

N=0
R="" B="" H="" BR="" LAST_OUT=""
g() { git -C "$R" "$@"; }
commit() { g add -A && g commit -q -m "$1"; }

fixture() {
    N=$((N + 1))
    R="$ROOT/r$N"
    mkdir -p "$R"
    git init -q "$R"
    printf 'readme %s\n' "$N" >"$R/README.md"
    commit base
    B="$(g rev-parse HEAD)"
    BR="$(g rev-parse --abbrev-ref HEAD)"
    mkdir -p "$R/scripts/vm/microvm" "$R/scripts/evidence/drivers/live/himmel"
    printf '#!/usr/bin/env bash\necho own\n' >"$R/$OWN"
    printf 'host.example\n' >"$R/$POLICY"
    printf '#!/usr/bin/env bash\necho check\n' >"$R/$CHECK"
    commit change
    H="$(g rev-parse HEAD)"
}

own_of() { "$LR" own --repo "$R" --key "$KEY" --base "$1" --tip "$2"; }

rcpt_json() {
    local out="$ROOT/in.$N.$RANDOM.json" own blob
    own="$(own_of "$2" "$1")" || return 1
    blob="$(g rev-parse "$1:$CHECK")" || return 1
    jq -n --arg key "$KEY" --arg target "${5:-$TARGET}" --arg backend "$3" --arg head "$1" --arg base "$2" --arg own "$own" \
        --arg cp "$CHECK" --arg blob "$blob" --argjson rb "$4" \
        '{schema:1,key:$key,target:$target,backend:$backend,head:$head,base:$base,own_sha256:$own,check_path:$cp,check_blob:$blob,runs_on:"station",image:"ubuntu_new@suite-ready-v4",rc_before:$rb,rc_after:0,teardown:"ok",started:"2026-01-01T00:00:00Z",ended:"2026-01-01T00:05:00Z",cost_usd:0}' >"$out" || return 1
    printf '%s\n' "$out"
}

signed() {
    local j
    j="$(rcpt_json "$1" "$2" "${3:-vbox}" "${4:-1}" "${5:-$TARGET}")" || return 1
    "$LR" write --file "$j"
}

verify() { "$LR" verify --repo "$R" --key "${1:-$KEY}" --target "${2:-$TARGET}" --base "$B" --tip "$3"; }

expect_ok() {
    local name="$1" out rc
    out="$(verify "$KEY" "$TARGET" "$2" 2>&1)"
    rc=$?
    check "$name" "$rc" 0
    case "$out" in 'live-receipt: ok '*) pass "$name prints ok" ;; *) fail "$name prints ok (got: [$out])" ;; esac
}

expect_fail() {
    local name="$1" out rc
    shift
    out="$("$@" 2>&1)"
    rc=$?
    check "$name exits 1" "$rc" 1
    case "$out" in 'live-receipt: FAIL '*) pass "$name prints FAIL" ;; *) fail "$name prints FAIL (got: [$out])" ;; esac
    LAST_OUT="$out"
}

fixture
want="$(
    {
        printf '100644 %s %s\n' "$(g rev-parse "$H:$POLICY")" "$POLICY"
        printf '100644 %s %s\n' "$(g rev-parse "$H:$OWN")" "$OWN"
    } | shasum -a 256 | cut -d' ' -f1
)"
check "own: sorted mode blob path rows of the kept files" "$(own_of "$B" "$H")" "$want"
printf 'edited in the worktree only\n' >>"$R/$OWN"
check "own: reads the tree and not the worktree" "$(own_of "$B" "$H")" "$want"

fixture
rp="$(signed "$H" "$B")"
check "write: prints the receipt path under HOME" "$rp" "$HOME/.himmel/verify/$H/live/$KEY-$TARGET.json"
check "write: the receipt file exists" "$([ -f "$rp" ] && echo yes || echo no)" yes
expect_ok "verify: same head" "$H"

fixture
signed "$H" "$B" >/dev/null
printf '#!/usr/bin/env bash\necho test\n' >"$R/scripts/vm/test-own.sh"
commit "test commit"
expect_ok "verify: test commit after it" "$(g rev-parse HEAD)"

fixture
signed "$H" "$B" >/dev/null
g switch -q -c side "$B"
mkdir -p "$R/docs"
printf 'from main\n' >"$R/docs/main.md"
commit "main moves on"
g switch -q "$BR"
g merge -q --no-ff -m "merge main" side || fail "fixture: the merge of main did not complete"
expect_ok "verify: merge of main after it" "$(g rev-parse HEAD)"

fixture
signed "$H" "$B" >/dev/null
printf 'echo more\n' >>"$R/$OWN"
commit "own runtime edit"
expect_fail "verify: own runtime edit voids" verify "$KEY" "$TARGET" "$(g rev-parse HEAD)"
has "verify: own runtime edit voids names the hash" "$LAST_OUT" own_sha256

fixture
signed "$H" "$B" >/dev/null
chmod +x "$R/$OWN"
commit "own mode change"
expect_fail "verify: own mode change voids" verify "$KEY" "$TARGET" "$(g rev-parse HEAD)"

fixture
signed "$H" "$B" >/dev/null
printf 'echo edited\n' >>"$R/$CHECK"
commit "check edit"
expect_fail "verify: check edit voids" verify "$KEY" "$TARGET" "$(g rev-parse HEAD)"
has "verify: check edit voids names the check" "$LAST_OUT" check_blob

fixture
signed "$H" "$B" >/dev/null
expect_fail "verify: other key" verify DEMO-9002 "$TARGET" "$H"

fixture
signed "$H" "$B" >/dev/null
expect_fail "verify: other target" verify "$KEY" tart "$H"

fixture
rp="$(signed "$H" "$B")"
jq -c '.image = "other"' "$rp" >"$rp.new" && mv "$rp.new" "$rp"
expect_fail "verify: edited field breaks the mac" verify "$KEY" "$TARGET" "$H"
has "verify: edited field breaks the mac names the mac" "$LAST_OUT" mac

fixture
signed "$H" "$B" vbox '"skipped"' >/dev/null
expect_fail "verify: skipped Before on vbox refused" verify "$KEY" "$TARGET" "$H"
has "verify: skipped Before on vbox refused names rc_before" "$LAST_OUT" rc_before

fixture
j="$(rcpt_json "$H" "$B" vbox 1)"
HOME="$ROOT/home-nokey" "$LR" write --file "$j" >/dev/null 2>&1
check "write: no key exits 1" "$?" 1
check "write: no key writes nothing" "$(find "$ROOT/home-nokey" -type f | wc -l | tr -d ' ')" 0

fixture
signed "$H" "$B" >/dev/null
out="$(HOME="$ROOT/home-nokey" "$LR" verify --repo "$R" --key "$KEY" --target "$TARGET" --base "$B" --tip "$H" 2>&1)"
rc=$?
check "verify: no key available fails" "$rc" 1
case "$out" in 'live-receipt: FAIL '*) pass "verify: no key available prints FAIL" ;; *) fail "verify: no key available prints FAIL (got: [$out])" ;; esac

fixture
signed "$H" "$B" >/dev/null
printf 'host2.example\n' >"$R/$POLICY"
commit "policy text edit"
expect_fail "verify: policy txt edit voids" verify "$KEY" "$TARGET" "$(g rev-parse HEAD)"

fixture
rp="$(signed "$H" "$B")"
mkdir -p "$HOME_B/.himmel/verify/$H/live"
cp "$rp" "$HOME_B/.himmel/verify/$H/live/"
HOME="$HOME_B" expect_fail "verify: receipt of another station fails the mac" verify "$KEY" "$TARGET" "$H"
has "verify: receipt of another station fails the mac names the mac" "$LAST_OUT" mac

fixture
signed "$H" "$B" macos-tart 1 tart >/dev/null
expect_fail "verify: a receipt for tart is not one for full_vm" verify "$KEY" "$TARGET" "$H"

fixture
g rm -q "$OWN"
commit "own runtime delete"
H2="$(g rev-parse HEAD)"
check "own: a deleted path is gone" "$(own_of "$B" "$H2")" "$(
    {
        printf '100644 %s %s\n' "$(g rev-parse "$H2:$POLICY")" "$POLICY"
        printf 'gone - %s\n' "$OWN"
    } | sort -k3 | shasum -a 256 | cut -d' ' -f1
)"

fixture
j="$(rcpt_json "$H" "$B" vbox 1)"
jq -c 'del(.teardown)' "$j" >"$j.bad"
"$LR" write --file "$j.bad" >/dev/null 2>&1
check "write: a receipt without a field is refused" "$?" 1

"$LR" verify --key "$KEY" >/dev/null 2>&1
check "verify: a missing argument is usage" "$?" 2
"$LR" bogus >/dev/null 2>&1
check "live-receipt: an unknown verb is usage" "$?" 2

check "required.sh runtime: live checks are not runtime paths" \
    "$(bash "$REPO/scripts/evidence/required.sh" runtime scripts/evidence/drivers/live/himmel/13102-full_vm.sh scripts/evidence/drivers/live/himmel/13102-tart.sh)" ""

MT="$ROOT/mt"
mkdir -p "$MT/scripts/lib" "$MT/scripts/evidence/drivers/himmel" "$MT/scripts/evidence/drivers/live/himmel"
cp "$REPO/scripts/lib/prim.sh" "$MT/scripts/lib/prim.sh"
cp "$REPO/scripts/evidence/test-mutate-targets.sh" "$REPO/scripts/evidence/mutate-resolve.awk" "$MT/scripts/evidence/"
printf 'one\ntwo\nthree\n' >"$MT/src.sh"
printf '#!/usr/bin/env bash\n# evidence: x\n# verify: fix\n# mutate: src.sh:2\n' >"$MT/scripts/evidence/drivers/himmel/1.sh"
printf '#!/usr/bin/env bash\n# runs-on: station\n# mutate: missing-file.sh:9\n' >"$MT/scripts/evidence/drivers/live/himmel/1-full_vm.sh"
out="$(cd "$MT" && MUTATE_TARGETS_ROOT="$MT" bash scripts/evidence/test-mutate-targets.sh 2>&1)"
rc=$?
check "test-mutate-targets.sh: a live check is not a mutation target" "$rc" 0
has "test-mutate-targets.sh: only the driver is counted" "$out" "Mutation targets: 1/1 passed"

printf '%s passed, %s failed\n' "$P" "$F"
[ "$F" -eq 0 ]
