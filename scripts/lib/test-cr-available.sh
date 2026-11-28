#!/usr/bin/env bash
# Tests for scripts/lib/coderabbit-available.sh.
#
# Hermetic: every case runs against a throwaway `git init` repo in a temp dir.
# Never talks to GitHub. Never reads the real checkout's git config.
#
# Cases:
#   1.  git config himmel.coderabbit=true        -> rc 0 (armed)
#   2.  no config at all                         -> rc 1 (no-op)  [THE adopter case]
#   3.  himmel.coderabbit=false                  -> rc 1
#   4.  truthy spellings (1 / yes / on)          -> rc 0 each
#   5.  a junk value is NOT truthy               -> rc 1 (default-disarmed)
#   6.  CR_PROFILE=none beats an armed repo      -> rc 1 (the established opt-out wins)
#   7.  CR_APP=1 beats an unarmed repo           -> rc 0
#   8.  CR_APP=0 beats an armed repo             -> rc 1
#   9.  CR_PROFILE=none beats CR_APP=1           -> rc 1 (documented precedence)
#   10. CR_PROFILE=free,paid is NOT availability -> rc 1 (it is a critic-TIER filter)
#   11. probe from a SUBDIR of the repo          -> rc 0 (resolves the repo)
#   12. not a git repo at all                    -> rc 1, no crash
#   13. a committed .coderabbit.yaml does NOT arm-> rc 1  [codex-adv-1: the whole
#       point of the marker design — a fork inherits the file, not the App]
#   14. a GLOBAL himmel.coderabbit does not arm  -> rc 1 (availability is per-repo)
#   15. the probe is SILENT on both verdicts     -> no stdout/stderr either way
#
# — cr_app_state, the WHY behind the yes/no:
#   16-17. armed / not-configured                -> the two ordinary states
#   18. an unparseable marker                    -> `broken`, NOT `not-configured`
#       [the only state where today's rc 1 hides a real defect]
#   19-21. CR_PROFILE=none / CR_APP=0 / false    -> `disabled` (a deliberate act)
#   22-23. precedence + CR_APP=1                 -> the order cr_app_configured uses
#   24. a GLOBAL broken marker                   -> not-configured (per-repo, still)
#   25. not a git repo                           -> not-configured, no crash
#   26. NEGATIVE CONTROL: every cr_app_configured rc unchanged by the new state
#   27. cr_app_state writes nothing to stderr, even on the broken marker
#
# — a linked worktree must read the PRIMARY's arming flag:
#   28. armed on the primary -> a linked worktree sees `armed` too
#   29. same, with extensions.worktreeConfig enabled on the primary -> still
#       `armed` (the extension only changes where NEW per-worktree writes
#       land; reads still merge the shared config). Both cases were already
#       green on the pre-fix resolver (a repro found `git config --local`
#       already merges the shared file for a linked worktree); they pin that
#       correctness against the explicit git-common-dir resolver added here.
#
# NOTE on structure: only the PROBE runs in a subshell (to scope the env
# overrides); the pass/fail counters are incremented in the PARENT. Counting
# inside the subshell would discard every increment and the suite would report
# "0 failed" unconditionally.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/coderabbit-available.sh
# shellcheck disable=SC1091
. "$SCRIPT_DIR/coderabbit-available.sh"

PASS=0; FAIL=0; TMPROOT=""

# shellcheck disable=SC2329,SC2317
cleanup() { if [ -n "$TMPROOT" ] && [ -d "$TMPROOT" ]; then rm -rf "$TMPROOT" 2>/dev/null || true; fi; }
trap cleanup EXIT

pass() { echo "  PASS: $1"; PASS=$((PASS+1)); }
fail() { echo "  FAIL: $1"; if [ $# -ge 2 ]; then printf '    %s\n' "$2"; fi; FAIL=$((FAIL+1)); }

TMPROOT=$(mktemp -d "${TMPDIR:-/tmp}/cr-available-test.XXXXXX") || { echo "FATAL: mktemp -d failed"; exit 1; }
if [ -z "$TMPROOT" ] || [ ! -d "$TMPROOT" ]; then echo "FATAL: no temp dir"; exit 1; fi

export HOME="$TMPROOT/fakehome"
export XDG_CONFIG_HOME="$TMPROOT/fake-xdg"
export GIT_CONFIG_GLOBAL="$TMPROOT/fake-global-gitconfig"
mkdir -p "$HOME" "$XDG_CONFIG_HOME" || { echo "FATAL: could not create fake HOME/XDG"; exit 1; }
: > "$GIT_CONFIG_GLOBAL" || { echo "FATAL: could not create the temp global git config"; exit 1; }
probe_home=$(git config --global --list --show-origin 2>/dev/null | head -1)
case "$probe_home" in
    *"$TMPROOT"*|'') ;;
    *) echo "FATAL: global-config redirect did not take (resolves to $probe_home) — refusing to run, case 14 would write to a real gitconfig"; exit 1 ;;
esac

mk_repo() {
    local val="${2:-}" d="$TMPROOT/$1"
    mkdir -p "$d" || return 1
    git -C "$d" init --quiet >/dev/null 2>&1 || return 1
    if [ -n "$val" ]; then git -C "$d" config --local himmel.coderabbit "$val" || return 1; fi
    printf '%s\n' "$d"
}

# shellcheck disable=SC2030,SC2031
_scoped_env() {
    local prof="$1" app="$2"; shift 2
    (
        if [ "$prof" = "-" ]; then unset CR_PROFILE; else export CR_PROFILE="$prof"; fi
        if [ "$app" = "-" ]; then unset CR_APP; else export CR_APP="$app"; fi
        "$@"
    )
}

probe_rc() { _scoped_env "$2" "$3" cr_app_configured "$1"; }

expect() {
    local want="$1" label="$2" got=0
    if probe_rc "$3" "$4" "$5"; then got=0; else got=$?; fi
    if [ "$got" -eq "$want" ]; then pass "$label"; else fail "$label" "wanted rc $want, got rc $got"; fi
}



echo "test-cr-available.sh"

r=$(mk_repo armed true)
expect 0 "1. himmel.coderabbit=true -> armed (rc 0)" "$r" - -

r=$(mk_repo bare)
expect 1 "2. no marker -> no-op (rc 1) [adopter case, the default]" "$r" - -

r=$(mk_repo disarmed false)
expect 1 "3. himmel.coderabbit=false -> rc 1" "$r" - -

for v in 1 yes on; do
    r=$(mk_repo "truthy_$v" "$v")
    expect 0 "4. himmel.coderabbit=$v -> armed (rc 0)" "$r" - -
done

r=$(mk_repo junk banana)
expect 1 "5. a junk marker value does not arm (rc 1)" "$r" - -

r=$(mk_repo optout true)
expect 1 "6. CR_PROFILE=none beats an armed repo (rc 1)" "$r" none -

r=$(mk_repo forcearm)
expect 0 "7. CR_APP=1 beats an unarmed repo (rc 0)" "$r" - 1

r=$(mk_repo forcedisarm true)
expect 1 "8. CR_APP=0 beats an armed repo (rc 1)" "$r" - 0

r=$(mk_repo precedence true)
expect 1 "9. CR_PROFILE=none beats CR_APP=1 (rc 1)" "$r" none 1

r=$(mk_repo tierfilter)
expect 1 "10. CR_PROFILE=free,paid is not an availability signal (rc 1)" "$r" free,paid -

r=$(mk_repo subdir true)
mkdir -p "$r/scripts/deep"
expect 0 "11. probe from a subdir resolves the repo (rc 0)" "$r/scripts/deep" - -

d="$TMPROOT/notarepo"; mkdir -p "$d"
expect 1 "12. not a git repo -> rc 1, no crash" "$d" - -

r=$(mk_repo forked)
printf 'reviews:\n  profile: chill\n' > "$r/.coderabbit.yaml"
git -C "$r" add -A >/dev/null 2>&1
git -C "$r" -c user.email=t@t -c user.name=t commit -qm "inherited from upstream" >/dev/null 2>&1
expect 1 "13. an inherited .coderabbit.yaml does NOT arm (rc 1) [codex-adv-1]" "$r" - -

r=$(mk_repo globalonly)
if ! git -C "$r" config --global himmel.coderabbit true >/dev/null 2>&1; then
    fail "14. setup: could not write the (redirected) global config"
else
    expect 1 "14. a GLOBAL himmel.coderabbit does not arm a repo (rc 1)" "$r" - -
fi

r_on=$(mk_repo silent_on true)
r_off=$(mk_repo silent_off)
noise=$( { probe_rc "$r_on" - -; probe_rc "$r_off" - -; } 2>&1 )
if [ -z "$noise" ]; then
    pass "15. probe is silent on both verdicts"
else
    fail "15. probe is silent on both verdicts" "emitted: $noise"
fi


state_of() { _scoped_env "$2" "$3" cr_app_state "$1"; }

expect_state() {
    local want="$1" label="$2" got
    got=$(state_of "$3" "$4" "$5" 2>/dev/null)
    if [ "$got" = "$want" ]; then pass "$label"; else fail "$label" "wanted '$want', got '$got'"; fi
}

r=$(mk_repo state_armed true)
expect_state armed "16. himmel.coderabbit=true -> armed" "$r" - -

r=$(mk_repo state_bare)
expect_state not-configured "17. no marker -> not-configured [adopter]" "$r" - -

r=$(mk_repo state_broken ture)
expect_state broken "18. an unparseable marker -> broken (not 'not-configured')" "$r" - -

r=$(mk_repo state_optout true)
expect_state disabled "19. CR_PROFILE=none -> disabled" "$r" none -
r=$(mk_repo state_crapp0 true)
expect_state disabled "20. CR_APP=0 -> disabled" "$r" - 0
r=$(mk_repo state_false false)
expect_state disabled "21. himmel.coderabbit=false -> disabled" "$r" - -

r=$(mk_repo state_optout_broken ture)
expect_state disabled "22. CR_PROFILE=none beats a broken marker" "$r" none -

r=$(mk_repo state_forcearm)
expect_state armed "23. CR_APP=1 -> armed" "$r" - 1

r=$(mk_repo state_globalbroken)
if ! git -C "$r" config --global himmel.coderabbit ture >/dev/null 2>&1; then
    fail "24. setup: could not write the (redirected) global config"
else
    expect_state not-configured "24. a GLOBAL broken marker is not this repo's state" "$r" - -
fi

d="$TMPROOT/state_notarepo"; mkdir -p "$d"
expect_state not-configured "25. not a git repo -> not-configured, no crash" "$d" - -

expect 0 "26a. armed still rc 0" "$(mk_repo nc_armed true)" - -
expect 1 "26b. not-configured still rc 1" "$(mk_repo nc_bare)" - -
expect 1 "26c. broken still rc 1 (unchanged, still default-disarmed)" "$(mk_repo nc_broken ture)" - -
expect 1 "26d. disabled still rc 1" "$(mk_repo nc_optout true)" none -

r=$(mk_repo state_quiet ture)
noise=$(state_of "$r" - - 2>&1 >/dev/null)
if [ -z "$noise" ]; then
    pass "27. cr_app_state emits nothing on stderr (even on the broken marker)"
else
    fail "27. cr_app_state emits nothing on stderr (even on the broken marker)" "emitted: $noise"
fi

mk_worktree() {
    local repo="$1" name="$2"
    local wt="$TMPROOT/$name"
    git -C "$repo" -c user.email=t@t -c user.name=t commit -q -m init --allow-empty >/dev/null 2>&1 || return 1
    git -C "$repo" worktree add --quiet "$wt" -b "wt-$name" >/dev/null 2>&1 || return 1
    printf '%s\n' "$wt"
}

r=$(mk_repo wt_primary true)
wt=$(mk_worktree "$r" wt_linked) || { echo "FATAL: mk_worktree wt_linked failed"; exit 1; }
expect_state armed "28. a linked worktree inherits the primary's armed flag" "$wt" - -

r=$(mk_repo wt_wc_primary true)
git -C "$r" config extensions.worktreeConfig true || { echo "FATAL: enabling extensions.worktreeConfig failed"; exit 1; }
wt=$(mk_worktree "$r" wt_wc_linked) || { echo "FATAL: mk_worktree wt_wc_linked failed"; exit 1; }
expect_state armed "29. a linked worktree inherits the flag even under extensions.worktreeConfig" "$wt" - -
echo
echo "  $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
