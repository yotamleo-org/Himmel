#!/usr/bin/env bash
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
OWE="${OWE_SH:-$HERE/owe.sh}"

fails=0
pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; fails=$((fails + 1)); }
check() { if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (got '$2', want '$3')"; fi; }
contains() { case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (no '$3' in '$2')" ;; esac; }
lacks() { case "$2" in *"$3"*) fail "$1 ('$3' in '$2')" ;; *) pass "$1" ;; esac; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/owe-test.XXXXXX")" || { echo "mktemp -d failed" >&2; exit 1; }
trap 'rm -rf "$WORK"' EXIT
B="$WORK/bucket"; mkdir -p "$B"
F="$B/owed.jsonl"
NOW=1800000000
export OWE_NOW_EPOCH=$NOW
SHA="$(git -C "$HERE" rev-parse HEAD)"

out="$(bash "$OWE" add --bucket "$B" --chief Z --kind ticket --text 'file the fold bug' 2>&1)"; rc=$?
check "add ticket exits 0" "$rc" "0"
check "add prints the new id" "$out" "o1"
check "one row written" "$(wc -l < "$F" | tr -d ' ')" "1"
check "row kind" "$(jq -r .kind "$F")" "ticket"
check "row chief" "$(jq -r .chief "$F")" "Z"
check "row text" "$(jq -r .text "$F")" "file the fold bug"
check "ticket row has no key" "$(jq -r '.key // "none"' "$F")" "none"
check "row ts is UTC ISO" "$(jq -r .ts "$F")" "2027-01-15T08:00:00Z"
check "row epoch" "$(jq -r .epoch "$F")" "$NOW"

bash "$OWE" add --bucket "$B" --chief Z --kind bogus --text x >/dev/null 2>&1; rc=$?
check "an unknown kind exits 2" "$rc" "2"
bash "$OWE" add --bucket "$B" --chief Z --kind ticket --text '' >/dev/null 2>&1; rc=$?
check "an empty text exits 2" "$rc" "2"
bash "$OWE" add --bucket "$B" --chief Z --kind ticket --text $'two\nlines' >/dev/null 2>&1; rc=$?
check "a multi-line text exits 2" "$rc" "2"
bash "$OWE" add --bucket "$WORK/absent" --chief Z --kind ticket --text x >/dev/null 2>&1; rc=$?
check "an absent bucket exits 3" "$rc" "3"
check "refusals append nothing" "$(wc -l < "$F" | tr -d ' ')" "1"

bash "$OWE" add --bucket "$B" --chief Z --kind proof --text $'live "succession"\tproof' >/dev/null
check "second id" "$(jq -r .id < <(sed -n 2p "$F"))" "o2"
check "a quote and a tab survive in the row" "$(jq -r .text < <(sed -n 2p "$F"))" $'live "succession"\tproof'

list="$(bash "$OWE" list --bucket "$B")"
check "list shows both open rows" "$(printf '%s\n' "$list" | wc -l | tr -d ' ')" "2"
check "list row one" "$(printf '%s\n' "$list" | sed -n 1p)" "$(printf 'o1\tticket\t%s\t\tZ\tfile the fold bug' "$NOW")"
lacks "a tab in the text is flattened in list" "$(printf '%s\n' "$list" | sed -n 2p | cut -f6)" $'\t'

before="$(cat "$F")"
bash "$OWE" close --bucket "$B" --id o1 >/dev/null 2>&1; rc=$?
check "close without a key exits 2" "$rc" "2"
bash "$OWE" close --bucket "$B" --id o1 --key '' >/dev/null 2>&1; rc=$?
check "close with an empty key exits 2" "$rc" "2"
bash "$OWE" close --bucket "$B" --id o9 --key ACME-1 >/dev/null 2>&1; rc=$?
check "close of an unknown id exits 1" "$rc" "1"
check "refused closes append nothing" "$(cat "$F")" "$before"

bash "$OWE" close --bucket "$B" --id o1 --key ACME-10099 >/dev/null; rc=$?
check "close with a key exits 0" "$rc" "0"
check "earlier rows are byte-identical after a close" "$(head -n 2 "$F")" "$before"
check "the close is a new last row" "$(wc -l < "$F" | tr -d ' ')" "3"
check "closing row key" "$(sed -n 3p "$F" | jq -r .key)" "ACME-10099"
check "closing row names its target" "$(sed -n 3p "$F" | jq -r .ref)" "o1"
list="$(bash "$OWE" list --bucket "$B")"
check "list drops the closed row" "$(printf '%s\n' "$list" | cut -f1)" "o2"
all="$(bash "$OWE" list --bucket "$B" --all)"
contains "list --all keeps the closed row with its key" "$all" "$(printf 'o1\tticket\t%s\tACME-10099\tZ' "$NOW")"
bash "$OWE" close --bucket "$B" --id o1 --key ACME-10099 >/dev/null 2>&1; rc=$?
check "closing a closed row exits 1" "$rc" "1"

K3=ACME-3
JIRA_STUB="$WORK/jira-stub"
cat > "$JIRA_STUB" <<'STUB'
#!/bin/sh
echo "$*" >> "$STUB_DIR/calls.log"
case "$1" in
    comment) [ -z "${STUB_FAIL:-}" ] || exit 1; [ -n "${STUB_DROP:-}" ] || printf '%s\n' "$3" >> "$STUB_DIR/comments.$2" ;;
    comments) cat "$STUB_DIR/comments.$2" 2>/dev/null; exit 0 ;;
esac
STUB
chmod +x "$JIRA_STUB"
export OWE_JIRA_CLI="$JIRA_STUB" STUB_DIR="$WORK"
before="$(cat "$F")"
out="$(bash "$OWE" close --bucket "$B" --id o2 --key "$SHA" 2>&1)"; rc=$?
check "10911 a proof row closed with no PROOF flags exits 2" "$rc" "2"
contains "10911 the refusal names the PROOF form" "$out" "PROOF <row-id> PASS|FAIL"
check "10911 the refused proof close appends nothing" "$(cat "$F")" "$before"
bash "$OWE" close --bucket "$B" --id o2 --key "$SHA" --proof-result PASS --proof-artifact doc:706 >/dev/null 2>&1; rc=$?
check "10911 a proof row with no ticket key and no --ticket exits 2" "$rc" "2"
bash "$OWE" close --bucket "$B" --id o2 --key "$SHA" --proof-result MAYBE --proof-artifact doc:706 --ticket ACME-3 >/dev/null 2>&1; rc=$?
check "10911 a result that is not PASS or FAIL exits 2" "$rc" "2"
bash "$OWE" close --bucket "$B" --id o2 --key "$SHA" --proof-result PASS --proof-artifact 'two words' --ticket ACME-3 >/dev/null 2>&1; rc=$?
check "10911 an artifact of two words exits 2" "$rc" "2"
check "10911 nothing was posted by a refusal" "$(cat "$WORK/calls.log" 2>/dev/null)" ""
STUB_FAIL=1 bash "$OWE" close --bucket "$B" --id o2 --key "$SHA" --proof-result PASS --proof-artifact doc:706 --ticket ACME-3 >/dev/null 2>&1; rc=$?
check "10911 a comment the CLI refuses exits 5" "$rc" "5"
check "10911 the row stays open after a refused comment" "$(bash "$OWE" list --bucket "$B" | cut -f1)" "o2"
STUB_DROP=1 bash "$OWE" close --bucket "$B" --id o2 --key "$SHA" --proof-result PASS --proof-artifact doc:706 --ticket ACME-3 >/dev/null 2>&1; rc=$?
check "10911 a comment the read-back cannot find exits 5" "$rc" "5"
check "10911 the row stays open after a failed read-back" "$(bash "$OWE" list --bucket "$B" | cut -f1)" "o2"
rm -f "$WORK/calls.log"
bash "$OWE" close --bucket "$B" --id o2 --key "$SHA" --proof-result PASS --proof-artifact doc:706 --ticket ACME-3 >/dev/null; rc=$?
check "10911 a proof closes with its PROOF comment" "$rc" "0"
check "10911 the close wrote the PROOF line on the ticket" "$(cat "$WORK/comments.$K3")" "PROOF o2 PASS 2027-01-15 doc:706"
check "10911 the close row carries the key" "$(tail -n 1 "$F" | jq -r '.op + " " + .ref + " " + .key')" "close o2 $SHA"
check "nothing is open" "$(bash "$OWE" list --bucket "$B")" ""
P="$WORK/p-bucket"; mkdir -p "$P"
bash "$OWE" add --bucket "$P" --chief Z --kind proof --key ACME-3 --text 'live proof' >/dev/null
bash "$OWE" add --bucket "$P" --chief Z --kind step --key ACME-3 --text 'proof by 2027-02-01' --metadata '{"actor":"proof"}' >/dev/null
bash "$OWE" close --bucket "$P" --id o1 --key "$SHA" --proof-result FAIL --proof-artifact specs/audits/x.md >/dev/null 2>&1; rc=$?
check "10911 the ticket comes from the row key and FAIL closes too" "$rc" "0"
check "10911 the FAIL line is on the row's ticket" "$(tail -n 1 "$WORK/comments.$K3")" "PROOF o1 FAIL 2027-01-15 specs/audits/x.md"
bash "$OWE" close --bucket "$P" --id o2 --key ACME-3 >/dev/null 2>&1; rc=$?
check "10911 a proof step closed by the chief's discharge needs no PROOF flags" "$rc" "0"
bash "$OWE" add --bucket "$P" --chief Z --kind proof --key ACME-3 --text 'again' >/dev/null
printf 'PROOF o3 PASS 2027-01-15 doc:1\n' >> "$WORK/comments.ACME-3"; rm -f "$WORK/calls.log"
bash "$OWE" close --bucket "$P" --id o3 --key "$SHA" --proof-result PASS --proof-artifact doc:1 >/dev/null 2>&1; rc=$?
check "10911 a close whose PROOF line is already on the ticket exits 0" "$rc" "0"
check "10911 and it posts nothing a second time" "$(grep -c '^comment ' "$WORK/calls.log")" "0"
unset OWE_JIRA_CLI STUB_DIR

bash "$OWE" add --bucket "$B" --chief $'Z\tX' --kind ticket --text x >/dev/null 2>&1; rc=$?
check "a tab in --chief exits 2" "$rc" "2"
bash "$OWE" add --bucket "$B" --chief $'Z\nX' --kind ticket --text x >/dev/null 2>&1; rc=$?
check "a newline in --chief exits 2" "$rc" "2"

bash "$OWE" add --bucket "$B" --chief $'Z\037X' --kind ticket --text x >/dev/null 2>&1; rc=$?
check "a unit separator in --chief exits 2" "$rc" "2"
bash "$OWE" add --bucket "$B" --chief Z --kind ticket --text $'a\037b' >/dev/null 2>&1; rc=$?
check "a unit separator in --text exits 2" "$rc" "2"

NF="$WORK/noflock-bin"; mkdir -p "$NF"
for _t in jq date sh rm sleep mktemp dirname bash python3; do ln -s "$(command -v "$_t")" "$NF/$_t"; done
NB="$WORK/noflock"; mkdir -p "$NB"
PATH="$NF" "$(command -v bash)" "$OWE" add --bucket "$NB" --chief Z --kind ticket --text x >/dev/null 2>&1; rc=$?
check "an add on a host with no flock locks through with_lock and exits 0" "$rc" "0"
check "and writes one row" "$(wc -l < "$NB/owed.jsonl" | tr -d ' ')" "1"
check "and removes its lock file" "$([ -e "$NB/owed.jsonl.lock" ] && echo present || echo absent)" "absent"
NC="$WORK/noflock-concurrent"; mkdir -p "$NC"
for _n in 1 2 3 4 5 6; do PATH="$NF" "$(command -v bash)" "$OWE" add --bucket "$NC" --chief Z --kind ticket --text "row $_n" >/dev/null 2>&1 & done
wait
check "six concurrent no-flock adds get six distinct ids" "$(jq -r .id "$NC/owed.jsonl" | sort -u | wc -l | tr -d ' ')" "6"

C="$WORK/concurrent"; mkdir -p "$C"
for _n in 1 2 3 4 5 6 7 8; do bash "$OWE" add --bucket "$C" --chief Z --kind ticket --text "row $_n" >/dev/null & done
wait
check "eight concurrent adds write eight rows" "$(wc -l < "$C/owed.jsonl" | tr -d ' ')" "8"
check "eight concurrent adds get eight distinct ids" "$(jq -r .id "$C/owed.jsonl" | sort -u | wc -l | tr -d ' ')" "8"
bash "$OWE" close --bucket "$C" --id o3 --key ACME-1 >/dev/null 2>&1; rc=$?
check "a row added concurrently can be closed" "$rc" "0"

check "an empty bucket lists nothing" "$(mkdir -p "$WORK/empty" && bash "$OWE" list --bucket "$WORK/empty"; echo "rc=$?")" "rc=0"

I="$WORK/identity"; mkdir -p "$I"
identity=$(printf proof | sha256sum | cut -d' ' -f1)
meta='{"actor":"chief","action":"validate-proof","validation":"pending","recommendation":"CLOSE"}'
for _n in 1 2 3 4 5 6 7 8; do
    bash "$OWE" add --bucket "$I" --chief Z --kind proof --key ACME-9848 --text validate --identity "$identity" --metadata "$meta" > "$WORK/id.$_n" 2>&1 &
done
wait
check "9848 concurrent identical adds create one action" "$(wc -l < "$I/owed.jsonl" 2>/dev/null | tr -d ' ')" 1
check "9848 all responses return same id" "$(sort -u "$WORK"/id.*)" o1
bash "$OWE" close --bucket "$I" --id o1 --key ACME-9848 >/dev/null 2>&1
OWE_NOW_EPOCH=1800000900 bash "$OWE" add --bucket "$I" --chief successor --kind proof --key ACME-9848 --text replay --identity "$identity" --metadata "$meta" >/dev/null 2>&1
check "9848 replay never reopens closed action" "$(bash "$OWE" list --bucket "$I")" ""
check "9848 replay appends nothing" "$(wc -l < "$I/owed.jsonl" | tr -d ' ')" 2
out=$(bash "$OWE" list --bucket "$I" --all --json 2>/dev/null)
check "9848 JSON retains actor and closure" "$(printf '%s' "$out" | jq -r '.[0] | [.actor,.action,.closed] | @tsv' 2>/dev/null)" $'chief\tvalidate-proof\ttrue'
bash "$OWE" add --bucket "$I" --chief Z --kind proof --text no --metadata '{"unknown":1}' >/dev/null 2>&1
check "9848 unknown metadata field refuses" "$?" 2
for meta in '{"op":"close"}' '{"actor":"operator"}' '{"validation":"passed"}' '{"issues":"hidden"}'; do
    bash "$OWE" add --bucket "$I" --chief Z --kind proof --text no --metadata "$meta" >/dev/null 2>&1
    check "9848 reserved or malformed metadata refuses: $meta" "$?" 2
done
bash "$OWE" add --bucket "$I" --chief Z --kind proof --text no --identity 0123456789ab >/dev/null 2>&1
check "9848 truncated identity refuses" "$?" 2
check "9848 legacy list stays six columns" "$(bash "$OWE" list --bucket "$I" --all | awk -F '\t' '{print NF}')" 6

S="$WORK/sync-fail"; mkdir -p "$S/bin" "$S/bucket"
printf '#!/bin/sh\nexit 1\n' > "$S/bin/python3"; chmod +x "$S/bin/python3"
out=$(PATH="$S/bin:$PATH" bash "$OWE" add --bucket "$S/bucket" --chief Z --kind proof --text pending --identity "$identity" 2>/dev/null); rc=$?
check "9848 fsync failure returns persistence error" "$rc" 4
check "9848 fsync failure acknowledges no id" "$out" ""
out=$(bash "$OWE" add --bucket "$S/bucket" --chief successor --kind proof --text replay --identity "$identity")
check "9848 retry after sync failure returns existing id" "$out" o1
check "9848 retry after sync failure appends nothing" "$(wc -l < "$S/bucket/owed.jsonl" | tr -d ' ')" 1

PW="$WORK/proof-wake"; mkdir -p "$PW"
out=$(bash "$OWE" add --bucket "$PW" --chief chief --kind ruling --text 'ACME-77 proof-wake' --metadata '{"actor":"chief","action":"notify","event":"proof-wake"}' 2>&1); rc=$?
check "10955 a proof-wake notification is an accepted event" "$rc|$out" "0|o1"
bash "$OWE" add --bucket "$PW" --chief chief --kind ruling --text 'bad event' --metadata '{"actor":"chief","action":"notify","event":"proof-launch"}' >/dev/null 2>&1
check "10955 an unknown event is still refused" "$?" 2

L="$WORK/bad-ledger"; mkdir -p "$L"
ln -s "$L/absent" "$L/owed.jsonl"
bash "$OWE" list --bucket "$L" --json >/dev/null 2>&1
check "9848 dangling ledger is unreadable, not empty" "$?" 4

M="$WORK/metadata-stdin"; mkdir -p "$M"
python3 - "$M/large.json" <<'PY'
import json,sys
with open(sys.argv[1], 'w') as stream:
    json.dump({'proof_rows': ['x' * 200000]}, stream)
PY
out=$(bash "$OWE" add --bucket "$M" --chief Z --kind proof --text observations --metadata-stdin < "$M/large.json" 2>/dev/null); rc=$?
check "metadata stdin avoids the per-argument byte limit" "$rc|$out" "0|o1"
check "metadata stdin retains every supplied observation byte" "$(jq -r '.proof_rows[0] | length' "$M/owed.jsonl" 2>/dev/null)" 200000
for meta in '{"op":"close"}' '{"actor":"operator"}' '{"validation":"passed"}' '{"observation_counts":{"issues":{"total":1,"omitted":2,"truncated_chars":0}}}' '{"observation_counts":{"unknown":{"total":1,"omitted":0,"truncated_chars":0}}}'; do
    printf '%s' "$meta" | bash "$OWE" add --bucket "$M" --chief Z --kind proof --text invalid --metadata-stdin >/dev/null 2>&1
    check "stdin retains reserved-key and count-shape protection: $meta" "$?" 2
done
printf '{}' | bash "$OWE" add --bucket "$M" --chief Z --kind proof --text invalid --metadata '{}' --metadata-stdin >/dev/null 2>&1
check "metadata arguments and stdin are mutually exclusive" "$?" 2
python3 - "$M/oversize.json" <<'PY'
import json,sys
with open(sys.argv[1], 'w') as stream:
    json.dump({'proof_rows': ['x' * 1048576]}, stream)
PY
bash "$OWE" add --bucket "$M" --chief Z --kind proof --text oversize --metadata-stdin < "$M/oversize.json" >/dev/null 2>&1
check "stdin metadata has a fixed byte bound" "$?" 2
bash "$OWE" add --bucket "$M" --chief Z --kind proof --text multivalue --metadata '{}{}' >/dev/null 2>&1
check "legacy metadata still refuses multiple top-level values" "$?" 2
check "refused metadata never appends an action" "$(wc -l < "$M/owed.jsonl" 2>/dev/null | tr -d ' ')" 1

mkroute() {
    mkdir -p "$1/etc/himmel" "$1/usr/local/libexec/himmel/ops"
    printf '{"enabled": true, "ops": {"enabled": true}, "helper_update": {"enabled": %s, "checkout": "/x", "repo": "a/b"}}\n' "$2" > "$1/etc/himmel/afk-sudo.json"
    [ "$3" = yes ] && : > "$1/usr/local/libexec/himmel/ops/docker.sh"
    return 0
}
OT="$WORK/op-route"; mkdir -p "$OT"
OPTXT='Live proof (op-request docker action=start): owed to operator by 2026-12-08'
OPMETA='{"actor":"operator"}'
RID=$(printf r2 | sha256sum | cut -d' ' -f1)
mkroute "$WORK/r-off" false no; mkroute "$WORK/r-on" true yes; mkroute "$WORK/r-hu-on-no-op" true no
out=$(OWE_AFKSUDO_ROOT="$WORK/r-off" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R1 a dead op route refuses with exit 2" "$rc" 2
contains "10970 R1 prints the route's failure line" "$out" "helper_update is not enabled in the config"
contains "10970 R1 prints the one unblocking command" "$out" "sudoedit /etc/himmel/afk-sudo.json"
check "10970 R1 appends nothing" "$(wc -l < "$OT/owed.jsonl" 2>/dev/null | tr -d ' ')" 0
out=$(OWE_AFKSUDO_ROOT="$WORK/r-hu-on-no-op" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R1b op not installed with helper_update on refuses" "$rc" 2
contains "10970 R1b names the missing op" "$out" "docker"
out=$(OWE_AFKSUDO_ROOT="$WORK/r-on" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --identity "$RID" --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R2 control: an enabled route with the op installed is accepted" "$rc|$out" "0|o1"
out=$(OWE_AFKSUDO_ROOT="$WORK/r-off" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --identity "$RID" --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R2c a replay of an existing row returns its id even when the route is now dead" "$rc|$out" "0|o1"
out=$(OWE_AFKSUDO_ROOT="$WORK/r-off" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --metadata '{"actor":"chief"}' 2>&1); rc=$?
check "10970 R3 a row owed to anyone but the operator is not probed" "$rc" 0
out=$(OWE_AFKSUDO_ROOT="$WORK/r-off" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text 'owed to operator: sudoedit the config' --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R3b an operator row with no op-request route is not probed" "$rc" 0
mkdir -p "$WORK/r-bad/etc/himmel"; printf 'not json' > "$WORK/r-bad/etc/himmel/afk-sudo.json"
out=$(OWE_AFKSUDO_ROOT="$WORK/r-bad" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R4 an unreadable config refuses" "$rc" 2
contains "10970 R4 prints the unknown line" "$out" "route unknown"
mkdir -p "$WORK/r-empty/etc/himmel/../../usr/local/libexec/himmel/ops"; : > "$WORK/r-empty/etc/himmel/afk-sudo.json"; : > "$WORK/r-empty/usr/local/libexec/himmel/ops/docker.sh"
out=$(OWE_AFKSUDO_ROOT="$WORK/r-empty" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R4b an empty config with the op installed refuses as unknown" "$rc" 2

mkroute "$WORK/r-hu" false no; : > "$WORK/r-hu/usr/local/libexec/himmel/ops/helper-update.sh"
out=$(OWE_AFKSUDO_ROOT="$WORK/r-hu" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text 'proof (op-request helper-update commit=abc): owed' --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R5 op helper-update with helper_update off refuses even though the op is installed" "$rc" 2
contains "10970 R5 prints the helper_update line" "$out" "helper_update is not enabled in the config"
out=$(OWE_AFKSUDO_ROOT="$WORK/r-on" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text 'op-request docker a=1 then op-request ghost b=2' --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R6 a row naming several ops probes each of them" "$rc" 2
contains "10970 R6 names the uninstalled second op" "$out" "ghost"
for spelled in 'op-request --session S --ticket T docker action=start' 'op-request -- docker action=start' 'op-request --session S -- docker'; do
    OWE_AFKSUDO_ROOT="$WORK/r-off" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "proof ($spelled): owed" --metadata "$OPMETA" >/dev/null 2>&1
    check "10970 R7 the documented spelling is probed: $spelled" "$?" 2
done
out=$(OWE_AFKSUDO_ROOT="$WORK/r-off" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text 'ask for an op-request for docker later' --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R8 prose after op-request is not read as an op name" "$rc" 0

C="$WORK/close-confirm"; mkdir -p "$C"
bash "$OWE" add --bucket "$C" --chief Z --kind ticket --text 'one' >/dev/null
bash "$OWE" add --bucket "$C" --chief Z --kind ticket --text 'two' >/dev/null
bash "$OWE" close --bucket "$C" --id o1 --key ACME-1 --metadata '{}{}' >/dev/null 2>&1; rc=$?
check "10352 X13-16 close metadata with two JSON values exits 2" "$rc" 2
check "10352 X13-16 the refused close appended nothing" "$(grep -c '"op":"close"' "$C/owed.jsonl")" 0
bash "$OWE" close --bucket "$C" --id o1 --key ACME-1 --metadata '{}' >/dev/null 2>&1; rc=$?
check "10352 X13-16 close metadata with one value still closes" "$rc" 0
bash "$OWE" close-confirm --bucket "$C" --id o1 >/dev/null 2>&1; rc=$?
check "10352 X13-12 close-confirm of a closed row exits 0" "$rc" 0
before="$(cat "$C/owed.jsonl")"
bash "$OWE" close-confirm --bucket "$C" --id o2 >/dev/null 2>&1; rc=$?
check "10352 X13-12 close-confirm of an open row exits 1" "$rc" 1
bash "$OWE" close-confirm --bucket "$C" --id o9 >/dev/null 2>&1; rc=$?
check "10352 X13-12 close-confirm of an unknown row exits 1" "$rc" 1
bash "$OWE" close-confirm --bucket "$C" >/dev/null 2>&1; rc=$?
check "10352 X13-12 close-confirm without an id exits 2" "$rc" 2
check "10352 X13-12 close-confirm appends nothing" "$(cat "$C/owed.jsonl")" "$before"
HASH="$(printf 'decision' | sha256sum | cut -d' ' -f1)"
out="$(bash "$OWE" add --bucket "$C" --chief Z --kind step --text 'next' --metadata "{\"actor\":\"worker\",\"action\":\"next-step\",\"decision_hash\":\"$HASH\"}" 2>&1)"; rc=$?
check "10352 X09-2 a step row admits a 64-hex decision hash" "$rc|$out" "0|o3"
check "10352 X09-2 the row carries the hash" "$(jq -r 'select(.id == "o3") | .decision_hash' "$C/owed.jsonl")" "$HASH"
UPPER="$(printf '%s' "$HASH" | tr 'a-f' 'A-F')"
for bad in '"abc"' "\"$UPPER\"" "\"${HASH}0\"" '7' 'null'; do
    bash "$OWE" add --bucket "$C" --chief Z --kind step --text 'bad' --metadata "{\"actor\":\"worker\",\"action\":\"next-step\",\"decision_hash\":$bad}" >/dev/null 2>&1
    check "10352 X09-2 a decision hash of $bad refuses" "$?" 2
done
check "10352 X09-2 refused hashes appended nothing" "$(jq -s '[.[] | select(.op == "add")] | length' "$C/owed.jsonl")" 3

S="$WORK/s-bucket"; mkdir -p "$S"
SF="$S/owed.jsonl"
bash "$OWE" add --bucket "$S" --chief Z --kind step --key ACME-9525 --text 'a ticket-keyed step' >/dev/null
bash "$OWE" add --bucket "$S" --chief Z --kind step --key ACME-1 --text 'a step' >/dev/null
before="$(cat "$SF")"
out="$(bash "$OWE" close --bucket "$S" --id o2 --key 8b4a6d2e 2>&1)"; rc=$?
check "11774 a close with a made-up commit id exits 2" "$rc" "2"
contains "11774 the refusal says the key is no commit" "$out" "is no commit"
check "11774 the refused close appends nothing" "$(cat "$SF")" "$before"
bash "$OWE" close --bucket "$S" --id o2 --key "$SHA" >/dev/null 2>&1; rc=$?
check "11774 control: a close with a real commit id still exits 0" "$rc" "0"
check "11774 control: the close row carries the real sha" "$(tail -n 1 "$SF" | jq -r .key)" "$SHA"
bash "$OWE" close --bucket "$S" --id o1 --key ACME-9525 >/dev/null 2>&1; rc=$?
check "11774 control: a ticket key is not checked as a commit" "$rc" "0"
bash "$OWE" add --bucket "$S" --chief Z --kind step --text 'short sha' >/dev/null
bash "$OWE" close --bucket "$S" --id o3 --key "$(printf '%s' "$SHA" | cut -c1-12)" >/dev/null 2>&1; rc=$?
check "11774 control: a 12-character prefix of a real commit still closes" "$rc" "0"
bash "$OWE" add --bucket "$S" --chief Z --kind step --text 'upper sha' >/dev/null
bash "$OWE" close --bucket "$S" --id o4 --key "$(printf '%s' "$SHA" | tr 'a-f' 'A-F')" >/dev/null 2>&1; rc=$?
check "11774 control: an upper-case real commit id still closes" "$rc" "0"

T="$WORK/tree"; mkdir -p "$T/scripts/handover/chief-kit"
ln -s "$HERE/../../lib" "$T/scripts/lib"
cp "$OWE" "$T/scripts/handover/chief-kit/owe.sh"
git_t() { git -C "$T" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false -c tag.gpgsign=false "$@"; }
git_t init -q . && git_t commit -q --allow-empty -m one && git_t commit -q --allow-empty -m two
C1="$(git_t rev-parse HEAD~1)"; C2="$(git_t rev-parse HEAD)"
git_t branch "$(printf '%s' "$C2" | cut -c1-7)" "$C1"; rc=$?
check "11774 the colliding branch was created" "$rc" "0"
git_t branch abcdef1 "$C1"; rc=$?
check "11774 the ref-only branch was created" "$rc" "0"
git_t tag -a -m tagged annotated "$C1"
TAG="$(git_t rev-parse annotated)"
TB="$WORK/t-bucket"; mkdir -p "$TB"
for t in branch tag fake; do bash "$OWE" add --bucket "$TB" --chief Z --kind step --text "$t" >/dev/null; done
TOWE="$T/scripts/handover/chief-kit/owe.sh"
bash "$TOWE" close --bucket "$TB" --id o1 --key "$(printf '%s' "$C2" | cut -c1-7)" >/dev/null 2>&1; rc=$?
check "11774 a prefix of a real commit closes although a branch of that name points elsewhere" "$rc" "0"
bash "$TOWE" close --bucket "$TB" --id o2 --key "$TAG" >/dev/null 2>&1; rc=$?
check "11774 the id of an annotated tag is no commit id and exits 2" "$rc" "2"
bash "$TOWE" close --bucket "$TB" --id o3 --key 8b4a6d2e >/dev/null 2>&1; rc=$?
check "11774 a made-up id exits 2 in the scratch checkout" "$rc" "2"
bash "$TOWE" close --bucket "$TB" --id o3 --key abcdef1 >/dev/null 2>&1; rc=$?
check "11774 a key that only a branch name matches exits 2" "$rc" "2"

S2="$WORK/s2-bucket"; mkdir -p "$S2"
S2F="$S2/owed.jsonl"
bash "$OWE" add --bucket "$S2" --chief Z --kind proof --key ACME-9525 --text 'live proof' >/dev/null
printf '%s\n' '{"op":"close","ref":"o1","ts":"2027-01-15T08:00:00Z","epoch":1800000000,"chief":"Z","key":"8b4a6d2e"}' >> "$S2F"
contains "11774 the bad close shows the bad key" "$(bash "$OWE" list --bucket "$S2" --all)" "8b4a6d2e"
bash "$OWE" correct --bucket "$S2" --id o1 --field key --value "$SHA" --reason 'the close key was no commit' >/dev/null 2>&1; rc=$?
check "11774 correct on a closed row exits 0" "$rc" "0"
check "11774 correct appends exactly one row" "$(wc -l < "$S2F" | tr -d ' ')" "3"
check "11774 the correction row" "$(tail -n 1 "$S2F" | jq -r '.op + " " + .ref + " " + .field + " " + .value + " " + .reason')" "correct o1 key $SHA the close key was no commit"
check "11774 the earlier rows are byte-identical after a correct" "$(head -n 2 "$S2F" | tail -n 1 | jq -r .key)" "8b4a6d2e"
all="$(bash "$OWE" list --bucket "$S2" --all)"
contains "11774 list --all shows the corrected sha" "$all" "$(printf 'o1\tproof\t%s\t%s\tZ' "$NOW" "$SHA")"
lacks "11774 list --all no longer shows the bad key" "$all" "8b4a6d2e"
check "11774 a corrected row stays closed" "$(bash "$OWE" list --bucket "$S2")" ""
check "11774 list --json still reads and keeps the row closed" "$(bash "$OWE" list --bucket "$S2" --all --json | jq -r '.[0].closed')" "true"
bash "$OWE" correct --bucket "$S2" --id o1 --field key --value ACME-9525 --reason 'a ticket is the better key' >/dev/null 2>&1; rc=$?
check "11774 a second correction exits 0" "$rc" "0"
contains "11774 the newest correction wins" "$(bash "$OWE" list --bucket "$S2" --all)" "$(printf 'o1\tproof\t%s\tACME-9525\tZ' "$NOW")"
before="$(cat "$S2F")"
bash "$OWE" correct --bucket "$S2" --id o1 --field key --value 8b4a6d2e --reason 'still no commit' >/dev/null 2>&1; rc=$?
check "11774 a correction to a made-up commit id exits 2" "$rc" "2"
bash "$OWE" correct --bucket "$S2" --id o1 --field key --value "$SHA" >/dev/null 2>&1; rc=$?
check "11774 a correction with no reason exits 2" "$rc" "2"
bash "$OWE" correct --bucket "$S2" --id o1 --field text --value x --reason r >/dev/null 2>&1; rc=$?
check "11774 a correction of a field other than key exits 2" "$rc" "2"
bash "$OWE" correct --bucket "$S2" --id o9 --field key --value ACME-1 --reason r >/dev/null 2>&1; rc=$?
check "11774 a correction of an unknown row exits 1" "$rc" "1"
check "11774 refused corrections append nothing" "$(cat "$S2F")" "$before"
bash "$OWE" correct --bucket "$S" --id o2 --field key --value ACME-1 --reason r >/dev/null 2>&1; rc=$?
check "11774 a correction of a row closed with a real sha works" "$rc" "0"
open_id="$(bash "$OWE" add --bucket "$S" --chief Z --kind step --text 'still open')"
check "11774 the open row exists" "$open_id" "o5"
before="$(cat "$SF")"
bash "$OWE" correct --bucket "$S" --id "$open_id" --field key --value ACME-1 --reason r >/dev/null 2>&1; rc=$?
check "11774 a correction of an open row exits 1" "$rc" "1"
check "11774 and appends nothing" "$(cat "$SF")" "$before"

SP="$WORK/supersede"; mkdir -p "$SP"
SPF="$SP/owed.jsonl"
bash "$OWE" add --bucket "$SP" --chief Z --kind proof --key TEST-1 --text 'old proof' >/dev/null || exit 1
bash "$OWE" add --bucket "$SP" --chief Z --kind proof --key TEST-1 --text 'new proof' >/dev/null || exit 1
bash "$OWE" add --bucket "$SP" --chief Z --kind proof --key TEST-2 --text 'other key' >/dev/null || exit 1
bash "$OWE" add --bucket "$SP" --chief Z --kind step --key TEST-1 --text 'other kind' >/dev/null || exit 1
bash "$OWE" add --bucket "$SP" --chief Z --kind proof --key TEST-1 --text 'closed twin' --metadata '{"actor":"chief","action":"validate-proof","validation":"pending"}' >/dev/null || exit 1
bash "$OWE" close --bucket "$SP" --id o5 --key TEST-1 >/dev/null 2>&1 || exit 1
check "12245 the closed twin fixture is closed" "$(bash "$OWE" list --bucket "$SP" | cut -f1 | tr '\n' ' ')" "o1 o2 o3 o4 "
before="$(cat "$SPF")"
for case_row in "o9:1" "o5:1" "o3:2" "o4:2" "o1:2" ":2"; do
    bash "$OWE" close --bucket "$SP" --id o1 --superseded-by "${case_row%%:*}" >/dev/null 2>&1; rc=$?
    check "12245 superseded-by '${case_row%%:*}' exits ${case_row##*:}" "$rc" "${case_row##*:}"
done
bash "$OWE" close --bucket "$SP" --id o1 --superseded-by >/dev/null 2>&1; rc=$?
check "12245 a missing --superseded-by value exits 2" "$rc" "2"
bash "$OWE" close --bucket "$SP" --id o2 --superseded-by o1 >/dev/null 2>&1; rc=$?
check "12245 an older open row cannot supersede a newer one" "$rc" "2"
bash "$OWE" close --bucket "$SP" --id o1 --superseded-by o2 --key TEST-1 >/dev/null 2>&1; rc=$?
check "12245 --superseded-by with --key exits 2" "$rc" "2"
for conflict in "--key" "--proof-result" "--proof-artifact" "--ticket"; do
    for conflict_value in "" "TEST-1"; do
        bash "$OWE" close --bucket "$SP" --id o1 --superseded-by o2 "$conflict" "$conflict_value" >/dev/null 2>&1; rc=$?
        check "12245 --superseded-by with $conflict '$conflict_value' exits 2" "$rc" "2"
    done
done
bash "$OWE" close --bucket "$SP" --id o9 --superseded-by o10 >/dev/null 2>&1; rc=$?
check "12245 superseding an unknown row exits 1" "$rc" "1"
bash "$OWE" close --bucket "$SP" --id o5 --superseded-by o6 >/dev/null 2>&1; rc=$?
check "12245 superseding an already closed row exits 1" "$rc" "1"
check "12245 refused supersedes append nothing" "$(cat "$SPF")" "$before"
check "12245 the old row is still open after the refusals" "$(bash "$OWE" list --bucket "$SP" | cut -f1 | tr '\n' ' ')" "o1 o2 o3 o4 "

bash "$OWE" close --bucket "$SP" --id o1 --superseded-by o2 >/dev/null 2>&1; rc=$?
check "12245 a same-key same-kind supersede exits 0" "$rc" "0"
check "12245 the old row leaves list" "$(bash "$OWE" list --bucket "$SP" | cut -f1 | tr '\n' ' ')" "o2 o3 o4 "
check "12245 the superseding row stays open on its key" "$(bash "$OWE" list --bucket "$SP" | grep '^o2' | cut -f1,4)" "$(printf 'o2\tTEST-1')"
check "12245 the close row links the superseding row" "$(tail -n 1 "$SPF" | jq -r '[.op, .ref, .superseded_by, .key] | join(" ")')" "close o1 o2 TEST-1"
check "12245 list --json shows the link" "$(bash "$OWE" list --bucket "$SP" --all --json | jq -r '.[] | select(.id == "o1") | [.closed, .superseded_by] | join(" ")')" "true o2"
bash "$OWE" close --bucket "$SP" --id o1 --superseded-by o2 >/dev/null 2>&1; rc=$?
check "12245 superseding a row twice exits 1" "$rc" "1"
check "12245 the superseding row is still open at the end" "$(bash "$OWE" list --bucket "$SP" | cut -f1 | grep -c '^o2$')" "1"

SR="$WORK/supersede-role"; mkdir -p "$SR"
SRF="$SR/owed.jsonl"
vp='{"actor":"chief","action":"validate-proof","validation":"pending"}'
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'live proof' >/dev/null || exit 1
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'validate one' --metadata "$vp" >/dev/null || exit 1
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'validate two' --metadata "$vp" >/dev/null || exit 1
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'live proof again' >/dev/null || exit 1
before="$(cat "$SRF")"
bash "$OWE" close --bucket "$SR" --id o1 --superseded-by o2 >/dev/null 2>&1; rc=$?
check "12245 a validate-proof row cannot supersede a live proof row" "$rc" "2"
bash "$OWE" close --bucket "$SR" --id o2 --superseded-by o4 >/dev/null 2>&1; rc=$?
check "12245 a live proof row cannot supersede a validate-proof row" "$rc" "2"
check "12245 refused role mismatches append nothing" "$(cat "$SRF")" "$before"
bash "$OWE" close --bucket "$SR" --id o2 --superseded-by o3 >/dev/null 2>&1; rc=$?
check "12245 a validate-proof row can supersede a validate-proof row" "$rc" "0"
bash "$OWE" close --bucket "$SR" --id o1 --superseded-by o4 >/dev/null 2>&1; rc=$?
check "12245 a live proof row can supersede a live proof row" "$rc" "0"
check "12245 the newer rows of both roles stay open" "$(bash "$OWE" list --bucket "$SR" | cut -f1 | tr '\n' ' ')" "o3 o4 "

SA="$WORK/supersede-actor"; mkdir -p "$SA"
bash "$OWE" add --bucket "$SA" --chief Z --kind step --key TEST-1 --text 'proof actor' --metadata '{"actor":"proof"}' >/dev/null || exit 1
bash "$OWE" add --bucket "$SA" --chief Z --kind step --key TEST-1 --text 'worker actor' --metadata '{"actor":"worker"}' >/dev/null || exit 1
bash "$OWE" add --bucket "$SA" --chief Z --kind step --key TEST-1 --text 'worker action' --metadata '{"actor":"worker","action":"next-step"}' >/dev/null || exit 1
bash "$OWE" close --bucket "$SA" --id o1 --superseded-by o2 >/dev/null 2>&1; rc=$?
check "12245 a row with another actor cannot supersede it" "$rc" "2"
bash "$OWE" close --bucket "$SA" --id o2 --superseded-by o3 >/dev/null 2>&1; rc=$?
check "12245 a row with another action and the same actor cannot supersede it" "$rc" "2"

[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "test-owe: all checks passed"
