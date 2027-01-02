#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIB="$SCRIPT_DIR/project-mode.sh"
MODES_TSV="$SCRIPT_DIR/fixtures/project-modes.tsv"
ORIGINS_TSV="$SCRIPT_DIR/fixtures/forge-origins.tsv"
# shellcheck source=fixture-tempdir.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/fixture-tempdir.sh"
T=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$T"' EXIT

PASS=0
FAIL=0

make_dir() {
    local origin="$1" cfg="$2" d kv v
    d=$(mktemp -d "$T/row.XXXXXX") || return 1
    if [ "$origin" != NOGIT ]; then
        git init -q "$d" || return 1
        if [ "$origin" != - ]; then git -C "$d" remote add origin "$origin" || return 1; fi
        if [ "$cfg" != - ]; then
            for kv in $cfg; do
                v="${kv#*=}"
                git -C "$d" config "${kv%%=*}" "${v//%20/ }" || return 1
            done
        fi
    fi
    printf '%s\n' "$d"
}

fixture_fail() {
    FAIL=$((FAIL + 1))
    printf '  FAIL  fixture not built: %s\n' "$1"
}

resolve() {
    local d="$1" envs="$2" fn="$3" out rc=0
    local -a call envarr=()
    case "$fn" in
        tracker)     call=(project_mode_tracker) ;;
        forge)       call=(project_mode_forge) ;;
        forge-guard) call=(project_mode_forge --for-guard) ;;
        pattern)     call=(project_mode_id_pattern) ;;
        required)    call=(project_mode_id_required) ;;
        phases)      call=(project_mode_phases) ;;
        env)         call=(project_mode_env) ;;
        *) printf 'BAD-FN:%s' "$fn"; return ;;
    esac
    [ "$envs" = - ] || read -r -a envarr <<< "$envs"
    # shellcheck disable=SC2016  # $1/$@ belong to the inner bash -c
    out=$(cd "$d" && env -i PATH="$PATH" HOME="$T" GIT_CONFIG_NOSYSTEM=1 \
        GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$T" ${envarr[@]+"${envarr[@]}"} \
        bash -c '. "$1" || exit 99; shift; "$@"' _ "$LIB" "${call[@]}" 2>/dev/null) || rc=$?
    if [ "$rc" -ne 0 ]; then printf 'EXIT%s' "$rc"; return; fi
    [ -n "$out" ] || { printf '<empty>'; return; }
    printf '%s' "$out" | sed 's/\t/\\t/g'
}

check() {
    local name="$1" want="$2" got="$3"
    if [ "$got" = "$want" ]; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf '  FAIL  %s\n    want: %s\n    got:  %s\n' "$name" "$want" "$got"
    fi
}

echo "TEST: RED — TRACKER and JIRA_PROJECT_KEY unset resolve the tracker to local"
d=$(make_dir - -) || fixture_fail "unset tracker"
check "unset tracker -> local" local "$(resolve "$d" - tracker)"

echo "TEST: every row of fixtures/project-modes.tsv"
rows=0
while IFS=$'\t' read -r fn origin envs cfg want; do
    case "$fn" in ''|'#'*) continue ;; esac
    d=$(make_dir "$origin" "$cfg") || { fixture_fail "$fn origin=$origin cfg=$cfg"; continue; }
    check "$fn origin=$origin env=$envs cfg=$cfg" "$want" "$(resolve "$d" "$envs" "$fn")"
    rows=$((rows + 1))
done < "$MODES_TSV"
[ "$rows" -ge 50 ] || { echo "  FAIL  only $rows rows read from $MODES_TSV"; FAIL=$((FAIL + 1)); }

echo "TEST: a git config that cannot be read is an error, not 'no ticket needed'"
d=$(make_dir - -) || fixture_fail "unreadable config"
printf '[himmel\n' > "$d/.git/config"
check "unreadable git config -> refused" EXIT2 "$(resolve "$d" - required)"

echo "TEST: a project still set to Bitbucket gets one plain sentence and goes on"
said() {
    (
        cd "$1" || exit 99
        shift
        unset FORGE
        export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
        # shellcheck source=project-mode.sh
        # shellcheck disable=SC1091
        . "$LIB" || exit 99
        { "$@" >/dev/null; } 2>&1
    )
}
d=$(make_dir - himmel.forge=bitbucket) || fixture_fail "dropped host"
check "the sentence" "Himmel no longer works with Bitbucket and ignores this setting. To stop this line, remove FORGE=bitbucket or run git config --unset himmel.forge (with --global if it is set for all projects)." "$(said "$d" project_mode_forge)"
check "quiet says nothing" "" "$(said "$d" project_mode_forge --quiet)"
d=$(make_dir https://bitbucket.org/o/r -) || fixture_fail "no setting"
check "no setting, only the line for any other host" "project-mode: origin (bitbucket.org) is not on github.com — forge is local-git (set FORGE or git config himmel.forge to choose)" "$(said "$d" project_mode_forge)"

echo "TEST: every origin of fixtures/forge-origins.tsv (none -> local-git inside a work tree)"
origins=0
while IFS=$'\t' read -r want url; do
    case "$want" in ''|'#'*) continue ;; esac
    [ "$want" = none ] && want=local-git
    d=$(make_dir "$url" -) || { fixture_fail "origin $url"; continue; }
    check "forge $url" "$want" "$(resolve "$d" - forge)"
    check "forge-guard $url" "$want" "$(resolve "$d" - forge-guard)"
    origins=$((origins + 1))
done < "$ORIGINS_TSV"
[ "$origins" -ge 30 ] || { echo "  FAIL  only $origins origins read from $ORIGINS_TSV"; FAIL=$((FAIL + 1)); }

echo "TEST: the I8 refusal names the rule on stderr"
d=$(make_dir https://github.com/o/r -) || fixture_fail "I8 repo"
# shellcheck disable=SC2016  # $1 belongs to the inner bash -c
msg=$(cd "$d" && env -i PATH="$PATH" HOME="$T" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    FORGE=local-git bash -c '. "$1"; project_mode_forge' _ "$LIB" 2>&1 >/dev/null)
case "$msg" in
    *local-git*github.com*) PASS=$((PASS + 1)) ;;
    *) FAIL=$((FAIL + 1)); printf '  FAIL  I8 message does not name local-git and github.com: %s\n' "$msg" ;;
esac

[ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || echo "TEST: the JS twin agrees (node --test project-mode.test.mjs walks the same tables)"
if command -v node >/dev/null 2>&1; then
    [ "${HIMMEL_JS_JOBS_RUN:-}" = 1 ] || if bash "$SCRIPT_DIR/js-tests-end.sh" -- node --test "$SCRIPT_DIR/project-mode.test.mjs" >"$T/node.log" 2>&1; then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1)); echo "  FAIL  project-mode.test.mjs:"; sed 's/^/    /' "$T/node.log"
    fi
else
    FAIL=$((FAIL + 1)); echo "  FAIL  node not found — the JS twin went unchecked"
fi

echo "project-mode: $PASS passed, $FAIL failed ($rows table rows, $origins origins)"
[ "$FAIL" -eq 0 ]
