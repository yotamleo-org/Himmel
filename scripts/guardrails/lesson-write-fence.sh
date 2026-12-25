#!/usr/bin/env bash
# scripts/guardrails/lesson-write-fence.sh - structural write-fence over
# enforcement-path files, for the lesson-loop.
#
# WHY: the self-evolving loop (lessons -> tickets/draft-PRs) is PROPOSE-ONLY.
# It must never be able to widen or disable the guards that would otherwise
# catch a bad proposal (guardrails/hooks/settings/pre-commit/CLAUDE.md/...).
# This fence is defense-in-depth UNDER the CR/operator-merge primary gate,
# not a replacement for it: a determined bypass via an out-of-charter shape
# (see below) is still caught by CR + operator review before merge.
#
# Two modes:
#
#   check <path>...   (CLI mode, for the future lesson-loop dispatcher and
#                       for tests). Evaluates ALWAYS - no env gate, the
#                       caller explicitly asked. Prints one line per path:
#                         deny\t<class>\t<path>
#                         allow\t-\t<path>
#                       Exit 2 if any path denies, 0 if all allow. Any error
#                       (unreadable/malformed policy, no jq, no paths given)
#                       is itself a deny-shaped exit 2 with a reason on
#                       stderr.
#
#   hook mode (default): PreToolUse JSON on stdin.
#     1. `[ "${HIMMEL_LESSON_LOOP:-0}" = "1" ] || exit 0` - inert otherwise
# The thin hook
#        (block-lesson-enforcement-writes.sh) also fast-exits on this; the
#        double-gate is deliberate so this fence stays safe under direct
#        invocation too.
#     2. Once active: strict. No jq on PATH, or malformed JSON on stdin ->
#        DENY (the loop is fully automated; there is no human to mis-serve
#        by fail-closing here).
#     3. Edit|Write|NotebookEdit|MultiEdit: classify `.tool_input.file_path`
#        and `.tool_input.notebook_path` (MultiEdit carries one top-level
#        file_path). Any deny-list hit -> exit 2, stderr names the class +
#        why + the propose-only recovery (file a ticket / draft-PR body
#        proposing the change; enforcement edits are operator-lane).
#     3b. apply_patch (Codex's create/edit envelope - it has no
#        Edit/Write/NotebookEdit/MultiEdit tool at all): no `.tool_input.
#        file_path` either - every target lives inside `*** Add File:`/
#        `*** Update File:`/`*** Delete File:` lines in `.tool_input.command`
#        instead. Every such target is extracted and classified through the
#        SAME `classify_target` as step 3; any deny-list hit on ANY target
#        denies the whole call. A command carrying NONE of these lines
#        (malformed/unparseable patch text) is itself a DENY under
#        HIMMEL_LESSON_LOOP=1 - fail-closed, matching every other malformed-
#        input case in this file (see point 2 above).
#     4. Bash|PowerShell: an ARCHITECTURE INVERSION, not
#        another shape patch. A DENY-LIST of known writers needs one more per-verb
#        write-shape gap each time (glued redirects,
#        `-tDIR` attached, PowerShell built-in aliases, `ln -sf`,
#        `truncate`, `mkdir`, ...) - a known convergence signature: every
#        adversarial review finds a NEW write shape the deny-list misses,
#        because enumerating "every way to write a file" is an open set.
#        This design inverts to a READ-ONLY ALLOW-LIST instead: a small closed
#        set of command-position verbs PROVEN to only read are exempt from
#        operand checking; every OTHER verb - known writer, unknown
#        mutator, or a future tool this fence has never heard of - has ALL
#        its operands scanned as write-target candidates. This closes the
#        deny-list treadmill structurally: `ln`, `truncate`, `mkdir`, and
#        any verb not yet invented are covered for free, because the rule
#        is "not proven safe" rather than "known unsafe".
#          a. REDIRECT TARGETS ALWAYS DENY, position/verb-independent
#             (`_scan_redirects`, no exemption even for an allow-listed
#             verb: `cat file > scripts/hooks/a.sh` still writes). Every
#             token is checked for an operator ANYWHERE inside it, not just
#             a leading position, because this fence's word-splitter (like
#             graphify-fence's) only splits on whitespace - a real shell's
#             own `>`/`<` metacharacter-splitting never happens here, so
#             `echo x>scripts/hooks/a.sh` arrives as ONE token
#             (`x>scripts/hooks/a.sh`) and the target must be extracted from
#             inside it. Covers the standalone forms (`>`, `>>`, `<`, a lone
#             `N>`/`N>>` for ANY number of digits N, not just
#             single-digit) and any GLUED form (`word>file`, `word>>file`,
#             `N>file`, `>file`, `>>file`) alongside `dd`'s `of=TARGET`
#             convention (same position/verb-independent treatment - an
#             unambiguous key, and `dd` is not allow-listed either way).
#             `>|` (noclobber-override) and `>&` (both-streams-to-a-FILE) are
#             normalized to a plain `> ` in `evaluate_command`, BEFORE the
#             `;`/`|`/`&` clause split, so their target lands in this same
#             scan instead of being stranded across the split;
#             see `evaluate_command`'s own header comment for the mechanics.
#             ACCEPTED: `<` (a READ) denies exactly like `>` here - this
#             fence cannot tell redirect direction apart from a bare
#             operator any more reliably than it tells shell dialects apart;
#             over-blocking a rare `cmd < enforcement-file` shape is the
#             accepted safe-direction cost, consistent with every other
#             over-deny already accepted in this file.
#          b. Resolve the command-position VERB, after skipping leading
#             `VAR=val` assignments (any letter-case, `[A-Za-z_]
#             [A-Za-z0-9_]*=`) and the common wrappers `command`/
#             `exec`/`builtin`/`nohup`/`time`/`nice` (transparent) and
#             `env`/`sudo`/`timeout` (consume their own flags/duration
#             first) - `_clause_head_idx`, adapted from graphify-fence.sh's
#             wrapper walk. Wrappers may chain. `git commit`
#             names no target file at the git-hook-routing layer but IS a
#             candidate here (see `c.` below - `commit` is not a read verb).
#             `_check_git_hook_routing` (see the PLUS section
#             below) resolves its own git-clause head through this same
#             function, so `command git ...`/`env git ...`/`sudo git ...`/
#             `timeout N git ...` are recognized as git clauses instead of
#             bypassing hook-routing detection because the wrapper token sat
#             in position 0.
#          c. PROVEN-READ-ONLY allow-list (`_verb_is_read_only`) - exempt
#             from operand checking entirely: `cat`/`bat`/`tac`/`nl`/`less`/
#             `more`/`head`/`tail`/`grep`/`egrep`/`fgrep`/`rg`/`ripgrep`/
#             `ag`/`ls`/`dir`/`tree`/`wc`/`diff`/`cmp`/`comm`/`stat`/`file`/
#             `md5sum`/`sha1sum`/`sha256sum`/`shasum`/`cksum`/`cut`/`sort`/
#             `uniq`/`od`/`xxd`/`hexdump`/`column`/`jq`/`yq`/`true`/`:`/
#             `test`/`[`/`echo`/`printf`/the PowerShell readers `Get-Content`
#             (`gc`/`type`)/`Get-ChildItem` (`gci`)/`Select-String` (`sls`)/
#             `Measure-Object`/`Format-*`/`Write-Output`/`Write-Host`, and
#             `awk` (its own internal `> file` inside a program string is a
#             pre-existing accepted gap, and a REAL shell redirect around it
#             is still caught by `a.` regardless of `awk`'s allow-listing).
#             Four things are CLAUSE-CONDITIONAL rather than static
#             membership: `sed` (exempt unless `-i`/`-i<suffix>` is present
#             anywhere in the clause - plain `sed` never writes its input),
#             `find` (exempt unless `-delete`/`-exec`/`-execdir` is present -
#             those turn a traversal into a mutator; `find ... -exec rm {}
#             \;`'s DEFERRED argument is still not statically fenceable,
#             same class of gap as `xargs`), `git` (exempt only for
#             `status`/`log`/`diff`/`show`/`cat-file`/`rev-parse`/
#             `ls-files`/`blame`, or `config` carrying `--get`/`--get-all` -
#             `_git_is_read_only`; every other git verb, including bare
#             `add`/`rm`/`commit`/`config` writes, is a candidate), and the
#             interpreters `node`/`python`/`python3`/`bash`/`sh`/`pwsh`/
#             `bun`/`deno` - exempt
#             ONLY when executing a SCRIPT FILE, i.e. no inline-eval flag is
#             present (consistent with the already-allowed `bash
#             scripts/hooks/test-x.sh`); an inline-eval flag - node/bun/deno
#             `-e`/`--eval`, python `-c`, bash/sh `-c`, pwsh
#             `-Command`/`-c`/`-EncodedCommand` - makes the interpreter NOT
#             exempt, and `process_clause_for_write` runs
#             `_clause_has_enforcement_signal` over the clause's RAW text
#             (not the split token array - an eval string's target lives
#             inside a quoted argument, not a bare operand token) and denies
#             on a hit (`python -c "open('scripts/hooks/x.sh','w')..."`,
#             `node -e "fs.writeFileSync('scripts/guardrails/x.sh',...)"`),
#             allows otherwise (`python -c "print(1)"`). ACCEPTED: the
#             substring scan is coarse - a target path built by STRING
#             CONCATENATION inside the eval never appears as a literal
#             substring and is not caught (same class of gap as `git
#             apply`/`patch`'s diff-body target). A reader with a writing option
#             (`sort -o`, `awk -i`, `yq -i`) or a second `uniq` file is a
#             candidate again. A pipe into a shell is inline eval when the
#             protected path stands anywhere in the same command line.
#          d. Everything else (`_operand_targets`): EVERY non-redirect
#             operand of a non-exempt verb is a write-target candidate,
#             scanned uniformly - no more per-verb source/target carve-outs
#             (this DROPS the old `cp`-source read exemption: `cp
#             scripts/guardrails/lib.sh /tmp/x` now denies on the source
#             too, since `cp` itself is not proven read-only; safe-direction
#             regression, not a bug - use `cat`/`grep` to inspect an
#             enforcement file instead of `cp`-ing it out). Bare relative
#             operands are candidates too regardless of `is_path_like` (the
#             verb's own grammar already says it is a file operand).
#             A dash-prefixed token contributes only its
#             INLINE value: PowerShell/long-option `-Path:X`/`-Path=X`/
#             `--target-directory=X` (`_ps_inline_value`, first `:`/`=`
#             after the leading dash) and the `cp`/`install` GLUED short
#             flag `-tDIR`. The SPACE
#             forms (`-t DIR`, `--target-directory DIR`, `-Path VALUE`, ...)
#             need no special handling: the un-dashed value token gets
#             classified on its own next iteration regardless of which flag
#             preceded it - this is what makes `Copy-Item`'s free-form
#             argument order, and `Copy-Item`'s SOURCE, land the same way
#             `mv`'s source does, without a PowerShell-specific dispatch.
#             `-Value`/`-Value:x`/`-Value=x` (any case, space form skips its
#             value token too) are skipped everywhere, not just for three
#             named PowerShell cmdlets: that
#             parameter name conventionally holds literal CONTENT being
#             written, not a target - `Set-Content /tmp/ok.txt -Value
#             scripts/hooks/a.sh` still writes only `/tmp/ok.txt`. `-Value`
#             can still SMUGGLE a path-shaped string as content, but content
#             is not a write target, so no classification is needed there.
#             A read-shaped command (verb on the allow-list) touching an
#             enforcement path is otherwise ALLOWED (the loop may read the
#             gates it learns from) - this is the property the whole
#             inversion exists to preserve.
#        PLUS one non-file shape, unconditional regardless of the above: any
#        `git`/`git.exe` clause carrying a
#        hook-routing config key - `core.hooksPath` (bare `git config
#        core.hooksPath X`, `git config --unset core.hooksPath`, or
#        attached `git -c core.hooksPath=X <anything>`) or
#        `include.path`/`includeif.*` (same three forms - `git config --add
#        include.path X`, `git config --unset include.path`, `git -c
#        include.path=X <anything>`, or an `includeif.<condition>.path`
#        key) - denies (exit 2), since any of these can disable or reroute
#        every pre-commit/pre-push gate without writing any deny-listed
#        file (an included config file can itself set `core.hooksPath`). A
#        real `--get`/`--get-all` token anywhere in the clause is a read
#        carve-out and is allowed. Every token in the clause is passed
#        through `_strip_wrap` before this match: a
#        quoted key - `git -c 'core.hooksPath=X' commit`,
#        `git config "core.hooksPath" X` - would otherwise arrive as one
#        token still carrying its surrounding quote chars and never match
#        the bare key; the `--get`/`--get-all` carve-out check is stripped
#        the same way.
#        PLUS one more non-file shape: process substitution
#        (`>(...)`/`<(...)`) with a PROVEN-READ-ONLY outer verb previously
#        slipped past the whole model - `echo x > >(tee scripts/hooks/a.sh)`
#        and `cat foo > >(tee scripts/hooks/a.sh)` both allowed, because the
#        outer verb (`echo`/`cat`) hits the `4.c` read-only short-circuit and
#        returns allow before the inner `tee` (a REAL write, once bash
#        actually runs the substitution) is ever examined; the redirect scan
#        (`4.a`) only classifies the token immediately after the `>`, which
#        is the procsub opener itself (`>(tee`), not the writer buried inside
#        it. `_clause_has_procsub` scans every token of the clause for a
#        bare `>(` or `<(` substring; if found, `_clause_has_enforcement_signal`
#        (the same coarse substring scan used for interpreter
#        inline-eval, `4.c` above) runs over the clause's RAW text and denies
#        on a hit - UNCONDITIONALLY, before the verb is even resolved, so no
#        outer-verb exemption (read-only allow-list OR interpreter) can short
#        -circuit past it. No hit -> allow (`echo x > >(tee /tmp/ok.txt)`).
#        ACCEPTED: same coarse-scan posture as `4.c`'s inline-eval check - a
#        target path built by STRING CONCATENATION inside the procsub is not
#        a literal substring and is not caught; and a clause carrying an
#        INPUT procsub of an enforcement path (`diff <(cat
#        scripts/guardrails/lib.sh) ...`) denies too under this same
#        substring scan even though that procsub only reads - safe-direction
#        over-block, consistent with `4.a`'s `<` treatment.
#     5. Any other tool -> exit 0.
#
# ACCEPTED out-of-charter limitations (the CR/operator-merge gate is the
# load-bearing backstop for these, same posture as the sibling fences):
#   - `git apply` / `patch`: the target path lives inside the diff BODY, not
#     as a command token - not statically detectable.
#   - inline interpreter writers (`python -c "..."`, `node -e "..."`):
#     (`_clause_has_enforcement_signal`, see `4.c` above) denies these when
#     the eval string contains an enforcement-path signal as a literal
#     substring, but a target path assembled via STRING CONCATENATION inside
#     the eval (`'scripts/' + 'hooks/' + name`, `os.path.join(...)`) never
#     appears as one contiguous substring and is not caught - the target is
#     inside a quoted/computed string, not a bare token, so this remains an
#     accepted residual gap, narrow but not closed.
#   - process substitution (`>(...)`/`<(...)`) is COVERED (see
#     the `PLUS` section after `4.`'s git hook-routing shape-deny above) via
#     the same coarse `_clause_has_enforcement_signal` substring scan as the
#     interpreter inline-eval check, and carries the identical residual: a
#     target path built by STRING CONCATENATION inside the procsub
#     (`'scripts/' + 'hooks/' + name`) never appears as one literal
#     substring and is not caught - same class of gap as the inline-eval
#     residual immediately above.
#   - `awk`'s internal `> file` inside a program string is invisible to
#     operand scanning once the verb is exempt (see `4.c`). A REAL shell
#     redirect wrapped
#     around it (`awk'...' file > scripts/hooks/a.sh`) is still
#     caught by the position/verb-independent redirect scan (`4.a`).
#   - wrapper / quoting displacement: `_clause_head_idx` (`4.b`) now handles
#     the common wrappers (`exec`/`command`/`builtin`/`nohup`/`time`/`nice`/
#     `env`/`sudo`/`timeout`, chainable), closing the gap for those - the
#     remaining gap is a write verb reached through an UNRECOGNIZED wrapper
#     or a user-defined shell alias/function, which shares the command-text
#     scanning limits documented on block-terminal-write-fence.sh. (PowerShell
#     BUILT-IN aliases - `sc`/`ac`/`ni`/`ri`/`del`/`erase`/`rd`/`copy`/`cpi`/
#     `move`/`mi`/`ren`/`rni` - need no special handling at all any more:
#     none of them is on the round-4 read-only allow-list, so they fall
#     through to the same all-operand scan as their full cmdlet names for
#     free - the inversion's whole point.)
#   - `find ... -exec CMD {} \;` / `find ... | xargs CMD`: the DEFERRED
#     command's own arguments are materialised at runtime, not statically
#     detectable from the `find`/`xargs` clause's own tokens (same class of
#     gap as `git apply`/`patch`, above) - `find` losing its read-only
#     exemption on `-exec`/`-delete`/`-execdir` (`4.c`) only covers `find`'s
#     OWN direct mutation, not an exec'd command's.
#   - `<` (input redirection) denies like `>` (`4.a`) even though nothing is
#     written - the redirect scan cannot distinguish direction any more
#     reliably than it distinguishes shell dialects; accepted over-block.
#   - Hook-routing git config handling (`core.hooksPath`, `include.path`,
#     `includeif.*`) is SHAPE-detected (git/git.exe command-position token
#     + a matching config-key token), not file-detected - a value spread
#     across an unusual quoting form could evade the scan. (A single layer
#     of surrounding quotes on the key token IS stripped before matching;
#     a wrapper ahead of the git token - `command`/`env`/`sudo`/
#     `timeout`/... - is resolved via `_clause_head_idx`, closing
#     that half of the gap - see `4.` above; multi-layer or otherwise
#     unusual quoting, or a wrapper this fence does not recognize, remains a
#     gap.)
#
# Cross-drive fail-closed: a Windows drive-RELATIVE `X:tail` token
# resolves against Windows' PER-DRIVE current directory for X, not the process
# cwd, so the cwd anchor is exact only when the cwd is itself on drive
# X. `classify_target` now consults `_cross_drive_relative` FIRST and classifies
# the token as a `cross-drive` DENY unless its drive letter is provably the
# cwd's. Same-drive `X:tail` anchors exactly as before; drive-ROOTED `X:/tail`
# is cwd-independent and untouched. Maintained in lockstep with the twin in
# graphify-fence.sh.
#
# Path normalization: `_abs` / `_normalize` / `_lc` are the graphify-fence.sh
# helpers (`_abs` gains an explicit cwd-override 2nd arg here, since a hook
# payload's cwd - `.tool_input.cwd // .cwd // $PWD` - is not always the
# process's real $PWD). Prefix entries match against the REPO-RELATIVE path,
# where "repo" is resolved via the NEAREST EXISTING ANCESTOR directory
# (walk up from the candidate's parent until a directory exists, then
# `git -C <dir> rev-parse --show-toplevel`) - so a brand-new nested path
# whose immediate parent doesn't exist yet still resolves correctly. Unlike
# graphify-fence's marker stat-walks, this fence has no on-disk marker
# lookup, so the ancestor walk + git call both run against the LEXICALLY
# NORMALIZED form (not the raw candidate) - this is what makes a `..`
# traversal resolve to its collapsed target without requiring the
# intermediate (traversed-through) directory to actually exist.
#
# Shell options: `set -uo pipefail; set -f` (graphify-fence's model, not
# block-terminal-write-fence's `set -e`). `set -f` is load-bearing: without
# it a glob in a write-shape token (`rm scripts/hooks/*.sh`) would
# pathname-expand during this script's own word-split, before
# classification ever sees the literal token.
#
# Fail-closed clamp: an EXIT trap converts any abnormal exit (rc not in
# {0,2}) into exit 2. In hook mode it is armed ONLY once past the env gate
# (an inactive session must never be blocked by a bug in this fence). check
# mode bypasses the env gate entirely and therefore arms the clamp itself,
# first thing after mode detection, so its own errors also land as exit 2.
#
# Env override for tests: LESSON_FENCE_POLICY (policy path; default
# <script-dir>/enforcement-paths.json).
#
# Exit codes: 0 = allow; 2 = deny (stderr carries the reason; check mode
# also writes a per-path verdict to stdout).
set -uo pipefail
set -f

deny() {
    echo "lesson-write-fence: DENY $1" >&2
    exit 2
}

# shellcheck disable=SC2329,SC2317 # invoked indirectly via `trap ... EXIT`
_on_exit() {
    local rc=$?
    case "$rc" in
        0|2) exit "$rc" ;;
        *)   echo "lesson-write-fence: DENY abnormal exit (rc=$rc); fail-closed" >&2; exit 2 ;;
    esac
}

_init_paths() {
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    POLICY="${LESSON_FENCE_POLICY:-$SCRIPT_DIR/enforcement-paths.json}"
    # shellcheck source=./lib.sh
    # shellcheck disable=SC1091
    if ! { [ -r "$SCRIPT_DIR/lib.sh" ] && . "$SCRIPT_DIR/lib.sh"; } 2>/dev/null; then
        deny "cannot source guardrails/lib.sh — refusing to evaluate (fail-closed)"
    fi
}

if ! { [ -r "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh" ] && . "${BASH_SOURCE[0]%/*}/../hooks/lib/hook-jq.sh"; } 2>/dev/null; then echo "lesson-write-fence.sh: lib/hook-jq.sh missing; jq loads the user library" >&2; fi
_require_jq() {
    command -v jq >/dev/null 2>&1 || deny "jq not found on PATH; cannot evaluate (fail-closed)"
}

_lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

_strip_wrap() {
    local p="$1"
    p="${p%\"}"; p="${p#\"}"
    p="${p%\'}"; p="${p#\'}"
    p="${p%\`}"; p="${p#\`}"
    printf '%s' "$p"
}

_abs() {
    local p; p="$(_strip_wrap "$1")"
    local base="${2:-$PWD}"
    p="${p//\\//}"
    # shellcheck disable=SC2088 # the "~/" is a literal case-pattern, not an expansion
    case "$p" in
        "~")   p="$HOME" ;;
        "~/"*) p="$HOME/${p#\~/}" ;;
    esac
    case "$p" in
        /*)          : ;;
        [A-Za-z]:/*) : ;;
        [A-Za-z]:*)  p="$base/${p#?:}" ;;
        *)           p="$base/$p" ;;
    esac
    printf '%s' "$p"
}

_normalize() {
    local p="$1"
    p="${p//\\//}"
    local prefix=""
    case "$p" in
        [A-Za-z]:/*) prefix="${p%%:*}:"; p="${p#[A-Za-z]:}" ;;
    esac
    local seg result="" oldIFS="$IFS"
    IFS='/'
    # shellcheck disable=SC2086 # intentional split on '/'
    set -- $p
    IFS="$oldIFS"
    for seg in "$@"; do
        case "$seg" in
            ''|.) : ;;
            ..)   result="${result%/*}" ;;
            *)    result="$result/$seg" ;;
        esac
    done
    printf '%s%s' "$prefix" "${result:-/}"
}

_drive_of() {
    local p; p="$(_normalize "$1")"
    case "$p" in
        [A-Za-z]:/*) _lc "${p%%:*}" ;;
        *)           printf '' ;;
    esac
}

_cross_drive_relative() {
    local t tdrive bdrive
    t="$(_strip_wrap "${1:-}")"
    t="${t//\\//}"
    case "$t" in
        [A-Za-z]:/*) return 1 ;;
        [A-Za-z]:*)  : ;;
        *)           return 1 ;;
    esac
    tdrive="$(_lc "${t%%:*}")"
    bdrive="$(_drive_of "${2:-}")"
    [ -n "$bdrive" ] || return 0
    [ "$tdrive" = "$bdrive" ] && return 1
    return 0
}

# shellcheck disable=SC2329,SC2317 # currently unreferenced here; see comment above
is_path_like() {
    local t="$1"
    case "$t" in
        *://*) return 1 ;;
    esac
    case "$t" in
        */*|*\\*)     return 0 ;;
        "."|"..")     return 0 ;;
        [A-Za-z]:*)   return 0 ;;
        *.md|*.markdown|*.json|*.txt|*.py|*.js|*.ts|*.sh|*.html|*.htm|*.csv|*.yaml|*.yml|*.toml|*.rs|*.go|*.java|*.rb|*.c|*.h|*.cpp)
                      return 0 ;;
    esac
    return 1
}

_nearest_toplevel() {
    local p="$1" d prev=""
    d="${p%/*}"
    [ "$d" = "$p" ] && d=""
    while [ -n "$d" ] && [ "$d" != "$prev" ]; do
        if [ -d "$d" ]; then
            git -C "$d" rev-parse --show-toplevel 2>/dev/null
            return
        fi
        prev="$d"
        case "$d" in
            */*) d="${d%/*}" ;;
            *)   d="" ;;
        esac
    done
    printf ''
}

ENTRY_MATCH=(); ENTRY_VALUE=(); ENTRY_VALUE_LC=(); ENTRY_CLASS=(); ENTRY_WHY=(); ENTRY_COUNT=0

_cache_entry_value_lc() {
    ENTRY_VALUE_LC=()
    local i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        ENTRY_VALUE_LC+=("$(_lc "${ENTRY_VALUE[$i]}")")
        i=$((i+1))
    done
}

load_policy() {
    _require_jq
    if [ ! -f "$POLICY" ] || [ ! -r "$POLICY" ]; then
        deny "enforcement-paths policy not found or unreadable: $POLICY (fail-closed)"
    fi
    if ! jq -e '.entries | type == "array"' "$POLICY" >/dev/null 2>&1; then
        deny "enforcement-paths policy is malformed or missing .entries: $POLICY (fail-closed)"
    fi
    ENTRY_MATCH=(); ENTRY_VALUE=(); ENTRY_CLASS=(); ENTRY_WHY=()
    local m v c w
    while IFS=$'\t' read -r m v c w; do
        ENTRY_MATCH+=("$m"); ENTRY_VALUE+=("$v"); ENTRY_CLASS+=("$c"); ENTRY_WHY+=("$w")
    done < <(jq -r '.entries[] | [.match, .value, .class, .why] | @tsv' "$POLICY" 2>/dev/null)
    ENTRY_COUNT=${#ENTRY_MATCH[@]}
    [ "$ENTRY_COUNT" -gt 0 ] || deny "enforcement-paths policy has zero entries (fail-closed): $POLICY"
    _cache_entry_value_lc
}

classify_target() {
    local raw="$1" cwd="${2:-$PWD}"
    local ap ap_lc base_lc i v_lc
    if _cross_drive_relative "$raw" "$cwd"; then
        _MATCH_CLASS="cross-drive"
        _MATCH_WHY="drive-relative path resolves against Windows' per-drive current directory, which this fence cannot read; use an absolute path"
        return 0
    fi
    ap="$(_normalize "$(_abs "$raw" "$cwd")")"
    ap_lc="$(_lc "$ap")"
    base_lc="$(_lc "${ap##*/}")"

    i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        if [ "${ENTRY_MATCH[$i]}" = "basename" ]; then
            v_lc="${ENTRY_VALUE_LC[$i]}"
            if [ "$base_lc" = "$v_lc" ]; then
                _MATCH_CLASS="${ENTRY_CLASS[$i]}"; _MATCH_WHY="${ENTRY_WHY[$i]}"
                return 0
            fi
        fi
        i=$((i+1))
    done

    local toplevel topnorm_lc relpath
    toplevel="$(_nearest_toplevel "$ap")"
    if [ -n "$toplevel" ]; then
        topnorm_lc="$(_lc "$(_normalize "$toplevel")")"
        topnorm_lc="${topnorm_lc%/}"
        case "$ap_lc" in
            "$topnorm_lc"/*)
                relpath="${ap_lc#"$topnorm_lc"/}"
                i=0
                while [ "$i" -lt "$ENTRY_COUNT" ]; do
                    if [ "${ENTRY_MATCH[$i]}" = "prefix" ]; then
                        v_lc="${ENTRY_VALUE_LC[$i]}"
                        case "$v_lc" in
                            */)
                                case "$relpath/" in
                                    "$v_lc"*)
                                        _MATCH_CLASS="${ENTRY_CLASS[$i]}"; _MATCH_WHY="${ENTRY_WHY[$i]}"
                                        return 0 ;;
                                esac
                                ;;
                            *)
                                if [ "$relpath" = "$v_lc" ]; then
                                    _MATCH_CLASS="${ENTRY_CLASS[$i]}"; _MATCH_WHY="${ENTRY_WHY[$i]}"  # fail-open-ok: this *) arm discriminates entry SHAPE (exact path vs the */ dir-prefix alternative), not an unclassified input — the entry table row is the classification and it matched exactly under the = guard above
                                    return 0
                                fi
                                ;;
                        esac
                    fi
                    i=$((i+1))
                done
                ;;
        esac
    fi
    return 1
}

_deny_enforcement() {
    deny "enforcement-path write refused: class=$_MATCH_CLASS ($_MATCH_WHY). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. path=$1"
}

_check_target() {
    local raw="$1" cwd="$2" st
    st="$(_strip_wrap "$raw")"
    [ -n "$st" ] || return 0
    if classify_target "$st" "$cwd"; then
        _deny_enforcement "$st"
    fi
    return 0
}

_redirect_target_in_token() {
    local t="$1"
    case "$t" in
        *'>>'*) printf '%s' "${t#*>>}"; return 0 ;;
        *'>'*)  printf '%s' "${t#*>}";  return 0 ;;
        *'<'*)  printf '%s' "${t#*<}";  return 0 ;;
    esac
    return 1
}

_is_all_digits() {
    local s="$1"
    [ -n "$s" ] || return 1
    case "$s" in *[!0-9]*) return 1 ;; esac
    return 0
}

_is_standalone_fd_redirect() {
    local t="$1" body
    case "$t" in
        *'>>') body="${t%>>}" ;;
        *'>')  body="${t%>}" ;;
        *)     return 1 ;;
    esac
    _is_all_digits "$body"
}

REDIR_SKIP=()
_scan_redirects() {
    local cwd="$1"; shift
    local -a tok=("$@")
    local n=${#tok[@]} i=0 t tgt
    REDIR_SKIP=()
    while [ "$i" -lt "$n" ]; do
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        t="${tok[$i]}"
        case "$t" in
            '>'|'>>'|'<')
                REDIR_SKIP[i]=1
                i=$((i+1))
                if [ "$i" -lt "$n" ]; then
                    _check_target "${tok[$i]}" "$cwd"
                    REDIR_SKIP[i]=1
                fi
                ;;
            of=*)
                REDIR_SKIP[i]=1
                tgt="${t#of=}"
                [ -n "$tgt" ] && _check_target "$tgt" "$cwd"
                ;;
            *)
                if _is_standalone_fd_redirect "$t"; then
                    REDIR_SKIP[i]=1
                    i=$((i+1))
                    if [ "$i" -lt "$n" ]; then
                        _check_target "${tok[$i]}" "$cwd"
                        REDIR_SKIP[i]=1
                    fi
                elif tgt="$(_redirect_target_in_token "$t")"; then
                    REDIR_SKIP[i]=1
                    [ -n "$tgt" ] && _check_target "$tgt" "$cwd"
                fi
                ;;
        esac
        i=$((i+1))
    done
}

_clause_head_idx() {
    local -a tok=("$@")
    local n=${#tok[@]} i=0 s w
    while [ "$i" -lt "$n" ]; do
        [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
        s="${LC_TOK[$i]}"
        s="${s%\"}"; s="${s#\"}"; s="${s%\'}"; s="${s#\'}"; s="${s%\`}"; s="${s#\`}"
        case "$s" in
            [A-Za-z_][A-Za-z0-9_]*=*)
                i=$((i+1)); continue ;;
            command|exec|builtin|nohup|time|nice)
                i=$((i+1)); continue ;;
            env)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
                    w="${LC_TOK[$i]}"
                    w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
                    case "$w" in
                        -u|-c)                    i=$((i+2)) ;;
                        [A-Za-z_][A-Za-z0-9_]*=*) i=$((i+1)) ;;
                        --*)
                            if guard_is_long_abbrev "unset" "$w" || guard_is_long_abbrev "chdir" "$w" \
                                || guard_is_long_abbrev "argv0" "$w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)                       i=$((i+1)) ;;
                        *)                        break ;;
                    esac
                done
                continue ;;
            timeout)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
                    w="${LC_TOK[$i]}"
                    w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
                    case "$w" in
                        -k|-s)                    i=$((i+2)) ;;
                        --*)
                            if guard_is_long_abbrev "kill-after" "$w" || guard_is_long_abbrev "signal" "$w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)                       i=$((i+1)) ;;
                        *)                        break ;;
                    esac
                done
                [ "$i" -lt "$n" ] && i=$((i+1))
                continue ;;
            sudo)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ] && break
                    w="${LC_TOK[$i]}"
                    w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
                    case "$w" in
                        -u|-g|-U|-p|-C|-r|-t|-h|-d) i=$((i+2)) ;;
                        --)                       i=$((i+1)); break ;;
                        --*)
                            if guard_is_long_abbrev "user" "$w" || guard_is_long_abbrev "group" "$w" \
                                || guard_is_long_abbrev "other-user" "$w" || guard_is_long_abbrev "prompt" "$w" \
                                || guard_is_long_abbrev "close-from" "$w" || guard_is_long_abbrev "role" "$w" \
                                || guard_is_long_abbrev "type" "$w" || guard_is_long_abbrev "host" "$w" \
                                || guard_is_long_abbrev "chdir" "$w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        [A-Za-z_][A-Za-z0-9_]*=*) i=$((i+1)) ;;
                        -*)                       i=$((i+1)) ;;
                        *)                        break ;;
                    esac
                done
                continue ;;
        esac
        break
    done
    printf '%s' "$i"
}

_ps_inline_value() {
    local t="$1" len i c
    len=${#t}
    i=1
    while [ "$i" -lt "$len" ]; do
        c="${t:$i:1}"
        case "$c" in
            :|=) printf '%s' "${t:$((i+1))}"; return 0 ;;
        esac
        i=$((i+1))
    done
    printf ''
}

_git_is_read_only() {
    local -a tok=("$@")
    local n=${#tok[@]} sub i t_lc
    [ "$n" -ge 2 ] || return 1
    sub="$(_lc "$(_strip_wrap "${tok[1]}")")"
    case "$sub" in
        status|log|diff|show|cat-file|rev-parse|ls-files|blame)
            return 0 ;;
        config)
            i=0
            while [ "$i" -lt "$n" ]; do
                t_lc="$(_lc "$(_strip_wrap "${tok[$i]}")")"
                case "$t_lc" in --get|--get-all) return 0 ;; esac
                i=$((i+1))
            done
            return 1 ;;
    esac
    return 1
}

_normalize_scan_text() {
    local t="$1" before after seg out
    t="${t//\'/}"; t="${t//\"/}"; t="${t//\`/}"; t="${t//\\/}"
    while case "$t" in *//*) true ;; *) false ;; esac; do
        t="${t//\/\//\/}"
    done
    while case "$t" in *"/./"*) true ;; *) false ;; esac; do
        t="${t//\/.\//\/}"
    done
    out=''
    while case "$t" in */../*) true ;; *) false ;; esac; do
        before="${t%%/../*}"
        after="${t#*/../}"
        case "$before" in
            */*) seg="${before##*/}" ;;
            *)   seg="$before" ;;
        esac
        case "$seg" in
            ..|'')
                out="$out$before/../"
                t="$after"
                continue
                ;;
        esac
        case "$before" in
            */*) before="${before%/*}" ;;
            *)   before="" ;;
        esac
        if [ -n "$before" ]; then
            t="$before/$after"
        else
            t="$after"
        fi
    done
    printf '%s' "$out$t"
}
_interpreter_is_read_only() {
    local verb="$1"; shift
    local -a tok=("$@")
    local n=${#tok[@]} i=1 t_lc script=0
    while [ "$i" -lt "$n" ]; do
        t_lc="$(_lc "${tok[$i]}")"
        case "$verb" in
            node|bun|deno)
                case "$t_lc" in -e|--eval) return 1 ;; esac ;;
            python|python3)
                case "$t_lc" in -c) return 1 ;; esac ;;
            bash|sh)
                case "$t_lc" in -c) return 1 ;; '<<'*) [ "$script" = 1 ] || return 1 ;; esac
                case "$t_lc" in
                    --rcfile|--init-file) i=$((i+1)) ;;
                    --*) ;;
                    -*c*) [ "$script" = 1 ] || return 1 ;;
                    -*s*) [ "$script" = 1 ] || script=2; case "$t_lc" in *o) i=$((i+1)) ;; esac ;;
                    -*o|+*o) i=$((i+1)) ;;
                    -*|+*) ;;
                    *'>'|*'<') i=$((i+1)) ;;
                    *'>'*|*'<'*) ;;
                    *) [ "$script" = 2 ] || script=1 ;;
                esac ;;
            pwsh)
                case "$t_lc" in -command|-c|-encodedcommand) return 1 ;; esac ;;
        esac
        i=$((i+1))
    done
    return 0
}

MAX_NORMALIZE_LEN=4096
_clause_has_enforcement_signal() {
    local raw="$1" raw_lc norm_lc
    raw_lc="$(_lc "$raw")"
    local i v_lc
    i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        v_lc="${ENTRY_VALUE_LC[$i]}"
        case "$raw_lc" in
            *"$v_lc"*) return 0 ;;
        esac
        i=$((i+1))
    done
    if [ "${#raw}" -gt "$MAX_NORMALIZE_LEN" ]; then
        return 0
    fi
    norm_lc="$(_lc "$(_normalize_scan_text "$raw")")"
    i=0
    while [ "$i" -lt "$ENTRY_COUNT" ]; do
        v_lc="${ENTRY_VALUE_LC[$i]}"
        case "$norm_lc" in
            *"$v_lc"*) return 0 ;;
        esac
        i=$((i+1))
    done
    return 1
}

_deny_inline_eval() {
    deny "interpreter inline-eval write refused: the clause names an enforcement-path signal (guardrails/hooks/settings/pre-commit/gitleaks/codex/backends/lessons/CLAUDE.md/AGENTS.md/hooks.json/parity_guard.py/glm-guard.ts/phi-egress-guard.ts). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. clause=$1"
}

_clause_has_procsub() {
    local t
    for t in "$@"; do
        case "$t" in
            *'>('*|*'<('*) return 0 ;;
        esac
    done
    return 1
}

_deny_procsub() {
    deny "process-substitution write refused: the clause names an enforcement-path signal (guardrails/hooks/settings/pre-commit/gitleaks/codex/backends/lessons/CLAUDE.md/AGENTS.md/hooks.json/parity_guard.py/glm-guard.ts/phi-egress-guard.ts). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. clause=$1"
}

_deny_env_split_string() {
    deny "env -S/--split-string write refused: env's split-string value hides the real command from the lesson-write fence - it is a shell-like command line env parses and executes itself, not a plain operand this fence can classify. Run the wrapped command directly instead of through env -S/--split-string. clause=$1"
}

_lc_all() {
    LC_TOK=()
    [ "$#" -gt 0 ] || return 0
    local line
    while IFS= read -r line || [ -n "$line" ]; do
        LC_TOK+=("$line")
    done <<< "$(printf '%s\n' "$@" | tr '[:upper:]' '[:lower:]')"
}

_env_split_string_used() {
    local -a t=("$@")
    local n=${#t[@]} i=0 s w seen_env=0
    while [ "$i" -lt "$n" ]; do
        s="${t[$i]}"
        s="${s%\"}"; s="${s#\"}"; s="${s%\'}"; s="${s#\'}"; s="${s%\`}"; s="${s#\`}"
        w="${LC_TOK[$i]}"
        w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
        if [ "$seen_env" = 1 ]; then
            case "$s" in
                -*S*) return 0 ;;
            esac
            case "$w" in
                --split-string|--split-string=*) return 0 ;;
                --*) guard_is_long_abbrev "split-string" "$w" && return 0 ;;
            esac
        fi
        case "$w" in
            env|*/env) seen_env=1 ;;
        esac
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        i=$((i+1))
    done
    return 1
}

_deny_wrapper_enforcement_signal() {
    deny "env/sudo-wrapped write refused: the clause names an enforcement-path signal (guardrails/hooks/settings/pre-commit/gitleaks/codex/backends/lessons/CLAUDE.md/AGENTS.md/hooks.json/parity_guard.py/glm-guard.ts/phi-egress-guard.ts). This surface is propose-only: file a ticket or describe the change in a draft-PR body; enforcement-path edits are operator-lane. clause=$1"
}

_wrapper_is_env_or_sudo() {
    local head_idx="$1"; shift
    local -a t=("$@")
    local n=${#t[@]} i=0 w
    [ "$head_idx" -le "$n" ] || head_idx="$n"
    while [ "$i" -lt "$head_idx" ]; do
        w="${LC_TOK[$i]}"
        w="${w%\"}"; w="${w#\"}"; w="${w%\'}"; w="${w#\'}"; w="${w%\`}"; w="${w#\`}"
        case "$w" in
            env|sudo) return 0 ;;
        esac
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        i=$((i+1))
    done
    return 1
}

_verb_is_read_only() {
    local verb="$1"; shift
    local -a tok=("$@")
    local n=${#tok[@]} i t_lc

    case "$verb" in
        cat|bat|tac|nl|less|more|head|tail|grep|egrep|fgrep|rg|ripgrep|ag|ls|dir|tree|wc|diff|cmp|comm|stat|file|md5sum|sha1sum|sha256sum|shasum|cksum|cut|od|xxd|hexdump|column|jq|echo|printf|true|:|test|\[|get-content|gc|type|get-childitem|gci|select-string|sls|measure-object|write-output|write-host|format-*)
            return 0 ;;
        sort)
            for t_lc in "${tok[@]:1}"; do
                case "$t_lc" in --o*) return 1 ;; --*) ;; -*o*) return 1 ;; esac
            done
            return 0 ;;
        awk)
            for t_lc in "${tok[@]:1}"; do
                case "$t_lc" in -i*|--inc*) return 1 ;; esac
            done
            return 0 ;;
        yq)
            for t_lc in "${tok[@]:1}"; do
                t_lc="${t_lc%%=*}"
                case "$t_lc" in --inplace*|--in-place*) return 1 ;; --*) ;; -*i*) return 1 ;; esac
            done
            return 0 ;;
        uniq)
            i=1
            local operands=0
            while [ "$i" -lt "$n" ]; do
                case "${tok[$i]}" in
                    -f|-s|-w|--skip-fields|--skip-chars|--check-chars|*'>'|*'<') i=$((i+1)) ;;
                    -?*|*'>'*|*'<'*) ;;
                    *) operands=$((operands+1)) ;;
                esac
                i=$((i+1))
            done
            [ "$operands" -lt 2 ] ;;
        sed)
            i=0
            while [ "$i" -lt "$n" ]; do
                case "${tok[$i]}" in -i|-i.*|-i[a-zA-Z0-9]*) return 1 ;; esac
                i=$((i+1))
            done
            return 0 ;;
        find)
            i=0
            while [ "$i" -lt "$n" ]; do
                t_lc="$(_lc "${tok[$i]}")"
                case "$t_lc" in -delete|-exec|-execdir) return 1 ;; esac
                i=$((i+1))
            done
            return 0 ;;
        git)
            _git_is_read_only "${tok[@]}" && return 0
            return 1 ;;
        *)
            return 1 ;;
    esac
}

_operand_targets() {
    local start="$1" cwd="$2"; shift 2
    local -a tok=("$@")
    local n=${#tok[@]} i="$start" t t_lc val
    while [ "$i" -lt "$n" ]; do
        if [ -z "${REDIR_SKIP[$i]:-}" ]; then
            t="${tok[$i]}"
            t_lc="$(_lc "$t")"
            case "$t_lc" in
                -value)             i=$((i+2)); continue ;;
                -value:*|-value=*)  i=$((i+1)); continue ;;
            esac
            case "$t" in
                -t[!:=]*)
                    _check_target "${t#-t}" "$cwd" ;;
                -*)
                    val="$(_ps_inline_value "$t")"
                    [ -n "$val" ] && _check_target "$val" "$cwd" ;;
                *)
                    _check_target "$t" "$cwd" ;;
            esac
        fi
        i=$((i+1))
    done
}

process_clause_for_write() {
    local cwd="$1" clause_raw="$2"; shift 2
    local -a tok=("$@")
    local n=${#tok[@]}
    [ "$n" -gt 0 ] || return 0

    _scan_redirects "$cwd" "${tok[@]}"

    if _clause_has_procsub "${tok[@]}"; then
        _clause_has_enforcement_signal "$clause_raw" && _deny_procsub "$clause_raw"
        return 0
    fi

    _lc_all "${tok[@]}"

    local head_idx; head_idx="$(_clause_head_idx "${tok[@]}")"

    if _wrapper_is_env_or_sudo "$head_idx" "${tok[@]}"; then
        _clause_has_enforcement_signal "$clause_raw" && _deny_wrapper_enforcement_signal "$clause_raw"
    fi

    if _env_split_string_used "${tok[@]}"; then
        _deny_env_split_string "$clause_raw"
    fi

    [ "$head_idx" -lt "$n" ] || return 0

    local -a vtok=()
    local i="$head_idx"
    while [ "$i" -lt "$n" ]; do
        vtok+=("${tok[$i]}")
        i=$((i+1))
    done
    local verb_lc; verb_lc="$(_lc "$(_strip_wrap "${vtok[0]}")")"

    case "$verb_lc" in
        node|bun|deno|python|python3|bash|sh|pwsh)
            _interpreter_is_read_only "$verb_lc" "${vtok[@]}" && return 0
            _clause_has_enforcement_signal "$clause_raw" && _deny_inline_eval "$clause_raw"
            return 0
            ;;
    esac

    _verb_is_read_only "$verb_lc" "${vtok[@]}" && return 0

    _operand_targets $((head_idx+1)) "$cwd" "${tok[@]}"
    return 0
}

_check_git_hook_routing() {
    local clause="$1"
    local -a tok
    # shellcheck disable=SC2086 # intentional word split for tokenisation
    set -- $clause
    tok=("$@")
    local n=${#tok[@]}
    [ "$n" -gt 0 ] || return 0

    _lc_all "${tok[@]}"
    local head_idx; head_idx="$(_clause_head_idx "${tok[@]}")"
    if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
        deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
    fi
    [ "$head_idx" -lt "$n" ] || return 0

    case "$(_lc "$(_strip_wrap "${tok[$head_idx]}")")" in
        git|git.exe|*/git|*/git.exe) : ;;
        *) return 0 ;;
    esac

    local i="$head_idx" t_lc has_routing=0 has_get=0
    while [ "$i" -lt "$n" ]; do
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        t_lc="${LC_TOK[$i]}"
        t_lc="${t_lc%\"}"; t_lc="${t_lc#\"}"; t_lc="${t_lc%\'}"; t_lc="${t_lc#\'}"; t_lc="${t_lc%\`}"; t_lc="${t_lc#\`}"
        case "$t_lc" in
            core.hookspath|core.hookspath=*) has_routing=1 ;;
            include.path|include.path=*)     has_routing=1 ;;
            includeif|includeif.*)           has_routing=1 ;;
            --get|--get-all)                 has_get=1 ;;
        esac
        i=$((i+1))
    done
    [ "$has_routing" = 1 ] || return 0
    [ "$has_get" = 1 ] && return 0

    deny "git hook-routing config (core.hooksPath/include.path/includeif) can disable or reroute every pre-commit/pre-push gate (fail-closed): $clause"
}

_pipes_into_shell() {
    local src="$1" rest="" seg word quoted flags
    case "$src" in *'|'*) ;; *) return 1 ;; esac
    local re="^([^\"'\\\\]*)(\\\\.|'[^']*'|\"(\\\\.|[^\"\\\\])*\")(.*)\$"
    # shellcheck disable=SC2016
    case "$src" in *'$('*|*'`'*) re="^([^'\\\\]*)(\\\\.|'[^']*')(.*)\$" ;; esac
    while [[ "$src" =~ $re ]]; do
        quoted="${BASH_REMATCH[2]}"
        rest="$rest${BASH_REMATCH[1]}${quoted//|/_}"
        src="${BASH_REMATCH[${#BASH_REMATCH[@]}-1]}"
    done
    rest="$rest$src"
    rest="${rest//||/;}"
    case "$rest" in *'|'*) ;; *) return 1 ;; esac
    rest="${rest#*|}|"
    while [ -n "$rest" ]; do
        seg="${rest%%|*}"
        rest="${rest#*|}"
        seg="${seg#&}"
        seg="${seg#"${seg%%[![:space:]]*}"}"
        seg="${seg%%[;&\)\`$'\n']*}"
        # shellcheck disable=SC2086 # intentional word split for tokenisation
        set -- $seg
        case "${1:-}" in bash|sh|*/bash|*/sh) shift ;; *) continue ;; esac
        word=""
        flags=""
        while [ "$#" -gt 0 ]; do
            case "$1" in
                --rcfile|--init-file) shift ;;
                --*) ;;
                -*|+*)
                    case "$1" in -*) flags="$flags$1" ;; esac
                    case "$1" in *[oO]) shift ;; esac ;;
                *'>'*|*'<'*) break ;;
                *) word="$1"; break ;;
            esac
            shift || break
        done
        case "$flags" in
            *n*) case "$flags" in *i*) return 0 ;; esac; continue ;;
            *s*) return 0 ;;
        esac
        [ -n "$word" ] || return 0
    done
    return 1
}

MAX_EVAL_SECONDS=8
evaluate_command() {
    local cmd="$1" cwd="$2" tmp clause
    SECONDS=0
    if _pipes_into_shell "$cmd" && _clause_has_enforcement_signal "$cmd"; then
        _deny_inline_eval "$cmd"
    fi
    tmp="$cmd"
    tmp="${tmp//>|/> }"
    tmp="${tmp//>&/> }"
    tmp="${tmp//;/$'\n'}"
    tmp="${tmp//|/$'\n'}"
    tmp="${tmp//&/$'\n'}"
    while IFS= read -r clause || [ -n "$clause" ]; do
        [ -n "$clause" ] || continue
        if [ "$SECONDS" -ge "$MAX_EVAL_SECONDS" ]; then
            deny "command evaluation exceeded the fail-closed time budget (${MAX_EVAL_SECONDS}s); denying the remainder outright (fail-closed)"
        fi
        _check_git_hook_routing "$clause"
        # shellcheck disable=SC2086 # intentional word split for tokenisation
        set -- $clause
        [ "$#" -gt 0 ] || continue
        process_clause_for_write "$cwd" "$clause" "$@"
    done <<< "$tmp"
}

if [ "${1:-}" = "check" ]; then
    trap _on_exit EXIT
    _init_paths
    shift
    [ "$#" -gt 0 ] || deny "check mode requires at least one path argument"
    load_policy
    any_deny=0
    for p in "$@"; do
        if classify_target "$p" "$PWD"; then
            printf 'deny\t%s\t%s\n' "$_MATCH_CLASS" "$p"
            any_deny=1
        else
            printf 'allow\t-\t%s\n' "$p"
        fi
    done
    if [ "$any_deny" = 1 ]; then exit 2; fi
    exit 0
fi

if [ "${HIMMEL_LESSON_LOOP:-0}" != "1" ]; then
    exit 0
fi

trap _on_exit EXIT
_init_paths
_require_jq

input="$(cat)"
if ! printf '%s' "$input" | jq -e . >/dev/null 2>&1; then
    deny "malformed JSON payload on stdin (fail-closed)"
fi

tool_name="$(printf '%s' "$input" | jq -r '.tool_name // empty' 2>/dev/null)"

case "$tool_name" in
    Edit|Write|NotebookEdit|MultiEdit)
        load_policy
        cwd="$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null)"
        [ -n "$cwd" ] || cwd="$PWD"
        fp="$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)"
        np="$(printf '%s' "$input" | jq -r '.tool_input.notebook_path // empty' 2>/dev/null)"
        for p in "$fp" "$np"; do
            [ -n "$p" ] || continue
            if classify_target "$p" "$cwd"; then
                _deny_enforcement "$p"
            fi
        done
        exit 0
        ;;
    apply_patch)
        load_policy
        cwd="$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null)"
        [ -n "$cwd" ] || cwd="$PWD"
        cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)"
        targets=""
        _ap_prev=""
        while IFS= read -r ap_line || [ -n "$ap_line" ]; do
            ap_line="${ap_line%$'\r'}"
            case "$ap_line" in
                '*** Add File: '*)    targets="${targets}${ap_line#'*** Add File: '}"$'\n'; _ap_prev="" ;;
                '*** Update File: '*) targets="${targets}${ap_line#'*** Update File: '}"$'\n'; _ap_prev="update" ;;
                '*** Delete File: '*) targets="${targets}${ap_line#'*** Delete File: '}"$'\n'; _ap_prev="" ;;
                '*** Move to: '*)
                    [ "$_ap_prev" = "update" ] || \
                        deny "apply_patch Move-to line not immediately preceded by an Update File line (malformed patch text; fail-closed)"
                    targets="${targets}${ap_line#'*** Move to: '}"$'\n'
                    _ap_prev="" ;;
                *) _ap_prev="" ;;
            esac
        done <<< "$cmd"
        [ -n "$(printf '%s' "$targets" | tr -d '[:space:]')" ] || \
            deny "apply_patch command carries no Add/Update/Delete File target (malformed/unparseable patch text; fail-closed)"
        while IFS= read -r p || [ -n "$p" ]; do
            [ -n "$p" ] || continue
            if classify_target "$p" "$cwd"; then
                _deny_enforcement "$p"
            fi
        done <<< "$targets"
        exit 0
        ;;
    Bash|PowerShell)
        load_policy
        cmd="$(printf '%s' "$input" | jq -r '.tool_input.command // empty' 2>/dev/null)"
        [ -n "$cmd" ] || exit 0
        cwd="$(printf '%s' "$input" | jq -r '.tool_input.cwd // .cwd // empty' 2>/dev/null)"
        [ -n "$cwd" ] || cwd="$PWD"
        evaluate_command "$cmd" "$cwd"
        exit 0
        ;;
    *)
        exit 0
        ;;
esac
