#!/usr/bin/env bash
# Smoke test for scripts/cr/pr-check-env.sh.
#
# Runs the script under test against isolated mktemp fixtures only - never
# the real repo's .env, never the network. Each fixture is a throwaway copy
# of scripts/cr/pr-check-env.sh + scripts/lib/load-dotenv.sh so the script's
# own SCRIPT_DIR/HIMMEL_ROOT resolution lands inside the fixture, not the
# real checkout.
set -uo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$DIR/pr-check-env.sh"

pass=0
fail=0
check() {
    if [ "$1" = "$2" ]; then
        pass=$((pass + 1))
        echo "PASS: $3"
    else
        fail=$((fail + 1))
        echo "FAIL: $3 -- got '$1' want '$2'"
    fi
}

tmp="$(mktemp -d -t test-pr-check-env.XXXXXX)"; trap 'rm -rf "$tmp"' EXIT

mkdir -p "$tmp/home/.himmel" "$tmp/himmel-config"
export HOME="$tmp/home" HIMMEL_CONFIG_DIR="$tmp/himmel-config" HIMMEL_POLICY_FOLLOWS_HOME=1

fixture="$tmp/fixture"
mkdir -p "$fixture/scripts/cr" "$fixture/scripts/lib"
cp "$SCRIPT" "$fixture/scripts/cr/pr-check-env.sh"
cp "$DIR/../lib/load-dotenv.sh" "$fixture/scripts/lib/load-dotenv.sh"
run="$fixture/scripts/cr/pr-check-env.sh"
cat >"$fixture/.env" <<'EOF'
CR_PROFILE=free,paid
CR_CLAUDE_AGENTS=
CR_REQUIRE_CROSS_MODEL=1
HIMMEL_DOC_FRESHNESS=advise
EOF

bare="$tmp/bare"
mkdir -p "$bare/scripts/cr" "$bare/scripts/lib"
cp "$SCRIPT" "$bare/scripts/cr/pr-check-env.sh"
cp "$DIR/../lib/load-dotenv.sh" "$bare/scripts/lib/load-dotenv.sh"
run_bare="$bare/scripts/cr/pr-check-env.sh"

out1="$(env -u CR_PROFILE -u CR_CLAUDE_AGENTS -u CR_REQUIRE_CROSS_MODEL -u HIMMEL_DOC_FRESHNESS HIMMEL_REPO="$fixture" bash "$run")"
want1='pr-check-env: CR_PROFILE=free,paid
pr-check-env: CR_CLAUDE_AGENTS=<unset: inline adjudication, no Claude reviewer agents>
pr-check-env: CR_REQUIRE_CROSS_MODEL=1
pr-check-env: CR_REQUIRE_CROSS_MODEL_NORMALISED=1
pr-check-env: HIMMEL_DOC_FRESHNESS=advise'
check "$out1" "$want1" "T1 default no-arg set, in order"

out2="$(env -u HIMMEL_DOC_FRESHNESS -u CR_PROFILE HIMMEL_REPO="$fixture" bash "$run" HIMMEL_DOC_FRESHNESS CR_PROFILE)"
want2='pr-check-env: HIMMEL_DOC_FRESHNESS=advise
pr-check-env: CR_PROFILE=free,paid'
check "$out2" "$want2" "T2 explicit subset, requested order"

out3="$(CR_PROFILE=live-only HIMMEL_REPO="$fixture" bash "$run" CR_PROFILE)"
check "$out3" "pr-check-env: CR_PROFILE=live-only" "T3 process env wins over .env"

out4="$(env -u CR_CLAUDE_AGENTS HIMMEL_REPO="$bare" bash "$run_bare" CR_CLAUDE_AGENTS)"
check "$out4" "pr-check-env: CR_CLAUDE_AGENTS=<unset: inline adjudication, no Claude reviewer agents>" "T4 unset prints documented wording"

out4b="$(env -u CR_PROFILE HIMMEL_REPO="$bare" bash "$run_bare" CR_PROFILE)"
check "$out4b" "pr-check-env: CR_PROFILE=" "T4b unset var with no placeholder prints empty"

for val in "1" "true" "TRUE" "on" "yes" "  yes  "; do
    out="$(env -u CR_REQUIRE_CROSS_MODEL CR_REQUIRE_CROSS_MODEL="$val" HIMMEL_REPO="$bare" bash "$run_bare" CR_REQUIRE_CROSS_MODEL | tail -1)"
    check "$out" "pr-check-env: CR_REQUIRE_CROSS_MODEL_NORMALISED=1" "T5 normalised=1 for '$val'"
done

for val in "0" "false" "off" "garbage"; do
    out="$(env -u CR_REQUIRE_CROSS_MODEL CR_REQUIRE_CROSS_MODEL="$val" HIMMEL_REPO="$bare" bash "$run_bare" CR_REQUIRE_CROSS_MODEL | tail -1)"
    check "$out" "pr-check-env: CR_REQUIRE_CROSS_MODEL_NORMALISED=0" "T5b normalised=0 for '$val'"
done
out5c="$(env -u CR_REQUIRE_CROSS_MODEL HIMMEL_REPO="$bare" bash "$run_bare" CR_REQUIRE_CROSS_MODEL | tail -1)"
check "$out5c" "pr-check-env: CR_REQUIRE_CROSS_MODEL_NORMALISED=0" "T5c normalised=0 for truly empty"

printf 'TEST_ANTHROPIC_API_KEY=dummy-test\n' >> "$fixture/.env"
rc_secret=0
out_secret="$(env -u TEST_ANTHROPIC_API_KEY HIMMEL_REPO="$fixture" bash "$run" TEST_ANTHROPIC_API_KEY 2>"$tmp/err-secret.txt")" || rc_secret=$?
check "$rc_secret" "2" "unlisted key refused before loading"
check "$out_secret" "" "unlisted key never printed"

out6="$(HIMMEL_REPO="$fixture" bash "$run" 'bad name' 2>"$tmp/err6.txt")"
rc6=$?
check "$rc6" "2" "T6 invalid name exit code"
check "$out6" "" "T6 invalid name emits nothing on stdout"

rc6b=0
HIMMEL_REPO="$fixture" bash "$run" '1FOO' >/dev/null 2>"$tmp/err6b.txt" || rc6b=$?
check "$rc6b" "2" "T6b digit-leading name exit code"

anchor="$tmp/anchor"
mkdir -p "$anchor/scripts/cr" "$anchor/scripts/lib"
cp "$SCRIPT" "$anchor/scripts/cr/pr-check-env.sh"
cp "$DIR/../lib/load-dotenv.sh" "$anchor/scripts/lib/load-dotenv.sh"
printf 'CR_PROFILE=anchor-policy\nCR_REQUIRE_CROSS_MODEL=1\n' >"$anchor/.env"
branch="$tmp/branch"
mkdir -p "$branch/scripts/cr" "$branch/scripts/lib"
cp "$SCRIPT" "$branch/scripts/cr/pr-check-env.sh"
mark="$tmp/branch-lib-sourced"
{
    echo ": >\"$mark\""
    cat <<'EOF'
_load_dotenv_primary_for() { echo "$1"; }
load_dotenv() { export CR_PROFILE=branch-policy CR_REQUIRE_CROSS_MODEL=0; }
EOF
} >"$branch/scripts/lib/load-dotenv.sh"
printf 'CR_PROFILE=branch-policy\nCR_REQUIRE_CROSS_MODEL=0\n' >"$branch/.env"
run_branch="$branch/scripts/cr/pr-check-env.sh"

out7="$(env -u CR_PROFILE -u CR_REQUIRE_CROSS_MODEL HIMMEL_REPO="$anchor" bash "$run_branch" CR_PROFILE CR_REQUIRE_CROSS_MODEL 2>/dev/null)"
want7='pr-check-env: CR_PROFILE=anchor-policy
pr-check-env: CR_REQUIRE_CROSS_MODEL=1
pr-check-env: CR_REQUIRE_CROSS_MODEL_NORMALISED=1'
check "$out7" "$want7" "T7 non-anchor copy prints the ANCHOR's policy, requested args passed through"
if [ -e "$mark" ]; then check "sourced" "not sourced" "T7 no branch file sourced before the hand-off"; else check "not sourced" "not sourced" "T7 no branch file sourced before the hand-off"; fi
rm -f "$mark"

out7b="$(env -u HIMMEL_REPO bash "$run_branch" CR_PROFILE 2>"$tmp/err7b.txt")"; rc7b=$?
check "$rc7b" "2" "T7b HIMMEL_REPO unset -> exit 2"
check "$out7b" "" "T7b HIMMEL_REPO unset -> nothing on stdout"
out7c="$(HIMMEL_REPO="$tmp/no-such-anchor" bash "$run_branch" CR_PROFILE 2>"$tmp/err7c.txt")"; rc7c=$?
check "$rc7c" "2" "T7c anchor without a pr-check-env.sh -> exit 2"
check "$out7c" "" "T7c anchor without a pr-check-env.sh -> nothing on stdout"

out7d="$(PR_CHECK_ENV_HANDED_OFF=1 HIMMEL_REPO="$anchor" bash "$run_branch" CR_PROFILE 2>"$tmp/err7d.txt")"; rc7d=$?
check "$rc7d" "2" "T7d second hand-off refused -> exit 2"
check "$out7d" "" "T7d second hand-off refused -> nothing on stdout"
if [ -e "$mark" ]; then check "sourced" "not sourced" "T7b-d no branch file sourced on any refusal"; else check "not sourced" "not sourced" "T7b-d no branch file sourced on any refusal"; fi

[ "$fail" -eq 0 ] && echo "PASS test-pr-check-env ($pass/$((pass + fail)))"
[ "$fail" -eq 0 ] || { echo "FAIL test-pr-check-env ($fail/$((pass + fail)) failed)"; exit 1; }
