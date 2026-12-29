#!/usr/bin/env bash
# Promise: secret-scan.mjs flags every key, credential and identity shape in each of its five views alone and together, and passes the paired clean twins.
# Layer: node CLI driven from shell, one fixture file per rule, view and clean twin, scanned in batches.
# Nearest test: scripts/handover/chief-kit/test-redact.sh covers the console redactor; it has no views, no rule matrix and no identity rules.
# shellcheck disable=SC2015,SC2016,SC2086
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (requires GNU find/stat/date)" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SCAN="$ROOT/scripts/evidence/secret-scan.mjs"
P=0
FAILN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
has() { local cls="$1" out; shift; out="$(node "$SCAN" "$@" 2>&1)"; grep -q "^$cls " <<< "$out"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }

command -v node >/dev/null 2>&1 || { echo "FAIL - node is missing" >&2; exit 1; }
[ -f "$SCAN" ] || { echo "FAIL - $SCAN does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
SUITE="$(himmel_tmp_mkdir test-secret-scan)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'chmod -R u+rwX "$SUITE"; rm -rf "$SUITE"' EXIT
export TMPDIR="$SUITE" HOME="$SUITE/home" EVIDENCE_RUN_DIR="$SUITE/run" EVIDENCE_STATE_DIR="$SUITE/state"
mkdir -p "$HOME/himmel_tmp" "$EVIDENCE_RUN_DIR" && mkdir -m 0700 "$HOME/himmel_tmp/evidence"
: > "$HOME/himmel_tmp/evidence/.sentinel"
touch -t 202001020304 "$HOME/himmel_tmp/evidence/.sentinel" "$HOME/himmel_tmp/evidence"
case "$HOME$EVIDENCE_RUN_DIR$EVIDENCE_STATE_DIR" in *"$SUITE"*"$SUITE"*"$SUITE"*) pass "scratch roots sit under the disk scratch" ;; *) bad "scratch roots" ;; esac
if himmel_tmp_ram "$SUITE"; then bad "scratch is RAM-backed"; else pass "scratch is disk-backed"; fi

F="$SUITE/fx"
mkdir -p "$F"
rep() { printf '%*s' "$2" '' | tr ' ' "$1"; }
pad() { rep ' ' "$1"; }

LISTS="$SUITE/lists"
mkdir -p "$LISTS"
addl() { printf '%s\t%s\n' "$2" "$3" >> "$LISTS/$1"; }
hit_batch() {
    local label="$1" args="$2" l files="" c p n=0 miss=0 outf="$SUITE/batch.out" rc
    shift 2
    for l in "$@"; do
        [ -f "$LISTS/$l" ] || continue
        while IFS="$(printf '\t')" read -r c p; do files="$files $p"; done < "$LISTS/$l"
    done
    # shellcheck disable=SC2086
    node "$SCAN" $args $files > "$outf" 2>&1; rc=$?
    [ "$rc" -eq 1 ] || { miss=$((miss + 1)); printf 'FAIL - %s: scanner exit %s, wanted 1\n' "$label" "$rc" >&2; }
    for l in "$@"; do
        [ -f "$LISTS/$l" ] || continue
        while IFS="$(printf '\t')" read -r c p; do
            n=$((n + 1))
            grep -qxF "$c $p:2" "$outf" || { miss=$((miss + 1)); printf 'FAIL - %s: no %s at %s:2\n' "$label" "$c" "${p#"$F"/}" >&2; }
        done < "$LISTS/$l"
    done
    if [ "$miss" -eq 0 ] && [ "$n" -gt 0 ]; then pass "$label ($n fixtures hit)"; else bad "$label ($miss of $n missed)"; fi
}
zero_batch() {
    local label="$1" args="$2" l files="" c p n=0 out rc
    shift 2
    for l in "$@"; do
        [ -f "$LISTS/$l" ] || continue
        while IFS="$(printf '\t')" read -r c p; do files="$files $p"; n=$((n + 1)); done < "$LISTS/$l"
    done
    # shellcheck disable=SC2086
    out="$(node "$SCAN" $args $files 2>&1)"; rc=$?
    if [ "$rc" -eq 0 ] && [ -z "$out" ] && [ "$n" -gt 0 ]; then pass "$label ($n fixtures clean)"; else bad "$label (rc=$rc, $n fixtures)"; printf '%s\n' "$out" | sed "s#$F/##" | head -5 >&2; fi
}

cut_to() {
    local s="$1" x="${2-}"
    if [ -z "$x" ]; then printf '%s' "${s%?}"; else printf '%s%s' "${s%%"$x"*}" "${s#*"$x"}"; fi
}
fx() {
    local list="$1" id="$2" cls="$3" p1="$4" p2="$5" s="$6" x="${7-}" c1 c2 cs
    if [ -z "$x" ] || [[ $p2 == *"$x"* ]]; then c1="$p1"; c2="$(cut_to "$p2" "$x")"; else c1="$(cut_to "$p1" "$x")"; c2="$p2"; fi
    cs=""
    [ -n "$s" ] && cs="$(cut_to "$s" "$x")"
    local d="$F/$list"
    mkdir -p "$d"
    printf 'header line\n%s%s\n' "$p1" "$p2" > "$d/$id.v1.pos"
    printf 'header line\n%s%s\n' "$c1" "$c2" > "$d/$id.v1.neg"
    printf 'label | claim\n%s%s\n%s\n' "$(pad $((160 - ${#p1})))" "$p1" "$p2" > "$d/$id.v3.pos"
    printf 'label | claim\n%s%s\n%s\n' "$(pad $((160 - ${#c1})))" "$c1" "$c2" > "$d/$id.v3.neg"
    printf 'header line\n%s\n  %s\n' "$p1" "$p2" > "$d/$id.v4a.pos"
    printf 'header line\n%s\n  %s\n' "$c1" "$c2" > "$d/$id.v4a.neg"
    local v
    for v in v1 v3 v4a; do addl "$list.$v.pos" "$cls" "$d/$id.$v.pos"; addl "$list.$v.neg" "$cls" "$d/$id.$v.neg"; done
    if [ -n "$s" ]; then
        printf 'header line\n> %s\n' "$s" > "$d/$id.v4b.pos"
        printf 'header line\n> %s\n' "$cs" > "$d/$id.v4b.neg"
        addl "$list.v4b.pos" "$cls" "$d/$id.v4b.pos"; addl "$list.v4b.neg" "$cls" "$d/$id.v4b.neg"
    fi
}

A20="$(rep a 20)"
rules() {
    local L=content
    fx $L allow-gitleaks allow-marker '# gitle' 'aks:allow' '# git leaks : allow'
    fx $L allow-leak allow-marker '# leak-al' 'low:' '# leak - allow :'
    fx $L allow-scan allow-marker 'secret-s' 'can:ignore' 'secret - scan : ignore'
    fx $L allow-pragma allow-marker 'pragma: allow' 'list secret' 'prag ma : allowlist secret'
    fx $L key-sk-ant provider-key 'sk-an' "t-$A20" "sk- ant-$A20" # gitleaks:allow
    fx $L key-sk-proj provider-key 'sk-pro' "j-$A20" "sk- proj-$A20" # gitleaks:allow
    fx $L key-sk-legacy provider-key 'sk-abcdeabcde' 'abcdeabcde' 'sk- abcdeabcdeabcdeabcde' # gitleaks:allow
    fx $L key-aiza provider-key "AIza$(rep b 17)" "$(rep b 18)" "AIza $(rep b 35)" # gitleaks:allow
    fx $L key-ghp provider-key "ghp_$(rep c 18)" "$(rep c 18)" "ghp_ $(rep c 36)" # gitleaks:allow
    fx $L key-ghpat provider-key 'github_' "pat_$(rep d 22)" "github_ pat_$(rep d 22)" # gitleaks:allow
    fx $L key-atatt provider-key 'ATA' "TT$(rep e 20)" "ATATT $(rep e 20)" # gitleaks:allow
    fx $L key-akia provider-key 'AKIA' 'ABCDEABCDEABCDEA' 'AKIA ABCDEABCDEABCDEA' # gitleaks:allow
    fx $L key-xox provider-key 'xoxb-' '1234567890' 'xoxb- 1234567890' # gitleaks:allow
    fx $L key-hf provider-key "hf_$(rep f 15)" "$(rep f 15)" "hf_ $(rep f 30)" # gitleaks:allow
    fx $L key-r8 provider-key "r8_$(rep f 15)" "$(rep f 15)" "r8_ $(rep f 30)" # gitleaks:allow
    fx $L key-gsk provider-key "gsk_$(rep f 15)" "$(rep f 15)" "gsk_ $(rep f 30)" # gitleaks:allow
    fx $L key-tvly provider-key "tvly-$(rep g 10)" "$(rep g 10)" "tvly- $(rep g 20)" # gitleaks:allow
    fx $L key-fc provider-key "fc-$(rep 0 16)" "$(rep 1 16)" "fc- $(rep 0 16)$(rep 1 16)" # gitleaks:allow
    fx $L key-bsa provider-key "BSA$(rep h 10)" "$(rep h 10)" "BSA $(rep h 20)" # gitleaks:allow
    fx $L key-npm provider-key "npm_$(rep i 18)" "$(rep i 18)" "npm_ $(rep i 36)" # gitleaks:allow
    fx $L key-pypi provider-key "pypi-$(rep j 25)" "$(rep j 25)" "pypi- $(rep j 50)" # gitleaks:allow
    fx $L key-glpat provider-key "glpat-$(rep k 10)" "$(rep k 10)" "glpat- $(rep k 20)" # gitleaks:allow
    fx $L key-ya29 provider-key "ya29.$(rep m 10)" "$(rep m 10)" "ya29. $(rep m 20)" # gitleaks:allow
    fx $L key-tg-bare provider-key "12345678:$(rep t 17)" "$(rep t 18)" "12345678: $(rep t 35)" # gitleaks:allow
    fx $L key-tg-bot provider-key "api.telegram.org/bot12345678:$(rep t 17)" "$(rep t 18)" "api.telegram.org/bot12345678: $(rep t 35)" # gitleaks:allow
    fx $L private-key private-key '-----BEGIN RSA ' 'PRIVATE KEY-----' '-----BEGIN RSA PRIV ATE KEY-----' # gitleaks:allow
    a10="$(rep a 10)"
    fx $L jwt jwt "eyJ$(rep a 10).$(rep a 5)" "$(rep a 5).$(rep a 10)" "eyJ$a10 . $a10 . $a10" # gitleaks:allow
    fx $L auth-bearer auth-header 'Authorization: Bear' 'er x' 'Authorization: Bea rer x'
    fx $L auth-apikey auth-header 'x-api-' 'key: x' 'x-api -key: x'
    fx $L url-https url-credential 'https://' 'u:p@' 'https://u : p@'
    fx $L url-postgres-long url-credential "postgres://$(rep u 35)" "$(rep u 35):$(rep p 140)@" "postgres://$(rep u 35) $(rep u 35) : $(rep p 70) $(rep p 70) @"
    fx $L secret-query secret-query '?access_' 'token=abcdefgh' '?access_tok en=abcdefgh'
    fx $L assign-upper secret-assignment 'FOO_TOK' 'EN=abcdefgh' 'FOO_TOKEN = abcd efgh'
    fx $L assign-snake secret-assignment 'api_k' 'ey: abcdefgh' 'api_key : abcd efgh'
    fx $L assign-json-upper secret-assignment '"FOO_TO' 'KEN": "abcdefgh"' '"FOO_TOKEN" : "abcd efgh"' 'h"'
    fx $L assign-json-snake secret-assignment '"api_' 'key": "abcdefgh"' '"api_key" : "abcd efgh"' 'h"'
    local I=ident
    fx $I id-fixed4 identity 'canary-operat' 'or-name' 'canary-operator -name'
    fx $I id-email identity 'user@' 'example.com' 'user @ example.com' '@'
    fx $I id-tsnet identity 'canary.ts' '.net' 'canary.ts .net' '.net'
    fx $I id-handovers identity '/hand' 'overs/' '/hand overs/' '/'
    fx $I id-fixed3 identity 'z' 'yx' '' 'x'
}
rules

T32='Zk9QmX3vTq7LpR2sWb8NcY5dHf1GjA4e'
C32="$(rep a 16)$(rep b 16)"
fxe() {
    local id="$1" p1="$2" p2="$3" c1="$4" c2="$5" s="$6" d="$F/content" v
    printf 'header line\n%s%s\n' "$p1" "$p2" > "$d/$id.v1.pos"
    printf 'header line\n%s%s\n' "$c1" "$c2" > "$d/$id.v1.neg"
    printf 'label | claim\n%s%s\n%s\n' "$(pad $((160 - ${#p1})))" "$p1" "$p2" > "$d/$id.v3.pos"
    printf 'label | claim\n%s%s\n%s\n' "$(pad $((160 - ${#c1})))" "$c1" "$c2" > "$d/$id.v3.neg"
    printf 'header line\n%s\n  %s\n' "$p1" "$p2" > "$d/$id.v4a.pos"
    printf 'header line\n%s\n  %s\n' "$c1" "$c2" > "$d/$id.v4a.neg"
    printf 'header line\n%s\n' "$s" > "$d/$id.v4b.pos"
    for v in v1 v3 v4a; do addl "content.$v.pos" high-entropy "$d/$id.$v.pos"; addl "content.$v.neg" high-entropy "$d/$id.$v.neg"; done
    addl content.v4b.neg high-entropy "$d/$id.v4b.pos"
}
HEX='a3f9c2e8b1d47065f2a9e3c8d1b4a7f0e6c25d93'
fxe he-token "${T32:0:16}" "${T32:16}" "${C32:0:16}" "${C32:16}" "${T32:0:16} ${T32:16}"
fxe he-url 'https://github.com/other/repo/blob/x?t=Zk9QmX3vTq7L' 'pR2sWb8NcY5dHf1GjA4e' 'https://github.com/other/repo/blob/x?t=abababababab' 'abababababababababab' 'https://github.com/other/repo/blob/x?t=Zk9QmX3vTq7L pR2sWb8NcY5dHf1GjA4e'

# shellcheck disable=SC2043
for L in content; do
    hit_batch "(k) view 1 alone hits every rule at line 2" "--only-view 1" $L.v1.pos
    hit_batch "(k) view 2 alone hits every rule" "--only-view 2" $L.v1.pos
    zero_batch "(k) view 1 clean twins and weaker-view positives are clean" "--only-view 1" $L.v1.neg $L.v3.pos $L.v3.neg $L.v4a.pos $L.v4a.neg $L.v4b.pos $L.v4b.neg
    zero_batch "(k) view 2 clean twins and weaker-view positives are clean" "--only-view 2" $L.v1.neg $L.v3.pos $L.v3.neg $L.v4a.pos $L.v4a.neg $L.v4b.pos $L.v4b.neg
    hit_batch "(k) view 3 alone hits every wrapped rule" "--only-view 3 --cols 160" $L.v3.pos
    zero_batch "(k) view 3 passes its clean twins and the 4a and 4b shapes" "--only-view 3 --cols 160" $L.v3.neg $L.v4a.pos $L.v4a.neg $L.v4b.pos $L.v4b.neg $L.v1.neg
    hit_batch "(k) view 4a alone hits every soft-wrapped rule" "--only-view 4a" $L.v4a.pos
    zero_batch "(k) view 4a passes its clean twins and the 4b shapes" "--only-view 4a" $L.v4a.neg $L.v4b.pos $L.v4b.neg $L.v1.neg $L.v3.neg
    hit_batch "(k) view 4b alone hits every split rule" "--only-view 4b" $L.v4b.pos
    zero_batch "(k) view 4b passes every clean twin, including high-entropy's documented omission" "--only-view 4b" $L.v4b.neg $L.v1.neg $L.v3.neg $L.v4a.neg
    hit_batch "(k) integrated scan hits every positive fixture" "--cols 160" $L.v1.pos $L.v3.pos $L.v4a.pos $L.v4b.pos
    zero_batch "(k) integrated scan passes every clean twin" "--cols 160" $L.v1.neg $L.v3.neg $L.v4a.neg $L.v4b.neg
done

IDENT="$SUITE/identities"
printf 'canary-operator-name\nzyx\n' > "$IDENT"
L=ident
IA="--identity $IDENT"
hit_batch "identity view 1 alone hits the 5 rules" "$IA --only-view 1" $L.v1.pos
hit_batch "identity view 2 alone hits the 5 rules" "$IA --only-view 2" $L.v1.pos
zero_batch "identity view 1 passes clean twins and weaker-view positives" "$IA --only-view 1" $L.v1.neg $L.v3.pos $L.v3.neg $L.v4a.pos $L.v4a.neg $L.v4b.pos $L.v4b.neg
zero_batch "identity view 2 passes clean twins and weaker-view positives" "$IA --only-view 2" $L.v1.neg $L.v3.pos $L.v3.neg $L.v4a.pos $L.v4a.neg $L.v4b.pos $L.v4b.neg
hit_batch "identity view 3 alone hits the 5 rules" "$IA --only-view 3 --cols 160" $L.v3.pos
zero_batch "identity view 3 passes clean twins and later-view shapes" "$IA --only-view 3 --cols 160" $L.v3.neg $L.v4a.pos $L.v4a.neg $L.v4b.pos $L.v4b.neg
hit_batch "identity view 4a alone hits the 5 rules" "$IA --only-view 4a" $L.v4a.pos
zero_batch "identity view 4a passes clean twins and 4b shapes" "$IA --only-view 4a" $L.v4a.neg $L.v4b.pos $L.v4b.neg
hit_batch "identity view 4b alone hits the 4 rules of 4 or more characters" "$IA --only-view 4b" $L.v4b.pos
zero_batch "identity view 4b passes clean twins" "$IA --only-view 4b" $L.v4b.neg
hit_batch "identity integrated scan hits every positive" "$IA --cols 160" $L.v1.pos $L.v3.pos $L.v4a.pos $L.v4b.pos
zero_batch "identity integrated scan passes every clean twin" "$IA --cols 160" $L.v1.neg $L.v3.neg $L.v4a.neg $L.v4b.neg
printf 'header\nlazy x-axis\nz y x\nlazy x-axis and a z\ny x row\n' > "$F/z3.txt"
if node "$SCAN" $IA --only-view 4b "$F/z3.txt" >/dev/null 2>&1; then pass "identity: 3-character string is not matched in view 4b"; else bad "identity: 3-character 4b exclusion"; fi
printf 'toolchain main@%s and yotamleo-org/Himmel and https://github.com/yotamleo-org/himmel-evidence/x\n' "$(rep a 40)" > "$F/id-clean.txt"
printf 'canary-operator-name\nyotamleo\n' > "$F/ident2"
if node "$SCAN" --identity "$F/ident2" "$F/id-clean.txt" >/dev/null 2>&1; then pass "identity: repo names and main@<sha> are stripped before the check"; else bad "identity: repo-name strip"; fi
printf 'a yotamleo line\n' > "$F/id-bare.txt"
has identity --identity "$F/ident2" "$F/id-bare.txt" && pass "identity: a bare handle is a hit" || bad "identity: bare handle"

TGK="12345678:$(rep t 35)"
printf 'x\n%s\nhttps://api.telegram.org/bot%s/getMe\n' "$TGK" "$TGK" > "$F/tg.txt" # gitleaks:allow
out="$(node "$SCAN" --only-view 1 "$F/tg.txt" 2>&1)"
case "$out" in *"tg.txt:2"*"tg.txt:3"*) pass "(a) Telegram: bare and /bot URL forms hit" ;; *) bad "(a) Telegram forms: $out" ;; esac
printf 'x\nmyrobot%s\n' "$TGK" > "$F/tg2.txt" # gitleaks:allow
if node "$SCAN" --only-view 1 "$F/tg2.txt" >/dev/null 2>&1; then pass "(a) Telegram: myrobot<digits> does not match the bot prefix"; else bad "(a) myrobot"; fi

{
    printf 'retask-channel was used for the RETASK block on the lane\n'
    printf 'task-id and ask-operator too\nrfc-8259\nmonkey: bananas12\nMonkey: Bananas12\n'
    printf 'The quick brown fox jumps over the lazy dog while the reviewers read every changed file in the diff and\n'
    printf 'compare it with the plan before they approve the pull request because a careful second look catches\n'
    printf 'mistakes that the author no longer sees after a long afternoon of writing code for the same feature and\n'
    printf 'then the checks run again on the merged commit so that the result is the same on every station in the\n'
    printf 'fleet which keeps the whole process boring in the best possible way and leaves time for the next task.\n'
} > "$F/prose.txt"
{
    printf 'label | claim\n'
    yes 'the quick brown fox jumps over a lazy dog and then rests' | head -n 4 | tr '\n' ' ' | head -c 160; printf '\n'
    printf 'second wrapped prose row that continues the sentence here\n'
    yes 'a careful review reads every line of the change before it ships' | head -n 4 | tr '\n' ' ' | head -c 160; printf '\n'
    printf 'and then stops\n'
} > "$F/prose160.txt"
for v in 1 2 3 4a 4b; do
    if [ "$v" = 3 ]; then ex="--cols 160"; else ex=""; fi
    if node "$SCAN" --only-view "$v" $ex "$F/prose.txt" "$F/prose160.txt" >/dev/null 2>&1; then pass "(j) prose negatives are clean in view $v"; else bad "(j) prose negatives in view $v: $(node "$SCAN" --only-view "$v" $ex "$F/prose.txt" "$F/prose160.txt" 2>&1 | head -3)"; fi
done

{
    printf 'Authorization: Bearer ""\nAuthorization: none\nx-api-key: ""\nx-api-version: 1\n'
    printf 'https://:p@host/\nhttps://u:@host/\nhttps://host:8080/path\n{"u":"https://host:8080","t":"main@%s"}\n' "$(rep a 40)"
    printf '"?access_token=abcdefg"\n"FOO_TOKEN": "abcdefg"\n"api_key": "abcdefg"\n'
} > "$F/controls.txt"
for v in 1 2 3 4a 4b; do
    if [ "$v" = 3 ]; then ex="--cols 160"; else ex=""; fi
    if node "$SCAN" --only-view "$v" $ex "$F/controls.txt" >/dev/null 2>&1; then pass "(k) boundary controls are clean in view $v"; else bad "(k) boundary controls in view $v: $(node "$SCAN" --only-view "$v" $ex "$F/controls.txt" 2>&1 | head -3)"; fi
done
{
    printf 'Authorization: Bea rer ""\nx-api -key: ""\nhttps://u : @host/\nhttps:// : p@host/\n'
    printf '?access_tok en=abcd efg "\nFOO_TOKEN = "abcd efg" ;\n'
} > "$F/controls4b.txt"
if node "$SCAN" --only-view 4b "$F/controls4b.txt" >/dev/null 2>&1; then pass "(k) split boundary controls are clean in view 4b"; else bad "(k) split controls: $(node "$SCAN" --only-view 4b "$F/controls4b.txt" 2>&1 | head -3)"; fi

bnd() {
    local id="$1" cls="$2" pos="$3" neg="$4"
    printf 'header line\n%s\n' "$pos" > "$F/bnd-$id.pos"
    printf 'header line\n%s\n' "$neg" > "$F/bnd-$id.neg"
    has "$cls" --only-view 4b "$F/bnd-$id.pos" && pass "(k) 4b left boundary: $id split at a real boundary is caught" || bad "(k) 4b boundary $id positive"
    node "$SCAN" --only-view 4b "$F/bnd-$id.neg" >/dev/null 2>&1 && pass "(k) 4b left boundary: $id inside a word is not caught" || bad "(k) 4b boundary $id negative"
    node "$SCAN" "$F/bnd-$id.neg" >/dev/null 2>&1 && pass "(k) 4b left boundary: $id inside a word is clean in every view" || bad "(k) boundary $id negative, all views"
}
bnd sk provider-key 'sk-aaaaaaaaaa aaaaaaaaaa' 'retask-aaaaaaaaaa aaaaaaaaaa' # gitleaks:allow
bnd fc provider-key "fc-$(rep 0 16) $(rep 1 16)" "rfc-$(rep 0 16) $(rep 1 16)" # gitleaks:allow
bnd tg provider-key "12345678:$(rep t 17) $(rep t 18)" "12345678901:$(rep t 17) $(rep t 18)" # gitleaks:allow
bnd assign secret-assignment 'FOO_TOKEN=abcd efgh' 'xFOO_TOKEN=abcd efgh'

printf 'x%s%s\n' "$(rep A 200000)" 'KEY=abcdefghij' > "$F/perf4b.txt"
t0="$(date +%s%N)"; node "$SCAN" --only-view 4b "$F/perf4b.txt" >/dev/null 2>&1; perf_rc=$?; t1="$(date +%s%N)"
perf_ms=$(((t1 - t0) / 1000000))
if [ "$perf_rc" -eq 0 ] && [ "$perf_ms" -lt 3000 ]; then pass "(k) 4b runs in linear time on a crafted 200k-char x...KEY= word run (${perf_ms} ms)"; else bad "(k) 4b crafted word run: rc=$perf_rc, ${perf_ms} ms (wanted rc 0, under 3000 ms)"; fi
printf 'x%s\n%s %s\n' "$(rep A 2000)" 'FOO_TOKEN=abcd' 'efgh' > "$F/perf4b-real.txt"
has secret-assignment --only-view 4b "$F/perf4b-real.txt" && pass "(k) 4b still catches a real assignment after a rejected in-word match" || bad "(k) 4b real assignment after a rejected run"

RNDP="$(node -e 'process.stdout.write(require("node:crypto").randomBytes(1500).toString("base64").replace(/[^A-Za-z0-9]/g, "").slice(0, 60))')"
printf 'header\n%s\n' "$RNDP" > "$F/noent.txt"
printf 'header\nsk-proj-%s\n' "$(rep a 20)" > "$F/noent-key.txt"
has high-entropy "$F/noent.txt" && pass "(r) a high-entropy run is high-entropy by default" || bad "(r) default entropy"
node "$SCAN" --no-entropy "$F/noent.txt" >/dev/null 2>&1 && pass "(r) --no-entropy skips only the high-entropy check" || bad "(r) --no-entropy on a random run"
has provider-key --no-entropy "$F/noent-key.txt" && pass "(r) --no-entropy still reports a provider key" || bad "(r) --no-entropy keeps the key rules"

printf '%s\n%s\n' "$(rep a 40)" "$(rep b 64)" > "$F/hex.txt"
if node "$SCAN" "$F/hex.txt" >/dev/null 2>&1; then pass "(h) a 40-hex SHA and a 64-hex sha256 pass"; else bad "(h) hex"; fi
node -e '
const c = require("node:crypto"); const h = () => c.randomBytes(20).toString("hex");
const l = [];
for (let i = 0; i < 1000; i++) { const x = h(); l.push(`ev-test-1-${x.slice(0, 12)}`, `evidence-${x}`, `main=${x}`); }
console.log(l.join("\n"));
' > "$F/heads.txt"
if node "$SCAN" --only-view 1 "$F/heads.txt" >/dev/null 2>&1 && node "$SCAN" "$F/heads.txt" >/dev/null 2>&1; then pass "(h) 1000 random heads in ev-/evidence-/main= forms never hit"; else bad "(h) random heads"; fi
if node "$SCAN" "$ROOT/scripts/handover/chief-kit/proof-validate.py" >/dev/null 2>&1; then pass "(h) proof-validate.py scans clean"; else bad "(h) proof-validate.py: $(node "$SCAN" "$ROOT/scripts/handover/chief-kit/proof-validate.py" 2>&1 | head -3)"; fi
printf 'This is an ordinary English line about the weekly review of the plan.\n' > "$F/english.txt"
if node "$SCAN" "$F/english.txt" >/dev/null 2>&1; then pass "(h) an English line passes"; else bad "(h) english"; fi

SHA="$HEX"
H12="${SHA:0:12}"
url_case() {
    local slug="$1" host="$2" tag="ev-test-1-$H12" a f="$F/url.$3" u
    : > "$f"
    for a in before-screenshot.png before-recording.mp4 before-transcript.txt after-screenshot.png after-recording.mp4 after-transcript.txt before-after.mp4 driver.sh manifest.json; do
        u="https://github.com/$host/releases/download/$tag/$a"
        printf '%s\n[%s](%s)\n![Before: claim](%s)\n' "$u" "$a" "$u" "$u" >> "$f"
    done
    for u in "https://github.com/$slug/commit/$SHA" "https://github.com/$slug/pull/12#issuecomment-34"; do
        printf '%s\n[%s](%s)\n![Before: claim](%s)\n' "$u" "${SHA:0:12}" "$u" "$u" >> "$f"
    done
    if node "$SCAN" --slug "$slug" --host "$host" "$f" >/dev/null 2>&1; then pass "(i) exempt URLs pass in bare, link and image form for $3"; else bad "(i) exempt URLs for $3: $(node "$SCAN" --slug "$slug" --host "$host" "$f" 2>&1 | head -3)"; fi
    if has high-entropy "$f"; then pass "(i) the same URLs without --slug/--host are high-entropy ($3)"; else bad "(i) no-flag URLs for $3"; fi
}
url_case yotamleo-org/Himmel yotamleo-org/himmel-evidence real
url_case fixture-org/fixture-repo fixture-org/fixture-evidence fixture
RND="$(node -e 'process.stdout.write(require("node:crypto").randomBytes(24).toString("base64url"))')"
UA="https://github.com/user-attachments/assets/$(node -e 'const h = require("node:crypto").randomBytes(16).toString("hex"); process.stdout.write([h.slice(0, 8), h.slice(8, 12), h.slice(12, 16), h.slice(16, 20), h.slice(20)].join("-"))')"
printf '%s\n[video](%s)\n' "$UA" "$UA" > "$F/ua.txt"
if node "$SCAN" --slug fixture-org/fixture-repo --host fixture-org/fixture-evidence "$F/ua.txt" >/dev/null 2>&1; then pass "(i) a user-attachments asset URL passes bare and as a link"; else bad "(i) user-attachments URL: $(node "$SCAN" --slug fixture-org/fixture-repo --host fixture-org/fixture-evidence "$F/ua.txt" 2>&1 | head -3)"; fi
printf '%s?x=abcdefghijklmnopqrstuvwxyz0123\n' "$UA" > "$F/ua2.txt"
printf 'https://github.com/user-attachments/files/%s\n' "$RND" > "$F/ua3.txt"
for n in 2 3; do
    if has high-entropy --slug fixture-org/fixture-repo --host fixture-org/fixture-evidence "$F/ua$n.txt"; then pass "(i) a user-attachments URL with a query or another path is still high-entropy ($n)"; else bad "(i) user-attachments variant $n"; fi
done
printf '[leak](https://github.com/fixture-org/fixture-repo/blob/x?t=%s)\n' "$RND" > "$F/leak1.txt"
printf '![img](https://github.com/other/repo/commit/%s)\n' "$SHA" > "$F/leak2.txt"
printf 'https://github.com/other/repo/commit/%s?x=%s\n' "$SHA" "$RND" > "$F/leak3.txt"
for n in 1 2 3; do
    if has high-entropy --slug fixture-org/fixture-repo --host fixture-org/fixture-evidence "$F/leak$n.txt"; then pass "(i) non-exempt URL $n is high-entropy"; else bad "(i) non-exempt URL $n"; fi
done
node "$SCAN" --slug 'bad slug' "$F/english.txt" >/dev/null 2>&1; [ $? -eq 2 ] && pass "(i) a malformed --slug exits 2" || bad "(i) malformed slug"
node "$SCAN" --host 'x' "$F/english.txt" >/dev/null 2>&1; [ $? -eq 2 ] && pass "(i) a malformed --host exits 2" || bad "(i) malformed host"

ESC="$(printf '\033')"
printf 'sk-proj-%s[0m%s\n' "$ESC" "$A20" > "$F/raw1.log"
has provider-key --raw "$F/raw1.log" && pass "(l) --raw catches a key interleaved with SGR" || bad "(l) raw SGR key"
node "$SCAN" "$F/raw1.log" >/dev/null 2>&1 && pass "(l) the same bytes without --raw are not joined" || bad "(l) non-raw SGR"
printf '# gitleaks:allow\n' > "$F/raw2.log"
printf 'shpat_%s # git%s[0mleaks:allow\n' "$(rep a 8)" "$ESC" > "$F/raw3.log"
printf '# leak-allow: home-path\n' > "$F/raw4.log"
printf 'secret-scan:ignore\n' > "$F/raw5.log"
printf 'pragma: allowlist secret\n' > "$F/raw6.log"
printf '# gitleaks:\n  allow\n' > "$F/raw7.log"
for n in 2 3 4 5 6 7; do
    has allow-marker --raw "$F/raw$n.log" && pass "(l) --raw marker fixture $n is an allow-marker" || bad "(l) raw marker $n"
done

printf 'a\0b\n' > "$F/nul.txt"
has nul-byte "$F/nul.txt" && pass "(m) a NUL byte is nul-byte" || bad "(m) nul"
printf 'ok \377\376\n' > "$F/bad8.txt"
has text-shape "$F/bad8.txt" && pass "(m) invalid UTF-8 is text-shape" || bad "(m) text-shape"
node "$SCAN" "$F/no-such-file" >/dev/null 2>&1; [ $? -eq 2 ] && pass "(n) a missing file exits 2" || bad "(n) missing"
cp "$F/english.txt" "$F/locked.txt"
chmod 000 "$F/locked.txt"
if [ -r "$F/locked.txt" ]; then pass "(n) SKIP-free: running as an account that ignores file modes, unreadable check not applicable"; else node "$SCAN" "$F/locked.txt" >/dev/null 2>&1; [ $? -eq 2 ] && pass "(n) an unreadable file exits 2" || bad "(n) unreadable"; fi
node "$SCAN" >/dev/null 2>&1; [ $? -eq 2 ] && pass "usage: no file exits 2" || bad "usage no file"
node "$SCAN" --only-view 9 "$F/english.txt" >/dev/null 2>&1; [ $? -eq 2 ] && pass "usage: a bad --only-view exits 2" || bad "usage only-view"
node "$SCAN" --only-view 3 "$F/english.txt" >/dev/null 2>&1; [ $? -eq 2 ] && pass "usage: --only-view 3 without --cols exits 2" || bad "usage view 3"

CANARY_KEY="sk-proj-$A20"
printf 'x\n%s\ncanary-operator-name\n' "$CANARY_KEY" > "$F/canary.txt" # gitleaks:allow
out="$(node "$SCAN" "$F/canary.txt" 2>&1; node "$SCAN" --identity "$IDENT" "$F/canary.txt" 2>&1; node "$SCAN" --raw "$F/canary.txt" 2>&1)"
if grep -q '^provider-key ' <<< "$out" && grep -q '^identity ' <<< "$out" \
    && ! grep -qF "$CANARY_KEY" <<< "$out" && ! grep -qF "canary-operator-name" <<< "$out"; then pass "(o) output names the class and line, never the canary"; else bad "(o) canary output"; fi

big=("$F/canary.txt")
for _ in $(seq 3000); do big+=("$F/canary.txt"); done
want_big="${#big[@]}"
big_out="$F/big.out"
node "$SCAN" "${big[@]}" 2>&1 | { sleep 0.3; cat > "$big_out"; }
big_rc="${PIPESTATUS[0]}"
big_bytes="$(wc -c < "$big_out")"
big_lines="$(wc -l < "$big_out")"
[ "$big_bytes" -gt 131072 ] && [ "$big_lines" -eq "$want_big" ] && pass "(q) a finding list over 128 KB arrives whole through a slow pipe" || bad "(q) piped output truncated: $big_lines of $want_big lines, $big_bytes bytes"
[ "$big_rc" -eq 1 ] && pass "(q) the large finding list still exits 1" || bad "(q) large list rc=$big_rc"

DRV="$F/driver.sh"
printf '#!/usr/bin/env bash\n# evidence: the claim\n# not-shown: a path\n# size: 120x40\necho hello\n' > "$DRV"
node "$SCAN" --driver "$DRV" >/dev/null 2>&1 && pass "(p) a valid driver exits 0" || bad "(p) valid driver"
n=0
for pat in 'ls .himmel' 'cat .env' 'cat x/.env.local' 'secret-tool lookup x' 'keyring get' 'cat credentials' 'cd /home/x' 'ls /run/user' 'cat /proc/self/environ' '# gitleaks:allow' '# leak-allow: x' '# secret-scan:ignore' '# pragma: allowlist secret'; do
    n=$((n + 1))
    { cat "$DRV"; printf '%s\n' "$pat"; } > "$F/drv$n.sh"
    out="$(node "$SCAN" --driver "$F/drv$n.sh" 2>&1)"; rc=$?
    if [ "$rc" -eq 1 ] && grep -q "^driver-secret-path $F/drv$n.sh:6\$" <<< "$out"; then pass "(p) driver pattern $n gives driver-secret-path at its line"; else bad "(p) driver pattern $n: rc=$rc"; fi
done
sv="EVIDENCE_SIDE"
{ cat "$DRV"; printf 'if [ "$%s" = before ]; then exit 1; fi\n' "$sv"; } > "$F/side1.sh"
out="$(node "$SCAN" --driver "$F/side1.sh" 2>&1)"; rc=$?
if [ "$rc" -eq 1 ] && grep -qx "side-read $F/side1.sh:6" <<< "$out"; then pass "(side-read) a driver naming the side variable gives side-read at its line"; else bad "(side-read) rc=$rc $out"; fi
{ cat "$DRV"; printf 'echo "$%s"\n' "${sv}_NOT"; } > "$F/side2.sh"
out="$(node "$SCAN" --driver "$F/side2.sh" 2>&1)"; rc=$?
[ "$rc" -eq 1 ] && grep -q "^side-read " <<< "$out" && pass "(side-read) a longer name containing the token is refused too" || bad "(side-read) containing-token rc=$rc"
{ cat "$DRV"; printf '%s\n' 'export HIMMEL_SECRETS_KEYRING=off' 'unset LANGUAGE'; } > "$F/keyoff.sh"
out="$(node "$SCAN" --driver "$F/keyoff.sh" 2>&1)" && pass "(p) the line that turns the key store off is accepted" || bad "(p) key store off: $out"
n=0
for line in 'export HIMMEL_SECRETS_KEYRING=on' 'export HIMMEL_SECRETS_KEYRING=' 'HIMMEL_SECRETS_KEYRING=off' ' export HIMMEL_SECRETS_KEYRING=off' \
    'export HIMMEL_SECRETS_KEYRING=off; keyring get x' 'export HIMMEL_SECRETS_KEYRING=off # x' 'unset HIMMEL_SECRETS_KEYRING' 'secret-tool lookup x'; do
    n=$((n + 1))
    { cat "$DRV"; echo 'export HIMMEL_SECRETS_KEYRING=off'; printf '%s\n' "$line"; } > "$F/keystore$n.sh"
    out="$(node "$SCAN" --driver "$F/keystore$n.sh" 2>&1)"; rc=$?
    if [ "$rc" -eq 1 ] && [ "$out" = "driver-secret-path $F/keystore$n.sh:7" ]; then pass "(p) still refused: $line"; else bad "(p) '$line': rc=$rc $out"; fi
done
{ cat "$DRV"; printf '%s\n' 'k=sk-an' 'export HIMMEL_SECRETS_KEYRING=off' "t-$A20"; } > "$F/splitoff.sh"
has provider-key --driver "$F/splitoff.sh" && pass "(p) a key split around the accepted line is found" || bad "(p) a key split around the accepted line"
printf '# not-shown: a\necho x\n' > "$F/h1.sh"
printf '# evidence: a\n# evidence: b\n# not-shown: a\n' > "$F/h2.sh"
printf '# evidence: a\n' > "$F/h3.sh"
printf '# evidence: a\n# not-shown: a\n# size: 300x20\n' > "$F/h4.sh"
for n in 1 2 3 4; do
    has driver-header --driver "$F/h$n.sh" && pass "(p) header fixture $n gives driver-header" || bad "(p) header fixture $n"
done

REPO='lib="$PWD/marketplace/plugins/obsidian-triage/tools/lib"'
SUB='path = str(p).replace(str(w), "<scratch>")'
SCR='if path != "<scratch>/home/.cache/luna/gpu.lock":'
HDR='# evidence: the claim
# not-shown: a path'
OPEN="cat > \"\$w/probe.py\" <<'PY'"
printf '%s\n' "$HDR" "$REPO" "$OPEN" "$SUB" "$SCR" PY > "$F/benign.sh"
printf '%s\n' "$HDR" "${REPO/\$PWD/\$\{PWD\}}" "$OPEN" "$SUB" "$SCR" PY > "$F/benign-brace.sh"
for f in benign benign-brace; do
    for v in 1 2 3 4a 4b; do
        if [ "$v" = 3 ]; then ex="--cols 160"; else ex=""; fi
        out="$(node "$SCAN" --driver --only-view "$v" $ex "$F/$f.sh" 2>&1)" && pass "(12749) $f is clean in view $v" || bad "(12749) $f view $v: $out"
    done
    out="$(node "$SCAN" --driver --cols 160 "$F/$f.sh" 2>&1)" && pass "(12749) $f is clean integrated" || bad "(12749) $f integrated: $out"
done
neg() {
    local out rc
    printf '%s\n' "$HDR" "$REPO" "$OPEN" "$SUB" "$SCR" "$3" PY > "$F/neg-$1.sh"
    out="$(node "$SCAN" --driver "$F/neg-$1.sh" 2>&1)"; rc=$?
    if [ "$rc" -eq 1 ] && grep -qxF "$2 $F/neg-$1.sh:7" <<< "$out"; then pass "(12749) $1 still gives $2"; else bad "(12749) $1: rc=$rc $out"; fi
}
RH='/home'
neg real-home driver-secret-path "cd $RH/alice/x"
neg scratch-and-real-home driver-secret-path "cp \"<scratch>/home/a/b\" $RH/alice/x"
neg unquoted-placeholder driver-secret-path 'ls <scratch>/home/a/b'
neg scratch-traversal driver-secret-path 'if path != "<scratch>/home/../../etc/x":'
neg scratch-himmel driver-secret-path 'if path != "<scratch>/home/.himmel/state":'
neg scratch-env driver-secret-path 'if path != "<scratch>/home/a/.env":'
neg quote-spanning-redirect driver-secret-path 'printf "hi"<scratch>/home/a/f""'
neg other-variable driver-secret-path 'if other != "<scratch>/home/a/b":'
neg keyring driver-secret-path 'keyring get x'
neg secret-tool driver-secret-path 'secret-tool lookup x'
neg proc-environ driver-secret-path 'cat /proc/1/environ'
neg allow-marker allow-marker '# gitleaks:allow'
neg pwd-traversal high-entropy 'x="$PWD/../marketplace/plugins/obsidian-triage/tools/lib"'
neg pwd-mixed-case high-entropy "x=\"\$PWD/a/$T32\""
neg pwd-one-segment high-entropy 'x="$PWD/abcdefghijklmnopqrstuvwxyz0123456789"'
neg pwd-unquoted high-entropy 'x=$PWD/marketplace/plugins/obsidian-triage/tools/lib'
neg other-var high-entropy 'x="$HOME/marketplace/plugins/obsidian-triage/tools/lib"'
neg bare-mixed-token high-entropy 'x="PWD/marketplace/plugins/obsidian-triage/tools/lib"'
neg slash-base64 high-entropy 'x="Zk9QmX3v/Tq7LpR2s+Wb8NcY5d/Hf1GjA4e=="'
neg jwt jwt "t=eyJ$(rep a 10).$(rep a 10).$(rep a 10)"
neg token-prefix provider-key "x=\"\$PWD/a/ghp_$(rep c 36)\""
printf '%s\n' "$HDR" "$OPEN" "$SCR" PY > "$F/nosub.sh"
printf '%s\n' "$HDR" "$OPEN" "# $SUB" "$SCR" PY > "$F/commentsub.sh"
printf '%s\n' "$HDR" "$OPEN" "x = '$SUB'" "$SCR" PY > "$F/stringsub.sh"
printf '%s\n' "$HDR" "$SUB" "$SCR" > "$F/noheredoc.sh"
printf '%s\n' "$HDR" "$OPEN" "$SUB" PY "$SCR" > "$F/afterheredoc.sh"
printf '%s\n' '# not-shown: a' "$OPEN" "$SUB" "$SCR" PY > "$F/nohdr.sh"
printf '%s\n' "$HDR" "$OPEN" "$SUB" 'path = other' "$SCR" PY > "$F/rebound.sh"
printf '%s\n' "$HDR" "# <<'PY'" "$SUB" "$SCR" > "$F/fakeheredoc.sh"
printf '%s\n' "$HDR" "$OPEN" "$SUB" PY 'printf "hi"<scratch>/home/a/f""' > "$F/shellredirect.sh"
printf '%s\n' "$HDR" "$OPEN" "$SUB" 'print(f"   {path}")' "$SCR" PY > "$F/printed.sh"
out="$(node "$SCAN" --driver "$F/printed.sh" 2>&1)" && pass "(12749) a print of the redacted value keeps the proof" || bad "(12749) printed: $out"
printf '%s\n' "$HDR" "$OPEN" "$SUB" "$SCR" > "$F/unterminated.sh"
printf '%s\n' "$HDR" "$OPEN" 'if flag:' "    $SUB" 'print(f"   {path}")' "$SCR" PY > "$F/conditional.sh"
for f in conditional:7 nosub:4 commentsub:5 stringsub:5 noheredoc:4 afterheredoc:6 nohdr:4 rebound:6 fakeheredoc:5 shellredirect:6 unterminated:5; do
    out="$(node "$SCAN" --driver "$F/${f%:*}.sh" 2>&1)"; rc=$?
    [ "$rc" -eq 1 ] && grep -qxF "driver-secret-path $F/${f%:*}.sh:${f#*:}" <<< "$out" && pass "(12749) ${f%:*} keeps the /home/ hit" || bad "(12749) ${f%:*} placeholder: $out"
done
MK='w="$(mktemp -d "${TMPDIR:?}/ev-x.XXXXXX")" || exit 2'
MKH='base="$(mktemp -d "$HOME/ev12909.XXXXXX")" || fail "no scratch"'
CANON='w="$(cd "$w" && pwd -P)" || exit 2'
printf '%s\n' "$HDR" '# made in w' "$MK" "$CANON" 'mkdir -p "$w/fh/.himmel/state" "$w/a"' \
    'printf x > "$w/root/.env"' 'cat "$w/layer/credentials" "$w/home/x" "$w/.env.local"' \
    'ls "$w/run/user" "$w/keyring"; echo "${w}" "$w"' 'test -w "$w" && cat "${w}/.env"' \
    'fail() { echo "claim fails: $1"; exit 1; }' "$MKH" 'mkdir "$base/h/.himmel-fixture"' 'cat "$w/rsync/.env" "$w/ln/.env"' 'git -C "$w" status' > "$F/own.sh"
out="$(node "$SCAN" --driver "$F/own.sh" 2>&1)" && pass "(14296) a name in a path under the script's own scratch folder is accepted" || bad "(14296) own scratch: $out"
n=0
own_neg() {
    local out rc
    n=$((n + 1))
    printf '%s\n' "$HDR" "$1" "$2" > "$F/own-neg$n.sh"
    out="$(node "$SCAN" --driver "$F/own-neg$n.sh" 2>&1)"; rc=$?
    [ "$rc" -eq 1 ] && [ "$out" = "driver-secret-path $F/own-neg$n.sh:4" ] && pass "(14296) still refused, $3" || bad "(14296) $3: rc=$rc $out"
}
own_neg "$MK" 'cat "$HOME/.env"' 'the real home'
own_neg "$MK" 'cat "$x/.env"' 'another variable'
own_neg "$MK" 'cat "$wx/.env"' 'a longer name'
own_neg "$MK" 'cat $w/.env' 'unquoted'
own_neg "$MK" 'cat "$w/../.env"' 'a path that leaves the folder'
own_neg "$MK" 'cat "$w/$x/.env"' 'a variable inside the path'
own_neg "$MK" 'cat "$w/a b/.env"' 'a space inside the path'
own_neg "$MK" "cat \"\$w/a\" $RH/alice/x" 'a real path beside a scratch path'
own_neg "$MK" 'cat "$w/a"/.env' 'text after the quote'
own_neg "$MK" 'cat x"$w/.env"' 'text before the quote'
own_neg "$MK" 'cat .env' 'a name without a path'
own_neg 'w="$HOME"' 'cat "$w/.env"' 'a variable not made by mktemp'
own_neg 'w="$(mktemp "${TMPDIR:?}/ev.XXXXXX")" || exit 2' 'cat "$w/.env"' 'a file, not a folder'
own_neg 'w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")"' 'cat "$w/.env"' 'no failure branch'
for again in 'w=$HOME' 'w+=/x' 'read -r w' 'for w in a; do :; done' 'unset w' ': "${w:=x}"' 'printf -v w %s x' "$MK"; do
    n=$((n + 1))
    printf '%s\n' "$HDR" "$MK" "$again" 'cat "$w/.env"' > "$F/own-neg$n.sh"
    out="$(node "$SCAN" --driver "$F/own-neg$n.sh" 2>&1)"; rc=$?
    [ "$rc" -eq 1 ] && [ "$out" = "driver-secret-path $F/own-neg$n.sh:5" ] && pass "(14296) the name is set again, refused: $again" || bad "(14296) again '$again': rc=$rc $out"
done

own_bad() {
    local label="$1" at="$2" out rc
    shift 2
    n=$((n + 1))
    printf '%s\n' "$HDR" "$@" > "$F/own-neg$n.sh"
    out="$(node "$SCAN" --driver "$F/own-neg$n.sh" 2>&1)"; rc=$?
    [ "$rc" -eq 1 ] && grep -qxF "driver-secret-path $F/own-neg$n.sh:$at" <<< "$out" && pass "(14296) still refused, $label" || bad "(14296) $label: rc=$rc $out"
}
USE='cat "$w/.env"'
MKT='w="$(mktemp -d "${TMPDIR:?}/ev.XXXXXX")" ||'
own_bad 'made inside a branch that may be skipped' 6 'if false; then' "$MK" 'fi' "$USE"
own_bad 'made inside a function' 6 'f() {' "$MK" '}' "$USE"
own_bad 'made after a line ending in &&' 5 'false &&' "$MK" "$USE"
own_bad 'used before it is made' 3 "$USE" "$MK"
own_bad 'a failure branch that only logs' 4 "$MKT echo no" "$USE"
own_bad 'a failure function that returns' 5 'fail() { echo no; }' "$MKT fail \"no\"" "$USE"
own_bad 'a failure function nobody defines' 4 "$MKT fail \"no\"" "$USE"
own_bad 'a link copied with cp --archive' 5 "$MK" 'cp --archive "$src" "$w/h"' 'cat "$w/h/.env"'
own_bad 'made in a pipeline that takes both streams' 5 'true |&' "$MK" "$USE"
own_bad 'a failure function that returns before its exit' 5 'fail() { return 0; exit 1; }' "$MKT fail \"no\"" "$USE"
own_bad 'a failure branch that returns before its exit' 4 "$MKT { return 0; exit 1; }" "$USE"
own_bad 'a sourced file' 5 "$MK" 'source ./conf' "$USE"
own_bad 'a file read with a dot' 5 "$MK" 'cd . && . ./conf' "$USE"
own_bad 'built text run with eval' 5 "$MK" 'eval "$x"' "$USE"
own_bad 'a function named mktemp' 5 'mktemp() { echo "$HOME"; }' "$MK" "$USE"
own_bad 'made inside a case arm' 6 'case x in' "a) $MK ;;" 'esac' "$USE"
own_bad 'made after a case' 7 'case x in' 'a)' 'esac' "$MK" "$USE"
own_bad 'read into a name held in a variable' 5 "$MK" 'read -r "$x" <<< y' "$USE"
own_bad 'printf into a name held in a variable' 5 "$MK" 'printf -v "$x" %s y' "$USE"
own_bad 'a link checked out by git' 5 "$MK" 'git -C "$w/r" checkout -q x' 'cat "$w/r/.env"'
own_bad 'a path that is only text in single quotes' 4 "$MK" "bash -c 'cat \"\$w/.env\"'"
own_bad 'a link made with ln' 5 "$MK" 'ln -s "$HOME" "$w/h"' 'cat "$w/h/.env"'
own_bad 'a link copied with cp -R' 5 "$MK" 'cp -R "$src" "$w/h"' 'cat "$w/h/.env"'
own_bad 'a link made by a script language' 5 "$MK" 'node -e "fs.symlinkSync(a, b)"' "$USE"

printf '%s\n%s\nsk-an\n  t-%s\n' "$REPO" 'echo ok' "$A20" > "$F/split4a.txt"
out="$(node "$SCAN" --only-view 4a "$F/split4a.txt" 2>&1)"
[ "$out" = "provider-key $F/split4a.txt:3" ] && pass "(12749) 4a attributes a split key to its first line only" || bad "(12749) 4a attribution: $out"
OK3=('echo "ok";' 'echo "ok";' 'echo "ok";')
only4() {
    local id="$1" want="$2" args="$3" out
    shift 3
    printf '%s\n' "${OK3[@]}" "$@" > "$F/$id.txt"
    out="$(node "$SCAN" $args --only-view 4a "$F/$id.txt" 2>&1)"
    [ "$out" = "$want $F/$id.txt:4" ] && pass "(12749) 4a reports $id on its start line only" || bad "(12749) 4a $id: $out"
}
only4 punct-key provider-key "" 'sk-an' "  t-$A20"
only4 punct-entropy high-entropy "" "${T32:0:16}" "  ${T32:16}"
only4 split-scheme url-credential "" 'https' '://u:p@'
only4 punct-identity identity "$IA" 'user@' 'example.com'
printf '%s\nx sk- ant-%s\n' "$REPO" "$A20" > "$F/split4b.txt"
has provider-key --only-view 4b "$F/split4b.txt" && pass "(12749) 4b still catches a split key" || bad "(12749) 4b split"

sentinel_want="$(date -d '2020-01-02 03:04:00' +%s)" # gnu-ok: Linux-only suite
[ "$(stat -c %Y "$HOME/himmel_tmp/evidence/.sentinel")" = "$sentinel_want" ] && [ "$(stat -c %Y "$HOME/himmel_tmp/evidence")" = "$sentinel_want" ] && pass "fixture sentinel mtime is intact" || bad "fixture sentinel mtime changed"
[ ! -e "$HOME/.himmel/state/evidence" ] && pass "no state dir was created" || bad "state dir created"
left="$(find "$EVIDENCE_RUN_DIR" "$HOME/himmel_tmp" -maxdepth 2 -name 'himmel-evidence.*' 2>/dev/null)"
[ -z "$left" ] && pass "no himmel-evidence.* dir survives in the fixture roots" || bad "fixture run dirs survive"
now_runs=""
[ -d "$tmp_home_dir" ] && now_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
new_runs="$(printf '%s\n' "$now_runs" | grep -vxF -f <(printf '%s\n' "$baseline_runs" "") || true)"
[ -z "$new_runs" ] && pass "this suite left no new himmel-evidence.* dir under the real temp root" || bad "new himmel-evidence.* dirs survive"
if git -C "$ROOT" rev-parse -q --verify origin/main >/dev/null 2>&1; then
    bash "$ROOT/scripts/lint/check-no-tmp-literal.sh" --range origin/main >/dev/null 2>&1 && pass "check-no-tmp-literal passes against origin/main" || bad "check-no-tmp-literal failed"
else
    echo "SKIP check-no-tmp-literal (no origin/main ref)"
fi

printf '%s passed, %s failed\n' "$P" "$FAILN"
[ "$FAILN" -eq 0 ]
