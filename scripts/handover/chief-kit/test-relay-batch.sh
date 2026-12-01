#!/usr/bin/env bash
# test-relay-batch.sh — Exercises relay-batch.sh: one command that
# relays a chief succession to every worker, never minting or rotating a token.
# inbox-send.sh is stubbed (INBOX_SEND). bash 3.2-safe.
#
# RELAY_BATCH overrides the script under test (the RED control).
#
# Run: bash scripts/handover/chief-kit/test-relay-batch.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RB="${RELAY_BATCH:-$HERE/relay-batch.sh}"

fails=0
check() { # <name> <expected> <actual>
    if [ "$2" = "$3" ]; then echo "PASS: $1"; else echo "FAIL: $1 (want '$2' got '$3')"; fails=$((fails + 1)); fi
}

WORK="$(mktemp -d "${TMPDIR:-/tmp}/relay-batch-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'chmod -R u+rw "$WORK" 2>/dev/null; rm -rf "$WORK"' EXIT
export BRIDGE_ROOT="$WORK/bridge"
export HOME="$WORK/home" HANDOVER_DIR="$WORK/handover-root"
mkdir -p "$HOME" "$HANDOVER_DIR"
unset HIMMEL_CONSOLE_LEG HIMMEL_CONSOLE_RELAY STUB_RC STUB_WARN STUB_LOCKOUT
WT="$HERE/worker-token.sh"

DOC="$WORK/DEMO-nextleg-2026-10-08A-chief.md"
LEG1="$WORK/DEMO-1-N7-alpha.md"
LEG2="$WORK/DEMO-2-N8-beta.md"
: > "$LEG1"; : > "$LEG2"
cat > "$DOC" <<'EOF'
# chief

## Live state

workers: `N7:tok-seven:lock7:11` `N8:tok-eight:lock8:22`
`N9:tok-nine:lock9:33` extra prose
queue: none
last GO: none

## Results
EOF
printf '{"schema":1,"workers":[{"doc":"%s","label":"N7","added":"x","lane":"native"},{"doc":"%s","label":"N8","added":"x","lane":"claudex"}]}\n' "$LEG1" "$LEG2" > "${DOC%.md}.fleet.json"

SEND="$WORK/send.sh"
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/send.log"\n' "$WORK" > "$SEND"
export INBOX_SEND="$SEND"
# The live process census (claude_sessions format: pid<TAB>name<TAB>model<TAB>autocompact).
CENSUS="$WORK/census.sh"
printf '#!/usr/bin/env bash\ncat "%s/census.txt"\n' "$WORK" > "$CENSUS"
export RELAY_BATCH_CENSUS="$CENSUS"
census() { : > "$WORK/census.txt"; for n in "$@"; do printf '100\t%s\topus\t200000\n' "$n" >> "$WORK/census.txt"; done; }
census DEMO-1-N7-alpha DEMO-2-N8-beta
# The himmel-bus CLI: logs `<verb> <to>` and the body file it was handed.
BUS="$WORK/bus.sh"
# shellcheck disable=SC2016  # $1-$3 expand in the stub, not here; read-sink-ok: $3 is the body file relay-batch.sh mktemps
LOGBUS="$(printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1 $2" >> "%s/bus.log"; cat "$3" >> "%s/bus.body"\n' "$WORK" "$WORK")"
printf '%s\n' "$LOGBUS" > "$BUS"
chmod +x "$BUS"
export RELAY_BATCH_BUS="$BUS"
# The outgoing chief's own bus identity: without one, no bus record is sent.
export HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-08A-chief

rc=0
out="$(bash "$RB" "$DOC" --successor DEMO-nextleg-2026-10-08B-chief --claudex N8 2>&1)" || rc=$?
check "relay-batch succeeds for native and claudex relays" "0" "$rc"
check "a native worker also gets a bus record from the outgoing chief" "send DEMO-1-N7-alpha" "$(grep -x 'send DEMO-1-N7-alpha' "$WORK/bus.log" 2>/dev/null)"
check "a claudex worker gets a bus record too, under its doc stem" "send DEMO-2-N8-beta" "$(grep -x 'send DEMO-2-N8-beta' "$WORK/bus.log" 2>/dev/null)"
check "the claudex bus send is reported" "1" "$(printf '%s\n' "$out" | grep -c '^BUS-RELAY N8 ok$')"
check "the bus record names the successor as a whole word, once per relayed worker" "2" "$(grep -cE 'your chief is now DEMO-nextleg-2026-10-08B-chief[. ]' "$WORK/bus.body" 2>/dev/null)"
check "the bus record carries no token" "0" "$(grep -c 'tok-' "$WORK/bus.body" 2>/dev/null)"
check "the bus send is reported" "1" "$(printf '%s\n' "$out" | grep -c '^BUS-RELAY N7 ok$')"
check "a native worker whose bus record lands gets no SendMessage" "0" "$(printf '%s\n' "$out" | grep -c '^SENDMESSAGE to=DEMO-1-N7-alpha ::')"
check "the native bus record is the relay: it names itself an S1 relay" "1" "$(grep -cF 'is an S1 relay' "$WORK/bus.body")"
check "the native bus record gives the exact acknowledgement with no trailing text" "1" "$(grep -c 'SUCCESSION accepted: DEMO-nextleg-2026-10-08B-chief replaces DEMO-nextleg-2026-10-08A-chief$' "$WORK/bus.body")"
check "the native bus record forbids anything after the acknowledgement on its line" "1" "$(grep -cF 'nothing after it on that line' "$WORK/bus.body")"
# The hook delivers the record beside a tool result; it must say so, or a worker treats it as S6.
check "the native bus record says it arrives beside a tool result, not inside one" "1" "$(grep -cF 'beside a tool result, not inside one' "$WORK/bus.body")"
check "the native bus record asks for the bullet in the next tool batch, no ListAgents, also while wrapping" "1" "$(grep -cF 'in your very next tool batch, with no ListAgents, also while wrapping' "$WORK/bus.body")"
check "a bus-relayed worker counts as relayed" "1" "$(printf '%s\n' "$out" | grep -c '^RELAYED 2 of 2$')"
check "claudex relay gives the same exact acknowledgement before the send flags" "1" "$(grep -cF 'SUCCESSION accepted: DEMO-nextleg-2026-10-08B-chief replaces DEMO-nextleg-2026-10-08A-chief --token tok-eight' "$WORK/send.log")"
check "claudex relay forbids anything after the acknowledgement on its line" "1" "$(grep -cF 'nothing after it on that line' "$WORK/send.log")"
check "claudex worker goes through inbox-send" "1" "$(printf '%s\n' "$out" | grep -c '^SENT-INBOX N8')"
check "inbox-send is given the worker's token via --token" "1" "$(grep -c -- '--token tok-eight --doc '"$LEG2" "$WORK/send.log")"
check "the claudex worker is not also printed as a SendMessage" "0" "$(printf '%s\n' "$out" | grep -c 'SENDMESSAGE to=DEMO-2')"
check "a worker with no manifest row is skipped, not guessed" "1" "$(printf '%s\n' "$out" | grep -c '^SKIPPED N9')"
# shellcheck disable=SC2016  # the backticks are literal token delimiters
check "no token other than the held ones appears (nothing minted)" "0" "$(printf '%s\n' "$out" | grep -o '`[^`]*`' | grep -vc 'tok-seven\|tok-eight')"
check "the relay never sends LIVE" "0" "$(printf '%s\n' "$out" | grep -c ' LIVE')"
: > "$WORK/bus.body"
bash "$RB" "$DOC" --successor "$WORK/DEMO-nextleg-2026-10-08B-chief.md" --claudex N8 >/dev/null 2>&1; rcp=$?
check "a successor given as its doc path exits 0" "0" "$rcp"
check "a successor given as its doc path is relayed as its session name" "1" "$(grep -c 'SUCCESSION accepted: DEMO-nextleg-2026-10-08B-chief replaces DEMO-nextleg-2026-10-08A-chief$' "$WORK/bus.body")"
check "usage without --successor exits 2" "2" "$(bash "$RB" "$DOC" >/dev/null 2>&1; echo $?)"
# shellcheck disable=SC2016  # $2 expands in the stub, not here
printf '#!/usr/bin/env bash\necho "bus: no edge to $2" >&2; exit 1\n' > "$BUS"
outb="$(bash "$RB" "$DOC" --successor DEMO-nextleg-2026-10-08B-chief --claudex N8 2>&1)"; rcb=$?
check "a refused bus send is reported with its reason" "1" "$(printf '%s\n' "$outb" | grep -c '^BUS-RELAY-FAIL N7 (bus: no edge to DEMO-1-N7-alpha)$')"
check "a refused bus send still prints the SendMessage" "1" "$(printf '%s\n' "$outb" | grep -c '^SENDMESSAGE to=DEMO-1-N7-alpha ::')"
check "a refused bus send does not fail the run" "0" "$rcb"
printf '#!/usr/bin/env bash\nexec sleep 30\n' > "$BUS"
outs="$(RELAY_BATCH_BUS_TIMEOUT=1 bash "$RB" "$DOC" --successor DEMO-nextleg-2026-10-08B-chief --claudex N8 2>&1)"; rcs=$?
check "a stalled bus send is cut off and reported" "1" "$(printf '%s\n' "$outs" | grep -c '^BUS-RELAY-FAIL N7 (timed out after 1s)$')"
check "a stalled bus send still prints the SendMessage" "1" "$(printf '%s\n' "$outs" | grep -c '^SENDMESSAGE to=DEMO-1-N7-alpha ::')"
check "a stalled bus send does not fail the run" "0" "$rcs"
# Four native workers on a stalled bus: every relay prints before any bus send, and the
# sends share one deadline, so the run ends well inside relay-on-live's 60 s kill.
DOC9="$WORK/DEMO-nextleg-2026-10-08E-chief.md"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nlegs: `N50:tok-a:l:1` `N51:tok-b:l:2` `N52:tok-c:l:3` `N53:tok-d:l:4`\nqueue: none\n\n## Results\n' > "$DOC9"
printf '{"schema":1,"workers":[' > "${DOC9%.md}.fleet.json"
for n in 50 51 52 53; do
    : > "$WORK/DEMO-$n-N$n-four.md"
    [ "$n" = 50 ] || printf ',' >> "${DOC9%.md}.fleet.json"
    printf '{"doc":"%s","label":"N%s","lane":"native"}' "$WORK/DEMO-$n-N$n-four.md" "$n" >> "${DOC9%.md}.fleet.json"
done
printf ']}\n' >> "${DOC9%.md}.fleet.json"
census DEMO-50-N50-four DEMO-51-N51-four DEMO-52-N52-four DEMO-53-N53-four
out4="$(RELAY_BATCH_BUS_TIMEOUT=2 timeout 5 bash "$RB" "$DOC9" --successor DEMO-nextleg-2026-10-08F-chief 2>&1)"; rc4=$?
check "four stalled bus sends share one deadline (the run is not killed)" "0" "$rc4"
check "four stalled bus sends: every SENDMESSAGE is printed" "4" "$(printf '%s\n' "$out4" | grep -c '^SENDMESSAGE to=DEMO-5[0-3]-N5[0-3]-four ::')"
check "four stalled bus sends: the tally is printed" "1" "$(printf '%s\n' "$out4" | grep -c '^RELAYED 4 of 4$')"
check "four stalled bus sends: each is reported timed out" "4" "$(printf '%s\n' "$out4" | grep -c '^BUS-RELAY-FAIL N5[0-3] (timed out after 2s)$')"
check "a fallback SendMessage follows the bus sends" "0" "$(printf '%s\n' "$out4" | awk '/^BUS-RELAY/ { exit } /^SENDMESSAGE/ { n++ } END { print n + 0 }')"
census DEMO-1-N7-alpha DEMO-2-N8-beta
printf '%s\n' "$LOGBUS" > "$BUS"
: > "$WORK/bus.log"
outn="$(HIMMEL_BUS_NAME='' bash "$RB" "$DOC" --successor DEMO-nextleg-2026-10-08B-chief --claudex N8 2>&1)"
check "a chief with no bus identity sends no bus record" "" "$(cat "$WORK/bus.log")"
check "a chief with no bus identity prints no BUS-RELAY line" "0" "$(printf '%s\n' "$outn" | grep -c '^BUS-RELAY')"
check "a chief with no bus identity still prints the SendMessage" "1" "$(printf '%s\n' "$outn" | grep -c '^SENDMESSAGE to=DEMO-1-N7-alpha ::')"
check "the payload names the successor" "1" "$(printf '%s\n' "$outn" | grep '^SENDMESSAGE' | grep -c 'your chief is now DEMO-nextleg-2026-10-08B-chief')"
check "the payload quotes the worker's current token" "1" "$(printf '%s\n' "$outn" | grep '^SENDMESSAGE' | grep -c 'tok-seven')"
check "native relay gives the exact acknowledgement with no trailing text" "1" "$(printf '%s\n' "$outn" | grep '^SENDMESSAGE' | grep -c 'SUCCESSION accepted: DEMO-nextleg-2026-10-08B-chief replaces DEMO-nextleg-2026-10-08A-chief$')"
check "the payload no longer asks the worker to verify the relay" "0" "$(printf '%s\n' "$outn" | grep '^SENDMESSAGE' | grep -cF 'Verify this relay')"
check "the payload names itself an S1 relay" "1" "$(printf '%s\n' "$outn" | grep '^SENDMESSAGE' | grep -cF 'S1 relay')"
# shellcheck disable=SC2016  # literal backticks in the pattern
check "the payload quotes only the worker's current token" "\`tok-seven\`" "$(printf '%s\n' "$outn" | grep '^SENDMESSAGE' | grep -o '`[^`]*`' | tr -d '\n')"
check "native relay forbids anything after the acknowledgement on its line" "1" "$(printf '%s\n' "$outn" | grep '^SENDMESSAGE' | grep -cF 'nothing after it on that line')"
# The rows below exercise the SendMessage path: no bus identity from here on.
export HIMMEL_BUS_NAME=
# Each worker's session is resolved from the LIVE process census, never guessed: the full
# doc stem first, then worker_identity's names; exactly one live match or UNRESOLVED.
LEG3="$WORK/DEMO-3-N10-gamma-2026-10-08.md"
LEG4="$WORK/DEMO-4-N11-delta-2026-10-08-RESUME.md"
LEG5="$WORK/DEMO-5-N12-eps.md"
LEG6="$WORK/DEMO-6-N13-eta-2026-10-08.md"
LEG7="$WORK/DEMO-7-N14-zeta-2026-10-08.md"
: > "$LEG3"; : > "$LEG4"; : > "$LEG5"; : > "$LEG6"; : > "$LEG7"
DOC2="$WORK/DEMO-nextleg-2026-10-08C-chief.md"
cat > "$DOC2" <<'EOF2'
# chief

## Live state

workers: `N10:tok-ten:lock10:1` `N11:tok-eleven:lock11:2` `N12:tok-twelve:lock12:3`
`N13:tok-thirteen:lock13:4` `N14:tok-fourteen:lock14:5`
queue: none

## Results
EOF2
# the lane lives in the manifest. mk_fm2 <lane> gives N10-N12 (and N.0) that
# lane; N13/N14 stay native, since a claudex worker skips the census these two exercise.
mk_fm2() { printf '{"schema":1,"workers":[{"doc":"%s","label":"N10","lane":"%s"},{"doc":"%s","label":"N11","lane":"%s"},{"doc":"%s","label":"N12","lane":"%s"},{"doc":"%s","label":"N13","lane":"native"},{"doc":"%s","label":"N14","lane":"native"},{"doc":"%s","label":"N.0","lane":"%s"}]}\n' "$LEG3" "$1" "$LEG4" "$1" "$LEG5" "$1" "$LEG6" "$LEG7" "$LEG5" "$1" > "${DOC2%.md}.fleet.json"; }
mk_fm2 claudex
census DEMO-3-N10-gamma-2026-10-08 DEMO-4-N11-delta-2026-10-08-RESUME DEMO-5-N12-eps DEMO-7-N14-zeta DEMO-7-N14-zeta-2026-10-08 DEMO-unrelated
: > "$WORK/send.log"
out2="$(bash "$RB" "$DOC2" --successor S2 --claudex N10,N11,N12 2>&1)"
check "session equal to the full dated stem is delivered" "1" "$(printf '%s\n' "$out2" | grep -c '^SENT-INBOX N10 (DEMO-3-N10-gamma-2026-10-08)')"
check "session equal to the full -RESUME stem is delivered" "1" "$(printf '%s\n' "$out2" | grep -c '^SENT-INBOX N11 (DEMO-4-N11-delta-2026-10-08-RESUME)')"
check "session equal to the undated name is delivered" "1" "$(printf '%s\n' "$out2" | grep -c '^SENT-INBOX N12 (DEMO-5-N12-eps)')"
check "inbox-send is handed the census-resolved name" "1" "$(grep -c '^DEMO-3-N10-gamma-2026-10-08 ' "$WORK/send.log")"
check "no live match is UNRESOLVED with its candidates" "1" "$(printf '%s\n' "$out2" | grep '^UNRESOLVED N13' | grep -c 'DEMO-6-N13-eta-2026-10-08')"
check "two live matches are UNRESOLVED" "1" "$(printf '%s\n' "$out2" | grep -c '^UNRESOLVED N14')"
check "an unresolved worker is never reported sent" "0" "$(printf '%s\n' "$out2" | grep -c '^SENT-INBOX N1[34]')"
check "an unresolved worker is never handed to inbox-send" "0" "$(grep -c 'tok-thirteen\|tok-fourteen' "$WORK/send.log")"
check "unresolved workers do not fail the run" "0" "$(bash "$RB" "$DOC2" --successor S2 --claudex N10,N11,N12 >/dev/null 2>&1; echo $?)"
mk_fm2 native
out3="$(bash "$RB" "$DOC2" --successor S2 2>&1)"
check "native payload uses the census-resolved full stem" "1" "$(printf '%s\n' "$out3" | grep -c '^SENDMESSAGE to=DEMO-4-N11-delta-2026-10-08-RESUME ::')"
check "an unresolved native worker prints no SendMessage" "0" "$(printf '%s\n' "$out3" | grep -c '^SENDMESSAGE to=DEMO-[67]-')"
check "a manifest worker missing from Live state is reported by literal label" "1" "$(printf '%s\n' "$out2" | grep -c '^NOT-IN-LIVE-STATE N\.0 ')"
mk_fm2 claudex
census DEMO-1-N7-alpha DEMO-2-N8-beta

printf '#!/usr/bin/env bash\nexit 3\n' > "$SEND"
check "a failed claudex delivery exits 1" "1" "$(bash "$RB" "$DOC" --successor S --claudex N8 >/dev/null 2>&1; echo $?)"

# --- the manifest records each worker's lane; --claudex is derived from it.
printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/send.log"\n' "$WORK" > "$SEND"
LEGC="$WORK/DEMO-8-N20-codex-2026-10-09.md"; LEGN="$WORK/DEMO-9-N21-nat-2026-10-09.md"
LEGU="$WORK/DEMO-10-N22-unk-2026-10-09.md"; LEGP="$WORK/DEMO-11-P01-pilot-2026-10-09.md"
: > "$LEGC"; : > "$LEGN"; : > "$LEGU"; : > "$LEGP"
DOC4="$WORK/DEMO-nextleg-2026-10-09A-chief.md"
cat > "$DOC4" <<'EOF4'
# chief

## Live state

workers: `N20:tok-twenty:lock20:1` `N21:tok-twentyone:lock21:2` `N22:tok-twentytwo:lock22:3`
queue: none

## Results
EOF4
FM4="${DOC4%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N20","lane":"claudex"},{"doc":"%s","label":"N21","lane":"native"},{"doc":"%s","label":"N22","lane":"unknown"},{"doc":"%s","label":"P01","lane":"deepseek","lockless":true}]}\n' "$LEGC" "$LEGN" "$LEGU" "$LEGP" > "$FM4"
# the claudex worker is not a `claude -n` process: no census entry for it at all.
census DEMO-9-N21-nat-2026-10-09
: > "$WORK/send.log"
out4="$(bash "$RB" "$DOC4" --successor S4 2>&1)"; rc4=$?
check "no --claudex: a manifest claudex worker is delivered through the inbox" "1" "$(printf '%s\n' "$out4" | grep -c '^SENT-INBOX N20 (DEMO-8-N20-codex-2026-10-09)')"
check "no --claudex: the claudex worker is not relayed as native" "0" "$(printf '%s\n' "$out4" | grep -c 'SENDMESSAGE to=DEMO-8')"
check "a claudex worker is not UNRESOLVED for lacking a claude -n process" "0" "$(printf '%s\n' "$out4" | grep -c '^UNRESOLVED N20')"
check "inbox-send gets the claudex worker's token" "1" "$(grep -c -- '--token tok-twenty --doc '"$LEGC" "$WORK/send.log")"
check "a native-lane worker still gets a printed SendMessage" "1" "$(printf '%s\n' "$out4" | grep -c '^SENDMESSAGE to=DEMO-9-N21-nat-2026-10-09 ::')"
check "lane unknown prints UNRESOLVED-LANE" "1" "$(printf '%s\n' "$out4" | grep -c '^UNRESOLVED-LANE N22')"
check "lane unknown is never relayed as native" "0" "$(printf '%s\n' "$out4" | grep -c 'SENDMESSAGE to=DEMO-10')"
check "lane unknown is never handed to inbox-send" "0" "$(grep -c 'tok-twentytwo' "$WORK/send.log")"
check "UNRESOLVED-LANE does not fail the run" "0" "$rc4"
check "a lockless row has its own explicit section" "1" "$(printf '%s\n' "$out4" | grep -c '^LOCKLESS P01 lane=deepseek doc='"$LEGP")"
check "a lockless row is not listed as NOT-IN-LIVE-STATE" "0" "$(printf '%s\n' "$out4" | grep -c '^NOT-IN-LIVE-STATE P01')"
check "a lockless row is never sent a relay" "0" "$(printf '%s\n' "$out4" | grep -c 'SENDMESSAGE to=.*pilot')"
: > "$WORK/send.log"
out5="$(bash "$RB" "$DOC4" --successor S4 --claudex N20 2>&1)"
check "--claudex that agrees with the manifest relays" "1" "$(printf '%s\n' "$out5" | grep -c '^SENT-INBOX N20')"
out6="$(bash "$RB" "$DOC4" --successor S4 --claudex N20,N21 2>&1)"; rc6=$?
check "--claudex naming a non-claudex manifest worker is refused (rc 1)" "1" "$rc6"
check "a refused --claudex mismatch sends nothing" "0" "$(printf '%s\n' "$out6" | grep -c '^SENT-INBOX\|^SENDMESSAGE')"
out7="$(bash "$RB" "$DOC4" --successor S4 --claudex N99 2>&1)"; rc7=$?
check "--claudex omitting the manifest's claudex worker is refused (rc 1)" "1" "$rc7"
check "the refusal names the disagreement" "1" "$(printf '%s\n' "$out7" | grep -c 'disagrees with the fleet manifest')"
# a non-lockless worker on a lane with no relay path is UNRESOLVED-LANE, never relayed as native
DOC6="$WORK/DEMO-nextleg-2026-10-09C-chief.md"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nlegs: `N30:tok-thirty:lock30:1`\nqueue: none\n\n## Results\n' > "$DOC6"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N30","lane":"deepseek"}]}\n' "$LEGN" > "${DOC6%.md}.fleet.json"
out9="$(bash "$RB" "$DOC6" --successor S6 2>&1)"
check "an unsupported lane is UNRESOLVED-LANE" "1" "$(printf '%s\n' "$out9" | grep -c '^UNRESOLVED-LANE N30 (lane deepseek')"
check "an unsupported lane is never printed as a SendMessage" "0" "$(printf '%s\n' "$out9" | grep -c '^SENDMESSAGE')"
# a chief whose Live state lists no workers but whose manifest has a lockless row still reports it
DOC5="$WORK/DEMO-nextleg-2026-10-09B-chief.md"
printf '# chief\n\n## Live state\n\nlegs: none\nqueue: none\n\n## Results\n' > "$DOC5"
printf '{"schema":1,"workers":[{"doc":"%s","label":"P01","lane":"deepseek","lockless":true}]}\n' "$LEGP" > "${DOC5%.md}.fleet.json"
out8="$(bash "$RB" "$DOC5" --successor S5 2>&1)"; rc8=$?
check "lockless-only chief still lists the lockless row" "1" "$(printf '%s\n' "$out8" | grep -c '^LOCKLESS P01 lane=deepseek')"
check "lockless-only chief exits 0" "0" "$rc8"

# --- b/N3: label collisions and the lockless predicate.
# a lockless row ahead of a locked worker with the same label never drops the worker silently
DOC7="$WORK/DEMO-nextleg-2026-10-09D-chief.md"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nlegs: `N21:tok-twentyone:lock21:2`\nqueue: none\n\n## Results\n' > "$DOC7"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N21","lane":"deepseek","lockless":true},{"doc":"%s","label":"N21","lane":"native"}]}\n' "$LEGP" "$LEGN" > "${DOC7%.md}.fleet.json"
census DEMO-9-N21-nat-2026-10-09
out10="$(bash "$RB" "$DOC7" --successor S7 2>&1)"
check "B1: a locked worker behind a same-label lockless row is still relayed" "1" "$(printf '%s\n' "$out10" | grep -c '^SENDMESSAGE to=DEMO-9-N21-nat-2026-10-09 ::')"
# two locked rows under one label are ambiguous: UNRESOLVED, nothing sent
printf '{"schema":1,"workers":[{"doc":"%s","label":"N21","lane":"native"},{"doc":"%s","label":"N21","lane":"claudex"}]}\n' "$LEGN" "$LEGC" > "${DOC7%.md}.fleet.json"
: > "$WORK/send.log"
out11="$(bash "$RB" "$DOC7" --successor S7 2>&1)"
check "B1: two locked rows with one label print UNRESOLVED" "1" "$(printf '%s\n' "$out11" | grep -c '^UNRESOLVED N21 (2 manifest rows')"
check "B1: an ambiguous label sends nothing" "0 sendlog-bytes=0" "$(printf '%s\n' "$out11" | grep -c '^SENDMESSAGE\|^SENT-INBOX') sendlog-bytes=$(wc -c < "$WORK/send.log" | tr -d ' ')"
# a live entry whose only manifest row is lockless is reported, not skipped silently
printf '{"schema":1,"workers":[{"doc":"%s","label":"N21","lane":"deepseek","lockless":true}]}\n' "$LEGP" > "${DOC7%.md}.fleet.json"
out12="$(bash "$RB" "$DOC7" --successor S7 2>&1)"
check "B1: a live worker whose only row is lockless prints UNRESOLVED" "1" "$(printf '%s\n' "$out12" | grep -c '^UNRESOLVED N21 ')"
# B1b: only the boolean true is lockless; the string "true" stays a visible, relayed row
printf '{"schema":1,"workers":[{"doc":"%s","label":"N21","lane":"native","lockless":"true"}]}\n' "$LEGN" > "${DOC7%.md}.fleet.json"
out13="$(bash "$RB" "$DOC7" --successor S7 2>&1)"
check "B1b: a string true is not lockless: the worker is relayed" "1" "$(printf '%s\n' "$out13" | grep -c '^SENDMESSAGE to=DEMO-9-N21-nat-2026-10-09 ::')"
check "B1b: a string true is not listed as LOCKLESS" "0" "$(printf '%s\n' "$out13" | grep -c '^LOCKLESS')"
# N3: an empty lane is unknown, not the next field
printf '{"schema":1,"workers":[{"doc":"%s","label":"N21","lane":""},{"doc":"%s","label":"P01","lane":"","lockless":true}]}\n' "$LEGN" "$LEGP" > "${DOC7%.md}.fleet.json"
out14="$(bash "$RB" "$DOC7" --successor S7 2>&1)"
check "N3: an empty lane prints UNRESOLVED-LANE unknown" "1" "$(printf '%s\n' "$out14" | grep -c '^UNRESOLVED-LANE N21 (manifest lane unknown')"
check "N3: an empty lockless lane lists as unknown" "1" "$(printf '%s\n' "$out14" | grep -c '^LOCKLESS P01 lane=unknown ')"

# --- a WRAPPED worker (lock free, tail WRAPPED) is neither relayed nor counted; the run ends in n of m.
DOC8="$WORK/DEMO-nextleg-2026-10-20A-chief.md"
LEGW="$WORK/DEMO-12-N40-wrapped-2026-10-20.md"; LEGL="$WORK/DEMO-13-N41-live-2026-10-20.md"; LEGX="$WORK/DEMO-14-N42-gone-2026-10-20.md"
printf '# worker\n\n## Results\n\n- 10:00 LIVE - x\n- 10:30 WRAPPED - done\n' > "$LEGW"
printf '# worker\n\n## Results\n\n- 10:00 LIVE - x\n' > "$LEGL"
printf '# worker\n\n## Results\n\n- 10:00 LIVE - x\n- 10:30 WRAPPED - done\n' > "$LEGX"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nlegs: `N40:tok-forty:lock40:1` `N41:tok-fortyone:lock41:2`\nqueue: none\n\n## Results\n' > "$DOC8"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N40","lane":"native"},{"doc":"%s","label":"N41","lane":"native"},{"doc":"%s","label":"N42","lane":"native"}]}\n' "$LEGW" "$LEGL" "$LEGX" > "${DOC8%.md}.fleet.json"
census DEMO-12-N40-wrapped-2026-10-20 DEMO-13-N41-live-2026-10-20
out15="$(bash "$RB" "$DOC8" --successor S8 2>&1)"; rc15=$?
check "the wrapped-worker relay exits 0" "0" "$rc15"
check "a wrapped worker on Live state is not relayed" "0" "$(printf '%s\n' "$out15" | grep -c 'N40')"
check "a wrapped worker off Live state is not reported" "0" "$(printf '%s\n' "$out15" | grep -c 'N42')"
check "the live worker is relayed" "1" "$(printf '%s\n' "$out15" | grep -c '^SENDMESSAGE to=DEMO-13-N41-live-2026-10-20 ::')"
check "the summary shows n of m with m the live fleet" "1" "$(printf '%s\n' "$out15" | grep -c '^RELAYED 1 of 1$')"
census DEMO-9-N21-nat-2026-10-09
out16="$(bash "$RB" "$DOC4" --successor S4 2>&1)"; rc16=$?
check "the relay with an undeliverable worker exits 0" "0" "$rc16"
check "workers the relay could not deliver count in m but not n" "1" "$(printf '%s\n' "$out16" | grep -c '^RELAYED 2 of 3$')"

# --- a bus relay needs no token, so a manifest worker missing from Live state is relayed too.
DOC10="$WORK/DEMO-nextleg-2026-10-24A-chief.md"
LEGA="$WORK/DEMO-15-N60-in-2026-10-24.md"; LEGB="$WORK/DEMO-16-N61-off-2026-10-24.md"; LEGG="$WORK/DEMO-17-N62-gone-2026-10-24.md"
: > "$LEGA"; : > "$LEGB"; : > "$LEGG"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nlegs: `N60:tok-sixty:lock60:1`\nqueue: none\n\n## Results\n' > "$DOC10"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N60","lane":"native"},{"doc":"%s","label":"N61","lane":"native"},{"doc":"%s","label":"N62","lane":"native"}]}\n' "$LEGA" "$LEGB" "$LEGG" > "${DOC10%.md}.fleet.json"
census DEMO-15-N60-in-2026-10-24 DEMO-16-N61-off-2026-10-24
printf '%s\n' "$LOGBUS" > "$BUS"
: > "$WORK/bus.log"; : > "$WORK/bus.body"
out17="$(HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-24A-chief bash "$RB" "$DOC10" --successor DEMO-nextleg-2026-10-24B-chief 2>&1)"; rc17=$?
check "bus relay of an off-Live-state worker exits 0" "0" "$rc17"
check "a Live-state worker is relayed by bus" "1" "$(grep -cx 'send DEMO-15-N60-in-2026-10-24' "$WORK/bus.log")"
check "a manifest worker missing from Live state is relayed by bus" "1" "$(grep -cx 'send DEMO-16-N61-off-2026-10-24' "$WORK/bus.log")"
check "the off-Live-state bus record carries no token" "0" "$(grep -c 'tok-' "$WORK/bus.body")"
check "no SendMessage is printed when every bus record lands" "0" "$(printf '%s\n' "$out17" | grep -c '^SENDMESSAGE')"
check "a bus-relayed off-Live-state worker is not reported for a hand relay" "0" "$(printf '%s\n' "$out17" | grep -c '^NOT-IN-LIVE-STATE N61 ')"
check "an off-Live-state worker with no live session is left for a hand relay" "1" "$(printf '%s\n' "$out17" | grep -c '^NOT-IN-LIVE-STATE N62 ')"
check "the tally counts both bus relays" "1" "$(printf '%s\n' "$out17" | grep -c '^RELAYED 2 of 3$')"
# shellcheck disable=SC2016  # $2 expands in the stub, not here
printf '#!/usr/bin/env bash\necho "bus: no edge to $2" >&2; exit 1\n' > "$BUS"
out18="$(HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-24A-chief bash "$RB" "$DOC10" --successor DEMO-nextleg-2026-10-24B-chief 2>&1)"; rc18=$?
check "a relay with refused bus records exits 0" "0" "$rc18"
check "a refused bus record falls back to the SendMessage for a Live-state worker" "1" "$(printf '%s\n' "$out18" | grep -c '^SENDMESSAGE to=DEMO-15-N60-in-2026-10-24 :: .*tok-sixty')"
check "a refused bus record leaves an off-Live-state worker for a hand relay" "1" "$(printf '%s\n' "$out18" | grep -c '^NOT-IN-LIVE-STATE N61 ')"
check "an off-Live-state worker is never printed a token-less SendMessage" "0" "$(printf '%s\n' "$out18" | grep -c '^SENDMESSAGE to=DEMO-16-')"
check "the fallback tally counts only the printed relay" "1" "$(printf '%s\n' "$out18" | grep -c '^RELAYED 1 of 3$')"
# a manifest row with no lane keeps its doc in the doc field (tab-separated empty fields do not collapse)
LEGL="$WORK/DEMO-18-N63-nolane-2026-10-24.md"; : > "$LEGL"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N60","lane":"native"},{"doc":"%s","label":"N63"}]}\n' "$LEGA" "$LEGL" > "${DOC10%.md}.fleet.json"
out19="$(HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-24A-chief bash "$RB" "$DOC10" --successor DEMO-nextleg-2026-10-24B-chief 2>&1)"; rc19=$?
check "a relay with a lane-less manifest worker exits 0" "0" "$rc19"
check "a lane-less off-Live-state worker is reported with its own doc" "1" "$(printf '%s\n' "$out19" | grep -cF "NOT-IN-LIVE-STATE N63 ($LEGL)")"
# a live claudex worker missing from Live state gets no bus relay: its relay is the inbox, which needs its token
LEGC="$WORK/DEMO-19-N64-cdx-2026-10-24.md"; : > "$LEGC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N60","lane":"native"},{"doc":"%s","label":"N64","lane":"claudex"}]}\n' "$LEGA" "$LEGC" > "${DOC10%.md}.fleet.json"
census DEMO-15-N60-in-2026-10-24 DEMO-19-N64-cdx-2026-10-24
printf '%s\n' "$LOGBUS" > "$BUS"; : > "$WORK/bus.log"
out20="$(HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-24A-chief bash "$RB" "$DOC10" --successor DEMO-nextleg-2026-10-24B-chief 2>&1)"; rc20=$?
check "a relay with an off-Live-state claudex worker exits 0" "0" "$rc20"
check "an off-Live-state claudex worker is sent no bus relay" "0" "$(grep -c 'DEMO-19-N64' "$WORK/bus.log")"
check "an off-Live-state claudex worker is left for a hand relay" "1" "$(printf '%s\n' "$out20" | grep -c '^NOT-IN-LIVE-STATE N64 ')"
# a Live state that lists no worker still relays the manifest's locked workers
DOC11="$WORK/DEMO-nextleg-2026-10-24C-chief.md"
printf '# chief\n\n## Live state\n\nlegs: none\nqueue: none\n\n## Results\n' > "$DOC11"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N61","lane":"native"}]}\n' "$LEGB" > "${DOC11%.md}.fleet.json"
census DEMO-16-N61-off-2026-10-24
: > "$WORK/bus.log"
out21="$(HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-24C-chief bash "$RB" "$DOC11" --successor DEMO-nextleg-2026-10-24D-chief 2>&1)"; rc21=$?
check "a relay with an empty Live state exits 0" "0" "$rc21"
check "an empty Live state still bus-relays a manifest worker" "1" "$(grep -cx 'send DEMO-16-N61-off-2026-10-24' "$WORK/bus.log")"
check "an empty Live state tallies the manifest worker" "1" "$(printf '%s\n' "$out21" | grep -c '^RELAYED 1 of 1$')"

printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s/send.log"\n' "$WORK" > "$SEND"
printf '%s\n' "$LOGBUS" > "$BUS"
RBC=DEMO-nextleg-2026-11-27A-chief
SUCC=DEMO-nextleg-2026-11-27B-chief
rbn=0
rbfix() {
    rbn=$((rbn + 1)); RDIR="$WORK/handover-root/u/rb$rbn"; mkdir -p "$RDIR"
    RSTEM="DEMO-60-N1-rec$rbn"; RLEG="$RDIR/$RSTEM.md"; RDOC="$RDIR/$RBC.md"
    # shellcheck disable=SC2016  # the backticks are literal Live state markers
    printf '# chief\n\n## Live state\n\nworkers: `N1:%s:lock1:11`\nqueue: none\n\n## Results\n' "$2" > "$RDOC"
    printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"%s"}]}\n' "$RLEG" "$1" > "${RDOC%.md}.fleet.json"
    census "$RSTEM"
    : > "$WORK/send.log"; : > "$WORK/bus.log"; : > "$WORK/bus.body"
}
recmint() { bash "$WT" mint "$RLEG" A-N1 2>/dev/null || echo mint-failed; printf '# worker\n\n## Results\n\n- 10:00 LIVE - x\n' > "$RLEG"; }
rbrun() {
    local id="$1"; shift
    HIMMEL_BUS_NAME="$id" bash "$RB" "$RDOC" --successor "$SUCC" "$@" 2>&1
}
sm() { printf '%s\n' "$1" | grep '^SENDMESSAGE '; }
cnt() { printf '%s\n' "$1" | grep -c -- "$2"; }
# shellcheck disable=SC2016  # the backticks are literal token delimiters
quoted() { sm "$1" | grep -o '`[^`]*`' | tr -d '`' | tr '\n' ' ' | sed 's/ $//'; }
pending_check() {
    check "$1: offered rotation is already recorded" "current=$2 pending=$3:$SUCC state=ok" "$(bash "$WT" gen "$RLEG" 2>/dev/null)"
}
otherkey() { cp "$HOME/.config/himmel/go-hmac.key" "$WORK/key.keep"; printf 'f%.0s' $(seq 1 64) > "$HOME/.config/himmel/go-hmac.key"; }
samekey() { cp "$WORK/key.keep" "$HOME/.config/himmel/go-hmac.key"; }

rbfix native NONCE-UNKNOWN; t1="$(recmint)"
o="$(rbrun "")"
check "RB1: with a NONCE-UNKNOWN span the SendMessage quotes the record token" "$t1" "$(quoted "$o")"
rbfix native NONCE-UNKNOWN; : > "$RLEG"
o="$(rbrun "$RBC")"
check "RB1c: no record and a bus identity: bus-relayed token-free as before" "1" "$(cnt "$o" '^BUS-RELAY N1 ok$')"

rbfix native @record; recmint >/dev/null; otherkey
o="$(rbrun "")"
check "RB5: a keymismatch with an @record span is UNRESOLVED, no usable token" "1" "$(cnt "$o" '^UNRESOLVED N1 (no usable token)')"
check "RB5: and no SendMessage is printed" "0" "$(cnt "$o" '^SENDMESSAGE')"
samekey
rbfix native @record; recmint >/dev/null; otherkey
printf '#!/usr/bin/env bash\necho "bus: down" >&2; exit 1\n' > "$BUS"
o="$(rbrun "$RBC")"
check "RB5b: a failed bus send with no usable token is UNRESOLVED" "1" "$(cnt "$o" '^UNRESOLVED N1 (no usable token)')"
check "RB5b: and prints no SendMessage" "0" "$(cnt "$o" '^SENDMESSAGE')"
samekey
rbfix native NONCE-UNKNOWN; t1="$(recmint)"
o="$(rbrun "$RBC")"
check "RB5b: the bus fallback quotes the record token" "$t1" "$(quoted "$o")"
printf '%s\n' "$LOGBUS" > "$BUS"
rbfix claudex tok-stale; t1="$(recmint)"
o="$(rbrun "")"
check "RB5c: the claudex inbox relay is sent with the record token" "1" "$(grep -c -- "--token $t1 --doc $RLEG" "$WORK/send.log")"
check "RB5c: and never quotes the stale span" "0" "$(grep -c 'tok-stale' "$WORK/send.log")"

rbfix native tok-span; recmint >/dev/null; chmod 000 "$RDIR"/*.jsonl
o="$(rbrun "")"
check "RB4: an unreadable record is UNRESOLVED, naming the exit code and the reason" "1" "$(cnt "$o" '^UNRESOLVED N1 (token record unreadable: rc=6 worker-token: [^)]')"
check "RB4: with nothing sent" "0" "$(cnt "$o" '^SENDMESSAGE')"
o="$(rbrun "$RBC")"
check "RB4: a bus identity sends no record either" "" "$(cat "$WORK/bus.log")"
_as_claude() { (exec -a claude bash -c '"$@"; exit $?' _ "$@"); }
o="$(export HIMMEL_CONSOLE_LEG=1; _as_claude env HIMMEL_BUS_NAME= bash "$RB" "$RDOC" --successor "$SUCC" 2>&1)"
check "RB4c: where the record is not consulted (a worker), the span is quoted as before" "tok-span" "$(quoted "$o")"
chmod 600 "$RDIR"/*.jsonl

rbfix native tok-span; t1="$(recmint)"
o="$(rbrun "$RBC" --fresh N1)"; rcf=$?
check "--fresh: the run succeeds" "0" "$rcf"
pending_check RB2 1 2
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "RB2: --fresh quotes the current and the fresh token" "$t1 $t2" "$(quoted "$o")"
check "RB2: the fresh token keeps the dispatch prefix" "1" "$(printf '%s\n' "$t2" | grep -cxE 'A-N1-[0-9a-f]{8}')"
check "RB2: a worker owed a fresh token is sent no bus record" "" "$(cat "$WORK/bus.log")"
printf -- '- 10:05 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
o="$(rbrun "")"
check "RB2: after the quote-back the next relay quotes gen 2 alone" "$t2" "$(quoted "$o")"
o="$(rbrun "" --fresh N1=tok-x)"; rcf=$?
check "RB2c: the old --fresh <label>=<token> form is a usage error" "2" "$rcf"
check "RB2c: naming the new form" "1" "$(cnt "$o" '\-\-fresh <label>')"
check "--fresh: a repeated label is a usage error" "2" "$(bash "$RB" "$RDOC" --successor "$SUCC" --fresh N1 --fresh N1 >/dev/null 2>&1; echo $?)"
check "--fresh: a label naming no relayed worker is reported" "1" "$(rbrun "" --fresh N99 | grep -c '^FRESH-UNUSED N99 ')"
rbfix native tok-span; : > "$RLEG"
o="$(rbrun "$RBC" --fresh N1)"
check "--fresh: a worker with no record is FRESH-REFUSED" "1" "$(cnt "$o" '^FRESH-REFUSED N1 (')"
check "--fresh: and relayed as with no --fresh" "1" "$(cnt "$o" '^BUS-RELAY N1 ok$')"
rbfix claudex tok-stale; t1="$(recmint)"
o="$(rbrun "$RBC" --fresh N1)"
pending_check 'Claudex --fresh' 1 2
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "--fresh: the claudex offer has a nonempty fresh token" yes "$([ -n "$t2" ] && echo yes)"
check "--fresh: the claudex inbox relay quotes the current and the fresh token" "1" "$(grep -- "--token $t1 " "$WORK/send.log" | grep -cF "Your fresh token \`$t2\`:")"
check "--fresh: no bus record carries a token" "0" "$(grep -c 'A-N1-' "$WORK/bus.body")"
check "--fresh: the claudex bus notice says the inbox relay carries a fresh token to read first" "1" "$(grep -c 'fresh token: read it before you write your quote-back' "$WORK/bus.body")"
rbfix claudex tok-stale; recmint >/dev/null
o="$(rbrun "$RBC")"
check "--fresh: the plain claudex notice was delivered" "1" "$(grep -c '^SUCCESSION bus record from ' "$WORK/bus.body")"
check "--fresh: a claudex notice with no fresh token says nothing about one" "0" "$(grep -c 'fresh token' "$WORK/bus.body")"
rbfix native tok-span; t1="$(recmint)"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
o="$(rbrun "$RBC" --fresh N1)"
pending_check 'off-Live-state --fresh' 1 2
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "--fresh: an off-Live-state worker is sent current and fresh by SendMessage" "$t1 $t2" "$(quoted "$o")"
check "--fresh: and no bus record" "" "$(cat "$WORK/bus.log")"
check "--fresh: and the label is not reported unused" "0" "$(cnt "$o" '^FRESH-UNUSED')"
rbfix native tok-span; : > "$RLEG"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
o="$(rbrun "$RBC" --fresh N1)"
check "--fresh: an off-Live-state worker with no record is refused and bus-relayed as before" "1 1" "$(cnt "$o" '^FRESH-REFUSED N1 (') $(cnt "$o" '^BUS-RELAY N1 ok$')"

RACE="$WORK/race/scripts"; mkdir -p "$RACE/handover/chief-kit"
ln -s "$HERE/../../lib" "$HERE/../../lanes" "$RACE/"
for f in "$HERE"/../*; do [ "${f##*/}" = chief-kit ] || ln -s "$f" "$RACE/handover/"; done
for f in "$HERE"/*; do [ "${f##*/}" = worker-token.sh ] || ln -s "$f" "$RACE/handover/chief-kit/"; done
ln -sf "$RB" "$RACE/handover/chief-kit/relay-batch.sh"
cat > "$RACE/handover/chief-kit/worker-token.sh" <<'EOS'
#!/usr/bin/env bash
case "$1:${STUB_RC:-}" in current:?* | gen:?*) echo "$STUB_ERR" >&2; exit "$STUB_RC" ;; esac
case "$1:${STUB_WARN:-}" in current:?*) bash "$RACE_WT" "$@"; r=$?; echo "$STUB_WARN" >&2; exit "$r" ;; esac
case "$1:${STUB_LOCKOUT:-}" in
    gen:?*) bash "$RACE_WT" "$@"; r=$?; e="$(readlink "/proc/$$/fd/2")"; rm -f "$e"; mkdir "$e"; exit "$r" ;;
esac
[ "$1" != rotate ] || printf -- '%s\n' "$RACE_BULLET" >> "$2"
exec bash "$RACE_WT" "$@"
EOS
export RACE_WT="$WT"
rbfix native tok-span; recmint >/dev/null
tmid="$(bash "$WT" rotate "$RLEG" --to DEMO-mid-chief 2>/dev/null)"
o="$(RACE_BULLET="- 10:06 SUCCESSION accepted: DEMO-mid-chief replaces $RBC" HIMMEL_BUS_NAME="" bash "$RACE/handover/chief-kit/relay-batch.sh" "$RDOC" --successor "$SUCC" --fresh N1 2>&1)"
pending_check RB6 2 3
tnew="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "RB6: a handshake landing before the rotate is re-read: the quoted current is the confirmed one" "$tmid $tnew" "$(quoted "$o")"

rbfix native @record; recmint >/dev/null
RLEG2="$RDIR/DEMO-61-N2-rec.md"; : > "$RLEG2"; census "$RSTEM" DEMO-61-N2-rec
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nworkers: `N1:@record:lock1:11` `N2:@record:lock2:22`\nqueue: none\n\n## Results\n' > "$RDOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N1","lane":"native"},{"doc":"%s","label":"N2","lane":"native"}]}\n' "$RLEG" "$RLEG2" > "${RDOC%.md}.fleet.json"
for wrc in 96 6; do
    o="$(STUB_RC=$wrc STUB_ERR="worker-token.sh: stub refusal $wrc - refusing" HIMMEL_BUS_NAME="$RBC" bash "$RACE/handover/chief-kit/relay-batch.sh" "$RDOC" --successor "$SUCC" 2>&1)"
    check "RB7: exit $wrc on a valid record: every row names rc=$wrc and worker-token's reason" "2" "$(cnt "$o" "^UNRESOLVED N[12] (token record unreadable: rc=$wrc worker-token.sh: stub refusal $wrc - refusing) — relay by hand$")"
    check "RB7: exit $wrc: nothing is sent" "0 RELAYED 0 of 2" "$(cnt "$o" '^SENDMESSAGE\|^BUS-RELAY') $(printf '%s\n' "$o" | grep '^RELAYED')"
done
rbfix native NONCE-UNKNOWN; t1="$(recmint)"
o="$(STUB_WARN="worker-token: a late warning" HIMMEL_BUS_NAME="" bash "$RACE/handover/chief-kit/relay-batch.sh" "$RDOC" --successor "$SUCC" 2>&1)"
check "RB9: a stderr line after the token never replaces the quoted token" "$t1" "$(quoted "$o")"
rbfix native tok-span; recmint >/dev/null
o="$(STUB_LOCKOUT=1 HIMMEL_BUS_NAME="" bash "$RACE/handover/chief-kit/relay-batch.sh" "$RDOC" --successor "$SUCC" 2>&1)"
check "RB9b: a record read whose stderr cannot be captured is unreadable, never a span fallback" "1 0" "$(cnt "$o" '^UNRESOLVED N1 (token record unreadable: rc=- cannot write ') $(cnt "$o" '^SENDMESSAGE')"

rbfix native tok-span; t1="$(recmint)"
# shellcheck disable=SC2016  # the backticks are literal token delimiters
printf '> **RETASK:** your nonce is `A-N1-0badc0de`.\n' >> "$RLEG"
census
o="$(rbrun "")"
# shellcheck disable=SC2016  # the backticks are literal token delimiters
hand="$(printf '%s\n' "$o" | sed -n 's/^UNRESOLVED N1 (candidates: .*relay by hand, quoting `\([^`]*\)`$/\1/p')"
check "RB8: an unreachable worker's hand-relay line quotes the record's current token" "$t1" "$hand"
printf -- '- 10:07 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
check "RB8: after the hand relay the record's current token equals the token the worker quoted back" "$hand" "$(bash "$WT" current "$RLEG" 2>/dev/null)"
census "$RSTEM"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
o="$(rbrun "")"
check "RB8: a worker missing from Live state is relayed by hand quoting the record's current token" "1" "$(cnt "$o" "^NOT-IN-LIVE-STATE N1 .*if it is live, quoting \`$t1\`$")"

rbfix native tok-span; t1="$(recmint)"
o="$(rbrun "$RBC")"
check "RB3c: with nothing pending a bus identity sends the bus record as before" "1" "$(cnt "$o" '^BUS-RELAY N1 ok$')"
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"; : > "$WORK/bus.log"
o="$(rbrun "$RBC")"
check "RB3: a pending rotation is re-offered by SendMessage, current and pending" "$t1 $t2" "$(quoted "$o")"
check "RB3: with no bus record" "" "$(cat "$WORK/bus.log")"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
: > "$WORK/bus.log"
o="$(rbrun "$RBC")"
check "RB3b: the off-Live-state path re-offers it too" "$t1 $t2" "$(quoted "$o")"
check "RB3b: with no bus record" "" "$(cat "$WORK/bus.log")"
check "RB3b: and counts it relayed" "1" "$(cnt "$o" '^RELAYED 1 of 1$')"
rbfix native tok-span; recmint >/dev/null; census
o="$(rbrun "" --fresh N1)"
check "RB3d: an unresolved worker is UNRESOLVED" "1" "$(cnt "$o" '^UNRESOLVED N1 ')"
check "RB3d: and its token is not rotated" "current=1 pending=-:- state=ok" "$(bash "$WT" gen "$RLEG" 2>/dev/null)"
# shellcheck disable=SC2016  # the backticks are literal token delimiters
brief_doc() { printf '# worker\n\n> **RETASK:** your nonce is `%s`.\n\n## Results\n\n- 10:00 LIVE - x\n' "$1" > "$RLEG"; }
HELD=B-N1-6e1025de
rbfix native tok-span; recmint >/dev/null; brief_doc "$HELD"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
o="$(rbrun "$RBC")"
pending_check RB10 1 2
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "RB10: GA to GB, off Live state, brief token unknown to the record: the SendMessage quotes the held token and a fresh one" "$HELD $t2" "$(quoted "$o")"
check "RB10: no token-free bus record is sent" "" "$(cat "$WORK/bus.log")"
check "RB10: the worker counts as relayed" "1" "$(cnt "$o" '^RELAYED 1 of 1$')"
printf -- '- 10:07 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
check "RB10: after the quote-back the record's current token is the one the worker adopted" "$t2" "$(bash "$WT" current "$RLEG" 2>/dev/null)"
rbfix native tok-span; recmint >/dev/null; brief_doc "$HELD"
o="$(rbrun "")"
pending_check RB10b 1 2
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "RB10b: in Live state, brief token unknown to the record: held and fresh are quoted" "$HELD $t2" "$(quoted "$o")"
rbfix claudex tok-span; recmint >/dev/null; brief_doc "$HELD"
o="$(rbrun "")"
pending_check RB10c 1 2
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "RB10c: a claudex worker's inbox relay carries the held token" "1" "$(grep -c -- "--token $HELD --doc $RLEG" "$WORK/send.log")"
check "RB10c: and the fresh token, minted for the successor" "1 A-N1" "$(grep -F -- "--token $HELD --doc $RLEG" "$WORK/send.log" | grep -cF -- "Your fresh token \`$t2\`:") $(printf '%s\n' "$t2" | cut -d- -f1,2)"
rbfix native tok-span; recmint >/dev/null; brief_doc "$HELD"
printf -- '- 10:03 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
o="$(rbrun "$RBC")"
check "RB10f: a refused fresh offer is printed and the relay quotes the held token alone" "$HELD|1" "$(quoted "$o")|$(cnt "$o" '^FRESH-REFUSED N1 ')"
check "RB10f: and sends no token-free bus record" "" "$(cat "$WORK/bus.log")"
rbfix native tok-span; recmint >/dev/null; brief_doc "$HELD"
printf -- '- 10:03 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
o="$(rbrun "$RBC")"
check "RB10g: off Live state, a refused fresh offer is printed and the relay quotes the held token alone" "$HELD|1" "$(quoted "$o")|$(cnt "$o" '^FRESH-REFUSED N1 ')"
check "RB10g: and sends no token-free bus record" "" "$(cat "$WORK/bus.log")"
rbfix claudex tok-span; recmint >/dev/null; brief_doc "$HELD"
printf -- '- 10:03 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
o="$(rbrun "" --fresh N1)"
check "RB10j: a claudex worker off Live state whose --fresh offer is refused still gets the held token by inbox" "1|0|1" "$(grep -c -- "--token $HELD --doc $RLEG" "$WORK/send.log")|$(cnt "$o" '^NOT-IN-LIVE-STATE')|$(cnt "$o" '^FRESH-REFUSED N1 ')"
rbfix native tok-span; recmint >/dev/null; brief_doc "$HELD"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
o="$(rbrun "$RBC" --fresh N1)"
pending_check RB10h 1 2
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
check "RB10h: off Live state with --fresh, brief token unknown to the record: held and fresh are quoted" "$HELD $t2" "$(quoted "$o")"
rbfix native tok-span; recmint >/dev/null; brief_doc "$HELD"
printf '# chief\n\n## Live state\n\nworkers: none\nqueue: none\n\n## Results\n' > "$RDOC"
t2="$(bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
o="$(rbrun "$RBC")"
check "RB10i: off Live state with a rotation already pending, brief token unknown to the record: held and pending are quoted" "$HELD $t2" "$(quoted "$o")"
rbfix native tok-span; t1="$(recmint)"; brief_doc "$t1"
o="$(rbrun "")"
check "RB10d: a brief token the record minted is quoted alone, nothing rotated" "$t1|current=1 pending=-:- state=ok" "$(quoted "$o")|$(bash "$WT" gen "$RLEG" 2>/dev/null)"
rbfix native tok-span; recmint >/dev/null; brief_doc "$HELD"
t2="$(bash "$WT" rotate "$RLEG" --to "$RBC" 2>/dev/null)"
printf -- '- 10:05 SUCCESSION accepted: %s replaces %s\n' "$RBC" DEMO-nextleg-2026-11-27Z-chief >> "$RLEG"
o="$(rbrun "")"
check "RB10e: a worker that adopted a rotation (current 2) is quoted the record token alone, nothing rotated" "$t2|current=2 pending=-:- state=ok" "$(quoted "$o")|$(bash "$WT" gen "$RLEG" 2>/dev/null)"
printf '%s\n' "$LOGBUS" > "$BUS"
census DEMO-1-N7-alpha DEMO-2-N8-beta
# the claudex bus record follows its own inbox relay at once, not after the whole loop
ORDER="$WORK/order.log"; : > "$ORDER"
OSEND="$WORK/osend.sh"; OBUS="$WORK/obus.sh"
# shellcheck disable=SC2016  # $1 expands in the stub, not here
printf '#!/usr/bin/env bash\nprintf "inbox %%s\\n" "$1" >> "%s"\n' "$ORDER" > "$OSEND"
# shellcheck disable=SC2016  # $2 expands in the stub, not here
printf '#!/usr/bin/env bash\nprintf "bus %%s\\n" "$2" >> "%s"\n' "$ORDER" > "$OBUS"
chmod +x "$OBUS"
LEGQ1="$WORK/DEMO-20-N70-cdxa-2026-10-27.md"; LEGQ2="$WORK/DEMO-21-N71-cdxb-2026-10-27.md"; : > "$LEGQ1"; : > "$LEGQ2"
DOC12="$WORK/DEMO-nextleg-2026-10-27A-chief.md"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nlegs: `N70:tok-a:l:1` `N71:tok-b:l:2`\nqueue: none\n\n## Results\n' > "$DOC12"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N70","lane":"claudex"},{"doc":"%s","label":"N71","lane":"claudex"}]}\n' "$LEGQ1" "$LEGQ2" > "${DOC12%.md}.fleet.json"
INBOX_SEND="$OSEND" RELAY_BATCH_BUS="$OBUS" HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-27A-chief bash "$RB" "$DOC12" --successor S9 >/dev/null 2>&1
check "a claudex bus record is sent right after its inbox relay, before the next worker" "inbox DEMO-20-N70-cdxa-2026-10-27 bus DEMO-20-N70-cdxa-2026-10-27 inbox DEMO-21-N71-cdxb-2026-10-27 bus DEMO-21-N71-cdxb-2026-10-27" "$(tr '\n' ' ' < "$ORDER" | sed 's/ $//')"
# a stalled bus store spends the shared deadline once: later notices are skipped, not each given a second
: > "$ORDER"
OSLOW="$WORK/oslow.sh"
# shellcheck disable=SC2016  # $2 expands in the stub, not here
printf '#!/usr/bin/env bash\nprintf "bus %%s\\n" "$2" >> "%s"\nsleep 5\n' "$ORDER" > "$OSLOW"
chmod +x "$OSLOW"
outslow="$(INBOX_SEND="$OSEND" RELAY_BATCH_BUS="$OSLOW" RELAY_BATCH_BUS_TIMEOUT=1 HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-27A-chief bash "$RB" "$DOC12" --successor S9 2>&1)"
check "a spent bus deadline skips the later notices" "1" "$(grep -c '^bus ' "$ORDER")"
check "a skipped notice is reported" "1" "$(printf '%s\n' "$outslow" | grep -c '^BUS-RELAY-FAIL N71 (bus deadline spent)')"
# a run disarms the chief's relay-on-live marker for its successor, so a hand or --fresh run and the waiter never relay twice
ROL="$BRIDGE_ROOT/consoles/DEMO-nextleg-2026-10-08A-chief.md.relay-on-live"
mkdir -p "$BRIDGE_ROOT/consoles"
printf 'DEMO-nextleg-2026-10-08B-chief\n%s\n' "$WORK/DEMO-nextleg-2026-10-08B-chief.md" > "$ROL"
bash "$RB" "$DOC" --successor DEMO-nextleg-2026-10-08B-chief >/dev/null 2>&1
check "a run for the marker's successor removes the relay-on-live marker" "no" "$([ -f "$ROL" ] && echo yes || echo no)"
printf 'DEMO-nextleg-2026-10-08B-chief\n%s\n' "$WORK/DEMO-nextleg-2026-10-08B-chief.md" > "$ROL"
bash "$RB" "$DOC" --successor DEMO-nextleg-2026-10-08C-chief >/dev/null 2>&1
check "a run for another successor leaves the marker armed" "yes" "$([ -f "$ROL" ] && echo yes || echo no)"
rm -f "$ROL"
check "a run with no marker still succeeds" "0" "$(bash "$RB" "$DOC" --successor DEMO-nextleg-2026-10-08B-chief >/dev/null 2>&1; echo $?)"

# M1a: `workers:` / `.workers` first, the pre-rename `legs:` / `.legs` still read,
# `workers:` wins when both lines exist, HIMMEL_LEGACY_NAMES=0 drops the old spelling.
mk8204() { # <doc> <Live state line key> <manifest array key>
    # shellcheck disable=SC2016
    printf '# chief\n\n## Live state\n\n%s: `N7:tok-seven:lock7:11` `N8:tok-eight:lock8:22`\nqueue: none\nlast GO: none\n\n## Results\n' "$2" > "$1"
    printf '{"schema":1,"%s":[{"doc":"%s","label":"N7","added":"x","lane":"native"},{"doc":"%s","label":"N8","added":"x","lane":"claudex"}]}\n' "$3" "$LEG1" "$LEG2" > "${1%.md}.fleet.json"
}
rb8204() { : > "$WORK/send.log"; : > "$WORK/bus.log"; : > "$WORK/bus.body"; HIMMEL_LEGACY_NAMES="$2" bash "$RB" "$1" --successor DEMO-nextleg-2026-10-08B-chief --claudex N8 2>&1 | sed -E 's/2026-10-08[NOPQR]-chief/2026-10-08X-chief/g'; }
D_NEW="$WORK/DEMO-nextleg-2026-10-08N-chief.md"; mk8204 "$D_NEW" workers workers
D_OLD="$WORK/DEMO-nextleg-2026-10-08O-chief.md"; mk8204 "$D_OLD" legs legs
D_MIX1="$WORK/DEMO-nextleg-2026-10-08P-chief.md"; mk8204 "$D_MIX1" legs workers
D_MIX2="$WORK/DEMO-nextleg-2026-10-08Q-chief.md"; mk8204 "$D_MIX2" workers legs
new8204="$(rb8204 "$D_NEW" 1)"
check "a workers: doc over a workers manifest relays both workers" "1" "$(printf '%s\n' "$new8204" | grep -c '^RELAYED 2 of 2$')"
check "an old legs: doc over a legs manifest prints the same as its workers twin" "$new8204" "$(rb8204 "$D_OLD" 1)"
check "an old legs: doc over a workers manifest prints the same" "$new8204" "$(rb8204 "$D_MIX1" 1)"
check "a workers: doc over an old legs manifest prints the same" "$new8204" "$(rb8204 "$D_MIX2" 1)"
D_BOTH="$WORK/DEMO-nextleg-2026-10-08R-chief.md"; mk8204 "$D_BOTH" workers workers
# shellcheck disable=SC2016
printf '# chief\n\n## Live state\n\nlegs: `N99:tok-old:lock9:1`\nworkers: `N7:tok-seven:lock7:11` `N8:tok-eight:lock8:22`\n\n## Results\n' > "$D_BOTH"
check "a doc with both lines relays the workers: ones (it wins)" "$new8204" "$(rb8204 "$D_BOTH" 1)"
check "with HIMMEL_LEGACY_NAMES=0 a workers: doc over a workers manifest still relays" "$new8204" "$(rb8204 "$D_NEW" 0)"
off_old="$(rb8204 "$D_OLD" 0)"
check "with HIMMEL_LEGACY_NAMES=0 an old legs: doc names no workers" "1" "$(printf '%s\n' "$off_old" | grep -c 'no worker entries')"
check "with HIMMEL_LEGACY_NAMES=0 an old legs: doc relays nobody" "0" "$(printf '%s\n' "$off_old" | grep -c '^SENDMESSAGE\|^SENT-INBOX\|^BUS-RELAY ')"
off_mix2="$(rb8204 "$D_MIX2" 0)"
check "with HIMMEL_LEGACY_NAMES=0 an old legs manifest sends nothing (the claudex set cannot be checked)" "1" "$(printf '%s\n' "$off_mix2" | grep -c "disagrees with the fleet manifest.*nothing sent")"

# A predecessor with a successor receives neither inbox nor bus relays, even while BLOCKED.
PDOC="$WORK/DEMO-nextleg-2026-10-28A-chief.md"
PWORK="$WORK/DEMO-30-N80-old-2026-10-28.md"
SWORK="$WORK/DEMO-30-N80b-old-2026-10-28-RESUME.md"
printf '# worker\n\n## Results\n\n- 10:05 LIVE - resumed\n' > "$SWORK"
printf '# worker\n\n## Results\n\n- 10:00 BLOCKED - context hand-off to %s\n' "$SWORK" > "$PWORK"
# shellcheck disable=SC2016  # fixture Live state delimiters
printf '# chief\n\n## Live state\nworkers: `N80:fixture-old:lock:80`\n\n## Results\n' > "$PDOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N80","lane":"claudex"}]}\n' "$PWORK" > "${PDOC%.md}.fleet.json"
QL="$HERE/../queue-lock.sh"
export HANDOVER_DIR="$WORK/handover-root"; mkdir -p "$HANDOVER_DIR"
# The predecessor's window is live (its session is named by its doc stem) and the bus identity is set,
# so a relay to it would show in both logs.
census DEMO-30-N80-old-2026-10-28
export HIMMEL_BUS_NAME=DEMO-nextleg-2026-10-28A-chief
: > "$WORK/send.log"; : > "$WORK/bus.log"
outp="$(bash "$RB" "$PDOC" --successor S10 2>&1)"; rcp=$?
check "a predecessor relay run succeeds" "0" "$rcp"
check "a replaced claudex worker gets no inbox relay" "" "$(cat "$WORK/send.log")"
check "a replaced worker gets no bus relay" "" "$(cat "$WORK/bus.log")"
check "the relay tally excludes the predecessor" "1" "$(printf '%s\n' "$outp" | grep -c '^RELAYED 0 of 0$')"

# A hand-off bullet on a doc whose lock is still held is a live session, so it is still relayed.
acq_out="$(bash "$QL" acquire "$PWORK" "relay-test-holder" 2>&1)"
# shellcheck disable=SC2016  # literal token delimiters
token="$(printf '%s' "$acq_out" | sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p')"
check "setup: the hand-off doc lock is acquired" "yes" "$([ -n "$token" ] && echo yes)"
check "setup: the hand-off doc lock is held" "held" "$(bash "$QL" status "$PWORK" >/dev/null 2>&1 && echo free || echo held)"
: > "$WORK/send.log"; : > "$WORK/bus.log"
outh="$(bash "$RB" "$PDOC" --successor S10 2>&1)"; rch=$?
check "a held-lock hand-off doc relay run succeeds" "0" "$rch"
check "a hand-off doc with its lock held is still relayed" "1" "$(printf '%s\n' "$outh" | grep -c '^SENT-INBOX N80')"
check "and it counts in the tally" "0" "$(printf '%s\n' "$outh" | grep -c '^RELAYED 0 of 0$')"
[ -z "$token" ] || bash "$QL" release "$PWORK" "$token" >/dev/null 2>&1

# An equal-label resume doc names the same live session as its predecessor: the predecessor's lock is
# free and the resume doc holds its own, yet the shared session must still get its relay.
EWORK="$WORK/DEMO-30-N82-old-2026-10-28.md"
ERES="$WORK/DEMO-30-N82-old-2026-10-28-RESUME.md"
printf '# worker\n\n## Results\n' > "$ERES"
printf '# worker\n\n## Results\n\n- 10:00 BLOCKED - context hand-off to %s\n' "$ERES" > "$EWORK"
# shellcheck disable=SC2016  # fixture Live state delimiters
printf '# chief\n\n## Live state\nworkers: `N82:fixture-eq:lock:82`\n\n## Results\n' > "$PDOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N82","lane":"claudex"}]}\n' "$EWORK" > "${PDOC%.md}.fleet.json"
acq_out="$(bash "$QL" acquire "$ERES" "relay-test-holder" 2>&1)"
# shellcheck disable=SC2016  # literal token delimiters
token="$(printf '%s' "$acq_out" | sed -n 's/.*release-token: `\([^`]*\)`.*/\1/p')"
check "setup: the resume doc lock is acquired" "yes" "$([ -n "$token" ] && echo yes)"
census DEMO-30-N82-old-2026-10-28
: > "$WORK/send.log"; : > "$WORK/bus.log"
oute="$(bash "$RB" "$PDOC" --successor S10 2>&1)"; rce=$?
check "an equal-label resume relay run succeeds" "0" "$rce"
check "an equal-label resume keeps the shared session in the relay" "1" "$(printf '%s\n' "$oute" | grep -c '^SENT-INBOX N82')"
[ -z "$token" ] || bash "$QL" release "$ERES" "$token" >/dev/null 2>&1

# A worker relaunched under a lettered label (doc N90, session N90b) is the same worker: with no exact
# match the lettered session is resolved; two lettered sessions stay UNRESOLVED, and an exact match wins.
LWORK="$WORK/DEMO-40-N90-lett-2026-10-28.md"
: > "$LWORK"
# shellcheck disable=SC2016  # fixture Live state delimiters
printf '# chief\n\n## Live state\nworkers: `N90:fixture-lt:lock:90`\n\n## Results\n' > "$PDOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N90","lane":"native"}]}\n' "$LWORK" > "${PDOC%.md}.fleet.json"
census DEMO-40-N90b-lett-2026-10-28 DEMO-41-N90b-other-2026-10-28 DEMO-40-N900b-lett-2026-10-28
outl="$(: > "$WORK/bus.log"; bash "$RB" "$PDOC" --successor S10 2>&1)"
check "a lettered relaunch session is resolved" "send DEMO-40-N90b-lett-2026-10-28" "$(cat "$WORK/bus.log")"
census DEMO-40-N90b-lett-2026-10-28 DEMO-40-N90c-lett
outl="$(bash "$RB" "$PDOC" --successor S10 2>&1)"
check "two lettered sessions stay UNRESOLVED" "1" "$(printf '%s\n' "$outl" | grep -c '^UNRESOLVED N90')"
census DEMO-40-N90b-lett-2026-10-28 DEMO-40-N90-lett-2026-10-28
outl="$(: > "$WORK/bus.log"; bash "$RB" "$PDOC" --successor S10 2>&1)"
check "an exact session match wins over a lettered one" "send DEMO-40-N90-lett-2026-10-28" "$(cat "$WORK/bus.log")"

census DEMO-40-N90-lett-2026-10-28
printf '{"schema":1,"workers":[]}\n' > "${PDOC%.md}.fleet.json"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N90","lane":"native"}]}\n' "$LWORK" > "${PDOC%.md}.fleet.moved.json"
outm="$(: > "$WORK/bus.log"; bash "$RB" "$PDOC" --successor S10 2>&1)"
check "a moved row is still relayed" "send DEMO-40-N90-lett-2026-10-28" "$(cat "$WORK/bus.log")"
check "a moved row counts in the tally" "1" "$(printf '%s\n' "$outm" | grep -c '^RELAYED 1 of 1$')"
rm -f "${PDOC%.md}.fleet.moved.json"

KEY=HIMMEL
unset RELAY_BATCH_T3_WAITING RELAY_BATCH_T3_BUDGET WAITING_THREADS_LIST WAITING_THREADS_PROJECT T3_SEND_BIN T3_SEND_PROJECT
TDOC="$WORK/DEMO-nextleg-2026-10-08T-chief.md"
# shellcheck disable=SC2016  # the backticks are literal Live state markers
printf '# chief\n\n## Live state\n\nworkers: `N7:tok-seven:lock7:11`\nqueue: none\n\n## Results\n' > "$TDOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N7","lane":"native"}]}\n' "$LEG1" > "${TDOC%.md}.fleet.json"
census DEMO-1-N7-alpha
TW="$WORK/tw-stub.sh"
cat > "$TW" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "$WORK/tw.calls"
[ ! -f "$WORK/tw.err" ] || cat "$WORK/tw.err" >&2
[ ! -f "$WORK/tw.out" ] || cat "$WORK/tw.out"
[ ! -f "$WORK/tw.sleep" ] || exec sleep "\$(cat "$WORK/tw.sleep")"
exit "\$(cat "$WORK/tw.rc" 2>/dev/null || echo 0)"
EOF
tw_reset() { rm -f "$WORK/tw.calls" "$WORK/tw.err" "$WORK/tw.out" "$WORK/tw.sleep" "$WORK/tw.rc"; }
last_line() { printf '%s\n' "$1" | tail -n 1; }
export RELAY_BATCH_T3_TIMEOUT=3
tw_reset
outbase="$(RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
BASE_LAST="$(last_line "$outbase")"
check "a run with no waiting thread ends with the plain tally" "RELAYED 1 of 1" "$BASE_LAST"

printf '%s\t%s\t%s\t%s\n' "$KEY-901" "019e:aa:1" "run:thread:019e:aa:1:ordinal:2" "2026-11-28T10:00:00Z" > "$WORK/tw.out"
printf '%s\t%s\t%s\t%s\n' "$KEY-902" "019e:bb:2" "run:thread:019e:bb:2:ordinal:1" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$WORK/tw.out"
outr1="$(RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R1) two rows, one of them a second old, are named in the last line" "$BASE_LAST t3-waiting=$KEY-901@019e:aa:1,$KEY-902@019e:bb:2" "$(last_line "$outr1")"
suffix="$(last_line "$outr1" | sed 's/.* t3-waiting=//')"
check "(R1) each pair splits at its one @" "$KEY-901 019e:aa:1|$KEY-902 019e:bb:2" "$(printf '%s\n' "$suffix" | tr ',' '\n' | sed 's/@/ /' | paste -sd'|' -)"
check "(R1) the helper was given --doc" "--doc $TDOC" "$(head -n 1 "$WORK/tw.calls")"

tw_reset
outr2="$(RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R2) a helper that prints nothing: the plain tally" "$BASE_LAST" "$(last_line "$outr2")"
echo 3 > "$WORK/tw.rc"
outr2b="$(RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R2) exit 3: the plain tally and no unread line" "$BASE_LAST|0" "$(last_line "$outr2b")|$(printf '%s\n' "$outr2b" | grep -c '^T3-WAITING-UNREAD')"
echo 4 > "$WORK/tw.rc"; printf 'off bucket=x project=y\n' > "$WORK/tw.out"
outr2c="$(RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R2) exit 4: the plain tally, no unread line and no off line" "$BASE_LAST|0|0" "$(last_line "$outr2c")|$(printf '%s\n' "$outr2c" | grep -c '^T3-WAITING-UNREAD')|$(printf '%s\n' "$outr2c" | grep -c '^off bucket')"

tw_reset
echo 2 > "$WORK/tw.rc"; printf 'SECRETTITLE on stderr\n' > "$WORK/tw.err"; printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 2026-11-28T10:00:00Z > "$WORK/tw.out"
outr3="$(RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R3) exit 2: the unread line comes just before the plain tally" "T3-WAITING-UNREAD rc=2|$BASE_LAST" "$(printf '%s\n' "$outr3" | tail -n 2 | paste -sd'|' -)"
check "(R3) no title text and no discarded row in the output" "0" "$(printf '%s\n' "$outr3" | grep -c 'SECRETTITLE\|run:a:1')"

tw_reset
printf '%s\t%s\t%s\t%s\n' "$KEY-901" a run:a:1 2026-11-28T10:00:00Z > "$WORK/tw.out"; echo 6 > "$WORK/tw.sleep"
outr4="$(RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R4) a helper that prints a row then outlasts the timeout: unread rc=124 and no suffix" "T3-WAITING-UNREAD rc=124|$BASE_LAST" "$(printf '%s\n' "$outr4" | tail -n 2 | paste -sd'|' -)"

tw_reset
outr5="$(RELAY_BATCH_T3_BUDGET=1 RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R5) a spent budget never runs the helper and reports rc=124" "no|T3-WAITING-UNREAD rc=124|$BASE_LAST" "$([ -e "$WORK/tw.calls" ] && echo yes || echo no)|$(printf '%s\n' "$outr5" | tail -n 2 | paste -sd'|' -)"
RELAY_BATCH_T3_WAITING="$TW" bash "$RB" "$TDOC" --successor S11 >/dev/null 2>&1
check "(R5 control) with the default budget the same helper runs" "yes" "$([ -e "$WORK/tw.calls" ] && echo yes || echo no)"

mkdir -p "$WORK/sentinel" "$WORK/rb6/himmel"
printf '#!/usr/bin/env bash\ntouch "%s/sentinel/called"\nexit 1\n' "$WORK" > "$WORK/sentinel/t3"; chmod +x "$WORK/sentinel/t3"
outr6="$(T3_SEND_BIN="$WORK/sentinel/t3" bash "$RB" "$TDOC" --successor S11 2>&1)"
check "(R6) the real helper, a bucket that is not the project's: the plain tally, no unread line, no T3 call" "$BASE_LAST|0|no" "$(last_line "$outr6")|$(printf '%s\n' "$outr6" | grep -c '^T3-WAITING-UNREAD')|$([ -e "$WORK/sentinel/called" ] && echo yes || echo no)"
HDOC="$WORK/rb6/himmel/chief.md"
cp "$TDOC" "$HDOC"
printf '{"schema":1,"workers":[{"doc":"%s","label":"N7","lane":"native"}]}\n' "$LEG1" > "${HDOC%.md}.fleet.json"
WAITING_THREADS_PROJECT='echo /x/himmel' T3_SEND_BIN="$WORK/sentinel/t3" bash "$RB" "$HDOC" --successor S11 >/dev/null 2>&1
check "(R6 control) a bucket named like the project reaches the T3 call" "yes" "$([ -e "$WORK/sentinel/called" ] && echo yes || echo no)"
unset RELAY_BATCH_T3_TIMEOUT

ROOT11="$HANDOVER_DIR"
OTHER11="$WORK/other-root"; mkdir -p "$OTHER11"
# shellcheck source=scripts/lib/go-gate.sh
. "$HERE/../../lib/go-gate.sh"
v1row11() {
    local k; k="$(go_msg_mac himmel-retask-keyid-v1 -)" || return 1
    jq -cn --arg s "$RSTEM" --arg k "${k:0:8}" --argjson g "$1" --arg kind "$2" --arg to "$3" \
        '{v:1,stem:$s,gen:$g,event:"mint",kind:$kind,prefix:"A-N1",to:$to,keyid:$k}'
}
for lane11 in native claudex; do
    for fresh11 in no yes; do
        rbfix "$lane11" @record; t1="$(recmint)"
        args11=(); [ "$fresh11" = no ] || args11=(--fresh N1)
        o="$(HANDOVER_DIR="$OTHER11" rbrun "" "${args11[@]}")"; rc=$?
        check "RB11: $lane11 fresh=$fresh11 relay succeeds under another root" 0 "$rc"
        expected11="$t1"; current11="$t1"
        if [ "$fresh11" = yes ]; then
            pending_check "RB11 $lane11" 1 2
            current11="$(HANDOVER_DIR="$OTHER11" bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
            check "RB11: $lane11 offers a nonempty fresh token" yes "$([ -n "$current11" ] && echo yes)"
            expected11="$t1 $current11"
        fi
        if [ "$lane11" = native ]; then
            check "RB11: native fresh=$fresh11 quotes held and offered tokens" "$expected11" "$(quoted "$o")"
        else
            check "RB11: claudex fresh=$fresh11 authenticates with held token" 1 "$(grep -c -- "--token $t1 --doc $RLEG" "$WORK/send.log")"
            [ "$fresh11" = no ] || check "RB11: claudex includes offered token in the authenticated send" 1 "$(grep -F -- "--token $t1 --doc $RLEG" "$WORK/send.log" | grep -cF -- "Your fresh token \`$current11\`:")"
        fi
        printf -- '- 10:05 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
        for root11 in "$ROOT11" "$OTHER11"; do check "RB11: $lane11 fresh=$fresh11 quote-back equals current under $root11" "$current11" "$(HANDOVER_DIR="$root11" bash "$WT" current "$RLEG" 2>/dev/null)"; done
        check "RB11: $lane11 fresh=$fresh11 quote-back equals unset current" "$current11" "$(unset HANDOVER_DIR; bash "$WT" current "$RLEG" 2>/dev/null)"
    done
done
for lane11 in native claudex; do
    rbfix "$lane11" @record; recmint >/dev/null
    v1row11 1 dispatch - > "$(find "$RDIR" -name '*.jsonl')"
    h11="$(go_msg_mac himmel-retask-v1 "${RDIR#"$ROOT11"/}/$RSTEM|1")"; t1="A-N1-${h11:0:8}"
    brief_doc "$t1"
    o="$(HANDOVER_DIR="$OTHER11" rbrun "" --fresh N1)"
    pending_check "RB11 healed $lane11" 1 2
    t2="$(HANDOVER_DIR="$OTHER11" bash "$WT" rotate "$RLEG" --to "$SUCC" 2>/dev/null)"
    check "RB11: healed $lane11 offers a nonempty fresh token" yes "$([ -n "$t2" ] && echo yes)"
    if [ "$lane11" = native ]; then check "RB11: v1 held_unknown quotes held and fresh" "$t1 $t2" "$(quoted "$o")"
    else
        check "RB11: v1 claudex held_unknown authenticates with held token" 1 "$(grep -c -- "--token $t1 --doc $RLEG" "$WORK/send.log")"
        check "RB11: v1 claudex authenticated inbox send carries the fresh token" 1 "$(grep -F -- "--token $t1 --doc $RLEG" "$WORK/send.log" | grep -cF -- "Your fresh token \`$t2\`:")"
    fi
    printf -- '- 10:05 SUCCESSION accepted: %s replaces %s\n' "$SUCC" "$RBC" >> "$RLEG"
    for root11 in "$ROOT11" "$OTHER11"; do check "RB11: healed $lane11 current under $root11" "$t2" "$(HANDOVER_DIR="$root11" bash "$WT" current "$RLEG" 2>/dev/null)"; done
    check "RB11: healed $lane11 unset current" "$t2" "$(unset HANDOVER_DIR; bash "$WT" current "$RLEG" 2>/dev/null)"
done
for console11 in "$ROOT11" "$OTHER11"; do
    rbfix native @record; recmint >/dev/null
    v1row11 1 dispatch - > "$(find "$RDIR" -name '*.jsonl')"
    v1row11 2 rotate previous-chief >> "$(find "$RDIR" -name '*.jsonl')"
    h11="$(go_msg_mac himmel-retask-v1 "${RDIR#"$ROOT11"/}/$RSTEM|2")"; held11="A-N1-${h11:0:8}"
    brief_doc "$held11"
    printf -- '- 10:00 SUCCESSION accepted: previous-chief replaces X\n' >> "$RLEG"
    o="$(HANDOVER_DIR="$console11" rbrun "" --fresh N1)"
    pending_check 'RB11 legacy generation 2' 2 3
    quoted11="$(quoted "$o")"; auth11="${quoted11%% *}"
    if [ "$console11" = "$ROOT11" ]; then
        check "RB11: v1 gen2 issuing form quotes held token" "$held11" "$auth11"
        fresh11="${quoted11##* }"
        printf -- '- 10:05 SUCCESSION accepted: %s replaces previous-chief\n' "$SUCC" >> "$RLEG"
        check "RB11: v1 gen2 heals after authenticated relay" "$fresh11" "$(HANDOVER_DIR="$OTHER11" bash "$WT" current "$RLEG" 2>/dev/null)"
    else
        check "RB11: v1 gen2 under another form still differs from held token" yes "$([ -n "$auth11" ] && [ "$auth11" != "$held11" ] && echo yes)"
    fi
done

if [ "$fails" -eq 0 ]; then echo "ALL PASS"; else echo "$fails FAILED"; exit 1; fi
