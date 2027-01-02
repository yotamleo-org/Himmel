#!/usr/bin/env bash
# billed-exempt: launcher into a test VM; the operator or chief arming it is the billed act
# launch-guest.sh - start ONE claude session on a himmel test VM, the sanctioned guest launch for the worker-vm profile.
# Usage: launch-guest.sh [--dry-run] <vm> <prompt-file> | launch-guest.sh loop <start|sync|run|stop> ... (start [--vm <name>] --worktree <path> [--target vbox|tart] [--max-minutes N])
# launch-profile-ok-file: the claude runs on OpenRouter with the guest's own config, where no host profile applies
# The OpenRouter test key is the first line of ssh's input: no argument, no log and no file holds it.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
VMS_JSON="${LAUNCH_GUEST_VMS_JSON:-$HERE/../lib/vms.json}"
# shellcheck disable=SC2088  # the guest shell, not this one, expands the tilde
GUEST_REPO="${HIMMEL_GUEST_REPO:-~/himmel}"
# shellcheck disable=SC2088  # a literal ~/ prefix of a guest path, not a host expansion
case "$GUEST_REPO" in
    */../*|*/..|*[!A-Za-z0-9._/~-]*) echo "launch-guest: HIMMEL_GUEST_REPO must be an absolute or ~/ guest path of [A-Za-z0-9._/-], no .." >&2; exit 2 ;;
    '~/'*|/*) ;;
    *) echo "launch-guest: HIMMEL_GUEST_REPO must be an absolute or ~/ guest path of [A-Za-z0-9._/-], no .." >&2; exit 2 ;;
esac
ALLOWED_TOOLS='Read,Grep,Glob,Edit,Write,Bash(git:*),Bash(bash scripts/*:*)'
if [ "${1:-}" = loop ]; then
    shift
    exec bash "$HERE/builder-vm-loop.sh" "$@"
fi
DRY=0
USAGE="usage: launch-guest.sh [--dry-run] <vm> <prompt-file> | launch-guest.sh loop <start|sync|run|stop> ... (start [--vm <name>] --worktree <path> [--target vbox|tart] [--max-minutes N]; no --vm takes a himmel-bvl clone)"
while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY=1; shift ;;
        *) break ;;
    esac
done
if [ "$#" -ne 2 ]; then
    echo "$USAGE" >&2
    exit 2
fi
VM="$1"; PROMPT="$2"
TIMEOUT="${LAUNCH_GUEST_TIMEOUT:-1800}"
case "$VM" in ''|*[!A-Za-z0-9_-]*) echo "launch-guest: '$VM' is not a registered test VM name" >&2; exit 2 ;; esac
case "$TIMEOUT" in ''|*[!0-9]*|0*) echo "launch-guest: LAUNCH_GUEST_TIMEOUT must be whole seconds above 0, no leading zero" >&2; exit 2 ;; esac
ACCOUNT="${LAUNCH_GUEST_ACCOUNT:-$VM}"
case "$ACCOUNT" in ''|*[!A-Za-z0-9._-]*|[Ss][Kk]-*) echo "launch-guest: LAUNCH_GUEST_ACCOUNT must match [A-Za-z0-9._-]+ and not start with sk- (a label, never a token)" >&2; exit 2 ;; esac
TICKET="${LAUNCH_GUEST_TICKET:-}"
if [ -z "$TICKET" ]; then
    TICKET="$(git rev-parse --abbrev-ref HEAD 2>/dev/null | grep -io 'himmel-[0-9][0-9]*' | head -n 1 | tr '[:lower:]' '[:upper:]')" || TICKET=""
fi
[ -n "$TICKET" ] || TICKET=unknown
case "$TICKET" in *[!A-Za-z0-9-]*) echo "launch-guest: LAUNCH_GUEST_TICKET must match [A-Za-z0-9-]+" >&2; exit 2 ;; esac
[ -f "$PROMPT" ] || { echo "launch-guest: prompt file '$PROMPT' not found" >&2; exit 2; }
TOP="$(git rev-parse --show-toplevel 2>/dev/null || true)"
# shellcheck disable=SC2016  # the dollar signs are javascript regex syntax
if ! RESOLVED="$(node -e '
const fs = require("fs"), path = require("path");
const [p, top, tmp] = process.argv.slice(1);
const real = (x) => { try { return fs.realpathSync(x); } catch { return ""; } };
const r = real(p), t = real(top), s = real(tmp);
const secret = /^\.env|\.pem$|\.key$|^id_|^credentials/i;
if (!r || secret.test(path.basename(p)) || secret.test(path.basename(r))) process.exit(1);
const scratch = s && new RegExp("^" + s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&") + "/claude-" + process.getuid() + "/[^/]+/[^/]+/scratchpad/");
if ((t && r.startsWith(t + path.sep)) || (scratch && scratch.test(r))) console.log(r); else process.exit(1);
' "$PROMPT" "$TOP" "${TMPDIR:-/tmp}" 2>/dev/null)" || [ -z "$RESOLVED" ]; then
    echo "launch-guest: prompt file '$PROMPT' must live under the worktree or the session scratchpad and not be a secret-shaped file" >&2
    exit 2
fi
PROMPT="$RESOLVED"
if ! ROW="$(node -e '
const [file, vm] = process.argv.slice(1);
const e = JSON.parse(require("fs").readFileSync(file, "utf8"))[vm];
if (e && e.os === "ubuntu" && e.kind !== "station" && Number.isInteger(e.ssh_port) && /^[a-z_][a-z0-9_-]*$/.test(e.user ?? "")) console.log(e.ssh_port + " " + e.user);
' "$VMS_JSON" "$VM" 2>/dev/null)" || [ -z "$ROW" ]; then
    echo "launch-guest: '$VM' is not a registered test VM (an ubuntu guest in $VMS_JSON with ssh_port and user, not a station)" >&2
    exit 2
fi
PORT="${ROW%% *}"; GUSER="${ROW#* }"
MODEL="$(node "$HERE/../lib/supported-models.cjs" resolve --model haiku --provider openrouter)" || { echo "launch-guest: the model list gives no OpenRouter name for haiku" >&2; exit 2; }
INNER='IFS= read -r ANTHROPIC_AUTH_TOKEN; if [ -e ~/.claude/.credentials.json ]; then echo "a Claude login is stored on this test machine; remove it there: claude auth logout" >&2; exit 4; fi; '
INNER="${INNER}export ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL=https://openrouter.ai/api ANTHROPIC_API_KEY= ANTHROPIC_MODEL=$MODEL ANTHROPIC_DEFAULT_OPUS_MODEL=$MODEL ANTHROPIC_DEFAULT_SONNET_MODEL=$MODEL ANTHROPIC_DEFAULT_HAIKU_MODEL=$MODEL CLAUDE_CODE_SUBAGENT_MODEL=$MODEL; cd $GUEST_REPO && timeout --signal=KILL $TIMEOUT claude -p --permission-mode acceptEdits --allowedTools '$ALLOWED_TOOLS' --output-format json"
# shellcheck disable=SC2088
SSHO=(-o BatchMode=yes -o ConnectTimeout=15 -o "UserKnownHostsFile=~/.himmel/vm/known_hosts/$VM" -o StrictHostKeyChecking=accept-new)
CMD=(ssh -p "$PORT" "${SSHO[@]}" "$GUSER@127.0.0.1" "bash -lc $(printf %q "$INNER")")
if [ "$DRY" -eq 1 ]; then
    echo "ssh -p $PORT ${SSHO[*]} $GUSER@127.0.0.1 bash -lc \"$INNER\" < OPENROUTER_TEST_API_KEY, $PROMPT"
    exit 0
fi
PREFLIGHT="${LAUNCH_GUEST_PREFLIGHT:-$HERE/../lib/usage-preflight.sh}"
VERDICT="$(bash "$PREFLIGHT" 2>/dev/null | tail -n 1)"
case "$VERDICT" in
    SKIPPED-*) echo "launch-guest: bank preflight said $VERDICT - not launching a guest session" >&2; exit 2 ;;
esac
SECRETS=("${LAUNCH_GUEST_SECRETS:-$HERE/../lib/himmel-secrets}" exec --require --keys OPENROUTER_TEST_API_KEY --root "$HERE/../.." --)
if ! "${SECRETS[@]}" true; then
    echo "launch-guest: a session on a test machine runs on OpenRouter: store OPENROUTER_TEST_API_KEY on this computer, then run launch-guest.sh $VM $PROMPT again" >&2
    exit 2
fi
LRC=0; TO="$(command -v timeout || command -v gtimeout)"
${TO:+"$TO" 15} bash "$HERE/vm-lease.sh" take "$VM" > /dev/null 2>&1 < /dev/null || LRC=$?
case "$LRC" in 0 | 5) ;; *) echo "launch-guest: WARN vm-lease take $VM exited $LRC - launching anyway" >&2 ;; esac
OUT="$(mktemp "${TMPDIR:-/tmp}/launch-guest-out.XXXXXX")" || exit 1
trap 'rm -f "$OUT"' EXIT
T0="$(date +%s)"
# shellcheck disable=SC2016  # expanded by the inner bash, which becomes ssh
"${SECRETS[@]}" bash -c 'exec 3< <(printf "%s\n" "$OPENROUTER_TEST_API_KEY"; exec cat -- "$1"); unset OPENROUTER_TEST_API_KEY; shift; exec "$@" <&3 3<&-' _ "$PROMPT" "${CMD[@]}" > "$OUT" &
CPID=$!
CUT=1
trap 'CUT=1; kill -TERM "$CPID" 2>/dev/null' TERM INT QUIT
trap 'CUT=1; kill -HUP "$CPID" 2>/dev/null' HUP
while [ -n "$CUT" ]; do CUT=""; RC=0; wait "$CPID" || RC=$?; done
T1="$(date +%s)"
cat "$OUT"
if LEDGER="$(bash "$HERE/vm-cost.sh" --path 2>/dev/null)" && command -v jq >/dev/null 2>&1; then
    USD="$(jq -r 'if type == "object" and (.total_cost_usd | type) == "number" then .total_cost_usd else "" end' "$OUT" 2>/dev/null | tail -n 1)"
    SRC=guest-json; [ -n "$USD" ] || { USD=null; SRC=unknown; }
    DETAIL="$(jq -c 'if type == "object" then {
            model: ((.modelUsage // {}) | if type == "object" then to_entries | map(select(.key | type == "string")) | sort_by(-((.value.costUSD // 0) | if type == "number" then . else 0 end)) | (.[0].key // null) else null end),
            tokens_in: (.usage.input_tokens | if type == "number" then . else null end),
            tokens_out: (.usage.output_tokens | if type == "number" then . else null end),
            tokens_cache: ([.usage.cache_creation_input_tokens, .usage.cache_read_input_tokens] | map(select(type == "number")) | if length > 0 then add else null end)
        } else empty end' "$OUT" 2>/dev/null | tail -n 1)"
    [ -n "$DETAIL" ] || DETAIL='{"model":null,"tokens_in":null,"tokens_out":null,"tokens_cache":null}'
    mkdir -p "$(dirname "$LEDGER")" 2>/dev/null \
        && jq -nc --arg ticket "$TICKET" --arg vm "$VM" --arg account "$ACCOUNT" --argjson seconds "$((T1 - T0))" \
            --argjson usd "$USD" --arg src "$SRC" --argjson detail "$DETAIL" --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
            '{ticket: $ticket, vm: $vm, account: $account, seconds: $seconds, usd: $usd, usd_source: $src} + $detail + {ts: $ts}' >> "$LEDGER" 2>/dev/null \
        || echo "launch-guest: could not write the cost ledger row" >&2
else
    echo "launch-guest: cost ledger unavailable (no handover root or no jq) - no row written" >&2
fi
if command -v jq >/dev/null 2>&1 && jq -e 'type == "object" and .is_error == true and ((.result // "") | tostring | test("usage limit|quota|limit reached|rate limit|api error: 40[12]|not logged in|/login"; "i"))' "$OUT" >/dev/null 2>&1; then
    echo "launch-guest: '$ACCOUNT' hit a limit or a refused key at OpenRouter (quota, not retried) - look at the limit of OPENROUTER_TEST_API_KEY" >&2
    [ "$RC" -ne 0 ] || RC=1
fi
exit "$RC"
