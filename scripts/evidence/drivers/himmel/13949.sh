#!/usr/bin/env bash
# evidence: a judge brief that asks for an old model is refused with the current model to set, and the headed launcher refuses a judge on an older Opus or Sonnet while it starts one on the current id; the preface's reading has its wording-sites row.
# verify: fix
# mutate: scripts/models/wording-sites.json::"id": "judge-preface-opus56-other-agents"
# not-shown: a judge running on any of these models (https://platform.claude.com/docs/en/about-claude/models/overview; the script runs the brief generator and a dry run of the launcher on a made-up request and no model)
set -u

fail() { echo "EVIDENCE-CLAIM fails: $1"; exit 1; }

cd "${EVIDENCE_REPO:-.}" || fail "no checkout"
repo="$PWD"
tmp="$(mktemp -d "${TMPDIR:?}/ev-13949.XXXXXX")" || fail "no scratch directory" # prim-ok: the driver runs alone in the sandbox
trap 'rm -rf "$tmp"' EXIT
export HOME="$tmp/home" HIMMEL_POLICY_FOLLOWS_HOME=1 HIMMEL_LANE_POLICY_PATH="$tmp/policy.json"
export HANDOVER_DIR="$tmp/handovers" USER_SLUG=u HIMMEL_CEILINGS_LEDGER="$tmp/ceilings.tsv"
unset HIMMEL_BUCKET_DIR PROMPT_TARGET_OK WORKER_SESSION_CONTEXT WORKER_SESSION_AUTOCOMPACT_AB HEADED_ARM_AB_AUTOCOMPACT HEADED_ARM_SONNET_AUTOCOMPACT HEADED_ARM_OPUS_AUTOCOMPACT
mkdir -p "$HOME" "$tmp/jira" "$tmp/handovers" || fail "no made-up home"

printf '%s\n' \
    "const a = process.argv.slice(2);" \
    "if (a[1] === 'core-check') for (const k of a.slice(a.indexOf('--key') + 1)) console.log('NOT-CORE ' + k);" \
    "else for (const k of a.slice(a.indexOf('--mirror') + 2)) console.log('IN ' + k + ' current=v1.1.3 via=mirror');" \
    > "$tmp/jira/index.js" || fail "no made-up ticket reader"
export BRIEF_LINT_JIRA_CLI="$tmp/jira/index.js"
printf 'x\n' > "$tmp/note.md" || fail "no made-up note"

day=2026-10-13
chief="ACME-nextleg-${day}Z-x"

spec() {
    jq -n --arg m "$1" --arg doc "$tmp/note.md" '{qid: "j1", ticket: "ACME-1", tickets: ["ACME-1"], model: $m,
        author_doc: $doc, question: "Is the parse strict enough?", reason: "Two readers disagree.",
        prior: "none found (strict parse). Source: a made-up search.", description: "Rule on the parse", completion: "GO or NO-GO",
        tier: {category: "unverified-finding", reason: "a finding nobody could check"},
        attack: ["a line with trailing words"], evidence: [{item: $doc, for: "the finding"}],
        do_not: "everything except reading"}' > "$tmp/spec.json" || fail "no made-up request"
}

brief() {
    python3 "$repo/scripts/handover/chief-kit/gen-judge-brief.py" "$tmp/spec.json" \
        --chief "$chief" --bucket "$tmp/bucket" --date "$day" \
        --handover-root "$tmp/handovers" --scratch-root "$tmp/verdicts" "$@" 2>&1
}

for family in opus sonnet; do
    spec "claude-$family-5-5"
    out="$(brief --dispatch-json)"; rc=$?
    echo "brief for $family 5.5: rc=$rc [$out]"
    [ "$rc" -ne 0 ] || fail "$family 5.5 is not refused"
    case "$out" in *"Set model to claude-$family-5-6."*) ;; *) fail "$family 5.5: the refusal does not name the current model" ;; esac
    case "$out" in *"to pin"*) fail "$family 5.5: the refusal offers a way to the old model" ;; esac
done

spec claude-opus-5-6
out="$(brief)" || fail "no headed judge brief: $out"
doc="$(find "$tmp/bucket" -name '*-judge-j1-*.md' | head -n 1)"
[ -n "$doc" ] || fail "no headed judge brief file: $out"
printf '%s\n' '#!/usr/bin/env bash' 'echo PROCEED' > "$tmp/preflight.sh" || fail "no made-up preflight"
{ git init -q "$tmp/work" && mkdir -p "$tmp/work/.claude" "$tmp/work/scripts/hooks" &&
    cp "$repo/.claude/settings.json" "$tmp/work/.claude/settings.json" &&
    cp "$repo/scripts/hooks/wire-hook-bash.mjs" "$tmp/work/scripts/hooks/"; } || fail "no made-up checkout"

arm() {
    HEADED_ARM_WORKER_PREFLIGHT="$tmp/preflight.sh" WORKER_SESSION_REPO="$tmp/work" \
        bash "$repo/scripts/handover/chief-kit/headed-arm-worker.sh" --dry-run --judge --chief "$chief" \
        ACME-1-judge-j1 "$doc" "$tmp/signal" 9999999999 "$tmp/arm.log" "$1" 2>&1
}

for family in Opus Sonnet; do
    low="$(printf '%s' "$family" | tr '[:upper:]' '[:lower:]')"
    out="$(arm "claude-$low-5-5")"; rc=$?
    echo "launch on $family 5.5: rc=$rc [$(printf '%s\n' "$out" | grep -o "[^ ]* is written for $family 5\.6 and this launch runs [^ ]* ($family 5\.5)")]"
    [ "$rc" -ne 0 ] || fail "a judge launch on $family 5.5 is not refused"
    case "$out" in *"is written for $family 5.6"*) ;; *) fail "the launch on $family 5.5 is not refused by the model check" ;; esac
    out="$(arm "claude-$low-5-6")"; rc=$?
    echo "launch on $family 5.6: rc=$rc"
    [ "$rc" -eq 0 ] || fail "a judge launch on $family 5.6 does not start: $(printf '%s\n' "$out" | tail -n 3)"
    case "$out" in *"would exec:"*) ;; *) fail "the launch on $family 5.6 shows no command" ;; esac
done

grep -q -F '"id": "judge-preface-opus56-other-agents"' "$repo/scripts/models/wording-sites.json" || fail "the judge preface's reading is not registered"

echo "EVIDENCE-CLAIM holds"
