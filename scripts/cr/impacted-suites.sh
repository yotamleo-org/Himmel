#!/usr/bin/env bash
# shellcheck shell=bash extended-analysis=false
# scripts/cr/impacted-suites.sh — which test suites exercise the files a PR
# changed.
#
# WHY. PR #2261 changed scripts/machine-setup/uninstall-plugins.sh and merged
# with scripts/test-uninstall.sh — a suite one directory UP that drives it end
# to end — never run: its implementor swept the owning directory, its certifier
# ran /pr-check, and nothing in the ship tail computed "which suites reference
# what this PR changed". Private main went red and it surfaced only on public
# CI. "Owning suites" was prose resolved by directory proximity; this is the
# structural replacement.
#
# Usage:
#   impacted-suites.sh [<base>..<head>] [--shell]
#       With no range, use $(git merge-base origin/main HEAD)..HEAD
#       — origin/HEAD's target when set — and print that range to stderr.
#       Print the union, one repo-relative path per line, sorted. For every
#       file changed between merge-base(<base>,<head>) and <head> (deletions
#       included, renames counted as delete+add), list each suite at <head>
#       whose text references the file's basename — or, for a slash command or
#       skill, `/<name>`. A changed *.sh whose stem holds a `-` or `_` is also
#       matched by its bare stem (`guard_rc block-foo`, no .sh).
#       A nested extensionless name under 6 characters (`bus`, `diff`) is
#       matched by `/<name>` and by an explicit source line; a script that assigns
#       it to a variable counts only when the same script sources that variable,
#       and an import of another module of that name never counts.
#       A changed suite lists itself. --shell keeps only
#       test-*.sh (what run-shell-tests.sh can run); the *.test.mjs / .js / .ts
#       suites are listed without it and are run by their own runner — see
#       --runner below for which one.
#       The union is widened over shell SOURCE and repo IMPORT CLOSURES: a
#       suite reaching a changed file through sourced helpers or JS/Python
#       module imports (any depth) is listed too. A file that sets the
#       fence-lifting HIMMEL_UNINSTALL_REAL_HOME variable also lists the
#       path-scanning callers suite that never names it.
#       A suite listed in scripts/ci/tree-invariant-suites.txt (the rows at
#       <head> plus those beside this script) is listed too when any changed
#       path matches its row's regex.
#   impacted-suites.sh --paths-file <path> <base>..<head> [--shell]
#       Query each newline-delimited path against the same head snapshot. Print
#       TSV path/suite rows, or path plus an empty field when none are selected.
#       An absent path is an add probe; an existing path is a content modify.
#       Uses the same selection function as a normal diff, with per-head setup
#       shared across queries. Refuses verdict/runner modes and symlink inputs.
#   impacted-suites.sh --selector-miss <base>..<head> --red-file <path>
#       Selector-miss evidence. <path> lists suites (one per line)
#       that went red on a main-push full sweep. For each red suite the PR's
#       selection did NOT list, print `selector-miss: <suite> <changed-file>`
#       per changed file of the range, exit 1; exit 0 and print nothing when
#       every red suite was selected. Meant to be called by the post-merge
#       full-sweep job with the merged
#       PR's range, and its rows kept as the miss ledger.
#   impacted-suites.sh --check <base>..<head> [--from-file <path>] [--tests-github]
#       The verdict gate. Reads one line per impacted suite from stdin, or
#       from --from-file <path> when given: replaces the
#       cut inline heredoc/`<` redirect shapes — write the lines with a real
#       editing tool, then run ONE simple literal command naming the path):
#           SUITE <path> = PASS
#           SUITE <path> = SKIP <reason>          (reason required)
#           SUITE <path> = BLOCKED <denial>       (denial required)
#           SUITE <path> = CI                     (CI runs it)
#       `= CI` is accepted for a suite the range did not change (--tests-github: also for a changed or fast-local one, when main's trust and core lists name no changed file or a judge's signed yes for --branch is there; main's coverage and tiers decide), never with
#       HIMMEL_SUITES_LOCAL=1 set: a test-*.sh that
#       scripts/handover/suite-coverage.sh says runs in PR CI, or a JS/TS suite
#       --runner maps, that is not on the CI-skips list and, for a vitest suite,
#       whose node_suites gate the diff's pr-plan.sh turns on; else
#       `CI NOT ACCEPTED <path> (<reason>)` on stderr, the suite counts as
#       unverdicted, and the exit is 1.
#       Exit 0 when every impacted suite has a PASS, SKIP or accepted CI; exit 1,
#       naming each on stderr, when any is missing; exit 3 when every suite has a
#       verdict but one is BLOCKED — accounted for, yet the suite did not run,
#       so the /pr-check row is NOT clean until the chief/operator rules.
#       With --record --branch <b> --head <40-hex>, it first appends one
#       `impacted` row (counts, SKIP count, that exit code) to the git-common
#       CR ledger; the exit code is unchanged, and a failed append exits 4.
#       The range must end at --head and start from its merge-base with the
#       remote default branch, else exit 2 and no row. Without --shell the
#       record also keeps the sorted list as
#       <git-common-dir>/impacted-lists/<blob id>.txt (git hash-object
#       --no-filters; directory mode 700, never written through a symlink or a
#       non-directory), after pruning there only depth-1 regular files named
#       <40 or 64 hex>.txt older than 14 whole days or .tmp-* older than 1, and
#       the row gains suites_blob, mb and lister (--lister-id, read before the
#       listing and again at the append). A list file it cannot write, or a
#       lister id that fails or changes between the two reads, leaves the row
#       without those fields and prints one stderr line; the exit is unchanged.
#   impacted-suites.sh --lister-id
#       Print one blob id over the blob ids of this script,
#       ../lib/review-default-base.sh (hashed as a guard file: the record path
#       sources it) and ../ci/tree-invariant-suites.txt, all beside this script,
#       plus the LC_CTYPE and LC_COLLATE values `locale` prints. Ready-check item
#       19 compares it with a row's lister: a drifted copy moves the id only
#       when a hashed file differs. Read-only; it takes no range and no other flag.
#       The plain listing, --check and --plan leave out a suite whose only match
#       is on a whole-line comment (first non-blank `#` in a shell suite, `//` in
#       a JS/TS one; never a line inside a string, a here-document or a template
#       literal); --check and --plan also print
#       `impacted-suites: dropped-comment-only=<n>` on stderr. --shell (the
#       listing CI selects from), --selector-miss and --paths-file keep it. A suite
#       names a file it drives on a `# selector: names <basename>...` line, which
#       always matches, as does a `# shellcheck source=` directive.
#   impacted-suites.sh --direct-match <commit> --candidates <file> --targets <file>
#       Print `candidate<TAB>target` for each candidate path (one per line in the
#       file) whose content at <commit> names a target path under the selector's
#       direct rule (basename, bare stem, source or `.` line, shellcheck source=).
#       No closure and no widening; a candidate never pairs with itself.
#       --strict narrows it to explicit references: a code target by a `/<name>`
#       path, a source or `.` line or a `# shellcheck source=` directive; a data or
#       doc target only by `<parent>/<name>`; a match after a `#` on its line is ignored.
#   impacted-suites.sh --plan <base>..<head>
#       Which impacted suites run on this machine and which are left to CI.
#       One line per suite: `LOCAL <path> (<reason>)`, `LOCAL-FAST <path>` or
#       `CI <path>`, then `impacted-suites: plan N impacted, L local, C to CI,
#       F fast-local`. C includes ordinary CI-eligible suites routed LOCAL-FAST;
#       F can exceed their count when selection is full. LOCAL means the
#       suite the PR changed (run it, with its failing-first proof), or a suite
#       CI does not run (the reason is suite-coverage.sh's own words for a
#       test-*.sh, and the --check reason for a JS/TS suite); every other
#       impacted suite is CI. HIMMEL_SUITES_LOCAL=1 plans every suite
#       LOCAL. LOCAL-FAST is a hermetic CI-selected shell suite of 15s or less
#       named test-<edited stem>.sh or listed in FAST_LOCAL_ALWAYS (full selection: plus FAST_LOCAL_FLOOR); the rest stay CI. Max 2 runners. Read-only; exit 0, or 2 on an unresolvable range; it cannot be
#       combined with --check or any other mode.
#   impacted-suites.sh --fast-local <base>..<head>
#       Run the fast-local class at the clean named head, record the runner's
#       outcomes in <git-common-dir>/fast-local/<head>.tsv and print the summary.
#       Exit 0 with no confirmed red, 1 for a red or canary integrity failure,
#       2 on refusal or invalid setup, 130 on interruption. CI remains required.
#   impacted-suites.sh --fast-local-gate <base>..<head> --gate-source <anchor|archive-fallback>
#       Read-only pre-push record verdict; stdout starts with phase then verdict.
#       Exit 0 ok, 1 fail/missing/stale/invalid, 2 error.
#   impacted-suites.sh --runner <path>
#       Print the ONE command CI uses to run a JS/TS suite path,
#       e.g. `node --test scripts/hooks/foo.test.mjs` or
#       `cd scripts/jira && node_modules/.bin/vitest run src/foo.test.ts`. The map is read
#       off .github/workflows/ci.yml, never guessed — a path CI does not run
#       (or a runner directory this script does not yet know) refuses non-zero
#       naming the path, rather than defaulting to `bun test` (a
#       node:test suite can pass under node --test and fail under bun test on
#       an unrelated bun fs quirk — a false red no code change caused).
#   impacted-suites.sh --runner-check
#       Drift check over ci.yml's run: lines, naming the offending line, exit
#       1 on any of: (a) unmapped — a JS/TS test invocation (node --test, bun
#       test, npm test, a direct npx/bunx vitest or vitest run, or
#       check-hook-lib-suites.sh) that no known marker recognises; (b) drifted
#       — a recognised marker's line now invokes a DIFFERENT runner family
#       than --runner emits for it (e.g. a mapped suite's `node --test`
#       switched to `bun test`); (c) ambiguous — a single line names more than
#       one runner family (cannot attribute one runner to it), reported
#       distinctly and failed closed rather than guessed. Exit 0 when every
#       matched line is mapped, in-kind, and unambiguous.
#   impacted-suites.sh --run <path>
#       Run ONE impacted suite (a test-*.sh, or a JS/TS suite via --runner),
#       first installing its owning package's deps when the nearest
#       package.json ancestor has no node_modules (a fresh
#       worktree is created with --no-install, so every package but the jira
#       CLI starts with no node_modules — a worker running a suite raw sees a
#       false SKIP/FAIL it mislabels "pre-existing"). The install is frozen
#       and offline-first (npm ci / bun install --frozen-lockfile) from
#       whichever lockfile the package dir commits. A suite with no
#       package.json ancestor, or whose node_modules already exists, runs
#       unchanged. Exit 2, naming the package dir and the install command,
#       on a missing lockfile or a failed install — never a SKIP, never a
#       bare FAIL — before the suite itself ever runs.
#
# Exit codes: 0 ok / clean; 1 EITHER --check found a missing verdict OR
# --runner-check found an unmapped/drifted/ambiguous invocation — these are
# two distinct checks that never run in the same invocation, so the meaning
# of exit 1 is fixed by which flag was passed; 2 usage, an unresolvable
# range, a failed search, --runner found no mapping, --run's dep install
# failed, or --lister-id found a lister input missing or no locale value;
# 3 --check found a BLOCKED suite; 4 --record could not append its row (a list
# file it could not write is not exit 4: the row is appended without it).
# A range that cannot be resolved
# (or searched) is an ERROR, never an empty list: an empty impacted set reads
# as "nothing to run". --run otherwise exits with the suite's own exit code.
#
#
# Platform guard: POSIX bash 3.2+ (no mapfile / associative arrays); git + grep.
set -uo pipefail
case "${BASH_SOURCE[0]}" in */*) _ah_d="${BASH_SOURCE[0]%/*}" ;; *) _ah_d=. ;; esac
. "$_ah_d/anchor-handoff.sh" || exit 2
if type -P jq >/dev/null 2>&1; then jq() { HOME=/dev/null command jq "$@"; }; fi
export GIT_NO_REPLACE_OBJECTS=1
FAST_LOCAL_MAX_SECS=15
FAST_LOCAL_FLOOR="
scripts/ci/test-check-claude-md-budget.sh
scripts/ci/test-ci-pr-fail-fast.sh
scripts/codex/test-codex-hook-parity.sh
scripts/cr/test-cr-guarded-closure.sh
scripts/hooks/test-plugin-hook-bash-wiring.sh
scripts/hooks/test-wired-hooks-integrity-resolution.sh
scripts/lint/test-check-mcp-sdk-v1.sh
scripts/parity/test-guard-conformance.sh
scripts/parity/test-ws5-invariants.sh
"
FAST_LOCAL_ALWAYS="
scripts/ci/test-check-manifest-coverage.sh
scripts/ci/test-ci-main-cron.sh
scripts/docs/test-workflow-page-drift.sh
scripts/evidence/test-mutate-targets.sh
scripts/models/test-prompt-targets.sh
"
FAST_LOCAL_PHASE=enforce
FL_LOCK_WAIT=1800
FL_SUITE_CAP=60
FL_INFLIGHT=120
FL_INNER_WAIT=120
FL_SLACK=60
FL_P1_BUDGET=600
FL_P2_BUDGET=180
FL_P3_BUDGET=180
FL_KILL_GRACE=30
FL_SETUP=600
FL_DEADLINE=2880
case "${SUITE_LOCK_WAIT:-}" in
    ''|*[!0-9]*) ;;
    *)
        _fl_lw_zeros="${SUITE_LOCK_WAIT%%[!0]*}"
        _fl_lw_canon="${SUITE_LOCK_WAIT#"$_fl_lw_zeros"}"
        if [ -n "$_fl_lw_canon" ] && [ "${#_fl_lw_canon}" -le 8 ]; then
            _fl_lw=$((10#$_fl_lw_canon))
            if [ "$_fl_lw" -gt 0 ] && [ "$_fl_lw" -le 31536000 ]; then
                FL_LOCK_WAIT="$_fl_lw"
                FL_INNER_WAIT=$((_fl_lw < 600 ? _fl_lw : 600))
            fi
        fi
        unset _fl_lw _fl_lw_canon _fl_lw_zeros
        ;;
esac
if [ "$FL_LOCK_WAIT" -gt 600 ]; then
    FL_DEADLINE=$((FL_DEADLINE + FL_LOCK_WAIT - 600))
fi
if [ "$FL_INNER_WAIT" -gt 120 ]; then
    FL_DEADLINE=$((FL_DEADLINE + 3 * (FL_INNER_WAIT - 120)))
fi
fl_invocation_start=$SECONDS
is_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || exit 2

io_fail() {
    echo "impacted-suites: ${1} failed — cannot trust the impacted list" >&2
    exit 2
}

usage() {
    sed -n '2,/^set -uo/p' "$0" | sed '/^# shellcheck /d' | sed -n 's/^# \{0,1\}//p' >&2
}

lister_files() {
    printf '%s\n' impacted-suites.sh ../lib/review-default-base.sh ../ci/tree-invariant-suites.txt
}
lister_id() {
    local rel f id ids="" loc ctype collate
    for rel in $(lister_files); do
        f="$is_dir/$rel"
        if [ ! -f "$f" ] || [ ! -r "$f" ] || ! id=$(git hash-object --no-filters -- "$f") || [ -z "$id" ]; then
            echo "impacted-suites.sh: lister input missing or unreadable: $f" >&2; return 2
        fi
        ids="$ids$id"$'\n'
    done
    if ! loc=$(locale 2>/dev/null); then  # swallow-ok: rc checked, a failed locale returns 2
        echo "impacted-suites.sh: locale failed, so no lister id" >&2; return 2
    fi
    ctype=$(printf '%s\n' "$loc" | sed -n 's/^LC_CTYPE=//p' | tr -d '"')
    collate=$(printf '%s\n' "$loc" | sed -n 's/^LC_COLLATE=//p' | tr -d '"')
    if [ -z "$ctype" ] || [ -z "$collate" ]; then
        echo "impacted-suites.sh: locale printed no LC_CTYPE or LC_COLLATE value, so no lister id" >&2; return 2
    fi
    printf '%sctype=%s\ncollate=%s\n' "$ids" "$ctype" "$collate" | git hash-object --no-filters --stdin || return 2
}

fl_telemetry() {
    local caller="$1" verdict="$2" source="$3" mismatch="$4" invalid_reason="$5" path state host fails=0 base_differs=0 deferred=0
    path="${HIMMEL_FAST_LOCAL_TELEMETRY:-}"
    if [ -z "$path" ]; then
        [ "${HIMMEL_TEST_FIXTURE:-0}" != 1 ] || return 0
        state="${fl_state_dir:-$HOME/.himmel/state}"
        path="$state/fast-local-gate.jsonl"
    fi
    if [ "${fl_read:-}" = ok ]; then
        IFS=$'\t' read -r fails base_differs deferred < <(awk -F '\t' '
            $2=="fail" {f++; if($3 ~ /^base-differs/) b++}
            $2 ~ /^(skip|timeout|flaky|pre-existing-base-fail)$/ || ($2=="unrun" && $3 ~ /^(budget-exhausted|deadline|lock-wait-expired)$/) {d++}
            END {printf "%d\t%d\t%d\n", f,b,d}' "$work/fl.cached")
    fi
    [ ! -L "$path" ] || return 0
    mkdir -p "$(dirname "$path")" || return 0
    host=$(hostname) || host=unknown
    jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg host "${host:-unknown}" --arg caller "$caller" --arg phase "$FAST_LOCAL_PHASE" \
        --arg gate_source "$source" --argjson lister_mismatch "$mismatch" --arg head "${head_sha:-}" --arg verdict "$verdict" \
        --argjson fails "$fails" --argjson base_differs "$base_differs" --argjson deferred "$deferred" --arg invalid_reason "$invalid_reason" \
        '{v:1,ts:$ts,host:$host,source:"impacted-suites",kind:"fast-local-gate",caller:$caller,phase:$phase,gate_source:$gate_source,lister_mismatch:$lister_mismatch,head:$head,verdict:$verdict,fails:$fails,base_differs:$base_differs,deferred:$deferred,invalid_reason:$invalid_reason}' >> "$path" || return 0
}

fl_gate_error() {
    fl_gate_emitted=1
    printf 'verdict error %s\n' "$1"
    fl_telemetry prepush error "${fl_gate_source:-none}" "${fl_gate_mismatch:-0}" "$1"
    exit 2
}

fl_gate_exit() {
    if [ "${fl_gate_emitted:-0}" = 0 ]; then
        printf 'verdict error internal\n'
        fl_telemetry prepush error "${fl_gate_source:-none}" "${fl_gate_mismatch:-0}" internal
    fi
    [ -z "${work:-}" ] || rm -rf -- "$work"
}

runner_for() {
    local path="$1" rel
    case "$path" in
        scripts/hooks/*.test.mjs|scripts/lib/*.test.mjs|scripts/lanes/tests/*.test.mjs|scripts/trust/tests/*.test.mjs|scripts/where-are-we/tests/*.test.mjs|scripts/lessons/tests/*.test.mjs|scripts/op-env-parity.test.mjs|scripts/observability/*.test.mjs|scripts/himmelctl/test/*.test.js)
            printf 'node --test %q\n' "$path" ;;
        scripts/observability/*.test.ts)
            printf 'bun test %q --dots\n' "$path" ;;
        scripts/jira/*.test.ts|scripts/jira/*.test.mjs)
            rel="${path#scripts/jira/}"
            printf 'cd scripts/jira && node_modules/.bin/vitest run %q\n' "$rel" ;;
        plugins/himmel-gh/tests/*.test.mjs)
            rel="${path#plugins/himmel-gh/}"
            printf 'cd plugins/himmel-gh && node_modules/.bin/vitest run %q\n' "$rel" ;;
        plugins/himmel-jira/tests/*.test.mjs)
            rel="${path#plugins/himmel-jira/}"
            printf 'cd plugins/himmel-jira && node_modules/.bin/vitest run %q\n' "$rel" ;;
        scripts/bitbucket/*.test.ts)
            rel="${path#scripts/bitbucket/}"
            printf 'cd scripts/bitbucket && node_modules/.bin/vitest run %q\n' "$rel" ;;
        scripts/himmel-run/*.test.ts)
            rel="${path#scripts/himmel-run/}"
            printf 'cd scripts/himmel-run && node_modules/.bin/vitest run %q\n' "$rel" ;;
        scripts/luna-vitals/*.test.mjs|scripts/luna-vitals/*.test.js|scripts/luna-vitals/*.test.ts)
            rel="${path#scripts/luna-vitals/}"
            printf 'cd scripts/luna-vitals && bun test %q\n' "$rel" ;;
        scripts/telegram/*.test.mjs|scripts/telegram/*.test.js|scripts/telegram/*.test.ts)
            printf 'bun test %q --dots\n' "$path" ;;
        scripts/config-ui/tests/*.test.mjs|scripts/config-ui/tests/*.test.js|scripts/config-ui/tests/*.test.ts)
            printf 'bun test %q --dots\n' "$path" ;;
        marketplace/plugins/luna-correlate/*.test.mjs|marketplace/plugins/luna-correlate/*.test.js|marketplace/plugins/luna-correlate/*.test.ts)
            rel="${path#marketplace/plugins/luna-correlate/}"
            printf 'cd marketplace/plugins/luna-correlate && bun test %q\n' "$rel" ;;
        marketplace/plugins/telegram-himmel/*.test.mjs|marketplace/plugins/telegram-himmel/*.test.js|marketplace/plugins/telegram-himmel/*.test.ts)
            rel="${path#marketplace/plugins/telegram-himmel/}"
            printf 'cd marketplace/plugins/telegram-himmel && bun test %q\n' "$rel" ;;
        scripts/handover/chief-kit/readiness-tools.test.mjs)
            printf 'bash scripts/handover/chief-kit/readiness-adapter-suite.sh\n' ;;
        marketplace/plugins/luna-mcp/tests/*.test.ts)
            rel="${path#marketplace/plugins/luna-mcp/tests/}"
            printf 'cd marketplace/plugins/luna-mcp && npm run build && node --test %q\n' "dist/tests/${rel%.ts}.js" ;;
        scripts/api-lane/*/*|scripts/cr/*/*|scripts/install/*/*|scripts/qa/*/*|scripts/state/tests/*/*|scripts/handover/chief-kit/*/*|marketplace/plugins/claude-hud/tests/*/*|marketplace/plugins/pstack/skills/statechart/scripts/test/*/*)
            echo "impacted-suites.sh: --runner: no CI job runs a test below a sub-folder: '${path}' — refusing to guess" >&2
            return 2 ;;
        scripts/api-lane/*.test.mjs|scripts/cr/*.test.mjs|scripts/install/*.test.mjs|scripts/qa/*.test.mjs|scripts/state/tests/*.test.mjs)
            printf 'node --test %q\n' "$path" ;;
        scripts/handover/chief-kit/*.test.ts)
            printf 'bun test ./%q --dots\n' "$path" ;;
        marketplace/plugins/claude-hud/tests/*.test.js)
            rel="${path#marketplace/plugins/claude-hud/}"
            printf 'cd marketplace/plugins/claude-hud && node --import ./tests/clean-env.js --test %q\n' "$rel" ;;
        marketplace/plugins/pstack/skills/statechart/scripts/test/*.test.ts)
            rel="${path#marketplace/plugins/pstack/skills/statechart/scripts/}"
            printf 'cd marketplace/plugins/pstack/skills/statechart/scripts && node --test --disable-warning=ExperimentalWarning %q\n' "$rel" ;;
        *)
            echo "impacted-suites.sh: --runner has no CI-runner mapping for '${path}' — refusing to guess" >&2
            return 2 ;;
    esac
}

runner_known_markers() {
    cat <<'EOF'
lanes-node-suites|node-test|scripts/lanes/tests/**/*.test.mjs
trust-suites|node-test|scripts/trust/tests/*.test.mjs
hook-lib-suites|hook-lib|check-hook-lib-suites.sh
matrix-npm-test|npm-test|npm test
luna-vitals|bun-test|scripts/luna-vitals && bun install
telegram-suites|bun-test|scripts/telegram --dots
config-ui-suites|bun-test|scripts/config-ui --dots
luna-correlate|bun-test|marketplace/plugins/luna-correlate && bun install
telegram-himmel|bun-test|marketplace/plugins/telegram-himmel && bun install
where-are-we|node-test|scripts/where-are-we/tests/*.test.mjs
lessons|node-test|scripts/lessons/tests/*.test.mjs
op-env-observability-mjs|node-test|"scripts/observability/*.test.mjs"
himmelctl|node-test|scripts/himmelctl/test/*.test.js
observability|bun-test|scripts/observability --path-ignore-patterns=
luna-mcp|node-test|node-luna-mcp.jsonl
readiness-adapter|node-test|node-readiness-adapter.jsonl
other-api|node-test|node-other-api.jsonl
other-bun|bun-test|bun-other.xml
other-judge|node-test|node-other-judge.jsonl
other-claude-hud|node-test|node-other-hud.jsonl
other-statechart|node-test|node-other-statechart.jsonl
EOF
}

line_kind() {
    local line="$1" n=0 kind=""
    case "$line" in *"node --test"*) n=$((n + 1)); kind=node-test ;; esac
    case "$line" in *"bun test"*|*"run-bun-tests.sh"*) n=$((n + 1)); kind=bun-test ;; esac
    case "$line" in *"npm test"*) n=$((n + 1)); kind=npm-test ;; esac
    case "$line" in *"npx vitest"*|*"bunx vitest"*|*"vitest run"*) n=$((n + 1)); kind=vitest ;; esac
    case "$line" in *"check-hook-lib-suites.sh"*) n=$((n + 1)); kind=hook-lib ;; esac
    if [ "$n" -gt 1 ]; then
        echo ambiguous
    elif [ "$n" -eq 0 ]; then
        echo unknown
    else
        echo "$kind"
    fi
}

runner_check() {
    local ci="$PWD/.github/workflows/ci.yml" line kind label exp_kind locate matched drift missing=0
    [ -f "$ci" ] || io_fail "reading ci.yml for --runner-check"
    while IFS= read -r line; do
        kind=$(line_kind "$line")
        if [ "$kind" = ambiguous ]; then
            echo "impacted-suites: --runner-check: ambiguous JS/TS test invocation — more than one runner family on one line, refusing to guess: ${line}" >&2
            missing=1
            continue
        fi
        matched=0
        drift=""
        while IFS='|' read -r label exp_kind locate; do
            case "$line" in
                *"$locate"*)
                    matched=1
                    [ "$exp_kind" = "$kind" ] || drift="${label} expects ${exp_kind}, ci.yml now runs ${kind}"
                    ;;
            esac
        done < <(runner_known_markers)
        if [ "$matched" -eq 0 ]; then
            echo "impacted-suites: --runner-check: ci.yml runs a JS/TS test invocation --runner does not map: ${line}" >&2
            missing=1
        elif [ -n "$drift" ]; then
            echo "impacted-suites: --runner-check: runner drift — ${drift}: ${line}" >&2
            missing=1
        fi
    done < <(grep -vE '^[[:space:]]*#' "$ci" | grep -E 'run:.*(node --test|bun test|run-bun-tests\.sh|npm test|npx vitest|bunx vitest|vitest run|check-hook-lib-suites\.sh)')
    [ "$missing" -eq 0 ]
}

pkg_dir_for() {
    local dir parent
    dir=$(dirname -- "$1")
    while :; do
        if [ -f "$dir/package.json" ]; then
            printf '%s\n' "$dir"
            return 0
        fi
        [ "$dir" = "." ] && return 1
        parent=$(dirname -- "$dir")
        [ "$parent" = "$dir" ] && return 1
        dir="$parent"
    done
}

install_cmd_for() {
    local dir="$1"
    if [ -f "$dir/package-lock.json" ]; then
        printf 'npm ci --no-audit --no-fund --ignore-scripts\n'
        return 0
    fi
    if [ -f "$dir/bun.lock" ] || [ -f "$dir/bun.lockb" ]; then
        printf 'bun install --frozen-lockfile --ignore-scripts\n'
        return 0
    fi
    echo "impacted-suites: no lockfile (package-lock.json or bun.lock) in '${dir}' — refusing to guess an install" >&2
    return 2
}

ensure_deps() {
    local suite="$1" dir cmd rc
    dir=$(pkg_dir_for "$suite") || return 0
    [ -d "$dir/node_modules" ] && return 0
    cmd=$(install_cmd_for "$dir") || { echo "impacted-suites: FAIL_INSTALL ${suite} — no lockfile in ${dir}" >&"$run_err"; return 2; }
    echo "impacted-suites: installing deps for ${dir} (${cmd})" >&2
    rc=0
    (cd "$dir" && eval "$cmd") || rc=$?
    if [ "$rc" -ne 0 ]; then
        echo "impacted-suites: FAIL_INSTALL ${suite} — '${cmd}' failed in ${dir} (rc=${rc})" >&"$run_err"
        return 2
    fi
    echo "impacted-suites: installed deps for ${dir}" >&2
    return 0
}

run_suite() {
    local path="$1" cmd d
    unset GIT_NO_REPLACE_OBJECTS
    case "$path" in
        ./*) path="${path#./}" ;;
    esac
    ensure_deps "$path" || return 2
    case "$path" in
        *.test.mjs|*.test.js|*.test.ts)
            cmd=$(runner_for "$path") || return 2
            case "$cmd" in
                "cd "*" && node_modules/.bin/vitest "*)
                    d="${cmd#cd }"; d="${d%% && *}"
                    if [ ! -x "$d/node_modules/.bin/vitest" ]; then
                        echo "impacted-suites: $d/node_modules/.bin/vitest is missing after the dep install: install $d's dependencies; this never falls back to npx" >&2
                        return 2
                    fi ;;
            esac
            case "$cmd" in
                *"node --test "*) [[ -n "${HIMMEL_OFFBOX_NODE_REPORTER:-}" && " ${NODE_OPTIONS:-} " = *" --test-reporter=$HIMMEL_OFFBOX_NODE_REPORTER "* ]] || cmd="${cmd/node --test /bash \"\$is_dir/../lib/js-tests-end.sh\" -- node --test }" ;;
                *"bun test "*) cmd="${cmd/bun test /bash \"\$is_dir/../lib/js-tests-end.sh\" -- bun test }" ;;
            esac
            eval "$cmd"
            return $? ;;
        *.mjs|*.js)
            if grep -q -- "[\"']node:test[\"']" "$path"; then node --test -- "$path"; else node -- "$path"; fi
            return $? ;;
        *)
            bash "$path"
            return $? ;;
    esac
}

check=0
plan=0
shell_only=0
range=""
runner_path=""
runner_check_mode=0
run_path=""
run_uncut=0
run_err=2
from_file=""
ci_rest_into=""
selector_miss=0
red_file=""
paths_file=""
record=0
rec_branch=""
rec_head=""
lister_mode=0
dm_commit="" dm_cand="" dm_targets="" dm_strict=0
fast_local_mode=0
fast_local_gate_mode=0
tests_github=0
fl_gate_source=""
fl_gate_mismatch=0
fl_gate_emitted=0
fl_state_dir=""
fl_lock_dir=""
fl_from_run="" fl_into=""
n_args=$#
if [ "${1:-}" = --fast-local-gate ]; then
    fast_local_gate_mode=1
    printf 'phase %s\n' "$FAST_LOCAL_PHASE"
    trap fl_gate_exit EXIT
fi
while [ "$#" -gt 0 ]; do
    case "$1" in
        --lister-id) lister_mode=1; shift ;;
        --check) check=1; shift ;;
        --plan) plan=1; shift ;;
        --fast-local) fast_local_mode=1; shift ;;
        --fast-local-gate)
            [ "$fast_local_gate_mode" -eq 1 ] || { echo "impacted-suites.sh: --fast-local-gate must be the first argument" >&2; exit 2; }
            shift ;;
        --gate-source)
            [ "$fast_local_gate_mode" -eq 1 ] && [ "$#" -ge 2 ] || exit 2
            case "$2" in anchor|archive-fallback) fl_gate_source="$2" ;; *) fl_gate_error usage ;; esac
            shift 2 ;;
        --state-dir)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --state-dir requires a path" >&2; exit 2; }
            fl_state_dir="$2"; shift 2 ;;
        --lock-dir)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --lock-dir requires a path" >&2; exit 2; }
            fl_lock_dir="$2"; shift 2 ;;
        --from-run)
            case "${2:-}" in /*) ;; *) echo "impacted-suites.sh: --from-run requires an absolute path" >&2; exit 2 ;; esac
            fl_from_run="$2"; shift 2 ;;
        --into)
            case "${2:-}" in /*) ;; *) echo "impacted-suites.sh: --into requires an absolute path" >&2; exit 2 ;; esac
            fl_into="$2"; shift 2 ;;
        --direct-match)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --direct-match requires a commit" >&2; exit 2; }
            dm_commit="$2"; shift 2 ;;
        --candidates)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --candidates requires a file" >&2; exit 2; }
            dm_cand="$2"; shift 2 ;;
        --targets)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --targets requires a file" >&2; exit 2; }
            dm_targets="$2"; shift 2 ;;
        --strict) dm_strict=1; shift ;;
        --record) record=1; shift ;;
        --tests-github) tests_github=1; shift ;;
        --branch)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --branch requires a name" >&2; exit 2; }
            rec_branch="$2"; shift 2 ;;
        --head)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --head requires a SHA" >&2; exit 2; }
            rec_head="$2"; shift 2 ;;
        --ci-rest-into)
            case "${2:-}" in /*) ;; *) echo "impacted-suites.sh: --ci-rest-into requires an absolute path" >&2; exit 2 ;; esac
            ci_rest_into="$2"; shift 2 ;;
        --shell) shell_only=1; shift ;;
        --from-file)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --from-file requires a path" >&2; exit 2; }
            from_file="$2"; shift 2 ;;
        --runner)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --runner requires a path" >&2; exit 2; }
            runner_path="$2"; shift 2 ;;
        --runner-check) runner_check_mode=1; shift ;;
        --selector-miss) selector_miss=1; shift ;;
        --pkg-dir)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --pkg-dir requires a path" >&2; exit 2; }
            pkg_dir_for "$2"; exit $? ;;
        --paths-file)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --paths-file requires a path" >&2; exit 2; }
            paths_file="$2"; shift 2 ;;
        --red-file)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --red-file requires a path" >&2; exit 2; }
            red_file="$2"; shift 2 ;;
        --run)
            [ "$#" -ge 2 ] || { echo "impacted-suites.sh: --run requires a path" >&2; exit 2; }
            run_path="$2"; shift 2 ;;
        --uncut) run_uncut=1; shift ;;
        -h|--help) usage; exit 0 ;;
        -*) echo "impacted-suites.sh: unknown flag: $1" >&2; exit 2 ;;
        *)
            if [ -n "$range" ]; then
                echo "impacted-suites.sh: unexpected argument: $1" >&2; exit 2
            fi
            range="$1"; shift ;;
    esac
done

if [ "$fast_local_gate_mode" -eq 1 ]; then
    if [ -z "$range" ] || [ -z "$fl_gate_source" ] || [ "$check$plan$record$selector_miss$lister_mode$runner_check_mode$shell_only$fast_local_mode" != 00000000 ] ||
       [ -n "$paths_file$runner_path$run_path$red_file$from_file$rec_branch$rec_head$fl_lock_dir" ]; then
        fl_gate_error usage
    fi
elif [ "$fast_local_mode" -eq 1 ]; then
    if [ -z "$range" ] || [ "$check$plan$record$selector_miss$lister_mode$runner_check_mode$shell_only" != 0000000 ] ||
       [ -n "$paths_file$runner_path$run_path$red_file$from_file$rec_branch$rec_head" ]; then
        echo "impacted-suites.sh: --fast-local <base>..<head> is its own mode" >&2; exit 2
    fi
    if [ -n "${HIMMEL_CANARY_HOME:-}" ] && { [ -z "$fl_state_dir" ] || [ -z "$fl_lock_dir" ]; }; then
        echo "FAST-LOCAL UNAVAILABLE (already inside home canary)" >&2; exit 2
    fi
    if [ -n "$fl_lock_dir" ] && [ "${HIMMEL_TEST_FIXTURE:-0}" != 1 ]; then
        echo "FAST-LOCAL UNAVAILABLE (lock override is fixture-only)" >&2; exit 2
    fi
elif [ -n "$fl_state_dir$fl_lock_dir" ]; then
    echo "impacted-suites.sh: state and lock paths require --fast-local" >&2; exit 2
fi

if { [ -n "$fl_from_run" ] && [ "$fast_local_mode" -eq 0 ]; } || { [ -n "$fl_into" ] && [ -z "$fl_from_run" ] && [ "$check$record" != 10 ]; }; then
    echo "impacted-suites.sh: --from-run requires --fast-local, and --into requires --from-run or --check without --record" >&2; exit 2
fi

if [ -n "$dm_commit$dm_cand$dm_targets" ]; then
    if [ -z "$dm_commit" ] || [ ! -r "$dm_cand" ] || [ ! -r "$dm_targets" ] || [ -n "$range" ] ||
       [ "$check$plan$record$selector_miss$lister_mode$runner_check_mode$shell_only$fast_local_mode$fast_local_gate_mode" != 000000000 ] ||
       [ -n "$paths_file$runner_path$run_path$red_file$from_file$rec_branch$rec_head" ]; then
        echo "impacted-suites.sh: --direct-match <commit> --candidates <file> --targets <file> is its own mode" >&2; exit 2
    fi
    range="${dm_commit}..${dm_commit}"
elif [ "$dm_strict" -eq 1 ]; then
    echo "impacted-suites.sh: --strict belongs to --direct-match" >&2; exit 2
fi

if [ "$lister_mode" -eq 1 ]; then
    if [ "$n_args" -ne 1 ]; then
        echo "impacted-suites.sh: --lister-id is its own mode: it takes no range and no other flag" >&2; exit 2
    fi
    lister_id
    exit $?
fi

if [ -n "$paths_file" ]; then
    if [ "$check" -eq 1 ] || [ "$selector_miss" -eq 1 ] || [ -n "$runner_path" ] || [ "$runner_check_mode" -eq 1 ] || [ -n "$run_path" ]; then
        echo "impacted-suites.sh: --paths-file cannot be combined with verdict or runner modes" >&2; exit 2
    fi
    if [ -L "$paths_file" ] || [ ! -f "$paths_file" ] || [ ! -r "$paths_file" ]; then
        echo "impacted-suites.sh: --paths-file is not a readable regular file (symlinks refused): $paths_file" >&2; exit 2
    fi
    case "$paths_file" in /*) ;; *) paths_file="$PWD/$paths_file" ;; esac
fi

if [ "$plan" -eq 1 ] && { [ "$check" -eq 1 ] || [ "$record" -eq 1 ] || [ -n "$from_file" ] || [ "$selector_miss" -eq 1 ] || [ -n "$paths_file" ] || [ -n "$runner_path" ] || [ "$runner_check_mode" -eq 1 ] || [ -n "$run_path" ]; }; then
    echo "impacted-suites.sh: --plan is its own mode: it cannot be combined with --check, --record, --from-file, --selector-miss, --paths-file, --runner, --runner-check or --run" >&2; exit 2
fi
if [ "$record" -eq 1 ] && { [ "$check" -eq 0 ] || [ -z "$rec_branch" ] || [ -z "$rec_head" ]; }; then
    echo "impacted-suites.sh: --record requires --check, --branch <name> and --head <sha>" >&2; exit 2
fi
if [ "$record" -eq 0 ] && { [ -n "$rec_branch" ] || [ -n "$rec_head" ]; }; then
    echo "impacted-suites.sh: --branch and --head require --record" >&2; exit 2
fi
if [ -n "$from_file" ] && [ "$check" -eq 0 ]; then
    echo "impacted-suites.sh: --from-file requires --check" >&2; exit 2
fi
if [ "$tests_github" -eq 1 ] && [ "$check" -eq 0 ]; then
    echo "impacted-suites.sh: --tests-github requires --check" >&2; exit 2
fi
if [ -n "$ci_rest_into" ] && [ "$tests_github" -eq 0 ]; then
    echo "impacted-suites.sh: --ci-rest-into requires --tests-github" >&2; exit 2
fi
if [ "$selector_miss" -eq 1 ] && [ "$check" -eq 1 ]; then
    echo "impacted-suites.sh: --selector-miss and --check are separate modes" >&2; exit 2
fi
if [ "$selector_miss" -eq 1 ] && [ -z "$red_file" ]; then
    echo "impacted-suites.sh: --selector-miss requires --red-file <path>" >&2; exit 2
fi
if [ -n "$red_file" ] && [ "$selector_miss" -eq 0 ]; then
    echo "impacted-suites.sh: --red-file requires --selector-miss" >&2; exit 2
fi
if [ -n "$red_file" ]; then
    if [ -L "$red_file" ] || [ ! -f "$red_file" ] || [ ! -r "$red_file" ]; then
        echo "impacted-suites.sh: --red-file is not a readable regular file (symlinks refused): $red_file" >&2; exit 2
    fi
fi
if [ -n "$from_file" ]; then
    if [ -L "$from_file" ]; then
        echo "impacted-suites.sh: refusing to read through a symlink at $from_file" >&2; exit 2
    fi
    if [ ! -f "$from_file" ]; then
        echo "impacted-suites.sh: --from-file path does not exist or is not a regular file: $from_file" >&2; exit 2
    fi
    if [ ! -r "$from_file" ]; then
        echo "impacted-suites.sh: --from-file path is not readable: $from_file" >&2; exit 2
    fi
    exec < "$from_file"
fi
rec_l1="" rec_l1_rc=0
if [ "$record" -eq 1 ] && [ "$shell_only" -eq 0 ]; then
    rec_l1=$(lister_id 2>&1) || rec_l1_rc=$?
fi

if [ "$run_uncut" -eq 1 ] && [ -z "$run_path" ]; then
    echo "impacted-suites.sh: --uncut requires --run" >&2; exit 2
fi

if [ -n "$runner_path" ]; then
    runner_for "$runner_path"
    exit $?
fi
if [ "$runner_check_mode" -eq 1 ]; then
    top=$(git rev-parse --show-toplevel) || { echo "impacted-suites.sh: not inside a git work tree" >&2; exit 2; }
    cd "$top" || exit 2
    if runner_check; then
        exit 0
    else
        exit 1
    fi
fi
if [ -n "$run_path" ]; then
    top=$(git rev-parse --show-toplevel) || { echo "impacted-suites.sh: not inside a git work tree" >&2; exit 2; }
    cd "$top" || exit 2
    run_tmp=""
    [ "${QUIET_RUN_UNCUT:-}" != 1 ] || run_uncut=1
    run_max=16384
    [ -z "${QUIET_RUN_MAX_BYTES+set}" ] || run_max="$QUIET_RUN_MAX_BYTES"
    case "$run_uncut:$run_max" in
        1:*) ;;
        0:|0:0*|0:*[!0-9]*|0:?|0:??|0:???|0:??????????*) echo "impacted-suites.sh: QUIET_RUN_MAX_BYTES must be an integer of 1000 or more, got '$run_max'" >&2; exit 2 ;;
    esac
    # shellcheck source=scripts/lib/himmel-tmp.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$is_dir/../lib/himmel-tmp.sh" ] && . "$is_dir/../lib/himmel-tmp.sh" && run_log_root="$(himmel_tmp_root)" && run_tmp="$(himmel_tmp_mkdir run tree)"; }; then
        echo "impacted-suites.sh: no usable disk temp root (HIMMEL_TMP_ROOT, default \$HOME/himmel_tmp); refusing RAM-backed fallback" >&2
        exit 2
    fi
    trap 'own_tree_done "$run_tmp" $? "$run_log_root"' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    export TMPDIR="$run_tmp" TMP="$run_tmp" TEMP="$run_tmp" HIMMEL_TMP_ROOT="$run_tmp"
    if [ "$run_uncut" -eq 1 ]; then
        run_suite "$run_path"
        exit $?
    fi
    run_log="$run_log_root/impacted-run-$(date +%Y%m%d-%H%M%S)-$$.log"
    : > "$run_log" || { echo "impacted-suites.sh: cannot write $run_log" >&2; exit 2; }
    exec 3>&2
    run_err=3
    trap 'echo "impacted-suites: stopped by a signal (log: $run_log)" >&3; exit 129' HUP
    trap 'echo "impacted-suites: stopped by a signal (log: $run_log)" >&3; exit 130' INT
    trap 'echo "impacted-suites: stopped by a signal (log: $run_log)" >&3; exit 143' TERM
    run_rc=0
    run_suite "$run_path" > "$run_log" 2>&1 || run_rc=$?
    run_bytes=$(LC_ALL=C wc -c < "$run_log" | tr -d ' ')
    if [ "$run_bytes" -le "$run_max" ]; then
        cat "$run_log"
        rm -f "$run_log"
        exit "$run_rc"
    fi
    run_note="impacted-suites: exit=$run_rc, output cut from $run_bytes bytes (log: $run_log; --uncut prints all)"
    run_budget=$(( run_max - $(printf %s "$run_note" | LC_ALL=C wc -c) - 2 ))
    if [ "$run_budget" -gt 0 ]; then
        run_excerpt="$run_tmp/excerpt"
        {
            echo "--- failure lines ---"
            LC_ALL=C grep -aE 'FAIL|ERROR|Error:|AssertionError|✖|×|not ok|fatal:' "$run_log" | LC_ALL=C cut -b1-300 | head -n 40 || true
            echo "--- tail ---"
            tail -n 15 "$run_log" | LC_ALL=C cut -b1-300
            echo "--- head ---"
            head -n 5 "$run_log" | LC_ALL=C cut -b1-300
        } > "$run_excerpt"
        head -c "$run_budget" "$run_excerpt"
        echo
    fi
    echo "$run_note"
    exit "$run_rc"
fi

if [ -z "$range" ]; then
    # shellcheck source=scripts/lib/review-default-base.sh
    # shellcheck disable=SC1091
    case "${BASH_SOURCE[0]}" in */*) _is_d="${BASH_SOURCE[0]%/*}" ;; *) _is_d=. ;; esac
    . "$_is_d/../lib/review-default-base.sh" || exit 2
    if ! default_ref=$(cr_default_base_ref); then
        echo "impacted-suites.sh: no range given and neither origin/HEAD nor origin/main resolves; run: git fetch origin" >&2
        echo "  then re-run: bash scripts/cr/impacted-suites.sh" >&2
        exit 2
    fi
    if ! default_mb=$(git merge-base "$default_ref" HEAD); then
        if [ "$(git rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
            echo "impacted-suites.sh: no range given and ${default_ref} shares no history with this shallow HEAD; run: git fetch --unshallow origin" >&2
            echo "  then re-run: bash scripts/cr/impacted-suites.sh" >&2
        else
            echo "impacted-suites.sh: no range given and ${default_ref} shares no history with HEAD (unrelated, not shallow); pass an explicit range: bash scripts/cr/impacted-suites.sh <base>..HEAD" >&2
        fi
        exit 2
    fi
    range="${default_mb}..HEAD"
    echo "impacted-suites.sh: no range given; using ${range} (merge-base of ${default_ref#refs/remotes/} and HEAD)" >&2
fi

case "$range" in
    *..*) ;;
    *) [ "$fast_local_gate_mode" -eq 0 ] || fl_gate_error usage
       echo "impacted-suites.sh: expected <base>..<head>, got '${range}'" >&2; exit 2 ;;
esac
base="${range%%..*}"
head="${range#*..}"
head="${head#.}"
if [ -z "$base" ] || [ -z "$head" ]; then
    [ "$fast_local_gate_mode" -eq 0 ] || fl_gate_error usage
    echo "impacted-suites.sh: expected <base>..<head>, got '${range}'" >&2; exit 2
fi

if ! top=$(git rev-parse --show-toplevel) || ! cd "$top"; then
    [ "$fast_local_gate_mode" -eq 0 ] || fl_gate_error repo-unresolved
    echo "impacted-suites.sh: not inside a git work tree" >&2; exit 2
fi

if ! base_sha=$(git rev-parse --verify --quiet --end-of-options "${base}^{commit}"); then
    [ "$fast_local_gate_mode" -eq 0 ] || fl_gate_error base-unresolved
    echo "impacted-suites.sh: base '${base}' does not resolve to a commit" >&2; exit 2
fi
if ! head_sha=$(git rev-parse --verify --quiet --end-of-options "${head}^{commit}"); then
    [ "$fast_local_gate_mode" -eq 0 ] || fl_gate_error head-unresolved
    echo "impacted-suites.sh: head '${head}' does not resolve to a commit" >&2; exit 2
fi
if ! mb=$(git merge-base "$base_sha" "$head_sha"); then
    [ "$fast_local_gate_mode" -eq 0 ] || fl_gate_error merge-base-unresolved
    echo "impacted-suites.sh: no merge-base between '${base}' and '${head}'" >&2; exit 2
fi
if [ "$record$tests_github" != 00 ]; then
    if [ "$record" -eq 1 ] && [ "$head_sha" != "$rec_head" ]; then
        echo "impacted-suites.sh: --record --head ${rec_head} is not the range's head (${head_sha})" >&2; exit 2
    fi
    case "${BASH_SOURCE[0]}" in */*) _is_d="${BASH_SOURCE[0]%/*}" ;; *) _is_d=. ;; esac
    # shellcheck source=scripts/lib/review-default-base.sh
    # shellcheck disable=SC1091
    . "$_is_d/../lib/review-default-base.sh" || exit 2
    if ! rec_ref=$(cr_default_base_ref) || ! rec_mb=$(git merge-base "$rec_ref" "$head_sha") || [ "$rec_mb" != "$mb" ]; then
        echo "impacted-suites.sh: --record and --tests-github need a range from the merge-base of the remote default branch and ${head_sha}" >&2; exit 2
    fi
fi
if ! changed=$(git diff -z --name-only --no-renames "$mb" "$head_sha" | LC_ALL=C tr '\0' '\n'); then
    echo "impacted-suites.sh: git diff ${mb}..${head_sha} failed" >&2; exit 2
fi
if ! tree=$(git ls-tree -r -z --name-only "$head_sha" | LC_ALL=C tr '\0' '\n'); then
    echo "impacted-suites.sh: git ls-tree ${head_sha} failed" >&2; exit 2
fi

work_tmp="${TMPDIR:-$HOME/himmel_tmp}"
if [ -z "${TMPDIR:-}" ]; then mkdir -p "$work_tmp" || exit 2; fi
if { [ "$plan" -eq 1 ] || [ "$check" -eq 1 ] || [ "$fast_local_mode" -eq 1 ] || [ "$fl_gate_source" = archive-fallback ]; } &&
   git cat-file -e "$mb:scripts/ci/suite-durations.tsv" 2>/dev/null; then
    mkdir -p "$HOME/himmel_tmp" || exit 2
    work_tmp="$HOME/himmel_tmp"
fi
# prim-ok: impacted-selection.sh extracts a BASE-commit copy of this script into a temp dir with no scripts/lib, so it cannot source prim.sh
work=$(mktemp -d "$work_tmp/impacted-suites.XXXXXX") || { echo "impacted-suites.sh: mktemp failed" >&2; exit 2; }
if [ -r "$is_dir/../lib/own-tree.sh" ]; then
    # shellcheck source=scripts/lib/own-tree.sh
    # shellcheck disable=SC1091
    . "$is_dir/../lib/own-tree.sh"
    own_tree_swap "$work" || { echo "impacted-suites.sh: lost the work folder $work" >&2; exit 2; }
else
    own_tree_done() { rm -rf -- "$1"; }
fi
work=$(cd "$work" && pwd -P) || exit 2
if [ "$fast_local_gate_mode" -eq 0 ]; then trap 'own_tree_done "$work" 0 "${work%/*}"' EXIT; fi
gh_main="$work/gh-main"
if [ "$tests_github" -eq 1 ]; then
    mkdir "$gh_main" "$work/gh-lists" || exit 2
    # shellcheck source=scripts/lib/tests-github.sh
    # shellcheck disable=SC1091
    . "$is_dir/../lib/tests-github.sh" || exit 2
    if ! gh_why=$(tests_github_match "$rec_ref" "$mb" "$head_sha" "$work/gh-lists" "$rec_branch"); then
        echo "impacted-suites.sh: --tests-github does not fit this change: $gh_why" >&2; exit 2
    fi
    if ! git archive "$rec_ref" -- scripts/ci scripts/handover/suite-coverage.sh | tar -xf - -C "$gh_main" || [ ! -r "$gh_main/scripts/ci/suite-tiers.tsv" ]; then
        echo "impacted-suites.sh: main's suite coverage or suite tiers are unreadable" >&2; exit 2
    fi
fi
pats="$work/patterns"
lits="$work/literals"
found="$work/found"
: > "$pats"
: > "$lits"
: > "$found"

suite_re='(^|/)test-[^/]*\.sh$|\.test\.(mjs|js|ts)$'
printf '%s\n' "$tree" > "$work/tree" || io_fail "writing the tree listing"
printf '%s\n' "$changed" > "$work/changed" || io_fail "writing the changed-file list"
suites="$work/suites"
: > "$suites" || io_fail "creating the suite list"
grep_rc=0
grep -E "$suite_re" "$work/tree" > "$suites" || grep_rc=$?
[ "$grep_rc" -le 1 ] || io_fail "listing suites"
generic_re='^(README\.md|CLAUDE\.md|SKILL\.md|CHANGELOG\.md|index\.(js|mjs|ts)|package\.json|package-lock\.json|plugin\.json|\.gitignore|LICENSE)$'

ere_escape() {
    local s="$1" i n="${#1}" c
    REPLY=
    for ((i = 0; i < n; i++)); do
        c="${s:i:1}"
        case "$c" in
            '.'|'['|$'\\'|'*'|'^'|'$'|'+'|'?'|'('|')'|'{'|'}'|'|') REPLY="$REPLY\\$c" ;;
            *) REPLY="$REPLY$c" ;;
        esac
    done
}
load_set() {
    local rc=0
    [ -r "$1" ] || io_fail "opening a membership list"
    IFS= read -r -d '' REPLY < "$1" || rc=$?
    [ "$rc" -le 1 ] || io_fail "reading a membership list"
    case "$REPLY" in ''|*$'\n') ;; *) REPLY="$REPLY"$'\n' ;; esac
    REPLY=$'\n'"$REPLY"
}
load_set "$suites"
suites_set=$REPLY

needle_ere() {
    local esc
    ere_escape "$1"
    esc=$REPLY
    case "$1" in
        /*) printf '%s($|[^A-Za-z0-9_-])' "$esc" ;;
        *) printf '(^|[^A-Za-z0-9_.-])%s($|[^A-Za-z0-9_-])' "$esc" ;;
    esac
}
needle_tail_ere() {
    local esc
    ere_escape "$1"
    esc=$REPLY
    printf '%s($|[^A-Za-z0-9_-])' "$esc"
}
add_needle() {
    { needle_ere "$1"; printf '\n'; } >> "$pats" || io_fail "writing a needle"
    printf '%s\n' "$1" >> "$lits" || io_fail "writing a needle literal"
}
add_stem_needle() {
    local st="${1##*/}" esc
    case "$st" in *.sh) st="${st%.sh}" ;; *) return 0 ;; esac
    case "$st" in *[-_]*) ;; *) return 0 ;; esac
    ere_escape "$st"
    esc=$REPLY
    printf '(^|[^A-Za-z0-9_.-])%s($|[^A-Za-z0-9_.-])\n' "$esc" >> "$pats" || io_fail "writing a stem needle"
    printf '%s\n' "$st" >> "$lits" || io_fail "writing a stem needle literal"
}

file_literal() {
    local f="$1" name="${1##*/}" parent
    if [[ $name =~ $generic_re ]]; then
        case "$f" in
            */*) parent="${f%/*}"; REPLY="${parent##*/}/$name" ;;
            *) REPLY=$name ;;
        esac
    elif [ "${f#*/}" != "$f" ] && case "$name" in *[-_.]*) false ;; *) true ;; esac; then
        if [ "${2:-}" = cg ]; then
            parent="${f%/*}"; REPLY="${parent##*/}/$name"
        else
            REPLY="/$name"
        fi
    else
        REPLY=$name
    fi
}

short_name_min=6
short_bare_name() {
    local f="$1" name="${1##*/}"
    [ "${f#*/}" != "$f" ] || return 1
    case "$name" in *[-_.]*) return 1 ;; esac
    [ "${#name}" -lt "$short_name_min" ]
}
short_var_sourced_awk() {
    cat <<'EOF'
function strip(s,    i, n, c, q, p) {
    n = length(s); q = ""
    for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (q != "") {
            if (c == "\\" && q == "\"") i++
            else if (c == q) q = ""
            continue
        }
        if (c == "\\") { i++; continue }
        if (c == "\"" || c == "\047") { q = c; continue }
        if (c == "#") {
            p = (i > 1) ? substr(s, i - 1, 1) : " "
            if (p ~ /[ \t;&|()]/) return substr(s, 1, i - 1)
        }
    }
    return s
}
function flush(    i, v) {
    for (i = 1; i <= N; i++) {
        if (L[i] ~ /^[ \t]*#/) continue
        for (v in V)
            if (L[i] ~ ("(^|[ \t;&|({])(source|\\.)[ \t]+\"?(\\$" v "([^A-Za-z0-9_.{}]|$)|\\$\\{" v "(:?[-?=][^}]*)?\\}([^A-Za-z0-9_.]|$))")) { print name[cur]; return }
    }
}
BEGIN { re = ENVIRON["SHORT_RE"] }
FILENAME == ARGV[1] { name[FNR] = substr($0, length(rev) + 2); next }
FNR == 1 { flush(); cur = (FILENAME "") + 0; N = 0; split("", V) }
{ t = strip($0); L[++N] = t }
t ~ re {
    v = t; sub(/^[ \t]*((export|local|readonly)[ \t]+)?/, "", v); found = 0; k = 0
    while (match(v, /[A-Za-z_][A-Za-z0-9_]*\+?=/)) {
        nm = substr(v, RSTART, RLENGTH - 1); sub(/\+$/, "", nm); A[++k] = nm
        rest = substr(v, RSTART + RLENGTH)
        if (match(rest, /[ \t;][A-Za-z_][A-Za-z0-9_]*\+?=/)) { body = substr(rest, 1, RSTART - 1); v = substr(rest, RSTART + 1) } else { body = rest; v = "" }
        if ((nm "=" body) ~ re) { V[nm] = 1; found = 1 }
    }
    if (!found) for (i = 1; i <= k; i++) V[A[i]] = 1
}
END { flush() }
EOF
}
src_lead='(^[[:space:]]*[({]?|^[[:space:]]*[^#[:space:]].*[[:space:];&|({])'
# after a `cd` (`cd dir && source diff`) and `# shellcheck source=diff`. Only a
bare_source_ere() {
    local f="$1" name="${1##*/}"
    [ "${f#*/}" != "$f" ] || return 0
    [[ $name =~ $generic_re ]] && return 0
    case "$name" in *[-_.]*) return 0 ;; esac
    printf '%s\n' "$name" >> "$2" || return 1
    { printf '%s(source|\\.)[[:space:]]+(--[[:space:]]+)?["'"'"']?([^[:space:]"'"'"']*/)?' "$src_lead"; needle_tail_ere "$name"; printf '\n'; } || return 1
    { printf 'shellcheck[[:space:]]+source=([^[:space:]]*/)?'; needle_tail_ere "$name"; printf '\n'; } || return 1
}

strict_needles() {
    local f="$1" name="${1##*/}" parent esc pesc
    ere_escape "$name"
    esc=$REPLY
    case "$name" in
        *.sh|*.bash|*.mjs|*.js|*.ts|*.cjs|*.py)
            printf '^[^#]*/%s($|[^A-Za-z0-9_-])\n' "$esc"
            printf '^[[:space:]]*(source|\\.)[[:space:]]+(--[[:space:]]+)?["'"'"']?([^[:space:]"'"'"']*/)?%s($|[^A-Za-z0-9_-])\n' "$esc"
            printf '^[[:space:]]*#[[:space:]]*shellcheck[[:space:]]+source=([^[:space:]]*/)?%s($|[^A-Za-z0-9_-])\n' "$esc" ;;
        *)
            [ "${f#*/}" != "$f" ] || return 0
            parent="${f%/*}"; parent="${parent##*/}"
            ere_escape "$parent"
            pesc=$REPLY
            printf '^[^#]*(^|[^A-Za-z0-9_.-])%s/%s($|[^A-Za-z0-9_-])\n' "$pesc" "$esc" ;;
    esac
}

if [ -n "$dm_commit" ]; then
    : > "$work/dm.specs" || io_fail "creating the candidate pathspecs"
    while IFS= read -r dm_c; do
        [ -z "$dm_c" ] || printf ':(literal)%s\0' "$dm_c" >> "$work/dm.specs" || io_fail "writing a candidate pathspec"
    done < "$dm_cand"  # read-sink-ok: the --candidates path list of this mode, read as literal pathspecs; a path that matches is printed as a hit, nothing else is
    if [ -s "$work/dm.specs" ]; then
        while IFS= read -r dm_t; do
            [ -n "$dm_t" ] || continue
            : > "$pats"
            : > "$lits"
            if [ "$dm_strict" -eq 1 ]; then
                strict_needles "$dm_t" >> "$pats" || io_fail "writing a strict needle"
                [ -s "$pats" ] || continue
            else
                file_literal "$dm_t"; add_needle "$REPLY"
                add_stem_needle "$dm_t"
                bare_source_ere "$dm_t" "$lits" >> "$pats" || io_fail "writing a bare source needle"
            fi
            dm_rc=0
            # shellcheck disable=SC2016  # the child shell expands its own arguments
            xargs -0 -n 400 bash -c 'git grep -l -z -E -f "$0" "$1" -- "${@:2}"; r=$?; [ "$r" -le 1 ] || exit 255' "$pats" "$head_sha" < "$work/dm.specs" > "$work/dm.hits" || dm_rc=$?
            [ "$dm_rc" -eq 0 ] || io_fail "the direct-match grep"
            LC_ALL=C tr '\0' '\n' < "$work/dm.hits" | sed "s|^${head_sha}:||" | awk -v t="$dm_t" 'NF && $0 != t { printf "%s\t%s\n", $0, t }'
        done < "$dm_targets"  # read-sink-ok: the --targets path list of this mode, used as grep needles and echoed as the target column of each hit
    fi
    exit 0
fi

varsrc="$work/varsrc"
: > "$work/varsrc.raw" || io_fail "creating the variable-sourcer list"
grep_rc=0
src_tail='(source|\.)[[:space:]]+["'"'"']?\$'
git grep -z -l -E -e "$src_tail" --and -e "${src_lead}${src_tail}" "$head_sha" -- ':(glob)**/*.sh' > "$work/varsrc.raw" || grep_rc=$?
if [ "$grep_rc" -gt 1 ]; then
    echo "impacted-suites: git grep failed (rc=$grep_rc) listing variable-sourcing files — cannot tell which suites are impacted" >&2
    exit 2
fi
LC_ALL=C tr '\0' '\n' < "$work/varsrc.raw" | sed "s/^${head_sha}://" > "$varsrc" || io_fail "listing variable-sourcing files"

asg_prose_awk() {
    cat <<'EOF'
function prose(l,    nm, v, q, rest, e, val, after, n, tok, i, w) {
    sub(/^[ \t]*/, "", l)
    if (l ~ /^export[ \t]/) return 0
    sub(/^(local|readonly)[ \t]+/, "", l)
    if (!match(l, /^[A-Za-z_][A-Za-z0-9_]*\+?=/)) return 0
    nm = substr(l, 1, RLENGTH - 1); sub(/\+$/, "", nm)
    v = substr(l, RLENGTH + 1); q = substr(v, 1, 1)
    if (q != "\047" && q != "\"") return 0
    rest = substr(v, 2); e = index(rest, q)
    if (e == 0) return 0
    val = substr(rest, 1, e - 1); after = substr(rest, e + 1)
    if (after !~ /^[ \t]*(#.*)?$/) return 0
    if (q == "\"" && val ~ /\$\(|`/) return 0
    n = split(val, tok, /[ \t]+/); w = 0
    for (i = 1; i <= n; i++) if (tok[i] ~ /^[(\[]?[A-Za-z]+[,.;:)\]\047!?]*$/) w++
    if (w < 3 || tok[1] ~ /^(bash|sh|zsh|dash|node|nodejs|python[0-9.]*|perl|ruby|exec|env|eval|source|command|timeout|nohup|xargs|sudo|time|bun|npx|npm|git|make)$/ || tok[1] !~ /^[A-Za-z]/) return 0
    PN = nm
    return 1
}
function decide(    nm, i, j, k, u, names) {
    if (cur == "") return
    if (!(cur in hit) || (cur in real)) { print name[cur]; return }
    k = split(P[cur], names, " ")
    for (j = 1; j <= k; j++) {
        nm = names[j]
        for (i = 1; i <= N; i++) {
            if (L[i] ~ /^[ \t]*#/) continue
            if (L[i] ~ ("^[ \t]*(export|declare)[ \t]+(.*[ \t=\"\047])?" nm "([^A-Za-z0-9_]|$)")) { print name[cur]; return }
            if (L[i] ~ ("^[ \\t]*(local|declare|typeset|readonly)[ \\t]+-[A-Za-z]*n[A-Za-z]*[ \\t].*[= \\t\"\047]" nm "([^A-Za-z0-9_]|$)")) { print name[cur]; return }
            if (L[i] !~ ("\\$\\{?" nm "([^A-Za-z0-9_]|$)")) continue
            if (L[i] ~ ("[;&|({][ \\t]*\"?\\$\\{?" nm "([^A-Za-z0-9_]|$)")) { print name[cur]; return }
            if (L[i] ~ /\$\(|`|(eval|source|bash|exec|xargs|command)[ \t]|printf[ \t]+-v|(^|[ \t;&|({])\.[ \t]|(^|[ \t;&|({])sh[ \t]/) { print name[cur]; return }
            u = L[i]; gsub(/[0-9]*>&[0-9-]*/, "", u)
            if (u ~ /[;&|]/ || L[i] !~ /^[ \t]*(echo|printf|die|warn|warning|say|fail|error|info|note|msg|log|log_info|log_warn|log_warning|log_err|log_error|log_msg|log_debug|print)[ \t]/) { print name[cur]; return }
        }
    }
}
FILENAME == ARGV[1] { name[FNR] = substr($0, length(rev) + 2); next }
FILENAME == ARGV[2] {
    if (match($0, /^[0-9]+:/)) {
        n = substr($0, 1, RLENGTH - 1) + 0; hit[n] = 1
        if (prose(substr($0, RLENGTH + 1))) P[n] = P[n] " " PN; else real[n] = 1
    } else { bad = 1; exit 1 }
    next
}
FNR == 1 { decide(); cur = (FILENAME "") + 0; N = 0 }
cur in hit { L[++N] = $0 }
END { if (bad) exit 1; decide() }
EOF
}
asg_prose_awk > "$work/asg.awk" || io_fail "writing the prose-assignment program"
read_blobs() {
    local list="$1" dir="$2" p n=0
    blob_args=()
    : > "$dir.req" || io_fail "listing the files to read"
    while IFS= read -r p; do
        [ -n "$p" ] || continue
        printf '%s:%s\n' "$head_sha" "$p" >> "$dir.req" || io_fail "listing the files to read"
        n=$((n + 1))
        blob_args[n]=$n
    done < "$list"  # read-sink-ok: a hit list this script wrote in its own scratch folder; each line is only sent to git as <head>:<path>
    [ "$n" -gt 0 ] || return 0
    rm -rf "$dir"
    mkdir "$dir" || io_fail "creating the scratch tree of files to read"
    git cat-file --batch < "$dir.req" > "$dir.batch" || io_fail "reading files at ${head_sha}"
    LC_ALL=C tr '\0' '\001' < "$dir.batch" | LC_ALL=C awk -v dir="$dir" -v want="$n" '
        !left {
            if ($0 !~ /^[0-9a-f]+ blob [0-9]+$/) { bad = 1; exit 1 }
            split($0, h, " "); left = h[3] + 1; file = dir "/" (++got)
            printf "" > file
            next
        }
        {
            left -= length($0) + 1
            if (left < 0) { bad = 1; exit 1 }
            if (left) print > file
            else { printf "%s", $0 > file; close(file) }
        }
        END { if (bad || left || got != want) exit 1 }
    ' || io_fail "splitting the files read at ${head_sha}"
}
asg_keeps_edges() {
    local grc=0
    read_blobs "$1" "$work/asg.d"
    [ "${#blob_args[@]}" -gt 0 ] || return 0
    ( cd "$work/asg.d" || exit 3
      LC_ALL=C grep -a -H -E -f "$work/asgpats" "${blob_args[@]}" ) > "$work/asg.lines" || grc=$?
    [ "$grc" -le 1 ] || io_fail "reading the assignment lines"
    ( cd "$work/asg.d" || exit 3
      LC_ALL=C awk -v rev="$head_sha" -f "$work/asg.awk" "$work/asg.d.req" "$work/asg.lines" "${blob_args[@]}" ) || io_fail "classifying the assignments"
}

content_rules() {
    cat <<'EOF'
HIMMEL_UNINSTALL_[^A-Za-z]{0,3}REAL_HOME|scripts/test-uninstall-real-home-callers.sh
\.himmel/([A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.jsonl|scripts/observability/test-ledgers-registry.sh
\.himmel/([A-Za-z0-9_.-]+/)*[A-Za-z0-9_.-]+\.log|scripts/observability/test-ledgers-registry.sh
himmel[-]state\.db|scripts/lint/test-check-state-db-writes.sh
HIMMEL[_]STATE_DB_DIR|scripts/lint/test-check-state-db-writes.sh
himmel[-]state|scripts/handover/chief-kit/test-tick-state-db.sh
himmel[-]state|scripts/handover/chief-kit/test-tick-state-db-b.sh
himmel[-]state|scripts/handover/chief-kit/test-tick-state-db-c.sh
EOF
}
content_rules > "$work/content-rules" || io_fail "writing the content rules"

scan_roots() {
    cat <<'EOF'
.github/*.yml scripts/ci/test-check-actions-pinned.sh
.github/*.yaml scripts/ci/test-check-actions-pinned.sh
scripts/guardrails/*.sh scripts/guardrails/test-lint-fail-open.sh
scripts/hooks/*.sh scripts/guardrails/test-lint-fail-open.sh
scripts/lanes/*.sh scripts/guardrails/test-lint-fail-open.sh
scripts/lanes/*.mjs scripts/guardrails/test-lint-fail-open.sh
scripts/lanes/*.ts scripts/guardrails/test-lint-fail-open.sh
scripts/hooks/* scripts/lib/test-override-env.sh
scripts/hooks/* scripts/hooks/test-wired-hooks-integrity-resolution.sh
scripts/lib/* scripts/hooks/test-wired-hooks-integrity-resolution.sh
scripts/lanes/lib/* scripts/hooks/test-wired-hooks-integrity-resolution.sh
scripts/guardrails/* scripts/hooks/test-wired-hooks-integrity-resolution.sh
scripts/handover/queue-lock.sh scripts/hooks/test-wired-hooks-integrity-resolution.sh
.claude/settings.json scripts/hooks/test-wired-hooks-integrity-resolution.sh
.codex/hooks.json scripts/hooks/test-wired-hooks-integrity-resolution.sh
.agents/hooks.json scripts/hooks/test-wired-hooks-integrity-resolution.sh
marketplace/plugins/*/hooks/* scripts/hooks/test-wired-hooks-integrity-resolution.sh
marketplace/plugins/*/scripts/* scripts/hooks/test-wired-hooks-integrity-resolution.sh
scripts/guardrails/* scripts/lib/test-override-env.sh
scripts/lib/* scripts/lib/test-override-env.sh
marketplace/plugins/himmel-ops/hooks/* scripts/lib/test-override-env.sh
scripts/*test-*.sh scripts/lib/test-red-control-extraction-lint.sh
scripts/hooks/* scripts/testing/test-unwired-hooks.sh
.claude/settings.json scripts/testing/test-unwired-hooks.sh
.codex/hooks.json scripts/testing/test-unwired-hooks.sh
.codex/hook-chains.conf scripts/codex/test-codex-hook-parity.sh
.codex/hook-chains.conf scripts/hooks/test-codex-adapter-e2e.sh
.codex/hook-chains.conf scripts/hooks/test-codex-plugin-security-hooks.sh
.codex/hook-chains.conf scripts/hooks/test-codex-sessionstart-hooks.sh
.codex/hook-chains.conf scripts/hooks/test-codex-stop-hooks.sh
.codex/hook-chains.conf scripts/hooks/test-mcp-policy.sh
.codex/hook-chains.conf scripts/hooks/test-session-end-timeout-budget.sh
.codex/hook-chains.conf scripts/hooks/test-wired-hooks-integrity-resolution.sh
.codex/hook-chains.conf scripts/t3/test-t3-guard-conformance.sh
.codex/hook-chains.conf scripts/testing/test-unwired-hooks.sh
.agents/hooks.json scripts/testing/test-unwired-hooks.sh
.agents/hooks.json scripts/antigravity/test-antigravity-hook-parity.sh
.agents/skills.json scripts/antigravity/test-antigravity-hook-parity.sh
scripts/hooks/antigravity-hook-adapter.sh scripts/antigravity/test-antigravity-hook-parity.sh
scripts/hooks/antigravity-hook-adapter.sh scripts/hooks/test-antigravity-adapter-e2e.sh
scripts/hooks/antigravity-hook-adapter.sh scripts/t3/test-t3-guard-conformance.sh
.pre-commit-config.yaml scripts/testing/test-unwired-hooks.sh
.pre-commit-hooks.yaml scripts/testing/test-unwired-hooks.sh
docs/setup/settings-template.json scripts/testing/test-unwired-hooks.sh
marketplace/plugins/*/hooks/hooks.json scripts/testing/test-unwired-hooks.sh
scripts/*.sh scripts/cr/test-pr-check-run.sh
scripts/*.mjs scripts/cr/test-pr-check-run.sh
scripts/*.js scripts/cr/test-pr-check-run.sh
!scripts/cr/test-*.sh scripts/cr/test-pr-check-run.sh
!scripts/handover/test-*.sh scripts/cr/test-pr-check-run.sh
!*.test.mjs scripts/cr/test-pr-check-run.sh
scripts/cr/* scripts/cr/test-cr-guarded-closure.sh
scripts/handover/cr-scores.sh scripts/cr/test-cr-guarded-closure.sh
scripts/handover/cr-tune.sh scripts/cr/test-cr-guarded-closure.sh
scripts/handover/coderabbit-count.mjs scripts/cr/test-cr-guarded-closure.sh
scripts/handover/standards-cadence.sh scripts/cr/test-cr-guarded-closure.sh
scripts/handover/known-findings.sh scripts/cr/test-cr-guarded-closure.sh
scripts/handover/known-findings.json scripts/cr/test-cr-guarded-closure.sh
scripts/handover/critics.json scripts/cr/test-cr-guarded-closure.sh
scripts/handover/perspectives/evidence-claim.md scripts/cr/test-cr-guarded-closure.sh
scripts/handover/perspectives/outside-security.md scripts/cr/test-cr-guarded-closure.sh
scripts/handover/install-cr-gate.sh scripts/cr/test-cr-guarded-closure.sh
scripts/handover/set-impl-family.sh scripts/cr/test-cr-guarded-closure.sh
scripts/handover/blast-scope.cjs scripts/cr/test-cr-guarded-closure.sh
scripts/handover/critic-pair.cjs scripts/cr/test-cr-guarded-closure.sh
scripts/handover/single-family.sh scripts/cr/test-cr-guarded-closure.sh
scripts/handover/claude-floor.mjs scripts/cr/test-cr-guarded-closure.sh
*package.json scripts/test-check-plugin-drift.sh
*package.json scripts/hooks/test-check-npm-licenses.sh
!*/node_modules/* scripts/hooks/test-check-npm-licenses.sh
!scripts/lanes/bench/fixtures/* scripts/hooks/test-check-npm-licenses.sh
marketplace/plugins/*/UPSTREAM_PIN scripts/test-check-plugin-drift.sh
scripts/handover/*.sh scripts/guardrails/test-check-git-env-scrub.sh
scripts/handover/*.mjs scripts/guardrails/test-check-git-env-scrub.sh
scripts/handover/*.js scripts/guardrails/test-check-git-env-scrub.sh
scripts/lanes/*.sh scripts/guardrails/test-check-git-env-scrub.sh
scripts/lanes/*.mjs scripts/guardrails/test-check-git-env-scrub.sh
scripts/lanes/*.js scripts/guardrails/test-check-git-env-scrub.sh
scripts/hooks/*.sh scripts/guardrails/test-check-git-env-scrub.sh
scripts/hooks/*.mjs scripts/guardrails/test-check-git-env-scrub.sh
scripts/hooks/*.js scripts/guardrails/test-check-git-env-scrub.sh
scripts/cr/*.sh scripts/guardrails/test-check-git-env-scrub.sh
scripts/cr/*.mjs scripts/guardrails/test-check-git-env-scrub.sh
scripts/cr/*.js scripts/guardrails/test-check-git-env-scrub.sh
.claude/commands/pr-check.md scripts/cr/test-cr-guarded-closure.sh
.agents/skills/pr-check/SKILL.md scripts/cr/test-cr-guarded-closure.sh
*/SKILL.md scripts/lint/test-skill-lint.sh
scripts/*.sh scripts/lanes/test-launch-site-profiles.sh
scripts/*.ts scripts/lanes/test-launch-site-profiles.sh
scripts/*.mjs scripts/lanes/test-launch-site-profiles.sh
scripts/*.js scripts/lanes/test-launch-site-profiles.sh
!test-* scripts/lanes/test-launch-site-profiles.sh
!*.test.* scripts/lanes/test-launch-site-profiles.sh
!*/node_modules/* scripts/lanes/test-launch-site-profiles.sh
!*/dist/* scripts/lanes/test-launch-site-profiles.sh
!*/fixtures/* scripts/lanes/test-launch-site-profiles.sh
*.[sS][hH] scripts/parity/test-ws5-invariants.sh
*.[bB][aA][sS][hH] scripts/parity/test-ws5-invariants.sh
*.[jJ][sS] scripts/parity/test-ws5-invariants.sh
*.[mM][jJ][sS] scripts/parity/test-ws5-invariants.sh
*.[cC][jJ][sS] scripts/parity/test-ws5-invariants.sh
*.[tT][sS] scripts/parity/test-ws5-invariants.sh
!test-* scripts/parity/test-ws5-invariants.sh
!*.tsv scripts/parity/test-ws5-invariants.sh
!*.test.ts scripts/parity/test-ws5-invariants.sh
!*.test.js scripts/parity/test-ws5-invariants.sh
!*.test.mjs scripts/parity/test-ws5-invariants.sh
!*.test.cjs scripts/parity/test-ws5-invariants.sh
scripts/telegram/* scripts/hooks/run-hook-with-bash.test.mjs
scripts/himmelctl/* scripts/hooks/run-hook-with-bash.test.mjs
scripts/hooks/* scripts/hooks/run-hook-with-bash.test.mjs
scripts/lanes/* scripts/hooks/run-hook-with-bash.test.mjs
marketplace/plugins/* scripts/hooks/run-hook-with-bash.test.mjs
marketplace/plugins/claude-hud/dist/* marketplace/plugins/claude-hud/tests/context-cache.test.js
scripts/hooks/*.sh scripts/hooks/test-check-hook-file-parse.sh
scripts/hooks/*.sh scripts/hooks/test-crlf-boundary.sh
scripts/hooks/*.sh scripts/lint/test-shell-lint.sh
scripts/himmelctl/test/*.sh scripts/himmelctl/test/test-suite-hermeticity.sh
.github/workflows/*.yml scripts/upstreams/test-ci-tool-pins.sh
.github/workflows/*.yaml scripts/upstreams/test-ci-tool-pins.sh
marketplace/plugins/lean-skills/skills/* marketplace/plugins/lean-skills/hooks/test-note-superpowers-prefix.sh
marketplace/plugins/handover/templates/*-next-session.md marketplace/plugins/handover/scripts/test-skill-e2e.sh
marketplace/plugins/*/hooks/hooks.json scripts/codex/test-codex-hook-parity.sh
templates/luna-second-brain/scripts/* templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/.gitignore templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/.gitattributes templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/.pre-commit-config.yaml templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/.gitleaks.toml templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/.env.example templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/.vault-template.json templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/README.md templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/_CLAUDE.md templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/index.md templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/log.md templates/luna-second-brain/scripts/test-vault-git.sh
templates/luna-second-brain/Welcome.md templates/luna-second-brain/scripts/test-vault-git.sh
docs/*.md scripts/docs/test-docs-dropped-terms.sh
docs/*.mdx scripts/docs/test-docs-dropped-terms.sh
docs/*.html scripts/docs/test-docs-dropped-terms.sh
docs/*.astro scripts/docs/test-docs-dropped-terms.sh
site/*.md scripts/docs/test-docs-dropped-terms.sh
site/*.mdx scripts/docs/test-docs-dropped-terms.sh
site/*.html scripts/docs/test-docs-dropped-terms.sh
site/*.astro scripts/docs/test-docs-dropped-terms.sh
README.md scripts/docs/test-docs-dropped-terms.sh
docs/*.md scripts/docs/test-docs-current-version.sh
docs/* scripts/testing/test-documented-commands.sh
.claude/commands/* scripts/testing/test-documented-commands.sh
scripts/hooks/* scripts/testing/test-documented-commands.sh
scripts/cr/README.md scripts/testing/test-documented-commands.sh
SKILL.md scripts/testing/test-documented-commands.sh
*/SKILL.md scripts/testing/test-documented-commands.sh
EOF
}
scan_roots > "$work/scan-roots" || io_fail "writing the scan-roots map"

tree_invariant_rows_head_and_checkout() {
    git show "${head_sha}:scripts/ci/tree-invariant-suites.txt" 2>/dev/null
    cat -- "$is_dir/../ci/tree-invariant-suites.txt" 2>/dev/null
}
: > "$work/tree-invariants.raw" || io_fail "creating the raw tree-invariant list"
tree_invariant_rows_head_and_checkout | grep -E -v '^[[:space:]]*(#|$)' | sort -u > "$work/tree-invariants.raw" || true
: > "$work/tree-invariants" || io_fail "creating the tree-invariant list"
while IFS=$'\t' read -r ti_suite ti_re ti_mode; do
    [ -n "$ti_suite" ] || continue
    ti_rc=2
    case "$ti_mode" in ''|added) ;; *) ti_re='' ;; esac
    if [ -n "$ti_re" ]; then
        ti_rc=0
        grep -Eq -- "$ti_re" /dev/null 2>/dev/null || ti_rc=$?
    fi
    if [ "$ti_rc" -gt 1 ]; then
        echo "impacted-suites: ignoring a malformed tree-invariant row for ${ti_suite}" >&2
        continue
    fi
    printf '%s\t%s%s\n' "$ti_suite" "$ti_re" "${ti_mode:+$(printf '\t')$ti_mode}" >> "$work/tree-invariants" || io_fail "recording a tree-invariant row"
done < "$work/tree-invariants.raw"

cg_rc=0
git show "${head_sha}:scripts/cr/pr-check-context.sh" > "$work/ctx" 2>/dev/null || cg_rc=$?
: > "$work/guarded"
if [ "$cg_rc" -eq 0 ]; then
    sed -n '/^cr_guarded="/,/"$/p' "$work/ctx" | sed 's/^cr_guarded="//; s/"$//' | tr ' ' '\n' | sed '/^$/d' > "$work/guarded" || io_fail "reading cr_guarded"
fi

: > "$work/importers" || io_fail "creating the importer list"
: > "$work/import-edges" || io_fail "creating the import index"
grep_rc=0
git -c grep.lineNumber=false -c grep.column=false -c color.grep=false grep -z -a -E -e 'import|from|require' --and -e '(^|[^A-Za-z0-9_])(import|from|require)([^A-Za-z0-9_]|$)' "$head_sha" -- \
    ':(glob)**/*.js' ':(glob)**/*.mjs' ':(glob)**/*.cjs' ':(glob)**/*.ts' ':(glob)**/*.py' > "$work/importers" || grep_rc=$?
[ "$grep_rc" -le 1 ] || io_fail "listing importers"
LC_ALL=C tr '\0' '\001' < "$work/importers" > "$work/import.lines" || io_fail "reading the importer lines"
awk -v pre="${head_sha}:" '
    function emit(module, tag,    n, parts) {
        n = split(module, parts, "/")
        module = parts[n]
        if (module ~ /^[A-Za-z0-9_.-]+$/ && module != "." && module != "..")
            print tag module "|" importer
    }
    function resolve(spec, dir,    n, i, parts, out, k, stack) {
        n = split(dir "/" spec, parts, "/")
        k = 0
        for (i = 1; i <= n; i++) {
            if (parts[i] == "" || parts[i] == ".") continue
            if (parts[i] == "..") { if (k == 0) return ""; k--; continue }
            stack[++k] = parts[i]
        }
        out = ""
        for (i = 1; i <= k; i++) out = out "/" stack[i]
        sub(/\.(js|mjs|cjs|ts|mts|cts|jsx|tsx)$/, "", out)
        return out
    }
    {
        i = index($0, "\001")
        importer = substr($0, length(pre) + 1, i - 1 - length(pre))
        idir = importer
        if (!sub(/\/[^\/]*$/, "", idir)) idir = ""
        $0 = substr($0, i + 1)
    }
    /^[[:space:]]*(#|\/\/|\/\*|\*)/ { next }
    importer ~ /\.py$/ {
        if ($0 !~ /^[[:space:]]*(from|import)[[:space:]]/) next
        sub(/#.*/, "")
        gsub(/[^A-Za-z0-9_.]/, " ")
        for (i = 1; i <= NF; i++) {
            if ($i == "from" || $i == "import" || $i == "as") continue
            n = split($i, parts, ".")
            emit(parts[n])
        }
        next
    }
    /(^|[^A-Za-z0-9_])(import|from|require)([^A-Za-z0-9_]|$)/ {
        text = $0
        while (match(text, /["\047][^"\047]+["\047]/)) {
            module = substr(text, RSTART + 1, RLENGTH - 2)
            if (module ~ /^\.\.?(\/|$)/ && substr(text, 1, RSTART - 1) ~ /(from|import|require)[[:space:]]*\(?[[:space:]]*$/ && (full = resolve(module, idir)) != "")
                { print full "|" importer; emit(module, "~") }
            else if (module ~ /\//) emit(module)
            text = substr(text, RSTART + RLENGTH)
        }
    }
' "$work/import.lines" >> "$work/import-edges" || io_fail "indexing imports"

attr_slow=0
grep_rc=0
git grep -q -a -E 'working-tree-encoding|export-subst|filter=|crlf|(^|[[:space:]])ident([[:space:]]|$)' "$head_sha" -- ':(glob)**/.gitattributes' || grep_rc=$?
[ "$grep_rc" -le 1 ] || io_fail "reading the attribute files"
[ "$grep_rc" -ne 0 ] || attr_slow=1
git ls-tree -r -z "$head_sha" > "$work/tree.modes" || io_fail "listing the tree modes"
LC_ALL=C tr '\0' '\n' < "$work/tree.modes" | awk -F '\t' '{ n = split($2, p, "/") } p[n] == ".gitattributes" && $1 !~ /^100/' > "$work/attr.nonreg" || io_fail "finding the non-regular attribute files"
[ ! -s "$work/attr.nonreg" ] || attr_slow=1

select_changed() {
    cp "$1" "$work/changed" || io_fail "reading the queried paths"
    if [ -n "$paths_file" ]; then
        : > "$pats" || io_fail "resetting patterns"
        : > "$lits" || io_fail "resetting literals"
        : > "$found" || io_fail "resetting selected suites"
    fi
seen="$work/seen"
front="$work/front"
: > "$seen"
: > "$front"
seen_set=$'\n'

while IFS= read -r f; do
    [ -n "$f" ] || continue
    if [[ $f =~ $suite_re ]]; then
        case "$suites_set" in
            *$'\n'"$f"$'\n'*) printf '%s\n' "$f" >> "$found" || io_fail "recording a changed suite" ;;
        esac
    fi
    name="${f##*/}"
    file_literal "$f"; add_needle "$REPLY"
    add_stem_needle "$f"
    bare_source_ere "$f" "$lits" >> "$pats" || io_fail "writing a bare source needle"
    printf '%s\n' "$f" >> "$seen" || io_fail "seeding the source closure"
    seen_set="$seen_set$f"$'\n'
    printf '%s\n' "$f" >> "$front" || io_fail "seeding the source closure"
    case "$f" in
        .claude/commands/*.md|marketplace/plugins/*/commands/*.md)
            add_needle "/${name%.md}" ;;
        */skills/*/SKILL.md)
            skill="${f%/SKILL.md}"; add_needle "/${skill##*/}" ;;
    esac
done < "$work/changed"

# or (c) it carries a `# shellcheck source=<path>` directive for it. Its own

comment_lexer() {
    cat <<'EOF'
FNR == 1 {
    key = (ENVIRON["LEX_KEY"] != "") ? ENVIRON["LEX_KEY"] : FILENAME
    sub(/^\.\//, "", key)
    kind = (key ~ /\.sh$/) ? "sh" : ((key ~ /\.(js|mjs|ts)$/) ? "js" : "")
    sq = 0; dq = 0; ansi = 0; inhd = 0; nq = 0; qh = 0; shc = 0; sd = 0; blk = 0; jq = ""
}
kind == "sh" { sh_line($0); next }
kind == "js" { js_line($0); next }
function keep_directive(l) {
    return l ~ /^[ \t]*(#|\/\/)[ \t]*selector:[ \t]+names[ \t]/ || l ~ /^[ \t]*#[ \t]*shellcheck[ \t]+source=/
}
# sh state across lines: sq/dq (an open quote), the here-document queue, and shc (the
# line before ended in a backslash, so this one continues its last word: `a\` then
# `#b` is the word a#b, not a comment).
function sh_line(l,    t, p, n, c, w, raw, d, cont) {
    if (inhd) {
        t = l; sub(/\r$/, "", t)
        if (hdash[qh]) sub(/^\t+/, "", t)
        if (t == hdel[qh]) { qh++; if (qh > nq) { inhd = 0; nq = 0; qh = 0 } }
        return
    }
    if (!sq && !dq && !shc && l ~ /^[ \t]*#/) {
        if (!keep_directive(l)) print key "\001" FNR
        return
    }
    n = length(l); p = 1; cont = 0
    while (p <= n) {
        c = substr(l, p, 1)
        if (sq) {
            if (ansi && c == "\\") { p += 2; continue }
            if (c == "\047") sq = 0
            p++; continue
        }
        if (dq) {
            if (c == "\\") { p += 2; continue }
            if (c == "\"") dq = 0
            p++; continue
        }
        if (c == "\\") { if (p == n) cont = 1; p += 2; continue }
        if (c == "\047") { sq = 1; ansi = (p > 1 && substr(l, p - 1, 1) == "$"); p++; continue }
        if (c == "\"") { dq = 1; p++; continue }
        if (c == "#" && ((p == 1 && !shc) || (p > 1 && substr(l, p - 1, 1) ~ /[ \t;&|()<>]/))) break
        if (c == "<" && substr(l, p, 2) == "<<") {
            if (substr(l, p + 2, 1) == "<") { p += 3; continue }
            t = p + 2; d = 0
            if (substr(l, t, 1) == "-") { d = 1; t++ }
            while (substr(l, t, 1) ~ /[ \t]/) t++
            if (match(substr(l, t), /^[^ \t;&|<>()]+/) && substr(l, t, 1) ~ /[A-Za-z_\047"\\]/) {
                raw = substr(l, t, RLENGTH); w = raw
                gsub(/[\047"\\]/, "", w)
                if (w != "") { nq++; hdel[nq] = w; hdash[nq] = d }
                p = t + RLENGTH; continue
            }
            p += 2; continue
        }
        p++
    }
    shc = (cont && !sq && !dq)
    if (!sq && !dq && !shc && nq > 0 && !inhd) { inhd = 1; qh = 1 }
}
# JS state across lines: blk (inside /* */), jq (the quote of a string a backslash
# continued), and a stack st[1..sd] of "T" (template text) and "E" (a ${ } expression,
# code again, bd[] its open braces), so a template nested in ${ } closes the right one.
function js_line(l,    p, n, c, pc, cont, lw) {
    if (sd == 0 && !blk && jq == "" && l ~ /^[ \t]*\/\//) {
        if (!keep_directive(l)) print key "\001" FNR
        return
    }
    n = length(l); p = 1; pc = ""; cont = 0; lw = ""
    while (p <= n) {
        c = substr(l, p, 1)
        if (blk) { if (substr(l, p, 2) == "*/") { blk = 0; p += 2 } else p++; continue }
        if (jq != "") {
            if (c == "\\") { if (p == n) cont = 1; p += 2; continue }
            if (c == jq) { jq = ""; pc = c }
            p++; continue
        }
        if (sd > 0 && st[sd] == "T") {
            if (c == "\\") { p += 2; continue }
            if (c == "`") { sd--; pc = c; p++; continue }
            if (substr(l, p, 2) == "${") { sd++; st[sd] = "E"; bd[sd] = 1; pc = "{"; p += 2; continue }
            p++; continue
        }
        if (c == "\047" || c == "\"") { jq = c; p++; continue }
        if (c == "`") { sd++; st[sd] = "T"; p++; continue }
        if (sd > 0 && c == "{") bd[sd]++
        if (sd > 0 && c == "}" && --bd[sd] == 0) { sd--; pc = c; p++; continue }
        if (substr(l, p, 2) == "//") break
        if (substr(l, p, 2) == "/*") { blk = 1; p += 2; continue }
        if (match(substr(l, p), /^[A-Za-z0-9_$]+/)) { lw = substr(l, p, RLENGTH); p += RLENGTH; pc = "w"; continue }
        if (c == "/" && (pc == "" || pc ~ /[(,=:[!&|?{};]/ || (pc == "w" && lw ~ /^(return|typeof|case|do|else|in|of|void|yield|await|throw|delete|new|instanceof)$/))) {
            p++
            while (p <= n) {
                c = substr(l, p, 1)
                if (c == "\\") { p += 2; continue }
                if (c == "[") { p++; while (p <= n && substr(l, p, 1) != "]") { if (substr(l, p, 1) == "\\") p++; p++ }; p++; continue }
                p++; if (c == "/") break
            }
            pc = "/"; continue
        }
        if (c !~ /[ \t]/) pc = c
        p++
    }
    if (!cont) jq = ""
}
EOF
}
comment_lexer > "$work/comment-lexer.awk" || io_fail "writing the comment lexer"
read_comments_apart=0

grep_narrowed() {
    local pf="$1" lf="$2" out="$3" what="$4" p narrow="$work/narrow.d" src="$work/narrow.src" gflags
    shift 4
    case "$pf" in /*) ;; *) pf="$PWD/$pf" ;; esac
    case "$lf" in /*) ;; *) lf="$PWD/$lf" ;; esac
    : > "$out" || io_fail "creating the ${what} hit list"
    if [ "$read_comments_apart" -eq 1 ]; then
        : > "$out.comment" || io_fail "creating the ${what} comment hit list"
    fi
    : > "$work/narrow.cand" || io_fail "creating the ${what} candidate list"
    grep_rc=0
    git grep -z -l -F -f "$lf" "$head_sha" -- "$@" > "$work/narrow.cand" || grep_rc=$?
    if [ "$grep_rc" -gt 1 ]; then
        echo "impacted-suites: git grep failed (rc=$grep_rc) ${what} — cannot tell which suites are impacted" >&2
        exit 2
    fi
    [ -s "$work/narrow.cand" ] || return 0
    rm -rf "$narrow"
    mkdir "$narrow" || io_fail "creating the ${what} scratch tree"
    mkdir -p "$src" || io_fail "creating the ${what} scratch tree"
    while IFS= read -r -d '' p; do
        printf '%s\0' "${p#"${head_sha}:"}" || io_fail "reading the ${what} candidates"
    done < "$work/narrow.cand" > "$work/narrow.rel" || io_fail "reading the ${what} candidates"
    : > "$work/narrow.reg" || io_fail "creating the ${what} candidate list"
    : > "$work/narrow.irr" || io_fail "creating the ${what} candidate list"
    if [ "$attr_slow" -eq 1 ]; then
        cp "$work/narrow.rel" "$work/narrow.irr" || io_fail "recording the ${what} candidates"
    else
        while IFS= read -r -d '' p; do
            [ -e "$src/$p" ] || [ -L "$src/$p" ] || printf '%s\0' "$p"
        done < "$work/narrow.rel" > "$work/narrow.new" || io_fail "listing the ${what} candidates to unpack"
        if [ -s "$work/narrow.new" ]; then
            # shellcheck disable=SC2016  # the child shell expands its own $1 $2 $@
            xargs -0 sh -c 'h=$1; d=$2; shift 2; git -c core.autocrlf=false --literal-pathspecs archive --format=tar "$h" -- "$@" > "$d.tar" && tar -x -f "$d.tar" -C "$d"' sh "$head_sha" "$src" < "$work/narrow.new" \
                || io_fail "creating the ${what} scratch copy of the candidates"
        fi
        while IFS= read -r -d '' p; do
            if [ -f "$src/$p" ] && [ ! -L "$src/$p" ]; then
                printf '%s\0' "$p" >&3 || io_fail "recording a ${what} candidate"
            else
                printf '%s\0' "$p" >&4 || io_fail "recording a ${what} candidate"
            fi
        done < "$work/narrow.rel" 3> "$work/narrow.reg" 4> "$work/narrow.irr" || io_fail "splitting the ${what} candidates"
    fi
    : > "$work/narrow.lines" || io_fail "creating the ${what} candidate list"
    gflags=-HaF
    [ "$read_comments_apart" -eq 0 ] || gflags=-HnaF
    : > "$work/narrow.cmt" || io_fail "creating the ${what} comment-line list"
    if [ -s "$work/narrow.reg" ]; then
        # shellcheck disable=SC2016  # the child shell expands its own $0 $1 $@
        ( cd "$src" && LC_ALL=C xargs -0 sh -c 'f=$1; shift; grep "$f" --null -f "$0" -- "$@" || [ $? -eq 1 ]' "$lf" "$gflags" ) < "$work/narrow.reg" > "$work/narrow.lines" || io_fail "narrowing the candidates for ${what}"
        if [ "$read_comments_apart" -eq 1 ]; then
            # shellcheck disable=SC2016  # the child shell expands its own $0 $@
            ( cd "$src" && LC_ALL=C xargs -0 sh -c 'for f do shift; set -- "$@" "./$f"; done; awk -f "$0" "$@"' "$work/comment-lexer.awk" ) < "$work/narrow.reg" > "$work/narrow.cmt" || io_fail "finding the comment lines for ${what}"
        fi
    fi
    LC_ALL=C tr '\0' '\001' < "$work/narrow.lines" > "$work/narrow.tagged" || io_fail "reading the ${what} candidates"
    if [ "$read_comments_apart" -eq 1 ]; then
        while IFS= read -r -d '' p; do
            git show "${head_sha}:${p}" > "$work/narrow.blob" || io_fail "reading ${p} at ${head_sha} for ${what}"
            LEX_KEY="$p" LC_ALL=C awk -f "$work/comment-lexer.awk" "$work/narrow.blob" >> "$work/narrow.cmt" || io_fail "finding the comment lines of ${p} for ${what}"
            : > "$work/narrow.blines" || io_fail "creating the ${what} scratch copy of ${p}"
            grep_rc=0
            LC_ALL=C grep -naF -f "$lf" "$work/narrow.blob" > "$work/narrow.blines" || grep_rc=$?
            [ "$grep_rc" -le 1 ] || io_fail "narrowing ${p} for ${what}"
            P="$p" LC_ALL=C awk '{ print ENVIRON["P"] "\001" $0 }' "$work/narrow.blines" >> "$work/narrow.tagged" || io_fail "reading ${p} for ${what}"
        done < "$work/narrow.irr"
        : > "$work/narrow.irr" || io_fail "resetting the ${what} candidate list"
        mv "$work/narrow.tagged" "$work/narrow.numbered" || io_fail "reading the ${what} candidates"
        : > "$work/narrow.tagged" || io_fail "creating the ${what} candidate copy"
        : > "$work/narrow.ctagged" || io_fail "creating the ${what} comment-line copy"
        LC_ALL=C awk -v code="$work/narrow.tagged" -v cmt="$work/narrow.ctagged" '
            FILENAME == ARGV[1] { c[$0] = 1; next }
            {
                i = index($0, "\001"); path = substr($0, 1, i - 1); rest = substr($0, i + 1)
                j = index(rest, ":"); line = path "\001" substr(rest, j + 1)
                if ((path "\001" substr(rest, 1, j - 1)) in c) print line > cmt
                else print line > code
            }
        ' "$work/narrow.cmt" "$work/narrow.numbered" || io_fail "reading the comment lines apart for ${what}"
        rm -rf "$narrow.c"
        mkdir "$narrow.c" || io_fail "creating the ${what} comment scratch tree"
        narrow_write "$work/narrow.ctagged" "$narrow.c" "$what"
    fi
    narrow_write "$work/narrow.tagged" "$narrow" "$what"
    while IFS= read -r -d '' p; do
        case "$p" in */*) mkdir -p -- "$narrow/${p%/*}" || io_fail "creating the ${what} scratch tree" ;; esac
        git show "${head_sha}:${p}" > "$work/narrow.blob" || io_fail "reading ${p} at ${head_sha} for ${what}"
        : > "$narrow/$p" || io_fail "creating the ${what} scratch copy of ${p}"
        grep_rc=0
        LC_ALL=C grep -aF -f "$lf" "$work/narrow.blob" > "$narrow/$p" || grep_rc=$?
        [ "$grep_rc" -le 1 ] || io_fail "narrowing ${p} for ${what}"
    done < "$work/narrow.irr"
    narrow_ere "$pf" "$narrow" "$out" "$what"
    if [ "$read_comments_apart" -eq 1 ]; then narrow_ere "$pf" "$narrow.c" "$out.comment" "$what"; fi
}
narrow_write() {
    local tagged="$1" narrow="$2" what="$3"
    NARROW_DIR="$narrow" LC_ALL=C awk '
        {
            i = index($0, "\001")
            path = substr($0, 1, i - 1)
            if (sub(/[^\/]*$/, "", path) && path != "" && !(path in seen)) { seen[path] = 1; print ENVIRON["NARROW_DIR"] "/" path }
        }
    ' "$tagged" > "$work/narrow.dirs.txt" || io_fail "listing the ${what} scratch directories"
    LC_ALL=C tr '\n' '\0' < "$work/narrow.dirs.txt" > "$work/narrow.dirs" || io_fail "converting the ${what} scratch directory list"
    if [ -s "$work/narrow.dirs" ]; then
        xargs -0 mkdir -p < "$work/narrow.dirs" || io_fail "creating the ${what} scratch tree"
    fi
    NARROW_DIR="$narrow" LC_ALL=C awk '
        {
            i = index($0, "\001")
            path = substr($0, 1, i - 1)
            if (path != cur) { if (cur != "") close(file); cur = path; file = ENVIRON["NARROW_DIR"] "/" path }
            print substr($0, i + 1) > file
        }
        END { if (cur != "") close(file) }
    ' "$tagged" || io_fail "creating the ${what} scratch copy of a candidate"
}
narrow_ere() {
    local pf="$1" narrow="$2" out="$3" what="$4" p
    : > "$work/narrow.hits" || io_fail "creating the ${what} result file"
    grep_rc=0
    ( cd "$narrow" || exit 3
      LC_ALL=C grep -r -l --null -a -E -f "$pf" -- . ) > "$work/narrow.hits" || grep_rc=$?
    if [ "$grep_rc" -gt 1 ]; then
        echo "impacted-suites: grep failed (rc=$grep_rc) ${what} — cannot tell which suites are impacted" >&2
        exit 2
    fi
    while IFS= read -r -d '' p; do
        printf '%s\n' "${p#./}" || io_fail "reading ${what}"
    done < "$work/narrow.hits" > "$out" || io_fail "reading ${what}"
}
closure_grep() {
    if [ "$closure_narrowed" -eq 0 ]; then
        grep_narrowed "$1" "$work/srclits" "$2" "$3" ':(glob)**/*.sh'
        closure_narrowed=1
        return 0
    fi
    : > "$2" || io_fail "creating the ${3} hit list"
    [ ! -s "$work/narrow.cand" ] || narrow_ere "$1" "$work/narrow.d" "$2" "$3"
}
while [ -s "$front" ]; do
    closure_narrowed=0
    : > "$work/srcpats"
    : > "$work/asgpats"
    : > "$work/asgshort" || io_fail "resetting the short-name assignment patterns"
    : > "$work/hit.asgshort" || io_fail "resetting the short-name assignment hits"
    : > "$work/dirpats"
    : > "$work/srclits"
    : > "$work/importkeys" || io_fail "resetting import keys"
    while IFS= read -r f; do
        name="${f##*/}"
        if ! short_bare_name "$f"; then
            printf '%s\n' "$name" >> "$work/importkeys" || io_fail "writing an import key"
        fi
        case "$name" in
            *.py|*.js|*.mjs|*.cjs|*.ts) printf '%s\n' "${name%.*}" >> "$work/importkeys" || io_fail "writing an extensionless import key" ;;
        esac
        printf '/%s\n' "$f" >> "$work/importkeys" || io_fail "writing a full-path import key"
        case "$name" in
            *.js|*.mjs|*.cjs|*.ts|*.mts|*.cts|*.jsx|*.tsx) ;;
            *)
                if ! short_bare_name "$f"; then printf '~%s\n' "$name" >> "$work/importkeys" || io_fail "writing a relative import key"; fi
                case "$name" in *.py) printf '~%s\n' "${name%.*}" >> "$work/importkeys" || io_fail "writing a relative extensionless import key" ;; esac ;;
        esac
        case "$name" in
            *.js|*.mjs|*.cjs|*.ts|*.mts|*.cts|*.jsx|*.tsx)
                printf '/%s\n' "${f%.*}" >> "$work/importkeys" || io_fail "writing a full-path extensionless import key"
                case "/$f" in
                    */src/*)
                        src_root="/$f"; src_root="${src_root%%/src/*}"; src_rest="${f#"${src_root#/}"}"; src_rest="${src_rest#/}"
                        src_rest="${src_rest#src/}"; src_rest="${src_rest%.*}"
                        for built in dist build lib; do
                            printf '%s/%s/%s\n' "$src_root" "$built" "$src_rest" >> "$work/importkeys" || io_fail "writing a built-output import key"
                            case "/$src_rest" in
                                */index) src_dir="${src_rest%index}"; src_dir="${src_dir%/}"; printf '%s/%s%s\n' "$src_root" "$built" "${src_dir:+/$src_dir}" >> "$work/importkeys" || io_fail "writing a built-output directory key" ;;
                            esac
                        done ;;
                esac
                case "${name%.*}" in
                    index) if [ "${f#*/}" != "$f" ]; then printf '/%s\n' "${f%/*}" >> "$work/importkeys" || io_fail "writing a directory import key"; fi ;;
                esac ;;
        esac
        if [ "$name" = __init__.py ]; then
            parent="${f%/*}"
            printf '%s\n' "${parent##*/}" >> "$work/importkeys" || io_fail "writing a package import key"
        fi
        file_literal "$f" src
        lit=$REPLY
        printf '%s\n' "$lit" >> "$work/srclits" || io_fail "writing a source-edge literal"
        case "$lit" in
            /*) src_pre='[^#]*'; dir_pre='[^[:space:]]*' ;;
            *) src_pre='([^#]*[^A-Za-z0-9_.-])?'; dir_pre='([^[:space:]]*/)?' ;;
        esac
        { printf '%s(source|\\.)[[:space:]]%s' "$src_lead" "$src_pre"; needle_tail_ere "$lit"; printf '\n'; } >> "$work/srcpats" || io_fail "writing a source-edge pattern"
        asg_dest="$work/asgpats"
        if short_bare_name "$f"; then asg_dest="$work/asgshort"; fi
        { printf '^[[:space:]]*(export[[:space:]]+|local[[:space:]]+|readonly[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*\\+?=.*'; needle_ere "$lit"; printf '\n'; } >> "$asg_dest" || io_fail "writing an assignment pattern"
        { printf 'shellcheck[[:space:]]+source=%s' "$dir_pre"; needle_tail_ere "$lit"; printf '\n'; } >> "$work/dirpats" || io_fail "writing a directive pattern"
        bare_source_ere "$f" "$work/srclits" >> "$work/srcpats" || io_fail "writing a bare source-edge pattern"
    done < "$front"
    closure_grep "$work/srcpats" "$work/hit.src" "walking the source closure"
    closure_grep "$work/dirpats" "$work/hit.dir" "reading shellcheck source directives"
    closure_grep "$work/asgpats" "$work/hit.asg" "reading variable assignments"
    if [ -s "$work/asgshort" ]; then
        closure_grep "$work/asgshort" "$work/hit.asgshort" "reading short-name assignments"
    fi
    awk -F '|' 'NR == FNR { keys[$0] = 1; next } $1 in keys { sub(/^[^|]*\|/, ""); print }' \
        "$work/importkeys" "$work/import-edges" > "$work/hit.import" || io_fail "walking the import closure"
    grep_rc=0
    grep -Fx -f "$suites" "$work/hit.import" >> "$found" || grep_rc=$?
    [ "$grep_rc" -le 1 ] || io_fail "selecting importing suites"
    cat "$work/hit.src" "$work/hit.dir" "$work/hit.import" > "$work/src.out" || io_fail "merging source-closure hits"
    if [ -s "$work/hit.asg" ] && [ -s "$varsrc" ]; then
        grep_rc=0
        grep -Fx -f "$varsrc" "$work/hit.asg" > "$work/hit.asg.src" || grep_rc=$?
        [ "$grep_rc" -le 1 ] || io_fail "intersecting variable sourcers"
        asg_keeps_edges "$work/hit.asg.src" >> "$work/src.out" || io_fail "recording the variable sourcers"
    fi
    if [ -s "$work/hit.asgshort" ]; then
        short_re=$(tr '\n' '|' < "$work/asgshort") || io_fail "joining the short-name patterns"
        short_re="${short_re%|}"
        short_var_sourced_awk > "$work/short.awk" || io_fail "writing the short-name sourcer program"
        read_blobs "$work/hit.asgshort" "$work/short.d"
        if [ "${#blob_args[@]}" -gt 0 ]; then
            ( cd "$work/short.d" || exit 3
              SHORT_RE="$short_re" awk -v rev="$head_sha" -f "$work/short.awk" "$work/short.d.req" "${blob_args[@]}" ) >> "$work/src.out" || io_fail "reading the short-name sourcers"
        fi
    fi
    : > "$work/next"
    while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        case "$seen_set" in *$'\n'"$hit"$'\n'*) continue ;; esac
        printf '%s\n' "$hit" >> "$seen" || io_fail "growing the source closure"
        seen_set="$seen_set$hit"$'\n'
        printf '%s\n' "$hit" >> "$work/next" || io_fail "growing the source closure"
        file_literal "$hit"; add_needle "$REPLY"
        add_stem_needle "$hit"
    done < "$work/src.out"
    cp "$work/next" "$front" || io_fail "advancing the source closure"
done

while IFS= read -r f; do
    [ -n "$f" ] || continue
    : > "$work/content" || io_fail "resetting the content-rule scratch file"
    for rev in "$head_sha" "$mb"; do
        git ls-tree --name-only "$rev" -- "$f" > "$work/lstree" || io_fail "probing ${f} at ${rev} for the content rules"
        if [ -s "$work/lstree" ]; then
            git show "${rev}:${f}" >> "$work/content" || io_fail "reading ${f} at ${rev} for the content rules"
        fi
    done
    LC_ALL=C sed -e ':a' -e '/\\$/N' -e 's/\\\n//' -e 'ta' "$work/content" \
        | LC_ALL=C sed -e "s/\\\$\\([\"']\\)/\\1/g" -e "s/[\"'\\\\]//g" > "$work/content.norm" \
        || io_fail "normalising ${f} for the content rules"
    cat "$work/content.norm" >> "$work/content" || io_fail "appending the normalised text of ${f}"
    while IFS='|' read -r re rule_suite; do
        [ -n "$re" ] || continue
        cgrep_rc=0
        grep -Eiq -- "$re" "$work/content" || cgrep_rc=$?
        if [ "$cgrep_rc" -gt 1 ]; then
            echo "impacted-suites: content-rule grep failed (rc=$cgrep_rc) on ${f} — cannot tell which suites are impacted" >&2
            exit 2
        fi
        if [ "$cgrep_rc" -eq 0 ]; then
            case "$suites_set" in
                *$'\n'"$rule_suite"$'\n'*) printf '%s\n' "$rule_suite" >> "$found" || io_fail "recording a content-rule suite" ;;
            esac
        fi
    done < "$work/content-rules"
done < "$work/changed"

while IFS= read -r f; do
    [ -n "$f" ] || continue
    vetoed=$'\n'
    while read -r glob rule_suite; do
        case "$glob" in !*) ;; *) continue ;; esac
        glob="${glob#!}"
        subject="$f"
        case "$glob" in */*) ;; *) subject="${f##*/}" ;; esac
        # shellcheck disable=SC2254
        case "$subject" in
            $glob) vetoed="$vetoed$rule_suite"$'\n' ;;
        esac
    done < "$work/scan-roots"
    while read -r glob rule_suite; do
        [ -n "$glob" ] || continue
        case "$glob" in !*) continue ;; esac
        # shellcheck disable=SC2254
        case "$f" in
            $glob) case "$suites_set" in
                       *$'\n'"$rule_suite"$'\n'*)
                           case "$vetoed" in
                               *$'\n'"$rule_suite"$'\n'*) ;;
                               *) printf '%s\n' "$rule_suite" >> "$found" || io_fail "recording a scan-root suite" ;;
                           esac ;;
                   esac ;;
        esac
    done < "$work/scan-roots"
done < "$work/changed"

while IFS=$'\t' read -r ti_suite ti_re ti_mode; do
    ti_rc=0
    ti_scan="$work/changed"
    [ "$ti_mode" != added ] || ti_scan="$2"
    grep -Eq -- "$ti_re" "$ti_scan" || ti_rc=$?
    if [ "$ti_rc" -eq 0 ]; then
        case "$suites_set" in
            *$'\n'"$ti_suite"$'\n'*) printf '%s\n' "$ti_suite" >> "$found" || io_fail "recording a tree-invariant suite" ;;
        esac
    fi
done < "$work/tree-invariants"

mt_suite=scripts/evidence/test-mutate-targets
mt_suite="${mt_suite}.sh"
case "$suites_set" in
    *$'\n'"$mt_suite"$'\n'*)
        mt_rc=0
        git grep -h '^# mutate:' "$head_sha" -- scripts/evidence/drivers/ > "$work/mt-raw" || mt_rc=$?
        [ "$mt_rc" -le 1 ] || io_fail "listing the mutation targets"
        mt_rc=0
        sed -E 's/^# mutate:[[:space:]]*//; s/:.*$//' "$work/mt-raw" | grep -v '^$' > "$work/mt-paths" || mt_rc=$?
        [ "$mt_rc" -le 1 ] || io_fail "listing the mutation target paths"
        mt_rc=0
        grep -q '^scripts/evidence/drivers/' "$work/changed" || { [ -s "$work/mt-paths" ] && grep -qxF -f "$work/mt-paths" "$work/changed"; } || mt_rc=$?
        [ "$mt_rc" -le 1 ] || io_fail "matching the mutation targets"
        [ "$mt_rc" -ne 0 ] || printf '%s\n' "$mt_suite" >> "$found" || io_fail "recording the mutation target suite"
        ;;
esac

closure_suite=scripts/cr/test-cr-guarded-closure
closure_suite="${closure_suite}.sh"
case "$suites_set" in *$'\n'"$closure_suite"$'\n'*) closure_listed=1 ;; *) closure_listed=0 ;; esac
if [ "$closure_listed" -eq 1 ]; then
    if [ ! -s "$work/guarded" ]; then
        printf '%s\n' "$closure_suite" >> "$found" || io_fail "recording the closure suite"
    else
        : > "$work/guarded-specs"
        : > "$work/cg-pats"
        : > "$work/cg-lits"
        while IFS= read -r g; do
            printf ':(top)%s\n' "$g" >> "$work/guarded-specs" || io_fail "writing the guarded pathspecs"
        done < "$work/guarded"
        cg_hit=0
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            while IFS= read -r g; do
                case "$f" in "$g"|"$g"/*) cg_hit=1; break ;; esac
            done < "$work/guarded"
            [ "$cg_hit" -eq 0 ] || break
            file_literal "$f" cg
            cg_lit=$REPLY
            { needle_ere "$cg_lit"; printf '\n'; } >> "$work/cg-pats" || io_fail "writing a guarded-closure needle"
            printf '%s\n' "$cg_lit" >> "$work/cg-lits" || io_fail "writing a guarded-closure literal"
        done < "$work/changed"
        if [ "$cg_hit" -eq 0 ] && [ -s "$work/cg-pats" ]; then
            cg_specs=$(tr '\n' ' ' < "$work/guarded-specs") || io_fail "converting the guarded pathspecs"
            # shellcheck disable=SC2086  # one pathspec per line, split on purpose
            grep_narrowed "$work/cg-pats" "$work/cg-lits" "$work/cg.out" "searching the guarded files for the changed files" $cg_specs ':(exclude,glob)**/test-*' ':(exclude,glob)**/*.test.*'
            [ ! -s "$work/cg.out" ] || cg_hit=1
        fi
        if [ "$cg_hit" -eq 1 ]; then printf '%s\n' "$closure_suite" >> "$found" || io_fail "recording the closure suite"; fi
    fi
fi

if [ -s "$pats" ]; then
    read_comments_apart=1
    grep_narrowed "$pats" "$lits" "$work/grep.out" "searching the suites for the changed files" \
        ':(glob)**/test-*.sh' ':(glob)**/*.test.mjs' ':(glob)**/*.test.js' ':(glob)**/*.test.ts'
    read_comments_apart=0
    cat "$work/grep.out" >> "$found" || io_fail "reading the search result"
    if [ "$plan" -eq 0 ] && [ "$check" -eq 0 ] && { [ "$shell_only" -eq 1 ] || [ "$selector_miss" -eq 1 ] || [ -n "$paths_file" ]; }; then
        cat "$work/grep.out.comment" >> "$found" || io_fail "reading the comment search result"
    fi
else
    : > "$work/grep.out.comment" || io_fail "creating the comment hit list"
fi

if [ -s "$2" ]; then
    for ts_rev in "$mb" "$head_sha"; do
        : > "$work/treescan.out" || io_fail "creating the tree-scan list"
        ts_rc=0
        git grep -z -l -E '^# selector: tree-scan$' "$ts_rev" -- \
            ':(glob)**/test-*.sh' > "$work/treescan.out" || ts_rc=$?
        if [ "$ts_rc" -gt 1 ]; then
            echo "impacted-suites: git grep failed (rc=$ts_rc) — cannot tell which tree-scan suites exist" >&2
            exit 2
        fi
        LC_ALL=C tr '\0' '\n' < "$work/treescan.out" | sed "s/^${ts_rev}://" > "$work/treescan.paths" || io_fail "reading the tree-scan list"
        LC_ALL=C grep -vx '' "$work/treescan.paths" | LC_ALL=C grep -Fxf "$work/tree" >> "$found"
        ts_st=("${PIPESTATUS[@]}")
        { [ "${ts_st[0]}" -le 1 ] && [ "${ts_st[1]}" -le 1 ]; } || io_fail "recording the tree-scan suites"
    done
fi

impacted="$work/impacted"
if [ "$shell_only" -eq 1 ]; then
    : > "$work/shell" || io_fail "creating the shell-suite list"
    grep_rc=0
    grep -E '(^|/)test-[^/]*\.sh$' "$found" > "$work/shell" || grep_rc=$?
    [ "$grep_rc" -le 1 ] || io_fail "filtering to shell suites"
    sort -u "$work/shell" > "$impacted" || io_fail "sorting the impacted list"
else
    sort -u "$found" > "$impacted" || io_fail "sorting the impacted list"
fi
: > "$work/dropped" || io_fail "creating the dropped-suite list"
grep_rc=0
grep -Fvx -f "$impacted" "$work/grep.out.comment" > "$work/dropped" || grep_rc=$?
[ "$grep_rc" -le 1 ] || io_fail "counting the comment-only suites"
if [ "$shell_only" -eq 1 ]; then
    grep_rc=0
    grep -E '(^|/)test-[^/]*\.sh$' "$work/dropped" > "$work/dropped.sh" || grep_rc=$?
    [ "$grep_rc" -le 1 ] || io_fail "counting the comment-only shell suites"
    mv "$work/dropped.sh" "$work/dropped" || io_fail "counting the comment-only shell suites"
fi
dropped_comment_only=$(sort -u "$work/dropped" | wc -l | tr -d ' ') || io_fail "counting the comment-only suites"

}

if [ -n "$paths_file" ]; then
    load_set "$work/tree"
    tree_set=$REPLY
    while IFS= read -r query || [ -n "$query" ]; do
        [ -n "$query" ] || continue
        case "$query" in *$'\t'*) echo "impacted-suites.sh: batch paths cannot contain tabs" >&2; exit 2 ;; esac
        printf '%s\n' "$query" > "$work/query" || io_fail "writing a batch query"
        : > "$work/query.shape" || io_fail "resetting a batch shape"
        case "$tree_set" in
            *$'\n'"$query"$'\n'*) ;;
            *) printf '%s\n' "$query" > "$work/query.shape" || io_fail "writing a batch shape" ;;
        esac
        select_changed "$work/query" "$work/query.shape"
        if [ -s "$impacted" ]; then
            while IFS= read -r suite; do
                printf '%s\t%s\n' "$query" "$suite" || io_fail "writing batch results"
            done < "$impacted"
        else
            printf '%s\t\n' "$query" || io_fail "writing an empty batch result"
        fi
    done < "$paths_file" # read-sink-ok: explicit operator-selected query input; regular/readable/non-symlink checked, parsed only as literal paths
    exit 0
fi

if ! tree_shape=$(git diff -z --diff-filter=ADT --name-only --no-renames "$mb" "$head_sha" | LC_ALL=C tr '\0' '\n'); then
    echo "impacted-suites.sh: git diff ${mb}..${head_sha} failed" >&2; exit 2
fi
printf '%s' "$tree_shape" > "$work/diff.shape" || io_fail "writing the tree-shape list"
printf '%s\n' "$changed" > "$work/diff.changed" || io_fail "writing the diff list"
memo_sum() {
    if command -v sha256sum >/dev/null 2>&1; then sha256sum | cut -d ' ' -f 1
    elif command -v shasum >/dev/null 2>&1; then shasum -a 256 | cut -d ' ' -f 1
    else return 1
    fi
}
memo_open() {
    memo_file=""
    [ "${HIMMEL_IMPACTED_MEMO:-1}" != 0 ] || return 1
    [ "$check" -eq 0 ] && [ "$record" -eq 0 ] && [ "$selector_miss" -eq 0 ] && [ -z "$paths_file" ] || return 1
    [ "$plan" -eq 0 ] || [ "$shell_only" -eq 0 ] || return 1
    local lid ah gc key
    case "$mb$head_sha" in *[!0-9a-f]*) return 1 ;; esac
    [ "${#mb}" -eq "${#head_sha}" ] || return 1
    lid=$(lister_id 2>/dev/null) || return 1  # swallow-ok: a lister id that cannot be computed bypasses the memo and the selection runs uncached
    [ -n "$lid" ] || return 1
    ah=$(git hash-object --no-filters -- "$is_dir/anchor-handoff.sh" 2>/dev/null) || return 1  # swallow-ok: rc checked, a failed hash bypasses the memo
    [ -n "$ah" ] || return 1
    key=$(printf 'mb=%s\nhead=%s\nlister=%s\nanchor=%s\npaths=-\nshell=%s\n' "$mb" "$head_sha" "$lid" "$ah" "$shell_only" | git hash-object --stdin) || return 1
    gc=$(git rev-parse --git-common-dir 2>/dev/null) || return 1  # swallow-ok: rc checked, no git dir bypasses the memo
    case "$gc" in /*) ;; *) gc="$top/$gc" ;; esac
    memo_dir="$gc/impacted-memo"
    if [ -L "$memo_dir" ] || { [ -e "$memo_dir" ] && [ ! -d "$memo_dir" ]; }; then return 1; fi
    mkdir -p "$memo_dir" 2>/dev/null && chmod 700 "$memo_dir" 2>/dev/null || return 1
    memo_file="$memo_dir/$key"
    [ ! -L "$memo_file" ] || { memo_file=""; return 1; }
}
memo_read() {
    local h1 h2 h3 h4 h5 want_lines want_sum got_dropped body_sum body_lines
    [ -f "$memo_file" ] || return 1
    { IFS= read -r h1 && IFS= read -r h2 && IFS= read -r h3 && IFS= read -r h4 && IFS= read -r h5; } < "$memo_file" || return 1
    [ "$h1" = "impacted-memo v1" ] && [ "$h5" = "---" ] || return 1
    want_lines="${h2#lines }"; want_sum="${h3#sha256 }"; got_dropped="${h4#dropped }"
    [ "$h2" != "$want_lines" ] && [ "$h3" != "$want_sum" ] && [ "$h4" != "$got_dropped" ] || return 1
    case "$want_lines$got_dropped" in ''|*[!0-9]*) return 1 ;; esac
    tail -n +6 "$memo_file" > "$work/memo.body" 2>/dev/null || return 1
    body_lines=$(wc -l < "$work/memo.body" | tr -d ' ')
    [ "$body_lines" = "$want_lines" ] || return 1
    body_sum=$({ printf 'dropped %s\n' "$got_dropped"; cat "$work/memo.body"; } | memo_sum) || return 1
    [ "$body_sum" = "$want_sum" ] || return 1
    cp "$work/memo.body" "$impacted" || return 1
    dropped_comment_only="$got_dropped"
}
memo_write() {
    local tmp sum
    [ -n "$memo_file" ] || return 0
    sum=$({ printf 'dropped %s\n' "$dropped_comment_only"; cat "$impacted"; } | memo_sum) || return 0
    tmp=$(mktemp "$memo_dir/.tmp.XXXXXX" 2>/dev/null) || return 0  # prim-ok: the memo entry must be renamed inside its own directory; swallow-ok: no temp file means no memo write
    if printf 'impacted-memo v1\nlines %s\nsha256 %s\ndropped %s\n---\n' "$(wc -l < "$impacted" | tr -d ' ')" "$sum" "$dropped_comment_only" > "$tmp" \
       && cat "$impacted" >> "$tmp" && mv -f -- "$tmp" "$memo_file"; then
        return 0
    fi
    rm -f -- "$tmp"
    return 0
}
drop_base_deleted() {
    local ref tip ref_mb s
    [ -r "$is_dir/../lib/review-default-base.sh" ] || return 0
    # shellcheck source=scripts/lib/review-default-base.sh
    # shellcheck disable=SC1091
    . "$is_dir/../lib/review-default-base.sh" || return 0
    ref=$(cr_default_base_ref) && tip=$(git rev-parse --verify --quiet "$ref^{commit}") &&
        ref_mb=$(git merge-base "$tip" "$head_sha") && [ "$ref_mb" = "$mb" ] || return 0
    if ! git diff -z --name-only -M -l0 --diff-filter=D "$mb" "$tip" | LC_ALL=C tr '\0' '\n' > "$work/base.deleted"; then
        echo "impacted-suites: cannot read ${ref#refs/remotes/}, so no suite is left out as deleted there" >&2
        return 0
    fi
    awk 'FILENAME==ARGV[1] {touched[$0]; next} FILENAME==ARGV[2] {gone[$0]; next} ($0 in gone) && !($0 in touched)' \
        "$work/diff.changed" "$work/base.deleted" "$impacted" > "$work/left.out" || return 0
    [ -s "$work/left.out" ] || return 0
    { awk 'FILENAME==ARGV[1] {out[$0]; next} !($0 in out)' "$work/left.out" "$impacted" > "$work/impacted.kept" &&
        mv -f -- "$work/impacted.kept" "$impacted"; } || io_fail "leaving out the deleted suites"
    while IFS= read -r s; do
        echo "impacted-suites: left out ${s} (deleted on ${ref#refs/remotes/}, not changed by this range)" >&2
    done < "$work/left.out"
}
if [ "$fast_local_mode" -eq 0 ] && [ "$fast_local_gate_mode" -eq 0 ]; then
    memo_file=""
    impacted="$work/impacted"
    if memo_open && memo_read; then
        :
    else
        select_changed "$work/diff.changed" "$work/diff.shape"
        [ -z "$memo_file" ] || memo_write
    fi
    [ "$shell_only" -eq 1 ] || [ "$selector_miss" -eq 1 ] || drop_base_deleted
fi
if [ "$plan" -eq 1 ] || [ "$check" -eq 1 ]; then
    echo "impacted-suites: dropped-comment-only=${dropped_comment_only}" >&2
fi

if [ "$selector_miss" -eq 1 ]; then
    miss=0
    load_set "$impacted"
    impacted_set=$REPLY
    while IFS= read -r red || [ -n "$red" ]; do
        red="${red%$'\r'}"
        [ -n "$red" ] || continue
        case "$impacted_set" in
            *$'\n'"$red"$'\n'*) ;;
            *)
                miss=1
                while IFS= read -r f; do
                    [ -n "$f" ] || continue
                    printf 'selector-miss: %s %s\n' "$red" "$f"
                done < "$work/changed" ;;
        esac
    done < "$red_file"
    exit "$miss"
fi

js_ci_refusal() {
    local cmd=""
    REPLY=""
    if ! runner_for "$1" > "$work/runner.cmd" 2>/dev/null; then # swallow-ok: a failed lookup is the refusal below; its stderr repeats it
        REPLY="CI has no runner for it: run it locally (step 3.6 names the command)"
        return 0
    fi
    IFS= read -r cmd < "$work/runner.cmd" || io_fail "reading the runner command"
    case "$1" in
        scripts/jira/live/jira-live.test.ts)
            REPLY="CI skips it (describe.skipIf: CI has no live Jira credentials): run it locally"; return 0 ;;
        scripts/telegram/transcribe-integration.test.ts)
            REPLY="CI skips it (test.skip unless WHISPER_INTEGRATION_TEST is set): run it locally"; return 0 ;;
        scripts/config-ui/tests/design-layer.test.ts)
            REPLY="CI skips it (bun reports its tests under the suites that import it, so CI writes no line for it): run it locally"; return 0 ;;
        scripts/lib/tests/*.test.mjs)
            REPLY="CI runs it only inside its shell suite, so CI writes no line for it: run it locally"; return 0 ;;
    esac
    case "$cmd" in
        *"node_modules/.bin/vitest"*|"cd marketplace/plugins/luna-mcp "*|"bash scripts/handover/chief-kit/readiness-adapter-suite.sh")
            node_suites_gate
            if [ "$REPLY" = true ]; then
                REPLY=""
            else
                REPLY="the node_suites gate is off for this diff, so CI does not run it: run it locally"
            fi ;;
    esac
    return 0
}

unset gate_value
node_suites_gate() {
    local f="$work/node-suites.gate" tools="$work/plan-tools"
    REPLY=${gate_value-}
    [ -z "${gate_value+x}" ] || return 0
    if [ ! -f "$f" ]; then
        { mkdir -p "$tools" &&
            git archive --format=tar "$mb" -- scripts/ci/pr-plan.sh scripts/ci/pr-job-gates.txt scripts/ci/impacted-selection.sh 2>/dev/null | tar -x -C "$tools" 2>/dev/null &&
            bash "$tools/scripts/ci/pr-plan.sh" "$mb" "$head_sha" 2>/dev/null < /dev/null | sed -n 's/^run_node_suites=//p' > "$f"; } || : > "$f"
    fi
    gate_value=$(cat "$f") || io_fail "reading the node_suites gate"
    REPLY=$gate_value
}

fl_trusted_base() {
    local ref
    ref=$(git symbolic-ref -q refs/remotes/origin/HEAD) || ref=refs/remotes/origin/main
    case "$ref" in refs/remotes/origin/*) ;; *) return 1 ;; esac
    fl_default_ref="$ref"
    git rev-parse --verify -q "$ref^{commit}" >/dev/null &&
        git merge-base --is-ancestor "$1" "$ref" || return 1
}

fast_local_class() {
    local out="$1" dir s rc=0
    : > "$out" || return 2
    fl_selection_mode=inactive
    git cat-file -e "$mb:scripts/ci/suite-durations.tsv" 2>/dev/null || return 0
    if ! fl_trusted_base "$mb"; then
        printf 'FAST-LOCAL UNAVAILABLE (untrusted-base-ref: git fetch origin, or base the range on origin/%s)\n' "${fl_default_ref#refs/remotes/origin/}" >&2
        return 3
    fi
    dir="$work/fl.class"
    mkdir -m 700 "$dir" || return 2
    (
        why='extracting the merge base selector'
        trap '[ "$?" -eq 0 ] || printf "FAST-LOCAL UNAVAILABLE (classifier: %s)\n" "$why" >&2; rm -rf "$dir"' EXIT
        over() { [ "$1" -ne 124 ] || why="$why: over the time limit of ${FL_SETUP}s at merge base $mb"; exit 2; }
        git archive "$mb" -- scripts/ci/impacted-selection.sh scripts/handover/suite-coverage.sh scripts/ci/run-shell-tests.sh scripts/lib/timeout-bin.sh | tar -x -C "$dir" || exit 2
        why='looking for GNU timeout'
        [ -r "$dir/scripts/lib/timeout-bin.sh" ] && . "$dir/scripts/lib/timeout-bin.sh" || exit 2
        [ -n "${_TIMEOUT_BIN:-}" ] || { echo "FAST-LOCAL UNAVAILABLE (bounded classifier needs GNU timeout)" >&2; exit 2; }
        why='suite selection, impacted-selection.sh'
        env -u IMPSEL_BASE_TOOLS -u SUITE_TIER_MODE IMPSEL_DEFAULT_REF="$fl_default_ref" TMPDIR="$dir" "$_TIMEOUT_BIN" "$FL_SETUP" bash "$dir/scripts/ci/impacted-selection.sh" "$mb" "$head_sha" > "$dir/selection" || over $?
        why='reading the selection'
        sed -n 's/^mode //p' "$dir/selection" > "$work/fl.mode"
        sed -n 's/^reason //p' "$dir/selection" > "$work/fl.reason"
        case "$(cat "$work/fl.mode")" in
            impacted) sed -n 's/^suite //p' "$dir/selection" > "$dir/selected" ;;
            full)
                why='extracting the merge base tree'
                mkdir "$dir/tree" || exit 2
                git archive "$mb" | tar -x -C "$dir/tree" || exit 2
                why='listing the full plan, run-shell-tests.sh --list'
                (cd "$dir/tree" && env -u SUITE_TIER_MODE -u SUITE_CHANGED_SINCE -u SUITE_IMPACTED_FROM_BASE -u SUITE_MANIFEST -u SUITE_REPORT_PR TMPDIR="$dir" "$_TIMEOUT_BIN" "$FL_SETUP" bash "$dir/tree/scripts/ci/run-shell-tests.sh" --list .) > "$dir/list" || over $?
                sed -n 's/^\[RUN \] //p' "$dir/list" > "$dir/selected"
                ;;
            *) why='the selector named no mode'; exit 2 ;;
        esac
        why='filtering the candidate suites'
        git show "$mb:scripts/ci/suite-durations.tsv" > "$dir/durations" || exit 2
        git show "$mb:scripts/ci/suite-tiers.tsv" > "$dir/scripts/ci/suite-tiers.tsv" || exit 2
        awk -F '\t' -v max="$FAST_LOCAL_MAX_SECS" '$2 ~ /^[0-9]+([.][0-9]+)?$/ && $2 <= max {print $1}' "$dir/durations" | LC_ALL=C sort -u > "$dir/fast" || exit 2
        awk -F '\t' '$2 == "quarantine" || $2 == "daily" {print $1}' "$dir/scripts/ci/suite-tiers.tsv" | LC_ALL=C sort -u > "$dir/quarantine" || exit 2
        env LC_ALL=C sort -u "$dir/selected" > "$dir/selected.sorted" || exit 2
        env LC_ALL=C sort -u "$work/diff.changed" > "$dir/changed" || exit 2
        LC_ALL=C comm -12 "$dir/fast" "$dir/selected.sorted" |
            LC_ALL=C comm -23 - "$dir/quarantine" |
            LC_ALL=C comm -23 - "$dir/changed" > "$dir/candidates.all" || exit 2
        if [ "${HIMMEL_FAST_LOCAL_CLOSURE:-0}" = 1 ]; then cp "$dir/candidates.all" "$dir/candidates" || exit 2; else
        awk 'FILENAME==ARGV[1] {n=split($0,p,"/"); b=p[n]; sub(/\.[^.]*$/,"",b); sub(/^test-/,"",b); sub(/\.test$/,"",b); stem[b]; next}
            {n=split($0,p,"/"); b=p[n]; sub(/\.sh$/,"",b); sub(/^test-/,"",b); if (b in stem) print}' "$dir/changed" "$dir/candidates.all" > "$dir/candidates" || exit 2
            printf '%s\n' "$FAST_LOCAL_ALWAYS" | LC_ALL=C sort -u > "$dir/always" || exit 2
            LC_ALL=C comm -12 "$dir/always" "$dir/candidates.all" | LC_ALL=C sort -u - "$dir/candidates" > "$dir/candidates.always" || exit 2
            mv "$dir/candidates.always" "$dir/candidates" || exit 2
            if [ "$(cat "$work/fl.mode")" = full ]; then
                printf '%s\n' "$FAST_LOCAL_FLOOR" | LC_ALL=C sort -u > "$dir/floor" || exit 2
                LC_ALL=C comm -12 "$dir/floor" "$dir/candidates.all" | LC_ALL=C sort -u - "$dir/candidates" > "$dir/candidates.floor" || exit 2
                mv "$dir/candidates.floor" "$dir/candidates" || exit 2
            fi
        fi
        args=()
        while IFS= read -r s; do
            case "${s##*/}" in test-*.sh) [ -n "$s" ] && args+=("$s") ;; esac
        done < "$dir/candidates"
        [ "${#args[@]}" -gt 0 ] || exit 0
        why='suite coverage, suite-coverage.sh'
        "$_TIMEOUT_BIN" "$FL_SETUP" bash "$dir/scripts/handover/suite-coverage.sh" --runner "$dir/scripts/ci/run-shell-tests.sh" --root "$dir" "${args[@]}" > "$dir/coverage" || over $?
        why='writing the fast-local list'
        sed -nE 's/^(.+): runs in PR CI \(cap [0-9]+s\)$/\1/p' "$dir/coverage" | LC_ALL=C sort -u > "$out"
    ) || rc=$?
    [ "$rc" -eq 0 ] || { : > "$out"; return 2; }
    fl_selection_mode=$(cat "$work/fl.mode")
    fl_selection_reason=$(cat "$work/fl.reason")
}

fl_sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        shasum -a 256 "$1" | awk '{print $1}'
    fi
}

fl_header() {
    awk -F '\t' -v key="$2" '$1==key {v=$2;n++} END {if(n==1) print v; else exit 1}' "$1"
}

fl_status_value() {
    awk -F '=' -v key="$2" '$1==key {v=$2;n++} END {if(n==1) print v; else exit 1}' "$1"
}

fl_rows() {
    awk -F '\t' '$1 ~ /(^|\/)test-[^\/]+\.sh$/ {print}' "$1"
}

fl_record_location() {
    local common
    common=$(git rev-parse --git-common-dir) || return 2
    common=$(cd "$common" && pwd -P) || return 2
    fl_dir="${fl_into:-$common/fast-local}"
    fl_rec="$fl_dir/$head_sha.tsv"
    fl_run_root="$fl_dir/$head_sha.d"
    fl_tree=$(git rev-parse "$head_sha^{tree}") || return 2
    fl_lister=$(lister_id) || return 2
}

fl_record_read() {
    local k want value run phase hash path stored_status record="${1:-$work/fl.record}"
    fl_read=missing
    if [ "$#" -eq 0 ]; then
        [ ! -L "$fl_dir" ] && [ ! -L "$fl_rec" ] && [ ! -L "$fl_run_root" ] || { fl_read=invalid; return 1; }
        [ -e "$fl_rec" ] || return 1
        fl_read=invalid
        if [ ! -f "$fl_rec" ] || [ ! -r "$fl_rec" ] || ! cp "$fl_rec" "$record"; then return 1; fi
    fi
    fl_read=invalid
    [ -f "$record" ] && [ -r "$record" ] || return 1
    [ "$(fl_header "$record" schema)" = 2 ] || return 1
    for k in head tree mb suites_blob lister; do
        case "$k" in head) want="$head_sha" ;; tree) want="$fl_tree" ;; mb) want="$mb" ;; suites_blob) want="$fl_blob" ;; lister) want="$fl_lister" ;; esac
        value=$(fl_header "$record" "$k") || return 1
        if [ "$value" != "$want" ]; then fl_read=stale; return 1; fi
    done
    stored_status=$(fl_header "$record" status) || return 1
    case "$stored_status" in complete|partial) ;; *) return 1 ;; esac
    run=$(fl_header "$record" run_id) || return 1
    case "$run" in ''|.|..|*[!a-zA-Z0-9._-]*) return 1 ;; esac
    for phase in P1 P2 P3; do
        hash=$(fl_header "$record" "${phase}_manifest_sha256") || return 1
        [ "$hash" != - ] || continue
        path="$fl_run_root/$run/$phase/manifest"
        [ -f "$path" ] && [ ! -L "$path" ] && [ "$(fl_sha256 "$path")" = "$hash" ] || return 1
    done
    fl_rows "$record" > "$work/fl.cached" || return 1
    if ! awk -F '\t' 'NF!=6 || seen[$1]++ || $2 !~ /^(pass|fail|flaky|timeout|skip|unrun|pre-existing-base-fail)$/ || ($2=="unrun" && $3 !~ /^(budget-exhausted|deadline|lock-wait-expired)$/) {exit 1}' "$work/fl.cached"; then return 1; fi
    if [ "$(cut -f1 "$work/fl.cached" | LC_ALL=C sort -u | git hash-object --stdin)" != "$fl_blob" ]; then return 1; fi
    while IFS=$'\t' read -r path hash; do
        case "$path:$hash" in -:-) continue ;; esac
        case "$path" in "$fl_run_root/"*) ;; *) return 1 ;; esac
        [ -f "$path" ] && [ ! -L "$path" ] && [ "$(fl_sha256 "$path")" = "$hash" ] || return 1
    done < <(cut -f5,6 "$work/fl.cached" | LC_ALL=C sort -u)
    fl_read=ok
}

fl_row_state() {
    fl_row_status="$fl_read" fl_row_detail=-
    if [ "$fl_read" = ok ]; then
        IFS=$'\t' read -r fl_row_status fl_row_detail < <(awk -F '\t' -v p="$1" '$1==p {print $2"\t"$3;exit}' "$work/fl.cached") || fl_row_status=invalid
    fi
}

fl_deferral() {
    case "$1" in
        timeout|skip|flaky|pre-existing-base-fail) return 0 ;;
        unrun) case "$2" in budget-exhausted|deadline|lock-wait-expired) return 0 ;; esac ;;
    esac
    return 1
}

fl_check_record() {
    fl_read=missing
    fl_check_warned=0
    fl_deferred=0
    [ -s "$fl_class" ] || return 0
    fl_blob=$(git hash-object --no-filters "$fl_class") || io_fail "hashing the fast-local list"
    fl_record_location || { fl_read=invalid; return 0; }
    fl_record_read || :
}

fl_check_local_verdicts() {
    local s f
    : > "$work/fl.rejected"
    while IFS= read -r s; do
        fl_row_state "$s"
        if grep -Fxq "$s" "$pass_raw" && [ "$fl_row_status" != pass ]; then
            printf 'impacted-suites: PASS NOT ACCEPTED %s (fast-local record: %s)\n' "$s" "$fl_row_status" >&2
            printf '%s\n' "$s" >> "$work/fl.rejected"
            ci_bad=1
        fi
        if grep -Fxq "$s" "$skip_raw" && ! grep -Fxq "$s" "$ruled_raw"; then
            printf 'impacted-suites: SKIP NOT ACCEPTED %s (fast-local: only a ruled SKIP; write = CI or run --fast-local)\n' "$s" >&2
            printf '%s\n' "$s" >> "$work/fl.rejected"
            ci_bad=1
        fi
    done < "$fl_class"
    if [ -s "$work/fl.rejected" ]; then
        for f in "$work/have.local" "$pass_raw" "$skip_raw"; do
            awk 'FILENAME==ARGV[1] {bad[$0];next} !($0 in bad)' "$work/fl.rejected" "$f" > "$work/fl.filtered" || io_fail "filtering rejected fast-local verdicts"
            mv "$work/fl.filtered" "$f" || io_fail "filtering rejected fast-local verdicts"
        done
    fi
}

fl_check_ci() {
    local s="$1" reason
    fl_row_state "$s"
    if fl_deferral "$fl_row_status" "$fl_row_detail"; then
        printf 'FAST-LOCAL DEFERRED %s (%s %s)\n' "$s" "$fl_row_status" "$fl_row_detail" >&2
        fl_deferred=$((fl_deferred+1))
        return 0
    fi
    reason="$fl_row_status"
    [ "$fl_row_status" != pass ] || reason='record shows pass: write = PASS'
    if [ "$FAST_LOCAL_PHASE" = enforce ]; then
        refuse_ci "$s" "fast-local: $reason; run impacted-suites.sh --fast-local $base_sha..$head_sha"
        return 1
    fi
    printf 'FAST-LOCAL WARN %s (%s)\n' "$s" "$reason" >&2
    fl_check_warned=1
}

fl_check_wiring() {
    local p pattern
    git cat-file -e "$mb:scripts/ci/suite-durations.tsv" 2>/dev/null || return 0
    for p in .pre-commit-config.yaml scripts/hooks/check-cr-before-push.sh; do
        case "$p" in .pre-commit-config.yaml) pattern='^[[:space:]]*-[[:space:]]*id:[[:space:]]*code-review-before-push([[:space:]]|$)' ;;
            *) pattern='^[[:space:]]*fast_local_prepush_gate([[:space:]]|$)' ;; esac
        if git show "$mb:$p" 2>/dev/null | grep -E "$pattern" >/dev/null &&
           ! git show "$head_sha:$p" 2>/dev/null | grep -E "$pattern" >/dev/null; then
            printf 'FAST-LOCAL WIRING REMOVED (%s): a rule change goes to the operator\n' "$p" >&2
            if [ "$FAST_LOCAL_PHASE" = enforce ]; then ci_bad=1; else fl_check_warned=1; fi
        fi
    done
}

fl_tree_clean() {
    local changed_now
    if [ "$(git rev-parse HEAD)" != "$head_sha" ]; then
        echo "FAST-LOCAL UNAVAILABLE (HEAD differs from $head_sha)" >&2
        fl_dirty_reason='head-moved'
        return 1
    fi
    changed_now=$(git status --porcelain=v1 --untracked-files=all) || { fl_dirty_reason='tree-changed'; return 1; }
    if [ -n "$changed_now" ]; then
        printf 'FAST-LOCAL tree changed:\n%s\n' "$changed_now" >&2
        fl_dirty_reason='tree-changed'
        return 1
    fi
}

fl_summary() {
    local file="$1" status reason
    status=$(fl_header "$file" status) || return 2
    reason=$(fl_header "$file" reason) || return 2
    printf 'FAST-LOCAL RECORD %s %s\n' "$status" "$reason"
    if [ "$status" = invalid ]; then printf 'FAST-LOCAL rows below are diagnostic only; no PASS or deferral stands.\n'; fi
    awk -F '\t' '$1 ~ /(^|\/)test-[^\/]+\.sh$/ {print $2, $1, $3, $5; count[$2]++} END {
        printf "FAST-LOCAL SUMMARY: pass=%d fail=%d flaky=%d timeout=%d skip=%d unrun=%d pre-existing-base-fail=%d\n", count["pass"], count["fail"], count["flaky"], count["timeout"], count["skip"], count["unrun"], count["pre-existing-base-fail"]
    }' "$file"
}

fl_result_rc() {
    if fl_rows "$1" | awk -F '\t' '$2=="fail" {found=1} END {exit !found}'; then return 1; fi
    return 0
}

fl_cpus() {
    local n
    n=1
    if command -v nproc >/dev/null && n=$(nproc); then :
    elif command -v sysctl >/dev/null && n=$(sysctl -n hw.ncpu); then :
    elif command -v getconf >/dev/null && n=$(getconf _NPROCESSORS_ONLN); then :
    else n=1; fi
    case "$n" in ''|*[!0-9]*) n=1 ;; esac
    printf '%s\n' "$n"
}

fl_fast_local_slots() {
    local n
    case "${HIMMEL_FAST_LOCAL_SLOTS:-}" in
        ''|*[!0-9]*|0*) ;;
        *)
            n="$HIMMEL_FAST_LOCAL_SLOTS"
            if [ "${#n}" -gt 2 ] || [ "$n" -gt 16 ]; then n=16; fi
            printf '%s\n' "$n"; return ;;
    esac
    if [ "${HIMMEL_TEST_FIXTURE:-0}" = 1 ]; then echo 1; return; fi
    n=$(( $(fl_cpus) / 8 ))
    [ "$n" -ge 1 ] || n=1
    [ "$n" -le 2 ] || n=2
    printf '%s\n' "$n"
}

fl_jobs() {
    local n slots
    case "${HIMMEL_WORKER:-0}:${HIMMEL_CONSOLE_LEG:-0}" in 1:*|*:1) echo 2; return ;; esac
    slots=$(fl_fast_local_slots)
    n=$(( $(fl_cpus) / (4 * slots) ))
    [ "$n" -ge 1 ] || n=1
    [ "$n" -le 4 ] || n=4
    printf '%s\n' "$n"
}

fl_head_lock_stale() {
    local pid=''
    if [ -f "$1/pid" ]; then IFS= read -r pid < "$1/pid" || pid=''; fi
    if [ -n "$pid" ]; then ! kill -0 "$pid" 2>/dev/null; return; fi
    [ -n "$(find "$1" -maxdepth 0 -mmin +1)" ]
}

fl_claim_dir() {
    local rc=0
    ( trap '' HUP INT TERM; mkdir "$1" ) 2>/dev/null || return 1
    ( trap '' HUP INT TERM; set -C; { printf '%s\n' "$$" || exit 2; } > "$1/pid" ) 2>/dev/null || rc=$?
    case "$rc" in
        0) fl_owns "$1" || rc=1 ;;
        2) ;;
        *) rc=1 ;;
    esac
    return "$rc"
}

fl_owns() {
    local pid=''
    { IFS= read -r pid < "$1/pid"; } 2>/dev/null || pid=''
    [ "$pid" = "$$" ]
}

fl_clear_stale() (
    trap '' HUP INT TERM
    if fl_head_lock_stale "$1"; then rm -rf -- "$1"; fi
    rm -f -- "$1.reclaim/pid"
    rmdir "$1.reclaim"
)

fl_head_lock_acquire() {
    local dir="$fl_lock_dir/head-$head_sha.lock" deadline=$((SECONDS + FL_LOCK_WAIT)) rc
    mkdir -p "$fl_lock_dir" || return 2
    while :; do
        [ -z "${fl_stop:-}" ] || return 75
        rc=0
        fl_claim_dir "$dir" || rc=$?
        case "$rc" in
            0) fl_head_lock="$dir"; return 0 ;;
            2) return 2 ;;
        esac
        if fl_head_lock_stale "$dir"; then
            if fl_claim_dir "$dir.reclaim"; then
                while :; do
                    fl_clear_stale "$dir" && break
                    if [ "$?" -le 128 ] || ! fl_owns "$dir.reclaim"; then break; fi
                done
                [ -e "$dir" ] || continue
            elif [ -n "$(find "$dir.reclaim" -maxdepth 0 -mmin +1)" ] && fl_head_lock_stale "$dir.reclaim"; then
                find "$dir.reclaim/pid" -mmin +1 -delete
                rmdir "$dir.reclaim"
            fi
        fi
        [ "$SECONDS" -lt "$deadline" ] || return 75
        sleep 1
    done
}

fl_head_lock_release() {
    local pid=''
    [ -n "${fl_head_lock:-}" ] || return 0
    if [ -f "$fl_head_lock/pid" ]; then IFS= read -r pid < "$fl_head_lock/pid" || pid=''; fi
    if [ -z "$pid" ] || [ "$pid" = "$$" ]; then rm -rf -- "$fl_head_lock"; fi
    fl_head_lock=""
}

fl_mutex_acquire() {
    local HIMMEL_SUITE_SEMAPHORE_DIR="$fl_lock_dir" HIMMEL_SUITE_SLOTS SUITE_LOCK_WAIT="$FL_LOCK_WAIT" rc=0 started=$SECONDS
    HIMMEL_SUITE_SLOTS=$(fl_fast_local_slots)
    export -n HIMMEL_SUITE_SEMAPHORE_DIR HIMMEL_SUITE_SLOTS SUITE_LOCK_WAIT
    trap 'fl_mutex_release; own_tree_done "$work" 0 "${work%/*}"' EXIT
    fl_stop=''
    trap 'fl_stop=129' HUP
    trap 'fl_stop=130' INT
    trap 'fl_stop=143' TERM
    rc=0
    fl_head_lock_acquire || rc=$?
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    [ -z "$fl_stop" ] || exit "$fl_stop"
    if [ "$rc" -ne 0 ]; then
        trap 'own_tree_done "$work" 0 "${work%/*}"' EXIT
        trap - HUP INT TERM
        return "$rc"
    fi
    SUITE_LOCK_WAIT=$((FL_LOCK_WAIT - (SECONDS - started)))
    [ "$SUITE_LOCK_WAIT" -ge 1 ] || SUITE_LOCK_WAIT=1
    [ -n "$fl_from_run" ] || suite_sem_acquire_ranked fast-local "bash $is_dir/impacted-suites.sh --fast-local $base_sha..$head_sha" "$fl_rank" || rc=$?
    if [ "$rc" -ne 0 ]; then
        fl_head_lock_release
        trap 'own_tree_done "$work" 0 "${work%/*}"' EXIT
        trap - HUP INT TERM
    fi
    return "$rc"
}

fl_mutex_release() {
    suite_sem_release
    fl_head_lock_release
}

fl_resolve_rank() {
    local branch keys record out='' lister
    fl_rank=9; fl_rank_source=default
    if [ -n "${HIMMEL_TRACK_RANK:-}" ]; then
        case "$HIMMEL_TRACK_RANK" in
            [0-9]) fl_rank="$HIMMEL_TRACK_RANK"; fl_rank_source='env'; return 0 ;;
            *) printf 'WARN fast-local: HIMMEL_TRACK_RANK=%s is not a single digit 0-9; ignoring it\n' "$HIMMEL_TRACK_RANK" >&2 ;;
        esac
    fi
    branch=$(git symbolic-ref --short -q HEAD 2>/dev/null) || branch='' # swallow-ok: a detached HEAD has no branch key, so the rank is the default
    keys=$(printf '%s\n' "$branch" | grep -oiE '[A-Za-z][A-Za-z0-9]*-[0-9]+' | tr '[:lower:]' '[:upper:]' | tr '\n' ' ') || keys=''
    [ -n "$keys" ] || return 0
    record=''
    if [ "${HIMMEL_TEST_FIXTURE:-0}" = 1 ]; then
        record="${FL_RANK_RECORD:-}"
    else
        [ -f "$is_dir/../handover/chief-kit/priority.sh" ] || return 0
        record=$(bash "$is_dir/../handover/chief-kit/priority.sh" path 2>/dev/null) || record='' # swallow-ok: an unreadable record falls back to the default rank
    fi
    [ -n "$record" ] || return 0
    lister="$is_dir/../handover/chief-kit/fill_order.py"
    [ -f "$lister" ] || return 0
    out=$(python3 -I -c '
import importlib.util, sys
spec = importlib.util.spec_from_file_location("fill_order", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
order = mod.load(sys.argv[2])
if order.state not in ("ok", "stale"):
    sys.exit(0)
for key in sys.argv[3].split():
    if key in order.rank:
        level, bucket = order.rank[key][0], order.rank[key][1]
        print(0 if level == 0 else 1 + min(bucket, 7))
        sys.exit(0)
print(9)
' "$lister" "$record" "$keys" 2>/dev/null) || out=''
    case "$out" in
        [0-9]) fl_rank="$out"; fl_rank_source=fill-order ;;
    esac
    return 0
}

fl_lock_outcome=''; fl_lock_acquire_rc=0; fl_lock_hold_start=''; fl_lock_written=0
fl_lock_run_status=''; fl_lock_run_reason=''
fl_lock_telemetry() {
    local path state host hold='null' wait_s status_arg='null' reason_arg='null'
    [ "$fl_lock_written" -eq 0 ] || return 0
    fl_lock_written=1
    path="${HIMMEL_FAST_LOCAL_TELEMETRY:-}"
    if [ -z "$path" ]; then
        [ "${HIMMEL_TEST_FIXTURE:-0}" != 1 ] || return 0
        state="${fl_state_dir:-$HOME/.himmel/state}"
        path="$state/fast-local-gate.jsonl"
    fi
    [ ! -L "$path" ] || return 0
    mkdir -p "$(dirname "$path")" 2>/dev/null || return 0
    host=$(hostname 2>/dev/null) || host=unknown # swallow-ok: the host is a label on a best-effort telemetry line
    if [ -n "$fl_lock_hold_start" ]; then hold=$((SECONDS - fl_lock_hold_start)); fi
    wait_s="${SUITE_SEM_WAITED:-0}"
    case "$wait_s" in ''|*[!0-9]*) wait_s=0 ;; esac
    if [ "$fl_lock_outcome" = run ]; then
        status_arg="\"$fl_lock_run_status\""; reason_arg="\"$fl_lock_run_reason\""
    fi
    jq -cn --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg host "${host:-unknown}" --arg head "${head_sha:-}" \
        --arg run_id "${fl_run_id:-}" --argjson rank "${fl_rank:-9}" --arg rank_source "${fl_rank_source:-default}" \
        --arg grant "${SUITE_SEM_GRANT:-error}" --argjson acquire_rc "$fl_lock_acquire_rc" --argjson lock_wait_s "$wait_s" \
        --argjson hold_s "$hold" --arg outcome "${fl_lock_outcome:-setup-error}" \
        --argjson run_status "$status_arg" --argjson run_reason "$reason_arg" \
        '{v:1,ts:$ts,host:$host,source:"impacted-suites",kind:"fast-local-lock",head:$head,run_id:$run_id,rank:$rank,rank_source:$rank_source,grant:$grant,acquire_rc:$acquire_rc,lock_wait_s:$lock_wait_s,hold_s:$hold_s,outcome:$outcome,run_status:$run_status,run_reason:$run_reason}' \
        2>/dev/null >> "$path" || return 0
}

fl_mark() {
    local status="$1" reason="$2"
    case "$status:$fl_status" in
        invalid:*|partial:complete) fl_status="$status"; fl_reason="$reason" ;;
    esac
}

fl_write_record() {
    local tmp="$fl_dir/.$head_sha.tsv.tmp.$$" phase publish="${1:-replace}"
    if [ -s "$work/fl.retry" ]; then
        awk -F '\t' -v status="$fl_status" 'FILENAME==ARGV[1] {old[$1]=$0;next} ($1 in old) && (status=="invalid" || $2 !~ /^(pass|fail|pre-existing-base-fail)$/) {print old[$1];next} {print}' "$work/fl.retry" "$fl_row_file" > "$work/fl.retry.merged" || return 2
        mv "$work/fl.retry.merged" "$fl_row_file" || return 2
    fi
    [ ! -L "$fl_dir" ] && [ -d "$fl_dir" ] && [ ! -L "$fl_rec" ] && [ ! -d "$fl_rec" ] && [ ! -e "$tmp" ] && [ ! -L "$tmp" ] || return 2
    (
        set -C
        {
        printf 'schema\t2\nstatus\t%s\nreason\t%s\nhead\t%s\ntree\t%s\nmb\t%s\nsuites_blob\t%s\nlister\t%s\n' \
            "$fl_status" "$fl_reason" "$head_sha" "$fl_tree" "$mb" "$fl_blob" "$fl_lister"
        printf 'selection_mode\t%s\nselection_reason\t%s\njobs\t%s\nrun_id\t%s\nstarted\t%s\nfinished\t%s\n' \
            "$fl_selection_mode" "${fl_selection_reason:--}" "$fl_njobs" "$fl_run_id" "$fl_started" "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        printf 'lock_wait\t%s\nsuite_cap\t%s\nP1_budget\t%s\nP2_budget\t%s\nP3_budget\t%s\nP1_cap\t%s\nP2_cap\t%s\nP3_cap\t%s\ndeadline\t%s\n' \
            "$FL_LOCK_WAIT" "$FL_SUITE_CAP" "$FL_P1_BUDGET" "$FL_P2_BUDGET" "$FL_P3_BUDGET" "$((FL_INNER_WAIT + FL_P1_BUDGET + FL_INFLIGHT + FL_SLACK))" "$((FL_INNER_WAIT + FL_P2_BUDGET + FL_INFLIGHT + FL_SLACK))" "$((FL_INNER_WAIT + FL_P3_BUDGET + FL_INFLIGHT + FL_SLACK))" "$FL_DEADLINE"
        for phase in P1 P2 P3; do
            if [ -f "$fl_run_dir/$phase/header" ]; then
                cat "$fl_run_dir/$phase/header"
            else
                printf '%s_runner_rc\t-\n%s_canary_exit\t-\n%s_canary_verdict\t-\n%s_status\tunrun\n%s_manifest_sha256\t-\n' "$phase" "$phase" "$phase" "$phase" "$phase"
            fi
        done
        env LC_ALL=C sort -t $'\t' -k1,1 "$fl_row_file"
        } > "$tmp"
    ) || { rm -f -- "$tmp"; return 2; }
    if ! chmod 600 "$tmp"; then rm -f -- "$tmp"; return 2; fi
    fl_published_record="$fl_rec"
    if [ "$publish" = if-absent ]; then
        if ln "$tmp" "$fl_rec" 2>/dev/null; then
            rm -f -- "$tmp"
        else
            fl_published_record="$fl_run_dir/lock-wait.tsv"
            if ! mv -f -- "$tmp" "$fl_published_record"; then rm -f -- "$tmp"; return 2; fi
        fi
    elif ! mv -f -- "$tmp" "$fl_rec"; then rm -f -- "$tmp"; return 2; fi
    fl_record_written=1
}

fl_replace_rows() {
    local old="$1" new="$2"
    awk -F '\t' 'FILENAME==ARGV[1] {row[$1]=$0;next} FILENAME==ARGV[2] {row[$1]=$0} END {for (p in row) print row[p]}' "$old" "$new" | LC_ALL=C sort > "$work/fl.merged" || return 2
    mv "$work/fl.merged" "$old"
}

fl_unrun_rows() {
    local list="$1" reason="$2" s
    case "$list" in "$work/fl.todo"|"$work/fl.p2"|"$work/fl.p3") ;; *) return 2 ;; esac
    [ ! -L "$work" ] && [ -f "$list" ] && [ -r "$list" ] && [ ! -L "$list" ] || return 2
    while IFS= read -r s; do printf '%s\tunrun\t%s\t0\t-\t-\n' "$s" "$reason"; done < "$list"
}

fl_manifest_missing() {
    awk '
        FILENAME==ARGV[1] {want[$0]=1;next}
        $1=="ran" || $1=="skip" || $1=="unrun" {
            if ($0 !~ /^(ran [0-9]+|skip|unrun) /) next
            sub(/^(ran [0-9]+|skip|unrun) /,""); sub(/^\.\//,"")
            if($0 in want) seen[$0]++
        }
        END {for(p in want) {if(seen[p]>1) exit 1; if(!seen[p])print p}}' "$1" "$2"
}

fl_manifest_counts() {
    awk '
        FILENAME==ARGV[1] {want[$0]=1;next}
        $1=="ran" && $2 ~ /^[0-9]+$/ {
            rc=$2; sub(/^ran [0-9]+ /,""); sub(/^\.\//,"")
            if($0 in want) {ran++; if(rc+0!=0) red++}
        }
        $1=="unrun" {sub(/^unrun /,""); sub(/^\.\//,""); if($0 in want) unrun++}
        END {printf "%d\t%d\t%d\n",ran,red,unrun}' "$1" "$2"
}

fl_status_phase() {
    local p="$1" list="$2" exit_rc="$3" file value ran red unrun slots_busy=0
    file="$p/canary.status"
    fl_phase_status=invalid fl_phase_reason=canary-status-missing fl_phase_rc=2
    fl_inner_rc=- fl_canary_verdict=-
    [ -r "$file" ] && [ ! -L "$file" ] || return
    fl_inner_rc=$(fl_status_value "$file" runner_rc) || return
    fl_canary_verdict=$(fl_status_value "$file" verdict) || return
    [ "$(fl_status_value "$file" exit)" = "$exit_rc" ] || return
    case "$fl_canary_verdict:$exit_rc" in ok:0|fail:1) ;; *) fl_phase_reason='canary-verdict-mismatch'; return ;; esac
    for value in token_in_output env_read witness account_home runner_timeout; do
        case "$value:$(fl_status_value "$file" "$value")" in
            witness:missing)
                case "$fl_inner_rc" in 5|75) slots_busy=1 ;; *) fl_phase_reason="canary:$value"; fl_phase_rc=1; return ;; esac ;;
            token_in_output:1|env_read:1|account_home:hit)
                fl_phase_reason="canary:$value"; fl_phase_rc=1; return ;;
            env_read:gone) fl_phase_reason=canary:env_gone; fl_phase_rc=1; return ;;
            runner_timeout:1) fl_phase_reason=canary-timeout; return ;;
            token_in_output:0|env_read:0|env_read:untracked|witness:ok|account_home:ok|runner_timeout:0) ;;
            *) fl_phase_reason="canary:$value"; fl_phase_rc=1; return ;;
        esac
    done
    case "$fl_inner_rc" in
        5|75) if [ "$slots_busy" -eq 1 ]; then
                  fl_phase_reason='slots-busy'; fl_phase_rc=2
                  echo "fast-local: suite slots busy, retry" >&2; return
              fi
              fl_phase_status=partial; fl_phase_reason=lock-wait-expired; fl_phase_rc=2; return ;;
        0|1) ;;
        *) fl_phase_reason="runner-rc:$fl_inner_rc"; return ;;
    esac
    if [ ! -r "$p/manifest" ] || ! fl_manifest_missing "$list" "$p/manifest" > "$p/missing"; then
        fl_phase_reason=manifest-incomplete; return
    fi
    if [ -e "$p/fail-logs/flake-ledger.jsonl" ] || [ -L "$p/fail-logs/flake-ledger.jsonl" ]; then
        if [ -L "$p/fail-logs/flake-ledger.jsonl" ] || [ ! -r "$p/fail-logs/flake-ledger.jsonl" ] ||
           ! jq -s -e 'all(.[]; type=="object" and (.suite|type=="string"))' "$p/fail-logs/flake-ledger.jsonl" >/dev/null; then
            fl_phase_reason='flake-ledger-invalid'; return
        fi
    fi
    if [ ! -f "$p/fail-logs/.run-complete" ]; then
        if grep -E -q '^ERROR: run budget of [0-9]+s expired' "$p/canary.log"; then
            if [ -s "$p/missing" ]; then
                awk '/^ERROR: run budget of [0-9]+s expired/{found=1;next} found{sub(/^[[:space:]]+/,"");print}' "$p/canary.log" > "$p/unreached"
                while IFS= read -r value; do
                    if ! grep -Fxq "$value" "$p/unreached" && ! grep -Fxq "./$value" "$p/unreached"; then
                        fl_phase_reason=manifest-incomplete; return
                    fi
                done < "$p/missing"
            fi
            fl_phase_status=partial; fl_phase_reason='budget-exhausted'; fl_phase_rc=0; return
        fi
        fl_phase_reason='run-not-complete'; return
    fi
    if [ -s "$p/missing" ]; then
        fl_phase_reason=manifest-incomplete; return
    fi
    if ! IFS=$'\t' read -r ran red unrun < <(fl_manifest_counts "$list" "$p/manifest"); then
        fl_phase_reason=manifest-incomplete; return
    fi
    if [ "$unrun" -gt 0 ]; then fl_phase_reason='manifest-unrun-without-budget'; return; fi
    if { [ "$fl_inner_rc" -eq 1 ] && [ "$ran" -gt 0 ] && [ "$red" -eq 0 ]; } ||
       { [ "$fl_inner_rc" -eq 0 ] && [ "$red" -gt 0 ]; }; then
        fl_phase_reason='runner-manifest-mismatch'; return
    fi
    fl_phase_status=complete fl_phase_reason=- fl_phase_rc=0
}

fl_marker_paths() {
    local marker="$1" file
    shift
    for file in "$@"; do
        [ -r "$file" ] || continue
        awk -v marker="$marker " 'index($0,marker)==1 {s=substr($0,length(marker)+1); sub(/ \(.*/,"",s); print s}' "$file"
    done
}

fl_relative_paths() {
    awk -v head="${fl_log_top:-$top}/" -v base="${fl_log_base:-$fl_base_wt}/" '
        {s=$0; if(index(s,head)==1)s=substr(s,length(head)+1); else if(index(s,base)==1)s=substr(s,length(base)+1);
        sub(/^\.\//,"",s); print s}'
}

fl_retry_paths() {
    awk -v tail="$1" '
        index($0,"[RETRY] ")==1 {s=substr($0,9); if (match(s, " " tail "; re-running it once$")) print substr(s,1,RSTART-1)}' "$2"
}

fl_log_clean() {
    local r=0
    awk '/^\[LIVE-STATE\] / && !/^\[LIVE-STATE\] WARN / {f=1; next}
         /^[ \t]*FAIL:[ \t]*0[ \t\r]*$/ {next}
         /^[ \t]*(not ok|FAIL|\[FAIL\])/ {f=1}
         END{exit !f}' "$1" || r=$?
    [ "$r" -eq 1 ]
}

fl_phase_rows() {
    local p="$1" ledger="$2" s line rc state detail secs log hash safe
    case "$p" in "$fl_run_dir/P1"|"$fl_run_dir/P2"|"$fl_run_dir/P3") ;; *) return 2 ;; esac
    [ ! -L "$fl_dir" ] && [ ! -L "$fl_run_root" ] && [ ! -L "$fl_run_dir" ] && [ ! -L "$p" ] && [ -f "$p/list" ] && [ -r "$p/list" ] && [ ! -L "$p/list" ] || return 2
    fl_marker_paths CAP-ALERT "$p/canary.log" "$p/fail-logs/cap-alerts.txt" | fl_relative_paths > "$p/caps"
    fl_marker_paths '[CAP EXCEEDED]' "$p/canary.log" | fl_relative_paths > "$p/capkills" || return 2
    fl_retry_paths '(exceeded its [0-9]+s cap|failed [(]rc=[0-9]+[)])' "$p/canary.log" | fl_relative_paths > "$p/retried" || return 2
    fl_retry_paths 'exceeded its [0-9]+s cap' "$p/canary.log" | fl_relative_paths > "$p/retrycapped" || return 2
    {
        fl_marker_paths '[FLAKE]' "$p/canary.log"
        if [ -r "$p/fail-logs/flake-ledger.jsonl" ]; then jq -r '.suite // empty' "$p/fail-logs/flake-ledger.jsonl" 2>/dev/null || :; fi
    } | fl_relative_paths > "$p/flakes"
    while IFS= read -r s; do
        state=unrun detail="$fl_phase_reason" rc=- secs=0 log=- hash=-
        if [ "$fl_phase_reason" != lock-wait-expired ] && [ -r "$p/manifest" ]; then
            line=$(awk -v suite="$s" '($1=="ran"||$1=="skip"||$1=="unrun") {r=$0; sub(/^(ran [0-9]+|skip|unrun) /,""); if($0==suite || $0=="./"suite) {print r; exit}}' "$p/manifest")
            case "$line" in
                "ran "*) rc="${line#ran }"; rc="${rc%% *}"; state=fail; detail='runner-fail' ;;
                "skip "*) state=skip; detail=capability ;;
                "unrun "*) state=unrun; detail='budget-exhausted' ;;
            esac
        fi
        if [ "$rc" = 0 ]; then
            state=pass detail=-
            if grep -Fxq "$s" "$p/caps"; then
                state=timeout detail=cap-alert
            elif grep -Fxq "$s" "$p/flakes"; then
                state=flaky detail=in-pool-retry
            fi
        elif [ "$state" = fail ] && grep -Fxq "$s" "$p/flakes"; then
            state=flaky detail=in-pool-retry
        fi
        safe=$(printf '%s' "$s" | sed 's/_/_u/g; s#/#_s#g')
        if [ "${p##*/}" = P1 ] && [ "$state" = fail ] && [ "$rc" = 124 ] && [ -f "$p/fail-logs/$safe.log" ] && grep -Fxq "$s" "$p/capkills" &&
           fl_log_clean "$p/fail-logs/$safe.log" &&
           { { [ ! -e "$p/fail-logs/$safe.first.log" ] && ! grep -Fxq "$s" "$p/retried"; } ||
             { grep -Fxq "$s" "$p/retrycapped" && [ -f "$p/fail-logs/$safe.first.log" ] && fl_log_clean "$p/fail-logs/$safe.first.log"; }; }; then
            state=timeout detail=cap-kill
        fi
        case "$state" in
            fail) log="$p/fail-logs/$safe.log" ;;
            flaky) log="$p/fail-logs/$safe.flake.log" ;;
            timeout) if [ "$detail" = cap-kill ]; then log="$p/fail-logs/$safe.log"; else log="$p/fail-logs/$safe.cap-alert.log"; fi ;;
        esac
        if [ "$state" != unrun ] && [ "$state" != skip ]; then
            [ -f "$log" ] || log="$p/canary.log"
            hash=$(fl_sha256 "$log") || hash=-
        fi
        secs=$(awk -v s="$s" 'index($0,s" (") && match($0,/[0-9]+s/) {v=substr($0,RSTART,RLENGTH-1)} END{print v+0}' "$p/canary.log")
        if [ "$ledger" = 1 ] && [ "$rc" != - ]; then suite_ledger_append "$s" "$rc" "$secs"; fi
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$s" "$state" "$detail" "$secs" "$log" "$hash"
    done < "$p/list"
}

fl_run_phase() {
    local phase="$1" list="$2" jobs="$3" budget="$4" cwd="$5" runner="$6" p cap exit_rc hash=-
    case "$phase:$list" in "P1:$work/fl.todo"|"P2:$work/fl.p2"|"P3:$work/fl.p3") ;; *) return 2 ;; esac
    [ ! -L "$work" ] && [ -f "$list" ] && [ -r "$list" ] && [ ! -L "$list" ] || return 2
    p="$fl_run_dir/$phase"
    cap=$((FL_INNER_WAIT + budget + FL_INFLIGHT + FL_SLACK))
    [ ! -L "$fl_dir" ] && [ ! -L "$fl_run_root" ] && [ ! -L "$fl_run_dir" ] || return 2
    mkdir -m 700 "$p" && mkdir "$p/fail-logs" || return 2
    cp "$list" "$p/list" || return 2
    if [ -n "$fl_from_run" ]; then
        cmp -s "$list" "$fl_from_run/$phase/list" || { echo "FAST-LOCAL UNAVAILABLE (the finished run holds another list for $phase)" >&2; return 2; }
        exit_rc=$(fl_header "$fl_from_run/$phase/header" "${phase}_canary_exit") || return 2
        case "$exit_rc" in -) cap=$((FL_DEADLINE + 1)) ;; ''|*[!0-9]*) echo "FAST-LOCAL UNAVAILABLE (the finished run has no exit code for $phase)" >&2; return 2 ;; *) cap=0 ;; esac
    fi
    if [ "$((SECONDS - fl_start + cap + FL_KILL_GRACE + FL_SLACK))" -gt "$FL_DEADLINE" ]; then
        fl_phase_status=partial fl_phase_reason=deadline fl_phase_rc=2
        fl_unrun_rows "$list" deadline > "$p/rows" || return 2
        printf '%s_runner_rc\t-\n%s_canary_exit\t-\n%s_canary_verdict\t-\n%s_status\tpartial\n%s_manifest_sha256\t-\n' "$phase" "$phase" "$phase" "$phase" "$phase" > "$p/header"
        return 0
    fi
    if [ -n "$fl_from_run" ]; then
        cp -R "$fl_from_run/$phase/fail-logs/." "$p/fail-logs/" || return 2
        for hash in manifest canary.status canary.log; do
            [ ! -f "$fl_from_run/$phase/$hash" ] || cp "$fl_from_run/$phase/$hash" "$p/" || return 2
        done
        hash=-
    else
    (cd "$cwd" && exec env -u SUITE_STOP_ON_FAIL -u SUITE_IMPACTED_FROM_BASE -u SUITE_TIER_MODE -u SUITE_LOCK_DIR \
        -u SUITE_CHANGED_SINCE -u HIMMEL_SUITE_SEMAPHORE_DIR -u RST_SENTINEL_DIR -u HIMMEL_SUITE_LEDGER \
        SUITE_JOBS="$jobs" SUITE_TIMEOUT="$FL_SUITE_CAP" SUITE_RUN_BUDGET="$budget" SUITE_ROTATE=0 SUITE_LOCK_WAIT="$FL_INNER_WAIT" SUITE_LOCK_DIR="$p/scan-root.lock" \
        HOME_CANARY_TIMEOUT="$cap" HOME_CANARY_REQUIRE_WITNESS=1 HOME_CANARY_STATUS_FILE="$p/canary.status" \
        SUITE_MANIFEST="$p/manifest" FAIL_LOG_DIR="$p/fail-logs" TMPDIR="$fl_tmp" \
        bash "$top/scripts/ci/home-canary.sh" --runner "$runner" --only-list "$p/list" .) > "$p/canary.log" 2>&1 &
    fl_child=$!
    exit_rc=0
    wait "$fl_child" || exit_rc=$?
    fl_child=""
    case "$exit_rc" in 129|130|143) fl_interrupt ;; esac
    fi
    [ ! -L "$fl_dir" ] && [ ! -L "$fl_run_root" ] && [ ! -L "$fl_run_dir" ] && [ ! -L "$p" ] && [ -f "$p/list" ] && [ -r "$p/list" ] && [ ! -L "$p/list" ] || return 2
    [ ! -L "$work" ] && [ -f "$list" ] && [ -r "$list" ] && [ ! -L "$list" ] && cmp -s "$list" "$p/list" || return 2
    local artifact
    for artifact in header rows caps capkills retried retrycapped flakes missing unreached; do
        [ ! -e "$p/$artifact" ] && [ ! -L "$p/$artifact" ] || return 2
    done
    [ ! -L "$p/fail-logs" ] && [ -d "$p/fail-logs" ] && [ ! -L "$p/manifest" ] && [ ! -L "$p/canary.status" ] && [ ! -L "$p/canary.log" ] || return 2
    [ -f "$p/canary.log" ] || return 2
    for artifact in manifest canary.status; do
        if [ -e "$p/$artifact" ] && [ ! -f "$p/$artifact" ]; then return 2; fi
    done
    fl_status_phase "$p" "$p/list" "$exit_rc"
    if [ -f "$p/manifest" ]; then hash=$(fl_sha256 "$p/manifest") || hash=-; fi
    printf '%s_runner_rc\t%s\n%s_canary_exit\t%s\n%s_canary_verdict\t%s\n%s_status\t%s\n%s_manifest_sha256\t%s\n' \
        "$phase" "$fl_inner_rc" "$phase" "$exit_rc" "$phase" "$fl_canary_verdict" "$phase" "$fl_phase_status" "$phase" "$hash" > "$p/header"
    if [ "$phase" = P3 ] || [ -n "$fl_from_run" ]; then fl_phase_rows "$p" 0 > "$p/rows"; else fl_phase_rows "$p" 1 > "$p/rows"; fi
}

fl_normalize_failures() {
    local log="$1" raw="$work/fl.failure.raw" rc=0
    grep -E '^[[:space:]]*(not ok|FAIL|\[FAIL\])' "$log" > "$raw" || rc=$?
    [ "$rc" -le 1 ] || return 2
    awk -v head="${fl_log_top:-$top}" -v base="${fl_log_base:-$fl_base_wt}" -v tmp="${fl_log_tmp:-$fl_tmp}" -v home="${fl_log_home:-$fl_real_home}/himmel_tmp" '
            function rep(s,a,b, i) {if(a=="")return s; while(i=index(s,a))s=substr(s,1,i-1)b substr(s,i+length(a));return s}
            {s=rep($0,head,"<root>");s=rep(s,base,"<root>");s=rep(s,tmp,"<tmp>/");s=rep(s,home,"<tmp>/");print s}' "$raw" |
        sed -E "s#(<tmp>/|/var/folders/)[^[:space:]\"']*#<tmp>#g" |
        sed -E 's/tmp\.[A-Za-z0-9]{6,}/<tmp>/g; s/pid[ =:]*[0-9]+/pid <n>/g; s/([[:alnum:]_./-]+)\[[0-9]+\]/\1[<n>]/g; s/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.+-]+Z?/<ts>/g; s/[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?/<ts>/g; s/[0-9]{10,}/<ts>/g; s/^(\[FAIL\] .+\(rc=[0-9]+, )[0-9]+(\.[0-9]+)?s\)$/\1<dur>)/' |
        LC_ALL=C sort -u
}

fl_p2_rows() {
    local s state detail secs log hash old
    while IFS=$'\t' read -r s state detail secs log hash; do
        case "$state" in
            pass) state=flaky; detail=parallel-only ;;
            flaky) detail=isolated-retry ;;
            unrun|skip)
                old=$(awk -F '\t' -v s="$s" '$1==s {print;exit}' "$fl_row_file")
                printf '%s\n' "$old" | awk -F '\t' -v OFS='\t' -v reason="$detail" '{$3="isolation-skipped:"reason;print}'
                continue ;;
        esac
        printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$s" "$state" "$detail" "$secs" "$log" "$hash"
    done < "$fl_run_dir/P2/rows"
}

fl_p3_rows() {
    local s state detail secs log hash old oldlog difference
    while IFS=$'\t' read -r s state detail secs log hash; do
        old=$(awk -F '\t' -v s="$s" '$1==s {print;exit}' "$fl_row_file")
        oldlog=$(printf '%s\n' "$old" | cut -f5)
        detail='base-check-invalid'
        if [ "$fl_phase_status" = complete ]; then
            case "$state" in
                pass|flaky) detail='base-pass' ;;
                fail)
                    if [ ! -f "$oldlog" ] || [ ! -f "$log" ] || [ "${oldlog##*/}" = canary.log ] || [ "${log##*/}" = canary.log ]; then
                        printf '%s\n' "$old" | awk -F '\t' -v OFS='\t' '{$3="base-check-invalid";print}'
                        continue
                    fi
                    if fl_normalize_failures "$oldlog" > "$work/fl.head.fail" &&
                       fl_normalize_failures "$log" > "$work/fl.base.fail"; then
                        if [ -s "$work/fl.head.fail" ] && [ -s "$work/fl.base.fail" ]; then
                            if difference=$(LC_ALL=C comm -23 "$work/fl.head.fail" "$work/fl.base.fail"); then
                                if [ -z "$difference" ]; then
                                    printf '%s\n' "$old" | awk -F '\t' -v OFS='\t' -v base_log="$log" '{$2="pre-existing-base-fail";$3=base_log;print}'
                                    continue
                                fi
                                detail='base-differs'
                            fi
                        else detail='base-differs'; fi
                    fi ;;
            esac
        elif [ "$fl_phase_status" = partial ]; then
            case "$state" in unrun) detail="base-check-skipped:$fl_phase_reason" ;; esac
        fi
        printf '%s\n' "$old" | awk -F '\t' -v OFS='\t' -v reason="$detail" '{$3=reason;print}'
    done < "$fl_run_dir/P3/rows"
}

fl_base_refusal() {
    local text first n=0
    if ! text=$(git show "$mb:scripts/ci/run-shell-tests.sh" 2>/dev/null); then  # swallow-ok: an unreadable base runner is refused as protocol unknown
        echo base-runner-protocol-unknown; return 0
    fi
    n=$(grep -cxE 'readonly HIMMEL_SUITE_HOST_LOCK_PROTOCOL=[0-9]*' <<< "$text") || :  # swallow-ok: grep -c exits 1 on a zero count, which refuses as legacy
    first=$(grep -m1 -vE '^[[:space:]]*(#|$)' <<< "$text") || :  # swallow-ok: no code line leaves first empty, which refuses as protocol unknown
    if [ "$n" = 0 ]; then echo base-runner-legacy
    elif [ "$n" != 1 ] || [ "$first" != 'readonly HIMMEL_SUITE_HOST_LOCK_PROTOCOL=2' ]; then echo base-runner-protocol-unknown
    fi
}

fl_remove_base() {
    if git worktree list --porcelain | grep -Fx "worktree $fl_base_wt" >/dev/null; then
        git worktree remove --force "$fl_base_wt" 2>/dev/null || :
    fi
    [ ! -e "$fl_base_wt" ] || rm -rf -- "$fl_base_wt"
    worktree_prune_under . "$fl_base_wt"
}

fl_prune() {
    local p name id
    while IFS= read -r -d '' p; do
        name="${p##*/}"
        case "$name" in
            *.tsv) id="${name%.tsv}" ;;
            *.d) id="${name%.d}"; [ ! -e "$fl_dir/$id.tsv" ] || continue ;;
            .*.tsv.tmp.*) id="${name#.}"; id="${id%%.tsv.tmp.*}" ;;
            *) continue ;;
        esac
        case "$name" in .*.tsv.tmp.*) ;; *) [ "$id" != "$head_sha" ] || continue ;; esac
        case "$id" in *[!0-9a-f]*) continue ;; esac
        case "${#id}" in 40|64) ;; *) continue ;; esac
        [ ! -L "$p" ] || continue
        rm -rf -- "$p"
        case "$name" in *.tsv) [ -L "$fl_dir/$id.d" ] || rm -rf -- "$fl_dir/$id.d" ;; esac
    done < <(find "$fl_dir" -mindepth 1 -maxdepth 1 \( \( -type f -name '*.tsv' -mtime +14 \) -o \( -type d -name '*.d' -mtime +14 \) -o \( -type f -name '.*.tsv.tmp.*' -mmin +"$((FL_DEADLINE/60))" \) \) -print0)
}

fl_cleanup() {
    local end_rc=${1:-$?}
    if [ "$fl_record_written" -eq 0 ]; then
        fl_status=invalid; fl_reason=setup-error
        fl_write_record || :
    fi
    if [ "${fl_interrupt_surviving:-0}" -eq 0 ]; then
        fl_remove_base
        [ ! -d "$fl_run_tmp" ] || own_tree_done "$fl_run_tmp" "$end_rc" "$fl_head_tmp" "$fl_real_home/himmel_tmp"
    fi
    fl_mutex_release
    fl_lock_telemetry
    own_tree_done "$work" 0 "${work%/*}"
}

fl_process_running() {
    local stat
    if stat=$(ps -p "$1" -o stat=); then
        case "$stat" in ''|*Z*) return 1 ;; *) return 0 ;; esac
    fi
    kill -0 "$1" 2>/dev/null
}

fl_interrupted_guard() {
    local pid seen=0
    if [ ! -e "$fl_lock_dir/interrupted.tsv" ] && [ ! -L "$fl_lock_dir/interrupted.tsv" ]; then return 0; fi
    [ -f "$fl_lock_dir/interrupted.tsv" ] && [ -r "$fl_lock_dir/interrupted.tsv" ] && [ ! -L "$fl_lock_dir/interrupted.tsv" ] || return 2
    while IFS= read -r pid; do
        case "$pid" in ''|0|*[!0-9]*) return 2 ;; esac
        seen=1
        if fl_process_running "$pid"; then return 2; fi
    done < "$fl_lock_dir/interrupted.tsv"
    [ "$seen" -eq 1 ] || return 2
    rm -f "$fl_lock_dir/interrupted.tsv"
}

fl_interrupt_snapshot() {
    local roots="" i child parent identity found
    for (( i=0; i<${#children[@]}; i++ )); do
        if proc_tree_process_identity_matches "${children[$i]}" "${identities[$i]}"; then roots="$roots ${children[$i]}"; fi
    done
    [ -n "$roots" ] || return 0
    while IFS=' ' read -r child parent; do
        identity=$(proc_tree_process_identity "$child") || continue
        found=0
        for (( i=0; i<${#children[@]}; i++ )); do
            if [ "${children[$i]}" = "$child" ] && [ "${identities[$i]}" = "$identity" ]; then found=1; break; fi
        done
        if [ "$found" -eq 0 ]; then
            children+=("$child"); identities+=("$identity"); parents+=("$parent"); sent+=(0)
        fi
    done < <(ps -e -o pid=,ppid= | awk -v roots="$roots" '
        BEGIN {n=split(roots,a," ");for(i=1;i<=n;i++)if(a[i]!="")root[a[i]]=1}
        {parent[$1]=$2}
        END {for(p in parent) {
            q=parent[p];for(i=0;i<100 && q in parent;i++) {
                if(q in root) {print p,parent[p];break}
                if(parent[q]==q)break
                q=parent[q]
            }
        }}')
}

fl_interrupt() {
    trap '' INT TERM HUP
    printf 'FAST-LOCAL NOT PASSED (interrupted) at step: %s\n' "${fl_step:-starting}" >&2
    if [ -n "$fl_child" ]; then
        local child identity i running start=$SECONDS deadline force_at marker_tmp
        local -a children=() identities=() parents=() sent=()
        identity=$(proc_tree_process_identity "$fl_child") || identity=""
        children+=("$fl_child"); identities+=("$identity"); parents+=(0); sent+=(0)
        deadline=$((start+FL_KILL_GRACE))
        force_at=$((start+FL_KILL_GRACE/2))
        while [ "$SECONDS" -lt "$deadline" ]; do
            fl_interrupt_snapshot
            running=0
            for (( i=0; i<${#children[@]}; i++ )); do
                child="${children[$i]}"
                fl_process_running "$child" || continue
                running=1
                if ! proc_tree_process_identity_matches "$child" "${identities[$i]}"; then continue; fi
                if [ "$SECONDS" -ge "$force_at" ]; then
                    if [ "${sent[$i]}" -lt 2 ]; then kill -KILL "$child" 2>/dev/null || :; sent[i]=2; fi
                elif [ "$child" != "$fl_child" ] && [ "${parents[$i]}" != "$fl_child" ] && [ "${sent[$i]}" -eq 0 ]; then
                    kill -TERM "$child" 2>/dev/null || :
                    sent[i]=1
                fi
            done
            [ "$running" -ne 0 ] || break
            sleep 1
        done
        fl_interrupt_snapshot
        : > "$work/fl.interrupted"
        for child in "${children[@]}"; do
            if fl_process_running "$child"; then printf '%s\n' "$child" >> "$work/fl.interrupted"; fi
        done
        if [ -s "$work/fl.interrupted" ]; then
            fl_interrupt_surviving=1
            marker_tmp="$fl_lock_dir/.interrupted.$$"
            if (set -C; env LC_ALL=C sort -u "$work/fl.interrupted" > "$marker_tmp") && mv -f -- "$marker_tmp" "$fl_lock_dir/interrupted.tsv"; then
                echo 'FAST-LOCAL interrupt deadline: live descendants remain; further runs refused until they exit' >&2
            else
                (set -C; printf 'unknown\n' > "$fl_lock_dir/interrupted.tsv") || :
                echo 'FAST-LOCAL interrupt deadline: survivor record could not be written' >&2
            fi
        fi
        if ! fl_process_running "$fl_child"; then wait "$fl_child" 2>/dev/null || :; fi
    fi
    fl_status=invalid fl_reason=interrupted
    fl_lock_outcome=interrupted
    fl_write_record || :
    exit 130
}

fl_fast_local() {
    local rc=0 s existing_run final_file="$work/fl.final" todo="$work/fl.todo"
    fl_start="$fl_invocation_start"
    fl_started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    fl_step='resolving the home folder'
    fl_real_home=$(cd "$HOME" && pwd -P) || return 2
    fl_step='checking for a clean tree at the head'
    fl_tree_clean || return 2
    fl_default_ref=refs/remotes/origin/main
    fl_step='checking the merge base'
    if ! fl_trusted_base "$mb"; then
        printf 'FAST-LOCAL UNAVAILABLE (untrusted-base-ref: git fetch origin, or base the range on origin/%s)\n' "${fl_default_ref#refs/remotes/origin/}" >&2
        return 2
    fi
    fl_step='choosing the fast suites'
    fast_local_class "$fl_class" || return 2
    if [ "$fl_selection_mode" = full ]; then printf 'FAST-LOCAL SELECTION FULL (%s)\n' "$fl_selection_reason"; fi
    fl_step='preparing the record and run folders'
    fl_blob=$(git hash-object --no-filters "$fl_class") || return 2
    fl_record_location || return 2
    if [ -L "$fl_dir" ] || [ -L "$fl_rec" ] || [ -L "$fl_run_root" ] || { [ -e "$fl_dir" ] && [ ! -d "$fl_dir" ]; }; then return 2; fi
    : > "$final_file"
    cp "$fl_class" "$todo" || return 2
    umask 077
    mkdir -p "$fl_dir" "$fl_run_root" || return 2
    fl_run_id="$(date -u +%Y%m%dT%H%M%SZ)-$$"
    fl_run_dir="$fl_run_root/$fl_run_id"
    mkdir -m 700 "$fl_run_dir" || return 2
    fl_row_file="$work/fl.rows"
    cp "$final_file" "$fl_row_file"
    fl_unrun_rows "$todo" pending >> "$fl_row_file" || return 2
    fl_status=complete fl_reason=- fl_child="" fl_record_written=0
    if [ -n "$fl_from_run" ]; then
        case "$(fl_header "$fl_from_run/record" status)" in complete|partial) ;; *) echo "FAST-LOCAL UNAVAILABLE (the finished run has no complete or partial record)" >&2; return 2 ;; esac
        [ "$(fl_header "$fl_from_run/record" tree)" = "$fl_tree" ] || { echo "FAST-LOCAL UNAVAILABLE (the finished run's record names another tree, or none)" >&2; return 2; }
        [ "$(fl_header "$fl_from_run/record" mb)" = "$mb" ] || { echo "FAST-LOCAL UNAVAILABLE (the finished run's record names another merge base, or none)" >&2; return 2; }
        fl_log_top=$(fl_header "$fl_from_run/roots" top) && fl_log_base=$(fl_header "$fl_from_run/roots" base) &&
            fl_log_tmp=$(fl_header "$fl_from_run/roots" tmp) && fl_log_home=$(fl_header "$fl_from_run/roots" home) || return 2
    fi
    fl_njobs=$(fl_jobs)
    fl_lock_dir="${fl_lock_dir:-$fl_real_home/.himmel/locks/fast-local.sem}"
    fl_state_dir="${fl_state_dir:-$fl_real_home/.himmel/state}"
    case "$fl_lock_dir" in /*) ;; *) return 2 ;; esac
    fl_head_tmp="$fl_real_home/himmel_tmp/fast-local/${head_sha:0:12}"
    fl_run_tmp="$fl_head_tmp/$fl_run_id"
    fl_tmp="$fl_run_tmp/tmp"
    fl_base_wt="$fl_run_tmp/base"
    fl_step='loading the helper scripts'
    . "$is_dir/../lib/suite-semaphore.sh" || return 2
    . "$is_dir/../lib/worktree-prune-scoped.sh" || return 2
    . "$is_dir/../ci/suite-ledger.sh" || return 2
    fl_resolve_rank
    fl_step='waiting for the fast-local lock'
    fl_mutex_acquire || rc=$?
    fl_lock_acquire_rc="$rc"
    if [ "$rc" -ne 0 ]; then
        if [ "$rc" -eq 75 ]; then fl_status=partial; fl_reason=lock-wait-expired; fl_lock_outcome=expired
        else fl_status=invalid; fl_reason=mutex-error; fl_lock_outcome=mutex-error; fi
        fl_lock_telemetry
        fl_unrun_rows "$todo" "$fl_reason" > "$fl_row_file" || return 2
        fl_write_record if-absent || return 2
        fl_summary "$fl_published_record"
        return 2
    fi
    fl_lock_hold_start=$SECONDS
    fl_step='looking for survivors of an interrupted run'
    if ! fl_interrupted_guard; then
        fl_status=invalid; fl_reason='interrupted-survivors'; fl_lock_outcome=survivors
        fl_unrun_rows "$todo" "$fl_reason" > "$fl_row_file" || { fl_mutex_release; fl_lock_telemetry; return 2; }
        fl_write_record if-absent || { fl_mutex_release; fl_lock_telemetry; return 2; }
        fl_summary "$fl_published_record"
        fl_mutex_release
        fl_lock_telemetry
        return 2
    fi
    trap fl_cleanup EXIT
    trap fl_interrupt INT TERM HUP
    fl_step='checking the tree again under the lock'
    fl_prune
    if ! fl_tree_clean; then
        fl_record_written=1
        fl_lock_outcome=dirty
        rmdir "$fl_run_dir" || :
        fl_cleanup 2
        trap - EXIT
        return 2
    fi
    fl_step='reading the earlier record'
    if [ -n "$fl_from_run" ]; then
        if fl_record_read && awk -F '\t' '$2=="fail" && $3 !~ /^(base-check-(invalid|skipped:)|isolation-skipped:)/ {found=1} END {exit !found}' "$work/fl.cached"; then
            fl_record_written=1
            fl_lock_outcome=reused
            fl_summary "$work/fl.record"
            rmdir "$fl_run_dir" || :
            fl_cleanup
            trap - EXIT
            return 1
        fi
    elif fl_record_read; then
        existing_run=$(fl_header "$work/fl.record" run_id) || return 2
        awk -F '\t' -v OFS='\t' -v run="$existing_run" '$2=="fail" && $3 ~ /^(base-check-(invalid|skipped:)|isolation-skipped:)/ {$3=$3" carried_from="run;print}' "$work/fl.cached" > "$work/fl.retry" || return 2
        awk -F '\t' -v OFS='\t' -v run="$existing_run" '$2!="unrun" && $2!="timeout" && !($2=="fail" && $3 ~ /^(base-check-(invalid|skipped:)|isolation-skipped:)/) {$3=$3" carried_from="run;print}' "$work/fl.cached" > "$final_file" || return 2
        cut -f1 "$final_file" | LC_ALL=C sort > "$work/fl.final.paths" || return 2
        LC_ALL=C comm -23 "$fl_class" "$work/fl.final.paths" > "$todo" || return 2
        if [ ! -s "$todo" ]; then
            fl_record_written=1
            fl_lock_outcome=reused
            fl_summary "$work/fl.record"
            rc=0
            fl_step='reading the results, the rows and summary above say why'; fl_result_rc "$work/fl.cached" || rc=$?
            rmdir "$fl_run_dir" || :
            fl_cleanup "$rc"
            trap - EXIT
            return "$rc"
        fi
        cp "$final_file" "$fl_row_file" || return 2
        fl_unrun_rows "$todo" pending >> "$fl_row_file" || return 2
    fi
    fl_step='preparing the temp folder'
    for fl_stale in "$fl_head_tmp"/*; do
        [ -e "$fl_stale" ] && [ "$fl_stale" != "$fl_run_tmp" ] || continue
        fl_stale_base="$fl_stale"
        [ ! -d "$fl_stale/base" ] || fl_stale_base="$fl_stale/base"
        if git worktree list --porcelain | grep -Fx "worktree $fl_stale_base" >/dev/null; then
            git worktree remove --force "$fl_stale_base" 2>/dev/null || :
        fi
        fl_is=1; if command -v own_tree_is >/dev/null 2>&1; then fl_is=0; own_tree_is "$fl_stale" || fl_is=$?; fi; [ "$fl_is" != 1 ] || rm -rf -- "$fl_stale"
    done
    worktree_prune_under . "$fl_head_tmp"
    if command -v own_tree_create >/dev/null 2>&1 && mkdir -p "$fl_head_tmp"; then
        own_tree_create "$fl_run_tmp" || :
    fi
    mkdir -p "$fl_tmp" || return 2
    fl_remove_base
    if [ -s "$todo" ]; then
        fl_step='P1, the suites in parallel'
        fl_run_phase P1 "$todo" "$fl_njobs" "$FL_P1_BUDGET" "$top" "$top/scripts/ci/run-shell-tests.sh" || return 2
        fl_mark "$fl_phase_status" "$fl_phase_reason"
        rc="$fl_phase_rc"
        fl_replace_rows "$fl_row_file" "$fl_run_dir/P1/rows" || return 2
        if [ "$fl_status" != invalid ]; then
            awk -F '\t' '$2=="fail"{print $1}' "$fl_run_dir/P1/rows" > "$work/fl.p2"
            if [ -s "$work/fl.p2" ]; then
                fl_step='P2, the red suites one by one'
                fl_run_phase P2 "$work/fl.p2" 1 "$FL_P2_BUDGET" "$top" "$top/scripts/ci/run-shell-tests.sh" || return 2
                fl_mark "$fl_phase_status" "$fl_phase_reason"
                [ "$fl_phase_rc" -eq 0 ] || rc="$fl_phase_rc"
                fl_p2_rows > "$work/fl.p2.rows"
                fl_replace_rows "$fl_row_file" "$work/fl.p2.rows" || return 2
                if [ "$fl_status" != invalid ]; then
                    : > "$work/fl.p3"
                    while IFS= read -r s; do
                        if git cat-file -e "$mb:$s" 2>/dev/null; then
                            printf '%s\n' "$s" >> "$work/fl.p3"
                        else
                            awk -F '\t' -v OFS='\t' -v suite="$s" '$1==suite {$3="new-suite-fail"} {print}' "$fl_row_file" > "$work/fl.missing-base"
                            mv "$work/fl.missing-base" "$fl_row_file"
                        fi
                    done < <(awk -F '\t' '$2=="fail"{print $1}' "$fl_run_dir/P2/rows")
                    if [ -s "$work/fl.p3" ]; then
                        local refusal
                        fl_step='preparing the merge base worktree for P3'
                        refusal=$(fl_base_refusal)
                        if [ -z "$refusal" ] && if [ -n "$fl_from_run" ]; then [ -d "$fl_from_run/P3" ]; else git worktree add --detach "$fl_base_wt" "$mb" >/dev/null 2>&1; fi; then
                            fl_step='P3, the red suites on the merge base'
                            fl_run_phase P3 "$work/fl.p3" 1 "$FL_P3_BUDGET" "$fl_base_wt" "$fl_base_wt/scripts/ci/run-shell-tests.sh" || return 2
                            fl_p3_rows > "$work/fl.p3.rows"
                            fl_replace_rows "$fl_row_file" "$work/fl.p3.rows" || return 2
                            fl_remove_base
                        else
                            awk -F '\t' -v OFS='\t' -v reason="${refusal:-base-check-invalid}" '$2=="fail" && $3!="new-suite-fail" {$3=reason} {print}' "$fl_row_file" > "$work/fl.no-base"
                            mv "$work/fl.no-base" "$fl_row_file"
                        fi
                    fi
                fi
            fi
        fi
    fi
    fl_step='writing the record'
    if ! fl_tree_clean; then fl_status=invalid; fl_reason="$fl_dirty_reason"; rc=2; fi
    fl_write_record || return 2
    fl_summary "$fl_rec"
    fl_step='reading the results, the rows and summary above say why'
    if [ "$rc" -eq 0 ]; then fl_result_rc "$fl_rec" || rc=$?; fi
    fl_lock_outcome=run; fl_lock_run_status="$fl_status"; fl_lock_run_reason="$fl_reason"
    fl_cleanup "$rc"
    trap - EXIT
    return "$rc"
}

fl_gate_command() {
    local script="$is_dir/impacted-suites.sh" anchor
    if [ "$fl_gate_source" = archive-fallback ]; then
        anchor=$(git worktree list --porcelain | sed -n '1s/^worktree //p')
        if [ -n "$anchor" ]; then script="$anchor/scripts/cr/impacted-suites.sh"; fi
    fi
    printf 'command bash "%s" --fast-local %s..%s\n' "$script" "$base_sha" "$head_sha"
}

fl_gate_verdict() {
    local verdict="$1" reason="${2:-}" s status detail secs log hash deferred=""
    fl_gate_emitted=1
    if [ -n "$reason" ]; then printf 'verdict %s %s\n' "$verdict" "$reason"; else printf 'verdict %s\n' "$verdict"; fi
    if [ "$fl_gate_mismatch" -eq 1 ]; then printf 'WARN lister-mismatch (archive-fallback)\n'; fi
    if [ "$verdict:$reason" = error:lister-copy-skew ]; then
        printf 'WARN lister-copy-skew: set HIMMEL_REPO or run himmel-update\n'
    fi
    if [ "$verdict:$reason" = invalid:no-suite-ran ]; then
        if awk -F '\t' '$3=="lock-wait-expired" {found=1} END {exit !found}' "$work/fl.cached"; then
            printf 'no suite ran: suite slots were busy; rerun when slots free\n'
        else
            printf 'no suite ran: the run budget or deadline expired first; rerun\n'
        fi
    fi
    if [ "${fl_read:-}" = ok ]; then
        while IFS=$'\t' read -r s status detail secs log hash; do
            if [ "$status" = fail ]; then printf 'RED %s %s\n' "$s" "$log"; fi
            if fl_deferral "$status" "$detail"; then deferred="$deferred $s ($status $detail)"; fi
        done < "$work/fl.cached"
        if [ -n "$deferred" ]; then printf 'WARN deferred:%s\n' "$deferred"; fi
    fi
    case "$verdict" in fail|missing|stale|invalid) fl_gate_command ;; esac
    fl_telemetry prepush "$verdict" "$fl_gate_source" "$fl_gate_mismatch" "$reason"
    case "$verdict" in ok) return 0 ;; error) return 2 ;; *) return 1 ;; esac
}

fl_fast_local_gate() {
    local k expected actual stored_lister stored_blob ran snapshot="$work/fl.record"
    fl_read=missing
    fl_record_location || fl_gate_error lister-unavailable
    if [ -L "$fl_dir" ] || [ -L "$fl_rec" ] || [ -L "$fl_run_root" ]; then fl_gate_verdict invalid symlink; return $?; fi
    if [ ! -e "$fl_rec" ]; then fl_gate_verdict missing; return $?; fi
    if [ ! -f "$fl_rec" ] || [ ! -r "$fl_rec" ]; then fl_gate_error record-unreadable; fi
    cp "$fl_rec" "$snapshot" || fl_gate_error record-unreadable
    if [ "$(fl_header "$snapshot" schema)" != 2 ]; then fl_gate_verdict invalid schema; return $?; fi
    for k in head tree mb; do
        case "$k" in head) expected="$head_sha" ;; tree) expected="$fl_tree" ;; mb) expected="$mb" ;; esac
        if ! actual=$(fl_header "$snapshot" "$k"); then fl_gate_verdict invalid "$k"; return $?; fi
        if [ "$actual" != "$expected" ]; then fl_gate_verdict stale "$k"; return $?; fi
    done
    stored_lister=$(fl_header "$snapshot" lister) || { fl_gate_verdict invalid lister; return $?; }
    stored_blob=$(fl_header "$snapshot" suites_blob) || { fl_gate_verdict invalid suites_blob; return $?; }
    if [ "$(fl_header "$snapshot" reason)" = slots-busy ]; then
        echo "fast-local: suite slots busy, retry" >&2
        fl_gate_verdict invalid slots-busy; return $?
    fi
    case "$(fl_header "$snapshot" status)" in complete|partial) ;; *) fl_gate_verdict invalid status; return $? ;; esac
    if [ "$stored_lister" != "$fl_lister" ]; then
        if [ "$fl_gate_source" = anchor ]; then fl_gate_verdict stale lister; return $?; fi
        fl_gate_mismatch=1
        fl_default_ref=refs/remotes/origin/main
        fast_local_class "$fl_class" || fl_gate_error classification
        fl_blob=$(git hash-object --no-filters "$fl_class") || fl_gate_error classification
        if [ "$fl_blob" != "$stored_blob" ]; then fl_gate_verdict error lister-copy-skew; return $?; fi
        fl_lister="$stored_lister"
    else
        fl_blob="$stored_blob"
    fi
    if ! fl_record_read "$snapshot"; then fl_gate_verdict "$fl_read" "$fl_read"; return $?; fi
    if ! fl_result_rc "$work/fl.cached"; then fl_gate_verdict fail; return $?; fi
    ran=$(awk -F '\t' '$2=="unrun" {unrun=1} $2!="unrun" && $2!="skip" {ran=1} END {print (unrun && !ran) ? "none" : "some"}' "$work/fl.cached") || fl_gate_error record-unreadable
    case "$ran" in
        some) fl_gate_verdict ok ;;
        none) fl_gate_verdict invalid no-suite-ran ;;
        *) fl_gate_error record-unreadable ;;
    esac
}

fl_class="$work/fast-local"
if [ "$fast_local_gate_mode" -eq 1 ]; then
    fl_gate_rc=0
    fl_fast_local_gate || fl_gate_rc=$?
    fl_gate_exit
    trap - EXIT
    exit "$fl_gate_rc"
fi
if [ "$fast_local_mode" -eq 1 ]; then
    fl_step=starting
    fl_rc=0
    fl_fast_local || fl_rc=$?
    [ "$fl_rc" -eq 0 ] || printf 'FAST-LOCAL NOT PASSED (exit %s) at step: %s\n' "$fl_rc" "$fl_step" >&2
    exit "$fl_rc"
fi
if [ "$plan" -eq 1 ] || [ "$check" -eq 1 ]; then
    fl_default_ref=refs/remotes/origin/main
    : > "$fl_class"
    if [ "${HIMMEL_SUITES_LOCAL:-0}" = 0 ]; then
        fl_rc=0
        fast_local_class "$fl_class" || fl_rc=$?
        case "$fl_rc" in 0|3) ;; *) io_fail "classifying fast-local suites" ;; esac
    fi
fi

if [ "$plan" -eq 1 ]; then
    plan_local="$work/plan.local"
    plan_ci="$work/plan.ci"
    plan_cand="$work/plan.cand"
    plan_fast="$work/plan.fast"
    plan_all_cand="$work/plan.all.cand"
    : > "$plan_local"
    : > "$plan_ci"
    : > "$plan_cand"
    : > "$plan_fast"
    load_set "$work/diff.changed"
    changed_set=$REPLY
    while IFS= read -r s; do
        if [ "${HIMMEL_SUITES_LOCAL:-0}" != 0 ]; then
            printf 'LOCAL %s (HIMMEL_SUITES_LOCAL=1: every impacted suite runs locally)\n' "$s" >> "$plan_local" || io_fail "writing the plan"
            continue
        fi
        case "$changed_set" in *$'\n'"$s"$'\n'*)
            printf 'LOCAL %s (changed: failing-first proof required)\n' "$s" >> "$plan_local" || io_fail "writing the plan"
            continue ;;
        esac
        case "${s##*/}" in
            test-*.sh) printf '%s\n' "$s" >> "$plan_cand" || io_fail "writing the plan candidates" ;;
            *)
                js_ci_refusal "$s"; why=$REPLY
                if [ -n "$why" ]; then
                    printf 'LOCAL %s (%s)\n' "$s" "$why" >> "$plan_local" || io_fail "writing the plan"
                else
                    printf 'CI %s\n' "$s" >> "$plan_ci" || io_fail "writing the plan"
                fi ;;
        esac
    done < "$impacted"
    sort -u "$plan_cand" "$fl_class" > "$plan_all_cand" || io_fail "writing the coverage candidates"
    if [ -s "$plan_all_cand" ]; then
        plan_args=()
        while IFS= read -r s; do plan_args+=("$s"); done < "$plan_all_cand"
        cov_rc=0
        bash "$top/scripts/handover/suite-coverage.sh" "${plan_args[@]}" > "$work/plan.cov" 2> "$work/plan.cov.err" || cov_rc=$?
        case "$cov_rc" in 0|3) ;; *) io_fail "suite-coverage.sh (rc ${cov_rc}: $(head -n 1 "$work/plan.cov.err"))" ;; esac
        awk -v ci="$plan_ci" -v loc="$plan_local" '
            FILENAME == ARGV[1] { want[$0]; order[++n] = $0; next }
            {
                at = 0
                rest = $0
                while (i = index(rest, ": ")) {
                    at += i
                    k = substr($0, 1, at - 1)
                    if (k in want && !(k in why)) why[k] = substr($0, at + 2)
                    rest = substr($0, at + 1)
                }
            }
            END {
                for (j = 1; j <= n; j++) {
                    s = order[j]
                    if (index(why[s], "runs in PR CI") == 1) print "CI " s >> ci
                    else if (why[s] == "") print "LOCAL " s " (unknown: suite-coverage.sh printed no line for it)" >> loc
                    else print "LOCAL " s " (" why[s] ")" >> loc
                }
            }
        ' "$plan_cand" "$work/plan.cov" || io_fail "reading suite-coverage.sh's answer"
        awk 'FILENAME==ARGV[1] {fast[$0]=1;next} {i=index($0,": runs in PR CI"); if(i>0 && substr($0,1,i-1) in fast) print substr($0,1,i-1)}' "$fl_class" "$work/plan.cov" | sort -u > "$plan_fast" || io_fail "classifying head fast-local coverage"
    fi
    if [ "${HIMMEL_SUITES_LOCAL:-0}" = 0 ]; then
        while IFS= read -r s; do
            printf 'LOCAL-FAST %s (≤%ss hermetic, CI-selected: run with --fast-local)\n' "$s" "$FAST_LOCAL_MAX_SECS"
        done < "$plan_fast"
    fi
    sort "$plan_local" || io_fail "printing the local plan"
    sort "$plan_ci" | awk 'FILENAME==ARGV[1] {fast[$0];next} !($2 in fast)' "$plan_fast" - || io_fail "printing the CI plan"
    n_pl=$(wc -l < "$plan_local" | tr -d ' ')
    n_pc=$(wc -l < "$plan_ci" | tr -d ' ')
    printf 'impacted-suites: plan %s impacted, %s local, %s to CI, %s fast-local\n' "$(wc -l < "$impacted" | tr -d ' ')" "$n_pl" "$n_pc" "$(wc -l < "$fl_class" | tr -d ' ')"
    exit 0
fi

if [ "$check" -eq 0 ]; then
    cat "$impacted" || io_fail "listing the impacted suites"
    if [ "$shell_only" -eq 0 ]; then
        n_listed=$(wc -l < "$impacted" | tr -d ' ')
        [ "$n_listed" -le 50 ] || printf 'impacted-suites: %s suites listed; for the ones to run locally: bash scripts/cr/impacted-suites.sh --plan %q\n' "$n_listed" "$range" >&2
    fi
    exit 0
fi
[ -z "$ci_rest_into" ] || cat "$impacted" > "$ci_rest_into" || io_fail "writing the judged list"

have="$work/have"
blocked_raw="$work/blocked.raw"
ci_raw="$work/ci.raw"
skip_raw="$work/skip.raw"
pass_raw="$work/pass.raw"
ruled_raw="$work/ruled.raw"
: > "$blocked_raw"
: > "$ci_raw"
: > "$skip_raw"
: > "$pass_raw"
: > "$ruled_raw"
awk -v blockedf="$blocked_raw" -v cif="$ci_raw" -v skipf="$skip_raw" -v passf="$pass_raw" -v ruledf="$ruled_raw" '
    /^SUITE +/ {
        i = index($0, " = ")
        if (i == 0) next
        path = substr($0, 1, i - 1)
        sub(/^SUITE +/, "", path)
        sub(/ +$/, "", path)
        rest = substr($0, i + 3)
        sub(/^ +/, "", rest)
        if (path == "") next
        if (rest ~ /^CI[ \t\r]*$/) { print path > cif; next }
        if (rest !~ /^(PASS|SKIP|BLOCKED)( +.*)?$/) next
        verdict = rest
        sub(/[ ].*$/, "", verdict)
        reason = rest
        sub(/^(PASS|SKIP|BLOCKED) */, "", reason)
        if (verdict == "PASS" || reason ~ /[^ \t\r]/) {
            print path
            if (verdict == "BLOCKED") print path > blockedf
            if (verdict == "SKIP") print path > skipf
            if (verdict == "PASS") print path > passf
            ruled = rest
            sub(/\r$/, "", ruled)
            if (ruled ~ /^SKIP ruled [A-Za-z0-9._-]*chief[A-Za-z0-9._-]* .*[^ ].*$/) print path > ruledf
        }
    }
' | sort -u > "$have.local" || io_fail "reading the verdicts"
[ -z "$ci_rest_into" ] || comm -23 "$impacted" "$have.local" >> "$ci_raw" || io_fail "ruling the other suites CI"
ci_list="$work/ci"
ci_ok="$work/ci.ok"
ci_cand="$work/ci.cand"
: > "$ci_ok"
: > "$ci_cand"
sort -u "$ci_raw" | comm -12 "$impacted" - > "$ci_list" || io_fail "reading the CI verdicts"
ci_bad=0
refuse_ci() { printf 'impacted-suites: CI NOT ACCEPTED %s (%s)\n' "$1" "$2" >&2; ci_bad=1; }
fl_check_record
fl_check_local_verdicts
fl_check_wiring
while IFS= read -r s; do
    if [ "${HIMMEL_SUITES_LOCAL:-0}" != 0 ]; then
        refuse_ci "$s" "HIMMEL_SUITES_LOCAL=1: every impacted suite runs locally"; continue
    fi
    if [ "$tests_github" -eq 1 ]; then
        gh_tier=$(awk -F '\t' -v p="$s" '$1 == p { print $2; exit }' "$gh_main/scripts/ci/suite-tiers.tsv") || io_fail "reading main's suite tiers"
        case "$gh_tier" in daily|quarantine) refuse_ci "$s" "tier $gh_tier on main: a pull-request run does not run it"; continue ;; esac
    elif grep -Fxq -- "$s" "$work/diff.changed"; then
        refuse_ci "$s" "the PR changed it: a changed or added suite runs locally"; continue
    elif grep -Fxq -- "$s" "$fl_class"; then
        fl_check_ci "$s" || continue
    fi
    case "${s##*/}" in
        test-*.sh) ;;
        *)
            js_ci_refusal "$s"; why=$REPLY
            if [ -n "$why" ]; then
                refuse_ci "$s" "$why"
            else
                printf '%s\n' "$s" >> "$ci_ok" || io_fail "writing the CI verdicts"
            fi
            continue ;;
    esac
    printf '%s\n' "$s" >> "$ci_cand" || io_fail "writing the CI candidates"
done < "$ci_list"
if [ -s "$ci_cand" ]; then
    ci_args=()
    while IFS= read -r s; do ci_args+=("$s"); done < "$ci_cand"
    cov_rc=0
    if [ "$tests_github" -eq 1 ]; then
        dir="$gh_main"
        bash "$dir/scripts/handover/suite-coverage.sh" --root "$top" "${ci_args[@]}" > "$work/cov" 2> "$work/cov.err" || cov_rc=$?
    else
        bash "$top/scripts/handover/suite-coverage.sh" "${ci_args[@]}" > "$work/cov" 2> "$work/cov.err" || cov_rc=$?
    fi
    case "$cov_rc" in 0|3) ;; *) io_fail "suite-coverage.sh (rc ${cov_rc}: $(head -n 1 "$work/cov.err"))" ;; esac
    while IFS= read -r s; do
        line=$(awk -v p="$s: " 'index($0, p) == 1 { print substr($0, length(p) + 1); exit }' "$work/cov") || io_fail "reading suite-coverage.sh's answer"
        case "$line" in
            "runs in PR CI"*) printf '%s\n' "$s" >> "$ci_ok" || io_fail "writing the CI verdicts" ;;
            "") refuse_ci "$s" "unknown: suite-coverage.sh printed no line for it" ;;
            *) refuse_ci "$s" "$line" ;;
        esac
    done < "$ci_cand"
fi
if [ -s "$fl_class" ] || [ "$fl_check_warned" -eq 1 ]; then
    fl_check_verdict="$fl_read"
    if [ "$fl_read" = ok ] && fl_result_rc "$work/fl.cached"; then fl_check_verdict=ok
    elif [ "$fl_read" = ok ]; then fl_check_verdict=fail; fi
    fl_check_reason=""
    case "$fl_read" in invalid|stale|missing) fl_check_reason="$fl_read" ;; esac
    fl_telemetry check "$fl_check_verdict" anchor 0 "$fl_check_reason"
    printf 'FAST-LOCAL DEFERRED total=%s\n' "$fl_deferred" >&2
fi
sort -u "$skip_raw" > "$work/skip.sorted" || io_fail "sorting the SKIP verdicts"
sort -u "$ruled_raw" > "$work/ruled.sorted" || io_fail "sorting the ruled SKIP verdicts"
sort -u "$pass_raw" > "$work/pass.sorted" || io_fail "sorting the PASS verdicts"
comm -23 "$work/skip.sorted" "$work/ruled.sorted" | comm -23 - "$work/pass.sorted" | comm -12 "$impacted" - > "$work/skip.bare" || io_fail "finding the bare SKIP verdicts"
: > "$work/skip.refused"
while IFS= read -r s; do
    case "${s##*/}" in test-*.sh) continue ;; esac
    js_ci_refusal "$s"; why=$REPLY
    [ -n "$why" ] || continue
    printf 'impacted-suites: SKIP NOT ACCEPTED %s (%s; a bare SKIP is no evidence: write = PASS after a local run, or a chief-ruled SKIP)\n' "$s" "$why" >&2
    printf '%s\n' "$s" >> "$work/skip.refused" || io_fail "writing the refused SKIP verdicts"
done < "$work/skip.bare"
if [ -s "$work/skip.refused" ]; then
    sort -u "$work/skip.refused" | comm -23 "$have.local" - > "$have.kept" || io_fail "dropping the refused SKIP verdicts"
    mv -f -- "$have.kept" "$have.local" || io_fail "dropping the refused SKIP verdicts"
fi
sort -u "$have.local" "$ci_ok" > "$have" || io_fail "merging the verdicts"
missing="$work/missing"
comm -23 "$impacted" "$have" > "$missing" || io_fail "comparing verdicts to the impacted list"
n_impacted=$(wc -l < "$impacted" | tr -d ' ')
n_missing=$(wc -l < "$missing" | tr -d ' ')
is_hex_id() { LC_ALL=C expr "$1" : '[0-9a-f]\{40\}$' >/dev/null || LC_ALL=C expr "$1" : '[0-9a-f]\{64\}$' >/dev/null; }
rec_list() {
    local dir="$1" p n id f tmpf
    rec_blob=""; rec_why=""
    if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
        mkdir -m 700 "$dir" 2>/dev/null || [ -d "$dir" ] || { rec_why="cannot create $dir"; return 1; }
    fi
    if [ -L "$dir" ] || [ ! -d "$dir" ]; then
        rec_why="$dir is a symlink or not a directory"; return 1
    fi
    find "$dir" -mindepth 1 -maxdepth 1 -type f \( \( -name '*.txt' -mtime +14 \) -o \( -name '.tmp-*' -mtime +1 \) \) -print0 > "$work/prune" 2>/dev/null || : > "$work/prune"  # gnu-ok: BSD find takes -mindepth, -maxdepth, -mtime and -print0 too; swallow-ok: a failed prune leaves old files, never a wrong list
    while IFS= read -r -d '' p; do
        n="${p##*/}"
        case "$n" in
            .tmp-*) ;;
            *) is_hex_id "${n%.txt}" || continue ;;
        esac
        [ -L "$p" ] || [ ! -f "$p" ] || rm -f -- "$p" 2>/dev/null || true  # swallow-ok: a file another prune removed first is already gone
    done < "$work/prune"
    if ! id=$(git hash-object --no-filters -- "$impacted") || ! is_hex_id "$id"; then
        rec_why="cannot hash the list"; return 1
    fi
    f="$dir/$id.txt"
    if [ -f "$f" ] && [ ! -L "$f" ] && [ "$(git hash-object --no-filters -- "$f" 2>/dev/null)" = "$id" ]; then  # swallow-ok: an unreadable file is not reused, it is written again
        touch -c -- "$f" 2>/dev/null || true  # swallow-ok: the hash below decides whether the file is reused
        if [ -f "$f" ] && [ ! -L "$f" ] && [ "$(git hash-object --no-filters -- "$f" 2>/dev/null)" = "$id" ]; then  # swallow-ok: a file a prune removed is written again
            rec_blob="$id"; return 0
        fi
    fi
    if [ -L "$f" ] || [ -d "$f" ]; then
        rec_why="$f is a symlink or a directory"; return 1
    fi
    if ! tmpf=$(umask 077 && mktemp "$dir/.tmp-$id.XXXXXX" 2>/dev/null); then  # swallow-ok: rc checked, no temp file means the row has no list
        rec_why="cannot create a temp file in $dir"; return 1
    fi
    if ! cat "$impacted" > "$tmpf" || ! mv -f -- "$tmpf" "$f"; then
        rm -f -- "$tmpf" 2>/dev/null || true  # swallow-ok: the temp file is pruned after 2 days if this rm fails
        rec_why="cannot write $f"; return 1
    fi
    rec_blob="$id"
}
check_exit() {
    local rc="$1" rec_common rec_l2 rec_l2_rc=0 why=""
    if [ "$record" -eq 1 ]; then
        n_skip=$(sort -u "$skip_raw" | comm -12 "$impacted" - | wc -l | tr -d ' ') || io_fail "counting SKIP verdicts"
        rec_common="$(git rev-parse --path-format=absolute --git-common-dir)" || exit 4
        rec_ledger="$rec_common/cr-critic-scores.jsonl"
        sort -u "$impacted" "$work/dropped" > "$work/row_scope" || io_fail "listing the suites the row may hold"
        sort -u "$pass_raw" | comm -12 "$work/row_scope" - > "$work/local_pass" || io_fail "listing the PASS verdicts"
        sort -u "$ruled_raw" | comm -12 "$work/row_scope" - > "$work/ruled_skip" || io_fail "listing the ruled SKIP verdicts"
        set --
        if [ "$shell_only" -eq 0 ]; then
            if ! rec_list "$rec_common/impacted-lists"; then
                why="$rec_why"
            fi
            rec_l2=$(lister_id 2>&1) || rec_l2_rc=$?
            if [ "$rec_l1_rc" -ne 0 ]; then
                why="the lister id could not be read before the listing: $rec_l1"
            elif [ "$rec_l2_rc" -ne 0 ]; then
                why="the lister id could not be read at the append: $rec_l2"
            elif [ "$rec_l1" != "$rec_l2" ]; then
                why="the lister id changed during the record ($rec_l1 to $rec_l2)"
            fi
            if [ -n "$why" ]; then
                echo "impacted-suites.sh: the impacted row carries no list: $why" >&2
            else
                set -- --suites-blob "$rec_blob" --mb "$mb" --lister "$rec_l1"
            fi
        fi
        if ! CR_LEDGER="$rec_ledger" bash "$is_dir/ledger-append.sh" impacted --branch "$rec_branch" --head "$rec_head" \
            --impacted "$n_impacted" --unverdicted "$n_missing" --skip "$n_skip" --rc "$rc" \
            --local-pass-file "$work/local_pass" --ruled-skip-file "$work/ruled_skip" "$@" >/dev/null; then
            echo "impacted-suites.sh: could not record the impacted row (ledger-append.sh, reason above)" >&2
            exit 4
        fi
    fi
    exit "$rc"
}
n_ci=$(wc -l < "$ci_ok" | tr -d ' ')
printf 'impacted-suites: %s impacted, %s without a verdict, %s to CI\n' "$n_impacted" "$n_missing" "$n_ci"
if [ "$n_missing" -gt 0 ]; then
    while IFS= read -r s; do
        printf 'impacted-suites: MISSING VERDICT %s\n' "$s" >&2
    done < "$missing"
    check_exit 1
fi
[ "$ci_bad" -eq 0 ] || check_exit 1
blocked="$work/blocked"
sort -u "$blocked_raw" | comm -12 "$impacted" - > "$blocked" || io_fail "finding BLOCKED verdicts"
if [ -s "$blocked" ]; then
    printf 'impacted-suites: %s BLOCKED (accounted for, NOT clean — the suite did not run)\n' "$(wc -l < "$blocked" | tr -d ' ')" >&2
    while IFS= read -r s; do
        printf 'impacted-suites: BLOCKED %s\n' "$s" >&2
    done < "$blocked"
    check_exit 3
fi
check_exit 0
