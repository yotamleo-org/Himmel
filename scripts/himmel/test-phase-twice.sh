#!/usr/bin/env bash
# scripts/himmel/test-phase-twice.sh - a check that writes joins the live list only when a fall-back loses nothing
#
# Platform guard: POSIX bash 3.2+, jq, gzip, od.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
HOOKS="$HERE/../hooks"
. "$HERE/../lib/fixture-tempdir.sh" || exit 1
TMP=$(fixture_mktemp_dir) || exit 1
trap 'rm -rf "$TMP"' EXIT
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }

READERS="check-hook-file-parse"
proven=""

state() {
  (cd "$1" && find . -type f ! -name pid | LC_ALL=C sort | while read -r f; do
    echo "== $f"
    sed -E 's/[0-9]{2}:[0-9]{2}:[0-9]{2}/TIME/g' "$f"
  done)
}

run() {
  local home=$1 out=$2
  shift 2
  # shellcheck disable=SC2016
  printf '%s' "$PAYLOAD" | env HOME="$home" HIMMEL_TEST_FIXTURE=1 HIMMEL_CONSOLE_LEG=1 XDG_RUNTIME_DIR="$home/run" \
    TOKEN_ALERT_DIR="$home/alerts" MERGE_BLOCK_ALERT_CMD="$TMP/send.sh" TELEGRAM_ACCESS_PATH="$TMP/access.json" \
    SENT_HOME="$home" bash -c 'echo "$$" > "$SENT_HOME/pid"; exec bash "$0"' "$@" > "$out.out" 2> "$out.err"
  echo "$?" > "$out.rc"
}

same_caller() { cmp -s "$1.rc" "$2.rc" && cmp -s "$1.out" "$2.out" && cmp -s "$1.err" "$2.err"; }

twice() {
  local name=$1 wrote=$2
  run "$TMP/$name/one" "$TMP/$name/a" "$HOOKS/$name.sh"
  run "$TMP/$name/two" "$TMP/$name/b" "$HOOKS/$name.sh"
  run "$TMP/$name/two" "$TMP/$name/c" "$HOOKS/$name.sh"
  if [ ! -s "$TMP/$name/one/$wrote" ]; then
    bad "$name: one run wrote no $wrote, so the row compares nothing"
  elif ! same_caller "$TMP/$name/a" "$TMP/$name/b" || ! same_caller "$TMP/$name/a" "$TMP/$name/c"; then
    bad "$name: a run of two gives the caller another exit code or message than one run"
  elif [ "$(state "$TMP/$name/one")" != "$(state "$TMP/$name/two")" ]; then
    bad "$name: two runs leave another state than one run"
  else
    ok "$name: two runs equal one, in state and in what the caller gets"
    return 0
  fi
  return 1
}

printf '{"allowFrom":["12345"]}' > "$TMP/access.json"
cat > "$TMP/send.sh" <<'EOF'
#!/usr/bin/env bash
if [ -e "$SENT_HOME/end-first" ]; then
  rm -f "$SENT_HOME/end-first"
  kill -9 "$(cat "$SENT_HOME/pid")"
  exit 1
fi
printf '%s\t%s\n' "$1" "$2" >> "$SENT_HOME/sent.log"
EOF
chmod +x "$TMP/send.sh"

seq 1 3 > "$TMP/read.txt"
PAYLOAD=$(jq -cn --arg p "$TMP/read.txt" '{tool_name:"Read", session_id:"s1", tool_use_id:"tu1", tool_input:{file_path:$p, offset:1, limit:3}}')
for home in one two; do
  mkdir -p "$TMP/record-read-clamp/$home/run"
  run "$TMP/record-read-clamp/$home" "$TMP/record-read-clamp/before" "$HOOKS/read-clamp.sh"
done
PAYLOAD=$(jq -c '. + {tool_response:{type:"text", file:{filePath:.tool_input.file_path, startLine:1, numLines:3, totalLines:3}}}' <<<"$PAYLOAD")
pending=$(cd "$TMP/record-read-clamp/one" && find . -type d -name pending | head -1)
twice record-read-clamp "${pending%/pending}/done.tsv" && proven="$proven record-read-clamp"

B62=0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz
mk_tok() {
  local b0 b1 b2 b3 c sum="" i
  read -r b0 b1 b2 b3 < <(printf '%s' "$2" | gzip -c | tail -c 8 | head -c 4 | od -An -v -tu1)
  c=$((b0 + b1 * 256 + b2 * 65536 + b3 * 16777216))
  for ((i = 0; i < 6; i++)); do sum="${B62:c%62:1}$sum"; c=$((c / 62)); done
  printf '%s%s%s' "$1" "$2" "$sum"
}
token=$(mk_tok "ghp""_" "$(printf 'A%.0s' {1..30})")
PAYLOAD=$(jq -cn --arg r "T=$token" '{session_id:"s1", tool_name:"Bash", tool_input:{command:"x"}, tool_response:{stdout:$r}}')
name=detect-token-in-output
mkdir -p "$TMP/$name/one" "$TMP/$name/two" "$TMP/$name/ended"
double=1
twice "$name" sent.log || double=0
: > "$TMP/$name/ended/end-first"
run "$TMP/$name/ended" "$TMP/$name/d" "$HOOKS/$name.sh"
run "$TMP/$name/ended" "$TMP/$name/e" "$HOOKS/$name.sh"
if [ -e "$TMP/$name/ended/end-first" ] || [ "$(cat "$TMP/$name/d.rc")" = 0 ]; then
  bad "$name: the first run was not ended between its claim and its send"
elif [ -s "$TMP/$name/ended/sent.log" ]; then
  ok "$name: a first run ended before its send still gets the message out"
  [ "$double" = 1 ] && proven="$proven $name"
else
  echo "held $name: a first run ended between claim and send leaves no message, so it stays off the live list"
fi

unproven=""
while read -r event name; do
  case " $READERS $proven " in *" $name "*) ;; *) unproven="$unproven $event:$name" ;; esac
done < "$HERE/phase/live"
if [ -f "$HERE/phase/live" ] && [ -z "$unproven" ]; then ok "every live entry reads only, or has its rows green"; else bad "live without its rows:$unproven"; fi

once=""
while read -r name _; do
  case "$name" in ''|'#'*) continue ;; esac
  if grep -q " $name\$" "$HERE/phase/live"; then once="$once $name"; fi
done < "$HERE/phase/speaks-once"
if [ -s "$HERE/phase/speaks-once" ] && [ -z "$once" ]; then ok "no check that speaks once is on the live list"; else bad "a check that speaks once is on the live list:$once"; fi

starts=$(cat "$HERE"/phase/*.json | jq -r --rawfile once "$HERE/phase/speaks-once" '($once | split("\n") | map(select(length > 0 and (startswith("#") | not)) | split(" ")[0])) as $names
  | .groups[].members[] | (.script | split("/") | last | rtrimstr(".sh")) as $n | select(($names | index($n)) and .go_only != true) | $n')
if [ -z "$starts" ]; then ok "the program never starts the file of a check that speaks once"; else bad "the program may start the file of a check that speaks once: $starts"; fi

if [ "$fails" -eq 0 ]; then
  echo "PASS - test-phase-twice.sh"
else
  echo "FAIL - test-phase-twice.sh ($fails failure(s))"
  exit 1
fi
