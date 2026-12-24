#!/usr/bin/env bash
# Platform guard (posix-bash): POSIX bash 3.2+.
# Tests vault-clutter-size.sh on synthetic vaults only; no real vault is read.
# Promise: if a class is miscounted, the vault is written to, or a missing vault is not reported as not configured, this fails.
# shellcheck disable=SC2015  # ok/no never fail, so A && ok || no is a safe if/else here
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$HERE/vault-clutter-size.sh"
export TZ=UTC
unset OBSIDIAN_VAULT_PATH VAULT_CLUTTER_RULES LUNA_STATE_DIR VAULT_CLUTTER_BATCH

# shellcheck source=../lib/himmel-tmp.sh
. "$HERE/../lib/himmel-tmp.sh" || exit 1
T="$(himmel_tmp_mkdir vault-clutter-size)" || exit 1
[ -d "$T" ] || exit 1
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { echo "  PASS  $1"; pass=$((pass + 1)); }
no() { echo "  FAIL  $1"; fail=$((fail + 1)); }
eq() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (expected '$2', got '$3')"; fi; }

mkfile() {
  local path="$1" bytes="$2" stamp="$3" body="${4:-}"
  mkdir -p "$(dirname "$path")"
  if [ -n "$body" ]; then printf '%s' "$body" > "$path"; else : > "$path"; fi
  local have; have=$(wc -c < "$path" | tr -d ' ') # read-sink-ok: a synthetic file this test just wrote under its own scratch folder
  if [ "$have" -lt "$bytes" ]; then
    head -c $((bytes - have)) /dev/zero | tr '\0' 'a' >> "$path"
  fi
  touch -t "$stamp" "$path"
}

row() { awk -F'\t' -v c="$2" '$1 == c { print; exit }' "$1"; }
col() { printf '%s\n' "$1" | awk -F'\t' -v n="$2" '{ print $n }'; }

V="$T/vault"
mkfile "$V/10-Specs/a.critic-1.md" 100 202401101200 "SECRET-CONTENT-XYZ"
mkfile "$V/10-Specs/a.critic-2.md" 50 202403201200
mkfile "$V/10-Specs/b.critic-1.md" 30 202402011200
mkfile "$V/.harvest-run-state.jsonl" 200 202402021200
mkfile "$V/pipeline-run-state.json" 10 202402051200
mkfile "$V/sub/not-root-run-state.json" 7 202402051200
mkfile "$V/scratch/x.txt" 40 202404011200
mkfile "$V/Attachments/screenshots/s1.png" 500 202405011200
mkfile "$V/Notes/scratch-ideas.md" 9 202405011200
mkfile "$V/graphify-out/graph.json" 1000 202406011200
mkfile "$V/60-Maps/graph/n1.md" 20 202406021200 "[[c2]]"
mkfile "$V/Clippings/_done/2024-05/c1.md" 300 202405151200
mkfile "$V/Clippings/_done/2024-05/c2.md" 60 202405161200
mkfile "$V/Notes/curated.md" 1 202407011200 "[[c1]] ![[s1.png]] [a](10-Specs/a.critic-1.md) [[Notes/other]]"
mkfile "$V/Notes/other.md" 1 202407011200
mkfile "$V/sessions/s.md" 1 202407011200 "[[b.critic-1]] [[a.critic-2]]"
total_files=$(find "$V" -type f | wc -l | tr -d ' ')
total_bytes=$(find "$V" -type f -exec wc -c {} + | awk '$2 != "total" { s += $1 } END { print s }')

OUT="$T/out-full"
bash "$SCRIPT" --vault "$V" --out-dir "$OUT" > "$T/stdout.txt" 2> "$T/stderr.txt"
eq "T1 a full run exits 0" "0" "$?"
tsv="$OUT/vault-clutter-size.tsv"
[ -f "$tsv" ] && ok "T1b the TSV report is written" || no "T1b the TSV report is written"
[ -f "$OUT/vault-clutter-size.md" ] && ok "T1c the markdown report is written" || no "T1c the markdown report is written"

r=$(row "$tsv" critic-rounds)
eq "T2 critic rounds: count" "3" "$(col "$r" 2)"
eq "T2 critic rounds: bytes" "180" "$(col "$r" 3)"
eq "T2 critic rounds: oldest" "2024-01-10" "$(col "$r" 4)"
eq "T2 critic rounds: newest" "2024-03-20" "$(col "$r" 5)"
r=$(row "$tsv" run-state-root)
eq "T3 run-state at the root: count (a nested file is not counted)" "2" "$(col "$r" 2)"
eq "T3 run-state at the root: bytes" "210" "$(col "$r" 3)"
eq "T3 run-state at the root: oldest" "2024-02-02" "$(col "$r" 4)"
eq "T3 run-state at the root: newest" "2024-02-05" "$(col "$r" 5)"
r=$(row "$tsv" scratch-and-screenshots)
eq "T4 scratch and screenshots: count" "2" "$(col "$r" 2)"
eq "T4 scratch and screenshots: bytes" "540" "$(col "$r" 3)"
eq "T4 scratch and screenshots: oldest" "2024-04-01" "$(col "$r" 4)"
eq "T4 scratch and screenshots: newest" "2024-05-01" "$(col "$r" 5)"
r=$(row "$tsv" graph-dumps)
eq "T5 graph dumps: count" "2" "$(col "$r" 2)"
eq "T5 graph dumps: bytes" "1020" "$(col "$r" 3)"
eq "T5 graph dumps: oldest" "2024-06-01" "$(col "$r" 4)"
eq "T5 graph dumps: newest" "2024-06-02" "$(col "$r" 5)"
r=$(row "$tsv" graduated-clips)
eq "T6 graduated clips: count" "2" "$(col "$r" 2)"
eq "T6 graduated clips: bytes" "360" "$(col "$r" 3)"
eq "T6 graduated clips: oldest" "2024-05-15" "$(col "$r" 4)"
eq "T6 graduated clips: newest" "2024-05-16" "$(col "$r" 5)"

eq "T7 critic rounds: one linked from a curated note" "1" "$(col "$(row "$tsv" critic-rounds)" 6)"
eq "T7 scratch and screenshots: one linked (an embed)" "1" "$(col "$(row "$tsv" scratch-and-screenshots)" 6)"
eq "T7 graduated clips: one linked, a graph dump link does not count" "1" "$(col "$(row "$tsv" graduated-clips)" 6)"
eq "T7 run-state: none linked" "0" "$(col "$(row "$tsv" run-state-root)" 6)"
eq "T7 graph dumps: none linked" "0" "$(col "$(row "$tsv" graph-dumps)" 6)"

r=$(row "$tsv" critic-rounds)
share=$(awk -v b=180 -v t="$total_bytes" 'BEGIN { printf "%.1f", 100 * b / t }')
eq "T8 share of vault bytes" "$share" "$(col "$r" 7)"
share=$(awk -v b=3 -v t="$total_files" 'BEGIN { printf "%.1f", 100 * b / t }')
eq "T8 share of vault files" "$share" "$(col "$r" 8)"
eq "T8 suggested owner is filled" "yes" "$([ -n "$(col "$r" 9)" ] && echo yes || echo no)"

grep -q '^| Class ' "$OUT/vault-clutter-size.md" && ok "T9 the markdown report has a table" || no "T9 the markdown report has a table"
leak=0
for f in "$T/stdout.txt" "$OUT/vault-clutter-size.md" "$tsv"; do
  grep -q 'SECRET-CONTENT-XYZ' "$f" && leak=1
  grep -q 'x.txt\|s1.png\|graph.json' "$f" && leak=1
done
eq "T9b neither contents nor file names reach the output" "0" "$leak"
[ ! -e "$OUT/progress.tsv" ] && ok "T9c a finished run leaves no progress state" || no "T9c a finished run leaves no progress state"

OUT2="$T/out-small"
mkdir -p "$T/v2/Notes"
mkfile "$T/v2/Notes/n.md" 5 202401011200
bash "$SCRIPT" --vault "$T/v2" --out-dir "$OUT2" > /dev/null 2>&1
eq "T10 a vault with no class folder exits 0" "0" "$?"
eq "T10 missing graph dump folder reports 0" "0" "$(col "$(row "$OUT2/vault-clutter-size.tsv" graph-dumps)" 2)"
eq "T10 missing class has no oldest date" "-" "$(col "$(row "$OUT2/vault-clutter-size.tsv" graph-dumps)" 4)"
eq "T10 every class still has a row" "5" "$(grep -c -E '^(critic-rounds|run-state-root|scratch-and-screenshots|graph-dumps|graduated-clips)	' "$OUT2/vault-clutter-size.tsv")"

OUT3="$T/out-cap"
out=$(VAULT_CLUTTER_BATCH=2 bash "$SCRIPT" --vault "$V" --out-dir "$OUT3" --max-files 5 2>&1)
eq "T11 the file cap stops the run with exit 3" "3" "$?"
[ ! -e "$OUT3/vault-clutter-size.tsv" ] && ok "T11b a partial run writes no report" || no "T11b a partial run writes no report"
[ -s "$OUT3/cursor" ] && ok "T11c a partial run saves progress" || no "T11c a partial run saves progress"
case "$out" in *partial*) ok "T11d the partial run says so" ;; *) no "T11d the partial run says so: $out" ;; esac
rc=3; runs=1; resumed=0
while [ "$rc" -eq 3 ] && [ "$runs" -lt 20 ]; do
  out=$(VAULT_CLUTTER_BATCH=2 bash "$SCRIPT" --vault "$V" --out-dir "$OUT3" --max-files 5 2>&1); rc=$?
  case "$out" in *resum*) resumed=1 ;; esac
  runs=$((runs + 1))
done
eq "T12 resuming under the cap finishes with exit 0" "0" "$rc"
eq "T12b a later run resumed from the saved progress" "1" "$resumed"
eq "T12c the resumed result equals an uninterrupted run" "$(grep -v '^(all files)' "$tsv" | cksum)" "$(grep -v '^(all files)' "$OUT3/vault-clutter-size.tsv" | cksum)"
eq "T12d the vault totals equal an uninterrupted run" "$(grep '^(all files)' "$tsv" | cut -f2,3)" "$(grep '^(all files)' "$OUT3/vault-clutter-size.tsv" | cut -f2,3)"

SHIM="$T/shim"; mkdir -p "$SHIM"
real_stat=$(command -v stat)
printf '#!/bin/sh\nsleep 1\nexec %s "$@"\n' "$real_stat" > "$SHIM/stat"
chmod +x "$SHIM/stat"
OUT4="$T/out-time"
out=$(PATH="$SHIM:$PATH" VAULT_CLUTTER_BATCH=3 bash "$SCRIPT" --vault "$V" --out-dir "$OUT4" --budget-seconds 1 2>&1)
eq "T13 the time box stops the run with exit 3" "3" "$?"
[ -s "$OUT4/cursor" ] && ok "T13b a timed-out run saves progress" || no "T13b a timed-out run saves progress"
out=$(VAULT_CLUTTER_BATCH=3 bash "$SCRIPT" --vault "$V" --out-dir "$OUT4" --budget-seconds 0 2>&1)
eq "T14 resuming without a time box finishes with exit 0" "0" "$?"
eq "T14b the timed result equals an uninterrupted run" "$(grep -v '^(all files)' "$tsv" | cksum)" "$(grep -v '^(all files)' "$OUT4/vault-clutter-size.tsv" | cksum)"

out=$(bash "$SCRIPT" --out-dir "$T/out-nc" 2>&1); rc=$?
eq "T15 an unset vault exits 0" "0" "$rc"
case "$out" in *"not configured"*) ok "T15b an unset vault prints not configured" ;; *) no "T15b an unset vault prints not configured: $out" ;; esac
out=$(bash "$SCRIPT" --vault "$T/nope" --out-dir "$T/out-nc" 2>&1); rc=$?
eq "T15c a missing vault directory exits 0" "0" "$rc"
case "$out" in *"not configured"*) ok "T15d a missing vault directory prints not configured" ;; *) no "T15d a missing vault directory prints not configured: $out" ;; esac
[ ! -e "$T/out-nc" ] && ok "T15e not configured writes nothing" || no "T15e not configured writes nothing"
out=$(OBSIDIAN_VAULT_PATH="$V" bash "$SCRIPT" --out-dir "$T/out-env" 2>&1); rc=$?
eq "T15f the vault can come from OBSIDIAN_VAULT_PATH" "0" "$rc"
[ -f "$T/out-env/vault-clutter-size.tsv" ] && ok "T15g the env vault is scanned" || no "T15g the env vault is scanned"

before=$(tar -cf - -C "$V" . | cksum)
bash "$SCRIPT" --vault "$V" --out-dir "$T/out-ro1" > /dev/null 2>&1
VAULT_CLUTTER_BATCH=2 bash "$SCRIPT" --vault "$V" --out-dir "$T/out-ro2" --max-files 3 > /dev/null 2>&1
after=$(tar -cf - -C "$V" . | cksum)
eq "T16 the vault is byte-for-byte identical after a full and a partial run" "$before" "$after"

OUT5="$T/out-lock"; mkdir -p "$OUT5/.lock"
sleep 30 & holder=$!
echo "$holder" > "$OUT5/.lock/pid"
bash "$SCRIPT" --vault "$V" --out-dir "$OUT5" > /dev/null 2>&1
eq "T17 a held lock stops a second run with exit 4" "4" "$?"
kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
bash "$SCRIPT" --vault "$V" --out-dir "$OUT5" > /dev/null 2>&1
eq "T17b a lock whose holder is gone is taken over" "0" "$?"
[ ! -e "$OUT5/.lock" ] && ok "T17c the lock is released on exit" || no "T17c the lock is released on exit"

bash "$SCRIPT" --vault "$V" --out-dir "$V/state" > /dev/null 2>&1
eq "T18 an out-dir inside the vault is refused with exit 2" "2" "$?"
[ ! -e "$V/state" ] && ok "T18b nothing is created inside the vault" || no "T18b nothing is created inside the vault"

printf 'mine\tNotes/other*\tme\n' > "$T/rules.tsv"
bash "$SCRIPT" --vault "$V" --out-dir "$T/out-rules" --rules "$T/rules.tsv" > /dev/null 2>&1
eq "T19 a custom rules file runs" "0" "$?"
eq "T19b the custom class is counted" "1" "$(col "$(row "$T/out-rules/vault-clutter-size.tsv" mine)" 2)"
eq "T19c a class absent from the rules is not reported" "0" "$(grep -c '^critic-rounds' "$T/out-rules/vault-clutter-size.tsv")"

bash "$SCRIPT" --vault "$V" --out-dir "$T/out-bad" --max-files nope > /dev/null 2>&1
eq "T20 a bad --max-files is a usage error" "2" "$?"
out=$(bash "$SCRIPT" --vault "$V" --out-dir "$T/out-oct" --max-files 08 --budget-seconds 09 2>&1); rc=$?
case "$rc:$out" in *"too great"*) no "T20a zero-padded numbers hit an octal error" ;; 0:* | 3:*) ok "T20a zero-padded --max-files and --budget-seconds are read as decimal" ;; *) no "T20a zero-padded numbers (rc $rc)" ;; esac
bash "$SCRIPT" --vault "$V" --out-dir "$T/out-bad" --rules "$T/missing.tsv" > /dev/null 2>&1
eq "T20b a missing rules file is a usage error" "2" "$?"

bash "$SCRIPT" --vault "$V" --out-dir "$T/ghost/../vault/rep" > /dev/null 2>&1
eq "T21 an out-dir that climbs back into the vault is refused" "2" "$?"
[ ! -e "$V/rep" ] && ok "T21b nothing was created inside the vault" || no "T21b nothing was created inside the vault"
mkdir -p "$T/rel-base"
(cd "$T/rel-base" && bash "$SCRIPT" --vault "$V" --out-dir ../out-rel > /dev/null 2>&1)
eq "T21c a parent-relative out-dir outside the vault still works" "0" "$?"
[ -f "$T/out-rel/vault-clutter-size.tsv" ] && ok "T21d the report landed in the parent-relative folder" || no "T21d the report landed in the parent-relative folder"

mkdir -p "$T/out-sym"
ln -s "$V/Notes/other.md" "$T/out-sym/vault-clutter-size.tsv"
bash "$SCRIPT" --vault "$V" --out-dir "$T/out-sym" > /dev/null 2>&1
eq "T22 a report path that is a symlink is refused" "2" "$?"
eq "T22b the note behind the symlink is untouched" "1" "$(wc -c < "$V/Notes/other.md" | tr -d ' ')"

cp "$HERE/vault-clutter-classes.tsv" "$T/locked-rules.tsv"
chmod 000 "$T/locked-rules.tsv"
if [ -r "$T/locked-rules.tsv" ]; then
  ok "T23 skipped: this user reads a mode 000 file"
else
  bash "$SCRIPT" --vault "$V" --rules "$T/locked-rules.tsv" --out-dir "$T/out-locked" > /dev/null 2>&1
  eq "T23 an unreadable rules file is a usage error" "2" "$?"
fi

echo "vault-clutter-size: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
