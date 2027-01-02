#!/usr/bin/env bash
# scripts/guardrails/graphify-fence.sh - structural data-egress fence for
# `graphify` invocations.
#
# Invoked with ONE arg: the shell command string. It acts ONLY when that
# command invokes `graphify` in COMMAND POSITION; a bare mention (a grep/echo
# argument, a substring of a path) exits 0 (not its job). For a real graphify
# invocation it:
#   1. splits the command into clauses (on ;  |  &&  ||  &  newline) and, for
#      each clause whose command-position token is graphify, parses the REAL
#      subcommand grammar `graphify <subcommand> <path...> [--backend=x]`:
#      the subcommand token is skipped (never classified) UNLESS the first
#      positional is itself path-like (then it IS classified, not swallowed as a
#      subcommand word); EVERY subsequent bare (non-flag) path-like token is
#      normalized + classified against the corpus roots; MOST-RESTRICTIVE-WINS
#      across all classified tokens (salus > luna-personal > luna-clippings >
#      handover-state > himmel-code). ANY subcommand carrying a path-like token
#      that does NOT classify -> DENY (fail closed); the extraction-subcommand
#      list is now defense-in-depth commentary, not the gate. If the invocation
#      has NO path-like token (e.g. `query "question"`) the CWD corpus is
#      classified instead (the graph in cwd derives from the corpus around it).
#   2. resolves the backend -> provider. When `--backend` is ABSENT the fence
#      cannot see which provider graphify's own cloud-key auto-detect will pick,
#      so it DENIES unless the effective corpus is himmel-code (which defaults to
#      local-ollama and is allowed); every other corpus demands explicit
#      --backend.
#   3. evaluates scripts/guardrails/egress-matrix.json at purpose="extraction"
#      via egress-matrix-eval.mjs (single source of first-match-wins semantics).
#   4. allow -> continue; allow+log / allowed-conditional -> append a JSONL
#      ledger line to ~/.claude/graphify-egress.jsonl (a failed append DENIES -
#      allow+log requires the ledger line); deny -> print a one-line reason
#      naming the matrix cell and exit 2. ANY denied clause denies overall.
#
# FAIL CLOSED throughout: an unparseable command-position invocation, an
# unclassifiable path-like token, an unclassifiable cwd, an unreadable PHI root
# list, a missing node, an unwritable ledger, a no-backend non-himmel corpus,
# graphify deferred through xargs/find -exec, or any non-allow verdict all DENY.
# An EXIT trap converts any abnormal exit (anything other than 0 or 2) into a
# fail-closed exit 2.
#
# Opt-in env vars (the one `conditional` matrix cell graphify can reach at
# purpose=extraction; set in the launching shell, not per-call):
#   GRAPHIFY_SALUS_LOCAL_OK=1     - allow salus corpus x local-ollama (per-run
#                                   opt-in; PHI stays on-machine but even local
#                                   salus extraction needs an explicit opt-in).
# (luna-clippings x zai-glm is an explicit deny since the GLM/Z.ai Coding Plan
# was dropped, so GRAPHIFY_CLIPPINGS_GLM_OK can no longer open it.)
# This flag can't flip a hard-deny cell (salus x any cloud, gemini anywhere).
# Persisted opt-in (a file, not an env var, so no per-call prefix
# can set it):
#   graphify.salus_ollama_cloud_ok = true in $HOME/.himmel/config.json - allow
#                                   salus x ollama-cloud. Absent, unreadable,
#                                   malformed or not the JSON literal true = deny;
#                                   so is a symlinked config or ~/.himmel
# $HOME is the trust root in
#                                   hook AND --eval mode: the caller's HOME is
#                                   read as-is, with no passwd-home pinning (any
#                                   seam to test it is itself caller-settable).
#                                   Agent writes to the file are denied by
#                                   scripts/hooks/block-himmel-config-writes.sh
#                                   once that hook is wired (not yet).
#
# Backend -> provider map (backend name is lower-cased first):
#   ollama          -> endpoint resolved in graphify's order (OLLAMA_BASE_URL,
#                      then OLLAMA_HOST, then 127.0.0.1:11434) and the model
#                      (--model, then OLLAMA_MODEL); see _ollama_provider:
#                      loopback + local model -> local-ollama; ollama.com, or a
#                      `-cloud`/`:cloud` model (whitespace trimmed, `:latest`
#                      ignored; a local ALIAS of a cloud model is not detected,
#                      see _ollama_provider) -> ollama-cloud; any other host
#                      or an unparseable value -> ollama-unverified (HARD deny
#                      on every corpus, before the matrix). Loopback is exactly
#                      localhost / 127.0.0.1 / [::1] BY DECISION:
#                      other 127.x and 0.0.0.0 are refused, fail-closed; widen
#                      only with a ticket that also widens semantic-update.sh.
#   deepseek        -> deepseek
#   openai          -> deepseek ONLY when OPENAI_BASE_URL or DEEPSEEK_BASE_URL
#                      points at api.deepseek.com; otherwise the undeclared
#                      `openai` (falls to matrix default deny)
#   glm | zai       -> zai-glm
#   gemini | google -> google-gemini
#   claude | claude-cli | claude-api -> ENDPOINT-AWARE (claude-api
#                      is the API-lane backend, the claude-cli path): graphify's
#                      claude backend honors ANTHROPIC_BASE_URL, so classify by
#                      the effective endpoint, not the name -
#                        claude-cli / claude-api ONLY, any CLAUDE_CODE_USE_* reroute selector
#                          SET ->
#                          anthropic-rerouted -> HARD DENY on every corpus. These
#                          reroute the claude CLI to Bedrock/Vertex/Foundry/a
#                          gateway without touching ANTHROPIC_BASE_URL, so they
#                          are checked FIRST; none is a ratified matrix provider.
#                          ONLY unset/empty is off - '0'/'false' are SET and deny.
#                          NOT applied to `claude`: that backend is a plain HTTP
#                          call and never execs the CLI, so the vars are inert
#                          for it (the endpoint check below still covers both)
#                        unset / api.anthropic.com -> anthropic (the operating
#                          harness itself; matrix allows it on every non-salus
#                          corpus, HARD-DENIES salus/PHI, so a claude-only adopter
#                          is WARNED-not-BLOCKED on ordinary corpora, salus blocked)
#                        EXACT host api.z.ai / open.bigmodel.cn (claude-glm sets
#                          ANTHROPIC_BASE_URL=https://api.z.ai/...) -> zai-glm
#                          (matrix cell + ledger apply; no silent
#                          Anthropic-labelled Z.ai egress)
#                        any other host (lookalikes, unknown gateways, the
#                          local loopback routers) -> undeclared -> default
#                          deny. EXACT-host match, not substring (spoof-proof)
#   anything else   -> the literal backend string (undeclared -> default deny)
#
# Test overrides (mirror parity_guard's CLAUDE_GLM_CONFIG_DIR posture; let the
# hermetic suite point at a temp tree without touching real state):
#   CLAUDE_GLM_CONFIG_DIR  - PHI root-list dir (default ~/.config/claude-glm)
#   LUNA_VAULT / LUNA_VAULT_PATH - luna vault root
#   HANDOVER_DIR           - handover state root (via handover-path.sh)
#   GRAPHIFY_HIMMEL_ROOT   - himmel checkout root (default: git toplevel here)
#   GRAPHIFY_LEDGER        - ledger path (default ~/.claude/graphify-egress.jsonl)
#   GRAPHIFY_TOOL_CWD      - the cwd the command will run in (threaded from the
#                            hook payload's .tool_input.cwd; default $PWD).
#                            relative + bare-word targets resolve
#                            against THIS, not the hook process's $PWD.
#   GRAPHIFY_DECLARED_BACKEND - a backend declared out-of-band when the CLI form
#                            carries no --backend (graphify `update` is LLM-free
#                            and takes none). Satisfies the no-backend
#                            demand for a non-himmel corpus AND still flows through
#                            the egress matrix (not a bypass). SCOPED: honored ONLY when (a) the subcommand is one
#                            of the LLM-free set (today: exactly `update`, see
#                            _llm_free_subcmd) AND (b) the corpus is non-himmel -
#                            for himmel-code with no flag the local-ollama default
#                            stands unconditionally; a declared value can NOT
#                            override it. A provider-using (non-LLM-free) subcommand
#                            with no --backend still hits the existing no-backend
#                            deny even when this is set - it is not a substitute for
#                            a real --backend on a subcommand whose CLI accepts one.
#                            Like GRAPHIFY_SALUS_LOCAL_OK/GRAPHIFY_CLIPPINGS_GLM_OK
#                            above, this is a launching-shell-only trust boundary:
#                            set it in the shell that launches the agent, not
#                            per-call. A `.graphify-backend` file
#                            alongside the `.graphify-corpus` marker is a second,
#                            in-session way to satisfy the same declaration (see
#                            the `.graphify-backend` note below) - this env var
#                            still wins when BOTH are present.
#
# Exit codes: 0 = allow (ledger written where the matched cell requires it);
# 2 = deny (stderr carries the reason).
#
# Handled:
# command-position wrappers (exec/nohup/timeout/sudo/env -i/stdbuf/nice/time/
# command/builtin, chained), graphify reached via xargs / find -exec (DENIED
# outright as not statically fenceable), a backslash-escaped `\graphify`, and a
# position-0 path-like token (classified, not swallowed as the subcommand).
#
# Handled:
#   - Staged-copy corpus declaration: a `.graphify-corpus` marker file at or above
#     an otherwise-unclassifiable target path declares the ORIGIN corpus of the
#     staged scratchpad COPIES the 621/622 plan runs extraction on (a copy
#     classifies as nothing without it). First line trimmed = one of
#     salus|luna-personal|luna-clippings|handover-state|himmel-code; anything else
#     (empty, unknown) or an unreadable marker DENIES. Precedence: (1) `.salus`/PHI
#     roots beat it, (2) the real luna/handover/himmel roots beat it (a marker
#     inside a real vault can NOT relax classification), (3) it is consulted ONLY
#     for otherwise-unclassifiable paths, (4) no marker -> the pre-existing
#     unclassifiable DENY. An invocation in which ANY classified token was
#     marker-derived (invocation-wide, not only the rank-winning token, so
#     argument ordering cannot suppress the audit) ALWAYS appends a ledger line
#     on every ALLOW-family verdict (allow / allow+log / conditional - a deny
#     already blocks the egress), even on a plain `allow` cell, so a
#     mis-declared marker cannot also dodge the audit trail. The marker is
#     consulted ONLY when a luna root is configured (LUNA_VAULT/LUNA_VAULT_PATH
#     non-empty): precedence rule (2) depends on the fence SEEING the real
#     roots, so an unconfigured luna root makes the marker INERT
#     (unclassifiable -> deny, the pre-marker behavior). Residual: a
#     configured-luna machine with an UNCONFIGURED handover root could still
#     have handover content relabeled by a planted marker - accepted (work
#     artifacts, lower sensitivity than vault content; always-ledgered).
#
# Handled:
#   - Bare-word target swallowed: a bare (no slash/drive/extension) token that
#     EXISTS under the tool-call cwd is a TARGET, classified against the corpus
#     roots - not swallowed as a subcommand word (position 0) nor skipped as a
#     non-path arg (later positions). Before, a bare PHI dir name alongside a
#     safe path (or inside a safe cwd) let the safe path/cwd win -> fail-open.
#   - Hook-cwd relative-path mismatch: the fence resolves relative paths against
#     the TOOL-CALL cwd (GRAPHIFY_TOOL_CWD, threaded from the hook payload's
#     .tool_input.cwd), not its own $PWD. Under hook invocation the fence $PWD is
#     the project root, which is not necessarily the command's cwd - a relative
#     path into a protected corpus otherwise resolved under the project root and
#     missed (fail-open). The block-graphify-egress hook threads .tool_input.cwd.
#   - update-subcommand / --backend: graphify `update` (and other LLM-free
#     subcommands) take NO --backend on the CLI, so a non-himmel corpus could
#     never satisfy the no-backend demand. A declared backend via env
#     (GRAPHIFY_DECLARED_BACKEND) now satisfies it and still flows through the
#     egress matrix (not a bypass). SCOPED: honored only when the
#     subcommand is in the LLM-free set (_llm_free_subcmd; today: exactly
#     `update`) AND the corpus is non-himmel - it previously applied to ANY
#     subcommand/corpus whenever the env var was set, which let a declared
#     backend override the himmel-code local-ollama default and let a
#     provider-using subcommand skip the missing-flag deny. Now a
#     provider-using subcommand with no --backend still denies even with the
#     env var set, and himmel-code with no flag always defaults to ollama
#     regardless of the declaration.
#   - Order-insensitive backend parse: two DISTINCT --backend values in one
#     invocation DENY (was last-wins), so a blocked backend placed before an
#     allowed one can no longer be hidden. The same value repeated is not a
#     conflict. Values are compared lower-cased + quote-stripped.
#   - In-command cd drift: the clause splitter evaluates clauses
#     independently, so a `cd <dir> && graphify update rel.md` clause pair let
#     `cd` land as a silent no-op - the relative target resolved against the
#     stale TOOL_CWD instead of the shell's real (post-cd) cwd (fail-open).
#     CD_SEEN now tracks whether any PRIOR clause's command-position token was
#     cd/pushd/popd; once set, a graphify clause with a relative or bare-word
#     target (or no path arg at all, the TOOL_CWD fallback) DENIES instead of
#     resolving against a cwd the fence can no longer vouch for. An absolute
#     target is cwd-independent and still classifies normally.
#
# Handled:
#   - `.graphify-backend` file-declared backend: GRAPHIFY_DECLARED_BACKEND is a
#     launching-shell-only env var (a per-call VAR=x prefix or an in-session
#     export never reaches the PreToolUse hook process), so an in-session/
#     headless `graphify update` on a non-himmel corpus could never satisfy the
#     no-backend policy without a session restart. A `.graphify-backend` file
#     sitting in the EXACT SAME directory as the `.graphify-corpus` marker that
#     declared the corpus (not any other ancestor directory - see
#     _graphify_backend_marker) is a second way to supply the same declaration:
#     single-line, trimmed, non-empty, safe-charset (`[A-Za-z0-9._-]+`) backend
#     name; empty, multiline, unreadable, or invalid-charset content DENIES
#     (fail-closed), same as an invalid `.graphify-corpus` marker. Precedence:
#     GRAPHIFY_DECLARED_BACKEND wins if set; the file is consulted only when the
#     env var is unset. Scoped identically to the env var (LLM-free subcommand +
#     non-himmel corpus only - see _llm_free_subcmd). The file's value flows
#     through the SAME matrix eval as a real --backend token (not a bypass), and
#     every ledger line the declaration touches records a `declared_backend_source`
#     field (`"env"` or `"file"`) so audits can distinguish the two paths.
#     ALL-DIRS-MUST-AGREE (codex-adv-1): when MULTIPLE marker-derived targets
#     appear in one invocation, EVERY marker directory is consulted (not only
#     the rank winner's - equal-rank argument ordering must not pick which
#     `.graphify-backend` gets read): every dir must carry a valid file AND
#     all files must declare the SAME value; any missing/unreadable/invalid
#     file, or two differing values, DENIES regardless of argument order.
#     STAGED-ONLY (codex-adv-2): file declarations are honored ONLY when EVERY
#     classified target in the invocation is a marker-declared staged copy -
#     any target classified via a REAL configured root disables the file path
#     entirely (a staged copy's declaration must not vouch for a real vault
#     path listed beside it); mixed staged+real invocations need --backend or
#     the launching-shell env var.
#
# Handled:
#   - Cross-drive drive-relative target: a Windows
#     drive-RELATIVE `X:tail` token is anchored to the tool-call cwd, which is exact ONLY
#     when that cwd is on drive X. Windows keeps a SEPARATE cwd PER DRIVE (the
#     hidden `=C:`/`=D:` env vars), so `D:tail` from a C: cwd really resolves
#     under D:'s own current directory - a path this fence never sees, while the
#     synthetic C:-anchored form classified as a benign corpus (or nothing):
#     a live fail-open on a fence that enforces the salus PHI hard-deny.
#     `classify` now consults `_cross_drive_relative` FIRST and echoes the
#     `__cross_drive__` sentinel (-> deny) unless the token's drive letter is
#     provably the cwd's drive letter. Same-drive `X:tail` still anchors
#     exactly as before; drive-ROOTED `X:/tail` is cwd-independent and
#     untouched. See _cross_drive_relative for the accepted POSIX collateral.
#     Maintained in lockstep with the twin in lesson-write-fence.sh.
#
# Handled:
#   - `setsid` (flag-consuming, same transparent shape as `nohup`) and the
#     repo's own quiet runner `scripts/quiet-run.sh <label> -- <cmd...>`, whose
#     `--` tail is re-classified as the clause - reached both when executed
#     directly and when launched as `bash scripts/quiet-run.sh ...`. A
#     quiet-run tail whose label cannot be aligned (a quoted label containing
#     whitespace, which this file's word-split tokenisation cannot rejoin) is
#     DENIED if it mentions graphify anywhere, the same fail-closed treatment
#     as xargs / find -exec.
#
# Accepted static-analysis limitations (the load-bearing PHI guard is the
# file-tool fence parity_guard, not this command-text guard):
#   (a) quoted-separator mis-split - a path with embedded spaces, or a quoted
#       `;`/`|`/`&`, is word-split naively, so a truncated token can still land
#       under a corpus root. Two structural margins keep this safe-direction:
#       corpus classification is PREFIX-ANCHORED (a fragment classifies only if
#       it still normalizes UNDER a corpus root), and most-restrictive-wins plus
#       the unconditional unclassifiable-path-like DENY bias every ambiguous
#       split toward deny. Residual: a truncated fragment that happens to
#       normalize under an ALLOW corpus root (himmel-code) - a mis-classify that
#       loosens, though the salus corpus is `.salus`-marker + PHI-root anchored
#       so a partial salus path stays PHI as long as the fragment reaches a
#       marked ancestor.
#   (b) `$GRAPHIFY update ...` - variable indirection of the binary itself is
#       out of static reach and is NOT fenced.
#   (e) `.graphify-corpus` is origin-BLIND: a scratchpad copy carries no proof of
#       where it came from, so a marker mis-declaration is possible and accepted.
#       The load-bearing PHI guard is parity_guard / the file-tool fence, not this
#       command-text guard; the always-on ledger line (`"declared":true`) keeps a
#       mis-declaration auditable even when the matrix verdict is a plain allow.
#   (f) in-command cd is DETECTED, not TRACKED: the fence notices a prior
#       cd/pushd/popd clause and denies a relative/bare-word graphify target
#       after it, but it does NOT parse the `cd` argument to compute the
#       actual resulting cwd (that would require modelling arbitrary shell
#       expansion of the cd target). Deny-relative is the deliberate
#       trade-off: a false deny (an absolute-safe cd the agent could have
#       resolved) costs a retry; silently trusting a guessed post-cd cwd would
#       be fail-open.
#   (g) backend DECLARATIONS are assertions, not runtime bindings (accepted by design): for no-backend
#       LLM-free subcommands the fence cannot see which cloud key graphify's
#       auto-detection will actually pick, so BOTH declaration paths - the
#       operator-set GRAPHIFY_DECLARED_BACKEND env var AND the agent-writable
#       `.graphify-backend` file - feed the matrix an unverified claim. The
#       file path widens WHO can assert (agent vs launching shell) but not
#       WHAT is verified; compensating controls: staged-only + all-dirs-must-
#       agree + safe-charset validation, and the ledger records
#       `declared_backend_source` ("env"/"file") so a misattributed run stays
#       auditable. The true fix is upstream: `graphify update --backend` (the
#       G-U issue), at which point the explicit-flag path replaces both
#       declaration substitutes. Relatedly, _graphify_backend_marker's
#       [ -f ]/[ -r ]/cat sequence follows symlinks and has a TOCTOU window -
#       accepted-by-design: the marker dir is agent-controlled staging anyway
#       (a symlink/race asserts nothing the agent couldn't assert by writing
#       the file directly); same pre-existing pattern as _graphify_corpus_marker.
#   (h) a marker directory whose NAME contains an embedded newline corrupts the
#       newline-joined marker-dir list invariant, but degrades to a FALSE DENY
#       (the fragments resolve to no valid `.graphify-backend` -> deny), never a
#       bypass; the command-token path already denies earlier at tokenization -
#       only the cwd-fallback can carry such a name in.
[ -n "${LC_ALL:-}${LANG:-}" ] || export LANG=C
set -uo pipefail
set -f

# shellcheck disable=SC2329,SC2317 # invoked indirectly via `trap ... EXIT`
_on_exit() {
    local rc=$?
    case "$rc" in
        0|2) exit "$rc" ;;
        *)   echo "graphify-fence: DENY abnormal exit (rc=$rc); fail-closed" >&2; exit 2 ;;
    esac
}
trap _on_exit EXIT

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EVAL_HELPER="$SCRIPT_DIR/egress-matrix-eval.mjs"

CMD="${1:-}"

PHI_CONFIG_DIR="${CLAUDE_GLM_CONFIG_DIR:-$HOME/.config/claude-glm}"
LEDGER="${GRAPHIFY_LEDGER:-$HOME/.claude/graphify-egress.jsonl}"
LEDGER_TOOL="graphify"
LEDGER_PURPOSE=""
LUNA_ROOT="${LUNA_VAULT:-${LUNA_VAULT_PATH:-}}"

HANDOVER_ROOT=""
HANDOVER_LIB="$SCRIPT_DIR/../lib/handover-path.sh"
if [ -f "$HANDOVER_LIB" ]; then
    # shellcheck disable=SC1091
    if . "$SCRIPT_DIR/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
    # shellcheck source=../lib/handover-path.sh
    # shellcheck disable=SC1091
    . "$HANDOVER_LIB"
    HANDOVER_ROOT="$(handover_root 2>/dev/null || true)"
fi

HIMMEL_ROOT="${GRAPHIFY_HIMMEL_ROOT:-$(git -C "$SCRIPT_DIR" rev-parse --show-toplevel 2>/dev/null || true)}"

TOOL_CWD="${GRAPHIFY_TOOL_CWD:-$PWD}"

deny() {
    echo "graphify-fence: DENY $1" >&2
    exit 2
}

_GF_VIEW=0
_GF_LOGGED=""

_GF_MAX_CMD_BYTES=32768
_gf_count_bytes() { local LC_ALL=C; _GF_CMD_BYTES=${#CMD}; }
_gf_count_bytes
if [ "$_GF_CMD_BYTES" -gt "$_GF_MAX_CMD_BYTES" ]; then
    deny "routed command is ${_GF_CMD_BYTES} bytes, over the ${_GF_MAX_CMD_BYTES}-byte fence cap (fail-closed: a command this size cannot be scanned within the hook timeout)"
fi

PHI_EGRESS_LIB="$SCRIPT_DIR/phi-egress-lib.sh"
{ [ -f "$PHI_EGRESS_LIB" ] && [ -r "$PHI_EGRESS_LIB" ]; } || deny "shared predicates lib missing or unreadable at $PHI_EGRESS_LIB (fail-closed)"
# shellcheck source=./phi-egress-lib.sh
# shellcheck disable=SC1091
. "$PHI_EGRESS_LIB" || deny "failed to load shared predicates lib $PHI_EGRESS_LIB (fail-closed)"

GUARD_LIB="$SCRIPT_DIR/lib.sh"
{ [ -f "$GUARD_LIB" ] && [ -r "$GUARD_LIB" ]; } || deny "shared guard lib missing or unreadable at $GUARD_LIB (fail-closed)"
# shellcheck source=./lib.sh
# shellcheck disable=SC1091
. "$GUARD_LIB" || deny "failed to load shared guard lib $GUARD_LIB (fail-closed)"

_gf_deny_on_endpoint_override() {
    [ -n "${_GF_ENDPOINT_OVERRIDE:-}" ] || return 0
    deny "command-local endpoint-selector assignment ($_GF_ENDPOINT_OVERRIDE=...) in front of graphify - a per-call VAR=x prefix or env VAR=x changes which provider this extraction actually reaches, and this fence process's own environment cannot see it. Set it in the launching shell (export, or a persistent env) where fence classification can see it, or drop the prefix."
}

_GF_V=""
_gf_chomp() { while [ "${_GF_V%$'\n'}" != "$_GF_V" ]; do _GF_V="${_GF_V%$'\n'}"; done; }

_gf_plain() { local LC_ALL=C; case "$1" in *[!\ -~]*) return 1 ;; esac; }
_gf_ascii_lower() {
    if [ "${BASH_VERSINFO[0]}" -ge 4 ]; then
        local LC_ALL=C
        _GF_V="${1,,}"
    else
        _GF_V="$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
    fi
}
_lc_v() {
    _gf_ascii_lower "$1"
    _gf_plain "$1" || _GF_V="$(printf '%s' "$_GF_V" | tr '[:upper:]' '[:lower:]')"
}
_lc() { _lc_v "$1"; printf '%s' "$_GF_V"; }

_strip_to_st() {
    st="${1%\"}"; st="${st#\"}"
    st="${st%\'}"; st="${st#\'}"
    st="${st%\`}"; st="${st#\`}"
}

_strip_wrap() {
    local st
    _strip_to_st "$1"
    printf '%s' "$st"
}

_record_backend() {
    local nv; nv="$(_lc "$(_strip_wrap "$1")")"
    if [ "$backend_set" = 1 ] && [ "$backend_norm" != "$nv" ]; then
        backend_conflict=1
    fi
    backend="$1"; backend_norm="$nv"; backend_set=1
}

_record_model() {
    local nv; nv="$(_lc "$(_strip_wrap "$1")")"
    if [ -n "$ollama_model_flag" ] && [ "$ollama_model_flag" != "$nv" ]; then
        model_conflict=1
    fi
    ollama_model_flag="$nv"
}

_strip_cmd() {
    local t="$1"
    t="${t//\"/}"; t="${t//\'/}"; t="${t//\`/}"
    t="${t//\$/}"; t="${t//(/}";  t="${t//)/}"
    t="${t//\\/}"
    printf '%s' "$t"
}

_wrapper_base() {
    local t="$1"
    case "$t" in
        [A-Za-z]:*) t="${t#?:}" ;;
    esac
    printf '%s' "${t##*/}"
}

_abs() { _abs_v "$1"; printf '%s' "$_GF_V"; }

_abs_v() {
    local p st
    _strip_to_st "$1"
    _GF_V="$st"; _gf_chomp; p="$_GF_V"
    p="${p//\\//}"
    # shellcheck disable=SC2088 # the "~/" is a literal case-pattern, not an expansion
    case "$p" in
        "~")   p="$HOME" ;;
        "~/"*) p="$HOME/${p#\~/}" ;;
    esac
    case "$p" in
        /*)          : ;;
        [A-Za-z]:/*) : ;;
        [A-Za-z]:*)  p="$TOOL_CWD/${p#?:}" ;;
        *)           p="$TOOL_CWD/$p" ;;
    esac
    _GF_V="$p"; _gf_chomp
}

_is_abs_target() {
    local p="${1//\\//}"
    case "$p" in
        /*)          return 0 ;;
        [A-Za-z]:/*) return 0 ;;
        *)           return 1 ;;
    esac
}

_gf_apply_chdir() {
    local raw="$1"
    if [ "${_GF_CHDIR_APPLIED:-0}" = 1 ]; then
        _GF_CHDIR_DENY_REASON="chdir wrapper (env -C/--chdir, sudo -D/--chdir) given more than once in one invocation: $raw"
        return 0
    fi
    case "$raw" in
        ''|*[!A-Za-z0-9._/+-]*)
            _GF_CHDIR_DENY_REASON="cannot resolve chdir; run graphify from the target dir"
            return 0 ;;
    esac
    if [ "$CD_SEEN" = 1 ] && ! _is_abs_target "$raw"; then
        _GF_CHDIR_DENY_REASON="chdir wrapper directory argument is relative after an earlier cd/pushd/popd: $raw"
        return 0
    fi
    TOOL_CWD="$(_abs "$raw")"
    _GF_CHDIR_APPLIED=1
}

_gf_deny_on_chdir_unresolved() {
    [ -n "${_GF_CHDIR_DENY_REASON:-}" ] || return 0
    deny "$_GF_CHDIR_DENY_REASON"
}

_gf_deny_if_graphify_follows() {
    local k="$1"
    while [ "$k" -lt "$n" ]; do
        case "$(_strip_cmd "${toks[$k]}")" in
            *graphify*)
                deny "$2" ;;
        esac
        k=$((k+1))
    done
}

_exists_under_cwd() {
    [ -e "$TOOL_CWD/$1" ]
}

_normalize() { _normalize_v "$1"; printf '%s' "$_GF_V"; }

_normalize_v() {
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
    _GF_V="$prefix${result:-/}"; _gf_chomp
}

_drive_of() {
    local p; p="$(_normalize "$1")"
    case "$p" in
        [A-Za-z]:/*) _lc "${p%%:*}" ;;
        *)           printf '' ;;
    esac
}

_cross_drive_relative() {
    local t tdrive bdrive st
    _strip_to_st "${1:-}"
    _GF_V="$st"; _gf_chomp; t="$_GF_V"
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

_under_root() {
    local p r
    _normalize_v "$1"; _lc_v "$_GF_V"; p="$_GF_V"
    _normalize_v "$2"; _lc_v "$_GF_V"; r="$_GF_V"
    [ -n "$r" ] || return 1
    r="${r%/}"
    case "$p/" in "$r/"*) return 0 ;; esac
    return 1
}

_GF_CANON_SEEN=$'\n'
_canon_v() {
    case "$1" in *$'\n'*|*$'\t'*) _GF_V="$(_guard_phi_canon "$1")"; return ;; esac
    case "$_GF_CANON_SEEN" in
        *$'\n'"$1"$'\t'*)
            _GF_V="${_GF_CANON_SEEN#*$'\n'"$1"$'\t'}"
            _GF_V="${_GF_V%%$'\n'*}"
            return ;;
    esac
    _GF_V="$(_guard_phi_canon "$1")"
    case "$_GF_V" in *$'\n'*) ;; *) _GF_CANON_SEEN="$_GF_CANON_SEEN$1"$'\t'"$_GF_V"$'\n' ;; esac
}

_resolve() { _resolve_v "$1" || return 1; printf '%s' "$_GF_V"; }

_resolve_v() {
    local p
    _canon_v "$1"
    p="$_GF_V"
    while [ -n "$p" ]; do
        [ ! -L "$p" ] || return 1
        case "$p" in */*) p="${p%/*}" ;; *) p="" ;; esac
    done
}

_view_path() { _view_path_v "$1" || return 1; printf '%s' "$_GF_V"; }

_view_path_v() {
    case "$_GF_VIEW" in
        1) _resolve_v "$1" ;;
        2) _normalize_v "$1"; _resolve_v "$_GF_V" ;;
        *) _GF_V="$1"; _gf_chomp ;;
    esac
}

_view_root_v() {
    if [ "$_GF_VIEW" = 0 ] || [ -z "$1" ]; then _GF_V="$1"; _gf_chomp; else _canon_v "$1"; fi
}

_views_differ() {
    local tok a r c st
    for r in "$LUNA_ROOT" "$HANDOVER_ROOT" "$HIMMEL_ROOT"; do
        [ -n "$r" ] || continue
        [ "$(_normalize "$(_guard_phi_canon "$r")")" = "$(_normalize "$r")" ] || return 0
    done
    for tok in "$TOOL_CWD" "$@"; do
        case "$tok" in -*) continue ;; esac
        _strip_to_st "$tok"
        [ "$tok" = "$TOOL_CWD" ] || is_path_like "$st" || _exists_under_cwd "$st" || continue
        a="$(_abs "$tok")"
        case "$a/" in */../*) return 0 ;; esac
        r="$(_resolve "$a")" || return 0
        c="$(_resolve "$(_normalize "$a")")" || return 0
        a="$(_normalize "$a")"
        if [ "$(_normalize "$r")" != "$a" ] || [ "$(_normalize "$c")" != "$a" ]; then return 0; fi
    done
    return 1
}

_salus_marked() {
    local d="$1" prev=""
    [ -d "$d" ] || d="${d%/*}"
    while [ -n "$d" ] && [ "$d" != "$prev" ]; do
        if [ -e "$d/.salus" ]; then return 0; fi
        prev="$d"
        d="${d%/*}"
    done
    return 1
}

_graphify_corpus_marker() {
    local d="$1" prev="" mk line
    [ -d "$d" ] || d="${d%/*}"
    while [ -n "$d" ] && [ "$d" != "$prev" ]; do
        mk="$d/.graphify-corpus"
        if [ -e "$mk" ]; then
            if ! _guard_file_readable "$mk"; then
                printf '__marker_unreadable__\t%s' "$mk"; return
            fi
            line=""
            IFS= read -r line < "$mk" || :
            line="${line%$'\r'}"
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%"${line##*[![:space:]]}"}"
            case "$line" in
                salus|luna-personal|luna-clippings|handover-state|himmel-code)
                    printf 'declared\t%s\t%s' "$line" "$d" ;;
                *)  printf '__marker_bad__\t%s\t%s' "$mk" "$line" ;;
            esac
            return
        fi
        prev="$d"
        d="${d%/*}"
    done
    return 0
}

_graphify_backend_marker() {
    local d="$1" mk content trimmed
    mk="$d/.graphify-backend"
    [ -e "$mk" ] || { printf ''; return; }
    if ! _guard_file_readable "$mk"; then
        printf '__backend_unreadable__\t%s' "$mk"; return
    fi
    content="$(cat "$mk" 2>/dev/null)"
    content="${content%$'\r'}"
    case "$content" in
        *$'\n'*)
            printf '__backend_bad__\t%s\t%s' "$mk" "multiline content"; return ;;
    esac
    trimmed="${content#"${content%%[![:space:]]*}"}"
    trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
    if [ -z "$trimmed" ]; then
        printf '__backend_bad__\t%s\t%s' "$mk" "empty"; return
    fi
    case "$trimmed" in
        *[!A-Za-z0-9._-]*)
            printf '__backend_bad__\t%s\t%s' "$mk" "invalid characters"; return ;;
    esac
    printf 'declared\t%s' "$trimmed"
}

_under_any_list() {
    _GF_LIST=miss
    local p="$1" listfile="$2" root
    if [ ! -e "$listfile" ] && [ ! -L "$listfile" ]; then
        _guard_phi_dir_provable "${listfile%/*}" || _GF_LIST=unreadable
        return
    fi
    _guard_file_readable "$listfile" || { _GF_LIST=unreadable; return; }
    while IFS= read -r root || [ -n "$root" ]; do
        root="${root%$'\r'}"
        root="${root#"${root%%[![:space:]]*}"}"
        root="${root%"${root##*[![:space:]]}"}"
        [ -n "$root" ] || continue
        case "$root" in \#*) continue ;; esac
        root="${root%/}"; root="${root%\\}"
        [ -n "$root" ] || continue
        if [ "${3:-}" = below ]; then
            if _under_root "$root" "$p" || { _canon_v "$root"; _under_root "$_GF_V" "$p"; }; then _GF_LIST=hit; return; fi
        elif _under_root "$p" "$root" || { _canon_v "$root"; _under_root "$p" "$_GF_V"; }; then _GF_LIST=hit; return; fi
    done < "$listfile"
}

classify() { _classify_v "$1"; printf '%s\n' "$_GF_CLASS"; }

_classify_v() {
    local apfs ap name mk rest mcorpus mdir luna handover himmel
    _GF_CLASS=""
    if _cross_drive_relative "$1" "$TOOL_CWD"; then
        _GF_CLASS="__cross_drive__"$'\t'"$1"; return
    fi
    _abs_v "$1"
    _view_path_v "$_GF_V" || { _GF_CLASS="__unresolved__"$'\t'"$1"; return; }
    apfs="$_GF_V"
    _normalize_v "$apfs"; ap="$_GF_V"
    _view_root_v "$LUNA_ROOT"; luna="$_GF_V"
    _view_root_v "$HANDOVER_ROOT"; handover="$_GF_V"
    _view_root_v "$HIMMEL_ROOT"; himmel="$_GF_V"
    if _salus_marked "$apfs"; then _GF_CLASS=salus; return; fi
    for name in phi-roots egress-denylist; do
        _under_any_list "$ap" "$PHI_CONFIG_DIR/$name"
        if [ "$_GF_LIST" = unreadable ]; then _GF_CLASS=__unreadable__; return; fi
        if [ "$_GF_LIST" = hit ]; then _GF_CLASS=salus; return; fi
    done
    if [ -n "$luna" ] && _under_root "$ap" "$luna"; then
        if _under_root "$ap" "$luna/Clippings"; then
            _GF_CLASS="luna-clippings"
        else
            _GF_CLASS="luna-personal"
        fi
        return
    fi
    if [ -n "$handover" ] && _under_root "$ap" "$handover"; then _GF_CLASS="handover-state"; return; fi
    if [ -n "$himmel" ] && _under_root "$ap" "$himmel"; then _GF_CLASS="himmel-code"; return; fi
    if [ -n "$LUNA_ROOT" ]; then
        mk="$(_graphify_corpus_marker "$apfs")"
        case "$mk" in
            declared$'\t'*)
                rest="${mk#declared$'\t'}"
                mcorpus="${rest%%$'\t'*}"
                mdir="${rest#*$'\t'}"
                _GF_CLASS="$mcorpus@declared"$'\t'"$mdir" ;;
            __marker_unreadable__*|__marker_bad__*) _GF_CLASS="$mk" ;;
        esac
    fi
}

_rank() { _rank_v "$1"; echo "$_GF_V"; }

_rank_v() {
    case "$1" in
        salus)          _GF_V=5 ;;
        luna-personal)  _GF_V=4 ;;
        luna-clippings) _GF_V=3 ;;
        handover-state) _GF_V=2 ;;
        himmel-code)    _GF_V=1 ;;
        adopter-repo)   _GF_V=1 ;;
        *)              _GF_V=0 ;;
    esac
}

_strongest() { _strongest_v "${1:-}" "${2:-}"; echo "$_GF_V"; }

_strongest_v() {
    local one
    _rank_v "$1"; one="$_GF_V"
    _rank_v "$2"
    if [ "$_GF_V" -gt "$one" ]; then _GF_V="$2"; else _GF_V="$1"; fi
}

_dir_marked() {
    local d="$1" prev=""
    [ -d "$d" ] || d="${d%/*}"
    while [ -n "$d" ] && [ "$d" != "$prev" ]; do
        if [ -e "$d/$2" ]; then return 0; fi
        prev="$d"
        d="${d%/*}"
    done
    return 1
}

_classify_tree() {
    local best=""
    for _GF_VIEW in 0 1 2; do
        _classify_tree_view "$1"
        _strongest_v "$best" "$CLASSIFY_TREE_CLASS"; best="$_GF_V"
    done
    _GF_VIEW=0
    CLASSIFY_TREE_CLASS="$best"
}

_classify_tree_view() {
    local t="$1" c apfs ap best found line name luna himmel
    CLASSIFY_TREE_CLASS=""
    _classify_v "$t"; c="$_GF_CLASS"
    _deny_on_classify_sentinel "$c"
    best="${c%%@declared*}"
    _abs_v "$t"
    _view_path_v "$_GF_V" || deny "a link on the way to $t does not resolve (fail-closed)"
    apfs="$_GF_V"
    _normalize_v "$apfs"; ap="$_GF_V"
    _view_root_v "$LUNA_ROOT"; luna="$_GF_V"
    _view_root_v "$HIMMEL_ROOT"; himmel="$_GF_V"
    if _dir_marked "$apfs" .obsidian; then _strongest_v "$best" luna-personal; best="$_GF_V"; fi
    if [ -d "$apfs" ]; then
        found="$(find "$apfs" \( -name .salus -o -name .obsidian \) -print 2>/dev/null)" \
            || deny "a directory under $apfs cannot be read through, so a .salus or .obsidian below it cannot be ruled out (fail-closed)"
        while IFS= read -r line; do
            case "${line##*/}" in
                .salus)    _strongest_v "$best" salus; best="$_GF_V" ;;
                .obsidian) _strongest_v "$best" luna-personal; best="$_GF_V" ;;
            esac
        done <<< "$found"
    fi
    for name in phi-roots egress-denylist; do
        _under_any_list "$ap" "$PHI_CONFIG_DIR/$name" below
        case "$_GF_LIST" in
            hit)        _strongest_v "$best" salus; best="$_GF_V" ;;
            unreadable) deny "a PHI root list under $PHI_CONFIG_DIR is not readable or not reachable (fail-closed)" ;;
        esac
    done
    if [ -n "$luna" ] && _under_root "$luna" "$ap"; then _strongest_v "$best" luna-personal; best="$_GF_V"; fi
    if [ -n "$himmel" ] && _under_root "$himmel" "$ap"; then _strongest_v "$best" himmel-code; best="$_GF_V"; fi
    CLASSIFY_TREE_CLASS="$best"
}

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

_ollama_url_host() {
    local u bare="$2" hp path re
    u="$(_lc "$1")"
    if [ "$bare" = 1 ]; then
        case "$u" in ''|*[!0-9]*) : ;; *) echo localhost; return 0 ;; esac
        case "$u" in :*) case "${u#:}" in ''|*[!0-9]*) : ;; *) echo localhost; return 0 ;; esac ;; esac
    fi
    case "$u" in
        http://*)  u="${u#http://}" ;;
        https://*) u="${u#https://}" ;;
        *://*)     return 1 ;;
        *)         [ "$bare" = 1 ] || return 1 ;;
    esac
    hp="${u%%/*}"
    path="${u#"$hp"}"
    case "$path" in *[!a-z0-9/._-]*) return 1 ;; esac
    re='^(\[::1\]|[a-z0-9]([a-z0-9.-]*[a-z0-9])?)(:[0-9]{1,5})?$'
    [[ "$hp" =~ $re ]] || return 1
    if [ "${BASH_REMATCH[1]}" = "[::1]" ]; then echo "::1"; else echo "${BASH_REMATCH[1]}"; fi
}

_ollama_provider() {
    local url bare=0 host model
    if [ "${OLLAMA_BASE_URL+set}" = set ]; then
        url="$OLLAMA_BASE_URL"
    elif [ -n "${OLLAMA_HOST:-}" ]; then
        url="$OLLAMA_HOST"; bare=1
    else
        url="http://127.0.0.1:11434"
    fi
    host="$(_ollama_url_host "$url" "$bare")" || { echo ollama-unverified; return; }
    case "$host" in
        ollama.com|*.ollama.com) echo ollama-cloud; return ;;
        localhost|127.0.0.1|::1) ;;
        *) echo ollama-unverified; return ;;
    esac
    model="$(_lc "${ollama_model_flag:-${OLLAMA_MODEL:-}}")"
    model="${model#"${model%%[![:space:]]*}"}"
    model="${model%"${model##*[![:space:]]}"}"
    model="${model%:latest}"
    case "$model" in
        *-cloud|*:cloud) echo ollama-cloud ;;
        *)               echo local-ollama ;;
    esac
}

_adopter_repo_listed() {
    node "$SCRIPT_DIR/../himmelctl/lib/graph-choices.js" listed "$1" >/dev/null 2>&1
}

_salus_ollama_cloud_optin() {
    local f
    [ -n "${HOME:-}" ] || return 1
    f="$HOME/.himmel/config.json"
    [ -L "$HOME/.himmel" ] && return 1
    [ -L "$f" ] && return 1
    [ -f "$f" ] && [ -r "$f" ] || return 1
    node -e 'let j; try { j = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); } catch (e) { process.exit(1); }
process.exit(j && j.graphify && j.graphify.salus_ollama_cloud_ok === true ? 0 : 1);' "$f" 2>/dev/null
}

_CLAUDE_REROUTE_VARS="CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY CLAUDE_CODE_USE_GATEWAY CLAUDE_CODE_USE_MANTLE CLAUDE_CODE_USE_ANTHROPIC_AWS"

_claude_reroute_var() {
    local LC_ALL=C
    local n v name val matched="" nocasematch_restore
    for n in $_CLAUDE_REROUTE_VARS; do
        eval "v=\"\${$n:-}\""
        if [ -n "$v" ]; then printf '%s' "$n"; return; fi
    done
    nocasematch_restore="$(shopt -p nocasematch)"
    shopt -s nocasematch
    for name in $(compgen -e 2>/dev/null); do
        case "$name" in
            ''|*[!A-Za-z0-9_]*) continue ;;
        esac
        eval "val=\"\${$name:-}\""
        [ -n "$val" ] || continue
        case " $_CLAUDE_REROUTE_VARS " in
            *" $name "*) matched="$name"; break ;;
        esac
    done
    eval "$nocasematch_restore"
    printf '%s' "$matched"
}

_map_anthropic_endpoint() {
    local backend_name="${1:-}" u host
    if { [ "$backend_name" = "claude-cli" ] || [ "$backend_name" = "claude-api" ]; } && [ -n "$(_claude_reroute_var)" ]; then
        echo anthropic-rerouted; return
    fi
    u="${ANTHROPIC_BASE_URL:-}"
    [ -n "$u" ] || { echo anthropic; return; }
    # `\` into `/`, so `https://evil.com\@api.anthropic.com` could resolve to
    # requires an explicit HTTPS scheme (a plaintext http:// endpoint would
    host="$(_guard_endpoint_host "$u")" || { echo anthropic-custom; return; }
    case "$host" in
        api.anthropic.com)          echo anthropic ;;
        api.z.ai|open.bigmodel.cn)  echo zai-glm ;;
        *)                          echo anthropic-custom ;;
    esac
}

map_provider() {
    local b="$1" hit=0
    case "$b" in
        ollama)
            _ollama_provider
            ;;
        deepseek)      echo deepseek ;;
        openai)
            case "${OPENAI_BASE_URL:-}"   in *api.deepseek.com*) hit=1 ;; esac
            case "${DEEPSEEK_BASE_URL:-}" in *api.deepseek.com*) hit=1 ;; esac
            if [ "$hit" = 1 ]; then echo deepseek; else echo openai; fi
            ;;
        glm|zai)       echo zai-glm ;;
        gemini|google) echo google-gemini ;;
        claude|claude-cli|claude-api) _map_anthropic_endpoint "$b" ;;
        *)             echo "$b" ;;
    esac
}

_json_escape() {
    local s="$1" i octal ctrl escaped
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    for i in {1..31}; do
        printf -v octal '%03o' "$i"
        printf -v ctrl '%b' "\\0$octal"
        printf -v escaped '\\u%04x' "$i"
        s="${s//$ctrl/$escaped}"
    done
    printf '%s' "$s"
}

ledger_append() {
    local dir ts ep decl="" bsrc="" purp="" key="|$2,$3,$4,$5|"
    case "$_GF_LOGGED" in *"$key"*) return 0 ;; esac
    [ "${6:-}" = 1 ] && decl=',"declared":true'
    [ -n "$LEDGER_PURPOSE" ] && purp=",\"purpose\":\"$LEDGER_PURPOSE\""
    [ -n "${7:-}" ] && bsrc=",\"declared_backend_source\":\"$(_json_escape "${7}")\""
    dir="$(dirname "$LEDGER")"
    mkdir -p "$dir" || return 1
    ts="$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u +%s)"
    ep="$(_json_escape "$1")"
    printf '{"ts":"%s","path":"%s","corpus":"%s","backend":"%s","provider":"%s","verdict":"%s"%s,"tool":"%s"%s%s}\n' \
        "$ts" "$ep" "$2" "$3" "$4" "$5" "$purp" "$LEDGER_TOOL" "$decl" "$bsrc" >> "$LEDGER" || return 1
    _GF_LOGGED="$_GF_LOGGED$key"
    return 0
}

_llm_free_subcmd() {
    case "$1" in
        update) return 0 ;;
        *)      return 1 ;;
    esac
}

apply_verdict() {
    local corpus="$1" target="$2" backend_raw="$3" declared="${4:-0}" subcmd="${5:-}" marker_dir="${6:-}" any_real_root="${7:-1}"
    local backend_effective provider verdict everr eout emsg optvar optval
    local declared_backend_source="" no_backend_msg bm rest bpath breason
    local agreed agreed_dir mdir_i val

    if [ -z "$backend_raw" ] && [ "$corpus" != "himmel-code" ]; then
        no_backend_msg="pass --backend explicitly, set GRAPHIFY_DECLARED_BACKEND in the launching shell, or add a .graphify-backend file next to the .graphify-corpus marker (GRAPHIFY_DECLARED_BACKEND / .graphify-backend only apply to LLM-free subcommands (update)) (graphify auto-detects cloud keys; the fence cannot see which) [corpus=$corpus subcommand=${subcmd:-<none>}]"
        if _llm_free_subcmd "$subcmd"; then
            if [ -n "${GRAPHIFY_DECLARED_BACKEND:-}" ]; then
                backend_raw="$GRAPHIFY_DECLARED_BACKEND"
                declared_backend_source="env"
            elif [ -n "$marker_dir" ]; then
                if [ "$any_real_root" = 1 ]; then
                    deny "$no_backend_msg (.graphify-backend file declarations apply only when EVERY classified target is a marker-declared staged copy - this invocation mixes staged and real-root targets; use --backend or set GRAPHIFY_DECLARED_BACKEND in the launching shell)"
                fi
                agreed=""; agreed_dir=""
                while IFS= read -r mdir_i; do
                    [ -n "$mdir_i" ] || continue
                    bm="$(_graphify_backend_marker "$mdir_i")"
                    case "$bm" in
                        declared$'\t'*)
                            val="${bm#declared$'\t'}"
                            if [ -n "$agreed" ] && [ "$(_lc "$val")" != "$(_lc "$agreed")" ]; then
                                deny "conflicting .graphify-backend declarations across staged corpus markers ($agreed_dir=$agreed $mdir_i=$val); all marker dirs must agree (fail-closed)"
                            fi
                            if [ -z "$agreed" ]; then agreed="$val"; agreed_dir="$mdir_i"; fi
                            ;;
                        __backend_unreadable__$'\t'*)
                            deny ".graphify-backend marker ${bm#__backend_unreadable__$'\t'} exists but is not a readable regular file (fail-closed)" ;;
                        __backend_bad__$'\t'*)
                            rest="${bm#__backend_bad__$'\t'}"; bpath="${rest%%$'\t'*}"; breason="${rest#*$'\t'}"
                            deny ".graphify-backend marker $bpath declares an invalid backend ($breason); must be a single-line, non-empty backend name (fail-closed)" ;;
                        '')
                            deny "no .graphify-backend file in staged corpus marker dir $mdir_i (every marker dir in the invocation needs one); $no_backend_msg" ;;
                    esac
                done <<< "$marker_dir"
                if [ -n "$agreed" ]; then
                    backend_raw="$agreed"
                    declared_backend_source="file"
                fi
            fi
        fi
        [ -n "$backend_raw" ] || deny "$no_backend_msg"
    fi
    if [ -z "$backend_raw" ]; then
        backend_effective="ollama"
    else
        backend_effective="$(_lc "$(_strip_wrap "$backend_raw")")"
    fi
    provider="$(map_provider "$backend_effective")"

    if [ "$provider" = "anthropic-rerouted" ]; then
        deny "claude backend is rerouted away from Anthropic ($(_claude_reroute_var) is set); its target (AWS Bedrock / Google Vertex / Foundry / a gateway) is not a ratified egress-matrix provider, so corpus content must not reach it classified as anthropic; refusing on every corpus (fail-closed). NOTE: only UNSET/EMPTY counts as off - '0' and 'false' are still set, and the CLI may well read them as ON. Fix: unset that variable in the launching shell, or pick a backend that does not read it (e.g. --backend ollama for local extraction)"
    fi

    if [ "$provider" = "anthropic-custom" ]; then
        # userinfo/credentials/query tokens (https://user:SECRET@host/...), and
        deny "claude backend points at an unverified endpoint (ANTHROPIC_BASE_URL is set to an unrecognized/unsupported value - not echoed, it may carry credentials); refusing on every corpus (fail-closed). Fix: unset ANTHROPIC_BASE_URL, or point it at https://api.anthropic.com or the ratified gateway https://api.z.ai (https only, exact host); or pick a backend that does not read it (e.g. --backend ollama for local extraction)"
    fi

    if [ "$provider" = "ollama-unverified" ]; then
        deny "ollama endpoint is not loopback and not ollama.com, or cannot be parsed (OLLAMA_BASE_URL wins over OLLAMA_HOST, as in graphify; value not echoed); refusing on every corpus (fail-closed). Fix: unset both, or point them at http://127.0.0.1:11434"
    fi

    command -v node >/dev/null 2>&1 || deny "node not found; cannot evaluate the egress matrix (fail-closed)"

    everr="$(mktemp 2>/dev/null || echo "")"
    if [ -n "$everr" ]; then
        if eout="$(node "$EVAL_HELPER" "$corpus" "$provider" extraction 2>"$everr")"; then
            :
        else
            emsg="$(tr '\n' ' ' < "$everr" 2>/dev/null)"
            rm -f "$everr"
            deny "egress matrix eval failed for $corpus x $provider x extraction: $emsg (fail-closed)"
        fi
        rm -f "$everr"
    else
        eout="$(node "$EVAL_HELPER" "$corpus" "$provider" extraction 2>&1)" \
            || deny "egress matrix eval failed for $corpus x $provider x extraction: $eout (fail-closed)"
    fi
    verdict="${eout%%$'\t'*}"

    case "$verdict" in
        allow)
            if [ "$declared" = 1 ] || [ -n "$declared_backend_source" ]; then
                ledger_append "$target" "$corpus" "$backend_effective" "$provider" "allow" "$declared" "$declared_backend_source" \
                    || deny "declared-corpus/declared-backend audit requires the ledger line (ledger unwritable): $corpus x $provider"
            fi
            return 0
            ;;
        allow+log)
            ledger_append "$target" "$corpus" "$backend_effective" "$provider" "allow+log" "$declared" "$declared_backend_source" \
                || deny "allow+log requires the ledger line (ledger unwritable): $corpus x $provider"
            return 0
            ;;
        conditional)
            case "$corpus/$provider" in
                salus/local-ollama)     optvar="GRAPHIFY_SALUS_LOCAL_OK=1";   optval="${GRAPHIFY_SALUS_LOCAL_OK:-}" ;;
                salus/ollama-cloud)
                    optvar="graphify.salus_ollama_cloud_ok=true in \$HOME/.himmel/config.json (persistent; absent, unreadable or malformed = deny)"
                    optval=0
                    if _salus_ollama_cloud_optin; then optval=1; fi
                    ;;
                adopter-repo/anthropic)
                    optvar="a root listed in graphify.choices.corpora of \$HOME/.himmel/config.json (absent, unreadable or malformed = deny)"
                    optval=0
                    if _adopter_repo_listed "$target"; then optval=1; fi
                    ;;
                *) deny "$corpus x $provider x extraction is conditional with no known opt-in (fail-closed)" ;;
            esac
            if [ "$optval" = "1" ]; then
                ledger_append "$target" "$corpus" "$backend_effective" "$provider" "conditional" "$declared" "$declared_backend_source" \
                    || deny "conditional requires the ledger line (ledger unwritable): $corpus x $provider"
                return 0
            fi
            deny "$corpus x $provider x extraction requires opt-in $optvar (matrix conditional cell)"
            ;;
        *)
            deny "$corpus x $provider x extraction -> $verdict (egress matrix)"
            ;;
    esac
}

_deny_on_classify_sentinel() {
    local rest mkpath mkcontent
    case "$1" in
        __cross_drive__$'\t'*)
            deny "drive-relative target '${1#__cross_drive__$'\t'}' resolves against Windows' per-drive current directory, which this fence cannot read - use an absolute path (fail-closed)" ;;
        __unreadable__)
            deny "a PHI root list under $PHI_CONFIG_DIR is not readable or not reachable (fail-closed)" ;;
        __unresolved__$'\t'*)
            deny "a link on the way to '${1#__unresolved__$'\t'}' does not resolve, so it cannot be classified (fail-closed)" ;;
        __marker_unreadable__$'\t'*)
            deny ".graphify-corpus marker ${1#__marker_unreadable__$'\t'} exists but is not a readable regular file (fail-closed)" ;;
        __marker_bad__$'\t'*)
            rest="${1#__marker_bad__$'\t'}"; mkpath="${rest%%$'\t'*}"; mkcontent="${rest#*$'\t'}"
            deny ".graphify-corpus marker $mkpath declares an invalid corpus: '$mkcontent' (must be salus|luna-personal|luna-clippings|handover-state|himmel-code)" ;;
    esac
}

evaluate_invocation() {
    _GF_LOGGED=""
    _GF_VIEW=0
    _evaluate_view "$@"
    _views_differ "$@" || return 0
    for _GF_VIEW in 1 2; do _evaluate_view "$@"; done
    _GF_VIEW=0
}

_evaluate_view() {
    local have_sub=0 subcmd="" want_backend=0 backend="" backend_norm="" backend_set=0 backend_conflict=0
    local want_model=0 ollama_model_flag="" model_conflict=0
    local unclassifiable=0 best_rank=-1 best_corpus="" best_target="" any_declared=0 marker_dirs="" any_real_root=0
    local tok st c r declared marker_dir tok_marker_dir skip_redir_target=0

    for tok in "$@"; do
        if [ "$skip_redir_target" = 1 ]; then skip_redir_target=0; continue; fi
        case "$tok" in
            '>'|'>>'|'<'|[0-9]'>')
                skip_redir_target=1; continue ;;
            '>'*|'<'*|[0-9]'>'*)
                continue ;;
        esac
        if [ "$want_backend" = 1 ]; then _record_backend "$tok"; want_backend=0; continue; fi
        if [ "$want_model" = 1 ]; then _record_model "$tok"; want_model=0; continue; fi
        case "$tok" in
            --backend)   want_backend=1; continue ;;
            --backend=*) _record_backend "${tok#--backend=}"; continue ;;
            --model)     want_model=1; continue ;;
            --model=*)   _record_model "${tok#--model=}"; continue ;;
        esac
        case "$tok" in
            -*) continue ;;
        esac
        if [ "$have_sub" = 0 ]; then
            _strip_to_st "$tok"
            if ! is_path_like "$st" && ! _exists_under_cwd "$st"; then
                subcmd="$(_lc "$st")"; have_sub=1; continue
            fi
            have_sub=1
        fi
        _strip_to_st "$tok"
        [ -n "$st" ] || continue
        is_path_like "$st" || _exists_under_cwd "$st" || continue
        if [ "$CD_SEEN" = 1 ] && ! _is_abs_target "$st"; then
            deny "relative graphify target after an in-command cd - the fence cannot track the shell's cwd; use absolute paths ($st)"
        fi
        c="$(classify "$st")"
        _deny_on_classify_sentinel "$c"
        tok_marker_dir=""
        case "$c" in
            *@declared$'\t'*)
                tok_marker_dir="${c#*@declared$'\t'}"
                c="${c%%@declared*}"
                any_declared=1
                ;;
        esac
        if [ -n "$tok_marker_dir" ]; then
            case "$'\n'$marker_dirs$'\n'" in
                *$'\n'"$tok_marker_dir"$'\n'*) : ;;
                *) marker_dirs="${marker_dirs:+$marker_dirs$'\n'}$tok_marker_dir" ;;
            esac
        elif [ -n "$c" ]; then
            any_real_root=1
        fi
        if [ -n "$c" ]; then
            r="$(_rank "$c")"
            if [ "$r" -gt "$best_rank" ]; then
                best_rank="$r"; best_corpus="$c"; best_target="$st"
            fi
        else
            unclassifiable=1
        fi
    done

    if [ "$unclassifiable" = 1 ]; then
        deny "unclassifiable path in graphify '$subcmd' invocation (fail-closed): $CMD"
    fi

    if [ "$backend_conflict" = 1 ]; then
        deny "conflicting --backend values in one graphify invocation (a blocked backend must stay blocked in every flag order): $CMD"
    fi
    if [ "$model_conflict" = 1 ]; then
        deny "conflicting --model values in one graphify invocation (a cloud model must stay classified in every flag order): $CMD"
    fi

    if [ -n "$best_corpus" ]; then
        apply_verdict "$best_corpus" "$best_target" "$backend" "$any_declared" "$subcmd" "$marker_dirs" "$any_real_root"
        return
    fi

    if [ "$CD_SEEN" = 1 ]; then
        deny "relative graphify target after an in-command cd - the fence cannot track the shell's cwd; use absolute paths (no path arg, cwd fallback)"
    fi
    c="$(classify "$TOOL_CWD")"
    _deny_on_classify_sentinel "$c"
    declared=0
    marker_dir=""
    case "$c" in
        *@declared$'\t'*)
            marker_dir="${c#*@declared$'\t'}"
            c="${c%%@declared*}"
            declared=1
            ;;
    esac
    [ -n "$c" ] || deny "unclassifiable cwd for graphify '$subcmd' (no classifiable path arg): $TOOL_CWD"
    if [ "$declared" = 1 ]; then any_real_root=0; else any_real_root=1; fi
    apply_verdict "$c" "$TOOL_CWD" "$backend" "$declared" "$subcmd" "$marker_dir" "$any_real_root"
}

classify_clause() {
    local n=$# i=0 raw s j k found fs inner seen_exec lbl_raw lbl_special gf_w
    local -a toks args
    toks=("$@")

    while [ "$i" -lt "$n" ]; do
        raw="${toks[$i]}"; s="$(_strip_cmd "$raw")"
        case "$s" in
            [A-Za-z_]*=*)
                case "${s%%=*}" in
                    ANTHROPIC_BASE_URL|CLAUDE_CODE_USE_BEDROCK|CLAUDE_CODE_USE_VERTEX|CLAUDE_CODE_USE_FOUNDRY|CLAUDE_CODE_USE_GATEWAY|CLAUDE_CODE_USE_MANTLE|CLAUDE_CODE_USE_ANTHROPIC_AWS|ANTHROPIC_API_KEY|ANTHROPIC_AUTH_TOKEN|OLLAMA_HOST|OLLAMA_BASE_URL|OLLAMA_MODEL)
                        _GF_ENDPOINT_OVERRIDE="${s%%=*}" ;;
                esac
                i=$((i+1)); continue ;;
        esac
        case "$(_wrapper_base "$s")" in
            nice)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    gf_w="$(_strip_cmd "${toks[$i]}")"
                    case "$gf_w" in
                        -n)   i=$((i+2)) ;;
                        --*)
                            if guard_is_long_abbrev "adjustment" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)   i=$((i+1)) ;;
                        *)    break ;;
                    esac
                done
                continue ;;
            time)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    gf_w="$(_strip_cmd "${toks[$i]}")"
                    case "$gf_w" in
                        -o|-f) i=$((i+2)) ;;
                        --*)
                            if guard_is_long_abbrev "output" "$gf_w" || guard_is_long_abbrev "format" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)    i=$((i+1)) ;;
                        *)     break ;;
                    esac
                done
                continue ;;
            nohup)
                i=$((i+1))
                if [ "$i" -lt "$n" ] && [ "$(_strip_cmd "${toks[$i]}")" = "--" ]; then
                    i=$((i+1))
                fi
                continue ;;
            command)
                i=$((i+1))
                cmd_lookup=0
                while [ "$i" -lt "$n" ]; do
                    case "$(_strip_cmd "${toks[$i]}")" in
                        -v|-V) cmd_lookup=1; i=$((i+1)) ;;
                        -*) i=$((i+1)) ;;
                        *)  break ;;
                    esac
                done
                if [ "$cmd_lookup" -eq 1 ]; then
                    return 0
                fi
                continue ;;
            exec)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    case "$(_strip_cmd "${toks[$i]}")" in
                        -a) i=$((i+2)) ;;
                        -*) i=$((i+1)) ;;
                        *)  break ;;
                    esac
                done
                continue ;;
            builtin)
                i=$((i+1)); continue ;;
            setsid)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    case "$(_strip_cmd "${toks[$i]}")" in
                        -*) i=$((i+1)) ;;
                        *)  break ;;
                    esac
                done
                continue ;;
            quiet-run.sh)
                if [ $((i+3)) -lt "$n" ]; then
                    lbl_raw="${toks[$((i+1))]}"
                    lbl_special="${lbl_raw//[^\'\"\\]/}"
                    if [ -z "$lbl_special" ] && [ "$(_strip_cmd "${toks[$((i+2))]}")" = "--" ]; then
                        i=$((i+3)); continue
                    fi
                fi
                k=$((i+1))
                while [ "$k" -lt "$n" ]; do
                    case "$(_strip_cmd "${toks[$k]}")" in
                        *graphify*)
                            deny "graphify via quiet-run.sh with an unparsable label is not statically fenceable; invoke graphify directly" ;;
                    esac
                    k=$((k+1))
                done
                return 0 ;;
            env)
                i=$((i+1))
                _GF_CHDIR_APPLIED=0
                while [ "$i" -lt "$n" ]; do
                    gf_w="$(_strip_cmd "${toks[$i]}")"
                    case "$gf_w" in
                        -*)
                            if [ "${toks[$i]}" != "$gf_w" ]; then
                                case "$gf_w" in
                                    *graphify*)
                                        deny "graphify via a wrapper option token containing a quote, backtick, backslash or substitution character is not statically fenceable; invoke graphify directly" ;;
                                esac
                                _gf_deny_if_graphify_follows $((i+1)) \
                                    "graphify via a wrapper option token containing a quote, backtick, backslash or substitution character is not statically fenceable; invoke graphify directly"
                                return 0
                            fi ;;
                    esac
                    case "$gf_w" in
                        -u)   i=$((i+2)) ;;
                        -C)
                            _gf_apply_chdir "${toks[$((i+1))]:-}"
                            if [ -n "${_GF_CHDIR_DENY_REASON:-}" ]; then
                                _gf_deny_if_graphify_follows $((i+1)) "$_GF_CHDIR_DENY_REASON"
                                return 0
                            fi
                            i=$((i+2)) ;;
                        -C?*) _gf_apply_chdir "${toks[$i]#-C}"; i=$((i+1)) ;;
                        --*)
                            if guard_is_long_abbrev "chdir" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then
                                    _gf_apply_chdir "${toks[$i]#*=}"; i=$((i+1))
                                else
                                    _gf_apply_chdir "${toks[$((i+1))]:-}"
                                    if [ -n "${_GF_CHDIR_DENY_REASON:-}" ]; then
                                        _gf_deny_if_graphify_follows $((i+1)) "$_GF_CHDIR_DENY_REASON"
                                        return 0
                                    fi
                                    i=$((i+2))
                                fi
                            elif guard_is_long_abbrev "unset" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            elif guard_is_long_abbrev "split-string" "$gf_w"; then
                                k=$i
                                while [ "$k" -lt "$n" ]; do
                                    case "$(_strip_cmd "${toks[$k]}")" in
                                        *graphify*)
                                            deny "graphify via env -S/--split-string is not statically fenceable; invoke graphify directly" ;;
                                    esac
                                    k=$((k+1))
                                done
                                return 0
                            else
                                i=$((i+1))
                            fi ;;
                        -*C*)
                            k=$((i+1))
                            while [ "$k" -lt "$n" ]; do
                                case "$(_strip_cmd "${toks[$k]}")" in
                                    *graphify*)
                                        deny "graphify via a bundled env short option containing -C (env -iC/-vC/...) is not statically fenceable; invoke graphify directly, or spell -C separately" ;;
                                esac
                                k=$((k+1))
                            done
                            return 0 ;;
                        -*S*)
                            k=$i
                            while [ "$k" -lt "$n" ]; do
                                case "$(_strip_cmd "${toks[$k]}")" in
                                    *graphify*)
                                        deny "graphify via env -S/--split-string is not statically fenceable; invoke graphify directly" ;;
                                esac
                                k=$((k+1))
                            done
                            return 0 ;;
                        [A-Za-z_]*=*)
                            case "$gf_w" in
                                ANTHROPIC_BASE_URL=*|CLAUDE_CODE_USE_BEDROCK=*|CLAUDE_CODE_USE_VERTEX=*|CLAUDE_CODE_USE_FOUNDRY=*|CLAUDE_CODE_USE_GATEWAY=*|CLAUDE_CODE_USE_MANTLE=*|CLAUDE_CODE_USE_ANTHROPIC_AWS=*|ANTHROPIC_API_KEY=*|ANTHROPIC_AUTH_TOKEN=*|OLLAMA_HOST=*|OLLAMA_BASE_URL=*|OLLAMA_MODEL=*)
                                    _GF_ENDPOINT_OVERRIDE="${gf_w%%=*}" ;;
                            esac
                            i=$((i+1)) ;;
                        -*)           i=$((i+1)) ;;
                        *)            break ;;
                    esac
                done
                continue ;;
            timeout)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    gf_w="$(_strip_cmd "${toks[$i]}")"
                    case "$gf_w" in
                        -k|-s) i=$((i+2)) ;;
                        --*)
                            if guard_is_long_abbrev "kill-after" "$gf_w" || guard_is_long_abbrev "signal" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)    i=$((i+1)) ;;
                        *)     break ;;
                    esac
                done
                [ "$i" -lt "$n" ] && i=$((i+1))
                continue ;;
            stdbuf)
                i=$((i+1))
                while [ "$i" -lt "$n" ]; do
                    gf_w="$(_strip_cmd "${toks[$i]}")"
                    case "$gf_w" in
                        -i|-o|-e) i=$((i+2)) ;;
                        --*)
                            if guard_is_long_abbrev "input" "$gf_w" || guard_is_long_abbrev "output" "$gf_w" \
                                || guard_is_long_abbrev "error" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*)       i=$((i+1)) ;;
                        *)        break ;;
                    esac
                done
                continue ;;
            sudo)
                i=$((i+1))
                _GF_CHDIR_APPLIED=0
                while [ "$i" -lt "$n" ]; do
                    gf_w="$(_strip_cmd "${toks[$i]}")"
                    case "$gf_w" in
                        -*)
                            if [ "${toks[$i]}" != "$gf_w" ]; then
                                case "$gf_w" in
                                    *graphify*)
                                        deny "graphify via a wrapper option token containing a quote, backtick, backslash or substitution character is not statically fenceable; invoke graphify directly" ;;
                                esac
                                _gf_deny_if_graphify_follows $((i+1)) \
                                    "graphify via a wrapper option token containing a quote, backtick, backslash or substitution character is not statically fenceable; invoke graphify directly"
                                return 0
                            fi ;;
                    esac
                    case "$gf_w" in
                        -u|-g|-U|-p|-C|-r|-t|-h) i=$((i+2)) ;;
                        -D)
                            _gf_apply_chdir "${toks[$((i+1))]:-}"
                            if [ -n "${_GF_CHDIR_DENY_REASON:-}" ]; then
                                _gf_deny_if_graphify_follows $((i+1)) "$_GF_CHDIR_DENY_REASON"
                                return 0
                            fi
                            i=$((i+2)) ;;
                        -D?*) _gf_apply_chdir "${toks[$i]#-D}"; i=$((i+1)) ;;
                        --)                      i=$((i+1)); break ;;
                        --*)
                            if guard_is_long_abbrev "chdir" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then
                                    _gf_apply_chdir "${toks[$i]#*=}"; i=$((i+1))
                                else
                                    _gf_apply_chdir "${toks[$((i+1))]:-}"
                                    if [ -n "${_GF_CHDIR_DENY_REASON:-}" ]; then
                                        _gf_deny_if_graphify_follows $((i+1)) "$_GF_CHDIR_DENY_REASON"
                                        return 0
                                    fi
                                    i=$((i+2))
                                fi
                            elif guard_is_long_abbrev "user" "$gf_w" || guard_is_long_abbrev "group" "$gf_w" \
                                || guard_is_long_abbrev "other-user" "$gf_w" || guard_is_long_abbrev "prompt" "$gf_w" \
                                || guard_is_long_abbrev "close-from" "$gf_w" || guard_is_long_abbrev "role" "$gf_w" \
                                || guard_is_long_abbrev "type" "$gf_w" || guard_is_long_abbrev "host" "$gf_w"; then
                                if [ "$GUARD_LOPT_HAS_EQ" = 1 ]; then i=$((i+1)); else i=$((i+2)); fi
                            else
                                i=$((i+1))
                            fi ;;
                        -*D*)
                            k=$((i+1))
                            while [ "$k" -lt "$n" ]; do
                                case "$(_strip_cmd "${toks[$k]}")" in
                                    *graphify*)
                                        deny "graphify via a bundled sudo short option containing -D (sudo -nD/-EHD/...) is not statically fenceable; invoke graphify directly, or spell -D separately" ;;
                                esac
                                k=$((k+1))
                            done
                            return 0 ;;
                        [A-Za-z_]*=*)            i=$((i+1)) ;;
                        -*)                      i=$((i+1)) ;;
                        *)                       break ;;
                    esac
                done
                continue ;;
        esac
        break
    done
    [ "$i" -lt "$n" ] || return 0

    raw="${toks[$i]}"; s="$(_strip_cmd "$raw")"

    case "$s" in
        xargs|*/xargs)
            j=$((i+1))
            while [ "$j" -lt "$n" ]; do
                case "$(_strip_cmd "${toks[$j]}")" in
                    *graphify*)
                        deny "graphify via xargs/find -exec is not statically fenceable; invoke graphify directly" ;;
                esac
                j=$((j+1))
            done
            return 0
            ;;
        find|*/find)
            j=$((i+1)); seen_exec=0
            while [ "$j" -lt "$n" ]; do
                case "$(_strip_cmd "${toks[$j]}")" in
                    -exec|-execdir) seen_exec=1 ;;
                    *graphify*)
                        [ "$seen_exec" = 1 ] && \
                            deny "graphify via xargs/find -exec is not statically fenceable; invoke graphify directly" ;;
                esac
                j=$((j+1))
            done
            return 0
            ;;
    esac

    # shellcheck disable=SC2016 # literal `$(` / backtick case-patterns, not expansions
    case "$raw" in
        '$('*|'`'*)
            k="$i"; found=0
            while [ "$k" -lt "$n" ]; do
                case "$(_strip_cmd "${toks[$k]}")" in graphify|*/graphify) found=1 ;; esac
                case "${toks[$k]}" in *')'|*'`') k=$((k+1)); break ;; esac
                k=$((k+1))
            done
            case "$s" in
                bash|sh|zsh|dash|ksh|*/bash|*/sh|*/zsh|*/dash|*/ksh)
                    case "${toks[$k]:-}" in ''|'>'*|'<'*|[0-9]'>'*|'&>'*) found=0 ;; esac ;;
            esac
            if [ "$found" = 1 ]; then
                _gf_deny_on_endpoint_override
                _gf_deny_on_chdir_unresolved
                args=()
                while [ "$k" -lt "$n" ]; do args+=("${toks[$k]}"); k=$((k+1)); done
                evaluate_invocation ${args[@]+"${args[@]}"}
            fi
            case "$s" in
                bash|sh|zsh|dash|ksh|*/bash|*/sh|*/zsh|*/dash|*/ksh) ;;
                *) return 0 ;;
            esac
            ;;
    esac

    case "$s" in
        bash|sh|zsh|dash|ksh|*/bash|*/sh|*/zsh|*/dash|*/ksh)
            j=$((i+1))
            while [ "$j" -lt "$n" ]; do
                fs="$(_strip_cmd "${toks[$j]}")"
                case "$fs" in
                    -c)
                        j=$((j+1)); inner=""
                        while [ "$j" -lt "$n" ]; do inner="$inner ${toks[$j]}"; j=$((j+1)); done
                        inner="$(_strip_cmd "$inner")"
                        # shellcheck disable=SC2086 # intentional re-split of the unwrapped command
                        set -- $inner
                        classify_clause ${1+"$@"}
                        return
                        ;;
                    [-+]*[oO]|--rcfile|--init-file)
                        k=$((j+1))
                        # shellcheck disable=SC2016 # literal `$(` / backtick case-patterns
                        case "${toks[$k]:-}" in
                            *'$('*|*'`'*)
                                ( classify_clause "${toks[@]:$k}" ) || exit "$?"
                                while [ "$k" -lt "$n" ]; do
                                    case "${toks[$k]%[\"\']}" in *')'|*'`') break ;; esac
                                    k=$((k+1))
                                done ;;
                        esac
                        j=$((k+1)); continue ;;
                    [-+]*) j=$((j+1)); continue ;;
                    *)
                        classify_clause "${toks[@]:$j}"
                        return
                        ;;
                esac
            done
            return 0
            ;;
    esac

    case "$s" in
        graphify|*/graphify)
            _gf_deny_on_endpoint_override
            _gf_deny_on_chdir_unresolved
            args=()
            j=$((i+1))
            while [ "$j" -lt "$n" ]; do args+=("${toks[$j]}"); j=$((j+1)); done
            evaluate_invocation ${args[@]+"${args[@]}"}
            ;;
    esac
    return 0
}

if [ "${1:-}" = "--eval" ] && [ "$#" -ne 5 ]; then
    deny "--eval: expected exactly 4 operands <corpus> <backend> <abs-target> <tool-label>, got $(($# - 1)) (fail-closed)"
fi
if [ "$#" -eq 5 ] && [ "$1" = "--eval" ]; then
    ev_corpus="$2"; ev_backend="$3"; ev_target="$4"; ev_tool="$5"
    case "$ev_corpus" in
        salus|luna-personal|luna-clippings|handover-state|himmel-code|adopter-repo) ;;
        *) deny "--eval: unknown corpus class '$ev_corpus' (must be salus|luna-personal|luna-clippings|handover-state|himmel-code|adopter-repo)" ;;
    esac
    case "$ev_backend" in ''|*[!A-Za-z0-9._-]*) deny "--eval: backend must match [A-Za-z0-9._-]+ (fail-closed)" ;; esac
    case "$ev_tool" in ''|*[!A-Za-z0-9._-]*) deny "--eval: tool label must match [A-Za-z0-9._-]+ (fail-closed)" ;; esac
    _is_abs_target "$ev_target" || deny "--eval: target must be an absolute path (fail-closed)"
    LEDGER_TOOL="$ev_tool"
    LEDGER_PURPOSE="extraction"
    for _GF_VIEW in 0 1 2; do
        ev_class="$(classify "$ev_target")"
        _deny_on_classify_sentinel "$ev_class"
        ev_class="${ev_class%%@declared*}"
        ev_view_corpus="$(_strongest "$ev_corpus" "$ev_class")"
        apply_verdict "$ev_view_corpus" "$ev_target" "$ev_backend" 1 "" "" 1
    done
    exit 0
fi

if [ "${1:-}" = "--classify" ]; then
    [ "$#" -eq 2 ] || deny "--classify: expected exactly one operand <abs-target>, got $(($# - 1)) (fail-closed)"
    _is_abs_target "$2" || deny "--classify: target must be an absolute path (fail-closed)"
    _classify_tree "$2"
    [ -z "$CLASSIFY_TREE_CLASS" ] || printf '%s\n' "$CLASSIFY_TREE_CLASS"
    exit 0
fi

if [ "${1:-}" = "--classify-walkup" ]; then
    [ "$#" -eq 2 ] || deny "--classify-walkup: expected exactly one operand <abs-path>, got $(($# - 1)) (fail-closed)"
    _is_abs_target "$2" || deny "--classify-walkup: path must be an absolute path (fail-closed)"
    wk_best=""
    for _GF_VIEW in 0 1 2; do
        wk_out="$(classify "$2")"
        case "$wk_out" in
            __cross_drive__$'\t'*|__unreadable__|__unresolved__*|__marker_unreadable__*|__marker_bad__*) wk_best=unreadable; break ;;
        esac
        wk_best="$(_strongest "$wk_best" "${wk_out%%@declared*}")"
        if _dir_marked "$(_view_path "$(_abs "$2")")" .obsidian; then wk_best="$(_strongest "$wk_best" luna-personal)"; fi
    done
    wk_out="$wk_best"
    [ -z "$wk_out" ] || printf '%s\n' "$wk_out"
    exit 0
fi

tmp="$CMD"
tmp="${tmp//;/$'\n'}"
tmp="${tmp//|/$'\n'}"
tmp="${tmp//&/$'\n'}"

CD_SEEN=0

_GF_TOOL_CWD_BASE="$TOOL_CWD"

while IFS= read -r clause || [ -n "$clause" ]; do
    [ -n "$clause" ] || continue
    # shellcheck disable=SC2086 # intentional word split for tokenisation
    set -- $clause
    [ "$#" -gt 0 ] || continue
    _GF_ENDPOINT_OVERRIDE=""
    _GF_CHDIR_DENY_REASON=""
    _GF_CHDIR_APPLIED=0
    TOOL_CWD="$_GF_TOOL_CWD_BASE"
    classify_clause "$@"
    case "$(_strip_cmd "$1")" in
        cd|pushd|popd) CD_SEEN=1 ;;
    esac
done <<< "$tmp"

exit 0
