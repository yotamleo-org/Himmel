#!/usr/bin/env bash
# scripts/hermes/egress-gate.sh — egress-matrix gate for the Hermes dispatch
# chokepoint. Called by invoke.sh (which dispatch-trusted.sh execs)
# BEFORE hermes is spawned.
#
# WHY: scripts/guardrails/egress-matrix.json is the one corpus x provider x
# purpose policy, but the Hermes chokepoint never evaluated it — so a handover-
# or vault-backed prompt could still reach a provider the matrix denies
# (Alibaba/qwen, DeepSeek, Z.ai/GLM: de-listed)
# while graphify and claude-openrouter both honored the same deny.
#
# What it does: classifies the --prompt-file by PATH (physical path — symlinks
# and `..` resolved) into salus / luna-personal / luna-clippings /
# handover-state, maps the --provider to its matrix provider name, and asks
# scripts/guardrails/egress-matrix-eval.mjs (the shared first-match-wins
# evaluator; nothing re-implemented here) for the verdict at purpose=inference.
#
#   allow / allow+log -> permitted
#   conditional       -> permitted ONLY for the one cell this gate can verify:
#                        handover-state x openai-codex (brief-scoped — one
#                        prompt file per dispatch, through this chokepoint).
#                        Any other conditional cell (salus x local-ollama's
#                        per-run opt-in) is refused: the condition cannot be
#                        checked here, so it fails closed.
#   deny / anything else / evaluator unreachable / unknown provider -> refused
#
# The gate admits exactly ONE regular file per dispatch (a directory or other
# non-regular path is refused, as is a path under the handover root that
# resolves outside it). A permitted dispatch of a gated corpus appends one line
# to the ledger (HIMMEL_HERMES_EGRESS_LEDGER, default
# ~/.himmel/hermes-egress.jsonl) carrying the resolved path and its byte size;
# a ledger that cannot be written refuses the dispatch (allow+log obligation).
#
# SNAPSHOT: with --snapshot the gate copies the classified file
# ONCE into a snapshot it creates itself — a fresh private mode-0700 directory
# (mktemp -d) holding <dir>/prompt, created exclusively under umask 077 — and
# prints that DIRECTORY on stdout on success (nothing on stdout otherwise; a
# refusal removes it). The caller dispatches only <dir>/prompt — never the
# path — and removes <dir> when done, so a file swapped or a symlink retargeted
# after the gate cannot change what the interpreter reads. The caller never
# chooses the destination, so its permissions, aliasing (the prompt itself, a
# hard link to it) and pre-existing content cannot arise.
# The file's identity (dev:inode:size:mtime) is taken before classification and
# re-checked after the copy; any change, copy error or size mismatch refuses
# (fail closed). The ledger line carries the snapshot's sha256 and byte size.
# The copy is taken for un-gated files too: a swap could turn one into a gated one.
#
# A prompt file outside every gated corpus is NOT gated: public code
# (himmel-code) is allowed on every lane by the matrix's own wildcard row, so
# qwen/alibaba stays a legitimate --model for code work.
#
# --provider is REQUIRED for a gated corpus: without it hermes routes by its own
# profile default / model alias, which this gate cannot see, so an unresolvable
# provider is refused rather than assumed sanctioned.
#
#
# Usage: egress-gate.sh --prompt-file <path> [--provider <hermes-provider>]
#                       [--model <vendor/model>] [--snapshot]
# Exit: 0 permitted (or not a gated corpus) · 2 usage · 4 refused (fail-closed)
# Stdout: with --snapshot and exit 0, the snapshot directory (see SNAPSHOT).
#
# Environment:
#   HANDOVER_DIR / LUNA_VAULT_PATH / LUNA_VAULT   corpus roots (same as the fence)
#   HIMMEL_HERMES_EGRESS_LEDGER                   ledger path override (tests)
#
# Bash 3.2 safe (macOS / Git Bash on Windows).
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EVAL="$SCRIPT_DIR/../guardrails/egress-matrix-eval.mjs"
LEDGER="${HIMMEL_HERMES_EGRESS_LEDGER:-$HOME/.himmel/hermes-egress.jsonl}"
PURPOSE="inference"

refuse() { echo "egress-gate: REFUSED — $1" >&2; exit 4; }

prompt_file=""
provider=""
model=""
want_snapshot=0
snapdir=""
snapshot=""
keep_snapshot=0
trap '[ "$keep_snapshot" -eq 1 ] || [ -z "$snapdir" ] || rm -rf "$snapdir"' EXIT
while [ $# -gt 0 ]; do
    case "$1" in
        --prompt-file) [ $# -ge 2 ] || { echo "egress-gate: --prompt-file requires a value" >&2; exit 2; }
                       prompt_file="$2"; shift 2 ;;
        --provider)    [ $# -ge 2 ] || { echo "egress-gate: --provider requires a value" >&2; exit 2; }
                       provider="$2"; shift 2 ;;
        --model)       [ $# -ge 2 ] || { echo "egress-gate: --model requires a value" >&2; exit 2; }
                       model="$2"; shift 2 ;;
        --snapshot)    want_snapshot=1; shift ;;
        *) echo "egress-gate: unknown argument: $1" >&2; exit 2 ;;
    esac
done
[ -n "$prompt_file" ] || { echo "egress-gate: --prompt-file is required" >&2; exit 2; }

_canon() {
    local p="$1" n d i=0
    while [ -L "$p" ] && [ "$i" -lt 40 ]; do
        n="$(readlink "$p")" || return 1
        case "$n" in /*|[A-Za-z]:*) p="$n" ;; *) p="$(dirname "$p")/$n" ;; esac
        i=$((i + 1))
    done
    [ "$i" -lt 40 ] || return 1
    if [ -d "$p" ]; then ( cd -P "$p" 2>/dev/null && pwd -P ); return; fi
    d="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
    printf '%s/%s\n' "${d%/}" "$(basename "$p")"
}

_ident() {
    local o
    o="$(stat -c '%d:%i:%s:%Y' "$1" 2>/dev/null)" || o="$(stat -f '%d:%i:%z:%m' "$1" 2>/dev/null)" || return 1
    [ -n "$o" ] || return 1
    printf '%s\n' "$o"
}

take_snapshot() {
    [ "$want_snapshot" -eq 1 ] || return 0
    local after now ssize
    # prim-ok: invoke.sh removes only a hermes-snapshot.* directory this gate handed back, so the name is a safety check
    snapdir="$(umask 077; mktemp -d "${TMPDIR:-/tmp}/hermes-snapshot.XXXXXX" 2>/dev/null)" || snapdir=""
    if [ -z "$snapdir" ] || [ ! -d "$snapdir" ]; then
        snapdir=""
        refuse "cannot create the private prompt snapshot directory under '${TMPDIR:-/tmp}' — refusing rather than dispatching a path that can change under us"
    fi
    snapshot="$snapdir/prompt"
    ( umask 077; set -C; cat "$pf" > "$snapshot" ) 2>/dev/null || refuse "cannot copy '$pf' into the prompt snapshot — refusing rather than dispatching a path that can change under us"
    after="$(_ident "$pf")" || refuse "cannot re-stat '$pf' after the snapshot copy — refusing rather than trusting an unverified copy"
    [ "$after" = "$ident" ] || refuse "'$pf' changed between the egress classification and the snapshot copy (identity $ident -> $after) — refusing a swapped prompt file"
    now="$(_canon "$prompt_file")" || refuse "cannot re-resolve '$prompt_file' after the snapshot copy — refusing rather than trusting an unverified copy"
    [ "$now" = "$pf" ] || refuse "'$prompt_file' no longer resolves to the classified path '$pf' (now '$now') — refusing a swapped prompt file"
    ssize="$(wc -c < "$snapshot" 2>/dev/null | tr -d ' ')"
    [ "$ssize" = "$size" ] || refuse "the prompt snapshot holds ${ssize:-?} bytes but '$pf' was classified at $size — refusing a partial or changed copy"
}

emit_snapshot() {
    [ "$want_snapshot" -eq 1 ] || return 0
    keep_snapshot=1
    printf '%s\n' "$snapdir"
}

_lc() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

_under() {
    local p r
    p="$(_lc "$1")"; r="$(_lc "${2%/}")"
    [ -n "$r" ] || return 1
    [ "$p" = "$r" ] && return 0
    case "$p" in "$r"/*) return 0 ;; esac
    return 1
}

pf="$(_canon "$prompt_file")" || refuse "cannot resolve the prompt file path '$prompt_file' (symlink loop / unreadable) — refusing rather than classifying it blind"

luna_root=""
for v in "${LUNA_VAULT:-}" "${LUNA_VAULT_PATH:-}"; do
    if [ -n "$v" ]; then
        if [ -d "$v" ]; then
            luna_root="$(_canon "$v")" || refuse "cannot resolve the luna vault root '$v' — refusing rather than classifying blind"
        fi
        break
    fi
done

handover_root=""
HANDOVER_LIB="$SCRIPT_DIR/../lib/handover-path.sh"
[ -f "$HANDOVER_LIB" ] || refuse "handover-path.sh not found ($HANDOVER_LIB) — the handover root cannot be resolved, so a handover brief could not be recognised"
# shellcheck disable=SC1091
if . "$SCRIPT_DIR/../lib/load-dotenv.sh" 2>/dev/null; then load_dotenv HANDOVER_DIR 2>/dev/null || true; fi
# shellcheck source=../lib/handover-path.sh
# shellcheck disable=SC1091
. "$HANDOVER_LIB"
handover_root="$(handover_root 2>/dev/null || true)"
if [ -n "$handover_root" ]; then
    hr_raw="$handover_root"
    handover_root="$(_canon "$hr_raw")" || refuse "cannot resolve the handover root '$hr_raw' — refusing rather than classifying blind"
fi

[ -f "$pf" ] || refuse "'$prompt_file' (resolves to '$pf') is not a regular file — the gate admits exactly ONE regular file per dispatch (a directory, device or missing path is refused)"
case "$prompt_file" in /*|[A-Za-z]:*) lex="$prompt_file" ;; *) lex="$PWD/$prompt_file" ;; esac
if [ -n "$handover_root" ] && _under "$lex" "$hr_raw" && ! _under "$pf" "$handover_root"; then
    refuse "'$prompt_file' sits under the handover root but resolves to '$pf', outside the handover root — refusing a symlink/'..' escape rather than classifying it as un-gated"
fi
ident="$(_ident "$pf")" || refuse "cannot stat '$pf' — a snapshot needs the file's identity to detect a swap"
size="$(wc -c < "$pf" 2>/dev/null | tr -d ' ')"
case "$size" in ''|*[!0-9]*) refuse "cannot read the size of '$pf' — a permitted gated dispatch must record its byte size" ;; esac

corpus=""
d="$(dirname "$pf")"
while :; do
    if [ -e "$d/.salus" ]; then corpus="salus"; break; fi
    [ "$d" = "/" ] || [ "$d" = "." ] || [ "$(dirname "$d")" = "$d" ] && break
    d="$(dirname "$d")"
done
if [ -z "$corpus" ] && [ -n "$handover_root" ] && _under "$pf" "$handover_root" \
   && ! { [ -n "$luna_root" ] && _under "$luna_root" "$handover_root" && _under "$pf" "$luna_root"; }; then
    corpus="handover-state"
fi
if [ -z "$corpus" ] && [ -n "$luna_root" ] && _under "$pf" "$luna_root"; then
    if _under "$pf" "$luna_root/Clippings"; then corpus="luna-clippings"; else corpus="luna-personal"; fi
fi
[ -n "$corpus" ] || { take_snapshot; emit_snapshot; exit 0; }

[ -n "$provider" ] || refuse "prompt file is in corpus \"$corpus\" but no --provider was given — hermes would route by its own profile default / model alias, which this gate cannot see. Pass an explicit --provider (sanctioned for this corpus per scripts/guardrails/egress-matrix.json)."
case "$(_lc "$provider")" in
    alibaba-coding-plan) mprov="alibaba" ;;
    zai)                 mprov="zai-glm" ;;
    ollama)              mprov="local-ollama" ;;
    gemini)              mprov="google-gemini" ;;
    *)                   mprov="$(_lc "$provider")" ;;
esac

[ -f "$EVAL" ] || refuse "egress-matrix evaluator not found ($EVAL) — cannot evaluate corpus \"$corpus\" x provider \"$mprov\""
command -v node >/dev/null 2>&1 || refuse "node not found — cannot run the egress-matrix evaluator"
if [ "$corpus" = salus ] && [ "$mprov" = openrouter ]; then
    node "$SCRIPT_DIR/../lib/salus-model-blocklist.mjs" "--model=$model" \
        || refuse "the salus model blocklist does not clear model \"${model:-<none given>}\" for corpus \"salus\" on OpenRouter"
fi
line="$(node "$EVAL" "$corpus" "$mprov" "$PURPOSE" 2>/dev/null)" || refuse "egress-matrix evaluator failed for corpus \"$corpus\" x provider \"$mprov\""
verdict="${line%%$'\t'*}"
note="${line#*$'\t'}"

case "$verdict" in
    allow|allow+log) : ;;
    conditional)
        if [ "$corpus" != "handover-state" ] || [ "$mprov" != "openai-codex" ]; then
            refuse "corpus \"$corpus\" x provider \"$mprov\" is conditional (${note}) and this gate cannot verify that condition — refusing"
        fi ;;
    *) refuse "corpus \"$corpus\" x provider \"$mprov\" x purpose \"$PURPOSE\" is \"$verdict\" in the egress matrix (${note}). Sanctioned providers for this corpus are listed in scripts/guardrails/egress-matrix.json; for public code, pass a prompt file outside the vault/handover trees." ;;
esac

take_snapshot
mkdir -p "$(dirname "$LEDGER")" 2>/dev/null || refuse "cannot create the egress ledger directory for '$LEDGER' — a permitted gated dispatch must leave an audit line"
node -e 'const fs=require("fs"),c=require("crypto");const b=fs.readFileSync(process.argv[8]);process.stdout.write(JSON.stringify({ts:process.argv[1],corpus:process.argv[2],provider:process.argv[3],purpose:process.argv[4],verdict:process.argv[5],prompt:process.argv[6],bytes:Number(process.argv[7]),sha256:c.createHash("sha256").update(b).digest("hex")})+"\n")' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$corpus" "$mprov" "$PURPOSE" "$verdict" "$pf" "$size" "${snapshot:-$pf}" \
    >> "$LEDGER" 2>/dev/null || refuse "cannot append to the egress ledger '$LEDGER' — a permitted gated dispatch must leave an audit line"
emit_snapshot
exit 0
