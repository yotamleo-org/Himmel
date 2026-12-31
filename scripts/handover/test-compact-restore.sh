#!/usr/bin/env bash
# scripts/handover/test-compact-restore.sh - hermetic suite for the restore after a compaction:
# succession_walk, split_bus_records, start_parse and is_boundary of scripts/lib/transcript_deliveries.py,
# and scripts/handover/compact-restore.py.
# Tokens are minted at run time by worker-token.sh under this suite's temporary HOME and HANDOVER_DIR
# (the RB2 pattern of chief-kit/test-relay-batch.sh); they live only in the temporary directory, are
# compared there and are never printed. The stored rows in test-compact-restore-fixtures/ carry none.
# shellcheck disable=SC2016,SC2034
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
LIB="$ROOT/scripts/lib"
KIT="$HERE/chief-kit"
FIX="$HERE/test-compact-restore-fixtures"
RESTORE="${COMPACT_RESTORE:-$HERE/compact-restore.py}"
PY="$(command -v python3)"
T="$(mktemp -d "${TMPDIR:-/tmp}/compact-restore-test.XXXXXX")" || { echo "test-compact-restore: mktemp -d failed" >&2; exit 1; }
T="$(cd "$T" && pwd)"
trap 'chmod -R u+rw "$T" 2>/dev/null; rm -rf "$T"' EXIT
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY HIMMEL_CONSOLE_NAME HIMMEL_WORKER_CONTRACT HIMMEL_WORKER_CONTRACT_SHA256 \
    HIMMEL_WORKER_RESTORE_DIR HIMMEL_WORKER_RESTORE_GATE COMPACT_RESTORE_DEADLINE HIMMEL_BUS_NAME CLAUDE_CONFIG_DIR
export HOME="$T/home" HANDOVER_DIR="$T/handover-root" WORKER_SESSION_JIRA_STATUS=0 HB_LIB="$LIB" CR_T="$T" CR_FIX="$FIX"
mkdir -p "$HOME" "$HANDOVER_DIR"
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }
probe() { "$PY" -I "$T/probe.py" "$@" 2>"$T/probe.err"; }
build() { "$PY" -I "$T/build.py" "$@"; }

O=DEMO-nextleg-2026-11-27A-chief
N=DEMO-nextleg-2026-11-27B-chief
P=DEMO-third-session
export CR_O="$O" CR_N="$N" CR_P="$P"

echo "fixtures from real output (relay-batch.sh, worker-token.sh, deliver.mjs)"
RDIR="$HANDOVER_DIR/u/rb"; mkdir -p "$RDIR"
WSTEM=DEMO-60-N1-restore; LEG="$RDIR/$WSTEM.md"; RDOC="$RDIR/$O.md"
printf '# chief\n\n## Live state\n\nworkers: `N1:tok-span:lock1:11`\nqueue: none\n\n## Results\n' >"$RDOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"native"}]}\n' "$LEG" >"${RDOC%.md}.fleet.json"
printf '#!/usr/bin/env bash\ncat "%s/census.txt"\n' "$T" >"$T/census.sh"
printf '100\t%s\topus\t200000\n' "$WSTEM" >"$T/census.txt"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/send.log"\n' "$T" >"$T/send.sh"
printf '#!/usr/bin/env bash\ncat "$3" >> "%s/bus.body"\n' "$T" >"$T/bus.sh"
chmod +x "$T/census.sh" "$T/send.sh" "$T/bus.sh"
export RELAY_BATCH_CENSUS="$T/census.sh" RELAY_BATCH_BUS="$T/bus.sh" INBOX_SEND="$T/send.sh"
: >"$LEG"
bash "$KIT/worker-token.sh" mint "$LEG" A-N1 >"$T/t1" 2>/dev/null
printf '# worker\n\n## Results\n\n- 10:00 LIVE - x\n' >"$LEG"
: >"$T/bus.body"
HIMMEL_BUS_NAME="$O" bash "$KIT/relay-batch.sh" "$RDOC" --successor "$N" >"$T/rb-bus.out" 2>&1
cp "$T/bus.body" "$T/relay-bus.txt"
bash "$KIT/relay-batch.sh" "$RDOC" --successor "$N" >"$T/rb-sm.out" 2>&1
sed -n 's/^SENDMESSAGE to=[^ ]* :: //p' "$T/rb-sm.out" >"$T/relay-sm.txt"
HIMMEL_BUS_NAME="$O" bash "$KIT/relay-batch.sh" "$RDOC" --successor "$N" --fresh N1 >"$T/rb-fresh.out" 2>&1
sed -n 's/^SENDMESSAGE to=[^ ]* :: //p' "$T/rb-fresh.out" >"$T/relay-fresh.txt"
grep -o 'Your fresh token `[^`]*`' "$T/relay-fresh.txt" | sed 's/^Your fresh token `//; s/`$//' >"$T/t2"
check "the minted generation 1 token is non-empty" '[ -s "$T/t1" ]'
check "relay-batch.sh wrote a bus relay naming the successor" 'grep -qF "SUCCESSION relay from $O: your chief is now $N." "$T/relay-bus.txt"'
check "relay-batch.sh printed a SendMessage relay quoting the current token" '[ -s "$T/relay-sm.txt" ] && grep -qF "Your current token \`$(cat "$T/t1")\`" "$T/relay-sm.txt"'
check "relay-batch.sh --fresh printed a fresh generation 2 token" '[ -s "$T/t2" ] && ! cmp -s "$T/t1" "$T/t2"'
node --input-type=module -e '
const fs = await import("node:fs");
const formatRecord = (r, o) => [`bus #${r.n} ${r.c === 1 && r.f === o.console ? "" : "data "}from ${r.f}${o.re ? ` re #${o.re}` : ""}:`,
  ...r.b.split("\n").map((l) => `| ${l}`)].join("\n");
const envelope = (event, text) => event === "PostToolUse"
  ? JSON.stringify({ hookSpecificOutput: { hookEventName: event, additionalContext: text } }) : text;
const [o, p, t] = process.argv.slice(1);
const bus = fs.readFileSync(t + "/relay-bus.txt", "utf8").replace(/\n$/, "");
const chiefRec = formatRecord({ n: 7, f: o, c: 1, b: bus }, { console: o });
const peerRec = formatRecord({ n: 8, f: p, c: 1, b: bus.replace(/now [^.]+\./, "now " + p + ".") }, { console: o });
const ruling = formatRecord({ n: 6, f: o, c: 1, b: "RULING-BUS keep the scope" }, { console: o });
const chiefData = formatRecord({ n: 9, f: o, c: 0, b: bus }, { console: o });
fs.writeFileSync(t + "/bus.json", JSON.stringify({
  relay: envelope("PostToolUse", chiefRec),
  data_chief: envelope("PostToolUse", chiefData),
  batch: envelope("SessionStart", [ruling, peerRec].join("\n")),
  ruling: envelope("SessionStart", ruling),
}));' "$O" "$P" "$T" \
    || { echo "test-compact-restore: bus record rendering failed" >&2; exit 1; }
check "the bus records of old transcripts were rendered" '[ -s "$T/bus.json" ]'

cat >"$T/build.py" <<'PYEOF'
import copy, json, os, sys
T, FIX = os.environ["CR_T"], os.environ["CR_FIX"]
O, N, P = os.environ["CR_O"], os.environ["CR_N"], os.environ["CR_P"]
bus = json.load(open(T + "/bus.json"))
def txt(name):
    return open(os.path.join(T, name)).read().rstrip("\n")
def fixture(name):
    return json.load(open(os.path.join(FIX, name)))
def hook_payload(env):
    try:
        return json.loads(env)["hookSpecificOutput"]["additionalContext"]
    except ValueError:
        return env
def cs_text(sender, body, queued=False):
    tag = '<cross-session-message from="uds:/run/user/1000/cc-socks/42.sock" from-name="%s" from-mode="prompting">\n%s\n</cross-session-message>' % (sender, body)
    return tag if queued else "Another Claude session sent a message:\n" + tag
def cs(sender, body, origin="peer", hop=False, name=None, vlocal=True):
    d = copy.deepcopy(fixture("cross-session-user.json"))
    d["message"]["content"] = cs_text(sender, body)
    if origin is None:
        d.pop("origin", None)
    else:
        d["origin"].update({"kind": origin, "name": name or sender})
        if (origin != "peer" and vlocal != "keep") or vlocal is None:
            d["origin"].pop("verifiedLocal", None)
        elif vlocal is False:
            d["origin"]["verifiedLocal"] = False
        if hop:
            d["origin"]["hopChain"] = [{"from": "uds:/run/user/1000/cc-socks/41.sock", "name": "DEMO-hop"}]
    return d
def qcs(sender, body):
    d = copy.deepcopy(fixture("cross-session-queued.json"))
    d["attachment"]["prompt"] = cs_text(sender, body, queued=True)
    d["attachment"]["origin"].update({"kind": "peer", "name": sender})
    return d
def hook(text):
    d = copy.deepcopy(fixture("bus-hook-context.json"))
    d["attachment"]["content"] = [hook_payload(text)]
    return d
def user(text):
    return {"type": "user", "isSidechain": False, "message": {"role": "user", "content": text}}
def asst(text):
    return {"type": "assistant", "isSidechain": False, "message": {"role": "assistant", "content": [{"type": "text", "text": text}]}}
def tool_result(text):
    return {"type": "user", "isSidechain": False, "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "tu-x", "content": [{"type": "text", "text": text}]}]}}
t1 = txt("t1")
ROWS = {
    "operator": lambda: dict(user("RULING-OP from the operator"), origin={"kind": "human"}),
    "relay-bus": lambda: hook(bus["relay"]),
    "relay-batch-peer": lambda: hook(bus["batch"]),
    "relay-bus-data-chief": lambda: hook(bus["data_chief"]),
    "relay-fresh-unverified": lambda: cs(O, txt("relay-fresh.txt"), vlocal=False),
    "relay-fresh-noverified": lambda: cs(O, txt("relay-fresh.txt"), vlocal=None),
    "relay-fresh-otherkind": lambda: cs(O, txt("relay-fresh.txt"), origin="agent", vlocal="keep"),
    "bus-ruling": lambda: hook(bus["ruling"]),
    "relay-sm": lambda: cs(O, txt("relay-sm.txt")),
    "relay-sm-queued": lambda: qcs(O, txt("relay-sm.txt")),
    "relay-fresh": lambda: cs(O, txt("relay-fresh.txt")),
    "relay-fresh-hop": lambda: cs(O, txt("relay-fresh.txt"), hop=True),
    "relay-human": lambda: cs(O, txt("relay-sm.txt"), origin="human"),
    "relay-no-origin": lambda: cs(O, txt("relay-sm.txt"), origin=None),
    "relay-third": lambda: cs(P, txt("relay-sm.txt")),
    "relay-misnamed": lambda: cs(P, txt("relay-sm.txt"), name=O),
    "relay-own": lambda: asst(txt("relay-sm.txt")),
    "relay-operator": lambda: dict(user(txt("relay-sm.txt")), origin={"kind": "human"}),
    "relay-tool": lambda: tool_result(txt("relay-sm.txt")),
    "chief-ruling": lambda: cs(O, "RULING-C1 narrow to file x"),
    "succ-ruling": lambda: cs(N, "RULING-S1 from the successor"),
    "succ-token": lambda: cs(N, "RULING-S2 quoting your token `%s`" % t1),
    "third-token": lambda: cs(P, "PEER-T quoting your token `%s`" % t1),
    "o-token": lambda: cs(O, "RULING-O2 after the relay, quoting your token `%s`" % t1),
    "o-redirect": lambda: cs(O, txt("relay-sm.txt").replace("now " + N, "now " + P)),
    "boundary": lambda: fixture("compact-boundary.json"),
    "summary": lambda: fixture("compact-summary.json"),
    "boundary-sidechain": lambda: dict(fixture("compact-boundary.json"), isSidechain=True),
    "boundary-quoted": lambda: fixture("tool-result-quoting-boundary.json"),
    "boundary-word": lambda: user('the word "subtype":"compact_boundary" in a user row'),
}
out = sys.argv[1]
with open(out, "w") as f:
    for i, name in enumerate(sys.argv[2:], 1):
        d = ROWS[name]()
        d.setdefault("uuid", "u%d" % i)
        f.write(json.dumps(d) + "\n")
PYEOF

cat >"$T/probe.py" <<'PYEOF'
"""probe.py: runs the walk, the start parse and the boundary predicate; prints no token, only whether it
equals the minted generation 1 or 2."""
import json, os, sys
sys.path.insert(0, os.environ["HB_LIB"])
import transcript_deliveries as td
T = os.environ["CR_T"]
def tok_label(tok):
    if tok is None:
        return "none"
    for label in ("t1", "t2"):
        p = os.path.join(T, label)
        if os.path.exists(p) and open(p).read().strip() == tok:
            return label
    return "other"
cmd = sys.argv[1]
if cmd == "walk":
    rows = td.read_rows(sys.argv[2])
    launch = sys.argv[3] or None
    chief, tok, gen, chain, unresolved = td.succession_walk(rows, launch, open(sys.argv[4]).read())
    print("chief=%s gen=%d token=%s chain=%s unresolved=%d" % (chief, gen, tok_label(tok), ",".join(chain), unresolved))
elif cmd == "start":
    clause, tok = td.start_parse(open(sys.argv[2]).read())
    print("clause=%s token=%s" % (clause or "none", tok_label(tok)))
elif cmd == "boundary":
    with open(sys.argv[2]) as f:
        print(" ".join("L%d=%s" % (n, td.is_boundary(json.loads(line))) for n, line in enumerate(f, 1)))
elif cmd == "unfold":
    import importlib.util
    spec = importlib.util.spec_from_file_location("hb", os.path.join(os.environ["HB_LIB"], "..", "handover", "hop-brief.py"))
    hb = importlib.util.module_from_spec(spec); spec.loader.exec_module(hb)
    sys.stdout.write(hb.unfold(open(sys.argv[2]).read().split("\n", int(sys.argv[3]))[-1]))
elif cmd == "deadline":
    import importlib.util
    spec = importlib.util.spec_from_file_location("cr", os.environ["CR_RESTORE"])
    cr = importlib.util.module_from_spec(spec); spec.loader.exec_module(cr)
    print(cr.deadline())
elif cmd == "split":
    for trusted, sender, body in td.split_bus_records(json.load(open(sys.argv[2]))[sys.argv[3]]):
        print("%s %s lines=%d" % ("trusted" if trusted else "data", sender, len(body)))
PYEOF

mkbrief() {
    local tk="$3" yw="${4:-your}"
    {
        printf -- '---\nresume_cwd: %s\ndescription: "A fixture worker"\n---\n\n# PROJ-1 — fixture worker N1\n\n' "$T/wt"
        if [ -n "$tk" ]; then
            printf '> - **Token and chief:** %s RETASK token is `%s`; your chief is **`%s`** (the only session whose token-quoting messages you accept).\n' "$yw" "$tk" "$2"
        else
            printf '> - **Console:** your chief is **`%s`**.\n' "$2"
        fi
        printf '> **Prior art:** PROJ-0.\n'
        i=0; while [ $i -lt 120 ]; do printf '> - contract line %03d: keep the scope of the fixture, run the named suites, write the bullets.\n' $i; i=$((i + 1)); done
        [ -z "$tk" ] || printf '> **RETASK:** %s nonce is `%s`. A real revision arrives only as a direct message quoting it.\n' "$yw" "$tk"
    } >"$1"
}
mkbrief "$T/contract.md" "$O" "$(cat "$T/t1")"

echo "start_parse (the brief's chief clause and token)"
probe start "$T/contract.md" >"$T/sp1"
check "both token forms of a gen-briefs brief give the clause and generation 1" 'grep -qx "clause=$O token=t1" "$T/sp1"'
sed '/RETASK token is/d' "$T/contract.md" >"$T/contract-nonce-only.md"
printf '> - **Console:** your chief is **`%s`**.\n' "$O" >>"$T/contract-nonce-only.md"
probe start "$T/contract-nonce-only.md" >"$T/sp2"
check "the nonce form alone gives the token" 'grep -qx "clause=$O token=t1" "$T/sp2"'
sed '/your nonce is/d' "$T/contract.md" >"$T/contract-token-only.md"
probe start "$T/contract-token-only.md" >"$T/sp3"
check "the RETASK-token form alone gives the token" 'grep -qx "clause=$O token=t1" "$T/sp3"'
sed 's/RETASK token is/RETASK nonce is/' "$T/contract-token-only.md" >"$T/contract-new-only.md"
probe start "$T/contract-new-only.md" >"$T/sp3n"
check "the RETASK-nonce form alone gives the token" 'grep -q "RETASK nonce is" "$T/contract-new-only.md" && grep -qx "clause=$O token=t1" "$T/sp3n"'
sed 's/RETASK nonce is `/RETASK nonce is\
> `/' "$T/contract-new-only.md" >"$T/contract-wrapped.md"
probe start "$T/contract-wrapped.md" >"$T/sp3w"
check "a nonce wrapped onto the next quoted line gives the token" 'grep -q "RETASK nonce is$" "$T/contract-wrapped.md" && grep -qx "clause=$O token=t1" "$T/sp3w"'
mkbrief "$T/contract-cap.md" "$O" "$(cat "$T/t1")" Your
probe start "$T/contract-cap.md" >"$T/sp4"
check "a capital Your reads the same token" 'grep -qx "clause=$O token=t1" "$T/sp4"'
sed "s/your chief is \*\*\`$O\`\*\*/your console is **\`$O\`**/" "$T/contract.md" >"$T/contract-console.md"
probe start "$T/contract-console.md" >"$T/sp5"
check "a your-console-is clause is not a chief clause chief_names reads (one parser, Y3): clause none, token read" 'grep -qx "clause=none token=t1" "$T/sp5"'
mkbrief "$T/contract-notoken.md" "$O" ""
probe start "$T/contract-notoken.md" >"$T/sp6"; sprc=$?
check "a brief with no token gives could-not-be-read, not a refusal" '[ "$sprc" = 0 ] && grep -qx "clause=$O token=none" "$T/sp6"'
{ cat "$T/contract.md"; printf '> your RETASK token is `X-N9-0badf00d`\n'; } >"$T/contract-two.md"
probe start "$T/contract-two.md" >"$T/sp7"
check "two different token values give could-not-be-read" 'grep -qx "clause=$O token=none" "$T/sp7"'

echo "split_bus_records"
probe split "$T/bus.json" batch >"$T/split"
check "a batch splits into its records, each with its own head" '[ "$(sed -n 1p "$T/split" | cut -d" " -f1-2)" = "trusted $O" ] && [ "$(sed -n 2p "$T/split" | cut -d" " -f1-2)" = "data $P" ]'

echo "succession_walk"
walk() { probe walk "$1" "$2" "${3:-$T/contract.md}"; }
build "$T/w0.jsonl" operator chief-ruling
walk "$T/w0.jsonl" "$O" >"$T/w0"
check "no relay: the launching chief and generation 1" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=0" "$T/w0"'
build "$T/w1.jsonl" operator relay-bus succ-ruling
walk "$T/w1.jsonl" "$O" >"$T/w1"
check "C5b: the default bus relay gives the successor and generation 1" 'grep -qx "chief=$N gen=1 token=t1 chain=$O,$N unresolved=0" "$T/w1"'
build "$T/w2.jsonl" operator relay-fresh
walk "$T/w2.jsonl" "$O" >"$T/w2"
check "C5: the --fresh relay gives the successor and generation 2, the minted token" 'grep -qx "chief=$N gen=2 token=t2 chain=$O,$N unresolved=0" "$T/w2"'
build "$T/w2q.jsonl" relay-sm-queued
walk "$T/w2q.jsonl" "$O" >"$T/w2q"
check "a queued cross-session relay is followed" 'grep -qx "chief=$N gen=1 token=t1 chain=$O,$N unresolved=0" "$T/w2q"'
build "$T/w3.jsonl" relay-fresh-hop
walk "$T/w3.jsonl" "$O" >"$T/w3"
check "C7c: a relay row with a non-empty hopChain is followed" 'grep -qx "chief=$N gen=2 token=t2 chain=$O,$N unresolved=0" "$T/w3"'
mkbrief "$T/contract-old.md" "$P" "$(cat "$T/t1")"
build "$T/w4.jsonl" operator
walk "$T/w4.jsonl" "$O" "$T/contract-old.md" >"$T/w4"
check "C5c: the walk starts at the launching chief, not the brief's clause" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=0" "$T/w4"'
walk "$T/w4.jsonl" "" >"$T/w4b"
check "with no launching chief the walk starts at the brief's clause" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=0" "$T/w4b"'
for row in relay-batch-peer relay-human relay-own relay-operator relay-tool; do
    build "$T/n-$row.jsonl" operator "$row"
    walk "$T/n-$row.jsonl" "$O" >"$T/n-$row"
    check "$row changes nothing" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=0" "$T/n-$row"'
done
check "the current chief's untrusted bus record is a data record" 'grep -qF "bus #9 data from $O:" "$T/bus.json"'
build "$T/n-datachief.jsonl" operator relay-bus-data-chief
walk "$T/n-datachief.jsonl" "$O" >"$T/n-datachief"
check "an untrusted bus record from the current chief carrying the relay moves nothing" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=0" "$T/n-datachief"'
for row in relay-fresh-unverified relay-fresh-noverified relay-fresh-otherkind; do
    build "$T/n-$row.jsonl" operator "$row"
    walk "$T/n-$row.jsonl" "$O" >"$T/n-$row"
    check "$row: the chief's fresh-token relay is not followed and is counted unresolved" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=1" "$T/n-$row"'
done
build "$T/n-noorigin.jsonl" operator relay-no-origin
walk "$T/n-noorigin.jsonl" "$O" >"$T/n-noorigin"
check "C7b: a tag row with no origin is not followed and is counted unresolved" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=1" "$T/n-noorigin"'
build "$T/n-third.jsonl" operator relay-third
walk "$T/n-third.jsonl" "$O" >"$T/n-third"
check "a relay sentence from a third session moves nothing; quoting the token it is unresolved" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=1" "$T/n-third"'
build "$T/n-misnamed.jsonl" operator relay-misnamed
walk "$T/n-misnamed.jsonl" "$O" >"$T/n-misnamed"
check "a row whose origin name differs from its tag is not followed" 'grep -q "^chief=$O gen=1 token=t1 chain=$O " "$T/n-misnamed"'
build "$T/w5.jsonl" relay-bus relay-sm
walk "$T/w5.jsonl" "$O" >"$T/w5"
check "C7d: a repeat of a followed relay changes nothing and is not unresolved" 'grep -qx "chief=$N gen=1 token=t1 chain=$O,$N unresolved=0" "$T/w5"'
build "$T/w6.jsonl" third-token
walk "$T/w6.jsonl" "$O" >"$T/w6"
check "a token-quoting message from another sender is counted unresolved" 'grep -qx "chief=$O gen=1 token=t1 chain=$O unresolved=1" "$T/w6"'
build "$T/w7.jsonl" succ-token relay-bus
walk "$T/w7.jsonl" "$O" >"$T/w7"
check "Y6: a later proven relay clears an earlier unresolved row from the chief it names" 'grep -qx "chief=$N gen=1 token=t1 chain=$O,$N unresolved=0" "$T/w7"'
build "$T/w8.jsonl" relay-bus o-token
walk "$T/w8.jsonl" "$O" >"$T/w8"
check "Y6: a token-quoting message from a predecessor in the chain is not unresolved" 'grep -qx "chief=$N gen=1 token=t1 chain=$O,$N unresolved=0" "$T/w8"'
build "$T/w9.jsonl" relay-bus o-redirect
walk "$T/w9.jsonl" "$O" >"$T/w9"
check "a predecessor's relay naming a chief outside the chain moves nothing and is unresolved" 'grep -qx "chief=$N gen=1 token=t1 chain=$O,$N unresolved=1" "$T/w9"'

echo "is_boundary"
build "$T/b.jsonl" boundary boundary-quoted boundary-sidechain boundary-word summary
probe boundary "$T/b.jsonl" >"$T/b"
check "true for the real boundary row; false for a quoting tool result, a sidechain copy, a user row and the summary" 'grep -qx "L1=True L2=False L3=False L4=False L5=False" "$T/b"'

echo "compact-restore.py (task 3)"
export CR_RESTORE="$RESTORE"
g() { git -C "$1" -c core.hooksPath=/dev/null -c commit.gpgsign=false -c user.email=t@t -c user.name=t "${@:2}"; }
git init -q -b feat/restore-fixture "$T/wt"; printf 'a\n' >"$T/wt/a"; g "$T/wt" add a; g "$T/wt" commit -qm base
{ cat "$T/contract.md"; printf '> - a long contract line: %s end\n' "$(printf 'word %.0s' $(seq 1 880))"; } >"$T/c12.md"
check "the fixture contract is over 12 KB" '[ "$(wc -c <"$T/c12.md")" -gt 12288 ]'
sha() { "$PY" -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$1"; }
WDIR="$HANDOVER_DIR/u/w"; mkdir -p "$WDIR"
mkworker() {
    local d="$1" c="$2"; shift 2
    { cat "$c"; printf '\n## Results (newest at the bottom)\n\n- 10:00 LIVE — working\n'; for b in "$@"; do printf '%s\n' "$b"; done; } >"$d"
}
rn=0
restore() {
    rn=$((rn + 1)); RD="${RD_KEEP:-$T/rd-$rn}"; HDR="$T/hdr-$rn"
    local c="${4:-$T/c12.md}"
    printf '{"session_id":"s","transcript_path":"%s","cwd":"%s","hook_event_name":"SessionStart","source":"compact"}' "$2" "$T/wt" |
        env HIMMEL_CONSOLE_NAME="$3" HIMMEL_WORKER_CONTRACT="$c" HIMMEL_WORKER_CONTRACT_SHA256="${CR_SHA:-$(sha "$c")}" \
            HIMMEL_WORKER_RESTORE_DIR="$RD" ${CR_ENV:+"$CR_ENV"} "$PY" -I "$RESTORE" --doc "$1" >"$HDR" 2>"$HDR.err"
    echo $? >"$HDR.rc"
}
line1() { sed -n 1p "$HDR"; }
bullets() { grep -c '^- [0-9][0-9]:[0-9][0-9] BLOCKED — restore ' "$1"; }
tail_of() { bash -c '. "$1" && worker_tail_status "$2"' _ "$LIB/worker-tail-status.sh" "$1"; }
mode_of() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

DOC1="$WDIR/PROJ-1-N1-restore-2026-11-28.md"; mkworker "$DOC1" "$T/c12.md"
build "$T/r1.jsonl" operator chief-ruling boundary summary
restore "$DOC1" "$T/r1.jsonl" "$O"
check "the header starts HIMMEL-RESTORE v1 n=1, is under 2,000 bytes, and the hook exits 0" '[ "$(line1)" = "HIMMEL-RESTORE v1 n=1" ] && [ "$(wc -c <"$T/hdr-$rn")" -lt 2000 ] && [ "$(cat "$HDR.rc")" = 0 ]'
check "contract-1.md and pack-1.md exist, mode 600, and the header names both" '[ "$(mode_of "$RD/contract-1.md")" = 600 ] && [ "$(mode_of "$RD/pack-1.md")" = 600 ] && grep -qx "contract: $RD/contract-1.md" "$HDR" && grep -qx "pack: $RD/pack-1.md" "$HDR"'
probe unfold "$RD/contract-1.md" 3 >"$T/r1.unfolded"
check "the copy holds the whole contract after the three banner lines, folded so no line passes 1,500 characters" 'cmp -s "$T/r1.unfolded" "$T/c12.md" && [ "$(awk "{ if (length(\$0) > m) m = length(\$0) } END { print m }" "$RD/contract-1.md")" -le 1500 ]'
check "the header and the banner give the launch chief, the brief's token and generation 1" 'grep -qF "your RETASK token is \`$(cat "$T/t1")\`; your chief is **\`$O\`** (generation 1)" "$HDR" && sed -n 1p "$RD/contract-1.md" | grep -qF "generation 1: your RETASK token is \`$(cat "$T/t1")\`; your chief is **\`$O\`**"'
check "the pack carries the deliveries before the hook" 'grep -q "^item L1 (operator)" "$RD/pack-1.md" && grep -q "^item L2 (cross-session)" "$RD/pack-1.md"'
check "Y5: the header says to read on from the last line a stopped read returned" 'grep -qF "read on with offset set to the last line number it returned" "$HDR"'
check "without the gate flag the header says read both whole now, and not that other calls are refused" 'grep -qF "Read both files whole now" "$HDR" && ! grep -qF "refused until" "$HDR"'
check "no bullet is appended without a refusal" '[ "$(bullets "$DOC1")" = 0 ]'
CR_ENV=HIMMEL_WORKER_RESTORE_GATE=1 restore "$DOC1" "$T/r1.jsonl" "$O"
check "with the gate flag the header says every other tool call is refused until both are read" 'grep -qF "Every other tool call is refused until you have." "$HDR"'

echo "C9: both write orders in one session"
DOC9="$WDIR/PROJ-1-N1-c9-2026-11-28.md"; mkworker "$DOC9" "$T/c12.md"
build "$T/r9.jsonl" operator chief-ruling boundary summary
RD_KEEP="$T/rd-c9" restore "$DOC9" "$T/r9.jsonl" "$O"
cp "$T/rd-c9/contract-1.md" "$T/c9-first.md"
build "$T/r9-more.jsonl" chief-ruling
cat "$T/r9-more.jsonl" >>"$T/r9.jsonl"
RD_KEEP="$T/rd-c9" restore "$DOC9" "$T/r9.jsonl" "$O"
check "C9: boundary-first, then hook-first: the second restore writes contract-2.md and leaves contract-1.md as it was" '[ "$(line1)" = "HIMMEL-RESTORE v1 n=2" ] && [ -e "$T/rd-c9/contract-2.md" ] && cmp -s "$T/rd-c9/contract-1.md" "$T/c9-first.md"'
check "C9: the second pack carries every delivery up to its hook's start, the row after the boundary included" 'grep -q "^item L5 (cross-session)" "$T/rd-c9/pack-2.md"'

echo "the refusals (each appends exactly one BLOCKED bullet and no token)"
refusal() {
    REASON="$2"; check "$1: line 1 is refused=$2, one BLOCKED bullet, no contract copy, no token in Results or the header" \
        '[ "$(line1)" = "HIMMEL-RESTORE v1 n=1 refused=$REASON" ] && [ "$(bullets "$RDOC_R")" = 1 ] && grep -q "BLOCKED — restore 1 refused ($REASON)$" "$RDOC_R" && [ ! -e "$RD/contract-1.md" ] && [ ! -e "$RD/pack-1.md" ] && ! sed -n "/^## Results/,\$p" "$RDOC_R" | grep -qF "$(cat "$T/t1")" && ! grep -qF "$(cat "$T/t1")" "$HDR" && ! grep -q "contract-1.md" "$HDR"'
}
RDOC_R="$WDIR/PROJ-1-N1-refuse-contract-2026-11-28.md"; mkworker "$RDOC_R" "$T/c12.md"
CR_SHA=0000000000000000000000000000000000000000000000000000000000000000 restore "$RDOC_R" "$T/r1.jsonl" "$O"
refusal "C6: an altered contract" contract
check "C6: the refused header names no file" '! grep -qE "^(contract|pack): " "$HDR"'
check "I5: the restore directory holds no file after a refusal" '[ -z "$(ls -A "$RD" 2>/dev/null)" ]'
mkdir -p "$T/nonode"
for d in $(printf '%s' "$PATH" | tr ':' ' '); do for f in "$d"/*; do b="${f##*/}"; [ "$b" = node ] && continue; [ -x "$f" ] && [ ! -e "$T/nonode/$b" ] && ln -s "$f" "$T/nonode/$b"; done; done
RDOC_R="$WDIR/PROJ-1-N1-refuse-pack-2026-11-28.md"; mkworker "$RDOC_R" "$T/c12.md"
CR_ENV="PATH=$T/nonode" restore "$RDOC_R" "$T/r1.jsonl" "$O"
refusal "a pack that cannot be built (no node for the scrub)" pack
{ cat "$T/contract.md"; i=0; while [ $i -lt 1700 ]; do printf '> l%d\n' $i; i=$((i + 1)); done; } >"$T/c-lines.md"
RDOC_R="$WDIR/PROJ-1-N1-refuse-lines-2026-11-28.md"; mkworker "$RDOC_R" "$T/c-lines.md"
restore "$RDOC_R" "$T/r1.jsonl" "$O" "$T/c-lines.md"
refusal "a contract copy over 1,800 lines" cap
{ cat "$T/contract.md"; i=0; while [ $i -lt 150 ]; do printf '> %s\n' "$(printf 'b%.0s' $(seq 1 1400))"; i=$((i + 1)); done; } >"$T/c-bytes.md"
RDOC_R="$WDIR/PROJ-1-N1-refuse-bytes-2026-11-28.md"; mkworker "$RDOC_R" "$T/c-bytes.md"
restore "$RDOC_R" "$T/r1.jsonl" "$O" "$T/c-bytes.md"
refusal "a contract copy over 200,000 bytes and under 1,800 lines" cap
RDOC_R="$WDIR/PROJ-1-N1-refuse-deadline-2026-11-28.md"; mkworker "$RDOC_R" "$T/c12.md"
CR_ENV=COMPACT_RESTORE_DEADLINE=0 restore "$RDOC_R" "$T/r1.jsonl" "$O"
refusal "COMPACT_RESTORE_DEADLINE=0" deadline
RDOC_R="$WDIR/PROJ-1-N1-refuse-oserror-2026-11-28.md"; mkworker "$RDOC_R" "$T/c12.md"
: >"$T/rd-is-a-file"
RD_KEEP="$T/rd-is-a-file" restore "$RDOC_R" "$T/r1.jsonl" "$O"
refusal "a restore directory that cannot be made (a file is in its place)" pack
check "a filesystem error still exits 0 with no traceback" '[ "$(cat "$HDR.rc")" = 0 ] && ! grep -q Traceback "$HDR.err"'
check "Z3: a COMPACT_RESTORE_DEADLINE above 50 is read as 50, below it as given, junk as 50" '[ "$(COMPACT_RESTORE_DEADLINE=1000 probe deadline)" = 50 ] && [ "$(COMPACT_RESTORE_DEADLINE=7 probe deadline)" = 7.0 ] && [ "$(COMPACT_RESTORE_DEADLINE=x probe deadline)" = 50 ]'
DOCD="$WDIR/PROJ-1-N1-deadline-big-2026-11-28.md"; mkworker "$DOCD" "$T/c12.md"
CR_ENV=COMPACT_RESTORE_DEADLINE=1000 restore "$DOCD" "$T/r1.jsonl" "$O"
check "Z3: a deadline above 50 is not a refusal and appends no bullet" '[ "$(line1)" = "HIMMEL-RESTORE v1 n=1" ] && [ "$(bullets "$DOCD")" = 0 ]'

echo "the relaunch and the cross-check"
DOC5C="$WDIR/PROJ-1-N1-relaunch-2026-11-28.md"; mkworker "$DOC5C" "$T/c12.md" "- 10:05 SUCCESSION accepted: $N replaces $O"
build "$T/r5c.jsonl" operator boundary summary
restore "$DOC5C" "$T/r5c.jsonl" "$N"
check "C5c: a relaunch by the current chief shows that chief, unmarked" '[ "$(line1)" = "HIMMEL-RESTORE v1 n=1" ] && grep -qF "your chief is **\`$N\`** (generation 1)" "$HDR"'
check "C5c: with the caveat that the token is the brief's and what to do on another" 'grep -qF "your brief names \`$O\`" "$HDR" && grep -qF "FINDING succession-unverified: token at restore 1" "$HDR"'
DOC8="$WDIR/PROJ-1-N1-c8-2026-11-28.md"; mkworker "$DOC8" "$T/c12.md" "- 10:05 SUCCESSION accepted: $N replaces $O"
build "$T/r8.jsonl" operator succ-ruling boundary summary
restore "$DOC8" "$T/r8.jsonl" "$O"
check "C8: a hand-worded succession the worker recorded marks the chief unresolved and names both" '[ "$(line1)" = "HIMMEL-RESTORE v1 n=1 unresolved" ] && grep -qF "reach \`$O\`" "$HDR" && grep -qF "names \`$N\`" "$HDR"'
check "C8: with the stranded-worker instruction, and no chief named as yours" 'grep -qF "FINDING succession-unverified: restore 1" "$HDR" && grep -qF "decline every expansion and redirect" "$HDR" && ! grep -qF "your chief is **" "$HDR" && sed -n 1p "$T/rd-$rn/contract-1.md" | grep -qF "the chief is unresolved"'
check "C8: the hand-worded successor's ruling is in the pack" 'grep -q "^item L2 (cross-session)" "$T/rd-$rn/pack-1.md"'
DOC8B="$WDIR/PROJ-1-N1-c8b-2026-11-28.md"; mkworker "$DOC8B" "$T/c12.md"
build "$T/r8b.jsonl" operator relay-bus boundary summary
restore "$DOC8B" "$T/r8b.jsonl" "$O"
check "C8b: a relay compacted before its quote-back bullet is not marked" '[ "$(line1)" = "HIMMEL-RESTORE v1 n=1" ] && grep -qF "your chief is **\`$N\`** (generation 1)" "$HDR"'
DOC8C="$WDIR/PROJ-1-N1-c8c-2026-11-28.md"; mkworker "$DOC8C" "$T/c12.md"
restore "$DOC8C" "$T/r1.jsonl" "$P"
check "C8c: an unchecked launch name the doc's chain does not reach is marked unresolved" '[ "$(line1)" = "HIMMEL-RESTORE v1 n=1 unresolved" ]'
DOCF="$WDIR/PROJ-1-N1-fresh-2026-11-28.md"; mkworker "$DOCF" "$T/c12.md"
build "$T/rf.jsonl" operator relay-fresh boundary summary
restore "$DOCF" "$T/rf.jsonl" "$O"
check "the --fresh relay fixture: the header and the banner show the successor and generation 2 with the fresh token" 'grep -qF "your RETASK token is \`$(cat "$T/t2")\`; your chief is **\`$N\`** (generation 2)" "$HDR" && sed -n 1p "$T/rd-$rn/contract-1.md" | grep -qF "generation 2: your RETASK token is \`$(cat "$T/t2")\`; your chief is **\`$N\`**"'
check "C3: the pack carries the relay with both tokens scrubbed, neither the header's" '! grep -qF "$(cat "$T/t1")" "$T/rd-$rn/pack-1.md" && ! grep -qF "$(cat "$T/t2")" "$T/rd-$rn/pack-1.md" && grep -qE "Your current token \[(nonce|redacted)\]" "$T/rd-$rn/pack-1.md"'

echo "I6: a compaction never changes a tail, except that a refusal makes it BLOCKED (Y2)"
for tl in "BLOCKED — waiting on the chief" "READY 6300 0123456789abcdef0123456789abcdef01234567 GREEN"; do
    DOCT="$WDIR/PROJ-1-N1-tail-$rn-2026-11-28.md"; mkworker "$DOCT" "$T/c12.md" "- 10:06 $tl"
    before="$(tail_of "$DOCT")"
    restore "$DOCT" "$T/r1.jsonl" "$O"
    check "a ${before:-?} tail stays ${before:-?} after a restore" '[ -n "$before" ] && [ "$(tail_of "$DOCT")" = "$before" ]'
done
DOCY="$WDIR/PROJ-1-N1-tail-ready-refused-2026-11-28.md"; mkworker "$DOCY" "$T/c12.md" "- 10:06 READY 6300 0123456789abcdef0123456789abcdef01234567 GREEN"
CR_SHA=0000000000000000000000000000000000000000000000000000000000000000 restore "$DOCY" "$T/r1.jsonl" "$O"
check "Y2: a refused restore on a READY tail makes it BLOCKED" '[ "$(tail_of "$DOCY")" = BLOCKED ]'

echo "test-compact-restore: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
