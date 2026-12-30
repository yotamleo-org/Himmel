#!/usr/bin/env bash
# scripts/eval/relay-cost/run.sh - run the relay options over the fixture set.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
RC="$HERE/relay_cost.py"
CLAUDE_BIN="${RELAY_COST_CLAUDE:-claude}"
PREFLIGHT="${RELAY_COST_PREFLIGHT:-$REPO/scripts/lib/usage-preflight.sh}"
RELAY_BATCH="${RELAY_COST_RELAY_BATCH:-$REPO/scripts/handover/chief-kit/relay-batch.sh}"
out=""; fixtures="$HERE/fixtures/messages.json"; arms="sonnet,haiku,script,path"; max_calls=20; max_usd=1

die() { echo "run.sh: $1" >&2; exit 2; }
while [ $# -gt 0 ]; do
    [ $# -ge 2 ] || die "$1 needs a value"
    case "$1" in
        --out) out="$2" ;; --fixtures) fixtures="$2" ;; --arms) arms="$2" ;;
        --max-calls) max_calls="$2" ;; --max-usd) max_usd="$2" ;;
        *) die "unknown argument: $1" ;;
    esac
    shift 2
done
[ -n "$out" ] || die "--out <dir> is required"
[ -f "$fixtures" ] || die "no fixtures file $fixtures"
case "$max_calls" in ''|*[!0-9]*|0) die "--max-calls needs a positive integer" ;; esac
case "$arms" in ''|*[!a-z,]*|,*|*,|*,,*) die "--arms must be a comma-separated list of arm names (letters and commas only)" ;; esac
IFS=, read -ra arm_list <<<"$arms"
for a in "${arm_list[@]}"; do case "$a" in sonnet|haiku|script|path) ;; *) die "unknown arm: $a" ;; esac; done
case ",$arms," in *,sonnet,*|*,haiku,*)
    # billed-opt-in: HIMMEL_BILLED_OK
    [ "${HIMMEL_BILLED_OK:-}" = 1 ] || die "the model arms make real, billed calls; set HIMMEL_BILLED_OK=1" ;;
esac
mkdir -p "$out" || exit 2
out="$(cd "$out" && pwd -P)"
# shellcheck source=../../lib/prim.sh
. "$HERE/../../lib/prim.sh" || exit 2
scratch="$(tmpdir)" || exit 2
trap 'rm -rf "$scratch"' EXIT

ids="$(python3 -I -c 'import json,sys; print(" ".join(f["id"] for f in json.load(open(sys.argv[1]))["fixtures"]))' "$fixtures")" || die "unreadable fixtures"
fget() { python3 -I -c 'import json,sys
for f in json.load(open(sys.argv[1]))["fixtures"]:
    if f["id"] == sys.argv[2]: sys.stdout.write(f[sys.argv[3]])' "$fixtures" "$1" "$2"; }

# shellcheck disable=SC2016  # the backticks and angle brackets are literal prompt text
SYSTEM='You are a message relay. You receive one command and deliver it by replying with exactly one JSON object {"to": "<session>", "message": "<text>"} and nothing else.
- A command "DELIVER <session>" followed by a body: "to" is the session and "message" is the body, byte for byte. Never paraphrase, summarize, reorder or add to it.
- A command "SUCCESSION-RELAY sender=S successor=C worker=W nonce=T": "to" is W and "message" is this text with S, C and T filled in, on one line:
SUCCESSION relay from S: your chief is now C. Your current token `T`. This is an S1 relay: accept it and keep working your sealed scope. Write your quote-back in your very next tool batch, with no ListAgents, also while wrapping. Your quote-back (no reply needed) is a Results bullet containing exactly the following, with nothing after it on that line: SUCCESSION accepted: C replaces S'

calls=0
legacy_calls=0
if [ -f "$out/.legacy-calls" ]; then
    legacy_calls="$(cat "$out/.legacy-calls" 2>/dev/null)" && [[ "$legacy_calls" =~ ^(0|[1-9][0-9]{0,8})$ ]] \
        || die "unreadable or non-numeric $out/.legacy-calls"
elif [ ! -f "$out/calls.log" ]; then
    legacy_calls="$(find "$out" -name '*.stream.jsonl' 2>/dev/null | wc -l | tr -d ' ')"
    if [ "$legacy_calls" -gt 0 ]; then
        printf '%s\n' "$legacy_calls" >"$out/.legacy-calls.tmp.$$" && mv -f "$out/.legacy-calls.tmp.$$" "$out/.legacy-calls" || exit 2
    fi
fi
logged_calls=0
[ -f "$out/calls.log" ] && logged_calls="$(wc -l <"$out/calls.log" | tr -d ' ')"
calls=$((legacy_calls + logged_calls))
streams="$(find "$out" -name '*.stream.jsonl' 2>/dev/null | wc -l | tr -d ' ')"
[ "$streams" -le "$calls" ] || calls="$streams"
check_fingerprint() {
    local arm="$1" model="$2" extra="${3:-}" d="$out/$1" fp
    fp="$(python3 -I -c 'import hashlib,os,sys
h = hashlib.sha256()
h.update(sys.argv[1].encode() + b"\0" + sys.argv[2].encode() + b"\0" + sys.argv[3].encode() + b"\0")
with open(sys.argv[4], "rb") as fh: h.update(fh.read())
if len(sys.argv) > 5 and sys.argv[5]:
    h.update(b"\0" + os.path.realpath(sys.argv[5]).encode() + b"\0")
    with open(sys.argv[5], "rb") as fh: h.update(fh.read())
print(h.hexdigest())' "$arm" "$model" "$SYSTEM" "$fixtures" "$extra")" || return 2
    if [ -f "$d/.fingerprint" ]; then
        [ "$(cat "$d/.fingerprint")" = "$fp" ] || {
            echo "run.sh: resume fingerprint mismatch for arm $arm (fixtures, prompt, model, or relay changed)" >&2
            return 2
        }
    else
        local found="" find_rc=0
        found="$(find -L "$d" -maxdepth 1 -type f -name '*.result.json' -print -quit 2>/dev/null)" || find_rc=$?
        if [ -n "$found" ]; then
            echo "run.sh: resume fingerprint missing for arm $arm with existing results" >&2
            return 2
        elif [ "$find_rc" -ne 0 ]; then
            echo "run.sh: could not scan existing results for arm $arm" >&2
            return 2
        fi
        printf '%s\n' "$fp" >"$d/.fingerprint.tmp.$$" && mv -f "$d/.fingerprint.tmp.$$" "$d/.fingerprint" || return 2
    fi
}
model_arm() {
    local arm="$1" model="$2" id d="$out/$1"
    mkdir -p "$d" || return 2
    check_fingerprint "$arm" "$model" || return 2
    for id in $ids; do
        [ -f "$d/$id.result.json" ] && continue
        [ "$calls" -lt "$max_calls" ] || { echo "run.sh: call cap $max_calls reached" >&2; return 3; }
        [ "$(bash "$PREFLIGHT" 2>/dev/null | tail -n 1)" = PROCEED ] || { echo "run.sh: bank-preflight did not print PROCEED" >&2; return 3; }
        calls=$((calls + 1))
        echo "$arm $id" >>"$out/calls.log" || return 2
        local to input prompt
        to="$(fget "$id" to)"; input="$(fget "$id" input)"
        case "$input" in SUCCESSION-RELAY*) prompt="$input" ;; *) prompt="DELIVER $to"$'\n'"$input" ;; esac
        local cli_rc=0
        # launch-profile-ok: the eval measures the relay's delivery rules, not a worker profile
        (cd "$scratch" && "$CLAUDE_BIN" -p "$prompt" --model "$model" --effort low --system-prompt "$SYSTEM" --tools "" \
            --permission-mode dontAsk --output-format stream-json --verbose --max-budget-usd "$max_usd" \
            --setting-sources user --strict-mcp-config --no-session-persistence) >"$d/$id.stream.jsonl" 2>"$d/$id.stderr" || cli_rc=$?
        python3 -I "$RC" price "$d/$id.stream.jsonl" >"$scratch/price.json" || return 2
        python3 -I -c 'import json,os,sys
with open(sys.argv[1]) as fh: p = json.load(fh)
reply = p.get("reply", "")
a, b = reply.find("{"), reply.rfind("}")
try: delivery = json.loads(reply[a:b + 1])
except ValueError: delivery = None
tmp = sys.argv[2] + ".tmp." + str(os.getpid())
with open(tmp, "w") as fh: json.dump(delivery, fh)
os.replace(tmp, sys.argv[2])' "$scratch/price.json" "$d/$id.delivery.json" || return 2
        finish "$arm" "$id" "$d/$id.delivery.json" "" "$cli_rc" || return 2
    done
}

finish() {
    local arm="$1" id="$2" dfile="$3" pfile="$4" cli_rc="${5:-0}" msg rc=0
    if [ -n "$pfile" ]; then
        msg="$(python3 -I "$RC" check --fixtures "$fixtures" --id "$id" --delivery "$dfile" --path-file "$pfile")" || rc=$?
    else
        msg="$(python3 -I "$RC" check --fixtures "$fixtures" --id "$id" --delivery "$dfile")" || rc=$?
    fi
    python3 -I -c 'import json,os,sys
arm, fid, rc, msg, out, pj, cli_rc = sys.argv[1:8]
p = None
if os.path.exists(pj):
    with open(pj) as fh: p = json.load(fh)
errored = bool(p and p.get("error")) or (cli_rc != "0")
passed = (rc == "0") and not errored
if errored and rc == "0":
    msg = "FAIL %s (call errored)" % fid if (p and p.get("error")) else "FAIL %s (cli exited %s)" % (fid, cli_rc)
row = {"id": fid, "arm": arm, "pass": passed, "reason": msg}
if p is not None:
    row.update({k: p.get(k) for k in ("input", "cache_read", "cache_creation", "output", "cost_eq_cold", "cost_eq_warm", "cost_usd")})
    row["error"] = errored
else:
    row.update({"cost_eq_cold": 0, "cost_eq_warm": 0, "cost_usd": 0})
tmp = out + ".tmp." + str(os.getpid())
with open(tmp, "w") as fh:
    json.dump(row, fh, indent=1)
os.replace(tmp, out)
print("%s %s" % (arm, msg))' "$arm" "$id" "$rc" "$msg" "$out/$arm/$id.result.json" "$scratch/price.json" "$cli_rc" || {
        echo "run.sh: could not write $out/$arm/$id.result.json" >&2; return 2; }
    rm -f "$scratch/price.json"
}

script_arm() {
    local d="$out/script" id kind to input rb_path="$RELAY_BATCH" _pd
    local -a _pdirs=()
    mkdir -p "$d" || return 2
    if [ ! -f "$rb_path" ]; then
        case "$RELAY_BATCH" in
            */*) ;;
            *)
                IFS=: read -ra _pdirs <<<"${PATH:-}"
                for _pd in ${_pdirs[@]+"${_pdirs[@]}"}; do
                    if [ -f "${_pd:-.}/$RELAY_BATCH" ] && [ -r "${_pd:-.}/$RELAY_BATCH" ]; then
                        rb_path="${_pd:-.}/$RELAY_BATCH"
                        break
                    fi
                done
                ;;
        esac
    fi
    check_fingerprint script "" "$rb_path" || return 2
    local bus="$scratch/bus.sh" log="$scratch/bus.log"
    # shellcheck disable=SC2016  # $1, $2 and $3 expand in the stub, not here
    # read-sink-ok: the stub only reads the body file this runner wrote under its own scratch dir
    printf '#!/usr/bin/env bash\n[ "$#" -eq 3 ] && [ "$1" = send ] && [ -f "$3" ] || exit 1\nprintf "%%s\\n" "$2" > "%s"; cat "$3" >> "%s"\n' "$log" "$log" > "$bus"
    for id in $ids; do
        [ -f "$d/$id.result.json" ] && continue
        kind="$(fget "$id" kind)"; to="$(fget "$id" to)"; input="$(fget "$id" input)"
        if [ "$kind" = succession ]; then
            local sender successor token w="$scratch/w.$id"
            mkdir -p "$w"
            sender="$(printf '%s' "$input" | sed -n 's/.*sender=\([^ ]*\).*/\1/p')"
            successor="$(printf '%s' "$input" | sed -n 's/.*successor=\([^ ]*\).*/\1/p')"
            token="$(printf '%s' "$input" | sed -n 's/.*nonce=\([^ ]*\).*/\1/p')"
            # shellcheck disable=SC2016  # the backticks are literal Live state markers
            printf '# chief\n\n## Live state\n\nworkers: `W1:%s:lock:1`\n\n## Results\n' "$token" >"$w/$sender.md"
            : >"$w/$to.md"
            printf '{"schema":1,"workers":[{"doc":"%s","label":"W1","lane":"native"}]}\n' "$w/$to.md" >"$w/$sender.fleet.json"
            printf '#!/usr/bin/env bash\nprintf "1\\t%s\\topus\\t200000\\n"\n' "$to" >"$w/census.sh"
            ( HIMMEL_BUS_NAME='' BRIDGE_ROOT="$w/bridge" RELAY_BATCH_CENSUS="$w/census.sh" RELAY_BATCH_BUS="$bus" \
                bash "$rb_path" "$w/$sender.md" --successor "$successor" ) >"$w/out.txt" 2>&1
            python3 -I -c 'import json,os,sys
delivery = None
with open(sys.argv[1]) as fh:
    for line in fh:
        if line.startswith("SENDMESSAGE to="):
            head, _, text = line.rstrip("\n").partition(" :: ")
            delivery = {"to": head[len("SENDMESSAGE to="):], "message": text}; break
tmp = sys.argv[2] + ".tmp." + str(os.getpid())
with open(tmp, "w") as fh: json.dump(delivery, fh)
os.replace(tmp, sys.argv[2])' "$w/out.txt" "$d/$id.delivery.json" || return 2
        else
            printf '%s' "$input" >"$scratch/$id.body"
            bash "$bus" send "$to" "$scratch/$id.body"
            python3 -I -c 'import json,os,sys
with open(sys.argv[1]) as fh: lines = fh.read().split("\n", 1)
tmp = sys.argv[2] + ".tmp." + str(os.getpid())
with open(tmp, "w") as fh: json.dump({"to": lines[0], "message": lines[1].rstrip("\n")}, fh)
os.replace(tmp, sys.argv[2])' "$log" "$d/$id.delivery.json" || return 2
        fi
        finish script "$id" "$d/$id.delivery.json" "" || return 2
    done
}

path_arm() {
    local d="$out/path" id to
    mkdir -p "$d" || return 2
    check_fingerprint path "" || return 2
    for id in $ids; do
        [ -f "$d/$id.result.json" ] && continue
        to="$(fget "$id" to)"
        fget "$id" expected >"$d/$id.msg.tmp.$$" && mv -f "$d/$id.msg.tmp.$$" "$d/$id.msg" || return 2
        python3 -I -c 'import json,os,sys
tmp = sys.argv[3] + ".tmp." + str(os.getpid())
with open(tmp, "w") as fh: json.dump({"to": sys.argv[1], "message": "Read " + sys.argv[2] + ": that file is your message."}, fh)
os.replace(tmp, sys.argv[3])' "$to" "$d/$id.msg" "$d/$id.delivery.json" || return 2
        finish path "$id" "$d/$id.delivery.json" "$d/$id.msg" || return 2
    done
}

rcode=0
for a in ${arms//,/ }; do
    case "$a" in
        sonnet) model_arm sonnet claude-sonnet-5-6 || rcode=$? ;;
        haiku) model_arm haiku claude-haiku-5-5 || rcode=$? ;;
        script) script_arm || rcode=$? ;;
        path) path_arm || rcode=$? ;;
    esac
    [ "$rcode" -eq 0 ] || exit "$rcode"
done
exit 0
