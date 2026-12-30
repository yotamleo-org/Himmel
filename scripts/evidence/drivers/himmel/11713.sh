#!/usr/bin/env bash
# evidence: a PR head whose only red checks are macos-cadence runs certifies and lists them as not gating, while a red Linux check beside them is still refused
# verify: fix
# not-shown: a live GitHub PR, branch protection, gh's real watch and the ready-check rows
# mutate: scripts/check-ci.sh::if [ "$CACHE_ON" -eq 0 ]; then::+3
set -uo pipefail
umask 077

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

w="$(mktemp -d "${TMPDIR:?}/ev-11713.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox, without the shared lib
trap 'rm -rf "$w"' EXIT
root="$PWD"
mkdir -p "$w/bin" "$w/cwd" "$w/cache" "$w/emptyroot"

cat > "$w/bin/gh" <<'STUB'
#!/usr/bin/env bash
cmd="${1:-}"
if [ "$cmd" = api ]; then
    case " $* " in
        *" rate_limit "*) case " $* " in *core.limit*) echo "5000 9999999999 5000 5000 5000" ;; *) echo "5000 9999999999 5000 9999999999" ;; esac; exit 0 ;;
        *" -i "*) printf 'HTTP/2.0 200 OK\r\nX-Ratelimit-Limit: 5000\r\nX-Ratelimit-Remaining: 5000\r\nX-Ratelimit-Reset: 9999999999\r\n\r\n{"data":{}}\n'; exit 0 ;;
        *graphql*) echo "0 false null"; exit 0 ;;
        *rules/branches*|*protection/required_status_checks*) exit 0 ;;
        *) echo '[]'; exit 0 ;;
    esac
fi
if [ "$cmd" = pr ] && [ "${2:-}" = view ]; then
    case " $* " in
        *url,reviewDecision,headRefOid,baseRefName*) printf 'https://github.com/octo/demo/pull/42\tnull\tsha1\tmain\n' ;;
        *mergeStateStatus*) echo "sha1 CLEAN" ;;
        *headRefOid*) echo sha1 ;;
        *baseRefName*) echo main ;;
        *author,files*) printf 'MPR_OK\noctocat\nfalse\n1\nREADME.md\n' ;;
        *) echo "https://github.com/octo/demo/pull/42|null" ;;
    esac
    exit 0
fi
case " $* " in
    *" --watch "*) grep -q '^fail' "$GHC_ROWS" && exit 1; echo "All checks were successful"; exit 0 ;;
    *" --json bucket,name "*) cat "$GHC_ROWS"; exit 0 ;;
    *" --json bucket "*) awk -F'\t' '$1=="fail"{c++} END{print c+0}' "$GHC_ROWS"; exit 0 ;;
    *) exit 8 ;;
esac
STUB
chmod +x "$w/bin/gh"

run() {
    rm -rf "$w/cache"; mkdir -p "$w/cache"
    ( cd "$w/cwd" && PATH="$w/bin:$PATH" GHC_ROWS="$w/rows" CHECK_CI_CACHE_DIR="$w/cache" \
        GH_READ_ENV_ROOT="$w/emptyroot" HOME="$w" \
        CHECK_CI_SLEEP_CMD=true CHECK_CI_SETTLE=0 CR_APP=0 CR_PROFILE=none GH_BUDGET_PREFLIGHT=0 \
        CHECK_CI_WATCH_INTERVAL=1 GH_BUDGET_JITTER_MAX=0 \
        bash "$root/scripts/check-ci.sh" 42 --max-wait 60 >"$w/out" 2>"$w/err" )
    echo $?
}

echo "== only macos-cadence checks are red"
printf 'fail\tmacos-cadence / shell (macos-latest, 1)\nfail\tmacos-cadence / summary\npass\tunit-tests\n' > "$w/rows"
rc="$(run)"
echo "  exit $rc"; sed 's/^/  | /' "$w/err"
[ "$rc" = 0 ] || fail "a head with only red macos-cadence checks exited $rc, not 0"
grep -q 'not gating' "$w/err" || fail "no 'not gating' heading was printed"
grep -q 'macos-cadence / shell (macos-latest, 1)' "$w/err" || fail "the shell job is not listed as not gating"
grep -q 'macos-cadence / summary' "$w/err" || fail "the summary job is not listed as not gating"

echo "== a red Linux check beside a red macos-cadence one"
printf 'fail\tmacos-cadence / summary\nfail\tlint\npass\tunit-tests\n' > "$w/rows"
rc="$(run)"
echo "  exit $rc"
[ "$rc" != 0 ] || fail "a red Linux check was ruled mergeable"

echo "== the same two heads with CHECK_CI_CACHE=0"
export CHECK_CI_CACHE=0
rc="$(run)"
echo "  exit $rc"
[ "$rc" = 1 ] || fail "cache off: a red Linux check exited $rc, not 1"
printf 'fail\tmacos-cadence / summary\npass\tunit-tests\n' > "$w/rows"
rc="$(run)"
echo "  exit $rc"; sed 's/^/  | /' "$w/err"
[ "$rc" = 0 ] || fail "cache off: a head with only red macos-cadence checks exited $rc, not 0"
grep -q 'macos-cadence / summary' "$w/err" || fail "cache off: the run is not listed as not gating"
echo "EVIDENCE-CLAIM holds"
