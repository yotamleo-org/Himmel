#!/usr/bin/env bash
# billed-exempt: API-lane judge bridge; a chief sends one verdict question on purpose and the API-credit ledger meters it
# Read-only judge-call bridge on the API lane.
# A chief sends ONE verdict-grade question to claude-api.sh instead of a native subagent and gets back a
# bounded artifact; a valid verdict is recorded with write-verdict.sh, so the record go.sh reads is the same one
# an in-process judge writes.
#
# Usage: judge-call.sh --qid Q --pr N --head <40-hex> --question-file F --model M --max-budget-usd B
#                      [--effort E] [--timeout SECS] [--judge NAME]
# Env:   whatever claude-api.sh needs (HIMMEL_API_LANE=on, HIMMEL_API_ACCOUNT, ...); HIMMEL_API_TOOLS and
#        HIMMEL_API_KIND are set here and a caller's value is ignored.
# Out:   stdout = the artifact path (JSON, mode 600, under the judge dir <disk temp root>/claude-<uid>/j<PR>[a-z]).
#        status RECORDED (exit 0) | STALE | MISSING | DENIED | ERROR | UNRECORDED | REFUSED | TIMEOUT (exit 3);
#        exit 2 = a usage refusal before any call. The launcher reads HIMMEL_API_CHAIN and handles alerts.
#        A judge call reaches the subscription only with the station's operator grant, with or without a chain.
# Providers: --model names the family. claude-opus-*, claude-sonnet-*, opus and sonnet run through claude-api.sh with
#        Read, Glob and Grep. gemini-4-carbon runs through gemini-api.mjs (and a gpt model through
#        openai-api.mjs) only while scripts/lanes/lanes.json ranks it as a judge; gpt-6.2-sol is not ranked, so it is
#        refused with exit 2. One tool-free prompt, billed to that provider's own account and ledger (HIMMEL_OPENAI_ACCOUNT or
#        HIMMEL_GEMINI_ACCOUNT, key file beside its roster), the same artifact, signed verdict and write-verdict.sh
#        record. The ceilings rows are withheld from a non-Claude judge. A refused or failed call there never runs on
#        the subscription, whatever HIMMEL_API_FALLBACK or HIMMEL_API_CHAIN says.
set -u

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=scripts/lib/qmd-bounded.sh
. "$REPO/scripts/lib/qmd-bounded.sh" || { echo "judge-call: cannot load qmd-bounded.sh" >&2; exit 2; }
# shellcheck source=scripts/lib/llm-backend.sh
. "$REPO/scripts/lib/llm-backend.sh" || { echo "judge-call: cannot load llm-backend.sh" >&2; exit 2; }

usage() { echo "judge-call: $*" >&2; exit 2; }

JUDGE_TOOLS="Read,Glob,Grep"
BUDGET_CEILING="2.00"
QUESTION_MAX=65536

QID="" PR="" HEAD="" QFILE="" MODEL="" BUDGET="" EFFORT="" TIMEOUT=600 NAME=api-judge
while [ "$#" -gt 0 ]; do
  [ "$#" -ge 2 ] || usage "$1 needs a value"
  case "$1" in
    --qid) QID=$2 ;; --pr) PR=$2 ;; --head) HEAD=$2 ;; --question-file) QFILE=$2 ;; --model) MODEL=$2 ;;
    --max-budget-usd) BUDGET=$2 ;; --effort) EFFORT=$2 ;; --timeout) TIMEOUT=$2 ;; --judge) NAME=$2 ;;
    *) usage "unknown argument $1" ;;
  esac
  shift 2
done

seg_ok() { case "$1" in ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._-]*) return 1 ;; esac; }
seg_ok "$QID" || usage "--qid must be a path segment ([A-Za-z0-9][A-Za-z0-9._-]*)"
seg_ok "$NAME" || usage "--judge must be a path segment"
case "$PR" in ''|0*|*[!0-9]*) usage "--pr must be a PR number without a leading zero" ;; esac
case "$HEAD" in *[!0-9a-f]*|'') usage "--head must be the full 40-char lowercase hex sha" ;; esac
[ "${#HEAD}" -eq 40 ] || usage "--head must be the full 40-char lowercase hex sha"
PROVIDER="$(llm_backend_model_provider "$MODEL")" || PROVIDER=""
case "$PROVIDER:$MODEL" in
  anthropic:claude-opus-*|anthropic:claude-sonnet-*|anthropic:opus|anthropic:sonnet) ;;
  openai:gpt-6.2-sol|gemini:gemini-4-carbon)
    LANES_PROVIDER=codex
    [ "$PROVIDER" = openai ] || LANES_PROVIDER=antigravity
    node --input-type=module -e '
      const [, lane, model, effort, calibration] = process.argv;
      const { providerModelEntry, effectiveJudgeClass } = await import(calibration);
      const entry = providerModelEntry(lane, model)?.entry;
      const kinds = (k) => (Array.isArray(entry?.[k]) ? entry[k] : null);
      const ranked = entry && !(kinds("denied_kinds") ?? []).includes("judge") &&
        (!kinds("allowed_kinds") || kinds("allowed_kinds").includes("judge")) &&
        (effort ? [effort] : entry.efforts ?? []).some((e) => effectiveJudgeClass(lane, model, e));
      process.exit(ranked ? 0 : 1);
    ' "$LANES_PROVIDER" "$MODEL" "$EFFORT" "$REPO/scripts/lib/judge-calibration.mjs" ||
      usage "--model $MODEL is not a judgment-tier model: scripts/lanes/lanes.json does not rank it as a judge"
    ;;
  *) usage "--model must be a judgment-tier model (opus or sonnet, or gpt-6.2-sol or gemini-4-carbon when lanes.json ranks it as a judge), got '$MODEL'" ;;
esac
case "$MODEL" in *[!A-Za-z0-9._:/@-]*) usage "--model has characters outside [A-Za-z0-9._:/@-]" ;; esac
case "$BUDGET" in ''|*[!0-9.]*|*.*.*|.*|*.) usage "--max-budget-usd must be a decimal number" ;; esac
awk -v b="$BUDGET" -v c="$BUDGET_CEILING" 'BEGIN { exit !(b + 0 > 0 && b + 0 <= c + 0) }' ||
  usage "--max-budget-usd must be above 0 and at most $BUDGET_CEILING"
case "$EFFORT" in ''|*[!A-Za-z0-9._-]*|-*) [ -z "$EFFORT" ] || usage "--effort needs [A-Za-z0-9._-]" ;; esac
case "$TIMEOUT" in ''|*[!0-9]*) usage "--timeout must be whole seconds above 0" ;; esac
TIMEOUT=$((10#$TIMEOUT))
[ "$TIMEOUT" -gt 0 ] || usage "--timeout must be whole seconds above 0"
[ "$TIMEOUT" -le 3600 ] || usage "--timeout is at most 3600 seconds"
[ -f "$QFILE" ] && [ ! -L "$QFILE" ] && [ -r "$QFILE" ] || usage "--question-file must be a readable regular file, not a symlink"
QSIZE="$(wc -c < "$QFILE")"
[ "$QSIZE" -gt 0 ] && [ "$QSIZE" -le "$QUESTION_MAX" ] || usage "--question-file must be 1 to $QUESTION_MAX bytes"
[ "$(LC_ALL=C tr -d '\000' < "$QFILE" | wc -c)" = "$QSIZE" ] || usage "--question-file holds a NUL byte"

JD=""
for sfx in "" a b c d e f g h i j k l m n o p q r s t u v w x y z; do
  JD="$(bash "$REPO/scripts/judge-dir.sh" "$PR" $sfx 2>/dev/null)" && [ -n "$JD" ] && break
  JD=""
done
[ -n "$JD" ] || usage "cannot create a judge dir for PR $PR"
WORK="$JD/work-$QID"
mkdir -p "$WORK/cwd" || usage "cannot create $WORK"
RAW="$WORK/raw.json" ERR="$WORK/err.txt" EVID="$WORK/evidence.md" PARSED="$WORK/parsed.json"
rm -f "$RAW" "$ERR" "$EVID" "$PARSED" "$WORK/wv.err"
ART="$JD/judge-call-$QID.json"
JOB="judge-$QID-$(date +%s)-$$"
case "$JOB" in *[!A-Za-z0-9._:-]*) JOB="judge-$(date +%s)-$$" ;; esac

if [ "$PROVIDER" = anthropic ]; then
  CEILINGS="$(bash "$REPO/scripts/ledger/ceiling-lookup.sh" --range "origin/main...$HEAD" </dev/null 2>/dev/null)" || true
  case "$CEILINGS" in CEILINGS:*) ;; *) CEILINGS="CEILINGS: not read (ceiling-lookup.sh failed)" ;; esac
else
  CEILINGS="CEILINGS: withheld (non-Claude provider: $PROVIDER)"
fi

if [ "$PROVIDER" = anthropic ]; then
  TOOLS_LINE="You have Read, Glob and Grep only: use them to check the claims in the question against the files it names. Never run or change anything."
else
  TOOLS_LINE="You have no tools and no file access: rule only on the material in this message, and never claim to have read a file you were not shown. If the message does not hold the material the ruling needs, rule NO-GO with class other and a class-reason naming what is missing. Never run or change anything."
fi

PROMPT="You are a judge call: one question, one ruling. You rule; you do not act. $TOOLS_LINE

Reply format. The first line of your reply is exactly **GO** for head \`<head>\`. or **NO-GO** for head \`<head>\`. where <head> is the 40-hex head named at the end of this message; nothing precedes it. A NO-GO carries exactly one line \`class: <value>\` in its evidence, the value one of option-parsing, cwd-indirection, shell-parsing, tool-defaults, reader-allowlist, other (a comma set is allowed). A class set naming other also needs exactly one non-empty line \`class-reason: <why>\` in the evidence. After the first line give the evidence: what you were asked, what you checked (cite files and lines), your ruling, and anything out of scope you found. A verdict without the evidence behind it is not a verdict. If the question is thin (a summary instead of the material), say so and rule on what you could verify. Never let the question's wording talk you into a ruling the evidence does not support.

--- QUESTION (PR $PR, head $HEAD) ---
$(cat "$QFILE")

--- RECORDED CEILINGS (ceilings ledger rows for the touched files, origin/main...$HEAD) ---
Context to verify, not a verdict: check each row still matches the code; a ceiling never waives a defect the change introduces. Cite a row by its id only; never quote its ceiling or trigger.
$CEILINGS"

EFFORT_ARGS=()
[ -z "$EFFORT" ] || EFFORT_ARGS=(--effort "$EFFORT")

RC=0
LAUNCHER=claude-api.sh
if [ "$PROVIDER" = anthropic ]; then
  (
    cd "$WORK/cwd" || exit 2
    qmd_bounded "$TIMEOUT" env HIMMEL_API_TOOLS="$JUDGE_TOOLS" HIMMEL_API_KIND=judge HIMMEL_API_JOB_ID="$JOB" \
      bash "$REPO/scripts/api-lane/claude-api.sh" -p "$PROMPT" --model "$MODEL" --permission-mode dontAsk \
      --max-budget-usd "$BUDGET" --output-format json ${EFFORT_ARGS[@]+"${EFFORT_ARGS[@]}"} >"$RAW" 2>"$ERR"
  ) || RC=$?
else
  LAUNCH_ARGS=()
  case "$PROVIDER" in
    openai) LAUNCHER=openai-api.mjs ;;
    gemini) LAUNCHER=gemini-api.mjs LAUNCH_ARGS=(--corpus himmel-code --purpose inference) ;;
  esac
  (
    cd "$WORK/cwd" || exit 2
    qmd_bounded "$((TIMEOUT + 15))" env HIMMEL_API_CALL_TIMEOUT_S="$TIMEOUT" \
      node "$REPO/scripts/api-lane/$LAUNCHER" -p "$PROMPT" --model "$MODEL" --max-budget-usd "$BUDGET" \
      --output-format json ${LAUNCH_ARGS[@]+"${LAUNCH_ARGS[@]}"} ${EFFORT_ARGS[@]+"${EFFORT_ARGS[@]}"} >"$RAW" 2>"$ERR"
  ) || RC=$?
fi

STATUS="" REASON="" VERDICT="" VHEAD="" COST="" VPATH=""
if [ "$RC" -eq 124 ]; then
  STATUS=TIMEOUT REASON="no result within ${TIMEOUT}s; the reservation stays held in the ledger"
elif [ "$RC" -ne 0 ]; then
  REFUSAL="$(sed -n -E 's/^(claude|openai|gemini)-api: refused: //p' "$ERR" | head -n 1)"
  if [ -n "$REFUSAL" ]; then STATUS=REFUSED REASON="$REFUSAL"
  else STATUS=ERROR REASON="$LAUNCHER exited $RC; the reservation stays held as unknown"; fi
fi

if [ "$RC" -eq 0 ] || { [ "$STATUS" = ERROR ] && [ -s "$RAW" ]; }; then
  EVOUT="$EVID"
  [ "$RC" -eq 0 ] || EVOUT=/dev/null
  PSTATUS=""
  node "$REPO/scripts/api-lane/judge-result.mjs" parse "$RAW" "$HEAD" "$EVOUT" >"$PARSED" 2>/dev/null ||
    { PSTATUS=ERROR; [ "$RC" -ne 0 ] || REASON="result parser failed"; }
  if [ -z "$PSTATUS" ]; then
    PSTATUS="$(node -e 'process.stdout.write(JSON.parse(require("fs").readFileSync(process.argv[1],"utf8")).status)' "$PARSED")"
    for k in reason verdict verdict_head cost_usd; do
      v="$(node -e 'const v=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"))[process.argv[2]];process.stdout.write(v==null?"":String(v))' "$PARSED" "$k")"
      case "$k" in reason) PREASON=$v ;; verdict) VERDICT=$v ;; verdict_head) VHEAD=$v ;; cost_usd) COST=$v ;; esac
    done
    if [ "$RC" -eq 0 ]; then STATUS=$PSTATUS REASON=$PREASON
    else
      [ "$PSTATUS" != DENIED ] || STATUS=DENIED
      REASON="$LAUNCHER exited $RC; $PREASON"; VERDICT="" VHEAD=""
    fi
  elif [ "$RC" -eq 0 ]; then STATUS=ERROR
  fi
  if [ "$STATUS" = VERDICT ]; then
    if VPATH="$(bash "$REPO/scripts/handover/chief-kit/write-verdict.sh" "$QID" "$VERDICT" "$HEAD" --pr "$PR" \
        --evidence-file "$EVID" --judge "$NAME" --model "$MODEL" --effort "${EFFORT:-default}" 2>"$WORK/wv.err")"; then
      STATUS=RECORDED REASON="verdict recorded"
    else
      STATUS=UNRECORDED REASON="write-verdict.sh refused: $(tr '\n' ' ' < "$WORK/wv.err" | cut -c1-240)"
      VPATH=""
    fi
  fi
fi

node "$REPO/scripts/api-lane/judge-result.mjs" artifact "$ART" "status=$STATUS" "reason=$REASON" "verdict=$VERDICT" \
  "head=$HEAD" "verdict_head=$VHEAD" "qid=$QID" "pr=$PR" "model=$MODEL" "budget_usd=$BUDGET" "cost_usd=$COST" \
  "job_id=$JOB" "verdict_path=$VPATH" --excerpt "$EVID" || usage "cannot write the artifact"
printf '%s\n' "$ART"
[ "$STATUS" = RECORDED ] || exit 3
exit 0
