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

mkroute() {
    mkdir -p "$1/etc/himmel" "$1/usr/local/libexec/himmel/ops"
    printf '{"enabled": true, "ops": {"enabled": true}, "helper_update": {"enabled": %s, "checkout": "/x", "repo": "a/b"}}\n' "$2" > "$1/etc/himmel/afk-sudo.json"
    [ "$3" = yes ] && : > "$1/usr/local/libexec/himmel/ops/docker.sh"
    return 0
}

ledger_cases() {
local OWE_JIRA_CLI STUB_DIR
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

bash "$OWE" add --bucket "$B" --chief Z --kind proof --text $'live "succession"\tproof' --metadata '{"due":"2027-02-01"}' >/dev/null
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
bash "$OWE" add --bucket "$P" --chief Z --kind proof --key ACME-3 --text 'live proof' --metadata '{"due":"2027-02-01"}' >/dev/null
bash "$OWE" add --bucket "$P" --chief Z --kind step --key ACME-3 --text 'proof by 2027-02-01' --metadata '{"actor":"proof","due":"2027-02-01"}' >/dev/null
bash "$OWE" close --bucket "$P" --id o1 --key "$SHA" --proof-result FAIL --proof-artifact specs/audits/x.md >/dev/null 2>&1; rc=$?
check "10911 the ticket comes from the row key and FAIL closes too" "$rc" "0"
check "10911 the FAIL line is on the row's ticket" "$(tail -n 1 "$WORK/comments.$K3")" "PROOF o1 FAIL 2027-01-15 specs/audits/x.md"
bash "$OWE" close --bucket "$P" --id o2 --key ACME-3 >/dev/null 2>&1; rc=$?
check "10911 a proof step closed with a bare key is refused (11532: only a PROOF line or a validated: key discharges it)" "$rc" "2"
bash "$OWE" add --bucket "$P" --chief Z --kind proof --key ACME-3 --text 'again' --metadata '{"due":"2027-02-01"}' >/dev/null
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
printf "#!/bin/sh\ncase \"\$1\" in *proof_wake.py) exec %s \"\$@\" ;; esac\nexit 1\n" "$(command -v python3)" > "$S/bin/python3"; chmod +x "$S/bin/python3"
out=$(PATH="$S/bin:$PATH" bash "$OWE" add --bucket "$S/bucket" --chief Z --kind proof --text pending --identity "$identity" --metadata '{"due":"2027-02-01"}' 2>/dev/null); rc=$?
check "9848 fsync failure returns persistence error" "$rc" 4
check "9848 fsync failure acknowledges no id" "$out" ""
out=$(bash "$OWE" add --bucket "$S/bucket" --chief successor --kind proof --text replay --identity "$identity" --metadata '{"due":"2027-02-01"}')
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
    json.dump({'proof_rows': ['x' * 200000], 'due': '2027-02-01'}, stream)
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

OT="$WORK/op-route"; mkdir -p "$OT"
OPTXT='Live proof (op-request docker action=start): owed to operator by 2026-12-08'
OPMETA='{"actor":"operator"}'
RID=$(printf r2 | sha256sum | cut -d' ' -f1)
mkroute "$WORK/r-off" false no; mkroute "$WORK/r-on" true yes; mkroute "$WORK/r-hu-on-no-op" true no
out=$(OWE_AFKSUDO_ROOT="$WORK/r-off" bash "$OWE" add --bucket "$OT" --chief Z --kind step --text "$OPTXT" --metadata "$OPMETA" 2>&1); rc=$?
check "10970 R1 a dead op route refuses with exit 2" "$rc" 2
contains "10970 R1 prints the route's failure line" "$out" "helper_update is not enabled in the config"
contains "10970 R1 prints the one unblocking command" "$out" "sudoedit $WORK/r-off/etc/himmel/afk-sudo.json"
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
cp "$HERE/proof_wake.py" "$T/scripts/handover/chief-kit/proof_wake.py"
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

XB="$WORK/x-bucket"; mkdir -p "$XB"
bash "$OWE" add --bucket "$XB" --chief Z --kind step --text exact >/dev/null
git_t branch refs/remotes/origin/main "$C1" || fail "11781 fixture: no local branch named refs/remotes/origin/main"
out="$(bash "$TOWE" close --bucket "$XB" --id o1 --key "$C1" --merged 2>&1)"; rc=$?
check "11781 without the remote ref a local branch of its full name does not count" "$rc" "2"
contains "11781 without the remote ref the refusal names origin/main" "$out" "not a commit reachable from origin/main"
git_t branch -q -D refs/remotes/origin/main || fail "11781 fixture: the full-name branch stayed"

git_t update-ref refs/remotes/origin/main "$C1"
MB="$WORK/m-bucket"; mkdir -p "$MB"
for t in off main; do bash "$OWE" add --bucket "$MB" --chief Z --kind step --text "$t" >/dev/null; done
before="$(cat "$MB/owed.jsonl")"
out="$(bash "$TOWE" close --bucket "$MB" --id o1 --key 8b4a6d2e --merged 2>&1)"; rc=$?
check "11781 a merge claim with a commit not fetched yet exits 2" "$rc" "2"
contains "11781 a merge claim with a commit not fetched yet says to fetch" "$out" "run git fetch origin (a single-branch checkout needs the longer form in chief-sections/owed.md)"
contains "11781 a merge claim with a commit not fetched yet asks for the full sha" "$out" "pass the full sha"
out="$(bash "$TOWE" close --bucket "$MB" --id o1 --key "$C2" --merged 2>&1)"; rc=$?
check "11781 a merge claim with a commit that is not on origin/main exits 2" "$rc" "2"
contains "11781 the refusal names origin/main" "$out" "not a commit reachable from origin/main"
git_t branch origin/main "$C2" || fail "11781 fixture: no local branch named origin/main"
bash "$TOWE" close --bucket "$MB" --id o1 --key "$C2" --merged >/dev/null 2>&1; rc=$?
check "11781 a local branch named origin/main does not stand in for it" "$rc" "2"
bash "$TOWE" close --bucket "$MB" --id o1 --key ACME-1 --merged >/dev/null 2>&1; rc=$?
check "11781 a merge claim with a ticket key exits 2" "$rc" "2"
check "11781 the refused merge claims append nothing" "$(cat "$MB/owed.jsonl")" "$before"
bash "$TOWE" close --bucket "$MB" --id o1 --key "$(printf '%s' "$C1" | cut -c1-12)" --merged >/dev/null 2>&1; rc=$?
check "11781 control: a merge claim with a commit on origin/main closes" "$rc" "0"
bash "$TOWE" close --bucket "$MB" --id o2 --key "$C2" >/dev/null 2>&1; rc=$?
check "11781 control: without --merged a commit off main still closes" "$rc" "0"
bash "$TOWE" correct --bucket "$MB" --id o2 --field key --value "$C1" --reason r --merged >/dev/null 2>&1; rc=$?
check "11781 --merged on another command than close exits 2" "$rc" "2"

S2="$WORK/s2-bucket"; mkdir -p "$S2"
S2F="$S2/owed.jsonl"
bash "$OWE" add --bucket "$S2" --chief Z --kind proof --key ACME-9525 --text 'live proof' --metadata '{"due":"2027-02-01"}' >/dev/null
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
printf '%s\n' "$fails" > "$WORK/ledger.failures"
}
ledger_cases &
ledger_pid=$!

(
NOW2=1796126400
PK=ACME-9101
export OWE_NOW_EPOCH=$NOW2
SHA40="$(printf 'd%.0s' $(seq 1 40))"
TS0="2026-12-01T10:00:00Z"
J2="$WORK/jira-stub2"
cat > "$J2" <<'STUB'
#!/bin/sh
case "$1" in
    comment) printf '%s\n' "$3" >> "$STUB_DIR/c2.$2" ;;
    comments) cat "$STUB_DIR/c2.$2" 2>/dev/null; exit 0 ;;
esac
STUB
chmod +x "$J2"
export OWE_JIRA_CLI="$J2" STUB_DIR="$WORK"
nbn=0
newb() {
    nbn=$((nbn + 1))
    NB2="$WORK/s1b$nbn"
    mkdir -p "$NB2"
    F2="$NB2/owed.jsonl"
}
proofstep() { bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9101 --text "${1:-run the live proof}" \
    --metadata '{"actor":"proof","due":"2026-12-05","action":"next-step","source_pr":9001}'; }
rewake() { bash "$OWE" rewake --bucket "$NB2" "$@"; }
refused() {
    local row="$1" what="$2" before rc; shift 2
    before="$(cat "$F2")"
    rewake "$@" >"$WORK/rw.out" 2>&1; rc=$?
    check "$row: exit 2" "$rc" "2"
    check "$row: nothing written" "$(cat "$F2")" "$before"
    contains "$row: says why" "$(cat "$WORK/rw.out")" "$what"
}

newb; proofstep >/dev/null
SINCE=(--since-sha "$SHA40" --since-ts "$TS0")
refused "11532-rewake-bad-kind" "kind" --id o1 --wake bogus:x --reason r "${SINCE[@]}"
refused "11532-rewake-event-arg-merges" "count" --id o1 --wake merges:0 --reason r "${SINCE[@]}"
refused "11532-rewake-event-arg-merged" "ticket key" --id o1 --wake merged:soon --reason r "${SINCE[@]}"
refused "11532-rewake-event-arg-run" "workflow" --id o1 --wake run:../x.sh --reason r "${SINCE[@]}"
refused "11532-rewake-event-arg-load" "load" --id o1 --wake load:high --reason r "${SINCE[@]}"
refused "11532-rewake-event-needs-since" "since" --id o1 --wake merges:20 --reason r
refused "11532-rewake-date-past" "past" --id o1 --wake date:2026-11-30 --reason r "${SINCE[@]}"
refused "11532-rewake-date-beyond-window" "window" --id o1 --wake date:2026-12-16 --reason r "${SINCE[@]}"
refused "11532-rewake-empty-reason" "reason" --id o1 --wake date:2026-12-05 --reason '' "${SINCE[@]}"
refused "11532-rewake-bad-arg" "date" --id o1 --wake date:soon --reason r "${SINCE[@]}"
refused "11532-rewake-bad-arg-now" "now" --id o1 --wake now:x --reason r
refused "11532-rewake-date-needs-since" "since" --id o1 --wake date:2026-12-05 --reason r
refused "11532-rewake-text-changed" "text" --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}" --expect-text-sha "$(printf 'x' | sha256sum | cut -d' ' -f1)"
rewake --id o9 --wake now --reason r >/dev/null 2>&1; rc=$?
check "11532-rewake-unknown-id: exit 1" "$rc" "1"

newb; proofstep >/dev/null
TXT_SHA="$(printf '%s' 'run the live proof' | sha256sum | cut -d' ' -f1)"
out="$(rewake --id o1 --wake date:2026-12-05 --reason 'waits for the nightly run' "${SINCE[@]}" --expect-text-sha "$TXT_SHA")"; rc=$?
check "11532-rewake-ok: exit 0" "$rc" "0"
check "11532-rewake-ok: prints the new id" "$out" "o2"
check "11532-rewake-ok: the old row is closed with rewake:<new>" "$(jq -rs '[.[] | select(.op == "close")] | .[0] | .ref + " " + .key' "$F2")" "o1 rewake:o2"
check "11532-rewake-ok: the add and close are the last two lines, add first" "$(tail -n 2 "$F2" | jq -r .op | tr '\n' ' ')" "add close "
row2="$(jq -c 'select(.op == "add" and .id == "o2")' "$F2")"
check "11532-rewake-ok: proof_wake kind and arg" "$(printf '%s' "$row2" | jq -r '.proof_wake.kind + ":" + .proof_wake.arg')" "date:2026-12-05"
check "11532-rewake-ok: proof_wake reason, attempt and since" "$(printf '%s' "$row2" | jq -r '[.proof_wake.reason, (.proof_wake.attempt|tostring), .proof_wake.since.sha, .proof_wake.since.ts] | join("|")')" "waits for the nightly run|1|$SHA40|$TS0"
check "11532-rewake-ok: origin_ts is now and expires 14 days on" "$(printf '%s' "$row2" | jq -r '.proof_wake.origin_ts + "|" + .proof_wake.expires')" "2026-12-01T12:00:00Z|2026-12-15"
check "11532-rewake-ok: explicit date wake carries no due" "$(printf '%s' "$row2" | jq -r 'has("due")')" "false"
check "11532-rewake-ok: rewake_of names the old row" "$(printf '%s' "$row2" | jq -r .rewake_of)" "o1"
check "11532-rewake-ok: key, text, actor, source_pr and kind are copied" "$(printf '%s' "$row2" | jq -r '[.kind, .key, .text, .actor, (.source_pr|tostring)] | join("|")')" "step|ACME-9101|run the live proof|proof|9001"
check "11532-rewake-ok: identity is sha256(old id, kind, arg)" "$(printf '%s' "$row2" | jq -r .identity)" "$(printf 'o1\ndate\n2026-12-05' | sha256sum | cut -d' ' -f1)"
check "11532-rewake-ok: the old row is no longer open" "$(bash "$OWE" list --bucket "$NB2" | cut -f1)" "o2"

for wk in merged:ACME-9150 merges:20 run:nightly.yml load:17; do
    newb; proofstep >/dev/null
    out="$(rewake --id o1 --wake "$wk" --reason 'waits on the event' "${SINCE[@]}" 2>&1)"; rc=$?
    check "11532-rewake-kind-allowed-in-s3: $wk exits 0" "$rc" "0"
    row2="$(jq -c 'select(.op == "add" and .id == "o2")' "$F2")"
    check "11532-event-kind-expires-14d: $wk expires 14 days after origin_ts without adding due" "$(printf '%s' "$row2" | jq -r '.proof_wake.kind + ":" + .proof_wake.arg + "|" + .proof_wake.expires + "|" + (has("due")|tostring)')" "$wk|2026-12-15|false"
done
newb; proofstep >/dev/null
OWE_NOW_EPOCH=1796126400 rewake --id o1 --wake merges:20 --reason r "${SINCE[@]}" >/dev/null 2>&1
OWE_NOW_EPOCH=1797500000 rewake --id o2 --wake load:3 --reason r >/dev/null 2>&1; rc=$?
check "11532-event-kind-expires-14d: a rewake after the window ended is refused (2)" "$rc" "2"

newb; proofstep >/dev/null
rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}" >/dev/null 2>&1
head -n 2 "$F2" > "$F2.half"; mv "$F2.half" "$F2" # read-sink-ok: test scratch ledger
rm -f "$WORK/c2.ACME-9101"
bash "$OWE" close --bucket "$NB2" --chief Z --id o1 --key ACME-9101 --proof-result PASS --proof-artifact doc:1 --ticket ACME-9101 >"$WORK/cl.out" 2>&1; rc=$?
check "11532-close-with-successor: exit 1" "$rc" "1"
contains "11532-close-with-successor: names the successor" "$(cat "$WORK/cl.out")" "rewake successor o2"
check "11532-close-with-successor: no PROOF line reaches the ticket" "$([ -e "$WORK/c2.ACME-9101" ] && echo posted || echo none)" "none"

if command -v flock >/dev/null 2>&1; then
    newb; proofstep >/dev/null
    ( exec 8>>"$F2"; flock 8; sleep 2 ) &
    sleep 0.5
    rewake --id o1 --wake now --reason r >/dev/null 2>&1 &
    rwpid=$!
    sleep 0.7
    check "11532-rewake-add-close-one-lock: nothing is written while the lock is held" "$(wc -l < "$F2" | tr -d ' ')" "1"
    wait "$rwpid"; wait
    check "11532-rewake-add-close-one-lock: both rows land once it is free" "$(wc -l < "$F2" | tr -d ' ')" "3"
fi

newb; proofstep >/dev/null
rewake --id o1 --wake now --reason r1 >/dev/null; check "11532-rewake-attempt-carry: first is attempt 1" "$(jq -r 'select(.id == "o2") | .proof_wake.attempt' "$F2")" "1"
rewake --id o2 --wake now --reason r2 >/dev/null; check "11532-rewake-attempt-carry: second is attempt 2" "$(jq -r 'select(.id == "o3") | .proof_wake.attempt' "$F2")" "2"
rewake --id o3 --wake now --reason r3 >/dev/null; check "11532-rewake-attempt-carry: third is attempt 3" "$(jq -r 'select(.id == "o4") | .proof_wake.attempt' "$F2")" "3"
refused "11532-rewake-attempt-4" "attempt" --id o4 --wake now --reason r4
check "11532-rewake-origin-inherited: origin_ts survives three generations" "$(jq -rs '[.[] | select(.op == "add" and .proof_wake) | .proof_wake.origin_ts] | unique | length' "$F2")" "1"

newb; proofstep >/dev/null
OWE_NOW_EPOCH=1796000000 rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}" >/dev/null
check "11532-rewake-origin-inherited: the origin of a first wake is its own time" "$(jq -r 'select(.id == "o2") | .proof_wake.origin_ts' "$F2")" "2026-11-30T00:53:20Z"
rewake --id o2 --wake date:2026-12-12 --reason again >/dev/null; rc=$?
check "11532-rewake-origin-inherited: the second wake keeps the first origin and since" "$(jq -r 'select(.id == "o3") | .proof_wake.origin_ts + "|" + .proof_wake.since.sha + "|" + .proof_wake.expires' "$F2")" "2026-11-30T00:53:20Z|$SHA40|2026-12-14"
refused "11532-rewake-date-beyond-window-from-origin" "window" --id o3 --wake date:2026-12-15 --reason late

newb; proofstep >/dev/null
rewake --id o1 --wake now --reason 'run it' >/dev/null
check "11532-rewake-now: no due field" "$(jq -r 'select(.id == "o2") | has("due")' "$F2")" "false"
check "11532-rewake-now-due-today: a now wake carries no expiry" "$(jq -r 'select(.id == "o2") | .proof_wake.expires // "none"' "$F2")" "none"

newb; proofstep >/dev/null
rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}" >/dev/null
out="$(rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}")"; rc=$?
check "11532-rewake-replay: a replay returns the id, rc 0" "$out:$rc" "o2:0"
check "11532-rewake-replay: and writes nothing" "$(wc -l < "$F2" | tr -d ' ')" "3"
newb; proofstep >/dev/null
rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}" >/dev/null
head -n 2 "$F2" > "$F2.half"; mv "$F2.half" "$F2"
check "11532-rewake-replay-repairs: the half rewake leaves the old row open" "$(bash "$OWE" list --bucket "$NB2" | cut -f1 | tr '\n' ' ')" "o1 o2 "
out="$(rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}")"; rc=$?
check "11532-rewake-replay-repairs: the replay returns the successor" "$out:$rc" "o2:0"
check "11532-rewake-replay-repairs: and closes the old row once" "$(jq -rs '[.[] | select(.op == "close")] | map(.ref + ">" + .key) | join(",")' "$F2")" "o1>rewake:o2"
newb; proofstep >/dev/null
rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}" >/dev/null
head -n 2 "$F2" > "$F2.half"; mv "$F2.half" "$F2"
before="$(cat "$F2")"
rewake --id o1 --wake now --reason other >"$WORK/rw.out" 2>&1; rc=$?
check "11532-rewake-conflict-after-half: exit 1" "$rc" "1"
contains "11532-rewake-conflict-after-half: names the successor" "$(cat "$WORK/rw.out")" "o2"
check "11532-rewake-conflict-after-half: nothing written" "$(cat "$F2")" "$before"
newb; proofstep >/dev/null
rewake --id o1 --wake now --reason r >/dev/null
rewake --id o1 --wake date:2026-12-05 --reason other "${SINCE[@]}" >"$WORK/rw.out" 2>&1; rc=$?
check "11532-rewake-conflict: a row closed by a different rewake exits 1" "$rc" "1"
contains "11532-rewake-conflict: and names the successor" "$(cat "$WORK/rw.out")" "o2"

newb
bash "$OWE" add --bucket "$NB2" --chief Z --kind proof --key ACME-9101 --text 'by-hand proof' --metadata '{"due":"2026-12-05"}' >/dev/null
proofstep >/dev/null
for id in o1 o2; do
    before="$(cat "$F2")"
    bash "$OWE" close --bucket "$NB2" --id "$id" --key ACME-9101 >"$WORK/cl.out" 2>&1; rc=$?
    check "11532-plain-close-refused: $id exits 2" "$rc" "2"
    contains "11532-plain-close-refused: $id names the ways forward" "$(cat "$WORK/cl.out")" "--proof-result"
    check "11532-plain-close-refused: $id writes nothing" "$(cat "$F2")" "$before"
done
bash "$OWE" close --bucket "$NB2" --id o2 --key rewake:o9 >/dev/null 2>&1; rc=$?
check "11532-cli-rewake-key-refused: a rewake: key on the public close exits 2" "$rc" "2"
bash "$OWE" add --bucket "$NB2" --chief Z --kind ticket --text 't' >/dev/null
bash "$OWE" close --bucket "$NB2" --id o3 --key rewake:o1 >/dev/null 2>&1; rc=$?
check "11532-cli-rewake-key-refused: on any row" "$rc" "2"
check "11532-proof-close-ok: --proof-result still closes a proof row" "$(bash "$OWE" close --bucket "$NB2" --id o1 --key "$PK" --proof-result PASS --proof-artifact doc:1 >/dev/null 2>&1; echo $?)" "0"
check "11532-proof-close-ok: and writes the PROOF line" "$(cat "$WORK/c2.$PK")" "PROOF o1 PASS 2026-12-01 doc:1"

newb; proofstep >/dev/null; proofstep 'second proof' >/dev/null
VMETA='{"actor":"chief","action":"validate-proof","validation":"pending","owed_refs":["o1"]}'
bash "$OWE" add --bucket "$NB2" --chief Z --kind proof --key ACME-9101 --text 'validate it' --metadata "$VMETA" >/dev/null
before="$(cat "$F2")"
bash "$OWE" close --bucket "$NB2" --id o2 --key validated:o3 >/dev/null 2>&1; rc=$?
check "11532-validated-key-checked: a vid whose owed_refs lacks the row is refused" "$rc" "2"
bash "$OWE" close --bucket "$NB2" --id o1 --key validated:o9 >/dev/null 2>&1; rc=$?
check "11532-validated-key-checked: a vid that is no row is refused" "$rc" "2"
bash "$OWE" close --bucket "$NB2" --id o1 --key validated:o2 >/dev/null 2>&1; rc=$?
check "11532-validated-key-checked: a vid that is no validate-proof row is refused" "$rc" "2"
check "11532-validated-key-checked: refusals write nothing" "$(cat "$F2")" "$before"
bash "$OWE" close --bucket "$NB2" --id o1 --key validated:o3 >/dev/null 2>&1; rc=$?
check "11532-validated-key-checked: a vid that names the row discharges it" "$rc" "0"
check "11532-validated-key-checked: the close row carries the key" "$(tail -n 1 "$F2" | jq -r .key)" "validated:o3"

OUTCOME='{"outcome":{"identity":"'"$(printf 'i%.0s' $(seq 1 64) | tr i a)"'","decision_hash":"'"$(printf 'b%.0s' $(seq 1 64))"'","verdict":"CLOSE","status":"Done","rationale":"r","decision_json":"{}","version_pending":false}}'
printf '%s' "$OUTCOME" | bash "$OWE" close --bucket "$NB2" --id o2 --key ACME-9101 --metadata-stdin >/dev/null 2>&1; rc=$?
check "11532-outcome-only-on-validate-row: a proof row closed with an outcome exits 2" "$rc" "2"
printf '%s' "$OUTCOME" | bash "$OWE" close --bucket "$NB2" --id o3 --key ACME-9101 --metadata-stdin >/dev/null 2>&1; rc=$?
check "11532-outcome-only-on-validate-row: the validate-proof row takes it" "$rc" "0"

newb
bash "$OWE" add --bucket "$NB2" --chief Z --kind proof --key ACME-9101 --text 'no date' >/dev/null 2>&1; rc=$?
check "11532-s3-by-hand-now: a by-hand kind proof row with no due is written" "$rc" "0"
bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9101 --text 'no date' --metadata '{"actor":"proof"}' >/dev/null 2>&1; rc=$?
check "11532-s3-by-hand-now: a step with actor proof and no due is written" "$rc" "0"
now_iso="$(python3 -I -c 'import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"))' "$NOW2")"
check "11532-s3-by-hand-now: each carries a now wake and origin_ts without due" "$(jq -rs '[.[] | select(.op == "add") | (.proof_wake.kind + "|" + (.proof_wake.attempt|tostring) + "|" + .proof_wake.origin_ts + "|" + (has("due")|tostring))] | join(" ")' "$F2")" "now|1|$now_iso|false now|1|$now_iso|false"
bash "$OWE" add --bucket "$NB2" --chief Z --kind proof --text 'keyless' >/dev/null 2>&1; rc=$?
check "11532-s3-keyless-no-wake: a keyless proof row is written" "$rc" "0"
check "11532-s3-keyless-no-wake: and gets no now wake the launcher could never reach" "$(jq -rs '[.[] | select(.text == "keyless")] | .[0] | ((.proof_wake // "none") | tostring)' "$F2")" "none"
bash "$OWE" add --bucket "$NB2" --chief Z --kind proof --key ACME-9101 --text 'dated' --metadata '{"due":"2026-12-05"}' >/dev/null 2>&1; rc=$?
check "11532-s3-by-hand-now: legacy due input is discarded and wakes now" "$(jq -rs '[.[] | select(.text == "dated")] | .[0] | ((has("due")|tostring) + "|" + .proof_wake.kind)' "$F2")" "false|now"
bash "$OWE" add --bucket "$NB2" --chief Z --kind proof --key ACME-9101 --text 'validate' --metadata '{"actor":"chief","action":"validate-proof","validation":"pending"}' >/dev/null 2>&1; rc=$?
check "11532-s3-by-hand-now: a validate-proof row is no proof row and gets no wake" "$(jq -rs '[.[] | select(.text == "validate")] | .[0] | ((.proof_wake // "none") | tostring)' "$F2")" "none"
bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9101 --text 'wake' --metadata '{"actor":"proof","due":"2026-12-05","proof_wake":{"kind":"now","reason":"r","attempt":1,"origin_ts":"2026-12-01T12:00:00Z"}}' >/dev/null 2>&1; rc=$?
check "11532-caller-proof-wake-refused: a caller-supplied proof_wake exits 2" "$rc" "2"
bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9101 --text 'src' --metadata '{"actor":"chief","source_pr":9001}' >/dev/null 2>&1; rc=$?
check "11532-field-source_pr: an integer source_pr is accepted" "$rc" "0"
bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9101 --text 'src' --metadata '{"actor":"chief","source_pr":"x"}' >/dev/null 2>&1; rc=$?
check "11532-field-source_pr: a string is refused" "$rc" "2"
bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9101 --text 'rw' --metadata '{"actor":"chief","rewake_of":"o1"}' >/dev/null 2>&1; rc=$?
check "11532-field-rewake_of: a row id is accepted" "$rc" "0"
bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9101 --text 'rw' --metadata '{"actor":"chief","rewake_of":"x"}' >/dev/null 2>&1; rc=$?
check "11532-field-rewake_of: anything else is refused" "$rc" "2"
for ev in proof-staged proof-wake-expired proof-launch-failed proof-wake-read-failed; do
    bash "$OWE" add --bucket "$NB2" --chief Z --kind ruling --text "ev $ev" --metadata '{"actor":"chief","action":"notify","event":"'"$ev"'"}' >/dev/null 2>&1; rc=$?
    check "11532-event-$ev: accepted" "$rc" "0"
done
bash "$OWE" add --bucket "$NB2" --chief Z --kind ruling --text "ev" --metadata '{"actor":"chief","action":"notify","event":"proof-bogus"}' >/dev/null 2>&1; rc=$?
check "11532-event-other: an unknown event is refused" "$rc" "2"
newb; proofstep >/dev/null
printf '#!/bin/sh\nexit 7\n' > "$WORK/py-crash"; chmod +x "$WORK/py-crash"
before="$(cat "$F2")"
PROOF_WAKE_PYTHON="$WORK/py-crash" bash "$OWE" close --bucket "$NB2" --id o1 --key "$PK" >/dev/null 2>&1; rc=$?
check "11532-close-predicate-crash: a close whose proof-row check crashes exits 4, never a bare close" "$rc" "4"
check "11532-close-predicate-crash: and writes nothing" "$(cat "$F2")" "$before"
PROOF_WAKE_PYTHON="$WORK/py-crash" bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key "$PK" --text undated --metadata '{"actor":"proof"}' >/dev/null 2>&1; rc=$?
check "11532-add-predicate-crash: an add whose proof-row check crashes exits 4, never an undated proof row" "$rc" "4"
check "11532-add-predicate-crash: and writes nothing" "$(cat "$F2")" "$before"
out="$(printf '{"actor":"proof","action":"next-step","proof_rows":["%s"]}' "$(head -c 150000 /dev/zero | tr '\0' x)" | bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key "$PK" --text big --metadata-stdin 2>&1)"; rc=$?
check "11532-add-big-metadata-gets-now: an undated proof row with 150 KB of metadata on stdin is written (exit 0)" "$rc" "0"
check "11532-add-big-metadata-gets-now: and it carries the now wake" "$(jq -rs '.[-1].proof_wake.kind' "$F2")" "now"
printf '#!/bin/sh\nexit 1\n' > "$WORK/py-exit1"; chmod +x "$WORK/py-exit1"
before="$(cat "$F2")"
PROOF_WAKE_PYTHON="$WORK/py-exit1" bash "$OWE" close --bucket "$NB2" --id o1 --key "$PK" >/dev/null 2>&1; rc=$?
check "11532-close-predicate-exit-1: a check that exits 1 with no answer is no proof of not-a-proof-row (exit 4)" "$rc" "4"
PROOF_WAKE_PYTHON="$WORK/py-exit1" bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key "$PK" --text undated --metadata '{"actor":"proof"}' >/dev/null 2>&1; rc=$?
check "11532-add-predicate-exit-1: and so is an add (exit 4)" "$rc" "4"
check "11532-predicate-exit-1: nothing is written" "$(cat "$F2")" "$before"
rewake --id o1 --wake date:2026-12-05 --reason r --since-sha "$SHA40" --since-ts 2026-02-30T10:00:00Z >/dev/null 2>&1; rc=$?
check "11532-rewake-since-ts-calendar: an impossible first since-ts exits 2" "$rc" "2"
newb; proofstep >/dev/null
rewake --id o1 --wake date:2026-12-05 --reason r "${SINCE[@]}" >/dev/null
head -n 2 "$F2" > "$F2.half"; mv "$F2.half" "$F2"
bash "$OWE" close --bucket "$NB2" --id o1 --key "$PK" --proof-result PASS --proof-artifact doc:1 >"$WORK/cl.out" 2>&1; rc=$?
check "11532-close-after-half-rewake: closing the predecessor of a half rewake exits 1" "$rc" "1"
contains "11532-close-after-half-rewake: and names the successor" "$(cat "$WORK/cl.out")" "o2"
unset OWE_JIRA_CLI STUB_DIR OWE_NOW_EPOCH
export OWE_NOW_EPOCH=$NOW

SP="$WORK/supersede"; mkdir -p "$SP"
SPF="$SP/owed.jsonl"
bash "$OWE" add --bucket "$SP" --chief Z --kind proof --key TEST-1 --text 'old proof' --metadata '{"due":"2027-02-01"}' >/dev/null || exit 1
bash "$OWE" add --bucket "$SP" --chief Z --kind proof --key TEST-1 --text 'new proof' --metadata '{"due":"2027-02-01"}' >/dev/null || exit 1
bash "$OWE" add --bucket "$SP" --chief Z --kind proof --key TEST-2 --text 'other key' --metadata '{"due":"2027-02-01"}' >/dev/null || exit 1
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
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'live proof' --metadata '{"due":"2027-02-01"}' >/dev/null || exit 1
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'validate one' --metadata "$vp" >/dev/null || exit 1
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'validate two' --metadata "$vp" >/dev/null || exit 1
bash "$OWE" add --bucket "$SR" --chief Z --kind proof --key TEST-1 --text 'live proof again' --metadata '{"due":"2027-02-01"}' >/dev/null || exit 1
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
bash "$OWE" add --bucket "$SA" --chief Z --kind step --key TEST-1 --text 'proof actor' --metadata '{"actor":"proof","due":"2027-02-01"}' >/dev/null || exit 1
bash "$OWE" add --bucket "$SA" --chief Z --kind step --key TEST-1 --text 'worker actor' --metadata '{"actor":"worker"}' >/dev/null || exit 1
bash "$OWE" add --bucket "$SA" --chief Z --kind step --key TEST-1 --text 'worker action' --metadata '{"actor":"worker","action":"next-step"}' >/dev/null || exit 1
bash "$OWE" close --bucket "$SA" --id o1 --superseded-by o2 >/dev/null 2>&1; rc=$?
check "12245 a row with another actor cannot supersede it" "$rc" "2"
bash "$OWE" close --bucket "$SA" --id o2 --superseded-by o3 >/dev/null 2>&1; rc=$?
check "12245 a row with another action and the same actor cannot supersede it" "$rc" "2"

MR="$WORK/mainrepo"; mkdir -p "$MR"
git -C "$MR" init -q -b main
git -C "$MR" config user.email t@example.invalid
git -C "$MR" config user.name t
git -C "$MR" config commit.gpgsign false
OLD_TS=$((NOW2 - 86400)); NEW_TS=$((NOW2 + 86400))
GIT_AUTHOR_DATE="@$OLD_TS" GIT_COMMITTER_DATE="@$OLD_TS" git -C "$MR" commit -q --allow-empty -m 'older than the FAIL'
OLD_SHA="$(git -C "$MR" rev-parse HEAD)"
GIT_AUTHOR_DATE="@$NEW_TS" GIT_COMMITTER_DATE="@$NEW_TS" git -C "$MR" commit -q --allow-empty -m 'fix [ACME-9101] after the FAIL'
FIX_SHA="$(git -C "$MR" rev-parse HEAD)"
git -C "$MR" checkout -q -b offmain "$OLD_SHA"
GIT_AUTHOR_DATE="@$NEW_TS" GIT_COMMITTER_DATE="@$NEW_TS" git -C "$MR" commit -q --allow-empty -m 'newer but not on main'
OFFMAIN_SHA="$(git -C "$MR" rev-parse HEAD)"
git -C "$MR" checkout -q main
MIR="$WORK/mirror"; mkdir -p "$MIR"
mirror() { printf -- '---\nkey: "%s"\nstatus: "%s"\n---\n' "$1" "$2" > "$MIR/$1.md"; }
export OWE_JIRA_MIRROR="$MIR" OWE_MAIN_REPO="$MR" OWE_MAIN_REF=main OWE_JIRA_CLI="$J2" STUB_DIR="$WORK" OWE_NOW_EPOCH=$NOW2
failclose() { bash "$OWE" close --bucket "$NB2" --chief Z --id "$1" --key "$2" --proof-result "${3:-FAIL}" --proof-artifact doc:1 --ticket "$2"; }
pfod() { jq -rs --arg k "$1" '[.[] | select(.op == "add" and .actor == "chief" and .action == "proof-failed-on-done" and .key == $k)] | length' "$F2"; }

mirror ACME-9101 Done
newb; proofstep >/dev/null; proofstep >/dev/null
failclose o1 ACME-9101 >/dev/null 2>&1; rc=$?
check "12495-fail-close-done: exit 0" "$rc" "0"
check "12495-fail-close-done: one proof-failed-on-done chief row for the key" "$(pfod ACME-9101)" "1"
check "12495-fail-close-done: the row names the failed row and says reopen" "$(jq -rs '[.[] | select(.action == "proof-failed-on-done")] | .[0] | .source_id + "|" + (.text | test("reopen") | tostring)' "$F2")" "o1|true"
check "12495-fail-close-done: the row is a chief step, not a proof row" "$(jq -rs '[.[] | select(.action == "proof-failed-on-done")] | .[0] | .actor + "|" + .kind' "$F2")" "chief|step"
before="$(cat "$F2")"
rewake --id o2 --wake now --reason r >"$WORK/rw.out" 2>&1; rc=$?
check "12495-rewake-no-fix: a sibling rewake after FAIL on Done exits 2" "$rc" "2"
contains "12495-rewake-no-fix: names --fix-sha" "$(cat "$WORK/rw.out")" "--fix-sha"
check "12495-rewake-no-fix: nothing written" "$(cat "$F2")" "$before"
rewake --id o2 --wake now --reason r --fix-sha "$OLD_SHA" >"$WORK/rw.out" 2>&1; rc=$?
check "12495-rewake-old-fix: a commit older than the FAIL exits 2" "$rc" "2"
rewake --id o2 --wake now --reason r --fix-sha "$OFFMAIN_SHA" >"$WORK/rw.out" 2>&1; rc=$?
check "12495-rewake-off-main: a newer commit not on main exits 2" "$rc" "2"
rewake --id o2 --wake now --reason r --fix-sha 0123456789abcdef0123456789abcdef01234567 >"$WORK/rw.out" 2>&1; rc=$?
check "12495-rewake-no-commit: an unknown sha exits 2" "$rc" "2"
check "12495-rewake-refusals: nothing written" "$(cat "$F2")" "$before"
out="$(rewake --id o2 --wake now --reason r --fix-sha "$FIX_SHA" 2>"$WORK/rw.err")"; rc=$?
check "12495-rewake-new-fix (control): a newer commit on main passes" "$rc" "0"
check "12495-rewake-new-fix (control): prints the successor" "$out" "o4"

GIT_AUTHOR_DATE="@$((NOW2 - 600))" GIT_COMMITTER_DATE="@$((NOW2 - 600))" git -C "$MR" commit -q --allow-empty -m 'fix [ACME-9101] built before the FAIL (#77)'
QUEUED_SHA="$(git -C "$MR" rev-parse HEAD)"
newb; proofstep >/dev/null; proofstep >/dev/null
failclose o1 ACME-9101 >/dev/null 2>&1
echo "echo $((NOW2 - 300))" > "$WORK/landed-gh"
LANDED_AT_GH="$WORK/landed-gh" rewake --id o2 --wake now --reason r --fix-sha "$QUEUED_SHA" >/dev/null 2>&1; rc=$?
check "14876-rewake-merged-before: a fix merged before the FAIL exits 2" "$rc" "2"
echo "echo $((NOW2 + 600))" > "$WORK/landed-gh"
LANDED_AT_GH="$WORK/landed-gh" rewake --id o2 --wake now --reason r --fix-sha "$QUEUED_SHA" >/dev/null 2>&1; rc=$?
check "14876-rewake-merged-after: a fix built before the FAIL and merged after it passes" "$rc" "0"

mirror ACME-9101 "In Progress"
newb; proofstep >/dev/null; proofstep >/dev/null
failclose o1 ACME-9101 >/dev/null 2>&1; rc=$?
check "12495-fail-close-open (control): exit 0" "$rc" "0"
check "12495-fail-close-open (control): no proof-failed-on-done row" "$(pfod ACME-9101)" "0"
out="$(rewake --id o2 --wake now --reason r)"; rc=$?
check "12495-rewake-open-ticket (control): rewake with no fix-sha passes" "$rc" "0"

mirror ACME-9101 Done
newb; proofstep >/dev/null; proofstep >/dev/null
failclose o1 ACME-9101 PASS >/dev/null 2>&1; rc=$?
check "12495-pass-close-done (control): exit 0" "$rc" "0"
check "12495-pass-close-done (control): no proof-failed-on-done row" "$(pfod ACME-9101)" "0"
out="$(rewake --id o2 --wake now --reason r)"; rc=$?
check "12495-rewake-after-pass (control): rewake passes" "$rc" "0"

newb; proofstep >/dev/null
bash "$OWE" add --bucket "$NB2" --chief Z --kind step --key ACME-9102 --text 'another ticket' --metadata '{"actor":"proof","due":"2026-12-05","action":"next-step","source_pr":9002}' >/dev/null
mirror ACME-9101 Done
failclose o1 ACME-9101 >/dev/null 2>&1; rc=$?
check "12495-rewake-other-key (control): the FAIL close itself succeeded" "$rc" "0"
check "12495-rewake-other-key (control): the failed key has its guard row" "$(pfod ACME-9101)" "1"
out="$(rewake --id o2 --wake now --reason r)"; rc=$?
check "12495-rewake-other-key (control): a FAIL on one key does not block another key" "$rc" "0"

CB="$WORK/cascade"; mkdir -p "$CB"
cascade_add() { bash "$OWE" add --bucket "$CB" --chief Z "$@" >/dev/null || fail "13212 fixture add"; }
notice() { cascade_add --kind ruling --text "$2" --metadata "{\"actor\":\"$3\",\"action\":\"notify\",\"event\":\"$4\",\"source_id\":\"$1\"}"; }
open_ids() { bash "$OWE" list --bucket "$CB" --json | jq -r '[.[].id] | join(",")'; }
cascade_add --kind step --key TEST-1 --text 'the source step'
notice o1 'an ask' operator operator-digest
notice o1 'a notice' chief proof-staged
notice o10 'an ask of another row' operator operator-digest
cascade_add --kind step --key TEST-2 --text 'a step of the same source' --metadata '{"actor":"chief","action":"next-step","source_id":"o1"}'
bash "$OWE" close --bucket "$CB" --id o2 --key telegram-msg-1 >/dev/null 2>&1; rc=$?
check "13212 closing a notice exits 0" "$rc" "0"
check "13212 closing a notice leaves its source open" "$(open_ids)" "o1,o3,o4,o5"
notice o1 'a second ask' operator operator-digest
bash "$OWE" close --bucket "$CB" --id o1 --key TEST-1 >/dev/null 2>&1; rc=$?
check "13212 closing the source exits 0" "$rc" "0"
check "13212 closing the source closes its open notices and nothing else" "$(open_ids)" "o4,o5"
check "13212 the closed notices name the source" "$(jq -r 'select(.op == "close" and (.ref == "o3" or .ref == "o6")) | .key' "$CB/owed.jsonl" | sort -u)" "source-closed:o1"
check "13212 the notice closed earlier keeps its one close row" "$(jq -r 'select(.op == "close" and .ref == "o2") | .key' "$CB/owed.jsonl")" "telegram-msg-1"
notice o5 'an ask of the old step' operator operator-digest
cascade_add --kind step --key TEST-2 --text 'the newer step' --metadata '{"actor":"chief","action":"next-step"}'
bash "$OWE" close --bucket "$CB" --id o5 --superseded-by o8 >/dev/null 2>&1; rc=$?
check "13212 superseding the source exits 0" "$rc" "0"
check "13212 superseding the source closes its notice" "$(open_ids)" "o4,o8"
notice o8 'an ask of the replaced step' operator operator-digest
out="$(bash "$OWE" replace --bucket "$CB" --chief Z --id o8 --text 'the replaced step' 2>&1)"; rc=$?
check "13212 replacing the source prints the new id" "$rc|$out" "0|o10"
check "13212 replacing the source closes its notice" "$(open_ids)" "o4,o10"
export OWE_NOW_EPOCH=$NOW
XR="$WORK/13230-off"
mkroute "$XR" false no
X="$WORK/13230"; mkdir -p "$X"
XF="$X/owed.jsonl"
xadd() { bash "$OWE" add --bucket "$X" --chief Z "$@"; }
xrep() { OWE_AFKSUDO_ROOT="$XR" bash "$OWE" replace --bucket "$X" --chief Y "$@"; }
xrow() { jq -cs --arg id "$1" '[.[] | select(.op == "add" and .id == $id)] | .[0] // {}' "$XF"; }
xopen() { bash "$OWE" list --bucket "$X" | cut -f1 | tr '\n' ' '; }
xref() {
    local name="$1" want="$2" msg="$3" before out rc; shift 3
    before="$(cat "$XF")"
    out="$(xrep "$@" 2>&1)"; rc=$?
    check "13230-replace $name exits $want" "$rc" "$want"
    contains "13230-replace $name says why" "$out" "$msg"
    check "13230-replace $name leaves the ledger" "$(cat "$XF")" "$before"
}
XI=$(printf 13230 | sha256sum | cut -d' ' -f1)
XMETA='{"actor":"operator","due":"2027-02-01","capability":"own-account","source_id":"o9","wake":"w"}'
xadd --kind step --key PROJ-1 --text 'old step' --identity "$XI" --metadata "$XMETA" >/dev/null
out="$(xrep --id o1 --text 'new step' --metadata '{"actor":"chief","due":"2027-03-01","wake":null,"action":"next-step","answers":"o9","next_action":"do it"}' 2>&1)"; rc=$?
check "13230-replace exits 0" "$rc" "0"
check "13230-replace prints the new id" "$out" "o2"
check "13230-replace copies key and kind" "$(xrow o2 | jq -r '[.key, .kind] | join(" ")')" "PROJ-1 step"
check "13230-replace takes text and chief from the command" "$(xrow o2 | jq -r '[.text, .chief] | join("|")')" "new step|Y"
check "13230-replace lays --metadata over the old fields" "$(xrow o2 | jq -r '[.actor, .due, .capability, .source_id, .answers, .next_action] | join("|")')" "chief|2027-03-01|own-account|o9|o9|do it"
check "13230-replace null drops a field" "$(xrow o2 | jq -r 'has("wake")')" "false"
check "13230-replace gives a step row next-step" "$(xrow o2 | jq -r .action)" "next-step"
check "13230-replace does not copy the identity" "$(xrow o2 | jq -r 'has("identity")')" "false"
check "13230-replace writes the close that supersede writes" "$(tail -n 1 "$XF" | jq -r '[.op, .ref, .superseded_by, .key, .chief] | join(" ")')" "close o1 o2 PROJ-1 Y"
check "13230-replace leaves one row open" "$(xopen)" "o2 "
before="$(cat "$XF")"
out="$(xadd --kind step --key PROJ-1 --text 'old step' --identity "$XI" --metadata "$XMETA" 2>&1)"
check "13230-replace the old identity still answers a replay" "$out" "o1"
check "13230-replace the replay appends nothing" "$(cat "$XF")" "$before"

xref "unknown row" 1 "no open row" --id o99 --text t
xref "replaced row" 1 "replaced by o2" --id o1 --text t
xadd --kind ticket --text 'to close' >/dev/null
bash "$OWE" close --bucket "$X" --id o3 --key PROJ-3 >/dev/null
xref "closed row" 1 "no open row" --id o3 --text t
xref "no chief" 2 "needs --chief" --id o2 --chief '' --text t
xref "empty text" 2 "non-empty --text" --id o2 --text ''
xref "two-line text" 2 "one line" --id o2 --text $'a\nb'
xref "--key" 2 "replace takes no" --id o2 --text t --key PROJ-9
xref "--kind" 2 "replace takes no" --id o2 --text t --kind ticket
xref "--identity" 2 "replace takes no" --id o2 --text t --identity "$XI"
for flag in --proof-result --proof-artifact --ticket --superseded-by; do
    xref "$flag" 2 "replace takes no" --id o2 --text t "$flag" x
done
for meta in '{"unknown":1}' '{"op":"close"}' '{"kind":"ticket"}' '{"actor":"nobody"}' '{"due":"soon"}' '{"answers":1}' '[1]' '{}{}'; do
    xref "metadata $meta" 2 "refused metadata field or value" --id o2 --text t --metadata "$meta"
done
xref "dropping next-step" 2 "action" --id o2 --text t --metadata '{"action":null}'
xadd --kind ruling --text 'a ruling' --metadata '{"actor":"chief"}' >/dev/null
xref "a ruling row given notify" 2 "action" --id o4 --text t --metadata '{"action":"notify"}'
xadd --kind ruling --text 'a notice' --metadata '{"actor":"chief","action":"notify"}' >/dev/null
xref "an old notify row" 2 "action" --id o5 --text t

out="$(xrep --id o4 --text 'ruling again' 2>&1)"; rc=$?
check "13230-replace with no --metadata copies the old fields" "$rc|$out|$(xrow o6 | jq -r '.actor + " " + .kind')" "0|o6|chief ruling"
check "13230-replace a keyless row is closed under the new id" "$(tail -n 1 "$XF" | jq -r '.key')" "o6"
out="$(printf '{"actor":"operator","next_action":"sign it"}' | xrep --id o6 --text 'from stdin' --metadata-stdin 2>&1)"; rc=$?
check "13230-replace --metadata-stdin is accepted" "$rc|$out|$(xrow o7 | jq -r .next_action)" "0|o7|sign it"
xref "--metadata beside --metadata-stdin" 2 "usage:" --id o7 --text t --metadata '{}' --metadata-stdin

out="$(xadd --kind step --text 'with answers' --metadata '{"actor":"chief","answers":"o7"}' 2>&1)"; rc=$?
check "13230-replace add accepts answers" "$rc|$out" "0|o8"

before="$(cat "$XF")"
for case_row in 'text|proof (op-request docker): owed|{"actor":"operator"}' \
    'next_action|run it|{"actor":"operator","next_action":"op-request docker"}' \
    'end of the text beside a next_action|owed: op-request docker|{"actor":"operator","next_action":"then tell the chief"}' \
    'second line of next_action|run it|{"actor":"operator","next_action":"first line\nop-request docker"}' \
    'text before &&|op-request docker && report back|{"actor":"operator"}' \
    'next_action before a single &|run it|{"actor":"operator","next_action":"op-request docker & report back"}'; do
    IFS='|' read -r where xtext xmeta <<< "$case_row"
    out="$(OWE_AFKSUDO_ROOT="$XR" xadd --kind step --text "$xtext" --metadata "$xmeta" 2>&1)"; rc=$?
    check "13230-replace add refuses an op in the $where" "$rc" "2"
    contains "13230-replace add names the refused op in the $where" "$out" "was not filed"
done
check "13230-replace refused op rows append nothing" "$(cat "$XF")" "$before"
xref "an op in the text, actor kept" 2 "was not filed" --id o7 --text 'proof (op-request docker): owed'
xref "an op in next_action, actor kept" 2 "was not filed" --id o7 --text t --metadata '{"next_action":"op-request docker"}'
xref "an op on the second line of next_action" 2 "was not filed" --id o7 --text t --metadata '{"next_action":"first line\nop-request docker"}'
xref "an op before && in next_action" 2 "was not filed" --id o7 --text t --metadata '{"next_action":"op-request docker && report back"}'
xref "an op before a pipe in next_action" 2 "was not filed" --id o7 --text t --metadata '{"next_action":"op-request docker | tee log"}'
xref "an op at the end of the text beside a next_action" 2 "was not filed" --id o7 --text 'owed: op-request docker'

XB="$WORK/13230-bad"; mkdir -p "$XB/junk" "$XB/dir/owed.jsonl" "$XB/ro" "$XB/none"
printf 'not json\n' > "$XB/junk/owed.jsonl"
bash "$OWE" add --bucket "$XB/ro" --chief Z --kind ticket --text x >/dev/null
chmod 400 "$XB/ro/owed.jsonl"
for case_row in 'junk|4|unreadable' 'dir|4|unreadable' 'ro|4|ermission denied' 'none|1|no open row'; do
    IFS='|' read -r where want msg <<< "$case_row"
    if [ "$where" = ro ] && [ "$(id -u)" = 0 ]; then echo "SKIP: 13230-replace ledger ro (root can write a read-only file)"; continue; fi
    before="$(cat "$XB/$where/owed.jsonl" 2>/dev/null || echo -)"
    out="$(bash "$OWE" replace --bucket "$XB/$where" --chief Y --id o1 --text t 2>&1)"; rc=$?
    check "13230-replace ledger $where exits $want" "$rc" "$want"
    contains "13230-replace ledger $where says why" "$out" "$msg"
    check "13230-replace ledger $where is left alone" "$(cat "$XB/$where/owed.jsonl" 2>/dev/null || echo -)" "$before"
done

XN="$WORK/13230-count"; mkdir -p "$XN/bin" "$XN/b"
cat > "$XN/bin/jq" <<EOF
#!/bin/sh
for a in "\$@"; do [ "\$a" != '[.[] | select(.op == "add")] | length' ] || exit 5; done
exec "$(command -v jq)" "\$@"
EOF
chmod +x "$XN/bin/jq"
bash "$OWE" add --bucket "$XN/b" --chief Z --kind step --key PROJ-6 --text 'counted' --metadata '{"actor":"chief"}' >/dev/null
before="$(cat "$XN/b/owed.jsonl")"
for args in 'replace --id o1' 'add --kind ticket'; do
    # shellcheck disable=SC2086
    out="$(PATH="$XN/bin:$PATH" bash "$OWE" $args --bucket "$XN/b" --chief Y --text again 2>&1)"; rc=$?
    check "13230-count ${args%% *} exits 4 when the rows cannot be counted" "$rc" "4"
    contains "13230-count ${args%% *} says why" "$out" "cannot count the rows"
    check "13230-count ${args%% *} writes nothing" "$(cat "$XN/b/owed.jsonl")" "$before"
done

race13230() {
    local label="$1" path="$2" dir="$WORK/13230-race-$3" n winner
    mkdir -p "$dir/out"
    bash "$OWE" add --bucket "$dir" --chief Z --kind step --key PROJ-2 --text 'raced' >/dev/null
    for n in 1 2 3 4 5 6 7 8; do
        (PATH="$path" "$(command -v bash)" "$OWE" replace --bucket "$dir" --chief "Y$n" --id o1 --text "by $n" > "$dir/out/$n.out" 2> "$dir/out/$n.err"; echo "$?" > "$dir/out/$n.rc") &
    done
    wait
    winner="$(cat "$dir"/out/*.out)"
    check "$label one of eight exits 0" "$(cat "$dir"/out/*.rc | grep -c '^0$')" "1"
    check "$label seven of eight exit 1" "$(cat "$dir"/out/*.rc | grep -c '^1$')" "7"
    check "$label one new row is open" "$(bash "$OWE" list --bucket "$dir" | cut -f1)" "o2"
    check "$label every refusal names the winner" "$(cat "$dir"/out/*.err | grep -c "replaced by ${winner:-none}\$")" "7"
}
race13230 13230-replace-race "$PATH" flock

XC="$WORK/13230-cut"; mkdir -p "$XC"
bash "$OWE" add --bucket "$XC" --chief Z --kind step --key PROJ-4 --text 'cut me' >/dev/null
bash "$OWE" replace --bucket "$XC" --chief Y --id o1 --text 'cut new' >/dev/null 2>&1
check "13230-replace-cut two lines were appended" "$(wc -l < "$XC/owed.jsonl" | tr -d ' ')" "3"
head -n 2 "$XC/owed.jsonl" > "$XC/cut" && mv "$XC/cut" "$XC/owed.jsonl"
check "13230-replace-cut the old row is still open, beside the new one" "$(bash "$OWE" list --bucket "$XC" | cut -f1 | tr '\n' ' ')" "o1 o2 "

XP="$X"; X="$WORK/13230-proof"; XF="$X/owed.jsonl"; mkdir -p "$X"
xadd --kind proof --key PROJ-5 --text 'live proof' >/dev/null
xadd --kind step --text 'proof actor' --metadata '{"actor":"proof"}' >/dev/null
xadd --kind step --text 'a step' >/dev/null
xadd --kind ruling --text 'a ruling' >/dev/null
xadd --kind ticket --text 'a ticket' >/dev/null
xref "-proof a kind proof row" 2 "proof row" --id o1 --text t --metadata '{"actor":"chief"}'
xref "-proof a step with actor proof" 2 "proof row" --id o2 --text t --metadata '{"actor":"chief"}'
for id in o3 o4 o5; do
    xref "-proof $id would get actor proof" 2 "proof row" --id "$id" --text t --metadata '{"actor":"proof"}'
done
X="$XP"; XF="$X/owed.jsonl"

NF2="$WORK/13230-noflock-bin"; mkdir -p "$NF2"
for _t in jq date sh rm sleep mktemp dirname bash python3 sed; do ln -s "$(command -v "$_t")" "$NF2/$_t"; done
out="$(PATH="$NF2" "$(command -v bash)" "$OWE" replace --bucket "$X" --chief Y --id o7 --text 'no flock' 2>&1)"; rc=$?
check "13230-replace-nolock replaces" "$rc|$out" "0|o9"
out="$(printf '{"wake":"later"}' | PATH="$NF2" "$(command -v bash)" "$OWE" replace --bucket "$X" --chief Y --id o9 --text 'no flock stdin' --metadata-stdin 2>&1)"; rc=$?
check "13230-replace-nolock takes metadata from stdin" "$rc|$out|$(xrow o10 | jq -r .wake)" "0|o10|later"
out="$(PATH="$NF2" "$(command -v bash)" "$OWE" replace --bucket "$X" --chief Y --id o9 --text t 2>&1)"; rc=$?
check "13230-replace-nolock a replaced row exits 1" "$rc" "1"
contains "13230-replace-nolock and names the successor" "$out" "replaced by o10"
check "13230-replace-nolock removes its lock file" "$([ -e "$XF.lock" ] && echo present || echo absent)" "absent"
mkdir "$XF.lock"
before="$(cat "$XF")"
out="$(PATH="$NF2" "$(command -v bash)" "$OWE" replace --bucket "$X" --chief Y --id o10 --text t 2>&1)"; rc=$?
check "13230-replace-nolock a ledger that cannot be locked exits 4" "$rc" "4"
check "13230-replace-nolock and writes nothing" "$(cat "$XF")" "$before"
rmdir "$XF.lock"
race13230 13230-replace-nolock-race "$NF2" noflock

J3="$WORK/jira-stub3"
cat > "$J3" <<'STUB'
#!/bin/sh
echo "$1 $2" >> "$STUB_DIR/calls3.log"
case "$1" in
    comment)
        if [ "$3" = --adf-file ]; then
            text="$(jq -r '.content[].content[].text' "$4")" || exit 1
            printf '%s\n' "$text" | sed 's/[[:blank:]]*$//' >> "$STUB_DIR/c3.$2"
        else
            case "$3" in "PROOF "*" OVERTAKEN "*) exit 1 ;; esac
            printf '%s\n' "$3" >> "$STUB_DIR/c3.$2"
        fi ;;
    comments) cat "$STUB_DIR/c3.$2" 2>/dev/null; exit 0 ;;
esac
STUB
chmod +x "$J3"
export OWE_JIRA_CLI="$J3" OWE_NOW_EPOCH=1800000000
OB="$WORK/over"; mkdir -p "$OB"; OF="$OB/owed.jsonl"; C3="$WORK/c3.ACME-3361"
oadd() { local m="${2:-}"; [ -n "$m" ] || m='{}'; bash "$OWE" add --bucket "$OB" --chief Z --kind "${1:-proof}" --key ACME-3361 --text 'live proof' --metadata "$m"; }
oclose() { bash "$OWE" close --bucket "$OB" --key ACME-3361 "$@"; }
odated() { python3 -I "$HERE/proof_wake.py" dated --bucket "$OB" --now 1800000000; }
oadd proof '{"source_pr":9001}' >/dev/null
R='ruled: the _old_ route is gone (see **doc** *2*)'
mirror ACME-3361 Done
before="$(cat "$OF")" # read-sink-ok: the test's own scratch file
orefused() {
    local want="$1"; shift
    oclose "$@" >"$WORK/ov.out" 2>&1; rc=$?
    grep -qF -- "$want" "$WORK/ov.out" || rc="$rc, said: $(cat "$WORK/ov.out")"
}
orefused 'needs --ruling' --chief Z --id o1 --proof-result OVERTAKEN
check "13361 OVERTAKEN with no ruling text is refused for that" "$rc" "2"
orefused 'needs --ruling' --chief Z --id o1 --proof-result OVERTAKEN --ruling ''
check "13361 an empty ruling text is refused for that" "$rc" "2"
orefused 'needs --ruling' --chief Z --id o1 --proof-result OVERTAKEN --ruling '   '
check "13361 a blank ruling text is refused for that" "$rc" "2"
orefused 'must be one line with no control character' --chief Z --id o1 --proof-result OVERTAKEN --ruling $'two\nlines'
check "13361 a ruling with a line break is refused for that" "$rc" "2"
orefused 'needs --chief' --id o1 --proof-result OVERTAKEN --ruling "$R"
check "13361 OVERTAKEN with nobody named as ruling is refused for that" "$rc" "2"
orefused 'needs --chief' --chief '' --id o1 --proof-result OVERTAKEN --ruling "$R"
check "13361 an empty --chief is refused for that" "$rc" "2"
orefused 'takes no --proof-artifact' --chief Z --id o1 --proof-result OVERTAKEN --ruling "$R" --proof-artifact doc:1
check "13361 OVERTAKEN takes no proof file" "$rc" "2"
orefused '--ruling goes only with' --chief Z --id o1 --proof-result PASS --proof-artifact doc:1 --ruling "$R"
check "13361 PASS takes no ruling" "$rc" "2"
check "13361 every refusal leaves the row open" "$(cat "$OF")" "$before" # read-sink-ok: the test's own scratch file
check "13361 every refusal posts nothing" "$(cat "$C3" 2>/dev/null)" "" # read-sink-ok: the test's own scratch file
oclose --chief Z --id o1 --proof-result OVERTAKEN --ruling "$R" >"$WORK/ov.out" 2>&1; rc=$?
check "13361 OVERTAKEN with a ruling closes the row" "$rc" "0"
check "13361 the ledger line holds result, text and author" "$(jq -rs '.[-1] | [.op, .ref, .proof_result, .ruling, .ruled_by] | join("|")' "$OF")" "close|o1|OVERTAKEN|$R|Z"
check "13361 the ticket comment holds text and author verbatim" "$(cat "$C3")" "PROOF o1 OVERTAKEN 2027-01-15 ruled-by=Z: $R" # read-sink-ok: the test's own scratch file
check "13361 on a Done ticket no proof-failed row opens" "$(jq -s '[.[] | select(.action == "proof-failed-on-done")] | length' "$OF")" "0"
check "13361 an overtaken row is not counted as run" "$(odated)" "0/0"
oadd >/dev/null
Q="the chief's \"no\" covers it \\ all"
oclose --chief Z --id o2 --proof-result OVERTAKEN --ruling "$Q" >/dev/null 2>&1; rc=$?
check "13361 a ruling with quotes and a backslash is kept as it is" "$rc|$(jq -rs '.[-1].ruling' "$OF")|$(tail -n 1 "$C3")" "0|$Q|PROOF o2 OVERTAKEN 2027-01-15 ruled-by=Z: $Q" # read-sink-ok: the test's own scratch files
oadd >/dev/null
LONG="$(printf 'word%.0s ' $(seq 1 1000))end"
oclose --chief Z --id o3 --proof-result OVERTAKEN --ruling "$LONG" >/dev/null 2>&1; rc=$?
check "13361 a very long ruling is one whole comment line" "$rc|$(tail -n 1 "$C3")" "0|PROOF o3 OVERTAKEN 2027-01-15 ruled-by=Z: $LONG" # read-sink-ok: the test's own scratch file
oadd >/dev/null
n="$(grep -c '^comment ' "$WORK/calls3.log")"
printf 'PROOF o4 OVERTAKEN 2027-01-15 ruled-by=Z: ruled and more\n' >> "$C3"
oclose --chief Z --id o4 --proof-result OVERTAKEN --ruling ruled >/dev/null 2>&1; rc=$?
check "13361 a longer line on the ticket is not read back as this one" "$rc|$(grep -c '^comment ' "$WORK/calls3.log")" "0|$((n + 1))"
oadd ticket >/dev/null
before="$(cat "$OF")" # read-sink-ok: the test's own scratch file
orefused 'only a proof row closes as OVERTAKEN' --chief Z --id o5 --proof-result OVERTAKEN --ruling ruled
check "13361 a row that is no proof row is not closed as OVERTAKEN" "$rc|$(cat "$OF")" "2|$before" # read-sink-ok: the test's own scratch file
oadd proof '{"source_pr":9001}' >/dev/null
oclose --chief Z --id o6 --proof-result PASS --proof-artifact doc:1 >/dev/null 2>&1; rc=$?
check "13361 (control) PASS closes as before" "$rc|$(jq -rs '.[-1] | has("proof_result")' "$OF")" "0|false"
check "13361 (control) and a passed row is counted as run" "$(odated)" "0/1"
oadd >/dev/null
oclose --chief Z --id o7 --proof-result FAIL --proof-artifact doc:1 >/dev/null 2>&1; rc=$?
check "13361 (control) FAIL on a Done ticket still opens the proof-failed row" "$rc|$(jq -s '[.[] | select(.action == "proof-failed-on-done")] | length' "$OF")" "0|1"
quoting="$(oadd)"; quoted="$(oadd)"
oclose --chief Z --id "$quoting" --proof-result OVERTAKEN --ruling "as PROOF $quoted PASS 2027-01-15 doc:1 showed" >/dev/null 2>&1; rc=$?
check "13361 the close that quotes a PASS line goes through" "$rc" "0"
oclose --chief Z --id "$quoted" --proof-result PASS --proof-artifact doc:1 >/dev/null 2>&1; rc=$?
check "13361 a PASS line quoted in a ruling is not read back as that row's proof" "$rc|$(tail -n 1 "$C3")" "0|PROOF $quoted PASS 2027-01-15 doc:1" # read-sink-ok: the test's own scratch file
noart="$(oadd)"; before="$(cat "$OF")" # read-sink-ok: the test's own scratch file
orefused 'takes no --proof-artifact' --chief Z --id "$noart" --proof-result OVERTAKEN --ruling ruled --proof-artifact ''
check "13361 OVERTAKEN refuses an empty --proof-artifact too" "$rc|$(cat "$OF")" "2|$before" # read-sink-ok: the test's own scratch file
blank="$(oadd)"
oclose --chief 'Z  ' --id "$blank" --proof-result OVERTAKEN --ruling 'the route is gone  ' >/dev/null 2>&1; rc=$?
check "13361 blanks at the end of the ruling and the ruler are cut" "$rc|$(jq -rs '.[-1] | [.ruling, .ruled_by] | join("|")' "$OF")|$(tail -n 1 "$C3")" "0|the route is gone|Z|PROOF $blank OVERTAKEN 2027-01-15 ruled-by=Z: the route is gone" # read-sink-ok: the test's own scratch files
both="$(oadd)"
vrow="$(oadd proof "{\"actor\":\"chief\",\"action\":\"validate-proof\",\"validation\":\"pending\",\"owed_refs\":[\"$both\"]}")"
before="$(cat "$OF")"; said="$(cat "$C3")" # read-sink-ok: the test's own scratch files
orefused 'a validated: key does not go with' --chief Z --id "$both" --key "validated:$vrow" --proof-result OVERTAKEN --ruling ruled
check "13361 a validated: key with OVERTAKEN is refused before the ticket hears of it" "$rc|$(cat "$OF")|$(cat "$C3")" "2|$before|$said" # read-sink-ok: the test's own scratch files
unset OWE_JIRA_CLI

W="$WORK/waits"; mkdir -p "$W"
H64="$(printf '%064d' 7)"
T='"thread:delegated-task:abc"'
wait_row() { printf '{"ticket":%s,"head":%s,"waits_for":%s,"taker":%s}' "$1" "$2" "$3" "$4"; }
wadd() { bash "$OWE" add --bucket "$W" --chief Z --kind "${2:-step}" --text waits --metadata "$1" >/dev/null 2>&1; echo $?; }
while IFS='|' read -r want name json; do
    check "13815 $name" "$(wadd "$json")" "$want"
done <<ROWS
0|a commit head and a merge|$(wait_row '"ACME-1"' '"0123abc"' '"merged:ACME-2"' "$T")
0|a patch head and a thread's end|$(wait_row '"ACME-1"' "{\"path\":\"/x/a.patch\",\"sha256\":\"$H64\"}" '"ended:mcp:launch:1f"' '"862788c1-baf3-4698-baa1-b05e0e599a75"')
0|somebody's word and no taker|$(wait_row '"ACME-1"' '"0123abc"' '"word:maintainer"' '""')
2|a role as taker|$(wait_row '"ACME-1"' '"0123abc"' '"merged:ACME-2"' '"lead-merge"')
2|a head that is no commit|$(wait_row '"ACME-1"' '"my-branch"' '"merged:ACME-2"' "$T")
2|a patch with no sha256|$(wait_row '"ACME-1"' '{"path":"/x/a.patch"}' '"merged:ACME-2"' "$T")
2|a wait for something else|$(wait_row '"ACME-1"' '"0123abc"' '"after:ACME-2"' "$T")
2|a merge with no ticket key|$(wait_row '"ACME-1"' '"0123abc"' '"merged:soon"' "$T")
2|a ticket that is no key|$(wait_row '"the fold"' '"0123abc"' '"merged:ACME-2"' "$T")
2|a row without a taker field|{"ticket":"ACME-1","head":"0123abc","waits_for":"merged:ACME-2"}
ROWS
check "13815 only a step row waits" "$(wadd "$(wait_row '"ACME-1"' '"0123abc"' '"merged:ACME-2"' "$T")" ticket)" "2"
check "13815 a second open row has no taker" "$(wadd "$(wait_row '"ACME-3"' '"7654321"' '"merged:ACME-2"' '""')")" "0"
names() { node "$(dirname "$OWE")/../../state/merge-waits.mjs" --bucket "$W" --pr 42 --title "$1" --contract yes; }
check "13815 a merged title frees both rows" "$(names 'fix: [ACME-2]')" "free now: ACME-1 @0123abc, taker thread:delegated-task:abc (row o1, waited for ACME-2)
free now: ACME-3 @7654321, taker none (row o4, waited for ACME-2)"
check "13815 a revert frees nothing" "$(names 'Revert "fix: [ACME-2]"')" ""
bash "$OWE" close --bucket "$W" --id o1 --key ACME-2 >/dev/null || exit 1
check "13815 closed waits stay closed and secondary tickets may be partial" "$(names 'fix: [ACME-4] [ACME-2]')" "free now: ACME-3 @7654321, taker none (row o4, waited for ACME-2, which this merge may not complete)"

printf '%s\n' "$fails" > "$WORK/proof.failures"
)
proof_status=$?
wait "$ledger_pid" && [ "$proof_status" -eq 0 ] || exit 1
fails=$(( $(<"$WORK/ledger.failures") + $(<"$WORK/proof.failures") ))
[ "$fails" -eq 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "test-owe: all checks passed"
