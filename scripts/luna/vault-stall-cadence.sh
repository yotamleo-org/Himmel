#!/usr/bin/env bash
# vault-stall-cadence.sh — detect a luna vault auto-commit STALL and remediate
# the known-benign pre-commit refusals; alert on everything else.
#
# WHY: the vault is committed every ~10 min by the sweeper
# (scripts/luna/vault-sweep-cadence.sh, through the vault's no-stash pre-commit
# wrapper) with Obsidian closed; github-sync is the legacy alternative committer.
# When a hook refuses, the commit just stops: the paths stay STAGED and nothing
# alerts. Five stalls of one class so far (session artefacts under handovers/
# tripping shellcheck, check-json or a gitleaks entropy rule), each fixed by hand
# hours later.
#
#   vault-stall-cadence.sh run [--vault PATH] [--dry-run]   one pass (cron fires this)
#   vault-stall-cadence.sh arm [--vault PATH] [--force] [--dry-run]
#   vault-stall-cadence.sh status
#   vault-stall-cadence.sh disarm [--dry-run]
#
# The vault defaults to $LUNA_VAULT_PATH, else ~/Documents/luna.
#
# AUTO-COMMIT (opt-in, off by default): with LUNA_VAULT_AUTOCOMMIT=1 in himmel.conf
# and nothing staged, a vault that has no git remote and no sync plugin gets its
# notes untouched for VAULT_STALL_MIN minutes committed locally, so a single-writer
# vault with nothing else to commit it stops showing as dirty (doctor C3). Never
#
# DETECT: staged paths exist AND the newest commit is older than VAULT_STALL_MIN minutes (default 25,
# two missed syncs) OR a staged path is stuck: a pass first saw it that long ago (record
# <state dir>/staged-seen.<cksum of the vault>; a commit holding the path restarts it, an unstaged path
# leaves it, the script's own repair commit restarts the wait; --dry-run never writes it; cut short = empty, a bad row is skipped; a check that fails alerts, never ok).
# The refusal is reproduced by running the vault's own pre-commit hook, fixers included, in a scratch
# repo holding the vault's index and only the STAGED blobs (plus the hook's config and scripts/): what
# the sync's commit saw, as the no-stash hook reads a working tree that may have moved on since. The
# fixers rewrite only the scratch copy; a fixer refusal is named and alerted, except one of
# end-of-file-fixer under handovers/ (REMEDIATE below).
#
# CLASSIFY: failed hook ids come from pre-commit's `- hook id:` lines, files from
# the `In <file> line <n>:` lines of shellcheck, check-json's `<file>: Failed…`
# and the fixers' `Fixing <file>`. gitleaks
# findings come from a second gitleaks scan whose JSON report goes straight
# into jq; jq emits only rule/file/line and the id of the CLOSED shape the
# secret fully matches. The secret never reaches a shell variable, a file or a
# log. last-run.log, rewritten on every stall, keeps only the hook output's
# structural lines (hook ids, statuses, file names, gitleaks RuleID/File/Line),
# never a source line (shellcheck echoes source) or a match.
#
# REMEDIATE, all-or-nothing: only when EVERY finding is benign —
#   a shellcheck / check-json finding on a file under handovers/
#       → that hook's `exclude:` gains the canonical `^handovers/` alternative;
#   end-of-file-fixer on a file under handovers/ (a state file written without its
#       final newline)  → that hook's `exclude:` gains the same `^handovers/`;
#   gitleaks on a file under handovers/ whose secret fully matches CLOSED_SHAPES
#       → that shape's canonical regex line is added to .gitleaks.toml.
# The edit is always a canonical line from this file, never one derived from
# the finding. The toml regex is global, not path-scoped: this gitleaks build
# ignores paths-AND-regexes allowlists (see the template's .gitleaks.toml), so
# handovers/-only is enforced here, at classify time. The hook is re-run; on
# rc 0 ONLY the edited config files are committed (`git commit --only`, through
# pre-commit, never --no-verify), and the next sync flushes the staged backlog,
# which this script never touches. It never runs `pre-commit install` (that
# clobbers the no-stash wrapper). A repair is reported in one line (hook, files,
# what changed) to the live chief's inbox, Telegram when none is live
# (scripts/luna/vault-stall-chief.sh, kind cadence:vault-stall-repair).
#
# ALERT (scripts/luna/cadence-alert.sh through vault-stall-chief.sh: the live chief
# first, else Telegram once; plus cadence-alerts.log),
# no commit: any other hook, rule or shape; any file outside handovers/; a
# remediation already present; a class that stalls again within 24 h of its
# own remediation (the fix did not hold, e.g. a luna-upgrade clobbered it); or
# a hook still failing after the edit (the edit is then rolled back). An alert
# names hook, rule, file and line, never the secret. A healthy pass clears it.
#
# Concurrency: the vault's one committer is the sweeper (or, instead of it, github-sync;
# never both). A run skips (`busy`, exit 0) while .git/index.lock exists or the sweeper
# holds <git-dir>/vault-writer.lock, and a flock keeps runs from overlapping.
#
# Seams (tests): VAULT_STALL_STATE_DIR, VAULT_STALL_MIN, VAULT_STALL_GITLEAKS,
# VAULT_STALL_CRONTAB, VAULT_STALL_RUNNER_DIR, plus cadence-alert.sh's and
# vault-stall-chief.sh's own.
# Platform: cron (Linux/macOS). Windows development is parked.
set -uo pipefail

TASK_NAME="HIMMEL-VaultStall"
WORKER="vault-stall"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/observability-registry.sh
. "$SCRIPT_DIR/../lib/observability-registry.sh"
# shellcheck source=../lib/prim.sh
. "$SCRIPT_DIR/../lib/prim.sh" || exit 2
# shellcheck source=../lib/flock.sh
. "$SCRIPT_DIR/../lib/flock.sh" || exit 2
# shellcheck source=../lib/crontab-locked-rmw.sh
. "$SCRIPT_DIR/../lib/crontab-locked-rmw.sh" || exit 2
# shellcheck source=../lib/vault-sync.sh
. "$SCRIPT_DIR/../lib/vault-sync.sh"
# shellcheck source=../lib/load-dotenv.sh
. "$SCRIPT_DIR/../lib/load-dotenv.sh"
# shellcheck source=../cadence-cron.sh
. "$SCRIPT_DIR/../cadence-cron.sh" || exit 2
STATE_DIR="${VAULT_STALL_STATE_DIR:-${HOME:-}/.himmel/state/vault-stall}"
CRONTAB_BIN="${VAULT_STALL_CRONTAB:-crontab}"
RUNNER_DIR="${VAULT_STALL_RUNNER_DIR:-${HOME:-}/.claude/vault-stall-cadence}"
GITLEAKS_BIN="${VAULT_STALL_GITLEAKS:-gitleaks}"
ALERT="$SCRIPT_DIR/cadence-alert.sh"
CAP_SECS=86400
EDIT_ALREADY_PRESENT=3 EDIT_UNSAFE=4
PHASE_STOP=1
CANON_EXCLUDE='^handovers/'
SKIP_FIXERS="trailing-whitespace,end-of-file-fixer"
CLOSED_SHAPES='handover-token	^(?:[a-z0-9]+(?:-[a-z0-9]+)*-pid[0-9]+|[A-Z]{1,3}-(?:[A-Za-z]{1,4}[0-9]{1,5}[A-Za-z]{0,2}|[A-Z]{2,8}-[0-9]{1,6})(?:_[a-z]{1,8})?-[0-9a-f]{4,16}|[0-9a-f]{40}|[0-9a-f]{64})[.,;:)]?$'

default_vault() { printf '%s\n' "${LUNA_VAULT_PATH:-${HOME:-}/Documents/luna}"; }
shape_regex() { printf '%s\n' "$CLOSED_SHAPES" | awk -F'\t' -v id="$1" '$1 == id { print $2 }'; }

resolve_primary() {
    local common
    common="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 1
    [ -n "$common" ] || return 1
    (cd "$(dirname "$common")" 2>/dev/null && pwd)
}

gitleaks_findings() {
    local vault="$1" shapes cfg=()
    shapes="$(printf '%s\n' "$CLOSED_SHAPES" | jq -Rn '[inputs | split("\t") | {id: .[0], re: .[1]}]')" || return 1
    [ -f "$vault/.gitleaks.toml" ] && cfg=(--config "$vault/.gitleaks.toml")
    (cd "$vault" && "$GITLEAKS_BIN" git --pre-commit --staged --no-banner --log-level error \
        --exit-code 0 "${cfg[@]}" --report-format json --report-path - . 2>/dev/null) \
        | jq -r --argjson shapes "$shapes" '.[] | . as $f
            | ([$shapes[] | select(. as $s | $f.Secret | test($s.re)) | .id] | first // "") as $shape
            | [$f.RuleID, $f.File, ($f.StartLine | tostring), $shape] | @tsv'
    local rcs=("${PIPESTATUS[@]}")
    [ "${rcs[0]}" -eq 0 ] && [ "${rcs[1]}" -eq 0 ]
}

US=$'\x1f'
row() { local IFS="$US"; printf '%s' "$*"; }
classify() {
    local vault="$1" out="$2" hook files rows f l rule file line shape verdict ids
    FINDINGS=""
    ids="$(printf '%s\n' "$out" | sed -n 's/^- hook id: //p' | sort -u)"
    local rule_line
    rule_line="$(printf '%s\n' "$out" | sed -n '/^RuleID:/{p;q;}')"
    case $'\n'"$ids"$'\n' in
        *$'\n'gitleaks$'\n'*) ;;
        *) [ -z "$rule_line" ] || ids="${ids:+$ids$'\n'}gitleaks" ;;
    esac
    while IFS= read -r hook; do
        [ -n "$hook" ] || continue
        rows=""
        case "$hook" in
            shellcheck)
                files="$(printf '%s\n' "$out" | sed -n -E 's/^In (.+) line ([0-9]+):$/\1\t\2/p' | sort -u)"
                while IFS=$'\t' read -r f l; do
                    [ -n "$f" ] || continue
                    verdict=alert; case "$f" in handovers/*) verdict=benign ;; esac
                    rows="$rows$(row "$verdict" shellcheck shellcheck "" "$f" "$l")"$'\n'
                done <<<"$files" ;;
            check-json)
                files="$(printf '%s\n' "$out" | sed -n -E 's/^(.+): Failed to json decode.*/\1/p' | sort -u)"
                while IFS= read -r f; do
                    [ -n "$f" ] || continue
                    verdict=alert; case "$f" in handovers/*) verdict=benign ;; esac
                    rows="$rows$(row "$verdict" check-json check-json "" "$f" "")"$'\n'
                done <<<"$files" ;;
            gitleaks)
                if files="$(gitleaks_findings "$vault")"; then
                    while IFS=$'\t' read -r rule file line shape; do
                        [ -n "$rule" ] || continue
                        verdict=alert
                        case "$file" in handovers/*) [ -n "$shape" ] && verdict=benign ;; esac
                        rows="$rows$(row "$verdict" "gitleaks:${shape:-none}" gitleaks "$rule" "$file" "$line")"$'\n'
                    done <<<"$files"
                else
                    rows="$(row alert gitleaks gitleaks classify-failed "" "")"$'\n'
                fi ;;
            end-of-file-fixer | trailing-whitespace)
                files="$(printf '%s\n' "$out" | awk -v h="- hook id: $hook" '
                    $0 == h { on = 1; next } /\.\.\.+(Passed|Failed|Skipped)$/ { on = 0 }
                    on && sub(/^Fixing /, "")' | sort -u)"
                while IFS= read -r f; do
                    [ -n "$f" ] || continue
                    verdict=alert; case "$hook:$f" in end-of-file-fixer:handovers/*) verdict=benign ;; esac
                    rows="$rows$(row "$verdict" "$hook" "$hook" "" "$f" "")"$'\n'
                done <<<"$files" ;;
        esac
        [ -n "$rows" ] || rows="$(row alert "$hook" "$hook" no-file-reported "" "")"$'\n'
        FINDINGS="$FINDINGS$rows"
    done < <(printf '%s\n' "$ids")
}

refusal_cause() {
    local msg
    msg="$(printf '%s\n' "$1" | sed -n -E 's/^error: (.*)$/\1/p; s/^An (unexpected )?error has occurred: ([A-Za-z]+Error).*$/\2/p' | head -n 1)"
    msg="${msg:0:100}"
    if [ -n "$msg" ]; then printf 'refused rc=%s: %s' "$2" "$msg"
    else printf 'unclassified refusal rc=%s (no hook id, %s output lines)' "$2" "$(printf '%s\n' "$1" | grep -c .)"; fi
}

replay_hook() {
    local vault="$1" gitdir="$2" hooks scratch ref rc
    HOOK_OUT="" REPLAY_ERR="" REPLAY_DIR=""
    hooks="$(git -C "$vault" rev-parse --path-format=absolute --git-path hooks)" && [ -n "${hooks%/}" ] \
        || { REPLAY_ERR="replay-failed (cannot find the hooks folder)"; return 1; }
    ref="$(git -C "$vault" symbolic-ref -q HEAD)" || ref=refs/heads/main
    scratch="$(tmpdir)" || { REPLAY_ERR="replay-failed (no scratch dir)"; return 1; }
    if ! { git init -q "$scratch" >/dev/null 2>&1 \
        && printf '%s\n' "$gitdir/objects" > "$scratch/.git/objects/info/alternates" \
        && git -C "$scratch" symbolic-ref HEAD "$ref" \
        && git -C "$scratch" update-ref HEAD "$(git -C "$vault" rev-parse HEAD)" \
        && git -C "$vault" ls-files -s -z | git -C "$scratch" update-index -z --index-info \
        && { git -C "$vault" diff --cached --name-only --diff-filter=ACMR -z \
             && git -C "$scratch" ls-files -z -- .pre-commit-config.yaml .gitleaks.toml scripts; } \
            | git -C "$scratch" checkout-index -f -z --stdin \
        && cp -R "$hooks/." "$scratch/.git/hooks/"; } >/dev/null 2>&1; then
        rm -rf "$scratch"; REPLAY_ERR="replay-failed (cannot build the staged-blob scratch repo)"; return 1
    fi
    [ -e "$vault/.single-writer" ] && cp "$vault/.single-writer" "$scratch/"
    HOOK_OUT="$(cd "$scratch" && git hook run pre-commit </dev/null 2>&1)"; rc=$?
    REPLAY_DIR="$scratch"
    return "$rc"
}

hook_log() {
    printf '%s\n' "$1" | awk '
        src && /^$/ { src = 0; next }
        src { next }
        /^In .+ line [0-9]+:$/ { print; src = 1; next }
        /^Did you mean:[[:space:]]*$/ { src = 1; next }
        /^Finding:/ { leak = 1 }
        leak && /^RuleID:/ { leak = 0 }
        !leak' | grep -E '^([^ ].*\.{3,}(Passed|Failed|Skipped)$|- hook id: |- exit code: |- files were modified by this hook$|Fixing |In .+ line [0-9]+:$|.+: Failed to json decode|error: |An (unexpected )?error has occurred: |(RuleID|File|Line|Fingerprint):|[0-9:]+(AM|PM) (ERR|FTL|WRN) )'
}

describe() {
    local v c hook rule file line
    IFS="$US" read -r v c hook rule file line <<<"$1"
    printf '%s%s%s%s' "$hook" "${rule:+ $rule}" "${file:+ $file}" "${line:+:$line}"
}

yaml_exclude() {
    awk -v id="$2" -v canon="$CANON_EXCLUDE" -v already="$EDIT_ALREADY_PRESENT" -v unsafe="$EDIT_UNSAFE" '
        function flush_insert() { if (on && !done) { print pad "exclude: '\''" canon "'\''"; done = 1; changed = 1 } }
        {
            if ($0 ~ "^[ \t]*- id: " id "[ \t]*$") {
                on = 1; found = 1; match($0, /^[ \t]*/); pad = substr($0, 1, RLENGTH) "  "
                print; next
            }
            if (on && ($0 ~ /^[ \t]*- (id|repo):/ || $0 ~ /^[^ \t]/)) { flush_insert(); on = 0 }
            if (on && !done && $0 ~ /^[ \t]*exclude:/) {
                v = $0; sub(/^[ \t]*exclude:[ \t]*/, "", v); sub(/[ \t]+#.*$/, "", v)
                if (v ~ /^".*"$/ || v ~ /^[|>]/) { bad = 1 }
                else if (v ~ /^'\''.*'\''$/) { v = substr(v, 2, length(v) - 2) }
                if (index(v, "'\''")) bad = 1
                done = 1
                if (v == canon || index(v, canon "|") == 1) { same = 1; print; next }
                if (!bad) { print pad "exclude: '\''" canon (v == "" ? "" : "|" v) "'\''"; changed = 1; next }
            }
            print
        }
        END {
            if (on) flush_insert()
            if (!found || bad) exit unsafe
            if (same) exit already
            exit 0
        }' "$1" > "$3"
}

toml_regex() {
    [ -n "$2" ] || return "$EDIT_UNSAFE"
    if grep -qF "'''$2'''" "$1"; then return "$EDIT_ALREADY_PRESENT"; fi
    awk -v re="$2" -v q="'''" '
        /^[ \t]*\[/ { sec = $0; sub(/[ \t]*(#.*)?$/, "", sec); sub(/^[ \t]*/, "", sec) }
        { print }
        !done && sec == "[allowlist]" && /^[ \t]*regexes[ \t]*=[ \t]*\[/ { print "  " q re q ","; done = 1 }
        END { exit !done }' "$1" > "$3" || return "$EDIT_UNSAFE"
}

FOCUS_STAGE_RE='(^|/)\.focus-stage\.[^/]+/'
unstage_focus_stage() {
    local vault="$1" dry="$2" work n
    work="$(tmpdir)" || return 1
    git -C "$vault" diff --cached --name-only -z | grep -zE "$FOCUS_STAGE_RE" >"$work/paths"
    local rcs=("${PIPESTATUS[@]}")
    [ "${rcs[0]}" -eq 0 ] && [ "${rcs[1]}" -le 1 ] || { rm -rf "$work"; return 1; }
    if [ -s "$work/paths" ]; then
        n="$(tr -cd '\0' <"$work/paths" | wc -c | tr -d ' ')"
        if [ "$dry" -eq 1 ]; then
            echo "vault-stall: would unstage $n focus-stage path(s)"
        else
            GIT_LITERAL_PATHSPECS=1 \
            git -C "$vault" reset -q --pathspec-from-file="$work/paths" --pathspec-file-nul \
                && echo "vault-stall: unstaged $n focus-stage path(s)"
        fi
    fi
    rm -rf "$work"
}

alert() {
    local reason="$1" dry="$2"
    reason="${reason:0:160}"
    if [ "$dry" -eq 1 ]; then echo "vault-stall: would alert: $reason"; return 0; fi
    echo "vault-stall: ALERT $reason"
    CADENCE_ALERT_SEND_CMD="${CADENCE_ALERT_SEND_CMD:-$SCRIPT_DIR/vault-stall-chief.sh}" bash "$ALERT" fail "$WORKER" "$reason" "$STATE_DIR/last-run.log" \
        "new notes are not saved in git until this is settled" "settle what is named here in the vault"
}

plan_edits() {
    local rc f re
    work="$(tmpdir)" || return 2
    cp "$vault/.pre-commit-config.yaml" "$work/yaml" 2>/dev/null
    cp "$vault/.gitleaks.toml" "$work/toml" 2>/dev/null
    [ -f "$work/yaml" ] && cp "$work/yaml" "$work/yaml.orig"
    [ -f "$work/toml" ] && cp "$work/toml" "$work/toml.orig"
    for c in $classes; do
        case "$c" in
            shellcheck | check-json | end-of-file-fixer)
                f=.pre-commit-config.yaml
                yaml_exclude "$work/yaml" "$c" "$work/next"; rc=$?
                [ "$rc" -eq 0 ] && mv -f "$work/next" "$work/yaml"
                [ "$dry" -eq 1 ] && [ "$rc" -eq 0 ] && echo "vault-stall: would add $CANON_EXCLUDE to the $c exclude in $f" ;;
            gitleaks:*)
                f=.gitleaks.toml
                re="$(shape_regex "${c#gitleaks:}")"
                toml_regex "$work/toml" "$re" "$work/next"; rc=$?
                [ "$rc" -eq 0 ] && mv -f "$work/next" "$work/toml"
                [ "$dry" -eq 1 ] && [ "$rc" -eq 0 ] && echo "vault-stall: would add the canonical ${c#gitleaks:} regex to $f" ;;
        esac
        if [ "$rc" -eq "$EDIT_ALREADY_PRESENT" ]; then rm -rf "$work"; alert "remediation-already-present $c (still refused)" "$dry"; return "$PHASE_STOP"; fi
        if [ "$rc" -ne 0 ]; then rm -rf "$work"; alert "cannot-edit $f for $c" "$dry"; return "$PHASE_STOP"; fi
        case " $files " in *" $f "*) ;; *) files="${files:+$files }$f" ;; esac
    done
}

apply_edits() {
    local f wf dirty
    # shellcheck disable=SC2086  # $files is a space-separated list of fixed names
    dirty="$(git -C "$vault" status --porcelain -- $files 2>/dev/null)"
    if [ -n "$dirty" ]; then rm -rf "$work"; alert "config-dirty $files (uncommitted edits; not remediated)" "$dry"; return "$PHASE_STOP"; fi
    if [ "$dry" -eq 1 ]; then rm -rf "$work"; echo "vault-stall: would commit $files"; return "$PHASE_STOP"; fi

    for f in $files; do
        case "$f" in .pre-commit-config.yaml) wf="$work/yaml.orig" ;; .gitleaks.toml) wf="$work/toml.orig" ;; esac
        if ! cmp -s "$wf" "$vault/$f"; then
            rm -rf "$work"; alert "config-changed-during-run $f (not written)" 0; return "$PHASE_STOP"
        fi
    done
    for f in $files; do
        case "$f" in .pre-commit-config.yaml) cp "$work/yaml" "$vault/$f" ;; .gitleaks.toml) cp "$work/toml" "$vault/$f" ;; esac
    done
}

rollback_edits() {
    local f new orig
    for f in $files; do
        case "$f" in
            .pre-commit-config.yaml) new="$work/yaml"; orig="$work/yaml.orig" ;;
            .gitleaks.toml) new="$work/toml"; orig="$work/toml.orig" ;;
        esac
        cmp -s "$new" "$vault/$f" || continue
        git -C "$vault" diff --quiet HEAD -- "$f" && continue
        [ -f "$orig" ] && cp "$orig" "$vault/$f"
    done
}

verify_edits() {
    local f wf skip
    skip="$SKIP_FIXERS"; case " $classes " in *" end-of-file-fixer "*) skip="trailing-whitespace" ;; esac
    if ! (cd "$vault" && SKIP="$skip" git hook run pre-commit </dev/null >/dev/null 2>&1); then
        rollback_edits; rm -rf "$work"; alert "still-refused-after-remediation $classes (rolled back)" 0; return "$PHASE_STOP"
    fi
    for f in $files; do
        case "$f" in .pre-commit-config.yaml) wf="$work/yaml" ;; .gitleaks.toml) wf="$work/toml" ;; esac
        if ! cmp -s "$wf" "$vault/$f"; then
            rm -rf "$work"; alert "config-changed-during-run $f (not committed)" 0; return "$PHASE_STOP"
        fi
    done
}

commit_edits() {
    local c
    # shellcheck disable=SC2086  # $files is a space-separated list of fixed names
    if ! SKIP="$SKIP_FIXERS" git -C "$vault" commit -q --only -m "chore(vault): remediate stall class ${classes// /, }" -- $files >/dev/null 2>&1; then
        # shellcheck disable=SC2086  # $files is a space-separated list of fixed names
        if ! git -C "$vault" diff --quiet HEAD -- $files; then
            rollback_edits; rm -rf "$work"; alert "remediation-commit-refused $classes (rolled back)" 0; return "$PHASE_STOP"
        fi
        echo "vault-stall: the edit landed through another commit (the sync); not rolled back"
    fi
    rm -rf "$work"
    for c in $classes; do printf '%s\t%s\t%s\n' "$now" "$c" "$vault" >> "$STATE_DIR/remediated.tsv"; done
    echo "vault-stall: REMEDIATED $classes - committed $files; the next sync flushes the backlog"
    bash "$ALERT" clear "$WORKER"
    report_repair
}

report_repair() {
    local c what="" w line more=""
    for c in $classes; do
        case "$c" in
            gitleaks:*) w="allowlisted the canonical ${c#gitleaks:} shape in .gitleaks.toml" ;;
            *) w="added $CANON_EXCLUDE to the $c exclude in .pre-commit-config.yaml" ;;
        esac
        what="${what:+$what; }$w"
    done
    [ "$nbenign" -le 3 ] || more=" (+$((nbenign - 3)) more)"
    line="vault-stall REPAIRED: ${benign%, }$more - $what and committed; the next sweep flushes the backlog."
    HIMMEL_ALERT_KIND=cadence:vault-stall-repair bash "$SCRIPT_DIR/vault-stall-chief.sh" "${line:0:300}" || true
}

run_phases() {
    local phase status
    for phase in plan_edits apply_edits verify_edits commit_edits; do
        "$phase"; status=$?
        [ "$status" -eq 0 ] && continue
        [ "$status" -eq "$PHASE_STOP" ] && return 0
        return "$status"
    done
}

LUNA_AUTOCOMMIT_ENV="${LUNA_VAULT_AUTOCOMMIT:-}"
autocommit_key_on() {
    local v="$LUNA_AUTOCOMMIT_ENV"
    [ -n "$v" ] || v="$(unset LUNA_VAULT_AUTOCOMMIT; load_dotenv LUNA_VAULT_AUTOCOMMIT >/dev/null 2>&1; printf '%s' "${LUNA_VAULT_AUTOCOMMIT:-}")"
    [ "$v" = 1 ]
}
autocommit_gates_open() { autocommit_key_on && ! vault_has_sync "$1"; }
file_mtime() { stat -c %Y "$1" 2>/dev/null || stat -f %m "$1" 2>/dev/null; }

foreign_staged() {
    local vault="$1" our_paths_file="$2" unstaged_paths_file="$3" s p ours
    while IFS= read -r -d '' s; do
        ours=0
        while IFS= read -r -d '' p; do [ "$p" != "$s" ] || { ours=1; break; }; done <"$our_paths_file"
        [ "$ours" = 0 ] || while IFS= read -r -d '' p; do [ "$p" != "$s" ] || { ours=0; break; }; done <"$unstaged_paths_file"
        [ "$ours" = 1 ] || return 0
    done < <(git -C "$vault" diff --cached --no-renames --name-only -z)
    return 1
}
commit_or_index_empty() {
    git -C "$1" commit -q -m "chore(vault): auto-commit quiet notes (local only, never pushed)" >/dev/null 2>&1 \
        || git -C "$1" diff --cached --quiet
}

owned_file() {
    printf '%s/autocommit-owned.%s' "$STATE_DIR" "$(printf '%s' "$1" | cksum | cut -d' ' -f1)"
}
head_unborn() {
    (cd "$1" && ref="$(git symbolic-ref -q HEAD)" && path="$(git rev-parse --git-path "$ref")" && [ -n "$path" ] && [ ! -e "$path" ] \
        && listed="$(git for-each-ref --format='%(refname)' "$ref")" && [ -z "$listed" ])
}
stuck_paths() {
    local vault="$1" dry="$2" now="$3" thr="$4" file work end since summary rep=0 rc=0 born=1
    STAGED=0 STUCK=0 STUCK_AGE=0
    file="$(printf '%s' "$vault" | cksum | cut -d' ' -f1)" && [ -n "$file" ] || return 1
    file="$STATE_DIR/staged-seen.$file"
    work="$(tmpdir)" || return 1
    git -C "$vault" diff --cached --no-renames --name-only -z | LC_ALL=C tr '\n\0' '\001\n' >"$work/staged" \
        || { rm -rf "$work"; return 1; }
    : >"$work/seen"; : >"$work/log"; : >"$work/new"
    if [ -e "$file" ]; then
        { [ -f "$file" ] && LC_ALL=C tr '\n\0' '\001\n' <"$file" >"$work/seen"; } 2>/dev/null || { rm -rf "$work"; return 1; }
        end="$(tail -c 1 "$work/seen" && echo x)" || { rm -rf "$work"; return 1; }
        case "$end" in x | $'\n'x) ;; *) : >"$work/seen" ;; esac
    fi
    if ! git -C "$vault" rev-parse -q --verify "HEAD^{commit}" >/dev/null; then
        head_unborn "$vault" || { rm -rf "$work"; return 1; }
        born=0
    fi
    # shellcheck disable=SC2016  # awk expands its own field references
    since="$(env LC_ALL=C awk '$1 ~ /^[0-9]+$/ && (!m || $1 + 0 < m) { m = $1 + 0 } END { if (m) printf "%d", m }' "$work/seen")" || { rm -rf "$work"; return 1; }
    if [ -n "$since" ] && [ "$born" -eq 1 ] && [ -s "$work/staged" ]; then
        git -C "$vault" log --no-show-signature --format='%ct %H' >"$work/all" 2>/dev/null || { rm -rf "$work"; return 1; }
        LC_ALL=C awk -v s="$since" '$1 + 0 >= s + 0 { print $2 }' "$work/all" >"$work/revs" || { rm -rf "$work"; return 1; }
        if [ -s "$work/revs" ]; then
            git -C "$vault" log --no-show-signature --no-walk --stdin --diff-merges=first-parent --no-renames --name-only -z \
                --format='/%ct' <"$work/revs" 2>/dev/null | LC_ALL=C tr '\n\0' '\001\n' >"$work/log" || { rm -rf "$work"; return 1; }
        fi
    fi
    if [ -f "$STATE_DIR/remediated.tsv" ]; then
        rep="$(awk -F'\t' -v v="$vault" -v now="$now" '$3 == v && $1 + 0 <= now && $1 + 0 > m { m = $1 + 0 } END { printf "%d", m }' "$STATE_DIR/remediated.tsv" 2>/dev/null)" || { rm -rf "$work"; return 1; }
    fi
    # shellcheck disable=SC2016  # awk expands its own field references
    summary="$(env LC_ALL=C awk -v now="$now" -v thr="$thr" -v rep="$rep" -v out="$work/new" '
        kind == "log" {
            if (sub(/^\//, "")) { ct = $0 + 0; head = 1; next }
            if (head) { sub(/^\001/, ""); head = 0 }
            if (ct > held[$0]) held[$0] = ct
            next
        }
        kind == "seen" {
            i = index($0, " "); t = substr($0, 1, i - 1)
            if (t ~ /^[0-9]+$/) first[substr($0, i + 1)] = t + 0
            next
        }
        {
            total++
            t = now + 0
            if (($0 in first) && first[$0] <= t && !(($0 in held) && held[$0] > first[$0])) t = first[$0]
            printf "%d %s\n", t, $0 > out
            if (now - (t < rep + 0 ? rep : t) >= thr * 60) { n++; if (now - t > oldest) oldest = now - t }
        }
        END { printf "%d %d %d", total, n, int(oldest / 60) }' kind=log "$work/log" kind=seen "$work/seen" kind=staged "$work/staged")" || { rm -rf "$work"; return 1; }
    read -r STAGED STUCK STUCK_AGE <<<"$summary" || { rm -rf "$work"; return 1; }
    if [ "$dry" -eq 0 ]; then
        if [ ! -s "$work/new" ]; then
            rm -f "$file" || rc=1
        elif ! { (umask 077 && env LC_ALL=C tr '\001\n' '\n\0' <"$work/new" >"$file.tmp") && mv -f "$file.tmp" "$file"; }; then
            echo "vault-stall: cannot write $file"
            rc=1
        fi
    fi
    rm -rf "$work"
    return "$rc"
}

staged_entries() {
    printf '%s\n' "$1"
    git -C "$1" diff --cached --raw --no-abbrev --no-renames -z | tr '\0' '\n' | paste -d' ' - - | LC_ALL=C sort
}

retry_refused_commit() {
    local vault="$1" gitdir="$2" owned
    owned="$(owned_file "$vault")"
    [ -s "$owned" ] || return 0
    [ "$(head -n1 "$owned")" = "$vault" ] || return 0
    [ ! -e "$gitdir/index.lock" ] || return 0
    if ! autocommit_gates_open "$vault" || [ "$(staged_entries "$vault")" != "$(cat "$owned")" ]; then
        rm -f "$owned"; return 0
    fi
    if commit_or_index_empty "$vault"; then
        rm -f "$owned"
        echo "vault-stall: auto-committed the notes a refused attempt left staged (local, not pushed)"
    fi
}

lane_patterns() {
    local vault="$1" hook="$1/scripts/hooks/check-pr-lane-staged.sh" lane churn
    LANE_RE="" CHURN_RE=""
    [ "$(git -C "$vault" symbolic-ref -q HEAD)" = refs/heads/main ] || return 0
    [ -f "$hook" ] && grep -q 'id: pr-lane-isolation' "$vault/.pre-commit-config.yaml" 2>/dev/null || return 0
    lane="$(sed -n "s/^lane='\(.*\)'\$/\1/p" "$hook")"
    churn="$(sed -n "s/^churn='\(.*\)'\$/\1/p" "$hook")"
    [ -n "$lane" ] && [ -n "$churn" ] || return 0
    LANE_RE="$lane" CHURN_RE="$churn"
}

is_lane() { [ -n "$LANE_RE" ] && [[ "$1" =~ $LANE_RE ]] && ! [[ "$1" =~ $CHURN_RE ]]; }

lane_moves() {
    local vault="$1" gitdir="$2" out="$3" idx st p q rc=0
    idx="$out.idx"
    : >"$out"
    cp "$gitdir/index" "$idx" || return 1
    { GIT_INDEX_FILE="$idx" git -C "$vault" add -A >/dev/null 2>&1 \
        && GIT_INDEX_FILE="$idx" git -C "$vault" diff --cached --name-status -M -z >"$idx.diff"; } || rc=1
    if [ "$rc" -eq 0 ]; then
        while IFS= read -r -d '' st && IFS= read -r -d '' p; do
            case "$st" in R*) IFS= read -r -d '' q ;; *) continue ;; esac
            if is_lane "$p" || is_lane "$q"; then printf '%s\0%s\0' "$p" "$q" >>"$out"; fi
        done <"$idx.diff"
    fi
    rm -f "$idx" "$idx.diff"
    return "$rc"
}
in_list() {
    local x
    while IFS= read -r -d '' x; do [ "$x" != "$1" ] || return 0; done
    return 1
}

autocommit_vault() {
    local vault="$1" gitdir="$2" dry="$3" thr="$4" now="$5" last="$6"
    local paths mtimes p m n=0 changed held="" shown
    lane_patterns "$vault"
    paths="$(mktemp "${TMPDIR:-/tmp}/vault-ac.XXXXXX")" || return 0
    mtimes="$paths.m"; changed="$paths.c"
    : >"$mtimes"; : >"$changed"
    local moves="$paths.mv"
    : >"$moves"
    if [ -n "$LANE_RE" ] && ! lane_moves "$vault" "$gitdir" "$moves"; then
        echo "vault-stall: cannot check for moves into or out of the PR lane; auto-commit skipped"
        rm -f "$paths" "$mtimes" "$changed" "$moves"; return 0
    fi
    while IFS= read -r -d '' p; do
        case "$p" in handovers/*) continue ;; esac
        [[ "$p" =~ $FOCUS_STAGE_RE ]] && continue
        if is_lane "$p" || in_list "$p" <"$moves"; then
            shown="$p"
            case "$p" in *[[:cntrl:]]*) shown="$(printf '%q' "$p")" ;; esac
            held="${held:+$held, }$shown"
            continue
        fi
        if [ -e "$vault/$p" ] || [ -L "$vault/$p" ]; then
            m="$(file_mtime "$vault/$p")"
            case "$m" in '' | *[!0-9]*) continue ;; esac
            [ $((now - m)) -ge $((thr * 60)) ] || continue
        else
            [ $((now - last)) -ge $((thr * 60)) ] || continue
            m=0
        fi
        printf '%s\0' "$p" >>"$paths"; printf '%s\n' "$m" >>"$mtimes"
        n=$((n + 1))
    done < <(git -C "$vault" ls-files -m -o --exclude-standard -z)
    rm -f "$moves"
    [ -z "$held" ] || echo "vault-stall: left unstaged on main (PR lane, commit these on a branch): $held"
    if [ "$n" -eq 0 ]; then rm -f "$paths" "$mtimes" "$changed"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "vault-stall: would auto-commit $n note(s)"; rm -f "$paths" "$mtimes" "$changed"; return 0; fi
    if git --literal-pathspecs -C "$vault" add --pathspec-from-file="$paths" --pathspec-file-nul >/dev/null 2>&1; then
        exec 3<"$mtimes"
        while IFS= read -r -d '' p; do
            IFS= read -r m <&3
            [ "$m" = 0 ] || [ "$(file_mtime "$vault/$p")" = "$m" ] || printf '%s\0' "$p" >>"$changed"
        done <"$paths"
        exec 3<&-
        [ ! -s "$changed" ] || git --literal-pathspecs -C "$vault" reset -q --pathspec-from-file="$changed" --pathspec-file-nul >/dev/null 2>&1
    fi
    if [ ! -e "$gitdir/index.lock" ] && autocommit_gates_open "$vault"; then
        if ! git -C "$vault" diff --cached --quiet; then
            if foreign_staged "$vault" "$paths" "$changed"; then
                git --literal-pathspecs -C "$vault" reset -q --pathspec-from-file="$paths" --pathspec-file-nul >/dev/null 2>&1
                echo "vault-stall: another writer is staging in this vault; auto-commit skipped"
            elif commit_or_index_empty "$vault"; then
                rm -f "$(owned_file "$vault")"
                echo "vault-stall: auto-committed the quiet notes (local, not pushed)"
                autocommit_gates_open "$vault" \
                    || alert "vault auto-commit landed after a remote, sync plugin or opt-out appeared (hook-window race)" 0
            else
                foreign_staged "$vault" "$paths" "$changed" || staged_entries "$vault" >"$(owned_file "$vault")"
                echo "vault-stall: auto-commit refused by the vault's hooks; the stall handling below takes over"
            fi
        fi
    else
        git --literal-pathspecs -C "$vault" reset -q --pathspec-from-file="$paths" --pathspec-file-nul >/dev/null 2>&1
    fi
    rm -f "$paths" "$mtimes" "$changed"
}

newest_commit() {
    local t
    t="$(git -C "$1" log -1 --no-show-signature --format=%ct 2>/dev/null)" && [ -n "$t" ] \
        || { head_unborn "$1" || return 1; t=0; }
    printf '%s' "$t"
}

cmd_run() {
    local vault dry=0 gitdir last now age thr out hook_rc v c
    vault="$(default_vault)"
    while [ $# -gt 0 ]; do
        case "$1" in
            --vault) [ $# -ge 2 ] || { echo "ERR vault-stall: --vault needs a path" >&2; return 1; }
                     vault="$2"; shift 2 ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR vault-stall: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    gitdir="$(git -C "$vault" rev-parse --absolute-git-dir 2>/dev/null)" \
        || { echo "ERR vault-stall: not a git repo: $vault" >&2; return 2; }
    vault="$(cd "$vault" && pwd -P)" || return 2
    if [ "$dry" -eq 0 ]; then
        local door_rc=0 lock_rc=0
        bash "$SCRIPT_DIR/../lib/test-run-guard" check vault-stall-cadence-run "$vault" "$STATE_DIR" || door_rc=$?
        [ "$door_rc" -ne 77 ] || return 77
        mkdir -p "$STATE_DIR" || return 2
        command -v himmel_flock >/dev/null 2>&1 || { echo "ERR vault-stall: flock not on PATH (needed to serialize runs)" >&2; return 2; }
        exec 9>"$STATE_DIR/run.lock"
        # prim-ok: busy runs must skip immediately with exit 0; with_lock waits instead.
        himmel_flock -n 9 || lock_rc=$?
        [ "$lock_rc" -ne 1 ] || { echo "vault-stall: busy (another run holds $STATE_DIR/run.lock)"; return 0; }
        [ "$lock_rc" -eq 0 ] || { echo "ERR vault-stall: cannot take $STATE_DIR/run.lock (lock call exit $lock_rc)" >&2; return 2; }
        exec 8>"$gitdir/vault-writer.lock" || return 2
        # prim-ok: busy runs must skip immediately with exit 0; with_lock waits instead.
        himmel_flock -n 8 || lock_rc=$?
        [ "$lock_rc" -ne 1 ] || { echo "vault-stall: busy (the vault sweeper holds vault-writer.lock)"; return 0; }
        [ "$lock_rc" -eq 0 ] || { echo "ERR vault-stall: cannot take $gitdir/vault-writer.lock (lock call exit $lock_rc)" >&2; return 2; }
    fi
    if [ -e "$gitdir/index.lock" ]; then echo "vault-stall: busy (index.lock held - the sync is mid-commit)"; return 0; fi

    now="$(date +%s)" || { alert "stuck-check-failed (no clock)" "$dry"; return 0; }
    thr="${VAULT_STALL_MIN:-25}"; case "$thr" in '' | *[!0-9]*) thr=25 ;; esac
    [ "$dry" -eq 1 ] || retry_refused_commit "$vault" "$gitdir"
    local unchecked="stuck-check-failed (no scratch dir, or the index, history or record cannot be read or written)"
    last="$(newest_commit "$vault")" || { alert "$unchecked" "$dry"; return 0; }
    if git -C "$vault" diff --cached --quiet 2>/dev/null && autocommit_gates_open "$vault"; then
        autocommit_vault "$vault" "$gitdir" "$dry" "$((10#$thr))" "$now" "$last"
        last="$(newest_commit "$vault")" || { alert "$unchecked" "$dry"; return 0; }
    fi
    age=$(((now - last) / 60))
    stuck_paths "$vault" "$dry" "$now" "$((10#$thr))" || { alert "$unchecked" "$dry"; return 0; }
    local quiet=0 counts
    [ "$age" -ge "$((10#$thr))" ] || quiet=1
    [ "$STUCK" -eq 0 ] || quiet=0
    counts="$STAGED staged, newest commit ${age}m old, $STUCK stuck"
    [ "$STUCK" -eq 0 ] || counts="$counts, oldest ${STUCK_AGE}m"
    if [ "$STAGED" -eq 0 ] || [ "$quiet" -eq 1 ]; then
        echo "vault-stall: ok ($counts)"
        [ "$dry" -eq 1 ] || bash "$ALERT" clear "$WORKER"
        return 0
    fi
    echo "vault-stall: STALL ($counts)"
    unstage_focus_stage "$vault" "$dry" || { alert "$unchecked" "$dry"; return 0; }
    if [ "$dry" -eq 0 ]; then
        stuck_paths "$vault" "$dry" "$now" "$((10#$thr))" || { alert "$unchecked" "$dry"; return 0; }
        if [ "$STAGED" -eq 0 ]; then
            echo "vault-stall: ok (only focus-stage paths were staged)"
            bash "$ALERT" clear "$WORKER"
            return 0
        fi
        if [ "$STUCK" -eq 0 ] && [ "$age" -lt "$((10#$thr))" ]; then
            echo "vault-stall: ok ($STAGED staged, newest commit ${age}m old, 0 stuck)"
            bash "$ALERT" clear "$WORKER"
            return 0
        fi
    fi

    [ "$dry" -eq 1 ] || (umask 077 && : > "$STATE_DIR/last-run.log")
    replay_hook "$vault" "$gitdir"; hook_rc=$?
    if [ -n "$REPLAY_ERR" ]; then alert "$REPLAY_ERR" "$dry"; return 0; fi
    out="$HOOK_OUT"; HOOK_OUT=""
    local hook_lines
    hook_lines="$(hook_log "$out")"
    [ "$STUCK_AGE" -le "$age" ] || age="$STUCK_AGE"
    if [ "$hook_rc" -eq 0 ]; then
        out=""; rm -rf "$REPLAY_DIR"
        [ "$dry" -eq 1 ] || printf -- '--- hook output\n%s\n' "$hook_lines" >> "$STATE_DIR/last-run.log"
        alert "stall-but-pre-commit-passes ($STAGED staged, ${age}m)" "$dry"
        return 0
    fi
    classify "$REPLAY_DIR" "$out"
    local cause; cause="$(refusal_cause "$out" "$hook_rc")"
    out=""; rm -rf "$REPLAY_DIR"
    local bad="" classes="" nbad=0 r benign="" nbenign=0
    while IFS= read -r r; do
        [ -n "$r" ] || continue
        IFS="$US" read -r v c _ <<<"$r"
        echo "  $v $c $(describe "$r")"
        [ "$dry" -eq 1 ] || echo "$v $c $(describe "$r")" >> "$STATE_DIR/last-run.log"
        if [ "$v" = benign ]; then
            nbenign=$((nbenign + 1))
            [ "$nbenign" -le 3 ] && benign="$benign$(describe "$r"), "
            case " $classes " in *" $c "*) ;; *) classes="${classes:+$classes }$c" ;; esac
        else
            nbad=$((nbad + 1))
            [ "$nbad" -le 4 ] && bad="$bad$(describe "$r"); "
        fi
    done <<<"$FINDINGS"
    [ "$dry" -eq 1 ] || printf -- '--- hook output\n%s\n' "$hook_lines" >> "$STATE_DIR/last-run.log"
    if [ -n "$bad" ]; then alert "unremediable: ${bad%; }" "$dry"; return 0; fi
    [ -n "$classes" ] || { alert "$cause" "$dry"; return 0; }

    for c in $classes; do
        if [ -f "$STATE_DIR/remediated.tsv" ] && awk -F'\t' -v c="$c" -v t="$((now - CAP_SECS))" \
            -v v="$vault" '$2 == c && $3 == v && $1 + 0 >= t { f = 1 } END { exit !f }' "$STATE_DIR/remediated.tsv"; then
            alert "did-not-hold $c (remediated within 24h, stalled again)" "$dry"; return 0
        fi
    done

    local work="" files=""
    run_phases
}

cron_read() {
    CRON_TAB=""
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || return 0
    CRON_TAB="$(export LC_ALL=C; "$CRONTAB_BIN" -l 2>&1)" && return 0
    crontab_is_empty "$?" "$CRON_TAB" && { CRON_TAB=""; return 0; }
    echo "ERR vault-stall: cannot read the crontab: $CRON_TAB" >&2; CRON_TAB=""; return 1
}
cron_entry() { printf '%s\n' "$CRON_TAB" | grep -F "# $TASK_NAME" || true; }

cmd_arm() {
    local force=0 dry=0 vault root runner bash_bin entry
    vault="$(default_vault)"
    while [ $# -gt 0 ]; do
        case "$1" in
            --vault) [ $# -ge 2 ] || { echo "ERR vault-stall: --vault needs a path" >&2; return 1; }
                     vault="$2"; shift 2 ;;
            --force) force=1; shift ;;
            --dry-run) dry=1; shift ;;
            *) echo "ERR vault-stall: unknown arg: $1" >&2; return 1 ;;
        esac
    done
    case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) echo "ERR vault-stall: cron only; Windows is parked" >&2; return 2 ;; esac
    command -v "$CRONTAB_BIN" >/dev/null 2>&1 || { echo "ERR vault-stall: '$CRONTAB_BIN' not on PATH" >&2; return 2; }
    command -v himmel_flock >/dev/null 2>&1 || { echo "ERR vault-stall: flock not on PATH (every run needs it; on macOS: brew install flock)" >&2; return 2; }
    git -C "$vault" rev-parse --git-dir >/dev/null 2>&1 || { echo "ERR vault-stall: not a git repo: $vault" >&2; return 2; }
    vault="$(cd "$vault" && pwd -P)" || return 2
    root="$(resolve_primary)" || { echo "ERR vault-stall: cannot resolve the primary checkout" >&2; return 2; }
    bash_bin="$(command -v bash)"
    cron_read || return 4
    if [ -n "$(cron_entry)" ] && [ "$force" -eq 0 ]; then
        echo "ERR vault-stall: already armed: $TASK_NAME (use --force to replace)" >&2
        return 3
    fi
    runner="$RUNNER_DIR/vault-stall-cadence.sh"
    local pct='%' q="'" quoted
    quoted="'${runner//"$q"/"'\\''"}'"
    entry="7,22,37,52 * * * * ${quoted//"$pct"/\\%} # $TASK_NAME"
    if [ "$dry" -eq 1 ]; then
        echo "DRY vault-stall: would write $runner and install: $entry"
        return 0
    fi
    local guard_rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" vault-stall-cadence-arm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    mkdir -p "$RUNNER_DIR" || return 4
    # shellcheck disable=SC2016  # the runner's own $log must stay literal
    {
        printf '#!/usr/bin/env bash\n# vault-stall runner — generated by vault-stall-cadence.sh arm\n'
        printf 'PATH=%q\nexport PATH\n' "$PATH"
        printf 'log=%q\n' "$RUNNER_DIR/vault-stall-cadence.log"
        printf '[ -f "$log" ] && mv -f "$log" "$log.prev"\n'
        printf '%q %q run --vault %q >> "$log" 2>&1\n' "$bash_bin" "$root/scripts/luna/vault-stall-cadence.sh" "$vault"
        printf '_rc=$?\necho "[exit rc=$_rc]" >> "$log"\nexit "$_rc"\n'
    } > "$runner" || { echo "ERR vault-stall: cannot write the runner $runner" >&2; return 4; }
    chmod +x "$runner" || { echo "ERR vault-stall: cannot chmod the runner $runner" >&2; return 4; }
    { printf '%s\n' "$CRON_TAB" | { grep -vF "# $TASK_NAME" || true; } | sed '/^$/d'; printf '%s\n' "$entry"; } | "$CRONTAB_BIN" - \
        || { echo "ERR vault-stall: crontab install failed" >&2; return 4; }
    observability_register_cadence "$WORKER" 900 "$TASK_NAME"
    echo "vault-stall ARMED: at minute 7, 22, 37 and 52 — $runner (status: bash scripts/luna/vault-stall-cadence.sh status)"
}

status_log() {
    local log="$1" mtime last
    if [ -f "$log" ]; then
        mtime=$(date -r "$log" '+%Y-%m-%d %H:%M' 2>/dev/null \
            || stat -f '%Sm' -t '%Y-%m-%d %H:%M' "$log" 2>/dev/null \
            || echo '?')
        last=$(tail -n 1 "$log" 2>/dev/null | tr -d '\r' || true)  # read-sink-ok: $log is the cadence runner's own log path, never argv or env
        echo "  run log    $log (last write: $mtime)"
        [ -z "$last" ] || echo "             last line: $last"
    else
        echo "  run log    $log (absent — task has not fired yet)"
    fi
}

cmd_status() {
    local entries entry n_entries dup=""
    cron_read || return 1
    entries="$(printf '%s\n' "$CRON_TAB" | cadence_live_entries "# $TASK_NAME")"
    entry=${entries%%$'\n'*}
    if [ -n "$entry" ]; then
        n_entries="$(printf '%s\n' "$entries" | grep -c .)"
        [ "$n_entries" -gt 1 ] && dup=" [DUPLICATE: $n_entries cron entries]"
        echo "ARMED      $TASK_NAME ($(printf '%s' "$entry" | awk '{print $1, $2, $3, $4, $5}'))$dup"
        status_log "$RUNNER_DIR/vault-stall-cadence.log"
    else echo "not armed  $TASK_NAME"; fi
    [ -f "$STATE_DIR/last-run.log" ] && echo "  last stall $(date -r "$STATE_DIR/last-run.log" '+%Y-%m-%d %H:%M' 2>/dev/null)"
    return 0
}

cmd_disarm() {
    local dry=0
    [ "${1:-}" = "--dry-run" ] && dry=1
    cron_read || return 4
    if [ -z "$(cron_entry)" ]; then echo "vault-stall: nothing armed — disarm is a no-op"; return 0; fi
    if [ "$dry" -eq 1 ]; then echo "DRY vault-stall: would remove the $TASK_NAME crontab entry"; return 0; fi
    local guard_rc=0
    bash "$SCRIPT_DIR/../lib/test-run-guard" check --tool "$CRONTAB_BIN" vault-stall-cadence-disarm "$RUNNER_DIR" || guard_rc=$?
    [ "$guard_rc" -ne 77 ] || return 77
    { printf '%s\n' "$CRON_TAB" | grep -vF "# $TASK_NAME" || true; } | "$CRONTAB_BIN" - || return 4
    rm -f "$RUNNER_DIR/vault-stall-cadence.sh"
    observability_unregister_cadence "$WORKER" "$TASK_NAME"
    echo "vault-stall: disarmed"
}

sub="${1:-}"; [ $# -gt 0 ] && shift
case "$sub" in
    run) cmd_run "$@" ;;
    arm) cmd_arm "$@" ;;
    status) cmd_status ;;
    disarm) cmd_disarm "$@" ;;
    *) echo "Usage: vault-stall-cadence.sh <run|arm|status|disarm>" >&2; exit 1 ;;
esac
