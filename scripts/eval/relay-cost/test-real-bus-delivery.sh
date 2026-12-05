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
        writeFileSync(process.argv[2], rows.length ? rows[rows.length - 1].b : '');
    " "$1" "$2"
}
fget() {
    python3 -I -c 'import json,sys
for f in json.load(open(sys.argv[1]))["fixtures"]:
    if f["id"] == sys.argv[2]: sys.stdout.write(f[sys.argv[3]])' "$FX" "$1" "$2"
}
same() { if cmp -s "$1" "$2"; then echo SAME; else echo DIFFERENT; fi; }

"$BUS" register con --role chief >/dev/null
for r in recvA recvB recvC recvD; do "$BUS" register "$r" --role worker --chief con >/dev/null; done

for id in go-1 go-2 go-3 ruling-1 ruling-2 ruling-3; do
    recv=recvA; [ "$(fget "$id" kind)" = ruling ] && recv=recvB
    fget "$id" input > "$tmp/$id.body"
    as con "$BUS" send "$recv" "$tmp/$id.body" > "$tmp/send.log" 2>&1 || cat "$tmp/send.log"
    received "$recv" "$tmp/$id.got"
    check "$id: the receiver's record is the chief's text byte for byte" SAME "$(same "$tmp/$id.body" "$tmp/$id.got")"
done
printf '%sx' "$(cat "$tmp/ruling-3.body")" > "$tmp/wrong.body"
check "a wrong delivery fails the byte check" DIFFERENT "$(same "$tmp/wrong.body" "$tmp/ruling-3.got")"

python3 -I -c 'print("GO 7001 " + "word " * 340, end="")' > "$tmp/big.body"
as con "$BUS" send recvA "$tmp/big.body" --summary "GO 7001" > "$tmp/send.log" 2>&1 || cat "$tmp/send.log"
received recvA "$tmp/big.got"
check "a GO over 1500 bytes goes with a summary, byte for byte" SAME "$(same "$tmp/big.body" "$tmp/big.got")"

w="$tmp/w"; mkdir -p "$w"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nworkers: `W1:AA-N9001-0a1b2c3d:lock:1`\n\n## Results\n' > "$w/con.md"
: > "$w/recvC.md"
printf '{"schema":1,"workers":[{"doc":"%s","label":"W1","lane":"native"}]}\n' "$w/recvC.md" > "$w/con.fleet.json"
printf '#!/usr/bin/env bash\nprintf "1\\trecvC\\topus\\t200000\\n"\n' > "$w/census.sh"
printf '#!/usr/bin/env bash\nexit 3\n' > "$w/none.sh"
export RELAY_BATCH_CENSUS="$w/census.sh" RELAY_BATCH_BUS="$BUS" RELAY_BATCH_T3_WAITING="$w/none.sh" RELAY_BATCH_T3_CTX="$w/none.sh"

printf '#!/usr/bin/env bash\necho "$@" >> "%s/claude-calls"\n' "$tmp" > "$tmp/stub/claude"
chmod +x "$tmp/stub/claude"
: > "$tmp/claude-calls"

PATH="$tmp/stub:$PATH" HIMMEL_BUS_NAME=con as con bash "$RB" "$w/con.md" --successor con2 > "$w/out.txt" 2>&1
check "relay-batch.sh reports the succession relay as bus-delivered" "1" "$(grep -c '^BUS-RELAY W1 ok$' "$w/out.txt")"
check "relay-batch.sh ends RELAYED 1 of 1" "1" "$(grep -c '^RELAYED 1 of 1$' "$w/out.txt")"
received recvC "$tmp/succ.got"
printf 'SUCCESSION relay from con: your chief is now con2. This himmel-bus record reaches you as hook context beside a tool result, not inside one: that is the bus channel, so S6 does not apply. This is an S1 relay: accept it and keep working your sealed scope. Write your quote-back in your very next tool batch, with no ListAgents, also while wrapping. Your quote-back (no reply needed) is a Results bullet containing exactly the following, with nothing after it on that line: SUCCESSION accepted: con2 replaces con\n' > "$tmp/succ.want"
check "the receiver's succession relay record is the relay text byte for byte" SAME "$(same "$tmp/succ.want" "$tmp/succ.got")"
sed 's/con2/con3/' "$tmp/succ.want" > "$tmp/succ.wrong"
check "a succession relay naming another successor fails the byte check" DIFFERENT "$(same "$tmp/succ.wrong" "$tmp/succ.got")"

PATH="$tmp/stub:$PATH" as con "$BUS" send recvD "$tmp/go-2.body" > /dev/null 2>&1
check "a succession relay, a GO and a ruling start no model call" "0" "$(wc -l < "$tmp/claude-calls" | tr -d ' ')"
PATH="$tmp/stub:$PATH" claude -p x
check "negative control: the stub records a model call when one is made" "1" "$(wc -l < "$tmp/claude-calls" | tr -d ' ')"

if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
