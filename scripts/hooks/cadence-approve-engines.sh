#!/usr/bin/env bash
# Cadence-scoped PreToolUse Bash ALLOW hook.
#
# WHY: the daily vault-lint cadence worker runs the
# obsidian-triage:vault-lint skill, whose engine is
#   python <himmel-root>/marketplace/plugins/obsidian-triage/skills/vault-lint/vault_lint.py <vault>
# `python` is deliberately NOT in auto-approve-safe-bash.sh's safe set (it is a
# programmable interpreter), so the literal engine command prompts for approval
# — and a prompt at 04:00 with nobody to answer it wastes the run (a permission plea once killed the vault lint,
# classified as a vacuous "complete"). The runner fires claude in the VAULT cwd (not the himmel
# repo), so the model emits an ABSOLUTE engine path; that path's Windows drive
# colon also breaks the allow-list `:*` prefix syntax, so a static
# `permissions.allow` belt is unreliable here. This hook is the authoritative
# fix: it reads the full command TEXT and decides itself, so neither the static
# matcher's metacharacter bail nor the colon problem can reach it.
#
# This hook grants ONLY the enumerated cadence engine scripts — initially just
# the vault-lint engine. Grow ENGINE_LIST per worker as more cadence engines are
# added (each entry: <binary>:<normalized-path-suffix>, suffix with `\`->`/`).
#
# CONTRACT (inverted vs the block-* hooks; mirrors auto-approve-safe-bash):
#   * NEVER blocks/denies. Worst case it stays silent and the command falls
#     through to the normal permission flow. FAIL-OPEN: missing jq, unparseable
#     input, not-an-enumerated-engine -> silent exit 0, no decision.
#   * Only ever EMITS "allow". The deny-list + block-* deny hooks remain the
#     hard backstop; a deny from them WINS over an allow here.
#   * Wired ONLY in cadence-settings.json (--settings for cadence runs), so
#     interactive sessions are untouched.
#
# SAFETY MODEL — a command is granted ONLY when ALL hold:
#   1. tool_name is Bash.
#   2. No command/process substitution anywhere: no `$(`  `` ` ``  `<(`  `>(`.
#   3. No shell-level redirect to a real file (`>`/`>>` output, `<` input) and
#      no heredoc; only /dev/null sinks and fd-dups (`2>&1`, `<&0`) are
#      tolerated — a grant must never reshape the process's I/O at the shell
#      level.
#   4. The command is read once by the shared command model (scripts/lib/
#      bash-ast.sh, bash_ast_positions, which needs shfmt): every command in it
#      is a plain top-level or piped simple command (no subshell, group,
#      compound, background, wrapper or eval) and is EITHER an enumerated
#      engine invocation, a read-shaped gh api call, OR a benign nav wrapper
#      (cd/pushd), so a `cd <repo> && python <engine> <vault>` paraphrase is
#      covered. Any other command -> fall through (do not grant). Every word is
#      judged as bash hands it to the process (quotes and escapes removed), and
#      relative args are judged against each directory the model says the
#      command can run in. Without shfmt nothing is granted and the message
#      names shfmt.
#   5. An enumerated engine invocation is:
#        binary == python|python3|node|bash   (bare interpreter name; no path,
#                                    no .exe — a `$cmd`/absolute interpreter
#                                    binary is NOT granted: fail-safe).
#                                    It also grants
#                                    THREE engines (harvest-clip-body-batch.py,
#                                    ig-media-fetch.py, x-media-fetch.py) invoked as `uv run
#                                    [--python <ver>] python <script>` — the
#                                    shape their own worker docs use — via
#                                    match_uv_prefix below, optionally preceded
#                                    by the single literal `PYTHONUTF8=1`
#                                    assignment those same docs also use
#                                    (RETASK R2124A: innocuous, unlike
#                                    PYTHONPATH — cannot shadow a module).
#                                    Every other engine still requires the
#                                    bare interpreter with no leading anything.
#        AND the token IMMEDIATELY after the binary (no python interpreter flag
#            such as -c/-m in between, so `python -c "evil" …` is NOT granted)
#            is a LITERAL path (no $ ` or substitution) whose normalised form
#            equals <himmel-root>/<enumerated suffix> EXACTLY, where
#            himmel-root is derived from THIS hook's own location. A tail-only
#            match is not enough — see ROOT ANCHOR.
#            Consequently a RELATIVE engine path is never granted: it depends
#            on a cwd the hook cannot vouch for.
#      Cache root anchor: the obsidian-triage plugin
#      itself RUNS from the Claude Code plugin cache
#      (~/.claude/plugins/cache/himmel/obsidian-triage/<version>/...), so a
#      worker's engine path legitimately resolves there, not just under
#      this checkout -- both are sanctioned copies of the same plugin. The
#      grant additionally requires the cache dir basename to be
#      version-shaped AND the specific engine file to actually exist under it
#      -- stricter than the checkout anchor, since a cache install is
#      optional and its presence on disk is the only proof it is real. Every
#      other rule above and below (bare interpreter, literal-path-only,
#      flag/arg constraints) is unchanged; this only widens WHERE the same
#      enumerated file may live.
#   6. Trailing args are constrained too: an unconstrained trailing-arg grant let an injected `--config <file>`
#      point vault_lint.py's report_path -- join()'d without containment and
#      opened "w" -- at an attacker-writable path riding this hook's auto-allow.
#      Every remaining token after the engine script must be EITHER:
#        - a per-engine safe flag: boolean, no value, cannot redirect I/O (see
#          flag_is_safe; vault-lint's set is `--json`/`--no-report`, derived
#          from its SKILL.md documented flags. `--config` and any future
#          path-valued output flag are deliberately excluded), OR
#        - a path argument that can only ever resolve inside the vault the
#          cadence session is running in: a RELATIVE token with no `..`
#          segment (cannot escape whatever directory it resolves against), or
#          an ABSOLUTE token that names -- or nests under -- the session's own
#          cwd, resolved from this hook's payload `.tool_input.cwd`/`.cwd`
#          field (same field block-graphify-egress.sh / block-terminal-write-
#          fence.sh already trust for their own containment checks; the
#          cadence runner fires claude in the vault cwd -- see the file header
#          above).
#      A token containing `$` (unprovable literal -- the cadence's environment
#      is not something this hook can audit), a leading `~` (tilde expansion),
#      a brace `{`/`}` (brace expansion), a glob metacharacter `*`/`?`/`[`
#      (filename expansion -- all of these are shell-expanded at runtime to a
#      path this hook cannot see from the token text alone), a `..` segment,
#      or an absolute path with no resolvable session cwd is refused:
#      fail-safe, the whole segment (and so the command) falls through
#      ungranted, same posture as every other rule in this file.
#      vault_lint.py's OWN containment (its `--config`/report_path join has
#      none) is a separate, not-yet-fixed engine-side concern -- tracked for a
#      follow-up ticket, out of scope for this hook.
#   7. A `gh api repos/...` segment is ALSO granted, but ONLY
#      when it is READ-shaped -- the harvest/luna-ingest workers only ever read
#      github metadata through this hook, never write it. Granted iff ALL
#      hold: the (quote-reassembled) endpoint right after `api` starts with
#      `repos/`, carries no `$`, and carries no `..`; AND every other token is
#      one of a small explicit safe-flag ALLOWLIST (`--jq`/`-q`, `--paginate`,
#      `--cache`, `--slurp`, `-H`/`--header`, plus the value immediately after
#      a value-taking one of those). RETASK R2124A: this is deliberately an
#      ALLOWLIST, not a denylist of dangerous flags -- a denylist for an
#      external CLI's flag surface is structurally unwinnable (there is
#      always one more flag, and a mangled/escaped token can evade a literal
#      pattern match). See segment_is_gh_read. Any token not on the allowlist
#      -- a write verb, `--hostname`, a non-`repos/` endpoint, or anything
#      unrecognised, escaped or not -- falls through ungranted by the same
#      default branch, same fail-safe posture as every rule above.
#
# No bypass env var — there is nothing to bypass (the hook only grants).
# To DISABLE, remove it from cadence-settings.json.
# bash 3.2-compatible (no mapfile / associative arrays).
set -uo pipefail

# shellcheck source=../lib/prim.sh
. "$(dirname "${BASH_SOURCE[0]}")/../lib/prim.sh" 2>/dev/null

VAULT_LINT_SUFFIX="marketplace/plugins/obsidian-triage/skills/vault-lint/vault_lint.py"
HARVEST_SUFFIX="marketplace/plugins/obsidian-triage/tools/harvest-clip-body-batch.py"
IS_THIN_SUFFIX="marketplace/plugins/obsidian-triage/tools/is-thin-cli.mjs"
EVIDENCE_KIND_SUFFIX="marketplace/plugins/obsidian-triage/tools/lib/evidence-kind.mjs"
DAILY_TIMELINE_SUFFIX="marketplace/plugins/obsidian-triage/tools/daily-timeline.mjs"
IG_MEDIA_FETCH_SUFFIX="marketplace/plugins/obsidian-triage/tools/ig-media-fetch.py"
X_MEDIA_FETCH_SUFFIX="marketplace/plugins/obsidian-triage/tools/x-media-fetch.py"
ENSURE_DEPS_SUFFIX="marketplace/plugins/obsidian-triage/tools/ensure-deps.sh"
FXTWITTER_SUFFIX="marketplace/plugins/obsidian-triage/tools/fxtwitter-enrich.mjs"
REDDIT_ENRICH_SUFFIX="marketplace/plugins/obsidian-triage/tools/reddit-enrich.mjs"
RELATED_NOTES_SUFFIX="marketplace/plugins/obsidian-triage/tools/related-notes.py"
ENGINE_LIST="python:${VAULT_LINT_SUFFIX} python3:${VAULT_LINT_SUFFIX} \
python:${HARVEST_SUFFIX} python3:${HARVEST_SUFFIX} \
python:${IG_MEDIA_FETCH_SUFFIX} python3:${IG_MEDIA_FETCH_SUFFIX} \
python:${X_MEDIA_FETCH_SUFFIX} python3:${X_MEDIA_FETCH_SUFFIX} \
python3:${RELATED_NOTES_SUFFIX} \
node:${IS_THIN_SUFFIX} node:${EVIDENCE_KIND_SUFFIX} node:${DAILY_TIMELINE_SUFFIX} \
node:${FXTWITTER_SUFFIX} node:${REDDIT_ENRICH_SUFFIX} \
bash:${ENSURE_DEPS_SUFFIX}"

if [ "${1:-}" = "--print-engine-list" ]; then
    for entry in $ENGINE_LIST; do
        printf '%s\n' "$entry"
    done
    exit 0
fi

ENGINE_ROOT_POSIX="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd)"
[ -n "$ENGINE_ROOT_POSIX" ] || exit 0
ENGINE_ROOT_MIXED="$ENGINE_ROOT_POSIX"
if command -v cygpath >/dev/null 2>&1; then
    ENGINE_ROOT_MIXED=$(cygpath -m "$ENGINE_ROOT_POSIX" 2>/dev/null || printf '%s' "$ENGINE_ROOT_POSIX")
fi

PLUGIN_CACHE_BASE="$HOME/.claude/plugins/cache/himmel/obsidian-triage"

_lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

path_is_rooted_engine() {
    local cand lc_cand lc_b
    cand="$1"
    [ "$cand" = "${ENGINE_ROOT_POSIX}/$2" ] && return 0
    if [ "$ENGINE_ROOT_MIXED" != "$ENGINE_ROOT_POSIX" ]; then
        lc_cand=$(_lc "$cand")
        lc_b=$(_lc "${ENGINE_ROOT_MIXED}/$2")
        [ "$lc_cand" = "$lc_b" ] && return 0
    fi
    path_is_cache_rooted_engine "$cand" "$2"
}

path_is_cache_rooted_engine() {
    local cand="$1" suf="$2" tail _vd _b vd_posix vd_mixed lc_cand lc_b
    tail="${suf#marketplace/plugins/obsidian-triage/}"
    [ "$tail" != "$suf" ] || return 1
    for _vd in "$PLUGIN_CACHE_BASE"/*/; do
        [ -d "$_vd" ] || continue
        _b="$(basename "$_vd")"
        case "$_b" in ''|*[!0-9.]*|.*|*.|*..*) continue ;; esac
        [ -f "${_vd%/}/$tail" ] || continue
        vd_posix="$(cd "$_vd" 2>/dev/null && pwd)"
        [ -n "$vd_posix" ] || continue
        [ "$cand" = "${vd_posix}/$tail" ] && return 0
        vd_mixed="$vd_posix"
        if command -v cygpath >/dev/null 2>&1; then
            vd_mixed=$(cygpath -m "$vd_posix" 2>/dev/null || printf '%s' "$vd_posix")
        fi
        [ "$vd_mixed" != "$vd_posix" ] || continue
        lc_cand=$(_lc "$cand")
        lc_b=$(_lc "${vd_mixed}/$tail")
        [ "$lc_cand" = "$lc_b" ] && return 0
    done
    return 1
}

is_engine_binary() {
    case "$1" in
        python|python3|node|bash) return 0 ;;
    esac
    return 1
}

match_uv_prefix() {
    local -a w=("$@")
    local n=${#w[@]}
    UV_PREFIX_LEN=0
    [ "$n" -ge 3 ] || return 1
    [ "${w[0]}" = "uv" ] && [ "${w[1]}" = "run" ] || return 1
    local idx=2 ver
    if [ "$idx" -lt "$n" ] && [ "${w[$idx]}" = "--python" ]; then
        ver="${w[$((idx + 1))]:-}"
        case "$ver" in
            ''|*[!0-9.]*|.*|*.|*..*) return 1 ;;
        esac
        idx=$((idx + 2))
    fi
    [ "$idx" -lt "$n" ] && [ "${w[$idx]}" = "python" ] || return 1
    UV_PREFIX_LEN=$((idx + 1))
    return 0
}

path_is_under_session_cwd() {
    local cand="$1" lc_cand lc_root
    [ "$cand" = "$SESSION_CWD_POSIX" ] && return 0
    case "$cand" in "$SESSION_CWD_POSIX"/*) return 0 ;; esac
    [ "$SESSION_CWD_MIXED" != "$SESSION_CWD_POSIX" ] || return 1
    lc_cand=$(_lc "$cand")
    lc_root=$(_lc "$SESSION_CWD_MIXED")
    [ "$lc_cand" = "$lc_root" ] && return 0
    case "$lc_cand" in "$lc_root"/*) return 0 ;; esac
    return 1
}

norm_path() {
    local p="$1"
    # shellcheck disable=SC1003
    printf '%s' "$p" | tr '\\' '/'
}

flag_is_safe() {
    local esuf="$1" flag="$2"
    case "$esuf" in
        "$VAULT_LINT_SUFFIX")
            case "$flag" in
                --json|--no-report) return 0 ;;
            esac
            return 1 ;;
        "$HARVEST_SUFFIX")
            case "$flag" in
                --dry-run|--rescan-flags|--firecrawl-thin| \
                --limit|--date|--scan-only|--firecrawl-budget) return 0 ;;
            esac
            return 1 ;;
        "$IG_MEDIA_FETCH_SUFFIX")
            case "$flag" in
                --dry-run|--include-evidence| \
                --limit|--whisper-model|--apply-digest|--digest-file| \
                --flag-screen|--detail) return 0 ;;
            esac
            return 1 ;;
        "$X_MEDIA_FETCH_SUFFIX")
            case "$flag" in
                --dry-run|--include-evidence|--include-done| \
                --limit|--whisper-model|--apply-digest|--digest-file| \
                --flag-screen|--detail) return 0 ;;
            esac
            return 1 ;;
        "$EVIDENCE_KIND_SUFFIX")
            case "$flag" in
                --type|--url|--tags) return 0 ;;
            esac
            return 1 ;;
        "$DAILY_TIMELINE_SUFFIX")
            case "$flag" in
                --vault|--date|--daily) return 0 ;;
            esac
            return 1 ;;
        "$FXTWITTER_SUFFIX")
            case "$flag" in
                --vault|--limit|--dry-run|--reflag) return 0 ;;
            esac
            return 1 ;;
        "$REDDIT_ENRICH_SUFFIX")
            case "$flag" in
                --vault|--limit|--dry-run|--include-evidence) return 0 ;;
            esac
            return 1 ;;
    esac
    return 1
}

arg_is_vault_safe() {
    local tok="$1" norm
    case "$tok" in *'$'*) return 1 ;; esac
    norm=$(norm_path "$tok")
    [ -n "$norm" ] || return 1
    case "$norm" in '~'*) return 1 ;; esac
    case "$norm" in *'{'*|*'}'*|*'*'*|*'?'*|*'['*) return 1 ;; esac
    case "/$norm/" in */../*) return 1 ;; esac
    case "$norm" in
        /*|[A-Za-z]:/*)
            [ -n "$SESSION_CWD_POSIX" ] || return 1
            path_is_under_session_cwd "$norm" || return 1
            path_is_physically_in_vault "$norm" ;;
        *)
            local b
            for b in "${BASES[@]}"; do
                [ -n "$b" ] || continue
                path_is_physically_in_vault "$b/$norm" "$b" || return 1
            done
            return 0 ;;
    esac
}

path_is_physically_in_vault() {
    local p="$1" root="${2:-$SESSION_CWD_PHYS}" rest="" d real
    while [ ! -e "$p" ] && [ ! -L "$p" ]; do
        rest="/$(basename "$p")$rest"
        d=$(dirname "$p")
        [ "$d" != "$p" ] || return 1
        p="$d"
    done
    if [ -L "$p" ]; then
        return 1
    elif [ -d "$p" ]; then
        real=$(canon_path "$p") || return 1 # swallow-ok: failure refuses the grant
    else
        real=$(canon_path "$(dirname "$p")") || return 1 # swallow-ok: failure refuses the grant
        real="$real/$(basename "$p")"
    fi
    [ -n "$real" ] || return 1
    real="$real$rest"
    [ "$real" = "$root" ] && return 0
    case "$real" in "$root"/*) return 0 ;; esac
    return 1
}

whisper_model_is_safe() {
    local norm b
    norm=$(norm_path "$1")
    case "$norm" in
        tiny|tiny.en|base|base.en|small|small.en|medium|medium.en| \
        large|large-v1|large-v2|large-v3)
            local shadowed=0
            for b in "${BASES[@]}"; do
                [ -n "$b" ] || continue
                if [ -e "$b/$norm" ] || [ -L "$b/$norm" ]; then shadowed=1; fi
            done
            [ "$shadowed" -eq 0 ] && return 0 ;;
    esac
    arg_is_vault_safe "$norm" || return 1
    case "$norm" in
        /*) [ -d "$norm" ] ;;
        *)
            for b in "${BASES[@]}"; do
                [ -n "$b" ] && [ -d "$b/$norm" ] || return 1
            done
            return 0 ;;
    esac
}

script_matches_engine() {
    local bin="$1" script="$2" norm entry ebin esuf
    norm=$(norm_path "$script")
    [ -n "$norm" ] || return 1
    local OLDIFS="$IFS"
    IFS=' '
    for entry in $ENGINE_LIST; do
        ebin="${entry%%:*}"
        esuf="${entry#*:}"
        [ "$ebin" = "$bin" ] || continue
        if path_is_rooted_engine "$norm" "$esuf"; then
            MATCHED_SUFFIX="$esuf"
            IFS="$OLDIFS"; return 0
        fi
    done
    IFS="$OLDIFS"
    return 1
}

segment_is_engine() {
    local -a w=("$@")
    local n=${#w[@]}
    [ "$n" -ge 2 ] || return 1
    local bin script_idx via_uv=0
    if [ "${w[0]}" = "uv" ]; then
        match_uv_prefix "${w[@]}" || return 1
        bin="python"
        script_idx=$UV_PREFIX_LEN
        via_uv=1
    else
        is_engine_binary "${w[0]}" || return 1
        bin="${w[0]}"
        script_idx=1
    fi
    [ "$script_idx" -lt "$n" ] || return 1
    local script="${w[$script_idx]}"
    [ -n "$script" ] || return 1
    # shellcheck disable=SC2016 # '$' is a literal dollar-sign match pattern
    case "$script" in
        *'$'*) return 1 ;;
    esac
    script_matches_engine "$bin" "$script" || return 1
    if [ "$via_uv" -eq 1 ]; then
        case "$MATCHED_SUFFIX" in
            "$HARVEST_SUFFIX"|"$IG_MEDIA_FETCH_SUFFIX"|"$X_MEDIA_FETCH_SUFFIX") ;;
            *) return 1 ;;
        esac
    fi
    local idx=$((script_idx + 1)) tok model_next=""
    while [ "$idx" -lt "$n" ]; do
        tok=$(norm_path "${w[$idx]}")
        idx=$((idx + 1))
        case "$tok" in
            -*) flag_is_safe "$MATCHED_SUFFIX" "$tok" || return 1
                model_next=""
                [ "$tok" = "--whisper-model" ] && model_next=yes ;;
            *)  if [ -n "$model_next" ]; then
                    whisper_model_is_safe "$tok" || return 1
                    model_next=""
                else
                    arg_is_vault_safe "$tok" || return 1
                fi ;;
        esac
    done
    return 0
}

set_bases() {
    local chain b t
    local -a els
    BASES=()
    for chain in "${CHAINS[@]}"; do
        b="$SESSION_CWD_PHYS"
        if [ -n "$chain" ]; then
            IFS=$'\x1f' read -ra els <<< "$chain"
            for t in "${els[@]}"; do
                case "$t" in
                    /*) ;;
                    *) [ -n "$b" ] || return 1; t="$b/$t" ;;
                esac
                b=$(cd -P "$t" 2>/dev/null && pwd -P) || return 1 # swallow-ok: failure refuses the grant
            done
        fi
        BASES+=("$b")
    done
    [ "${#BASES[@]}" -gt 0 ]
}

nav_target_is_contained() {
    local norm p real root b
    # shellcheck disable=SC1003 # '\' is a literal backslash match pattern
    case "$1" in *'\'*) return 1 ;; esac
    norm=$(norm_path "$1")
    case "$norm" in ''|-*|+*) return 1 ;; esac
    case "$norm" in
        *'$'*|'~'*|*'{'*|*'}'*|*'*'*|*'?'*|*'['*) return 1 ;;
    esac
    case "/$norm/" in */../*) return 1 ;; esac
    root=$(cd -P "$ENGINE_ROOT_POSIX" 2>/dev/null && pwd -P) || return 1 # swallow-ok: failure refuses the grant
    for b in "${BASES[@]}"; do
        case "$norm" in
            /*) p="$norm" ;;
            *)  [ -n "$b" ] || return 1
                p="$b/$norm" ;;
        esac
        real=$(cd -P "$p" 2>/dev/null && pwd -P) || return 1 # swallow-ok: failure refuses the grant
        [ -n "$real" ] || return 1
        if [ -n "$SESSION_CWD_PHYS" ] && [ "$real" = "$SESSION_CWD_PHYS" ]; then
            continue
        fi
        [ "$real" = "$root" ] || return 1
    done
    return 0
}

segment_is_gh_read() {
    local -a w=("$@")
    local n=${#w[@]}
    [ "$n" -ge 3 ] || return 1
    [ "${w[0]}" = "gh" ] && [ "${w[1]}" = "api" ] || return 1
    local endpoint
    endpoint=$(norm_path "${w[2]}")
    [ -n "$endpoint" ] || return 1
    # shellcheck disable=SC2016 # '$' is a literal dollar-sign match pattern
    case "$endpoint" in *'$'*) return 1 ;; esac
    case "$endpoint" in repos/*) ;; *) return 1 ;; esac
    case "$endpoint" in *'..'*) return 1 ;; esac
    local idx=3 tok
    while [ "$idx" -lt "$n" ]; do
        tok=$(norm_path "${w[$idx]}")
        idx=$((idx + 1))
        case "$tok" in
            --paginate|--slurp) ;;
            --jq|-q|--cache|-H|--header)
                [ "$idx" -lt "$n" ] || return 1
                idx=$((idx + 1)) ;;
            *) return 1 ;;
        esac
    done
    return 0
}

IFS= read -r -d '' _CAE_JQ <<'CAE_JQ_EOF' || true # swallow-ok: read -d '' returns 1 at the heredoc's end
def ctl: test("[\u0001-\u001f\u007f]");
def okredir:
  .hdoc == false
  and (.fd == null or (.fd | type == "string" and test("^[0-9]+$")))
  and .w != null and .w.t == "lit" and (.w.g | not)
  and ( ((.op | IN(">", ">>", "&>", "&>>")) and .w.v == "/dev/null")
        or (.op == ">&" and (.w.v | test("^[0-9]$")))
        or (.op == "<&" and (.w.v | test("^[0-9-]$"))) );
def okpos:
  .opaque == null and ((.via | length) == 0)
  and (.in | all(. == "pipe"))
  and ((.cwd | length) > 0)
  and (.cwd | all(. != null and all(type == "string" and length > 0 and (ctl | not))))
  and (.redirs | all(okredir))
  and .prog != null and ((.argv | length) > 0)
  and (.argv | all(.t == "lit" and (.g | not) and (.v | ctl | not)))
  and .argv[0].v == .prog
  and (((.assigns | length) == 0) or (.prog == "uv" and .assigns == ["PYTHONUTF8"]));
if length > 0 and all(okpos) then
  .[] | ("P" + .prog),
        (if (.assigns | length) > 0 then "U" else empty end),
        (.cwd[] | "C" + join("\u001f")),
        (.argv[] | "A" + .v),
        "E"
else "REFUSE" end
CAE_JQ_EOF

if ! { [ -r "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/lib/hook-jq.sh"; } 2>/dev/null; then echo "cadence-approve-engines.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
emit_allow() {
    local reason
    reason=$(printf 'cadence-approve-engines: %s' "$1" | jq -Rs . 2>/dev/null) || reason='"enumerated cadence engine"'
    printf '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"allow","permissionDecisionReason":%s}}\n' "$reason"
    exit 0
}

command -v jq >/dev/null 2>&1 || exit 0
input=$(cat 2>/dev/null || true)
[ -n "$input" ] || exit 0
tool=$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null || true)
[ "$tool" = "Bash" ] || exit 0
cmd=$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null || true)
[ -n "$cmd" ] || exit 0

cwd_raw=$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null || true)
SESSION_CWD_POSIX=""
SESSION_CWD_MIXED=""
SESSION_CWD_PHYS=""
if [ -n "$cwd_raw" ]; then
    # shellcheck disable=SC1003 # '\\' is tr's two-char escape for one backslash
    cwd_folded=$(printf '%s' "$cwd_raw" | tr '\\' '/')
    SESSION_CWD_POSIX="$(cd "$cwd_folded" 2>/dev/null && pwd)"
    SESSION_CWD_PHYS="$(cd -P "$cwd_folded" 2>/dev/null && pwd -P)" # swallow-ok: empty leaves relative args to the lexical check
    if [ -n "$SESSION_CWD_POSIX" ]; then
        if command -v cygpath >/dev/null 2>&1; then
            SESSION_CWD_MIXED=$(cygpath -m "$SESSION_CWD_POSIX" 2>/dev/null || printf '%s' "$SESSION_CWD_POSIX")
        else
            SESSION_CWD_MIXED="$SESSION_CWD_POSIX"
        fi
    fi
fi

# shellcheck disable=SC2016 # the single-quoted $( etc. are literal match patterns
case "$cmd" in
    *'$('*|*'`'*|*'<('*|*'>('*)        exit 0 ;;
esac

names_candidate=0
for entry in $ENGINE_LIST; do
    case "$cmd" in *"${entry##*/}"*) names_candidate=1; break ;; esac
done
case "$cmd" in *gh*) names_candidate=1 ;; esac
[ "$names_candidate" -eq 1 ] || exit 0

ast_lib="$(dirname "${BASH_SOURCE[0]}")/../lib/bash-ast.sh"
# shellcheck source=../lib/bash-ast.sh
if ! { [ -r "$ast_lib" ] && . "$ast_lib"; } 2>/dev/null; then
    exit 0
fi
ast_rc=0
pos=$(bash_ast_positions "$cmd" 2>/dev/null) || ast_rc=$? # swallow-ok: the rc is read next
if [ "$ast_rc" -ne 0 ]; then
    if [ "$ast_rc" -eq 2 ]; then
        echo "cadence-approve-engines: shfmt not on PATH, so this command that names a cadence engine or gh api cannot be read and is not auto-approved; it falls through to the normal permission flow. $BASH_AST_SHFMT_INSTALL" >&2
    fi
    exit 0
fi
lines=$(printf '%s' "$pos" | jq -r "$_CAE_JQ" 2>/dev/null) || exit 0 # swallow-ok: a jq failure exits 0 with no grant
[ -n "$lines" ] && [ "$lines" != "REFUSE" ] || exit 0

saw_engine=0
utf8_pos=0
cur_prog=""
CHAINS=()
WORDS=()
BASES=("")
while IFS= read -r line; do
    case "$line" in
        P*) cur_prog="${line#P}"; CHAINS=(); WORDS=() ;;
        U) utf8_pos=$((utf8_pos + 1)) ;;
        C*) CHAINS+=("${line#C}") ;;
        A*) WORDS+=("${line#A}") ;;
        E)
            set_bases || exit 0
            case "$cur_prog" in
                cd|pushd)
                    [ "${#WORDS[@]}" -eq 2 ] && nav_target_is_contained "${WORDS[1]}" || exit 0 ;;
                gh)
                    segment_is_gh_read "${WORDS[@]}" || exit 0
                    saw_engine=1 ;;
                *)
                    segment_is_engine "${WORDS[@]}" || exit 0
                    saw_engine=1 ;;
            esac ;;
        *) exit 0 ;;
    esac
done <<< "$lines"
[ "$saw_engine" -eq 1 ] || exit 0

utf8_all_text=${cmd//PYTHONUTF8=/}
utf8_ok_text=${cmd//PYTHONUTF8=1 uv /}
[ $(((${#cmd} - ${#utf8_all_text}) / 11)) -eq "$utf8_pos" ] || exit 0
[ $(((${#cmd} - ${#utf8_ok_text}) / 16)) -eq "$utf8_pos" ] || exit 0

emit_allow "enumerated cadence engine or read-only gh api call"
