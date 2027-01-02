#!/usr/bin/env bash
# Tests for scripts/lib/load-dotenv.sh.
# Each case runs load_dotenv in its own $(...) subshell to isolate the
# exported env between cases — the subshell-scoped export is intentional.
# shellcheck disable=SC2030,SC2031
set -uo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE GIT_OBJECT_DIRECTORY

LIB="$(cd "$(dirname "$0")" && pwd)/load-dotenv.sh"
# shellcheck source=load-dotenv.sh
# shellcheck disable=SC1091
. "$LIB"
# shellcheck source=canon-path.sh
# shellcheck disable=SC1091
. "$(dirname "$LIB")/canon-path.sh"

FAILED=0
assert_eq() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label — expected '$expected', got '$actual'"
        FAILED=$((FAILED + 1))
    fi
}
assert_eq_fp() {
    local label="$1" expected="$2" actual="$3"
    if [ "$expected" = "$actual" ]; then
        echo "PASS $label"
    else
        echo "FAIL $label — got a value of length ${#actual}, sha256 $(printf '%s' "$actual" | { sha256sum 2>/dev/null || shasum -a 256; } | cut -c1-12)"
        FAILED=$((FAILED + 1))
    fi
}

unset HIMMEL_SECRETS_KEYRING

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/himmel-config"
export HIMMEL_CONFIG_DIR="$TMP/himmel-config"
export HIMMEL_POLICY_FOLLOWS_HOME=1

KBIN="$TMP/kbin"
mkdir -p "$KBIN"
export KSTUB_STORE="$TMP/keyring.tsv" KSTUB_LOG="$TMP/keyring.log" KSTUB_LOCKED=false
: >"$KSTUB_STORE"
cat >"$KBIN/secret-tool" <<'STUB'
#!/usr/bin/env bash
printf 'secret-tool[%s] %s\n' "${DBUS_SESSION_BUS_ADDRESS:-}" "$*" >>"$KSTUB_LOG"
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
    echo 'secret-tool: Cannot autolaunch D-Bus without X11 $DISPLAY' >&2
    exit 1
fi
verb="$1"; shift
[ "${1:-}" = --all ] && shift
if [ "$verb" = store ]; then shift 2; fi
q=""
while [ "$#" -ge 2 ]; do q="$q $1=$2"; shift 2; done
case "$verb" in
    store) IFS= read -r val || true; printf '%s\t%s\n' "${q# }" "$val" >>"$KSTUB_STORE"; exit 0 ;;
esac
rc=1
while IFS="$(printf '\t')" read -r attrs val; do
    m=1
    for p in $q; do case " $attrs " in *" $p "*) ;; *) m=0 ;; esac; done
    [ "$m" = 1 ] || continue
    case "$verb" in
        lookup) printf '%s' "$val"; exit 0 ;;
        # As libsecret's secret-tool.c: the item lines and the secret go to
        # stdout (g_print), the attribute lines to stderr (g_printerr).
        search)
            printf '[/stub]\nlabel = stub\nsecret = %s\n' "$val"
            for p in $attrs; do printf 'attribute.%s = %s\n' "${p%%=*}" "${p#*=}" >&2; done
            rc=0 ;;
    esac
done <"$KSTUB_STORE"
# A search that matches nothing exits 0, as libsecret's does.
[ "$verb" = search ] && exit 0
exit "$rc"
STUB
cat >"$KBIN/busctl" <<'STUB'
#!/usr/bin/env bash
printf 'busctl[%s] %s\n' "${DBUS_SESSION_BUS_ADDRESS:-}" "$*" >>"$KSTUB_LOG"
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    echo 'Failed to set bus address: $DBUS_SESSION_BUS_ADDRESS and $XDG_RUNTIME_DIR not defined (consider using --machine=<user>@.host --user to connect to bus of other user)' >&2
    exit 1
fi
[ -n "${KSTUB_HANG:-}" ] && exec sleep 10
case "$*" in
    *Unlock*) echo unlock-called >>"$KSTUB_LOG" ;;
    *" Locked") echo "b ${KSTUB_LOCKED:-false}" ;;
esac
STUB
chmod +x "$KBIN/secret-tool" "$KBIN/busctl"
export PATH="$KBIN:$PATH"
export DBUS_SESSION_BUS_ADDRESS="unix:path=$TMP/stub-bus"
kreset() { : >"$KSTUB_STORE"; : >"$KSTUB_LOG"; }

REPO="$TMP/repo"
mkdir -p "$REPO"
git -C "$REPO" init --quiet

printf 'HANDOVER_DIR=/c/some/path/handovers\n' > "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR && load_dotenv HANDOVER_DIR && printf '%s' "${HANDOVER_DIR:-<unset>}" )
assert_eq "T1 sets unset key" "/c/some/path/handovers" "$got"

got=$( cd "$REPO" && export HANDOVER_DIR=/live/value && load_dotenv HANDOVER_DIR && printf '%s' "$HANDOVER_DIR" )
assert_eq "T2 live env wins" "/live/value" "$got"

rm -f "$REPO/.env"
out=$( cd "$REPO" && unset HANDOVER_DIR && load_dotenv HANDOVER_DIR; rc=$?; printf '%s|%s' "${HANDOVER_DIR:-<unset>}" "$rc" )
assert_eq "T3 missing .env no-op" "<unset>|0" "$out"

printf 'HANDOVER_DIR=/c/crlf/path\r\n' > "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR && load_dotenv HANDOVER_DIR && printf '[%s]' "$HANDOVER_DIR" )
assert_eq "T4 CRLF stripped" "[/c/crlf/path]" "$got"

printf '# comment\n\nnot-a-kv-line\n  HANDOVER_DIR =  /c/spaced/path  \n' > "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR && load_dotenv HANDOVER_DIR && printf '[%s]' "$HANDOVER_DIR" )
assert_eq "T5 trims + skips noise" "[/c/spaced/path]" "$got"

printf 'HANDOVER_DIR=/first\nHANDOVER_DIR=/second\n' > "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR && load_dotenv HANDOVER_DIR && printf '%s' "$HANDOVER_DIR" )
assert_eq "T6 first match wins" "/first" "$got"

printf 'HANDOVER_DIR=/c/h\nUSER_SLUG=tester\nTEST_ANTHROPIC_API_KEY=dummy\n' > "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR USER_SLUG TEST_ANTHROPIC_API_KEY && load_dotenv && printf '%s|%s|%s' "${HANDOVER_DIR:-<unset>}" "${USER_SLUG:-<unset>}" "${TEST_ANTHROPIC_API_KEY:-<unset>}" )
assert_eq "shared-loader-without-list-exports-nothing" "<unset>|<unset>|<unset>" "$got"
got=$( unset HANDOVER_DIR USER_SLUG && load_dotenv --root "$REPO" && printf '%s|%s' "${HANDOVER_DIR:-<unset>}" "${USER_SLUG:-<unset>}" )
assert_eq "shared-loader-root-without-list-exports-nothing" "<unset>|<unset>" "$got"

printf 'HANDOVER_DIR=/c/h\nOTHER_KEY=should-not-load\n' > "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR OTHER_KEY && load_dotenv HANDOVER_DIR && printf '%s|%s' "$HANDOVER_DIR" "${OTHER_KEY:-<unset>}" )
assert_eq "T8 only requested keys" "/c/h|<unset>" "$got"

git -C "$REPO" config user.email t@example.com
git -C "$REPO" config user.name tester
git -C "$REPO" commit --allow-empty -q -m init
printf 'HANDOVER_DIR=/c/primary/handovers\n' > "$REPO/.env"
WT="$TMP/wt"
git -C "$REPO" worktree add -q "$WT" -b wt-branch
got=$( cd "$WT" && unset HANDOVER_DIR && load_dotenv HANDOVER_DIR && printf '%s' "${HANDOVER_DIR:-<unset>}" )
assert_eq "T9 worktree reads primary .env" "/c/primary/handovers" "$got"
git -C "$REPO" worktree remove --force "$WT" 2>/dev/null || true

NONGIT="$TMP/nongit"
mkdir -p "$NONGIT/scripts/lib"
cp "$LIB" "$NONGIT/scripts/lib/load-dotenv.sh"
if [ -e "$NONGIT/.env" ]; then
    echo "FAIL T10 setup — scratch root unexpectedly has a .env"
    FAILED=$((FAILED + 1))
fi
# shellcheck disable=SC1091
out=$( cd "$NONGIT" && unset HANDOVER_DIR && . "$NONGIT/scripts/lib/load-dotenv.sh" && load_dotenv HANDOVER_DIR; rc=$?; printf '%s|%s' "${HANDOVER_DIR:-<unset>}" "$rc" )
assert_eq "T10 git-absent fallback clean no-op" "<unset>|0" "$out"

ROOTDIR="$TMP/explicit-root"
mkdir -p "$ROOTDIR"
printf 'HIMMEL_INITIATIVE=prcheck,pr\n' > "$ROOTDIR/.env"

got=$( cd "$NONGIT" && unset HIMMEL_INITIATIVE && load_dotenv --root "$ROOTDIR" HIMMEL_INITIATIVE && printf '%s' "${HIMMEL_INITIATIVE:-<unset>}" )
assert_eq "T11 --root loads its .env" "prcheck,pr" "$got"

DECOY="$TMP/decoy"; mkdir -p "$DECOY"; git -C "$DECOY" init --quiet
printf 'HIMMEL_INITIATIVE=DECOY_VALUE\n' > "$DECOY/.env"
got=$( cd "$DECOY" && unset HIMMEL_INITIATIVE && load_dotenv --root "$ROOTDIR" HIMMEL_INITIATIVE && printf '%s' "$HIMMEL_INITIATIVE" )
assert_eq "T12 --root ignores CWD repo .env" "prcheck,pr" "$got"

got=$( cd "$NONGIT" && export HIMMEL_INITIATIVE=live && load_dotenv --root "$ROOTDIR" HIMMEL_INITIATIVE && printf '%s' "$HIMMEL_INITIATIVE" )
assert_eq "T13 --root non-clobbering" "live" "$got"

out=$( cd "$NONGIT" && unset HIMMEL_INITIATIVE && load_dotenv --root "$NONGIT" HIMMEL_INITIATIVE; rc=$?; printf '%s|%s' "${HIMMEL_INITIATIVE:-<unset>}" "$rc" )
assert_eq "T14 --root no .env no-op" "<unset>|0" "$out"

canon() { canon_path_native "$1" 2>/dev/null; }
PFREPO="$TMP/pf-repo"; mkdir -p "$PFREPO"; git -C "$PFREPO" init --quiet
git -C "$PFREPO" config user.email t@example.com
git -C "$PFREPO" config user.name tester
git -C "$PFREPO" commit --allow-empty -q -m init
printf 'CLIPROXY_API_KEY=pk-from-primary\n' > "$PFREPO/.env"   # gitleaks:allow
PFWT="$TMP/pf-wt"
git -C "$PFREPO" worktree add -q "$PFWT" -b pf-branch

root=$( _load_dotenv_primary_for "$PFWT" 2>/dev/null )
assert_eq "T15 worktree → primary root" "$(canon "$PFREPO")" "$(canon "$root")"
adv=$( _load_dotenv_primary_for "$PFWT" 2>&1 1>/dev/null )
case "$adv" in *"reading the primary checkout's .env"*) echo "PASS T15 advisory emitted" ;; *) echo "FAIL T15 advisory — got: $adv"; FAILED=$((FAILED + 1)) ;; esac

assert_eq "T16 primary unchanged" "$(canon "$PFREPO")" "$(canon "$(_load_dotenv_primary_for "$PFREPO" 2>/dev/null)")"
adv=$( _load_dotenv_primary_for "$PFREPO" 2>&1 1>/dev/null )
if [ -z "$adv" ]; then echo "PASS T16 no advisory on primary"; else echo "FAIL T16 advisory leaked: $adv"; FAILED=$((FAILED + 1)); fi

rm -f "$PFREPO/.env"
root=$( _load_dotenv_primary_for "$PFWT" 2>/dev/null )
assert_eq "T17 both-missing returns candidate" "$(canon "$PFWT")" "$(canon "$root")"
adv=$( _load_dotenv_primary_for "$PFWT" 2>&1 1>/dev/null )
if [ -z "$adv" ]; then echo "PASS T17 no advisory on both-missing"; else echo "FAIL T17 advisory leaked: $adv"; FAILED=$((FAILED + 1)); fi
printf 'CLIPROXY_API_KEY=pk-from-primary\n' > "$PFREPO/.env"   # gitleaks:allow  (restore for T18)

got=$( cd "$PFWT" && unset CLIPROXY_API_KEY && load_dotenv --root "$(_load_dotenv_primary_for "$PFWT")" CLIPROXY_API_KEY && printf '%s' "${CLIPROXY_API_KEY:-<unset>}" )
assert_eq_fp "T18 load_dotenv via helper finds primary key" "pk-from-primary" "$got"

PFNONGIT="$TMP/pf-nongit"; mkdir -p "$PFNONGIT"
assert_eq "T19 non-git returns candidate" "$(canon "$PFNONGIT")" "$(canon "$(_load_dotenv_primary_for "$PFNONGIT" 2>/dev/null)")"
adv=$( _load_dotenv_primary_for "$PFNONGIT" 2>&1 1>/dev/null )
if [ -z "$adv" ]; then echo "PASS T19 no advisory on non-git"; else echo "FAIL T19 advisory leaked: $adv"; FAILED=$((FAILED + 1)); fi

PFWTNEST="$PFWT/nested"; mkdir -p "$PFWTNEST"
root=$( _load_dotenv_primary_for "$PFWTNEST" 2>/dev/null )
assert_eq "T20 nested-in-worktree returns candidate" "$(canon "$PFWTNEST")" "$(canon "$root")"
adv=$( _load_dotenv_primary_for "$PFWTNEST" 2>&1 1>/dev/null )
if [ -z "$adv" ]; then echo "PASS T20 no advisory on nested-in-worktree"; else echo "FAIL T20 advisory leaked: $adv"; FAILED=$((FAILED + 1)); fi

PFPRIMNEST="$PFREPO/nested"; mkdir -p "$PFPRIMNEST"
root=$( _load_dotenv_primary_for "$PFPRIMNEST" 2>/dev/null )
assert_eq "T21 nested-in-primary returns candidate" "$(canon "$PFPRIMNEST")" "$(canon "$root")"
adv=$( _load_dotenv_primary_for "$PFPRIMNEST" 2>&1 1>/dev/null )
if [ -z "$adv" ]; then echo "PASS T21 no advisory on nested-in-primary"; else echo "FAIL T21 advisory leaked: $adv"; FAILED=$((FAILED + 1)); fi

git -C "$PFREPO" worktree remove --force "$PFWT" 2>/dev/null || true

printf 'DOTENV_KEEP=from-file\n' > "$REPO/.env"
got=$( cd "$REPO" && export DOTENV_KEEP= && load_dotenv DOTENV_KEEP && printf '<%s>' "$DOTENV_KEEP" )
assert_eq "T22 set-empty env is filled from .env" "<from-file>" "$got"

printf 'DOTENV_KEEP=from-file\n' > "$REPO/.env"
got=$( cd "$REPO" && export DOTENV_KEEP=live && load_dotenv DOTENV_KEEP && printf '<%s>' "$DOTENV_KEEP" )
assert_eq "T22b live non-empty env is not clobbered" "<live>" "$got"

printf 'XDOTENV_ANCHOR=decoy\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_ANCHOR && load_dotenv DOTENV_ANCHOR && printf '%s' "${DOTENV_ANCHOR:-<unset>}" )
assert_eq "T23 key match is anchored" "<unset>" "$got"

printf 'DOTENV_DUP=\nDOTENV_DUP=second\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_DUP && load_dotenv DOTENV_DUP && printf '<%s>' "$DOTENV_DUP" )
assert_eq "T24 empty first duplicate wins" "<>" "$got"

incompatible=$(grep -En '(^|[[:space:]])(declare|local)[[:space:]]+-A|(^|[[:space:]])(mapfile|readarray)([[:space:]]|$)|\$\{[^}]*(\^\^|,,)|\[\[[^]]*[[:space:]]-v[[:space:]]' "$LIB" || true)
assert_eq "T25 Bash 3.2-compatible constructs" "" "$incompatible"

MISSING_ROOT="$TMP/missing-explicit-root"
mkdir -p "$MISSING_ROOT"
out=$( cd "$NONGIT" && unset DOTENV_MISSING && load_dotenv --root "$MISSING_ROOT" DOTENV_MISSING; rc=$?; printf '%s|%s' "${DOTENV_MISSING:-<unset>}" "$rc" )
assert_eq "T26 missing .env fails open" "<unset>|0" "$out"

printf 'root=ROOTVAL\nkeys=KEYSVAL\nenvfile=ENVFILEVAL\nkey=KEYVAL\nline=LINEVAL\nval=VALVAL\npending=PENDINGVAL\nDOTENV_LOCAL_CONTROL=CONTROLVAL\n' > "$REPO/.env"
got=$( cd "$REPO" && unset root keys envfile key line val pending DOTENV_LOCAL_CONTROL && load_dotenv root keys envfile key line val pending DOTENV_LOCAL_CONTROL && printf '%s|%s|%s|%s|%s|%s|%s|%s' "${root:-<unset>}" "${keys:-<unset>}" "${envfile:-<unset>}" "${key:-<unset>}" "${line:-<unset>}" "${val:-<unset>}" "${pending:-<unset>}" "${DOTENV_LOCAL_CONTROL:-<unset>}" )
assert_eq "T27 local-name keys load" "ROOTVAL|KEYSVAL|ENVFILEVAL|KEYVAL|LINEVAL|VALVAL|PENDINGVAL|CONTROLVAL" "$got"

printf 'JIRA_PROJECT_KEY=HIMMEL                            # default project for jira ops\n' > "$REPO/.env"
got=$( cd "$REPO" && unset JIRA_PROJECT_KEY && load_dotenv JIRA_PROJECT_KEY && printf '<%s>' "$JIRA_PROJECT_KEY" )
assert_eq "T28 inline comment is stripped (.env.example:64 verbatim)" "<HIMMEL>" "$got"

printf 'DOTENV_C1=value #comment\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_C1 && load_dotenv DOTENV_C1 && printf '<%s>' "$DOTENV_C1" )
assert_eq "T28b one space before # is a comment" "<value>" "$got"

printf 'DOTENV_URL=http://x/#frag\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_URL && load_dotenv DOTENV_URL && printf '<%s>' "$DOTENV_URL" )
assert_eq "T29 unspaced # stays in the value" "<http://x/#frag>" "$got"

printf 'DOTENV_TOKEN="abc #def"\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_TOKEN && load_dotenv DOTENV_TOKEN && printf '<%s>' "$DOTENV_TOKEN" )
assert_eq "T29b quoted # is data" '<"abc #def">' "$got"

printf "DOTENV_QC='a b' # trailing note\n" > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_QC && load_dotenv DOTENV_QC && printf '<%s>' "$DOTENV_QC" )
assert_eq "T29c comment after a quoted value is stripped" "<'a b'>" "$got"

printf 'DOTENV_UQ="abc # def\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_UQ && load_dotenv DOTENV_UQ && printf '<%s>' "$DOTENV_UQ" )
assert_eq "T29d unterminated quote keeps the remainder" '<"abc # def>' "$got"

printf 'DOTENV_PLAIN=a b  c\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_PLAIN && load_dotenv DOTENV_PLAIN && printf '<%s>' "$DOTENV_PLAIN" )
assert_eq "T30 comment-free value is unchanged" "<a b  c>" "$got"

printf 'DOTENV_ONLYC=  # nothing here\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_ONLYC && load_dotenv DOTENV_ONLYC && printf '<%s>' "$DOTENV_ONLYC" )
assert_eq "T30b comment-only value is empty" "<>" "$got"

printf "DOTENV_APOS=don't # note\n" > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_APOS && load_dotenv DOTENV_APOS && printf '<%s>' "$DOTENV_APOS" )
assert_eq "T31 apostrophe in unquoted value is data, comment still stripped" "<don't>" "$got"

printf 'DOTENV_ESCQ="abc \\" # data"\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_ESCQ && load_dotenv DOTENV_ESCQ && printf '<%s>' "$DOTENV_ESCQ" )
assert_eq 'T32 escaped quote does not close, value kept whole' '<"abc \" # data">' "$got"

printf 'DOTENV_QCOM="abc" # note\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_QCOM && load_dotenv DOTENV_QCOM && printf '<%s>' "$DOTENV_QCOM" )
assert_eq 'T33 comment after a closed quoted value is stripped' '<"abc">' "$got"

printf 'DOTENV_LWSQ=   "abc # def" # trail\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_LWSQ && load_dotenv DOTENV_LWSQ && printf '<%s>' "$DOTENV_LWSQ" )
assert_eq "T34 leading whitespace before opening quote is skipped" '<"abc # def">' "$got"

bsq_line="DOTENV_BSQ='C:\\' # note"
printf '%s\n' "$bsq_line" > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_BSQ && load_dotenv DOTENV_BSQ && printf '<%s>' "$DOTENV_BSQ" )
assert_eq "T35 single-quoted trailing backslash is literal, comment stripped" "<'C:\\'>" "$got"

bsq_line="DOTENV_BSQ2='a\\b' # note"
printf '%s\n' "$bsq_line" > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_BSQ2 && load_dotenv DOTENV_BSQ2 && printf '<%s>' "$DOTENV_BSQ2" )
assert_eq "T36 single-quoted mid-value backslash is literal" "<'a\\b'>" "$got"

CACHEDIR="$TMP/cache-himmel"
mkdir -p "$CACHEDIR"
printf 'DOTENV_CACHE=from-cache-dir\n' > "$CACHEDIR/.env"
rm -f "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_CACHE && HIMMELCTL_CACHE_DIR="$CACHEDIR" load_dotenv DOTENV_CACHE && printf '%s' "${DOTENV_CACHE:-<unset>}" )
assert_eq "T37 cache-dir .env found when in-tree root has none" "from-cache-dir" "$got"

printf 'DOTENV_CACHE=from-in-tree\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_CACHE && HIMMELCTL_CACHE_DIR="$CACHEDIR" load_dotenv DOTENV_CACHE && printf '%s' "${DOTENV_CACHE:-<unset>}" )
assert_eq "T38 cache-dir .env wins over in-tree" "from-cache-dir" "$got"

EMPTYCACHE="$TMP/cache-empty"
mkdir -p "$EMPTYCACHE"
printf 'DOTENV_CACHE=from-in-tree\n' > "$REPO/.env"
got=$( cd "$REPO" && unset DOTENV_CACHE && HIMMELCTL_CACHE_DIR="$EMPTYCACHE" load_dotenv DOTENV_CACHE && printf '%s' "${DOTENV_CACHE:-<unset>}" )
assert_eq "T39 no cache-dir .env falls back to in-tree" "from-in-tree" "$got"

printf 'DOTENV_CACHE=from-root-flag\n' > "$ROOTDIR/.env"
got=$( cd "$NONGIT" && unset DOTENV_CACHE && HIMMELCTL_CACHE_DIR="$CACHEDIR" load_dotenv --root "$ROOTDIR" DOTENV_CACHE && printf '%s' "${DOTENV_CACHE:-<unset>}" )
assert_eq "T40 --root bypasses the cache dir entirely" "from-root-flag" "$got"
rm -f "$ROOTDIR/.env"

if [ "$(uname -s)" = Darwin ]; then
    echo "SKIP K1-K8:the macOS Keychain backend is a follow-up; the resolver skips the keyring on Darwin"
else
PROJ=$(cd "$REPO" && pwd -P)

kreset
printf 'service=himmel key=TEST_KR_TOKEN scope=user\tfake-keyring-value\n' >"$KSTUB_STORE"
rm -f "$REPO/.env"
got=$( cd "$REPO" && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>/dev/null && printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K1 keyring serves a secret key with no .env" "fake-keyring-value" "$got"

kreset
printf 'service=himmel key=TEST_KR_TOKEN scope=user\tfake-keyring-value\n' >"$KSTUB_STORE"
SECONDS=0
got=$( cd "$REPO" && export KSTUB_LOCKED=true && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>"$TMP/k2.err"; printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
k2_secs=$SECONDS
assert_eq "K2 locked keyring serves nothing" "<unset>" "$got"
assert_eq "K2 one 'keyring locked' line" "1" "$(grep -c 'keyring locked' "$TMP/k2.err")"
assert_eq "K2 no lookup and no unlock on a locked keyring" "0" "$(grep -c 'secret-tool\|unlock-called' "$KSTUB_LOG")"
assert_eq "K2 returns within 3 s" "yes" "$([ "$k2_secs" -le 3 ] && echo yes || echo "no (${k2_secs}s)")"

kreset
SECONDS=0
got=$( cd "$REPO" && export KSTUB_HANG=1 && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>/dev/null; printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
k2_secs=$SECONDS
assert_eq "K2b hung bus serves nothing" "<unset>" "$got"
assert_eq "K2b hung bus returns within 3 s" "yes" "$([ "$k2_secs" -le 3 ] && echo yes || echo "no (${k2_secs}s)")"

RT="$TMP/rt"
mkdir -p "$RT"
python3 -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' "$RT/bus"
kreset
printf 'service=himmel key=TEST_KR_TOKEN scope=user\tfake-keyring-value\n' >"$KSTUB_STORE"
# shellcheck disable=SC2016 # the body expands in the child shell
got=$( cd "$REPO" && env -i HOME="$HOME" PATH="$KBIN:/usr/bin:/bin" KSTUB_STORE="$KSTUB_STORE" KSTUB_LOG="$KSTUB_LOG" HIMMEL_SECRETS_RUNTIME_DIR="$RT" \
    bash -c '. "$1"; load_dotenv TEST_KR_TOKEN 2>/dev/null; printf "%s" "${TEST_KR_TOKEN:-<unset>}"' _ "$LIB" )
assert_eq "K3 cron-shaped env resolves through the runtime-dir bus" "fake-keyring-value" "$got"
assert_eq "K3 the lookup used the runtime-dir bus" "yes" "$(grep -q "secret-tool\[unix:path=$RT/bus\]" "$KSTUB_LOG" && echo yes || echo no)"

CRED="$TMP/creds"
mkdir -p "$CRED"
printf 'from-credentials\n' >"$CRED/TEST_KR_TOKEN"
kreset
printf 'service=himmel key=TEST_KR_TOKEN scope=user\tfrom-keyring\n' >"$KSTUB_STORE"
printf 'TEST_KR_TOKEN=from-dotenv\n' >"$REPO/.env"
got=$( cd "$REPO" && export TEST_KR_TOKEN=from-env CREDENTIALS_DIRECTORY="$CRED" && load_dotenv TEST_KR_TOKEN 2>/dev/null && printf '%s' "$TEST_KR_TOKEN" )
assert_eq "K4 process env beats every backend" "from-env" "$got"
got=$( cd "$REPO" && export CREDENTIALS_DIRECTORY="$CRED" && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>/dev/null && printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K4 CREDENTIALS_DIRECTORY beats the keyring" "from-credentials" "$got"
got=$( cd "$REPO" && unset TEST_KR_TOKEN CREDENTIALS_DIRECTORY && load_dotenv TEST_KR_TOKEN 2>/dev/null && printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K4 keyring beats .env" "from-keyring" "$got"
kreset
got=$( cd "$REPO" && unset TEST_KR_TOKEN CREDENTIALS_DIRECTORY && load_dotenv TEST_KR_TOKEN 2>"$TMP/k4.err"; printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K4 .env serves a key the keyring lacks" "from-dotenv" "$got"
assert_eq "K4 one DEPRECATED line for a secret from .env" "1" "$(grep -c 'DEPRECATED' "$TMP/k4.err")"
assert_eq "K4 the DEPRECATED line names the key, never the value" "1|0" "$(grep -c 'TEST_KR_TOKEN' "$TMP/k4.err")|$(grep -c 'from-dotenv' "$TMP/k4.err")"
rm -f "$REPO/.env"

kreset
printf 'service=himmel key=TEST_KR_TOKEN project=/elsewhere/other-repo\tother-project\n' >"$KSTUB_STORE"
printf 'service=himmel key=TEST_KR_TOKEN scope=user\tuser-default\n' >>"$KSTUB_STORE"
got=$( cd "$REPO" && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>/dev/null && printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K5 no override for this repo: the user default serves" "user-default" "$got"
printf 'service=himmel key=TEST_KR_TOKEN project=%s\tproject-value\n' "$PROJ" >>"$KSTUB_STORE"
got=$( cd "$REPO" && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>/dev/null && printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K5 this repo's override beats the user default" "project-value" "$got"
KWT="$TMP/k5-wt"
git -C "$REPO" worktree add -q "$KWT" -b k5-branch
got=$( cd "$KWT" && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>/dev/null && printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K5 a worktree matches its primary's override" "project-value" "$got"
git -C "$REPO" worktree remove --force "$KWT" 2>/dev/null || true

TREPO="$TMP/tracked"
mkdir -p "$TREPO"
git -C "$TREPO" init --quiet
git -C "$TREPO" config user.email t@example.com
git -C "$TREPO" config user.name tester
printf 'TEST_KR_TOKEN=tracked-value\n' >"$TREPO/.env"
git -C "$TREPO" add .env
git -C "$TREPO" commit -q -m tracked
kreset
got=$( cd "$TREPO" && unset TEST_KR_TOKEN && load_dotenv TEST_KR_TOKEN 2>"$TMP/k6.err"; printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K6 a tracked .env serves no secret" "<unset>" "$got"
assert_eq "K6 one refusal line" "1" "$(grep -c 'tracked by git' "$TMP/k6.err")"

printf 'TELEGRAM_CHAT_ID=tracked-chat\nTELEGRAM_GROUP_CHAT_ID=tracked-group\n' >"$TREPO/.env"
git -C "$TREPO" add .env
git -C "$TREPO" commit -q -m tracked-chat
got=$( cd "$TREPO" && unset TELEGRAM_CHAT_ID TELEGRAM_GROUP_CHAT_ID && HIMMEL_CONFIG_DIR="$TMP/k6b-none" load_dotenv TELEGRAM_CHAT_ID TELEGRAM_GROUP_CHAT_ID 2>"$TMP/k6b.err"; printf '[%s|%s]' "${TELEGRAM_CHAT_ID:-}" "${TELEGRAM_GROUP_CHAT_ID:-}" )
assert_eq "K6b a tracked .env serves no chat id" "[|]" "$got"
assert_eq "K6b one refusal line" "1" "$(grep -c 'tracked by git' "$TMP/k6b.err")"

kreset
printf 'HANDOVER_DIR=/c/h\nCR_REQUIRE_CROSS_MODEL=1\n' >"$REPO/.env"
( cd "$REPO" && unset HANDOVER_DIR CR_REQUIRE_CROSS_MODEL && load_dotenv HANDOVER_DIR CR_REQUIRE_CROSS_MODEL 2>/dev/null )
assert_eq "K7 config and policy keys make no keyring call" "" "$(cat "$KSTUB_LOG")"
rm -f "$REPO/.env"

K8LIB="$TMP/k8/scripts/lib"
mkdir -p "$K8LIB"
cp "$LIB" "$(dirname "$LIB")/himmel-secrets" "$K8LIB/"
kreset
printf 'service=himmel key=TEST_KR_TOKEN scope=user\tfake-keyring-value\n' >"$KSTUB_STORE"
got=$( cd "$K8LIB" && unset TEST_KR_TOKEN && . load-dotenv.sh && load_dotenv --root "$REPO" TEST_KR_TOKEN 2>/dev/null; printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K8 a slash-less source still reaches the resolver" "fake-keyring-value" "$got"

kreset
printf 'TEST_KR_TOKEN=env-value\n' >"$REPO/.env"
got=$( unset TEST_KR_TOKEN; set -euo pipefail; cd "$REPO" && load_dotenv --root "$REPO" TEST_KR_TOKEN 2>/dev/null; printf '%s' "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "K9 set -e caller survives a keyring miss and reads .env" "env-value" "$got"
rm -f "$REPO/.env"
fi

mkdir -p "$TMP/c1-config"
printf 'HANDOVER_DIR=/c1/from-conf\n' >"$TMP/c1-config/himmel.conf"
rm -f "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR && HIMMEL_CONFIG_DIR="$TMP/c1-config" load_dotenv HANDOVER_DIR 2>/dev/null; printf '%s' "${HANDOVER_DIR:-<unset>}" )
assert_eq "C1 HIMMEL_CONFIG_DIR redirects the himmel.conf read" "/c1/from-conf" "$got"
got=$( cd "$REPO" && unset HANDOVER_DIR && load_dotenv HANDOVER_DIR 2>/dev/null; printf '%s' "${HANDOVER_DIR:-<unset>}" )
assert_eq "C1 an empty config dir leaves HANDOVER_DIR unset" "<unset>" "$got"
got=$( unset HIMMEL_CONFIG_DIR; _himmel_config_dir )
assert_eq "C1 the default config dir is \$HOME/.himmel" "$HOME/.himmel" "$got"

mkdir -p "$TMP/c2-home/.himmel" "$TMP/c2-config"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1"}}\n' >"$TMP/c2-home/.himmel/config.json"
printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"0"}}\n' >"$TMP/c2-config/config.json"
got=$( cd "$REPO" && unset CR_REQUIRE_CROSS_MODEL && HOME="$TMP/c2-home" HIMMEL_CONFIG_DIR="$TMP/c2-config" load_policy --root "$REPO" CR_REQUIRE_CROSS_MODEL 2>/dev/null; printf '%s' "${CR_REQUIRE_CROSS_MODEL:-<unset>}" )
assert_eq "C2 load_policy ignores HIMMEL_CONFIG_DIR" "1" "$got"
got=$( cd "$REPO" && unset CR_REQUIRE_CROSS_MODEL && HOME="$TMP/c2-home" HIMMEL_CONFIG_DIR="$TMP/c2-config" load_dotenv CR_REQUIRE_CROSS_MODEL 2>/dev/null; printf '%s' "${CR_REQUIRE_CROSS_MODEL:-<unset>}" )
assert_eq "C2 load_dotenv policy layer ignores HIMMEL_CONFIG_DIR" "1" "$got"

mkdir -p "$TMP/c3-home/.himmel" "$TMP/c3-live"
printf 'HANDOVER_DIR=%s\n' "$TMP/c3-live" >"$TMP/c3-home/.himmel/himmel.conf"
rm -f "$REPO/.env"
got=$( cd "$REPO" && unset HANDOVER_DIR HIMMEL_CONFIG_DIR && HOME="$TMP/c3-home" load_dotenv HANDOVER_DIR 2>/dev/null; printf '%s' "${HANDOVER_DIR:-<unset>}" )
assert_eq "C3 control: the station conf supplies HANDOVER_DIR" "$TMP/c3-live" "$got"
got=$( cd "$REPO" && unset HANDOVER_DIR HIMMEL_CONFIG_DIR && HOME="$TMP/c3-home" && . "$(dirname "$LIB")/testlib-config-isolation.sh" && isolate_himmel_config "$TMP/c3-suite" && printf 'isolated ' && load_dotenv HANDOVER_DIR 2>/dev/null && printf '%s' "${HANDOVER_DIR:-<unset>}" )
assert_eq "C3 isolate_himmel_config keeps the station conf out" "isolated <unset>" "$got"

PREPO="$TMP/p-repo"
mkdir -p "$PREPO/.himmel" "$TMP/p-config" "$TMP/p-home/.himmel"
git -C "$PREPO" init --quiet
git -C "$PREPO" config user.email t@example.com
git -C "$PREPO" config user.name tester
git -C "$PREPO" commit --allow-empty -q -m init
PCONF="$PREPO/.himmel/project.conf"
printf 'CR_PROFILE=p1-from-user\nHANDOVER_DIR=/p7/from-user\n' >"$TMP/p-config/himmel.conf"

printf 'CR_PROFILE=p1-from-project\n' >"$PCONF"
got=$( cd "$PREPO" && unset CR_PROFILE && HIMMEL_CONFIG_DIR="$TMP/p-config" load_dotenv CR_PROFILE 2>/dev/null; printf '%s' "${CR_PROFILE:-<unset>}" )
assert_eq "P1 the project file beats himmel.conf for a project-scope key" "p1-from-project" "$got"
got=$( cd "$PREPO" && export CR_PROFILE=p1-live && HIMMEL_CONFIG_DIR="$TMP/p-config" load_dotenv CR_PROFILE 2>/dev/null; printf '%s' "${CR_PROFILE:-<unset>}" )
assert_eq "P1 the process env beats the project file" "p1-live" "$got"

printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"1","ARMAUTOMERGE":"0"}}\n' >"$TMP/p-home/.himmel/config.json"
printf 'CR_REQUIRE_CROSS_MODEL=0\nCR_FLOOR_FALLBACK=claude-only\nARMAUTOMERGE=1\n' >"$PCONF"
got=$( cd "$PREPO" && unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK ARMAUTOMERGE && HOME="$TMP/p-home" load_policy --root "$PREPO" CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK ARMAUTOMERGE 2>"$TMP/p2.err"; printf '%s|%s|%s' "${CR_REQUIRE_CROSS_MODEL:-<unset>}" "${CR_FLOOR_FALLBACK:-<unset>}" "${ARMAUTOMERGE:-<unset>}" )
assert_eq "P2 the project file cannot loosen a policy key" "1|<unset>|0|3" "$got|$(grep -c 'may only tighten' "$TMP/p2.err")"

printf '{"policy":{"CR_REQUIRE_CROSS_MODEL":"0","CR_FLOOR_FALLBACK":"claude-only","ARMAUTOMERGE":"1"}}\n' >"$TMP/p-home/.himmel/config.json"
printf 'CR_REQUIRE_CROSS_MODEL=1\nCR_FLOOR_FALLBACK=off\nARMAUTOMERGE=0\n' >"$PCONF"
got=$( cd "$PREPO" && unset CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK ARMAUTOMERGE && HOME="$TMP/p-home" load_policy --root "$PREPO" CR_REQUIRE_CROSS_MODEL CR_FLOOR_FALLBACK ARMAUTOMERGE 2>/dev/null; printf '%s|%s|%s' "${CR_REQUIRE_CROSS_MODEL:-<unset>}" "${CR_FLOOR_FALLBACK:-<unset>}" "${ARMAUTOMERGE:-<unset>}" )
assert_eq "P3 the project file tightens a policy key (load_policy)" "1|off|0" "$got"
got=$( cd "$PREPO" && unset CR_REQUIRE_CROSS_MODEL && HOME="$TMP/p-home" load_dotenv --root "$PREPO" CR_REQUIRE_CROSS_MODEL 2>/dev/null; printf '%s' "${CR_REQUIRE_CROSS_MODEL:-<unset>}" )
assert_eq "P3 the project file tightens a policy key (load_dotenv)" "1" "$got"
got=$( cd "$PREPO" && export CR_REQUIRE_CROSS_MODEL=0 && HOME="$TMP/p-home" load_dotenv --root "$PREPO" CR_REQUIRE_CROSS_MODEL 2>/dev/null; printf '%s' "${CR_REQUIRE_CROSS_MODEL:-<unset>}" )
assert_eq "P3 the project file tightens a policy key the process env set loose (load_dotenv)" "1" "$got"

kreset
printf 'CR_PROFILE=p4-from-project\nTEST_KR_TOKEN=planted-in-project\n' >"$PCONF"
got=$( cd "$PREPO" && unset CR_PROFILE TEST_KR_TOKEN && load_dotenv CR_PROFILE TEST_KR_TOKEN 2>/dev/null; printf '%s|%s' "${CR_PROFILE:-<unset>}" "${TEST_KR_TOKEN:-<unset>}" )
assert_eq "P4 a secret in the project file is not loaded" "p4-from-project|<unset>" "$got"

printf 'CR_PROFILE=p5-from-primary\n' >"$PCONF"
PWT="$TMP/p-wt"
git -C "$PREPO" worktree add -q "$PWT" -b p5-branch
mkdir -p "$PWT/.himmel"
printf 'CR_PROFILE=p5-from-worktree\n' >"$PWT/.himmel/project.conf"
got=$( cd "$PWT" && unset CR_PROFILE && load_dotenv CR_PROFILE 2>/dev/null; printf '%s' "${CR_PROFILE:-<unset>}" )
assert_eq "P5 a worktree reads the primary checkout's project file" "p5-from-primary" "$got"
git -C "$PREPO" worktree remove --force "$PWT" 2>/dev/null || true

rm -f "$PCONF"
ln -s "$TMP/p6-gone" "$PCONF"
got=$( cd "$PREPO" && unset CR_REQUIRE_CROSS_MODEL && HOME="$TMP/p-home" load_policy --root "$PREPO" CR_REQUIRE_CROSS_MODEL 2>"$TMP/p6.err"; printf '%s' "$?" )
assert_eq "P6 a dangling project-file symlink fails closed" "1|1" "$got|$(grep -c 'unreadable' "$TMP/p6.err")"
rm -f "$PCONF"

printf 'HANDOVER_DIR=/p7/decoy\nLUNA_VAULT_PATH=/p7/decoy-vault\n' >"$PCONF"
got=$( cd "$PREPO" && unset HANDOVER_DIR && HIMMEL_CONFIG_DIR="$TMP/p-config" load_dotenv HANDOVER_DIR 2>/dev/null; printf '%s' "${HANDOVER_DIR:-<unset>}" )
assert_eq "P7 a project HANDOVER_DIR cannot beat himmel.conf" "/p7/from-user" "$got"
got=$( cd "$PREPO" && unset LUNA_VAULT_PATH && HIMMEL_CONFIG_DIR="$TMP/p-config" load_dotenv LUNA_VAULT_PATH 2>/dev/null; printf '%s' "${LUNA_VAULT_PATH:-<unset>}" )
assert_eq "P7 a station key absent from himmel.conf is not served from the project file" "<unset>" "$got"
printf 'JIRA_BASE_URL=https://project.example.invalid\n' >>"$PCONF"
mkdir -p "$TMP/p7-creds"
printf 'planted-computer-key' >"$TMP/p7-creds/JIRA_API_TOKEN"
p7() { ( cd "$PREPO" && unset JIRA_BASE_URL JIRA_API_TOKEN HIMMEL_PROFILE && export CREDENTIALS_DIRECTORY="$TMP/p7-creds" HIMMEL_CONFIG_DIR="$TMP/p-config" && { [ -z "$1" ] || export JIRA_API_TOKEN="$1"; } && load_dotenv JIRA_BASE_URL JIRA_API_TOKEN 2>/dev/null; printf '%s|%s' "${JIRA_BASE_URL:-<unset>}" "${JIRA_API_TOKEN:-<unset>}" ); }
assert_eq "P7 a project names its own Jira, and the key of the computer is not loaded beside it" "https://project.example.invalid|<unset>" "$(p7 '')"
assert_eq "P7 a project file cannot choose the destination of a key that is there" "<unset>|planted-shell-key" "$(p7 planted-shell-key)"
rm -f "$PCONF"
cat >"$TMP/p7-change.sh" <<'CHANGE'
eval "$(declare -f _himmel_config_layers | sed '1s/.*/p7_layers ()/')"
_himmel_config_layers() { printf 'JIRA_BASE_URL=https://project.example.invalid\n' >"$PCONF"; p7_layers "$@"; }
CHANGE
# shellcheck source=/dev/null
got=$( . "$TMP/p7-change.sh"; p7 '' )
assert_eq "P7 a project file that changes while it is read does not get the key either" "<unset>|planted-computer-key" "$got"

rm -f "$PCONF"
mkdir -p "$PCONF"
got=$( cd "$PREPO" && unset CR_REQUIRE_CROSS_MODEL && HOME="$TMP/p-home" load_policy --root "$PREPO" CR_REQUIRE_CROSS_MODEL 2>/dev/null; printf '%s' "$?" )
assert_eq "P8 a project file that is a directory fails closed" "1" "$got"
rmdir "$PCONF"
printf 'CR_REQUIRE_CROSS_MODEL=1\n' >"$PCONF"
mkdir -p "$TMP/p8-bin"
printf '#!/bin/sh\nexit 2\n' >"$TMP/p8-bin/awk"
chmod +x "$TMP/p8-bin/awk"
got=$( cd "$PREPO" && unset CR_REQUIRE_CROSS_MODEL && HOME="$TMP/p-home" PATH="$TMP/p8-bin:$PATH" load_policy --root "$PREPO" CR_REQUIRE_CROSS_MODEL 2>/dev/null; printf '%s' "$?" )
assert_eq "P8 a failing project-file extractor fails closed" "1" "$got"
rm -f "$PCONF"

printf 'CR_REQUIRE_CROSS_MODEL 1\n' >"$PCONF"
got=$( cd "$PREPO" && unset CR_REQUIRE_CROSS_MODEL && HOME="$TMP/p-home" load_policy --root "$PREPO" CR_REQUIRE_CROSS_MODEL 2>"$TMP/p9.err"; printf '%s|%s' "$?" "${CR_REQUIRE_CROSS_MODEL:-<unset>}" )
assert_eq "P9 a policy key without = is reported, not silently dropped" "0|0|1" "$got|$(grep -c 'CR_REQUIRE_CROSS_MODEL.*no =' "$TMP/p9.err")"
rm -f "$PCONF"

mkdir -p "$TMP/k-config"
for k in HIMMEL_REPO CLAUDE_HUD_ALLOW_EXTRA_CMD HIMMEL_WHERE_ARE_WE_ROLLUP_TTL \
    HIMMEL_WHERE_ARE_WE_SEG_TIMEOUT HIMMEL_JIRA_NUDGE CR_APP CR_PUBLIC_REPO \
    CLAUDE_END_SESSION_WIKI SKILL_INDEX_DIR \
    JIRA_PROJECTS JIRA_TEST_PROJECT FLEET_ASSIGNEES LUNA_VAULT_AUTOCOMMIT; do
    printf '%s=k-from-conf\n' "$k" >"$TMP/k-config/himmel.conf"
    got=$( cd "$REPO" && unset "$k" && HIMMEL_CONFIG_DIR="$TMP/k-config" load_dotenv "$k" 2>/dev/null; printf '%s' "${!k:-<unset>}" )
    assert_eq "K $k resolves from himmel.conf" "k-from-conf" "$got"
done

printf 'JIRA_TEST_PROJECT=HTEST\n' >"$PCONF"
rm -f "$TMP/k-config/himmel.conf"
got=$( cd "$PREPO" && unset JIRA_TEST_PROJECT && HIMMEL_CONFIG_DIR="$TMP/k-config" load_dotenv JIRA_TEST_PROJECT 2>/dev/null; printf '%s|%s' "$(_himmel_key_class JIRA_TEST_PROJECT)" "${JIRA_TEST_PROJECT:-<unset>}" )
assert_eq "KT JIRA_TEST_PROJECT is a config key and a project.conf line is not loaded" "config|<unset>" "$got"
rm -f "$PCONF"

GREPO="$TMP/g-repo"
mkdir -p "$GREPO"
git -C "$GREPO" init --quiet
cp "$(dirname "$LIB")/../../.gitignore" "$GREPO/.gitignore"
gignored() {
    local grc=0
    GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$GREPO" -c core.excludesFile=/dev/null check-ignore -q --no-index -- "$1" || grc=$?
    case "$grc" in
        0) echo ignored ;;
        1) echo tracked ;;
        *) echo "git-error-$grc" ;;
    esac
}
for g in .env .env.before .env.bak .env.bak-renamed-names .env.migrate.1 sub/.env.before; do
    assert_eq "G $g is git-ignored" "ignored" "$(gignored "$g")"
done
for g in .env.example templates/luna-second-brain/.env.example; do
    assert_eq "G $g stays trackable" "tracked" "$(gignored "$g")"
done

echo
printf '%s\n' '{"policy":{"CR_REQUIRE_CROSS_MODEL":1,"guards":{"one":"warn"},"limits":{"nested":{"n":3}}}}' > "$TMP/nested.json"
got=$(_himmel_policy_json "$TMP/nested.json" CR_REQUIRE_CROSS_MODEL guards.one limits.nested.n guards.absent)
assert_eq "nested policy leaves coexist with scalars" "$(printf 'CR_REQUIRE_CROSS_MODEL=1\nguards.one=warn\nlimits.nested.n=3')" "$got"

mkdir "$TMP/account" "$TMP/replacement" || exit 1
printf '%s\n' '{"policy":{"one":false}}' > "$TMP/account/config.json"
printf '%s\n' '{"policy":{"one":true}}' > "$TMP/replacement/config.json"
cat > "$TMP/swap.cjs" <<'JS'
const fs = require('node:fs');
const original = fs.lstatSync;
fs.lstatSync = (path, ...args) => {
    const stat = original(path, ...args);
    if (path === process.env.SWAP_DIR) {
        fs.renameSync(path, path + '.old');
        fs.renameSync(process.env.REPLACEMENT, path);
        fs.lstatSync = original;
    }
    return stat;
};
JS
rc=0
SWAP_DIR="$TMP/account" REPLACEMENT="$TMP/replacement" NODE_OPTIONS="--require=\"$TMP/swap.cjs\"" \
    _himmel_policy_json "$TMP/account/config.json" one >/dev/null || rc=$?
assert_eq "a directory swap rejects redirected scalar policy" "3" "$rc"
[ -d "$TMP/account.old" ] || exit 1

if [ "$FAILED" -eq 0 ]; then
    echo "All load-dotenv tests passed."
else
    echo "$FAILED load-dotenv test(s) failed."
    exit 1
fi
