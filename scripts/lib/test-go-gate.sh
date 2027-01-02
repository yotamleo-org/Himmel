#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false disable=SC2030,SC2031
# scripts/lib/test-go-gate.sh — fixture test for scripts/lib/go-gate.sh's chief_worker() predicate.
# Platform guard: POSIX bash 3.2+ (no hook dispatch here).
set -u
. "$(dirname "${BASH_SOURCE[0]}")/testlib-stand-in-program.sh"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GO_GATE_SRC="${GO_GATE_SRC:-$HERE/go-gate.sh}"
GO_SCRIPT="${GO_SCRIPT:-$HERE/../handover/chief-kit/go.sh}"
MERGE_ON_GREEN_SRC="${MERGE_ON_GREEN_SRC:-$HERE/../handover/merge-on-green.sh}"
BLOCK_CR_MERGE_SRC="${BLOCK_CR_MERGE_SRC:-$HERE/../hooks/block-unresolved-cr-merge.sh}"

FAIL=0
fail() { echo "FAIL: $1" >&2; FAIL=1; }

SPELLINGS='
""|0
"0"|0
"false"|0
"off"|0
"no"|0
"FALSE"|0
"Off"|0
"NO"|0
" 0 "|0
"  "|0
"1"|1
"true"|1
"yes"|1
"TRUE"|1
" 1 "|1
"2"|1
"anything"|1
"t3"|1
'

unset -f chief_worker go_gate 2>/dev/null || true
unset HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_JUDGE_NOVERDICT
# shellcheck source=/dev/null
if ! . "$GO_GATE_SRC" 2>/dev/null || ! declare -F chief_worker >/dev/null 2>&1; then
    fail "cannot source $GO_GATE_SRC or it does not define chief_worker -- this is the RED-before-fix case"
else
    old_ifs="$IFS"
    IFS='
'
    for row in $SPELLINGS; do
        IFS="$old_ifs"
        [ -n "$row" ] || continue
        val="${row%%|*}"
        exp_truthy="${row##*|}"
        val="${val#\"}"; val="${val%\"}"
        rc=0
        HIMMEL_CONSOLE_LEG="$val" bash -c '
            unset -f chief_worker 2>/dev/null || true
            . "$1"
            chief_worker
        ' _ "$GO_GATE_SRC" || rc=$?
        if [ "$exp_truthy" -eq 1 ] && [ "$rc" -ne 0 ]; then
            fail "chief_worker HIMMEL_CONSOLE_LEG='$val' expected truthy (rc 0), got rc=$rc"
        elif [ "$exp_truthy" -eq 0 ] && [ "$rc" -eq 0 ]; then
            fail "chief_worker HIMMEL_CONSOLE_LEG='$val' expected falsy (rc!=0), got rc=0"
        fi
        IFS='
'
    done
    IFS="$old_ifs"
fi

CASE_LINE=$(grep -E "return 1 ;;" "$GO_GATE_SRC" 2>/dev/null | head -1)
CASE_PATTERN=$(printf '%s' "$CASE_LINE" | sed -E 's/^[[:space:]]*//; s/\).*$//')
if [ "$CASE_PATTERN" != "''|0|false|off|no" ]; then
    fail "$GO_GATE_SRC's chief_worker falsy branch no longer matches exactly the five spellings (empty/0/false/off/no) -- got: $CASE_LINE"
fi

for site in "$MERGE_ON_GREEN_SRC" "$BLOCK_CR_MERGE_SRC" "$GO_SCRIPT"; do
    if grep -qE "HIMMEL_CONSOLE_LEG.*tr -d '\[:space:\]'.*\bin\$|case .*HIMMEL_CONSOLE_LEG" "$site"; then
        fail "$site still hand-rolls a HIMMEL_CONSOLE_LEG case statement instead of calling chief_worker"
    fi
    if ! grep -q 'chief_worker' < <(grep -vE '^[[:space:]]*#' "$site" | grep -vE 'declare -F chief_worker|unset -f'); then
        fail "$site never calls chief_worker -- predicate not wired in"
    fi
done

ROOT="$(mktemp -d "${TMPDIR:-/tmp}/test-go-gate.XXXXXX")" || { echo "FAIL: mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$ROOT"' EXIT
ROOT="$(cd "$ROOT" && pwd)"

lang_seen=''
for lang_set in '' LANG=en_US.UTF-8 LC_ALL=C.UTF-8; do
    got=$(env -u LC_ALL -u LANG -u LC_CTYPE ${lang_set:+"$lang_set"} \
        bash -c ". \"\$1\" >/dev/null 2>&1; printenv LANG || echo unset" _ "$GO_GATE_SRC" </dev/null)
    lang_seen="$lang_seen$got|"
done
[ "$lang_seen" = 'C|en_US.UTF-8|unset|' ] || fail "14008 every check starts with a language: want 'C|en_US.UTF-8|unset|', got '$lang_seen'"

export HOME="$ROOT/home" HIMMEL_POLICY_FOLLOWS_HOME=1
mkdir -p "$HOME"
mkdir -p "$ROOT/bin"
cat > "$ROOT/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
    "repo view")
        json=""
        while [ $# -gt 0 ]; do
            case "$1" in --json) json="$2" ;; esac
            shift
        done
        case "$json" in
            nameWithOwner)
                [ "${STUB_GH_REPO_VIEW_FAIL:-0}" = "1" ] && exit 1
                printf '%s' "${STUB_NWO:-o/r}" ;;
            *) exit 90 ;;
        esac ;;
    *) exit 91 ;;
esac
STUB
chmod +x "$ROOT/bin/gh"
export PATH="$ROOT/bin:$PATH"
export STUB_NWO="o/r"
# shellcheck source=../handover/chief-kit/testlib-ready-pass.sh
. "$HERE/../handover/chief-kit/testlib-ready-pass.sh"
ready_pass_bin "$ROOT/ready-bin"
export READY_STUB_PRED_KEYLESS=1
git init -q "$ROOT/ready-repo"
SHA=$(ready_pass_repo "$ROOT/ready-repo") || { echo "FAIL: ready_pass_repo" >&2; exit 1; }
export PATH="$ROOT/ready-bin:$PATH" READY_STUB_HEAD="$SHA"
[ "$(ready_pass_owner_review)" = "$READY_PASS_OWNER_LINE" ] || fail "ready-check's owner-review line over the ready-pass fixture"
ready_pass_ledger "$ROOT/ready-repo" "$SHA"
cd "$ROOT/ready-repo" || { echo "FAIL: cd into the ready repo" >&2; exit 1; }
export HIMMEL_REPO="$ROOT/ready-repo"

_as_claude() { (exec -a claude bash -c '"$@"; exit $?' _ "$@"); }

old_ifs="$IFS"
IFS='
'
for row in $SPELLINGS; do
    IFS="$old_ifs"
    [ -n "$row" ] || continue
    val="${row%%|*}"
    exp_truthy="${row##*|}"
    val="${val#\"}"; val="${val%\"}"
    rc=0
    USER_SLUG=u HANDOVER_DIR="$ROOT" HIMMEL_CONSOLE_LEG="$val" _as_claude bash "$GO_SCRIPT" --contract yes 77 "$SHA" >/dev/null 2>&1 || rc=$?
    if [ "$exp_truthy" -eq 1 ]; then
        if [ "$rc" -ne 3 ]; then
            fail "go.sh HIMMEL_CONSOLE_LEG='$val' expected refusal (rc 3), got rc=$rc"
        fi
    else
        if [ "$rc" -ne 0 ]; then
            fail "go.sh HIMMEL_CONSOLE_LEG='$val' expected a written GO (rc 0), got rc=$rc"
        fi
    fi
    IFS='
'
done
IFS="$old_ifs"

unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY 2>/dev/null || true
GROOT="$ROOT/g4"
mkdir -p "$GROOT/.locks/go"
GANCHOR="$ROOT/g4-anchor"; mkdir -p "$GANCHOR/scripts/lib"
git -C "$GANCHOR" init -q
git -C "$GANCHOR" remote add origin https://github.com/o/r.git
gate() {
    local -x USER_SLUG=u HIMMEL_REPO="$GANCHOR"
    bash -c 'unset -f go_gate 2>/dev/null || true; . "$1"; go_gate "$2" "$3" "$4" "$5"' _ "$GO_GATE_SRC" "$1" "$2" "$GROOT" "${3:-o/r}"
}

printf 'pr=%s\nhead=%s\nby=worker\nat=2026-09-24T00:00:00Z\n' 91 "$SHA" > "$GROOT/.locks/go/91.$SHA"
rc=0; out=$(gate 91 "$SHA") || rc=$?
[ "$rc" -eq 2 ] || fail "4a: a worker-planted GO (no mac) was accepted by go_gate (rc=$rc)"
case "$out" in *mac*) ;; *) fail "4a: refusal does not name the mac as the cause: $out" ;; esac

rc=0; USER_SLUG=u HANDOVER_DIR="$GROOT" bash "$GO_SCRIPT" --contract yes 92 "$SHA" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "4b: go.sh could not write a GO (rc=$rc)"
rc=0; out=$(gate 92 "$SHA") || rc=$?
[ "$rc" -eq 0 ] || fail "4b: a real chief GO was refused (rc=$rc): $out"

KEY="$HOME/.config/himmel/go-hmac.key"
if [ ! -f "$KEY" ]; then
    fail "4c: go.sh minted no key at $KEY"
else
    mode=$(stat -c %a "$KEY" 2>/dev/null || stat -f %Lp "$KEY" 2>/dev/null)
    [ "$mode" = "600" ] || fail "4c: key mode is $mode, want 600"
    grep -qxE '[0-9a-f]{64}' "$KEY" || fail "4c: key is not 64 lowercase hex chars"
fi

sed 's/^pr=92$/pr=93/' "$GROOT/.locks/go/92.$SHA" > "$GROOT/.locks/go/93.$SHA"
rc=0; gate 93 "$SHA" >/dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "4d: a GO re-bound to another PR was accepted (rc=$rc)"

if [ -f "$KEY" ]; then
    want=$(printf 'himmel-go-ct-v1|o/r|92|%s|yes' "$SHA" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$(cat "$KEY")" | awk '{print $NF}')
    got=$(sed -n 's/^mac=//p' "$GROOT/.locks/go/92.$SHA")
    if [ -z "$want" ] || [ "$got" != "$want" ]; then
        fail "4e: mac [$got] is not HMAC-SHA256 [$want]"
    fi
fi

rc=0; HOME="$ROOT/nokey" gate 92 "$SHA" >/dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "4f: go_gate accepted a GO with no key to verify against (rc=$rc)"
[ ! -e "$ROOT/nokey/.config/himmel/go-hmac.key" ] || fail "4f: the verifier minted a key (only go.sh may)"

REAL_A="$ROOT/harness-a"; mkdir -p "$REAL_A" && git -C "$REAL_A" init -q
REAL_B="$ROOT/harness-b"; mkdir -p "$REAL_B" && git -C "$REAL_B" init -q
DECOY="$ROOT/decoy"; mkdir -p "$DECOY" && git -C "$DECOY" init -q
DECOY_GIT_DIR="$(git -C "$DECOY" rev-parse --path-format=absolute --git-dir)"

rc=0; bash -c 'unset -f _go_in_harness 2>/dev/null || true; . "$1"; _go_in_harness "$2" "$3"' \
    _ "$GO_GATE_SRC" "$REAL_A" "$REAL_B" || rc=$?
[ "$rc" -ne 0 ] || fail "5a: baseline expected _go_in_harness(A, B) to be false (rc!=0), got rc=0"

rc=0; GIT_DIR="$DECOY_GIT_DIR" bash -c 'unset -f _go_in_harness 2>/dev/null || true; . "$1"; _go_in_harness "$2" "$3"' \
    _ "$GO_GATE_SRC" "$REAL_A" "$REAL_B" || rc=$?
[ "$rc" -ne 0 ] || fail "5b: an exported GIT_DIR (decoy repo) flipped _go_in_harness(A, B) to true (rc=0)"

REAL_A_SUB="$REAL_A/handovers"; mkdir -p "$REAL_A_SUB"

rc=0; bash -c 'unset -f _go_in_harness 2>/dev/null || true; . "$1"; _go_in_harness "$2" "$3"' \
    _ "$GO_GATE_SRC" "$REAL_A_SUB" "$REAL_A" || rc=$?
[ "$rc" -eq 0 ] || fail "5c-baseline: expected _go_in_harness(REAL_A/handovers, REAL_A) to be true (rc=0), got rc=$rc"

rc=0; GIT_CEILING_DIRECTORIES="$REAL_A" bash -c 'unset -f _go_in_harness 2>/dev/null || true; . "$1"; _go_in_harness "$2" "$3"' \
    _ "$GO_GATE_SRC" "$REAL_A_SUB" "$REAL_A" || rc=$?
[ "$rc" -eq 0 ] || fail "5c: an exported GIT_CEILING_DIRECTORIES (anchor top) flipped _go_in_harness(REAL_A/handovers, REAL_A) to false (rc=$rc)"

PINHOME="$ROOT/pinhome"; mkdir -p "$PINHOME/.config/himmel"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$PINHOME/.config/himmel/go-hmac.key"
PINSHA=$(printf '1%.0s' $(seq 1 40))
pin_mac() { HOME="$PINHOME" bash -c 'unset -f go_mac go_msg_mac 2>/dev/null || true; . "$1"; shift; "$@"' _ "$GO_GATE_SRC" "$@"; }
[ "$(pin_mac go_mac 92 "$PINSHA" o/r)" = b00594fd457b1bbf8c73c1a82079acc0fb894ae7d6d756833912b89961184a07 ] \
    || fail "6a: go_mac (plain) no longer matches its pinned value"
[ "$(pin_mac go_mac 92 "$PINSHA" o/r rev-1)" = 08e2b5dd55947a3a812d5dd7c624cac40cab1d881daf4c8fdf9cd55e63a83833 ] \
    || fail "6a: go_mac (trust-reviewed) no longer matches its pinned value"
want=$(printf 'himmel-verdict-v1|a|b' | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$(cat "$PINHOME/.config/himmel/go-hmac.key")" | awk '{print $NF}')
[ "$(pin_mac go_msg_mac himmel-verdict-v1 'a|b')" = "$want" ] || fail "6b: go_msg_mac is not HMAC-SHA256 over <domain>|<msg>"
v=$(pin_mac go_msg_mac himmel-verdict-v1 "o/r|92|$PINSHA")
if ! { [ -n "$v" ] && [ "$v" != "$(pin_mac go_mac 92 "$PINSHA" o/r)" ]; }; then fail "6c: a verdict mac equals a GO mac"; fi
g=$(pin_mac go_msg_mac himmel-go-v2 "o/r|92|$PINSHA")
if ! { [ "$g" = "$(pin_mac go_mac 92 "$PINSHA" o/r)" ] && [ "$g" != "$v" ]; }; then fail "6c: the GO domain via go_msg_mac does not stay distinct from the verdict domain"; fi
rc=0; pin_mac go_msg_mac '' x >/dev/null 2>&1 || rc=$?; [ "$rc" -ne 0 ] || fail "6d: an empty domain was signed"
rc=0; pin_mac go_msg_mac himmel-verdict-v1 '' >/dev/null 2>&1 || rc=$?; [ "$rc" -ne 0 ] || fail "6d: an empty message was signed"
rc=0; HOME="$ROOT/nokey" bash -c '. "$1"; go_msg_mac himmel-verdict-v1 x' _ "$GO_GATE_SRC" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "6d: go_msg_mac signed with no key"
SREC="$ROOT/snap-record.md"
printf '# VERDICT q - n\n\nbody line\n' > "$SREC"
printf 'mac: %s\n' "$(HOME="$PINHOME" bash -c '. "$1"; go_verdict_mac s q n < "$2"' _ "$GO_GATE_SRC" "$SREC")" >> "$SREC"
snap_ok() { HOME="$PINHOME" bash -c '. "$1"; go_verdict_snapshot "$2" || exit 3; case "$4" in edit) GO_VERDICT_SNAP=${GO_VERDICT_SNAP/body/BODY} ;; esac; go_verdict_mac_ok_text "$GO_VERDICT_SNAP" s q n' _ "$GO_GATE_SRC" "$SREC" x "${1:-}"; }
rc=0; snap_ok >/dev/null 2>&1 || rc=$?; [ "$rc" -eq 0 ] || fail "6e: a signed record's snapshot did not verify (rc=$rc)"
rc=0; snap_ok edit >/dev/null 2>&1 || rc=$?; [ "$rc" -ne 0 ] || fail "6e: an edited snapshot verified"
NREC="$ROOT/snap-record-nul.md"
{ head -n 2 "$SREC"; printf 'body\0 line\n'; tail -n +4 "$SREC"; } > "$NREC"
rc=0; HOME="$PINHOME" bash -c '. "$1"; go_verdict_mac_ok "$2" s q n' _ "$GO_GATE_SRC" "$NREC" >/dev/null 2>&1 || rc=$?
[ "$rc" -ne 0 ] || fail "6f: a record with an inserted NUL byte verified"
rc=0; HOME="$PINHOME" bash -c '. "$1"; go_verdict_mac_ok "$2" s q n' _ "$GO_GATE_SRC" "$SREC" >/dev/null 2>&1 || rc=$?; [ "$rc" -eq 0 ] || fail "6f: the clean record stopped verifying"
rc=0; HOME="$PINHOME" bash -c '. "$1"; go_verdict_mac_ok "$2" s q n' _ "$GO_GATE_SRC" "$SREC" >/dev/null 2>&1 || rc=$?; [ "$rc" -eq 0 ] || fail "6e: go_verdict_mac_ok disagrees with the snapshot check"

FXROOT="$ROOT/fx"; mkdir -p "$FXROOT/.locks/go"
FXRUN=37964772913
fx_write() {
    local pr=$1 sha=$2 run=$3 nwo=$4 mrun=${5:-$3} mac
    mac=$(HOME="$PINHOME" bash -c '. "$1"; go_msg_mac himmel-go-fixred-v1 "$2"' _ "$GO_GATE_SRC" "$nwo|$pr|$sha|$mrun")
    printf 'pr=%s\nhead=%s\nfix-main-red-run=%s\nby=t\nat=x\nmac=%s\n' "$pr" "$sha" "$run" "$mac" \
        > "$FXROOT/.locks/go/fix-main-red.$pr.$sha.$run"
}
fx_gate() {
    HOME="$PINHOME" bash -c '. "$1"; go_fixred_gate "$2" "$3" "$4" "$5" "$6"' _ "$GO_GATE_SRC" "$1" "$2" "$FXROOT" "$3" "$4"
}
fx_write 92 "$PINSHA" "$FXRUN" o/r
rc=0; fx_gate 92 "$PINSHA" o/r "$FXRUN" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "7a: a valid fix-GO for the red run was refused (rc=$rc)"
rc=0; fx_gate 92 "$PINSHA" o/r 111 >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7b: a fix-GO for run $FXRUN passed for a different (newer) red run"
rc=0; fx_gate 93 "$PINSHA" o/r "$FXRUN" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7c: a fix-GO for PR 92 passed for PR 93"
rc=0; fx_gate 92 "$PINSHA" other/repo "$FXRUN" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7d: a fix-GO signed for o/r passed for other/repo"
fx_write 94 "$PINSHA" "$FXRUN" o/r 999
rc=0; fx_gate 94 "$PINSHA" o/r "$FXRUN" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7e: a fix-GO whose mac signs another run id passed"
printf 'pr=95\nhead=%s\nfix-main-red-run=%s\nby=t\nat=x\n' "$PINSHA" "$FXRUN" > "$FXROOT/.locks/go/fix-main-red.95.$PINSHA.$FXRUN"
rc=0; fx_gate 95 "$PINSHA" o/r "$FXRUN" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7f: an unsigned fix-GO passed"
gmac=$(pin_mac go_mac 96 "$PINSHA" o/r)
printf 'pr=96\nhead=%s\nfix-main-red-run=%s\nmac=%s\n' "$PINSHA" "$FXRUN" "$gmac" > "$FXROOT/.locks/go/fix-main-red.96.$PINSHA.$FXRUN"
rc=0; fx_gate 96 "$PINSHA" o/r "$FXRUN" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7g: an ordinary GO mac verified as a fix-GO"
rc=0; fx_gate 92 "$PINSHA" o/r 'x;1' >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7h: a non-numeric run id was accepted"
fx_write 97 "$PINSHA" "$FXRUN" o/r
cp "$FXROOT/.locks/go/fix-main-red.97.$PINSHA.$FXRUN" "$FXROOT/.locks/go/97.$PINSHA"
rc=0; HOME="$PINHOME" bash -c '. "$1"; go_gate "$2" "$3" "$4" "$5"' _ "$GO_GATE_SRC" 97 "$PINSHA" "$FXROOT" o/r >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7i: a fix-GO body at the ordinary GO path passed go_gate (rc=$rc)"
OTHERSHA=$(printf '%s' "$PINSHA" | tr '0-9a-f' '1-9a-f0')
rc=0; fx_gate 92 "$OTHERSHA" o/r "$FXRUN" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 2 ] || fail "7j: a fix-GO for head $PINSHA passed for a moved head (rc=$rc)"

SCHOME="$ROOT/scopehome"; mkdir -p "$SCHOME"
sc_git() { HOME="$SCHOME" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git "$@"; }
# shellcheck disable=SC2016  # $1/$2 expand in the inner bash, not here
sc_scope() {
    ( cd "$2" && env -i HOME="$SCHOME" PATH="$PATH" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
        bash -c '. "$1"; go_verdict_scope "$2"' _ "$GO_GATE_SRC" "$1" 2>/dev/null )
}
SCP="$ROOT/scoperepo"; SCW="$ROOT/scopewt"; SCC="$ROOT/scopecaller"; SCN="$ROOT/scopenoenv"
for d in "$SCP" "$SCC" "$SCN"; do mkdir -p "$d"; sc_git -C "$d" init -q; done
sc_git -C "$SCC" config user.name "Caller Name"
sc_git -C "$SCN" config user.name "Anchor Name"
sc_git -C "$SCP" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
printf 'USER_SLUG=envuser\n' > "$SCP/.env"
sc_git -C "$SCP" worktree add -q "$SCW" -b scopewt
got=$(sc_scope "$SCW" "$SCC")
[ "$got" = "envuser/scoperepo" ] || fail "8a: linked-worktree anchor did not take USER_SLUG from the primary's .env (got '$got')"
got=$(sc_scope "$SCN" "$SCC")
[ "$got" = "anchor-name/scopenoenv" ] || fail "8b: the user-slug fallback ran in the caller's cwd, not the anchor's (got '$got')"
# shellcheck disable=SC2016
sc_bucket() { env -i HOME="$SCHOME" PATH="$PATH" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 bash -c '. "$1"; go_repo_bucket "$2"' _ "$GO_GATE_SRC" "$1" 2>/dev/null; }
SCX="$ROOT/Himmel_X"; SCXW="$ROOT/hx-wt"
mkdir -p "$SCX"; sc_git -C "$SCX" init -q; sc_git -C "$SCX" config user.name "Anchor Name"
sc_git -C "$SCX" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
sc_git -C "$SCX" worktree add -q "$SCXW" -b hxwt
got=$(sc_bucket "$SCX")
[ "$got" = "himmel-x" ] || fail "8c: go_repo_bucket of the primary Himmel_X is not himmel-x (got '$got')"
got=$(sc_bucket "$SCXW")
[ "$got" = "himmel-x" ] || fail "8c: go_repo_bucket of a linked worktree does not name its repo (got '$got')"
got=$(sc_scope "$SCXW" "$SCC")
[ "$got" = "anchor-name/himmel-x" ] || fail "8c: go_verdict_scope's bucket for the linked worktree changed (got '$got')"
rc=0; sc_bucket "$ROOT/no-such-repo" >/dev/null || rc=$?
[ "$rc" -ne 0 ] || fail "8c: go_repo_bucket of a directory that is no git checkout printed a bucket"

G9="$ROOT/g9"; mkdir -p "$G9/.locks/go"
g9_gate() {
    HOME="$PINHOME" bash -c 'unset -f go_gate go_trust_gate _go_gate_verify go_mac 2>/dev/null || true; . "$1"; "$2" "$3" "$4" "$5" "$6"' _ "$GO_GATE_SRC" "$1" "$2" "$3" "$G9" "$4"
}
g9_go() {
    printf 'head=%s\nmac=%s\n' "$2" "$(pin_mac go_mac "${4:-$1}" "$2" "$3")" > "$G9/.locks/go/$1.$2"
}
want=$(printf 'himmel-go-br-v1|local:/r/.git|br-x|%s' "$PINSHA" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$(cat "$PINHOME/.config/himmel/go-hmac.key")" | awk '{print $NF}')
[ "$(pin_mac go_mac br-x "$PINSHA" local:/r/.git)" = "$want" ] || fail "9a: go_mac br-x is not HMAC over himmel-go-br-v1|<nwo>|<id>|<sha>"
want=$(printf 'himmel-go-br-trust-v1|o/r|br-x|%s|rev-1' "$PINSHA" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$(cat "$PINHOME/.config/himmel/go-hmac.key")" | awk '{print $NF}')
[ "$(pin_mac go_mac br-x "$PINSHA" o/r rev-1)" = "$want" ] || fail "9a: trust go_mac br-x is not HMAC over himmel-go-br-trust-v1|..."
g9_go 7 "$PINSHA" o/r br-x
rc=0; g9_gate go_gate 7 "$PINSHA" o/r >/dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "9b: a GO signed for br-x satisfied PR 7 (rc=$rc)"
g9_go br-x "$PINSHA" o/r 7
rc=0; g9_gate go_gate br-x "$PINSHA" o/r >/dev/null || rc=$?
[ "$rc" -eq 2 ] || fail "9b: a GO signed for PR 7 satisfied br-x (rc=$rc)"
g9_go 7 "$PINSHA" o/r; g9_go br-x "$PINSHA" local:/r/.git
rc=0; g9_gate go_gate 7 "$PINSHA" o/r >/dev/null || rc=$?
[ "$rc" -eq 0 ] || fail "9b: PR 7's own GO was refused (rc=$rc)"
rc=0; out=$(g9_gate go_gate br-x "$PINSHA" local:/r/.git) || rc=$?
[ "$rc" -eq 0 ] || fail "9b: br-x's own GO was refused (rc=$rc): $out"
for bad in "" "br-" "br-X" "../7" "7x" "br-a/b" "-7"; do
    rc=0; out=$(g9_gate go_gate "$bad" "$PINSHA" o/r) || rc=$?
    case "$rc:$out" in "2:change id '$bad' is neither"*) ;; *) fail "9c: id '$bad' was not refused as an id (rc=$rc): $out" ;; esac
done
rc=0; out=$(g9_gate go_gate 8 "$PINSHA" o/r) || rc=$?
[ "$rc:$out" = "2:PR #8 at $PINSHA has no chief GO ($G9/.locks/go/8.$PINSHA) — this is a chief-spawned worker; send READY to your chief and wait for GO; a GO for an older head is stale, never reuse it." ] \
    || fail "9d: the numeric no-GO refusal changed: $out"
rc=0; out=$(g9_gate go_gate br-y "$PINSHA" o/r) || rc=$?
case "$rc:$out" in "2:change br-y at $PINSHA has no chief GO"*) ;; *) fail "9d: br-y's refusal does not name the change (rc=$rc): $out" ;; esac

lg() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=t -c user.email=t@t "$@"; }
tpc() {
    local o r=0
    o=$(bash -c '. "$1"; shift; trust_path_check "$@"' _ "$GO_GATE_SRC" "$1" "$2" "$3" main "$4") || r=$?
    printf '%s:%s' "$r" "$o"
}
LR="$ROOT/lgrepo"; mkdir -p "$LR/scripts/ci"
lg -C "$LR" init -q -b main
printf '# trust\n^scripts/ci/\n' > "$LR/scripts/ci/ci-trust-paths.txt"
lg -C "$LR" add -A && lg -C "$LR" commit -q -m list
LRID="local:$(cd "$LR/.git" && pwd -P)"
lg -C "$LR" checkout -q -b feat/hit
printf 'x\n' > "$LR/scripts/ci/new.sh"; printf '^nothing$\n' > "$LR/scripts/ci/ci-trust-paths.txt"
lg -C "$LR" add -A && lg -C "$LR" commit -q -m hit
HIT=$(lg -C "$LR" rev-parse HEAD)
lg -C "$LR" checkout -q -b feat/clean main
printf 'y\n' > "$LR/README"; lg -C "$LR" add -A && lg -C "$LR" commit -q -m clean
CLEAN=$(lg -C "$LR" rev-parse HEAD)
lg -C "$LR" checkout -q -b feat/uni main
printf 'u\n' > "$LR/scripts/ci/$(printf 'caf\303\251').sh"; lg -C "$LR" add -A && lg -C "$LR" commit -q -m uni
UNI=$(lg -C "$LR" rev-parse HEAD)
lg -C "$LR" checkout -q main
got=$(tpc "$LRID" br-feat-hit "$HIT" "$LR")
[ "$got" = "0:hit scripts/ci/ci-trust-paths.txt" ] || fail "9e: a local-git change touching a trust path (the branch's own list edit ignored) is not a hit: $got"
got=$(tpc "$LRID" br-feat-clean "$CLEAN" "$LR")
[ "$got" = "0:none" ] || fail "9e: a local-git change touching no trust path is not none: $got"
got=$(tpc "$LRID" br-feat-uni "$UNI" "$LR")
[ "$got" = "0:hit scripts/ci/$(printf 'caf\303\251').sh" ] || fail "9e: a non-ASCII trust-path file (git's quoted path) is not a hit: $got"
got=$(tpc o/r br-feat-hit "$HIT" "$LR")
case "$got" in "2:list "*) ;; *) fail "9e: a br id with a non-local repo id was not refused: $got" ;; esac
got=$(tpc "$LRID" br-feat-hit "$(printf '%040d' 9)" "$LR")
case "$got" in "2:files "*) ;; *) fail "9e: a head that is not a commit in the repo was not refused: $got" ;; esac
LN="$ROOT/lgnl"; mkdir -p "$LN/scripts/ci"
lg -C "$LN" init -q -b main
printf '^scripts/ci/.*[.]sh$\n' > "$LN/scripts/ci/ci-trust-paths.txt"
lg -C "$LN" add -A && lg -C "$LN" commit -q -m list
LNID="local:$(cd "$LN/.git" && pwd -P)"
lg -C "$LN" checkout -q -b feat/nl
printf 'n\n' > "$LN/scripts/ci/evil
.sh"; lg -C "$LN" add -A && lg -C "$LN" commit -q -m nl
NL=$(lg -C "$LN" rev-parse HEAD)
lg -C "$LN" checkout -q main
got=$(tpc "$LNID" br-feat-nl "$NL" "$LN")
case "$got" in "2:files "*) ;; *) fail "9e: a changed path holding a newline was not refused: $got" ;; esac
lg -C "$LR" worktree add -q --detach "$ROOT/lgold" "$(lg -C "$LR" rev-parse main)"
printf 'z\n' > "$LR/z"; lg -C "$LR" add -A && lg -C "$LR" commit -q -m moved
got=$(tpc "$LRID" br-feat-hit "$HIT" "$ROOT/lgold")
case "$got" in "2:anchor "*) ;; *) fail "9f: a hit with an anchor behind main was not refused: $got" ;; esac
g9_go br-feat-hit "$HIT" "$LRID"
rc=0; out=$(g9_gate go_trust_gate br-feat-hit "$HIT" "$LRID") || rc=$?
case "$rc:$out" in "2:change br-feat-hit at $HIT touches a CI trust path"*) ;; *) fail "9g: an ordinary GO passed the trust gate for br-feat-hit (rc=$rc): $out" ;; esac
printf 'head=%s\ntrust-reviewed=judge-1\nmac=%s\n' "$HIT" "$(pin_mac go_mac br-feat-hit "$HIT" "$LRID" judge-1)" > "$G9/.locks/go/br-feat-hit.$HIT"
rc=0; out=$(g9_gate go_trust_gate br-feat-hit "$HIT" "$LRID") || rc=$?
[ "$rc:$out" = "0:judge-1" ] || fail "9g: a trust-reviewed br GO was refused (rc=$rc): $out"
LM="$ROOT/lgmissing"; mkdir -p "$LM"; lg -C "$LM" init -q -b main
printf 'a\n' > "$LM/a"; lg -C "$LM" add -A && lg -C "$LM" commit -q -m a
lg -C "$LM" checkout -q -b feat/m; printf 'b\n' > "$LM/b"; lg -C "$LM" add -A && lg -C "$LM" commit -q -m b
MH=$(lg -C "$LM" rev-parse HEAD); LMID="local:$(cd "$LM/.git" && pwd -P)"
got=$(tpc "$LMID" br-feat-m "$MH" "$LR")
[ "$got" = "0:not-adopted" ] || fail "9h: a missing list in another repo is not not-adopted: $got"
got=$(tpc "$LMID" br-feat-m "$MH" "$LM")
case "$got" in "2:list "*) ;; *) fail "9h: a missing list in the anchor's own repo was not refused: $got" ;; esac
printf '#!/usr/bin/env bash\necho "gh: Not Found (HTTP 404)" >&2\nexit 1\n' > "$ROOT/gh404"; chmod +x "$ROOT/gh404"
GA="$ROOT/ghanchor"; mkdir -p "$GA"; lg -C "$GA" init -q
lg -C "$GA" remote add origin https://github.com/other/repo.git
got=$(GH="$ROOT/gh404" tpc o/r 7 "$PINSHA" "$GA")
[ "$got" = "0:not-adopted" ] || fail "9i: github 404 with another repo's anchor is not not-adopted: $got"
lg -C "$GA" remote set-url origin https://github.com/o/r.git
got=$(GH="$ROOT/gh404" tpc o/r 7 "$PINSHA" "$GA")
[ "$got" = "2:list scripts/ci/ci-trust-paths.txt is missing on o/r@main, and the harness anchor's origin does not prove it is another repo" ] \
    || fail "9i: github 404 with this repo's anchor was not refused as before: $got"

CA="$ROOT/coreanchor"; mkdir -p "$CA/scripts/ci"; lg -C "$CA" init -q
lg -C "$CA" remote add origin https://github.com/yotamleo-org/Himmel.git
cp "$HERE/../ci/ci-trust-paths-core.txt" "$CA/scripts/ci/ci-trust-paths-core.txt"
AW="$ROOT/acmewidget"; mkdir -p "$AW/.claude" "$AW/scripts/ci"; lg -C "$AW" init -q -b main
printf 'a\n' > "$AW/README.md"; lg -C "$AW" add -A && lg -C "$AW" commit -q -m init
cat > "$ROOT/ghaw" <<STUB
#!/usr/bin/env bash
g() { git -C "$AW" "\$@"; }
case "\$2" in
    repos/acme/widget/contents/*\?ref=main)
        f=\${2#repos/acme/widget/contents/}; f=\${f%%\?ref=main}
        g show "main:\$f" 2>/dev/null || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; } ;;
    repos/acme/widget/pulls/7) printf '%s|%s\n' "\$(g rev-parse pr)" "\$(g diff --name-only main...pr | wc -l | tr -d ' ')" ;;
    repos/acme/widget/pulls/7/files) g diff --name-only main...pr | sed 's/\$/\t/' ;;
    *) echo "unexpected gh: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "$ROOT/ghaw"
aw_main() {
    lg -C "$AW" checkout -q main
    if [ -n "$1" ]; then printf '%s\n' "$1" > "$AW/.claude/settings.json"; else rm -f "$AW/.claude/settings.json"; fi
    if [ "$2" = - ]; then rm -f "$AW/scripts/ci/ci-trust-paths.txt"; else printf '%s\n' "$2" > "$AW/scripts/ci/ci-trust-paths.txt"; fi
    lg -C "$AW" add -A && lg -C "$AW" commit -q --allow-empty -m main
}
aw_pr() {
    lg -C "$AW" checkout -q -B pr main; mkdir -p "$AW/$(dirname "$1")"
    printf 'pr\n' >> "$AW/$1"; lg -C "$AW" add -A && lg -C "$AW" commit -q -m pr
    lg -C "$AW" checkout -q main; lg -C "$AW" rev-parse pr
}
ADOPTED='{"env":{"HIMMEL_REPO":"/opt/himmel"}}'
CORE_NO_SETTINGS=$(grep -Ev '^(#|$)' "$CA/scripts/ci/ci-trust-paths-core.txt" | grep -vxF '^[.]claude/settings[.]json$')
aw_main "$ADOPTED" -
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
case "$got" in "2:list scripts/ci/ci-trust-paths.txt is missing on acme/widget@main"*adopted*) ;; *) fail "9k R1: an adopted repo with no list was not refused: $got" ;; esac
aw_main '{"env":{}}' -
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
[ "$got" = "0:not-adopted" ] || fail "9k: a repo without env.HIMMEL_REPO and no list is not not-adopted: $got"
aw_main '{"hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"bash scripts/hooks/block-edit-on-main.sh"}]}]}}' -
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
case "$got" in "2:list scripts/ci/ci-trust-paths.txt is missing on acme/widget@main"*adopted*) ;; *) fail "9k: a repo wired to the himmel hook chain with no env line and no list was not refused: $got" ;; esac
mkdir -p "$CA/scripts/guardrails"; printf '[{"nwo":"Acme/Widget","merge_allowed":true}]\n' > "$CA/scripts/guardrails/himmel-adopted.json"
aw_main '{"env":{}}' - || fail "9k: the registry-only setup did not commit"
[ "$(lg -C "$AW" show main:.claude/settings.json)" = '{"env":{}}' ] || fail "9k: the registry-only case still carries a hook or env adoption route"
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
case "$got" in "2:list scripts/ci/ci-trust-paths.txt is missing on acme/widget@main"*adopted*) ;; *) fail "9k: a repo listed in himmel-adopted.json with no hook was not refused: $got" ;; esac
printf 'not json\n' > "$CA/scripts/guardrails/himmel-adopted.json"
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
[ "$got" = "2:list cannot parse scripts/guardrails/himmel-adopted.json in $CA" ] || fail "9k: a malformed himmel-adopted.json was not refused: $got"
rm -rf "$CA/scripts/guardrails"
aw_main ' ' -
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
[ "$got" = "2:list cannot parse .claude/settings.json on main" ] || fail "9k: a blank settings.json did not refuse: $got"
aw_main "$ADOPTED" "$CORE_NO_SETTINGS"
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
[ "$got" = '2:list core-missing ^[.]claude/settings[.]json$' ] || fail "9k R2: a list missing a core line was not refused core-missing: $got"
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr README.md)" "$CA")
[ "$got" = "0:none" ] || fail "9k R5: an undeclared README.md is not none: $got"
CRITICS_ROW='^scripts/handover/critics[.]json$'
CORE_ALL=$(grep -Ev '^(#|$)' "$CA/scripts/ci/ci-trust-paths-core.txt")
aw_main "$ADOPTED" "$(grep -vxF "$CRITICS_ROW" <<< "$CORE_ALL")"
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr scripts/handover/critics.json)" "$CA")
[ "$got" = "2:list core-missing $CRITICS_ROW" ] || fail "9k: an older list let the reviewer list at its new place through: $got"
aw_main "$ADOPTED" "$CORE_ALL"
CA_URL="url.$CA.insteadOf"
lg -C "$CA" commit -q --allow-empty -m tip
lg -C "$CA" config "$CA_URL" https://github.com/yotamleo-org/Himmel.git
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr scripts/handover/critics.json)" "$CA")
[ "$got" = "0:hit scripts/handover/critics.json" ] || fail "9k: a list with every core line does not hit the reviewer list at its new place: $got"
lg -C "$CA" config --unset "$CA_URL"
aw_main '' '^deploy/'
got=$(GH="$ROOT/ghaw" tpc acme/widget 7 "$(aw_pr .claude/settings.json)" "$CA")
[ "$got" = "0:none" ] || fail "9k: a non-adopted repo's list was judged against the core: $got"
LA="$ROOT/lgadopted"; mkdir -p "$LA/.claude" "$LA/scripts/ci"; lg -C "$LA" init -q -b main
printf '%s\n' "$ADOPTED" > "$LA/.claude/settings.json"; lg -C "$LA" add -A && lg -C "$LA" commit -q -m adopted
lg -C "$LA" checkout -q -b feat/s; printf 'x\n' >> "$LA/.claude/settings.json"; lg -C "$LA" add -A && lg -C "$LA" commit -q -m s
LAH=$(lg -C "$LA" rev-parse HEAD); LAID="local:$(cd "$LA/.git" && pwd -P)"; lg -C "$LA" checkout -q main
got=$(tpc "$LAID" br-feat-s "$LAH" "$CA")
case "$got" in "2:list scripts/ci/ci-trust-paths.txt is missing on main in "*adopted*) ;; *) fail "9k: a local-git adopted repo with no list was not refused: $got" ;; esac
printf '%s\n' "$CORE_NO_SETTINGS" > "$LA/scripts/ci/ci-trust-paths.txt"; lg -C "$LA" add -A && lg -C "$LA" commit -q -m list
got=$(tpc "$LAID" br-feat-s "$LAH" "$CA")
[ "$got" = '2:list core-missing ^[.]claude/settings[.]json$' ] || fail "9k: a local-git list missing a core line was not refused core-missing: $got"

cat > "$ROOT/ghsl" <<STUB
#!/usr/bin/env bash
case "\$2" in
    repos/acme/widget/contents/*\?ref=main)
        f=\${2#repos/acme/widget/contents/}; f=\${f%%\?ref=main}
        git -C "$AW" show "main:\$f" 2>/dev/null || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; } ;;
    repos/acme/widget/pulls/7) cat "$ROOT/sl.meta" ;;
    repos/acme/widget/pulls/7/files) cat "$ROOT/sl.files" ;;
    *) echo "unexpected gh: \$*" >&2; exit 1 ;;
esac
STUB
chmod +x "$ROOT/ghsl"
aw_main '' '^deploy/'
SLSHA=$(printf '%040d' 7)
sl() {
    printf '%s|%s\n' "$SLSHA" "$1" > "$ROOT/sl.meta"; printf '%b' "$2" > "$ROOT/sl.files"
    GH="$ROOT/ghsl" tpc acme/widget 7 "$SLSHA" "$ROOT/lgold"
}
got=$(sl 2 'README.md\t\nREADME.md\t\nsrc/a.sh\t\n')
[ "$got" = "0:none" ] || fail "9l: a type-change pair (two rows, one filename) counted as two files: $got"
got=$(sl 3 'README.md\t\nREADME.md\t\nsrc/a.sh\t\n')
case "$got" in "2:files listed 2 of PR #7's 3 changed files"*) ;; *) fail "9l: a listing short of changed_files (unique names below the count) was not refused: $got" ;; esac
got=$(sl 2 'README.md\t\nsrc/a.sh\t\nsrc/a.sh\t\nsrc/b.sh\t\n')
case "$got" in "2:files listed 3 of PR #7's 2 changed files"*) ;; *) fail "9l: a listing longer than changed_files by unique names was not refused: $got" ;; esac
got=$(sl 2 'docs/new.md\tdeploy/old.md\nREADME.md\t\nREADME.md\t\n')
case "$got" in "2:anchor PR #7 touches trust path deploy/old.md "*) ;; *) fail "9l: a trust path in previous_filename was not a hit: $got" ;; esac
got=$(sl 1 'X\t\nX\tY\n')
[ "$got" = "0:none" ] || fail "9l: one filename with and without a previous name counted as two files (the unique count must read the filename column only): $got"
printf '%s|%s\n' "$SLSHA" 2 > "$ROOT/sl.meta"
awk 'BEGIN { for (i = 0; i < 3000; i++) printf "f%d\t\n", i % 2 }' > "$ROOT/sl.files"
got=$(GH="$ROOT/ghsl" tpc acme/widget 7 "$SLSHA" "$ROOT/lgold")
case "$got" in "2:files PR #7's files listing reached its 3000-row cap"*) ;; *) fail "9l: 3000 raw rows with a unique count equal to changed_files were not refused: $got" ;; esac

TSV="$HERE/fixtures/ready-lines.tsv"
want=$(grep -v '^#' "$TSV" | grep -v '^$' | cut -f2-4)
shell_out=$(grep -v '^#' "$TSV" | grep -v '^$' | cut -f1 | while IFS= read -r l; do
    bash -c '. "$1"; parse_ready_line "$2"' _ "$GO_GATE_SRC" "$l" || printf -- '-\t\t\n'
done | sed "s/$(printf '\t')*\$//")
[ "$shell_out" = "$want" ] || fail "9j: parse_ready_line disagrees with ready-lines.tsv: $(diff <(printf '%s\n' "$want") <(printf '%s\n' "$shell_out") | tr '\n' ' ')"
if command -v node >/dev/null 2>&1; then
    node_out=$(node "$HERE/../handover/chief-kit/fleet.mjs" --ready-lines "$TSV" | sed "s/$(printf '\t')*\$//")
    [ "$node_out" = "$want" ] || fail "9j: fleet.mjs disagrees with ready-lines.tsv: $(diff <(printf '%s\n' "$want") <(printf '%s\n' "$node_out") | tr '\n' ' ')"
else
    fail "9j: node is missing, so fleet.mjs's parser cannot be checked"
fi

FG="$ROOT/fg"; mkdir -p "$FG/bin"
cat > "$FG/bin/gh" <<'STUB'
#!/usr/bin/env bash
# default repo = the fork (what gh's default-repo setting could resolve to)
case "$1 $2" in
    "repo view") case "$*" in *defaultBranchRef*) printf 'main' ;; *) printf 'yotamleo-org/qmd' ;; esac ;;
    "api repos/"*) case "$2" in "repos/$FG_ORIGIN/contents/"*) if [ -n "${FG_ALLOW:-}" ] && [ -f "$FG_ALLOW" ]; then printf '%s' "$(cat "$FG_ALLOW")"; else printf '%s' '[{"nwo":"yotamleo-org/qmd","himmel_branch":"himmel/pin","merge_allowed":true}]'; fi ;; *) exit 1 ;; esac ;;
    "pr view") cat "$FG_PRVIEW" ;;
    "api graphql") printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false},"nodes":[]}}}}}\n' ;;
    *) exit 91 ;;
esac
STUB
chmod +x "$FG/bin/gh"
export FG_ORIGIN="owner/Himmel" FG_PRVIEW="$FG/prview.json"
fg_anchor() {
    git init -q "$FG/$1" && { [ -z "$2" ] || git -C "$FG/$1" remote add origin "$2"; }
}
fg_anchor https  https://github.com/owner/Himmel.git
fg_anchor ssh    git@github.com:owner/Himmel.git
fg_anchor sshurl ssh://git@github.com/owner/Himmel
fg_anchor junk   'not a url'
fg_anchor none   ''
for a in https ssh sshurl; do
    got=$(GH="$FG/bin/gh" bash -c '. "$1"; go_adapter_entry "$2" yotamleo-org/qmd' _ "$GO_GATE_SRC" "$FG/$a") || got="rc"
    [ "$got" = himmel/pin ] || fail "10a: origin form [$a] with gh defaulting to the fork: expected the fork's branch, got [$got]"
done
for tgt in owner/Himmel owner/himmel OWNER/HIMMEL; do
    rc=0; got=$(GH="$FG/bin/gh" bash -c '. "$1"; go_adapter_entry "$2" "$3"' _ "$GO_GATE_SRC" "$FG/https" "$tgt") || rc=$?
    { [ "$rc" = 2 ] && grep -q 'harness repo itself' <<< "$got"; } || fail "10b: the harness repo [$tgt] must refuse as itself (rc=$rc, out=[$got])"
done
for a in junk none; do
    rc=0; got=$(GH="$FG/bin/gh" bash -c '. "$1"; go_adapter_entry "$2" yotamleo-org/qmd' _ "$GO_GATE_SRC" "$FG/$a") || rc=$?
    { [ "$rc" = 2 ] && grep -q 'origin remote' <<< "$got"; } || fail "10c: anchor origin [$a] must refuse fail-closed (rc=$rc, out=[$got])"
done
fg_entry() {
    printf '%s' "$1" > "$FG/allow.json"
    rc=0; got=$(FG_ALLOW="$FG/allow.json" GH="$FG/bin/gh" bash -c '. "$1"; go_adapter_entry "$2" yotamleo-org/qmd' _ "$GO_GATE_SRC" "$FG/https") || rc=$?
}
fg_obj() {
    printf '{"nwo":"yotamleo-org/qmd","himmel_branch":"himmel/pin","merge_allowed":true%s}' "$1"
}
fg_entry "[$(fg_obj ',"pin_branch":"pin-x"')]"
{ [ "$rc" = 0 ] && [ "$got" = pin-x ]; } || fail "10c2a: pin_branch pin-x must be the one GO base (rc=$rc, out=[$got])"
fg_entry "[$(fg_obj '')]"
{ [ "$rc" = 0 ] && [ "$got" = himmel/pin ]; } || fail "10c2b: a row without pin_branch keeps himmel_branch (rc=$rc, out=[$got])"
for pv in '"-x"' 42 null false '""' '"pin-x\n"' '"pin-x\u0000y"'; do
    fg_entry "[$(fg_obj ",\"pin_branch\":$pv")]"
    { [ "$rc" = 2 ] && grep -q 'pin_branch' <<< "$got"; } || fail "10c2c: pin_branch [$pv] must refuse naming pin_branch, never fall back (rc=$rc, out=[$got])"
done
fg_entry "[$(fg_obj ''),$(fg_obj '')]"
[ "$rc" = 2 ] || fail "10c2d: two matching rows must refuse (rc=$rc, out=[$got])"
fg_entry "[$(fg_obj ',"pin_branch":"pin-x"'),$(fg_obj ',"pin_branch":"pin-x"')]"
[ "$rc" = 2 ] || fail "10c2e: two matching rows with pin_branch must refuse (rc=$rc, out=[$got])"
fg_entry '[{"nwo":"yotamleo-org/qmd","himmel_branch":"himmel/pin","merge_allowed":"true","pin_branch":"pin-x"}]'
[ "$rc" = 2 ] || fail "10c2f: merge_allowed \"true\" (string) with pin_branch must refuse (rc=$rc, out=[$got])"
fg_entry '[{"nwo":"yotamleo-org/qmd","himmel_branch":"himmel/pin","merge_allowed":false,"pin_branch":"pin-x"}]'
[ "$rc" = 2 ] || fail "10c2g: merge_allowed false with pin_branch must refuse (rc=$rc, out=[$got])"
fg_entry '[{"nwo":"yotamleo-org/qmd","himmel_branch":"himmel/pin\n","merge_allowed":true}]'
[ "$rc" = 2 ] || fail "10c2h: a himmel_branch with a trailing newline must refuse (rc=$rc, out=[$got])"
if grep -qi '^de_DE\.utf-\?8$' < <(locale -a 2>/dev/null); then
    rc=0; LC_ALL=de_DE.utf8 GH="$FG/bin/gh" bash -c '. "$1"; go_adapter_entry "$2" OWNER/HIMMEL' _ "$GO_GATE_SRC" "$FG/https" >/dev/null || rc=$?
    [ "$rc" = 2 ] || fail "10d: an uppercase nwo must compare equal to the lowercase origin under de_DE (rc=$rc)"
fi
unpinned=$(grep -nE "(^|[^_A-Za-z=])tr '\[:(upper|lower):\]'" "$GO_GATE_SRC" | grep -v 'LC_ALL=C tr' || true)
[ -z "$unpinned" ] || fail "10e: tr case mapping without LC_ALL=C: $unpinned"
fr() { printf '{"mergeStateStatus":"CLEAN","statusCheckRollup":%s}\n' "$1" > "$FG_PRVIEW"; GH="$FG/bin/gh" bash -c '. "$1"; go_fork_ready o/r 5' _ "$GO_GATE_SRC"; }
rc=0; out=$(fr '[{"status":"COMPLETED","conclusion":"SUCCESS"}]') || rc=$?
[ "$rc" = 0 ] || fail "10f: a completed passing check must be ready (rc=$rc, out=[$out])"
rc=0; out=$(fr '[{"state":"SUCCESS"}]') || rc=$?
[ "$rc" = 0 ] || fail "10f: a SUCCESS status context must be ready (rc=$rc, out=[$out])"
for chk in '[]' 'null' '[{"status":"IN_PROGRESS"}]' '[{"status":"QUEUED"}]' '[{"state":"PENDING"}]' '[{"state":"EXPECTED"}]' '[{}]' '[{"status":null}]' '{"a":1}' '["SUCCESS"]' '[{"status":"COMPLETED","conclusion":"SUCCESS"},{"status":"IN_PROGRESS"}]'; do
    rc=0; out=$(fr "$chk") || rc=$?
    { [ "$rc" = 2 ] && grep -qi 'check' <<< "$out"; } || fail "10f: checks [$chk] must refuse naming the checks (rc=$rc, out=[$out])"
done
printf '{"mergeStateStatus":"CLEAN"}\n' > "$FG_PRVIEW"
rc=0; out=$(GH="$FG/bin/gh" bash -c '. "$1"; go_fork_ready o/r 5' _ "$GO_GATE_SRC") || rc=$?
[ "$rc" = 2 ] || fail "10f: an answer with no statusCheckRollup field must refuse (rc=$rc)"

TL="$ROOT/tprepo"; mkdir -p "$TL/scripts/ci"
lg -C "$TL" init -q -b main
cp "$HERE/../ci/ci-trust-paths.txt" "$TL/scripts/ci/ci-trust-paths.txt"
lg -C "$TL" add -A && lg -C "$TL" commit -q -m list
TLID="local:$(cd "$TL/.git" && pwd -P)"
n=0
for tp in scripts/hooks/block-x.sh scripts/hooks/read-clamp.sh scripts/hooks/check-cr-x.sh scripts/hooks/t3-maintainer-lib.sh \
    scripts/handover/chief-kit/verdict-go.sh scripts/handover/chief-kit/go.sh scripts/cr/write-verdicts.sh \
    .codex/hooks.json .codex/hook-chains.conf marketplace/plugins/p/hooks/hooks.json \
    marketplace/plugins/himmel-ops/hooks/run-hook-with-bash.js marketplace/plugins/himmel-ops/hooks/hook-integrity.js \
    scripts/observability/station-state-pulse.sh scripts/cr/coderabbit-local.mjs scripts/cr/coderabbit-green.mjs scripts/t3/t3-send.sh; do
    n=$((n + 1))
    case "$tp" in marketplace/plugins/himmel-ops/hooks/*.js) [ -f "$HERE/../../$tp" ] || fail "11: $tp is not a file in the repo" ;; esac
    lg -C "$TL" checkout -q -b "feat/tp$n" main
    mkdir -p "$TL/$(dirname "$tp")"; printf 'x\n' > "$TL/$tp"
    lg -C "$TL" add -A && lg -C "$TL" commit -q -m "tp$n"
    got=$(tpc "$TLID" "br-feat-tp$n" "$(lg -C "$TL" rev-parse HEAD)" "$TL")
    [ "$got" = "0:hit $tp" ] || fail "11: $tp is not a trust-path hit: $got"
done
lg -C "$TL" checkout -q -b feat/tpmiss main
printf 'x\n' > "$TL/docs-unlisted.md"; mkdir -p "$TL/scripts/hooks"; printf 'x\n' > "$TL/scripts/hooks/test-auto-arm-on-cap.sh"
lg -C "$TL" add -A && lg -C "$TL" commit -q -m miss
got=$(tpc "$TLID" br-feat-tpmiss "$(lg -C "$TL" rev-parse HEAD)" "$TL")
[ "$got" = "0:none" ] || fail "11: unlisted files are not none: $got"
m=0
for mp in marketplace/plugins/himmel-ops/hooks/inject-minerva-critic.sh marketplace/plugins/himmel-ops/hooks/hook-integrity.js.bak \
    scripts/hooks/t3-maintainer-lib.sh.bak; do
    m=$((m + 1))
    lg -C "$TL" checkout -q -b "feat/tpmiss-$m" main
    mkdir -p "$TL/$(dirname "$mp")"; printf 'x\n' > "$TL/$mp"
    lg -C "$TL" add -A && lg -C "$TL" commit -q -m "tpmiss$m"
    [ "$(lg -C "$TL" diff --name-only main...HEAD)" = "$mp" ] || fail "11: miss commit lacks $mp"
    got=$(tpc "$TLID" "br-feat-tpmiss-$m" "$(lg -C "$TL" rev-parse HEAD)" "$TL")
    [ "$got" = "0:none" ] || fail "11: $mp is not none: $got"
done

NG="$ROOT/ng12"; lg init -q "$NG"
mkdir -p "$NG/scripts/ci"
printf '^scripts/ci/\n' > "$NG/scripts/ci/ci-trust-paths.txt"
lg -C "$NG" add scripts/ci/ci-trust-paths.txt
lg -C "$NG" commit -q -m p; P12=$(lg -C "$NG" rev-parse HEAD)
lg -C "$NG" update-ref refs/remotes/origin/main "$P12"
: > "$NG/.git/cr-critic-scores.jsonl"
lg -C "$NG" commit -q --allow-empty -m a; A12=$(lg -C "$NG" rev-parse HEAD)
lg -C "$NG" checkout -q -b m12 "$P12"
printf 'm\n' > "$NG/main.txt"; lg -C "$NG" add main.txt; lg -C "$NG" commit -q -m m; M12=$(lg -C "$NG" rev-parse HEAD)
lg -C "$NG" update-ref refs/remotes/origin/main "$M12"
lg -C "$NG" checkout -q -
lg -C "$NG" merge -q --no-ff --no-edit m12; B12=$(lg -C "$NG" rev-parse HEAD)
lg -C "$NG" checkout -q -b s12 "$P12"
lg -C "$NG" commit -q --allow-empty -m s; S12=$(lg -C "$NG" rev-parse HEAD)
DEAD12=dead00000000000000000000000000000000beef
rec12() {
    mkdir -p "$1/$2"
    printf '# VERDICT %s - judge\n\n## Verdict\n\n%s\n\npr: %s\n%s\n## Evidence checked\n\ne\n' "$2" "$4" "$5" "${6:-}" > "$1/$2/$3.md"
}
gg12() {
    local o r=0
    o=$(bash -c '. "$1"; shift; "$@"' _ "$GO_GATE_SRC" "$@") || r=$?
    printf '%s|%s' "$r" "$o"
}
V12="$ROOT/v12/verdicts"
rec12 "$V12" J judge "**GO** for head \`$A12\`." 93
rec12 "$V12" K other "**GO** for head \`$B12\`." 94
rec12 "$V12" go-pr-93 go "**GO** for head \`$B12\`." 93
rec12 "$V12" Z far "**GO** for head \`$S12\`." 94
got=$(gg12 go_pr_qids "$V12" 93 "$B12")
[ "$got" = "0|J"$'\n'"K" ] || fail "12 qids: go_pr_qids lists J (pr: 93) and K (names the head), never go-pr-* or Z: $got"
got=$(gg12 go_pr_qids "$ROOT/v12-none" 93 "$B12")
[ "$got" = "0|" ] || fail "12 qids: a missing verdict directory lists nothing: $got"

C12="$ROOT/c12/verdicts"
rec12 "$C12" J "delta-noop-$B12" "**GO** for head \`$B12\`." 93 "delta: no-op"$'\n'"delta-judged: $A12"
rec12 "$C12" J "delta-noop-$A12" "**GO** for head \`$A12\`." 93 "delta: no-op"$'\n'"delta-judged: $P12"
got=$(gg12 go_noop_chain "$C12" J "$B12")
[ "$got" = "0|$B12 $A12"$'\n'"$A12 $P12"$'\n'"$P12 -" ] || fail "12 chain: two hops print two pairs and the root line: $got"
got=$(gg12 go_noop_chain "$C12" J "$S12")
[ "$got" = "0|$S12 -" ] || fail "12 chain: a head with no no-op record is its own root: $got"
rec12 "$C12" Y "delta-noop-$B12" "**GO** for head \`$B12\`." 93 "delta: no-op"$'\n'"delta-judged: $S12"
rec12 "$C12" Y "delta-noop-$S12" "**GO** for head \`$S12\`." 93 "delta: no-op"$'\n'"delta-judged: $B12"
got=$(gg12 go_noop_chain "$C12" Y "$B12")
[ "${got%%|*}" = 2 ] || fail "12 chain: a cycle (B on S, S on B) is rc 2: $got"
for i in 0 1 2 3 4 5 6 7 8; do
    rec12 "$C12" L "delta-noop-${i}000000000000000000000000000000000000000" "**GO** for head \`${i}000000000000000000000000000000000000000\`." 93 \
        "delta: no-op"$'\n'"delta-judged: $((i + 1))000000000000000000000000000000000000000"
done
got=$(gg12 go_noop_chain "$C12" L 0000000000000000000000000000000000000000)
[ "${got%%|*}" = 2 ] || fail "12 chain: 9 hops is rc 2: $got"

nogo12() {
    local d="$ROOT/n12-$1/verdicts"
    rec12 "$d" K judge "**NO-GO** for head \`$2\`." 93
    got=$(gg12 go_nogo_after "$d" 93 "$NG" "$3")
    [ "${got%%|*}" = "$4" ] || fail "12 NO-GO ($1): go_nogo_after wants rc $4: $got"
}
nogo12 same "$B12" "$B12" 1
nogo12 descendant "$B12" "$A12" 1
nogo12 sibling "$S12" "$A12" 0
nogo12 ancestor "$P12" "$A12" 0
nogo12 unknown "$DEAD12" "$A12" 2
G12="$ROOT/g12/verdicts"
rec12 "$G12" K judge "**GO** for head \`$S12\`." 93 "reason quotes"$'\n'"**NO-GO** for head \`$A12\`."
got=$(gg12 go_nogo_after "$G12" 93 "$NG" "$A12")
[ "$got" = "0|" ] || fail "12 8732-g: a NO-GO quoted in a GO record's evidence does not veto: $got"
rec12 "$G12" K2 judge "**NO-GO** for head \`$A12\`." 93
got=$(gg12 go_nogo_after "$G12" 93 "$NG" "$A12")
[ "${got%%|*}" = 1 ] || fail "12 8732-g: a record whose verdict line is that NO-GO does veto: $got"
W12="$ROOT/w12/verdicts"
rec12 "$W12" K judge "**NO-GO** for head \`$A12\`." 93
awk '{ printf "%s\r\n", $0 }' "$W12/K/judge.md" > "$W12/K/judge.md.crlf" && mv -f "$W12/K/judge.md.crlf" "$W12/K/judge.md"
got=$(gg12 go_pr_qids "$W12" 93 "$B12")
[ "$got" = "0|K" ] || fail "12 CRLF: a CRLF record's pr: line still names its PR: $got"
got=$(gg12 go_nogo_after "$W12" 93 "$NG" "$A12")
[ "${got%%|*}" = 1 ] || fail "12 CRLF: a CRLF NO-GO still vetoes: $got"
rec12 "$W12" J "delta-noop-$B12" "**GO** for head \`$B12\`." 93 "delta: no-op"$'\n'"delta-judged: $A12"
awk '{ printf "%s\r\n", $0 }' "$W12/J/delta-noop-$B12.md" > "$W12/J/delta-noop-$B12.md.crlf" && mv -f "$W12/J/delta-noop-$B12.md.crlf" "$W12/J/delta-noop-$B12.md"
got=$(gg12 go_noop_chain "$W12" J "$B12")
[ "$got" = "0|$B12 $A12"$'\n'"$A12 -" ] || fail "12 CRLF: a CRLF no-op record still chains to its judged head: $got"
UR12="$ROOT/ur12"; mkdir -p "$UR12/J/delta-noop-$B12.md" "$UR12/bin"
printf '#!/bin/sh\nexit 0\n' > "$UR12/bin/sed"; chmod +x "$UR12/bin/sed"
got=$(gg12 go_noop_chain "$UR12" J "$B12")
[ "${got%%|*}" = 2 ] || fail "12 unreadable: a directory where the no-op record should be is rc 2 under this sed: $got"
got=$(PATH="$UR12/bin:$PATH" gg12 go_noop_chain "$UR12" J "$B12")
[ "${got%%|*}" = 2 ] || fail "12 unreadable: a directory where the no-op record should be is rc 2 when sed reads it as empty, as BSD sed does: $got"

D12="$ROOT/d12/verdicts"
rec12 "$D12" K judge "**NO-GO** for head \`$A12\`. see the notes" 93
got=$(gg12 go_nogo_after "$D12" 93 "$NG" "$B12")
[ "${got%%|*}" = 2 ] || fail "12 drift: a NO-GO with trailing text is rc 2, never skipped: $got"
rec12 "$D12" K judge "**NO-GO** for head \`$(printf '%s' "$A12" | tr a-f A-F)\`." 93
got=$(gg12 go_nogo_after "$D12" 93 "$NG" "$B12")
[ "${got%%|*}" = 2 ] || fail "12 drift: a NO-GO with uppercase hex is rc 2, never skipped: $got"
# shellcheck disable=SC2016  # the backticks are literal verdict-line text
printf '# VERDICT K - judge\n\n**NO-GO** for head `%s`.\n\npr: 93\n' "$A12" > "$D12/K/judge.md"
got=$(gg12 go_nogo_after "$D12" 93 "$NG" "$B12")
[ "${got%%|*}" = 2 ] || fail "12 drift: a NO-GO with no Verdict heading is rc 2, never skipped: $got"

rec12t() {
    mkdir -p "$1/$2"
    printf '# VERDICT %s - judge\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n%s\n\npr: %s\n%s\n## Evidence checked\n\ne\n' "$2" "$6" "$4" "$5" "${7:-}" > "$1/$2/$3.md"
}
rec12h() {
    mkdir -p "$1/$2"
    {
        printf '# VERDICT %s - judge\n\nwriter-session: s\n' "$2"
        [ "$5" = - ] || printf 'written-at: %s\n' "$5"
        printf '\n## Verdict\n\n%s\n\npr: %s\n' "$4" "${8:-93}"
        [ -z "$6" ] || printf '%s\n' "$6"
        printf '\n## Evidence checked\n\n%s\n' "$7"
    } > "$1/$2/$3.md"
}
T1=2026-11-01T00:00:00Z T2=2026-11-02T00:00:00Z T3=2026-11-03T00:00:00Z
SHA64=$(printf 'a%.0s' $(seq 1 64))
sign12() {
    local verdicts_dir="$1" qid="$2" name="$3" scope="${4:-s}"
    local record="$verdicts_dir/$qid/$name.md"
    printf 'mac: %s\n' "$(HOME="$PINHOME" bash -c '. "$1"; go_verdict_mac "$5" "$2" "$3" < "$4"' _ "$GO_GATE_SRC" "$qid" "$name" "$record" "$scope")" >> "$record"
}
sha12() {
    bash -c '. "$1"; _go_sha256 < "$2"' _ "$GO_GATE_SRC" "$1"
}
nul12() {
    { sed '$d' "$1"; printf '\000'; tail -n 1 "$1"; } > "$1.nul" && mv -f "$1.nul" "$1"  # read-sink-ok: a fixture record under this suite's temp root
}
nrg12() {
    HOME="$PINHOME" gg12 go_newest_real_go "$1" "$2" s
}
ggh12() {
    local o r=0 t="$1" s="$2"
    shift 2
    o=$(HOOK_T="$t" HOOK_S="$s" HOME="$PINHOME" bash -c '. "$1"; eval "_real_snap() $(declare -f go_verdict_snapshot | sed 1d)"
        go_verdict_snapshot() { local hr=0; _real_snap "$@" || hr=$?; if [ "$1" = "$HOOK_T" ]; then cp "$HOOK_S" "$HOOK_T"; fi; return "$hr"; }
        shift; "$@"' _ "$GO_GATE_SRC" "$@") || r=$?
    printf '%s|%s' "$r" "$o"
}
N12="$ROOT/n12g/verdicts"
rec12t "$N12" J real1 "**GO** for head \`$A12\`." 93 "$T2"; sign12 "$N12" J real1
rec12t "$N12" J real2 "**GO** for head \`$A12\`." 93 "$T1"; sign12 "$N12" J real2
rec12t "$N12" J noop "**GO** for head \`$A12\`." 93 "$T3" "delta: no-op"$'\n'"delta-judged: $P12"; sign12 "$N12" J noop
rec12t "$N12" J other "**GO** for head \`$B12\`." 93 "$T3"; sign12 "$N12" J other
got=$(nrg12 "$N12/J" "$A12")
[ "$got" = "0|$T2 $N12/J/real1.md single" ] || fail "12g: go_newest_real_go is the newest signed real GO at the head, a no-op GO and another head's GO never counting: $got"
got=$(nrg12 "$N12/J" "$S12")
[ "$got" = "0|" ] || fail "12g: go_newest_real_go names nothing for a head with no real GO: $got"
rec12t "$N12" J planted "**GO** for head \`$A12\`." 93 "$T3"
got=$(nrg12 "$N12/J" "$A12")
[ "$got" = "0|$T2 $N12/J/real1.md single" ] || fail "12g 9845-codex-1: an unsigned GO with a later stamp never speaks: $got"
rec12t "$N12" J bound "**GO** for head \`$A12\`." 93 "$T3" "bound-from: real1.md"; sign12 "$N12" J bound
got=$(nrg12 "$N12/J" "$A12")
[ "$got" = "0|$T2 $N12/J/real1.md single" ] || fail "12g 9845-codex-2: a bound record never speaks: $got"
rec12t "$N12" K unstamped "**GO** for head \`$A12\`." 93 "x"; sign12 "$N12" K unstamped
got=$(nrg12 "$N12/K" "$A12")
[ "$got" = "0|" ] || fail "12g: a real GO with no valid written-at stamp never speaks: $got"
rec12t "$N12" J tied "**GO** for head \`$A12\`." 93 "$T2"; sign12 "$N12" J tied
got=$(nrg12 "$N12/J" "$A12")
case "$got" in "0|$T2 "*" tie") ;; *) fail "12g: two signed real GOs sharing the newest stamp read tie: $got" ;; esac
got=$(gg12 go_written_at "$N12/J/real1.md")
got2=$(bash -c '. "$1"; go_written_at /dev/stdin < "$2"' _ "$GO_GATE_SRC" "$N12/J/real1.md")
[ "$got" = "0|$T2" ] && [ "$got2" = "$T2" ] || fail "12g: go_written_at reads a file and stdin alike: $got / $got2"

H12="$ROOT/h12/verdicts"
rec12h "$H12" K judge "**NO-GO** for head \`$A12\`." "$T1" "nogo-cause: ci" "class: other"$'\n'"nogo-cause: outside-code"
got=$(gg12 go_header_lines "$H12/K/judge.md")
[ "$got" = "0|pr: 93"$'\n'"nogo-cause: ci" ] || fail "12h: go_header_lines prints the paragraph after the verdict line, never the evidence: $got"
got=$(bash -c '. "$1"; go_record_sha256 < "$2"' _ "$GO_GATE_SRC" "$H12/K/judge.md")
[ -n "$got" ] && [ "$got" = "$(sha12 "$H12/K/judge.md")" ] || fail "12h: go_record_sha256 is the sha256 of the snapshot's bytes: $got"
for e in "K|judge|$SHA64" "K-2.x|judge-${A12}|$SHA64"; do
    rc=0; bash -c '. "$1"; IFS="|" read -r a b c <<< "$2"; go_supersede_entry_ok "$a" "$b" "$c"' _ "$GO_GATE_SRC" "$e" || rc=$?
    [ "$rc" -eq 0 ] || fail "12h: go_supersede_entry_ok refuses the good entry '$e'"
done
UP64=$(printf '%s' "$SHA64" | tr a-f A-F)
for e in "-K|judge|$SHA64" "K|ju:dge|$SHA64" "K|ju/dge|$SHA64" "K:x|judge|$SHA64" "|judge|$SHA64" "K||$SHA64" "K|judge|$UP64" "K|judge|${SHA64:0:63}" "K|judge|${SHA64}:"; do
    rc=0; bash -c '. "$1"; IFS="|" read -r a b c <<< "$2"; go_supersede_entry_ok "$a" "$b" "$c"' _ "$GO_GATE_SRC" "$e" || rc=$?
    [ "$rc" -ne 0 ] || fail "12h: go_supersede_entry_ok accepts the bad entry '$e'"
done
NR12="$ROOT/nr12/verdicts"
rec12 "$NR12" K a "**NO-GO** for head \`$A12\`." 93
rec12 "$NR12" K b "**NO-GO** for head \`$B12\`." 93
rec12 "$NR12" K c "**GO** for head \`$A12\`." 93
rec12 "$NR12" K d "**NO-GO** for head \`$A12\`." 94
got=$(gg12 go_nogo_records "$NR12/K" 93)
[ "$got" = "0|$NR12/K/a.md $A12"$'\n'"$NR12/K/b.md $B12" ] || fail "12h: go_nogo_records lists PR 93's NO-GOs with their heads, never a GO or another PR's: $got"
got=$(gg12 go_nogo_records "$ROOT/nr12-none/K" 93)
[ "$got" = "0|" ] || fail "12h: go_nogo_records of a missing qid lists nothing: $got"
rec12 "$NR12" K e "**NO-GO** for head \`$A12\`. see the notes" 93
got=$(gg12 go_nogo_records "$NR12/K" 93)
[ "${got%%|*}" = 2 ] || fail "12h: go_nogo_records on a drifted verdict line is rc 2: $got"

CA12="$ROOT/ca12/verdicts"
nc12() {
    HOME="$PINHOME" bash -c '. "$1"; go_nogo_cause s K "$2" < "$3"' _ "$GO_GATE_SRC" "$1" "$CA12/K/$1.md"
}
for c in ci outside-code defect bogus; do
    rec12h "$CA12" K "c-$c" "**NO-GO** for head \`$A12\`." "$T1" "nogo-cause: $c" "class: other"; sign12 "$CA12" K "c-$c"
done
rec12h "$CA12" K c-none "**NO-GO** for head \`$A12\`." "$T1" "" "class: other"; sign12 "$CA12" K c-none
rec12h "$CA12" K c-unsigned "**NO-GO** for head \`$A12\`." "$T1" "nogo-cause: ci" "class: other"
rec12h "$CA12" K c-edited "**NO-GO** for head \`$A12\`." "$T1" "nogo-cause: ci" "class: other"; sign12 "$CA12" K c-edited
sed 's/^class: other$/class: other, edited/' "$CA12/K/c-edited.md" > "$CA12/K/c-edited.tmp" && mv -f "$CA12/K/c-edited.tmp" "$CA12/K/c-edited.md"
rec12h "$CA12" K c-evidence "**NO-GO** for head \`$A12\`." "$T1" "" "class: other"$'\n'"nogo-cause: ci"; sign12 "$CA12" K c-evidence
rec12h "$CA12" K c-nul "**NO-GO** for head \`$A12\`." "$T1" "nogo-cause: ci" "class: other"; sign12 "$CA12" K c-nul; nul12 "$CA12/K/c-nul.md"
for row in c-ci:ci c-outside-code:outside-code c-defect:defect c-bogus:defect c-none:defect c-unsigned:defect c-edited:defect c-evidence:defect c-nul:defect; do
    got=$(nc12 "${row%%:*}")
    [ "$got" = "${row#*:}" ] || fail "12c: go_nogo_cause of ${row%%:*} wants ${row#*:}: '$got'"
done

SO12="$ROOT/so12/verdicts"
rec12h "$SO12" K judge "**NO-GO** for head \`$A12\`." "$T1" "nogo-cause: ci" "class: other"; sign12 "$SO12" K judge
KSHA12=$(sha12 "$SO12/K/judge.md")
rec12h "$SO12" J judge "**GO** for head \`$A12\`." "$T2" "supersedes: K/judge:$KSHA12" "J reads K"; sign12 "$SO12" J judge
got=$(HOME="$PINHOME" gg12 go_supersede_of "$SO12/J" "$A12" s)
[ "$got" = "0|$T2"$'\n'"K judge $KSHA12" ] || fail "12o: go_supersede_of prints the GO's stamp, then each named record: $got"
rec12h "$SO12" J1 judge "**GO** for head \`$A12\`." "$T2" "" "J1 reads K"; sign12 "$SO12" J1 judge
got=$(HOME="$PINHOME" gg12 go_supersede_of "$SO12/J1" "$A12" s)
[ "$got" = "0|" ] || fail "12o: a GO that names nothing supersedes nothing: $got"
rec12h "$SO12" J2 judge "**GO** for head \`$A12\`." "$T2" "" "supersedes: K/judge:$KSHA12"; sign12 "$SO12" J2 judge
got=$(HOME="$PINHOME" gg12 go_supersede_of "$SO12/J2" "$A12" s)
[ "$got" = "0|" ] || fail "12o: a supersedes: line in the evidence is never read: $got"
rec12h "$SO12" J3 judge "**GO** for head \`$A12\`." "$T2" "supersedes: K/judge:$KSHA12" "J3 reads K"
got=$(HOME="$PINHOME" gg12 go_supersede_of "$SO12/J3" "$A12" s)
[ "$got" = "0|" ] || fail "12o: an unsigned GO supersedes nothing: $got"
rec12h "$SO12" J4 a "**GO** for head \`$A12\`." "$T2" "supersedes: K/judge:$KSHA12" "J4 reads K"; sign12 "$SO12" J4 a
rec12h "$SO12" J4 b "**GO** for head \`$A12\`." "$T2" "" "J4 again"; sign12 "$SO12" J4 b
got=$(HOME="$PINHOME" gg12 go_supersede_of "$SO12/J4" "$A12" s)
[ "$got" = "0|" ] || fail "12o: a tie in the newest stamp supersedes nothing: $got"
rec12h "$SO12" J5 judge "**GO** for head \`$A12\`." "$T2" "supersedes: K/judge:$KSHA12"$'\n'"supersedes: K/judge:${KSHA12:0:60}" "J5 reads K"; sign12 "$SO12" J5 judge
got=$(HOME="$PINHOME" gg12 go_supersede_of "$SO12/J5" "$A12" s)
[ "${got%%|*}" = 2 ] || fail "12o: a malformed signed supersedes: line is rc 2: $got"
SOR12="$ROOT/so12r/verdicts"
rec12h "$SOR12" J judge "**GO** for head \`$A12\`." "$T2" "supersedes: K/other:$SHA64" "J reads K"; sign12 "$SOR12" J judge
cp "$SO12/J/judge.md" "$ROOT/so12-J.orig"
got=$(ggh12 "$SO12/J/judge.md" "$SOR12/J/judge.md" go_supersede_of "$SO12/J" "$A12" s)
cp "$ROOT/so12-J.orig" "$SO12/J/judge.md"
[ "$got" = "0|$T2"$'\n'"K judge $KSHA12" ] || fail "12o M4: go_supersede_of prints the verified snapshot's lines, not a rewritten file's: $got"

ks12() {
    local d="$ROOT/ks12-$1/verdicts"
    rec12h "$d" K judge "**NO-GO** for head \`$2\`." "$3" "$4" "class: other"
    [ "${5:-}" = nosign ] || sign12 "$d" K judge
    printf '%s' "$d"
}
na12() {
    got=$(HOME="$PINHOME" gg12 go_nogo_after "$2" 93 "$NG" "$A12" "$3" "${5-s}")
    [ "${got%%|*}" = "$4" ] || fail "12s ($1): go_nogo_after with a set wants rc $4: $got"
}
d=$(ks12 skip "$A12" "$T1" "nogo-cause: ci"); s=$(sha12 "$d/K/judge.md")
na12 skip "$d" "$T2"$'\n'"K judge $s" 0
[ "$got" = "0|superseded K judge $A12 $T2" ] || fail "12s skip: a skipped record prints its superseded line: $got"
na12 "name mismatch" "$d" "$T2"$'\n'"K other $s" 1
na12 "qid mismatch" "$d" "$T2"$'\n'"L judge $s" 1
na12 "sha mismatch" "$d" "$T2"$'\n'"K judge $SHA64" 1
na12 "no scope" "$d" "$T2"$'\n'"K judge $s" 1 ""
na12 "a set naming nothing" "$d" "$T2" 1
d=$(ks12 thin "$A12" "$T2" "nogo-cause: thin-question"); s=$(sha12 "$d/K/judge.md")
rec12h "$d" J judge "**GO** for head \`$A12\`." "$T3" "supersedes: K/judge:$s" "J checked the full diff missing from K"; sign12 "$d" J judge
thin_pins=$(HOME="$PINHOME" gg12 go_supersede_of "$d/J" "$A12" s)
got=$(HOME="$PINHOME" gg12 go_nogo_after "$d" 93 "$NG" "$A12" "${thin_pins#0|}" s)
[ "$got" = "0|superseded K judge $A12 $T3" ] || fail "12s thin-question: expected the signed pin to lift K: $got"
na12 "thin-question tie" "$d" "$T2"$'\n'"K judge $s" 1
na12 "thin-question older GO" "$d" "$T1"$'\n'"K judge $s" 1
na12 "thin-question wrong digest" "$d" "$T3"$'\n'"K judge $SHA64" 1
d=$(ks12 thin-unsigned "$A12" "$T1" "nogo-cause: thin-question" nosign)
na12 "unsigned thin-question" "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 thin-descendant "$B12" "$T1" "nogo-cause: thin-question")
na12 "thin-question at a descendant" "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 outside "$A12" "$T1" "nogo-cause: outside-code"); na12 outside-code "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 0
d=$(ks12 defect "$A12" "$T1" "nogo-cause: defect"); na12 defect "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 nocause "$A12" "$T1" ""); na12 "no cause" "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 unsigned "$A12" "$T1" "nogo-cause: ci" nosign); na12 unsigned "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 tie "$A12" "$T2" "nogo-cause: ci"); na12 tie "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 newer "$A12" "$T3" "nogo-cause: ci"); na12 newer "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 unstamped "$A12" - "nogo-cause: ci"); na12 unstamped "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 descendant "$B12" "$T1" "nogo-cause: ci"); na12 "named at a descendant" "$d" "$T2"$'\n'"K judge $(sha12 "$d/K/judge.md")" 1
d=$(ks12 unreadable "$A12" "$T1" "nogo-cause: ci"); s=$(sha12 "$d/K/judge.md"); nul12 "$d/K/judge.md"
na12 "unreadable named record" "$d" "$T2"$'\n'"K judge $s" 2
d=$(ks12 snap "$A12" "$T1" "nogo-cause: ci"); s=$(sha12 "$d/K/judge.md")
dr=$(ks12 snap-rewrite "$A12" "$T1" "nogo-cause: defect")
got=$(ggh12 "$d/K/judge.md" "$dr/K/judge.md" go_nogo_after "$d" 93 "$NG" "$A12" "$T2"$'\n'"K judge $s" s)
[ "$got" = "0|superseded K judge $A12 $T2" ] || fail "12s M4: K rewritten after its snapshot leaves the skip decided by the snapshot: $got"

cut12() {
    local d="$ROOT/c12g-$1/verdicts"
    if [ "$3" = - ]; then rec12 "$d" K judge "**NO-GO** for head \`$2\`." 93
    else rec12t "$d" K judge "**NO-GO** for head \`$2\`." 93 "$3"; fi
    got=$(HOME="$PINHOME" gg12 go_nogo_after "$d" 93 "$NG" "$5" "$4" s)
    [ "${got%%|*}" = "$6" ] || fail "12g NO-GO ($1): go_nogo_after with the bare stamp '$4' wants rc $6: $got"
}
cut12 older "$A12" "$T1" "$T2" "$A12" 1
cut12 tie "$A12" "$T2" "$T2" "$A12" 1
cut12 newer "$A12" "$T3" "$T2" "$A12" 1
cut12 unstamped "$A12" - "$T2" "$A12" 1
cut12 descendant "$B12" "$T1" "$T2" "$A12" 1
cut12 nocutoff "$A12" "$T1" "" "$A12" 1

SC12=$(USER_SLUG=u gg12 go_verdict_scope "$NG"); SC12=${SC12#0|}
R12="$ROOT/r12"; NC12="$R12/$SC12/verdicts"
rec12h "$NC12" J "delta-noop-$B12" "**GO** for head \`$B12\`." "$T3" "delta: no-op"$'\n'"delta-judged: $A12"$'\n'"delta-class: none"$'\n'"delta-main: $M12" "no-op"
sign12 "$NC12" J "delta-noop-$B12" "$SC12"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$NC12" J 93 "$NG" "$B12" "$R12" "$NG")
[ "${got%%|*}" = 1 ] || fail "12 carry: a chain whose root holds no real GO is rc 1: $got"
rec12 "$NC12" K judge "**NO-GO** for head \`$A12\`." 93
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$NC12" J 93 "$NG" "$B12" "$R12" "$NG")
case "$got" in 1\|*"NO-GO"*) ;; *) fail "12 carry: K's NO-GO at the judged head vetoes the carry (rc 1): $got" ;; esac
rm -f "$NC12/K/judge.md"
rec12 "$NC12" J judge "**GO** for head \`$A12\`." 93
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$NC12" J 93 "$NG" "$B12" "$R12" "$NG")
case "$got" in 1\|*"valid GO"*) ;; *) fail "12 carry: an unsigned real GO at the chain root is rc 1 (go_trust_verdict refuses it): $got" ;; esac
carry12() {
    local v="$1/$SC12/verdicts" ks
    rec12h "$v" K judge "**NO-GO** for head \`$A12\`." "$T1" "nogo-cause: ci" "class: other"; sign12 "$v" K judge "$SC12"
    ks=$(sha12 "$v/K/judge.md")
    rec12h "$v" J judge "**GO** for head \`$A12\`." "$T2" "model: claude-opus-5-6"$'\n'"effort: high"$'\n'"${2//@KSHA@/$ks}" "J reads K"; sign12 "$v" J judge "$SC12"
    rec12h "$v" J "delta-noop-$B12" "**GO** for head \`$B12\`." "$T3" "delta: no-op"$'\n'"delta-judged: $A12"$'\n'"delta-class: none"$'\n'"delta-main: $M12" "no-op"
    sign12 "$v" J "delta-noop-$B12" "$SC12"
}
carry12 "$ROOT/cy12" "supersedes: K/judge:@KSHA@"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$ROOT/cy12/$SC12/verdicts" J 93 "$NG" "$B12" "$ROOT/cy12" "$NG")
[ "$got" = "0|superseded K judge $A12 $T2" ] || fail "12n: go_noop_carry carries past the named NO-GO at the chain root and prints its superseded line: $got"
carry12 "$ROOT/cy12u" "pr-note: none"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$ROOT/cy12u/$SC12/verdicts" J 93 "$NG" "$B12" "$ROOT/cy12u" "$NG")
[ "${got%%|*}" = 1 ] || fail "12n: go_noop_carry never carries past an unnamed NO-GO at the chain root: $got"
carry12 "$ROOT/cy12m" "supersedes: K/judge:@KSHA@"$'\n'"supersedes: K/judge"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$ROOT/cy12m/$SC12/verdicts" J 93 "$NG" "$B12" "$ROOT/cy12m" "$NG")
[ "${got%%|*}" = 2 ] || fail "12n: a malformed signed supersedes: line on the hop root's GO is rc 2: $got"
brgo12() {
    local v="$1" rf="$1/J/other.md"
    printf '# VERDICT J - judge\n\nwriter-session: s\nwritten-at: %s\n\n## Verdict\n\n**GO** for head %s%s%s.\n\n%s\nmodel: claude-opus-5-6\neffort: high\n%s\n\n## Evidence checked\n\n%s\n' "$T3" '`' "$A12" '`' "${4:-branch: other}" "$2" "${3:-e}" > "$rf"
    sign12 "$v" J other "$SC12"
}
carry12 "$ROOT/cy12p" "pr-note: none"
v12p="$ROOT/cy12p/$SC12/verdicts"
brgo12 "$v12p" "supersedes: K/judge:$(sha12 "$v12p/K/judge.md")"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$v12p" J 93 "$NG" "$B12" "$ROOT/cy12p" "$NG")
[ "${got%%|*}" = 1 ] || fail "12n: a newer signed GO in the qid that names no pr: 93 never names a NO-GO of PR 93 for the carry to pass: $got"
carry12 "$ROOT/cy12q" "supersedes: K/judge:@KSHA@"
v12q="$ROOT/cy12q/$SC12/verdicts"
brgo12 "$v12q" "pr-note: none"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$v12q" J 93 "$NG" "$B12" "$ROOT/cy12q" "$NG")
[ "$got" = "0|superseded K judge $A12 $T2" ] || fail "12n: a newer signed GO in the qid that names no pr: 93 does not displace PR 93's own GO naming the NO-GO: $got"
carry12 "$ROOT/cy12s" "pr-note: none"
v12s="$ROOT/cy12s/$SC12/verdicts"
brgo12 "$v12s" "supersedes: K/judge:$(sha12 "$v12s/K/judge.md")" e "pr: 93"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$v12s" J 93 "$NG" "$B12" "$ROOT/cy12s" "$NG")
[ "$got" = "0|superseded K judge $A12 $T3" ] || fail "12n: a newer signed GO whose header names pr: 93 still names the NO-GO the carry passes: $got"
carry12 "$ROOT/cy12r" "pr-note: none"
v12r="$ROOT/cy12r/$SC12/verdicts"
brgo12 "$v12r" "supersedes: K/judge:$(sha12 "$v12r/K/judge.md")" "pr: 93"
got=$(USER_SLUG=u HOME="$PINHOME" gg12 go_noop_carry "$v12r" J 93 "$NG" "$B12" "$ROOT/cy12r" "$NG")
[ "${got%%|*}" = 1 ] || fail "12n: a pr: 93 line in a GO's evidence is not its PR metadata, so that GO never names a NO-GO of PR 93 for the carry to pass: $got"

MO="$ROOT/mo"; lg init -q -b main "$MO"
mo() { lg -C "$MO" "$@"; }
mo_put() { printf '%s\n' "$2" > "$MO/$1"; mo add "$1" && mo commit -qm "$1 $2"; }
mo_put conf base
MOB=$(mo rev-parse HEAD)
mo checkout -q -b pr; mo_put ours j
MOJ=$(mo rev-parse HEAD)
mo checkout -q main; mo_put theirs m
mo update-ref refs/remotes/origin/main "$(mo rev-parse main)"
mo checkout -q -b clean "$MOJ"; mo merge -q --no-ff -m merge main
MOC=$(mo rev-parse HEAD)
mo checkout -q -b own "$MOC"; mo_put own-note x
MOO=$(mo rev-parse HEAD)
mo checkout -q -b evil "$MOJ"; mo merge -q --no-ff --no-commit main
printf 'extra\n' > "$MO/extra"; mo add extra && mo commit -qm evil
MOE=$(mo rev-parse HEAD)
mo checkout -q -b side "$MOB"; mo_put side s
mo checkout -q -b foreign "$MOJ"; mo merge -q --no-ff -m side side
MOF=$(mo rev-parse HEAD)
mo checkout -q -b clash "$MOJ"; mo_put conf ours
MOK=$(mo rev-parse HEAD)
mo checkout -q main; mo_put conf theirs
mo update-ref refs/remotes/origin/main "$(mo rev-parse main)"
mo checkout -q clash; mo merge -q --no-ff -m clash main >/dev/null 2>&1 || true
printf 'solved\n' > "$MO/conf"; mo add conf && mo commit -qm solved
MOS=$(mo rev-parse HEAD)
mo checkout -q -b twice "$MOC"; mo merge -q --no-ff -m again main
MOT=$(mo rev-parse HEAD)
mo checkout -q -b topic main; mo_put topic t
mo checkout -q main; mo merge -q --no-ff -m land topic
mo update-ref refs/remotes/origin/main "$(mo rev-parse main)"
mo merge-base --is-ancestor topic origin/main || fail "merge_only: the topic did not land on origin/main"
mo checkout -q -b landed "$MOJ"; mo merge -q --no-ff -m landed topic
MOL=$(mo rev-parse HEAD)
mo_only() { USER_SLUG=u HOME="$PINHOME" gg12 go_merge_only "$MO" "$1" "$2"; }
for row in "one clean merge of main:$MOJ:$MOC:0" "two clean merges of main:$MOJ:$MOT:0" \
    "a commit of our own after the merge:$MOJ:$MOO:1" "a line added inside a merge:$MOJ:$MOE:1" \
    "a merge of another branch:$MOJ:$MOF:1" "a merge of a branch main took in:$MOJ:$MOL:1" "a hand-solved conflict:$MOK:$MOS:1" "the judged head itself:$MOJ:$MOJ:1"; do
    IFS=: read -r what from to want <<< "$row"
    got=$(mo_only "$from" "$to")
    [ "${got%%|*}" = "$want" ] || fail "merge_only: $what is rc $want: $got"
done
mo_lines() { printf '%s\n' "$2" b c d e "$3" > "$MO/$1"; mo add "$1" && mo commit -qm "$1 $2 $3"; }
mo_near() {
    mo checkout -q main; mo_lines "$1" a f
    mo checkout -q -b "j-$1" main; mo_lines "$1" j f
    NJ=$(mo rev-parse HEAD)
    mo checkout -q main
}
mo_take() {
    mo update-ref refs/remotes/origin/main "$(mo rev-parse main)"
    mo checkout -q -b "n-$1" "$NJ"; mo merge -q --no-ff -m take main || fail "merge_only: the $1 fixture did not merge"
    got=$(mo_only "$NJ" "$(mo rev-parse HEAD)")
    [ "${got%%|*}" = 1 ] || fail "merge_only: $2 is rc 1: $got"
}
mo_near edit; mo_lines edit a m; mo_take edit "a clean merge where main changed a file of the change"
mo_near back; mo_lines back a m; mo_lines back a f; mo_take back "main changing a file of the change and putting it back"
mo_near land; mo checkout -q -b t-land main; mo_lines land a m; mo checkout -q main; mo merge -q --no-ff -m land t-land
mo_take land "main landing a branch that changed a file of the change"

AUTO_GO_SRC="${AUTO_GO_SRC:-$HERE/../handover/chief-kit/auto-go.sh}"
for site in "$GO_SCRIPT" "$AUTO_GO_SRC"; do
    inl=$(grep -vE '^[[:space:]]*#' "$site" | grep -E '(^|[[:space:]])(nogo_after|judged_root)\(\)|delta-judged:')
    if [ -n "$inl" ]; then
        fail "12f: $site defines nogo_after()/judged_root() or reads delta-judged: itself - the carry rule lives in go-gate.sh"
    fi
    for fn in go_verdict_line go_pr_qids go_noop_chain go_nogo_after go_noop_carry; do
        grep -q "declare -F $fn " "$site" || fail "12f: $site does not fail closed on a missing $fn"
    done
done

gk() {
    HOME="$1" GO_GATE_SRC="$GO_GATE_SRC" bash -c 'unset -f go_key_ensure 2>/dev/null || true; . "$GO_GATE_SRC"; go_key_ensure'
}
GK1H="$ROOT/gk1"; mkdir -p "$GK1H"
GK1K="$GK1H/.config/himmel/go-hmac.key"
rc=0; gk "$GK1H" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] || fail "GK1: go_key_ensure failed on an empty HOME (rc=$rc)"
mode=$(stat -c %a "$GK1K" 2>/dev/null || stat -f %Lp "$GK1K" 2>/dev/null)
[ "$mode" = 600 ] || fail "GK1: key mode is '$mode', want 600"
grep -qxE '[0-9a-f]{64}' "$GK1K" 2>/dev/null || fail "GK1: key is not 64 lowercase hex chars"
before=$(_k=$(cat "$GK1K" 2>/dev/null); printf '%s' "$_k")
rc=0; gk "$GK1H" >/dev/null 2>&1 || rc=$?
[ "$rc" -eq 0 ] && [ "$(cat "$GK1K" 2>/dev/null)" = "$before" ] || fail "GK1c: a second call changed the key or failed (rc=$rc)"
GK2H="$ROOT/gk2"; mkdir -p "$GK2H"
GK2K="$GK2H/.config/himmel/go-hmac.key"
gk "$GK2H" >/dev/null 2>&1 & p1=$!
gk "$GK2H" >/dev/null 2>&1 & p2=$!
r1=0; wait "$p1" || r1=$?
r2=0; wait "$p2" || r2=$?
[ "$r1" -eq 0 ] && [ "$r2" -eq 0 ] || fail "GK2: concurrent calls returned $r1 and $r2, want 0 0"
n=$(find "$GK2H/.config/himmel" -type f 2>/dev/null | wc -l | tr -d ' ')
[ "$n" = 1 ] || fail "GK2: want exactly one key file after concurrent calls, found $n"
gk2key=$(cat "$GK2K" 2>/dev/null)
rc=0; USER_SLUG=u HOME="$GK2H" HANDOVER_DIR="$GROOT" bash "$GO_SCRIPT" --contract yes 94 "$SHA" >/dev/null 2>&1 || rc=$?
want=$(printf 'himmel-go-ct-v1|o/r|94|%s|yes' "$SHA" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$gk2key" 2>/dev/null | awk '{print $NF}')
[ "$rc" -eq 0 ] && [ -n "$gk2key" ] && [ "$(sed -n 's/^mac=//p' "$GROOT/.locks/go/94.$SHA" 2>/dev/null)" = "$want" ] \
    || fail "GK2c: go.sh (rc=$rc) did not sign with the key go_key_ensure minted"
GK3H="$ROOT/gk3"; mkdir -p "$GK3H/.config/himmel"; : > "$GK3H/.config/himmel/go-hmac.key"
rc=0; err=$(gk "$GK3H" 2>&1 >/dev/null) || rc=$?
[ "$rc" -eq 1 ] && [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" = 1 ] && [ ! -s "$GK3H/.config/himmel/go-hmac.key" ] \
    || fail "GK3: want rc 1, one stderr line and the key untouched (rc=$rc: $err)"

# shellcheck disable=SC2016  # $1 expands in the inner bash
cw13() { env -u HIMMEL_CONSOLE_LEG -u HIMMEL_CONSOLE_JUDGE -u HIMMEL_CONSOLE_JUDGE_NOVERDICT "$@" bash -c '. "$1"; chief_worker' _ "$GO_GATE_SRC"; }
rc=0; cw13 HIMMEL_CONSOLE_JUDGE_NOVERDICT=1 || rc=$?
[ "$rc" -eq 0 ] || fail "13 row 9: chief_worker with HIMMEL_CONSOLE_LEG unset and the marker set wants rc 0, got $rc"
rc=0; cw13 HIMMEL_CONSOLE_JUDGE=1 || rc=$?
[ "$rc" -eq 0 ] || fail "13 row 9: chief_worker with HIMMEL_CONSOLE_LEG and the marker unset and HIMMEL_CONSOLE_JUDGE=1 wants rc 0, got $rc"
rc=0; cw13 || rc=$?
[ "$rc" -eq 1 ] || fail "13 row 9: chief_worker with all three unset wants rc 1, got $rc"
rc=0; cw13 HIMMEL_CONSOLE_JUDGE=0 HIMMEL_CONSOLE_JUDGE_NOVERDICT=0 || rc=$?
[ "$rc" -eq 1 ] || fail "13 row 9: chief_worker with HIMMEL_CONSOLE_JUDGE=0 and the marker 0 wants rc 1, got $rc"
DQ13="$ROOT/dq13/verdicts"
rec12 "$DQ13" dsk6139a judge "**GO** for head \`$A12\`." 93; sign12 "$DQ13" dsk6139a judge
got=$(gg12 go_pr_qids "$DQ13" 93 "$A12")
[ "$got" = "0|" ] || fail "13 row 11: go_pr_qids lists no dsk qid at the head: $got"
rec12 "$DQ13" J judge "**GO** for head \`$A12\`." 93; sign12 "$DQ13" J judge
got=$(gg12 go_pr_qids "$DQ13" 93 "$A12")
[ "$got" = "0|J" ] || fail "13 row 11: a chief qid beside dsk6139a lists only the chief qid: $got"
TV13="$ROOT/tv13"; SC13=$(sc_scope "$SCP" "$SCC")
[ "$SC13" = "envuser/scoperepo" ] || fail "13 row 12 setup: the scope fixture resolves '$SC13'"
for q13 in dsk6139a J; do
    rec12 "$TV13/$SC13/verdicts" "$q13" judge "**GO** for head \`$A12\`." 93 "model: claude-opus-5-6"$'\n'"effort: high"; sign12 "$TV13/$SC13/verdicts" "$q13" judge "$SC13"
done
# shellcheck disable=SC2016  # $1.. expand in the inner bash
tv13() { ( cd "$SCC" && env -i HOME="$PINHOME" PATH="$PATH" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    bash -c '. "$1"; go_trust_verdict "$2" "$3" "$4" "$5" 93' _ "$GO_GATE_SRC" "$TV13" "$1" "$A12" "$SCP" ); }
rc=0; out=$(tv13 J) || rc=$?
[ "$rc" -eq 0 ] || fail "13 row 12 control: the signed chief qid's record is accepted (rc $rc: $out)"
rc=0; out=$(tv13 dsk6139a) || rc=$?
[ "$rc" -eq 2 ] || fail "13 row 12: go_trust_verdict refuses a signed dsk6139a GO, want rc 2, got $rc"
case "$out" in *"a dsk qid is the judge desk's and never merge trust"*) ;; *) fail "13 row 12: the refusal names the dsk reason: $out" ;; esac

H14="$ROOT/h14/verdicts"
hn14() {
    local o r=0
    o=$(HOME="$PINHOME" bash -c '. "$1"; shift; go_head_nogo "$@"' _ "$GO_GATE_SRC" "$H14" 93 "$NG" "$1" s) || r=$?  # read-sink-ok: sources the go-gate.sh under test
    printf '%s|%s' "$r" "$o"
}
k14() {
    rec12h "$H14" K "$1" "**NO-GO** for head \`$2\`." "$3" "nogo-cause: ${4:-ci}" "class: other" "${5:-93}"; sign12 "$H14" K "$1"
}
j14() {
    rec12h "$H14" "$1" "$2" "**GO** for head \`$B12\`." "$3" "$4" "$1 read K" "${5:-93}"
    [ "${6:-}" = nosign ] || sign12 "$H14" "$1" "$2"
}
got=$(hn14 "$B12"); [ "${got%%|*}" = 0 ] || fail "14 control: no verdict, no NO-GO: $got"
k14 judge "$B12" "$T2"; KS14=$(sha12 "$H14/K/judge.md")
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: a NO-GO at the head stands: $got"
case "$got" in *"verdict K holds a NO-GO"*) ;; *) fail "14: the refusal names the NO-GO qid: $got" ;; esac
j14 J real "$T3" "supersedes: K/judge:$KS14"
got=$(hn14 "$B12"); [ "$got" = "0|superseded K judge $B12 $T3" ] || fail "14: another qid's signed real GO at the head, newer than the NO-GO and naming it, supersedes it: $got"
j14 J real "$T3" ""
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: a newer signed real GO that names nothing does not supersede the NO-GO: $got"
j14 J real "$T2" "supersedes: K/judge:$KS14"
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: a GO stamped the same second as the NO-GO does not supersede it: $got"
j14 J real "$T3" "supersedes: K/judge:$KS14" 93 nosign
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: an unsigned newer GO does not supersede the NO-GO: $got"
j14 J real "$T3" "delta: no-op"$'\n'"delta-judged: $A12"$'\n'"supersedes: K/judge:$KS14"
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: a newer no-op GO does not supersede the NO-GO: $got"
rm -rf "$H14"; k14 judge "$B12" "$T2" defect
j14 J real "$T3" "supersedes: K/judge:$(sha12 "$H14/K/judge.md")"
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: a named defect NO-GO is never superseded: $got"
rm -rf "$H14"; k14 judge "$B12" "$T2"
got=$(hn14 "$A12"); [ "${got%%|*}" = 1 ] || fail "14: a NO-GO at a later head stands at the earlier head: $got"
rm -rf "$H14"; k14 judge "$A12" "$T2"
got=$(hn14 "$B12"); [ "${got%%|*}" = 0 ] || fail "14: a NO-GO at an earlier head is not this rule's (auto-go's standing_nogo reads it): $got"
rm -rf "$H14"; k14 judge "$B12" "$T2" ci 94
got=$(hn14 "$B12"); [ "${got%%|*}" = 0 ] || fail "14: a NO-GO for another PR does not hold this PR: $got"
rm -rf "$H14"; k14 judge "$B12" "$T2"; KS14=$(sha12 "$H14/K/judge.md")
j14 J other "$T3" "supersedes: K/judge:$KS14" 94
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: a newer signed GO for another PR at the head does not supersede this PR's NO-GO: $got"
j14 J mine "$T3" "supersedes: K/judge:$KS14"
got=$(hn14 "$B12"); [ "${got%%|*}" = 0 ] || fail "14: this PR's newer signed GO in the same qid, naming the NO-GO, still supersedes it: $got"
rm -rf "$H14"; k14 one "$B12" "$T1"; k14 two "$B12" "$T2"
j14 J real "2026-11-02T12:00:00Z" "supersedes: K/one:$(sha12 "$H14/K/one.md")"
j14 L real "$T3" "supersedes: K/two:$(sha12 "$H14/K/two.md")"
got=$(hn14 "$B12"); [ "${got%%|*}" = 0 ] || fail "14: two qids' GOs each naming one of K's NO-GOs supersede both: $got"
rm -rf "$H14/L"; j14 L real "$T3" "supersedes: K/two:$(sha12 "$H14/K/two.md")"
rm -rf "$H14/J"; j14 J real "2026-11-01T12:00:00Z" "supersedes: K/one:$(sha12 "$H14/K/one.md")"
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: the union is read at the oldest contributing GO stamp, so a record newer than it stands (fails closed): $got"
rm -rf "$H14"; k14 judge "$B12" "$T2"; KS14=$(sha12 "$H14/K/judge.md")
rec12h "$H14" J other "**GO** for head \`$B12\`." "$T3" "supersedes: K/judge:$KS14" "pr: 93" 94; sign12 "$H14" J other
got=$(hn14 "$B12"); [ "${got%%|*}" = 1 ] || fail "14: a pr: 93 line in another PR's GO evidence does not make that GO this PR's, so it never supersedes the NO-GO: $got"

S15="$ROOT/p15"; AT15=2027-01-15T08:00:00Z; EP15=1800000000; NOW15=1800000120
pend15() {
    mkdir -p "$S15/judge-pending"
    printf 'qid: %s\npr: %s\nhead: %s\ndispatched-at: %s\ndispatched-epoch: %s\nspec: %s\n' \
        "$1" "$2" "$3" "$AT15" "$EP15" "$S15/spec $1.json" > "$S15/judge-pending/${4:-$2.$3.$1}"
}
jp15() { gg12 go_judge_pending "$S15" 93 "$A12" "$NOW15"; }
OPEN15="0|qp $AT15 120 $S15/spec qp.json"

rm -rf "$S15"; got=$(jp15)
[ "$got" = "0|" ] || fail "15 P1: no judge-pending/ prints nothing, rc 0: $got"
pend15 qp 93 "$A12"; got=$(jp15)
[ "$got" = "$OPEN15" ] || fail "15 P2: a marker with no verdict prints its qid, stamp, age and spec: $got"
for v in "**GO** for head \`$A12\`." "**GO** for head \`$A12\`" "**NO-GO** for head \`$A12\`."; do
    rm -rf "$S15/verdicts"; rec12h "$S15/verdicts" qp judge "$v" 2027-01-15T08:01:00Z "" e
    got=$(jp15); [ "$got" = "0|" ] || fail "15 P3: '$v' written after the dispatch answers the marker: $got"
done
rm -rf "$S15/verdicts"; rec12h "$S15/verdicts" qp judge "**GO** for head \`$A12\`." "$AT15" "" e
got=$(jp15); [ "$got" = "$OPEN15" ] || fail "15 P3: a GO written in the dispatch's own second does not answer the marker: $got"
p4_15() {
    rm -rf "$S15/verdicts"; rec12h "$S15/verdicts" qp judge "**GO** for head \`$5\`." "$2" "$3" e "$4"
    got=$(jp15); [ "$got" = "$OPEN15" ] || fail "15 P4: $1 does not answer the marker: $got"
}
p4_15 "a GO written before the dispatch" 2027-01-15T07:59:59Z "" 93 "$A12"
p4_15 "a GO with no written-at" - "" 93 "$A12"
p4_15 "a delta: no-op GO" 2027-01-15T08:01:00Z "delta: no-op" 93 "$A12"
p4_15 "a GO of another PR" 2027-01-15T08:01:00Z "" 94 "$A12"
p4_15 "a GO for another head" 2027-01-15T08:01:00Z "" 93 "$B12"
rm -rf "$S15"; mkdir -p "$ROOT/p15real" "$S15"; ln -s "$ROOT/p15real" "$S15/judge-pending"
got=$(jp15); [ "${got%%|*}" = 2 ] || fail "15 P5: a symlinked judge-pending/ is rc 2: $got"
rm -rf "$S15"; pend15 qp 93 "$A12" real; ln -s real "$S15/judge-pending/93.$A12.qp"
got=$(jp15); [ "${got%%|*}" = 2 ] || fail "15 P5: a symlinked marker is rc 2: $got"
rm -rf "$S15"; pend15 qp 93 "$A12"; grep -v '^spec: ' "$S15/judge-pending/93.$A12.qp" > "$S15/cut"; mv "$S15/cut" "$S15/judge-pending/93.$A12.qp"
got=$(jp15); [ "${got%%|*}" = 2 ] || fail "15 P5: a marker missing a line is rc 2: $got"
rm -rf "$S15"; pend15 qx 93 "$A12" "93.$A12.qp"
got=$(jp15); [ "${got%%|*}" = 2 ] || fail "15 P5: a marker whose qid disagrees with its name is rc 2: $got"
rm -rf "$S15"; EP15=18e8; pend15 qp 93 "$A12"; EP15=1800000000
got=$(jp15); [ "${got%%|*}" = 2 ] || fail "15 P5: a dispatched-epoch that is not all digits is rc 2: $got"
rm -rf "$S15"; mkdir -p "$S15"; chmod 000 "$S15" || fail "15 P5: chmod 000 failed"
if [ -x "$S15" ]; then echo "SKIP 15 P5: running as root, an unsearchable dir cannot be made"
else got=$(jp15); [ "${got%%|*}" = 2 ] || fail "15 P5: a scope dir that cannot be searched is rc 2, never read as no marker: $got"; fi
chmod 700 "$S15"
rm -rf "$S15"; pend15 qp 94 "$A12"; pend15 qp 93 "$B12"; pend15 qp 93 "$A12" ".93.$A12.qp.x1y2"
got=$(jp15); [ "$got" = "0|" ] || fail "15 P6: another PR's marker, another head's and a dot-prefixed temp file are never read: $got"

(
T="$ROOT/s16"
# shellcheck disable=SC2030  # this subshell keeps its own HOME, root and slug
export HOME="$T/home" HANDOVER_DIR="$T/root" USER_SLUG=u GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset HIMMEL_BUCKET_DIR HIMMEL_CONSOLE_LEG
mkdir -p "$HOME/.config/himmel" "$HANDOVER_DIR" "$T/fx/scripts/ci" "$T/fx/docs"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$HOME/.config/himmel/go-hmac.key"
A="$T/fx"
g() { git -C "$A" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
g init -q
printf '^scripts/ci/\n' > "$A/scripts/ci/ci-trust-paths.txt"; g add -A; g commit -qm base
c() { printf '%s\n' "$1" >> "$A/docs/$1.md"; g add -A; g commit -qm "$1"; g rev-parse HEAD; }
mg() { g merge -q --no-ff -m merge-main "$1" && g rev-parse HEAD; }
g checkout -q -b mainline; M1=$(c m1); M2=$(c m2); M3=$(c m3); M4=$(c m4); g checkout -q -; mkdir -p "$A/docs"
g update-ref refs/remotes/origin/main "$M4"
J=$(c j); X=$(mg "$M1"); Z=$(mg "$M2"); Y=$(mg "$M3"); W=$(mg "$M4")
g checkout -q -b side "$J"; O=$(c o)
: > "$A/.git/cr-critic-scores.jsonl"
MISS=$(printf 'deadbeef%.0s' 1 2 3 4 5)
# shellcheck source=/dev/null
. "$GO_GATE_SRC"
SC=$(go_verdict_scope "$A") || { echo "no scope"; exit 2; }
S="$HANDOVER_DIR/$SC"; V="$S/verdicts"
EP=1800000000; AT=2027-01-15T08:00:00Z; NOW=1800000060
fresh() { rm -rf "$S"; mkdir -p "$S"; }
mark() { mkdir -p "$S/judge-pending"; printf 'qid: %s\npr: %s\nhead: %s\ndispatched-at: %s\ndispatched-epoch: %s\nspec: /s/%s.json\n' "$1" "${3:-77}" "$2" "$AT" "$EP" "$1" > "$S/judge-pending/${3:-77}.$2.$1"; }
v() {
    local f="$V/$1/${8:-judge-$1}.md"; mkdir -p "$V/$1"
    # shellcheck disable=SC2016  # literal backticks in the verdict line
    printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\nmodel: claude-opus-5-6\neffort: high\n%s\nreason\n\n## Evidence checked\n\ne\n' "$1" "${4:-2027-01-15T08:01:00Z}" "$2" "$3" "${6:-77}" "${7:+$7$'\n'}" > "$f"
    # read-sink-ok: this helper just wrote the verdict under the test root
    [ "${5:-}" = nosign ] || printf 'mac: %s\n' "$(go_verdict_mac "$SC" "$1" "${8:-judge-$1}" < "$f")" >> "$f"
}
noop() {
    local d=$'delta: no-op\ndelta-judged: '"$2"$'\ndelta-class: none'
    if g rev-parse -q --verify "$3^2" >/dev/null; then d+=$'\ndelta-main: '"$(g rev-parse "$3^2")"; fi
    v "$1" GO "$3" "" "" 77 "$d" "delta-noop-$3"
}
row() {
    local n="$1" w="$2" t="$3" o r=0; shift 3
    o=$("$@" 2>&1) || r=$?
    [ "$r" = "$w" ] && { [ "$t" = - ] || [[ $o == *"$t"* ]]; } || fail "16 $n: rc $r want $w: $o"
}
pend() { go_judge_pending_holds "$HANDOVER_DIR" "$SC" 77 "$A" "${1:-$Y}" "$A" "$NOW"; }
nogo() { go_earlier_nogo "$HANDOVER_DIR" "$SC" 77 "$A" "${1:-$Y}" "$A"; }

tv() { go_trust_verdict "$HANDOVER_DIR" "$1" "$2" "$A" 77 "" "$A"; }
cv() { go_noop_carry "$V" "$1" 77 "$A" "$2" "$HANDOVER_DIR" "$A" ""; }
fresh; v qj GO "$J"; row "C0a control: the real GO is valid" 0 "" tv qj "$J"
fresh; v qj GO "$J"; noop qj "$J" "$Z"; row "C0b control: the carry is valid" 0 "" cv qj "$Z"; row "C0c control: the carried GO is valid" 0 "" tv qj "$Z"
fresh; row "L0 no marker" 0 "" pend
fresh; mark qx "$X"; row "L1 ancestor marker, no GO holds" 1 "$X qx" pend
fresh; mark qx "$X"; v qg GO "$Z"; row "L2 real GO between covers" 0 "" pend
fresh; mark qx "$X"; v qg GO "$Y"; row "L3 real GO at the head covers" 0 "" pend
fresh; mark qx "$X"; v qg GO "$J"; row "L4 GO before the marker head does not cover" 1 "$X qx" pend
fresh; mark qx "$X"; v qg GO "$X"; row "L5 another qid's GO at the marker head does not cover" 1 "$X qx" pend
fresh; mark qx "$X"; v qg GO "$W"; row "L6 GO at a head after Y does not cover" 1 "$X qx" pend
fresh; mark qx "$X"; v qg GO "$Z" "" nosign; row "L7 unsigned GO does not cover" 1 "$X qx" pend
fresh; mark qx "$X"; v qj GO "$J"; noop qj "$J" "$Z"; row "L8 no-op carry from before X does not cover" 1 "$X qx" pend
fresh; mark qx "$X"; v qj GO "$J"; noop qj "$J" "$Y"; row "L8b no-op carry at the head does not cover" 1 "$X qx" pend
fresh; mark qx "$X"; v qx GO "$X"; row "L9 own GO answers" 0 "" pend
fresh; mark qx "$X"; v qx NO-GO "$X"; row "L10 own NO-GO answers" 0 "" pend
fresh; mark qo "$O"; row "L11 orphaned marker holds" 1 "$O qo" pend
fresh; mark qo "$O"; v qg GO "$Y"; row "L12 orphan: GO at the head clears" 0 "" pend
fresh; mark qo "$O"; v qg GO "$Z"; row "L13 orphan: GO between does not clear" 1 "$O qo" pend
fresh; mark qm "$MISS"; row "L14 marker at a missing commit holds" 1 "$MISS qm" pend
fresh; mark qx "$X" 78; row "L15 another PR's marker" 0 "" pend
fresh; mark qx "$X"; NOW=1800090000; row "L16 a day-old marker still holds" 1 "$X qx" pend; NOW=1800000060
fresh; mark qx "$X"; : > "$S/judge-pending/77.$Z.qb"; row "L17 malformed marker at another head" 2 "does not parse" pend
fresh; v K NO-GO "$X"; row "N1 ancestor NO-GO, no GO refuses" 1 "verdict K holds a NO-GO for the earlier head ${X:0:8}" nogo
fresh; v K NO-GO "$X"; v qg GO "$Z"; row "N2 GO between covers" 0 "" nogo
fresh; v K NO-GO "$X"; v qg GO "$Y"; row "N3 GO at the head covers" 0 "" nogo
fresh; v K NO-GO "$X"; v qg GO "$J"; row "N4 GO before X does not cover" 1 "verdict K" nogo
fresh; v K NO-GO "$X"; v qg GO "$X"; row "N5 GO at X does not cover" 1 "verdict K" nogo
fresh; v K NO-GO "$O"; row "N6 orphan NO-GO refuses" 1 "verdict K" nogo
fresh; v K NO-GO "$O"; v qg GO "$Y"; row "N7 orphan NO-GO, GO at the head" 0 "" nogo
fresh; v K NO-GO "$X"; v qg GO "$Z" "" nosign; row "N8 unsigned GO does not cover" 1 "verdict K" nogo
fresh; v K NO-GO "$O"; v qg GO "$X"; noop qg "$X" "$Y"; row "N9 valid carry at the head passes" 0 "" nogo
fresh; v K NO-GO "$X"; v qj GO "$J"; noop qj "$J" "$Y"; row "N10 carry over the NO-GO refuses" 1 "verdict K" nogo
fresh; v K NO-GO "$X" "" "" 78; row "N11 another PR's NO-GO" 0 "" nogo
fresh; v K MAYBE "$X"; row "N12 unparsed verdict" 2 - nogo
fresh; v K NO-GO "$X"; row "B1 base: go_nogo_after ignores the ancestor NO-GO" 0 "" go_nogo_after "$V" 77 "$A" "$Y"
fresh; mark qx "$X"; row "B2 base: go_judge_pending ignores the ancestor marker" 0 "" go_judge_pending "$S" 77 "$Y" "$NOW"
vb() {
    local f="$V/$1/branch-$1.md"; mkdir -p "$V/$1"
    # shellcheck disable=SC2016  # literal backticks in the verdict line
    printf '# VERDICT %s - judge\n\nwritten-at: 2027-01-15T08:01:00Z\n\n## Verdict\n\n**GO** for head `%s`.\n\nbranch: feat/x\nmodel: claude-opus-5-6\neffort: high\n\nreason\n' "$1" "$2" > "$f"
    # read-sink-ok: this helper just wrote the verdict under the test root
    printf 'mac: %s\n' "$(go_verdict_mac "$SC" "$1" "branch-$1" < "$f")" >> "$f"
}
vq() {
    local q="${2:-K}"; local f="$V/$q/judge-$q.md"; mkdir -p "$V/$q"
    # shellcheck disable=SC2016  # literal backticks in the verdict line
    printf '# VERDICT K - judge\n\nwritten-at: 2027-01-15T08:01:00Z\n\n## Verdict\n\n**NO-GO** for head `%s`.\n\npr: 78\nmodel: claude-opus-5-6\neffort: high\n\nreason\n\npr: 77\n' "$1" > "$f"
    # read-sink-ok: this helper just wrote the verdict under the test root
    printf 'mac: %s\n' "$(go_verdict_mac "$SC" "$q" "judge-$q" < "$f")" >> "$f"
}
both() {
    nogo && go_head_nogo "$V" 77 "$A" "$Y" "$SC"
}
badreal() { grep() { [ "$*" != "-qE ^(delta: no-op|bound-from: )" ] || return 2; command grep "$@"; }; "$@"; }
pair() { go_nogo_pair "$HANDOVER_DIR" "$SC" 77 "$A" "$Y" "$A"; }
badgrep() { grep() { [ "$*" != "-qxF -e pr: 77" ] || return 2; command grep "$@"; }; "$@"; }
envd() { local -x "$1=$2"; shift 2; "$@"; }
LATE=2027-01-15T09:00:00Z
fresh; mark qx "$X"; v qj GO "$J"; noop qj "$J" "$Z"; row "C2 control: the carry verifier accepts it with that grep failing" 0 "" badreal tv qj "$Z"
row "L8c L8 with the grep that sets carries aside failing" 2 "cannot tell whether the GO of qj for head ${Z:0:8}" badreal pend
fresh; mark qx "$X"; v qj GO "$J"; noop qj "$J" "$Y"; row "C3 control: the same at the head" 0 "" badreal tv qj "$Y"
row "L8d L8b with that grep failing" 2 "cannot tell whether the GO of qj for head ${Y:0:8}" badreal pend
badown() { grep() { [ "$*" != "-qx delta: no-op" ] || return 2; command grep "$@"; }; "$@"; }
fresh; mark qj "$X"; v qj GO "$J"; noop qj "$J" "$X"; row "C4 control: the carry in the marker's own qid is valid" 0 "" tv qj "$X"
row "L8e a carry in the marker's own qid does not answer it, own matcher failing" 1 "$X qj" badown pend
row "L8g the same with no failure" 1 "$X qj" pend
fresh; mark qj "$Y"; v qj GO "$J"; noop qj "$J" "$Y"; row "L8f the same at the head" 1 "$Y qj" badown pend
fresh; mark qj "$X"; v qj GO "$X"; row "L8h a real later verdict still answers it" 0 "" badown pend
fresh; mark qx "$X"; v qg GO "$Z"; row "L2b a real GO between still covers with that grep failing" 0 "" badreal pend
fresh; mark qx "$X"; v qg GO "$Y"; row "L3b a real GO at the head still covers with that grep failing" 0 "" badreal pend
fresh; v qj GO "$J"; noop qj "$J" "$Y"; vb qj "$Y"; row "C1 control: trust accepts carry + branch GO" 0 "" tv qj "$Y"
mark qx "$X"; row "L18 carry + branch-only GO at the head holds" 1 "$X qx" pend
fresh; mark qx "$X"; v qj GO "$J"; noop qj "$J" "$Z"; vb qj "$Z"; row "L19 carry + branch-only GO between holds" 1 "$X qx" pend
fresh; mark qx "$X"; v qj GO "$J"; noop qj "$J" "$Y"; vb qj "$Y"; v qj GO "$Y" "" "" 77 "" real-qj; row "L20 plus a real PR GO at the head clears" 0 "" pend
fresh; vq "$X"; row "N13 another PR's NO-GO quoting this PR" 0 "" nogo
fresh; v K NO-GO "$X"; row "N23 the header matcher fails" 2 "cannot read the verdict" badgrep nogo
fresh; vq "$Y"; row "N14 exact-head veto still reads a quoted record" 1 "NO-GO" both
fresh; v qg GO "$Z"; v K NO-GO "$X" "$LATE"; row "N15 NO-GO at X written after the covering GO" 0 "" both
fresh; v qg GO "$Y"; v K NO-GO "$O" "$LATE"; row "N16 orphan NO-GO written after the head GO" 0 "" both
SD="$T/side"; sg() { git -C "$SD" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
git clone -q "$A" "$SD"; sg checkout -q "$J"; echo q > "$SD/q"; sg add q; sg commit -qm q; Q=$(sg rev-parse HEAD)
fresh; v qg GO "$Y"; v K NO-GO "$Q"; row "N17 NO-GO at a missing commit, GO at the head" 2 "cannot tell whether" both
g fetch -q "$SD" "$Q"; row "N18 same records after the fetch" 0 "" both
printf '%s %s %s\n' "$Z" "$X" "$O" > "$T/graft"; mkdir -p "$T/noobj"
fresh; mark qo "$O"; v qg GO "$Z"; row "E1 graft file cannot make an orphan covered" 1 "$O qo" envd GIT_GRAFT_FILE "$T/graft" pend
fresh; mark qx "$X"; v qg GO "$Z"; row "E2 foreign object directory cannot uncover" 0 "" envd GIT_OBJECT_DIRECTORY "$T/noobj" pend
row "E3 foreign GIT_DIR cannot uncover" 0 "" envd GIT_DIR "$T/noobj" pend
fresh; v K NO-GO "$O"; v qg GO "$Z"; row "E4 graft file, NO-GO rule" 1 "verdict K" envd GIT_GRAFT_FILE "$T/graft" nogo
fresh; mark qy "$Y"; row "L21 marker at the current head holds" 1 "$Y qy" pend
fresh; mark qy "$Y"; v qg GO "$Y"; row "L22 another qid's GO at the head does not clear it" 1 "$Y qy" pend
fresh; v K NO-GO "$MISS"; v qg GO "$Y"; row "N19 earlier rule alone, missing commit, GO at the head" 2 "cannot tell whether" nogo
fresh; v K NO-GO "$W"; v qg GO "$Y"; row "N20 earlier rule alone, NO-GO after the head" 1 "after the judged head" nogo
mkdir -p "$T/shim"; RG=$(command -v git)
printf '#!/usr/bin/env bash\ncase "$*" in *"merge-base --is-ancestor %s %s") [ ! -d "%s" ] || { cp -R "%s"/. "%s"/; rm -rf "%s"; } ;; esac\nexec "%s" "$@"\n' "$Y" "$X" "$T/land" "$T/land" "$V" "$T/land" "$RG" > "$T/shim/git"; chmod +x "$T/shim/git"
landing() {
    fresh; v zz NO-GO "$1"; mv "$V" "$T/land"; v K NO-GO "$X"; v qg GO "${5:-$Y}"
    row "$2" "$3" "$4" envd PATH "$T/shim:$PATH" "${6:-both}"
    [ ! -d "$T/land" ] || { fail "16 $2: the record never landed"; rm -rf "$T/land"; }
}
landing "$Y" "N21 NO-GO at the head lands between the two rules" 1 "at or after"
landing "$MISS" "N22 NO-GO at a missing commit lands between the two rules" 2 "cannot tell whether"
landing "$Z" "N24 NO-GO at the covering head lands during the earlier rule" 1 "verdict zz holds a NO-GO for the earlier head ${Z:0:8}" "$Z" pair
landing "$Y" "N21b N21 through the pair" 1 "at or after" "$Y" pair
fresh; v K NO-GO "$X"; v qg GO "$Z"; row "N25 a covered NO-GO passes the pair" 0 "" pair
mkdir -p "$T/shim2"
# shellcheck disable=SC2016  # the stub expands these itself
printf '#!/usr/bin/env bash\ncase "$*" in *"merge-base --is-ancestor %s %s") printf "%%b" "$SHIM_ADD" >> "%s/K/judge-K.md"; echo ran >> "%s/shim2.ran" ;; esac\nexec "%s" "$@"\n' "$Y" "$X" "$V" "$T" "$RG" > "$T/shim2/git"; chmod +x "$T/shim2/git"
unsettled() {
    fresh; v K NO-GO "$X"; v "$2" GO "$Z"; rm -f "$T/shim2.ran"
    SHIM_ADD=$3 row "$1" 2 "kept changing" envd PATH "$T/shim2:$PATH" pair
    [ -s "$T/shim2.ran" ] || fail "16 $1: the stub never added to K"
}
export SHIM_ADD
unsettled "N26 records that never settle, K not last" qg 'more evidence\n'
unsettled "N26b the same, K last" J 'more evidence\n'
unsettled "N26c only newlines are added, K last" J '\n'
fresh; v K NO-GO "$X"; v J GO "$Z"; row "N25b stable records, K last" 0 "" pair
fresh; mark qb "$X"; v qb GO "$X" "" "" 77 "bound-from: branch-qb.md"
row "L23 a bound branch GO does not answer the marker, read at X" 1 "$X qb" pend "$X"
row "L23b the same read from Y" 1 "$X qb" pend
latebad() { eval "real_$(declare -f go_trust_verdict)"; go_trust_verdict() { local r=0; real_go_trust_verdict "$@" || r=$?; [ "$r$3" != "0$LH" ] || [ ! -f "$T/late.md" ] || mv "$T/late.md" "$V/qj/late.md"; return "$r"; }; "$@"; }
late() { LH=$2; fresh; mark qx "$X"; v qj GO "$2" "" "" 77 "provider: openai" late; mv "$V/qj/late.md" "$T/late.md"; v qj GO "$J"; noop qj "$J" "$2"; row "$1" 1 "$X qx" latebad pend; [ -f "$V/qj/late.md" ] || fail "16 $1: the record never landed"; row "$1c" 1 "$X qx" pend; }; badprov() { grep() { [ "$*" != "-q ^provider:" ] || return 2; command grep "$@"; }; "$@"; }; prov() { fresh; mark qx "$X"; v qj GO "$2" "" "" 77 "provider: openai" late; row "$1" 1 "$X qx" badprov pend; }; veto() { LH=$2; fresh; mark qx "$X"; v qj NO-GO "$2" "" "" 77 "" late; mv "$V/qj/late.md" "$T/late.md"; v qj GO "$2"; row "$1" 2 "the verdicts of qj changed while they were read" latebad pend; [ -f "$V/qj/late.md" ] || fail "16 $1: the record never landed"; }
away() { eval "real_$(declare -f go_trust_verdict)"; go_trust_verdict() { local r=0; mv "$V/qj/late.md" "$T/late.md" 2>/dev/null; real_go_trust_verdict "$@" || r=$?; mv "$T/late.md" "$V/qj/late.md" 2>/dev/null; return "$r"; }; "$@"; }; gone() { fresh; mark qx "$X"; v qj GO "$2" "" "" 77 "provider: openai" late; v qj GO "$J"; noop qj "$J" "$2"; row "$1" 1 "$X qx" away pend; [ -f "$V/qj/late.md" ] || fail "16 $1: the record is not back"; }; landtwo() { eval "real_$(declare -f go_trust_verdict)"; go_trust_verdict() { local r=0; real_go_trust_verdict "$@" || r=$?; [ "$r$3" != "0$LH" ] || [ ! -f "$T/late.md" ] || { mv "$T/late.md" "$V/qj/late.md"; mv "$T/yes.md" "$V/qj/yes.md"; }; return "$r"; }; "$@"; }; both2() { LH=$2; fresh; mark qx "$X"; v qj GO "$2" "" "" 77 "" yes; mv "$V/qj/yes.md" "$T/yes.md"; v qj NO-GO "$2" "" "" 77 "" late; mv "$V/qj/late.md" "$T/late.md"; v qj GO "$J"; noop qj "$J" "$2"; row "$1" 1 "$X qx" landtwo pend; [ -f "$V/qj/yes.md" ] || fail "16 $1: the records never landed"; }; nine() { local p=$J h; local Y=$2; fresh; mark qx "$N8"; v K NO-GO "$N8"; v qj GO "$J" "" "" 77 "delta-scope: src/a.txt" old; v qj GO "$J"; for h in $NCH; do noop qj "$p" "$h"; p=$h; done; v qj GO "$N9" "" "" 77 "" own; row "$1" 0 "" pend; row "$1b" 0 "" pair; }; g checkout -q -b nine "$J"; NCH=""; for h in 1 2 3 4 5 6 7 8 9; do N8=${N9:-}; N9=$(c "n$h"); NCH="$NCH $N9"; done; N10=$(c n10)
mixed() { fresh; mark qx "$X"; v K NO-GO "$X"; v qj GO "$J" "" "" 77 "delta-scope: src/a.txt" old; v qj GO "$J"; noop qj "$J" "$2"; v qj GO "$2"; row "$1" 0 "" pend; row "$1b" 0 "" pair; }; ruled() { fresh; v K NO-GO "$X" "" "" 77 "nogo-cause: authority"; v qg GO "$X" 2027-01-15T08:02:00Z "" 77 "supersedes: K/judge-K:$(go_record_sha256 < "$V/K/judge-K.md")"$'\n'"ruling: 900"; noop qg "$X" "$Y"; mkdir -p "$S/specs/decisions"; printf '{"id": 900, "status": "%s", "tickets": ["T-1"], "replaces": []}\n' "$3" > "$S/specs/decisions/rulings-in-force.jsonl"; printf '#!/bin/sh\necho "[T-1] t"\n' > "$T/gh"; chmod +x "$T/gh"; row "$1" "$2" "$4" envd GH "$T/gh" pair; }; badtmp() { mktemp() { [ "$*" != "-d -t go-copy.XXXXXX" ] || return 1; command mktemp "$@"; }; "$@" 2>/dev/null; }
gone L25 "$Y"
gone L25b "$Z"
late L24 "$Y"
late L24b "$Z"
prov L26 "$Y"
prov L26b "$Z"
veto L27 "$Y"
veto L27b "$Z"
both2 L28 "$Y"
both2 L28b "$Z"
mixed N28 "$Y"
mixed N28c "$Z"
ruled N30 0 in-force ""
ruled N30b 1 withdrawn "verdict K holds a NO-GO for the earlier head"
fresh; mark qx "$X"; v qg GO "$Z"; row L29 2 "cannot set up a private copy" badtmp pend
nine N29 "$N9"
nine N29c "$N10"
badscope() { grep() { [ "$*" != "-qE ^delta-(scope|from): " ] || return 2; command grep "$@"; }; "$@"; }
for h in "$Z" "$Y"; do
    n=N27; [ "$h" = "$Z" ] || n=N27b
    fresh; v K NO-GO "$X"; v J GO "$h" "" "" 77 "delta-scope: src/a.txt"
    row "$n a scope-only GO covers nothing, its grep failing" 1 "verdict K holds a NO-GO for the earlier head ${X:0:8}" badscope pair
done
fresh; v K NO-GO "$O"; v qg GO "$X" "" "" 77 "delta-from: $J"; noop qg "$X" "$Y"
row "N27c a carry resting on a scope-only GO, its grep failing" 1 "verdict K holds a NO-GO for the earlier head ${O:0:8}" badscope pair
fresh; v K NO-GO "$X"; v J GO "$Z"; v J GO "$J" "" "" 77 "delta-scope: src/a.txt" old
row "N27d a scope record at another head leaves the real GO alone" 0 "" pair
printf '%s\n' "$X" > "$T/graft2"
fresh; v K NO-GO "$X"; v qj GO "$J"; noop qj "$J" "$Y"; row "E5 N10 under a graft file that cuts X from J" 1 "verdict K" envd GIT_GRAFT_FILE "$T/graft2" nogo
fresh; v K NO-GO "$O"; v qg GO "$X"; noop qg "$X" "$Y"; vq "$Z" K2; row "N9b quoted NO-GO between carry root and head voids the carry" 1 "verdict K " nogo
v qr GO "$Y"; row "N9c N9b plus a real GO at the head" 0 "" nogo
exit "$FAIL"
) || FAIL=1

CTH="$ROOT/ct-home"; mkdir -p "$CTH/.config/himmel" "$ROOT/ct-root/.locks/go"
printf '%s\n' 0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef > "$CTH/.config/himmel/go-hmac.key"
CTSHA=0123456789abcdef0123456789abcdef01234567
ct_lib() { HOME="$CTH" bash -c 'unset -f go_mac go_msg_mac _go_gate_verify go_gate_contract 2>/dev/null || true; . "$1"; shift; "$@"' _ "$GO_GATE_SRC" "$@"; }  # read-sink-ok: test helper sources repo go-gate.sh under temp HOME
ct_hmac() { printf '%s' "$1" | openssl dgst -sha256 -mac HMAC -macopt "hexkey:$(cat "$CTH/.config/himmel/go-hmac.key")" | awk '{print $NF}'; }
[ "$(ct_lib go_mac 92 "$CTSHA" o/r "" yes)" = "$(ct_hmac "himmel-go-ct-v1|o/r|92|$CTSHA|yes")" ] || fail "ct-1: go_mac with a contract is not HMAC over himmel-go-ct-v1|<nwo>|<pr>|<head>|<contract>"
[ "$(ct_lib go_mac 92 "$CTSHA" o/r rev-1 no)" = "$(ct_hmac "himmel-go-ct-trust-v1|o/r|92|$CTSHA|rev-1|no")" ] || fail "ct-2: go_mac with trust and a contract is not HMAC over himmel-go-ct-trust-v1|..."
[ "$(ct_lib go_mac 92 "$CTSHA" o/r "" yes)" != "$(ct_lib go_mac 92 "$CTSHA" o/r "")" ] || fail "ct-3: a contract does not change the mac"
[ "$(ct_lib go_mac 92 "$CTSHA" o/r "" yes)" != "$(ct_lib go_mac 92 "$CTSHA" o/r "" no)" ] || fail "ct-3: yes and no sign to the same mac"
[ "$(ct_lib go_mac br-x "$CTSHA" o/r "" yes)" = "$(ct_lib go_mac br-x "$CTSHA" o/r "")" ] || fail "ct-4: a br-* GO is not exempt from the contract"
ct_lib go_mac 92 "$CTSHA" o/r "" maybe >/dev/null 2>&1 && fail "ct-5: go_mac signed a contract that is neither yes nor no"
ct_go() { printf 'pr=92\nhead=%s\n%smac=%s\n' "$CTSHA" "$2" "$1" > "$ROOT/ct-root/.locks/go/92.$CTSHA"; }
ct_verify() { ct_lib _go_gate_verify 92 "$CTSHA" "$ROOT/ct-root" o/r >/dev/null 2>&1; }
ct_read() { ct_lib go_gate_contract 92 "$CTSHA" "$ROOT/ct-root" o/r 2>/dev/null; }
ct_go "$(ct_lib go_mac 92 "$CTSHA" o/r "" yes)" $'contract=yes\n'
ct_verify || fail "ct-6: a contract=yes GO under the ct domain does not verify"
[ "$(ct_read)" = yes ] || fail "ct-6: go_gate_contract does not read yes"
ct_go "$(ct_lib go_mac 92 "$CTSHA" o/r "" yes)" $'contract=no\n'
! ct_verify || fail "ct-7: a GO whose contract line was flipped verifies"
[ -z "$(ct_read)" ] || fail "ct-7: go_gate_contract reads a flipped contract"
ct_go "$(ct_lib go_mac 92 "$CTSHA" o/r "" yes)" ""
! ct_verify || fail "ct-8: a ct mac with the contract line stripped verifies"
ct_go "$(ct_lib go_mac 92 "$CTSHA" o/r "")" $'contract=yes\n'
! ct_verify || fail "ct-9: a v2 mac with an added contract line verifies"
ct_go "$(ct_lib go_mac 92 "$CTSHA" o/r "")" ""
ct_verify || fail "ct-10: a legacy v2 GO no longer verifies"
[ "$(ct_read)" = legacy ] || fail "ct-10: go_gate_contract does not read legacy"
ct_go "$(ct_lib go_mac 92 "$CTSHA" o/r "" yes)" $'contract=maybe\n'
! ct_verify || fail "ct-11: a GO with a contract that is neither yes nor no verifies"

AT=$(mktemp -d "$ROOT/go-gate-agy.XXXXXX") || exit 1
trap 'rm -rf "$ROOT" "$AT"' EXIT
FIX="$AT/fix"
bash "$HERE/fixtures/agy-lane/gen.sh" "$FIX" || fail "agy-fixture: gen.sh could not build the fixture trees"
CHIEF_HEX=1a5045050284d6c5bb3f3e1d80827a0b8b7183357b6a28544549bb59804fdbae
WORKER_HEX=ac0a3dfd6dddb20962cecff6ee5fe65e19d3923be20e52c5ab52ff877f7e4c32

# shellcheck disable=SC1090  # the sourced path is a variable
role_at() { ( . "${1:-$GO_GATE_SRC}" 2>/dev/null && _go_agy_role_at "$2" "$3" ) 2>/dev/null; }  # read-sink-ok: test helper sources the repo go-gate.sh (or a mutant of it) and walks a fixture /proc root under the test temp dir

SH="$AT/shift"; mkdir -p "$SH/100" "$SH/1"
printf 'Name:\tbash\nUmask:\t0022\nState:\tS (sleeping)\nTgid:\t100\nNgid:\t0\nPid:\t100\nPPid:\t1\nTracerPid:\t0\n' > "$SH/100/status"
printf 'Name:\tsystemd\nState:\tS (sleeping)\nPid:\t1\nPPid:\t0\n' > "$SH/1/status"
printf 'bash\n' > "$SH/100/comm"; printf 'systemd\n' > "$SH/1/comm"
flip_role_at() {
    # shellcheck disable=SC1090  # the sourced path is a variable
    ( . "$1" 2>/dev/null || exit 9  # read-sink-ok: sources the repo go-gate.sh (or the saved pre-fix copy) named by this suite
      FLIP=0
      # shellcheck disable=SC2329,SC2162  # invoked by the sourced function through the shadow; the caller's own flags pass through
      read() {
          if [ "$FLIP" = 0 ]; then FLIP=1; sed 's/S (sleeping)/R (running)/' "$SH/100/status" > "$SH/100/s.tmp"
          else FLIP=0; sed 's/R (running)/S (sleeping)/' "$SH/100/status" > "$SH/100/s.tmp"; fi
          cat "$SH/100/s.tmp" > "$SH/100/status"
          builtin read "$@"
      }
      _go_agy_role_at "$SH" 100 ) 2>/dev/null
}
[ "$(flip_role_at "$GO_GATE_SRC")" = none ] || fail "agy-flip: a State width flip between reads makes a plain tree answer '$(flip_role_at "$GO_GATE_SRC")', want none"
printf 'Name:\tbash\nUmask:\t0022\nState:\tS (sleeping)\nTgid:\t100\nNgid:\t0\nPid:\t100\nPPid:\t1\nTracerPid:\t0\n' > "$SH/100/status"
old_ppid() {
    ( FLIP=0
      # shellcheck disable=SC2329,SC2162  # invoked by the loop below through the shadow; the caller's own flags pass through
      read() {
          if [ "$FLIP" = 0 ]; then FLIP=1; sed 's/S (sleeping)/R (running)/' "$SH/100/status" > "$SH/100/s.tmp"
          else FLIP=0; sed 's/R (running)/S (sleeping)/' "$SH/100/status" > "$SH/100/s.tmp"; fi
          cat "$SH/100/s.tmp" > "$SH/100/status"
          builtin read "$@"
      }
      pp=""
      while IFS= read -r line; do case "$line" in PPid:*) pp="${line#PPid:}" ;; esac; done < "$SH/100/status"
      printf '%s' "$pp" ) 2>/dev/null
}
[ -z "$(old_ppid)" ] || fail "agy-flip-control: the per-line read loop no longer loses PPid under a State flip, so agy-flip proves nothing"

while IFS=$'\t' read -r c start want _nearest; do
    [ "$c" = case ] && continue
    [ -n "$c" ] || continue
    got=$(role_at "$GO_GATE_SRC" "$FIX/$c" "$start")
    [ "$got" = "$want" ] || fail "agy-fixture $c: _go_agy_role_at is '$got', want '$want'"
done < "$FIX/cases.tsv"

mkdir -p "$AT/bin" "$AT/home/$WORKER_HEX" "$AT/home/$CHIEF_HEX"
stand_in_program "$(command -v bash)" "$AT/bin/agy"
stand_in_program "$(command -v bash)" "$AT/bin/t3code"
stand_in_program "$(command -v bash)" "$AT/bin/t3codex"
chain_worker() {
    "$AT/bin/agy" -c "$1; rc=\$?; exit \$rc" agy --gemini-dir "$AT/home/$WORKER_HEX"
}
chain_chief() {
    local parent="${2:-t3code}" n=0
    rm -f "$AT/rc" "$AT/out"
    # shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
    setsid -f "$AT/bin/$parent" -c 'HIMMEL_CONSOLE=1 "$1" -c "$2; echo \$? > \"$3\"" agy --gemini-dir "$4"; :' \
        t3code "$AT/bin/agy" "{ $1; } > \"$AT/out\" 2>&1" "$AT/rc" "$AT/home/$CHIEF_HEX" </dev/null >/dev/null 2>&1
    while [ ! -s "$AT/rc" ] && [ "$n" -lt 100 ]; do sleep 0.1; n=$((n + 1)); done
    [ -f "$AT/out" ] && cat "$AT/out"
}
AGY_LIVE=0
[ "$(uname)" = Linux ] && [ -r /proc/self/status ] && command -v setsid >/dev/null 2>&1 && AGY_LIVE=1
GG_CALL=". '$GO_GATE_SRC'; agy_lane_role; :"
cal_w=$(chain_worker "$GG_CALL" 2>/dev/null)
cal_c=chief; cal_x=worker
if [ "$AGY_LIVE" = 1 ]; then
    cal_c=$(chain_chief "$GG_CALL" 2>/dev/null)
    cal_x=$(chain_chief "$GG_CALL" t3codex 2>/dev/null)
fi
[ "$cal_w" = worker ] || fail "calibration: the worker chain prints '$cal_w', want worker"
[ "$cal_c" = chief ] || fail "calibration: the detached chief chain prints '$cal_c', want chief"
[ "$cal_x" = worker ] || fail "calibration: the renamed-parent control prints '$cal_x', want worker"
[ "$(bash -c ". '$GO_GATE_SRC'; agy_lane_role; :" 2>/dev/null)" = none ] || fail "agy-none: a plain shell is not 'none'"
[ "$(bash -c ". '$GO_GATE_SRC'; chief_worker && echo W || echo N; :" 2>/dev/null)" = N ] || fail "chief_worker-none: a plain shell is a chief worker"
[ "$(chain_worker ". '$GO_GATE_SRC'; chief_worker && echo W || echo N; :" 2>/dev/null)" = W ] || fail "chief_worker-worker: a worker chain with an empty env is not a chief worker"
[ "$AGY_LIVE" != 1 ] || [ "$(chain_chief ". '$GO_GATE_SRC'; chief_worker && echo W || echo N; :" 2>/dev/null)" = N ] || fail "chief_worker-chief: the chief chain is a chief worker"
[ "$(bash -c "unset BASHPID; . '$GO_GATE_SRC'; agy_lane_role; :" 2>/dev/null)" = none ] || fail "agy-bash32: no BASHPID is not 'none'"
# shellcheck disable=SC1090  # the sourced path is a variable
[ "$(. "$GO_GATE_SRC" 2>/dev/null; printf '%s' "${_GO_AGY_CHIEF_HOME:-}")" = "$(printf antigravity_chief | { sha256sum 2>/dev/null || shasum -a 256; } | cut -d' ' -f1)" ] || fail "agy-const: _GO_AGY_CHIEF_HOME is not sha256 of antigravity_chief"

PSV="$AT/ps-stub"
# shellcheck disable=SC2016  # the single quotes hold the chain command for a child shell
mkps() { printf '#!/usr/bin/env bash\ncase "$4" in\n%s\nesac\n' "$1" > "$PSV"; chmod +x "$PSV"; }
# shellcheck disable=SC1090  # the sourced path is a variable
ps_role() { ( . "$GO_GATE_SRC" 2>/dev/null && _go_agy_role_ps "$PSV" 100 ) 2>/dev/null; }
mkps '*) exit 1 ;;'
[ "$(ps_role)" = none ] || fail "agy-ps: a first-call failure is not none"
mkps '100) echo " 200 /bin/zsh" ;; 200) echo " 1 /Applications/T3.app/Contents/MacOS/t3code" ;; 1) echo "     0 /sbin/launchd" ;; *) exit 1 ;;'
[ "$(ps_role)" = none ] || fail "agy-ps: a chain without agy is not none"
mkps '100) echo " 200 /bin/zsh" ;; 200) echo " 300 /Users/u/.local/bin/agy" ;; *) exit 1 ;;'
[ "$(ps_role)" = worker ] || fail "agy-ps: a full-path agy comm is not worker"
mkps '100) echo " 200 /bin/zsh" ;; 200) echo " 300 /Users/u/.local/bin/agy" ;; 300) exit 1 ;; *) exit 1 ;;'
[ "$(ps_role)" = worker ] || fail "agy-ps: an agy hop then a ps failure is not worker"

mut() { sed "$1" "$GO_GATE_SRC" > "$AT/mut.sh"; }
mut 's/-ge 64 \]/-ge 65 ]/'
[ "$(role_at "$AT/mut.sh" "$FIX/deep-65" 100)" = worker ] && fail "agy-mutation: a cap of 65 still fails deep-65"
# shellcheck disable=SC2016  # a sed script: its $ is literal
mut '/\*\/claude\/versions\/\*/d;/"\$comm" = claude/d'
[ "$(role_at "$AT/mut.sh" "$FIX/fake-chief-under-claude" 100)" = worker ] && fail "agy-mutation: an exe-basename-only claude test still fails fake-chief-under-claude"
[ "$(role_at "$AT/mut.sh" "$FIX/claude-leg-under-agy-chief" 100)" = worker ] && fail "agy-mutation: an exe-basename-only claude test still fails claude-leg-under-agy-chief"
# shellcheck disable=SC2016  # a sed script: its $ is literal
mut 's/\${x% (deleted)}/${x}/'
[ "$(role_at "$AT/mut.sh" "$FIX/agy-exe-deleted-worker" 100)" = worker ] && fail "agy-mutation: no (deleted) strip still fails agy-exe-deleted-worker"

for f in "$GO_SCRIPT" "$MERGE_ON_GREEN_SRC" "$BLOCK_CR_MERGE_SRC"; do
    for fn in agy_lane_role _go_agy_role_at _go_agy_role_ps _go_agy_kind _go_agy_exe _go_agy_env_has _go_agy_home_ok; do
        grep -q -- "$fn" <<<"$(grep -E '^[[:space:]]*unset -f ' "$f")" || fail "agy-purge: $(basename "$f") has no unset -f list naming $fn"
    done
done
for s in chief-kit/auto-go.sh chief-kit/go-batch.sh merge-fork-pr.sh chief-kit/cancel-runs.sh chief-kit/worker-token.sh chief-kit/grant-round.sh chief-kit/size-override.sh chief-kit/current-base-interaction.sh; do
    f="$HERE/../handover/$s"
    # shellcheck disable=SC2015  # A && B || C is a pass/fail row here
    grep -q 'go-gate.sh' "$f" && grep -q 'chief_worker' "$f" || fail "agy-static: $s does not load go-gate.sh and call chief_worker"
done
# shellcheck disable=SC2015  # A && B || C is a pass/fail row here
grep -q 'go-gate.sh' "$HERE/merge-block-alert.sh" && grep -q 'chief_worker' "$HERE/merge-block-alert.sh" || fail "agy-static: merge-block-alert.sh does not load go-gate.sh and call chief_worker"

(
DAF=0
dfail() { echo "FAIL: $1" >&2; DAF=1; }
d_ok() { [ "$2" -eq 0 ] || dfail "$1 (rc $2: $3)"; }
d_no() { [ "$2" -ne 0 ] || dfail "$1 (rc 0 where a refusal was due: $3)"; }
d_has() { case "$2" in *"$3"*) ;; *) dfail "$1 (missing [$3] in [$2])" ;; esac; }
REAL="$(cd "$HERE/../.." && pwd)"
# shellcheck source=scripts/lib/himmel-tmp.sh
. "$HERE/himmel-tmp.sh" || exit 1
D="$(himmel_tmp_mkdir test-go-gate-da)" || exit 1
trap 'rm -rf "$D"' EXIT
mkdir -p "$D/home/.config/himmel" "$D/handover" "$D/cache/launch-logs" "$D/disktmp" "$D/t3" "$D/bin" "$D/home/.claude/projects/nat"
printf '%s\n' "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" > "$D/home/.config/himmel/go-hmac.key"
chmod 600 "$D/home/.config/himmel/go-hmac.key"
cat > "$D/bin/t3" <<'T3EOF'
#!/usr/bin/env bash
if [ "$#" -eq 6 ] && [ "${1:-}" = "thread" ] && [ "${2:-}" = "show" ] && [ "${4:-}" = "--messages" ]; then
    case "${3:-}" in ""|*/*|*..*) exit 1 ;; esac
    [ -f "$T3_FIXTURE_DIR/${3}.json" ] || exit 1
    cat "$T3_FIXTURE_DIR/${3}.json"
    exit 0
fi
exit 2
T3EOF
cat > "$D/bin/gh" <<'GHEOF'
#!/usr/bin/env bash
if [ "${1:-}" = api ] && [ "${2:-}" = graphql ]; then printf '0 false null\n'; exit 0; fi
exit 1
GHEOF
chmod +x "$D/bin/t3" "$D/bin/gh"
# shellcheck disable=SC2031  # set here on purpose; section 16 changed only its own copy
export HOME="$D/home" HANDOVER_DIR="$D/handover" HIMMELCTL_CACHE_DIR="$D/cache" HIMMEL_TMP_ROOT="$D/disktmp" \
    HIMMEL_ROUTE_LEDGER="$D/route-ledger.jsonl" USER_SLUG=tuser T3_SEND_BIN="$D/bin/t3" T3_FIXTURE_DIR="$D/t3" PATH="$D/bin:$PATH"
unset CLAUDE_CODE_SESSION_ID HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_JUDGE HIMMEL_CONSOLE_RELAY HIMMEL_OPEN_FAMILIES HIMMEL_TEST_FIXTURE HIMMEL_BANK_STATUS_FILE GO_DELTA_DEPTH

ORIGIN_URL="$(git -C "$REAL" remote get-url origin)"
OWN="$D/own"
lg init -q -b main "$OWN" || exit 1
mkdir -p "$OWN/scripts/lib" "$OWN/scripts/handover/chief-kit" "$OWN/scripts/ci"
cp "$GO_GATE_SRC" "$OWN/scripts/lib/go-gate.sh"
for f in git-clean.sh load-dotenv.sh user-slug.sh handover-path.sh version-bump-only.sh flock.sh; do cp "$REAL/scripts/lib/$f" "$OWN/scripts/lib/$f"; done
cp -R "$REAL/scripts/lib/flock-fallback" "$OWN/scripts/lib/"
cp "$REAL/scripts/handover/chief-kit/delta-class.sh" "$OWN/scripts/handover/chief-kit/delta-class.sh"
printf '^trusted/\n' > "$OWN/scripts/ci/ci-trust-paths.txt"
printf '^core/\n' > "$OWN/scripts/ci/core-paths.txt"
mkdir -p "$OWN/trusted" && printf 'old\n' > "$OWN/trusted/old.txt"
printf 'base\n' > "$OWN/app.sh"
lg -C "$OWN" remote add origin "$ORIGIN_URL"
lg -C "$OWN" add -A && lg -C "$OWN" commit -q -m base || exit 1
lg -C "$OWN" update-ref refs/remotes/origin/main HEAD
GG="$OWN/scripts/lib/go-gate.sh"
CHK="$D/chk"
lg clone -q "$OWN" "$CHK" || exit 1
lg -C "$CHK" remote set-url origin "$ORIGIN_URL"
lg -C "$CHK" checkout -q -b feat/da
BASE=$(lg -C "$CHK" rev-parse HEAD)
dcommit() {
    mkdir -p "$CHK/$(dirname "$1")"; printf '%s\n' "$2" >> "$CHK/$1"
    lg -C "$CHK" add -A && lg -C "$CHK" commit -q -m "c $1 $2" && lg -C "$CHK" rev-parse HEAD
}
J=$(dcommit app.sh j)
HF=$(dcommit notes.txt f)
HF2=$(dcommit notes.txt f2)
lg -C "$CHK" checkout -q -b da-trust "$J"; HT=$(dcommit trusted/x.txt t)
lg -C "$CHK" checkout -q -b da-side "$BASE"; HN=$(dcommit other.txt n)
lg -C "$CHK" checkout -q -b da-chain "$J"
K=(); prev=$J; for i in 1 2 3 4 5 6 7 8 9; do prev=$(dcommit notes.txt "k$i"); K[i]=$prev; done
lg -C "$CHK" checkout -q feat/da
export HIMMEL_REPO="$CHK" CR_LEDGER="$CHK/.git/cr-critic-scores.jsonl"
bash "$REAL/scripts/handover/set-impl-family.sh" --model gemini-4-neon --source "t3:author-da" --actor launcher --worktree "$CHK" >/dev/null || { echo "FATAL: set-impl-family" >&2; exit 1; }

PRN=201 BR=feat/da
ask_row() {
    jq -nc --arg r "$1" --arg c "$2" --arg ph "$3" --arg dc "$4" --arg h "$5" --arg j "${6:-}" --arg q "${7:-}" \
        '{v:1,event:"ask",kind:"ask",route_id:$r,rule:"J2",class:$c,asked:({kind:"judge",phase:$ph,delta_class:$dc,head:$h}
          + (if $j != "" then {judged_head:$j} else {} end) + (if $q != "" then {prior_qid:$q} else {} end))}' >> "$HIMMEL_ROUTE_LEDGER"
}
nrid=0; RID=; newrid() { nrid=$((nrid + 1)); RID=$(printf 'dd%010x' "$nrid"); }
tcount=0
t3v() {
    local qid=$1 ans=$2 head=$3 route=$4 prov=$5 model=$6 eff=$7 lane=$8 name=$9 tid jd ev
    shift 9
    tcount=$((tcount + 1)); tid="dat$tcount"
    printf '{"thread":{"threadId":"%s","providerInstanceId":"%s","model":"%s","options":[{"id":"reasoningEffort","value":"%s"}],"createdBy":"agent"},"error":null}\n' \
        "$tid" "$prov" "$model" "$eff" > "$T3_FIXTURE_DIR/$tid.json"
    bash "$REAL/scripts/handover/launch-record.sh" "dal-$tid" bare "$lane" judge "t3:$tid" "$model" "$route" "$eff" --provider "$prov" --head "$head" --branch "$BR" --pr "$PRN" >/dev/null || return 1
    jd="$(bash "$REAL/scripts/judge-dir.sh" --t3 "$tid")" || return 1
    ev="$jd/ev-$tcount.md"
    if [ "$ans" = NO-GO ]; then printf 'class: other\nclass-reason: test veto\n\nchecked diff at %s\n' "$head" > "$ev"; else printf 'checked diff at %s\n' "$head" > "$ev"; fi
    (cd "$CHK" && bash "$REAL/scripts/handover/write-verdict.sh" "$qid" "$ans" "$head" --pr "$PRN" --branch "$BR" --evidence-file "$ev" \
        --model "$model" --effort "$eff" --provider "$prov" --thread-id "$tid" --route-id "$route" --judge "$name" "$@" >/dev/null) || return 1
}
vpath() { find "$D/handover" -path "*/verdicts/$1/$2.md" | head -n 1; }
gg() { ( cd "$CHK" && bash -c '. "$1"; . "${1%/*}/handover-path.sh"; shift; "$@"' _ "$GG" "$@" ) 2>&1; }
gsnap() {
    local fn=$1 vf=$2; shift 2
    ( cd "$CHK" && bash -c '. "$1"; . "${1%/*}/handover-path.sh"; fn=$2; vf=$3; shift 3; go_verdict_snapshot "$vf" || exit 99; "$fn" "$GO_VERDICT_SNAP" "$@"' _ "$GG" "$fn" "$vf" "$@" ) 2>&1
}
SC=$(bash -c '. "$1"; . "${1%/*}/handover-path.sh"; go_verdict_scope "$2" ""' _ "$GG" "$REAL") || { echo "FATAL: scope" >&2; exit 1; }
HR=$(bash -c '. "$1"; . "${1%/*}/handover-path.sh"; go_resolve_root "$2"' _ "$GG" "$REAL") || { echo "FATAL: root" >&2; exit 1; }
resign() {
    local src=$1 qid=$2 name=$3 expr=${4:-} dst mac
    dst="$HR/$SC/verdicts/$qid/$name.md"; mkdir -p "${dst%/*}"
    sed '$d' "$src" > "$D/rs.tmp"
    if [ -n "$expr" ]; then sed -E "$expr" "$D/rs.tmp" > "$D/rs.tmp2" && mv "$D/rs.tmp2" "$D/rs.tmp"; fi
    mac=$(bash -c '. "$1"; . "${1%/*}/handover-path.sh"; go_verdict_mac "$2" "$3" "$4"' _ "$GG" "$SC" "$qid" "$name" < "$D/rs.tmp") || return 1
    { cat "$D/rs.tmp"; printf 'mac: %s\n' "$mac"; } > "$dst"
}
mkH() {
    local rid; newrid; rid=$RID
    ask_row "$rid" standard re-judge finding "$2" "${4:-$J}" "$3"
    t3v "$1" GO "$2" "$rid" claudeAgent claude-sonnet-5-6 high claude-t3 h || { dfail "fixture: mkH $1"; return 1; }
    HV=$(vpath "$1" h)
}
RJ=$(node "$REAL/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class trust --head "$J" --no-lanes --record | jq -er .route_id)
t3v daq1 NO-GO "$J" "$RJ" claudeAgent claude-opus-5-6 high claude-t3 anchor || { echo "FATAL: anchor" >&2; exit 1; }
AJ=$(vpath daq1 anchor)
mkH daq2 "$HF" daq1; VF=$HV
mkH dah-t "$HT" daq1; VT=$HV

out=$(gsnap go_check_verdict_route "$VF" "$REAL" "$HF" daq2 "" "$CHK"); rc=$?
d_ok "DA1: a standard finding verdict on an admitted Opus NO-GO anchor is admitted" "$rc" "$out"
out=$(gsnap go_check_verdict_route "$VF" "$REAL" "$HF" daq2); rc=$?
d_no "DA7: with no checkout the call is unchanged (standard verdict refused)" "$rc" "$out"
d_has "DA7: refusal names the deep floor" "$out" "deep"
out=$(gsnap go_check_verdict_route "$VF" "$REAL" "$HF" daq2 "" "$CHK" full-floor); rc=$?
d_no "FF1: full-floor keeps the deep floor on an anchored record" "$rc" "$out"
d_has "FF1: refusal names the deep floor" "$out" "deep"

out=$(gsnap go_delta_anchor_ok "$VT" "$REAL" "$HT" "$CHK"); rc=$?
d_no "DA2a: a trust file in J..H" "$rc" "$out"; d_has "DA2a: reason" "$out" "delta classifies trust"
out=$(gsnap go_check_verdict_route "$VT" "$REAL" "$HT" dah-t "" "$CHK"); rc=$?
d_no "DA2b: the standard verdict stays refused" "$rc" "$out"

mkA() {
    resign "$AJ" "aq-$1" anchor "$2"
}
da_anchor_row() {
    local head=${4:-$HF}
    mkH "dah-$2" "$head" "aq-$2" || return 0
    out=$(gsnap go_delta_anchor_ok "$HV" "$REAL" "$head" "$CHK"); rc=$?
    d_no "$1a: anchor refused" "$rc" "$out"; d_has "$1a: reason" "$out" "$3"
    out=$(gsnap go_check_verdict_route "$HV" "$REAL" "$head" "dah-$2" "" "$CHK"); rc=$?
    d_no "$1b: the standard verdict stays refused" "$rc" "$out"
}
mkA noop 's/^(pr: [0-9]+)$/\1\ndelta: no-op/'
da_anchor_row DA3-noop noop "no qualifying anchor record"
mkA scope 's/^(pr: [0-9]+)$/\1\ndelta-scope: x/'
da_anchor_row DA3-scope scope "no qualifying anchor record"
mkA bound 's/^(pr: [0-9]+)$/\1\nbound-from: x/'
da_anchor_row DA3-bound bound "no qualifying anchor record"
mkdir -p "$HR/$SC/verdicts/aq-badmac"; cp "$AJ" "$HR/$SC/verdicts/aq-badmac/anchor.md"
da_anchor_row DA3-badmac badmac "no qualifying anchor record"
mkA otherpr 's/^pr: 201$/pr: 999/'
da_anchor_row DA4 otherpr "no qualifying anchor record"
mkA routenone 's/^route_id: .*/route_id: none/'
da_anchor_row DA6a-none routenone "no qualifying anchor record"
mkA routebad 's/^route_id: .*/route_id: ffffffffffff/'
da_anchor_row DA6a-fail routebad "no qualifying anchor record"

mkH dah-n "$HN" daq1
out=$(gsnap go_delta_anchor_ok "$HV" "$REAL" "$HN" "$CHK"); rc=$?
d_no "DA5a: J is not an ancestor of H" "$rc" "$out"; d_has "DA5a: reason" "$out" "not an ancestor"
out=$(gsnap go_check_verdict_route "$HV" "$REAL" "$HN" dah-n "" "$CHK"); rc=$?
d_no "DA5b: the standard verdict stays refused" "$rc" "$out"

mkH dah-6b "$HF2" daq2 "$HF"; V6B=$HV
out=$(gsnap go_check_verdict_route "$V6B" "$REAL" "$HF2" dah-6b "" "$CHK"); rc=$?
d_ok "DA6b: a two-hop anchored chain is admitted" "$rc" "$out"
pq=daq1; pj=$J
for i in 1 2 3 4 5 6 7 8 9; do
    mkH "dac$i" "${K[$i]}" "$pq" "$pj" || break
    pq="dac$i"; pj="${K[$i]}"; VK[i]=$HV
done
out=$(gsnap go_check_verdict_route "${VK[8]}" "$REAL" "${K[8]}" dac8 "" "$CHK"); rc=$?
d_ok "DA6c: eight anchored hops are admitted" "$rc" "$out"
out=$(gsnap go_delta_anchor_ok "${VK[9]}" "$REAL" "${K[9]}" "$CHK"); rc=$?
d_no "DA6c-a: nine hops" "$rc" "$out"; d_has "DA6c-a: reason" "$out" "anchor recursion past 8"
out=$(gsnap go_check_verdict_route "${VK[9]}" "$REAL" "${K[9]}" dac9 "" "$CHK"); rc=$?
d_no "DA6c-b: the standard verdict stays refused" "$rc" "$out"

out=$(gg go_trust_verdict "$HR" daq2 "$HF" "$REAL" "$PRN" "" "$CHK"); rc=$?
d_ok "DA8: go_trust_verdict with a 7th checkout argument admits the DA1 verdict" "$rc" "$out"
out=$(gg go_trust_verdict "$HR" daq2 "$HF" "$REAL" "$PRN" ""); rc=$?
d_no "NC1-base: without the checkout the same call refuses" "$rc" "$out"

CHK2="$D/chk2"; lg clone -q "$OWN" "$CHK2" && lg -C "$CHK2" remote set-url origin https://github.com/other/repo.git
out=$(gsnap go_delta_anchor_ok "$VF" "$REAL" "$HF" "$CHK2"); rc=$?
d_no "DA9a: a checkout with another origin" "$rc" "$out"; d_has "DA9a: reason" "$out" "another origin"
mkdir -p "$D/ff-bin"
printf '#!/usr/bin/env bash\ncase "$*" in *verify-judge-route.mjs*) printf "%%s\\n" "$*" >> "%s" ;; esac\nexec "%s" "$@"\n' "$D/ff.log" "$(command -v node)" > "$D/ff-bin/node"
chmod +x "$D/ff-bin/node"
resign "$VF" ff2 h 's/^pr: 201$/pr: 201\nrepo: other\/repo/' || dfail "fixture: ff2"
resign "$VF" ff3 h 's/^pr: 201$/pr: 201\nrepo: o\/x/' || dfail "fixture: ff3"
FF_PATH=$PATH; PATH="$D/ff-bin:$PATH"
: > "$D/ff.log"
gsnap go_check_verdict_route "$(vpath ff2 h)" "$REAL" "$HF" ff2 "" "$CHK2" full-floor >/dev/null
d_has "FF2: full-floor keeps the checkout origin" "$(cat "$D/ff.log")" "--repo github.com/other/repo"
case "$(cat "$D/ff.log")" in *--delta-verified*) dfail "FF2: full-floor passed --delta-verified" ;; esac
: > "$D/ff.log"
gsnap go_check_verdict_route "$(vpath ff3 h)" "$REAL" "$HF" ff3 "" "$CHK2" full-floor >/dev/null
[ -s "$D/ff.log" ] || dfail "FF2: the mismatched-repo record reached no verifier call"
case "$(cat "$D/ff.log")" in *--repo*) dfail "FF2: a record naming another repo still carried --repo" ;; esac
PATH=$FF_PATH
printf '#!/bin/sh\necho finding\n' > "$CHK/scripts/handover/chief-kit/delta-class.sh"
out=$(gsnap go_delta_anchor_ok "$VT" "$REAL" "$HT" "$CHK"); rc=$?
d_no "DA9b: a planted classifier does not hide a trust delta" "$rc" "$out"; d_has "DA9b: reason (the gate used its own copy)" "$out" "delta classifies trust"
out=$(gsnap go_check_verdict_route "$VT" "$REAL" "$HT" dah-t "" "$CHK"); rc=$?
d_no "DA9c: the standard verdict stays refused" "$rc" "$out"
lg -C "$CHK" checkout -q -- scripts/handover

SIDE=$(lg -C "$CHK" commit-tree -p "$J" -m side "$(lg -C "$CHK" write-tree)")
ORIGMAIN=$(lg -C "$CHK" rev-parse refs/remotes/origin/main)
lg -C "$CHK" update-ref refs/remotes/origin/main "$SIDE"
out=$(gsnap go_delta_anchor_ok "$VT" "$REAL" "$HT" "$CHK"); rc=$?
d_no "DA10a: the reviewed checkout's origin/main moved" "$rc" "$out"; d_has "DA10a: reason" "$out" "origin/main differs from the own checkout"
out=$(gsnap go_check_verdict_route "$VF" "$REAL" "$HF" daq2 "" "$CHK"); rc=$?
d_no "DA10a-b: the standard verdict stays refused" "$rc" "$out"
lg -C "$CHK" update-ref refs/remotes/origin/main "$ORIGMAIN"
mv "$OWN/scripts/ci/ci-trust-paths.txt" "$D/trust.aside"
out=$(gsnap go_delta_anchor_ok "$VF" "$REAL" "$HF" "$CHK"); rc=$?
d_no "DA10b: the own working list unreadable" "$rc" "$out"; d_has "DA10b: reason" "$out" "trust policy unreadable"
out=$(gsnap go_check_verdict_route "$VF" "$REAL" "$HF" daq2 "" "$CHK"); rc=$?
d_no "DA10b-b: the standard verdict stays refused" "$rc" "$out"
mv "$D/trust.aside" "$OWN/scripts/ci/ci-trust-paths.txt"
printf '^notes\\.txt$\n' >> "$OWN/scripts/ci/ci-trust-paths.txt"
out=$(gsnap go_delta_anchor_ok "$VF" "$REAL" "$HF" "$CHK"); rc=$?
d_no "DA10c: a pattern only in the own working list" "$rc" "$out"; d_has "DA10c: reason (union)" "$out" "delta classifies trust"
out=$(gsnap go_check_verdict_route "$VF" "$REAL" "$HF" daq2 "" "$CHK"); rc=$?
d_no "DA10c-b: the standard verdict stays refused" "$rc" "$out"
lg -C "$OWN" checkout -q -- scripts/ci/ci-trust-paths.txt
printf '^other-only/\n' > "$CHK/scripts/ci/ci-trust-paths.txt"
out=$(gsnap go_delta_anchor_ok "$VT" "$REAL" "$HT" "$CHK"); rc=$?
d_no "DA10d: the reviewed checkout's own list edited to drop the pattern" "$rc" "$out"; d_has "DA10d: reason" "$out" "delta classifies trust"
out=$(gsnap go_check_verdict_route "$VT" "$REAL" "$HT" dah-t "" "$CHK"); rc=$?
d_no "DA10d-b: the standard verdict stays refused" "$rc" "$out"
lg -C "$CHK" checkout -q -- scripts/ci/ci-trust-paths.txt

NSID="55555555-5555-4555-8555-555555555555"
newrid; ask_row "$RID" deep first trust "$J"; RJN=$RID
printf '{"type":"assistant","message":{"model":"claude-opus-5-6"}}\n' > "$HOME/.claude/projects/nat/$NSID.jsonl"
bash "$REAL/scripts/handover/launch-record.sh" dal-nat bare native judge "$NSID" opus "$RJN" high --head "$J" --branch "$BR" --pr "$PRN" >/dev/null || dfail "fixture: native launch"
njd="$(bash "$REAL/scripts/judge-dir.sh" "$PRN" n)"; printf 'native checked %s\n' "$J" > "$njd/ev.md"
(cd "$CHK" && CLAUDE_CODE_SESSION_ID="$NSID" bash "$REAL/scripts/handover/write-verdict.sh" daqn GO "$J" --pr "$PRN" --branch "$BR" --evidence-file "$njd/ev.md" \
    --model claude-opus-5-6 --effort high --route-id "$RJN" --judge anchor >/dev/null) || dfail "fixture: native anchor"
mkH dah-nat "$HF" daqn; VNAT=$HV
out=$(gsnap go_delta_anchor_ok "$VNAT" "$REAL" "$HF" "$CHK" cross-family); rc=$?
d_no "DA11a: a same-family native verdict at J anchoring a cross-family admission" "$rc" "$out"; d_has "DA11a: reason" "$out" "anchor not verified cross-family"
out=$(gsnap go_check_verdict_route "$VNAT" "$REAL" "$HF" dah-nat cross-family "$CHK"); rc=$?
d_no "DA11b: the cross-family standard verdict stays refused" "$rc" "$out"
out=$(gsnap go_check_verdict_route "$VNAT" "$REAL" "$HF" dah-nat "" "$CHK"); rc=$?
d_ok "DA12: the same anchor in plain mode admits the standard verdict" "$rc" "$out | anchor: $(gsnap go_delta_anchor_ok "$VNAT" "$REAL" "$HF" "$CHK") | native: $(gsnap go_check_verdict_route "$(vpath daqn anchor)" "$REAL" "$J" daqn "" "$CHK")"

me_head() {
    lg -C "$CHK" checkout -q -B "da-me-$1" "${3:-$J}" || return 1
    case "$2" in
        move) lg -C "$CHK" mv trusted/old.txt moved.txt && lg -C "$CHK" commit -q -m "c move" && lg -C "$CHK" rev-parse HEAD ;;
        *) dcommit "$2" me ;;
    esac
}
me_judge() {
    local rid
    rid=$(node "$REAL/scripts/lanes/route.mjs" ask --kind judge --phase first --delta-class non-trust --head "$2" --no-lanes --record | jq -er .route_id) || return 1
    t3v "$1" GO "$2" "$rid" claudeAgent claude-opus-5-6 "${3:-medium}" claude-t3 me
}
me_carry() {
    local m
    m=$(lg -C "$CHK" rev-parse -q --verify "$3^2") || m=$(lg -C "$CHK" rev-parse refs/remotes/origin/main)
    resign "$(vpath "$1" me)" "$1" "delta-noop-$3" "s/for head \`$2\`/for head \`$3\`/;s/^(pr: [0-9]+)\$/\\1\\ndelta: no-op\\ndelta-judged: $2\\ndelta-class: none\\ndelta-main: $m/"
}
me_merge() {
    lg -C "$CHK" checkout -q -B "da-me-$1" "$2" && lg -C "$CHK" merge -q --no-ff --no-edit "$MM" && lg -C "$CHK" rev-parse HEAD
}
me_refused() {
    local head
    head=$(me_head "$1" "$2") || { dfail "fixture: $1"; return 0; }
    me_judge "me-$1" "$head" || { dfail "fixture: judge $1"; return 0; }
    out=$(gg go_trust_verdict "$HR" "me-$1" "$head" "$REAL" "$PRN" "" "$CHK"); rc=$?
    d_no "ME-$1: a medium judge is refused" "$rc" "$out"; d_has "ME-$1: reason" "$out" "below the required high effort"
}
nr_check() {
    local text
    text="$(printf '# VERDICT J - judge\n\nwriter-session: native\n\n## Verdict\n\n**GO** for head %s.\n\nmodel: claude-opus-5-6\neffort: medium\nreason\n' "$1")"
    gg go_check_verdict_route "$text" "$REAL" "$1" nr-j "" "$CHK"
}
HO=$(me_head plain app.sh)
out=$(nr_check "$HO"); rc=$?
d_ok "NR-plain: a medium record with no route of an ordinary change is accepted" "$rc" "$out"
out=$(gg go_effort_counts medium "$CHK" "$REAL" "$HO"); rc=$?
d_ok "NR-lane: the lane rule counts medium on an ordinary change" "$rc" "$out"
HNR=$(me_head core core/x.sh) || dfail "fixture: nr core"
out=$(nr_check "$HNR"); rc=$?
d_no "NR-core: a medium record with no route of a core change" "$rc" "$out"; d_has "NR-core: reason" "$out" "below the effort"
out=$(gg go_effort_counts medium "$CHK" "$REAL" "$HNR"); rc=$?
[ "$rc" -eq 1 ] || dfail "NR-lane-core: the lane rule on a core change (rc $rc where 1 was due: $out)"
me_judge me-plain "$HO" || dfail "fixture: judge me-plain"
out=$(gg go_trust_verdict "$HR" me-plain "$HO" "$REAL" "$PRN" "" "$CHK"); rc=$?
d_ok "ME-plain: a medium judge of an ordinary change is accepted" "$rc" "$out"
me_refused trust trusted/x.txt
me_refused core core/x.sh
me_refused hook x/hooks/h.sh
me_refused guard scripts/guardrails/g.sh
me_refused move move
me_judge me-empty "$BASE" || dfail "fixture: judge me-empty"
out=$(gg go_trust_verdict "$HR" me-empty "$BASE" "$REAL" "$PRN" "" "$CHK"); rc=$?
d_no "ME-empty: a head with no readable change" "$rc" "$out"; d_has "ME-empty: reason" "$out" "below the required high effort"
HM=$(me_head lean core/y.sh "$HO")
mkH dah-me "$HM" me-plain "$HO" || dfail "fixture: mkH dah-me"
out=$(gsnap go_check_verdict_route "$HV" "$REAL" "$HM" dah-me "" "$CHK"); rc=$?
d_no "ME-lean: a finding re-judge leaning on a medium verdict, core file added" "$rc" "$out"; d_has "ME-lean: reason" "$out" "no qualifying anchor record"
HH=$(me_head plain-hi app.sh)
me_judge me-hi "$HH" high || dfail "fixture: judge me-hi"
HHM=$(me_head lean-hi core/y.sh "$HH")
mkH dah-mehi "$HHM" me-hi "$HH" || dfail "fixture: mkH dah-mehi"
out=$(gsnap go_check_verdict_route "$HV" "$REAL" "$HHM" dah-mehi "" "$CHK"); rc=$?
d_ok "ME-lean-hi: the same re-judge leaning on a high verdict passes" "$rc" "$out"
lg -C "$CHK" checkout -q -b da-me-main "$BASE"; MM=$(dcommit mainline.txt m)
lg -C "$OWN" fetch -q "$CHK" da-me-main && lg -C "$OWN" update-ref refs/remotes/origin/main "$MM" \
    && lg -C "$CHK" update-ref refs/remotes/origin/main "$MM" || dfail "fixture: move origin/main"
mkdir -p "$OWN/scripts/cr"
# shellcheck disable=SC2016  # the wrapper's own "$@"
printf '#!/usr/bin/env bash\nexec bash "%s/scripts/cr/review-round.sh" "$@"\n' "$REAL" > "$OWN/scripts/cr/review-round.sh"
HCM=$(me_head carry-core core/z.sh "$HO")
me_carry me-plain "$HO" "$HCM" || dfail "fixture: carry me-plain core"
out=$(gg go_trust_verdict "$HR" me-plain "$HCM" "$REAL" "$PRN" "" "$CHK"); rc=$?
d_no "ME-carry: a medium verdict carried to a core file" "$rc" "$out"; d_has "ME-carry: reason" "$out" "do not hold a valid GO"
HC=$(me_head core-hi core/w.sh "$HO")
me_judge me-core "$HC" high || dfail "fixture: judge me-core"
HCH=$(me_merge carry-hi "$HC")
me_carry me-core "$HC" "$HCH" || dfail "fixture: carry me-core"
out=$(gg go_trust_verdict "$HR" me-core "$HCH" "$REAL" "$PRN" "" "$CHK"); rc=$?
d_ok "ME-carry-hi: a high verdict on a core file carried over a merge of main passes" "$rc" "$out"
HCO=$(me_merge carry-plain "$HO")
me_carry me-plain "$HO" "$HCO" || dfail "fixture: carry me-plain ordinary"
out=$(gg go_trust_verdict "$HR" me-plain "$HCO" "$REAL" "$PRN" "" "$CHK"); rc=$?
d_ok "ME-carry-plain: a medium verdict carried to an ordinary head passes" "$rc" "$out"
out=$(gg go_covering_go "$HR" "$SC" "$PRN" "$CHK" "$J" "$HCM" "$REAL" "" ""); rc=$?
d_no "ME-cover: a medium verdict covering a later head with a core file" "$rc" "$out"
out=$(gg go_covering_go "$HR" "$SC" "$PRN" "$CHK" "$J" "$HCO" "$REAL" "" ""); rc=$?
d_ok "ME-cover-plain: the same verdict covering an ordinary later head" "$rc" "$out"

exit "$DAF"
) || FAIL=1

(
. "$HERE/himmel-tmp.sh" || exit 1
RH="$(himmel_tmp_mkdir test-go-gate-rh)" || exit 1
trap 'rm -rf "$RH"' EXIT
mkdir -p "$RH/bin"
cat > "$RH/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$*" in
    "pr view 93 --json title --jq .title") printf 'fix(x): [TKT-9300] the PR under judgement\n'; exit 0 ;;
esac
exit 91
STUB
chmod +x "$RH/bin/gh"
RL="$RH/ledger.jsonl"
rh_row() { printf '{"id": %s, "date": "2026-11-30", "line": "Operator: ruled", "status": "%s", "path": "specs/decisions/verbatim-decision-%s-x.txt"%s}\n' "$1" "$2" "$1" "$3"; }
rh() { GH="$RH/bin/gh" bash -c '. "$1"; shift; go_ruling_held "$@"' _ "$GO_GATE_SRC" "$@" >/dev/null 2>&1; }  # read-sink-ok: sources this suite's own go-gate.sh
rh_want() {
    local lbl=$1 want=$2 rows=$3; shift 3
    printf '%s' "$rows" > "$RL"
    local rc=0; rh "$RL" "$@" || rc=$?
    [ "$rc" -eq "$want" ] || fail "RH $lbl: go_ruling_held rc $rc, want $want"
}
DISP=', "kind": "disposition", "tickets": ["TKT-9300"]'
DISP_OTHER=', "kind": "disposition", "tickets": ["TKT-1"]'
TK_OTHER=', "tickets": ["TKT-9999"]'
TK_OWN=', "tickets": ["TKT-9300"]'
rh_want "an in-force ruling with no ticket field does not count" 1 "$(rh_row 1797 in-force '')" 1797 93 "$RH"
rh_want "an in-force disposition naming the PR's ticket counts (positive control)" 0 "$(rh_row 1797 in-force "$DISP")" 1797 93 "$RH"
rh_want "a superseded ruling does not count" 1 "$(rh_row 1797 'superseded-by 1800' "$DISP")" 1797 93 "$RH"
rh_want "a done ruling does not count" 1 "$(rh_row 1797 'done' "$DISP")" 1797 93 "$RH"
rh_want "an in-force disposition naming another ticket does not count" 1 "$(rh_row 1797 in-force "$DISP_OTHER")" 1797 93 "$RH"
rh_want "a non-disposition ruling naming another ticket does not count" 1 "$(rh_row 1797 in-force "$TK_OTHER")" 1797 93 "$RH"
rh_want "a non-disposition ruling naming the PR's ticket counts" 0 "$(rh_row 1797 in-force "$TK_OWN")" 1797 93 "$RH"
rh_want "a disposition does not count when the PR's ticket cannot be read" 1 "$(rh_row 1797 in-force "$DISP")" 1797 94 "$RH"
rh_want "a ruling retired by an in-force ruling's replaces field does not count" 1 "$(rh_row 1797 in-force "$TK_OWN"; rh_row 1800 in-force ', "replaces": [1797]')" 1797 93 "$RH"
rh_want "a ruling whose replacer is itself superseded still counts" 0 "$(rh_row 1797 in-force "$TK_OWN"; rh_row 1800 in-force ', "replaces": [1797]'; rh_row 1800 'superseded-by 1801' ', "replaces": [1797]')" 1797 93 "$RH"
rh_want "the newest row of the id decides: a later superseded row wins" 1 "$(rh_row 1797 in-force "$TK_OWN"; rh_row 1797 'superseded-by 1800' "$TK_OWN")" 1797 93 "$RH"
rh_nogo() {
    local lbl=$1 want=$2 rows=$3 d s
    d=$(ks12 "rh-$lbl" "$A12" "$T1" "nogo-cause: authority")
    mkdir -p "${d%/*}/specs/decisions"
    printf '%s' "$rows" > "${d%/*}/specs/decisions/rulings-in-force.jsonl"
    s=$(sha12 "$d/K/judge.md")
    got=$(GH="$RH/bin/gh" HOME="$PINHOME" gg12 go_nogo_after "$d" 93 "$NG" "$A12" "$T2"$'\n'"K judge $s"$'\n'"ruling 1797" s)
    [ "${got%%|*}" = "$want" ] || fail "RH go_nogo_after ($lbl): rc wants $want: $got"
}
rh_nogo own-ticket 0 "$(rh_row 1797 in-force "$DISP")"
[ "$got" = "0|superseded K judge $A12 $T2" ] || fail "RH go_nogo_after (own-ticket): the NO-GO is skipped: $got"
rh_nogo own-ticket-plain 0 "$(rh_row 1797 in-force "$TK_OWN")"
rh_nogo superseded 1 "$(rh_row 1797 'superseded-by 1800' "$DISP")"
rh_nogo other-ticket 1 "$(rh_row 1797 in-force "$DISP_OTHER")"
rh_nogo ticketless 1 "$(rh_row 1797 in-force '')"
exit "$FAIL"
) || FAIL=1

(
FAIL=0
unset -f go_stop_file go_pr_hold pr_class pr_files trust_path_check
# shellcheck source=/dev/null
. "$GO_GATE_SRC"

SFH="$ROOT/sf-home"; SFD="$SFH/.himmel/state/cp"; mkdir -p "$SFD"
sf() { HOME="$SFH" go_stop_file "$@"; }
rc=0; out=$(sf merge pr-7) || rc=$?
[ "$rc:$out" = "1:" ] || fail "sf1: no entry is not rc 1 (rc=$rc out=$out)"
: > "$SFD/off.merge"
[ "$(sf merge pr-7)" = "$SFD/off.merge" ] || fail "sf1: a file does not stop"
rm -f "$SFD/off.merge"; mkdir "$SFD/off.pr-7"
[ "$(sf merge pr-7)" = "$SFD/off.pr-7" ] || fail "sf1: a directory does not stop"
rc=0; sf merge pr-8 >/dev/null || rc=$?
[ "$rc" -eq 1 ] || fail "sf1: another PR's stop file stopped pr-8 (rc=$rc)"
rmdir "$SFD/off.pr-7"; ln -s "$SFD/nowhere" "$SFD/off.tests"
[ "$(sf tests)" = "$SFD/off.tests" ] || fail "sf1: a dangling link does not stop"
rm -f "$SFD/off.tests"; : > "$SFD/off.merge"; chmod 000 "$SFH/.himmel/state"
rc=0; out=$(sf merge pr-7) || rc=$?
chmod 700 "$SFH/.himmel/state"; rm -f "$SFD/off.merge"
case "$rc:$out" in "0:$SFH/.himmel/state cannot be searched") ;; *) fail "sf2: an unsearchable parent hides a stop file (rc=$rc out=$out)" ;; esac

PH="$ROOT/ph"; mkdir -p "$PH"
cat > "$PH/gh" <<'EOF'
#!/usr/bin/env bash
[ -z "${PH_GH_FAIL:-}" ] || exit 1
printf '%s\n' "${PH_TITLE-fix(x): ACME-1 thing}"
EOF
cat > "$PH/jira" <<'EOF'
#!/usr/bin/env bash
[ -z "${PH_JIRA_FAIL:-}" ] || exit 1
[ -z "${PH_JIRA_BARE+x}" ] || { printf '%s' "$PH_JIRA_BARE"; exit 0; }
case " $* " in *" --json "*)
    jq -n --arg k "$2" --arg l "${PH_LABELS:-}" --arg d "${PH_TEXT:-}" \
        '{key: $k, fields: {description: {type: "doc", content: [{type: "paragraph", content: [{type: "text", text: $d}]}]}, labels: ($l | split(", "))}}'
    exit ;;
esac
printf '%s\tTask\tx\n\n%s\n' "$2" "${PH_TEXT:-}"
printf 'Labels: %s\n' "${PH_LABELS:-}"
EOF
chmod +x "$PH/gh" "$PH/jira"
ph_doc() { printf '# chief\n\n## Live state\n%s\n\n## Results\n- merge-hold: all\n' "$1" > "$PH/doc.md"; }
ph() { GH="$PH/gh" JIRA_CMD="$PH/jira" go_pr_hold o/r 7 "$PH" "${1:-$PH/doc.md}"; }
ph_held() { local rc=0 out; out=$(ph "${3:-}") || rc=$?; case "$rc:$out" in "0:"*"$2"*) ;; *) fail "ph1: $1 (rc=$rc out=$out)" ;; esac; }
ph_doc ''
rc=0; out=$(ph) || rc=$?
[ "$rc:$out" = "1:" ] || fail "ph1: a clear PR reads as held, or a merge-hold outside Live state counts (rc=$rc out=$out)"
for l in held operator-gated operator-decision operator operator-present; do
    PH_LABELS="ux, $l" ph_held "the label $l" "carries the label $l"
done
for t in 7 '#7' ACME-1 all; do
    ph_doc "- merge-hold: 3, $t"
    ph_held "merge-hold: $t" "Live state holds"
done
ph_doc ''
PH_JIRA_FAIL=1 ph_held "an unreadable ticket" "cannot read ACME-1 from Jira"
PH_TEXT='Labels: ux' PH_LABELS=held ph_held "a label line in the ticket's own text hides the real label" "carries the label held"
rc=0; out=$(PH_TEXT='Labels: held' ph) || rc=$?
[ "$rc:$out" = "1:" ] || fail "ph1: a label line in the ticket's own text holds the merge (rc=$rc out=$out)"
for a in '' ACME-1 '{}' '{"key":"ACME-2","fields":{"labels":[]}}' '{"key":"ACME-1","fields":{}}' \
    '{"key":"ACME-1","fields":{"labels":{}}}' '{"key":"ACME-1","fields":{"labels":[["held"]]}}'; do
    PH_JIRA_BARE="$a" ph_held "the answer '$a' is not the ticket's data" "is not the ticket's data"
done
PH_TITLE='fix: no key' ph_held "a title with no key" "carries no ticket key"
ph_held "an unreadable doc" "is not a regular file" "$PH/none.md"
PH_GH_FAIL=1 ph_held "a title GitHub did not give" "cannot read PR 7's title from GitHub"
rc=0; out=$(PH_GH_FAIL=1 ph) || rc=$?
case "$out" in *"ticket key"*) fail "ph1: a failed title read blames the key (out=$out)" ;; esac
rc=0; out=$(GH="$PH/gh" JIRA_CMD="$PH/jira" go_pr_hold o/r 7 "$PH") || rc=$?
case "$rc:$out" in "0:"*"is not a regular file"*) ;; *) fail "ph2: the ordinary hold check still requires a document (rc=$rc out=$out)" ;; esac
ph3() { GH="$PH/gh" JIRA_CMD="$PH/jira" _go_pr_hold o/r 7 "$PH" "$@"; }
rc=0; out=$(ph3) || rc=$?
[ "$rc:$out" = "1:" ] || fail "ph2: a call with no doc argument is not clear on the labels alone (rc=$rc out=$out)"
rc=0; out=$(PH_LABELS=held ph3) || rc=$?
case "$rc:$out" in "0:"*"carries the label held"*) ;; *) fail "ph2: a call with no doc argument skips the labels (rc=$rc out=$out)" ;; esac
rc=0; out=$(ph3 "") || rc=$?
case "$rc:$out" in "0:"*"is not a regular file"*) ;; *) fail "ph2: an empty doc argument reads as no doc (rc=$rc out=$out)" ;; esac
phk() { GH="$PH/gh" JIRA_CMD="$PH/jira" _go_pr_hold --keyless-ok o/r 7 "$PH" "$PH/doc.md"; }
# shellcheck disable=SC2254
phk_is() { local rc=0 out; out=$(phk) || rc=$?; case "$rc:$out" in $2) ;; *) fail "ph3: $1 (rc=$rc out=$out)" ;; esac; }
PH_TITLE='bump x' PH_JIRA_FAIL=1 phk_is "a keyless title is not clear with --keyless-ok" '1:'
PH_LABELS=held phk_is "--keyless-ok skips the label of a keyed title" '0:*carries the label held*'
PH_GH_FAIL=1 phk_is "--keyless-ok takes an unread title as keyless" "0:*cannot read PR 7's title from GitHub*"
for t in 7 all; do
    ph_doc "- merge-hold: $t"
    PH_TITLE='bump x' phk_is "--keyless-ok skips merge-hold: $t" '0:*Live state holds*'
done

PC="$ROOT/pc"; mkdir -p "$PC/anchor" "$PC/bin"
cat > "$PC/bin/gh" <<'STUB'
#!/usr/bin/env bash
path="$2"; jqx=""
while [ $# -gt 0 ]; do [ "$1" != --jq ] || jqx="$2"; shift; done
case "$path" in
    */contents/scripts/ci/ci-trust-paths.txt\?*)
        case "${PC_LIST:-ok}" in
            fail) echo "HTTP 502" >&2; exit 1 ;;
            404) echo "HTTP 404" >&2; exit 1 ;;
            *) echo '^trust/' ;;
        esac ;;
    */contents/.claude/settings.json\?*) echo "HTTP 404" >&2; exit 1 ;;
    */pulls/5/files) jq -r "$jqx" "$PC_FILES" ;;
    */pulls/5) printf '{"head":{"sha":"%s"},"changed_files":%s}' "${PC_HEAD:-$PC_SHA}" "${PC_COUNT:-$(jq length "$PC_FILES")}" | jq -r "$jqx" ;;
    *) exit 91 ;;
esac
STUB
chmod +x "$PC/bin/gh"
pcg() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.name=t -c user.email=t@t "$@"; }
pcg -C "$PC/anchor" init -q -b main
pcg -C "$PC/anchor" commit -q --allow-empty -m one
pcg clone -q --bare "$PC/anchor" "$PC/origin.git"
pcg -C "$PC/anchor" remote add origin https://github.com/o/r
pcg -C "$PC/anchor" config url."$PC/origin.git".insteadOf https://github.com/o/r
export PC_SHA="$PINSHA" PC_FILES="$PC/files.json"
pc_files() { printf '%s\n' "$@" | jq -R 'split(" ") | {filename: .[0]} + (if .[1] then {previous_filename: .[1]} else {} end)' | jq -s . > "$PC_FILES"; }
pc() {
    local want="$1" lbl="$2" rc=0 out
    shift 2
    pc_files "$@"
    out=$(GH="$PC/bin/gh" pr_class "${PC_NWO:-o/r}" 5 "$PC_SHA" main "$PC/anchor") || rc=$?
    [ "$rc:$out" = "$want" ] || fail "pc1: $lbl (want $want got $rc:$out)"
}
pc 0:tests "a test- name" scripts/x/test-y.sh
pc 0:tests "each test rule" scripts/x/test_y.py scripts/test/a scripts/tests/b lib/fixtures/c scripts/evidence/drivers/h/1.sh web/a.test.ts
pc 0:code "a plain script beside a test" scripts/x/test-y.sh scripts/x/a.sh
pc 0:code "a docs file named test-x.md" docs/test-x.md
pc 0:code "a .md outside docs" README.md
pc 0:code "a test renamed from a code path" "scripts/tests/a scripts/a"
PC_COUNT=2 pc 1: "a short listing" scripts/tests/a
PC_HEAD=$OTHERSHA pc 1: "a moved head" scripts/tests/a
pc 0:trust "a trust path, tests or not" trust/test-a
PC_LIST=fail pc 1: "an unreadable trust list" scripts/tests/a
PC_LIST=404 PC_NWO=other/repo pc 0:trust "not-adopted" scripts/tests/a
pcg -C "$PC/anchor" commit -q --allow-empty -m two
pcg -C "$PC/anchor" push -q origin main
pcg -C "$PC/anchor" reset -q --hard HEAD~1
pc 0:trust "a trust hit with a stale anchor (the anchor refusal)" trust/a
exit "$FAIL"
) || FAIL=1

(
export HOME="$PINHOME" USER_SLUG=u GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset HIMMEL_REPO HANDOVER_DIR 2>/dev/null || true
LN_H="$ROOT/ng-harness"; LN_G="$ROOT/ng-root"
mkdir -p "$LN_H/scripts/lib" "$LN_G/.locks/go"
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_CONFIG
ngit() { git -C "$LN_H" -c user.name=t -c user.email=t@t "$@"; }
ngit init -q
ngit remote add origin https://github.com/o/r.git
ngit commit -q --allow-empty -m one; OLD=$(ngit rev-parse HEAD)
ngit commit -q --allow-empty -m two; NH=$(ngit rev-parse HEAD)
ngit commit -q --allow-empty -m three; NEWER=$(ngit rev-parse HEAD)
export HIMMEL_REPO="$LN_H"
HSCOPE=u/ng-harness
ng_go() { printf 'pr=%s\nhead=%s\nmac=%s\n' "$1" "$2" "$(pin_mac go_mac "$1" "$2" "${3:-o/r}")" > "$LN_G/.locks/go/$1.$2"; }
# shellcheck disable=SC2016
ng_rec() {
    local scope=$1 q=$2 v=$3 head=$4 pr=$5 at=$6 extra=${7:-} f
    f="$LN_G/$scope/verdicts/$q/judge-$q.md"
    mkdir -p "${f%/*}"
    printf '# VERDICT %s - judge\n\nwritten-at: %s\n\n## Verdict\n\n**%s** for head `%s`.\n\npr: %s\n' "$q" "$at" "$v" "$head" "$pr" > "$f"
    [ -z "$extra" ] || printf '%s\n' "$extra" >> "$f"
    printf 'mac: %s\n' "$(bash -c '. "$1"; go_verdict_mac "$2" "$3" "$4" < "$5"' _ "$GO_GATE_SRC" "$scope" "$q" "judge-$q" "$f")" >> "$f"
}
ng_reset() { rm -r "$LN_G"; mkdir -p "$LN_G/.locks/go"; ng_go 7 "$NH"; }
FOREIGN=2222222222222222222222222222222222222222
ng_run() {
    local lib="${NG_LIB:-$GO_GATE_SRC}" nwo="${NG_NWO:-o/r}" head="${NG_HEAD:-$NH}"
    rc=0; out=$(cd "${NG_CWD:-$ROOT}" && bash -c 'eval "$6"; . "$1"; go_gate 7 "$2" "$3" "$4"' _ "$lib" "$head" "$LN_G" "$nwo" x "${NG_PRE:-}" 2>/dev/null) || rc=$?
}
allowed() { ng_run; { [ "$rc" -eq 0 ] && [ -z "$out" ]; } || fail "$1 (rc=$rc): $out"; }
refused() { ng_run; case "$rc:$out" in "2:"*"$2"*) ;; *) fail "$1 (rc=$rc): $out" ;; esac; }
T1=2026-01-01T00:00:00Z; T2=2026-01-02T00:00:00Z
NG_LIB='' NG_NWO='' NG_HEAD='' NG_PRE='' NG_CWD=''

ng_reset
allowed "10b: a GO with no verdicts was not allowed with empty stdout"
ng_rec "$HSCOPE" K NO-GO "$NH" 7 "$T1" "nogo-cause: defect"
refused "10a: a NO-GO after the GO did not refuse and name the verdict" "verdict K holds a NO-GO"
NG_PRE='go_head_nogo() { return 0; }; export -f go_head_nogo'
refused "10h: an exported go_head_nogo of the caller was trusted" "verdict K holds a NO-GO"
NG_PRE=''

ng_reset
ng_rec "$HSCOPE" K NO-GO "$NH" 7 "$T1" "nogo-cause: ci"
ng_rec "$HSCOPE" K2 GO "$NH" 7 "$T2" "supersedes: K/judge-K:$(bash -c '. "$1"; _go_sha256 < "$2"' _ "$GO_GATE_SRC" "$LN_G/$HSCOPE/verdicts/K/judge-K.md")"
mv "$LN_G/$HSCOPE/verdicts/K2/judge-K2.md" "$ROOT/ng-k2"
refused "10c: baseline, the NO-GO alone did not refuse" "NO-GO"
mkdir -p "$LN_G/$HSCOPE/verdicts/K2"; mv "$ROOT/ng-k2" "$LN_G/$HSCOPE/verdicts/K2/judge-K2.md"
allowed "10c: a NO-GO a newer signed GO names still refused"

ng_reset
ng_rec "$HSCOPE" K NO-GO "$OLD" 7 "$T1" "nogo-cause: defect"
refused "10d: an uncovered NO-GO at an earlier head did not refuse and name the verdict" "verdict K holds a NO-GO for the earlier head"
ng_rec "$HSCOPE" K2 GO "$NH" 7 "$T2" $'model: claude-opus-5-6\neffort: high'
allowed "10d: a later signed judge GO did not cover the earlier NO-GO"
ng_reset
ng_rec "$HSCOPE" K NO-GO "$OLD" 7 "$T1" "nogo-cause: defect"
ng_rec "$HSCOPE" K2 GO "$NEWER" 7 "$T2" $'model: claude-opus-5-6\neffort: high'
refused "10d: a judge GO past the merged head covered the earlier NO-GO" "for the earlier head"
ng_reset
ng_rec "$HSCOPE" K NO-GO "$FOREIGN" 7 "$T1" "nogo-cause: defect"
refused "10d: a NO-GO at a commit missing from the checkout did not refuse" "cannot tell whether the NO-GO of K"
ng_reset
ng_rec "$HSCOPE" K NO-GO "$OLD" 7 "$T1" "nogo-cause: defect"
mkdir "$LN_G/$HSCOPE/verdicts/K/judge-bad.md"
refused "10d: an unreadable record beside an earlier NO-GO did not refuse" "cannot"
ng_reset
ng_rec "$HSCOPE" K NO-GO "$NEWER" 7 "$T1" "nogo-cause: defect"
refused "10d: a NO-GO at a descendant head did not refuse" "after the judged head"

ng_reset
ng_rec "$HSCOPE" K NO-GO "$NH" 8 "$T1" "nogo-cause: defect"
allowed "10e: another pull request's NO-GO refused"

ng_reset
ng_rec "$HSCOPE" K NO-GO "$NH" 7 "$T1" "nogo-cause: defect"
mkdir "$LN_G/$HSCOPE/verdicts/K/judge-bad.md"
refused "10f: a record that cannot be read did not refuse" "cannot"
if [ "$(id -u)" -eq 0 ]; then
    echo "NOTE: 10f chmod-000 folder row not run as root (root reads a mode-000 folder); the directory-as-record row above covers the unreadable refusal"
else
    ng_reset; mkdir -p "$LN_G/$HSCOPE/verdicts/K"; chmod 000 "$LN_G/$HSCOPE/verdicts"
    refused "10f: an unreadable verdict folder did not refuse" "cannot"
    chmod 700 "$LN_G/$HSCOPE/verdicts"
fi
ng_reset
NGL="$ROOT/ng-lib"; mkdir -p "$NGL"; cp -R "$(dirname "$GO_GATE_SRC")/." "$NGL/"; rm "$NGL/go-head-nogo.sh"
NG_LIB="$NGL/go-gate.sh"
mkdir -p "$LN_G/$HSCOPE/verdicts"
allowed "10f: a library folder without go-head-nogo.sh refused a valid GO"
ng_rec "$HSCOPE" K NO-GO "$NH" 7 "$T1" "nogo-cause: defect"
refused "10f: a library folder without go-head-nogo.sh missed the late NO-GO" "verdict K holds a NO-GO"
NG_LIB=''
cdp=$(cd "$ROOT" && CDPATH="$ROOT" bash -c '. ng-lib/go-gate.sh; printf %s "$_GO_GATE_DIR"')
[ "$cdp" = "$(cd "$NGL" && pwd -P)" ] || fail "10k: CDPATH changed the library folder: $cdp"
ng_reset
NG_NWO=a/b/c; NG_HEAD=$FOREIGN; ng_go 7 "$FOREIGN" a/b/c
allowed "10f: a handover root with no verdict folder needed a scope"
mkdir -p "$LN_G/$HSCOPE/verdicts"
NG_PRE='git() { case "$*" in *--get-regexp*) return 128 ;; esac; command git "$@"; }'
refused "10l: a failed read of the remotes did not refuse" "remotes of"
NG_PRE=''
refused "10f: an unresolved verdict scope did not refuse" "scope for a/b/c"
NG_NWO=''; NG_HEAD=''
ng_reset
ngit remote remove origin
allowed "10f: a handover root with no verdict folder needed an origin"
ng_rec "$HSCOPE" K NO-GO "$NH" 7 "$T1" "nogo-cause: defect"
refused "10f: an anchor with no origin and verdicts did not refuse" "origin of"
ngit remote add origin https://github.com/o/r.git

ng_reset
ngit remote add upstream https://github.com/up/repo.git
NG_NWO=up/repo; ng_go 7 "$NH" up/repo
allowed "10g: a handover root with no verdict folder needed to tell himmel apart"
ng_rec "$HSCOPE" K NO-GO "$NH" 7 "$T1" "nogo-cause: defect"
refused "10g: a non-origin remote of the harness was taken for an adopted repository" "not its origin"
NG_HEAD=$FOREIGN; ng_go 7 "$FOREIGN" up/repo
# shellcheck disable=SC2016
NG_PRE='tr() { local i; i=$(cat); case $i in *remote.*) return 1 ;; esac; printf %s "$i" | command tr "$@"; }'
refused "10m: a failed lower-casing of the remotes did not refuse" "cannot be lower-cased"
printf '[remote "origin"]\n\turl = https://github.com/o/r.git\n' > "$ROOT/ng-gitconfig"
NG_PRE="export GIT_CONFIG='$ROOT/ng-gitconfig'"
refused "10n: a caller's GIT_CONFIG hid a non-origin remote of the harness" "not its origin"
NG_HEAD='' NG_PRE=''
ngit remote remove upstream
ng_go 7 "$NH" up/repo
mkdir "$ROOT/ng-objects"
NG_PRE="export GIT_OBJECT_DIRECTORY='$ROOT/ng-objects'"
refused "10o: a caller's GIT_OBJECT_DIRECTORY hid the harness head" "the head is a commit there"
NG_PRE='' NG_NWO=''

ng_reset
NG_NWO=acme/widget; NG_HEAD=$FOREIGN; ng_go 7 "$FOREIGN" acme/widget
ng_rec "$HSCOPE" K NO-GO "$FOREIGN" 7 "$T1" "nogo-cause: defect"
allowed "10g: himmel's NO-GO refused an adopted repository's merge"
ng_rec u/acme--widget A NO-GO "$FOREIGN" 7 "$T1" "nogo-cause: defect"
refused "10g: an adopted repository's own NO-GO did not refuse" "verdict A holds a NO-GO"
NG_NWO=''; NG_HEAD=''

LN_A="$ROOT/ng-adopted"
agit() { git -C "$LN_A" -c user.name=t -c user.email=t@t "$@"; }
git init -q "$LN_A"
agit commit -q --allow-empty -m a1; AX=$(agit rev-parse HEAD)
agit commit -q --allow-empty -m a2; AY=$(agit rev-parse HEAD)
ng_reset
NG_NWO=acme/widget; NG_HEAD=$AY; NG_CWD=$LN_A; ng_go 7 "$AY" acme/widget
ng_rec "$HSCOPE" K NO-GO "$AX" 7 "$T1" "nogo-cause: defect"
allowed "10p: himmel's earlier NO-GO refused an adopted repository's merge"
ng_rec u/acme--widget A NO-GO "$AX" 7 "$T1" "nogo-cause: defect"
refused "10p: an adopted repository's own earlier NO-GO did not refuse" "verdict A holds a NO-GO for the earlier head"
ng_rec u/acme--widget A2 GO "$AY" 7 "$T2" $'model: claude-opus-5-6\neffort: high\nrepo: acme/widget'
allowed "10p: an adopted repository's own judge GO did not cover its earlier NO-GO"
NG_NWO=''; NG_HEAD=''; NG_CWD=''

ng_reset
ngit remote set-url origin https://github.com/o/old-name.git
ng_rec "$HSCOPE" K NO-GO "$NH" 7 "$T1" "nogo-cause: defect"
refused "10j: a renamed repository's harness head was taken for an adopted repository" "the head is a commit there"
ngit remote set-url origin https://github.com/o/r.git

HS="$(cd "$(dirname "$BLOCK_CR_MERGE_SRC")" && pwd)"
HSUITE="$HS/test-block-unresolved-cr-merge.sh"
HFX="$ROOT/ng-hook"
sed -n '/^new_fixture() {/,/^}/p' "$HSUITE" | sed -e "s|abc123|$NH|g" > "$ROOT/ng-fixture.sh"
grep -q '^new_fixture() {' "$ROOT/ng-fixture.sh" || fail "10i: new_fixture is gone from $HSUITE"
ng_hook() {
    rc=0
    printf '{"tool_name":"Bash","tool_input":{"command":"gh pr merge 42 --squash --match-head-commit %s"},"cwd":"%s"}' "$NH" "$HFX/repo" > "$ROOT/ng-payload"
    out=$(cd "$HFX/repo" && PATH="$HFX/bin:$PATH" GH_STUB_MODE=clean GH_STUB_LOG="$ROOT/ng-gh.log" GH_STUB_NWO=o/r GH_STUB_PR_NWO=o/r \
        GH_READ_ENV_ROOT="$HFX/ghread-none" HIMMEL_CONSOLE_LEG=1 HANDOVER_DIR="$LN_G" \
        CRITICS_BASE_JSON="$HS/../handover/critics.json" CRITICS_LOCAL_JSON="$ROOT/none.json" \
        _as_claude bash "$BLOCK_CR_MERGE_SRC" < "$ROOT/ng-payload" 2>&1) || rc=$?
}
( export SCRIPT_DIR="$HS"; . "$ROOT/ng-fixture.sh"; new_fixture "$HFX" ) >/dev/null 2>&1
export HOME="$PINHOME"
ng_reset; ng_go 42 "$NH"
ng_hook; [ "$rc" -eq 0 ] || fail "10i: the real hook refused a GO with no NO-GO (rc=$rc): $out"
ng_rec "$HSCOPE" K NO-GO "$NH" 42 "$T1" "nogo-cause: defect"
ng_hook; case "$rc:$out" in "2:"*"verdict K holds a NO-GO"*) ;; *) fail "10i: the real hook let a NO-GO after the GO through (rc=$rc): $out" ;; esac
exit "$FAIL"
) || FAIL=1

if [ "$FAIL" -eq 0 ]; then
    echo "PASS: test-go-gate.sh"
    exit 0
fi
exit 1
