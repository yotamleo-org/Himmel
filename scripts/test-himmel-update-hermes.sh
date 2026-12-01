#!/usr/bin/env bash
# Smoke test for update_hermes() in himmel-update.sh. Sources the
# script via its HIMMEL_UPDATE_LIB seam so the function runs in isolation with
# HERMES_HOME fixtures — no network, no repo mutation.
set -uo pipefail

# grepq <text> [grep-args...] — a `grep -q` test against <text> with NO
# pipeline. printf/echo-into-`grep -q` is a trap under this file's
# `set -o pipefail`: grep -q exits the instant it matches, the producer
# then takes SIGPIPE writing the remainder, and pipefail reports the
# PIPELINE as failed — so a SUCCESSFUL match returns non-zero whenever
# the match lands early in a large input. A here-string is not a pipeline,
# so the status is grep's own verdict alone.
grepq() { local _t="$1"; shift; grep -q "$@" <<< "$_t"; }

HERE="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck disable=SC1091
HIMMEL_UPDATE_LIB=1 . "$HERE/himmel-update.sh"
# shellcheck source=scripts/lib/timeout-bin.sh
. "$HERE/lib/timeout-bin.sh"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
fail=0

check() {  # <description> <expected-substring> <actual-output>
  if grepq "$3" -E "$2"; then
    echo "ok: $1"
  else
    echo "FAIL: $1"; echo "  expected /$2/ in:"; printf '%s\n' "$3" | sed 's/^/    /'
    fail=1
  fi
}

# run_hermes_check_bounded <HERMES_HOME> — invoke `update_hermes check`
# bounded by `timeout` when it's on PATH. Cases 3/4 below point at the REAL
# NousResearch/hermes-agent remote, so their `git ls-remote` genuinely hits
# github.com with no bound otherwise — making a normally-local/hermetic
# suite network-dependent, and able to hang. `timeout` can't
# run a shell function directly, so it's exported and invoked via `bash -c`;
# falls back to an unbounded direct call when `timeout` isn't available
# (same graceful-degrade convention as check-plugin-drift.sh).
# Budget (re-measured 2026-10-03 on a loaded fleet): the WHOLE
# suite took 5s and 60s alone, 53s and 60s as concurrent runs, and one run hit
# the old 60s per-call cap (exit 124, killed at 68s), and a later run beside
# three other suites took 116s. The four bounded calls share the suite's time,
# so one call's worst figure is <= 116s. Rule: loaded x2 -- 116 * 2 = 232,
# rounded up to 240.
run_hermes_check_bounded() {
  if [ -n "$_TIMEOUT_BIN" ]; then
    export -f update_hermes
    HERMES_HOME="$1" "$_TIMEOUT_BIN" 240 bash -c 'update_hermes check' 2>&1
  else
    HERMES_HOME="$1" update_hermes check 2>&1
  fi
}

# mk_systemctl_stub <dir> <unit>... — writes a fake `systemctl` into <dir>
# that logs every invocation's argv (one line per call) to
# <dir>/systemctl.log, answers `--user list-units ... --plain --no-legend`
# with the given fixture unit lines FILTERED against the PATTERN arguments
# the caller actually passed (each fixture unit is matched with shell `case`
# glob semantics against every pattern, same fnmatch-style rules real
# systemctl uses: this is what makes a glob-only
# `hermes-gateway-*` list call miss a bare `hermes-gateway.service` fixture,
# same as the real multiplexer unit), and answers `--user restart <unit>`
# with rc=1 when <unit> equals $SYSTEMCTL_STUB_FAIL_UNIT (read at RUNTIME,
# by the generated stub — not expanded here), else rc=0. Never the real
# systemd bus, so safe to run against this station's live hermes-gateway
# units.
mk_systemctl_stub() {
  local dir="$1"; shift
  mkdir -p "$dir"
  : > "$dir/units.txt"
  local u
  for u in "$@"; do
    printf '%s loaded active running fixture\n' "$u" >> "$dir/units.txt"
  done
  cat > "$dir/systemctl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$dir/systemctl.log"
if [ "\$1" = "--user" ] && [ "\$2" = "list-units" ]; then
  shift 2
  patterns=""
  while [ \$# -gt 0 ]; do
    case "\$1" in
      --*) break ;;
      *) patterns="\$patterns \$1" ;;
    esac
    shift
  done
  while IFS= read -r line; do
    unit=\${line%% *}
    matched=0
    for p in \$patterns; do
      case "\$unit" in
        \$p) matched=1 ;;
      esac
    done
    [ "\$matched" = 1 ] && printf '%s\n' "\$line"
  done < "$dir/units.txt"
elif [ "\$1" = "--user" ] && [ "\$2" = "restart" ]; then
  [ -n "\${SYSTEMCTL_STUB_ARRIVAL:-}" ] && printf '%s\n' "\$SYSTEMCTL_STUB_ARRIVAL" > "\$PS_STUB_FILE"
  [ "\$3" = "\${SYSTEMCTL_STUB_FAIL_UNIT:-}" ] && exit 1
fi
exit 0
EOF
  chmod +x "$dir/systemctl"
}

# mk_systemctl_liststub_fail <dir> — writes a fake `systemctl` whose
# `--user list-units` branch prints a diagnostic to stderr and exits 1
# (a broken --user D-Bus session), logging every invocation's argv like
# mk_systemctl_stub. `restart` is never expected to be reached from this
# stub (list-units failure must not read as "no units").
mk_systemctl_liststub_fail() {
  local dir="$1"
  mkdir -p "$dir"
  cat > "$dir/systemctl" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "$dir/systemctl.log"
if [ "\$1" = "--user" ] && [ "\$2" = "list-units" ]; then
  echo "Failed to connect to bus: fixture no-session" >&2
  exit 1
fi
exit 0
EOF
  chmod +x "$dir/systemctl"
}

# ── suite-level systemctl stub ────────────────────────────────
# restart_hermes_gateways() fires whenever `update_hermes apply` genuinely
# moves the checkout head — not only from the dedicated gateway-restart cases
# further down. Cases 8/9 below drive `apply` against REAL local git remotes
# and genuinely move the head, so without a stub in place before they run,
# `systemctl` resolves to the real binary and restarts this station's REAL
# hermes-gateway unit (it did, 2026-09-18 15:12:49). Put a
# recording stub first on PATH before ANY case runs. Cases that assert
# restart behaviour (Case 13 on) push their own stub further ahead on PATH
# and are unaffected — their systemctl.log stays separate from this one.
suite_systemctl_dir="$tmp/suite-systemctl"
mk_systemctl_stub "$suite_systemctl_dir" hermes-gateway.service
export PATH="$suite_systemctl_dir:$PATH"
export HOME="$tmp/suite-home"; mkdir -p "$HOME"
export CLAUDE_CONFIG_DIR="$tmp/suite-claude-config"; mkdir -p "$CLAUDE_CONFIG_DIR"
export HERMES_HOME="$tmp/suite-hermes-home-default"

# Sentinel: refuse to run a single case if `systemctl` does not resolve to
# the suite stub above — the alternative is this suite silently falling
# through to the real systemd bus.
resolved_systemctl="$(command -v systemctl)"
if [ "$resolved_systemctl" != "$suite_systemctl_dir/systemctl" ]; then
  echo "FAIL: sentinel — systemctl resolved to '$resolved_systemctl', not the suite stub ($suite_systemctl_dir/systemctl); refusing to run (would hit the real hermes-gateway bus)."
  echo "FAILED"
  exit 1
fi
echo "ok: sentinel — systemctl resolves to the suite stub"

cat > "$suite_systemctl_dir/ps" <<'EOF'
#!/bin/sh
[ "$*" = "-ww -eo pid=,args=" ] || exit 2
[ -n "${PS_STUB_FAIL:-}" ] && exit 1
[ -n "${PS_STUB_FILE:-}" ] || exit 0
cat "$PS_STUB_FILE" # read-sink-ok: a test stub reads the fixture file its suite names
[ -n "${PS_STUB_DRAIN:-}" ] && : > "$PS_STUB_FILE"
exit 0
EOF
chmod +x "$suite_systemctl_dir/ps"
export HIMMEL_UPDATE_PROC_ROOT="$tmp/proc"; mkdir -p "$HIMMEL_UPDATE_PROC_ROOT"
if [ "$(command -v ps)" != "$suite_systemctl_dir/ps" ]; then
  echo "FAIL: sentinel — ps resolved to '$(command -v ps)', not the suite stub"
  echo "FAILED"
  exit 1
fi

# HERMES_HOME is the install ROOT; the git checkout is its hermes-agent/ subdir.

# Case 1: install root with no hermes-agent checkout → "not installed" skip.
out=$(HERMES_HOME="$tmp/nope" update_hermes check 2>&1)
check "absent hermes skips" "skip: hermes not installed as a git checkout" "$out"

# Case 2: hermes-agent/ checkout with a foreign remote → "not a … checkout" skip
# (returns before any fetch/pull, so this stays offline).
git init -q "$tmp/other/hermes-agent"
git -C "$tmp/other/hermes-agent" remote add origin https://github.com/x/y.git
out=$(HERMES_HOME="$tmp/other" update_hermes apply 2>&1)
check "foreign checkout skips" "is not a NousResearch/hermes-agent checkout" "$out"

# Case 3: NousResearch hermes-agent/ checkout, check mode, fetch unreachable →
# graceful handling (offline / current / update-available), never crash/push.
git init -q "$tmp/install/hermes-agent"
git -C "$tmp/install/hermes-agent" remote add origin https://github.com/NousResearch/hermes-agent.git
out=$(run_hermes_check_bounded "$tmp/install")
check "nous checkout check handled" "could not reach origin|hermes is current|update available" "$out"

# Case 4: HERMES_HOME pointing STRAIGHT at the checkout (…/.git present) is
# tolerated — same NousResearch handling.
git init -q "$tmp/direct"
git -C "$tmp/direct" remote add origin https://github.com/NousResearch/hermes-agent.git
out=$(run_hermes_check_bounded "$tmp/direct")
check "direct checkout tolerated" "could not reach origin|hermes is current|update available" "$out"

# ── fail-vs-skip (CR: genuine hermes failures must not be hidden as skipped)─
# update_hermes used to `git pull --ff-only` in one shot
# and swallow BOTH a real non-ff failure AND an unreachable origin as the
# same non-aborting "warn" — hiding a genuinely broken hermes update behind
# "skipped". These cases build REAL local git remotes (bare repos / local
# paths — no real network) so fetch/pull genuinely succeed or fail, then
# assert the fail-vs-skip split end to end (update_hermes AND run_hermes_step,
# whose non-zero return is what makes the chain's
# `if ! run_hermes_step apply; then chain_rc=1; fi` abort like any other item).

# Case 5: a REAL non-fast-forward divergence (local unpushed commit + a
# different commit pushed to origin meanwhile) -> genuine FAILURE, not a skip.
bare5="$tmp/bare5/NousResearch/hermes-agent.git"
mkdir -p "$bare5"; git init -q --bare "$bare5"
seed5="$tmp/seed5"
git clone -q "$bare5" "$seed5"
git -C "$seed5" config user.email "test@test.test"; git -C "$seed5" config user.name "Test"
printf 'v1\n' > "$seed5/f.txt"; git -C "$seed5" add f.txt; git -C "$seed5" commit --quiet -m v1
defbranch5=$(git -C "$seed5" rev-parse --abbrev-ref HEAD)
git -C "$seed5" push --quiet origin "HEAD:$defbranch5"
git clone -q "$bare5" "$tmp/failcase/hermes-agent"
git -C "$tmp/failcase/hermes-agent" config user.email "test@test.test"
git -C "$tmp/failcase/hermes-agent" config user.name "Test"
printf 'local-edit\n' > "$tmp/failcase/hermes-agent/local.txt"
git -C "$tmp/failcase/hermes-agent" add local.txt
git -C "$tmp/failcase/hermes-agent" commit --quiet -m "local unpushed"
printf 'v2\n' > "$seed5/f.txt"; git -C "$seed5" add f.txt; git -C "$seed5" commit --quiet -m v2
git -C "$seed5" push --quiet origin "HEAD:$defbranch5"

rc=0
out=$(HERMES_HOME="$tmp/failcase" update_hermes apply 2>&1) || rc=$?
check "real pull failure: FAILED message (update_hermes)" "FAILED: hermes git pull was not fast-forward" "$out"
if [ "$rc" -ne 0 ]; then echo "ok: real pull failure -> non-zero exit (update_hermes)"; else echo "FAIL: real pull failure -> exit was 0 (update_hermes)"; fail=1; fi

# NOTE: run_hermes_step is called as a plain redirected command here, NOT
# inside a `$(...)` command substitution — command substitution always forks
# a subshell in bash, which would make the function's STATUS_hermes= write
# invisible to this (parent) shell. A redirect on a simple/function command
# does not fork a subshell, so the global assignment is observable afterward.
rc=0
run_out5="$tmp/run-hermes-step-fail.out"
HERMES_HOME="$tmp/failcase" run_hermes_step apply > "$run_out5" 2>&1 || rc=$?
out=$(cat "$run_out5")
check "real pull failure: FAILED message (run_hermes_step)" "FAILED: hermes git pull was not fast-forward" "$out"
if [ "$rc" -ne 0 ]; then echo "ok: real pull failure -> non-zero exit (run_hermes_step, chain would abort)"; else echo "FAIL: real pull failure -> exit was 0 (run_hermes_step)"; fail=1; fi
# shellcheck disable=SC2154  # STATUS_hermes is set by the sourced himmel-update.sh (HIMMEL_UPDATE_LIB=1 seam above)
if [ "$STATUS_hermes" = "failed" ]; then echo "ok: run_hermes_step sets STATUS_hermes=failed on a genuine failure"; else echo "FAIL: STATUS_hermes was '$STATUS_hermes', expected 'failed'"; fail=1; fi

# Case 6: absent hermes -> skipped + run_hermes_step never aborts (rc 0).
rc=0
run_out6="$tmp/run-hermes-step-absent.out"
HERMES_HOME="$tmp/nope2" run_hermes_step apply > "$run_out6" 2>&1 || rc=$?
out=$(cat "$run_out6")
check "absent hermes: skip message (run_hermes_step)" "skip: hermes not installed as a git checkout" "$out"
if [ "$rc" -eq 0 ]; then echo "ok: absent hermes -> exit 0 (run_hermes_step, chain not aborted)"; else echo "FAIL: absent hermes -> exit $rc (run_hermes_step)"; fail=1; fi
# shellcheck disable=SC2154  # STATUS_hermes is set by the sourced himmel-update.sh (HIMMEL_UPDATE_LIB=1 seam above)
if [ "$STATUS_hermes" = "skipped" ]; then echo "ok: run_hermes_step sets STATUS_hermes=skipped when absent"; else echo "FAIL: STATUS_hermes was '$STATUS_hermes', expected 'skipped'"; fail=1; fi

# Case 7: a LOCAL remote path that does not exist forces a
# deterministic, instant, network-free fetch failure — but git's own message
# for it ("does not appear to be a git repository" / "Could not read from
# remote repository") is NOT an offline/DNS-reachability phrase. Before
# EVERY fetch error was masqueraded as a clean skip; now only a
# genuine network-unreachable error gets that treatment, so an invalid/broken
# remote correctly surfaces as a real FAILURE instead. Case 7b below covers
# the genuine-offline classification (skip) via a fake git shim.
git init -q "$tmp/offline/hermes-agent"
git -C "$tmp/offline/hermes-agent" remote add origin "$tmp/no-such-remote/NousResearch/hermes-agent"
rc=0
out=$(HERMES_HOME="$tmp/offline" update_hermes apply 2>&1) || rc=$?
check "invalid remote path (apply): FAILED, not masqueraded as offline" "FAILED: hermes git fetch failed" "$out"
if [ "$rc" -ne 0 ]; then echo "ok: invalid remote path (apply) -> non-zero exit (real failure)"; else echo "FAIL: invalid remote path (apply) -> exit was 0"; fail=1; fi

# Case 7b: a genuine offline/DNS-resolution-style git error
# (matched case-insensitively, e.g. "Could not resolve host") must still be
# a clean SKIP. Real DNS failures aren't reproducible hermetically, so a fake
# `git` shim simulates the exact message; every other git subcommand passes
# straight through to the real git (same idiom as
# scripts/hooks/test-check-pr-mergeable.sh's FAKE_GIT_BIN).
git init -q "$tmp/offline-dns/hermes-agent"
git -C "$tmp/offline-dns/hermes-agent" remote add origin https://github.com/NousResearch/hermes-agent.git
REAL_GIT_7B=$(command -v git)
FAKE_GIT_7B="$tmp/fakegit-7b"
mkdir -p "$FAKE_GIT_7B"
cat > "$FAKE_GIT_7B/git" <<EOF
#!/usr/bin/env bash
# update_hermes always calls git as \`git -C <path> <subcommand> ...\` — skip
# -C's argument to find the real subcommand (idiom shared with
# scripts/graphify/test-refresh-graph-map.sh's T42 git wrapper).
sub=""; skip=0
for a in "\$@"; do
  if [ "\$skip" = 1 ]; then skip=0; continue; fi
  case "\$a" in
    -C|-c) skip=1 ;;
    -*) : ;;
    *) sub="\$a"; break ;;
  esac
done
if [ "\$sub" = "fetch" ]; then
    echo "fatal: unable to access 'https://github.com/NousResearch/hermes-agent.git/': Could not resolve host: github.com" >&2
    exit 128
fi
exec "$REAL_GIT_7B" "\$@"
EOF
chmod +x "$FAKE_GIT_7B/git"
rc=0
out=$(PATH="$FAKE_GIT_7B:$PATH" HERMES_HOME="$tmp/offline-dns" update_hermes apply 2>&1) || rc=$?
check "genuine DNS-style fetch failure: skip message, not FAILED" "skip: could not reach origin" "$out"
if [ "$rc" -eq 0 ]; then echo "ok: genuine DNS-style failure (apply) -> exit 0 (skip, not fail)"; else echo "FAIL: genuine DNS-style failure (apply) -> exit $rc"; fail=1; fi

# Case 8: apply mode follows the branch's CONFIGURED upstream — including a
# non-origin remote and a differently named remote branch — instead of fetching
# origin and then merging @{u}. Keep origin valid-looking but unreachable so
# the old hard-coded behavior would skip without updating.
bare8="$tmp/bare8/NousResearch/hermes-agent.git"
mkdir -p "$bare8"; git init -q --bare "$bare8"
seed8="$tmp/seed8"
git clone -q "$bare8" "$seed8"
git -C "$seed8" config user.email "test@test.test"; git -C "$seed8" config user.name "Test"
printf 'v1\n' > "$seed8/f.txt"; git -C "$seed8" add f.txt; git -C "$seed8" commit --quiet -m v1
git -C "$seed8" push --quiet origin HEAD:release
src8="$tmp/configured-upstream/hermes-agent"
git init -q "$src8"
git -C "$src8" remote add upstream "$bare8"
git -C "$src8" fetch -q upstream refs/heads/release
git -C "$src8" checkout -q -b local-work --track upstream/release
git -C "$src8" remote add origin "$tmp/no-such-origin/NousResearch/hermes-agent"
printf 'v2\n' > "$seed8/f.txt"; git -C "$seed8" add f.txt; git -C "$seed8" commit --quiet -m v2
git -C "$seed8" push --quiet origin HEAD:release
want8=$(git -C "$seed8" rev-parse HEAD)
rc=0
out=$(HERMES_HOME="$tmp/configured-upstream" update_hermes apply 2>&1) || rc=$?
got8=$(git -C "$src8" rev-parse HEAD)
if [ "$rc" -eq 0 ]; then echo "ok: configured upstream (apply) -> exit 0"; else echo "FAIL: configured upstream (apply) -> exit $rc"; printf '%s\n' "$out"; fail=1; fi
if [ "$got8" = "$want8" ]; then echo "ok: apply fetches configured non-origin/differently-named upstream"; else echo "FAIL: apply HEAD was '$got8', expected '$want8'"; printf '%s\n' "$out"; fail=1; fi

# ── --check must not mutate the checkout (CR: was fetch-based) ─────────────
# `update_hermes check` used to run a real `git fetch`,
# which writes FETCH_HEAD and updates remote-tracking refs in the EXTERNAL
# hermes checkout — mutating state under a read-only `--check` contract. Now
# it compares via `git ls-remote` (queries the remote directly, writes
# nothing locally). Build a REAL, reachable local "origin" (a bare repo, no
# real network) and snapshot FETCH_HEAD + every ref before/after — mirrors
# test-himmel-update-chain.sh's Test 4 full-state-snapshot technique.
bareC="$tmp/bare-check/NousResearch/hermes-agent.git"
mkdir -p "$bareC"; git init -q --bare "$bareC"
seedC="$tmp/seed-check"
git clone -q "$bareC" "$seedC"
git -C "$seedC" config user.email "test@test.test"; git -C "$seedC" config user.name "Test"
printf 'v1\n' > "$seedC/f.txt"; git -C "$seedC" add f.txt; git -C "$seedC" commit --quiet -m v1
defbranchC=$(git -C "$seedC" rev-parse --abbrev-ref HEAD)
git -C "$seedC" push --quiet origin "HEAD:$defbranchC"
git clone -q "$bareC" "$tmp/checkmode/hermes-agent"

fetch_head_snapshot() {
    [ -f "$1/.git/FETCH_HEAD" ] && cat "$1/.git/FETCH_HEAD" || echo "not-present"
}
refs_snapshot() {
    git -C "$1" for-each-ref --format='%(refname) %(objectname)' | sort
}

before_fetch_head=$(fetch_head_snapshot "$tmp/checkmode/hermes-agent")
before_refs=$(refs_snapshot "$tmp/checkmode/hermes-agent")
out=$(HERMES_HOME="$tmp/checkmode" update_hermes check 2>&1)
check "--check on a fresh, current checkout: reports current" "hermes is current" "$out"
after_fetch_head=$(fetch_head_snapshot "$tmp/checkmode/hermes-agent")
after_refs=$(refs_snapshot "$tmp/checkmode/hermes-agent")
if [ "$before_fetch_head" = "$after_fetch_head" ]; then echo "ok: --check leaves FETCH_HEAD unchanged"; else echo "FAIL: --check mutated FETCH_HEAD ('$before_fetch_head' -> '$after_fetch_head')"; fail=1; fi
if [ "$before_refs" = "$after_refs" ]; then echo "ok: --check leaves refs/remote-tracking unchanged (no fetch)"; else echo "FAIL: --check mutated refs"; printf 'before:\n%s\nafter:\n%s\n' "$before_refs" "$after_refs"; fail=1; fi

# Remote gains a new commit meanwhile — --check must detect it via ls-remote
# (never fetch) and STILL leave FETCH_HEAD/refs untouched.
printf 'v2\n' > "$seedC/f.txt"; git -C "$seedC" add f.txt; git -C "$seedC" commit --quiet -m v2
git -C "$seedC" push --quiet origin "HEAD:$defbranchC"
out=$(HERMES_HOME="$tmp/checkmode" update_hermes check 2>&1)
check "--check detects a real remote update via ls-remote" "update available" "$out"
after2_fetch_head=$(fetch_head_snapshot "$tmp/checkmode/hermes-agent")
after2_refs=$(refs_snapshot "$tmp/checkmode/hermes-agent")
if [ "$before_fetch_head" = "$after2_fetch_head" ]; then echo "ok: --check (update-available case) still leaves FETCH_HEAD unchanged"; else echo "FAIL: --check (update-available case) mutated FETCH_HEAD"; fail=1; fi
if [ "$before_refs" = "$after2_refs" ]; then echo "ok: --check (update-available case) still leaves refs unchanged"; else echo "FAIL: --check (update-available case) mutated refs"; fail=1; fi

# ── force-pushed upstream must RESYNC, not wedge ──────────────
# NousResearch force-pushes hermes-agent's main, so our HEAD stops being an
# ancestor of upstream and the ff-only merge fails FOREVER — which used to
# abort the whole update chain until a human hand-reset the checkout. Now a
# non-ff FETCH_HEAD resyncs, but ONLY on a clean tree with no commit of our
# own. Both fixtures below deliberately give the SEED and the CHECKOUT
# DIFFERENT identities: `FETCH_HEAD..HEAD` after a force-push holds the OLD
# UPSTREAM commits, so a shared identity would make every case look like
# "our own commit" and the resync could never be exercised.
bareF="$tmp/bareF/NousResearch/hermes-agent.git"
mkdir -p "$bareF"; git init -q --bare "$bareF"
seedF="$tmp/seedF"
git clone -q "$bareF" "$seedF"
git -C "$seedF" config user.email "upstream@test"; git -C "$seedF" config user.name "Upstream"
printf 'v1\n' > "$seedF/f.txt"; git -C "$seedF" add f.txt; git -C "$seedF" commit --quiet -m v1
defbranchF=$(git -C "$seedF" rev-parse --abbrev-ref HEAD)
git -C "$seedF" push --quiet origin "HEAD:$defbranchF"

# Both checkouts are cloned BEFORE the rewrite, so they hold the pre-force-push
# commit exactly like the real hermes checkout does.
git clone -q "$bareF" "$tmp/forcepush/hermes-agent"
git -C "$tmp/forcepush/hermes-agent" config user.email "operator@test"
git -C "$tmp/forcepush/hermes-agent" config user.name "Operator"
oldF=$(git -C "$tmp/forcepush/hermes-agent" rev-parse HEAD)

git clone -q "$bareF" "$tmp/forcepush-ours/hermes-agent"
git -C "$tmp/forcepush-ours/hermes-agent" config user.email "operator@test"
git -C "$tmp/forcepush-ours/hermes-agent" config user.name "Operator"
printf 'mine\n' > "$tmp/forcepush-ours/hermes-agent/mine.txt"
git -C "$tmp/forcepush-ours/hermes-agent" add mine.txt
git -C "$tmp/forcepush-ours/hermes-agent" commit --quiet -m "operator work"

# Upstream REWRITES the very commit we hold and force-pushes over it.
printf 'v1-rewritten\n' > "$seedF/f.txt"; git -C "$seedF" add f.txt
git -C "$seedF" commit --quiet --amend -m "v1 rewritten"
git -C "$seedF" push --quiet --force origin "HEAD:$defbranchF"
wantF=$(git -C "$seedF" rev-parse HEAD)

# Case 9: clean tree, no commit of ours → resync to upstream HEAD, rc 0.
rc=0
out=$(HERMES_HOME="$tmp/forcepush" update_hermes apply 2>&1) || rc=$?
check "force-pushed upstream: resync message, not FAILED" "upstream rewrote history — resynced" "$out"
if [ "$rc" -eq 0 ]; then echo "ok: force-pushed upstream -> exit 0 (chain not aborted)"; else echo "FAIL: force-pushed upstream -> exit $rc"; printf '%s\n' "$out"; fail=1; fi
gotF=$(git -C "$tmp/forcepush/hermes-agent" rev-parse HEAD)
if [ "$gotF" = "$wantF" ]; then echo "ok: force-pushed upstream -> checkout moved to upstream HEAD"; else echo "FAIL: resynced HEAD was '$gotF', expected '$wantF'"; fail=1; fi
rescuedF=$(git -C "$tmp/forcepush/hermes-agent" rev-parse himmel-pre-resync 2>/dev/null || echo missing)
if [ "$rescuedF" = "$oldF" ]; then echo "ok: previous HEAD preserved at tag himmel-pre-resync"; else echo "FAIL: rescue tag was '$rescuedF', expected '$oldF'"; fail=1; fi

# Case 8 and Case 9 above are real head-changing `apply` calls
# with no case-local systemctl stub — exactly the shape that hit the
# operator's real hermes-gateway.service on 2026-09-18. Assert the SUITE
# stub (not the real bus) is what intercepted both restarts.
suite_restarts=$(grep -c -- '--user restart hermes-gateway\.service' "$suite_systemctl_dir/systemctl.log" 2>/dev/null) || true
suite_restarts=${suite_restarts:-0}
if [ "$suite_restarts" -eq 2 ]; then
  echo "ok: suite-level stub intercepted the apply-mode restarts (Case 8, Case 9)"
else
  echo "FAIL: expected 2 restart calls logged to the suite stub from Case 8/9, got $suite_restarts"
  cat "$suite_systemctl_dir/systemctl.log" 2>/dev/null
  fail=1
fi

# Case 10: same force-push shape but the checkout holds a commit by its OWN
# identity → the contract wins, still a genuine FAILURE. This is
# what proves the discriminator is a CONJUNCTION and not just "tree is clean"
# (the tree here is perfectly clean — the work is committed).
rc=0
out=$(HERMES_HOME="$tmp/forcepush-ours" update_hermes apply 2>&1) || rc=$?
check "force-push + our own commit: still FAILED" "FAILED: hermes git pull was not fast-forward" "$out"
if [ "$rc" -ne 0 ]; then echo "ok: force-push + our own commit -> non-zero exit"; else echo "FAIL: force-push + our own commit -> exit was 0"; printf '%s\n' "$out"; fail=1; fi
oursHead=$(git -C "$tmp/forcepush-ours/hermes-agent" rev-parse HEAD)
if [ "$oursHead" != "$wantF" ]; then echo "ok: force-push + our own commit -> checkout NOT reset (work preserved)"; else echo "FAIL: our commit was discarded by the resync"; fail=1; fi

# Case 11: the commit is ours but the configured identity now
# differs only in CASE. git preserves the case an identity was committed with,
# so a case-sensitive match would read our own commit as upstream churn and
# reset --hard over it. Must still FAIL.
git clone -q "$bareF" "$tmp/forcepush-case/hermes-agent"
git -C "$tmp/forcepush-case/hermes-agent" config user.email "Operator@Test"
git -C "$tmp/forcepush-case/hermes-agent" config user.name "Operator"
git -C "$tmp/forcepush-case/hermes-agent" reset --hard -q "$oldF"
printf 'mine\n' > "$tmp/forcepush-case/hermes-agent/mine.txt"
git -C "$tmp/forcepush-case/hermes-agent" add mine.txt
git -C "$tmp/forcepush-case/hermes-agent" commit --quiet -m "operator work (mixed-case identity)"
caseHead=$(git -C "$tmp/forcepush-case/hermes-agent" rev-parse HEAD)
# The checkout now reports its identity in a different case than the commit.
git -C "$tmp/forcepush-case/hermes-agent" config user.email "operator@test"
rc=0
out=$(HERMES_HOME="$tmp/forcepush-case" update_hermes apply 2>&1) || rc=$?
check "case-variant identity: our commit still recognised, FAILED" "FAILED: hermes git pull was not fast-forward" "$out"
if [ "$rc" -ne 0 ]; then echo "ok: case-variant identity -> non-zero exit"; else echo "FAIL: case-variant identity -> exit was 0"; printf '%s\n' "$out"; fail=1; fi
caseNow=$(git -C "$tmp/forcepush-case/hermes-agent" rev-parse HEAD)
if [ "$caseNow" = "$caseHead" ]; then echo "ok: case-variant identity -> checkout NOT reset (work preserved)"; else echo "FAIL: case-variant identity -> our commit was discarded"; fail=1; fi

# Case 12: no HERMES_HOME override and no LOCALAPPDATA (the
# Linux/macOS station shape) must resolve the default root to $HOME/.hermes —
# NEVER $HOME/AppData/Local/hermes (a Windows %LOCALAPPDATA% layout rendered
# under a POSIX $HOME, the ticket's own repro). Both vars are unset in a
# subshell so the rest of the suite's own HERMES_HOME usage elsewhere is
# unaffected; no checkout exists under the scratch $HOME, so this stays a
# cheap offline "not installed" skip that still proves the RESOLVED path.
out=$(
  unset HERMES_HOME LOCALAPPDATA
  HOME="$tmp/linux-default"
  export HOME
  update_hermes check 2>&1
)
check "no HERMES_HOME/LOCALAPPDATA: default root is \$HOME/.hermes" \
  "skip: hermes not installed as a git checkout \\($tmp/linux-default/\\.hermes/hermes-agent\\)" "$out"
if grepq "$out" "AppData"; then
  echo "FAIL: default root resolution fell back to \$HOME/AppData/Local (regression)"; fail=1
else
  echo "ok: default root resolution never falls back to \$HOME/AppData/Local on Linux/macOS"
fi

# ── restart_hermes_gateways() ───────────────────
# himmel-update fast-forwards the hermes-agent checkout but a running
# hermes-gateway unit — per-profile (hermes-gateway-<profile>.service) or the
# multiplexer — keeps old modules
# in memory until restarted (09-08 ImportError incident). These cases drive
# update_hermes via a systemctl STUB on PATH — never the real systemd bus
# (do-not: this station has live units of both shapes).
GW1=hermes-gateway-grow_agent.service
GW2=hermes-gateway-himmel_agent.service
GW3=hermes-gateway.service

# Case 13: apply path, checkout genuinely moves → ONE restart per listed
# unit, and the output names each restarted unit.
bare13="$tmp/bare13/NousResearch/hermes-agent.git"
mkdir -p "$bare13"; git init -q --bare "$bare13"
seed13="$tmp/seed13"
git clone -q "$bare13" "$seed13"
git -C "$seed13" config user.email "test@test.test"; git -C "$seed13" config user.name "Test"
printf 'v1\n' > "$seed13/f.txt"; git -C "$seed13" add f.txt; git -C "$seed13" commit --quiet -m v1
defbranch13=$(git -C "$seed13" rev-parse --abbrev-ref HEAD)
git -C "$seed13" push --quiet origin "HEAD:$defbranch13"
git clone -q "$bare13" "$tmp/moved13/hermes-agent"
printf 'v2\n' > "$seed13/f.txt"; git -C "$seed13" add f.txt; git -C "$seed13" commit --quiet -m v2
git -C "$seed13" push --quiet origin "HEAD:$defbranch13"
want13=$(git -C "$seed13" rev-parse HEAD)
stub13="$tmp/stub13"
mk_systemctl_stub "$stub13" "$GW1" "$GW2"
out=$(PATH="$stub13:$PATH" HERMES_HOME="$tmp/moved13" update_hermes apply 2>&1)
got13=$(git -C "$tmp/moved13/hermes-agent" rev-parse HEAD)
if [ "$got13" = "$want13" ]; then echo "ok: gateway-restart fixture: checkout genuinely moved"; else echo "FAIL: gateway-restart fixture HEAD was '$got13', expected '$want13'"; fail=1; fi
check "checkout moved: restarted $GW1" "restarted $GW1" "$out"
check "checkout moved: restarted $GW2" "restarted $GW2" "$out"
restarts13=$(grep -c -- '--user restart' "$stub13/systemctl.log" 2>/dev/null) || true
restarts13=${restarts13:-0}
if [ "$restarts13" -eq 2 ]; then echo "ok: exactly one restart call per listed unit"; else echo "FAIL: expected 2 restart calls, stub log shows $restarts13"; cat "$stub13/systemctl.log" 2>/dev/null; fail=1; fi

# Case 14: apply path, checkout already current (no move) → ZERO systemctl
# calls — the control proving restart is gated on movement, not on every run.
bare14="$tmp/bare14/NousResearch/hermes-agent.git"
mkdir -p "$bare14"; git init -q --bare "$bare14"
seed14="$tmp/seed14"
git clone -q "$bare14" "$seed14"
git -C "$seed14" config user.email "test@test.test"; git -C "$seed14" config user.name "Test"
printf 'v1\n' > "$seed14/f.txt"; git -C "$seed14" add f.txt; git -C "$seed14" commit --quiet -m v1
defbranch14=$(git -C "$seed14" rev-parse --abbrev-ref HEAD)
git -C "$seed14" push --quiet origin "HEAD:$defbranch14"
git clone -q "$bare14" "$tmp/current14/hermes-agent"
stub14="$tmp/stub14"
mk_systemctl_stub "$stub14" "$GW1" "$GW2"
out=$(PATH="$stub14:$PATH" HERMES_HOME="$tmp/current14" update_hermes apply 2>&1)
if [ -s "$stub14/systemctl.log" ]; then echo "FAIL: no-move apply invoked systemctl"; cat "$stub14/systemctl.log"; fail=1; else echo "ok: no-move apply -> zero systemctl calls"; fi

# Case 15: --check mode never touches systemctl (read-only contract).
bare15="$tmp/bare15/NousResearch/hermes-agent.git"
mkdir -p "$bare15"; git init -q --bare "$bare15"
seed15="$tmp/seed15"
git clone -q "$bare15" "$seed15"
git -C "$seed15" config user.email "test@test.test"; git -C "$seed15" config user.name "Test"
printf 'v1\n' > "$seed15/f.txt"; git -C "$seed15" add f.txt; git -C "$seed15" commit --quiet -m v1
defbranch15=$(git -C "$seed15" rev-parse --abbrev-ref HEAD)
git -C "$seed15" push --quiet origin "HEAD:$defbranch15"
git clone -q "$bare15" "$tmp/checkgw15/hermes-agent"
stub15="$tmp/stub15"
mk_systemctl_stub "$stub15" "$GW1" "$GW2"
out=$(PATH="$stub15:$PATH" HERMES_HOME="$tmp/checkgw15" update_hermes check 2>&1)
if [ -s "$stub15/systemctl.log" ]; then echo "FAIL: --check invoked systemctl"; cat "$stub15/systemctl.log"; fail=1; else echo "ok: --check -> zero systemctl calls"; fi

# Case 16: apply path, checkout moves, NO systemctl anywhere on PATH (scrub
# it — a curated symlink PATH,
# since this station's real systemctl must never run in this suite) → no
# failure, and the output carries the loud advisory naming the exact
# restart shape the operator must run by hand.
bare16="$tmp/bare16/NousResearch/hermes-agent.git"
mkdir -p "$bare16"; git init -q --bare "$bare16"
seed16="$tmp/seed16"
git clone -q "$bare16" "$seed16"
git -C "$seed16" config user.email "test@test.test"; git -C "$seed16" config user.name "Test"
printf 'v1\n' > "$seed16/f.txt"; git -C "$seed16" add f.txt; git -C "$seed16" commit --quiet -m v1
defbranch16=$(git -C "$seed16" rev-parse --abbrev-ref HEAD)
git -C "$seed16" push --quiet origin "HEAD:$defbranch16"
git clone -q "$bare16" "$tmp/nosysctl16/hermes-agent"
printf 'v2\n' > "$seed16/f.txt"; git -C "$seed16" add f.txt; git -C "$seed16" commit --quiet -m v2
git -C "$seed16" push --quiet origin "HEAD:$defbranch16"
NOSYSTEMCTL="$tmp/no-systemctl-path"; mkdir -p "$NOSYSTEMCTL"
for _tool in bash sh git grep sed awk tr cut head tail cat mktemp mkdir dirname basename rm mv cp chmod wc sort ln uname id date env expr find xargs which python3 pip3 timeout readlink realpath; do
  _p="$(command -v "$_tool" 2>/dev/null)" && ln -sf "$_p" "$NOSYSTEMCTL/$_tool" 2>/dev/null
done
rc=0
out=$(PATH="$NOSYSTEMCTL" HERMES_HOME="$tmp/nosysctl16" update_hermes apply 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then echo "ok: no-systemctl apply -> exit 0"; else echo "FAIL: no-systemctl apply -> exit $rc"; printf '%s\n' "$out"; fail=1; fi
check "no systemctl on PATH: loud advisory names exact restart shape" "systemctl --user restart hermes-gateway\\.service \\(multiplexer\\) or hermes-gateway-<profile>\\.service" "$out"

# Case 17: apply path, restart fails for ONE unit → reported FAILED-to-restart
# with the by-hand command, chain NOT aborted (rc 0), and the OTHER unit
# still restarts.
bare17="$tmp/bare17/NousResearch/hermes-agent.git"
mkdir -p "$bare17"; git init -q --bare "$bare17"
seed17="$tmp/seed17"
git clone -q "$bare17" "$seed17"
git -C "$seed17" config user.email "test@test.test"; git -C "$seed17" config user.name "Test"
printf 'v1\n' > "$seed17/f.txt"; git -C "$seed17" add f.txt; git -C "$seed17" commit --quiet -m v1
defbranch17=$(git -C "$seed17" rev-parse --abbrev-ref HEAD)
git -C "$seed17" push --quiet origin "HEAD:$defbranch17"
git clone -q "$bare17" "$tmp/failrestart17/hermes-agent"
printf 'v2\n' > "$seed17/f.txt"; git -C "$seed17" add f.txt; git -C "$seed17" commit --quiet -m v2
git -C "$seed17" push --quiet origin "HEAD:$defbranch17"
stub17="$tmp/stub17"
mk_systemctl_stub "$stub17" "$GW1" "$GW2"
rc=0
out=$(PATH="$stub17:$PATH" HERMES_HOME="$tmp/failrestart17" SYSTEMCTL_STUB_FAIL_UNIT="$GW1" update_hermes apply 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then echo "ok: one restart failing -> exit 0 (chain not aborted)"; else echo "FAIL: one restart failing -> exit $rc"; printf '%s\n' "$out"; fail=1; fi
check "failed restart names the by-hand command for $GW1" "systemctl --user restart $GW1" "$out"
check "other unit still restarted" "restarted $GW2" "$out"

# Case 18: apply path, checkout moves, list-units ITSELF fails
# (broken --user bus) → must not read as "no units running": a loud warn:
# line names the failure + the by-hand fallback, restart is never attempted,
# and the update chain is NOT aborted (rc 0).
bare18="$tmp/bare18/NousResearch/hermes-agent.git"
mkdir -p "$bare18"; git init -q --bare "$bare18"
seed18="$tmp/seed18"
git clone -q "$bare18" "$seed18"
git -C "$seed18" config user.email "test@test.test"; git -C "$seed18" config user.name "Test"
printf 'v1\n' > "$seed18/f.txt"; git -C "$seed18" add f.txt; git -C "$seed18" commit --quiet -m v1
defbranch18=$(git -C "$seed18" rev-parse --abbrev-ref HEAD)
git -C "$seed18" push --quiet origin "HEAD:$defbranch18"
git clone -q "$bare18" "$tmp/listfail18/hermes-agent"
printf 'v2\n' > "$seed18/f.txt"; git -C "$seed18" add f.txt; git -C "$seed18" commit --quiet -m v2
git -C "$seed18" push --quiet origin "HEAD:$defbranch18"
stub18="$tmp/stub18"
mk_systemctl_liststub_fail "$stub18"
rc=0
out=$(PATH="$stub18:$PATH" HERMES_HOME="$tmp/listfail18" update_hermes apply 2>&1) || rc=$?
if [ "$rc" -eq 0 ]; then echo "ok: list-units failure -> exit 0 (chain not aborted)"; else echo "FAIL: list-units failure -> exit $rc"; printf '%s\n' "$out"; fail=1; fi
check "list-units failure: loud warn: names the failure" "warn: could not list hermes-gateway units" "$out"
restarts18=$(grep -c -- '--user restart' "$stub18/systemctl.log" 2>/dev/null) || true
restarts18=${restarts18:-0}
if [ "$restarts18" -eq 0 ]; then echo "ok: list-units failure -> zero restart calls"; else echo "FAIL: expected 0 restart calls, stub log shows $restarts18"; cat "$stub18/systemctl.log" 2>/dev/null; fail=1; fi

# Case 19: list-units SUCCEEDS with EMPTY output (no
# gateways currently running) → no warn: line, zero restart calls — today's
# silent no-op behaviour is preserved for the genuinely-empty case.
bare19="$tmp/bare19/NousResearch/hermes-agent.git"
mkdir -p "$bare19"; git init -q --bare "$bare19"
seed19="$tmp/seed19"
git clone -q "$bare19" "$seed19"
git -C "$seed19" config user.email "test@test.test"; git -C "$seed19" config user.name "Test"
printf 'v1\n' > "$seed19/f.txt"; git -C "$seed19" add f.txt; git -C "$seed19" commit --quiet -m v1
defbranch19=$(git -C "$seed19" rev-parse --abbrev-ref HEAD)
git -C "$seed19" push --quiet origin "HEAD:$defbranch19"
git clone -q "$bare19" "$tmp/emptylist19/hermes-agent"
printf 'v2\n' > "$seed19/f.txt"; git -C "$seed19" add f.txt; git -C "$seed19" commit --quiet -m v2
git -C "$seed19" push --quiet origin "HEAD:$defbranch19"
stub19="$tmp/stub19"
mk_systemctl_stub "$stub19"
apply_rc19=0
out=$(PATH="$stub19:$PATH" HERMES_HOME="$tmp/emptylist19" update_hermes apply 2>&1) || apply_rc19=$?
if [ "$apply_rc19" -eq 0 ]; then echo "ok: empty list-units output -> update_hermes apply exits 0"; else echo "FAIL: update_hermes apply exited $apply_rc19"; printf '%s\n' "$out"; fail=1; fi
if grep -q -- '--user list-units' "$stub19/systemctl.log" 2>/dev/null; then echo "ok: empty list-units output -> list-units was actually invoked"; else echo "FAIL: list-units was never invoked — case 19 proves nothing"; cat "$stub19/systemctl.log" 2>/dev/null; fail=1; fi
if grepq "$out" -E 'warn: could not list hermes-gateway units'; then echo "FAIL: empty list-units output produced a warn: line"; fail=1; else echo "ok: empty list-units output -> no warn: line"; fi
restarts19=$(grep -c -- '--user restart' "$stub19/systemctl.log" 2>/dev/null) || true
restarts19=${restarts19:-0}
if [ "$restarts19" -eq 0 ]; then echo "ok: empty list-units output -> zero restart calls"; else echo "FAIL: expected 0 restart calls, stub log shows $restarts19"; cat "$stub19/systemctl.log" 2>/dev/null; fail=1; fi

# Case 20: apply path, checkout moves, ONLY the multiplexer
# unit ($GW3, bare hermes-gateway.service — no per-profile units running) →
# it still gets restarted. A `list-units 'hermes-gateway-*'`-only call (the
# pre-fix glob) never matches this fixture, so this case is RED against the
# unmodified script and GREEN once the list call also names the bare unit.
bare20="$tmp/bare20/NousResearch/hermes-agent.git"
mkdir -p "$bare20"; git init -q --bare "$bare20"
seed20="$tmp/seed20"
git clone -q "$bare20" "$seed20"
git -C "$seed20" config user.email "test@test.test"; git -C "$seed20" config user.name "Test"
printf 'v1\n' > "$seed20/f.txt"; git -C "$seed20" add f.txt; git -C "$seed20" commit --quiet -m v1
defbranch20=$(git -C "$seed20" rev-parse --abbrev-ref HEAD)
git -C "$seed20" push --quiet origin "HEAD:$defbranch20"
git clone -q "$bare20" "$tmp/mux20/hermes-agent"
printf 'v2\n' > "$seed20/f.txt"; git -C "$seed20" add f.txt; git -C "$seed20" commit --quiet -m v2
git -C "$seed20" push --quiet origin "HEAD:$defbranch20"
want20=$(git -C "$seed20" rev-parse HEAD)
stub20="$tmp/stub20"
mk_systemctl_stub "$stub20" "$GW3"
out=$(PATH="$stub20:$PATH" HERMES_HOME="$tmp/mux20" update_hermes apply 2>&1)
got20=$(git -C "$tmp/mux20/hermes-agent" rev-parse HEAD)
if [ "$got20" = "$want20" ]; then echo "ok: multiplexer fixture: checkout genuinely moved"; else echo "FAIL: multiplexer fixture HEAD was '$got20', expected '$want20'"; fail=1; fi
check "multiplexer-only: restarted $GW3" "restarted $GW3" "$out"
restarts20=$(grep -c -- '--user restart' "$stub20/systemctl.log" 2>/dev/null) || true
restarts20=${restarts20:-0}
if [ "$restarts20" -eq 1 ]; then echo "ok: multiplexer-only -> exactly one restart call"; else echo "FAIL: expected 1 restart call, stub log shows $restarts20"; cat "$stub20/systemctl.log" 2>/dev/null; fail=1; fi

# Case 21: apply path, checkout moves, multiplexer unit ($GW3)
# running ALONGSIDE a per-profile unit ($GW1) — the mixed-shape window
# during/after a `hermes gateway migrate --standalone` rollback — BOTH get
# restarted.
bare21="$tmp/bare21/NousResearch/hermes-agent.git"
mkdir -p "$bare21"; git init -q --bare "$bare21"
seed21="$tmp/seed21"
git clone -q "$bare21" "$seed21"
git -C "$seed21" config user.email "test@test.test"; git -C "$seed21" config user.name "Test"
printf 'v1\n' > "$seed21/f.txt"; git -C "$seed21" add f.txt; git -C "$seed21" commit --quiet -m v1
defbranch21=$(git -C "$seed21" rev-parse --abbrev-ref HEAD)
git -C "$seed21" push --quiet origin "HEAD:$defbranch21"
git clone -q "$bare21" "$tmp/mixed21/hermes-agent"
printf 'v2\n' > "$seed21/f.txt"; git -C "$seed21" add f.txt; git -C "$seed21" commit --quiet -m v2
git -C "$seed21" push --quiet origin "HEAD:$defbranch21"
stub21="$tmp/stub21"
mk_systemctl_stub "$stub21" "$GW3" "$GW1"
out=$(PATH="$stub21:$PATH" HERMES_HOME="$tmp/mixed21" update_hermes apply 2>&1)
check "mixed shapes: restarted $GW3" "restarted $GW3" "$out"
check "mixed shapes: restarted $GW1" "restarted $GW1" "$out"
restarts21=$(grep -c -- '--user restart' "$stub21/systemctl.log" 2>/dev/null) || true
restarts21=${restarts21:-0}
if [ "$restarts21" -eq 2 ]; then echo "ok: mixed shapes -> exactly two restart calls"; else echo "FAIL: expected 2 restart calls, stub log shows $restarts21"; cat "$stub21/systemctl.log" 2>/dev/null; fail=1; fi

sleepstub="$tmp/sleepstub"; mkdir -p "$sleepstub"
printf '#!/bin/sh\necho "$*" >> "%s/sleep.log"\nexit 0\n' "$sleepstub" > "$sleepstub/sleep"
chmod +x "$sleepstub/sleep"

mk_moved_checkout() {
  local bare="$tmp/bare-$1/NousResearch/hermes-agent.git" seed="$tmp/seed-$1" branch
  mkdir -p "$bare"; git init -q --bare "$bare"
  git clone -q "$bare" "$seed"
  git -C "$seed" config user.email "test@test.test"; git -C "$seed" config user.name "Test"
  printf 'v1\n' > "$seed/f.txt"; git -C "$seed" add f.txt; git -C "$seed" commit --quiet -m v1
  branch=$(git -C "$seed" rev-parse --abbrev-ref HEAD)
  git -C "$seed" push --quiet origin "HEAD:$branch"
  git clone -q "$bare" "$tmp/$1/hermes-agent"
  printf 'v2\n' > "$seed/f.txt"; git -C "$seed" add f.txt; git -C "$seed" commit --quiet -m v2
  git -C "$seed" push --quiet origin "HEAD:$branch"
}

run_gw_case() {
  local name="$1" wait_secs="$2"; shift 2
  mk_moved_checkout "$name"
  mk_systemctl_stub "$tmp/stub-$name" "$GW3"
  : > "$tmp/ps-$name.txt"
  [ "$#" -gt 0 ] && printf '%s\n' "$@" > "$tmp/ps-$name.txt"
  : > "$sleepstub/sleep.log"
  rc=0
  out=$(PATH="$tmp/stub-$name:$sleepstub:$PATH" HERMES_HOME="$tmp/$name" PS_STUB_FILE="$tmp/ps-$name.txt" \
    HIMMEL_UPDATE_GATEWAY_WAIT_SECS="$wait_secs" update_hermes apply 2>&1) || rc=$?
  restarts=$(grep -c -- '--user restart' "$tmp/stub-$name/systemctl.log" 2>/dev/null) || true
  restarts=${restarts:-0}
}

expect_restarts() {
  if [ "$restarts" -eq "$2" ] && [ "$rc" -eq 0 ]; then
    echo "ok: $1"
  else
    echo "FAIL: $1 (restart calls $restarts, expected $2; rc $rc)"; printf '%s\n' "$out" | sed 's/^/    /'
    fail=1
  fi
}

run_gw_case panel22 0 " 4242 bash /w/x/scripts/cr/critic-panel.sh --head 0123abc --branch feat/x --base main"
expect_restarts "panel in flight -> no restart, update not aborted" 0
last22=$(printf '%s\n' "$out" | tail -n 1)
check "pending restart is the last line" "pending: hermes-gateway restart NOT done" "$last22"
check "pending restart names the review it waited for" "pid 4242 critic-panel\\.sh --head 0123abc --branch feat/x" "$last22"
check "pending restart gives the by-hand command" "systemctl --user restart $GW3" "$last22"
if grepq "$out" -F "skip:"; then echo "FAIL: pending output carries 'skip:' (run_hermes_step would report the whole hermes update skipped)"; fail=1; else echo "ok: pending output does not read as a skipped update"; fi

run_gw_case panel23a 0 " 4300 /usr/bin/bash scripts/cr/panel-first-pass.sh --branch feat/y"
expect_restarts "panel-first-pass.sh in flight -> no restart" 0
check "panel-first-pass.sh is named in the pending step" "pending: .*pid 4300 panel-first-pass\\.sh" "$out"
run_gw_case panel23b 0 " 4301 bash /w/y/scripts/cr/critic-first-pass.sh --model m"
expect_restarts "critic-first-pass.sh in flight -> no restart" 0
check "critic-first-pass.sh is named in the pending step" "pending: .*pid 4301 critic-first-pass\\.sh" "$out"
run_gw_case space23c 0 " 4302 bash /srv/J Smith/himmel/scripts/cr/critic-panel.sh --branch feat/sp"
expect_restarts "script path with a space -> no restart" 0
check "the spaced path is named in the pending step" "pending: .*pid 4302 critic-panel\\.sh --branch feat/sp" "$out"
run_gw_case opt23d 0 " 4303 bash -O extglob -o pipefail scripts/cr/critic-panel.sh --branch feat/o"
expect_restarts "shell options that take an argument -> no restart" 0
check "the optioned shell is named in the pending step" "pending: .*pid 4303 critic-panel\\.sh --branch feat/o" "$out"

mk_moved_checkout between23e
mk_systemctl_stub "$tmp/stub-between23e" "$GW3" "$GW1"
: > "$tmp/ps-between23e.txt"
rc=0
out=$(PATH="$tmp/stub-between23e:$sleepstub:$PATH" HERMES_HOME="$tmp/between23e" PS_STUB_FILE="$tmp/ps-between23e.txt" \
  SYSTEMCTL_STUB_ARRIVAL=" 4304 bash scripts/cr/critic-panel.sh --branch feat/late" \
  HIMMEL_UPDATE_GATEWAY_WAIT_SECS=0 update_hermes apply 2>&1) || rc=$?
restarts=$(grep -c -- '--user restart' "$tmp/stub-between23e/systemctl.log" 2>/dev/null) || true
expect_restarts "panel starting between two unit restarts -> the second is held" 1
check "only the unit not yet restarted is left pending" "run: systemctl --user restart $GW1\$" "$(printf '%s\n' "$out" | tail -n 1)"

mk_proc_argv() {
  local pid="$1"; shift
  mkdir -p "$HIMMEL_UPDATE_PROC_ROOT/$pid"
  printf '%s\0' "$@" > "$HIMMEL_UPDATE_PROC_ROOT/$pid/cmdline"
}
mk_proc_argv 5006 bash ./deploy scripts/cr/critic-panel.sh
mk_proc_argv 5007 bash /opt/deploy scripts/cr/critic-panel.sh
mk_proc_argv 4305 bash "./My Work/scripts/cr/critic-panel.sh" --branch feat/rel
run_gw_case rel23f 0 " 4305 bash ./My Work/scripts/cr/critic-panel.sh --branch feat/rel"
expect_restarts "relative script path with a space (exact argv) -> no restart" 0
check "the exact-argv panel is named in the pending step" "pending: .*pid 4305 critic-panel\\.sh --branch feat/rel" "$out"
run_gw_case rel23g 0 " 4306 bash ./My Work/scripts/cr/critic-panel.sh --branch feat/nop"
expect_restarts "relative script path with a space, argv unreadable -> no restart" 0
check "the unreadable-argv panel is named in the pending step" "pending: .*pid 4306 critic-panel\\.sh --branch feat/nop" "$out"
mk_proc_argv 4307 bash --rcfile /dev/null /w/scripts/cr/critic-panel.sh --branch feat/rc
mk_proc_argv 4308 bash --init-file /dev/null /w/scripts/cr/critic-panel.sh --branch feat/init
run_gw_case rc23h 0 " 4307 bash --rcfile /dev/null /w/scripts/cr/critic-panel.sh --branch feat/rc"
expect_restarts "--rcfile takes its filename -> no restart" 0
check "the --rcfile panel is named in the pending step" "pending: .*pid 4307 critic-panel\\.sh --branch feat/rc" "$out"
run_gw_case init23i 0 " 4308 bash --init-file /dev/null /w/scripts/cr/critic-panel.sh --branch feat/init"
expect_restarts "--init-file takes its filename -> no restart" 0
check "the --init-file panel is named in the pending step" "pending: .*pid 4308 critic-panel\\.sh --branch feat/init" "$out"
run_gw_case dotsh23j 0 " 4309 bash /srv/Work.sh Trees/scripts/cr/critic-panel.sh --branch feat/dotsh"
expect_restarts "spaced path with an earlier .sh word, argv unreadable -> no restart" 0
check "the .sh-word path is named in the pending step" "pending: .*pid 4309 critic-panel\\.sh --branch feat/dotsh" "$out"
run_gw_case idle24 600 \
  " 5007 bash /opt/deploy scripts/cr/critic-panel.sh" \
  " 5001 vim scripts/cr/critic-panel.sh" \
  " 5002 grep -n x scripts/cr/panel-first-pass.sh" \
  " 5003 claude --model m run bash scripts/cr/critic-panel.sh and report" \
  " 5004 bash /w/scripts/cr/test-critic-panel.sh" \
  " 5005 bash -c cd /w && ls scripts/cr/critic-panel.sh" \
  " 5006 bash ./deploy scripts/cr/critic-panel.sh"
expect_restarts "no panel in flight -> restart happens (control)" 1
if [ ! -s "$sleepstub/sleep.log" ]; then echo "ok: no panel in flight -> no wait"; else echo "FAIL: waited with no panel in flight"; fail=1; fi

export PS_STUB_DRAIN=1
run_gw_case ends25 600 " 4400 bash /w/scripts/cr/critic-panel.sh --branch feat/z"
unset PS_STUB_DRAIN
expect_restarts "panel ends inside the bound -> restart after the wait" 1
check "the wait names the review" "waiting .*pid 4400 critic-panel\\.sh --branch feat/z" "$out"
if [ -s "$sleepstub/sleep.log" ]; then echo "ok: it waited before restarting"; else echo "FAIL: restarted without waiting"; fail=1; fi

run_gw_case stuck26 30 " 4500 bash /w/scripts/cr/critic-panel.sh --branch feat/s"
expect_restarts "panel still running at the bound -> no restart" 0
slept26=$(awk '{s+=$1} END {print s+0}' "$sleepstub/sleep.log")
if [ "$slept26" -eq 30 ]; then echo "ok: slept exactly the 30s bound"; else echo "FAIL: slept ${slept26}s, expected the 30s bound"; fail=1; fi

export PS_STUB_FAIL=1
run_gw_case psfail27 0
unset PS_STUB_FAIL
expect_restarts "process list unreadable -> no restart" 0
check "unreadable process list is named in the pending step" "pending: hermes-gateway restart NOT done.*could not read the process list" "$out"

# ── report_cadence_stale() — stale cadence runner nudge ─────
# Same lib seams; *_BAT_DIR point at fixture runner dirs.
# cadence_runner_stamp reads only POSIX .sh runners.

# Case 5: no runners present anywhere → silent no-op (cadences not armed).
out=$(PIPELINE_BAT_DIR="$tmp/cad-empty" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
if [ -z "$out" ]; then echo "ok: cadence absent → silent"; else echo "FAIL: cadence absent not silent"; printf '%s\n' "$out"; fail=1; fi

# Case 6: a retired-format-only directory is not armed, even if a stale
# platform override remains in the environment.
mkdir -p "$tmp/cad-bat-current"
printf 'rem himmel-cadence-runner-format: %s\r\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
  > "$tmp/cad-bat-current/pipeline-harvest.bat"
if ver=$(CADENCE_RUNNER_PLATFORM_OS=windows cadence_runner_stamp "$tmp/cad-bat-current"); then
  echo "FAIL: retired-format probe unexpectedly armed (got '$ver')"; fail=1
else
  echo "ok: retired-format-only directory is not armed"
fi

# Case 6b: the SAME .bat-only fixture, read as Linux → the
# dormant Windows twin is invisible to the Linux reader (reads as "not
# armed" there) instead of pinning a false-stale floor.
if ver=$(CADENCE_RUNNER_PLATFORM_OS=linux cadence_runner_stamp "$tmp/cad-bat-current" 2>&1); then
  echo "FAIL: Linux-platform probe unexpectedly saw the dormant .bat twin (got '$ver')"; fail=1
else
  echo "ok: Linux-platform probe ignores the dormant .bat twin (not armed)"
fi

# Case 7: pipeline runner with no format stamp →
# STALE nudge with pipeline re-arm hint.
mkdir -p "$tmp/cad-stale"
printf '#!/bin/sh\necho old\n' > "$tmp/cad-stale/pipeline-harvest.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-stale" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "stale pipeline cadence nudged (message)" "pipeline-cadence runners are STALE" "$out"
check "stale pipeline cadence nudged (rearm hint)" "bash scripts/luna/pipeline-cadence.sh arm --force" "$out"

# Case 9: graphmap runner stamped stale → STALE nudge with graphmap re-arm hint.
mkdir -p "$tmp/cad-graphmap-stale"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" \
  > "$tmp/cad-graphmap-stale/graphmap-himmel.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-empty" \
  GRAPHMAP_BAT_DIR="$tmp/cad-graphmap-stale" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "stale graphmap cadence nudged (message)" "graphmap-cadence runners are STALE" "$out"
check "stale graphmap cadence nudged (rearm hint)" "bash scripts/luna/graphmap-cadence.sh arm --rewrite-armed" "$out"

# Case 10: pipeline-only runner stamped at the current version → no nudge and
# empty graphmap dirs do not false-positive.
mkdir -p "$tmp/cad-current"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho cur\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
    > "$tmp/cad-current/pipeline-harvest.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-current" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
if [ -z "$out" ]; then echo "ok: current cadence → silent"; else echo "FAIL: current cadence wrongly nudged"; printf '%s\n' "$out"; fail=1; fi

mkdir -p "$tmp/cad-steering-stale"
printf '#!/usr/bin/env bash\necho old\n' > "$tmp/cad-steering-stale/steering-cull-cadence.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-empty" STEERING_CULL_RUNNER_DIR="$tmp/cad-steering-stale" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "stale steering-cull cadence nudged (message)" "steering-cull-cadence runners are STALE" "$out"
check "stale steering-cull cadence nudged (rearm hint)" "bash scripts/cleanup/steering-cull-cadence.sh arm --force --proposal-dir" "$out"

# Case 11: malformed marker (present but no version number) → safe fallback to
# version 0 → treated as stale (nudge), never a crash under set -e.
mkdir -p "$tmp/cad-malformed"
printf '#!/bin/sh\n# himmel-cadence-runner-format:\necho bad\n' > "$tmp/cad-malformed/pipeline-harvest.sh"
out=$(PIPELINE_BAT_DIR="$tmp/cad-malformed" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "malformed stamp → stale fallback (message)" "pipeline-cadence runners are STALE" "$out"
check "malformed stamp → stale fallback (rearm hint)" "bash scripts/luna/pipeline-cadence.sh arm --force" "$out"

# Case 12: MIXED runner versions in one dir → probe returns the MINIMUM (one
# current runner must not mask a stale sibling — interrupted re-arm).
mkdir -p "$tmp/cad-mixed"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho cur\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
  > "$tmp/cad-mixed/pipeline-harvest.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" \
  > "$tmp/cad-mixed/pipeline-health.sh"
ver=$(cadence_runner_stamp "$tmp/cad-mixed")
if [ "$ver" = "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" ]; then echo "ok: mixed versions → minimum wins"; else echo "FAIL: mixed-version probe got '$ver'"; fail=1; fi
out=$(PIPELINE_BAT_DIR="$tmp/cad-mixed" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
check "mixed-version cadence nudged" "pipeline-cadence runners are STALE" "$out"

# Case 12b: a dormant STALE .bat twin alongside a
# CURRENT .sh runner for the SAME basename must not pin the Linux minimum —
# only the current platform's extension is read, so the dormant cross-
# platform twin never masks (or is masked by) the live one.
mkdir -p "$tmp/cad-platform-twin"
printf 'rem himmel-cadence-runner-format: %s\r\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" \
  > "$tmp/cad-platform-twin/pipeline-harvest.bat"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho cur\n' "$CADENCE_RUNNER_FORMAT_VERSION" \
  > "$tmp/cad-platform-twin/pipeline-harvest.sh"
ver=$(CADENCE_RUNNER_PLATFORM_OS=linux cadence_runner_stamp "$tmp/cad-platform-twin")
if [ "$ver" = "$CADENCE_RUNNER_FORMAT_VERSION" ]; then echo "ok: Linux probe reads only the .sh twin (dormant .bat ignored)"; else echo "FAIL: Linux probe pinned by dormant .bat twin (got '$ver')"; fail=1; fi
out=$(CADENCE_RUNNER_PLATFORM_OS=linux PIPELINE_BAT_DIR="$tmp/cad-platform-twin" \
  GRAPHMAP_BAT_DIR="$tmp/graphmap-empty" QMD_CADENCE_BAT_DIR="$tmp/qmd-empty" report_cadence_stale 2>&1)
if [ -z "$out" ]; then echo "ok: pipeline platform-twin fixture → no STALE line on Linux"; else echo "FAIL: pipeline platform-twin fixture wrongly nudged on Linux"; printf '%s\n' "$out"; fail=1; fi

ver=$(CADENCE_RUNNER_PLATFORM_OS=windows cadence_runner_stamp "$tmp/cad-platform-twin")
if [ "$ver" = "$CADENCE_RUNNER_FORMAT_VERSION" ]; then echo "ok: retired platform override cannot select the .bat twin"; else echo "FAIL: retired platform override changed the POSIX stamp to '$ver'"; fail=1; fi

# Case 13: cadence_user_home echoes $HOME verbatim.
uh=$(USERPROFILE='' HOME="$tmp/fake-home" cadence_user_home)
if [ "$uh" = "$tmp/fake-home" ]; then echo "ok: cadence_user_home falls back to HOME"; else echo "FAIL: cadence_user_home got '$uh'"; fail=1; fi

rr="$tmp/rearm-root"; mkdir -p "$rr/scripts/luna" "$rr/scripts/cleanup" "$rr/scripts/upstreams" "$rr/scripts/graphify"
for s in luna/pipeline-cadence luna/graphmap-cadence luna/qmd-cadence upstreams/upstream-watch-cadence graphify/graph-choices-cadence cleanup/steering-cull-cadence; do
  printf '#!/usr/bin/env bash\necho "%s $* [$#]" >> "%s/arm.log"\necho "stub ARMED"\n' "$s" "$rr" > "$rr/scripts/$s.sh"
done
mkdir -p "$tmp/rr-pipeline" "$tmp/rr-graphmap-absent" "$tmp/rr-qmd-absent"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\necho old\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" > "$tmp/rr-pipeline/pipeline-harvest.sh"
rr_env() { HIMMEL_REARM_ROOT="$rr" PIPELINE_BAT_DIR="$tmp/rr-pipeline" GRAPHMAP_BAT_DIR="$tmp/rr-graphmap-absent" \
  QMD_CADENCE_BAT_DIR="$tmp/rr-qmd-absent" UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" \
  STEERING_CULL_RUNNER_DIR="$tmp/rr-none" "$@"; }
: > "$rr/arm.log"
out=$(rr_env report_cadence_stale check 2>&1)
check "check mode still only nudges the stale pipeline cadence" "pipeline-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: check mode arms nothing"; else echo "FAIL: check mode ran an arm command"; cat "$rr/arm.log"; fail=1; fi
out=$(rr_env report_cadence_stale apply 2>&1)
check "pipeline with no readable settings falls back to the nudge" "pipeline-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: unreadable pipeline settings are not armed at defaults"; else echo "FAIL: pipeline armed without its settings"; cat "$rr/arm.log"; fail=1; fi
rrp="$tmp/rr-pipeline-full"; mkdir -p "$rrp"
stampP="$((CADENCE_RUNNER_FORMAT_VERSION - 1))"
# shellcheck disable=SC2016  # fixture runner text stays literal
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n    cd /v/my-vault || { echo x; }\n    _nightly_step nightly-feeds /t/feed.mjs --vault /v/my-vault --cap 3\n_rc=0; /bin/claude --model m-harvest --permission-mode acceptEdits x ig-media-enrich\\ --limit\\ 7\\ --include-evidence.\\ The\n' "$stampP" > "$rrp/pipeline-harvest.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n_nightly_step nightly-promote /t/p.mjs /v/my-vault --apply --limit 9 --no-telegram-digest\n_nightly_step nightly-actions /t/a.mjs --vault /v/my-vault --apply --limit 4\n_rc=0; /bin/claude --model m-synth --permission-mode acceptEdits x\n' "$stampP" > "$rrp/pipeline-synthesize.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: %s\n_rc=0; /bin/claude --model m-health --permission-mode acceptEdits x\n' "$stampP" > "$rrp/pipeline-health.sh"
mkdir -p "$tmp/rr-crons"
printf '#!/bin/sh\ncat <<EOT\n45 01 * * * /x/f.sh # HIMMEL-Pipeline-FetchHealth\n00 09 * * * /x/h.sh # HIMMEL-Pipeline-Harvest\n08 08 * * * /x/s.sh # HIMMEL-Pipeline-Synthesize\n30 09 * * 3 /x/l.sh # HIMMEL-Pipeline-Health\n05 03 * * * /x/q.sh # HIMMEL-Qmd-Reindex\n09 08 * * * /x/u.sh # HIMMEL-UpstreamWatch\n40 09 * * * /x/g.sh # HIMMEL-GraphChoices\nEOT\n' > "$tmp/rr-crons/crontab"; chmod +x "$tmp/rr-crons/crontab"
: > "$rr/arm.log"
out=$(PIPELINE_CRONTAB="$tmp/rr-crons/crontab" PIPELINE_BAT_DIR="$rrp" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "stale armed pipeline cadence is re-armed (one line)" "pipeline-cadence runners were STALE" "$out"
check "pipeline re-armed with its own non-default settings, zero-padded 08/09 intact" \
  "luna/pipeline-cadence arm --force --fetch-health-time 01:45 --harvest-time 09:00 --synth-time 08:08 --health-day WED --health-time 09:30 --harvest-model m-harvest --synth-model m-synth --health-model m-health --feed-cap 3 --promote-limit 9 --actions-limit 4 --ig-limit 7 --vault /v/my-vault" "$(cat "$rr/arm.log")"
if [ "$(wc -l < "$rr/arm.log")" -eq 1 ]; then echo "ok: unarmed graphmap/qmd/others were not armed"; else echo "FAIL: apply armed an unarmed cadence"; cat "$rr/arm.log"; fail=1; fi
mkdir -p "$tmp/rr-qmd" "$tmp/rr-up" "$tmp/rr-gc"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n' > "$tmp/rr-qmd/qmd-reindex.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n' > "$tmp/rr-up/upstream-watch.sh"
printf '#!/bin/sh\n# himmel-cadence-runner-format: 1\n' > "$tmp/rr-gc/graph-choices.sh"
: > "$rr/arm.log"
out=$(QMD_CADENCE_CRONTAB="$tmp/rr-crons/crontab" UPSTREAMWATCH_CRONTAB="$tmp/rr-crons/crontab" GRAPH_CHOICES_CRONTAB="$tmp/rr-crons/crontab" \
  PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-qmd" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-up" GRAPH_CHOICES_BAT_DIR="$tmp/rr-gc" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "qmd re-armed at its own time" "luna/qmd-cadence arm --force --time 03:05" "$(cat "$rr/arm.log")"
check "upstream-watch re-armed at its own zero-padded 08:09" "upstreams/upstream-watch-cadence arm --force --time 08:09" "$(cat "$rr/arm.log")"
check "graph-choices re-armed at its own time" "graphify/graph-choices-cadence arm --force --time 09:40" "$(cat "$rr/arm.log")"
printf '#!/bin/sh\necho "17 * * * * /x/q.sh # HIMMEL-Qmd-Reindex"\n' > "$tmp/rr-crons/crontab-hourly"; chmod +x "$tmp/rr-crons/crontab-hourly"
: > "$rr/arm.log"
out=$(QMD_CADENCE_CRONTAB="$tmp/rr-crons/crontab-hourly" PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-qmd" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "qmd armed --hourly falls back to the nudge" "qmd-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: hourly qmd is not re-armed at the daily default"; else echo "FAIL: hourly qmd re-armed"; cat "$rr/arm.log"; fail=1; fi
printf '#!/bin/sh\ncat <<EOT\n45 01 * * * /x/f.sh # HIMMEL-Pipeline-FetchHealth\n00 09 * * 2 /x/h.sh # HIMMEL-Pipeline-Harvest\n08 08 * * * /x/s.sh # HIMMEL-Pipeline-Synthesize\n30 09 * * 3 /x/l.sh # HIMMEL-Pipeline-Health\nEOT\n' > "$tmp/rr-crons/crontab-weekly"; chmod +x "$tmp/rr-crons/crontab-weekly"
: > "$rr/arm.log"
out=$(PIPELINE_CRONTAB="$tmp/rr-crons/crontab-weekly" PIPELINE_BAT_DIR="$rrp" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-none" report_cadence_stale apply 2>&1)
check "pipeline harvest armed on a weekday falls back to the nudge" "pipeline-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: weekly harvest is not re-armed as daily"; else echo "FAIL: weekly harvest re-armed"; cat "$rr/arm.log"; fail=1; fi
mkdir -p "$tmp/rr-steer" "$tmp/rr-cronstub"
# shellcheck disable=SC2016  # the fixture runner's own $log stays literal
printf '#!/usr/bin/env bash\n# himmel-cadence-runner-format: %s\nlog=x\nexport STEERING_CULL_BACKEND=claude-cli\nbash /r/steering-cull-cadence.sh run --repo /r --proposal-dir /p/dir --chief chief-a >> "$log" 2>&1\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" > "$tmp/rr-steer/steering-cull-cadence.sh"
printf '#!/bin/sh\necho "30 6 * * 3 \\"/x/steering-cull-cadence.sh\\" # HIMMEL-SteeringCull"\n' > "$tmp/rr-cronstub/crontab"; chmod +x "$tmp/rr-cronstub/crontab"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull re-armed with its proposal dir, schedule, chief and backend" \
  "cleanup/steering-cull-cadence arm --force --proposal-dir /p/dir --day 3 --time 06:30 --chief chief-a --backend claude-cli" "$(cat "$rr/arm.log")"
# shellcheck disable=SC2016  # the fixture runner's own $log stays literal
printf '#!/usr/bin/env bash\n# himmel-cadence-runner-format: %s\nlog=x\nexport STEERING_CULL_BACKEND=claude-cli\nbash /r/steering-cull-cadence.sh run --repo /r --proposal-dir /p/my\\ dir --chief chief-a >> "$log" 2>&1\n' "$((CADENCE_RUNNER_FORMAT_VERSION - 1))" > "$tmp/rr-steer/steering-cull-cadence.sh"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull proposal dir with a space stays one argument" "steering-cull-cadence arm --force --proposal-dir /p/my dir --day 3 --time 06:30 --chief chief-a --backend claude-cli \[12\]" "$(cat "$rr/arm.log")"
printf '#!/bin/sh\necho "09 08 * * 3 \\"/x/steering-cull-cadence.sh\\" # HIMMEL-SteeringCull"\n' > "$tmp/rr-cronstub/crontab"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull zero-padded 08:09 is not read as octal" "steering-cull-cadence arm --force --proposal-dir /p/my dir --day 3 --time 08:09" "$(cat "$rr/arm.log")"
rm -f "$tmp/rr-steer/steering-cull-cadence.sh"; printf '#!/usr/bin/env bash\n# himmel-cadence-runner-format: 1\nunreadable\n' > "$tmp/rr-steer/steering-cull-cadence.sh"
: > "$rr/arm.log"
out=$(PIPELINE_BAT_DIR="$tmp/rr-none" HIMMEL_REARM_ROOT="$rr" GRAPHMAP_BAT_DIR="$tmp/rr-none" QMD_CADENCE_BAT_DIR="$tmp/rr-none" \
  UPSTREAMWATCH_BAT_DIR="$tmp/rr-none" GRAPH_CHOICES_BAT_DIR="$tmp/rr-none" STEERING_CULL_RUNNER_DIR="$tmp/rr-steer" \
  STEERING_CULL_CRONTAB="$tmp/rr-cronstub/crontab" report_cadence_stale apply 2>&1)
check "steering-cull with an unreadable runner falls back to the nudge" "steering-cull-cadence runners are STALE" "$out"
if [ ! -s "$rr/arm.log" ]; then echo "ok: unreadable steering-cull runner is not armed blind"; else echo "FAIL: steering-cull armed without its proposal dir"; fail=1; fi

# a PM-managed install (.hermes/bin/hermes) owns its dependency
# generations — apply must NOT pip-install into its interpreter. A legacy venv
# install keeps the editable refresh. Both cases pull nothing (heads equal), so
# they add no gateway restart to the suite-stub count asserted above.
bareP="$tmp/bareP/NousResearch/hermes-agent.git"
mkdir -p "$bareP"; git init -q --bare "$bareP"
seedP="$tmp/seedP"
git clone -q "$bareP" "$seedP"
git -C "$seedP" config user.email "test@test.test"; git -C "$seedP" config user.name "Test"
printf 'v1\n' > "$seedP/f.txt"; git -C "$seedP" add f.txt; git -C "$seedP" commit --quiet -m v1
git -C "$seedP" push --quiet origin HEAD:release
for layoutP in pm legacy; do
  homeP="$tmp/layout-$layoutP"; srcP="$homeP/hermes-agent"
  git init -q "$srcP"
  git -C "$srcP" remote add upstream "$bareP"
  git -C "$srcP" fetch -q upstream refs/heads/release
  git -C "$srcP" checkout -q -b local-work --track upstream/release
  git -C "$srcP" remote add origin "$tmp/no-such-origin/NousResearch/hermes-agent"
  pipP="$homeP/pip-calls.log"
  mkdir -p "$srcP/venv/bin"
  printf '#!/bin/sh\necho "$*" >> "%s"\nexit 0\n' "$pipP" > "$srcP/venv/bin/python"
  chmod +x "$srcP/venv/bin/python"
  if [ "$layoutP" = pm ]; then
    mkdir -p "$srcP/.hermes/bin"
    printf '#!/bin/sh\nexit 1\n' > "$srcP/.hermes/bin/hermes"; chmod +x "$srcP/.hermes/bin/hermes"
  fi
  rc=0
  out=$(HERMES_HOME="$homeP" update_hermes apply 2>&1) || rc=$?
  if [ "$rc" -eq 0 ]; then echo "ok: $layoutP layout apply -> exit 0"; else echo "FAIL: $layoutP layout apply -> exit $rc"; printf '%s\n' "$out"; fail=1; fi
  if [ "$layoutP" = pm ]; then
    check "PM-managed layout: noted, dependencies left to hermes" "PM-managed" "$out"
    if [ ! -s "$pipP" ]; then echo "ok: PM-managed layout ran no pip"; else echo "FAIL: PM-managed layout ran pip: $(cat "$pipP")"; fail=1; fi
  else
    check "legacy venv layout: editable refresh kept" "refreshing editable install" "$out"
    if grep -q 'install -e' "$pipP" 2>/dev/null; then echo "ok: legacy layout ran pip install -e"; else echo "FAIL: legacy layout did not run pip install -e"; fail=1; fi
  fi
done

if [ "$fail" -eq 0 ]; then
  echo "PASS: himmel-update hermes smoke test"
else
  echo "FAILED"; exit 1
fi
