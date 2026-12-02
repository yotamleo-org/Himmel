#!/usr/bin/env bash
# billed-exempt: API-lane bridge; the chief or a worker invokes it for one class sweep and the API-credit ledger meters it
# Haiku bulk-child process bridge on the API lane, for ONE task class: read-only class-sweep site
# enumeration. The caller gives a defect-class description and absolute file paths; one Haiku call returns the
# sites (file:line) where the class occurs, as a bounded JSON artifact. It is a trusted-dispatch caller of
# claude-api.sh and adds no launch path of its own.
#
# Usage: bulk-call.sh --task-id ID --class-file F --paths-file F --model haiku --max-budget-usd B
#                     [--effort E] [--timeout SECS] [--kind single|batch]
#        bulk-call.sh --cancel ID
# Providers: --model haiku or claude-haiku-* runs through claude-api.sh with Read, Glob and Grep. A gpt luna, mini or
#        nano model runs through openai-api.mjs and a gemini flash model through gemini-api.mjs: one tool-free prompt,
#        billed to that provider's own account and ledger, with no file contents attached, and never on the
#        subscription. --kind batch (a gemini flash model only) sends one request per listed file in ONE
#        gemini-batch.mjs job at the batch rate and merges the sites.
# Env:   whatever claude-api.sh needs (HIMMEL_API_LANE=on, HIMMEL_API_ACCOUNT, ...); HIMMEL_API_TOOLS and
#        HIMMEL_API_KIND are set here and a caller's value is ignored.
# Out:   stdout = the artifact path (JSON, mode 600, under <disk temp root>/claude-<uid>/bulk-<ID>).
#        status OK (exit 0) | DENIED | ERROR | INVALID | REFUSED | TIMEOUT | CANCELLED (exit 3);
#        exit 2 = a usage refusal before any call; exit 4 = not a trusted dispatch. A refused or failed API call
#        alerts inside claude-api.sh and never runs on the subscription: the fallback is off by default, and only
#        HIMMEL_API_FALLBACK=on opts in.
# Trusted dispatch: refused from a chief-spawned worker (HIMMEL_CONSOLE_LEG) and a chief relay
# (HIMMEL_CONSOLE_RELAY), as write-verdict.sh and go.sh refuse them: a worker cannot spend the API credit on its own
# authority, its chief launches the call.
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/qmd-bounded.sh
. "$REPO/scripts/lib/qmd-bounded.sh" || { echo "bulk-call: cannot load qmd-bounded.sh" >&2; exit 2; }
# shellcheck source=scripts/lib/llm-backend.sh
. "$REPO/scripts/lib/llm-backend.sh" || { echo "bulk-call: cannot load llm-backend.sh" >&2; exit 2; }

usage() { echo "bulk-call: $*" >&2; exit 2; }
seg_ok() { case "$1" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;; esac; }

# Read, Glob and Grep are the whole grant: no Agent/Task tool, so the child cannot spawn, and no write or shell
BULK_TOOLS="Read,Glob,Grep"
BUDGET_CEILING="0.05"
CLASS_MAX=8192
PATHS_MAX=40
. "$REPO/scripts/lib/himmel-tmp.sh" || { echo "bulk-call: cannot load himmel-tmp.sh" >&2; exit 2; }
ROOT="$(himmel_judge_scratch_root)" || { echo "bulk-call: no disk temp root: scripts/lib/himmel-tmp.sh refused it (RAM-backed or unreadable-type filesystem, or a HIMMEL_TMP_ROOT that is not an absolute plain disk path); set HIMMEL_TMP_ROOT to a directory on disk and run again" >&2; exit 2; }

# a pid and every descendant of it, deepest first, so a cancel reaches claude and anything it left running
# shellcheck disable=SC2329 # called from kill_tree
tree_pids() {
  local kid
  for kid in $(pgrep -P "$1" 2>/dev/null); do tree_pids "$kid"; done
  echo "$1"
}

# TERM the whole tree, wait (bounded) for the call to stop and settle its reservation, then KILL whatever
# ignored it. A fixed short grace let the KILL land on claude-api.sh mid-settle on a loaded box.
# shellcheck disable=SC2329 # invoked from the TERM trap string below
kill_tree() {
  local pids p i=0 live=1
  pids="$(tree_pids "$1")"
  for p in $pids; do kill -TERM "$p" 2>/dev/null; done
  # the call's own pid is this shell's child and stays a zombie until the wait below, so it is not polled
  while [ "$live" -eq 1 ] && [ "$i" -lt 100 ]; do
    live=0
    for p in $pids; do [ "$p" = "$1" ] || ! kill -0 "$p" 2>/dev/null || live=1; done
    [ "$live" -eq 0 ] || { sleep 0.1; i=$((i + 1)); }
  done
  for p in $pids; do kill -KILL "$p" 2>/dev/null; done
}

# cancel is trusted dispatch too: a worker cannot stop a call its chief launched
[ -z "${HIMMEL_CONSOLE_LEG:-}" ] && [ -z "${HIMMEL_CONSOLE_RELAY:-}" ] ||
  { echo "bulk-call: refusing - a chief worker or relay does not launch or cancel API calls on its own authority; ask your chief" >&2; exit 4; }

if [ "${1:-}" = "--cancel" ]; then
  [ "$#" -eq 2 ] || usage "--cancel needs exactly one task id"
  seg_ok "$2" || usage "task id must be a path segment"
  # the running bridge holds this lock for its whole life, so a free lock means no run and the pid file is stale
  # (a reused pid is never signalled)
  if [ ! -f "$ROOT/bulk-$2.lock" ] || ! exec 9<"$ROOT/bulk-$2.lock"; then echo "bulk-call: no running task $2" >&2; exit 3; fi
  # prim-ok: a non-blocking probe (flock -n) of a lock another process holds for its whole life; with_lock blocks and scopes to one command
  if flock -n 9; then echo "bulk-call: no running task $2" >&2; exit 3; fi
  P="$(cat "$ROOT/bulk-$2/pid" 2>/dev/null)"
  case "$P" in ''|*[!0-9]*) echo "bulk-call: task $2 has no pid yet" >&2; exit 3 ;; esac
  # the pid file can lag a restart: only the process that really holds the lock (fd 9) is signalled
  [ "$(readlink "/proc/$P/fd/9" 2>/dev/null)" = "$ROOT/bulk-$2.lock" ] || { echo "bulk-call: task $2 pid is not the lock holder" >&2; exit 3; }
  kill -TERM "$P" || { echo "bulk-call: cannot signal task $2" >&2; exit 3; }
  echo "bulk-call: cancel sent to task $2"
  exit 0
fi

TASK="" CFILE="" PFILE="" MODEL="" BUDGET="" EFFORT="" TIMEOUT=300 KIND=single
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || usage "$1 needs a value"
  case "$1" in
    --task-id) TASK=$2 ;; --class-file) CFILE=$2 ;; --paths-file) PFILE=$2 ;; --model) MODEL=$2 ;;
    --max-budget-usd) BUDGET=$2 ;; --effort) EFFORT=$2 ;; --timeout) TIMEOUT=$2 ;; --kind) KIND=$2 ;;
    *) usage "unknown argument $1" ;;
  esac
  shift 2
done

seg_ok "$TASK" || usage "--task-id must be a path segment ([A-Za-z0-9][A-Za-z0-9._-]*)"
PROVIDER="$(llm_backend_model_provider "$MODEL")" || PROVIDER=""
case "$PROVIDER:$MODEL" in
  anthropic:claude-haiku-*|anthropic:haiku) ;;
  openai:gpt-*-luna|openai:gpt-*-mini|openai:gpt-*-nano) ;;
  gemini:gemini-*flash*) ;;
  *) usage "--model must be a bulk-tier model (haiku, a gpt luna, mini or nano, or a gemini flash), got '$MODEL'" ;;
esac
case "$KIND" in
  single) ;;
  batch) [ "$PROVIDER" = gemini ] || usage "--kind batch needs a gemini flash model, got '$MODEL'" ;;
  *) usage "--kind must be single or batch, got '$KIND'" ;;
esac
[ "$KIND" != batch ] || [ -z "$EFFORT" ] || usage "--effort is not supported with --kind batch"
case "$MODEL" in *[!A-Za-z0-9._:/@-]*) usage "--model has characters outside [A-Za-z0-9._:/@-]" ;; esac
case "$BUDGET" in ''|*[!0-9.]*|*.*.*|.*|*.) usage "--max-budget-usd must be a decimal number" ;; esac
awk -v b="$BUDGET" -v c="$BUDGET_CEILING" 'BEGIN { exit !(b + 0 > 0 && b + 0 <= c + 0) }' ||
  usage "--max-budget-usd must be above 0 and at most $BUDGET_CEILING"
case "$EFFORT" in ''|*[!A-Za-z0-9._-]*|-*) [ -z "$EFFORT" ] || usage "--effort needs [A-Za-z0-9._-]" ;; esac
case "$TIMEOUT" in ''|*[!0-9]*) usage "--timeout must be whole seconds above 0" ;; esac
TIMEOUT=$((10#$TIMEOUT))
[ "$TIMEOUT" -gt 0 ] && [ "$TIMEOUT" -le 3600 ] || usage "--timeout must be 1 to 3600 seconds"
for f in "$CFILE" "$PFILE"; do
  [ -f "$f" ] && [ ! -L "$f" ] && [ -r "$f" ] || usage "$f must be a readable regular file, not a symlink"
  [ "$(LC_ALL=C tr -d '\000' < "$f" | wc -c)" = "$(wc -c < "$f")" ] || usage "$f holds a NUL byte"
done
CSIZE="$(wc -c < "$CFILE")"
[ "$CSIZE" -gt 0 ] && [ "$CSIZE" -le "$CLASS_MAX" ] || usage "--class-file must be 1 to $CLASS_MAX bytes"
NPATHS=0
while IFS= read -r p || [ -n "$p" ]; do
  [ -n "$p" ] || continue
  case "$p" in /*) ;; *) usage "every path must be absolute: $p" ;; esac
  case "/$p/" in */../*|*/./*) usage "a path may not hold a . or .. segment: $p" ;; esac
  [ -f "$p" ] && [ ! -L "$p" ] || usage "not a regular file (or a symlink): $p"
  NPATHS=$((NPATHS + 1))
done < "$PFILE"
[ "$NPATHS" -gt 0 ] && [ "$NPATHS" -le "$PATHS_MAX" ] || usage "--paths-file must list 1 to $PATHS_MAX files"

# one task id = one owned work dir; a live run on the same id is refused, a finished one is started clean
WORK="$ROOT/bulk-$TASK"
(umask 077; mkdir -p "$ROOT") 2>/dev/null
# checked before the chmod, which would follow a planted symlink and change its target
[ -d "$ROOT" ] && [ ! -L "$ROOT" ] && [ -O "$ROOT" ] || usage "$ROOT must be a real directory owned by this user"
chmod 700 "$ROOT" || usage "cannot restrict $ROOT to this user"
exec 9>"$ROOT/bulk-$TASK.lock" || usage "cannot open the task lock"
# prim-ok: fail-fast (flock -n) and held on fd 9 until the process exits; with_lock blocks and scopes to one command
flock -n 9 || usage "task $TASK is already running"
rm -rf "$WORK"
mkdir -p "$WORK/cwd" || usage "cannot create $WORK"
chmod 700 "$WORK"
RAW="$WORK/raw.json" ERR="$WORK/err.txt" PARSED="$WORK/parsed.json" SITES="$WORK/sites.json"
ART="$WORK/bulk-$TASK.json"
JOB="bulk-$TASK-$(date +%s)-$$"
case "$JOB" in *[!A-Za-z0-9._:-]*) JOB="bulk-$(date +%s)-$$" ;; esac

# The fixed instruction goes first and is the same for every bulk call, so the prefix caches; the class text and
# the paths come last.
if [ "$PROVIDER" = anthropic ]; then
  TOOLS_LINE="You have Read, Glob and Grep only. Never run or change anything."
  READ_LINE="Read each listed file. Report a site only when you can point at the line; do not guess and do not read files that are not listed."
else
  TOOLS_LINE="You have no tools and no file access, and the files are not attached: only their paths are listed below. Never run or change anything."
  READ_LINE="Report a site only when you can point at a line you were shown; do not guess. With no file contents in this message, an empty sites array is the honest answer."
fi
make_prompt() {
  printf '%s' "You are a bulk child: one mechanical task, no judgment calls. $TOOLS_LINE

Task: find every site where the defect class below occurs in the listed files. $READ_LINE

Reply with ONE JSON object and nothing else (no prose, no code fence): {\"sites\":[{\"file\":\"<a listed path, copied exactly>\",\"line\":<1-based line number>,\"why\":\"<one short phrase>\"}]}. An empty sites array is a valid answer.

--- DEFECT CLASS ---
$(cat "$CFILE")

--- FILES (absolute paths, one per line) ---
$1"
}
PROMPT="$(make_prompt "$(cat "$PFILE")")"

EFFORT_ARGS=()
[ -z "$EFFORT" ] || EFFORT_ARGS=(--effort "$EFFORT")

if [ "$KIND" = batch ]; then
  : >"$WORK/requests.jsonl"
  n=0
  while IFS= read -r p || [ -n "$p" ]; do
    [ -n "$p" ] || continue
    n=$((n + 1))
    node -e 'process.stdout.write(JSON.stringify({ key: process.argv[1], prompt: process.argv[2] }) + "\n")' "p$n" "$(make_prompt "$p")" \
      >>"$WORK/requests.jsonl" || usage "cannot write the batch requests"
  done < "$PFILE"
fi

# claude-api.sh holds the reservation and settles or keeps it unknown; this bridge never touches the ledger, so a
# killed call keeps its full reservation. cwd is an empty scratch dir (the sandbox leaves stubs in a call's cwd).
CANCELLED=0 CALL=""
trap 'CANCELLED=1; kill_tree "$CALL"' TERM INT
RC=0
LAUNCHER=claude-api.sh
case "$PROVIDER" in
  openai) LAUNCHER=openai-api.mjs LAUNCH_ARGS=() ;;
  gemini) LAUNCHER=gemini-api.mjs LAUNCH_ARGS=(--corpus himmel-code --purpose inference) ;;
esac
[ "$KIND" != batch ] || LAUNCHER=gemini-batch.mjs
(
  cd "$WORK/cwd" || exit 2
  if [ "$PROVIDER" = anthropic ]; then
    qmd_bounded "$TIMEOUT" env HIMMEL_API_TOOLS="$BULK_TOOLS" HIMMEL_API_KIND=bulk HIMMEL_API_JOB_ID="$JOB" \
      bash "$REPO/scripts/api-lane/claude-api.sh" -p "$PROMPT" --model "$MODEL" --permission-mode dontAsk \
      --max-budget-usd "$BUDGET" --output-format json ${EFFORT_ARGS[@]+"${EFFORT_ARGS[@]}"} >"$RAW" 2>"$ERR"
  elif [ "$KIND" = batch ]; then
    qmd_bounded "$((TIMEOUT + 15))" env HIMMEL_API_CALL_TIMEOUT_S="$TIMEOUT" \
      node "$REPO/scripts/api-lane/gemini-batch.mjs" --requests-file "$WORK/requests.jsonl" --model "$MODEL" \
      --max-budget-usd "$BUDGET" --corpus himmel-code --purpose inference >"$WORK/batch.out" 2>"$ERR"
  else
    qmd_bounded "$((TIMEOUT + 15))" env HIMMEL_API_CALL_TIMEOUT_S="$TIMEOUT" \
      node "$REPO/scripts/api-lane/$LAUNCHER" -p "$PROMPT" --model "$MODEL" --max-budget-usd "$BUDGET" \
      --output-format json ${LAUNCH_ARGS[@]+"${LAUNCH_ARGS[@]}"} ${EFFORT_ARGS[@]+"${EFFORT_ARGS[@]}"} >"$RAW" 2>"$ERR"
  fi
) &
CALL=$!
# published only once the TERM trap is installed, so a cancel can never hit a bridge that has no handler yet
echo "$$" > "$WORK/pid"
wait "$CALL" || RC=$?
# a trapped signal ends the first wait early; reap the killed call before reading its files
[ "$CANCELLED" -eq 0 ] || wait "$CALL" 2>/dev/null

if [ "$KIND" = batch ] && [ "$CANCELLED" -eq 0 ] && [ "$RC" -eq 0 ]; then
  BCOST="$(sed -n -E 's/^gemini-batch: .* cost ([0-9]+\.[0-9]+) USD.*/\1/p' "$ERR" | tail -n 1)"
  # shellcheck disable=SC2016  # the ${...} in the script is JavaScript, not a shell expansion
  node -e '
    const fs = require("node:fs");
    const [outFile, pathsFile, cost, rawOut] = process.argv.slice(1);
    const paths = fs.readFileSync(pathsFile, "utf8").split("\n").filter(Boolean);
    const byKey = new Map();
    for (const l of fs.readFileSync(outFile, "utf8").split("\n")) {
      if (!l.trim()) continue;
      try { const o = JSON.parse(l); byKey.set(o.key, o); } catch { /* an unreadable line leaves its request unanswered */ }
    }
    const emit = (error, text) => { fs.writeFileSync(rawOut, JSON.stringify({ type: "result", subtype: error ? "error_batch_request" : "success",
      is_error: error, total_cost_usd: cost === "" ? null : Number(cost), permission_denials: [], result: text })); process.exit(0); };
    const sites = [];
    for (let i = 0; i < paths.length; i++) {
      const o = byKey.get(`p${i + 1}`);
      if (!o || o.ok !== true) emit(true, "");
      let text = String(o.result ?? "").trim();
      const fence = /^```(?:json)?\n([\s\S]*)\n```$/.exec(text);
      if (fence) text = fence[1].trim();
      let body;
      try { body = JSON.parse(text); } catch { emit(false, text); }
      if (!body || !Array.isArray(body.sites)) emit(false, text);
      for (const s of body.sites) {
        if (!s || s.file !== paths[i]) emit(false, "a site names a file this request was not about");
        sites.push(s);
      }
    }
    emit(false, JSON.stringify({ sites }));
  ' "$WORK/batch.out" "$PFILE" "$BCOST" "$RAW" 2>/dev/null || RC=1
fi

STATUS="" REASON="" COST=""
if [ "$CANCELLED" -eq 1 ]; then
  STATUS=CANCELLED REASON="cancelled by the dispatcher; the reservation stays held in the ledger"
elif [ "$RC" -eq 124 ]; then
  STATUS=TIMEOUT REASON="no result within ${TIMEOUT}s; the reservation stays held in the ledger"
elif [ "$RC" -ne 0 ]; then
  REFUSAL="$(sed -n -E 's/^(claude-api|openai-api|gemini-api|gemini-batch): refused: //p' "$ERR" | head -n 1)"
  if [ -n "$REFUSAL" ]; then STATUS=REFUSED REASON="$REFUSAL"
  else STATUS=ERROR REASON="$LAUNCHER exited $RC; the reservation stays held as unknown"; fi
fi

# A non-zero exit can still leave a JSON result (claude stopped on its own budget): its cost goes into the
# artifact, but the status stays ERROR and no site is kept.
if [ "$CANCELLED" -eq 0 ] && { [ "$RC" -eq 0 ] || { [ "$STATUS" = ERROR ] && [ -s "$RAW" ]; }; }; then
  if node "$REPO/scripts/api-lane/bulk-result.mjs" parse "$RAW" "$PFILE" "$SITES" >"$PARSED" 2>/dev/null; then
    # the parser's own fields, read back with node so no value is ever evaluated by the shell
    pf() { node -e 'const v=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))[process.argv[2]];process.stdout.write(v==null?"":String(v))' "$PARSED" "$1"; }
    PSTATUS="$(pf status)"; COST="$(pf cost_usd)"
    if [ "$RC" -eq 0 ]; then STATUS=$PSTATUS REASON="$(pf reason)"
    else REASON="$LAUNCHER exited $RC; $(pf reason)"; fi
    [ "$PROVIDER" = anthropic ] || [ "$STATUS" != OK ] ||
      REASON="$REASON; no file contents were attached to this non-Claude call, so an empty list means nothing was checked"
  else
    [ "$RC" -ne 0 ] || { STATUS=ERROR REASON="result parser failed"; }
  fi
fi

node "$REPO/scripts/api-lane/bulk-result.mjs" artifact "$ART" "status=$STATUS" "reason=$REASON" "task_id=$TASK" \
  "class=class-sweep" "model=$MODEL" "budget_usd=$BUDGET" "cost_usd=$COST" "job_id=$JOB" --sites "$SITES" ||
  usage "cannot write the artifact"
rm -f "$WORK/pid"
# the writer can downgrade OK to ERROR; the exit code follows the artifact, not the pre-write status
STATUS="$(node -e 'process.stdout.write(String(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).status))' "$ART" 2>/dev/null)" || STATUS=ERROR
printf '%s\n' "$ART"
[ "$STATUS" = OK ] || exit 3
exit 0
