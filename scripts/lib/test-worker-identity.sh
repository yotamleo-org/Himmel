#!/usr/bin/env bash
# scripts/lib/test-worker-identity.sh -- table test for worker-identity.sh.
#
# Every row uses a name the harness really produces: docs filed per
# docs/handover/worker-brief-template.md, sessions as chief.sh / headed-arm-worker.sh
# name them, and the legacy -leg<k>- / -legN<k>- spellings live handover buckets
# still carry. The point of the suite is that a derivation is only trusted once
# it has been shown to MATCH a real name, not merely to agree with itself.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=worker-identity.sh
. "$HERE/worker-identity.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS + 1)); printf 'ok - %s\n' "$1"; }
bad() { FAIL=$((FAIL + 1)); printf 'not ok - %s\n' "$1"; }

expect() {
    local got want
    got="$(worker_identity "$1"; printf '.')"
    want="$2"$'\t'"$3"$'\n.'
    if [ "$got" = "$want" ]; then
        ok "$1 -> $2"
    else
        bad "$1: got [$got] want [$want]"
    fi
}

expect 'ACME-3269-N191-scorecard-discovery-2026-09-20-RESUME.md' \
    'N191' 'ACME-3269-N191-scorecard-discovery-2026-09-20,ACME-3269-N191-scorecard-discovery'
expect 'ACME-3277-N194-tick-worker-identity' \
    'N194' 'ACME-3277-N194-tick-worker-identity'
expect '/abs/path/ACME-2-N7-x-2026-09-20-RESUME.md' \
    'N7' 'ACME-2-N7-x-2026-09-20,ACME-2-N7-x'
expect 'ACME-3273-stop-queue-race-leg192-2026-09-20-RESUME.md' \
    'N192' 'ACME-3273-stop-queue-race-leg192-2026-09-20,ACME-3273-stop-queue-race-leg192,ACME-3273-N192-stop-queue-race'
expect 'ACME-3277-tick-worker-identity-legN194-2026-09-20-RESUME.md' \
    'N194' 'ACME-3277-tick-worker-identity-legN194-2026-09-20,ACME-3277-tick-worker-identity-legN194,ACME-3277-N194-tick-worker-identity'
expect 'ACME-9-leg3-2026-09-20-RESUME.md' \
    'N3' 'ACME-9-leg3-2026-09-20,ACME-9-leg3,ACME-9-N3'
expect 'ACME-9-legN3-worker-2026-09-20-RESUME.md' \
    'N3' 'ACME-9-legN3-worker-2026-09-20,ACME-9-legN3-worker,ACME-9-N3-worker'
expect 'ACME-9-odd-name-2026-09-20-RESUME.md' \
    'ACME-9-odd-name-2026-09-20-RESUME' 'ACME-9-odd-name-2026-09-20,ACME-9-odd-name'
expect 'weird stem!' 'weird_stem_' 'weird stem!'
expect 'café.md' 'caf__' 'café'
expect $'first-2026-09-20\nlast-2026-09-21.md' 'first-2026-09-20_last-2026-09-21' \
    $'first-2026-09-20\nlast-2026-09-21,first\nlast'

expect 'ACME-2733-lean-profile-v2-legN38b-2026-09-07-RESUME.md' \
    'N38b' 'ACME-2733-lean-profile-v2-legN38b-2026-09-07,ACME-2733-lean-profile-v2-legN38b,ACME-2733-N38b-lean-profile-v2'
expect 'ACME-2743-oem-parity-projection-legN52b-claudex-2026-09-07-RESUME.md' \
    'N52b' 'ACME-2743-oem-parity-projection-legN52b-claudex-2026-09-07,ACME-2743-oem-parity-projection-legN52b-claudex,ACME-2743-N52b-oem-parity-projection-claudex'
expect 'ACME-1899-public-ci-shell-reds-legN3c-2026-09-06.md' \
    'N3c' 'ACME-1899-public-ci-shell-reds-legN3c-2026-09-06,ACME-1899-public-ci-shell-reds-legN3c,ACME-1899-N3c-public-ci-shell-reds'
expect 'ACME-3278-N196b-worker-relaunch-2026-09-20-RESUME.md' \
    'N196b' 'ACME-3278-N196b-worker-relaunch-2026-09-20,ACME-3278-N196b-worker-relaunch'
expect 'HIMMEL-drift-graphify-0955-legN5-2026-09-06.md' \
    'N5' 'HIMMEL-drift-graphify-0955-legN5-2026-09-06,HIMMEL-drift-graphify-0955-legN5,HIMMEL-N5-drift-graphify-0955'
expect 'HIMMEL-gh627-luna-upgrade-bash32-legN189-2026-09-12-RESUME.md' \
    'N189' 'HIMMEL-gh627-luna-upgrade-bash32-legN189-2026-09-12,HIMMEL-gh627-luna-upgrade-bash32-legN189,HIMMEL-N189-gh627-luna-upgrade-bash32'
expect 'next-session-leg5-2026-09-06.md' \
    'next-session-leg5-2026-09-06' 'next-session-leg5-2026-09-06,next-session-leg5'
expect 'HIMMEL-nextleg-2026-09-20N-chief.md' \
    'HIMMEL-nextleg-2026-09-20N-chief' 'HIMMEL-nextleg-2026-09-20N-chief'
expect 'HIMMEL-linux-fleet-2026-09-04-leg1.md' \
    'HIMMEL-linux-fleet-2026-09-04-leg1' 'HIMMEL-linux-fleet-2026-09-04-leg1'
expect 'HIMMEL-v1-installer-cadence-2026-09-05-leg2-evidence.md' \
    'HIMMEL-v1-installer-cadence-2026-09-05-leg2-evidence' 'HIMMEL-v1-installer-cadence-2026-09-05-leg2-evidence'
expect 'ACME-1899-public-propagation-legG10-2026-09-05.md' \
    'ACME-1899-public-propagation-legG10-2026-09-05' 'ACME-1899-public-propagation-legG10-2026-09-05,ACME-1899-public-propagation-legG10'

check_base() {
    local got
    got="$(worker_base "$1")"
    if [ "$got" = "$2" ]; then ok "worker_base $1 -> $2"; else bad "worker_base $1: got [$got] want [$2]"; fi
}
check_base 'ACME-2733-lean-profile-v2-legN38b-2026-09-07-RESUME.md' 'N38'
check_base 'ACME-2733-lean-profile-v2-legN38-2026-09-07-RESUME.md' 'N38'
check_base 'ACME-3278-N196b-worker-relaunch-2026-09-20-RESUME.md' 'N196'
check_base 'ACME-3278-N196-worker-relaunch-2026-09-20-RESUME.md' 'N196'
check_base 'ACME-9-odd-name-2026-09-20-RESUME.md' 'ACME-9-odd-name-2026-09-20-RESUME'
l38="$(worker_label 'ACME-2733-x-legN38-2026-09-07-RESUME.md')"
l38b="$(worker_label 'ACME-2733-x-legN38b-2026-09-07-RESUME.md')"
if [ "$l38" != "$l38b" ] && [ "$(worker_base 'ACME-2733-x-legN38-2026-09-07-RESUME.md')" = "$(worker_base 'ACME-2733-x-legN38b-2026-09-07-RESUME.md')" ]; then
    ok 'N38 and N38b: distinct labels, same base'
else
    bad "N38 and N38b: labels [$l38] [$l38b] must differ, bases must match"
fi

if [ "$(worker_label 'ACME-3269-N191-scorecard-discovery-2026-09-20-RESUME.md')" = 'N191' ]; then
    ok 'worker_label prints the label alone'
else
    bad 'worker_label prints the label alone'
fi

for stem in 'ACME-3269-N191-scorecard-discovery-2026-09-20-RESUME.md' \
            'ACME-9-odd-name-2026-09-20-RESUME.md' 'weird stem!'; do
    lbl="$(worker_label "$stem")"
    if grep -Eq "^[$WORKER_SESSION_LABEL_CLASS]+\$" <<< "$lbl"; then
        ok "label of '$stem' fits WORKER_SESSION_LABEL_CLASS"
    else
        bad "label of '$stem' escapes WORKER_SESSION_LABEL_CLASS: $lbl"
    fi
done

export TRACKER=none FORGE=none
dtmp="$(mktemp -d "${TMPDIR:-/tmp}/worker-identity.XXXXXX")" || exit 1
trap 'rm -rf "$dtmp"' EXIT
mkdoc() { local f="$dtmp/$1"; shift; printf '%s\n' "$@" > "$f"; printf '%s' "$f"; }
check_eq() {
    if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: got [$2] want [$3]"; fi
}
d_fm="$(mkdoc ACME-1-N1-a-2026-10-07.md '---' 'resume_cwd: /x' 'description: Add a description line to every worker brief' 'template_version: 3' '---' '' '# ACME-1 — other scope — worker N1 (opus, native), 2026-10-07')"
d_q="$(mkdoc ACME-1-N2-a-2026-10-07.md '---' 'description:   "Quoted, padded text"  ' '---')"
d_ph="$(mkdoc ACME-1-N3-a-2026-10-07.md '---' 'description: <one plain-language line: what this worker is doing and why>' '---' '' '# ACME-1 — the scope from the H1 — worker N3 (sonnet, native), 2026-10-07')"
d_body="$(mkdoc ACME-1-N4-a-2026-10-07.md '---' 'resume_cwd: /x' '---' '' 'description: not front matter' '# ACME-1 — body scope — worker N4 (opus, native), 2026-10-07')"
d_h1raw="$(mkdoc ACME-1-N5-a-2026-10-07.md '---' 'resume_cwd: /x' '---' '# A free-form heading')"
d_h1live="$(mkdoc ACME-1-N9-a-2026-10-07.md '---' 'resume_cwd: /x' '---' '# ACME-4797: YouTube private-video detection is language-free. Worker N1446 (sonnet, native, headed), 2026-10-07')"
d_none="$(mkdoc ACME-1-N6-a-2026-10-07.md 'no heading, no front matter')"
d_empty="$(mkdoc ACME-1-N7-a-2026-10-07.md '---' 'description:' '---')"
d_run="$(mkdoc run.md '---' 'resume_cwd: /x' '---' '# x' '> - not a bullet' '## Results (newest at the bottom)' '- 10:00 LIVE — started')"
d_fresh="$(mkdoc fresh.md '---' 'resume_cwd: /x' '---' '# x' '- a list item in the brief body' '## Results (newest at the bottom)')"
check_eq 'field: front-matter description' "$(worker_description_field "$d_fm")" 'Add a description line to every worker brief'
check_eq 'field: quotes and padding stripped' "$(worker_description_field "$d_q")" 'Quoted, padded text'
check_eq 'field: an unfilled <placeholder> is no description' "$(worker_description_field "$d_ph")" ''
check_eq 'field: a description: line outside the front matter is ignored' "$(worker_description_field "$d_body")" ''
check_eq 'field: an empty description is no description' "$(worker_description_field "$d_empty")" ''
check_eq 'field: a missing doc prints nothing' "$(worker_description_field "$dtmp/absent.md")" ''
check_eq 'resolve: the description wins over the H1' "$(worker_description "$d_fm")" 'Add a description line to every worker brief'
check_eq 'resolve: placeholder falls back to the template H1 scope' "$(worker_description "$d_ph")" 'the scope from the H1'
check_eq 'resolve: no description falls back to the H1 scope' "$(worker_description "$d_body")" 'body scope'
check_eq 'resolve: a free-form H1 is used whole' "$(worker_description "$d_h1raw")" 'A free-form heading'
check_eq 'resolve: the KEY: scope. Worker N<k> H1 chiefs write drops key and worker suffix' "$(worker_description "$d_h1live")" 'YouTube private-video detection is language-free'
d_qblank="$(mkdoc ACME-1-N10-a-2026-10-07.md '---' 'description: "   "' '---')"
d_h1leg="$(mkdoc ACME-1-N11-a-2026-10-07.md '---' 'resume_cwd: /x' '---' '# Investigate Worker N12 failure')"
check_eq 'field: a quoted blank description is no description' "$(worker_description_field "$d_qblank")" ''
check_eq 'resolve: a free-form H1 naming a worker is used whole' "$(worker_description "$d_h1leg")" 'Investigate Worker N12 failure'
d_crlf="$(mkdoc ACME-1-N12-a-2026-10-07.md $'---\r' $'description: "CRLF text"\r' $'---\r')"
check_eq 'field: a CRLF front matter still yields its description' "$(worker_description_field "$d_crlf")" 'CRLF text'
d_esc="$(mkdoc esc.md '---' 'description: "say \"hi\" \\ done"' '---')"
d_escu="$(mkdoc escu.md '---' 'description: say \"hi\" \\ done' '---')"
d_escs="$(mkdoc escs.md '---' "description: 'say \\\"hi\\\" \\\\ done'" '---')"
d_escph="$(mkdoc escph.md '---' 'description: "<one plain-language line>"' '---')"
check_eq 'field: a double-quoted value unescapes its two escapes' "$(worker_description_field "$d_esc")" 'say "hi" \ done'
check_eq 'field: an unquoted value keeps its backslashes' "$(worker_description_field "$d_escu")" 'say \"hi\" \\ done'
check_eq 'field: a single-quoted value keeps its backslashes' "$(worker_description_field "$d_escs")" 'say \"hi\" \\ done'
check_eq 'field: a double-quoted <placeholder> is no description' "$(worker_description_field "$d_escph")" ''
check_eq 'resolve: no H1 falls back to the stem' "$(worker_description "$d_none")" 'ACME-1-N6-a-2026-10-07'
check_eq 'resolve: a missing doc falls back to the stem' "$(worker_description "$dtmp/ACME-1-N8-gone-2026-10-07.md")" 'ACME-1-N8-gone-2026-10-07'
if worker_doc_has_run "$d_run"; then ok 'has_run: a Results bullet means the worker has run'; else bad 'has_run: a Results bullet means the worker has run'; fi
if worker_doc_has_run "$d_fresh"; then bad 'has_run: an empty Results (body list items aside) is a fresh brief'; else ok 'has_run: an empty Results (body list items aside) is a fresh brief'; fi
if worker_doc_has_run "$dtmp/absent.md"; then bad 'has_run: a missing doc has not run'; else ok 'has_run: a missing doc has not run'; fi
d_subj="$(mkdoc ACME-1-N13-a-2026-10-07.md '# ACME-1 — Investigate Worker N12 failure')"
check_eq 'resolve: a ticket H1 subject naming a worker is kept whole' "$(worker_description "$d_subj")" 'Investigate Worker N12 failure'
d_subjsfx="$(mkdoc ACME-1-N14-a-2026-10-07.md '# ACME-1 — Investigate Worker N12 failure — worker N14 (opus, native), 2026-10-07')"
check_eq 'resolve: the terminal worker suffix is stripped after a subject naming a worker' "$(worker_description "$d_subjsfx")" 'Investigate Worker N12 failure'
mkdoc 'k=v.md' '---' 'description: Assign-shaped name' '---' '## Results' '- 10:00 LIVE — started' >/dev/null
check_eq 'field: an assignment-shaped relative path is read as a file' "$(cd "$dtmp" && worker_description_field 'k=v.md' </dev/null)" 'Assign-shaped name'
if (cd "$dtmp" && worker_doc_has_run 'k=v.md' </dev/null); then ok 'has_run: an assignment-shaped relative path is read as a file'; else bad 'has_run: an assignment-shaped relative path is read as a file'; fi

fx_store="$dtmp/tracker-store"; mkdir -p "$fx_store"
fx_id="$( . "$HERE/tracker.sh"; TRACKER=local TRACKER_STORE="$fx_store" tracker_id_new Task 'Ticket title from the tracker' )"
fx_gh="$dtmp/gh-stub.sh"
printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "{\"id\":\"4001\",\"head\":\"abc\",\"base\":\"main\",\"title\":\"feat(handover): [ACME-1] PR title from the forge\",\"state\":\"OPEN\",\"merged\":false}"' > "$fx_gh"
chmod +x "$fx_gh"
d_tt="$(mkdoc "$fx_id-N20-a-2026-10-07.md" '---' 'resume_cwd: /x' '---' "# $fx_id — H1 scope — worker N20 (opus, native), 2026-10-07")"
d_pt="$(mkdoc ACME-1-N21-a-2026-10-07.md '---' 'resume_cwd: /x' '---' '# ACME-1 — H1 scope — worker N21 (opus, native), 2026-10-07' '## Results' '- 10:00 READY 4001 0123456789abcdef0123456789abcdef01234567 GREEN')"
d_tsp="$(mkdoc ACME-1-N22-a-2026-10-07.md '---' 'resume_cwd: /x' '---' $'# ACME-1 \xe2\x80\x94 trailing scope \xe2\x80\x94 worker N22 (opus, native), 2026-10-07   ')"
d_old="$(mkdoc ACME-1-N57-a-2026-09-07.md '---' 'resume_cwd: /x' '---' $'# ACME-1 \xe2\x80\x94 older scope \xe2\x80\x94 leg N57 (claudex), 2026-09-07')"
d_pnote="$(mkdoc ACME-1-N23-a-2026-10-07.md '---' 'resume_cwd: /x' '---' '# ACME-1 — Note scope — worker N23 (opus, native), 2026-10-07' '- Prior art: PR #4001 was the first attempt' '## Results' '- 10:00 LIVE — started')"
d_pnum="$(mkdoc ACME-1-N24-a-2026-10-07.md '---' 'resume_cwd: /x' '---' '# ACME-1 — H1 scope — worker N24 (opus, native), 2026-10-07' '## Results' '- 10:00 LIVE — PR 4001 open')"
resolve_fx() { ( TRACKER=local TRACKER_STORE="$fx_store" FORGE=github GH_CMD="$fx_gh" worker_description "$1" ); }
check_eq 'resolve: no field -> the ticket title from the tracker' "$(resolve_fx "$d_tt")" 'Ticket title from the tracker'
check_eq 'resolve: no field, no ticket title -> the PR title, goalOf-stripped' "$(resolve_fx "$d_pt")" 'PR title from the forge'
check_eq 'resolve: a PR named outside the Results section is not the worker PR' "$(resolve_fx "$d_pnote")" 'Note scope'
check_eq 'resolve: a "LIVE — PR 4001 open" Results bullet names the PR' "$(resolve_fx "$d_pnum")" 'PR title from the forge'
check_eq 'resolve: the field still wins over the ticket title' "$(resolve_fx "$d_fm")" 'Add a description line to every worker brief'
check_eq 'resolve: no ticket, no PR -> the H1 scope' "$(resolve_fx "$d_body")" 'body scope'
check_eq 'resolve: trailing spaces on the H1 do not defeat the suffix strip' "$(worker_description "$d_tsp")" 'trailing scope'
check_eq 'resolve: an older "leg N57 (lane)" H1 suffix strips' "$(worker_description "$d_old")" 'older scope'
d_real1="$(mkdoc ACME-2786-codex-exec-stdin-legN57-claudex-2026-09-07.md '---' 'resume_cwd: /x' '---' $'# ACME-2786 \xe2\x80\x94 dispatch-codex-exec.sh: default the child\'s stdin to /dev/null \xe2\x80\x94 leg N57 on the CLAUDEX lane, 2026-09-07')"
d_real2="$(mkdoc ACME-2197-N1667-headless-stale-reap-model-2026-10-09.md '---' 'resume_cwd: /x' '---' $'# ACME-2197 + ACME-2198 \xe2\x80\x94 claude-headless dispatch registry reaps SIGKILLed rows, and requires an explicit model \xe2\x80\x94 leg N1667 (claude-sonnet-5-5, native), 2026-10-09')"
d_real3="$(mkdoc ACME-2756-trust-on-refusal-text-legN77c-2026-09-08-RESUME.md '---' 'resume_cwd: /x' '---' $'# ACME-2756 \xe2\x80\x94 trust on refusal text \xe2\x80\x94 leg N77c (Sonnet, native) \xe2\x80\x94 CERTIFY + SHIP the claudex-built branch, 2026-09-08')"
check_eq 'resolve: a real "leg N57 on the CLAUDEX lane, <date>" H1 strips' "$(worker_description "$d_real1")" "dispatch-codex-exec.sh: default the child's stdin to /dev/null"
check_eq 'resolve: a real "KEY + KEY" H1 keeps its scope and drops the old-form suffix' "$(worker_description "$d_real2")" 'claude-headless dispatch registry reaps SIGKILLed rows, and requires an explicit model'
check_eq 'resolve: a real "leg N77c (lane) — <task>, <date>" H1 strips the whole tail' "$(worker_description "$d_real3")" 'trust on refusal text'
d_real4="$(mkdoc ACME-1033-N826-drop-atlassian-2026-09-30-RESUME.md '---' 'resume_cwd: /x' '---' '# ACME-1033 - drop atlassian from every enable path - leg N826 (claude-sonnet-5-5, native), 2026-09-30')"
d_real5="$(mkdoc ACME-3059-N467-s6-aur-mode-2026-09-24-RESUME.md '---' 'resume_cwd: /x' '---' $'# ACME-3059 S6 \xe2\x80\x94 provenance round trip \xe2\x80\x94 leg N467 (claude-sonnet-5, native), 2026-09-24')"
check_eq 'resolve: a real "KEY - <scope> - leg N826 (lane), <date>" H1 strips both ends' "$(worker_description "$d_real4")" 'drop atlassian from every enable path'
check_eq 'resolve: a real "KEY S6 — <scope> — leg N467 (lane), <date>" H1 still drops the leg suffix' "$(worker_description "$d_real5")" 'ACME-3059 S6 — provenance round trip'

locs=C
locale -a 2>/dev/null | grep -qix 'de_DE\.utf-\{0,1\}8' && locs='C de_DE.utf8'
for loc in $locs; do
    got="$(LC_ALL=$loc bash -c '. "$1"; _worker_undate o "ACME-1-N1-2026-09-0٣"; printf "%s" "$o"' _ "$HERE/worker-identity.sh")"
    if [ "$got" = 'ACME-1-N1-2026-09-0٣' ]; then ok "undate: a non-ASCII digit is no date suffix under $loc"; else bad "undate under $loc: got [$got]"; fi
done
loc="${locs##* }"
got="$(LC_ALL=$loc bash -c '. "$1"; _worker_undate o "ACME-1-N1-2026-09-07"; printf "%s %s" "$o" "$LC_ALL"' _ "$HERE/worker-identity.sh")"
if [ "$got" = "ACME-1-N1 $loc" ]; then ok 'undate: strips the date and leaves the caller LC_ALL alone'; else bad "undate LC_ALL leak: got [$got]"; fi

printf '%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
