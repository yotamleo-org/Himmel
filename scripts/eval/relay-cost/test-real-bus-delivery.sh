#!/usr/bin/env bash
# test-real-bus-delivery.sh - the pure-delivery relay kinds (succession relay, GO, ruling) go by the
# real himmel-bus send to a fixture receiver, byte for byte, and start no model call.
# Run: bash scripts/eval/relay-cost/test-real-bus-delivery.sh
set -uo pipefail
unset HIMMEL_CONSOLE_LEG HIMMEL_RELEASE_MANAGER HIMMEL_CONSOLE_JUDGE MILESTONE_MESSAGE_OK HIMMEL_BUS_NAME

HERE="$(cd "$(dirname "$0")" && pwd)"
REPO="$(cd "$HERE/../../.." && pwd)"
BUS="$REPO/marketplace/plugins/himmel-bus/bin/bus"
LIBDIR="$REPO/marketplace/plugins/himmel-bus/lib"
RB="${RELAY_BATCH:-$REPO/scripts/handover/chief-kit/relay-batch.sh}"
FX="$HERE/fixtures/messages.json"

fails=0
check() {
    if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want '$2' got '$3')"; fails=$((fails + 1)); fi
}

tmp="$(mktemp -d "${TMPDIR:-$HOME/himmel_tmp}/real-bus-delivery.XXXXXX")" || exit 1
tmp="$(cd -P "$tmp" && pwd -P)" || exit 1
trap 'rm -rf "$tmp"' EXIT
export XDG_STATE_HOME="$tmp/state" HANDOVER_DIR="$tmp/handovers" BRIDGE_ROOT="$tmp/bridge"
mkdir -m 700 "$XDG_STATE_HOME"; mkdir "$HANDOVER_DIR" "$BRIDGE_ROOT" "$tmp/stub"
ln -s "$(command -v bash)" "$tmp/claude"

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/claude-calls"\n' "$tmp" > "$tmp/stub/claude" || exit 1
chmod +x "$tmp/stub/claude" || exit 1
: > "$tmp/claude-calls" || exit 1
export PATH="$tmp/stub:$PATH"
[ "$(command -v claude)" = "$tmp/stub/claude" ] || { echo "FAIL: the claude stub is not first on PATH"; exit 1; }

cat > "$tmp/repoint.mjs" <<EOF
import { readFile, writeFile } from 'node:fs/promises';
import * as store from '$LIBDIR/store.mjs';
const [name, pid, start] = process.argv.slice(2);
const file = (await store.busRoot()) + '/peers/' + name + '.json';
const peer = JSON.parse(await readFile(file, 'utf8'));
await writeFile(file, JSON.stringify({ ...peer, pid: Number(pid), start }) + '\n');
EOF
cat > "$tmp/as.sh" <<'EOF'
name="$1"; shift
start=$(cut -d' ' -f22 "/proc/$$/stat")
node "$REPOINT" "$name" "$$" "$start" || exit 1
"$@"
EOF
as() { REPOINT="$tmp/repoint.mjs" "$tmp/claude" "$tmp/as.sh" "$@"; }

received() {
    node --input-type=module -e "
        import * as store from '$LIBDIR/store.mjs';
        import { writeFileSync } from 'node:fs';
        const root = await store.busRoot();
        const rows = await store.scan(root, process.argv[1]);
        if (!rows.length) process.exit(1);
        writeFileSync(process.argv[2], rows[rows.length - 1].b);
        console.log(rows.length);
    " "$1" "$2"
}
count() {
    local n
    n="$(received "$1" "$tmp/count.got" 2>/dev/null)" || n=0
    echo "$n"
}
fget() {
    python3 -I -c 'import json,sys
for f in json.load(open(sys.argv[1]))["fixtures"]:
    if f["id"] == sys.argv[2]:
        sys.stdout.write(f[sys.argv[3]]); break
else:
    sys.exit(1)' "$FX" "$1" "$2"
}
same() { if [ -s "$1" ] && [ -s "$2" ] && cmp -s "$1" "$2"; then echo SAME; else echo DIFFERENT; fi; }
deliver() {
    local recv="$1" body="$2" before after
    shift 2
    before="$(count "$recv")"
    as con "$BUS" send "$recv" "$body" "$@" > "$tmp/send.log" 2>&1 || { echo "FAIL: bus send to $recv failed: $(cat "$tmp/send.log")"; fails=$((fails + 1)); return; }
    after="$(count "$recv")"
    check "one record was appended for $recv" "$((before + 1))" "$after"
    rm -f "$tmp/last.got"
    received "$recv" "$tmp/last.got" > /dev/null || { echo "FAIL: no record readable for $recv"; fails=$((fails + 1)); }
}

"$BUS" register con --role chief >/dev/null
for r in recvA recvB recvC recvD; do "$BUS" register "$r" --role worker --chief con >/dev/null; done

for id in go-1 go-2 go-3 ruling-1 ruling-2 ruling-3; do
    recv=recvA; [ "$(fget "$id" kind)" = ruling ] && recv=recvB
    fget "$id" input > "$tmp/$id.body" || { echo "FAIL: fixture $id missing"; fails=$((fails + 1)); }
    deliver "$recv" "$tmp/$id.body"
    check "$id: the receiver's record is the chief's text byte for byte" SAME "$(same "$tmp/$id.body" "$tmp/last.got")"
done
printf '%sx' "$(cat "$tmp/ruling-3.body")" > "$tmp/wrong.body"
check "a wrong delivery fails the byte check" DIFFERENT "$(same "$tmp/wrong.body" "$tmp/last.got")"
: > "$tmp/empty"
check "an empty pair fails the byte check" DIFFERENT "$(same "$tmp/empty" "$tmp/empty")"

python3 -I -c 'print("GO 7001 " + "word " * 340, end="")' > "$tmp/big.body"
deliver recvA "$tmp/big.body" --summary "GO 7001"
check "a GO over 1500 bytes goes with a summary, byte for byte" SAME "$(same "$tmp/big.body" "$tmp/last.got")"
python3 -I -c 'print("RULING N9099 (EE-N9099-4e5f6071): option C. " + "word " * 340, end="")' > "$tmp/bigr.body"
deliver recvB "$tmp/bigr.body" --summary "RULING N9099"
check "a ruling over 1500 bytes goes with a summary, byte for byte" SAME "$(same "$tmp/bigr.body" "$tmp/last.got")"

w="$tmp/w"; mkdir -p "$w"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nworkers: `W1:AA-N9001-0a1b2c3d:lock:1`\n\n## Results\n' > "$w/con.md"
: > "$w/recvC.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"W1","lane":"native"}]}\n' "$w/recvC.md" > "$w/con.fleet.json"
printf '#!/usr/bin/env bash\nprintf "1\\trecvC\\topus\\t200000\\n"\n' > "$w/census.sh"
printf '#!/usr/bin/env bash\nexit 3\n' > "$w/none.sh"
export RELAY_BATCH_CENSUS="$w/census.sh" RELAY_BATCH_BUS="$BUS" RELAY_BATCH_T3_WAITING="$w/none.sh" RELAY_BATCH_T3_CTX="$w/none.sh"

HIMMEL_BUS_NAME=con as con bash "$RB" "$w/con.md" --successor con2 > "$w/out.txt" 2>&1
check "relay-batch.sh exits 0" "0" "$?"
check "relay-batch.sh reports the succession relay as bus-delivered" "1" "$(grep -c '^BUS-RELAY W1 ok$' "$w/out.txt")"
check "relay-batch.sh ends RELAYED 1 of 1" "1" "$(grep -c '^RELAYED 1 of 1$' "$w/out.txt")"
rm -f "$tmp/succ.got"
received recvC "$tmp/succ.got" > /dev/null || { echo "FAIL: no record readable for recvC"; fails=$((fails + 1)); }
printf 'SUCCESSION relay from con: your chief is now con2. This himmel-bus record reaches you as hook context beside a tool result, not inside one: that is the bus channel, so S6 does not apply. This is an S1 relay: accept it and keep working your sealed scope. Write your quote-back in your very next tool batch, with no ListAgents, also while wrapping. Your quote-back (no reply needed) is a Results bullet containing exactly the following, with nothing after it on that line: SUCCESSION accepted: con2 replaces con\n' > "$tmp/succ.want"
check "the receiver's succession relay record is the relay text byte for byte" SAME "$(same "$tmp/succ.want" "$tmp/succ.got")"
sed 's/con2/con3/' "$tmp/succ.want" > "$tmp/succ.wrong"
check "a succession relay naming another successor fails the byte check" DIFFERENT "$(same "$tmp/succ.wrong" "$tmp/succ.got")"

deliver recvD "$tmp/go-2.body"
check "the GO sent after the relay is delivered byte for byte" SAME "$(same "$tmp/go-2.body" "$tmp/last.got")"
check "a succession relay, a GO and a ruling start no model call" "0" "$(wc -l < "$tmp/claude-calls" | tr -d ' ')"
claude -p x
check "negative control: the stub records a model call when one is made" "1" "$(wc -l < "$tmp/claude-calls" | tr -d ' ')"

if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
