#!/usr/bin/env bash
# Promise: render.mjs turns a script capture into scrubbed, escape-free canonical text and CSP-locked HTML derived from that text alone, and refuses what it cannot render faithfully.
# Layer: shell CLI over hand-built capture and timing files, one defect or form per row.
# Nearest test: test-record.sh drives render.mjs only inside a whole recording; it never feeds it malformed captures.
# shellcheck disable=SC2015,SC2016,SC2059
set -uo pipefail
[ "$(uname -s)" = Linux ] || { echo "$(basename "$0"): Linux-only (requires GNU find/stat/date)" >&2; exit 2; }

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
RENDER="$ROOT/scripts/evidence/render.mjs"
P=0
FAILN=0
SKIPN=0
pass() { P=$((P + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAILN=$((FAILN + 1)); printf 'FAIL - %s\n' "$1" >&2; }

[ -f "$RENDER" ] || { echo "FAIL - $RENDER does not exist" >&2; exit 1; }

# shellcheck source=../lib/himmel-tmp.sh
. "$ROOT/scripts/lib/himmel-tmp.sh"
tmp_home_dir="$(himmel_tmp_home_root)" || tmp_home_dir=""
baseline_runs=""
[ -d "$tmp_home_dir" ] && baseline_runs="$(find "$tmp_home_dir" -maxdepth 1 -name 'himmel-evidence.*' -printf '%f\n' | sort)"
SUITE="$(himmel_tmp_mkdir test-render)" || { echo "FAIL - no disk-backed scratch" >&2; exit 1; }
trap 'chmod -R u+rwX "$SUITE"; rm -rf "$SUITE"' EXIT
export TMPDIR="$SUITE" HOME="$SUITE/home" EVIDENCE_RUN_DIR="$SUITE/run" EVIDENCE_STATE_DIR="$SUITE/state"
mkdir -p "$HOME/himmel_tmp" "$EVIDENCE_RUN_DIR" && mkdir -m 0700 "$HOME/himmel_tmp/evidence"
: > "$HOME/himmel_tmp/evidence/.sentinel"
touch -t 202001020304 "$HOME/himmel_tmp/evidence/.sentinel" "$HOME/himmel_tmp/evidence"
case "$HOME$EVIDENCE_RUN_DIR$EVIDENCE_STATE_DIR" in *"$SUITE"*"$SUITE"*"$SUITE"*) pass "scratch roots sit under the disk scratch" ;; *) bad "scratch roots" ;; esac

CAP="$SUITE/cap"
cap_begin() {
    rm -rf "$CAP"; mkdir -p "$CAP"
    printf 'Script started on 2026-12-07 10:00:00+00:00 [COMMAND="bash /home/canaryuser/secret-driver.sh"]\n' > "$CAP/raw.log" # leak-allow: home-path planted header canary
    : > "$CAP/timing.log"; : > "$CAP/adv.log"
    printf 'H 0.000000 COLUMNS 160\nH 0.000000 LINES 45\n' >> "$CAP/adv.log"
}
cap_chunk() {
    printf "$2" > "$CAP/chunk"
    local n; n="$(wc -c < "$CAP/chunk")"
    cat "$CAP/chunk" >> "$CAP/raw.log"
    printf '%s %s\n' "$1" "$n" >> "$CAP/timing.log"
    printf 'O %s %s\n' "$1" "$n" >> "$CAP/adv.log"
}
cap_end() { printf '\nScript done on 2026-12-07 10:00:05+00:00 [COMMAND_EXIT_CODE="0"]\n' >> "$CAP/raw.log"; }
render() {
    local out="$1"; shift
    ROUT="$(node "$RENDER" --raw "$CAP/raw.log" --timing "${TIMING:-$CAP/timing.log}" --size "${SIZE:-160x45}" --label "${LABEL:-Before aaaaaaaaaaaa}" --claim "${CLAIM:-fixture claim}" --out "$out" "$@" 2>&1)"; RC=$?
}
vis() {
    node -e 'const fs = require("node:fs"); let h = fs.readFileSync(process.argv[1], "utf8"); h = h.replace(/<head>[\s\S]*?<\/head>/, "").replace(/<[^>]*>/g, ""); process.stdout.write(h.replace(/&(#[0-9]+|amp|lt|gt|quot);/g, (m, e) => (e[0] === "#" ? String.fromCodePoint(Number(e.slice(1))) : { amp: "&", lt: "<", gt: ">", quot: "\"" }[e])));' "$1"
}

O="$SUITE/o"
cap_begin
cap_chunk 0.10 '\033[31mred\033[0m plain\r\n'
cap_chunk 0.20 'progress 10%%\rprogress 50%%\rprogress 100%%\r\n'
cap_chunk 0.20 '\033[1;4;38;5;208mbold\033[0m\033[2K\rdone\r\n'
cap_end
render "$O/a"
if [ "$RC" -eq 0 ] && [ "$(cat "$O/a/transcript.txt")" = $'red plain\nprogress 100%\ndone' ] && ! grep -rqa $'\033' "$O/a"; then pass "(a) SGR and CR progress lines give a final-form transcript with no escape bytes"; else bad "(a) rc=$RC out=$ROUT transcript=$(cat "$O/a/transcript.txt" 2>/dev/null | tr '\n' '|')"; fi

if [ "$RC" -eq 0 ] && ! grep -rqa -e canaryuser -e 'Script started' -e 'Script done' "$O/a" && ! printf '%s' "$ROUT" | grep -q canaryuser; then pass "(b) the capture header and trailer are read only through the timing counts and never appear"; else bad "(b) header text reached the output"; fi

cap_begin
cap_chunk 0.10 'in /home/work/src and /home/evidence/cfg via /run/evidence/driver.sh\r\n' # leak-allow: home-path fixed sandbox names
cap_chunk 0.10 'token R-0123456789abcdef0123456789abcdef end\r\n'
cap_end
render "$O/c" --scrub '/home/work=<repo>' '/home/evidence=~' '/run/evidence/driver.sh=<driver>' --scrub '/home=<h>' # leak-allow: home-path fixed sandbox names
if [ "$RC" -eq 0 ] && grep -qxF 'in <repo>/src and ~/cfg via <driver>' "$O/c/transcript.txt"; then pass "(c) the fixed scrub map gives <repo>, ~ and <driver>, longest first"; else bad "(c) rc=$RC transcript=$(cat "$O/c/transcript.txt" 2>/dev/null | tr '\n' '|')"; fi
if grep -qxF 'token [nonce] end' "$O/c/transcript.txt" && ! grep -rqa 'R-0123456789abcdef' "$O/c"; then pass "(d) redact() replaces an R-<32 hex> token"; else bad "(d) nonce survives"; fi

cap_begin; cap_chunk 0.1 'ok\033[Hno\r\n'; cap_end
render "$O/e1"
{ [ "$RC" -ne 0 ] && printf '%s' "$ROUT" | grep -q 'EVIDENCE-REFUSED control-sequence'; } && pass "(e) CSI H gives control-sequence" || bad "(e) CSI H (rc=$RC out=$ROUT)"
cap_begin; cap_chunk 0.1 'ok\033[2Jno\r\n'; cap_end
render "$O/e2"
{ [ "$RC" -ne 0 ] && printf '%s' "$ROUT" | grep -q 'EVIDENCE-REFUSED control-sequence'; } && pass "(e) CSI 2J gives control-sequence" || bad "(e) CSI 2J (rc=$RC out=$ROUT)"
cap_begin; cap_chunk 0.1 'ok\007no\r\n'; cap_end
render "$O/e3"
{ [ "$RC" -ne 0 ] && printf '%s' "$ROUT" | grep -q 'EVIDENCE-REFUSED text-shape'; } && pass "(e) a stray BEL gives text-shape" || bad "(e) BEL (rc=$RC out=$ROUT)"
cap_begin; cap_chunk 0.1 'ok\377\376no\r\n'; cap_end
render "$O/e4"
{ [ "$RC" -ne 0 ] && printf '%s' "$ROUT" | grep -q 'EVIDENCE-REFUSED text-shape'; } && pass "(e) invalid UTF-8 gives text-shape" || bad "(e) UTF-8 (rc=$RC out=$ROUT)"

cap_begin
cap_chunk 0.10 'first <b>row</b> & "quoted" it'"'"'s\r\n'
cap_chunk 0.30 '\033[32mgreen\033[0m second\r\n'
cap_chunk 0.30 'src=x href=y url(z) content: tail\r\n'
cap_end
LABEL='Before <i>aaaa</i>' CLAIM='claim src=1 & url(2)' render "$O/f"
ok_f=1
[ "$RC" -eq 0 ] || ok_f=0
for h in "$O"/f/frames/*.html "$O/f/final.html"; do
    t="${h%.html}.txt"
    [ -f "$t" ] && [ "$(vis "$h" | cmp - "$t" && echo same)" = same ] || { ok_f=0; echo "html/txt differ: $h" >&2; }
done
for t in "$O"/f/frames/*.txt "$O/f/final.txt"; do
    [ "$(head -n 1 "$t")" = 'Before <i>aaaa</i> | claim src=1 & url(2)' ] || ok_f=0
    [ "$(wc -l < "$t")" -eq 46 ] || ok_f=0
done
want_ids="$(find "$O/f/frames" -name '*.txt' -printf '%f\n' | sed 's#\.txt$##' | sort | paste -sd, -)"
got_ids="$(grep -o "^file 'frames/[0-9]*\.png'" "$O/f/frames.ffconcat" | sed "s#file 'frames/##; s#\.png'##" | sort -u | paste -sd, -)"
[ "$want_ids" = "$got_ids" ] && [ -n "$want_ids" ] || { ok_f=0; echo "ffconcat ids $got_ids vs $want_ids" >&2; }
[ "$ok_f" -eq 1 ] && pass "(f) frames and final hold header strip plus rows, equal their html, and frames.ffconcat names only those frames" || bad "(f) canonical visible text (rc=$RC out=$ROUT)"

cap_begin
i=0
while [ "$i" -le 1200 ]; do cap_chunk 0.125 "line $i\\r\\n"; i=$((i + 1)); done
cap_end
render "$O/g1"
{ [ "$RC" -ne 0 ] && printf '%s' "$ROUT" | grep -q 'EVIDENCE-REFUSED too-many-frames'; } && pass "(g) 1201 distinct states give too-many-frames" || bad "(g) 1201 states (rc=$RC out=$(printf '%s' "$ROUT" | head -c 200))"
cap_begin
i=0
while [ "$i" -lt 1200 ]; do cap_chunk 0.125 "line $i\\r\\n"; i=$((i + 1)); done
cap_end
render "$O/g2"
[ "$RC" -eq 0 ] && [ "$(find "$O/g2/frames" -name '*.txt' | wc -l)" -eq 1200 ] && pass "(g) exactly 1200 distinct states are accepted" || bad "(g) 1200 states (rc=$RC out=$(printf '%s' "$ROUT" | head -c 200))"

cap_begin
cap_chunk 0.10 'alpha\r\n'
cap_chunk 0.50 '\033[33mbeta\033[0m\r\n'
cap_chunk 0.03 'gamma\r\n'
cap_end
render "$O/h1"
rc1="$RC"
TIMING="$CAP/adv.log" render "$O/h2"
if [ "$rc1" -eq 0 ] && [ "$RC" -eq 0 ] && diff -r "$O/h1" "$O/h2" >/dev/null; then pass "(h) the classic and advanced timing forms give identical frames"; else bad "(h) timing forms differ (rc=$rc1/$RC)"; fi

ok_i=1
for h in "$O"/f/frames/*.html "$O/f/final.html"; do
    [ "$(grep -o '<meta http-equiv="Content-Security-Policy" content="default-src '"'"'none'"'"'; style-src '"'"'unsafe-inline'"'"'">' "$h" | wc -l)" -eq 1 ] || ok_i=0
    [ "$(grep -o 'Content-Security-Policy' "$h" | wc -l)" -eq 1 ] || ok_i=0
    grep -qE 'src=|href=|url\(|content:' "$h" && ok_i=0
done
[ "$ok_i" -eq 1 ] && pass "(i) every html holds one strict CSP meta and no src=, href=, url( or content: even when the text says so" || bad "(i) csp or injection"

cap_begin
long="$(printf '%*s' 200 '' | tr ' ' 'x')"
cap_chunk 0.10 "$long\\r\\nshort\\r\\n"
cap_end
render "$O/j"
row2="$(sed -n 2p "$O/j/final.txt")"
[ "$RC" -eq 0 ] && [ "${#row2}" -eq 160 ] && row3="$(sed -n 3p "$O/j/final.txt")" && [ "${#row3}" -eq 40 ] && pass "(j) a 200-character line at 160 columns gives a first row of exactly 160 characters" || bad "(j) wrap (rc=$RC len=${#row2})"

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
    printf 'SKIP check-no-tmp-literal (no origin/main ref)\n'; SKIPN=$((SKIPN + 1))
fi

printf '%s passed, %s failed, %s skipped\n' "$P" "$FAILN" "$SKIPN"
[ "$FAILN" -eq 0 ]
