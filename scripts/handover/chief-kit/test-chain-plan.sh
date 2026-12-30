#!/usr/bin/env bash
# test-chain-plan.sh — hermetic tests for chain-plan.sh: the merge order and MERGE-FORWARD
# lines of a chain graph (no flag gates the plan). Graphs are fixture JSON in the
# chain-graph.py --json shape; nothing touches git, gh or Jira.
#
# PLATFORM GUARD: The chief kit is Linux-only; this suite exercises a kit script.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SUT="${CHAIN_PLAN_SUT:-$HERE/chain-plan.sh}"
KP=HIMMEL
if ! command -v jq >/dev/null 2>&1; then
    printf 'SKIP - test-chain-plan.sh (jq not installed)\n'
    exit 0
fi
W="$(mktemp -d "${TMPDIR:-/tmp}/chain-plan-test.XXXXXX")" || exit 1
trap 'rm -rf "$W"' EXIT
export HIMMEL_QUOTA_DIR="$W/quota"
fails=0
pass() { printf 'ok - %s\n' "$1"; }
fail() { printf 'FAIL - %s\n' "$1"; fails=$((fails + 1)); }
same() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
has() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (missing '$3' in: $2)" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 (found '$3' in: $2)" ;; *) pass "$1" ;; esac; }

graph() {
    local f="$1" ids="" edges=""
    shift
    while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do ids="$ids${ids:+,}{\"id\":\"$1\"}"; shift; done
    shift
    while [ "$#" -ge 3 ]; do
        edges="$edges${edges:+,}{\"from\":\"$1\",\"to\":\"$2\",\"kind\":\"$3\",\"det\":\"D4\",\"evidence\":\"fixture\",\"files\":[],\"source\":\"derived\",\"cycle\":false}"
        shift 3
    done
    printf '{"nodes":[%s],"edges":[%s]}\n' "$ids" "$edges" > "$f"
}

plan() { bash "$SUT" "$@" 2>&1; }

graph "$W/s2.json" '#10' '#11' -- '#10' '#11' S2

graph "$W/h1.json" '#1' '#2' -- '#1' '#2' H1
out="$(plan --graph "$W/h1.json")"; rc=$?
same "default: exit 0" "$rc" 0
has "default: an ORDER line" "$out" 'ORDER 1 2'
has "default: a HOLD line" "$out" 'HOLD 2 for 1 (H1 D4)'
lacks "default: no flag notice" "$out" 'no plan'

out="$(plan --graph "$W/s2.json")"; rc=$?
same "S2 pair: exit 0" "$rc" 0
has "S2 pair: the header line" "$out" 'chain-plan: chain_merge_plan on'
has "S2 pair: ORDER lower number first" "$out" 'ORDER 10 11'
has "S2 pair: later merges forward after the first" "$out" 'MERGE-FORWARD 11 after 10 (S2 D4)'
lacks "S2 pair: the first is not told to merge forward" "$out" 'MERGE-FORWARD 10'

out="$(plan --graph "$W/s2.json" --ready 11)"
has "ready node first: ORDER" "$out" 'ORDER 11 10'
has "ready node first: the other merges forward" "$out" 'MERGE-FORWARD 10 after 11'

graph "$W/dep.json" '#10' '#12' '#13' -- '#10' '#12' S2 '#12' '#13' H2
out="$(plan --graph "$W/dep.json" --ready 10,12)"
has "both ready: more dependants first" "$out" 'ORDER 12 10 13'
has "both ready: 10 merges forward after 12" "$out" 'MERGE-FORWARD 10 after 12'
has "H2 successor held for its predecessor" "$out" 'HOLD 13 for 12 (H2 D4)'

graph "$W/h2.json" '#20' '#21' -- '#20' '#21' H2
out="$(plan --graph "$W/h2.json" --ready 21)"
has "H2: predecessor first despite the successor being ready" "$out" 'ORDER 20 21'
has "H2: HOLD line" "$out" 'HOLD 21 for 20'
lacks "H2: no MERGE-FORWARD (the later node owns the conflict, not this reason)" "$out" 'MERGE-FORWARD'

graph "$W/s2hard.json" '#10' '#11' '#12' -- '#10' '#12' H1 '#12' '#11' H1 '#10' '#11' S2
out="$(plan --graph "$W/s2hard.json" --ready 11)"; rc=$?
same "S2 across a hard path: exit 0, not a false cycle" "$rc" 0
has "S2 across a hard path: the hard order wins over readiness" "$out" 'ORDER 10 12 11'
has "S2 across a hard path: the later node merges forward after the first" "$out" 'MERGE-FORWARD 11 after 10'

graph "$W/s2tri.json" '#10' '#11' '#12' -- '#10' '#11' H1 '#11' '#12' S2 '#12' '#10' S2
out="$(plan --graph "$W/s2tri.json" --ready 11,12)"; rc=$?
same "S2 triangle over a hard edge: exit 0, not a false cycle" "$rc" 0
has "S2 triangle over a hard edge: one consistent order" "$out" 'ORDER 12 10 11'

graph "$W/s1.json" '#30' '#31' '#32' -- '#30' '#31' S1 '#31' '#32' independent
out="$(plan --graph "$W/s1.json")"
lacks "S1/independent: no MERGE-FORWARD" "$out" 'MERGE-FORWARD'
lacks "S1/independent: no HOLD" "$out" 'HOLD'
has "S1/independent: every node is in ORDER" "$out" 'ORDER 30 31 32'

graph "$W/two.json" '#40' '#41' '#42' -- '#40' '#42' S2 '#41' '#42' S2
out="$(plan --graph "$W/two.json")"
has "two S2 predecessors: ORDER" "$out" 'ORDER 40 41 42'
same "two S2 predecessors: exactly one MERGE-FORWARD line for 42" "$(printf '%s\n' "$out" | grep -c '^MERGE-FORWARD 42 ')" 1
has "two S2 predecessors: after the last" "$out" 'MERGE-FORWARD 42 after 41'

graph "$W/key.json" '#50' 'ACME-9' -- '#50' 'ACME-9' H1
out="$(plan --graph "$W/key.json")"
has "PR-less node: held by key" "$out" 'HOLD ACME-9 for 50 (H1 D4)'

graph "$W/cyc.json" '#60' '#61' -- '#60' '#61' H1 '#61' '#60' H1
out="$(plan --graph "$W/cyc.json")"; rc=$?
same "cycle: exit 1" "$rc" 1
has "cycle: names the nodes" "$out" 'cycle'
lacks "cycle: no ORDER line" "$out" 'ORDER'

out="$(plan --graph "$W/missing.json")"; rc=$?
same "missing graph file: exit 2" "$rc" 2
printf 'not json\n' > "$W/bad.json"
out="$(plan --graph "$W/bad.json")"; rc=$?
same "unparseable graph: exit 2" "$rc" 2
out="$(plan)"; rc=$?
same "no --graph: exit 2" "$rc" 2
out="$(plan --graph "$W/s2.json" --ready 'x;y')"; rc=$?
same "malformed --ready: exit 2" "$rc" 2
out="$(plan --graph "$W/s2.json" --bogus)"; rc=$?
same "unknown flag: exit 2" "$rc" 2

a="$(plan --graph "$W/dep.json" --ready 10,12)"; b="$(plan --graph "$W/dep.json" --ready 10,12)"
same "deterministic" "$a" "$b"

nl=$'\n'
same "parity: S2 pair, byte for byte" "$(plan --graph "$W/s2.json")" "chain-plan: chain_merge_plan on${nl}ORDER 10 11${nl}MERGE-FORWARD 11 after 10 (S2 D4)"
same "parity: ready, H2 and S2, byte for byte" "$(plan --graph "$W/dep.json" --ready 10,12)" \
    "chain-plan: chain_merge_plan on${nl}ORDER 12 10 13${nl}HOLD 13 for 12 (H2 D4)${nl}MERGE-FORWARD 10 after 12 (S2 D4)"
same "parity: PR-less node, byte for byte" "$(plan --graph "$W/key.json")" "chain-plan: chain_merge_plan on${nl}ORDER 50 ACME-9${nl}HOLD ACME-9 for 50 (H1 D4)"

CORE="${CHAIN_PLAN_CORE_SUT:-$HERE/chain-plan-core.sh}"
e1="$(plan --evidence --graph "$W/dep.json" --ready 10,12)"; rc1=$?
same "--evidence: exit 0" "$rc1" 0
same "--evidence: only the MERGE-FORWARD lines" "$e1" 'MERGE-FORWARD 10 after 12 (S2 D4)'
same "--evidence: the core prints the same lines" "$(bash "$CORE" --evidence --graph "$W/dep.json" --ready 10,12 2>&1)" "$e1"
out="$(plan --evidence --graph "$W/h2.json")"; rc=$?
same "--evidence: no S2 pair, no line, exit 0" "$rc:$out" "0:"
out="$(plan --evidence --graph "$W/cyc.json")"; rc=$?
same "--evidence: a hard cycle is exit 1" "$rc" 1

mkdir -p "$W/bin" "$W/gc"
cat > "$W/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1 $2" = "pr view" ] || exit 2
cat "$GC_FIX/head-$3.json" 2>/dev/null || exit 1  # read-sink-ok: stub reads its own fixture dir only
STUB
cat > "$W/bin/jira" <<'STUB'
#!/usr/bin/env bash
f="$GC_FIX/$1-$2.txt"
[ -f "$f" ] || exit 1
cat "$f"  # read-sink-ok: stub reads its own fixture dir only
[ -f "$GC_FIX/rc-$1-$2" ] && exit "$(cat "$GC_FIX/rc-$1-$2")"  # read-sink-ok: stub reads its own fixture dir only
exit 0
STUB
cat > "$W/bin/push" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GC_FIX/push-calls"
cat "$GC_FIX/push-out" 2>/dev/null  # read-sink-ok: stub reads its own fixture dir only
exit "$(cat "$GC_FIX/push-rc")"
STUB
chmod +x "$W/bin/gh" "$W/bin/jira" "$W/bin/push"
H11=1111111111111111111111111111111111111111 H12=2222222222222222222222222222222222222222
gcgraph() {
    printf '{"generated_at":"%s","jira_links":"%s","nodes":[{"id":"#11","pr":11,"key":"ACME-2","head":"%s"},{"id":"#12","pr":12,"key":"ACME-3","head":"%s"},{"id":"#13","pr":13,"key":"ACME-4","head":"x"}],"edges":[{"from":"#12","to":"#11","kind":"S1","det":"D4"},{"from":"#11","to":"#13","kind":"independent","det":""}]}\n' \
        "$1" "$2" "$H11" "$H12" > "$W/gc/graph.json"
}
gcreset() {
    gcgraph "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ok
    printf '{"headRefOid":"%s","state":"OPEN"}\n' "$H11" > "$W/gc/head-11.json"
    printf '{"headRefOid":"%s","state":"OPEN"}\n' "$H12" > "$W/gc/head-12.json"
    printf '1\tBlocks\tinward=ACME-5\toutward=ACME-2\tACME-5 blocks ACME-2\n2\tBlocks\tinward=ACME-2\toutward=ACME-9\tACME-2 blocks ACME-9\n' > "$W/gc/links-ACME-2.txt"
    printf 'ACME-5\tTask\tDone\tthe blocker\n' > "$W/gc/get-ACME-5.txt"
    printf 'ACME-9\tTask\tTo Do\tthe blocked\n' > "$W/gc/get-ACME-9.txt"
    printf 'HEADS 11=%s 12=%s\nCHECKED 12 clean\nPEERS checked=1 skipped=0 conflicting=0\n' "$H11" "$H12" > "$W/gc/push-out"
    echo 0 > "$W/gc/push-rc"; : > "$W/gc/push-calls"; rm -f "$W/gc/rc-get-ACME-5"
}
TTREAD=ghp_READTOKEN0123456789
mkdir -p "$W/ttroot" "$W/emptyroot" "$W/tt" "$W/himmelcfg"
printf 'himmel_github_token_vm2=%s\n' "$TTREAD" > "$W/ttroot/.env"
: > "$W/emptyroot/.env"
ln -s "$HERE/fixtures/gh-two-token-stub.sh" "$W/tt/gh"
export GH_READ_ENV_ROOT="$W/emptyroot" HIMMEL_SECRETS_KEYRING=off HIMMEL_CONFIG_DIR="$W/himmelcfg"
unset GH_TOKEN GITHUB_TOKEN himmel_github_token_vm2 CREDENTIALS_DIRECTORY
gc() { PATH="$W/bin:$PATH" GC_FIX="$W/gc" CHAIN_PLAN_JIRA_CMD="$W/bin/jira" CHAIN_PLAN_PUSH_CHECK="$W/bin/push" bash "$SUT" --go-check "$@" 2>&1; }
gcreset
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
gsha="$(sha256sum "$W/gc/graph.json" | cut -d' ' -f1)"
same "--go-check all good: exit 0" "$rc" 0
has "--go-check all good: the OK line names the head and the graph identity" "$out" "GO-CHECK OK 11 head=$H11 graph=sha256:$gsha at="
same "--go-check all good: the push check ran for the S1 peer only" "$(cat "$W/gc/push-calls")" '--pr 11 --peer 12'
gcgraph "$(date -u +%Y-%m-%dT%H:%M:%SZ)" unreadable
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check jira_links unreadable: exit 1" "$rc" 1
has "--go-check jira_links unreadable: REFUSE" "$out" 'REFUSE'
printf '{"generated_at":"%s","nodes":[{"id":"#11","pr":11,"key":"ACME-2","head":"%s"}],"edges":[]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$H11" > "$W/gc/graph.json"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check jira_links missing (unknown): REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; printf '{"headRefOid":"%s","state":"CLOSED"}\n' "$H11" > "$W/gc/head-11.json"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a PR that is no longer open: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; printf '{"headRefOid":"%s","state":"MERGED"}\n' "$H12" > "$W/gc/head-12.json"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check an S1 peer that has merged (its push check is stale): REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; rm -f "$W/gc/head-12.json"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check an S1 peer whose state is unreadable: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; printf '{"headRefOid":"%s","state":"OPEN"}\n' "$H12" > "$W/gc/head-11.json"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check stale head: exit 1" "$rc" 1
has "--go-check stale head: REFUSE names the live head" "$out" "$H12"
gcreset; gcgraph "$(date -u -d '-31 min' +%Y-%m-%dT%H:%M:%SZ)" ok
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a 31-minute-old graph: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; gcgraph '' ok
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a graph with no generated_at: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; gcgraph "$(date -u -d '+10 min' +%Y-%m-%dT%H:%M:%SZ)" ok
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a graph generated 10 minutes in the future: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset
printf '{"generated_at":"%s","jira_links":"ok","nodes":[{"id":"#11","pr":11,"key":"ACME-2","head":"%s"}],"edges":"S1 #12 #11"}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$H11" > "$W/gc/graph.json"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a graph whose edges are not an array (an S1 peer may hide): REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset
printf '{"generated_at":"%s","jira_links":"ok","nodes":[{"id":"#11","pr":11,"key":"ACME-2","head":"%s"}],"edges":[{"from":"#12","to":"#11","kind":"s1","det":"D4"}]}\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$H11" > "$W/gc/graph.json"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check an edge with an unknown kind (an S1 peer may hide): REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; printf 'ACME-5\tTask\tIn Progress\tthe blocker\n' > "$W/gc/get-ACME-5.txt"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check an unmerged hard predecessor: exit 1" "$rc" 1
has "--go-check an unmerged hard predecessor: REFUSE names it" "$out" 'ACME-5'
gcreset; rm -f "$W/gc/links-ACME-2.txt"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check live Jira links unreadable: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; rm -f "$W/gc/get-ACME-5.txt"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a predecessor whose status is unreadable: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; echo 1 > "$W/gc/rc-get-ACME-5"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a status read that prints Done and then fails: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; printf '1\tBlocks\tinward=ACME-5\toutward=ACME-2\tACME-5 now blocks ACME-2\n' > "$W/gc/links-ACME-2.txt"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a Blocks row in an unknown format: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; echo 3 > "$W/gc/push-rc"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check the push check exits 3 (unknown): REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; echo 1 > "$W/gc/push-rc"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check the push check finds a conflict: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset; : > "$W/gc/push-out"
out="$(gc 11 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a push check that exits 0 with no HEADS line: REFUSE" "$rc:${out%% *}" '1:REFUSE'
gcreset
NH="$W/nohash"; mkdir -p "$NH"
for _t in jq date awk grep sed env bash dirname basename cat tr mktemp sh head cut sort rm git; do
    _p="$(command -v "$_t")" && ln -s "$_p" "$NH/$_t"
done
out="$(PATH="$NH:$W/bin" GC_FIX="$W/gc" CHAIN_PLAN_JIRA_CMD="$W/bin/jira" CHAIN_PLAN_PUSH_CHECK="$W/bin/push" "$(command -v bash)" "$SUT" --go-check 11 --graph "$W/gc/graph.json" 2>&1)"; rc=$?
same "--go-check with no sha256sum or shasum on PATH: exit 1" "$rc" 1
has "--go-check with no sha256sum or shasum on PATH: REFUSE names the hash" "$out" 'REFUSE cannot hash the graph'
lacks "--go-check with no sha256sum or shasum on PATH: no GO-CHECK OK" "$out" 'GO-CHECK OK'
gcreset
out="$(gc 99 --graph "$W/gc/graph.json")"; rc=$?
same "--go-check a PR the graph does not list: REFUSE" "$rc:${out%% *}" '1:REFUSE'
out="$(gc 11)"; rc=$?
same "--go-check without --graph: usage (exit 2)" "$rc" 2

TTLOG="$W/tt.log"
ttn() { grep -c -E -- "$1" "$TTLOG"; }
gctt() {
    local root="$1"; shift
    : > "$TTLOG"
    out="$(env "$@" GH_READ_ENV_ROOT="$root" PATH="$W/tt:$W/bin:$PATH" GH_STUB_DELEGATE="$W/bin/gh" GH_STUB_READ_TOKEN="$TTREAD" GHLOG="$TTLOG" GC_FIX="$W/gc" CHAIN_PLAN_JIRA_CMD="$W/bin/jira" CHAIN_PLAN_PUSH_CHECK="$W/bin/push" bash "$SUT" --go-check 11 --graph "$W/gc/graph.json" 2>&1)"; rc=$?
}
gcreset
gctt "$W/ttroot" GH_STUB_MAINFAIL=rate
same "--go-check main spent: exit 0" "$rc" 0
has "--go-check main spent: the OK line, no REFUSE for an unread head" "$out" "GO-CHECK OK 11 head=$H11"
same "--go-check main spent: the head read logs tok=read" "$(ttn '^tok=read argv=pr view 11 --json headRefOid,state$')" 1
same "--go-check main spent: the peer state read logs tok=read" "$(ttn '^tok=read argv=pr view 12 --json state$')" 1
same "--go-check main spent: no read logs tok=main" "$(ttn '^tok=main ')" 0
gctt "$W/emptyroot"
same "--go-check control, no read token: exit 0" "$rc" 0
same "--go-check control: both reads log tok=main" "$(ttn '^tok=main argv=pr view (11 --json headRefOid,state|12 --json state)$')" 2
same "--go-check control: no call logs tok=read" "$(ttn '^tok=read ')" 0

pcreset() {
    gcreset
    printf '{"headRefOid":"%s","state":"OPEN","title":"feat(x): [ACME-2] a ticket"}\n' "$H11" > "$W/gc/head-31.json"
}
pc() { PATH="$W/bin:$PATH" GC_FIX="$W/gc" CHAIN_PLAN_JIRA_CMD="$W/bin/jira" bash "$CORE" --pred-check "$@" 2>&1; }
pcreset
out="$(pc 31)"; rc=$?
same "--pred-check every predecessor done: exit 0" "$rc" 0
has "--pred-check every predecessor done: the OK line names head and key" "$out" "PRED-CHECK OK 31 head=$H11 keys=ACME-2 at="
pcreset; printf 'ACME-5\tTask\tIn Progress\tthe blocker\n' > "$W/gc/get-ACME-5.txt"
out="$(pc 31)"; rc=$?
same "--pred-check an open predecessor: exit 1" "$rc" 1
has "--pred-check an open predecessor: one REFUSE-PAIR line" "$out" 'REFUSE-PAIR ACME-2 ACME-5 open'
has "--pred-check an open predecessor: and a REFUSE line" "$out" 'REFUSE '
lacks "--pred-check an open predecessor: no OK line" "$out" 'PRED-CHECK OK'
pcreset; rm -f "$W/gc/get-ACME-5.txt"
out="$(pc 31)"; rc=$?
same "--pred-check an unreadable predecessor: exit 1" "$rc" 1
has "--pred-check an unreadable predecessor: its pair says unreadable" "$out" 'REFUSE-PAIR ACME-2 ACME-5 unreadable'
pcreset; printf '1\tBlocks\tinward=ACME-5\toutward=ACME-2\tACME-5 blocks ACME-2\n2\tBlocks\tinward=ACME-6\toutward=ACME-2\tACME-6 blocks ACME-2\n' > "$W/gc/links-ACME-2.txt"
printf 'ACME-5\tTask\tTo Do\tb\n' > "$W/gc/get-ACME-5.txt"; printf 'ACME-6\tTask\tIn Progress\tb\n' > "$W/gc/get-ACME-6.txt"
out="$(pc 31)"; rc=$?
same "--pred-check two open predecessors: exit 1" "$rc" 1
same "--pred-check two open predecessors: two REFUSE-PAIR lines" "$(printf '%s\n' "$out" | grep -c '^REFUSE-PAIR ')" 2
has "--pred-check two open predecessors: the first named" "$out" 'REFUSE-PAIR ACME-2 ACME-5 open'
has "--pred-check two open predecessors: the second named" "$out" 'REFUSE-PAIR ACME-2 ACME-6 open'
pcreset; printf '1\tRelates\tinward=ACME-2\toutward=ACME-8\tACME-2 relates to ACME-8\n2\tBlocks\tinward=ACME-5\toutward=ACME-2\tACME-2 is blocked by ACME-5\n3\tBlocks\tinward=ACME-2\toutward=ACME-9\tACME-2 blocks ACME-9\n' > "$W/gc/links-ACME-2.txt"
printf 'ACME-5\tTask\tIn Progress\tthe blocker\n' > "$W/gc/get-ACME-5.txt"
out="$(pc 31)"; rc=$?
same "--pred-check the real link wording (X is blocked by Y), Y open: exit 1" "$rc" 1
has "--pred-check the real link wording, Y open: the pair" "$out" 'REFUSE-PAIR ACME-2 ACME-5 open'
lacks "--pred-check the real link wording: a successor row (X blocks Z) is no predecessor" "$out" 'ACME-9'
printf 'ACME-5\tTask\tDone\tthe blocker\n' > "$W/gc/get-ACME-5.txt"
out="$(pc 31)"; rc=$?
same "--pred-check the real link wording, Y done: exit 0" "$rc" 0
pcreset; rm -f "$W/gc/links-ACME-2.txt"
out="$(pc 31)"; rc=$?
same "--pred-check unreadable links: exit 1" "$rc" 1
has "--pred-check unreadable links: the pair has no blocker" "$out" 'REFUSE-PAIR ACME-2 - unreadable'
pcreset; printf '1\tBlocks\tinward=ACME-5\toutward=ACME-2\tACME-5 now blocks ACME-2\n' > "$W/gc/links-ACME-2.txt"
out="$(pc 31)"; rc=$?
same "--pred-check a Blocks row in an unknown format: exit 1" "$rc" 1
has "--pred-check a Blocks row in an unknown format: unreadable links" "$out" 'REFUSE-PAIR ACME-2 - unreadable'
pcreset; printf '{"headRefOid":"%s","state":"OPEN","title":"chore(deps): bump a thing"}\n' "$H11" > "$W/gc/head-31.json"
out="$(pc 31)"; rc=$?
same "--pred-check a title with no key: exit 0" "$rc" 0
has "--pred-check a title with no key: keys=-" "$out" "PRED-CHECK OK 31 head=$H11 keys=- at="
pcreset; printf '{"headRefOid":"%s","state":"OPEN"}\n' "$H11" > "$W/gc/head-31.json"
out="$(pc 31)"; rc=$?
same "--pred-check a PR read with no title: REFUSE" "$rc:${out%% *}" '1:REFUSE'
pcreset; printf '{"headRefOid":"%s","state":"OPEN","title":5}\n' "$H11" > "$W/gc/head-31.json"
out="$(pc 31)"; rc=$?
same "--pred-check a title that is not a string: REFUSE" "$rc:${out%% *}" '1:REFUSE'
pcreset; printf '{"headRefOid":"%s","state":"MERGED","title":"feat(x): [ACME-2] a ticket"}\n' "$H11" > "$W/gc/head-31.json"
out="$(pc 31)"; rc=$?
same "--pred-check a PR that is not open: REFUSE" "$rc:${out%% *}" '1:REFUSE'
pcreset; rm -f "$W/gc/head-31.json"
out="$(pc 31)"; rc=$?
same "--pred-check a PR that cannot be read: REFUSE" "$rc:${out%% *}" '1:REFUSE'
pcreset; printf '{"headRefOid":"%s","state":"OPEN","title":"feat(x): [ACME-2] [ACME-3] two tickets"}\n' "$H11" > "$W/gc/head-31.json"
printf '1\tBlocks\tinward=ACME-7\toutward=ACME-3\tACME-7 blocks ACME-3\n' > "$W/gc/links-ACME-3.txt"
printf 'ACME-7\tTask\tTo Do\tb\n' > "$W/gc/get-ACME-7.txt"
out="$(pc 31)"; rc=$?
same "--pred-check two keys, second blocked: exit 1" "$rc" 1
has "--pred-check two keys, second blocked: the second key's pair" "$out" 'REFUSE-PAIR ACME-3 ACME-7 open'
lacks "--pred-check two keys, second blocked: the first key has no pair" "$out" 'REFUSE-PAIR ACME-2 '
printf '1\tBlocks\tinward=ACME-2\toutward=ACME-3\tACME-2 blocks ACME-3\n' > "$W/gc/links-ACME-3.txt"
printf 'ACME-2\tTask\tIn Progress\tb\n' > "$W/gc/get-ACME-2.txt"
out="$(pc 31)"; rc=$?
same "--pred-check two keys, one waits on the other: exit 0" "$rc" 0
has "--pred-check two keys, one waits on the other: both keys listed" "$out" "keys=ACME-2,ACME-3 at="
out="$(PATH="$W/bin:$PATH" bash "$CORE" --pred-check 2>&1)"; rc=$?
same "--pred-check without a PR: usage (exit 2)" "$rc" 2
out="$(PATH="$W/bin:$PATH" bash "$CORE" --pred-check 31 --graph "$W/s2.json" 2>&1)"; rc=$?
same "--pred-check with --graph: usage (exit 2)" "$rc" 2
out="$(PATH="$W/bin:$PATH" bash "$CORE" --pred-check abc 2>&1)"; rc=$?
same "--pred-check a non-numeric PR: usage (exit 2)" "$rc" 2

ND="$W/nd"; mkdir -p "$ND/mir/HIMMEL" "$ND/git" "$ND/notcore" "$ND/home" "$ND/ho" "$W/ndscratch"
git -C "$ND/git" init -q -b main
git -C "$ND/git" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false -c core.hooksPath=/dev/null commit -q --allow-empty -m init
printf 'v1.0.1\tfalse\t\n' > "$ND/mir/HIMMEL.versions.tsv"
ndissue() {
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "To Do"\nstatusCategory: "To Do"\npriority: "High"\nlabels: []\nfixVersions: ["v1.0.1"]\nparent: null\nlinks:\n  blocks: []\n  blocked_by: [%s]\n  relates: []\n---\n\n# %s: t\n\n## Description\n\nEdit scripts/lib/nd-%s.sh.\n' "$1" "$2" "$1" "$1" > "$ND/mir/HIMMEL/$1.md"
}
ndissue "$KP"-9701 '"'"$KP"'-9702"'
ndissue "$KP"-9702 ''
cat > "$ND/notcore/index.js" <<'NCEOF'
const a = process.argv.slice(2);
if (a[0] === 'release' && a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);
else { console.error('stub jira: unknown command ' + a.join(' ')); process.exit(2); }
NCEOF
printf '#!/usr/bin/env bash\nexit 0\n' > "$ND/gh"
# shellcheck disable=SC2016  # the $ names are literal text of the fake classifier
printf '#!/usr/bin/env bash\nfor k in "$@"; do printf "%%s\\tLOCAL-NATIVE\\tstub\\n" "$k"; done\n' > "$ND/classify"
# shellcheck disable=SC2016  # the $ names are literal text of the fake Jira CLI, expanded when it runs
printf '#!/usr/bin/env bash\n[ "$1" = get ] || exit 2\nprintf "%%s\\tTask\\t%%s\\tt\\n" "$2" "$LIVE_STATUS"\n' > "$ND/jira"
chmod +x "$ND/gh" "$ND/classify" "$ND/jira"
nd_blocks() {
    local o
    o="$(HOME="$ND/home" HANDOVER_DIR="$ND/ho" USER_SLUG=tester NEXT_DISPATCH_MIRROR="$ND/mir/HIMMEL" NEXT_DISPATCH_GH_CMD="$ND/gh" \
        NEXT_DISPATCH_CLASSIFY_CMD="$ND/classify" NEXT_DISPATCH_JIRA_CMD="$ND/jira" NEXT_DISPATCH_JIRA_CLI="$ND/notcore/index.js" \
        NEXT_DISPATCH_GIT_DIR="$ND/git" NEXT_DISPATCH_MAIN_REF=main NEXT_DISPATCH_BODY_CACHE=off TICKET_STATUS_STATE_DIR="$ND/ts" \
        HIMMEL_ADMISSIONS_LEDGER="$ND/ledger.jsonl" LIVE_STATUS="$1" bash "$HERE/next-dispatchable.sh" --no-classify --why 2>&1)" || { echo "unknown:rc=$?:${o:0:200}"; return; }
    case "$o" in *"# drop ${KP}-9701 blocker ${KP}-9702"*) echo open ;; *"${KP}-9701"*) echo 'done' ;; *) echo "unknown:${o:0:200}" ;; esac
}
for name in "Done" "done" "Closed" "Won't Do" "Won’t Do" "wont do" "Wont Fix" "Resolved" "In Public" "Duplicate" "In Review"; do
    pcreset; printf 'ACME-5\tTask\t%s\tthe blocker\n' "$name" > "$W/gc/get-ACME-5.txt"
    out="$(pc 31)"; rc=$?
    case "$rc" in 0) mine='done' ;; 1) mine=open ;; *) mine="rc$rc" ;; esac
    same "names table: '$name' reads the same in pred_refusal and in the dispatcher's blocker_state" "$mine:$(nd_blocks "$name")" "$mine:$mine"
done
pcreset; printf 'ACME-5\tTask\tDone\tthe blocker\n' > "$W/gc/get-ACME-5.txt"
if [ -n "$(command -v timeout || command -v gtimeout)" ]; then
    cat > "$W/bin/jira-slow" <<'STUB'
#!/usr/bin/env bash
[ "$1" = get ] && sleep 6
f="$GC_FIX/$1-$2.txt"
[ -f "$f" ] || exit 1
cat "$f"  # read-sink-ok: stub reads its own fixture dir only
STUB
    chmod +x "$W/bin/jira-slow"
    out="$(PATH="$W/bin:$PATH" GC_FIX="$W/gc" CHAIN_PLAN_JIRA_CMD="$W/bin/jira-slow" CHAIN_PLAN_JIRA_TIMEOUT=1 bash "$CORE" --pred-check 31 2>&1)"; rc=$?
    same "--pred-check a jira read that outlasts the timeout: exit 1" "$rc" 1
    has "--pred-check a jira read that outlasts the timeout: unreadable, not open" "$out" 'REFUSE-PAIR ACME-2 ACME-5 unreadable'
else
    printf 'ok - SKIP the timeout row (no GNU timeout on PATH)\n'
fi

D3="$W/d3"; mkdir -p "$D3/mir" "$D3/state"
dup="$KP-9801" dep="$KP-9802"
d3issue() {
    printf -- '---\nkey: "%s"\ntype: "Task"\nstatus: "%s"\nstatusCategory: "%s"\nlabels: []\nfixVersions: ["v1"]\nparent: null\nresolved: null\nlinks:\n  blocks: []\n  blocked_by: [%s]\n  link_seen: {}\n  relates: []\n---\n\n# %s: t\n' "$1" "$2" "$3" "$4" "$1" > "$D3/mir/$1.md"
}
d3issue "$dup" Duplicate Done ''
d3issue "$dep" "To Do" "To Do" "\"$dup\""
printf '{"schema":"himmel.chain-registry/1","chains":[{"id":"c1","goal":"a goal of three words","members":["%s","%s"]}]}\n' "$dep" "$dup" > "$D3/registry.json"
pcreset; printf '%s\tTask\tDuplicate\tthe blocker\n' "$dup" > "$W/gc/get-$dup.txt"
printf '{"headRefOid":"%s","state":"OPEN","title":"feat(x): [%s] a ticket"}\n' "$H11" "$dep" > "$W/gc/head-31.json"
printf '1\tBlocks\tinward=%s\toutward=%s\t%s blocks %s\n' "$dup" "$dep" "$dup" "$dep" > "$W/gc/links-$dep.txt"
out="$(pc 31)"; rc=$?
same "D3: a predecessor named Duplicate is refused by --pred-check" "$rc" 1
has "D3: and named open" "$out" "REFUSE-PAIR $dep $dup open"
d3out="$(node "$HERE/chain-state.mjs" --json --registry "$D3/registry.json" --mirror "$D3/mir" --state "$D3/state" --version v1 --now 2026-12-01T00:00:00Z 2>/dev/null)"
same "D3: chain-state.mjs calls the same ticket done (the pinned difference)" "$(printf '%s' "$d3out" | jq -r --arg k "$dup" '.tickets[$k].state' 2>/dev/null)" "done"

if [ "$fails" -eq 0 ]; then printf 'PASS: chain-plan\n'; else printf 'FAIL: chain-plan (%d)\n' "$fails"; exit 1; fi
